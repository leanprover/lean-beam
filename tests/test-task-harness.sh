#!/usr/bin/env bash

# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.
# Author: Emilio J. Gallego Arias

set -euo pipefail

cd "$(dirname "$0")/.."
source_root="$(pwd)"

# shellcheck source=tests/lib/tmp-guards.sh
. tests/lib/tmp-guards.sh
# shellcheck source=tests/lib/assertions.sh
. tests/lib/assertions.sh

tmp_root="$(mktemp -d /tmp/beam-task-harness-XXXXXX)"

cleanup() {
  beam_test_remove_owned_tmp_tree "$tmp_root" beam-task-harness
}
trap cleanup EXIT

# The harness runs against a throwaway repository with a local bare origin, so the test never
# creates worktrees or branches in the checkout under test and does not depend on network access.
unset BEAM_TASK_WORKTREE_ROOT BEAM_TASK_ALLOW_PRIMARY GIT_SSH_COMMAND GIT_SSH
export GIT_CONFIG_GLOBAL="$tmp_root/gitconfig"
export GIT_CONFIG_NOSYSTEM=1
git config --global user.name "Beam Harness Test"
git config --global user.email "beam-harness-test@example.invalid"
git config --global init.defaultBranch main

# Git records resolved paths, and /tmp is a symlink on macOS, so fixture paths use the resolved root.
fixture_root="$(cd "$tmp_root" && pwd -P)"
origin="$fixture_root/origin.git"
repo="$fixture_root/repo"
upstream_clone="$fixture_root/upstream-clone"
git init --quiet --bare "$origin"
git init --quiet "$repo"
mkdir -p "$repo/scripts"
cp "$source_root/scripts/task-harness.sh" "$repo/scripts/"
printf 'fixture\n' > "$repo/README"
# Mirror the repository's ignore rule for the task worktree root.
printf '/.worktrees/\n' > "$repo/.gitignore"
git -C "$repo" add .
git -C "$repo" commit --quiet -m "initial"
git -C "$repo" remote add origin "$origin"
git -C "$repo" push --quiet origin main

harness="$repo/scripts/task-harness.sh"
default_root="$repo/.worktrees"

# Run the harness from a directory (the fixture repo by default), capturing stdout and stderr in
# files under tmp_root. HARNESS_CWD and HARNESS_STDIN select the directory and stdin file.
run_harness() {
  local name="$1"
  shift
  (cd "${HARNESS_CWD:-$repo}" && "$harness" "$@") \
    <"${HARNESS_STDIN:-/dev/null}" >"$tmp_root/$name.out" 2>"$tmp_root/$name.err"
}

expect_harness_ok() {
  local name="$1"
  shift
  if ! run_harness "$name" "$@"; then
    echo "expected harness $* to succeed" >&2
    cat "$tmp_root/$name.err" >&2
    exit 1
  fi
}

expect_harness_fails_with() {
  local name="$1"
  local expected="$2"
  shift 2
  if run_harness "$name" "$@"; then
    echo "expected harness $* to fail" >&2
    cat "$tmp_root/$name.out" >&2
    exit 1
  fi
  assert_contains_literal "$tmp_root/$name.err" "$expected"
}

# Path-printing commands must print exactly the worktree path on stdout.
expect_stdout_path() {
  local name="$1"
  local expected="$2"
  if [ "$(cat "$tmp_root/$name.out")" != "$expected" ]; then
    echo "expected $name stdout to be exactly $expected" >&2
    cat "$tmp_root/$name.out" >&2
    exit 1
  fi
}

expect_same_commit() {
  local label="$1"
  local actual="$2"
  local expected="$3"
  if [ "$(git -C "$repo" rev-parse "$actual")" != "$(git -C "$repo" rev-parse "$expected")" ]; then
    echo "expected $label to be at $expected, got $(git -C "$repo" log -1 --format=%h "$actual")" >&2
    exit 1
  fi
}

expect_branch() {
  if ! git -C "$repo" show-ref --verify --quiet "refs/heads/$1"; then
    echo "expected branch $1 to exist" >&2
    exit 1
  fi
}

commit_in() {
  local path="$1"
  printf '%s\n' "$2" >> "$path/README"
  git -C "$path" commit --quiet -am "$2"
}

# Advance origin/main past the fixture's local main, which is now stale.
git clone --quiet "$origin" "$upstream_clone"
commit_in "$upstream_clone" "upstream change"
git -C "$upstream_clone" push --quiet origin main
upstream_head="$(git -C "$upstream_clone" rev-parse HEAD)"

# start creates a task worktree from freshly fetched origin/main, not stale local main.
expect_harness_ok start start fresh
expect_stdout_path start "$default_root/fresh"
assert_contains_literal "$tmp_root/start.err" "branch: task/fresh"
expect_same_commit "fresh task" task/fresh "$upstream_head"
if git -C "$default_root/fresh" rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' >/dev/null 2>&1; then
  echo "expected task branch not to track the base branch" >&2
  exit 1
fi

# The task worktree's own copy of the harness still uses the primary checkout's root.
(cd "$default_root/fresh" && scripts/task-harness.sh start nested) >"$tmp_root/nested.out" 2>"$tmp_root/nested.err"
expect_stdout_path nested "$default_root/nested"
assert_not_exists "$default_root/fresh/.worktrees"

# The fetch refreshes origin/main even when the configured refspec does not cover it, as in a
# single-branch clone of another branch.
commit_in "$upstream_clone" "second upstream change"
git -C "$upstream_clone" push --quiet origin main
upstream_head="$(git -C "$upstream_clone" rev-parse HEAD)"
git -C "$repo" config remote.origin.fetch "+refs/heads/other:refs/remotes/origin/other"
expect_harness_ok narrow-refspec start narrow-refspec
expect_same_commit "narrow-refspec task" task/narrow-refspec "$upstream_head"
git -C "$repo" config remote.origin.fetch "+refs/heads/*:refs/remotes/origin/*"

# Tracked edits in the primary checkout only produce a warning.
printf 'primary edit\n' >> "$repo/README"
expect_harness_ok dirty-primary start dirty-primary
assert_contains_literal "$tmp_root/dirty-primary.err" "has tracked edits; they are not part of the new task"
expect_same_commit "dirty-primary task" task/dirty-primary "$upstream_head"
git -C "$repo" checkout --quiet -- README

# An explicit base ref is used as given and not fetched.
expect_harness_ok explicit-base start explicit-base main
expect_same_commit "explicit-base task" task/explicit-base main

# When origin is unreachable, the last fetched origin/main is used with a warning.
git -C "$repo" remote set-url origin "$tmp_root/missing-origin.git"
expect_harness_ok offline start offline
assert_contains_literal "$tmp_root/offline.err" "could not fetch origin/main; using the last fetched copy"
expect_same_commit "offline task" task/offline "$upstream_head"
git -C "$repo" remote set-url origin "$origin"

# An existing task worktree is reused only with --resume.
expect_harness_fails_with existing "pass --resume to reuse it" start fresh
expect_harness_ok resume-existing start --resume fresh
expect_stdout_path resume-existing "$default_root/fresh"
expect_harness_fails_with resume-base "cannot be combined with a base-ref" start --resume fresh main
expect_harness_fails_with resume-missing "nothing to resume" start --resume never-created

# An existing task branch without a worktree is checked out only with --resume.
git -C "$repo" worktree remove "$default_root/explicit-base"
expect_harness_fails_with existing-branch "branch task/explicit-base already exists" start explicit-base
expect_harness_ok resume-branch start --resume explicit-base
expect_same_commit "resumed task" task/explicit-base main

# A worktree path with another branch checked out is neither reused nor dropped.
git -C "$default_root/offline" switch --quiet -c other-work
expect_harness_fails_with wrong-branch-start "expected task/offline" start --resume offline
expect_harness_fails_with wrong-branch-drop "expected task/offline" drop offline
git -C "$default_root/offline" switch --quiet task/offline

# A plain directory at a task path is not treated as a worktree.
mkdir -p "$default_root/plain-dir"
expect_harness_fails_with plain-dir "is not a registered git worktree" start --resume plain-dir

# drop removes only the clean checkout, preserving unpushed committed work and remote refs.
commit_in "$default_root/fresh" "local task work"
fresh_commit="$(git -C "$repo" rev-parse refs/heads/task/fresh)"
git -C "$repo" update-ref refs/remotes/origin/pr/7 HEAD
expect_harness_ok drop-unpushed drop fresh
assert_not_exists "$default_root/fresh"
expect_branch task/fresh
expect_same_commit "retained unpushed work" refs/heads/task/fresh "$fresh_commit"
assert_contains_literal "$tmp_root/drop-unpushed.err" "retained branch: task/fresh"
if ! git -C "$repo" show-ref --verify --quiet refs/remotes/origin/pr/7; then
  echo "expected drop to keep refs/remotes/origin/pr/7" >&2
  exit 1
fi
expect_harness_ok resume-dropped start --resume fresh
expect_same_commit "resumed committed work" refs/heads/task/fresh "$fresh_commit"

# A commit arriving after validation but before removal stays reachable from its branch.
expect_harness_ok race-start start race main
race_bin="$tmp_root/race-bin"
mkdir -p "$race_bin"
real_git="$(command -v git)"
cat > "$race_bin/git" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
prev=""
target=""
for arg in "$@"; do
  if [[ "$prev" == "worktree:remove" ]]; then
    target="$arg"
    break
  elif [[ "$prev" == "worktree" && "$arg" == "remove" ]]; then
    prev="worktree:remove"
  else
    prev="$arg"
  fi
done
if [[ -n "$target" ]]; then
  printf 'late unpushed work\n' >> "$target/README"
  "$HARNESS_REAL_GIT" -C "$target" commit --quiet -am "late unpushed work"
  "$HARNESS_REAL_GIT" -C "$target" rev-parse HEAD > "$HARNESS_RACE_ROOT/late-commit"
fi
exec "$HARNESS_REAL_GIT" "$@"
SH
chmod +x "$race_bin/git"
PATH="$race_bin:$PATH" HARNESS_REAL_GIT="$real_git" HARNESS_RACE_ROOT="$tmp_root" \
  expect_harness_ok drop-race drop race
assert_not_exists "$default_root/race"
expect_branch task/race
expect_same_commit "late work retained" refs/heads/task/race "$(cat "$tmp_root/late-commit")"

# There is no force mode; dirty and untracked work still blocks ordinary removal.
expect_harness_fails_with drop-force "usage: ./scripts/task-harness.sh drop <task-id>" drop --force fresh
assert_file "$default_root/fresh/README"
printf 'uncommitted\n' >> "$default_root/explicit-base/README"
expect_harness_fails_with drop-dirty "contains modified or untracked files" drop explicit-base
assert_file "$default_root/explicit-base/README"
expect_branch task/explicit-base
printf 'untracked\n' > "$default_root/fresh/untracked"
expect_harness_fails_with drop-untracked "contains modified or untracked files" drop fresh
assert_file "$default_root/fresh/untracked"
expect_branch task/fresh

# status.showUntrackedFiles=no must not let drop or adopt ignore untracked files.
git -C "$repo" config status.showUntrackedFiles no
expect_harness_fails_with drop-untracked-config "contains modified or untracked files" drop fresh
assert_file "$default_root/fresh/untracked"
dirty_config_external="$fixture_root/dirty-config-external"
git -C "$repo" worktree add --quiet --detach "$dirty_config_external" main
printf 'hidden-untracked\n' > "$dirty_config_external/hidden"
HARNESS_CWD="$dirty_config_external" expect_harness_fails_with adopt-untracked-config \
  "adopt needs a clean checkout" adopt hidden-config
git -C "$repo" config --unset status.showUntrackedFiles

# A task directory deleted by hand is reported with the git command that cleans it up.
expect_harness_ok removed-dir start removed-dir
rm -rf -- "$default_root/removed-dir"
expect_harness_fails_with removed-dir-drop "run git worktree prune" drop removed-dir
git -C "$repo" worktree prune

# Without a user ssh setting, the fetch uses non-interactive ssh with a connect timeout; a user's
# GIT_SSH wrapper is left alone. Fake ssh programs record their arguments without any network.
fake_bin="$tmp_root/fake-bin"
mkdir -p "$fake_bin"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/fake-ssh.log"\nexit 1\n' "$tmp_root" > "$fake_bin/ssh"
printf '#!/bin/sh\nprintf "wrapper %%s\\n" "$*" >> "%s/fake-wrapper.log"\nexit 1\n' "$tmp_root" > "$fake_bin/ssh-wrapper"
chmod +x "$fake_bin/ssh" "$fake_bin/ssh-wrapper"
git -C "$repo" remote set-url origin "harness-test.invalid:repo.git"
PATH="$fake_bin:$PATH" expect_harness_ok ssh-default start ssh-default
assert_contains_literal "$tmp_root/fake-ssh.log" "BatchMode=yes -o ConnectTimeout=15"
rm -f -- "$tmp_root/fake-ssh.log"
PATH="$fake_bin:$PATH" GIT_SSH="$fake_bin/ssh-wrapper" expect_harness_ok ssh-wrapper start ssh-wrapper
assert_contains_literal "$tmp_root/fake-wrapper.log" "wrapper "
assert_not_exists "$tmp_root/fake-ssh.log"

# drop works offline without even a cached base and leaves committed work on its branch.
commit_in "$default_root/ssh-default" "unmerged offline work"
offline_commit="$(git -C "$repo" rev-parse refs/heads/task/ssh-default)"
saved_base="$(git -C "$repo" rev-parse origin/main)"
git -C "$repo" update-ref -d refs/remotes/origin/main
rm -f -- "$tmp_root/fake-ssh.log" "$tmp_root/fake-wrapper.log"
PATH="$fake_bin:$PATH" expect_harness_ok drop-offline drop ssh-default
assert_not_exists "$default_root/ssh-default"
expect_branch task/ssh-default
expect_same_commit "offline work retained" refs/heads/task/ssh-default "$offline_commit"
assert_not_exists "$tmp_root/fake-ssh.log"
assert_not_exists "$tmp_root/fake-wrapper.log"
git -C "$repo" update-ref refs/remotes/origin/main "$saved_base"
git -C "$repo" remote set-url origin "$origin"

# A failure inside start stops it with one error instead of continuing with an empty base.
git -C "$repo" remote set-url origin "$tmp_root/missing-origin.git"
saved_base="$(git -C "$repo" rev-parse origin/main)"
git -C "$repo" update-ref -d refs/remotes/origin/main
expect_harness_fails_with start-no-base "no fetched copy exists" start no-base
assert_not_contains "$tmp_root/start-no-base.err" "invalid reference"
assert_not_exists "$default_root/no-base"
git -C "$repo" update-ref refs/remotes/origin/main "$saved_base"
git -C "$repo" remote set-url origin "$origin"

# Resuming with tracked edits in the primary checkout does not repeat the new-task warning.
printf 'primary edit\n' >> "$repo/README"
expect_harness_ok dirty-primary-resume start --resume explicit-base
assert_not_contains "$tmp_root/dirty-primary-resume.err" "has tracked edits"
git -C "$repo" checkout --quiet -- README

# adopt turns a clean detached worktree made by another tool into a task branch at HEAD by default.
external="$fixture_root/external-worktree"
git -C "$repo" worktree add --quiet --detach "$external" main
HARNESS_CWD="$external" expect_harness_ok adopt adopt adopted
expect_stdout_path adopt "$external"
expect_same_commit "adopted task" task/adopted main
if [ "$(git -C "$external" symbolic-ref --short HEAD)" != "task/adopted" ]; then
  echo "expected adopt to check out task/adopted in place" >&2
  exit 1
fi
HARNESS_CWD="$external" expect_harness_ok adopt-again adopt adopted
expect_stdout_path adopt-again "$external"
HARNESS_CWD="$external" expect_harness_fails_with adopt-again-base "an explicit base-ref requires a fresh detached worktree" \
  adopt adopted main
HARNESS_CWD="$external" expect_harness_fails_with adopt-again-invalid-base "an explicit base-ref requires a fresh detached worktree" \
  adopt adopted nonexistent-ref
expect_same_commit "repeated adoption preserves the selected commit" refs/heads/task/adopted main
HARNESS_CWD="$external" expect_harness_fails_with adopt-other "already has branch task/adopted checked out" \
  adopt another

# An explicit base-ref (e.g. origin/main) switches a fresh detached worktree onto that ref.
explicit_external="$fixture_root/explicit-external-worktree"
git -C "$repo" worktree add --quiet --detach "$explicit_external" main
HARNESS_CWD="$explicit_external" expect_harness_ok adopt-explicit adopt adopted-explicit origin/main
expect_stdout_path adopt-explicit "$explicit_external"
expect_same_commit "explicit adopted task" task/adopted-explicit "$upstream_head"

# Default adoption keeps HEAD offline without contacting an unavailable origin.
offline_external="$fixture_root/offline-external-worktree"
git -C "$repo" worktree add --quiet --detach "$offline_external" main
origin_url="$(git -C "$repo" remote get-url origin)"
git -C "$repo" remote set-url origin "$fixture_root/missing-origin.git"
HARNESS_CWD="$offline_external" expect_harness_ok adopt-offline adopt adopted-offline
expect_stdout_path adopt-offline "$offline_external"
expect_same_commit "offline adopted task" task/adopted-offline main
assert_not_contains "$tmp_root/adopt-offline.err" "could not fetch"
git -C "$repo" remote set-url origin "$origin_url"

HARNESS_CWD="$repo" expect_harness_fails_with adopt-primary "refusing to adopt the primary checkout" adopt primary
dirty_external="$fixture_root/dirty-external-worktree"
git -C "$repo" worktree add --quiet --detach "$dirty_external" main
printf 'stray\n' > "$dirty_external/stray"
HARNESS_CWD="$dirty_external" expect_harness_fails_with adopt-dirty "adopt needs a clean checkout" adopt dirty
HARNESS_CWD="$tmp_root" expect_harness_fails_with adopt-outside "run adopt from inside a worktree" adopt outside

# The Claude Code WorktreeCreate hook starts a task from the hook name and prints only its path.
printf '{"hook_event_name":"WorktreeCreate","cwd":"%s","name":"bold-oak-a3f2"}\n' "$repo" > "$tmp_root/create.json"
HARNESS_STDIN="$tmp_root/create.json" expect_harness_ok hook-create hook claude-worktree-create
expect_stdout_path hook-create "$default_root/bold-oak-a3f2"
expect_same_commit "hook task" task/bold-oak-a3f2 "$upstream_head"
# Asking for the same name again resumes the task instead of failing.
HARNESS_STDIN="$tmp_root/create.json" expect_harness_ok hook-create-again hook claude-worktree-create
expect_stdout_path hook-create-again "$default_root/bold-oak-a3f2"
printf '{"hook_event_name":"WorktreeCreate"}\n' > "$tmp_root/create-no-name.json"
HARNESS_STDIN="$tmp_root/create-no-name.json" expect_harness_fails_with hook-create-no-name \
  "hook input has no name field" hook claude-worktree-create

# The WorktreeRemove hook preserves dirty worktrees and refuses unmanaged paths.
commit_in "$default_root/bold-oak-a3f2" "hook task work"
printf '{"hook_event_name":"WorktreeRemove","worktree_path":"%s"}\n' "$default_root/bold-oak-a3f2" > "$tmp_root/remove.json"
printf 'uncommitted\n' >> "$default_root/bold-oak-a3f2/README"
HARNESS_STDIN="$tmp_root/remove.json" expect_harness_fails_with hook-remove-dirty \
  "contains modified or untracked files" hook claude-worktree-remove
assert_file "$default_root/bold-oak-a3f2/README"
printf '{"hook_event_name":"WorktreeRemove","worktree_path":"%s"}\n' "$external" > "$tmp_root/remove-external.json"
HARNESS_STDIN="$tmp_root/remove-external.json" expect_harness_fails_with hook-remove-external \
  "is not a task worktree under" hook claude-worktree-remove
assert_file "$external/README"
git -C "$default_root/bold-oak-a3f2" commit --quiet -am "complete hook task work"
hook_commit="$(git -C "$repo" rev-parse refs/heads/task/bold-oak-a3f2)"
HARNESS_STDIN="$tmp_root/remove.json" expect_harness_ok hook-remove hook claude-worktree-remove
assert_not_exists "$default_root/bold-oak-a3f2"
expect_branch task/bold-oak-a3f2
expect_same_commit "hook retains unpushed commits" refs/heads/task/bold-oak-a3f2 "$hook_commit"
HARNESS_STDIN="$tmp_root/create.json" expect_harness_ok hook-recreate hook claude-worktree-create
expect_stdout_path hook-recreate "$default_root/bold-oak-a3f2"
expect_same_commit "hook resumes retained branch" refs/heads/task/bold-oak-a3f2 "$hook_commit"

# check reports a dedicated task worktree and refuses the primary checkout without an override.
HARNESS_CWD="$default_root/nested" expect_harness_ok check-task check
assert_contains_literal "$tmp_root/check-task.out" "worktree discipline: dedicated task checkout"
expect_harness_fails_with check-primary "use ./scripts/task-harness.sh start <task-id> instead" check
BEAM_TASK_ALLOW_PRIMARY=1 expect_harness_ok check-primary-override check
assert_contains_literal "$tmp_root/check-primary-override.out" "primary checkout override: enabled"
unrelated_repo="$fixture_root/unrelated-repo"
git init --quiet "$unrelated_repo"
HARNESS_CWD="$unrelated_repo" expect_harness_fails_with check-unrelated "is not a worktree of" check
HARNESS_CWD="$unrelated_repo" BEAM_TASK_ALLOW_PRIMARY=1 \
  expect_harness_fails_with check-unrelated-override "is not a worktree of" check
HARNESS_CWD="$tmp_root" expect_harness_fails_with check-outside "run check from inside a git worktree" check
HARNESS_CWD="$external" expect_harness_ok check-adopted check

# start refuses creating a duplicate checkout when a legacy .codex-worktrees/lean-beam task exists.
mkdir -p "$repo/.codex-worktrees/lean-beam/legacy-lane"
expect_harness_fails_with legacy-collision "legacy worktree already exists at" start legacy-lane
assert_not_exists "$default_root/legacy-lane"

# WorktreeRemove refuses paths whose raw basename would sanitize into a different sibling checkout
# or whose JSON path contains a newline.
expect_harness_ok hook-sibling start hook-target main
mkdir -p "$default_root/hook target"
printf '{"hook_event_name":"WorktreeRemove","worktree_path":"%s"}\n' "$default_root/hook target" > "$tmp_root/remove-space.json"
HARNESS_STDIN="$tmp_root/remove-space.json" expect_harness_fails_with hook-remove-space \
  "does not match a managed task id" hook claude-worktree-remove
printf '{"hook_event_name":"WorktreeRemove","worktree_path":"%s\\n"}\n' "$default_root/hook-target" > "$tmp_root/remove-newline.json"
HARNESS_STDIN="$tmp_root/remove-newline.json" expect_harness_fails_with hook-remove-newline \
  "contains a newline" hook claude-worktree-remove
assert_file "$default_root/hook-target/README"
rmdir "$default_root/hook target"
expect_harness_ok drop-hook-sibling drop hook-target

# BEAM_TASK_WORKTREE_ROOT overrides the default root inside the primary checkout and canonicalizes symlinks.
override_root="$repo/.worktrees-override"
BEAM_TASK_WORKTREE_ROOT="$override_root" expect_harness_ok override start override-task
expect_stdout_path override "$override_root/override-task"
mkdir -p "$repo/.worktrees-real"
ln -s .worktrees-real "$repo/.worktrees-alias"
printf '{"hook_event_name":"WorktreeCreate","cwd":"%s","name":"alias-task"}\n' "$repo" > "$tmp_root/create-alias.json"
BEAM_TASK_WORKTREE_ROOT="$repo/.worktrees-alias" HARNESS_STDIN="$tmp_root/create-alias.json" \
  expect_harness_ok hook-alias hook claude-worktree-create
expect_stdout_path hook-alias "$repo/.worktrees-real/alias-task"

# Nested worktree roots (including under trailing-space worktree names) and dropping a parent
# containing a nested worktree are refused.
BEAM_TASK_WORKTREE_ROOT="$default_root/nested/.nested-root" expect_harness_fails_with nested-root \
  "outside any task worktree" start nested-child
git -C "$repo" worktree add --quiet --detach "$default_root/trailing-space " main
BEAM_TASK_WORKTREE_ROOT="$default_root/trailing-space /.nested-root" expect_harness_fails_with nested-root-space \
  "outside any task worktree" start nested-space-child
git -C "$repo" worktree remove "$default_root/trailing-space "
expect_harness_ok parent-wt start parent-wt main
git -C "$repo" worktree add --quiet --detach "$default_root/parent-wt/.worktrees/child" main
expect_harness_fails_with drop-parent-nested "another registered worktree lies inside it" drop parent-wt
assert_file "$default_root/parent-wt/.worktrees/child/README"
git -C "$repo" worktree remove "$default_root/parent-wt/.worktrees/child"
rmdir "$default_root/parent-wt/.worktrees"
expect_harness_ok drop-parent-clean drop parent-wt

# start with explicit HEAD from inside a task worktree resolves HEAD in that invoking worktree,
# not in the primary checkout.
commit_in "$default_root/nested" "nested-only commit"
nested_head="$(git -C "$default_root/nested" rev-parse HEAD)"
HARNESS_CWD="$default_root/nested" expect_harness_ok start-from-nested-head start child-from-nested HEAD
expect_same_commit "child from nested HEAD" task/child-from-nested "$nested_head"
expect_harness_ok drop-child-from-nested drop child-from-nested

# drop refuses removing a task worktree from inside that same worktree.
HARNESS_CWD="$default_root/nested" expect_harness_fails_with drop-self \
  "refusing to drop" drop nested
assert_file "$default_root/nested/README"

# Non-canonical task IDs (slashes, spaces) are rejected before lookup or mutation so they cannot
# alias an existing canonical checkout in WorktreeCreate or drop.
expect_harness_ok alias-target start fix-cache main
printf 'notes\n' > "$default_root/fix-cache/notes.txt"
printf '{"hook_event_name":"WorktreeCreate","cwd":"%s","name":"fix/cache"}\n' "$repo" > "$tmp_root/create-slash.json"
HARNESS_STDIN="$tmp_root/create-slash.json" expect_harness_fails_with hook-create-slash \
  "invalid task id" hook claude-worktree-create
printf '{"hook_event_name":"WorktreeCreate","cwd":"%s","name":"fix cache"}\n' "$repo" > "$tmp_root/create-space.json"
HARNESS_STDIN="$tmp_root/create-space.json" expect_harness_fails_with hook-create-space \
  "invalid task id" hook claude-worktree-create
expect_harness_ok alias-clean-target start docs-tutorial main
expect_harness_fails_with drop-slash-alias "invalid task id" drop docs/tutorial
expect_harness_fails_with drop-space-alias "invalid task id" drop "docs tutorial"
assert_file "$default_root/docs-tutorial/README"
expect_harness_ok drop-alias-clean-target drop docs-tutorial

# Unsafe/reserved task ids and worktree roots are rejected.
expect_harness_fails_with dot-task-id "must start with an alphanumeric character" start .
expect_harness_fails_with dotdot-task-id "must start with an alphanumeric character" start ..
expect_harness_fails_with cache-task-id "must start with an alphanumeric character" start _lake-artifact-cache
BEAM_TASK_WORKTREE_ROOT="/" expect_harness_fails_with unsafe-root \
  "BEAM_TASK_WORKTREE_ROOT must not be /" start unsafe-root
BEAM_TASK_WORKTREE_ROOT="$tmp_root/outside-repo" expect_harness_fails_with outside-root \
  "BEAM_TASK_WORKTREE_ROOT must be inside the primary checkout" start outside-root

echo "task harness tests passed"
