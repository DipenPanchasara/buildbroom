# Backlog

Updated after each piece of work. Status: **Done**, **In review** (in an open pull request), **Next**, **Planned** or **Blocked**.

## Current order

| # | Item | Status | Notes |
|---|---|---|---|
| 1 | Use the app icon in the menu bar and the warning | Done | [Pull request 1](https://github.com/DipenPanchasara/buildbroom/pull/1) |
| 2 | One check script for contributors: style, lint and tests | Done | [Pull request 3](https://github.com/DipenPanchasara/buildbroom/pull/3) |
| 3 | Run summary and history | Done | Terminal and menu bar app |
| 4 | Rename to a cross-platform name | Done | BuildBroom |
| 5 | Show the app icon on notifications | Done | Falls back to Script Editor without the app |
| 6 | Android support | Done | Merged. Passes with a sample app on GitHub; not yet tried on a real project |
| 7 | Flutter support | Done | Merged. Passes with a sample app on GitHub; not yet tried on a real project |
| 8 | React Native support | Done | Merged. Passes with a sample app on GitHub; not yet tried on a real project |
| 9 | Choose what to clean, item by item | Done | [Pull request 16](https://github.com/DipenPanchasara/buildbroom/pull/16). The window has not been clicked through by hand |
| 10 | Clean the documentation cache and old Xcode logs | In review | Tested with sample data only. Archives are not included |

A platform counts as working when its cleanup lists before it deletes, has tests for what it keeps, and has been tried on a real project.

## Other open items

| Item | Status | Notes |
|---|---|---|
| Require the `checks` result in the GitHub ruleset | Planned | A failing pull request can be merged until then |
| Sample Android, Flutter and React Native apps on GitHub to test the cleanups | Done | Run by adding a `sample:` label to a pull request |
| Try the app windows and GitHub sign-in by hand | Planned | Built and drawn, not clicked through |
| Try with two Xcode copies | Planned | Covered by tests with stand-ins only |
| Ready-made, notarised app download | Planned | Needs a Developer ID certificate |

## Done

- Safety fixes: shared branches, new worktrees, ignored files, recent simulators and build folders, settings typos, reported failures, preview before Run Now.
- Branches are deleted only when picked, with GitHub sign-in from the app.
- Custom DerivedData, more device symbol folders and several Xcode copies.
- Named XcSweep and published with the MIT licence, README and tests on GitHub.
