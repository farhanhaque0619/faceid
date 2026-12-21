# Alcove and Glance, side by side

State of Glance 1.6.0, against Alcove 1.7.11. Decide from the last column
whether you can do without Alcove yet. **For now, keep it if you use its calendar
or Focus features, or its other lock screen widgets.**

**Done** means built and checked by the tools in this project. Items marked † also need a
real key press, display or lock screen, so they are done but not yet confirmed on one:
see the Dynamic Island part of [QA-CHECKLIST.md](QA-CHECKLIST.md).

## Notch

| Alcove | Glance | |
| --- | --- | --- |
| Opens on hover, with a delay | Done † | |
| Swipe to open, close, dismiss | Done † | Two fingers. Thresholds are a guess until you try them |
| Swipe to change page | Done † | Three fingers, or two on pages without a song |
| Springs that can be interrupted | Done | Same size and overshoot as measured on Alcove |
| Haptics | Done † | |
| Display choice, all displays | Done † | Only one display was here to test |
| Pill, simulated notch | Done | |
| Hide in full screen, in Mission Control | Done † | Full screen confirmed |
| Hide from screen capture | Partial | Newer capture apps ignore it. A macOS limit |
| Contrast outline | Partial | One light outline, no colored one |
| Width and height tuning | Done | |
| Progressive blur | Missing | Stage 6 |
| Hide while gaming | Missing | Stage 6 |
| Idle activity, most recent | Done | What started last shows, then the default source |
| Duo | Not planned | It needs the calendar. Date and batteries are one swipe from the player |
| Middle click to change pages | Missing | Stage 6 |

## Levels

| Alcove | Glance | |
| --- | --- | --- |
| Volume and brightness instead of the macOS displays | Done † | Needs Accessibility, which face unlock has already |
| Keyboard light | Done † | Alcove has no setting for it |
| White, accent, glow, decibel | Done | |
| Percentage, hide label, duration, smooth, fast, instant | Done | |
| Output device symbol | Done | AirPods, AirPods Pro, AirPods Max, Beats, HomePod, headphones, displays, Mac |
| Stretch past the ends | Done | With a soft glow. Alcove took its HDR glow out |
| Display symbol for brightness | Partial | A sun, not the display's model |
| Brightness of other displays | Missing | Apple displays may work. Others need DDC and a display to test with |
| BetterDisplay | Missing | Not planned unless you use it |

## Battery

| Alcove | Glance | |
| --- | --- | --- |
| Charger connected, disconnected, full | Done † | |
| Low Power Mode, low battery, threshold, sound, duration | Done † | |
| Hide label, hide percentage | Missing | Stage 6 |
| Time to empty, time to full | Done | Below the time on the date page |

## Now playing

| Alcove | Glance | |
| --- | --- | --- |
| Any app, by itself | Done | Tested with stand-in players. Spotify is seen and read |
| Cover and waveform beside the notch, idle duration | Done | The waveform is made up and doesn't follow the music |
| Player with cover, names, bar, play, skip | Done † | Same proportions as measured on Alcove, with the cover beside the camera |
| Cover turns over, long names slide | Done | |
| Quick Peek on a new song | Done | |
| Automatic source | Done | Alcove has only that. Glance also has a default source |
| Swipe to skip | Done † | Two fingers, on the player and on the closed notch |
| Shuffle, repeat, favorite as the left button | Done † | Spotify and Music after macOS asks once. Spotify doesn't offer favorites |
| Output picker | Partial † | All outputs macOS has now. AirPlay speakers show up only once in use |
| Explicit badge | Partial | If the app says so. Spotify doesn't |
| Bar in the cover's colors, gradient | Partial | White or the cover's color, no gradient |
| Cover steps back while paused | Done | |
| Copy link | Missing | |
| Lossless and Atmos badges | Missing | No reliable way was found |
| Playback speed for podcasts | Missing | |
| Replace the waveform during a Focus | Missing | Stage 3 |
| Hide while the source app is in front, hide title extras | Missing | Stage 6 |
| Live waveform | Not planned | It would need to record your sound |

## Later stages

| Alcove | Glance | |
| --- | --- | --- |
| Calendar, countdown, joining calls, Fantastical, Notion Calendar | Not planned | Out of scope |
| Battery levels of AirPods and other devices | Done | On the date page, with warnings. An iPhone's is exact by cable or Wi-Fi, rough nearby |
| AirPods connecting, 3D or symbols | Done † | Also AirPods Max and Beats Studio. Made with ChatGPT for this project, not taken from Alcove |
| Focus changes | Stage 3 | Needs Full Disk Access |
| Now playing on the lock screen | Done † | |
| Other lock screen widgets, sounds | Missing | |
| Weather | Not planned | Would need the internet |
| Other apps' notifications | Open | Alcove doesn't do this either. Fragile, and it would read your messages |
| iCloud settings sync | Not possible | Needs a paid developer account. Export and import instead, stage 6 |

## Only in Glance

Face unlock in the same notch, with priority over everything else. Sliders for volume,
brightness and keyboard light. Switches to keep the Mac awake and to mute the microphone, with a reminder while it is
muted. A timer with focus sessions. Keyboard shortcuts. A full-screen player that can be a screen saver. An iPhone's battery. A default media source. The code is open.
