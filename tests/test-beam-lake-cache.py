#!/usr/bin/env python3

# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.

"""Exercise scripts/with-beam-lake-cache across disposable Git worktrees, without Lean builds."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[1]
CACHE = REPO / "scripts/with-beam-lake-cache"


class BeamLakeCacheTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="beam-lake-cache-")
        self.addCleanup(self.temp.cleanup)
        self.repo = Path(self.temp.name) / "repo with spaces"
        self.repo.mkdir()
        self.root = self.repo / ".worktrees"
        self.git("init", "-q", "-b", "main")
        (self.repo / ".gitignore").write_text(".lake/\n.worktrees/\n")
        (self.repo / "lean-toolchain").write_text("leanprover/lean4:v4.36.0\n")
        (self.repo / "scripts").mkdir()
        dest = self.repo / "scripts/with-beam-lake-cache"
        shutil.copyfile(CACHE, dest)
        dest.chmod(0o755)
        self.git("add", ".")
        self.git("commit", "-qm", "fixture")
        self.target = self.root / "task"
        self.git("worktree", "add", "-q", "-b", "task/task", str(self.target), "HEAD")

    def git(self, *args):
        return subprocess.check_output(
            ["git", "-c", "gc.auto=0", "-c", "maintenance.auto=false",
             "-c", "commit.gpgsign=false", "-c", "user.name=Fixture",
             "-c", "user.email=fixture@example.invalid", *args], cwd=self.repo)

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
