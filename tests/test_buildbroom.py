"""Self-test for BuildBroom: python3 -m unittest discover -s tests"""
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent.parent / "libexec"


class CleanupXcodeTests(unittest.TestCase):
    """xcode.sh: lists first, deletes only what is chosen and confirmed, and logs every operation."""

    DAY = 86400

    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.dev = self.root / "Developer"
        self.derived = self.dev / "Xcode/DerivedData"
        self.symbols = self.dev / "Xcode/iOS DeviceSupport"
        self.log = self.root / "logs/xcode-cleanup.log"
        self.derived.mkdir(parents=True)
        self.symbols.mkdir(parents=True)

    def folder(self, parent, name, days_old, size=2048):
        path = parent / name
        path.mkdir()
        (path / "data.bin").write_bytes(b"x" * size)
        stamp = time.time() - days_old * self.DAY
        os.utime(path / "data.bin", (stamp, stamp))
        os.utime(path, (stamp, stamp))
        return path

    def project(self, name, letter, days_old):
        return self.folder(self.derived, "%s-%s" % (name, letter * 28), days_old)

    def run_script(self, *args, answers=None):
        env = {"HOME": str(self.root), "PATH": getattr(self, "path", "/usr/bin:/bin"),
               "BB_XCODE_DIRS": getattr(self, "xcodes", ""), "BB_CUSTOM_DERIVED_DATA": getattr(self, "custom", ""), "BB_DEVELOPER_DIR": str(self.dev), "BB_CACHES_DIR": str(self.root / "Caches"),
               "BB_CLEANUP_LOG_DIR": str(self.log.parent), "BB_SKIP_PROCESS_CHECK": "1"}
        # With no answers there is no terminal and no input, like a scheduled job.
        return subprocess.run(["bash", str(HERE / "xcode.sh")] + list(args), capture_output=True, text=True,
                              env=env, input=answers, stdin=None if answers is not None else subprocess.DEVNULL)

    def log_text(self):
        return self.log.read_text() if self.log.exists() else ""

    def test_dry_run_removes_nothing_and_logs_the_plan(self):
        old = self.project("Dash", "a", 40)
        result = self.run_script("--derived-data")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertTrue(old.exists())
        self.assertIn("mode=dry-run action=DELETE kind=derived-data status=planned", self.log_text())
        self.assertIn(str(old), self.log_text())

    def test_only_what_was_removed_is_added_to_the_history(self):
        self.project("Dash", "a", 40)
        self.run_script("--derived-data", "--dry-run")
        self.assertFalse((self.log.parent / "history.tsv").exists())
        self.run_script("--derived-data", "--apply", "--yes")
        self.assertRegex((self.log.parent / "history.tsv").read_text(), r"\tderived-data\t\d+\tDash-a+\n")

    def test_apply_needs_a_terminal_or_yes(self):
        old = self.project("Dash", "a", 40)
        result = self.run_script("--derived-data", "--apply")
        self.assertEqual(result.returncode, 1)
        self.assertTrue(old.exists())

    def test_a_recently_used_folder_with_the_same_name_is_kept(self):
        # Two worktrees or clones of one project: same name, different folders, both in use.
        first = self.project("Dash", "a", 17)
        second = self.project("Dash", "b", 1)
        old = self.project("Dash", "c", 45)
        result = self.run_script("--derived-data", "--apply", "--yes")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertTrue(first.exists())
        self.assertTrue(second.exists())
        self.assertFalse(old.exists())

    def test_old_project_is_removed_and_a_recent_one_is_kept(self):
        stale = self.project("Stale", "a", 45)
        recent = self.project("Recent", "b", 5)
        self.run_script("--derived-data", "--apply", "--yes")
        self.assertFalse(stale.exists())
        self.assertTrue(recent.exists())

    def test_days_option_changes_the_cutoff(self):
        folder = self.project("Recent", "a", 5)
        self.run_script("--derived-data", "--apply", "--yes", "--days", "3")
        self.assertFalse(folder.exists())

    def test_every_delete_is_logged_as_planned_then_started_then_ok(self):
        self.project("Stale", "a", 45)
        self.run_script("--derived-data", "--apply", "--yes")
        lines = [line for line in self.log_text().splitlines() if "action=DELETE" in line]
        self.assertEqual([re.search(r"status=(\w+)", line)[1] for line in lines], ["planned", "started", "ok"])
        self.assertIn("mode=apply", lines[0])
        self.assertIn("run=", lines[0])

    def test_without_a_terminal_it_only_lists(self):
        old = self.project("Stale", "a", 45)
        result = self.run_script("--derived-data")
        self.assertTrue(old.exists())
        self.assertIn("1)", result.stdout)
        self.assertIn("Nothing was deleted", result.stdout)

    def test_the_list_is_numbered_and_grouped_by_step(self):
        self.project("Stale", "a", 45)
        self.folder(self.symbols, "iPhone15,4 26.9 (A)", 10)
        self.folder(self.symbols, "iPhone15,4 26.10 (B)", 10)
        out = self.run_script("--derived-data", "--device-support").stdout
        self.assertRegex(out, r"DerivedData[\s\S]*1\) .*Stale-a+[\s\S]*Device symbols[\s\S]*2\) .*26\.9")

    def test_choose_removes_only_the_numbers_picked(self):
        first = self.project("Aaa", "a", 45)
        second = self.project("Bbb", "b", 45)
        third = self.project("Ccc", "c", 45)
        self.run_script("--derived-data", "--choose", answers="1,3\ny\n")
        self.assertFalse(first.exists())
        self.assertTrue(second.exists())
        self.assertFalse(third.exists())
        self.assertRegex(self.log_text(), r"status=declined item=2 ")

    def test_choose_accepts_ranges_and_step_names(self):
        project = self.project("Aaa", "a", 45)
        symbols = self.folder(self.symbols, "iPhone15,4 26.9 (A)", 10)
        newest = self.folder(self.symbols, "iPhone15,4 26.10 (B)", 10)
        self.run_script("--derived-data", "--device-support", "--choose", answers="device-support\ny\n")
        self.assertFalse(symbols.exists())
        self.assertTrue(project.exists())
        self.assertTrue(newest.exists())
        self.run_script("--derived-data", "--choose", answers="1-1\ny\n")
        self.assertFalse(project.exists())

    def test_saying_no_at_the_confirmation_deletes_nothing(self):
        old = self.project("Stale", "a", 45)
        result = self.run_script("--derived-data", "--choose", answers="all\nn\n")
        self.assertTrue(old.exists())
        self.assertIn("Cancelled", result.stdout)

    def test_choosing_none_or_bad_input_deletes_nothing(self):
        old = self.project("Stale", "a", 45)
        for answer in ("none\n", "banana\n", "1-99\n", ""):
            self.run_script("--derived-data", "--choose", answers=answer)
            self.assertTrue(old.exists(), repr(answer))

    def test_the_choice_is_logged(self):
        self.project("Stale", "a", 45)
        self.run_script("--derived-data", "--choose", answers="all\ny\n")
        self.assertIn('action=SELECTION status=chosen input="all" selected=1', self.log_text())

    def test_kept_items_and_the_run_summary_are_logged(self):
        self.project("Recent", "a", 2)
        self.run_script("--derived-data")
        text = self.log_text()
        self.assertIn("action=KEEP kind=derived-data", text)
        self.assertIn("action=RUN status=started", text)
        self.assertIn("action=RUN status=finished items=0 failed=0", text)

    def test_compiler_caches_stay_unless_asked(self):
        cache = self.folder(self.derived, "ModuleCache.noindex", 100)
        self.run_script("--derived-data", "--apply", "--yes")
        self.assertTrue(cache.exists())
        self.run_script("--compiler-caches", "--apply", "--yes")
        self.assertFalse(cache.exists())

    def test_only_the_newest_ios_version_of_a_device_is_kept(self):
        # 26.10 is newer than 26.9 even though "9" sorts after "1" as text.
        nine = self.folder(self.symbols, "iPhone15,4 26.9 (A)", 10)
        ten = self.folder(self.symbols, "iPhone15,4 26.10 (B)", 10)
        other = self.folder(self.symbols, "iPad14,1 25.0 (C)", 10)
        self.run_script("--device-support", "--apply", "--yes")
        self.assertFalse(nine.exists())
        self.assertTrue(ten.exists())
        self.assertTrue(other.exists())

    def test_watch_tv_and_vision_symbols_are_cleaned_like_ios(self):
        for platform, model in (("watchOS", "Watch7,1"), ("tvOS", "AppleTV14,1"), ("visionOS", "RealityDevice14,1")):
            parent = self.dev / ("Xcode/%s DeviceSupport" % platform)
            parent.mkdir()
            old = self.folder(parent, model + " 26.1 (A)", 10)
            new = self.folder(parent, model + " 26.2 (B)", 10)
            self.run_script("--device-support", "--apply", "--yes")
            self.assertFalse(old.exists(), platform)
            self.assertTrue(new.exists(), platform)

    def test_symbol_folders_without_a_model_name_are_kept(self):
        # Older Xcode versions name the folder after the version only.
        first = self.folder(self.symbols, "15.0 (19A346)", 10)
        second = self.folder(self.symbols, "16.4 (20E247)", 10)
        self.run_script("--device-support", "--apply", "--yes")
        self.assertTrue(first.exists() and second.exists())

    def test_a_custom_derived_data_folder_is_cleaned_and_other_folders_in_it_stay(self):
        custom = self.root / "My Builds"
        custom.mkdir()
        stale = self.folder(custom, "App-" + "a" * 28, 45)
        other = self.folder(custom, "Holiday photos", 400)
        self.custom = str(custom) + "/"
        self.run_script("--derived-data", "--compiler-caches", "--apply", "--yes")
        self.assertFalse(stale.exists())
        self.assertTrue(other.exists())

    def test_unusable_custom_derived_data_values_are_ignored(self):
        for value in ("/", "DerivedData", str(self.root)):
            self.custom = value
            result = self.run_script("--derived-data")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(self.log_text().count("name=derived-data status=planning"), 1, value)
            self.log.unlink()

    def test_gnu_stat_on_the_path_does_not_change_the_result(self):
        fake = self.root / "gnubin"
        fake.mkdir()
        (fake / "stat").write_text("#!/bin/bash\necho /\n")
        (fake / "stat").chmod(0o755)
        self.path = "%s:/usr/bin:/bin" % fake
        stale, recent = self.project("Stale", "a", 45), self.project("Recent", "b", 5)
        self.run_script("--derived-data", "--apply", "--yes")
        self.assertFalse(stale.exists())
        self.assertTrue(recent.exists())

    def documentation(self, cache, version, days_old):
        parent = self.dev / "Xcode/DocumentationCache" / cache
        parent.mkdir(parents=True, exist_ok=True)
        return self.folder(parent, version, days_old)

    def device_log(self, name, days_old):
        parent = self.dev / "Xcode/iOS Device Logs"
        parent.mkdir(exist_ok=True)
        path = parent / name
        path.write_text("x")
        stamp = time.time() - days_old * self.DAY
        os.utime(path, (stamp, stamp))
        return path

    def test_documentation_of_older_unused_xcode_versions_is_removed(self):
        # 26.10 is newer than 26.9, and each cache version has its own folder.
        old = self.documentation("v296", "26.9", 90)
        recent = self.documentation("v296", "26.8", 5)
        newest = self.documentation("v302", "26.10", 200)
        same = self.documentation("v296", "26.10", 200)
        odd = self.documentation("v296", "My notes", 400)
        self.run_script("--documentation-cache")
        self.assertTrue(old.exists())
        self.run_script("--documentation-cache", "--apply", "--yes")
        self.assertFalse(old.exists())
        self.assertTrue(all(p.exists() for p in (recent, newest, same, odd)))

    def test_a_linked_documentation_folder_is_not_followed(self):
        self.documentation("v302", "26.4", 5)
        outside = self.root / "outside"
        outside.mkdir()
        kept = self.folder(outside, "26.1", 400)
        (self.dev / "Xcode/DocumentationCache/v1").symlink_to(outside)
        (self.dev / "Xcode/DocumentationCache/v302/26.2").symlink_to(kept)
        self.run_script("--documentation-cache", "--apply", "--yes")
        self.assertTrue((kept / "data.bin").exists())

    def test_logs_of_older_unused_xcode_versions_go_with_the_files_beside_them(self):
        old = [self.device_log("iOS Device Logs 11.3.db" + end, 400) for end in ("", "-wal", "-shm")]
        in_use = [self.device_log("iOS Device Logs 12.0.db", 400), self.device_log("iOS Device Logs 12.0.db-wal", 2)]
        newest = [self.device_log("iOS Device Logs 13.2.db" + end, 400) for end in ("", "-wal")]
        odd = self.device_log("notes.txt", 400)
        out = self.run_script("--xcode-logs").stdout
        self.assertIn("Found 1 items", out)
        self.assertIn("Device logs of Xcode 11.3", out)
        self.assertTrue(all(p.exists() for p in old))
        self.run_script("--xcode-logs", "--apply", "--yes")
        self.assertFalse(any(p.exists() for p in old))
        self.assertTrue(all(p.exists() for p in in_use + newest + [odd]))

    def test_crash_reports_archives_and_a_single_version_stay_with_every_step_on(self):
        self.path = self.no_simulators()
        only = [self.documentation("v302", "26.4", 400), self.device_log("iOS Device Logs 13.2.db", 400)]
        for name in ("DeviceLogs", "Archives"):
            (self.dev / "Xcode" / name).mkdir()
            only.append(self.folder(self.dev / "Xcode" / name, "2020-01-01 11.3", 400))
        self.run_script("--all", "--apply", "--yes")
        self.assertTrue(all(p.exists() for p in only))

    def test_documentation_and_logs_stay_unless_asked(self):
        self.path = self.no_simulators()
        old = [self.documentation("v1", "26.1", 400), self.device_log("iOS Device Logs 11.3.db", 400)]
        self.documentation("v1", "26.2", 400)
        self.device_log("iOS Device Logs 13.2.db", 400)
        self.run_script("--apply", "--yes")
        self.assertTrue(all(p.exists() for p in old))
        self.run_script("--all", "--apply", "--yes")
        self.assertFalse(any(p.exists() for p in old))

    def no_simulators(self):
        """A stand-in for simctl, so the simulators on this Mac are never looked at."""
        tools = self.root / "no-simulators"
        tools.mkdir()
        (tools / "xcrun").write_text("#!/bin/sh\necho '{\"devices\": {}}'\n")
        (tools / "xcrun").chmod(0o755)
        return "%s:/usr/bin:/bin" % tools

    def two_xcodes(self, answers):
        """A fake xcrun: answers maps an Xcode name to whether it can run the one simulator (None: no answer)."""
        tools = self.root / "tools"
        tools.mkdir(exist_ok=True)
        self.deleted = self.root / "deleted.txt"
        cases = ""
        for name, can_run in answers.items():
            reply = "exit 1" if can_run is None else "echo '%s'" % (
                '{"devices":{"x.iOS-26-0":[{"udid":"AAAA","name":"Phone","state":"Shutdown","isAvailable":%s}]}}'
                % ("true" if can_run else "false"))
            cases += '%s) %s ;;\n' % (name, reply)
        (tools / "xcrun").write_text('#!/bin/bash\nif [ "$2" = delete ]; then echo "$3" >> "%s"; exit 0; fi\n'
                                     'case "$DEVELOPER_DIR" in\n%sesac\n' % (self.deleted, cases))
        (tools / "xcrun").chmod(0o755)
        self.path = "%s:/usr/bin:/bin" % tools
        self.xcodes = ":".join(answers)
        data = self.dev / "CoreSimulator/Devices/AAAA/data/Library/Preferences"
        data.mkdir(parents=True, exist_ok=True)
        self.simulator_data = data
        self.used(days_ago=90)

    def used(self, days_ago):
        stamp = time.time() - days_ago * self.DAY
        os.utime(self.simulator_data, (stamp, stamp))

    def test_a_simulator_that_any_installed_xcode_can_run_is_kept(self):
        self.two_xcodes({"old": False, "beta": True})
        self.used(days_ago=1)
        result = self.run_script("--simulators", "--apply", "--yes")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.deleted.exists(), result.stdout)

    def test_a_simulator_that_no_installed_xcode_can_run_is_removed(self):
        self.two_xcodes({"old": False, "beta": False})
        self.run_script("--simulators", "--apply", "--yes")
        self.assertEqual(self.deleted.read_text(), "AAAA\n")

    def test_a_recently_used_simulator_is_kept_when_its_runtime_is_missing(self):
        self.two_xcodes({"old": False})
        self.used(days_ago=1)
        self.run_script("--simulators", "--apply", "--yes")
        self.assertFalse(self.deleted.exists())

    def test_a_recent_simulator_is_kept_when_one_xcode_does_not_answer(self):
        self.two_xcodes({"old": False, "beta": None})
        self.used(days_ago=1)
        self.run_script("--simulators", "--apply", "--yes")
        self.assertFalse(self.deleted.exists())

    def test_a_log_that_cannot_be_written_stops_before_deleting(self):
        old = self.project("Stale", "a", 45)
        (self.root / "logs").write_text("this is a file, not a folder")
        result = self.run_script("--derived-data", "--apply", "--yes")
        self.assertEqual(result.returncode, 1)
        self.assertTrue(old.exists())

    def test_history_prints_the_log_path(self):
        self.project("Stale", "a", 45)
        self.run_script("--derived-data")
        result = self.run_script("--history")
        self.assertIn(str(self.log), result.stdout)
        self.assertIn("action=RUN", result.stdout)

    def test_bad_days_value_is_refused(self):
        self.assertEqual(self.run_script("--days", "abc").returncode, 1)


class CleanupBranchesTests(unittest.TestCase):
    """branches.sh: removes only branches whose merged PR ends at the branch tip, and logs every operation."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.log = self.root / "logs/branch-cleanup.log"
        self.table = self.root / "prs.tsv"
        self.prs = []
        self.env = {"HOME": str(self.root), "PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin",
                    "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t",
                    "GIT_COMMITTER_EMAIL": "t@t", "GIT_CONFIG_GLOBAL": "/dev/null",
                    "BB_CLEANUP_LOG_DIR": str(self.log.parent), "BB_PR_TSV": str(self.table)}
        self.origin = self.root / "origin.git"
        self.work = self.root / "work"
        self.git("init", "-q", "--bare", "-b", "main", str(self.origin), cwd=self.root)
        self.git("clone", "-q", str(self.origin), str(self.work), cwd=self.root)
        self.git("checkout", "-q", "-b", "main")
        self.git("commit", "-q", "--allow-empty", "-m", "base")
        self.git("push", "-q", "-u", "origin", "main")
        self.git("remote", "set-head", "origin", "main")

    def git(self, *args, cwd=None):
        result = subprocess.run(["git"] + list(args), cwd=cwd or self.work, capture_output=True, text=True, env=self.env)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.strip()

    def branch(self, name, merged=None, state="MERGED", base="main"):
        """Make a pushed branch with one commit. With merged=<n>, add a PR row whose head is the tip."""
        self.git("checkout", "-q", "-b", name, "main")
        self.git("commit", "-q", "--allow-empty", "-m", name)
        self.git("push", "-q", "origin", name)
        if merged is not None:
            self.prs.append((merged, name, state, self.git("rev-parse", name), base))
        self.git("checkout", "-q", "main")
        self.write_table()

    def write_table(self):
        self.table.write_text("".join("\t".join(str(c) for c in row) + "\n" for row in self.prs))

    def run_script(self, *args, answers=None):
        self.write_table()
        return subprocess.run(["bash", str(HERE / "branches.sh")] + list(args), capture_output=True, text=True,
                              cwd=self.work, env=self.env, input=answers,
                              stdin=None if answers is not None else subprocess.DEVNULL)

    def delete_all(self, *args):
        """Pick every listed branch and confirm, as a person would."""
        return self.run_script("--choose", *args, answers="all\ny\n")

    def local(self):
        return set(self.git("branch", "--format=%(refname:short)").split())

    def remote(self):
        return {line.split("refs/heads/")[1] for line in self.git("ls-remote", "--heads", "origin").splitlines()}

    def log_text(self):
        return self.log.read_text() if self.log.exists() else ""

    def test_dry_run_removes_nothing_and_logs_the_plan(self):
        self.branch("done", merged=1)
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("done", self.local() | self.remote())
        self.assertIn("mode=dry-run action=DELETE kind=local-branch status=planned", self.log_text())
        self.assertIn("kind=remote-branch status=planned", self.log_text())

    def test_apply_and_yes_never_delete_without_a_choice(self):
        self.branch("done", merged=1)
        for args in (("--apply",), ("--apply", "--yes")):
            self.assertEqual(self.run_script(*args).returncode, 1, args)
        self.assertEqual(self.run_script("--yes").returncode, 0)
        self.assertIn("done", self.local())
        self.assertIn("done", self.remote())

    def test_shared_branches_are_never_offered(self):
        for number, name in enumerate(("staging", "production", "release/1.0", "gh-pages"), 1):
            self.branch(name, merged=number)
        self.delete_all()
        self.assertTrue({"staging", "production", "release/1.0", "gh-pages"} <= self.local() & self.remote())

    def test_a_remote_with_another_name_is_used_when_it_is_the_only_one(self):
        self.branch("done", merged=1)
        self.git("remote", "rename", "origin", "upstream")
        self.delete_all("--remote")
        self.assertNotIn("done", {l.split("refs/heads/")[1] for l in self.git("ls-remote", "--heads", "upstream").splitlines()})

    def test_list_prints_one_row_per_branch_and_deletes_nothing(self):
        self.branch("done", merged=1)
        sha = self.git("rev-parse", "done")
        result = self.run_script("--list")
        self.assertEqual(result.returncode, 0, result.stderr)
        rows = [line.split("\t")[:4] for line in result.stdout.splitlines()]
        self.assertEqual(rows, [["local", "done", sha, "1"], ["remote", "done", sha, "1"]])
        self.assertIn("done", self.local())

    def test_pick_deletes_exactly_the_picked_branch(self):
        self.branch("aaa", merged=1)
        self.branch("bbb", merged=2)
        result = self.run_script("--pick", "remote:aaa:" + self.git("rev-parse", "aaa"))
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.remote(), {"main", "bbb"})
        self.assertEqual(self.local(), {"main", "aaa", "bbb"})

    def test_pick_leaves_a_branch_that_moved_or_is_protected(self):
        self.branch("done", merged=1)
        self.run_script("--pick", "local:done:" + "0" * 40, "--pick", "remote:main:" + self.git("rev-parse", "main"))
        self.assertEqual(self.local(), {"main", "done"})
        self.assertEqual(self.remote(), {"main", "done"})

    def test_apply_removes_the_merged_branch_locally_and_on_the_remote(self):
        self.branch("done", merged=1)
        result = self.delete_all()
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertNotIn("done", self.local())
        self.assertNotIn("done", self.remote())

    def test_a_squash_merged_branch_is_removed_though_it_is_not_in_main(self):
        self.branch("squashed", merged=1)
        self.delete_all()
        self.assertNotIn("squashed", self.local())

    def test_open_unmerged_and_protected_branches_are_kept(self):
        self.branch("openpr", merged=2, state="OPEN")
        self.branch("nopr")
        self.branch("keepme", merged=3)
        self.delete_all("--keep", "keepme")
        self.assertTrue({"main", "openpr", "nopr", "keepme"} <= self.local())
        self.assertTrue({"main", "openpr", "nopr", "keepme"} <= self.remote())
        text = self.log_text()
        for reason in ("open-pr", "no-merged-pr", "protected"):
            self.assertIn("action=KEEP kind=local-branch reason=%s" % reason, text)

    def test_a_branch_that_an_open_pr_is_based_on_is_kept(self):
        self.branch("first", merged=1)
        self.prs.append((2, "second", "OPEN", "0" * 40, "first"))
        self.delete_all()
        self.assertIn("first", self.local())
        self.assertIn("first", self.remote())
        self.assertIn("reason=open-pr-based-on-it", self.log_text())

    def test_a_branch_with_new_commits_after_the_merge_is_kept_locally(self):
        self.branch("work", merged=1)
        self.git("checkout", "-q", "work")
        self.git("commit", "-q", "--allow-empty", "-m", "after the merge")
        self.git("checkout", "-q", "main")
        self.delete_all()
        self.assertIn("work", self.local())
        self.assertNotIn("work", self.remote())
        self.assertIn("reason=commits-after-merge", self.log_text())

    def test_the_checked_out_branch_and_a_worktree_branch_are_kept(self):
        self.branch("here", merged=1)
        self.branch("other", merged=2)
        self.git("worktree", "add", "-q", str(self.root / "wt"), "other")
        self.git("checkout", "-q", "here")
        self.delete_all("--local")
        self.assertTrue({"here", "other"} <= self.local())
        text = self.log_text()
        self.assertIn("reason=checked-out", text)
        self.assertIn("reason=in-worktree", text)

    def test_local_and_remote_options_limit_the_step(self):
        self.branch("done", merged=1)
        self.delete_all("--remote")
        self.assertIn("done", self.local())
        self.assertNotIn("done", self.remote())

    def test_the_list_is_numbered_and_grouped_by_step(self):
        self.branch("done", merged=1)
        out = self.run_script().stdout
        self.assertRegex(out, r"Local branches[\s\S]*1\) +done +\(PR #1[\s\S]*Remote branches[\s\S]*2\) +done")

    def test_choose_removes_only_the_numbers_picked(self):
        self.branch("aaa", merged=1)
        self.branch("bbb", merged=2)
        self.run_script("--choose", "--local", answers="1\ny\n")
        self.assertNotIn("aaa", self.local())
        self.assertIn("bbb", self.local())
        self.assertIn("aaa", self.remote())
        self.assertRegex(self.log_text(), r"status=declined item=2 ")

    def test_choose_accepts_a_step_name(self):
        self.branch("done", merged=1)
        self.run_script("--choose", answers="remote\ny\n")
        self.assertIn("done", self.local())
        self.assertNotIn("done", self.remote())

    def test_saying_no_or_bad_input_deletes_nothing(self):
        self.branch("done", merged=1)
        self.assertIn("Cancelled", self.run_script("--choose", answers="all\nn\n").stdout)
        for answer in ("none\n", "banana\n", "1-99\n", ""):
            self.run_script("--choose", answers=answer)
            self.assertIn("done", self.local() | self.remote(), repr(answer))

    def test_every_delete_is_logged_with_the_sha_to_restore_it(self):
        self.branch("done", merged=1)
        sha = self.git("rev-parse", "done")
        self.delete_all("--local")
        lines = [line for line in self.log_text().splitlines() if "action=DELETE" in line]
        self.assertEqual([re.search(r"status=(\w+)", line)[1] for line in lines], ["planned", "started", "ok"])
        self.assertIn("mode=interactive", lines[0])
        self.assertIn("sha=" + sha, lines[2])
        self.assertIn('restore="git branch done %s"' % sha, lines[2])
        self.assertIn("action=RUN status=finished items=1 failed=0", self.log_text())

    def test_the_choice_is_logged(self):
        self.branch("done", merged=1)
        self.run_script("--choose", "--local", answers="all\ny\n")
        self.assertIn('action=SELECTION status=chosen input="all" selected=1', self.log_text())

    def test_a_log_that_cannot_be_written_stops_before_deleting(self):
        self.branch("done", merged=1)
        (self.root / "logs").write_text("this is a file, not a folder")
        result = self.delete_all()
        self.assertEqual(result.returncode, 1)
        self.assertIn("done", self.local())

    def test_a_missing_pr_table_stops_without_deleting(self):
        self.branch("done", merged=1)
        self.env["BB_PR_TSV"] = str(self.root / "missing.tsv")
        result = subprocess.run(["bash", str(HERE / "branches.sh"), "--choose"], capture_output=True,
                                text=True, cwd=self.work, env=self.env, stdin=subprocess.DEVNULL)
        self.assertEqual(result.returncode, 1)
        self.assertIn("done", self.local())
        self.assertIn("reason=pr-table-unreadable", self.log_text())

    def test_history_shows_the_log(self):
        self.branch("done", merged=1)
        self.run_script()
        self.assertIn("action=RUN status=started", self.run_script("--history").stdout)


class CleanupWorktreesTests(unittest.TestCase):
    """worktrees.sh: removes only clean worktrees whose branch is in main, and logs every operation."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.log = self.root / "logs/worktree-cleanup.log"
        self.busy = self.root / "busy.txt"
        self.busy.write_text("")
        self.env = {"HOME": str(self.root), "PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin",
                    "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t",
                    "GIT_COMMITTER_EMAIL": "t@t", "GIT_CONFIG_GLOBAL": "/dev/null",
                    "BB_CLEANUP_LOG_DIR": str(self.log.parent), "BB_BUSY_FOLDERS_FILE": str(self.busy)}
        self.main = self.root / "main-checkout"
        self.main.mkdir()
        self.git("init", "-q", "-b", "main", cwd=self.main)
        self.git("commit", "-q", "--allow-empty", "-m", "base", cwd=self.main)

    def git(self, *args, cwd=None):
        result = subprocess.run(["git"] + list(args), cwd=cwd or self.main, capture_output=True, text=True, env=self.env)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.strip()

    def worktree(self, name, in_main=True, commit=True):
        """A worktree on its own branch with one commit, merged into main unless in_main=False."""
        path = self.root / name
        self.git("worktree", "add", "-q", "-b", name, str(path), "main")
        if commit:
            self.git("commit", "-q", "--allow-empty", "-m", "work " + name, cwd=path)
            if in_main:
                self.git("merge", "-q", "--ff-only", name)
        return path

    def run_script(self, *args, cwd=None):
        return subprocess.run(["bash", str(HERE / "worktrees.sh"), "--no-fetch"] + list(args),
                              capture_output=True, text=True, cwd=cwd or self.main, env=self.env,
                              stdin=subprocess.DEVNULL)

    def log_text(self):
        return self.log.read_text() if self.log.exists() else ""

    def test_dry_run_removes_nothing_and_logs_the_plan(self):
        done = self.worktree("done")
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertTrue(done.exists())
        self.assertIn("mode=dry-run action=DELETE kind=worktree status=planned", self.log_text())

    def test_apply_needs_a_terminal_or_yes(self):
        done = self.worktree("done")
        self.assertEqual(self.run_script("--apply").returncode, 1)
        self.assertTrue(done.exists())

    def test_apply_removes_a_clean_worktree_whose_branch_is_in_main(self):
        done = self.worktree("done")
        result = self.run_script("--apply", "--yes")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertFalse(done.exists())
        self.assertIn("Removed 1 worktrees", result.stdout)
        self.assertIn("status=ok", self.log_text())
        self.assertRegex((self.log.parent / "history.tsv").read_text(), r"\tworktree\t\d+\tdone \(")

    def test_the_branch_is_left_for_cleanup_branches(self):
        self.worktree("done")
        self.run_script("--apply", "--yes")
        self.assertIn("done", self.git("branch", "--format=%(refname:short)").split())

    def test_unmerged_dirty_and_busy_worktrees_are_kept(self):
        unmerged = self.worktree("unmerged", in_main=False)
        dirty = self.worktree("dirty")
        (dirty / "notes.txt").write_text("edit")
        busy = self.worktree("busy")
        self.busy.write_text(str(busy.resolve()) + "\n")
        self.run_script("--apply", "--yes")
        for path in (unmerged, dirty, busy):
            self.assertTrue(path.exists(), path)
        log = self.log_text()
        self.assertIn("reason=not-in-main", log)
        self.assertIn("reason=has-changes", log)
        self.assertIn("reason=in-use", log)

    def test_the_main_checkout_and_the_current_worktree_are_never_removed(self):
        here = self.worktree("here")
        other = self.worktree("other")
        self.run_script("--apply", "--yes", cwd=here)
        self.assertTrue(self.main.exists())
        self.assertTrue(here.exists())
        self.assertFalse(other.exists())

    def test_a_repository_that_uses_master_is_cleaned_too(self):
        done, open_work = self.worktree("done"), self.worktree("open", in_main=False)
        self.git("branch", "-m", "main", "master")
        result = self.run_script("--apply", "--yes")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertFalse(done.exists())
        self.assertTrue(open_work.exists())

    def test_a_new_worktree_without_commits_is_kept(self):
        fresh = self.worktree("fresh", commit=False)
        self.run_script("--apply", "--yes")
        self.assertTrue(fresh.exists())
        self.assertIn("reason=no-commits-of-its-own", self.log_text())

    def test_ignored_files_keep_a_worktree_unless_they_are_build_output(self):
        (self.main / ".git/info/exclude").write_text(".env\nnode_modules/\n")
        secret, built = self.worktree("secret"), self.worktree("built")
        (secret / ".env").write_text("KEY=1")
        (built / "node_modules").mkdir()
        (built / "node_modules/a.js").write_text("x")
        self.run_script("--apply", "--yes")
        self.assertTrue((secret / ".env").exists())
        self.assertFalse(built.exists())

    def test_a_choice_lists_worktrees_then_removes_only_the_chosen_one(self):
        first, second = self.worktree("first"), self.worktree("second")
        dirty = self.worktree("dirty")
        (dirty / "new.txt").write_text("x")
        self.env["BB_LIST_ITEMS"] = "1"
        listed = [line.split("\t")[-1] for line in self.run_script("--dry-run").stdout.splitlines() if line.startswith("ITEM")]
        self.assertEqual(sorted(Path(p).name for p in listed), ["first", "second"])
        del self.env["BB_LIST_ITEMS"]
        chosen = self.root / "chosen.txt"
        chosen.write_text("".join(f"{p}\n" for p in listed if p.endswith("first")) + f"{dirty.resolve()}\n")
        self.env["BB_ONLY_FILE"] = str(chosen)
        self.run_script("--apply", "--yes")
        self.assertEqual([first.exists(), second.exists(), dirty.exists()], [False, True, True])

    def test_keep_protects_a_worktree_by_folder_name(self):
        keep = self.worktree("keepme")
        self.run_script("--apply", "--yes", "--keep", "keepme")
        self.assertTrue(keep.exists())


class CleanupWarningTests(unittest.TestCase):
    """warning.js: the layout can be drawn to a picture without showing a window."""

    def test_render_writes_a_picture_and_shows_nothing(self):
        out = Path(tempfile.mkdtemp()) / "warning.png"
        self.addCleanup(shutil.rmtree, out.parent)
        result = subprocess.run(["osascript", "-l", "JavaScript", str(HERE / "warning.js"), "30", "Test",
                                 "--render", str(out)], capture_output=True, text=True, timeout=60)
        if result.returncode != 0 and not out.exists():
            self.skipTest("no window server in this session: " + result.stderr.strip()[:80])
        self.assertTrue(out.read_bytes().startswith(b"\x89PNG"))


class CleanupScheduledTests(unittest.TestCase):
    """run.sh: runs the cleanups, tells you with numbers, and waits for a safe moment to close Xcode."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.logs = self.root / "logs"
        self.stubs = self.root / "stubs"
        self.stubs.mkdir()
        self.calls = self.root / "calls.txt"
        self.notes = self.root / "notes.txt"
        self.flags = {}
        self.free = self.root / "free.txt"
        self.free.write_text("1048576")  # 1 GB
        # Stand-ins for the three scripts: they only record that they ran and print a result line.
        for name, line in (("worktrees.sh", "✅ Removed 2 worktrees. Failed: 0."),
                           ("branches.sh", "Found 5 branches."),
                           ("xcode.sh", "✅ Removed 7 items, about 3G. Failed: 0.")):
            (self.stubs / name).write_text('#!/bin/bash\necho "%s $*" >> "%s"\necho "%s"\n' % (name, self.calls, line))
        self.set(busy="", idle="9999", xcode_open=False, warning=0, quit_ok=True)

    def set(self, busy=None, idle=None, xcode_open=None, warning=None, quit_ok=None):
        """Write the stand-in commands that describe the Mac right now."""
        def script(name, body):
            path = self.root / name
            path.write_text("#!/bin/bash\n" + body + "\n")
            path.chmod(0o755)
            return str(path)
        if busy is not None: self.flags["BB_BUSY_CMD"] = script("busy.sh", 'echo "%s"' % busy)
        if idle is not None: self.flags["BB_IDLE_CMD"] = script("idle.sh", "echo %s" % idle)
        if xcode_open is not None:
            self.flags["BB_XCODE_OPEN_CMD"] = script("open.sh", "[ -f '%s' ]" % (self.root / "xcode-open"))
            marker = self.root / "xcode-open"
            marker.touch() if xcode_open else (marker.unlink() if marker.exists() else None)
        if warning is not None: self.flags["BB_WARNING_CMD"] = script("warn.sh", 'echo warning >> "%s"; exit %s' % (self.calls, warning))
        if quit_ok is not None:
            self.flags["BB_XCODE_QUIT_CMD"] = script("quit.sh", 'echo quit >> "%s"; %s' % (
                self.calls, "rm -f '%s'" % (self.root / "xcode-open") if quit_ok else "true"))

    def base_env(self):
        env = {"HOME": str(self.root), "PATH": "/usr/bin:/bin", "BB_CLEANUP_LOG_DIR": str(self.logs),
               "BB_SCRIPTS_DIR": str(self.stubs), "BB_WARN_SECONDS": "0", "BB_QUIT_WAIT": "1",
               "BB_NOTIFY_CMD": str(self.notify_cmd()), "BB_FREE_KB_CMD": "cat %s" % self.free}
        env.update(self.flags)
        return env

    def run_script(self, *args, minutes=0):
        env = self.base_env()
        if "--now" in args:
            args += ("--yes",)
        return subprocess.run(["bash", str(HERE / "run.sh"), "--repo", str(self.root)] + list(args),
                              capture_output=True, text=True, env=env, stdin=subprocess.DEVNULL)

    def notify_cmd(self):
        path = self.root / "notify.sh"
        path.write_text('#!/bin/bash\necho "$1 | $2" >> "%s"\n' % self.notes)
        path.chmod(0o755)
        return path

    def called(self):
        return self.calls.read_text() if self.calls.exists() else ""

    def notes_text(self):
        return self.notes.read_text() if self.notes.exists() else ""

    def state(self):
        path = self.logs / "scheduled-cleanup.state"
        return dict(line.split("=", 1) for line in path.read_text().splitlines()) if path.exists() else {}

    def history(self, *args):
        env = dict(self.base_env(), BB_CLEANUP_LOG_DIR=str(self.logs))
        return subprocess.run(["bash", str(HERE / "history.sh"), *args], env=env,
                              capture_output=True, text=True).stdout

    def test_history_adds_up_what_each_run_removed(self):
        self.logs.mkdir(parents=True, exist_ok=True)
        (self.logs / "history.tsv").write_text(
            "1798000000\ta\trun\t0\tscheduled\n"
            "1798000001\ta\tsimulator\t1048576\tOld phone\n"
            "1798000002\ta\tderived-data\t1048576\tApp-x\n"
            "1798000900\tb\tlocal-branch\t0\tfix 1234567\n")
        listed = self.history()
        self.assertIn("by hand    1 item, about 0K: 1 branch", listed)
        self.assertIn("scheduled  2 items, about 2.0G: 1 simulator, 1 build folder", listed)
        self.assertLess(listed.index("by hand"), listed.index("scheduled"))
        self.assertIn("Total: 3 items, about 2.0G, in 2 runs.", listed)
        self.assertIn("Old phone", self.history("2"))
        self.assertIn("No run number 9.", self.history("9"))

    def test_a_run_is_recorded_and_a_dry_run_is_not(self):
        self.run_script("--dry-run")
        self.assertIn("No runs recorded yet.", self.history())
        done = self.run_script("--scheduled")
        self.assertIn("Summary: nothing removed", done.stdout)
        self.assertIn("scheduled  nothing removed", self.history())

    def test_a_quiet_mac_runs_everything_and_reports_numbers(self):
        result = self.run_script("--now")
        self.assertEqual(result.returncode, 0, result.stdout)
        called = self.called()
        self.assertLess(called.index("worktrees.sh"), called.index("branches.sh"))
        self.assertLess(called.index("branches.sh"), called.index("xcode.sh --all --days 30 --apply --yes"))
        notes = self.notes_text()
        self.assertIn("BuildBroom started | 1.0 GB free", notes)
        self.assertIn("Removed 2 worktrees, 7 Xcode items", notes)
        self.assertNotIn("pending_since", self.state())
        self.assertIn("last_success", self.state())

    def test_the_finish_notice_shows_the_space_freed(self):
        self.free.write_text("1048576")
        stub = self.stubs / "xcode.sh"
        stub.write_text('#!/bin/bash\necho 3145728 > "%s"\necho "✅ Removed 1 items, about 2G."\n' % self.free)
        self.run_script("--now")
        self.assertIn("Freed 2.0 GB, 3.0 GB free", self.notes_text())

    def config(self, text):
        path = self.root / "cleanup.conf"
        path.write_text(text)
        self.flags["BB_CONFIG_FILE"] = str(path)

    def by_hand(self, *args, answers=None):
        return subprocess.run(["bash", str(HERE / "run.sh"), "--repo", str(self.root), "--now"] + list(args),
                              capture_output=True, text=True, env=self.base_env(), input=answers,
                              stdin=None if answers is not None else subprocess.DEVNULL)

    def test_running_by_hand_without_a_terminal_or_yes_does_nothing(self):
        self.assertEqual(self.by_hand().returncode, 1)
        self.assertEqual(self.called(), "")

    def test_running_by_hand_lists_first_and_stops_at_no(self):
        out = self.by_hand("--ask", answers="n\n").stdout
        self.assertIn("Nothing was removed", out)
        self.assertNotIn("--apply", self.called())
        self.assertIn("--dry-run", self.called())

    def test_running_by_hand_removes_after_yes(self):
        self.by_hand("--ask", answers="y\n")
        self.assertIn("--apply", self.called())

    def test_a_misspelled_setting_skips_its_step_and_says_so(self):
        for line, skipped in (("BRANCH_SCOPE=lokal", "branches.sh"), ("XCODE_STEPS=derivd-data", "xcode.sh"),
                              ("XCODE_DAYS=90d", "xcode.sh")):
            self.calls.unlink() if self.calls.exists() else None
            self.config(line + "\n")
            self.run_script("--now")
            self.assertNotIn(skipped, self.called(), line)
            self.assertIn("Skipped because of a setting", self.notes_text(), line)

    def test_capitals_and_spaces_in_settings_are_understood(self):
        self.config("BRANCH_SCOPE = Local \r\nKEEP_BRANCHES=one, two\n")
        self.run_script("--now")
        line = [l for l in self.called().splitlines() if "branches.sh" in l][0]
        self.assertIn("--local", line)
        self.assertIn("--keep one --keep two", line)

    def test_a_failed_step_is_reported_not_counted_as_success(self):
        (self.stubs / "xcode.sh").write_text("#!/bin/bash\nexit 1\n")
        result = self.run_script("--now")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Xcode cleanup failed", self.notes_text())

    def test_branches_are_only_listed_by_a_run(self):
        self.run_script("--now")
        line = [l for l in self.called().splitlines() if "branches.sh" in l][0]
        self.assertIn("--dry-run", line)
        self.assertNotIn("--apply", line)
        self.assertIn("5 branches wait for your choice", self.notes_text())

    def test_a_branch_check_that_fails_is_said_in_the_result(self):
        (self.stubs / "branches.sh").write_text("#!/bin/bash\necho 'gh could not list pull requests'\nexit 1\n")
        self.run_script("--now")
        self.assertIn("BuildBroom finished with problems", self.notes_text())
        self.assertIn("Branches could not be checked", self.notes_text())
        self.assertNotIn("last_success", self.state())

    def test_a_running_build_waits_and_leaves_xcode_alone(self):
        self.set(busy="a build or test is running", xcode_open=True)
        self.run_script("--scheduled")
        self.assertIn("branches.sh", self.called())
        self.assertNotIn("xcode.sh", self.called())
        self.assertNotIn("quit", self.called())
        self.assertIn("waits: a build or test is running", self.notes_text())
        self.assertIn("pending_since", self.state())

    def test_retry_does_nothing_when_no_run_is_waiting(self):
        self.run_script("--retry")
        self.assertEqual(self.called(), "")
        self.assertEqual(self.notes_text(), "")

    def test_retry_waits_for_the_postponed_time(self):
        self.set(busy="a build or test is running")
        self.run_script("--scheduled")
        self.set(busy="")
        before = self.called()
        self.run_script("--retry")
        self.assertEqual(self.called(), before)  # postponed_until is 30 minutes ahead

    def test_retry_finishes_the_xcode_step_without_repeating_git_cleanups(self):
        self.set(busy="a build or test is running")
        self.run_script("--scheduled")
        self.set(busy="")
        state = self.logs / "scheduled-cleanup.state"
        lines = [l for l in state.read_text().splitlines() if not l.startswith("postponed_until")]
        state.write_text("\n".join(lines) + "\npostponed_until=1\n")
        self.calls.write_text("")
        self.run_script("--retry")
        self.assertIn("xcode.sh", self.called())
        self.assertNotIn("branches.sh", self.called())
        self.assertEqual(self.notes_text().count("waits:"), 1)
        self.assertIn("BuildBroom finished", self.notes_text())

    def test_the_waiting_notice_is_shown_once(self):
        self.set(busy="a build or test is running")
        self.run_script("--scheduled")
        state = self.logs / "scheduled-cleanup.state"
        state.write_text(state.read_text() + "postponed_until=1\n")
        self.run_script("--retry")
        self.assertEqual(self.notes_text().count("waits:"), 1)

    def test_an_open_xcode_gets_the_warning_then_is_asked_to_quit(self):
        self.set(xcode_open=True, idle="9999", warning=0, quit_ok=True)
        self.run_script("--now")
        called = self.called()
        self.assertLess(called.index("warning"), called.index("quit"))
        self.assertLess(called.index("quit"), called.index("xcode.sh"))

    def test_an_open_xcode_in_use_is_not_closed(self):
        self.set(xcode_open=True, idle="30")
        self.run_script("--now")
        self.assertNotIn("warning", self.called())
        self.assertNotIn("quit", self.called())
        self.assertIn("the Mac was used 30 seconds ago", self.notes_text())

    def test_postpone_leaves_xcode_open_and_tries_later(self):
        self.set(xcode_open=True, warning=10)
        self.run_script("--now")
        self.assertNotIn("quit", self.called())
        self.assertNotIn("xcode.sh", self.called())
        self.assertIn("postponed_until", self.state())
        self.assertIn("BuildBroom postponed", self.notes_text())

    def test_skip_this_week_finishes_without_the_xcode_step(self):
        self.set(xcode_open=True, warning=11)
        self.run_script("--now")
        self.assertNotIn("xcode.sh", self.called())
        self.assertIn("Xcode step skipped until the next run", self.notes_text())
        self.assertNotIn("pending_since", self.state())

    def test_xcode_that_does_not_quit_is_never_forced(self):
        self.set(xcode_open=True, warning=0, quit_ok=False)
        self.run_script("--now")
        self.assertNotIn("xcode.sh", self.called())
        self.assertIn("Xcode did not close", self.notes_text())
        self.assertIn("pending_since", self.state())

    def test_a_warning_that_cannot_be_shown_falls_back_to_a_notice(self):
        self.set(xcode_open=True, warning=1, quit_ok=True)
        self.run_script("--now")
        self.assertIn("Xcode closes soon", self.notes_text())
        self.assertIn("xcode.sh", self.called())

    def test_after_the_give_up_time_the_week_is_skipped(self):
        self.set(busy="a build or test is running")
        self.run_script("--scheduled")
        state = self.logs / "scheduled-cleanup.state"
        lines = [l for l in state.read_text().splitlines() if not l.startswith("pending_since")]
        state.write_text("\n".join(lines) + "\npending_since=1\n")
        self.run_script("--retry")
        self.assertIn("skipped this run", self.notes_text())
        self.assertNotIn("pending_since", self.state())

    def test_dry_run_changes_nothing_and_stays_silent(self):
        self.set(xcode_open=True, idle="9999")
        result = self.run_script("--dry-run")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertNotIn("quit", self.called())
        self.assertNotIn("warning", self.called())
        self.assertIn("--dry-run", self.called())
        self.assertNotIn("--apply", self.called())
        self.assertEqual(self.notes_text().count("BuildBroom finished"), 0)
        self.assertNotIn("last_success", self.state())

    def conf(self, **values):
        path = self.root / "cleanup.conf"
        path.write_text("".join("%s=%s\n" % item for item in values.items()))
        self.flags["BB_CONFIG_FILE"] = str(path)

    def test_the_tasks_setting_chooses_what_runs(self):
        self.conf(TASKS="worktrees")
        self.run_script("--now")
        self.assertIn("worktrees.sh", self.called())
        self.assertNotIn("branches.sh", self.called())
        self.assertNotIn("xcode.sh", self.called())
        self.assertIn("Removed 2 worktrees. Freed", self.notes_text())
        self.assertNotIn("branches", self.notes_text().split("finished")[1])

    def test_branch_scope_and_keep_lists_reach_the_branch_script(self):
        self.conf(TASKS="branches", BRANCH_SCOPE="local", KEEP_BRANCHES="release,hotfix")
        self.run_script("--now")
        line = [l for l in self.called().splitlines() if "branches.sh" in l][0]
        self.assertIn("--local", line)
        self.assertNotIn("--remote", line)
        self.assertIn("--keep release --keep hotfix", line)

    def test_xcode_steps_and_age_reach_the_xcode_script(self):
        self.conf(TASKS="xcode", XCODE_STEPS="derived-data,device-support,documentation-cache,xcode-logs", XCODE_DAYS="14")
        self.run_script("--now")
        line = [l for l in self.called().splitlines() if "xcode.sh" in l][0]
        self.assertIn("--derived-data --device-support --documentation-cache --xcode-logs --days 14 --apply --yes", line)
        self.assertNotIn("--all", line)

    def test_a_step_name_with_odd_characters_skips_the_xcode_step(self):
        self.conf(TASKS="xcode", XCODE_STEPS="derived-data;rm")
        self.run_script("--now")
        self.assertNotIn("xcode.sh", self.called())

    def test_closing_xcode_can_be_turned_off(self):
        self.conf(CLOSE_XCODE="no")
        self.set(xcode_open=True, idle="9999")
        self.run_script("--now")
        self.assertNotIn("warning", self.called())
        self.assertNotIn("quit", self.called())
        self.assertIn("closing it is turned off", self.notes_text())

    def test_the_notification_warning_style_skips_the_full_screen_window(self):
        self.conf(WARNING="notification")
        self.set(xcode_open=True, idle="9999")
        self.run_script("--now")
        self.assertNotIn("warning", self.called())
        self.assertIn("Xcode closes soon", self.notes_text())
        self.assertIn("quit", self.called())

    def test_the_none_warning_style_closes_without_a_warning(self):
        self.conf(WARNING="none")
        self.set(xcode_open=True, idle="9999")
        self.run_script("--now")
        self.assertNotIn("warning", self.called())
        self.assertNotIn("Xcode closes soon", self.notes_text())
        self.assertIn("quit", self.called())

    def test_notifications_can_be_turned_off(self):
        self.conf(NOTIFY="no")
        self.run_script("--now")
        self.assertEqual(self.notes_text(), "")
        self.assertIn("xcode.sh", self.called())

    def test_every_repository_is_cleaned_and_the_counts_add_up(self):
        other = self.root / "other"
        other.mkdir()
        self.conf(TASKS="worktrees,branches")
        self.run_script("--now", "--repo", str(other))
        called = self.called()
        self.assertEqual(called.count("worktrees.sh"), 2)
        self.assertEqual(called.count("branches.sh"), 2)
        self.assertIn("10 branches wait for your choice", self.notes_text())

    def test_a_missing_repository_is_skipped_and_the_rest_still_run(self):
        self.conf(TASKS="worktrees")
        result = self.run_script("--now", "--repo", str(self.root / "gone"))
        self.assertIn("Repository not found", result.stdout)
        self.assertEqual(self.called().count("worktrees.sh"), 1)

    def test_without_a_repository_the_git_steps_are_skipped(self):
        self.conf(TASKS="worktrees,branches,xcode", REPO="")
        result = subprocess.run(["bash", str(HERE / "run.sh"), "--now", "--yes"], capture_output=True, text=True,
                                env=self.base_env(), stdin=subprocess.DEVNULL)
        self.assertIn("No git repository is set", result.stdout)
        self.assertNotIn("worktrees.sh", self.called())
        self.assertIn("xcode.sh", self.called())

    def test_protected_simulators_reach_the_xcode_script(self):
        self.conf(TASKS="xcode", KEEP_SIMULATORS="iPhone 17 Pro,CI Phone")
        self.run_script("--now")
        line = [l for l in self.called().splitlines() if "xcode.sh" in l][0]
        self.assertIn("--keep iPhone 17 Pro --keep CI Phone", line)

    def test_the_away_time_comes_from_the_settings(self):
        self.set(xcode_open=True, idle="30")
        self.conf(IDLE_MINUTES="0")
        self.run_script("--now")
        self.assertIn("quit", self.called())

    def test_a_paused_schedule_does_nothing_but_a_manual_run_still_works(self):
        (self.root / "paused").write_text("")
        self.conf(TASKS="worktrees")
        self.flags["BB_CONFIG_FILE"] = str(self.root / "cleanup.conf")
        self.run_script("--scheduled")
        self.run_script("--retry")
        self.assertEqual(self.called(), "")
        self.run_script("--now")
        self.assertIn("worktrees.sh", self.called())

    def test_status_shows_the_log(self):
        self.run_script("--now")
        self.assertIn("last_success", self.run_script("--status").stdout)


class CleanupAndroidTests(unittest.TestCase):
    """android.sh: lists first, keeps what is used or cannot be judged, and removes only after yes."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.home = self.root / "home"
        self.gradle = self.home / ".gradle"
        self.sdk = self.home / "Library/Android/sdk"
        self.avd = self.home / ".android/avd"
        self.studio = self.home / "Library/Caches/Google"
        self.logs = self.root / "logs"
        self.home.mkdir()

    def folder(self, path, days_old=90):
        path.mkdir(parents=True, exist_ok=True)
        (path / "data.bin").write_bytes(b"x" * 2048)
        stamp = time.time() - days_old * 86400
        for item in [path / "data.bin", path, *path.glob("**/*")]:
            os.utime(item, (stamp, stamp))
        return path

    def emulator(self, name, image, days_old=90):
        path = self.avd / (name + ".avd")
        path.mkdir(parents=True)
        (path / "config.ini").write_text("image.sysdir.1=system-images/%s/\n" % image if image else "hw.cpu=arm\n")
        (self.avd / (name + ".ini")).write_text("path=%s\n" % path)
        return self.folder(path, days_old)

    def run_script(self, *args, running=""):
        env = {"HOME": str(self.home), "PATH": "/usr/bin:/bin", "BB_CLEANUP_LOG_DIR": str(self.logs),
               "BB_ANDROID_RUNNING": running}
        return subprocess.run(["bash", str(HERE / "android.sh"), *args], env=env, capture_output=True, text=True,
                              stdin=subprocess.DEVNULL)

    def apply(self, *args, **kwargs):
        done = self.run_script("--apply", "--yes", *args, **kwargs)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        return done.stdout

    def test_nothing_goes_without_yes(self):
        old = self.folder(self.gradle / "caches/8.1")
        self.assertIn("Gradle cache 8.1", self.run_script("--dry-run").stdout)
        self.run_script()
        self.assertEqual(self.run_script("--apply").returncode, 1)
        self.assertTrue(old.exists())

    def test_old_gradle_goes_and_used_versions_and_dependencies_stay(self):
        old = self.folder(self.gradle / "caches/8.1")
        old_dist = self.folder(self.gradle / "wrapper/dists/gradle-8.1-bin")
        used = self.folder(self.gradle / "caches/8.9", days_old=1)
        used_dist = self.folder(self.gradle / "wrapper/dists/gradle-8.9-all")
        modules = self.folder(self.gradle / "caches/modules-2")
        self.apply()
        self.assertFalse(old.exists() or old_dist.exists())
        for path in (used, used_dist, modules):
            self.assertTrue(path.exists(), path)
        self.assertIn("gradle-wrapper", (self.logs / "history.tsv").read_text())

    def test_emulators_and_images_are_off_by_default(self):
        phone = self.emulator("Pixel_4", "android-30/google_apis/arm64-v8a")
        image = self.folder(self.sdk / "system-images/android-28/default/arm64-v8a")
        self.apply()
        self.assertTrue(phone.exists() and image.exists())

    def test_unused_emulators_go_but_kept_and_recent_ones_stay(self):
        old = self.emulator("Old", "android-30/google_apis/arm64-v8a")
        kept = self.emulator("Kept", "android-30/google_apis/arm64-v8a")
        recent = self.emulator("Recent", "android-30/google_apis/arm64-v8a", days_old=2)
        self.apply("--steps", "emulators", "--keep", "Kept")
        self.assertFalse(old.exists())
        self.assertFalse((self.avd / "Old.ini").exists())
        self.assertTrue(kept.exists() and recent.exists())

    def test_an_image_in_use_stays_and_an_unused_one_goes(self):
        self.emulator("Phone", "android-34/google_apis/arm64-v8a")
        used = self.folder(self.sdk / "system-images/android-34/google_apis/arm64-v8a")
        unused = self.folder(self.sdk / "system-images/android-28/default/arm64-v8a")
        platform = self.folder(self.sdk / "platforms/android-28")
        self.apply("--steps", "system-images")
        self.assertFalse(unused.exists())
        self.assertTrue(used.exists() and platform.exists())

    def test_no_image_goes_when_an_emulator_cannot_be_read(self):
        self.emulator("Broken", None)
        image = self.folder(self.sdk / "system-images/android-28/default/arm64-v8a")
        self.assertIn("cannot tell which image", self.apply("--steps", "system-images"))
        self.assertTrue(image.exists())

    def test_what_is_running_is_left_alone(self):
        cache = self.folder(self.gradle / "caches/8.1")
        phone = self.emulator("Old", "android-30/google_apis/arm64-v8a")
        self.apply("--steps", "all", running="gradle emulator")
        self.assertTrue(cache.exists() and phone.exists())

    def test_only_rebuildable_parts_of_older_android_studio_go(self):
        old = self.studio / "AndroidStudio2025.1"
        caches = self.folder(old / "caches")
        history = self.folder(old / "LocalHistory")
        newest = self.folder(self.studio / "AndroidStudio2026.1/caches")
        self.apply("--steps", "studio-caches")
        self.assertFalse(caches.exists())
        self.assertTrue(history.exists() and newest.exists())


class CleanupFlutterTests(unittest.TestCase):
    """flutter.sh: only build output of idle Flutter projects, never source or tracked files."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.home = self.root / "home"
        self.code = self.home / "code"
        self.pub = self.home / ".pub-cache"
        self.logs = self.root / "logs"
        self.code.mkdir(parents=True)

    def age(self, path, days=90):
        stamp = time.time() - days * 86400
        for item in [*path.glob("**/*"), path]:
            os.utime(item, (stamp, stamp))

    def project(self, name, flutter=True, days=90):
        path = self.code / name
        for sub in ("lib", "build", ".dart_tool"):
            (path / sub).mkdir(parents=True)
            (path / sub / "file").write_text("x")
        (path / "pubspec.yaml").write_text("dependencies:\n  flutter:\n    sdk: flutter\n" if flutter else "name: cli\n")
        self.age(path, days)
        return path

    def run_script(self, *args, running=""):
        env = {"HOME": str(self.home), "PATH": "/usr/bin:/bin", "BB_CLEANUP_LOG_DIR": str(self.logs),
               "BB_FLUTTER_RUNNING": running}
        return subprocess.run(["bash", str(HERE / "flutter.sh"), *args], env=env, capture_output=True, text=True,
                              stdin=subprocess.DEVNULL)

    def apply(self, *args, **kwargs):
        done = self.run_script("--projects", str(self.code), "--apply", "--yes", *args, **kwargs)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        return done.stdout

    def test_listing_removes_nothing(self):
        old = self.project("shop")
        self.assertIn("shop/build", self.run_script("--projects", str(self.code), "--dry-run").stdout)
        self.run_script("--projects", str(self.code))
        self.assertTrue((old / "build").exists())

    def test_build_output_of_an_idle_project_goes_and_source_stays(self):
        old = self.project("shop")
        self.apply()
        self.assertFalse((old / "build").exists() or (old / ".dart_tool").exists())
        self.assertTrue((old / "lib/file").exists() and (old / "pubspec.yaml").exists())
        self.assertIn("flutter-build", (self.logs / "history.tsv").read_text())

    def test_a_project_edited_or_built_lately_is_left_alone(self):
        edited = self.project("edited")
        (edited / "lib/file").write_text("new")
        built = self.project("built")
        (built / "build/file").write_text("new")
        other = self.project("dart-only", flutter=False)
        self.apply()
        for path in (edited, built, other):
            self.assertTrue((path / "build").exists(), path)

    def test_a_build_folder_tracked_by_git_stays(self):
        path = self.project("tracked")
        env = {"HOME": str(self.home), "PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null"}
        subprocess.run(["git", "init", "-q"], cwd=path, env=env, check=True)
        subprocess.run(["git", "add", "-f", "build/file"], cwd=path, env=env, check=True)
        self.age(path)
        self.assertIn("tracked by git", self.apply())
        self.assertTrue((path / "build/file").exists())

    def test_nothing_goes_while_flutter_runs(self):
        old = self.project("shop")
        self.apply(running="yes")
        self.assertTrue((old / "build").exists())

    def test_the_pub_cache_is_opt_in_and_kept_for_global_tools(self):
        (self.pub / "hosted").mkdir(parents=True)
        self.apply()
        self.assertTrue((self.pub / "hosted").exists())
        (self.pub / "global_packages/tool").mkdir(parents=True)
        self.assertIn("globally", self.apply("--steps", "pub-cache"))
        self.assertTrue((self.pub / "hosted").exists())
        shutil.rmtree(self.pub / "global_packages")
        self.apply("--steps", "pub-cache")
        self.assertFalse((self.pub / "hosted").exists())


class CleanupReactNativeTests(unittest.TestCase):
    """react-native.sh: only generated folders of idle projects, and only what can be restored."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.home = self.root / "home"
        self.code = self.home / "code"
        self.tmp = self.root / "tmp"
        self.logs = self.root / "logs"
        self.code.mkdir(parents=True)
        self.tmp.mkdir()

    def age(self, path, days=90):
        stamp = time.time() - days * 86400
        for item in [*path.glob("**/*"), path]:
            os.utime(item, (stamp, stamp))

    def project(self, name, lock=True, days=90):
        path = self.code / name
        for sub in ("src", "node_modules", "ios/build", "ios/Pods", "android/app/build"):
            (path / sub).mkdir(parents=True)
            (path / sub / "file").write_text("x")
        (path / "package.json").write_text('{"dependencies": {"react-native": "0.80.0"}}')
        (path / "ios/Podfile.lock").write_text("x")
        if lock:
            (path / "yarn.lock").write_text("x")
        self.age(path, days)
        return path

    def run_script(self, *args, running=""):
        env = {"HOME": str(self.home), "PATH": "/usr/bin:/bin", "BB_CLEANUP_LOG_DIR": str(self.logs),
               "BB_RN_RUNNING": running, "TMPDIR": str(self.tmp) + "/"}
        return subprocess.run(["bash", str(HERE / "react-native.sh"), *args], env=env, capture_output=True,
                              text=True, stdin=subprocess.DEVNULL)

    def apply(self, *args, **kwargs):
        done = self.run_script("--projects", str(self.code), "--apply", "--yes", *args, **kwargs)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        return done.stdout

    def test_listing_removes_nothing(self):
        app = self.project("shop")
        self.assertIn("shop/ios/build", self.run_script("--projects", str(self.code), "--dry-run").stdout)
        self.run_script("--projects", str(self.code))
        self.assertTrue((app / "ios/build").exists())

    def test_the_code_pod_install_generated_stays(self):
        app = self.project("shop")
        for sub in ("ios/build/generated", "ios/build/Build"):
            (app / sub).mkdir(parents=True)
            (app / sub / "file").write_text("x")
        self.age(app)
        self.apply()
        self.assertTrue((app / "ios/build/generated/file").exists())
        self.assertFalse((app / "ios/build/Build").exists())

    def test_by_default_only_build_output_goes(self):
        app = self.project("shop")
        self.apply()
        self.assertFalse((app / "ios/build").exists() or (app / "android/app/build").exists())
        for sub in ("src", "node_modules", "ios/Pods"):
            self.assertTrue((app / sub).exists(), sub)

    def test_dependencies_go_only_with_a_lock_file(self):
        locked = self.project("locked")
        loose = self.project("loose", lock=False)
        self.assertIn("no lock file", self.apply("--steps", "dependencies"))
        self.assertFalse((locked / "node_modules").exists() or (locked / "ios/Pods").exists())
        self.assertTrue((loose / "node_modules").exists())

    def test_a_project_worked_on_lately_is_left_alone(self):
        app = self.project("shop")
        (app / "src/file").write_text("new")
        self.apply("--steps", "build,dependencies")
        self.assertTrue((app / "ios/build").exists() and (app / "node_modules").exists())

    def test_old_metro_caches_go_and_package_caches_need_their_step(self):
        old = self.tmp / "metro-cache"
        old.mkdir()
        (old / "x").write_text("x")
        self.age(old)
        fresh = self.tmp / "haste-map-1"
        fresh.mkdir()
        npm = self.home / ".npm/_cacache"
        npm.mkdir(parents=True)
        self.apply()
        self.assertFalse(old.exists())
        self.assertTrue(fresh.exists() and npm.exists())
        self.apply("--steps", "package-caches")
        self.assertFalse(npm.exists())

    def test_nothing_goes_while_metro_runs(self):
        app = self.project("shop")
        self.apply("--steps", "all", running="yes")
        self.assertTrue((app / "ios/build").exists())


class ChooseItemsTests(unittest.TestCase):
    """buildbroom items / remove: the list removes nothing, and only the chosen ids go."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp()).resolve()
        self.addCleanup(shutil.rmtree, self.root)
        self.home = self.root / "home"
        self.dev = self.root / "Developer"
        self.derived = self.dev / "Xcode/DerivedData"
        self.old = self.derived / ("Alpha-" + "a" * 28)
        self.other = self.derived / ("Beta-" + "b" * 28)
        self.code = self.home / "code"
        self.app = self.code / "shop"
        for folder in (self.old, self.other, self.app / "build", self.app / "lib"):
            folder.mkdir(parents=True)
            (folder / "file").write_text("x")
        (self.app / "pubspec.yaml").write_text("dependencies:\n  flutter:\n    sdk: flutter\n")
        for top in (self.old, self.other, self.app):
            stamp = time.time() - 90 * 86400
            for item in [*top.glob("**/*"), top]:
                os.utime(item, (stamp, stamp))
        self.config = self.root / "cleanup.conf"
        self.config.write_text(f"TASKS=xcode,flutter\nXCODE_STEPS=derived-data\nPROJECT_DIRS={self.code}\nNOTIFY=no\n")
        self.chosen = self.root / "chosen.txt"

    def run_script(self, *args, **extra):
        env = {"HOME": str(self.home), "PATH": "/usr/bin:/bin", "TMPDIR": str(self.root),
               "BB_CLEANUP_LOG_DIR": str(self.root / "logs"), "BB_CONFIG_FILE": str(self.config),
               "BB_DEVELOPER_DIR": str(self.dev), "BB_CACHES_DIR": str(self.root / "Caches"),
               "BB_CUSTOM_DERIVED_DATA": "", "BB_SKIP_PROCESS_CHECK": "1", "BB_FLUTTER_RUNNING": "",
               "BB_XCODE_DIRS": "", **extra}
        # Simulators come from the real simctl, so a stand-in answers with an empty list.
        fake = self.root / "bin"
        fake.mkdir(exist_ok=True)
        (fake / "xcrun").write_text("#!/bin/sh\necho '{\"devices\": {}}'\n")
        (fake / "xcrun").chmod(0o755)
        env["PATH"] = f"{fake}:{env['PATH']}"
        return subprocess.run(["bash", str(HERE / "run.sh"), *args], env=env, capture_output=True, text=True,
                              stdin=subprocess.DEVNULL)

    def items(self):
        done = self.run_script("--items")
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        return [line.split("\t") for line in done.stdout.splitlines() if line.startswith("ITEM\t")]

    def remove(self, *ids, **extra):
        self.chosen.write_text("".join(f"{i}\n" for i in ids))
        return self.run_script("--only", str(self.chosen), "--yes", **extra)

    def survivors(self):
        return [p.exists() for p in (self.old, self.other, self.app / "build")]

    def test_the_list_names_every_candidate_and_removes_nothing(self):
        found = {(row[1], row[4]): row[6] for row in self.items()}
        self.assertEqual(found[("derived-data", "Alpha")], str(self.old))
        self.assertEqual(found[("derived-data", "Beta")], str(self.other))
        self.assertEqual(found[("flutter-build", "shop/build")], str(self.app / "build"))
        self.assertEqual(self.survivors(), [True, True, True])

    def test_only_the_chosen_items_are_removed(self):
        done = self.remove(self.old, self.app / "build")
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(self.survivors(), [False, True, False])
        self.assertIn("chosen", (self.root / "logs/history.tsv").read_text())

    def test_documentation_and_logs_can_be_chosen_when_a_run_would_leave_them(self):
        paths = []
        for name in ("DocumentationCache/v1/26.1", "DocumentationCache/v1/26.2",
                     "iOS Device Logs/iOS Device Logs 11.3.db", "iOS Device Logs/iOS Device Logs 13.2.db"):
            path = self.dev / "Xcode" / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("x") if name.endswith(".db") else path.mkdir()
            stamp = time.time() - 90 * 86400
            os.utime(path, (stamp, stamp))
            paths.append(path)
        listed = {row[1]: row[6] for row in self.items()}
        self.assertEqual(listed["documentation-cache"], str(paths[0]))
        self.assertEqual(listed["xcode-logs"], str(paths[2]))
        self.remove(paths[0], paths[1], paths[3])
        self.assertEqual([p.exists() for p in paths], [False, True, True, True])

    def test_an_empty_choice_removes_nothing_even_if_the_environment_says_otherwise(self):
        (self.root / "everything").write_text(f"{self.old}\n")
        self.assertEqual(self.remove(BB_ONLY_FILE=str(self.root / "everything")).returncode, 0)
        self.assertEqual(self.survivors(), [True, True, True])

    def test_a_choice_cannot_reach_what_the_rules_keep(self):
        (self.app / "lib/file").write_text("edited today")
        self.remove(self.app / "build", self.app / "lib", self.home)
        self.assertEqual(self.survivors(), [True, True, True])
        self.assertTrue((self.app / "lib/file").exists())

    def test_removing_needs_a_list_and_yes(self):
        self.assertNotEqual(self.run_script("--only", str(self.root / "missing"), "--yes").returncode, 0)
        self.chosen.write_text(f"{self.old}\n")
        self.assertNotEqual(self.run_script("--only", str(self.chosen)).returncode, 0)
        self.assertEqual(self.survivors(), [True, True, True])


class NotifyTests(unittest.TestCase):
    """notify.sh: the app sends the notification when it can, otherwise a script notification does."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.sent = self.root / "sent"
        self.app = self.root / "BuildBroom.app"
        (self.app / "Contents/MacOS").mkdir(parents=True)
        self.fake(self.root / "osascript", "script", 0)

    def fake(self, path, label, code):
        path.write_text('#!/bin/sh\necho "%s $*" >> "%s"\nexit %d\n' % (label, self.sent, code))
        path.chmod(0o755)

    def notify(self, app_code=0, marked=True):
        (self.app / "Contents/Info.plist").write_text("BuildBroomNotifications" if marked else "old app")
        self.fake(self.app / "Contents/MacOS/BuildBroom", "app", app_code)
        env = {"HOME": str(self.root), "PATH": "%s:/usr/bin:/bin" % self.root, "BB_APP_PATH": str(self.app)}
        done = subprocess.run(["bash", str(HERE / "notify.sh"), 'A "title"', "done"], env=env,
                              capture_output=True, text=True)
        return done.stdout.strip(), self.sent.read_text().splitlines()

    def test_the_app_sends_it(self):
        way, sent = self.notify()
        self.assertEqual(way, "app")
        self.assertEqual(sent, ['app --notify A "title" done'])

    def test_a_refusal_falls_back_to_a_script_notification(self):
        way, sent = self.notify(app_code=1)
        self.assertEqual(way, "script")
        self.assertIn('with title "A \\"title\\""', sent[-1])

    def test_an_older_app_is_not_started(self):
        way, sent = self.notify(marked=False)
        self.assertEqual(way, "script")
        self.assertEqual(len(sent), 1)


class InstallTests(unittest.TestCase):
    """setup.sh: checks the Mac, asks only what applies, and writes valid launchd agents."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.env = {"HOME": str(self.root), "PATH": "%s:/usr/bin:/bin" % self.bin, "BB_SKIP_LAUNCHCTL": "1",
                    "BB_SUPPORT_DIR": str(self.root / "support"), "BB_LAUNCH_AGENTS_DIR": str(self.root / "agents"),
                    "BB_CLEANUP_LOG_DIR": str(self.root / "logs"), "BB_SKIP_LIVE_CHECKS": "1",
                    "BB_BIN_DIR": str(self.root / "linkbin"), "BB_APP_PATH": str(self.root / "Applications/BuildBroom.app")}
        self.osa_calls = self.root / "osascript-calls.txt"
        self.osa_exit = self.root / "osascript-exit"
        # No test may show a real notification or a full-screen window.
        self.fake("osascript", 'echo "$@" >> "%s"; exit $(cat "%s" 2>/dev/null || echo 0)' % (self.osa_calls, self.osa_exit))
        self.fake("gh", "exit 0")                      # installed and signed in
        self.xcode_app = self.root / "Xcode.app"
        self.xcode_app.mkdir()
        self.env["BB_XCODE_APP"] = str(self.xcode_app)
        self.fake("xcode-select", 'echo /Library/Developer/CommandLineTools')
        (self.root / "Library/Developer/Xcode/DerivedData").mkdir(parents=True)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        for args in (("init", "-q"), ("remote", "add", "origin", "https://example.invalid/r.git")):
            subprocess.run(["git"] + list(args), cwd=self.repo, check=True, capture_output=True)

    def fake(self, name, body):
        path = self.bin / name
        path.write_text("#!/bin/bash\n" + body + "\n")
        path.chmod(0o755)

    def run_script(self, *args, answers=None):
        return subprocess.run(["bash", str(HERE / "setup.sh")] + list(args), cwd=self.repo,
                              capture_output=True, text=True, env=self.env, input=answers,
                              stdin=None if answers is not None else subprocess.DEVNULL)

    def config(self):
        path = self.root / "support/cleanup.conf"
        return dict(line.split("=", 1) for line in path.read_text().splitlines()) if path.exists() else {}

    def test_dry_run_writes_nothing_and_shows_the_schedule(self):
        result = self.run_script("--dry-run", "--yes", "--frequency", "weekly", "--days", "1,4", "--time", "8:30")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertFalse((self.root / "agents").exists())
        self.assertIn("every Monday, Thursday at 08:30", result.stdout)
        self.assertEqual(result.stdout.count("<key>Weekday</key>"), 2)
        self.assertIn("--scheduled", result.stdout)
        self.assertIn("--retry", result.stdout)

    def test_install_copies_the_scripts_and_settings_and_writes_both_agents(self):
        result = self.run_script("--yes")
        self.assertEqual(result.returncode, 0, result.stdout)
        for name in ("libexec/run.sh", "libexec/worktrees.sh", "libexec/branches.sh", "libexec/xcode.sh",
                     "libexec/warning.js", "bin/buildbroom", "cleanup.conf"):
            self.assertTrue((self.root / "support" / name).exists(), name)
        for label in ("com.buildbroom.cleanup", "com.buildbroom.cleanup-retry"):
            plist = self.root / "agents" / (label + ".plist")
            lint = subprocess.run(["/usr/bin/plutil", "-lint", str(plist)], capture_output=True, text=True)
            self.assertEqual(lint.returncode, 0, lint.stdout + lint.stderr)
        self.assertIn("support/libexec/run.sh", (self.root / "agents/com.buildbroom.cleanup.plist").read_text())

    def test_the_buildbroom_command_is_linked_and_works(self):
        self.run_script("--yes")
        link = self.root / "linkbin/buildbroom"
        self.assertTrue(link.is_symlink())
        out = subprocess.run([str(link), "version"], capture_output=True, text=True, env=self.env)
        self.assertEqual(out.stdout.strip(), "buildbroom 0.1.0")

    def test_the_menu_bar_app_starts_at_login_when_it_is_installed(self):
        self.assertNotIn("Menu bar", self.run_script("--yes").stdout)
        self.assertFalse((self.root / "agents/com.buildbroom.menubar.plist").exists())
        (self.root / "Applications/BuildBroom.app").mkdir(parents=True)
        out = self.run_script("--yes").stdout
        self.assertIn("Menu bar:", out)
        plist = (self.root / "agents/com.buildbroom.menubar.plist").read_text()
        self.assertIn("<string>/usr/bin/open</string>", plist)
        self.assertIn("<key>RunAtLoad</key>", plist)

    def test_frequency_changes_the_calendar_entry(self):
        daily = self.run_script("--dry-run", "--yes", "--frequency", "daily", "--time", "07:15").stdout
        self.assertNotIn("<key>Weekday</key>", daily)
        self.assertIn("every day at 07:15", daily)
        monthly = self.run_script("--dry-run", "--yes", "--frequency", "monthly", "--days", "15").stdout
        self.assertIn("<key>Day</key>", monthly)
        self.assertIn("on day 15 of every month", monthly)

    def test_the_retry_interval_follows_the_setting(self):
        out = self.run_script("--dry-run", "--yes", "--retry-minutes", "10").stdout
        self.assertIn("<integer>600</integer>", out)

    def test_bad_values_are_refused(self):
        for args in (("--time", "25:00"), ("--days", "7"), ("--frequency", "hourly"), ("--warning", "loud"),
                     ("--frequency", "monthly", "--days", "31"), ("--retry-minutes", "0"), ("--xcode-steps", "a;b")):
            result = self.run_script("--yes", "--dry-run", *args)
            self.assertEqual(result.returncode, 1, args)

    def test_without_gh_branch_cleanup_is_left_out_and_said_so(self):
        (self.bin / "gh").unlink()
        result = self.run_script("--yes")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("GitHub CLI (gh) is not installed", result.stdout)
        self.assertIn("Leaving out", self.run_script("--yes", "--tasks", "worktrees,branches", "--dry-run").stdout)
        self.assertNotIn("branches", self.config()["TASKS"])

    def test_gh_that_is_not_signed_in_also_leaves_branch_cleanup_out(self):
        self.fake("gh", "exit 1")
        self.run_script("--yes")
        self.assertNotIn("branches", self.config()["TASKS"])

    def test_without_xcode_the_xcode_task_is_left_out(self):
        self.xcode_app.rmdir()
        out = self.run_script("--yes").stdout
        self.assertIn("Xcode not found", out)
        self.assertNotIn("xcode", self.config()["TASKS"])

    def test_a_selected_xcode_with_another_name_is_found(self):
        self.xcode_app.rmdir()
        self.fake("xcode-select", "echo /Volumes/Tools/Xcode-beta.app/Contents/Developer")
        self.assertIn("Xcode found", self.run_script("--check").stdout)

    def test_check_says_how_to_fix_what_is_missing(self):
        self.xcode_app.rmdir()
        out = self.run_script("--check").stdout
        self.assertIn("To fix: install Xcode from the App Store", out)
        self.assertIn("To fix: buildbroom setup", out)

    def test_check_reports_and_changes_nothing(self):
        result = self.run_script("--check")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("Tasks this Mac can do", result.stdout)
        self.assertFalse((self.root / "support").exists())

    def make_repo(self, *parts):
        path = self.root.joinpath(*parts)
        path.mkdir(parents=True)
        subprocess.run(["git", "init", "-q"], cwd=path, check=True, capture_output=True)
        return path

    def repo_answers(self, first):
        """The wizard asks about repositories first; the rest of its questions get their defaults."""
        return first + "\n" * 20 + "n\n"

    def test_the_repository_step_lists_found_repositories_and_the_current_folder(self):
        found = self.make_repo("Projects", "alpha")
        out = self.run_script("--ask", answers=self.repo_answers("\n")).stdout
        self.assertIn("Which git repositories should BuildBroom clean?", out)
        self.assertIn("[x] %s" % self.repo.resolve(), out)          # the folder you are in is switched on
        self.assertIn("[ ] %s" % found, out)              # a found one is offered, but off

    def test_numbers_switch_repositories_on_and_off(self):
        found = self.make_repo("Projects", "alpha")
        self.run_script("--ask", answers=self.repo_answers("1,2\n\n"))
        repos = self.config()["REPO"].split(",")
        self.assertIn(str(found), repos)
        self.assertNotIn(str(self.repo.resolve()), repos)

    def test_a_dragged_folder_with_quotes_and_spaces_is_added(self):
        spaced = self.make_repo("my projects", "beta app")
        self.run_script("--ask", answers=self.repo_answers("'%s'\n\n" % spaced))
        self.assertIn(str(spaced.resolve()), self.config()["REPO"].split(","))   # git reports /private/var paths

    def test_a_folder_that_is_not_a_repository_is_refused_and_asked_again(self):
        (self.root / "plain").mkdir()
        out = self.run_script("--ask", answers=self.repo_answers("%s\n\n" % (self.root / "plain"))).stdout
        self.assertIn("is not a git repository", out)
        self.assertEqual(self.config()["REPO"], str(self.repo.resolve()))

    def test_none_switches_everything_off(self):
        self.run_script("--ask", answers=self.repo_answers("none\n\n"))
        self.assertEqual(self.config()["REPO"], "")
        self.assertNotIn("worktrees", self.config()["TASKS"])

    def test_the_wizard_asks_in_order_and_saves_the_answers(self):
        answers = "\n".join(["",                      # repositories: the one detected
                             "y", "n", "y",          # tasks: worktrees yes, branches no, xcode yes
                             "monthly", "3", "06:45",  # frequency, day of month, time
                             "default", "n",           # xcode steps, may it close Xcode
                             "n",                      # notifications
                             "n",                      # advanced timing
                             "y"]) + "\n"             # install
        result = self.run_script("--ask", answers=answers)
        self.assertEqual(result.returncode, 0, result.stdout)
        cfg = self.config()
        self.assertEqual((cfg["TASKS"], cfg["FREQUENCY"], cfg["SCHEDULE_DAYS"], cfg["TIME_OF_DAY"]),
                         ("worktrees,xcode", "monthly", "3", "06:45"))
        self.assertEqual((cfg["XCODE_STEPS"], cfg["CLOSE_XCODE"], cfg["NOTIFY"]), ("default", "no", "no"))

    def test_a_flag_skips_its_question(self):
        result = self.run_script("--ask", "--frequency", "daily", "--tasks", "worktrees", "--time", "09:00",
                                 "--no-notify", "--repo", str(self.repo), answers="n\ny\n")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertNotIn("How often", result.stdout)
        self.assertNotIn("What time", result.stdout)

    def test_declining_at_the_end_changes_nothing(self):
        # The repositories, eleven questions of the wizard, the advanced-timing question, then "Install this?".
        result = self.run_script("--ask", answers="\n" * 13 + "n\n")
        self.assertIn("Nothing changed", result.stdout)
        self.assertFalse((self.root / "support").exists())

    def test_live_checks_send_a_test_notice_and_preview_the_warning(self):
        del self.env["BB_SKIP_LIVE_CHECKS"]
        result = self.run_script("--ask", answers="\n" * 17 + "y\n")
        self.assertEqual(result.returncode, 0, result.stdout)
        calls = self.osa_calls.read_text()
        self.assertIn("display notification", calls)
        self.assertIn("warning.js 5", calls)

    def test_a_warning_that_did_not_show_falls_back_to_a_notification(self):
        del self.env["BB_SKIP_LIVE_CHECKS"]
        # Nine questions and the advanced-timing question, then: preview? yes. Did it cover the screen? no. Install? yes.
        answers = "\n" * 11 + "y\nn\ny\n"
        result = self.run_script("--ask", "--no-notify", "--warning", "fullscreen", answers=answers)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.config()["WARNING"], "notification")

    def test_configure_starts_from_the_saved_settings(self):
        self.run_script("--yes", "--frequency", "daily", "--time", "07:00")
        result = self.run_script("--yes", "--configure", "--time", "08:00")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual((self.config()["FREQUENCY"], self.config()["TIME_OF_DAY"]), ("daily", "08:00"))

    def test_configure_before_installing_is_refused(self):
        self.assertEqual(self.run_script("--yes", "--configure").returncode, 1)

    def test_status_shows_the_saved_settings(self):
        self.run_script("--yes")
        self.assertIn("FREQUENCY=weekly", self.run_script("--status").stdout)

    def test_the_installed_command_can_check_configure_and_uninstall(self):
        self.run_script("--yes")
        command = str(self.root / "support/bin/buildbroom")
        for args in (("status",), ("check",), ("configure", "--yes", "--time", "09:00"), ("uninstall",)):
            result = subprocess.run(["bash", command] + list(args), cwd=self.repo, capture_output=True, text=True,
                                    env=self.env, stdin=subprocess.DEVNULL)
            self.assertEqual(result.returncode, 0, (args, result.stdout + result.stderr))
            if args[0] == "configure":
                self.assertEqual(self.config()["TIME_OF_DAY"], "09:00")
        self.assertFalse((self.root / "support").exists())

    def test_uninstall_removes_everything_it_installed(self):
        (self.root / "Applications/BuildBroom.app").mkdir(parents=True)
        self.run_script("--yes")
        result = self.run_script("--uninstall")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertFalse((self.root / "support").exists())
        self.assertFalse((self.root / "linkbin/buildbroom").exists())
        self.assertFalse((self.root / "Applications/BuildBroom.app").exists())
        self.assertEqual(list((self.root / "agents").glob("*.plist")), [])


class RootInstallerTests(unittest.TestCase):
    """install.sh: the one-step installer."""

    def test_no_app_installs_the_command_and_schedule_only(self):
        root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, root)
        env = {"HOME": str(root), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "BB_SKIP_LIVE_CHECKS": "1", "BB_SKIP_LAUNCHCTL": "1",
               "BB_SUPPORT_DIR": str(root / "support"), "BB_LAUNCH_AGENTS_DIR": str(root / "agents"),
               "BB_CLEANUP_LOG_DIR": str(root / "logs"), "BB_BIN_DIR": str(root / "linkbin"),
               "BB_APP_PATH": str(root / "Applications/BuildBroom.app")}
        result = subprocess.run(["bash", str(HERE.parent / "install.sh"), "--no-app", "--yes"], capture_output=True, text=True,
                                env=env, stdin=subprocess.DEVNULL, cwd=root)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue((root / "linkbin/buildbroom").is_symlink())
        self.assertFalse((root / "Applications/BuildBroom.app").exists())
        self.assertFalse((root / "agents/com.buildbroom.menubar.plist").exists())


class BuildBroomCommandTests(unittest.TestCase):
    """bin/buildbroom: one command that hands over to the right script."""

    BIN = HERE.parent / "bin" / "buildbroom"

    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.env = {"HOME": str(self.root), "PATH": "/usr/bin:/bin", "BB_PAUSE_FILE": str(self.root / "paused")}

    def run_cmd(self, *args):
        return subprocess.run(["bash", str(self.BIN)] + list(args), capture_output=True, text=True, env=self.env,
                              stdin=subprocess.DEVNULL)

    def test_version_and_help(self):
        self.assertEqual(self.run_cmd("version").stdout.strip(), "buildbroom 0.1.0")
        out = self.run_cmd("help").stdout
        for word in ("setup", "pause", "worktrees", "branches", "xcode", "uninstall"):
            self.assertIn(word, out)

    def test_an_unknown_command_is_refused(self):
        result = self.run_cmd("explode")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Unknown command: explode", result.stdout)

    def test_pause_and_resume_flip_the_pause_file(self):
        self.run_cmd("pause")
        self.assertTrue((self.root / "paused").exists())
        self.run_cmd("resume")
        self.assertFalse((self.root / "paused").exists())

    def test_it_works_through_a_link(self):
        link = self.root / "buildbroom"
        link.symlink_to(self.BIN)
        out = subprocess.run([str(link), "version"], capture_output=True, text=True, env=self.env)
        self.assertEqual(out.stdout.strip(), "buildbroom 0.1.0")

    def test_the_xcode_command_reaches_the_xcode_script(self):
        self.env["BB_DEVELOPER_DIR"] = str(self.root / "Developer")
        self.env["BB_CLEANUP_LOG_DIR"] = str(self.root / "logs")
        out = self.run_cmd("xcode", "--help").stdout
        self.assertIn("Xcode Cleanup Script", out)


if __name__ == "__main__":
    unittest.main()
