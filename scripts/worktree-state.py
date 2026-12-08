#!/usr/bin/env python3

# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.

"""Local worktree ownership, durable lane checkpoints, and branch-preserving retirement."""

import argparse
from contextlib import contextmanager
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def git(repo, *args):
    return subprocess.check_output(
        ["git", "-c", "gc.auto=0", "-c", "maintenance.auto=false", *args], cwd=repo)


def now():
    return datetime.now(timezone.utc).isoformat()


def worktrees(repo):
    result = []
    output = git(repo, "worktree", "list", "--porcelain").decode().strip()
    if not output:
        return result
    for block in output.split("\n\n"):
        fields = dict(line.split(" ", 1) for line in block.splitlines() if " " in line)
        if "worktree" in fields:
            result.append(fields)
    return result


def allocated(path):
    """Allocated regular-file bytes; hardlinks counted once within this row."""
    seen = set()
    size = 0
    for directory, dirs, files in os.walk(path, followlinks=False):
        dirs[:] = [name for name in dirs if not (Path(directory) / name).is_symlink()]
        for name in files:
            file = Path(directory) / name
            try:
                info = file.lstat()
            except FileNotFoundError:
                continue
            key = info.st_dev, info.st_ino
            if file.is_file() and not file.is_symlink() and key not in seen:
                seen.add(key)
                size += info.st_blocks * 512 if hasattr(info, "st_blocks") else info.st_size
    return size


def dirty(repo, path):
    return bool(git(repo, "-C", str(path), "status", "--porcelain=v1", "-z"))


GENERATED_PREFIXES = (
    ".lake/build/", ".lake/toolchain-build/", ".lake/config/",
    ".beam/lake-cache/", ".review/lake-cache/", ".review/lab-lake-cache/",
)
GENERATED_FILES = {".lake/lakefile.olean", ".lake/lakefile.olean.trace"}


def unknown_ignored(repo, path):
    ignored = git(repo, "-C", str(path), "ls-files", "--others", "--ignored",
                  "--exclude-standard", "-z").decode().split("\0")
    return [name for name in ignored if name and name not in GENERATED_FILES
            and not name.startswith(GENERATED_PREFIXES)]


def process_references(path):
    """Best effort: owner release must also settle inaccessible borrowers."""
    proc = Path("/proc")
    if not proc.is_dir():
        return [], "unavailable"
    hits = []
    unreadable = 0
    for process in proc.iterdir():
        if not process.name.isdigit():
            continue
        for item in [process / "cwd", process / "exe"]:
            try:
                if Path(os.readlink(item)).is_relative_to(path):
                    hits.append(f"pid {process.name} {item.name}")
            except (OSError, ValueError):
                pass
        try:
            for item in (process / "fd").iterdir():
                try:
                    if Path(os.readlink(item)).is_relative_to(path):
                        hits.append(f"pid {process.name} fd")
                except (OSError, ValueError):
                    pass
        except OSError:
            unreadable += 1
        try:
            for line in (process / "maps").read_text().splitlines():
                fields = line.split(maxsplit=5)
                if len(fields) == 6 and fields[5].startswith("/"):
                    mapped = Path(fields[5].removesuffix(" (deleted)"))
                    if mapped.is_relative_to(path):
                        hits.append(f"pid {process.name} maps")
        except OSError:
            unreadable += 1
        try:
            for value in (process / "cmdline").read_bytes().split(b"\0"):
                argument = os.fsdecode(value)
                if argument.startswith("/") and Path(argument).is_relative_to(path):
                    hits.append(f"pid {process.name} argv")
        except OSError:
            unreadable += 1
    return sorted(set(hits)), f"accessible /proc surfaces; {unreadable} unavailable reads"


def inbound_links(repo, target):
    hits = []
    for directory, dirs, files in os.walk(repo, followlinks=False):
        here = Path(directory)
        if here == target or here == repo / ".git":
            dirs[:] = []
            continue
        for name in dirs + files:
            entry = here / name
            if entry.is_symlink() and entry.resolve().is_relative_to(target):
                hits.append(str(entry))
        dirs[:] = [name for name in dirs if not (here / name).is_symlink()]
    return hits


@contextmanager
def locked_metadata(file):
    if file.parent.is_symlink() or file.is_symlink():
        raise ValueError("refusing symlinked ownership metadata")
    file.parent.mkdir(parents=True, exist_ok=True)
    lock = file.with_suffix(".lock")
    descriptor = os.open(lock, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    os.close(descriptor)
    try:
        yield
    finally:
        lock.unlink()


def save(file, value):
    fd, temporary = tempfile.mkstemp(dir=file.parent, prefix=".state-")
    try:
        with os.fdopen(fd, "w") as stream:
            json.dump(value, stream, indent=2)
            stream.write("\n")
        os.replace(temporary, file)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def validate_root(repo, raw_root):
    root = raw_root.resolve()
    if root == repo or not root.is_relative_to(repo) or root.is_relative_to(repo / ".git"):
        raise ValueError(f"worktree root must be a separate directory inside the repository: {root}")
    return root


def add_checkpoint_flags(parser):
    parser.add_argument("--client", help="Owning client label (e.g. agy, codex, claude, human)")
    parser.add_argument("--session", dest="session_id", help="Client session or conversation identifier")
    parser.add_argument("--pr", help="Associated pull request number or reference")
    parser.add_argument("--summary", help="Short status summary for this lane")
    parser.add_argument("--next", dest="next_step", help="Concrete next action on resume")
    parser.add_argument("--blocked", dest="blocked_on", help="Current blocker, if any")
    parser.add_argument("--clear-blocked", action="store_true", help="Clear any recorded blocker")


def apply_checkpoint_fields(state, args, timestamp):
    changed = False
    for attr, key in [
        ("client", "client"),
        ("session_id", "session_id"),
        ("pr", "pr"),
        ("summary", "summary"),
        ("next_step", "next_step"),
        ("blocked_on", "blocked_on"),
    ]:
        value = getattr(args, attr, None)
        if value is not None:
            state[key] = value
            changed = True
    if getattr(args, "clear_blocked", False):
        state.pop("blocked_on", None)
        changed = True
    if changed:
        state["checkpointed_at"] = timestamp
    return changed


def format_pr(pr):
    if pr is None or pr == "":
        return "-"
    text = str(pr).strip()
    return text if text.startswith("#") else f"#{text}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-root", type=Path, required=True)
    parser.add_argument("--worktree-root", type=Path, required=True)
    parser.add_argument("--extra-root", type=Path, action="append", default=[])
    commands = parser.add_subparsers(dest="command", required=True)
    for command in ["status", "prune-candidates", "board"]:
        commands.add_parser(command).add_argument("--json", action="store_true")
    claim_cmd = commands.add_parser("claim")
    claim_cmd.add_argument("name")
    claim_cmd.add_argument("owner")
    add_checkpoint_flags(claim_cmd)
    checkpoint_cmd = commands.add_parser("checkpoint")
    checkpoint_cmd.add_argument("name")
    checkpoint_cmd.add_argument("--owner", help="Claim or assert lane owner while checkpointing")
    add_checkpoint_flags(checkpoint_cmd)
    release_cmd = commands.add_parser("release")
    release_cmd.add_argument("name")
    release_cmd.add_argument("owner")
    retire_cmd = commands.add_parser("retire")
    retire_cmd.add_argument("name")
    retire_cmd.add_argument("--apply", action="store_true")
    args = parser.parse_args()

    repo = args.repo_root.resolve()
    primary_root = validate_root(repo, args.worktree_root)
    roots = [primary_root]
    for extra in args.extra_root:
        resolved = validate_root(repo, extra)
        if resolved not in roots:
            roots.append(resolved)

    root_set = set(roots)
    entries = []
    for item in worktrees(repo):
        wt_path = Path(item["worktree"]).resolve()
        if wt_path.parent in root_set:
            entries.append((wt_path.parent, wt_path, item))

    def metadata(root_dir, name):
        file = root_dir / "_meta" / (name + ".json")
        return json.loads(file.read_text()) if file.exists() else {}

    if args.command in ["status", "prune-candidates", "board"]:
        rows = []
        for root_dir, wt_path, item in entries:
            state = metadata(root_dir, wt_path.name)
            changed = dirty(repo, wt_path)
            candidate = (state.get("state") == "released" and not changed
                         and state.get("released_head") == item["HEAD"])
            if args.command == "prune-candidates" and not candidate:
                continue
            rows.append(dict(
                name=wt_path.name,
                path=str(wt_path),
                root=str(root_dir),
                head=item["HEAD"],
                branch=item.get("branch"),
                owner=state.get("owner"),
                client=state.get("client"),
                session_id=state.get("session_id"),
                pr=state.get("pr"),
                state=state.get("state", "unclaimed"),
                dirty=changed,
                summary=state.get("summary"),
                next_step=state.get("next_step"),
                blocked_on=state.get("blocked_on"),
                updated_at=state.get("updated_at"),
                checkpointed_at=state.get("checkpointed_at"),
                allocated_bytes=allocated(wt_path),
                retirement_candidate=candidate,
            ))
        if args.command == "board":
            def board_key(row):
                has_meta = bool(row["owner"] or row["summary"] or row["next_step"]
                                or row["blocked_on"] or row["pr"])
                tier = 0 if (row["state"] == "active" or has_meta) else (1 if row["dirty"] else 2)
                return (tier, -row["allocated_bytes"], row["name"])
            rows.sort(key=board_key)
        else:
            rows.sort(key=lambda row: row["allocated_bytes"], reverse=True)
        if args.json:
            print(json.dumps({
                "schema_version": 1,
                "repo_root": str(repo),
                "worktree_roots": [str(r) for r in roots],
                "worktrees": rows,
                "sizes": "allocated per row; not additive across hardlinks",
            }, indent=2))
        elif args.command == "board":
            print("state       dirty pr     client  owner             GiB     worktree")
            for row in rows:
                print(
                    f'{row["state"]:11} {str(row["dirty"]):5} {format_pr(row["pr"]):6} '
                    f'{(row["client"] or "-"):7} {(row["owner"] or "-"):17} '
                    f'{row["allocated_bytes"] / 2**30:7.2f} {row["name"]}'
                )
                details = []
                if row["session_id"]:
                    details.append(f'session={row["session_id"]}')
                if row["summary"]:
                    details.append(f'summary={row["summary"]}')
                if row["next_step"]:
                    details.append(f'next={row["next_step"]}')
                if row["blocked_on"]:
                    details.append(f'blocked={row["blocked_on"]}')
                if details:
                    print("  " + " | ".join(details))
            print("Sizes are allocated per row; shared hardlinks make row totals non-additive.")
        else:
            print("GiB     state       dirty owner             worktree")
            for row in rows:
                print(f'{row["allocated_bytes"] / 2**30:7.2f} {row["state"]:11} '
                      f'{str(row["dirty"]):5} {(row["owner"] or "-"):17} {row["name"]}')
            print("Sizes are allocated per row; shared hardlinks make row totals non-additive.")
        return

    if args.name != Path(args.name).name or args.name in {".", ".."}:
        raise ValueError("expected a registered task name, not a path")
    for root_dir in roots:
        candidate_path = root_dir / args.name
        if candidate_path.is_symlink():
            raise ValueError("refusing a symlinked worktree")
    matches = [(root_dir, wt_path, item) for root_dir, wt_path, item in entries
               if wt_path.name == args.name]
    if not matches:
        raise ValueError("unknown registered worktree")
    if len(matches) > 1:
        matched_roots = ", ".join(str(root_dir) for root_dir, _, _ in matches)
        raise ValueError(
            f"ambiguous task name {args.name} across multiple worktree roots ({matched_roots}); "
            "set BEAM_TASK_WORKTREE_ROOT explicitly")
    root_dir, target, entry = matches[0]
    if target.is_symlink():
        raise ValueError("refusing a symlinked worktree")
    file = root_dir / "_meta" / (args.name + ".json")
    with locked_metadata(file):
        state = metadata(root_dir, args.name)
        timestamp = now()
        if args.command == "claim":
            if state.get("state") == "active" and state.get("owner") != args.owner:
                raise ValueError("worktree already has an active owner")
            state.update(owner=args.owner, state="active", head=entry["HEAD"], updated_at=timestamp)
            apply_checkpoint_fields(state, args, timestamp)
            save(file, state)
            print(f"Claimed {args.name} for {args.owner}")
            return
        if args.command == "checkpoint":
            if args.owner:
                if state.get("state") == "active" and state.get("owner") not in {None, args.owner}:
                    raise ValueError("worktree already has an active owner")
                state["owner"] = args.owner
                if state.get("state") in {None, "unclaimed"}:
                    state["state"] = "active"
            state["head"] = entry["HEAD"]
            state["updated_at"] = timestamp
            if not apply_checkpoint_fields(state, args, timestamp) and not args.owner:
                raise ValueError("checkpoint requires at least one metadata flag (--owner, --client, --session, --pr, --summary, --next, --blocked, or --clear-blocked)")
            save(file, state)
            print(f"Checkpointed {args.name}")
            return
        if not state.get("owner"):
            raise ValueError("unclaimed worktree; establish its owner before release or retirement")
        if args.command == "release" and state["owner"] != args.owner:
            raise ValueError("release owner does not match the claim")
        if dirty(repo, target):
            raise ValueError("dirty worktree; preserve/commit source and archive untracked evidence first")
        unknown = unknown_ignored(repo, target)
        if unknown:
            raise ValueError("archive ignored source/evidence first: " + ", ".join(unknown[:5]))
        if not entry.get("branch"):
            raise ValueError("retain detached work in a branch before retirement")
        if args.command == "release":
            state.update(state="released", released_head=entry["HEAD"], updated_at=timestamp)
            save(file, state)
            print(f"Released {args.name}; owner asserts all producers and borrowers settled")
            return
        if state.get("state") != "released" or state.get("released_head") != entry["HEAD"]:
            raise ValueError("release the current head before retirement")
        processes, process_scope = process_references(target)
        links = inbound_links(repo, target)
        if processes or links:
            raise ValueError("worktree is referenced: " + "; ".join(processes + links)[:1000])
        plan = dict(name=args.name, path=str(target), head=entry["HEAD"],
                    retained_branch=entry["branch"], allocated_bytes=allocated(target),
                    process_check=process_scope, apply=args.apply)
        if not args.apply:
            print(json.dumps(plan, indent=2))
            return
        git(repo, "worktree", "remove", str(target))
        if git(repo, "rev-parse", entry["branch"]).decode().strip() != entry["HEAD"]:
            raise ValueError("retained branch changed; inspect before further maintenance")
        state.update(state="retired", retired_at=timestamp, retirement=plan)
        save(file, state)
        print(f'Retired {args.name}; preserved {entry["branch"]} at {entry["HEAD"]}')


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(1)
