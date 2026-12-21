// Reads what is playing on this Mac, from any app, and passes commands back.
//
// The system's MediaRemote framework knows this, but since macOS 15.4 it answers only
// processes that belong to macOS. The Perl that comes with macOS is one. So Glance
// starts /usr/bin/perl and has it load this library, see Glance/Media/MediaBridge.swift.
// The idea is that of ungive/mediaremote-adapter (https://github.com/ungive/mediaremote-adapter,
// BSD-3-Clause); this code was written from scratch.
//
// It talks in lines of JSON. Out, whenever something changes:
//   {"sources": [{"id": ..., "title": ..., "isPlaying": true, ...}], "active": "<id>"}
//   {"artwork": "<name>", "data": "<base64 of a small JPEG>"}
//   {"override": "<bundle id>"}   {"override": ""}   see `beginOverride`
// In, one per line:
//   {"command": 2, "source": "<id>"}   {"seek": 61.5, "source": "<id>"}   {"shuffle": true, "source": "<id>"}
//   {"repeat": 3, "source": "<id>"}   {"like": true, "source": "<id>"}
//
// It sends nothing anywhere else and ends when Glance closes its side.

#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>

static void *library;
#define FUNCTION(name, type) ((type)dlsym(library, #name))

typedef void (*GetClients)(dispatch_queue_t, void (^)(CFArrayRef));
typedef void (*GetInfo)(id client, void *origin, BOOL artwork, dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*GetCommands)(id client, void *origin, dispatch_queue_t, void (^)(CFArrayRef));
typedef void (*GetState)(id client, void *origin, dispatch_queue_t, void (^)(int));
typedef void (*GetClient)(dispatch_queue_t, void (^)(id));
typedef void (*SendCommand)(int command, CFDictionaryRef options, void *origin, id client, int appOptions, dispatch_queue_t, void (^)(int, CFArrayRef));
typedef CFStringRef (*ClientString)(id);
typedef int (*ClientNumber)(id);

static GetClients getClients;
static GetInfo getInfo;
static GetState getState;
static GetCommands getCommands;
static int (*commandOf)(id);
static BOOL (*isEnabled)(id);
static GetClient getActive;
static SendCommand sendCommand;
static ClientString bundleOf, parentOf, nameOf;
static ClientNumber processOf;
static void (*allowOverride)(BOOL);
static void (*overrideActive)(CFStringRef);
static void *origin;
static dispatch_queue_t queue;

static NSMutableDictionary<NSString *, id> *clients;
static NSMutableDictionary<NSString *, NSString *> *sentArtwork;
static NSString *lastLine;
static BOOL isRefreshing, needsRefresh;

static NSString *const kPrefix = @"kMRMediaRemoteNowPlayingInfo";
static const int kPlaying = 1, kSeek = 24, kSetShuffle = 26, kLike = 21, kSetRepeat = 25, kArtworkSide = 640;

static void writeLine(NSDictionary *message) {
  NSData *json = [NSJSONSerialization dataWithJSONObject:message options:NSJSONWritingSortedKeys error:nil];
  if (!json) return;
  fwrite(json.bytes, 1, json.length, stdout);
  fputc('\n', stdout);
  fflush(stdout);
}

static NSString *idOf(id client) {
  NSString *bundle = (__bridge NSString *)bundleOf(client) ?: @"";
  return [NSString stringWithFormat:@"%@:%d", bundle, processOf(client)];
}

static NSData *smallPicture(NSData *data) {
  CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
  if (!source) return nil;
  CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)@{
    (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES, (id)kCGImageSourceThumbnailMaxPixelSize : @(kArtworkSide), (id)kCGImageSourceCreateThumbnailWithTransform : @YES
  });
  CFRelease(source);
  if (!image) return nil;
  NSMutableData *result = [NSMutableData data];
  CGImageDestinationRef destination = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)result, CFSTR("public.jpeg"), 1, NULL);
  if (destination) {
    CGImageDestinationAddImage(destination, image, (__bridge CFDictionaryRef) @{(id)kCGImageDestinationLossyCompressionQuality : @0.85});
    if (!CGImageDestinationFinalize(destination)) result = nil;
    CFRelease(destination);
  }
  CGImageRelease(image);
  return result;
}

/// The name of an option, as the framework spells it.
static NSString *option(const char *name) {
  CFStringRef *value = dlsym(library, name);
  return value ? (__bridge NSString *)*value : @(name);
}

static NSDictionary *describe(NSString *key, id client, NSDictionary *info, BOOL isPlaying, NSString *artwork, NSArray *commands) {
  NSMutableDictionary *source = [@{@"id" : key, @"isPlaying" : @(isPlaying)} mutableCopy];
  NSString *parent = (__bridge NSString *)parentOf(client);
  // Web pages play in a helper process of their browser.
  source[@"bundleID"] = parent.length ? parent : ((__bridge NSString *)bundleOf(client) ?: @"");
  source[@"name"] = (__bridge NSString *)nameOf(client) ?: @"";
  id (^value)(NSString *, Class) = ^id(NSString *name, Class type) {
    id found = info[[kPrefix stringByAppendingString:name]];
    return [found isKindOfClass:type] ? found : nil;
  };
  for (NSString *name in @[ @"Title", @"Artist", @"Album" ]) source[name.lowercaseString] = value(name, NSString.class) ?: @"";
  for (NSString *name in @[ @"Duration", @"ElapsedTime", @"PlaybackRate" ]) {
    double number = [value(name, NSNumber.class) doubleValue];
    // JSON has no infinity, which is how some live streams give their length.
    if (isfinite(number)) source[[[name substringToIndex:1].lowercaseString stringByAppendingString:[name substringFromIndex:1]]] = @(number);
  }
  NSDate *time = value(@"Timestamp", NSDate.class);
  if (time) source[@"timestamp"] = @(time.timeIntervalSince1970);
  if ([value(@"IsExplicitTrack", NSNumber.class) boolValue]) source[@"isExplicit"] = @YES;
  if ([value(@"IsAlwaysLive", NSNumber.class) boolValue]) source[@"isLive"] = @YES;
  id shuffle = value(@"ShuffleMode", NSNumber.class);
  if (shuffle) source[@"shuffles"] = @([shuffle intValue] > 1);
  id repeat = value(@"RepeatMode", NSNumber.class), liked = value(@"IsLiked", NSNumber.class);
  if (repeat) source[@"repeatMode"] = repeat;
  if (liked) source[@"isLiked"] = @([liked boolValue]);
  if (artwork) source[@"artwork"] = artwork;
  if (commands.count) source[@"commands"] = commands;
  return source;
}

/// Changes when the picture does. Some apps give no identifier, so the song stands in.
static NSString *artworkName(NSString *key, NSDictionary *info) {
  if (![info[[kPrefix stringByAppendingString:@"ArtworkDataWidth"]] intValue] && !info[[kPrefix stringByAppendingString:@"ArtworkData"]] && !info[[kPrefix stringByAppendingString:@"ArtworkIdentifier"]]) return nil;
  NSMutableArray *parts = [NSMutableArray arrayWithObject:key];
  for (NSString *name in @[ @"ArtworkIdentifier", @"Title", @"Artist", @"Album" ]) [parts addObject:[info[[kPrefix stringByAppendingString:name]] description] ?: @""];
  return [NSString stringWithFormat:@"%lx", (unsigned long)[[parts componentsJoinedByString:@"\n"] hash]];
}

static void refresh(void);

static void finishRefresh(NSArray *order, NSDictionary *described, NSString *active) {
  NSMutableArray *sources = [NSMutableArray array];
  for (NSString *key in order) if (described[key]) [sources addObject:described[key]];
  NSMutableDictionary *message = [@{@"sources" : sources} mutableCopy];
  if (active) message[@"active"] = active;
  NSString *line = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:message options:NSJSONWritingSortedKeys error:nil] encoding:NSUTF8StringEncoding];
  if (line && ![line isEqualToString:lastLine]) {
    lastLine = line;
    writeLine(message);
  }
  isRefreshing = NO;
  if (needsRefresh) refresh();
}

/// Asks for a picture only when its name is new.
static void fetchArtwork(NSString *key, id client, NSString *name) {
  if (!name || [sentArtwork[key] isEqualToString:name]) return;
  sentArtwork[key] = name;
  getInfo(client, origin, YES, queue, ^(CFDictionaryRef full) {
    NSData *data = ((__bridge NSDictionary *)full)[[kPrefix stringByAppendingString:@"ArtworkData"]];
    NSData *picture = [data isKindOfClass:NSData.class] ? smallPicture(data) : nil;
    if (picture) writeLine(@{@"artwork" : name, @"data" : [picture base64EncodedStringWithOptions:0]});
    // Not there yet: ask again with the next change.
    else [sentArtwork removeObjectForKey:key];
  });
}

/// Runs on `queue`, one at a time. Changes that come meanwhile lead to one more run.
static void refresh(void) {
  if (isRefreshing) {
    needsRefresh = YES;
    return;
  }
  isRefreshing = YES;
  needsRefresh = NO;
  getClients(queue, ^(CFArrayRef list) {
    NSArray *found = [(__bridge NSArray *)list copy] ?: @[];
    NSMutableArray *order = [NSMutableArray array];
    NSMutableDictionary *described = [NSMutableDictionary dictionary];
    __block NSString *active = nil;
    [clients removeAllObjects];
    dispatch_group_t group = dispatch_group_create();
    for (id client in found) {
      NSString *key = idOf(client);
      if (clients[key]) continue;
      clients[key] = client;
      [order addObject:key];
      dispatch_group_enter(group);
      getState(client, origin, queue, ^(int state) {
        getInfo(client, origin, NO, queue, ^(CFDictionaryRef raw) {
          NSDictionary *info = (__bridge NSDictionary *)raw;
          if (!info.count) return dispatch_group_leave(group);
          getCommands(client, origin, queue, ^(CFArrayRef list) {
            NSMutableArray *commands = [NSMutableArray array];
            for (id command in (__bridge NSArray *)list) if (isEnabled(command)) [commands addObject:@(commandOf(command))];
            [commands sortUsingSelector:@selector(compare:)];
            NSString *name = artworkName(key, info);
            described[key] = describe(key, client, info, state == kPlaying, name, commands);
            fetchArtwork(key, client, name);
            dispatch_group_leave(group);
          });
        });
      });
    }
    dispatch_group_enter(group);
    getActive(queue, ^(id client) {
      if (client) active = idOf(client);
      dispatch_group_leave(group);
    });
    for (NSString *old in sentArtwork.allKeys) if (!clients[old]) [sentArtwork removeObjectForKey:old];
    __block BOOL isDone = NO;
    dispatch_group_notify(group, queue, ^{
      if (isDone) return;
      isDone = YES;
      finishRefresh(order, described, active);
    });
    // An app that never answers must not stop the others.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), queue, ^{
      if (isDone) return;
      isDone = YES;
      finishRefresh(order, described, active);
    });
  });
}

// MARK: Commands

/// The override outlives the process that set it, and only a process that has set one can
/// clear it. So Glance is told while it is on, and `recover` undoes one left by a helper
/// that was killed.
static BOOL isOverriding;

static void beginOverride(CFStringRef bundle) {
  isOverriding = YES;
  writeLine(@{@"override" : (__bridge NSString *)bundle});
  allowOverride(YES);
  overrideActive(bundle);
}

static void endOverride(void) {
  overrideActive(NULL);
  allowOverride(NO);
  isOverriding = NO;
  writeLine(@{@"override" : @""});
}

static void recover(const char *bundle) {
  if (!bundle || !*bundle || !allowOverride || !overrideActive) return;
  beginOverride((__bridge CFStringRef) @(bundle));
  usleep(200 * 1000);
  endOverride();
}

/// The only way out, so that an override never stays behind.
static void quit(void) {
  if (isOverriding) {
    endOverride();
    usleep(100 * 1000);
  }
  exit(0);
}

/// Waits until the app is the active one, or gives up after about half a second.
static void whenActive(NSString *key, int tries, void (^next)(BOOL)) {
  getActive(queue, ^(id client) {
    if (client && [idOf(client) isEqualToString:key]) return next(YES);
    if (tries <= 0) return next(NO);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_MSEC), queue, ^{ whenActive(key, tries - 1, next); });
  });
}

/// macOS hands every command to the app it considers active, even one that is addressed
/// to another app. So for another app, that app is made the active one for just this
/// moment. Without that it would be left alone: better nothing than the wrong player.
static void deliver(int command, NSDictionary *options, NSString *key, id client) {
  static BOOL isBusy;
  static NSMutableArray<dispatch_block_t> *waiting;
  if (!waiting) waiting = [NSMutableArray array];
  if (isBusy) {
    if (waiting.count < 8) [waiting addObject:^{ deliver(command, options, key, client); }];
    return;
  }
  isBusy = YES;
  void (^finish)(void) = ^{
    isBusy = NO;
    dispatch_block_t next = waiting.firstObject;
    if (!next) return;
    [waiting removeObjectAtIndex:0];
    next();
  };
  void (^send)(dispatch_block_t) = ^(dispatch_block_t after) {
    __block BOOL isDone = NO;
    dispatch_block_t once = ^{
      if (isDone) return;
      isDone = YES;
      after();
    };
    sendCommand(command, (__bridge CFDictionaryRef)options, origin, client, 0, queue, ^(int error, CFArrayRef answers) { once(); });
    // Some apps never answer.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 700 * NSEC_PER_MSEC), queue, once);
  };
  whenActive(key, 0, ^(BOOL isActive) {
    if (isActive) return send(finish);
    if (!allowOverride || !overrideActive) return finish();
    beginOverride(bundleOf(client));
    dispatch_block_t release = ^{
      endOverride();
      finish();
    };
    whenActive(key, 20, ^(BOOL worked) {
      if (worked) send(release);
      else release();
    });
  });
}

static void handle(NSData *line) {
  NSDictionary *order = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
  if (![order isKindOfClass:NSDictionary.class]) return;
  NSString *key = [order[@"source"] description];
  id client = key ? clients[key] : nil;
  if (!client) return;
  NSNumber *seek = order[@"seek"], *command = order[@"command"], *shuffle = order[@"shuffle"], *repeat = order[@"repeat"], *like = order[@"like"];
  if ([seek isKindOfClass:NSNumber.class]) deliver(kSeek, @{option("kMRMediaRemoteOptionPlaybackPosition") : seek}, key, client);
  // 1 is off, 3 is by song.
  else if ([shuffle isKindOfClass:NSNumber.class]) deliver(kSetShuffle, @{option("kMRMediaRemoteOptionShuffleMode") : shuffle.boolValue ? @3 : @1}, key, client);
  // 1 is off, 2 one song, 3 all.
  else if ([repeat isKindOfClass:NSNumber.class]) deliver(kSetRepeat, @{option("kMRMediaRemoteOptionRepeatMode") : repeat}, key, client);
  else if ([like isKindOfClass:NSNumber.class]) deliver(kLike, @{option("kMRMediaRemoteOptionIsNegative") : like.boolValue ? @NO : @YES}, key, client);
  else if ([command isKindOfClass:NSNumber.class]) deliver(command.intValue, nil, key, client);
}

static void listen(void) {
  static NSMutableData *buffer;
  buffer = [NSMutableData data];
  static dispatch_source_t input;
  input = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, queue);
  dispatch_source_set_event_handler(input, ^{
    char part[4096];
    ssize_t count = read(STDIN_FILENO, part, sizeof part);
    // Glance is gone.
    if (count <= 0) quit();
    [buffer appendBytes:part length:count];
    while (YES) {
      NSRange end = [buffer rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, buffer.length)];
      if (end.location == NSNotFound) break;
      handle([buffer subdataWithRange:NSMakeRange(0, end.location)]);
      [buffer replaceBytesInRange:NSMakeRange(0, end.location + 1) withBytes:NULL length:0];
    }
  });
  dispatch_activate(input);
}

/// Called from Perl. Doesn't return.
__attribute__((visibility("default"))) void glance_media(void) {
  @autoreleasepool {
    library = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    getClients = FUNCTION(MRMediaRemoteGetNowPlayingClients, GetClients);
    getInfo = FUNCTION(MRMediaRemoteGetNowPlayingInfoForClient, GetInfo);
    getState = FUNCTION(MRMediaRemoteGetPlaybackStateForClient, GetState);
    getCommands = FUNCTION(MRMediaRemoteGetSupportedCommandsForClient, GetCommands);
    commandOf = FUNCTION(MRMediaRemoteCommandInfoGetCommand, int (*)(id));
    isEnabled = FUNCTION(MRMediaRemoteCommandInfoGetEnabled, BOOL (*)(id));
    getActive = FUNCTION(MRMediaRemoteGetNowPlayingClient, GetClient);
    sendCommand = FUNCTION(MRMediaRemoteSendCommandToClient, SendCommand);
    bundleOf = FUNCTION(MRNowPlayingClientGetBundleIdentifier, ClientString);
    parentOf = FUNCTION(MRNowPlayingClientGetParentAppBundleIdentifier, ClientString);
    nameOf = FUNCTION(MRNowPlayingClientGetDisplayName, ClientString);
    processOf = FUNCTION(MRNowPlayingClientGetProcessIdentifier, ClientNumber);
    void *(*localOrigin)(void) = FUNCTION(MRMediaRemoteGetLocalOrigin, void *(*)(void));
    void (*subscribe)(dispatch_queue_t) = FUNCTION(MRMediaRemoteRegisterForNowPlayingNotifications, void (*)(dispatch_queue_t));
    if (!getClients || !getInfo || !getState || !getCommands || !commandOf || !isEnabled || !getActive || !sendCommand || !bundleOf || !parentOf || !nameOf || !processOf || !localOrigin || !subscribe) exit(78);

    // Only for commands to an app in the background, so nothing else depends on them.
    allowOverride = FUNCTION(MRMediaRemoteSetNowPlayingApplicationOverrideEnabled, void (*)(BOOL));
    overrideActive = FUNCTION(MRMediaRemoteSetOverriddenNowPlayingApplication, void (*)(CFStringRef));

    queue = dispatch_queue_create("dev.glance.media", DISPATCH_QUEUE_SERIAL);
    origin = localOrigin();
    clients = [NSMutableDictionary dictionary];
    sentArtwork = [NSMutableDictionary dictionary];
    subscribe(queue);
    for (NSString *name in @[
           @"kMRMediaRemoteNowPlayingInfoDidChangeNotification", @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
           @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification", @"kMRMediaRemotePlayerIsPlayingDidChangeNotification",
           @"kMRMediaRemotePlayerNowPlayingInfoDidChangeNotification", @"kMRMediaRemotePlayerPlaybackStateDidChangeNotification",
           @"kMRMediaRemotePlayerSupportedCommandsDidChangeNotification"
         ]) {
      CFStringRef *actual = dlsym(library, name.UTF8String);
      [NSNotificationCenter.defaultCenter addObserverForName:actual ? (__bridge NSString *)*actual : name object:nil queue:nil usingBlock:^(NSNotification *note) {
        static dispatch_source_t pending;
        dispatch_async(queue, ^{
          // One change arrives as several notifications.
          if (!pending) {
            pending = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
            dispatch_source_set_event_handler(pending, ^{ refresh(); });
            dispatch_activate(pending);
          }
          dispatch_source_set_timer(pending, dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_MSEC), DISPATCH_TIME_FOREVER, 5 * NSEC_PER_MSEC);
        });
      }];
    }
    signal(SIGTERM, SIG_IGN);
    static dispatch_source_t ending;
    ending = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, queue);
    dispatch_source_set_event_handler(ending, ^{ quit(); });
    dispatch_activate(ending);
    dispatch_async(queue, ^{
      recover(getenv("GLANCE_RECOVER"));
      refresh();
      listen();
    });
  }
  CFRunLoopRun();
}
