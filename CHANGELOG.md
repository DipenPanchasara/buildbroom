# Changelog

## Unreleased

- Xcode cleanup: the documentation cache and device logs of older Xcode versions. If your Xcode steps are set to everything, scheduled runs now include both.
- Choose What to Clean: a screen that lists every item by type, and deletes only what you tick.
- Check Setup says how to fix each problem it finds.
- The menu shows the app's version and the commit it was built from.
- React Native cleanup, off until chosen: build output and Metro caches, optionally dependencies and package caches.
- Flutter cleanup, off until chosen: build folders of idle projects and, optionally, the pub cache.
- Android cleanup, off until chosen: Gradle versions and caches, older Android Studio caches, unused emulators and system images.
- Notifications show the BuildBroom icon.
- Renamed from XcSweep to BuildBroom. If you installed XcSweep, run `xcsweep uninstall` first, then install BuildBroom.
- Each run ends with a summary of what it removed, and `buildbroom history` and **History…** list past runs.

## 0.1.0

First public version.

- Cleans merged git worktrees and Xcode leftovers on a schedule you choose.
- Lists merged branches so you can pick which to delete.
- Menu bar app with preview, settings and GitHub sign-in.
