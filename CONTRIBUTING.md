# Contributing

Thank you for helping. BuildBroom deletes files, so the bar for a change is: it never removes something a person would want to keep.

## Set up

```bash
git config core.hooksPath .githooks
```

```bash
git config commit.template .gitmessage
```

## Check your change

```bash
scripts/check.sh
```

It checks file style, lints the shell scripts and Swift code, and runs all tests. GitHub runs the same script when a pull request is ready for review, and again on each new push. On a draft the `checks` result stays red until you mark it ready. The tests work on temporary folders and fake tools, and never clean your Mac.

To try a platform cleanup on a real sample app, add `sample:android`, `sample:flutter` or `sample:react-native` to the pull request. It runs on a GitHub Mac runner, takes up to about 20 minutes, and runs again on each push while the label is there. Nothing runs without a label.

The Xcode cleanup has its own sample app test that runs on your Mac. It builds and cleans only in a temporary folder, so your own Xcode data is not touched:

```bash
tests/samples/xcode.sh
```

The lint tools are required on GitHub and by the pre-push hook. Run by hand, `scripts/check.sh` skips a missing one with a warning:

```bash
brew install shellcheck swiftlint
```

If you ran the setup commands above, the checks also run before each `git push`. Skip once with `git push --no-verify`.

## Commits and pull requests

- A commit title is an emoji and a short title, such as `🐛 Keep a new worktree`, followed by bullet points.
- A pull request title adds the type: `🐛 Bug: Keep a new worktree`.
- `python3 scripts/messages.py types` lists the emoji.
- A change to what gets removed needs a test, and an update to **The rules** in [README.md](README.md).
