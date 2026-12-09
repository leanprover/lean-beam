#!/usr/bin/env bash

# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.
# Author: Emilio J. Gallego Arias

set -euo pipefail

# Maintainer workflow helper for this repository, shared by humans and coding agents
# (Antigravity, Claude Code, Codex). Local contributor tooling, not a public compatibility surface.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Task worktrees always belong to the primary checkout, even when this script runs from a task
# worktree; otherwise each task would nest its own worktree root.
REPO_ROOT="$(git -C "${SCRIPT_DIR}" worktree list --porcelain | awk '/^worktree / { print substr($0, 10); exit }')"
[[ -n "${REPO_ROOT}" ]] || {
  echo "error: could not resolve the primary checkout from ${SCRIPT_DIR}" >&2
  exit 1
}

WORKTREE_ROOT_EXPLICIT=0
if [[ -n "${BEAM_TASK_WORKTREE_ROOT+x}" ]]; then
  WORKTREE_ROOT_EXPLICIT=1
fi
WORKTREE_ROOT="${BEAM_TASK_WORKTREE_ROOT:-${REPO_ROOT}/.worktrees}"
LEGACY_WORKTREE_ROOT="${REPO_ROOT}/.codex-worktrees/lean-beam"
BRANCH_PREFIX="task/"
DEFAULT_BASE_REMOTE="origin"
DEFAULT_BASE_BRANCH="main"

die() {
  echo "error: $*" >&2
  exit 1
}

warn() {
  echo "warning: $*" >&2
}

usage() {
  cat <<'EOF'
Usage:
  ./scripts/task-harness.sh start [--resume] <task-id> [base-ref]
  ./scripts/task-harness.sh adopt <task-id> [base-ref]
  ./scripts/task-harness.sh check
  ./scripts/task-harness.sh list
  ./scripts/task-harness.sh status [--json]
  ./scripts/task-harness.sh board [--json] [--sizes]
  ./scripts/task-harness.sh claim <task-id> <owner> [--client C] [--session ID] [--pr N] [--summary S] [--next N] [--blocked B]
  ./scripts/task-harness.sh handoff <task-id> --from <owner> --to <new-owner> [--client C] [--session ID] [--pr N] [--summary S] [--next N] [--blocked B] [--clear-blocked]
  ./scripts/task-harness.sh checkpoint <task-id> [--owner O] [--client C] [--session ID] [--pr N] [--summary S] [--next N] [--blocked B] [--clear-blocked]
  ./scripts/task-harness.sh release <task-id> <owner>
  ./scripts/task-harness.sh prune-candidates [--json]
  ./scripts/task-harness.sh retire <task-id> [--apply]
  ./scripts/task-harness.sh drop <task-id>
  ./scripts/task-harness.sh hook claude-worktree-create
  ./scripts/task-harness.sh hook claude-worktree-remove

Commands:
  start             Create <root>/<task-id> on branch task/<task-id> from freshly fetched
                    origin/main (or explicit base-ref). Pass --resume to reuse an existing task
                    worktree or retained branch (refuses actively claimed lanes unless
                    BEAM_TASK_OWNER matches). Auto-claims when BEAM_TASK_OWNER is set.
  adopt             Turn the current clean detached worktree (e.g. Codex app / branched workspace)
                    into branch task/<task-id> at HEAD by default (or explicit base-ref).
  check             Verify the current checkout is a dedicated worktree of this repository.
  list              List all git worktrees of this repository.
  status            Report worktree ownership, dirty state, and allocated disk sizes.
  board             Show the multi-agent lane board (owner, client, session, age, PR, branch,
                    next step, blockers) without scanning disk sizes unless --sizes is passed.
  claim             Claim exclusive ownership of a task worktree (and optional lane metadata).
  handoff           Transfer an actively claimed lane (including dirty work) to a new owner.
  checkpoint        Record durable lane handoff metadata (requires matching --owner on active
                    lanes so unrelated sessions cannot overwrite active notes).
  release           Mark a clean, committed task worktree ready for retirement.
  prune-candidates  List released, clean worktrees whose HEAD matches their released head.
  retire            Preview (default) or apply (--apply) safe branch-preserving worktree removal;
                    refuses dirty/untracked work, unknown ignored evidence, live process users,
                    and inbound symlinks.
  drop              Remove a clean, unclaimed task worktree under the primary task root while
                    retaining its branch (also used by the Claude Code WorktreeRemove hook).
  hook              Adapters for Claude Code WorktreeCreate and WorktreeRemove hooks.

start, adopt, and the create hook print only the worktree path on stdout; diagnostics go to stderr.

Environment:
  BEAM_TASK_WORKTREE_ROOT        Task worktree root; must be inside the primary checkout.
                                 Defaults to <primary checkout>/.worktrees.
  BEAM_TASK_ALLOW_PRIMARY=1      Let check pass in the primary checkout.
  BEAM_TASK_OWNER                Auto-claim a newly started/resumed task for this owner.
  BEAM_TASK_CLIENT               Optional client tag recorded on auto-claim (agy, claude, codex).
  BEAM_TASK_SESSION              Optional session/conversation ID recorded on auto-claim.
EOF
}

sanitize_task_id() {
  local task_id="$1"
  local slug
  slug="$(printf '%s' "${task_id}" | tr '/[:space:]' '-' | tr -cd '[:alnum:]._-')"
  [[ -n "${slug}" ]] || die "task id must contain at least one alphanumeric character"
  printf '%s\n' "${slug}"
}

branch_name_for() {
  printf '%s%s\n' "${BRANCH_PREFIX}" "$1"
}

worktree_path_for() {
  printf '%s/%s\n' "${WORKTREE_ROOT}" "$1"
}

realpath_of() {
  python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1"
}

ensure_safe_worktree_root() {
  local resolved_root resolved_repo
  [[ -n "${WORKTREE_ROOT}" ]] || die "BEAM_TASK_WORKTREE_ROOT must not be empty"
  case "${WORKTREE_ROOT}" in
    /*)
      ;;
    *)
      die "BEAM_TASK_WORKTREE_ROOT must be an absolute path: ${WORKTREE_ROOT}"
      ;;
  esac
  resolved_root="$(realpath_of "${WORKTREE_ROOT}")"
  resolved_repo="$(realpath_of "${REPO_ROOT}")"
  [[ "${resolved_root}" != "/" ]] || die "BEAM_TASK_WORKTREE_ROOT must not be /"
  [[ "${resolved_root}" != "${resolved_repo}" ]] || die \
    "BEAM_TASK_WORKTREE_ROOT must not be the primary checkout: ${resolved_root}"
  python3 - "$resolved_repo" "$resolved_root" <<'PY' >/dev/null || \
    die "BEAM_TASK_WORKTREE_ROOT must be inside the primary checkout: ${resolved_root}"
import os, sys
repo, root = sys.argv[1:]
if os.path.commonpath([repo, root]) != repo:
    raise SystemExit(1)
PY
}

ensure_managed_worktree_path() {
  local path="$1"
  local resolved_root resolved_path
  resolved_root="$(realpath_of "${WORKTREE_ROOT}")"
  resolved_path="$(realpath_of "${path}")"
  python3 - "$resolved_root" "$resolved_path" <<'PY' >/dev/null || \
    die "refusing to operate on unmanaged worktree path: ${path}"
import os, sys
root, path = sys.argv[1:]
if os.path.commonpath([root, path]) != root:
    raise SystemExit(1)
PY
}

# Tasks start from their base ref, so primary checkout edits are only a reminder, not a blocker;
# blocking would also fail Claude Code subagent worktrees whenever the primary checkout is dirty.
warn_primary_tracked_edits() {
  [[ -z "$(git -C "${REPO_ROOT}" status --short --untracked-files=no)" ]] || warn \
    "primary checkout ${REPO_ROOT} has tracked edits; they are not part of the new task"
}

ensure_worktree_root() {
  ensure_safe_worktree_root
  mkdir -p "${WORKTREE_ROOT}"
}

lifecycle() {
  ensure_safe_worktree_root
  local extra_args=()
  if [[ "${WORKTREE_ROOT_EXPLICIT}" == "0" && -d "${LEGACY_WORKTREE_ROOT}" ]]; then
    extra_args=(--extra-root "${LEGACY_WORKTREE_ROOT}")
  fi
  python3 "${SCRIPT_DIR}/worktree-state.py" \
    --repo-root "${REPO_ROOT}" \
    --worktree-root "${WORKTREE_ROOT}" \
    ${extra_args[@]+"${extra_args[@]}"} \
    "$@"
}

DEFAULT_BASE_REF="refs/remotes/${DEFAULT_BASE_REMOTE}/${DEFAULT_BASE_BRANCH}"

# Runs a git command that talks to the default base remote. Agents run without a terminal, so it
# fails instead of prompting; unless the user configured an ssh command, ssh also fails fast.
remote_git() {
  if [[ -z "${GIT_SSH_COMMAND:-}${GIT_SSH:-}" ]] && ! git -C "${REPO_ROOT}" config --get core.sshCommand >/dev/null; then
    GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=15" git -C "${REPO_ROOT}" "$@"
  else
    GIT_TERMINAL_PROMPT=0 git -C "${REPO_ROOT}" "$@"
  fi
}

# Fetches DEFAULT_BASE_REF, falling back to the last fetched copy with a warning. Fails when no copy
# exists. The explicit refspec updates the ref even when the configured refspec omits it.
refresh_default_base() {
  if remote_git fetch --quiet "${DEFAULT_BASE_REMOTE}" \
    "+refs/heads/${DEFAULT_BASE_BRANCH}:${DEFAULT_BASE_REF}" >&2; then
    return
  fi
  git -C "${REPO_ROOT}" show-ref --verify --quiet "${DEFAULT_BASE_REF}" || return 1
  warn "could not fetch ${DEFAULT_BASE_REMOTE}/${DEFAULT_BASE_BRANCH}; using the last fetched copy," \
    "$(git -C "${REPO_ROOT}" log -1 --format='%h "%s"' "${DEFAULT_BASE_REF}")"
}

resolve_default_base() {
  refresh_default_base || die \
    "could not fetch ${DEFAULT_BASE_REMOTE}/${DEFAULT_BASE_BRANCH} and no fetched copy exists; pass an explicit base-ref"
  printf '%s\n' "${DEFAULT_BASE_REF}"
}

# Prints the branch checked out in path (empty when detached), or fails unless path is the top
# level of a worktree of this repository.
registered_worktree_branch() {
  local path="$1"
  local toplevel common_dir repo_common_dir
  toplevel="$(git -C "${path}" rev-parse --show-toplevel 2>/dev/null)" || return 1
  [[ "$(realpath_of "${toplevel}")" == "$(realpath_of "${path}")" ]] || return 1
  common_dir="$(git -C "${path}" rev-parse --path-format=absolute --git-common-dir)" || return 1
  repo_common_dir="$(git -C "${REPO_ROOT}" rev-parse --path-format=absolute --git-common-dir)" || return 1
  [[ "$(realpath_of "${common_dir}")" == "$(realpath_of "${repo_common_dir}")" ]] || return 1
  checked_out_branch "${path}"
}

# Prints the branch checked out in path, or nothing when detached. The full ref avoids --short's
# disambiguated output, such as heads/<name> next to a same-name tag.
checked_out_branch() {
  local head_ref
  head_ref="$(git -C "$1" symbolic-ref --quiet HEAD || true)"
  printf '%s\n' "${head_ref#refs/heads/}"
}

branch_exists() {
  git -C "${REPO_ROOT}" show-ref --verify --quiet "refs/heads/$1"
}

# Fails unless path is a task worktree with the task branch checked out.
ensure_task_worktree() {
  local path="$1"
  local branch="$2"
  local current_branch
  current_branch="$(registered_worktree_branch "${path}")" || die \
    "${path} exists but is not a registered git worktree; inspect it and remove it manually"
  [[ "${current_branch}" == "${branch}" ]] || die \
    "task worktree ${path} has ${current_branch:-a detached HEAD} checked out, expected ${branch}"
}

auto_claim_if_configured() {
  local slug="$1"
  [[ -n "${BEAM_TASK_OWNER:-}" ]] || return 0
  local claim_args=(claim "${slug}" "${BEAM_TASK_OWNER}")
  if [[ -n "${BEAM_TASK_CLIENT:-}" ]]; then
    claim_args+=(--client "${BEAM_TASK_CLIENT}")
  fi
  if [[ -n "${BEAM_TASK_SESSION:-}" ]]; then
    claim_args+=(--session "${BEAM_TASK_SESSION}")
  fi
  lifecycle ${claim_args[@]+"${claim_args[@]}"} >/dev/null || die "task ownership claim failed"
}

check_resume_ownership() {
  local slug="$1"
  local owner_args=()
  if [[ -n "${BEAM_TASK_OWNER:-}" ]]; then
    owner_args=(--owner "${BEAM_TASK_OWNER}")
  fi
  lifecycle check-resume "${slug}" ${owner_args[@]+"${owner_args[@]}"} >/dev/null || \
    die "cannot resume task ${slug}"
}

start_task() {
  local task_id="$1"
  local base_ref="$2"
  local resume="$3"
  local skip_auto_claim="${4:-0}"
  local slug branch path
  slug="$(sanitize_task_id "${task_id}")"
  branch="$(branch_name_for "${slug}")"
  path="$(worktree_path_for "${slug}")"

  ensure_worktree_root
  ensure_managed_worktree_path "${path}"
  if [[ "${resume}" == "1" && -n "${base_ref}" ]]; then
    die "--resume reuses an existing task; it cannot be combined with a base-ref"
  fi
  if [[ "${WORKTREE_ROOT_EXPLICIT}" == "0" ]]; then
    local legacy_path="${LEGACY_WORKTREE_ROOT}/${slug}"
    if [[ -e "${legacy_path}" ]] || git -C "${REPO_ROOT}" worktree list --porcelain | grep -qxF "worktree ${legacy_path}"; then
      die "legacy worktree already exists at ${legacy_path}; use that checkout directly (e.g. ./scripts/task-harness.sh claim ${slug} <owner>), retire/prune it, or choose another task id"
    fi
  fi

  if [[ -e "${path}" ]]; then
    ensure_task_worktree "${path}" "${branch}"
    [[ "${resume}" == "1" ]] || die \
      "task worktree already exists: ${path}; pass --resume to reuse it or choose another task id"
    check_resume_ownership "${slug}"
  elif branch_exists "${branch}"; then
    [[ "${resume}" == "1" ]] || die \
      "branch ${branch} already exists; pass --resume to check it out or choose another task id"
    git -C "${REPO_ROOT}" worktree add "${path}" "${branch}" >&2 || die \
      "could not check out ${branch} at ${path}; see the git error above"
    check_resume_ownership "${slug}"
  else
    [[ "${resume}" != "1" ]] || die "nothing to resume: no worktree or branch exists for task ${slug}"
    # Resuming never reads the primary checkout, so only new tasks get the reminder.
    warn_primary_tracked_edits
    [[ -n "${base_ref}" ]] || base_ref="$(resolve_default_base)"
    # --no-track keeps a plain `git push` from targeting the base branch.
    git -C "${REPO_ROOT}" worktree add --no-track -b "${branch}" "${path}" "${base_ref}" >&2 || die \
      "could not create ${branch} at ${path} from ${base_ref}; see the git error above"
  fi
  if [[ "${skip_auto_claim}" != "1" ]]; then
    auto_claim_if_configured "${slug}"
  fi
  report_checkout "${path}" >&2
  printf '%s\n' "${path}"
}

adopt_task() {
  local task_id="$1"
  local base_ref="$2"
  local slug branch path current_branch status
  slug="$(sanitize_task_id "${task_id}")"
  branch="$(branch_name_for "${slug}")"
  path="$(git rev-parse --show-toplevel 2>/dev/null)" || die "run adopt from inside a worktree of this repository"

  current_branch="$(registered_worktree_branch "${path}")" || die \
    "${path} is not a worktree of ${REPO_ROOT}"
  [[ "$(realpath_of "${path}")" != "$(realpath_of "${REPO_ROOT}")" ]] || die \
    "refusing to adopt the primary checkout; use ./scripts/task-harness.sh start <task-id> instead"
  if [[ "${current_branch}" == "${branch}" ]]; then
    [[ -z "${base_ref}" ]] || die \
      "task ${slug} is already adopted; an explicit base-ref requires a fresh detached worktree"
    printf '%s\n' "${path}"
    return
  fi
  [[ -z "${current_branch}" ]] || die \
    "${path} already has branch ${current_branch} checked out; adopt needs a detached HEAD"
  status="$(git -C "${path}" status --porcelain)" || die "could not read the status of ${path}"
  [[ -z "${status}" ]] || die \
    "${path} has uncommitted or untracked changes; adopt needs a clean checkout"
  ! branch_exists "${branch}" || die \
    "branch ${branch} already exists; use ./scripts/task-harness.sh start --resume ${slug} or choose another task id"

  # Default to HEAD so adopting a clean detached app worktree keeps its selected commit unless
  # the caller explicitly passes another base-ref (such as origin/main).
  [[ -n "${base_ref}" ]] || base_ref="HEAD"
  git -C "${path}" switch --quiet --no-track -c "${branch}" "${base_ref}" >&2 || die \
    "could not create ${branch} in ${path} from ${base_ref}; see the git error above"
  report_checkout "${path}" >&2
  printf '%s\n' "${path}"
}

drop_task() {
  local task_id="$1"
  local slug branch path
  slug="$(sanitize_task_id "${task_id}")"
  branch="$(branch_name_for "${slug}")"
  path="$(worktree_path_for "${slug}")"

  ensure_worktree_root
  ensure_managed_worktree_path "${path}"
  [[ -d "${path}" ]] || die \
    "unknown worktree path: ${path}; if its directory was deleted by hand, run git worktree prune"
  ensure_task_worktree "${path}" "${branch}"
  # Hold the per-worktree metadata lock across safeguard validation and `git worktree remove`
  # so a concurrent `claim` cannot race with `drop` or the Claude Code WorktreeRemove hook.
  lifecycle drop "${slug}" --expected-branch "refs/heads/${branch}" || die \
    "could not remove ${path}; see the error above"
  printf 'removed task worktree: %s\nretained branch: %s\n' "${path}" "${branch}" >&2
}

report_checkout() {
  local path="$1"
  printf 'task worktree: %s\n' "${path}"
  printf 'branch: %s\n' "$(checked_out_branch "${path}" | grep . || echo detached)"
  printf 'base: %s\n' "$(git -C "${path}" log -1 --format='%h %s' HEAD)"
  printf 'primary checkout: %s\n' "${REPO_ROOT}"
}

check_checkout() {
  local current branch
  current="$(git rev-parse --show-toplevel 2>/dev/null)" || die "run check from inside a git worktree"
  branch="$(registered_worktree_branch "${current}")" || die \
    "${current} is not a worktree of ${REPO_ROOT}"
  if [[ "$(realpath_of "${current}")" == "$(realpath_of "${REPO_ROOT}")" ]]; then
    [[ "${BEAM_TASK_ALLOW_PRIMARY:-0}" == "1" ]] || die \
      "refusing to work in the primary checkout ${REPO_ROOT}; use ./scripts/task-harness.sh start <task-id> instead"
    printf 'primary checkout override: enabled\n'
  else
    printf 'worktree discipline: dedicated task checkout\n'
  fi
  printf 'checkout: %s\n' "${current}"
  printf 'branch: %s\n' "${branch:-detached}"
  printf 'tracked dirty files: %s\n' "$(git -C "${current}" status --short --untracked-files=no | wc -l | tr -d ' ')"
}

# Prints one string field of the hook JSON object on stdin.
hook_input_field() {
  python3 -c '
import json, sys
value = json.load(sys.stdin).get(sys.argv[1])
if not isinstance(value, str) or not value:
    sys.exit("hook input has no %s field" % sys.argv[1])
print(value)
' "$1"
}

# Claude Code reads the last stdout line as the worktree path and fails creation on a non-zero exit.
claude_worktree_create() {
  local payload name session_id slug resume="0" path
  payload="$(cat)"
  name="$(printf '%s' "${payload}" | hook_input_field name)"
  session_id="$(printf '%s' "${payload}" | python3 -c '
import json, sys
value = json.load(sys.stdin).get("session_id")
if isinstance(value, str) and value:
    print(value)
' 2>/dev/null || true)"
  slug="$(sanitize_task_id "${name}")"
  # The hook runs when Claude Code asks for this name, so an existing task is resumed.
  if [[ -e "$(worktree_path_for "${slug}")" ]] || branch_exists "$(branch_name_for "${slug}")"; then
    resume="1"
  fi
  # Skip BEAM_TASK_OWNER auto-claim on hook-created worktrees so WorktreeRemove can drop
  # ephemeral unclaimed checkouts cleanly, while check-resume still protects actively claimed lanes.
  path="$(start_task "${slug}" "" "${resume}" "1")"
  if [[ -n "${session_id}" ]]; then
    if ! lifecycle checkpoint "${slug}" --client claude --session "${session_id}" >/dev/null 2>&1; then
      if [[ "${resume}" == "1" && -n "${BEAM_TASK_OWNER:-}" ]]; then
        lifecycle checkpoint "${slug}" --owner "${BEAM_TASK_OWNER}" --client claude --session "${session_id}" >/dev/null || \
          die "could not update session checkpoint for ${slug}"
      fi
    fi
  fi
  printf '%s\n' "${path}"
}

# Claude Code keeps the worktree when this exits non-zero and the directory still exists.
claude_worktree_remove() {
  local path resolved_root resolved_path
  path="$(hook_input_field worktree_path)"
  resolved_root="$(realpath_of "${WORKTREE_ROOT}")"
  resolved_path="$(realpath_of "${path}")"
  [[ "$(dirname "${resolved_path}")" == "${resolved_root}" ]] || die \
    "refusing to remove ${path}: it is not a task worktree under ${WORKTREE_ROOT}"
  drop_task "$(basename "${resolved_path}")"
}

# Parses `[--resume] <task-id> [base-ref]` into TASK_ID, BASE_REF, and RESUME.
parse_task_args() {
  TASK_ID=""
  BASE_REF=""
  RESUME="0"
  while [[ "$#" -gt 0 ]]; do
    case "$1" in
      --resume)
        RESUME="1"
        ;;
      -*)
        die "unknown option: $1"
        ;;
      *)
        if [[ -z "${TASK_ID}" ]]; then
          TASK_ID="$1"
        elif [[ -z "${BASE_REF}" ]]; then
          BASE_REF="$1"
        else
          die "unexpected argument: $1"
        fi
        ;;
    esac
    shift
  done
  [[ -n "${TASK_ID}" ]] || die "missing task id"
}

main() {
  [[ "$#" -gt 0 ]] || {
    usage >&2
    exit 1
  }

  local command="$1"
  shift
  case "${command}" in
    start)
      parse_task_args "$@"
      start_task "${TASK_ID}" "${BASE_REF}" "${RESUME}"
      ;;
    adopt)
      parse_task_args "$@"
      [[ "${RESUME}" != "1" ]] || die "adopt does not take --resume"
      adopt_task "${TASK_ID}" "${BASE_REF}"
      ;;
    check)
      [[ "$#" -eq 0 ]] || die "check takes no arguments"
      check_checkout
      ;;
    list)
      git -C "${REPO_ROOT}" worktree list
      ;;
    status|board|claim|handoff|checkpoint|release|prune-candidates|retire)
      lifecycle "${command}" "$@"
      ;;
    drop)
      [[ "$#" -eq 1 && "$1" != -* ]] || die "usage: ./scripts/task-harness.sh drop <task-id>"
      drop_task "$1"
      ;;
    hook)
      case "${1:-}" in
        claude-worktree-create)
          claude_worktree_create
          ;;
        claude-worktree-remove)
          claude_worktree_remove
          ;;
        *)
          die "usage: ./scripts/task-harness.sh hook {claude-worktree-create|claude-worktree-remove}"
          ;;
      esac
      ;;
    -h|--help|help)
      usage
      ;;
    *)
      die "unknown command: ${command}"
      ;;
  esac
}

main "$@"
