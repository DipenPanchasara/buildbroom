#!/usr/bin/env python3
"""Checks commit messages and pull request titles.

  python3 scripts/messages.py commit <file>     used by the git commit-msg hook
  python3 scripts/messages.py title "<title>"   check a pull request title
  python3 scripts/messages.py types             list the emoji to use

Commit                                          Pull request title
  🐛 Keep a new worktree ABC-123       🐛 Bug: Keep a new worktree

  - Require a commit of its own
  - Add a test for a new worktree
"""
import re
import subprocess
import sys

TYPES = {
    "✨": "Feature", "🐛": "Bug", "♻️": "Refactor", "🎨": "Design", "⚡️": "Performance", "✅": "Test",
    "📝": "Docs", "🔧": "Chore", "📦": "Build", "👷": "CI", "🔒": "Security", "🌐": "Translation",
}
MAX_TITLE = 72
MAX_LINE = 100
TICKET = r"\b(?!UTF-|SHA-|ISO-|ADR-)[A-Z][A-Z0-9]+-\d+"
CREDIT = re.compile(
    r"co-authored-by:.*(claude|anthropic|copilot|openai|cursor)"
    r"|\b(generated|created|written|made)\s+(with|by)\b.{0,20}\b(claude|ai|copilot|chatgpt)\b"
    r"|\bai[- ](generated|assisted)\b|claude\.(ai|com)/|\U0001F916", re.I)


# Notes to the owner do not belong in a pull request: it is a permanent record read without the chat.
OWNER_NOTE = re.compile(
    r"\bplease run\b|\bbefore (?:you )?merg|\bto finish this (?:pr|pull request)\b|\bowner (?:has )?approved\b", re.I)


def pr_note_problems(body):
    found = OWNER_NOTE.search(body)
    if not found:
        return []
    return ["Remove \"" + found.group(0) + "\" from the pull request description. It holds what changed and the "
            "evidence, not messages to the owner. Say that in the chat (CONTRIBUTING.md)."]


# Evidence in a pull request: the result of the tests that ran, shown in a few lines, and pictures of a changed screen.
RESULT_LINE = re.compile(r"Test run with \d+ tests?.*passed|Executed \d+ tests?, with \d+ failures", re.I)
NOT_RUN = re.compile(r"\bnot run\b|\bwere not run\b|\bwas not run\b|\bdid not run\b|\bnot checked\b", re.I)
PICTURE = re.compile(r"!\[[^\]]*\]\([^)]+\)|<img\s|<video\s|\.(?:mp4|mov)\b", re.I)
LOCAL_PICTURE = re.compile(r"!\[[^\]]*\]\((?!https?://)[^)]+\)", re.I)
NO_PICTURE_NEEDED = re.compile(r"\bno visual change\b", re.I)
OUTPUT_LINE = re.compile(r"^\s*(?:[✔✘✓✗]|Executed \d+ tests?|Test run with|Test Suite\b|Test Case\b)")
MAX_PROOF_LINES = 12
MAX_TESTS_NOTE = 80


def pr_evidence_problems(body, ui_changed=False, attached=True):
    """A full description (it has ## sections) needs a **Tests:** line with proof, and pictures when a screen changed."""
    if "\n## " not in "\n" + body:
        return []
    problems = []
    tests = re.search(r"^\*\*Tests:\*\*(.*?)(?=\n## |\Z)", body, re.S | re.M)
    if not tests:
        problems.append("Add a \"**Tests:**\" line to the description: the result of the tests that ran, or \"not run\" and why.")
    else:
        blocks = re.findall(r"```[^\n]*\n(.*?)```", tests.group(1), re.S)
        if any(RESULT_LINE.search(block) for block in blocks):
            lines = [line for block in blocks for line in block.strip().splitlines()]
            if len(lines) > MAX_PROOF_LINES:
                problems.append(f"Keep the test proof to {MAX_PROOF_LINES} lines: the result lines, not the whole log.")
            if any(not OUTPUT_LINE.match(line) for line in lines):
                problems.append("The test proof holds only lines copied from the test output (✔ Test run ..., Executed N tests ...). "
                                "No commands, branch names, exit codes or notes.")
            note = re.sub(r"```.*?```", "", tests.group(1), flags=re.S).strip()
            if len(note) > MAX_TESTS_NOTE:
                problems.append("Under \"**Tests:**\" show the proof and nothing else. Leave out notes about how or where it ran.")
        elif not NOT_RUN.search(tests.group(1)):
            problems.append("Under \"**Tests:**\" paste the proof in a code block: the result lines copied from the test output "
                            "(\"Test run with N tests ... passed\" or \"Executed N tests, with 0 failures\"). "
                            "If nothing ran, write \"not run\" and why.")
    if ui_changed and not PICTURE.search(body) and not NO_PICTURE_NEEDED.search(body):
        problems.append("A screen changed. Put before and after screenshots in the Evidence section (a video for a flow): "
                        "reference each file in the body, such as ![After](after.png), and upload it with gh pr create or "
                        "gh pr edit --attach after.png. Write \"No visual change\" if nothing looks different.")
    if LOCAL_PICTURE.search(body) and not attached:
        problems.append("The description points to a local image. Add --attach <file> for each one so gh uploads it "
                        "and rewrites the link; without it the picture is broken.")
    return problems


def split_emoji(title):
    """The type and the rest of the title, or None when it doesn't start with a listed emoji."""
    for emoji, kind in TYPES.items():
        plain = emoji.rstrip("\ufe0f")
        if title.startswith(plain):
            return kind, title[len(plain):].lstrip("\ufe0f")
    return None


def title_problems(title, pull_request=False):
    problems = []
    if len(title) > MAX_TITLE:
        problems.append(f"The title is {len(title)} characters. The most is {MAX_TITLE}.")
    found = split_emoji(title)
    if found is None:
        return problems + ["Start the title with one of these: " + "  ".join(f"{e} {k}" for e, k in TYPES.items())]
    kind, rest = found
    if pull_request:
        if not rest.startswith(f" {kind}: "):
            return problems + [f'After the emoji write "{kind}: " and then a short title.']
        rest = rest[len(kind) + 2:]
    if not re.match(r" \S", rest):
        problems.append("Put one space after the emoji, then the title.")
    elif re.match(r" [a-z]+(\([^)]*\))?!?: ", rest):
        problems.append("Leave out the old type(scope): part. The emoji already says it.")
    elif re.match(r" [a-z]+\b", rest):
        problems.append("Start the title with a capital letter.")
    if title.endswith("."):
        problems.append("No full stop at the end of the title.")
    return problems


def body_problems(lines):
    if not any(line.strip() for line in lines):
        return ["Add a body: one bullet point for each change, starting with \"- \"."]
    problems = ["Leave an empty line after the title."] if lines[0].strip() else []
    length = 0
    for line in lines:
        if not line.strip():
            length = 0
        elif re.match(r"[-*] \S", line):
            length = 1
        elif length and line.startswith("  "):
            length += 1
            if length == 3:
                problems.append(f'Keep each bullet point to 2 lines: "{line.strip()[:50]}"')
        else:
            problems.append(f'Use bullet points only: "{line.strip()[:50]}"')
        if len(line) > MAX_LINE:
            problems.append(f'Keep lines under {MAX_LINE} characters: "{line.strip()[:50]}"')
    return problems


def commit_problems(text, branch=""):
    lines = text.split("\n")
    title = lines[0].rstrip()
    if re.match(r"(Merge |Revert |fixup!|squash!|amend!)", title):
        return []
    problems = title_problems(title) + body_problems([line.rstrip() for line in lines[1:]])
    ticket = re.search(TICKET, branch)
    if ticket and ticket.group(0) not in title:
        problems.append(f"The branch is for {ticket.group(0)}. Put that at the end of the title.")
    credit = CREDIT.search(text)
    if credit:
        problems.append(f'Remove "{credit.group(0).strip()}". Describe the change only.')
    return problems


def read_message(path):
    """The message as git will save it: no comments, no diff, no credit lines added by tools."""
    with open(path, encoding="utf-8") as file:
        text = file.read().split("# ------------------------ >8")[0]
    lines = [line for line in text.split("\n")
             if not line.startswith("#") and not re.match(r"co-authored-by:.*(claude|anthropic|copilot|openai|cursor)", line, re.I)]
    return "\n".join(lines).strip("\n") + "\n"


def main():
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8")
    mode, value = (sys.argv[1:] + ["", ""])[:2]
    if mode == "types":
        print("\n".join(f"{emoji}  {kind}" for emoji, kind in TYPES.items()))
        return 0
    if mode == "commit" and value:
        text = read_message(value)
        if not text.strip():
            return 0  # git stops an empty commit message by itself
        with open(value, "w", encoding="utf-8") as file:
            file.write(text)
        branch = subprocess.run(["git", "branch", "--show-current"], capture_output=True, text=True).stdout.strip()
        problems = commit_problems(text, branch)
    elif mode == "title" and value:
        problems = title_problems(value, pull_request=True)
    else:
        print(__doc__)
        return 2
    if problems:
        example = ("🐛 Bug: Keep a new worktree" if mode == "title" else
                   "🐛 Keep a new worktree ABC-123\n\n  - Require a commit of its own")
        print("Please change this message:\n" + "\n".join("  * " + p for p in problems) + "\n\nExample:\n  " + example, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
