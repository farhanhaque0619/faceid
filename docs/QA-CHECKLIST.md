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

## Updates

- [ ] `./scripts/update-check.sh` passes.
- [ ] From the previous release in Applications: *Check for Updates*, then *Update and Reopen*. Glance comes back with the new version, and faces, password and settings are still there.
- [ ] Camera and Accessibility are still allowed afterwards, and the next unlock works without adding anything again.
- [ ] Without a network: a clear message, and the installed version still runs.
- [ ] Download the disk image with a browser on a Mac that never had Glance, and follow the steps in the README.

## Look and feel

- [ ] With Alcove running and *Width* on *Match Alcove*: at the lock screen both have the same edges, in both styles, and Alcove's padlock stays visible.
- [ ] Opening, the change to the checkmark and closing are smooth at 120 Hz, also when a scan ends while the notch is still opening. Record the screen and step through it.
- [ ] Both styles, animations off, Reduce Motion, light and dark.
- [ ] VoiceOver reads every control in setup and settings. Setup works with the keyboard alone.
- [ ] After an hour idle, Activity Monitor shows 0.0% CPU.
