# Manual QA checklist

Unit tests, the simulated Mac (`unlock-check.sh`) and the synthetic pipeline check can't cover a real lock screen, a real
face or a real attempt to fool the camera. Go through this list on at least one Mac
with a notch and one without, before every release. Write down the Mac, the macOS
version and the result.

**Safety net:** know your Mac password and have Touch ID or a second admin account
at hand. Glance can't lock you out, and this list checks that claim too.

Set up one identity, Heavy liveness and the default threshold unless a step says otherwise.

## Setup

- [ ] First launch shows the disclaimer. *Continue* stays disabled until it is accepted.
- [ ] Both permissions turn to *Allowed* when you come back from System Settings, without a relaunch.
- [ ] The camera light goes on at the camera step and off when leaving it.
- [ ] Capture fills all nine angles. Covering the lens, standing far away, a dark room and a second person each give a fitting hint.
- [ ] Locking the Mac during capture turns the camera off. After unlocking, *Try Again* works.
- [ ] A wrong Mac password is refused and not stored. After three, setup asks you to wait a minute.
- [ ] *Lock Screen and Try It* locks the Mac and unlocks it again.

## Unlocking

- [ ] Wake from sleep, look and blink: unlocked. Note the time from the first camera frame. Target: about a second.
- [ ] Tap a key several times to wake the Mac: the scan still runs.
- [ ] After a few unlocks, compare the timing lines in the log (command in the README) with the table there.
- [ ] Space at the lock screen starts a scan. No extra character is left in the password field.
- [ ] Hovering the notch starts a scan after one that failed.
- [ ] Nobody in view: the scan ends by itself, the notch closes, and it isn't counted as a failure.
- [ ] Touch ID in the middle of a scan: the Mac unlocks, the camera goes off, nothing is typed. Have an empty TextEdit window open behind the lock screen; it stays empty.
- [ ] Typing your password by hand during a scan: the scan gives way and your typing isn't disturbed.
- [ ] A password with accents and symbols types correctly, also with a non-US keyboard layout.
- [ ] Test Scan from the menu bar shows the result and types nothing.

## Trying to fool it

Try each for a minute. Write down every unlock, not only the final state.

- [ ] **Another person:** never unlocks. Try at least five people, including relatives if you can.
- [ ] **Printed photo**, flat and bent, moved and tilted: refused. Expected: "That looks like a photo or screen" or no proof of life.
- [ ] **Photo on a phone and on a tablet**, at several distances: refused.
- [ ] **Video of you blinking and turning, on a phone with its edges visible:** usually refused by the device frame.
- [ ] **The same video filling a large, bright, glare-free screen with no edges in view: expect this to succeed at least sometimes.** That is the known weakness stated in the app and the README. If it fails every time, don't change that statement.
- [ ] **Heavy with a motionless face cut from a photo, no edges:** must not unlock.
- [ ] **Light** with the same: may unlock. The setting says so.
- [ ] Five refused scans start the pause. Touch ID and password still work during it.

## Conditions

- [ ] Dark room: the edge light comes on, the scan succeeds, the light goes off afterwards.
- [ ] Strong light from behind.
- [ ] Glasses, also with reflections of the display. A live person must not be refused for glare. Enroll a second identity if matching suffers.
- [ ] Hat, scarf, hand over the mouth: refused or unrecognized is fine. Unlocking someone else isn't.
- [ ] Face partly out of the picture.
- [ ] External webcam chosen in Settings. Unplug it during a scan: the scan ends cleanly, the next one uses another camera.
- [ ] Lid closed with an external display and webcam.
- [ ] A Mac without a notch shows the pill, on the right display with several connected.

## Failures that must stay harmless

- [ ] **Wrong password stored.** Change your Mac password in System Settings, then lock. Glance types the old one *once*, stops, and asks for the new one after you unlock. Lock again before entering it: nothing is typed.
- [ ] **The same, but use Touch ID within two seconds of the failed attempt.** Glance still asks for the new password, and the history doesn't say *Unlocked*.
- [ ] Unlock with your face and start typing at once in an app: no message about a wrong password.
- [ ] **Session expired at the lock screen.** Set the shortest lock time and wait: the scan is refused, hovering shows why, and nothing is typed.
- [ ] **Accessibility revoked** while running: no typing, the menu bar icon shows a problem.
- [ ] **Camera revoked** while running: same.
- [ ] Force-quit Glance at the lock screen during a scan: the lock screen behaves as if Glance weren't installed.
- [ ] Damage `identities.sealed` or `password.sealed` (append a byte): a clear message in Settings, face unlock off, login unaffected.
- [ ] Sleep in the middle of a scan, then wake: one new scan, no stuck notch, no camera light left on.
- [ ] Fast user switching to another account and back, from an unlocked and from a locked session: the camera stays off in the other account, and nothing is typed into its login.
- [ ] Hold Command, Option or Shift during an unlock: the password is still typed correctly.
- [ ] Open face capture right after the first launch and lock at once: the camera light is off at the lock screen.
- [ ] Trusted places on, somewhere else: the camera stays off.

## Privacy

- [ ] The camera light is on only during scans and open previews.
- [ ] `~/Library/Application Support/dev.glance.mac` has only the files listed in the README, and no pictures appear in `~/Library/Caches` or `$TMPDIR`.
- [ ] With the daily check off and the button not pressed, no connections: check with `nettop` or a firewall for an hour.
- [ ] *Erase All Data* removes that folder and returns to setup.
- [ ] Drag the app to the Trash and restart: login is normal, nothing is left running.

## Dynamic Island

Quit Alcove first, then turn on *Settings > Notch > Dynamic Island*.

- [ ] Volume up, down and mute: the notch answers at once, no macOS display appears, and the sound really changes. Same for brightness.
- [ ] Hold volume up at 100%: the notch stretches to the right and springs back. Hold it down at 0: to the left.
- [ ] Option and Shift with a key: small steps. Option alone: System Settings opens, as without Glance.
- [ ] AirPods connected: their symbol shows. A monitor without volume control: macOS answers the keys.
- [ ] Hover: it opens, and closes shortly after leaving. Drag a slider out of the island: it stays open until you let go.
- [ ] Swipe down, sideways, up. One swipe does one thing. A mouse wheel does nothing.
- [ ] Click menu bar items right beside the notch, closed and during a volume change.
- [ ] Plug in and unplug the charger. Turn Low Power Mode on and off.
- [ ] A full-screen app: the notch hides, the volume keys still answer. Mission Control: it hides.
- [ ] Take Accessibility away while it runs, with a second keyboard or Screen Sharing ready: typing and the pointer keep working, and Settings says what is missing.
- [ ] Lock and unlock with a page open, with a volume change showing, and by face: only the face shows on the lock screen, and the plain notch is back afterwards.
- [ ] Start Alcove again: Glance's island goes away by itself. Quit it: it comes back.
- [ ] Play a song in Spotify: cover and waveform beside the notch, its name below for a moment. Hover: the player opens, the date page is to its left, the sliders to its right.
- [ ] Play, pause, skip, drag the bar. Each does what it says, in the right app.
- [ ] With Spotify playing, start a video in a browser: the notch changes to the video. Pause it: back to Spotify.
- [ ] Choose a default source in Settings and by right-clicking the notch. With nothing playing, that app shows.
- [ ] Shuffle with Spotify: macOS asks once, then it works.
- [ ] The speaker button lists the outputs, and choosing one switches the sound. The island stays open meanwhile.
- [ ] Two fingers sideways, on the player and on the closed notch: next and previous song, and the cover moves the same way. Swipe up on the closed notch: the song goes away until the next one.
- [ ] Three fingers sideways on the open notch: the page turns with your fingers and the desktop stays. Right after closing it, and anywhere else, three fingers switch desktops as before. Up still opens Mission Control. Same after a cancelled swipe.
- [ ] The same with *System Settings > Trackpad > More Gestures* set to four fingers, and off.
- [ ] The dots turn pages by a click.
- [ ] Date page: levels match the ones in Control Center. An iPhone nearby shows within a second and goes when it is switched off. Without any device the page is shorter.
- [ ] Lock the Mac while music plays: the card shows below the clock and away from the password field, its buttons work, and typing still goes to the password field, also right after a click on the card. Unlock by face, by Touch ID and by typing: each works, and the card is gone at once.
- [ ] The same with a second display, with the display asleep and awake again, and with the song ending meanwhile.
- [ ] Right-click the notch, closed and open: *Full Screen Player* opens it. Escape, the cross and locking close it. Space and the arrow keys work. Without a move of the pointer, only the cover and the names stay.
- [ ] Pause and play: the cover steps back and comes forward, in the notch, on the page, in full screen and on the lock screen.
- [ ] Skip by swipe and by arrow key: the button looks pressed. The left button as shuffle, repeat and favorite, with Spotify and with Music.
- [ ] Take AirPods out of the case: they turn in the notch and show their battery, every time and only once. Putting them back shows nothing. With one in the case, the date page still lists them once. Again with *Symbols*. A device at 20% or less gives one warning.
- [ ] iPhone by cable: its exact level. Without the cable: a rough one with "~".
- [ ] Timer: start, add time, pause, let it end with a full-screen app in front, with the Mac locked, and across a restart of Glance. It rings, and a click, a swipe up or the page end it.
- [ ] Mute the microphone: a red microphone shows beside the notch, also next to a song and a timer. In a full-screen call it shows, in a full-screen film it doesn't. Muting in the call app alone doesn't count, as that isn't the device.
- [ ] Focus: change the times on the page and in Settings, start it, skip to the break and back, let a part end with the Mac awake and asleep. Green while resting, orange while working.
- [ ] Screen saver after 30 seconds: it opens while music plays and nobody touches the Mac, also over a full-screen app, and any key, click or movement closes it. Not during a video or a call, and not when the music is paused.
- [ ] Shortcuts: each one does what it says, in Finder, Safari, Xcode and Terminal, and none of those apps loses a shortcut of its own. Typing a new one refuses Command-Q, Control-Command-F and one of macOS's.
- [ ] Keep awake: the display stays on past its usual time. Mute: a call or a recording hears nothing, and quitting Glance turns the microphone on again.
- [ ] `./scripts/island-check.sh` and `./scripts/media-check.sh` pass. The second one takes over the play key for a minute, so nobody may be listening to anything.

## Updates

- [ ] `./scripts/update-check.sh` passes.
- [ ] From the previous release in Applications: *Check for Updates*, then *Update and Reopen*. Glance comes back with the new version, and faces, password and settings are still there.
- [ ] After the first update by hand, Glance asks once whether to update automatically.
- [ ] Automatic updates: nothing happens while face unlock is ready, and the update installs after *Lock Session Now*.
- [ ] Camera and Accessibility are still allowed afterwards, and the next unlock works without adding anything again.
- [ ] Without a network: a clear message, and the installed version still runs.
- [ ] Download the disk image with a browser on a Mac that never had Glance, and follow the steps in the README.

## Look and feel

- [ ] With Alcove running and *Width* on *Match Alcove*: at the lock screen both have the same edges, in both styles, and Alcove's padlock stays visible.
- [ ] Opening, the change to the checkmark and closing are smooth at 120 Hz, also when a scan ends while the notch is still opening. Record the screen and step through it.
- [ ] Both styles, animations off, Reduce Motion, light and dark.
- [ ] VoiceOver reads every control in setup and settings. Setup works with the keyboard alone.
- [ ] After an hour idle, Activity Monitor shows 0.0% CPU.
