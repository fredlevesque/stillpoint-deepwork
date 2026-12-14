# Stillpoint

Stillpoint is a macOS app for planning tasks and tracking focused work.

## Requirements and build

Build on macOS 14 or later with the Xcode command line tools:

```sh
./Stillpoint/build.sh
```

The script creates `Stillpoint.app` in the project root and signs it locally with an ad hoc signature. The generated app is ignored by Git. This copy uses its own bundle identifier and starts with an empty task list.

## Tests

```sh
./Stillpoint/test-glass.sh
./Stillpoint/test-menu-bar.sh
```

The first script also runs the recurring objectives tests.

## Project layout

- `Stillpoint/` contains the macOS app source, resources, build script, and tests.
- `Shared/` contains the glass rendering, focus schedule, and window placement code used by the app.
- `Stillpoint/Resources/index.html` contains the app's web interface.

Stillpoint publishes the times of Deep Work events to a local schedule file for integration with other apps; event titles and notes are not included.
