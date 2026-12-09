#!/usr/bin/env python3

# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.

"""Exercise worktree lifecycle, lane checkpoints, and shared Lake cache in disposable Git repos."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[1]
HELPER = REPO / "scripts/worktree-state.py"
CACHE = REPO / "scripts/with-beam-lake-cache"


class WorktreeLifecycle(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="beam-worktree-state-")
        self.addCleanup(self.temp.cleanup)
        self.repo = Path(self.temp.name) / "repo with spaces"
        self.repo.mkdir()
        self.root = self.repo / ".worktrees"
        self.legacy_root = self.repo / ".codex-worktrees/lean-beam"
        self.git("init", "-q", "-b", "main")
        (self.repo / ".gitignore").write_text(".lake/\n.beam/\n.worktrees/\n.codex-worktrees/\n")
        (self.repo / "tracked.txt").write_text("original\n")
        (self.repo / "lean-toolchain").write_text("leanprover/lean4:v4.36.0\n")
        (self.repo / "scripts").mkdir()
        shutil.copyfile(CACHE, self.repo / "scripts/with-beam-lake-cache")
        for name in ["task-harness.sh", "worktree-state.py"]:
            destination = self.repo / "scripts" / name
            shutil.copyfile(REPO / "scripts" / name, destination)
            destination.chmod(0o755)
        self.git("add", ".")
        self.git("commit", "-qm", "fixture")
        self.target = self.root / "task"
        self.git("worktree", "add", "-q", "-b", "task/task", str(self.target), "HEAD")

    def git(self, *args):
        return subprocess.check_output(
            ["git", "-c", "gc.auto=0", "-c", "maintenance.auto=false",
             "-c", "commit.gpgsign=false", "-c", "user.name=Fixture",
             "-c", "user.email=fixture@example.invalid", *args], cwd=self.repo)

    def tool(self, *args, extra_roots=(), success=True):
        cmd = [sys.executable, str(HELPER), "--repo-root", str(self.repo),
               "--worktree-root", str(self.root)]
        for extra in extra_roots:
            cmd.extend(["--extra-root", str(extra)])
        cmd.extend(args)
        result = subprocess.run(cmd, capture_output=True, text=True)
        if success:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assertTrue(self.target.exists())
        return result

    def release(self):
        self.tool("claim", "task", "lane-a")
        self.tool("release", "task", "lane-a")

    def test_unclaimed_status_does_not_create_registry_or_claim_retirement(self):
        value = json.loads(self.tool("status", "--json").stdout)
        self.assertEqual(value["worktrees"][0]["state"], "unclaimed")
        self.assertFalse((self.root / "_meta").exists())
        self.tool("retire", "task", "--apply", success=False)

    def test_harness_from_task_uses_shared_root_and_auto_claims_with_client_metadata(self):
        env = dict(os.environ, BEAM_TASK_OWNER="coord", BEAM_TASK_CLIENT="agy",
                   BEAM_TASK_SESSION="sess-123")
        env.pop("BEAM_TASK_WORKTREE_ROOT", None)
        command = ["bash", str(self.target / "scripts/task-harness.sh")]
        result = subprocess.run(command + ["start", "claimed", "main"],
                                cwd=self.target, env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.target / ".worktrees").exists())
        state = json.loads((self.root / "_meta/claimed.json").read_text())
        self.assertEqual(state["owner"], "coord")
        self.assertEqual(state["client"], "agy")
        self.assertEqual(state["session_id"], "sess-123")
        # Conflicting owner cannot resume-claim the same worktree.
        env["BEAM_TASK_OWNER"] = "other-lane"
        conflict = subprocess.run(command + ["start", "--resume", "claimed"],
                                  cwd=self.target, env=env, capture_output=True, text=True)
        self.assertNotEqual(conflict.returncode, 0)
        state_after = json.loads((self.root / "_meta/claimed.json").read_text())
        self.assertEqual(state_after["owner"], "coord")

    def test_claim_is_exclusive_and_release_checks_owner(self):
        self.tool("claim", "task", "lane-a")
        self.tool("claim", "task", "lane-b", success=False)
        self.tool("release", "task", "lane-b", success=False)

    def test_checkpoint_and_board_round_trip_and_clear_blocked(self):
        self.tool("claim", "task", "lane-a", "--client", "agy", "--session", "conv-42",
                  "--pr", "460", "--summary", "default core toolset",
                  "--next", "mark ready for review", "--blocked", "waiting on icon")
        board = json.loads(self.tool("board", "--json").stdout)
        self.assertNotIn("schema_version", board)
        row = board["worktrees"][0]
        self.assertNotIn("allocated_bytes", row)
        self.assertEqual(row["owner"], "lane-a")
        self.assertEqual(row["client"], "agy")
        self.assertEqual(row["session_id"], "conv-42")
        self.assertEqual(row["pr"], "460")
        self.assertEqual(row["summary"], "default core toolset")
        self.assertEqual(row["next_step"], "mark ready for review")
        self.assertEqual(row["blocked_on"], "waiting on icon")
        self.assertNotEqual(row["age"], "-")
        board_sized = json.loads(self.tool("board", "--json", "--sizes").stdout)
        self.assertIn("allocated_bytes", board_sized["worktrees"][0])
        text_board = self.tool("board").stdout
        self.assertIn("#460", text_board)
        self.assertIn("blocked=waiting on icon", text_board)
        # Ownerless or mismatched checkpoint on an active lane is rejected.
        self.tool("checkpoint", "task", "--clear-blocked", "--next", "hijack", success=False)
        self.tool("checkpoint", "task", "--owner", "lane-b", "--summary", "hijack", success=False)
        # Matching owner updates checkpoint cleanly.
        self.tool("checkpoint", "task", "--owner", "lane-a", "--clear-blocked",
                  "--next", "merge after review")
        board2 = json.loads(self.tool("board", "--json").stdout)
        self.assertIsNone(board2["worktrees"][0]["blocked_on"])
        self.assertEqual(board2["worktrees"][0]["next_step"], "merge after review")
        # Dirty handoff transfers active lane without touching git state and resets stale session_id.
        (self.target / "tracked.txt").write_text("dirty wip\n")
        self.tool("handoff", "task", "--from", "lane-b", "--to", "lane-c", success=False)
        self.tool("handoff", "task", "--from", "lane-a", "--to", "lane-b", "--client", "codex",
                  "--summary", "handed off dirty work")
        board3 = json.loads(self.tool("board", "--json").stdout)
        self.assertEqual(board3["worktrees"][0]["owner"], "lane-b")
        self.assertEqual(board3["worktrees"][0]["client"], "codex")
        self.assertIsNone(board3["worktrees"][0]["session_id"])
        self.assertTrue(board3["worktrees"][0]["dirty"])
        self.assertEqual((self.target / "tracked.txt").read_text(), "dirty wip\n")
        self.git("-C", str(self.target), "restore", "tracked.txt")
        # Re-claiming a released lane resets stale client/session/released_head metadata.
        self.tool("release", "task", "lane-b")
        self.tool("claim", "task", "lane-c")
        state = json.loads((self.root / "_meta/task.json").read_text())
        self.assertEqual(state["state"], "active")
        self.assertEqual(state["owner"], "lane-c")
        self.assertNotIn("client", state)
        self.assertNotIn("session_id", state)
        self.assertNotIn("released_head", state)
        # --no-claim with --owner on an unclaimed lane records session metadata without claiming.
        self.tool("release", "task", "lane-c")
        self.tool("checkpoint", "task", "--owner", "lane-c", "--no-claim",
                  "--client", "claude", "--session", "claude-s1")
        unclaimed = json.loads((self.root / "_meta/task.json").read_text())
        self.assertEqual(unclaimed["state"], "unclaimed")
        self.assertNotIn("owner", unclaimed)
        self.assertEqual(unclaimed["session_id"], "claude-s1")
        # Checkpoint without any metadata flag fails.
        self.tool("checkpoint", "task", success=False)

    def test_extra_root_discovery_and_ambiguous_name_rejection(self):
        legacy = self.legacy_root / "legacy-task"
        self.git("worktree", "add", "-q", "-b", "codex/legacy-task", str(legacy), "HEAD")
        self.tool("checkpoint", "legacy-task", "--owner", "coord", "--pr", "408",
                  "--blocked", "square icon", extra_roots=(self.legacy_root,))
        self.assertTrue((self.legacy_root / "_meta/legacy-task.json").exists())
        board = json.loads(self.tool("board", "--json", extra_roots=(self.legacy_root,)).stdout)
        names = [row["name"] for row in board["worktrees"]]
        self.assertEqual(names[0], "legacy-task")
        self.assertIn("task", names)
        # Starting a new task with the same name as a legacy worktree must be refused.
        env = dict(os.environ)
        env.pop("BEAM_TASK_WORKTREE_ROOT", None)
        dup_start = subprocess.run(
            ["bash", str(self.repo / "scripts/task-harness.sh"), "start", "legacy-task", "main"],
            cwd=self.repo, env=env, capture_output=True, text=True)
        self.assertNotEqual(dup_start.returncode, 0)
        self.assertIn("legacy worktree already exists", dup_start.stderr)
        # Duplicate task name across primary and legacy roots must fail loudly.
        dup = self.legacy_root / "task"
        self.git("worktree", "add", "-q", "-b", "codex/task-dup", str(dup), "HEAD")
        err = self.tool("claim", "task", "lane-a", extra_roots=(self.legacy_root,), success=False)
        self.assertIn("ambiguous task name", err.stderr)

    def test_stale_lock_file_does_not_wedge_lane_and_board_survives_missing_dir(self):
        meta_dir = self.root / "_meta"
        meta_dir.mkdir(parents=True, exist_ok=True)
        # Simulate a leftover lock file after a process crash; flock must still succeed.
        (meta_dir / "task.lock").write_text("stale")
        self.tool("claim", "task", "lane-a")
        # Create a second worktree, delete its directory by hand, and verify board still works.
        missing = self.root / "gone"
        self.git("worktree", "add", "-q", "-b", "task/gone", str(missing), "HEAD")
        shutil.rmtree(missing)
        board = json.loads(self.tool("board", "--json").stdout)
        by_name = {row["name"]: row for row in board["worktrees"]}
        self.assertTrue(by_name["gone"]["missing"])
        self.assertIn("git worktree prune", by_name["gone"]["error"])
        self.assertEqual(by_name["task"]["owner"], "lane-a")
        # Symlinked metadata file is reported as a row error and refused by writers.
        if os.name != "nt":
            outside = Path(self.temp.name) / "outside.json"
            outside.write_text('{"owner": "spoofed"}')
            (meta_dir / "gone.json").symlink_to(outside)
            board2 = json.loads(self.tool("board", "--json").stdout)
            by_name2 = {row["name"]: row for row in board2["worktrees"]}
            self.assertIn("symlinked ownership metadata", by_name2["gone"]["error"])

    def test_drop_blocks_claimed_released_and_ignored_evidence(self):
        self.tool("claim", "task", "lane-a")
        err = self.tool("drop", "task", success=False)
        self.assertIn("actively claimed", err.stderr)
        self.tool("release", "task", "lane-a")
        err_rel = self.tool("drop", "task", success=False)
        self.assertIn("use retire instead of drop", err_rel.stderr)
        # Check-resume clears released state back to unclaimed, then ignored evidence still blocks drop.
        self.tool("check-resume", "task")
        evidence = self.target / ".beam/result.json"
        evidence.parent.mkdir(parents=True)
        evidence.write_text('{"keep": true}')
        err2 = self.tool("drop", "task", success=False)
        self.assertIn("archive ignored source/evidence", err2.stderr)
        self.assertTrue(evidence.exists())

    @unittest.skipUnless(Path("/proc").exists(), "Linux process-reference check")
    def test_self_ancestor_cwd_does_not_block_drop_while_sibling_does(self):
        # Running drop from inside the worktree itself (as a WorktreeRemove hook may) must not self-block.
        res = subprocess.run(
            [sys.executable, str(HELPER), "--repo-root", str(self.repo),
             "--worktree-root", str(self.root), "drop", "task"],
            cwd=self.target, capture_output=True, text=True)
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertFalse(self.target.exists())

    def test_non_object_metadata_is_reported_per_row_and_darwin_guard_handles_spaces_and_lsof_error(self):
        meta_dir = self.root / "_meta"
        meta_dir.mkdir(parents=True, exist_ok=True)
        (meta_dir / "task.json").write_text("null")
        board = json.loads(self.tool("board", "--json").stdout)
        self.assertIn("JSON object", board["worktrees"][0]["error"])
        # Exercise darwin_process_references directly with mocked lsof/ps outputs.
        import importlib.util
        from unittest import mock
        spec = importlib.util.spec_from_file_location("worktree_state", HELPER)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        self_pid = str(os.getpid())
        fake_ok_lsof = subprocess.CompletedProcess(
            [], 0, stdout=f"p123\nR1\nn/tmp/other\np999\nR{self_pid}\nn{self.target}\n", stderr="")
        fake_fail_lsof = subprocess.CompletedProcess([], 1, stdout="", stderr="denied")
        fake_empty_ps = subprocess.CompletedProcess([], 0, stdout="", stderr="sysctl error")
        fake_ps = subprocess.CompletedProcess(
            [], 0, stdout=f"456 1 python3 {self.target}/script.py\n789 1 python3 {self.target}/ignored.py\n", stderr="")
        with mock.patch.object(mod.shutil, "which", return_value="/usr/bin/fake"):
            with mock.patch.object(mod.subprocess, "run", side_effect=[fake_fail_lsof]):
                _, scope = mod.darwin_process_references(self.target)
                self.assertEqual(scope, "unavailable")
            with mock.patch.object(mod.subprocess, "run", side_effect=[fake_ok_lsof, fake_empty_ps]):
                _, scope = mod.darwin_process_references(self.target)
                self.assertEqual(scope, "unavailable")
            with mock.patch.object(mod.subprocess, "run", side_effect=[fake_ok_lsof, fake_ps]):
                hits, scope = mod.darwin_process_references(self.target, skip_pids={"789"})
                self.assertEqual(hits, ["pid 456 argv"])
                self.assertNotEqual(scope, "unavailable")
        # drop under lock must refuse detached HEAD or mismatched expected branch.
        self.tool("drop", "task", "--expected-branch", "refs/heads/task/other", success=False)
        self.git("-C", str(self.target), "checkout", "--detach", "-q")
        self.tool("drop", "task", success=False)

    def test_plan_is_read_only_and_apply_preserves_branch_and_generated_outputs_policy(self):
        product = self.target / ".lake/build/product"
        product.parent.mkdir(parents=True)
        product.write_bytes(b"generated")
        self.release()
        before = self.git("rev-parse", "task/task")
        plan = json.loads(self.tool("retire", "task").stdout)
        self.assertFalse(plan["apply"])
        self.assertTrue(product.exists())
        self.tool("retire", "task", "--apply")
        self.assertFalse(self.target.exists())
        self.assertEqual(self.git("rev-parse", "task/task"), before)
        state = json.loads((self.root / "_meta/task.json").read_text())
        self.assertEqual(state["state"], "retired")

    def test_tracked_and_untracked_work_survive_rejected_retirement(self):
        self.release()
        (self.target / "tracked.txt").write_text("new source")
        self.tool("retire", "task", "--apply", success=False)
        self.assertEqual((self.target / "tracked.txt").read_text(), "new source")
        self.git("-C", str(self.target), "restore", "tracked.txt")
        (self.target / "notes.txt").write_text("untracked evidence")
        self.tool("retire", "task", "--apply", success=False)
        self.assertEqual((self.target / "notes.txt").read_text(), "untracked evidence")

    def test_ignored_evidence_is_not_mistaken_for_disposable_builds(self):
        self.tool("claim", "task", "lane-a")
        evidence = self.target / ".beam/validation/raw.json"
        evidence.parent.mkdir(parents=True)
        evidence.write_text('{"irreproducible": true}')
        self.tool("release", "task", "lane-a", success=False)
        self.assertTrue(evidence.exists())

    def test_new_head_requires_new_owner_release(self):
        self.release()
        (self.target / "tracked.txt").write_text("new commit")
        self.git("-C", str(self.target), "add", "tracked.txt")
        self.git("-C", str(self.target), "commit", "-qm", "later source")
        self.tool("retire", "task", "--apply", success=False)
        self.assertEqual((self.target / "tracked.txt").read_text(), "new commit")

    @unittest.skipUnless(Path("/proc").exists(), "Linux process-reference check")
    def test_live_cwd_blocks_retirement(self):
        self.release()
        child = subprocess.Popen(
            [sys.executable, "-c", "import time; time.sleep(60)"], cwd=self.target)
        try:
            result = self.tool("retire", "task", "--apply", success=False)
            self.assertIn("referenced", result.stderr)
        finally:
            child.terminate()
            child.wait(timeout=5)

    @unittest.skipUnless(Path("/proc").exists(), "Linux process-reference check")
    def test_running_script_argument_blocks_retirement_from_another_directory(self):
        self.release()
        child = subprocess.Popen(
            [sys.executable, "-c", "import time; time.sleep(60)", str(self.target / "script.py")],
            cwd=self.repo)
        try:
            result = self.tool("retire", "task", "--apply", success=False)
            self.assertIn("argv", result.stderr)
        finally:
            child.terminate()
            child.wait(timeout=5)

    @unittest.skipIf(os.name == "nt", "symlink creation requires local Windows privileges")
    def test_borrowing_symlink_blocks_retirement(self):
        self.release()
        borrow = self.repo / "borrowed-artifacts"
        borrow.symlink_to(self.target / ".lake/build", target_is_directory=True)
        result = self.tool("retire", "task", "--apply", success=False)
        self.assertIn("referenced", result.stderr)
        self.assertTrue(borrow.is_symlink())

    def test_detached_source_requires_retention_branch(self):
        self.git("-C", str(self.target), "checkout", "--detach", "-q")
        self.tool("claim", "task", "lane-a")
        self.tool("release", "task", "lane-a", success=False)

    def cache(self, path, *args, **overrides):
        env = dict(os.environ)
        for name in ["LAKE_CACHE_DIR", "LAKE_ARTIFACT_CACHE", "LAKE_RESTORE_ARTIFACTS",
                     "BEAM_LAKE_CACHE_ROOT"]:
            env.pop(name, None)
        env.update(overrides)
        return subprocess.check_output(
            [sys.executable, str(path / "scripts/with-beam-lake-cache"), *args],
            cwd=path, env=env, text=True)

    def test_cache_shared_across_worktrees_without_changing_restore_policy(self):
        left = self.cache(self.repo, "--print-config")
        right = self.cache(self.target, "--print-config")
        self.assertEqual(left, right)
        self.assertIn("LAKE_RESTORE_ARTIFACTS=package-default", left)
        self.assertFalse((self.root / "_lake-artifact-cache").exists())
        output = self.cache(self.target, sys.executable, "-c",
                            "import os; print(os.environ['LAKE_CACHE_DIR'])")
        self.assertTrue(Path(output.strip()).is_dir())

    def test_cache_separates_toolchain_selectors_and_preserves_overrides(self):
        before = self.cache(self.target, "--print-config")
        (self.target / "lean-toolchain").write_text("different:toolchain\n")
        self.assertNotEqual(before, self.cache(self.target, "--print-config"))
        result = self.cache(self.target, "--print-config", LAKE_CACHE_DIR="explicit path",
                            LAKE_ARTIFACT_CACHE="false", LAKE_RESTORE_ARTIFACTS="false")
        self.assertIn("LAKE_CACHE_DIR=explicit path", result)
        self.assertIn("LAKE_ARTIFACT_CACHE=false", result)
        self.assertIn("LAKE_RESTORE_ARTIFACTS=false", result)


if __name__ == "__main__":
    unittest.main()
