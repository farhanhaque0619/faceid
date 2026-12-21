# Glance

Glance unlocks your Mac with the webcam. When the lock screen appears, the notch
opens, Glance looks for your face, and if it recognizes you and sees signs of a
live person, it types your password for you. If it isn't sure, it does nothing,
and Touch ID and the password field work as always.

![The notch while looking, waiting for a blink, unlocked and refused, in both styles, with and without a notch](docs/images/notch-states.png)

> **This is a convenience, not a security upgrade.** A webcam sees a flat picture
> and has no depth sensor, so this is not comparable to Face ID. A good video of
> you may fool it. It also keeps a copy of your Mac password, encrypted, so that it
> can type it. If that trade-off is wrong for your Mac, don't use it.

**[Download Glance](https://github.com/farhanhaque0619/glance-releases/releases/latest/download/Glance.dmg)**
for macOS 15 or later. [How to open it the first time](#install).

- [What it does](#what-it-does)
- [Install](#install)
- [Build and run](#build-and-run)
- [How an unlock works](#how-an-unlock-works)
- [Threat model](#threat-model)
- [What is stored, and how to remove it](#what-is-stored-and-how-to-remove-it)
- [Permissions](#permissions)
- [Showing the notch on the lock screen](#showing-the-notch-on-the-lock-screen)
- [Cost](#cost)
- [The recognition model](#the-recognition-model)
- [Code layout](#code-layout)
- [Releases](#releases)
- [Distribution with a Developer ID](#distribution-with-a-developer-id)
- [Known limits](#known-limits)

## What it does

- Scans when the Mac wakes, when you press Space at the lock screen, or (off by
  default) as soon as it locks. Hover the notch to try again.
- Recognizes several identities: other people, or you with glasses or a beard.
- Checks for life with five cues. Two can refuse (screen glare, a device frame
  around the face) and three can confirm (3D shape, nose parallax, a blink).
- Keeps your password and face data under a key that needs Touch ID or your Mac
  password. The session locks itself after a period you choose.
- Can be limited to trusted places by Wi-Fi name or location.
- Lights the edges of the screen when the room is too dark for the camera.
- Lines up with [Alcove](https://tryalcove.com)'s wider notch, if you use that app.
- **Dynamic Island** (off until you turn it on): the notch shows volume, brightness,
  keyboard light and battery in place of the macOS displays, and opens by hover or swipe
  to a page with the date, the time and the batteries of your Mac, AirPods, Magic
  accessories and iPhone, to one with sliders and switches to keep the Mac awake and mute
  the microphone, and to a timer that can also run focus sessions with breaks. A red
  microphone beside the notch reminds you that you are muted. AirPods show up in 3D
  when they connect. Control-Option-Command with N, F or M opens the notch, the
  full-screen player or mutes the microphone, and you can choose others.
- **Now Playing** in the same notch: the cover and a waveform while something plays, and a
  player as the middle page. It follows whatever starts playing in any app, and
  goes back to a default source you choose. Two fingers sideways change the song, three
  change the page. Right-click the notch for a full-screen player, which can also come up by
  itself as a screen saver. The music can also show on the lock screen. What is still missing: see [docs/ALCOVE-CHECKLIST.md](docs/ALCOVE-CHECKLIST.md).
- Updates itself when you press a button, or automatically if you turn that on, and
  installs only what is signed.
- Works with the lid closed and an external camera, on Macs with and without a
  notch, on Apple silicon and Intel, from macOS 15.

## Install

The code lives here. The downloads are in a public repository of their own,
[glance-releases](https://github.com/farhanhaque0619/glance-releases), so that anyone
with the link can get the app.

1. Open `Glance.dmg` and drag Glance to Applications.
2. Open Glance. macOS says it can't check the app, because Glance isn't notarized by
   Apple (that takes a paid developer account). Choose *Done*.
3. Go to *System Settings > Privacy & Security*, scroll down and choose *Open Anyway*.

This is needed once. Later versions come through *Settings > About > Check for
Updates*, or the same item in the menu bar.

## Build and run

With Xcode 26 or later: open `Glance.xcodeproj` and run.

Without Xcode, the Command Line Tools are enough:

```bash
./scripts/build-app.sh            # build/Glance.app for this Mac
./scripts/test.sh                 # unit tests
./scripts/unlock-check.sh         # the unlock rules against a simulated Mac
./scripts/update-check.sh         # the updater against damaged and forged versions
./scripts/island-check.sh         # clicks, permissions, hangs and idle cost of the island
./scripts/media-check.sh          # Now Playing with two silent stand-in players
./scripts/island-shots.sh         # every island state and movement, in build/island
./scripts/pipeline-check.sh       # camera-to-verdict check on synthetic heads
./scripts/snapshots.sh            # every screen as a PNG, in build/snapshots
```

Move `Glance.app` to Applications before you set it up, then open it. It lives in
the menu bar and guides you through permissions, face capture and password.

<img src="docs/images/setup.png" width="420" alt="The first setup screen, which explains the security trade-off and asks you to accept it">

**Keep one signature.** macOS ties Accessibility permission to the app's code
signature. The default ad-hoc signature changes with every build, so after a
rebuild you have to remove Glance from the Accessibility list and add it again.
Builds from `./scripts/release.sh` are all signed with one self-signed certificate,
so they count as the same app and keep their permissions.

## How an unlock works

1. **Trigger.** macOS reports a wake or lock, or Space is pressed. Glance asks the
   window server whether the screen is really locked. Notifications only prompt
   that question, because any process can send them.
2. **Ready?** Session authorized, permissions present, not paused, not cooling
   down, at a trusted place if that is on. If not, the camera stays off.
3. **Scan.** Each frame goes through Vision face detection, alignment to the
   112x112 ArcFace template, a 512-number embedding from Core ML, and the liveness
   measurements. Frames are dropped from memory as soon as they are measured.
4. **Verdict.** The same enabled identity must match on several frames in a row.
   In Heavy mode there must also be proof of life. The camera turns off in the same
   step that produces the verdict.
5. **Gates.** Every condition is read again, at that moment. Only if all hold is
   a *permit* issued. It is valid for a moment, can't be copied, and is used up by
   the only function in the app that can type.
6. **Type once.** The password is decrypted, sent as Unicode text directly to this
   session's `loginwindow` process, and wiped. The process is recognized by its file
   on the sealed system volume, not by its name. The lock is checked again before
   every key. Sending to that one process means the password can't land in another
   app even if Touch ID unlocks the Mac halfway through.
7. **Judge.** If the Mac doesn't unlock within 4 seconds, Glance assumes the stored
   password is out of date. It stops using it and asks for the new one after you
   have unlocked the Mac yourself. If the Mac does unlock, that may have been Touch
   ID after a wrong password, so Glance asks macOS once whether the password it
   typed was right, and doesn't use it again until it knows.

One lock screen gets one attempt. Nothing is ever retried.

Glance doesn't touch the login process. It has no PAM module, no authorization
plug-in and no helper tool, so the worst a bug or crash can do is nothing.

### Strictness

Similarity is the cosine between embeddings, blended from the closest enrolled
samples and the average. The default threshold is 0.63. *Security > Match
strictness* explains in words what moving it does.

| Liveness | Refuses on | Needs | 
| --- | --- | --- |
| Off | nothing | a match. A photo of you will unlock the Mac |
| Light | glare or a device frame | a match |
| Heavy (default) | glare or a device frame | a match, and a blink or small head turn |

To see the numbers live, click the icon under *Settings > About* five times. Face
Lab shows similarity, every cue and its threshold, and frame quality. Its sliders
affect only that window.

## Threat model

**What it aims to stop**

- Someone else sitting down at your Mac: they don't match.
- A printed photo, or a photo on a phone or tablet held up to the camera: the
  device and glare cues refuse it in most cases, and in Heavy mode a still picture
  gives no proof of life.
- Someone copying Glance's files: they hold AES-GCM ciphertext. The key needs this
  Mac's hardware and your Touch ID or password.
- A password landing in the wrong app, being typed again after it failed, or being
  typed while you type.
- A faked "screen locked" message from another program: the window server is asked.

**What it does not stop**

- **A good video of you**, on a large bright screen with its edges out of view. It
  can blink and turn. This is the main weakness, and software alone can't fix it
  with one ordinary camera.
- A mask or a look-alike, especially a twin.
- Someone holding the Mac in front of you while you are awake.
- Software running as you or as root while the session is authorized. It could read
  Glance's memory or settings. It could also wait for you to type your password.
- In a locally signed build, such software could also swap `session-key.sealed` for a
  key it knows. The next password you enter would then be readable to it. Builds with
  the Keychain store aren't exposed to this: they never read that file.
- Another app with Accessibility permission that watches the keys you type.
- A stranger at home if you use trusted places. A Wi-Fi name is easy to copy, so
  that feature narrows where Glance works; it isn't proof of where you are.

**Updates.** Glance replaces itself only with a version that passes all of this: the
update file is signed with the publisher's Ed25519 key, the download has the size and
SHA-256 that file names, and the app inside has the right identifier, the announced
version, an intact code signature and the same certificate as the installed copy. Older
versions are refused. So taking over the download server or the GitHub account isn't
enough to push a fake update. Two things are out of reach: someone who controls the
server can hide that a new version exists, and someone who steals the publisher's keys
*and* can publish downloads can ship anything. The first download, by hand, has
only https and GitHub to vouch for it.

Automatic updates, off until you turn them on, pass the same checks. Reopening Glance ends
the Touch ID session, and with it face unlock until you authorize again. So an update waits
until there is no session to lose: at the start of Glance, or once the session has ended. After
a day it installs shortly after you unlock the Mac, when you are there to answer. It never
installs at the lock screen.

**Choices that follow from this**

- The session locks after 12 hours without use by default, and at every restart.
- Five failed scans pause Glance for 5 minutes. Nobody being in view isn't a failure.
  Cutting a scan short after a face was recognized is.
- The password is checked with Open Directory before it is stored, and once after
  each unlock that followed Glance typing it.
- macOS doesn't tell apps which field has the keyboard focus at the lock screen. So
  "only into the password field" means: the window server says this session is locked
  and in front, and the keys go only to the real `loginwindow`. Glance can't see the
  field itself.
- `LAContext` and the key store both demand you are present. Skipping the first
  only makes the second refuse.

**Memory.** The password is held in a buffer that is locked out of swap and
overwritten after use. Swift and macOS set limits: the secure text field, Open
Directory and `CGEvent` each hold a short-lived copy that Glance can't overwrite.

## What is stored, and how to remove it

Everything is in `~/Library/Application Support/dev.glance.mac`, readable only by you:

| File | Content |
| --- | --- |
| `password.sealed` | Your Mac password, AES-256-GCM |
| `identities.sealed` | Names and embeddings, AES-256-GCM. No pictures |
| `session-key.sealed` | Local builds only: the key, wrapped by the Secure Enclave |
| `history.json` | Times and results of the last 300 events |

Settings are in `~/Library/Preferences/dev.glance.mac.plist`.

**The key** is 256 bits and random. In a build signed with a Developer ID and a
provisioning profile it is a Keychain item that requires user presence. macOS
doesn't allow such items for locally signed apps, so those builds encrypt the key
to a Secure Enclave key that requires user presence instead. *Security >
Encryption key* shows which one is in use. On a Mac without a Secure Enclave, a
locally signed build refuses to store anything rather than storing it unprotected.
The two kinds of build don't share a key. After switching, choose *Erase All Data*
and set Glance up again.

**To remove Glance:** choose *Security > Erase All Data*, quit, and drag the app to
the Trash. If you skip the first step, face unlock is just as gone, and what
remains is ciphertext that nothing can open without you. There are no login hooks to
clean up because there never were any. You can also remove Glance from the lists in
*System Settings > Privacy & Security*.

## Permissions

| Permission | Why | Without it |
| --- | --- | --- |
| Camera | To see your face, only during a scan or a preview you opened | No face unlock |
| Accessibility | To type at the lock screen, and to answer the volume and brightness keys when Dynamic Island is on | No face unlock, and the keys stay with macOS |
| Automation of Spotify or Music | Only for the player's left button (shuffle, repeat or favorite), which these two offer to scripts alone. macOS asks when you first press it | That button does nothing |
| Location | Only for trusted places; macOS counts Wi-Fi names as location | Trusted places refuses to unlock |

**Network:** none, until you press *Check for Updates* or turn on the daily check or
automatic updates, which are off by default. A check downloads one small file from GitHub,
without cookies or identifiers. If there is a new version, it is downloaded when you press
*Update and Reopen*, or by itself with automatic updates. GitHub sees your IP address, as with any download. Copies you build
yourself have no update address and never connect.

## Showing the notch on the lock screen

No public API lets an app draw above the lock screen. Glance uses private
`SkyLight` functions to put its window in a window-server space at the level that
Notification Center uses there, the method of SkyLightWindow and of the original
Glance.

- It is undocumented, so a macOS update can break it, and it rules out the Mac App Store.
- It only affects drawing. If the functions are missing, the notch isn't visible on
  the lock screen and unlocking still works.
- At the login window after a restart no user apps are running, so there is no face
  unlock there.

One more private function, in `login.framework`, locks the screen for the "Lock
Screen and Try It" button. Without it, the display is put to sleep instead.

![The Dynamic Island: closed, volume, mute, brightness, keyboard light, charging, both pages and face unlock, in two sets of options](docs/images/island-states.png)

![The full-screen player: a cover on a moving background made of its colors](docs/images/full-screen.jpg)

![AirPods Pro, AirPods, AirPods Max and Beats Studio connecting, with their battery](docs/images/models.png)

![Now Playing: a new song, beside the notch, paused, a long name, the player playing and paused, with and without a notch](docs/images/now-playing.png)

**Private functions of the Dynamic Island.** Each sits behind one small type. If macOS
drops one, that feature goes and the rest stays.

| What | For | If it disappears |
| --- | --- | --- |
| `DisplayServices` | Display brightness | The brightness keys go back to macOS |
| `KeyboardBrightnessClient` | Keyboard light | No keyboard slider or display |
| `SLSCopyManagedDisplaySpaces` | Noticing full-screen apps | The notch stays visible in full screen |
| `CAFilter` | Blur while pages open | They fade without a blur |
| `IOPSCopyPowerSourcesByType` | Batteries of AirPods and accessories | They are missing from the date page |
| `SFRemoteHotspotSession` | Rough battery of an iPhone nearby | It is missing from the date page |
| `MobileDevice` | Exact battery of an iPhone or iPad that trusts this Mac | The rough level, if there is one |
| Fields of swipe events | Turning pages with three fingers | Three fingers switch desktops again. The dots still turn pages |
| `MediaRemote` | What is playing, and play, pause, skip and seek | No Now Playing. Settings says so |

**Now Playing.** Since macOS 15.4, `MediaRemote` answers only processes of macOS itself.
So Glance starts the Perl that comes with macOS and has it load a small library,
`MediaHelper/MediaHelper.m`. It reports changes as they happen, in about 0.1 s, and takes
about 0.04% of one core and 6 MB while something plays. It ends with Glance, and sends
nothing off the Mac. The waveform is made up; Glance never listens to your sound.

macOS gives every command to the app it considers active, even one meant for another. To
pause a player in the background, the helper makes that player the active one for a
fraction of a second and then puts macOS's own choice back. If the helper were killed in just that moment,
the next one repairs it. `media-check.sh` tries exactly that.

**The keys.** With Dynamic Island on, an event tap receives the volume, brightness and
keyboard light keys before macOS. It asks for that kind of event only, so what you type
never passes through it. It runs apart from the rest of the app, stops when the
permission is taken away, and gives up after three stalls rather than risk your keyboard.

**Three fingers.** macOS switches desktops with a sideways swipe of three fingers and has no
way for an app to borrow it. So while the notch is open, and only then, a second event
tap takes that swipe out. It sees trackpad gestures, not keys or clicks, and lets
swipes up and down through to Mission Control.

**Other devices' batteries** are read when the notch opens, without a permission, an account
or the internet. An iPhone or cellular iPad comes from the list behind Personal Hotspot in the
Wi-Fi menu. macOS passes its level on in only four steps, 20, 50, 75 and 100, so Glance
writes "~50%". An iPad without cellular and an Apple Watch aren't in that list. Glance
only looks at it, and never turns a hotspot on.

An iPhone or iPad that is connected by cable and trusts the Mac gives its exact level, the
way Finder reads it. The same works over Wi-Fi with *Show this iPhone when on Wi-Fi* turned
on in Finder. Glance reads the level, name and model, changes nothing, and never asks a device to
trust the Mac. For low battery warnings it also looks every 15 minutes.

**The player on the lock screen** is a small window of its own. It can't take the
keyboard, is no larger than its card, stays away from the password field, and offers play, skip
and the position. The thread that removes a hanging notch removes it too. Anyone at
the Mac can see the song and use the buttons, and there is a switch for that in Settings.

**Keyboard shortcuts** use the system's hot key registration, so Glance sees those three
combinations and no other key, without a permission. Only combinations with Control,
Command and Option or Shift are allowed, none that macOS has on its list, and none with
Control and Option while VoiceOver runs.

**The screen saver** asks macOS how long ago the last key or movement was, not what it was,
and checks once at the time it would be due. It doesn't open while another app keeps the
display on, as video players, calls and presentations do. A full-screen app alone doesn't
keep it away.

**The muted microphone** is a setting of the device, read and changed through CoreAudio
without a permission. Glance never listens to it. It sees whether an app is using the
microphone, to show the reminder over a full-screen call.

**The turning headphones** are 72 small frames each in `Glance/Resources/Headphones`, made
with ChatGPT for this project from a description, and cut from its videos by
`scripts/make-headphones.sh`. They are played like a flip book, so nothing is drawn while
they turn.

**If Glance hangs at the lock screen,** a separate thread notices within about 8 seconds
and ends it, and macOS removes its window. Its windows can't take the keyboard at any
time, and clicks beside the notch go to whatever is there.

**Next to Alcove.** While Alcove or another notch app runs, the Dynamic Island stays off by
itself and only face unlock uses the notch. Alcove covers the notch with a wider one while the Mac is locked.
*Settings > Camera & Display > Width > Match Alcove* gives Glance the same width, so it
opens straight down from Alcove's edges. The sizes (294 x 38 points on a 220 x 38 point
notch) were measured from a screenshot of Alcove 1.7.11, which draws in front of Glance.
A later version of Alcove may use others; they are in `IslandView.swift`.

## Cost

Measured on a MacBook Pro with M3 Pro, macOS 27.0.1, release build:

| | |
| --- | --- |
| Idle, menu bar only | 0.001–0.006% of one core, 1–3 wakeups in 30 s. An empty menu bar app measured alongside it: the same wakeups |
| Memory while idle | about 20 MB with the model loaded |
| One full camera frame (720p) | 17 ms, of which 13.5 ms CPU |
| A running scan | about a third of one core at 24 fps, plus the camera. Nothing after it ends |
| Notch animation | 1.4–1.8 ms per frame to draw, offscreen. 120 Hz allows 8.3 ms |

**Where an unlock's time goes**, from the system log of four real unlocks with an
earlier version, on the same Mac:

| | |
| --- | --- |
| Camera hardware powering on | 1.0 s |
| Camera stream starting | 0.2 s |
| First picture to decision | 0.3 s |
| Typing | 0.1 s |
| macOS checking the password | 0.2 s |

The camera is over half of it, and only leaving it on all the time would avoid that.
So Glance starts it the moment the Mac wakes and loads the face models meanwhile.
Nothing waits for an animation. To see the times of your own unlocks:

```bash
/usr/bin/log show --last 1h --predicate 'subsystem == "dev.glance.mac" AND eventMessage BEGINSWITH "timing"' --style compact
```

Glance waits for notifications. The one exception is the Space trigger: recent
macOS versions hide key events at the lock screen, so while the lock screen is *lit*
Glance checks ten times a second how long ago a key was pressed. Turn that trigger
off and nothing polls at all.

The animation is made of Core Animation springs that the render server runs, so a
busy app can't make it stutter. New springs add to the ones already running, which
keeps position and speed continuous when a state changes midway. Fades and the ring
restart from the visible value instead. They ask for 120 Hz, but macOS decides: a
60 Hz display, Low Power Mode or a hot Mac run them slower. With Reduce Motion on,
things fade and don't travel.

## The recognition model

`ArcFace.mlpackage` is InsightFace's `w600k_mbf`: MobileFaceNet, 512 outputs,
trained on WebFace600K, 112x112 RGB input. Scaling to -1…1 is built into the
converted model. Vision landmarks (eyes, nose, mouth corners) are fitted to the
standard ArcFace template with rotation, scale and shift.

**License: the pretrained weights are for non-commercial research use only**, even
though the code around them is MIT. Replace the model before any commercial use.

### Replacing the model

1. Convert yours with `coremltools`, with an image input named `input_image`
   (112x112, RGB) and an output named `embedding`. Put the scaling into the image
   type, for example `ct.ImageType(name="input_image", shape=(1, 3, 112, 112),
   scale=1/127.5, bias=[-1, -1, -1], color_layout=ct.colorlayout.RGB)`.
2. Replace `Glance/Resources/Models/ArcFace.mlpackage`.
3. Change `ArcFaceEmbedder.currentModelID`. Faces made with another model are then
   marked for re-capture and never compared. If the output isn't 512 numbers,
   change `Embedding.dimension` too. For a different input, write another type that
   conforms to `FaceEmbedder`.
4. Find a new threshold with Face Lab. 0.63 is only right for this model.

## Code layout

```
Packages/GlanceCore   Every decision, with no camera, UI or Keychain: matching,
                      liveness, gates, session, cooldown, encryption. Unit-tested.
Glance/Capture        Camera session, device choice
Glance/Recognition    Vision, alignment, Core ML, one scan from start to verdict
Glance/Unlock         Lock state, the coordinator, the only code that types
Glance/Vault          Key stores, session, identities, password check
Glance/Notch          Springs, the island, its pages, the lock screen space
Glance/Media          What is playing: the helper's other end, covers, the waveform
MediaHelper           The library that Perl loads
Glance/Island         Keys, swipes, sound, brightness, batteries, full screen, the watchdog
Glance/EdgeLight      The light around the screen
Glance/Places         Wi-Fi and location
Glance/Onboarding, Settings, FaceLab, App
Tools, scripts        Builds, synthetic test heads, screenshots, packaging
```

Good places to start: `UnlockGate.swift` (the rules), `UnlockCoordinator.swift`
(when things happen) and `PasswordTyper.swift`.

Before a release, go through [docs/QA-CHECKLIST.md](docs/QA-CHECKLIST.md). It covers
what can't be automated: a real lock screen, real faces and real attempts to fool it.

## Releases

Releases need no Apple account. Once, make the keys:

```bash
./scripts/make-keys.sh
```

They go to `~/Library/Application Support/Glance Release Keys`, outside the project: a
self-signed certificate in its own keychain, and the update key. Keep a private backup.
Without them, installed copies can't be updated any more. Put the public key it prints
in `Packaging/release.conf`.

For each release, raise `MARKETING_VERSION` in the Xcode project, go through the QA
checklist, write a few lines of notes, and:

```bash
./scripts/release.sh --publish notes.md
```

That builds a universal app, the disk image for people, the zip and signed
`update.json` for installed copies, and puts them on GitHub. Leave out `--publish` to
only build.

## Distribution with a Developer ID

This removes the macOS warning at the first start. You need a paid Apple Developer account, a *Developer ID Application* certificate
and, for the Keychain key store, a Developer ID provisioning profile for your bundle
identifier with Keychain Sharing.

```bash
xcrun notarytool store-credentials glance-notary
```

```bash
ARCHS="arm64 x86_64" BUNDLE_ID=com.example.glance VERSION=1.0.0 SIGN_IDENTITY="Developer ID Application: Example (TEAMID)" PROVISIONING_PROFILE=glance.provisionprofile ./scripts/build-app.sh
```

```bash
SIGN_IDENTITY="Developer ID Application: Example (TEAMID)" ./scripts/make-dmg.sh && ./scripts/notarize.sh
```

In Xcode, set your team and change *Code Signing Entitlements* to
`Glance/Glance.entitlements` to get the Keychain store.

`Packaging/glance.rb` is a Homebrew cask template for your own tap.

Copies signed with the self-signed certificate refuse an update signed with another
one. People have to install the first Developer ID version by hand.

## Known limits

- Heavy mode waits for a blink or a small turn. If you sit perfectly still it takes
  longer than a second, or times out.
- iPhone cameras (Continuity) don't work while the Mac is locked.
- A password with control characters can't be typed. Setup refuses it.
- If you lock the Mac yourself while the *When the screen locks* trigger is on and
  you are facing it, it unlocks again at once.
- Fast user switching: each user runs their own copy, and a copy does nothing while
  its session isn't in front.

## Credits

Based on the idea and design of [Glance](https://github.com/jonnyoo/glance) by
Jonathan Zhou (MIT). This is a separate implementation that reuses some of its
techniques; files that do say so at the top. Lock screen display adapted from
[SkyLightWindow](https://github.com/Lakr233/SkyLightWindow) by Lakr233 (MIT). See
[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
