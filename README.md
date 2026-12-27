# MacCleaner

Scheduled cleanup for developer Macs. It removes what piles up and is safe to remove:

- **Git worktrees** whose branch is already in main
- **Branches** (local and remote) whose pull request is merged, when you pick them
- **Xcode leftovers**: old DerivedData copies, old device symbols, unused simulators, compiler and package caches

It runs on a schedule you choose, tells you with a notification when it starts and when it finishes (with numbers), and never closes Xcode while you are working in it.

A menu bar icon shows what is next and lets you run, pause, preview and change every setting without the terminal. Everything it does is also available as the `maccleaner` command.

Shell scripts, one small macOS overlay and a small Swift menu bar app. Nothing to install except what you already use as a developer (`git`, and `gh` for branch cleanup). Building the menu bar app needs Swift, which comes with Apple's command line tools.

## Install

```bash
git clone <this repository> && cd MacCleaner
./install.sh
```

That is all. It builds the menu bar app, runs the setup questions, links the `maccleaner` command and starts the menu bar icon at every login. No Swift on the Mac? It offers to install the command line tools, or carries on with the command line only (`./install.sh --no-app` does that on purpose).

Setup lists the git repositories it finds in your project folders. Type numbers to switch them on or off, or drag a folder into the Terminal window to add one. You can change the list later in the menu bar Settings (**Add Repository…**) or with `--repo <path>`.

Setup:

1. **Checks your Mac**: macOS version, system tools, `git`, the GitHub CLI and its sign-in, Xcode, a desktop session.
2. **Offers fixes** for what is missing (for example `brew install gh`, `gh auth login`, the command line tools), and leaves out any cleanup this Mac cannot do, saying why.
3. **Asks only what applies**: what to clean, how often (daily, weekly, monthly), which days and time, whether Xcode may be closed, and what warning you want first.
4. **Tests what only you can confirm**: sends a test notification and shows a 5 second preview of the full-screen warning.
5. **Installs** two launchd agents (the schedule and its retry) and a copy of the scripts in `~/Library/Application Support/MacCleaner`.

## The menu bar app

| Menu item | What it does |
|---|---|
| Next run / Last run | When it runs next, and what the last run removed |
| Run Now… | Shows what would be removed, then **Clean Now** |
| Review Branches… | Tick the merged branches to delete |
| Preview What Would Be Removed… | A dry run. Deletes nothing |
| Pause Schedule / Resume Schedule | Skip scheduled runs until you resume |
| Settings… | Every setting below, with *Save and Apply* |
| Check Setup… | The same report as `maccleaner check` |
| Open Logs | Opens the log folder |

The icon changes when the schedule is paused or a run is waiting for a safe moment to close Xcode.

## The `maccleaner` command

| Command | What it does |
|---|---|
| `maccleaner setup` | Check this Mac, ask what you want, install the schedule |
| `maccleaner setup --yes --frequency daily --time 07:30` | No questions: detected defaults plus your flags |
| `maccleaner configure` | Change the settings of an installed schedule |
| `maccleaner check` | Report what is ready and what is missing. Changes nothing |
| `maccleaner status` | Installed? Settings? Last run? |
| `maccleaner run --dry-run` | List what a run would remove. Deletes nothing |
| `maccleaner run --now` | Show what would be removed, ask, then clean |
| `maccleaner pause` / `resume` | Skip scheduled runs, or start them again |
| `maccleaner worktrees`, `branches`, `xcode` | Run one cleanup on its own (`--help` for options) |
| `maccleaner preview` | Show the full-screen warning for 5 seconds |
| `maccleaner logs` | Open the log folder |
| `maccleaner uninstall` | Remove the schedule, the app, the command and the copy. Logs stay |

`maccleaner setup --help` lists every setting.

## When does it close Xcode?

Only at a safe moment. The Xcode step waits and tries again every 30 minutes (up to 24 hours, then it skips that run) while:

- a build or test is running, or
- Xcode is open and you used the Mac in the last 10 minutes, or
- you turned "close Xcode" off and Xcode is open.

Otherwise a full-screen warning counts down 2 minutes with **Start now**, **Postpone 1 hour** and **Skip this run**. Then Xcode is asked to quit. It is never force-quit: if Xcode asks to save changes, the step waits. The warning can be a notification instead, or off.

## Safety

- **You see the list first.** `maccleaner run --now` and **Run Now** show what would be removed and ask. Scheduled runs follow the settings you chose, without asking.
- **Branches are never deleted on a schedule.** A run only counts them. You pick them in **Review Branches** or with `maccleaner branches`. A branch is listed only when a merged pull request ends at its tip (or its tip is already in main). `main`, `master`, `develop`, `trunk`, `staging`, `production`, `release`, `release/*`, `gh-pages` and the default branch are never listed.
- **Worktrees** are removed only when their branch is in main and has commits of its own made here, with no changes, no lock, no program using them, and no ignored files other than build output and downloads. A new worktree, or one holding a `.env`, is kept.
- **Simulators** are removed only after they have not been used for the chosen number of days, even if Xcode marks them unavailable. With several Xcode copies, one that any copy can run counts as available. Runtimes, Archives and booted simulators are never touched.
- **A setting that cannot be understood** skips its step and says so.
- **Failures are reported** in the notification and the menu.
- Every operation is written to `~/Library/Logs/MacCleaner/`. A deleted branch can be restored from the sha in the log: `git branch <name> <sha>`.

## Signing in to GitHub

Branch cleanup needs the [GitHub CLI](https://cli.github.com). Sign in with `gh auth login`, or **Sign in to GitHub** in the Review Branches window. MacCleaner never sees or stores a password or token. Deleting a branch on GitHub is a `git push`, so it uses your usual Git credentials.

## Settings file

`~/Library/Application Support/MacCleaner/cleanup.conf`, one `KEY=value` per line. It is read as text and never run. Edit it or use `--configure`.

| Key | Values | Default |
|---|---|---|
| `TASKS` | `worktrees,branches,xcode` | what this Mac can do |
| `FREQUENCY`, `SCHEDULE_DAYS`, `TIME_OF_DAY` | daily / weekly / monthly; weekdays `0-6` or day `1-28`; `HH:MM` | weekly, Sunday, 10:00 |
| `BRANCH_SCOPE` | `local`, `remote`, `both` | `both` |
| `XCODE_STEPS`, `XCODE_DAYS` | `all`, `default` or a list; age in days | `all`, `30` |
| `CLOSE_XCODE`, `WARNING`, `WARN_SECONDS` | `yes`/`no`; `fullscreen`/`notification`/`none`; seconds | `yes`, `fullscreen`, `120` |
| `IDLE_MINUTES`, `RETRY_MINUTES`, `GIVE_UP_HOURS` | numbers | `10`, `30`, `24` |
| `KEEP_BRANCHES`, `KEEP_WORKTREES`, `KEEP_SIMULATORS` | comma separated names | empty |
| `NOTIFY` | `yes`/`no` | `yes` |
| `REPO` | comma separated git repository paths | the repository you installed from |

## Permissions

- **Notifications**: macOS shows notifications from scripts under *Script Editor*. Turn them on in System Settings > Notifications. The installer tests this.
- **Automation**: asking Xcode to quit needs *Automation* permission, which macOS can only request while Xcode is open. Run `maccleaner check` with Xcode open to confirm.
- **Background items**: macOS 13 and later may show "Background Items Added". Keep it allowed in System Settings > General > Login Items & Extensions.
- The Mac must be awake. If it was asleep at the set time, the job runs when it wakes.

## Development

```bash
python3 -m unittest discover -s tests     # shell scripts and the command
cd app && swift test                       # menu bar app: settings, schedule, status
```

The tests use fake `osascript`, `gh` and `xcode-select`, so nothing shows a real notification or window. `osascript -l JavaScript libexec/warning.js 30 "Test" --render out.png` draws the warning layout to a picture without showing it.

## Status

Tested on macOS 27.2.1 only. Issues and reports from other macOS versions are welcome.

## Layout

| Folder | Contents |
|---|---|
| `bin/maccleaner` | The command |
| `libexec/` | The scripts it runs: `setup.sh`, `run.sh`, `worktrees.sh`, `branches.sh`, `xcode.sh`, `warning.js` |
| `app/` | The menu bar app (Swift package) |
| `install.sh` | One-step installer |
| `tests/` | Script tests |
