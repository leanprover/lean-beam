# Claude Code Project Memory

@AGENTS.md

## Claude Code Worktrees

- Start isolated sessions with `claude --worktree <task-id>` or the `EnterWorktree` tool rather
  than running `./scripts/task-harness.sh start` from a sandboxed shell; `.claude/settings.json`
  routes built-in worktrees through the harness outside the sandbox.
- Subagent worktrees (`isolation: "worktree"`) branch from `origin/main` and are not automatically
  deleted by Claude Code; remove finished unclaimed ones with `./scripts/task-harness.sh drop <id>`.
- Harness commands that write to `.git/worktrees` or `.worktrees/_meta` (`start`, `claim`,
  `handoff`, `checkpoint`, `release`, `retire`, `drop`) must run unsandboxed.
- Never `retire` or `drop` the worktree your current session is running inside.
