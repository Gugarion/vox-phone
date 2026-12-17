# Vox Link

An iPhone app for talking to a program on your own PC from inside any other app. At this stage it is a test
app: it records from a Shortcuts action without opening, then plays the recording back later by itself.

There is no Mac involved. GitHub Actions generates the Xcode project from `project.yml` with xcodegen:

- `build.yml` runs the unit tests and an unsigned iPhone build on every push.
- `testflight.yml` is started by hand. It signs the app and uploads it to TestFlight, using repository secrets.

The rules are in `VoxLink/Core` and import only Foundation, so their tests run on the Mac runner itself.
