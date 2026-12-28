<p align="center"><img src="docs/icon.png" width="128" alt="BuildBroom icon"></p>

<h1 align="center">BuildBroom</h1>
<p align="center"><b>Disk cleanup for app developers on a Mac</b></p>
<p align="center">iOS and Xcode, with Android, Flutter and React Native (new, not yet tried on real projects).</p>

BuildBroom removes what piles up on a developer Mac: old DerivedData, unused simulators, old device symbols, package caches, documentation and logs of older Xcode versions, and merged git worktrees. It lists merged branches so you can pick which to delete. It runs on your schedule, from the menu bar or the Terminal.

![What a run would remove](docs/screenshots/preview.png)

## Features

- **Preview first.** Run Now shows every item by name and size, and waits for **Clean Now**.
- **On a schedule.** Daily, weekly or monthly, with a notification when it starts and finishes.
- **Safe with Xcode open.** It waits while you build or work, and warns you full screen before asking Xcode to quit.
- **Several Xcode copies.** Release and beta versions are all covered.
- **Branches are your choice.** Tick the merged ones to delete, on this Mac or on GitHub.
- **History.** Each run ends with a summary, and past runs are listed with what they removed.
- **Everything is logged**, and a deleted branch can be restored from the log.

| Settings | Branches |
|---|---|
| ![Settings](docs/screenshots/settings.png) | ![Review Branches](docs/screenshots/branches.png) |

![The warning before Xcode closes](docs/screenshots/warning.png)

![History of past runs](docs/screenshots/history.png)

## Choose what to clean

**Choose What to Clean…** in the menu lists everything that can be removed, grouped by type, with a tick box for each item and its size. DerivedData is shown by project.

![The choose screen](docs/screenshots/choose.png)

- It covers the cleanups you turned on, including their optional steps. What a normal run would remove starts ticked; the rest starts unticked.
- Only ticked items are deleted, after you confirm. The rules below still apply: the list is made again before deleting, and anything that no longer qualifies stays.
- The age limits and keep lists in Settings apply, so recently used items are not listed.
- Xcode is not closed. While it is open, only simulators are removed from its part of the list.
- Branches are picked in **Review Branches**.

## Android

Off until you turn it on, in **Settings** or `buildbroom configure`. See what it would remove first:

```bash
buildbroom android --dry-run --steps all
```

It is new: it is covered by tests but has not yet been tried on a real Android project. The sizes and reasons in the list are the thing to check.

| Item | Removed only when | Step on by default |
|---|---|---|
| Gradle version and its cache | Not used for 30 days | Yes |
| Older Android Studio `caches` and `index` | A newer version is installed. Local history stays | Yes |
| Emulator, **with its apps and data** | Not used for 30 days and not in `KEEP_EMULATORS` | No |
| System image | No emulator uses it and it is older than 30 days | No |

Never removed: your projects, SDK platforms, build tools, the NDK, downloaded dependencies, signing keys and adb keys. A step is skipped while Gradle, Android Studio or an emulator it affects is running.

## Flutter

Off until you turn it on. See what it would remove first:

```bash
buildbroom flutter --projects ~/code --dry-run
```

It is new: it is covered by tests but has not yet been tried on a real Flutter project.

| Item | Removed only when | Step on by default |
|---|---|---|
| `build/` and `.dart_tool/` of a Flutter project | No other file in the project changed, and nothing was built, for 30 days | Yes |
| Downloaded packages in the pub cache | You turn the step on and no globally activated tool uses the cache | No |

Never removed: your source files, a build folder holding files tracked by git, and the Flutter SDK. It is skipped while a `flutter` command is running.

## React Native

Off until you turn it on. See what it would remove first:

```bash
buildbroom react-native --projects ~/code --dry-run --steps all
```

It is new: it is covered by tests but has not yet been tried on a real React Native project.

| Item | Removed only when | Step on by default |
|---|---|---|
| `ios/build` (not its `generated` folder), `android/build`, `android/app/build`, `.expo` | The project is idle for 30 days | Yes |
| Metro temporary caches | Not used for 30 days | Yes |
| `node_modules`, `ios/Pods` | The project is idle and a lock file can restore them. Hand edits inside them are lost | No |
| npm, Yarn and CocoaPods caches | You turn the step on. Every project downloads again | No |

Never removed: your source files and anything tracked by git. It is skipped while Metro or a React Native command is running.

## The rules

Read these before you install. BuildBroom deletes files **permanently**: they do not go to the Trash.

### What is removed

| Item | Removed only when | Scheduled run |
|---|---|---|
| DerivedData project folder | Not used for 30 days (you can change this) | Removes without asking |
| Simulator and its data | Shut down and not used for 30 days | Removes without asking |
| Device symbols | A newer system version exists for the same device model | Removes without asking |
| Compiler caches | Every time this step is on. Xcode rebuilds them | Removes without asking |
| Documentation cache of an Xcode version | A newer version's cache exists and it was not used for 30 days. Xcode downloads it again if needed | Removes without asking |
| Device logs of an Xcode version (`iOS Device Logs`) | A newer version's logs exist and they were not used for 30 days. **They cannot be restored** | Removes without asking |
| Swift package downloads | Every time this step is on. Xcode downloads them again | Removes without asking |
| Git worktree | **All** of the points below are true | Removes without asking |
| Git branch (local or GitHub) | **You pick it** and a merged pull request ends at it | Only counts them |

A worktree is removed only when its branch is in the main branch, a commit was made on it here, it has no changes, it is not locked, no program is using it, and it holds no ignored files other than build output and downloaded dependencies.

### What is never removed

- Your source code outside the worktrees described above, and the main checkout of a repository.
- Xcode itself, simulator runtimes, Archives, booted simulators, and the crash reports in Xcode's `DeviceLogs` folder.
- The documentation cache and device logs of the newest Xcode version, and anything in those folders without a version in its name.
- A new worktree with no commits, or one holding a file such as `.env`.
- Branches named `main`, `master`, `develop`, `development`, `trunk`, `staging`, `stage`, `production`, `prod`, `release`, `release/*`, `releases/*` or `gh-pages`, the default branch, checked out branches, branches with an open pull request, and branches with commits made after the merge.
- Anything you list in `KEEP_BRANCHES`, `KEEP_WORKTREES` or `KEEP_SIMULATORS`.

### When it asks

- **Run Now** and `buildbroom run --now` show the list and ask first.
- **Scheduled runs do not ask.** Turning a step on in the settings is your permission. Turn off the steps you want to decide yourself, or **Pause Schedule**.
- `buildbroom xcode` and `buildbroom worktrees` ask in a terminal. Adding `--apply --yes` skips the question.
- Branches are never deleted without being picked.

### Other promises

- A setting that cannot be understood skips its step and says so.
- A failed step is reported as "finished with problems".
- BuildBroom never asks for or stores a password or token.

## Install

Needs macOS with Apple's command line tools. There is no ready-made download: the installer builds the app on your Mac.

```bash
git clone https://github.com/DipenPanchasara/buildbroom.git && cd buildbroom && ./install.sh
```

The installer checks your Mac, asks what to clean and when, and adds a menu bar icon. Use `./install.sh --no-app` for the command line only. To remove everything, run `buildbroom uninstall`.

Check what would be removed before the first scheduled run:

```bash
buildbroom run --dry-run
```

## Menu bar

The menu bar shows the same broom as the app icon. From left: ready, paused, waiting and not set up.

<img src="docs/screenshots/menu-bar.png" width="250" alt="Menu bar icon states">

| Menu item | What it does |
|---|---|
| Run Now… | Shows what would be removed, then **Clean Now** |
| Choose What to Clean… | Tick exactly what to delete |
| Review Branches… | Tick the merged branches to delete |
| Preview What Would Be Removed… | Lists only. Deletes nothing |
| History… | Past runs, what each removed and how much |
| Pause / Resume Schedule | Skips scheduled runs until you resume |
| Settings… | Schedule, what to clean, repositories and warnings |
| Check Setup… | Reports what is ready, what is missing and how to fix it |
| Open Logs | Opens the log folder |

## Command line

| Command | What it does |
|---|---|
| `buildbroom setup` / `configure` | Install the schedule, or change it |
| `buildbroom check` / `status` | What is ready, and what is installed |
| `buildbroom run --dry-run` / `--now` | List only, or list, ask and clean |
| `buildbroom pause` / `resume` | Stop and restart the schedule |
| `buildbroom worktrees`, `branches`, `xcode` | One cleanup on its own (`--help` for options) |
| `buildbroom android` | Android cleanup on its own (`--help` for steps) |
| `buildbroom flutter` | Flutter cleanup on its own |
| `buildbroom react-native` | React Native cleanup on its own |
| `buildbroom items` | List what could be removed, one tab separated line per item |
| `buildbroom remove <file>` | Delete only the item ids listed in the file, one per line |
| `buildbroom history` | What past runs removed and how much. `buildbroom history 1` lists the newest run |
| `buildbroom logs` / `uninstall` | Open the logs, or remove BuildBroom |

`buildbroom setup --help` lists every setting. Settings are in `~/Library/Application Support/BuildBroom/cleanup.conf`, one `KEY=value` per line, read as text and never run.

## When does it close Xcode?

It waits and retries every 30 minutes, for up to 24 hours, while a build or test is running, or Xcode is open and you used the Mac in the last 10 minutes. Otherwise a 2 minute warning offers **Start now**, **Postpone 1 hour** or **Skip this run**. Xcode is asked to quit and is never force-quit.

## GitHub sign-in

Branch cleanup needs the [GitHub CLI](https://cli.github.com). Sign in with `gh auth login`, or **Sign in to GitHub** in Review Branches. Deleting a branch on GitHub is a `git push`, so it uses your usual Git credentials.

## Compatibility

| | |
|---|---|
| macOS | Menu bar app: 13 or newer. Command line: 12 or newer |
| Tested by hand | macOS 27.2.1 with Xcode 27.2 |
| Automatic tests | macOS 15 and 26 |
| Xcode folders | Custom DerivedData location, and iOS, watchOS, tvOS and visionOS device symbols |

Please open an issue if something is wrong on your setup.

## Permissions

- **Notifications** come from BuildBroom: allow them when macOS asks. Without the menu bar app, or if you do not allow them, they appear under *Script Editor*.
- **Automation** permission is needed to ask Xcode to quit.
- **Background items:** keep BuildBroom allowed in System Settings > General > Login Items & Extensions.

## Licence

[MIT](LICENSE). Provided without warranty: check the preview before you rely on it. See [CONTRIBUTING.md](CONTRIBUTING.md).

Xcode, macOS, iOS, watchOS, tvOS and visionOS are trademarks of Apple Inc. BuildBroom is not affiliated with Apple.
