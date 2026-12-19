# Vox Link

An iPhone app for talking to a program on your own PC from inside any other app. It has two tabs:

- **Waiting**: questions and permission requests waiting on the PC's router, answered by tapping an option, typing, or
  holding the microphone (recognized on the phone). Pair by scanning the QR code the PC shows; the key is kept in the
  Keychain. Read when the app opens and every 5 s while it is on screen.
- **Talk**: a Shortcuts action records without opening the app and sends the recording, with any screenshot, to the
  chosen session on the PC; the spoken answers play as they come. A recording that couldn't go waits in the app with
  Send again.

**Notifications**: the PC sends a push with only an item ID. The notification extension (`VoxLinkNotify`) reads the
item's text from the PC with the pairing it shares with the app through a Keychain group, so the text never passes
through Apple. If it can't, the plain fallback shows ("Question waiting"). Tapping one opens the card or the answer.
Settings shows whether they are on.

There is no Mac involved. GitHub Actions generates the Xcode project from `project.yml` with xcodegen:

- `build.yml` runs the unit tests and an unsigned iPhone build on every push.
- `testflight.yml` is started by hand. It signs the app and uploads it to TestFlight, using repository secrets.

The rules are in `VoxLink/Core` and import only Foundation, so their tests run on the Mac runner itself.
