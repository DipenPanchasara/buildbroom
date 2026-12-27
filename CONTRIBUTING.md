# Contributing

Thank you for helping. XcSweep deletes files, so the bar for a change is: it never removes something a person would want to keep.

## Set up

```bash
git config core.hooksPath .githooks
```

```bash
git config commit.template .gitmessage
```

## Run the tests

```bash
python3 -m unittest discover -s tests
```

```bash
cd app && swift test
```

The tests work on temporary folders and fake tools. They never clean your Mac.

## Commits and pull requests

- A commit title is an emoji and a short title, such as `🐛 Keep a new worktree`, followed by bullet points.
- A pull request title adds the type: `🐛 Bug: Keep a new worktree`.
- `python3 scripts/messages.py types` lists the emoji.
- A change to what gets removed needs a test, and an update to **The rules** in [README.md](README.md).
