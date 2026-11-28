#!/usr/bin/env bash

# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.
# Author: Emilio J. Gallego Arias

set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck source=tests/lib/wait.sh
. tests/lib/wait.sh
# shellcheck source=tests/lib/project-sdk.sh
. tests/lib/project-sdk.sh
# shellcheck source=tests/lib/tmp-guards.sh
. tests/lib/tmp-guards.sh

: "${BEAM_TEST_INSTALLATION:?run tests/test-beam-slow.sh to construct the test installation}"
beam_script="$BEAM_TEST_INSTALLATION/bin/lean-beam"
lake_cmd="$(beam_test_project_command tests/save_olean_project lake)"
ci_timeout_tracker="https://github.com/leanprover/lean-beam/issues/110"

if [ ! -x "$beam_script" ]; then
  echo "missing lean-beam wrapper at $beam_script" >&2
  exit 1
fi

lake_build() {
  # This test distinguishes local rebuilds from broker-written trace replay. Lake's artifact cache
  # can otherwise satisfy edited fixture content and hide that distinction on warmed machines.
  LAKE_ARTIFACT_CACHE=false "$lake_cmd" --no-cache build "$@"
}

beam() {
  # Keep the daemon-side Lake checks under the same cache policy as direct Lake probes in this test.
  LAKE_ARTIFACT_CACHE=false "$beam_script" "$@"
}

json_field() {
  local payload="$1"
  local field="$2"
  BEAM_JSON_PAYLOAD="$payload" BEAM_JSON_FIELD="$field" python3 - <<'PY'
import json, os

value = json.loads(os.environ["BEAM_JSON_PAYLOAD"])
for part in os.environ["BEAM_JSON_FIELD"].split("."):
    value = value[part]
print(value)
PY
}

assert_cli_error_json() {
  local payload_file="$1"
  local expected_code="$2"
  local expected_message_fragment="${3:-}"
  python3 - "$payload_file" "$expected_code" "$expected_message_fragment" <<'PY'
import json, pathlib, sys

response = json.loads(pathlib.Path(sys.argv[1]).read_text())
error = response.get("error", {})
if response.get("ok") is not False or error.get("code") != sys.argv[2]:
    raise SystemExit(f"expected {sys.argv[2]} error response, got {response!r}")
if sys.argv[3] and sys.argv[3] not in error.get("message", ""):
    raise SystemExit(f"expected error message to contain {sys.argv[3]!r}, got {response!r}")
PY
}

declare -a beam_owner_pids=()
beam_owner_last_pid=""

beam_start_owner() {
  local root="$1"
  local owner_out="$root/.beam-test-owner.out"
  local owner_err="$root/.beam-test-owner.err"
  beam --root "$root" serve >"$owner_out" 2>"$owner_err" &
  beam_owner_last_pid="$!"
  beam_owner_pids+=("$beam_owner_last_pid")
  if ! wait_for_file_text "$owner_err" "serving Beam session" "save-replay session owner" 600 0.1; then
    cat "$owner_out" >&2
    cat "$owner_err" >&2
    exit 1
  fi
}

mkproj() {
  local dest="$1"
  beam_test_expect_path_within_owned_tmp_dir "$dest" "$workspace" beam-save-olean
  mkdir -p "$dest"
  rsync -a --exclude='.beam/' tests/save_olean_project/ "$dest"/
}

mk_setup_sensitive_proj() {
  local dest="$1"
  beam_test_expect_path_within_owned_tmp_dir "$dest" "$workspace" beam-save-olean
  mkdir -p "$dest/BatchOnly" "$dest/StructuredSetup"
  cat > "$dest/lean-toolchain" <<'EOF'
leanprover/lean4:v4.34.1
EOF
  cat > "$dest/lakefile.lean" <<'EOF'
import Lake
open Lake DSL

package "SetupSensitive"

lean_lib BatchOnly where
  moreLeanArgs := #["-Dweak.batchOnlySetup=true"]

lean_lib StructuredSetup where
  leanOptions := #[⟨`weak.structuredSetup, true⟩]
EOF
  cat > "$dest/BatchOnly/Option.lean" <<'EOF'
import Lean

register_option batchOnlySetup : Bool := {
  defValue := false
  descr := "test-only batch option"
}
EOF
  cat > "$dest/BatchOnly/NeedsBatch.lean" <<'EOF'
import BatchOnly.Option

open Lean Elab Command

elab "#batch_only_decl" : command => do
  if batchOnlySetup.get (← getOptions) then
    liftCoreM <| addDecl <| Declaration.defnDecl {
      name := `batchOnlyValue
      levelParams := []
      type := mkConst ``Nat
      value := mkNatLit 7
      hints := ReducibilityHints.opaque
      safety := DefinitionSafety.safe
    }

#batch_only_decl
EOF
  cat > "$dest/CheckBatchOnly.lean" <<'EOF'
import BatchOnly.NeedsBatch

#check batchOnlyValue
EOF
  cat > "$dest/StructuredSetup/Option.lean" <<'EOF'
import Lean

register_option structuredSetup : Bool := {
  defValue := false
  descr := "test-only structured setup option"
}
EOF
  cat > "$dest/StructuredSetup/UsesOption.lean" <<'EOF'
import StructuredSetup.Option

open Lean Elab Command

elab "#structured_option_decl" : command => do
  if structuredSetup.get (← getOptions) then
    liftCoreM <| addDecl <| Declaration.defnDecl {
      name := `structuredOptionValue
      levelParams := []
      type := mkConst ``Nat
      value := mkNatLit 11
      hints := ReducibilityHints.opaque
      safety := DefinitionSafety.safe
    }

#structured_option_decl

def structuredSetupRevision : Nat := 1
EOF
  cat > "$dest/CheckStructured.lean" <<'EOF'
import StructuredSetup.UsesOption

#check structuredOptionValue
EOF
}

edit_structured_setup() {
  local dest="$1"
  python3 - "$dest/StructuredSetup/UsesOption.lean" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
text = text.replace("def structuredSetupRevision : Nat := 1", "def structuredSetupRevision : Nat := 2")
path.write_text(text)
PY
  cat > "$dest/CheckStructured.lean" <<'EOF'
import StructuredSetup.UsesOption

#check structuredOptionValue
example : structuredSetupRevision = 2 := rfl
EOF
}

edit_b() {
  local dest="$1"
  python3 - "$dest/SaveSmoke/B.lean" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
text = text.replace("def bVal : Nat := 1", "def bVal : Nat := 2")
path.write_text(text)
PY
}

edit_b_slow() {
  local dest="$1"
  python3 - "$dest/SaveSmoke/B.lean" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
path.write_text("""import Lean

open Lean Elab Command

elab "save_sleep_cmd" : command => do
  if let some path ← IO.getEnv "LEAN_BEAM_SAVE_RACE_SENTINEL" then
    IO.FS.writeFile path "started\n"
  IO.sleep 1500

def bVal : Nat := 2

save_sleep_cmd
""")
PY
}

edit_b_final() {
  local dest="$1"
  python3 - "$dest/SaveSmoke/B.lean" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
path.write_text("def bVal : Nat := 3\n")
PY
}

edit_module_b() {
  local dest="$1"
  python3 - "$dest/SaveSmoke/ModuleB.lean" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
text = text.replace("public def moduleBVal : Nat := 1", "public def moduleBVal : Nat := 2")
path.write_text(text)
PY
}

print_diag_section() {
  printf '\n--- %s ---\n' "$1" >&2
}

dump_file() {
  local label="$1"
  local path="$2"
  print_diag_section "$label: $path"
  if [ -e "$path" ]; then
    ls -l "$path" >&2 || true
    cat "$path" >&2 || true
  else
    echo "(missing)" >&2
  fi
}

dump_file_head() {
  local label="$1"
  local path="$2"
  print_diag_section "$label: $path"
  if [ -e "$path" ]; then
    ls -l "$path" >&2 || true
    sed -n '1,120p' "$path" >&2 || true
  else
    echo "(missing)" >&2
  fi
}

dump_file_tail() {
  local label="$1"
  local path="$2"
  print_diag_section "$label: $path"
  if [ -e "$path" ]; then
    ls -l "$path" >&2 || true
    tail -n 120 "$path" >&2 || true
  else
    echo "(missing)" >&2
  fi
}

dump_runtime_context() {
  print_diag_section "runtime context"
  uname -a >&2 || true
  if command -v sysctl >/dev/null 2>&1; then
    printf 'hw.logicalcpu=' >&2
    sysctl -n hw.logicalcpu >&2 2>/dev/null || true
  fi
  if command -v nproc >/dev/null 2>&1; then
    printf 'nproc=' >&2
    nproc >&2 || true
  fi
  uptime >&2 || true
  printf 'GITHUB_ACTIONS=%s\n' "${GITHUB_ACTIONS:-<unset>}" >&2
  printf 'RUNNER_OS=%s\n' "${RUNNER_OS:-<unset>}" >&2
  printf 'RUNNER_ARCH=%s\n' "${RUNNER_ARCH:-<unset>}" >&2
  printf 'LEAN_NUM_THREADS=%s\n' "${LEAN_NUM_THREADS:-<unset>}" >&2
  printf 'LEAN_OPTIONS=%s\n' "${LEAN_OPTIONS:-<unset>}" >&2
  printf 'BEAM_SAVE_RACE_SENTINEL_TIMEOUT=%s\n' "${BEAM_SAVE_RACE_SENTINEL_TIMEOUT:-<unset>}" >&2
}

dump_process_snapshot() {
  print_diag_section "Beam/Lean process snapshot"
  # shellcheck disable=SC2009 # Keep full command lines for CI failure diagnostics.
  ps -ef | grep -E 'beam-daemon|beam-cli|lean --server|scripts/lean-beam' | grep -v grep >&2 || true
}

dump_ci_timeout_tracker_hint() {
  print_diag_section "CI timeout tracker"
  printf '%s\n' \
    "Comment on ${ci_timeout_tracker} if this scheduler-sensitive timeout hits an unrelated CI PR." \
    "Include:" \
    "  - PR URL and branch" \
    "  - failing GitHub Actions run URL and job URL" \
    "  - job name, runner OS/arch, run attempt, and commit SHA" \
    "  - failing test/scenario and this failure headline" \
    "  - save sentinel state, daemon registry, daemon log tail, save stdout/stderr," \
    "    diagnostics-barrier watchdog lines, and process snapshot" \
    "  - rerun URL and whether the rerun passed or reproduced" \
    >&2
}

dump_save_sentinel_context() {
  local label="$1"
  local root="$2"
  local sentinel="$3"
  local save_pid="$4"
  local save_out="$5"
  local save_err="$6"
  print_diag_section "$label"
  printf 'root=%s\n' "$root" >&2
  printf 'sentinel=%s\n' "$sentinel" >&2
  printf 'save_pid=%s\n' "$save_pid" >&2
  if kill -0 "$save_pid" 2>/dev/null; then
    echo "save process is still running" >&2
  else
    echo "save process is not running" >&2
  fi
  dump_runtime_context
  dump_process_snapshot
  dump_ci_timeout_tracker_hint
  dump_file "sentinel file" "$sentinel"
  dump_file_head "SaveSmoke/B.lean" "$root/SaveSmoke/B.lean"
  dump_file "daemon registry" "$root/.beam/beam-daemon.json"
  dump_file_tail "daemon startup log" "$root/.beam/beam-daemon-startup.log"
  dump_file_tail "save stdout" "$save_out"
  dump_file_tail "save stderr" "$save_err"
}

workspace="$(mktemp -d /tmp/beam-save-olean-XXXXXX)"
evidence="$workspace/evidence"
tmp1="$workspace/build"
tmp2="$workspace/broker"
tmp3="$workspace/race"
tmp4="$workspace/cancel"
tmp5="$workspace/stale"
tmp6="$workspace/stale-trace"
tmp7="$workspace/unsupported-setup"
tmp8="$workspace/module"
race_sentinel="$workspace/race-sentinel"
cancel_sentinel="$workspace/cancel-sentinel"
log1="$evidence/build.log"
log2="$evidence/broker.log"
log3="$evidence/race.log"
log4="$evidence/exact-target.log"
log5="$evidence/downstream.log"
log6="$evidence/module.log"
race_save_out="$evidence/race-save.out"
race_save_err="$evidence/race-save.err"
blocked_save_out="$evidence/blocked-save.out"
blocked_save_err="$evidence/blocked-save.err"
unsupported_save_out="$evidence/unsupported-save.out"
unsupported_save_err="$evidence/unsupported-save.err"
close_out="$evidence/cancel-close-save.out"
close_err="$evidence/cancel-close-save.err"
stale_trace_save_out="$evidence/stale-trace-save.out"
stale_trace_save_err="$evidence/stale-trace-save.err"
stale_sync_out="$evidence/stale-sync.out"
stale_sync_err="$evidence/stale-sync.err"
stale_save_out="$evidence/stale-save.out"
stale_save_err="$evidence/stale-save.err"
save_race_broker_trace="${BEAM_SAVE_RACE_BROKER_TRACE:-1}"
save_race_watchdog_ms="${BEAM_SAVE_RACE_WAIT_DIAGNOSTICS_WATCHDOG_MS:-10000}"

cleanup() {
  local result="$1"
  local root owner_pid
  for root in "$tmp2" "$tmp3" "$tmp4" "$tmp5" "$tmp6" "$tmp7" "$tmp8"; do
    if [ -d "$root" ]; then
      beam --root "$root" stop > /dev/null 2>&1 || true
    fi
  done
  for owner_pid in ${beam_owner_pids[@]+"${beam_owner_pids[@]}"}; do
    kill -INT "$owner_pid" > /dev/null 2>&1 || true
    wait "$owner_pid" 2>/dev/null || true
  done
  if [ "$result" -ne 0 ]; then
    printf '{"exitCode":%s}\n' "$result" > "$evidence/result.json" || true
    local retained="$PWD/.beam/test-failures/${workspace##*/}"
    mkdir -p "$evidence/owners" || true
    for root in "$tmp2" "$tmp3" "$tmp4" "$tmp5" "$tmp6" "$tmp7" "$tmp8"; do
      for stream in out err; do
        if [ -f "$root/.beam-test-owner.$stream" ]; then
          cp "$root/.beam-test-owner.$stream" "$evidence/owners/${root##*/}.$stream" || true
        fi
      done
    done
    if ! mkdir -p "$retained" || ! cp -R "$evidence/." "$retained/"; then
      echo "could not copy failure evidence; original workspace remains at $workspace" >&2
    else
      echo "save replay evidence: $retained" >&2
    fi
  fi
  beam_test_finish_workspace "$result" "$workspace" beam-save-olean
}
trap 'cleanup "$?"; exit "$?"' EXIT

mkdir -p "$evidence"
for output in "$log1" "$log2" "$log3" "$log4" "$log5" "$log6" \
    "$race_save_out" "$race_save_err" "$blocked_save_out" "$blocked_save_err" \
    "$unsupported_save_out" "$unsupported_save_err" "$close_out" "$close_err" \
    "$stale_trace_save_out" "$stale_trace_save_err" "$stale_sync_out" "$stale_sync_err" \
    "$stale_save_out" "$stale_save_err"; do
  : > "$output"
done

lean_cmd="$(beam_test_project_command tests/save_olean_project lean)"
python3 - "$evidence" "$lake_cmd" "$lean_cmd" "$BEAM_TEST_INSTALLATION" <<'PY'
import json, os, shutil, subprocess, sys
from pathlib import Path
evidence, lake, lean, installation = map(Path, sys.argv[1:])
def observe(command):
    return subprocess.check_output(command, text=True, timeout=10).strip()
record = {
    "sourceRevision": observe(["git", "rev-parse", "HEAD"]),
    "fixtureSelector": Path("tests/save_olean_project/lean-toolchain").read_text().strip(),
    "lake": {"path": str(lake), "canonicalPath": str(lake.resolve()), "version": observe([lake, "--version"])},
    "lean": {"path": str(lean), "canonicalPath": str(lean.resolve()),
             "version": observe([lean, "--version"]), "revision": observe([lean, "--githash"])},
    "installation": str(installation),
    "inheritedElanToolchain": os.environ.get("ELAN_TOOLCHAIN"),
    "oraclePolicy": "fixture project selection; inherited ELAN_TOOLCHAIN does not select the oracle",
}
(evidence / "context.json").write_text(json.dumps(record, indent=2)+"\n")
shutil.copyfile(installation / "manifest.json", evidence / "installation-manifest.json")
PY

mkproj "$tmp1"
mkproj "$tmp2"
mkproj "$tmp3"
mkproj "$tmp4"
mkproj "$tmp5"
mkproj "$tmp6"
mk_setup_sensitive_proj "$tmp7"
mkproj "$tmp8"

(cd "$tmp1" && lake_build > /dev/null)
edit_b "$tmp1"
if ! (cd "$tmp1" && lake_build >"$log1" 2>&1); then
  :
fi
if ! grep -Eq "Built SaveSmoke\\.B|Building SaveSmoke\\.B" "$log1"; then
  echo "expected normal lake build after edit to rebuild SaveSmoke.B" >&2
  cat "$log1" >&2
  exit 1
fi

(cd "$tmp2" && lake_build > /dev/null)
edit_b "$tmp2"
beam_start_owner "$tmp2"
(
  cd "$tmp2"
  save_json="$(beam --root "$tmp2" close-save SaveSmoke/B.lean)"
  if [ "$(BEAM_JSON_PAYLOAD="$save_json" python3 - <<'PY'
import json, os
print(json.loads(os.environ["BEAM_JSON_PAYLOAD"])["result"]["saved"]["version"])
PY
)" != "1" ]; then
    echo "expected close-save to report saved version 1" >&2
    printf '%s\n' "$save_json" >&2
    exit 1
  fi
  if [ -z "$(BEAM_JSON_PAYLOAD="$save_json" python3 - <<'PY'
import json, os
print(json.loads(os.environ["BEAM_JSON_PAYLOAD"])["result"]["saved"]["source_hash"])
PY
)" ]; then
    echo "expected close-save to report a non-empty source_hash" >&2
    printf '%s\n' "$save_json" >&2
    exit 1
  fi
  trace_path="$(BEAM_JSON_PAYLOAD="$save_json" python3 - <<'PY'
import json, os
print(json.loads(os.environ["BEAM_JSON_PAYLOAD"])["result"]["saved"]["trace"])
PY
)"
  readonly_trace="${trace_path}.readonly"
  mv "$trace_path" "$readonly_trace"
  chmod 444 "$readonly_trace"
  ln -s "$(basename "$readonly_trace")" "$trace_path"
  if ! beam --root "$tmp2" save SaveSmoke/B.lean > /dev/null; then
    echo "expected save to replace an unwritable trace symlink before artifact publication" >&2
    exit 1
  fi
  if [ -L "$trace_path" ] || [ ! -f "$trace_path" ]; then
    echo "expected save to publish a regular replacement trace" >&2
    exit 1
  fi
  chmod 644 "$readonly_trace"
  rm -f "$readonly_trace"
  ilean_path="$(BEAM_JSON_PAYLOAD="$save_json" python3 - <<'PY'
import json, os
print(json.loads(os.environ["BEAM_JSON_PAYLOAD"])["result"]["saved"]["ilean"])
PY
)"
  saved_ilean="${ilean_path}.before-blocked-save"
  saved_trace="${trace_path}.before-blocked-save"
  cp "$trace_path" "$saved_trace"
  mv "$ilean_path" "$saved_ilean"
  mkdir "$ilean_path"
  if beam --root "$tmp2" save SaveSmoke/B.lean \
      >"$blocked_save_out" 2>"$blocked_save_err"; then
    echo "expected save to reject an artifact target that is a directory" >&2
    cat "$blocked_save_out" >&2
    cat "$blocked_save_err" >&2
    exit 1
  fi
  if [ ! -f "$trace_path" ] || [ -L "$trace_path" ] || ! cmp -s "$trace_path" "$saved_trace"; then
    echo "expected preflight directory rejection to preserve the prior trace" >&2
    cat "$blocked_save_out" >&2
    cat "$blocked_save_err" >&2
    exit 1
  fi
  rmdir "$ilean_path"
  mv "$saved_ilean" "$ilean_path"
  rm -f "$saved_trace"
  if ! beam --root "$tmp2" save SaveSmoke/B.lean > /dev/null; then
    echo "expected save to complete after the artifact target is restored" >&2
    exit 1
  fi
  if [ ! -f "$trace_path" ]; then
    echo "expected successful retry to publish a replacement trace" >&2
    exit 1
  fi
  beam --root "$tmp2" stop > /dev/null 2>&1 || true
  # Replay changes the evidence needed to diagnose an unexpected rebuild.
  python3 - "$evidence/before-exact-replay" <<'PY'
import hashlib, json, shutil, sys
from pathlib import Path
destination = Path(sys.argv[1])
destination.mkdir()
files = []
for directory in [Path(".lake/build/lib/lean/SaveSmoke"), Path(".lake/build/ir/SaveSmoke")]:
    for path in sorted(directory.glob("B.*")):
        if not path.is_file():
            continue
        metadata = path.stat()
        files.append({"path": str(path), "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
                      "size": metadata.st_size, "mtimeNanos": metadata.st_mtime_ns})
        if path.name.endswith((".trace", ".hash", ".setup.json")):
            target = destination / path
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(path, target)
(destination / "files.json").write_text(json.dumps(files, indent=2)+"\n")
PY
  lake_build -v SaveSmoke/B.lean >"$log4" 2>&1
  rm -f .lake/build/lib/lean/SaveSmoke/A.olean .lake/build/lib/lean/SaveSmoke/A.ilean .lake/build/lib/lean/SaveSmoke/A.trace .lake/build/ir/SaveSmoke/A.c
  lake_build -v SaveSmoke/A.lean >"$log5" 2>&1
  lake_build >"$log2" 2>&1
  beam --root "$tmp2" stop > /dev/null 2>&1 || true
)
if ! grep -Eq "Replayed SaveSmoke\\.B" "$log4"; then
  echo "expected exact-target lake build to replay SaveSmoke.B after broker save" >&2
  cat "$log4" >&2
  exit 1
fi
if grep -Eq "Built SaveSmoke\\.B|Building SaveSmoke\\.B" "$log4"; then
  echo "expected exact-target lake build not to rebuild SaveSmoke.B after broker save" >&2
  cat "$log4" >&2
  exit 1
fi
if ! grep -Eq "Replayed SaveSmoke\\.B" "$log5"; then
  echo "expected downstream rebuild to reuse saved SaveSmoke.B artifact after daemon shutdown" >&2
  cat "$log5" >&2
  exit 1
fi
if ! grep -Eq "Built SaveSmoke\\.A|Building SaveSmoke\\.A" "$log5"; then
  echo "expected downstream rebuild to rebuild SaveSmoke.A after deleting its outputs" >&2
  cat "$log5" >&2
  exit 1
fi
if grep -Eq "Built SaveSmoke\\.B|Building SaveSmoke\\.B" "$log2"; then
  echo "expected broker save_olean path to leave SaveSmoke.B up to date for lake build" >&2
  cat "$log2" >&2
  exit 1
fi

(cd "$tmp8" && lake_build SaveSmoke/ModuleB.lean > /dev/null)
edit_module_b "$tmp8"
beam_start_owner "$tmp8"
(
  cd "$tmp8"
  module_save_json="$(beam --root "$tmp8" close-save SaveSmoke/ModuleB.lean)"
  for artifact_key in olean olean_server olean_private ir ir_sig; do
    artifact="$(BEAM_JSON_PAYLOAD="$module_save_json" BEAM_ARTIFACT_KEY="$artifact_key" python3 - <<'PY'
import json, os
saved = json.loads(os.environ["BEAM_JSON_PAYLOAD"])["result"]["saved"]
print(saved[os.environ["BEAM_ARTIFACT_KEY"]])
PY
)"
    if [ ! -f "$artifact" ]; then
      echo "expected module save artifact $artifact_key at $artifact" >&2
      exit 1
    fi
  done
  beam --root "$tmp8" stop > /dev/null 2>&1 || true
  lake_build -v SaveSmoke/ModuleB.lean >"$log6" 2>&1
  LAKE_ARTIFACT_CACHE=false "$lake_cmd" env lean CheckModuleB.lean > /dev/null
)
if ! grep -Eq "Replayed SaveSmoke\\.ModuleB" "$log6"; then
  echo "expected lake build to replay the complete saved module artifact family" >&2
  cat "$log6" >&2
  exit 1
fi
if grep -Eq "Built SaveSmoke\\.ModuleB|Building SaveSmoke\\.ModuleB" "$log6"; then
  echo "expected complete module artifacts to remain current after broker save" >&2
  cat "$log6" >&2
  exit 1
fi

python3 tests/test-beam-deferred-save.py

(cd "$tmp7" && lake_build BatchOnly/NeedsBatch.lean StructuredSetup/UsesOption.lean > /dev/null)
(cd "$tmp7" && LAKE_ARTIFACT_CACHE=false "$lake_cmd" env lean CheckBatchOnly.lean > /dev/null)
(cd "$tmp7" && LAKE_ARTIFACT_CACHE=false "$lake_cmd" env lean CheckStructured.lean > /dev/null)
edit_structured_setup "$tmp7"
beam_start_owner "$tmp7"
(
  cd "$tmp7"
  structured_save="$(beam --root "$tmp7" save StructuredSetup/UsesOption.lean)"
  if [ "$(BEAM_JSON_PAYLOAD="$structured_save" python3 - <<'PY'
import json, os
print(json.loads(os.environ["BEAM_JSON_PAYLOAD"])["ok"])
PY
)" != "True" ]; then
    echo "expected save to reuse an LSP snapshot with structured Lake options" >&2
    printf '%s\n' "$structured_save" >&2
    exit 1
  fi
  LAKE_ARTIFACT_CACHE=false "$lake_cmd" env lean CheckStructured.lean > /dev/null

  batch_only_sync="$(beam --root "$tmp7" sync BatchOnly/NeedsBatch.lean)"
  if beam --root "$tmp7" save BatchOnly/NeedsBatch.lean \
      >"$unsupported_save_out" 2>"$unsupported_save_err"; then
    echo "expected save to reject batch-only moreLeanArgs" >&2
    cat "$unsupported_save_out" >&2
    cat "$unsupported_save_err" >&2
    exit 1
  fi
  if ! assert_cli_error_json "$unsupported_save_out" saveUnsupportedSetup \
      "Move shared -D settings from moreLeanArgs to leanOptions"; then
    echo "expected unsupported setup failure to expose saveUnsupportedSetup" >&2
    cat "$unsupported_save_out" >&2
    cat "$unsupported_save_err" >&2
    exit 1
  fi
  if ! assert_cli_error_json "$unsupported_save_out" saveUnsupportedSetup \
      "intentionally batch-only"; then
    echo "expected unsupported setup failure to recommend lake build for batch-only arguments" >&2
    cat "$unsupported_save_out" >&2
    cat "$unsupported_save_err" >&2
    exit 1
  fi
  if ! assert_cli_error_json "$unsupported_save_out" saveUnsupportedSetup \
      "rebuild only after cleanup completes"; then
    echo "expected unsupported setup failure to order lake build after session cleanup" >&2
    cat "$unsupported_save_out" >&2
    cat "$unsupported_save_err" >&2
    exit 1
  fi
  BEAM_BATCH_ONLY_SYNC="$batch_only_sync" python3 - "$unsupported_save_out" <<'PYRECEIPT'
import json, os, pathlib, sys

normal = json.loads(os.environ["BEAM_BATCH_ONLY_SYNC"])["result"]
error = json.loads(pathlib.Path(sys.argv[1]).read_text())["error"]
data = error["data"]
assert data["reason"] == "Lake module uses batch-only moreLeanArgs", data
assert data["path"] == "BatchOnly/NeedsBatch.lean", data
assert "projection_error" not in data and "original_data" not in data, data
# Progress and workspace describe the public call, not the embedded typed sync receipt.
expected = {key: value for key, value in normal.items() if key not in {"document_progress", "workspace"}}
assert data["sync"] == expected, (data["sync"], expected)
readiness = data["sync"]["readiness"]
for old in ["saveReady", "blockingErrorCount", "blockingDiagnostics", "blocking_diagnostics", "blockingMessages"]:
    assert old not in readiness, readiness
assert "save_ready" in readiness, readiness
PYRECEIPT
  LAKE_ARTIFACT_CACHE=false "$lake_cmd" env lean CheckBatchOnly.lean > /dev/null
  beam --root "$tmp7" stop > /dev/null 2>&1 || true
)

(cd "$tmp3" && lake_build > /dev/null)
LEAN_BEAM_BROKER_TRACE="$save_race_broker_trace" \
  LEAN_BEAM_BROKER_WAIT_DIAGNOSTICS_WATCHDOG_MS="$save_race_watchdog_ms" \
  LEAN_BEAM_SAVE_RACE_SENTINEL="$race_sentinel" \
  beam_start_owner "$tmp3"
(
  cd "$tmp3"
  LEAN_BEAM_BROKER_TRACE="$save_race_broker_trace" \
    LEAN_BEAM_BROKER_WAIT_DIAGNOSTICS_WATCHDOG_MS="$save_race_watchdog_ms" \
    LEAN_BEAM_SAVE_RACE_SENTINEL="$race_sentinel" \
    beam --root "$tmp3" sync SaveSmoke/B.lean > /dev/null
)
edit_b_slow "$tmp3"
(
  cd "$tmp3"
  prior_artifacts="$tmp3/prior-artifacts"
  mkdir -p "$prior_artifacts"
  race_artifacts=(
    .lake/build/lib/lean/SaveSmoke/B.olean
    .lake/build/lib/lean/SaveSmoke/B.ilean
    .lake/build/lib/lean/SaveSmoke/B.trace
    .lake/build/ir/SaveSmoke/B.c
  )
  for artifact in ${race_artifacts[@]+"${race_artifacts[@]}"}; do
    cp "$artifact" "$prior_artifacts/$(basename "$artifact")"
  done
  : > "$race_save_out"
  : > "$race_save_err"
  LEAN_BEAM_SAVE_RACE_SENTINEL="$race_sentinel" \
    beam --root "$tmp3" close-save SaveSmoke/B.lean >"$race_save_out" 2>"$race_save_err" &
  save_pid=$!
  if ! wait_for_file "$race_sentinel" "save_olean race sentinel" "${BEAM_SAVE_RACE_SENTINEL_TIMEOUT:-60}" 0.05; then
    dump_save_sentinel_context "save_olean race sentinel timeout" \
      "$tmp3" "$race_sentinel" "$save_pid" "$race_save_out" "$race_save_err"
    kill "$save_pid" 2>/dev/null || true
    wait "$save_pid" 2>/dev/null || true
    exit 1
  fi
  edit_b_final "$tmp3"
  if wait "$save_pid"; then
    dump_save_sentinel_context "save_olean race accepted changed source" \
      "$tmp3" "$race_sentinel" "$save_pid" "$race_save_out" "$race_save_err"
    exit 1
  fi
  python3 - "$race_save_out" <<'PY'
import json, pathlib, sys
result = json.loads(pathlib.Path(sys.argv[1]).read_text())
if result.get("ok") is not False or result.get("error", {}).get("code") != "contentModified":
    raise SystemExit(f"expected changed-source save rejection, got {result!r}")
PY
  for artifact in ${race_artifacts[@]+"${race_artifacts[@]}"}; do
    if ! cmp -s "$artifact" "$prior_artifacts/$(basename "$artifact")"; then
      echo "changed-source save replaced prior artifact: $artifact" >&2
      exit 1
    fi
  done
  beam --root "$tmp3" stats > /dev/null
  lake_build -v SaveSmoke/A.lean >"$log3" 2>&1
  printf 'import SaveSmoke.B\nexample : bVal = 3 := rfl\n' |
    "$lake_cmd" env lean --stdin > /dev/null
  beam --root "$tmp3" stop > /dev/null 2>&1 || true
)
if ! grep -Eq "Built SaveSmoke\\.B|Building SaveSmoke\\.B" "$log3"; then
  echo "expected changed-source save rejection to leave SaveSmoke.B stale for downstream builds" >&2
  cat "$log3" >&2
  exit 1
fi

(cd "$tmp4" && lake_build > /dev/null)
edit_b_slow "$tmp4"
LEAN_BEAM_BROKER_TRACE="$save_race_broker_trace" \
  LEAN_BEAM_BROKER_WAIT_DIAGNOSTICS_WATCHDOG_MS="$save_race_watchdog_ms" \
  LEAN_BEAM_SAVE_RACE_SENTINEL="$cancel_sentinel" \
  beam_start_owner "$tmp4"
(
  cd "$tmp4"
  LEAN_BEAM_SAVE_RACE_SENTINEL="$cancel_sentinel" BEAM_REQUEST_ID=cancel-close-save \
    beam --root "$tmp4" close-save SaveSmoke/B.lean >"$close_out" 2>"$close_err" &
  close_pid=$!
  if ! wait_for_file "$cancel_sentinel" "cancel save sentinel" "${BEAM_SAVE_RACE_SENTINEL_TIMEOUT:-60}" 0.05; then
    dump_save_sentinel_context "cancel save sentinel timeout" \
      "$tmp4" "$cancel_sentinel" "$close_pid" "$close_out" "$close_err"
    kill "$close_pid" 2>/dev/null || true
    wait "$close_pid" 2>/dev/null || true
    exit 1
  fi
  cancel_json="$(beam --root "$tmp4" cancel cancel-close-save)"
  if [ "$(json_field "$cancel_json" result.cancelled)" != "True" ]; then
    echo "expected explicit cancel to report cancelled=true for close-save" >&2
    printf '%s\n' "$cancel_json" >&2
    cat "$close_out" >&2
    cat "$close_err" >&2
    exit 1
  fi
  if wait "$close_pid"; then
    echo "expected cancelled close-save to exit non-zero" >&2
    cat "$close_out" >&2
    cat "$close_err" >&2
    exit 1
  fi
  if ! assert_cli_error_json "$close_out" requestCancelled; then
    echo "expected cancelled close-save to report requestCancelled" >&2
    cat "$close_out" >&2
    cat "$close_err" >&2
    exit 1
  fi
  beam --root "$tmp4" stats > /dev/null
  beam --root "$tmp4" stop > /dev/null
)

(cd "$tmp6" && lake_build SaveSmoke/A.lean > /dev/null)
beam_start_owner "$tmp6"
(
  cd "$tmp6"
  beam --root "$tmp6" sync SaveSmoke/A.lean > /dev/null
  edit_b "$tmp6"
  if beam --root "$tmp6" save SaveSmoke/A.lean >"$stale_trace_save_out" 2>"$stale_trace_save_err"; then
    echo "expected save to reject an importer whose Lake save trace is stale" >&2
    cat "$stale_trace_save_out" >&2
    cat "$stale_trace_save_err" >&2
    exit 1
  fi
  if ! assert_cli_error_json "$stale_trace_save_out" saveTraceStale \
      "rebuild only after cleanup completes"; then
    echo "expected stale trace save to report saveTraceStale and order lake build after cleanup" >&2
    cat "$stale_trace_save_out" >&2
    cat "$stale_trace_save_err" >&2
    exit 1
  fi
  if grep -q 'Beam daemon connection closed' "$stale_trace_save_err"; then
    echo "expected stale trace save to preserve the daemon connection" >&2
    cat "$stale_trace_save_out" >&2
    cat "$stale_trace_save_err" >&2
    exit 1
  fi
  beam --root "$tmp6" stats > /dev/null
  beam --root "$tmp6" stop > /dev/null
)

(cd "$tmp5" && lake_build SaveSmoke/A.lean > /dev/null)
printf 'def bVal : Nat := "broken"\n' > "$tmp5/SaveSmoke/B.lean"
beam_start_owner "$tmp5"
(
  cd "$tmp5"
  BEAM_PROGRESS=1 BEAM_REQUEST_ID=concurrent-stale-sync \
    beam --root "$tmp5" sync SaveSmoke/A.lean >"$stale_sync_out" 2>"$stale_sync_err" &
  sync_pid=$!
  wait_for_file_text "$stale_sync_err" "syncing SaveSmoke/A.lean" "concurrent stale sync start" 300 0.05
  BEAM_REQUEST_ID=concurrent-stale-save \
    beam --root "$tmp5" save SaveSmoke/A.lean >"$stale_save_out" 2>"$stale_save_err" &
  save_pid=$!
  if wait "$sync_pid"; then
    echo "expected concurrent stale sync to fail" >&2
    cat "$stale_sync_out" >&2
    cat "$stale_sync_err" >&2
    exit 1
  fi
  if wait "$save_pid"; then
    echo "expected concurrent stale save to fail" >&2
    cat "$stale_save_out" >&2
    cat "$stale_save_err" >&2
    exit 1
  fi
  if ! assert_cli_error_json "$stale_sync_out" syncBarrierIncomplete; then
    echo "expected concurrent stale sync to report syncBarrierIncomplete" >&2
    cat "$stale_sync_out" >&2
    cat "$stale_sync_err" >&2
    exit 1
  fi
  if ! assert_cli_error_json "$stale_save_out" syncBarrierIncomplete; then
    echo "expected concurrent stale save to report syncBarrierIncomplete" >&2
    cat "$stale_save_out" >&2
    cat "$stale_save_err" >&2
    exit 1
  fi
  if grep -q 'Beam daemon connection closed' "$stale_sync_err"; then
    echo "expected concurrent stale sync to preserve the daemon connection" >&2
    cat "$stale_sync_out" >&2
    cat "$stale_sync_err" >&2
    exit 1
  fi
  if grep -q 'Beam daemon connection closed' "$stale_save_err"; then
    echo "expected concurrent stale save to preserve the daemon connection" >&2
    cat "$stale_save_out" >&2
    cat "$stale_save_err" >&2
    exit 1
  fi
  beam --root "$tmp5" stats > /dev/null
  beam --root "$tmp5" stop > /dev/null
)
