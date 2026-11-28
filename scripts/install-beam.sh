#!/usr/bin/env bash

# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.
# Author: Emilio J. Gallego Arias

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$repo_root/scripts/shared-lib.sh"
. "$repo_root/scripts/install-lib.sh"
# shellcheck source=scripts/install-locations.sh
. "$repo_root/scripts/install-locations.sh"
# shellcheck source=scripts/install-mcp.sh
. "$repo_root/scripts/install-mcp.sh"
codex_home=""
codex_skills_home=""
codex_mcp_config=""
claude_home=""
claude_skills_home=""
claude_mcp_user_config=""
claude_mcp_home=""
claude_mcp_backup_home=""
pi_home=""
pi_skills_home=""
opencode_config_dir=""
opencode_skills_home=""
vibe_home=""
vibe_skills_home=""
vibe_mcp_config=""
agy_home=""
agy_config_dir=""
agy_skills_home=""
agy_mcp_config=""
agy_physical_config=""
agy_approved_config=""
agy_plan_token=""
bin_home=""
install_root=""
versions_root=""
current_root=""
beam_cli="$repo_root/.lake/build/bin/beam-cli"
construction_tool="$repo_root/.lake/build/bin/beam-install-runtime"
installer_cmd="./scripts/install-beam.sh"
install_codex_skills=0
install_claude_skills=0
install_pi_skills=0
install_opencode_skills=0
install_vibe_skills=0
install_agy_skills=0
register_codex_mcp=0
register_claude_mcp=0
register_opencode_mcp=0
register_vibe_mcp=0
register_agy_mcp=0
mcp_toolset="full"
install_all_validated=0
add_to_current=0
dont_ask=0
toolchain_selection_explicit=0
skill_selection_explicit=0
mcp_registration_explicit=0
runtime_writes_approved=0
bin_writes_approved=0
source_build_approved=0
requested_toolchains=()
requested_custom_toolchains=()
added_toolchains=()
added_custom_toolchains=()
installed_skill_targets=()
registered_mcp_targets=()
manual_mcp_targets=()
approved_write_homes=()
approved_write_home_count=0
prepared_repo_toolchain=""
prepared_frontend_prefix=""
prepared_frontend_toolchain=""
prepared_frontend_sdk=""
prepared_selected_toolchains=()
prepared_custom_toolchains=()
prepared_download_toolchains=()
prepared_local_toolchains=()
prepared_active_toolchains=()
prepared_active_identity=""
track_active_installation=0
validated_toolchains=()
compatible_release_lines=()
prepared_payload_id=""
prepared_version_root=""
prepared_source_commit=""
style_reset=""
style_bold=""
style_green=""
style_blue=""
style_yellow=""
style_dim=""
beam_lsp_plugin_shared_lib="$(beam_shared_lib_name beam_Beam_LSP)"
install_root_marker=".lean-beam-install-root"
skill_owner_marker=".lean-beam-skill"
install_lock_dir=""
install_lock_owned=0
active_staging_root=""
active_toml_stage=""
active_toml_tmp=""
active_claude_backup_dir=""
active_claude_backup=""
active_claude_config=""
active_claude_home=""
active_claude_restore_ready=0
active_skill_parent=""
active_skill_staging_dir=""
active_skill_staged=""
active_skill_previous=""
active_skill_label=""
active_skill_target=""

set_bin_home() {
  bin_home="$1"
}

set_install_root() {
  install_root="$1"
  versions_root="$install_root/versions"
  current_root="$install_root/current"
  install_lock_dir="$install_root/.install-lock"
}

set_codex_home() {
  codex_home="$1"
  codex_skills_home="$codex_home/skills"
  codex_mcp_config="$codex_home/config.toml"
}

set_claude_home() {
  claude_home="$1"
  claude_skills_home="$claude_home/skills"
}

set_claude_mcp_user_config() {
  claude_mcp_user_config="$1"
  claude_mcp_home="$(dirname "$claude_mcp_user_config")"
  claude_mcp_backup_home="$claude_mcp_home/.claude"
}

set_pi_home() {
  pi_home="$1"
  pi_skills_home="$pi_home/skills"
}

set_opencode_config_dir() {
  opencode_config_dir="$1"
  opencode_skills_home="$opencode_config_dir/skills"
}

set_vibe_home() {
  vibe_home="$1"
  vibe_skills_home="$vibe_home/skills"
  vibe_mcp_config="$vibe_home/config.toml"
}

set_agy_home() {
  agy_home="$1"
  agy_config_dir="$agy_home/.gemini/config"
  agy_skills_home="$agy_config_dir/skills"
  agy_mcp_config="$agy_config_dir/mcp_config.json"
  agy_approved_config=""
  agy_plan_token=""
}

set_bin_home "${BEAM_BIN_HOME:-$HOME/.local/bin}"
set_install_root "${BEAM_INSTALL_ROOT:-$HOME/.local/share/beam}"
set_codex_home "${CODEX_HOME:-$HOME/.codex}"
set_claude_home "${CLAUDE_HOME:-$HOME/.claude}"
set_claude_mcp_user_config "${BEAM_CLAUDE_MCP_CONFIG:-$HOME/.claude.json}"
set_pi_home "${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
set_opencode_config_dir "${OPENCODE_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/opencode}"
set_vibe_home "${VIBE_HOME:-$HOME/.vibe}"
set_agy_home "${BEAM_AGY_HOME:-$HOME}"

runtime_payload_spec=(
  "required|rootFiles|LICENSE|LICENSE"
  "required|runtimePaths|.lake/build/bin/beam-cli|libexec/beam-cli"
  "required|runtimePaths|.lake/build/bin/lean-beam-mcp|libexec/lean-beam-mcp"
  "required|wrapperPaths|scripts/lean-beam|bin/lean-beam"
  "required|wrapperPaths|scripts/lean-beam-search|bin/lean-beam-search"
  "required|wrapperPaths|scripts/lean-beam-mcp|bin/lean-beam-mcp"
)

usage() {
  cat <<EOF
Usage:
  $installer_cmd [OPTIONS]

Installs the local beam command wrappers and self-contained runtime under:
  $install_root

With no flags, an interactive install asks which Lean toolchains to build Beam for and which
agent skills and MCP clients to set up. Press Enter to accept the suggested Lean versions.
The installer provides:
  - $bin_home/lean-beam
  - $bin_home/lean-beam-search
  - $bin_home/lean-beam-mcp
  - one Beam runtime per selected Lean version

By default, Beam is built for compatible Lean versions already installed through Elan.
Select an exact version to allow Elan to download its SDK if needed.

With --dont-ask and no agent flags, this does not install agent skills.

Optional flags:
  --dont-ask    do not prompt before Beam-owned filesystem edits
  --don't-ask   alias for --dont-ask
  --yes         alias for --dont-ask
  --toolchain <name>
                build and install Beam for an exact Lean toolchain, including RCs
                and patches in supported release lines; may be repeated
  --custom-toolchain
                build and install Beam for an explicit custom Lean toolchain; may be repeated
  --add-toolchain <version>
                add an exact Lean version to the current Beam targets; may be repeated
  --add-custom-toolchain <name>
                add a linked Lean toolchain to the current Beam targets; may be repeated
  --all-validated
                build and install Beam for the versions listed by this checkout
  --codex       install bundled Lean skill into $codex_skills_home
  --claude      install bundled Lean skill into $claude_skills_home
  --pi          install bundled Lean skill into $pi_skills_home
  --opencode    install bundled Lean skill into $opencode_skills_home
  --vibe        install bundled Lean skill into $vibe_skills_home
  --agy         install bundled Lean skill into $agy_skills_home
  --all-skills  install bundled Lean skill for every supported agent target
  --codex-mcp   register lean-beam-mcp with Codex
  --codex-home  Codex home for --codex and --codex-mcp
  --claude-mcp  register lean-beam-mcp with Claude Code user config
  --claude-mcp-config
                Claude Code user .claude.json path for --claude-mcp
  --opencode-mcp
                show the OpenCode command and values for adding lean-beam-mcp
  --opencode-config-dir
                OpenCode config directory for --opencode skills
  --pi-home     Pi Agent home for --pi
  --vibe-mcp    show the Mistral Vibe TOML entry for adding lean-beam-mcp
  --vibe-home   Mistral Vibe home for --vibe skills
  --agy-mcp     register lean-beam-mcp with Antigravity
  --agy-home    Antigravity home directory (contains .gemini/config) for --agy and --agy-mcp
  --all-mcp     register Codex/Claude/Antigravity MCP and show OpenCode/Mistral Vibe MCP setup
  --mcp-toolset <full|core>
                MCP toolset to register (default: full; core exposes 11 core tools)
  -h, --help    show this help

Environment:
  BEAM_BIN_HOME        override the command wrapper directory
  BEAM_INSTALL_ROOT   override the runtime install root
  CODEX_HOME           override the Codex home used by --codex and --codex-mcp
  CLAUDE_HOME          override the Claude home used by --claude
  PI_CODING_AGENT_DIR  override the Pi Agent home used by --pi
  XDG_CONFIG_HOME      base directory for the default OpenCode config directory
  OPENCODE_CONFIG_DIR  override the OpenCode config directory used by --opencode
  VIBE_HOME            override the Mistral Vibe home used by --vibe
  BEAM_AGY_HOME        override the Antigravity home directory used by --agy and --agy-mcp
  BEAM_CLAUDE_MCP_CONFIG
                        override the Claude Code user .claude.json path used by --claude-mcp

Requirements:
  elan must be on PATH so the installer can resolve the selected Lean toolchains
  custom toolchains must already be known to elan, for example through elan toolchain link
EOF
}

skill_install_path_summary() {
  printf '%s/lean-beam\n' "$1"
}

confirm_edit() {
  local action="$1"
  shift
  local reply=""
  local detail=""
  if [ "$dont_ask" -eq 1 ]; then
    return 0
  fi
  if [ ! -t 0 ]; then
    die "refusing to $action without confirmation; rerun with --dont-ask to approve Beam-owned installer edits"
  fi
  printf '\nInstaller wants to %s:\n' "$action" >&2
  for detail in "$@"; do
    printf '  %s\n' "$detail" >&2
  done
  printf 'Allow this edit? [y/N] ' >&2
  IFS= read -r reply
  case "$reply" in
    y|Y|yes|YES|Yes)
      ;;
    *)
      die "cancelled before: $action"
      ;;
  esac
}

path_edit_preapproved() {
  local path="$1"
  local approved_home=""
  if [ "$runtime_writes_approved" -eq 1 ] && path_is_within "$path" "$install_root"; then
    return 0
  fi
  if [ "$bin_writes_approved" -eq 1 ]; then
    case "$path" in
      "$bin_home"|"$bin_home/lean-beam"|"$bin_home/lean-beam-search"|"$bin_home/lean-beam-mcp"|"$bin_home/.link-swap-"*)
        return 0
        ;;
    esac
  fi
  if [ "$source_build_approved" -eq 1 ] && path_is_within "$path" "$repo_root/.lake"; then
    return 0
  fi
  if [ "$approved_write_home_count" -gt 0 ]; then
    for approved_home in ${approved_write_homes[@]+"${approved_write_homes[@]}"}; do
      if path_is_within "$path" "$approved_home"; then
        return 0
      fi
    done
  fi
  return 1
}

confirm_path_edit() {
  local action="$1"
  local path="$2"
  shift 2
  if [ "$dont_ask" -eq 1 ] || path_edit_preapproved "$path"; then
    return 0
  fi
  confirm_edit "$action" "$path" "$@"
}

ensure_dir_for_install() {
  local path="$1"
  local label="$2"
  require_absolute_path "$path" "$label"
  require_not_root "$path" "$label"
  if [ -e "$path" ]; then
    if [ ! -d "$path" ]; then
      die "refusing to use non-directory $label at $path"
    fi
    return 0
  fi
  confirm_path_edit "create $label directory" "$path"
  mkdir -p "$path"
}

require_owned_staging_dir() {
  local path="$1"
  require_path_within "$path" "$install_root" "staging dir"
  case "$(basename "$path")" in
    .staging-*)
      ;;
    *)
      die "refusing to touch unexpected staging dir: $path"
      ;;
  esac
}

validate_install_root_marker() {
  local marker="$install_root/$install_root_marker"
  local field=""
  local marked_root=""
  local marked_root_count=0
  local schema_count=0
  local schema_valid=0
  local owner_count=0
  local owner_valid=0
  local resolved_install_root=""
  local resolved_marked_root=""

  if [ -L "$marker" ] || [ ! -f "$marker" ]; then
    die "refusing to use non-file Beam install root marker: $marker"
  fi
  while IFS= read -r field || [ -n "$field" ]; do
    case "$field" in
      schema=*)
        schema_count=$((schema_count + 1))
        if [ "$field" = "schema=1" ]; then
          schema_valid=$((schema_valid + 1))
        fi
        ;;
      owner=*)
        owner_count=$((owner_count + 1))
        if [ "$field" = "owner=lean-beam" ]; then
          owner_valid=$((owner_valid + 1))
        fi
        ;;
      root=*)
        marked_root_count=$((marked_root_count + 1))
        if [ "$marked_root_count" -eq 1 ]; then
          marked_root="${field#root=}"
        fi
        ;;
    esac
  done <"$marker"
  if [ "$schema_count" -eq 0 ]; then
    die "refusing to use Beam install root marker without schema=1: $marker"
  fi
  if [ "$schema_count" -ne 1 ] || [ "$schema_valid" -ne 1 ]; then
    die "refusing to use Beam install root marker with invalid schema fields: $marker"
  fi
  if [ "$owner_count" -eq 0 ]; then
    die "refusing to use Beam install root marker without owner=lean-beam: $marker"
  fi
  if [ "$owner_count" -ne 1 ] || [ "$owner_valid" -ne 1 ]; then
    die "refusing to use Beam install root marker with invalid owner fields: $marker"
  fi
  if [ "$marked_root_count" -eq 0 ] || [ -z "$marked_root" ]; then
    die "refusing to use Beam install root marker without root: $marker"
  fi
  if [ "$marked_root_count" -ne 1 ]; then
    die "refusing to use Beam install root marker with multiple roots: $marker"
  fi
  case "$marked_root" in
    /*)
      ;;
    *)
      die "refusing to use Beam install root marker with non-absolute root: $marker"
      ;;
  esac
  if [ ! -d "$marked_root" ]; then
    die "refusing to use Beam install root marker with missing root: $marker"
  fi
  resolved_install_root="$(cd -P "$install_root" && pwd)"
  resolved_marked_root="$(cd -P "$marked_root" && pwd)"
  if [ "$resolved_install_root" != "$resolved_marked_root" ]; then
    die "refusing to use Beam install root marker naming a different root: $marker"
  fi
}

ensure_install_root_claimable() {
  local entry=""
  local base=""
  if [ ! -e "$install_root" ]; then
    return 0
  fi
  if [ -L "$install_root" ]; then
    die "refusing to use symlinked install root: $install_root"
  fi
  if [ ! -d "$install_root" ]; then
    die "refusing to use non-directory install root: $install_root"
  fi
  if [ -e "$install_root/$install_root_marker" ] || [ -L "$install_root/$install_root_marker" ]; then
    validate_install_root_marker
    return 0
  fi
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    base="$(basename "$entry")"
    case "$base" in
      current|versions|"$install_root_marker"|.staging-*|.link-swap-*|.install-lock)
        ;;
      *)
        die "refusing to claim install root with unrecognized existing path: $entry"
        ;;
    esac
  done < <(find "$install_root" -mindepth 1 -maxdepth 1 -print)
}

write_install_root_marker() {
  local marker="$install_root/$install_root_marker"
  if [ -e "$marker" ] || [ -L "$marker" ]; then
    validate_install_root_marker
    return 0
  fi
  confirm_path_edit "mark Beam install root as installer-owned" "$marker"
  {
    printf 'schema=1\n'
    printf 'owner=lean-beam\n'
    printf 'root=%s\n' "$install_root"
  } >"$marker"
}

ensure_install_root_ready() {
  require_absolute_path "$install_root" "install root"
  require_not_root "$install_root" "install root"
  ensure_install_root_claimable
  ensure_dir_for_install "$install_root" "install root"
  write_install_root_marker
}

release_install_lock() {
  if [ "$install_lock_owned" -eq 1 ]; then
    if [ -d "$install_lock_dir" ]; then
      if ! rm -f -- "$install_lock_dir/pid"; then
        echo "failed to remove Beam install lock PID file: $install_lock_dir/pid" >&2
        return 1
      fi
      if ! rmdir "$install_lock_dir"; then
        echo "failed to release Beam install lock: $install_lock_dir; remaining contents were preserved" >&2
        return 1
      fi
    fi
    install_lock_owned=0
  fi
}

install_signal_cleanup_traps() {
  trap 'cleanup_install 130; exit 130' INT
  trap 'cleanup_install 143; exit 143' TERM
}

acquire_install_lock() {
  require_path_within "$install_lock_dir" "$install_root" "install lock"
  if mkdir "$install_lock_dir"; then
    install_lock_owned=1
    trap 'cleanup_install "$?" || exit "$?"' EXIT
    install_signal_cleanup_traps
    printf '%s\n' "$$" >"$install_lock_dir/pid"
  else
    die "another Beam install appears to be running: $install_lock_dir"
  fi
}

cleanup_install() {
  local status="$1"
  trap - EXIT INT TERM
  if [ -n "$active_toml_stage" ]; then
    cleanup_toml_stage "$active_toml_stage" "$active_toml_tmp"
  fi
  if [ -n "$active_claude_backup_dir" ]; then
    if [ "$active_claude_restore_ready" -eq 1 ] && [ "$status" -ne 0 ] && [ -f "$active_claude_backup" ] && ! cmp -s "$active_claude_backup" "$active_claude_config"; then
      if ! mv -f "$active_claude_backup" "$active_claude_home/"; then
        echo "failed to restore Claude Code MCP config; original config retained at $active_claude_backup" >&2
        active_claude_backup_dir=""
        active_claude_backup=""
        active_claude_config=""
        active_claude_home=""
        active_claude_restore_ready=0
      fi
    fi
    if [ -n "$active_claude_backup_dir" ]; then
      cleanup_claude_backup "$active_claude_backup_dir" "$active_claude_backup"
    fi
  fi
  if [ -n "$active_skill_staging_dir" ]; then
    if [ "$status" -ne 0 ] && [ -d "$active_skill_previous" ] \
      && { [ -d "$active_skill_staged" ] || [ ! -d "$active_skill_target" ]; }; then
      if ! mv -n "$active_skill_previous" "$active_skill_parent/" || [ -d "$active_skill_previous" ]; then
        rm -rf -- "$active_skill_staged"
        echo "could not restore $active_skill_label skill at $active_skill_target; previous skill retained at $active_skill_previous" >&2
        active_skill_staging_dir=""
      fi
    fi
    if [ -n "$active_skill_staging_dir" ]; then
      rm -rf -- "$active_skill_staging_dir"
    fi
    clear_active_skill_state
  fi
  # Keep the install lock until owned staging cleanup has finished. A cleanup validator may
  # exit, so isolate it without replacing the original operation's status or skipping release.
  if [ -n "$active_staging_root" ]; then
    if ! (remove_owned_staging_dir "$active_staging_root"); then
      echo "failed to remove Beam install staging directory: $active_staging_root" >&2
      if [ "$status" -eq 0 ]; then status=1; fi
    fi
  fi
  if ! release_install_lock; then
    if [ "$status" -eq 0 ]; then status=1; fi
  fi
  return "$status"
}

symlink_target_text() {
  local link_path="$1"
  local target=""
  local link_dir=""
  target="$(readlink "$link_path")"
  require_no_parent_refs "$target" "symlink target"
  case "$target" in
    /*)
      printf '%s\n' "$target"
      ;;
    *)
      link_dir="$(dirname "$link_path")"
      printf '%s/%s\n' "$link_dir" "$target"
      ;;
  esac
}

# Canonical spelling of a path whose trailing components may not exist yet: resolve the nearest
# existing directory physically (for example macOS's /tmp -> /private/tmp) and keep the rest.
canonical_path_text() {
  local parent="$1"
  local suffix=""
  while [ ! -d "$parent" ]; do
    suffix="/$(basename "$parent")$suffix"
    parent="$(dirname "$parent")"
  done
  parent="$(cd -P "$parent" && pwd)" || return 1
  printf '%s%s\n' "$parent" "$suffix"
}

ensure_beam_symlink_or_absent() {
  local path="$1"
  local root="$2"
  local label="$3"
  local target=""
  local canonical_root=""
  require_path_within "$path" "$root" "$label"
  if [ ! -e "$path" ] && [ ! -L "$path" ]; then
    return 0
  fi
  if [ ! -L "$path" ]; then
    if [ -d "$path" ]; then
      die "refusing to replace directory at $path"
    fi
    die "refusing to replace non-Beam path at $path"
  fi
  target="$(symlink_target_text "$path")"
  # Resolve directory aliases before checking ownership. Missing members remain repairable,
  # including a wrapper through a missing current generation or a deleted install root. This
  # checks ownership for replacing a launcher, not admission to execute the damaged installation.
  target="$(canonical_path_text "$target")" || return 1
  canonical_root="$(canonical_path_text "$install_root")" || return 1
  require_path_within "$target" "$canonical_root" "$label target"
}

remove_owned_staging_dir() {
  local path="$1"
  require_owned_staging_dir "$path"
  rm -rf -- "$path"
}

copy_required_repo_path() {
  local src="$1"
  local dest="$2"
  local dest_root="$3"
  require_path_within "$src" "$repo_root" "copy source"
  require_path_within "$dest" "$dest_root" "copy destination"
  if [ ! -e "$src" ] && [ ! -L "$src" ]; then
    die "missing required runtime payload source: $src"
  fi
  ensure_dir_for_install "$(dirname "$dest")" "copy destination parent"
  cp -Rp "$src" "$dest"
}

move_staging_dir_into_versions() {
  local staging_dir="$1"
  local version_dir="$2"
  require_owned_staging_dir "$staging_dir"
  require_path_within "$version_dir" "$versions_root" "version dir"
  if [ -e "$version_dir" ]; then
    if [ ! -d "$version_dir" ]; then
      die "refusing to use non-directory version path: $version_dir"
    fi
    if [ ! -f "$version_dir/manifest.json" ]; then
      die "refusing to reuse unmarked existing version directory: $version_dir"
    fi
  fi
  confirm_path_edit "publish staged runtime version" "$version_dir"
  mv "$staging_dir" "$version_dir"
}

replace_symlink_atomically() {
  local target="$1"
  local link_path="$2"
  local allowed_root="$3"
  local label="$4"
  local link_dir=""
  local tmp_dir=""
  local tmp_link=""
  local no_follow="-T"
  local status=0
  require_absolute_path "$target" "$label target"
  ensure_beam_symlink_or_absent "$link_path" "$allowed_root" "$label"
  link_dir="$(dirname "$link_path")"
  require_path_within "$link_dir" "$allowed_root" "$label parent"
  ensure_dir_for_install "$link_dir" "$label parent"
  confirm_path_edit "publish $label" "$link_path" "$link_path -> $target"
  tmp_dir="$(mktemp -d "$link_dir/.link-swap-XXXXXX")"
  require_path_within "$tmp_dir" "$link_dir" "$label temp dir"
  tmp_link="$tmp_dir/link"
  ln -s "$target" "$tmp_link"
  # The temporary link is on the same filesystem. Replace the directory entry
  # with one rename; ordinary mv follows an existing link to a directory.
  case "$(uname -s)" in
    Darwin) no_follow="-h" ;;
  esac
  if mv -f "$no_follow" "$tmp_link" "$link_path"; then
    :
  else
    status=$?
    rm -f -- "$tmp_link"
  fi
  rmdir "$tmp_dir"
  return "$status"
}

verify_publish_targets() {
  ensure_beam_symlink_or_absent "$current_root" "$install_root" "current link"
  ensure_beam_symlink_or_absent "$bin_home/lean-beam" "$bin_home" "lean-beam wrapper link"
  ensure_beam_symlink_or_absent "$bin_home/lean-beam-search" "$bin_home" "lean-beam-search link"
  ensure_beam_symlink_or_absent "$bin_home/lean-beam-mcp" "$bin_home" "lean-beam-mcp link"
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --dont-ask|"--don't-ask"|--yes)
        dont_ask=1
        ;;
      --toolchain)
        if [ "$#" -lt 2 ]; then
          die "missing value for --toolchain"
        fi
        toolchain_selection_explicit=1
        requested_toolchains+=("$2")
        shift
        ;;
      --custom-toolchain)
        if [ "$#" -lt 2 ]; then
          die "missing value for --custom-toolchain"
        fi
        toolchain_selection_explicit=1
        requested_custom_toolchains+=("$2")
        shift
        ;;
      --add-toolchain|--add-custom-toolchain)
        if [ "$#" -lt 2 ]; then
          die "missing value for $1"
        fi
        toolchain_selection_explicit=1
        add_to_current=1
        if [ "$1" = "--add-toolchain" ]; then
          added_toolchains+=("$2")
        else
          added_custom_toolchains+=("$2")
        fi
        shift
        ;;
      --all-validated)
        toolchain_selection_explicit=1
        install_all_validated=1
        ;;
      --codex)
        skill_selection_explicit=1
        install_codex_skills=1
        ;;
      --claude)
        skill_selection_explicit=1
        install_claude_skills=1
        ;;
      --pi)
        skill_selection_explicit=1
        install_pi_skills=1
        ;;
      --opencode)
        skill_selection_explicit=1
        install_opencode_skills=1
        ;;
      --vibe)
        skill_selection_explicit=1
        install_vibe_skills=1
        ;;
      --agy)
        skill_selection_explicit=1
        install_agy_skills=1
        ;;
      --all-skills)
        skill_selection_explicit=1
        install_codex_skills=1
        install_claude_skills=1
        install_pi_skills=1
        install_opencode_skills=1
        install_vibe_skills=1
        install_agy_skills=1
        ;;
      --codex-mcp)
        mcp_registration_explicit=1
        register_codex_mcp=1
        ;;
      --codex-home)
        if [ "$#" -lt 2 ]; then
          die "missing value for --codex-home"
        fi
        set_codex_home "$2"
        shift
        ;;
      --claude-mcp)
        mcp_registration_explicit=1
        register_claude_mcp=1
        ;;
      --claude-mcp-config)
        if [ "$#" -lt 2 ]; then
          die "missing value for --claude-mcp-config"
        fi
        set_claude_mcp_user_config "$2"
        shift
        ;;
      --opencode-mcp)
        mcp_registration_explicit=1
        register_opencode_mcp=1
        ;;
      --opencode-config-dir)
        if [ "$#" -lt 2 ]; then
          die "missing value for --opencode-config-dir"
        fi
        set_opencode_config_dir "$2"
        shift
        ;;
      --pi-home)
        if [ "$#" -lt 2 ]; then
          die "missing value for --pi-home"
        fi
        set_pi_home "$2"
        shift
        ;;
      --vibe-mcp)
        mcp_registration_explicit=1
        register_vibe_mcp=1
        ;;
      --vibe-home)
        if [ "$#" -lt 2 ]; then
          die "missing value for --vibe-home"
        fi
        set_vibe_home "$2"
        shift
        ;;
      --agy-mcp)
        mcp_registration_explicit=1
        register_agy_mcp=1
        ;;
      --agy-home)
        if [ "$#" -lt 2 ]; then
          die "missing value for --agy-home"
        fi
        set_agy_home "$2"
        shift
        ;;
      --all-mcp)
        mcp_registration_explicit=1
        register_codex_mcp=1
        register_claude_mcp=1
        register_opencode_mcp=1
        register_vibe_mcp=1
        register_agy_mcp=1
        ;;
      --mcp-toolset)
        if [ "$#" -lt 2 ]; then
          die "missing value for --mcp-toolset"
        fi
        case "$2" in
          full|core)
            mcp_toolset="$2"
            ;;
          *)
            die "invalid value for --mcp-toolset: $2 (expected full or core)"
            ;;
        esac
        shift
        ;;
      -h|--help|help)
        usage
        exit 0
        ;;
      *)
        echo "unknown option: $1" >&2
        usage >&2
        exit 1
        ;;
    esac
    shift
  done
}

validate_install_config() {
  require_absolute_path "$repo_root" "repo root"
  require_absolute_path "$bin_home" "bin home"
  require_absolute_path "$install_root" "install root"
  require_not_root "$bin_home" "bin home"
  require_not_root "$install_root" "install root"
  require_path_within "$versions_root" "$install_root" "versions root"
  require_path_within "$current_root" "$install_root" "current link"
}

read_registry_entries() {
  local registry="$1"
  awk '
    {
      sub(/\r$/, "")
      line = $0
      sub(/^[[:space:]]+/, "", line)
      sub(/[[:space:]]+$/, "", line)
      if (line != "" && substr(line, 1, 1) != "#") {
        print line
      }
    }
  ' "$registry"
}

read_validated_toolchains() {
  local registry="$repo_root/validated-lean-toolchains"
  if [ ! -f "$registry" ]; then
    die "missing validated Lean toolchain registry at $registry"
  fi
  read_registry_entries "$registry"
}

load_validated_toolchains() {
  validated_toolchains=()
  local registry_entries=""
  if ! registry_entries="$(read_validated_toolchains)"; then
    die "failed to read validated Lean toolchain registry; restore validated-lean-toolchains from the same Beam revision or fix its read permissions"
  fi
  local toolchain=""
  while IFS= read -r toolchain; do
    [ -n "$toolchain" ] || continue
    if [[ ! "$toolchain" =~ ^leanprover/lean4:v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-rc([1-9][0-9]*))?$ ]]; then
      die "invalid validated Lean toolchain: $toolchain"
    fi
    if array_contains "$toolchain" ${validated_toolchains[@]+"${validated_toolchains[@]}"}; then
      die "duplicate validated Lean toolchain: $toolchain"
    fi
    validated_toolchains+=("$toolchain")
  done <<< "$registry_entries"
}

read_compatible_release_lines() {
  local registry="$repo_root/compatible-lean-release-lines"
  if [ ! -f "$registry" ]; then
    die "missing compatible Lean release-line registry at $registry"
  fi
  read_registry_entries "$registry"
}

load_compatible_release_lines() {
  compatible_release_lines=()
  local registry_entries=""
  if ! registry_entries="$(read_compatible_release_lines)"; then
    die "failed to read compatible Lean release-line registry; restore compatible-lean-release-lines from the same Beam revision or fix its read permissions"
  fi
  local release_line=""
  while IFS= read -r release_line; do
    [ -n "$release_line" ] || continue
    if [[ ! "$release_line" =~ ^leanprover/lean4:v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
      die "invalid compatible Lean release line: $release_line"
    fi
    if array_contains "$release_line" ${compatible_release_lines[@]+"${compatible_release_lines[@]}"}; then
      die "duplicate compatible Lean release line: $release_line"
    fi
    compatible_release_lines+=("$release_line")
  done <<< "$registry_entries"
}

load_toolchain_policy() {
  load_validated_toolchains
  load_compatible_release_lines
}

canonical_release_line_for_toolchain() {
  local toolchain="$1"
  if [[ "$toolchain" =~ ^leanprover/lean4:v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-rc([1-9][0-9]*))?$ ]]; then
    printf 'leanprover/lean4:v%s.%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
    return 0
  fi
  return 1
}

normalize_release_toolchain() {
  local version="${1#leanprover/lean4:}"
  local toolchain="leanprover/lean4:v${version#v}"
  canonical_release_line_for_toolchain "$toolchain" > /dev/null || return 1
  printf '%s\n' "$toolchain"
}

toolchain_is_validated() {
  array_contains "$1" ${validated_toolchains[@]+"${validated_toolchains[@]}"}
}

toolchain_is_release_line_compatible() {
  local release_line=""
  release_line="$(canonical_release_line_for_toolchain "$1")" || return 1
  array_contains "$release_line" ${compatible_release_lines[@]+"${compatible_release_lines[@]}"}
}

toolchain_is_validated_or_compatible() {
  toolchain_is_validated "$1" || toolchain_is_release_line_compatible "$1"
}

require_validated_toolchains_loaded() {
  if [ "${#validated_toolchains[@]}" -eq 0 ]; then
    die "validated-lean-toolchains contains no validated Lean toolchains"
  fi
}

append_unique_selected_toolchain() {
  local toolchain="$1"
  if [ "${#selected[@]}" -eq 0 ] || ! array_contains "$toolchain" ${selected[@]+"${selected[@]}"}; then
    selected+=("$toolchain")
  fi
}

append_unique_custom_toolchain() {
  local toolchain="$1"
  if [ "${#custom_selected[@]}" -eq 0 ] || ! array_contains "$toolchain" ${custom_selected[@]+"${custom_selected[@]}"}; then
    custom_selected+=("$toolchain")
  fi
}

valid_custom_toolchain_name() {
  case "$1" in
    ''|-*|.|..|*[[:space:][:cntrl:],]*|*\\*) return 1 ;;
  esac
}

validate_custom_toolchain_name() {
  [ -n "$1" ] || die "custom Lean toolchain must not be empty"
  valid_custom_toolchain_name "$1" || die "invalid custom Lean toolchain name: $1"
}

# Inspect Elan's local SDK directories without resolving or running a toolchain.
installed_toolchain_sdk() {
  local encoded="${1//\//--}"
  local sdk="${ELAN_HOME:-$HOME/.elan}/toolchains/${encoded//:/---}"
  local suffix=""
  if [ "${OS:-}" = "Windows_NT" ]; then
    suffix=".exe"
  fi
  if [[ -f "$sdk/bin/lean$suffix" && -x "$sdk/bin/lean$suffix" &&
        -f "$sdk/bin/lake$suffix" && -x "$sdk/bin/lake$suffix" ]]; then
    printf '%s\n' "$sdk"
    return 0
  fi
  return 1
}

# Resolve both the Elan SDK directory and any links at its Lean executable, without running it.
installed_compiler_path() {
  local sdk="" path="" link="" directory="" links=0
  sdk="$(installed_toolchain_sdk "$1")" || return 1
  path="$sdk/bin/lean"
  if [ "${OS:-}" = "Windows_NT" ]; then
    path="$path.exe"
  fi
  while [ -L "$path" ]; do
    [ "$links" -lt 40 ] || return 1
    links=$((links + 1))
    link="$(readlink "$path")" || return 1
    case "$link" in
      /*) path="$link" ;;
      *) path="${path%/*}/$link" ;;
    esac
  done
  [ -f "$path" ] || return 1
  directory="$(cd -P -- "${path%/*}/" && pwd)" || return 1
  printf '%s/%s\n' "${directory%/}" "${path##*/}"
}

list_local_release_toolchains() {
  local elan_dir="${ELAN_HOME:-$HOME/.elan}"
  local prefix="leanprover--lean4---v"
  local sdk=""
  local version=""
  local toolchain=""
  for sdk in "$elan_dir"/toolchains/"$prefix"*; do
    version="${sdk##*/}"
    toolchain="leanprover/lean4:v${version#"$prefix"}"
    if toolchain_is_validated_or_compatible "$toolchain" &&
        installed_toolchain_sdk "$toolchain" > /dev/null; then
      printf '%s\n' "$toolchain"
    fi
  done
}

sort_release_toolchains() {
  # Sort numeric version fields descending, with stable first and newer RCs first.
  awk '{ version = $0; sub(/^leanprover\/lean4:v/, "", version)
    split(version, fields, /[.-]/)
    rc = fields[4]; sub(/^rc/, "", rc)
    print fields[1], fields[2], fields[3], (rc == "" ? 1 : 0), rc + 0, $0 }' |
    LC_ALL=C sort -k1,1nr -k2,2nr -k3,3nr -k4,4nr -k5,5nr -k6,6 |
    awk '!seen[$6]++ { print $6 }'
}

prepare_local_toolchains() {
  local toolchain=""
  load_toolchain_policy
  require_validated_toolchains_loaded
  prepared_local_toolchains=()
  while IFS= read -r toolchain; do
    prepared_local_toolchains+=("$toolchain")
  done < <(list_local_release_toolchains | sort_release_toolchains)
}

active_runtime_directory() (
  if [[ ! -e "$current_root" && ! -L "$current_root" ]]; then
    return 0
  fi
  validate_install_root_marker
  local root="" runtime="" payload=""
  root="$(cd -P "$install_root" && pwd)" || return 1
  if [ ! -L "$current_root" ] || ! runtime="$(cd -P "$current_root" && pwd)"; then
    die "cannot resolve the current Beam installation at $current_root"
  fi
  payload="${runtime##*/}"
  if [ "${runtime%/*}" != "$root/versions" ] || ! [[ "$payload" =~ ^[0-9a-f]{64}$ ]]; then
    die "current Beam installation must name a generation under $root/versions"
  fi
  validate_runtime_payload_layout "$runtime"
  printf '%s\n' "$runtime"
)

active_manifest_identity() {
  local runtime="$1"
  local hasher="" hash=""
  hasher="$(hash_tool)" || return 1
  if [ "$hasher" = shasum ]; then
    hash="$(shasum -a 256 < "$runtime/manifest.json")" || return 1
  else
    hash="$(sha256sum < "$runtime/manifest.json")" || return 1
  fi
  printf '%s %s\n' "${runtime##*/}" "${hash%% *}"
}

read_active_manifest_targets() {
  local runtime="$1"
  local manifest="$runtime/manifest.json"
  local payload="${runtime##*/}"
  local toolchain="" sdk="" targets=""
  if [ -x "$construction_tool" ] &&
      targets="$("$construction_tool" generation-targets "$manifest" "$payload" 2>/dev/null)"; then
    printf '%s\n' "$targets"
    return 0
  fi
  for toolchain in ${prepared_local_toolchains[@]+"${prepared_local_toolchains[@]}"}; do
    if sdk="$(installed_toolchain_sdk "$toolchain")"; then
      break
    fi
  done
  if [ -z "$sdk" ]; then
    printf 'Reading the active Beam manifest requires a local compatible Lean SDK or a built installer.\n' >&2
    return 1
  fi
  # Interpret the same typed decoder and checksum code on a cold checkout.
  {
    cat "$repo_root/Beam/Installation/Components.lean"
    sed '/^import Beam\./d' "$repo_root/Beam/Installation/Manifest.lean" \
      "$repo_root/Beam/Install/Checksum.lean" "$repo_root/Beam/Install/Generation.lean"
    cat <<'LEAN'
def main (args : List String) : IO Unit := do
  let [path, payload] := args | throw <| IO.userError "expected manifest path and generation"
  Beam.Install.Generation.printTargets path payload
LEAN
  } | env -u LEAN_SYSROOT -u LEAN_PATH -u LEAN_SRC_PATH "$sdk/bin/lean" --run /dev/stdin "$manifest" "$payload"
}

active_install_snapshot() {
  local runtime="" identity="" names=""
  runtime="$(active_runtime_directory)" || return 1
  [ -n "$runtime" ] || return 0
  identity="$(active_manifest_identity "$runtime")" || return 1
  names="$(read_active_manifest_targets "$runtime")" || return 1
  if [ "$identity" != "$(active_manifest_identity "$runtime")" ] ||
      [ "$runtime" != "$(active_runtime_directory)" ]; then
    printf 'The active Beam installation changed while reading its manifest. Retry.\n' >&2
    return 1
  fi
  printf '%s\n%s\n' "$identity" "$names"
}

prepare_active_installation() {
  local snapshot="" name=""
  prepared_active_toolchains=()
  prepared_active_identity=""
  track_active_installation=0
  if [ "$add_to_current" -eq 0 ] && [ "$toolchain_selection_explicit" -eq 1 ]; then
    return 0
  fi
  if ! snapshot="$(active_install_snapshot)"; then
    if [ "$add_to_current" -eq 1 ]; then
      die "cannot add toolchains without a valid current Beam installation record"
    fi
    printf 'Could not read the current Beam targets. Review the complete replacement list.\n' >&2
    return 0
  fi
  track_active_installation=1
  [ -n "$snapshot" ] || return 0
  {
    IFS= read -r prepared_active_identity
    while IFS= read -r name; do
      prepared_active_toolchains+=("$name")
    done
  } <<< "$snapshot"
}

verify_active_installation() {
  [ "$track_active_installation" -eq 1 ] || return 0
  local runtime="" identity=""
  runtime="$(active_runtime_directory)" || die "the active Beam installation changed; retry the installer"
  if [ -n "$runtime" ]; then
    identity="$(active_manifest_identity "$runtime")" || die "cannot recheck the active Beam manifest"
  fi
  if [ "$identity" != "$prepared_active_identity" ]; then
    die "the active Beam installation changed after toolchain selection; retry the installer"
  fi
}

retained_generation_directory() {
  if [ "$add_to_current" -eq 1 ] && [ -n "$prepared_active_identity" ]; then
    printf '%s/%s\n' "$versions_root" "${prepared_active_identity%% *}"
  fi
}

toolchain_can_be_retained() {
  if canonical_release_line_for_toolchain "$1" > /dev/null && ! toolchain_is_validated_or_compatible "$1"; then
    return 1
  fi
  installed_toolchain_sdk "$1" > /dev/null
}

parse_toolchain_choices() {
  local choices=()
  local toolchain=""
  local custom_toolchain=""
  local token=""
  local index=""
  selected=()
  custom_selected=()
  IFS=$' \t' read -r -a choices <<< "${1//,/ }"
  if [ -z "${choices[*]-}" ]; then
    return 0
  fi
  for token in ${choices[@]+"${choices[@]}"}; do
    case "$(normalize_choice "$token")" in
      all)
        for toolchain in ${default_toolchains[@]+"${default_toolchains[@]}"}; do
          append_toolchain_by_policy "$toolchain"
        done
        ;;
      custom:*)
        custom_toolchain="${token#*:}"
        if ! valid_custom_toolchain_name "$custom_toolchain"; then
          printf 'Invalid custom Lean toolchain: %s. Enter custom:<name> for a linked SDK.\n' "$token" >&2
          return 1
        fi
        append_unique_custom_toolchain "$custom_toolchain"
        ;;
      *[!0-9]*)
        if ! toolchain="$(normalize_release_toolchain "$token")" ||
            ! toolchain_is_validated_or_compatible "$toolchain"; then
          printf 'Unsupported Lean version: %s. Enter a listed number or an exact supported version.\n' "$token" >&2
          return 1
        fi
        append_unique_selected_toolchain "$toolchain"
        ;;
      *)
        if ! [[ "$token" =~ ^[1-9][0-9]{0,8}$ ]] || [ "$token" -gt "${#menu_toolchains[@]}" ]; then
          printf 'No Lean version numbered %s.\n' "$token" >&2
          return 1
        fi
        index=$((token - 1))
        append_toolchain_by_policy "${menu_toolchains[$index]}"
        ;;
    esac
  done
}

append_toolchain_by_policy() {
  if toolchain_is_validated_or_compatible "$1"; then
    append_unique_selected_toolchain "$1"
  else
    append_unique_custom_toolchain "$1"
  fi
}

list_suggested_toolchains() {
  local toolchain="" compiler="" index=0 count=0
  local candidates=(${prepared_local_toolchains[@]+"${prepared_local_toolchains[@]}"}) names=() compilers=()
  for toolchain in ${prepared_active_toolchains[@]+"${prepared_active_toolchains[@]}"}; do
    if ! toolchain_is_validated_or_compatible "$toolchain" && toolchain_can_be_retained "$toolchain"; then
      candidates+=("$toolchain")
    fi
  done
  for toolchain in ${candidates[@]+"${candidates[@]}"}; do
    compiler="$(installed_compiler_path "$toolchain")" || continue
    for ((index = 0; index < count; index++)); do
      [ "${compilers[$index]}" != "$compiler" ] || break
    done
    if [ "$index" -eq "$count" ] ||
        array_contains "$toolchain" ${prepared_active_toolchains[@]+"${prepared_active_toolchains[@]}"}; then
      names[index]="$toolchain"
      compilers[index]="$compiler"
    fi
    if [ "$index" -eq "$count" ]; then
      count=$((count + 1))
    fi
  done
  for toolchain in ${names[@]+"${names[@]}"}; do
    printf '%s\n' "$toolchain"
  done
}

prompt_toolchain_selection() {
  local selected=()
  local custom_selected=()
  local default_toolchains=()
  local menu_toolchains=()
  local toolchain=""
  local label=""
  local reply=""

  while IFS= read -r toolchain; do
    default_toolchains+=("$toolchain")
  done < <(list_suggested_toolchains)
  if [ -z "${default_toolchains[*]-}" ]; then
    default_toolchains=("$prepared_repo_toolchain")
  fi
  print_section "$style_blue" "Build and Install Beam"
  printf 'Suggested Lean versions\n' >&2
  while IFS= read -r toolchain; do
    if installed_toolchain_sdk "$toolchain" > /dev/null; then
      array_contains "$toolchain" ${default_toolchains[@]+"${default_toolchains[@]}"} || continue
      label="installed"
    elif toolchain_is_validated_or_compatible "$toolchain"; then
      label="not installed - Elan will download"
    else
      label="not installed - link the SDK first"
    fi
    if array_contains "$toolchain" ${prepared_active_toolchains[@]+"${prepared_active_toolchains[@]}"}; then
      label="$label, active in Beam"
    fi
    menu_toolchains+=("$toolchain")
    printf '  %2d  %s (%s)\n' "${#menu_toolchains[@]}" "${toolchain#leanprover/lean4:v}" "$label" >&2
  done < <(
    {
      printf '%s\n' ${validated_toolchains[@]+"${validated_toolchains[@]}"} ${prepared_local_toolchains[@]+"${prepared_local_toolchains[@]}"}
      for toolchain in ${prepared_active_toolchains[@]+"${prepared_active_toolchains[@]}"}; do
        if toolchain_is_validated_or_compatible "$toolchain"; then
          printf '%s\n' "$toolchain"
        fi
      done
    } | sort_release_toolchains
    for toolchain in ${prepared_active_toolchains[@]+"${prepared_active_toolchains[@]}"}; do
      if ! canonical_release_line_for_toolchain "$toolchain" > /dev/null; then
        printf '%s\n' "$toolchain"
      fi
    done
  )
  printf '\nFor a different set, enter numbers or exact versions (e.g. 2, 4.34.0).\n' >&2
  printf 'Use custom:<name> to select a linked toolchain.\n' >&2
  while true; do
    if [ -n "${prepared_local_toolchains[*]-}" ] ||
        installed_toolchain_sdk "${default_toolchains[0]}" > /dev/null; then
      printf 'Build Beam for [Enter: installed versions]: ' >&2
    else
      printf 'Build Beam for [Enter: %s, download via Elan]: ' "${prepared_repo_toolchain#leanprover/lean4:v}" >&2
    fi
    IFS= read -r reply || die "no Lean toolchain selection received"
    if parse_toolchain_choices "$reply"; then
      break
    fi
  done
  requested_toolchains=(${selected[@]+"${selected[@]}"})
  requested_custom_toolchains=(${custom_selected[@]+"${custom_selected[@]}"})
}

prompt_skill_selection() {
  local selection=""
  local target=""
  selection="$(prompt_agent_target_multi_choice \
    "Agent Skills" \
    "Lean agent skill targets to install:" \
    "Install Lean skill" \
    "skill" \
    "codex|Codex ($codex_skills_home)|c" \
    "claude|Claude Code ($claude_skills_home)|claude-code" \
    "pi|Pi Agent ($pi_skills_home)|p pi-agent" \
    "vibe|Mistral Vibe ($vibe_skills_home)|v mistral mistral-vibe" \
    "opencode|OpenCode ($opencode_skills_home)|o open-code" \
    "agy|Antigravity ($agy_skills_home)|antigravity")"
  install_codex_skills=0
  install_claude_skills=0
  install_pi_skills=0
  install_opencode_skills=0
  install_vibe_skills=0
  install_agy_skills=0
  for target in $selection; do
    case "$target" in
      none)
        ;;
      codex)
        install_codex_skills=1
        ;;
      claude)
        install_claude_skills=1
        ;;
      pi)
        install_pi_skills=1
        ;;
      opencode)
        install_opencode_skills=1
        ;;
      vibe)
        install_vibe_skills=1
        ;;
      agy)
        install_agy_skills=1
        ;;
    esac
  done
}

maybe_prompt_interactive_choices() {
  if [ "$dont_ask" -eq 1 ] || [ ! -t 0 ]; then
    return 0
  fi
  if [ "$toolchain_selection_explicit" -eq 0 ]; then
    prompt_toolchain_selection
  fi
  if [ "$skill_selection_explicit" -eq 0 ]; then
    prompt_skill_selection
  fi
  if [ "$mcp_registration_explicit" -eq 0 ]; then
    prompt_mcp_registration_selection
  fi
}

resolve_prepared_toolchain_selection() {
  local selected=()
  local custom_selected=()
  local download_candidates=()
  local toolchain="" input=""
  local exact_inputs=()
  local custom_inputs=()

  if [ "$add_to_current" -eq 1 ]; then
    for toolchain in ${prepared_active_toolchains[@]+"${prepared_active_toolchains[@]}"}; do
      if ! toolchain_can_be_retained "$toolchain"; then
        die "cannot keep active Lean target $toolchain; restore its supported SDK or choose a complete replacement set with --toolchain"
      fi
      append_toolchain_by_policy "$toolchain"
    done
    exact_inputs=(${added_toolchains[@]+"${added_toolchains[@]}"})
    custom_inputs=(${added_custom_toolchains[@]+"${added_custom_toolchains[@]}"})
  elif [ "$install_all_validated" -eq 1 ]; then
    exact_inputs=(${validated_toolchains[@]+"${validated_toolchains[@]}"})
    custom_inputs=(${requested_custom_toolchains[@]+"${requested_custom_toolchains[@]}"})
  elif [ "${#requested_toolchains[@]}" -gt 0 ] || [ "${#requested_custom_toolchains[@]}" -gt 0 ]; then
    exact_inputs=(${requested_toolchains[@]+"${requested_toolchains[@]}"})
    custom_inputs=(${requested_custom_toolchains[@]+"${requested_custom_toolchains[@]}"})
  else
    while IFS= read -r toolchain; do
      append_toolchain_by_policy "$toolchain"
    done < <(list_suggested_toolchains)
    if [ -z "${selected[*]-}" ] && [ -z "${custom_selected[*]-}" ]; then
      exact_inputs=("$prepared_repo_toolchain")
    fi
  fi

  for input in ${exact_inputs[@]+"${exact_inputs[@]}"}; do
    if ! toolchain="$(normalize_release_toolchain "$input")" ||
        ! toolchain_is_validated_or_compatible "$toolchain"; then
      die "unsupported Lean toolchain requested for install: $input"
    fi
    append_unique_selected_toolchain "$toolchain"
    if ! array_contains "$toolchain" ${prepared_active_toolchains[@]+"${prepared_active_toolchains[@]}"} ||
        [ "$add_to_current" -eq 0 ]; then
      download_candidates+=("$toolchain")
    fi
  done
  for toolchain in ${custom_inputs[@]+"${custom_inputs[@]}"}; do
    validate_custom_toolchain_name "$toolchain"
    if [ "$add_to_current" -eq 1 ] && ! installed_toolchain_sdk "$toolchain" > /dev/null; then
      die "cannot add custom Lean target $toolchain; link or install it locally first"
    fi
    append_toolchain_by_policy "$toolchain"
  done

  prepared_selected_toolchains=(${selected[@]+"${selected[@]}"} ${custom_selected[@]+"${custom_selected[@]}"})
  prepared_custom_toolchains=(${custom_selected[@]+"${custom_selected[@]}"})
  prepared_download_toolchains=()
  for toolchain in ${download_candidates[@]+"${download_candidates[@]}"}; do
    if ! installed_toolchain_sdk "$toolchain" > /dev/null &&
        ! array_contains "$toolchain" ${prepared_download_toolchains[@]+"${prepared_download_toolchains[@]}"}; then
      prepared_download_toolchains+=("$toolchain")
    fi
  done
}

validate_toolchain_flags() {
  if [ "$add_to_current" -eq 1 ] &&
      { [ "$install_all_validated" -eq 1 ] ||
        [ "${#requested_toolchains[@]}" -gt 0 ] ||
        [ "${#requested_custom_toolchains[@]}" -gt 0 ]; }; then
    die "cannot combine --add-toolchain or --add-custom-toolchain with replacement toolchain flags"
  fi
  if [ "$install_all_validated" -eq 1 ] && [ "${#requested_toolchains[@]}" -gt 0 ]; then
    die "cannot combine --all-validated with --toolchain"
  fi
}

prepare_frontend_toolchain() {
  local toolchain=""
  prepared_frontend_toolchain="$prepared_repo_toolchain"
  if prepared_frontend_sdk="$(installed_toolchain_sdk "$prepared_frontend_toolchain")"; then
    return 0
  fi
  for toolchain in ${prepared_local_toolchains[@]+"${prepared_local_toolchains[@]}"}; do
    if prepared_frontend_sdk="$(installed_toolchain_sdk "$toolchain")"; then
      prepared_frontend_toolchain="$toolchain"
      return 0
    fi
  done
  if [ -n "${prepared_local_toolchains[*]-}" ]; then
    die "the local Lean SDK is no longer available; restore it and retry"
  fi
  if [ -n "${prepared_download_toolchains[*]-}" ]; then
    prepared_frontend_toolchain="${prepared_download_toolchains[0]}"
  elif [ "$add_to_current" -eq 1 ]; then
    die "adding toolchains requires an installed compatible Lean SDK to build the Beam commands"
  fi
}

runtime_artifacts_ready() {
  [ -x "$beam_cli" ] \
    && [ -x "$construction_tool" ] \
    && [ -x "$repo_root/.lake/build/bin/beam-daemon" ] \
    && [ -x "$repo_root/.lake/build/bin/lean-beam-mcp" ] \
    && [ -f "$repo_root/.lake/build/lib/$beam_lsp_plugin_shared_lib" ]
}

print_install_plan() {
  print_section "$style_blue" "Install Plan"
  print_field "runtime" "$install_root"
  print_field "commands" "$bin_home/{lean-beam,lean-beam-search,lean-beam-mcp}"
  print_toolchain_list "build Beam for" ${prepared_selected_toolchains[@]+"${prepared_selected_toolchains[@]}"}
  if [ "$add_to_current" -eq 1 ]; then
    print_field "target set" "keep active targets and add the requested toolchains"
  else
    print_field "target set" "these toolchains replace the previous selection"
  fi
  if [ -n "${prepared_download_toolchains[*]-}" ]; then
    print_toolchain_list "Elan will download" ${prepared_download_toolchains[@]+"${prepared_download_toolchains[@]}"}
  fi
  if [ -z "$prepared_frontend_sdk" ] &&
      ! array_contains "$prepared_frontend_toolchain" ${prepared_download_toolchains[@]+"${prepared_download_toolchains[@]}"}; then
    print_field "Elan will download" "$prepared_frontend_toolchain (to build the Beam commands)"
  fi
  if [ "$install_codex_skills" -eq 0 ] && [ "$install_claude_skills" -eq 0 ] \
    && [ "$install_pi_skills" -eq 0 ] && [ "$install_opencode_skills" -eq 0 ] \
    && [ "$install_vibe_skills" -eq 0 ] && [ "$install_agy_skills" -eq 0 ]; then
    print_field "skills" "none"
  else
    if [ "$install_codex_skills" -eq 1 ]; then
      print_field "Codex skills" "$(skill_install_path_summary "$codex_skills_home")"
    fi
    if [ "$install_claude_skills" -eq 1 ]; then
      print_field "Claude skills" "$(skill_install_path_summary "$claude_skills_home")"
    fi
    if [ "$install_pi_skills" -eq 1 ]; then
      print_field "Pi Agent skills" "$(skill_install_path_summary "$pi_skills_home")"
    fi
    if [ "$install_opencode_skills" -eq 1 ]; then
      print_field "OpenCode skills" "$(skill_install_path_summary "$opencode_skills_home")"
    fi
    if [ "$install_vibe_skills" -eq 1 ]; then
      print_field "Mistral Vibe skills" "$(skill_install_path_summary "$vibe_skills_home")"
    fi
    if [ "$install_agy_skills" -eq 1 ]; then
      print_field "Antigravity skills" "$(skill_install_path_summary "$agy_skills_home")"
    fi
  fi
  if [ "$register_codex_mcp" -eq 0 ] && [ "$register_claude_mcp" -eq 0 ] \
    && [ "$register_opencode_mcp" -eq 0 ] && [ "$register_vibe_mcp" -eq 0 ] \
    && [ "$register_agy_mcp" -eq 0 ]; then
    print_field "MCP setup" "none"
  else
    local mcp_plan_target="$bin_home/lean-beam-mcp"
    if [ "$mcp_toolset" = "core" ]; then
      mcp_plan_target="$mcp_plan_target --toolset core"
    fi
    if [ "$register_codex_mcp" -eq 1 ]; then
      print_field "Codex MCP" "lean-beam -> $mcp_plan_target"
    fi
    if [ "$register_claude_mcp" -eq 1 ]; then
      print_field "Claude MCP" "lean-beam -> $mcp_plan_target"
    fi
    if [ "$register_opencode_mcp" -eq 1 ]; then
      print_field "OpenCode MCP" "manual: opencode mcp add"
    fi
    if [ "$register_vibe_mcp" -eq 1 ]; then
      print_field "Mistral Vibe MCP" "manual TOML snippet shown after install"
    fi
    if [ "$register_agy_mcp" -eq 1 ]; then
      print_field "Antigravity MCP" "lean-beam -> $mcp_plan_target"
    fi
  fi
  print_field "source build" "$repo_root/.lake"
  if [ "$dont_ask" -eq 0 ]; then
    print_field "approval" "one grouped write-permission prompt"
    if [ "$register_agy_mcp" -eq 1 ]; then
      print_field "" "separate preview and approval for Antigravity config edits"
    fi
  else
    print_field "approval" "--dont-ask supplied; safety checks still apply"
  fi
}

validate_runtime_payload_layout() {
  local root="$1"
  local entry=""
  local category=""
  local dest_rel=""
  local path=""
  for entry in ${runtime_payload_spec[@]+"${runtime_payload_spec[@]}"}; do
    IFS='|' read -r _ category _ dest_rel <<< "$entry"
    path="$root/$dest_rel"
    case "$category" in
      rootFiles|runtimePaths|wrapperPaths)
        if [ -L "$path" ] || [ ! -f "$path" ]; then
          die "installed runtime is missing required regular file: $path"
        fi
        ;;
      *)
        die "unknown runtime payload category: $category"
        ;;
    esac
    case "$dest_rel" in
      libexec/beam-cli|libexec/lean-beam-mcp|bin/lean-beam|bin/lean-beam-search|bin/lean-beam-mcp)
        if [ ! -x "$path" ]; then
          die "installed runtime has a non-executable command: $path"
        fi
        ;;
    esac
  done
  if [ -L "$root/manifest.json" ] || [ ! -f "$root/manifest.json" ]; then
    die "installed runtime manifest must be a regular non-symlinked file: $root/manifest.json"
  fi
}

validate_runtime_version_for_reuse() {
  local version_root="$1"
  local expected_payload_id="$2"
  require_path_within "$version_root" "$versions_root" "installed runtime version"
  validate_runtime_payload_layout "$version_root"
  "$construction_tool" verify-installed "$version_root"
  if [ "$(basename "$version_root")" != "$expected_payload_id" ]; then
    die "installed runtime directory does not match its generation"
  fi
}

ensure_runtime_artifacts() {
  local retained_generation=""
  confirm_path_edit "build Beam runtime artifacts in the source checkout" "$repo_root/.lake/build"
  prepared_frontend_prefix="$prepared_frontend_sdk"
  if [ -z "$prepared_frontend_prefix" ]; then
    retained_generation="$(retained_generation_directory)"
    if [ -n "$retained_generation" ]; then
      "$construction_tool" verify-retained-generation "$retained_generation" || return 1
    fi
    prepared_frontend_prefix="$(env -u LEAN_SYSROOT elan run --install "$prepared_frontend_toolchain" lean --print-prefix)"
  fi
  prepared_frontend_prefix="$(cd -P "$prepared_frontend_prefix" && pwd)"
  echo "building beam runtime artifacts" >&2
  (
    cd "$repo_root"
    env -u LAKE_HOME -u LEAN_PATH -u LEAN_SRC_PATH -u LEAN_CC -u LEAN_AR -u LEAN_ABORT_ON_PANIC \
      LEAN="$prepared_frontend_prefix/bin/lean" LEAN_SYSROOT="$prepared_frontend_prefix" \
      "$prepared_frontend_prefix/bin/lake" build \
      Beam.LSP:shared beam-cli beam-daemon lean-beam-mcp beam-install-runtime
  )
  if ! runtime_artifacts_ready; then
    die "Beam runtime build completed but required artifacts are missing"
  fi
}

repo_source_commit() {
  git -C "$repo_root" rev-parse HEAD 2>/dev/null || true
}

require_elan() {
  if ! command -v elan >/dev/null 2>&1; then
    echo "missing elan on PATH; beam install requires elan to prebuild the pinned Lean bundle" >&2
    exit 1
  fi
}

require_repo_toolchain() {
  local toolchain="$1"
  if [ -z "$toolchain" ]; then
    echo "missing pinned Lean toolchain in $repo_root/lean-toolchain; refusing incomplete install" >&2
    exit 1
  fi
}

stage_runtime_tree() {
  local dest="$1"
  local entry=""
  local mode=""
  local src_rel=""
  local dest_rel=""
  local toolchain=""
  mkdir -p "$dest"
  for entry in ${runtime_payload_spec[@]+"${runtime_payload_spec[@]}"}; do
    IFS='|' read -r mode _ src_rel dest_rel <<< "$entry"
    case "$mode" in
      required)
        copy_required_repo_path "$repo_root/$src_rel" "$dest/$dest_rel" "$dest"
        ;;
      generated)
        case "$dest_rel" in
          custom-lean-toolchains)
            ensure_dir_for_install "$(dirname "$dest/$dest_rel")" "custom toolchain registry parent"
            : > "$dest/$dest_rel"
            for toolchain in ${prepared_custom_toolchains[@]+"${prepared_custom_toolchains[@]}"}; do
              printf '%s\n' "$toolchain" >> "$dest/$dest_rel"
            done
            ;;
          *)
            die "unknown generated runtime payload: $dest_rel"
            ;;
        esac
        ;;
      *)
        die "unknown runtime payload mode: $mode"
        ;;
    esac
  done
}

ensure_skill_target_replaceable() {
  local target="$1"
  local label="$2"
  require_absolute_path "$target" "$label skill directory"
  if [ ! -e "$target" ] && [ ! -L "$target" ]; then
    return 0
  fi
  if [ -L "$target" ]; then
    die "refusing to replace symlinked $label skill directory at $target"
  fi
  if [ ! -d "$target" ]; then
    die "refusing to replace non-directory $label skill path at $target"
  fi
  if [ ! -f "$target/$skill_owner_marker" ]; then
    die "refusing to replace unmarked existing $label skill directory at $target"
  fi
}

clear_active_skill_state() {
  active_skill_staging_dir=""
  active_skill_parent=""
  active_skill_staged=""
  active_skill_previous=""
  active_skill_label=""
  active_skill_target=""
}

# Restore a moved previous skill directory on failure and remove the staging directory.
# Track active swap state in top-level globals so cleanup_install can also recover on SIGINT/SIGTERM
# without relying on Bash 3.2 subshell-local EXIT traps.
abort_skill_install() {
  local parent="$1"
  local staging_dir="$2"
  local staged_skill="$3"
  local previous_skill="$4"
  local label="$5"
  local target_dir="$6"
  local message="$7"
  if [ -d "$previous_skill" ]; then
    if ! mv -n "$previous_skill" "$parent/" || [ -d "$previous_skill" ]; then
      clear_active_skill_state
      rm -rf -- "$staged_skill"
      die "could not restore $label skill at $target_dir; previous skill retained at $previous_skill"
    fi
  fi
  rm -rf -- "$staging_dir"
  clear_active_skill_state
  die "$message"
}

install_one_skill() {
  local source_dir="$1"
  local target_dir="$2"
  local label="$3"
  local parent="" staging_dir="" staged_skill="" previous_skill=""
  require_path_within "$source_dir" "$repo_root" "$label skill source"
  require_absolute_path "$target_dir" "$label skill target"
  parent="$(dirname "$target_dir")"
  ensure_dir_for_install "$parent" "$label skill parent" || return
  ensure_skill_target_replaceable "$target_dir" "$label"
  confirm_path_edit "install $label skill" "$target_dir" || return
  staging_dir="$(mktemp -d "$parent/.${label}.staging-XXXXXX")" || return
  require_path_within "$staging_dir" "$parent" "$label skill staging directory"
  staged_skill="$staging_dir/${target_dir##*/}"
  previous_skill="$staging_dir/previous/${target_dir##*/}"
  active_skill_parent="$parent"
  active_skill_staged="$staged_skill"
  active_skill_previous="$previous_skill"
  active_skill_label="$label"
  active_skill_target="$target_dir"
  active_skill_staging_dir="$staging_dir"
  install_signal_cleanup_traps

  # Keep the previous directory until the staged directory has been published.
  # Pass the parent to mv so a concurrent directory at the target cannot cause nesting.
  if ! mkdir "$staged_skill" "$staging_dir/previous"; then
    abort_skill_install "$parent" "$staging_dir" "$staged_skill" "$previous_skill" "$label" "$target_dir" \
      "could not prepare staging directory for $label skill at $target_dir"
  fi
  if ! cp -Rp "$source_dir/." "$staged_skill/" || [ ! -f "$staged_skill/SKILL.md" ]; then
    abort_skill_install "$parent" "$staging_dir" "$staged_skill" "$previous_skill" "$label" "$target_dir" \
      "could not stage $label skill for $target_dir"
  fi
  if ! printf 'schema=1\nowner=lean-beam\nskill=%s\n' "$label" >"$staged_skill/$skill_owner_marker"; then
    abort_skill_install "$parent" "$staging_dir" "$staged_skill" "$previous_skill" "$label" "$target_dir" \
      "could not mark staged $label skill for $target_dir"
  fi
  if ! (ensure_skill_target_replaceable "$target_dir" "$label"); then
    rm -rf -- "$staging_dir"
    clear_active_skill_state
    return 1
  fi
  if [ -e "$target_dir" ]; then
    if ! mv "$target_dir" "$staging_dir/previous/"; then
      abort_skill_install "$parent" "$staging_dir" "$staged_skill" "$previous_skill" "$label" "$target_dir" \
        "could not move previous $label skill aside at $target_dir"
    fi
  fi
  if ! mv -n "$staged_skill" "$parent/" || [ -d "$staged_skill" ]; then
    abort_skill_install "$parent" "$staging_dir" "$staged_skill" "$previous_skill" "$label" "$target_dir" \
      "could not publish $label skill at $target_dir"
  fi
  active_skill_previous=""
  rm -rf -- "$staging_dir"
  clear_active_skill_state
}

install_skill_target() {
  local label="$1"
  local skills_home="$2"
  install_one_skill "$repo_root/skills/lean-beam" "$skills_home/lean-beam" "lean-beam" || return
  installed_skill_targets+=("$label: lean-beam: $skills_home")
}

verify_skill_home_targets() {
  local skills_home="$1"
  require_absolute_path "$skills_home" "skills home"
  ensure_skill_target_replaceable "$skills_home/lean-beam" "lean-beam"
}

verify_requested_skill_targets() {
  if [ "$install_codex_skills" -eq 1 ]; then
    verify_skill_home_targets "$codex_skills_home"
  fi
  if [ "$install_claude_skills" -eq 1 ]; then
    verify_skill_home_targets "$claude_skills_home"
  fi
  if [ "$install_pi_skills" -eq 1 ]; then
    verify_skill_home_targets "$pi_skills_home"
  fi
  if [ "$install_opencode_skills" -eq 1 ]; then
    verify_skill_home_targets "$opencode_skills_home"
  fi
  if [ "$install_vibe_skills" -eq 1 ]; then
    verify_skill_home_targets "$vibe_skills_home"
  fi
  if [ "$install_agy_skills" -eq 1 ]; then
    verify_skill_home_targets "$agy_skills_home"
  fi
}

prepare_install_environment() {
  require_elan
  prepared_repo_toolchain="$(awk 'NR==1 {print $1}' "$repo_root/lean-toolchain")"
  require_repo_toolchain "$prepared_repo_toolchain"
  validate_toolchain_flags
  prepare_local_toolchains
  if ! array_contains "$prepared_repo_toolchain" ${validated_toolchains[@]+"${validated_toolchains[@]}"}; then
    die "pinned Lean toolchain is not in validated-lean-toolchains: $prepared_repo_toolchain"
  fi
  prepare_active_installation
  maybe_prompt_interactive_choices
  show_toolchain_plan
  approve_requested_writes
  ensure_install_root_ready
  acquire_install_lock
  verify_active_installation
  ensure_runtime_artifacts
  plan_agy_mcp_registration
  ensure_dir_for_install "$bin_home" "bin home"
  ensure_dir_for_install "$versions_root" "versions root"
}

show_toolchain_plan() {
  resolve_prepared_toolchain_selection
  prepare_frontend_toolchain
  print_install_plan
}

prepare_install_version() {
  local staging_root="$1"
  local source_commit_arg="-" retained_generation=""
  retained_generation="$(retained_generation_directory)"
  stage_runtime_tree "$staging_root"
  prepared_source_commit="$(repo_source_commit)"
  if [ -n "$prepared_source_commit" ]; then
    source_commit_arg="$prepared_source_commit"
  fi
  confirm_path_edit "construct complete target runtimes in staging" "$staging_root"
  prepared_payload_id="$(BEAM_INSTALL_DOWNLOAD_TOOLCHAINS="$(printf '%s\n' ${prepared_download_toolchains[@]+"${prepared_download_toolchains[@]}"})" \
    BEAM_INSTALL_RETAINED_GENERATION="$retained_generation" \
    "$construction_tool" construct "$repo_root" "$prepared_frontend_prefix" "$staging_root" \
    "$source_commit_arg" ${prepared_selected_toolchains[@]+"${prepared_selected_toolchains[@]}"})"
  if [[ ! "$prepared_payload_id" =~ ^[0-9a-f]{64}$ ]]; then
    die "construction tool did not return an installation generation"
  fi
  prepared_version_root="$versions_root/$prepared_payload_id"
  if [ -d "$prepared_version_root" ]; then
    validate_runtime_version_for_reuse "$prepared_version_root" "$prepared_payload_id"
    if ! cmp -s "$staging_root/manifest.json" "$prepared_version_root/manifest.json"; then
      die "existing installation generation has a different manifest"
    fi
    remove_owned_staging_dir "$staging_root"
    return 0
  fi
  move_staging_dir_into_versions "$staging_root" "$prepared_version_root"
  validate_runtime_version_for_reuse "$prepared_version_root" "$prepared_payload_id"
}

publish_runtime() {
  local version_root="$1"
  replace_symlink_atomically "$version_root" "$current_root" "$install_root" "current link"
  replace_symlink_atomically "$current_root/bin/lean-beam" "$bin_home/lean-beam" "$bin_home" "lean-beam wrapper link"
  replace_symlink_atomically "$current_root/bin/lean-beam-search" "$bin_home/lean-beam-search" "$bin_home" "lean-beam-search link"
  replace_symlink_atomically "$current_root/bin/lean-beam-mcp" "$bin_home/lean-beam-mcp" "$bin_home" "lean-beam-mcp link"
}

install_requested_skills() {
  if [ "$install_codex_skills" -eq 1 ]; then
    install_skill_target "Codex" "$codex_skills_home" || return
  fi
  if [ "$install_claude_skills" -eq 1 ]; then
    install_skill_target "Claude Code" "$claude_skills_home" || return
  fi
  if [ "$install_pi_skills" -eq 1 ]; then
    install_skill_target "Pi Agent" "$pi_skills_home" || return
  fi
  if [ "$install_opencode_skills" -eq 1 ]; then
    install_skill_target "OpenCode" "$opencode_skills_home" || return
  fi
  if [ "$install_vibe_skills" -eq 1 ]; then
    install_skill_target "Mistral Vibe" "$vibe_skills_home" || return
  fi
  if [ "$install_agy_skills" -eq 1 ]; then
    install_skill_target "Antigravity" "$agy_skills_home" || return
  fi
}

target_list_contains_prefix() {
  local prefix="$1"
  shift
  local target=""
  for target in "$@"; do
    case "$target" in
      "$prefix":*)
        return 0
        ;;
    esac
  done
  return 1
}

install_path_status() {
  if path_contains_dir "$bin_home"; then
    printf 'ready for direct lean-beam and lean-beam-mcp use in this shell\n'
  else
    printf '%s is not on PATH yet\n' "$bin_home"
  fi
}

display_prepared_toolchain() {
  local toolchain="$1"
  if array_contains "$toolchain" ${prepared_custom_toolchains[@]+"${prepared_custom_toolchains[@]}"}; then
    printf '%s (custom)\n' "$toolchain"
  else
    printf '%s\n' "$toolchain"
  fi
}

print_toolchain_list() {
  local label="$1"
  shift
  local toolchain=""
  if [ "$#" -eq 0 ]; then
    print_field "$label" "none"
    return 0
  fi
  print_field "$label" "$(display_prepared_toolchain "$1")"
  shift
  for toolchain in "$@"; do
    print_field "" "$(display_prepared_toolchain "$toolchain")"
  done
}

skill_state_for_summary() {
  if [ "$1" -eq 1 ]; then
    printf 'lean-beam installed this run\n'
  else
    printf 'not installed this run\n'
  fi
}

mcp_state_for_summary() {
  case "$1" in
    1) printf 'registered this run\n' ;;
    2) printf 'already registered\n' ;;
    *) printf 'not registered this run\n' ;;
  esac
}

print_codex_followup_hint() {
  local skill_installed="$1"
  local mcp_registered="$2"
  if [ "$skill_installed" -eq 0 ] && [ "$mcp_registered" -eq 0 ]; then
    print_field "Codex setup" "$installer_cmd --codex --codex-mcp"
  elif [ "$skill_installed" -eq 0 ]; then
    print_field "Codex Lean skill" "$installer_cmd --codex"
  elif [ "$mcp_registered" -eq 0 ]; then
    print_field "Codex MCP" "$installer_cmd --codex-mcp"
  fi
}

print_claude_followup_hint() {
  local skill_installed="$1"
  local mcp_registered="$2"
  if [ "$skill_installed" -eq 0 ] && [ "$mcp_registered" -eq 0 ]; then
    print_field "Claude Code setup" "$installer_cmd --claude --claude-mcp"
  elif [ "$skill_installed" -eq 0 ]; then
    print_field "Claude Lean skill" "$installer_cmd --claude"
  elif [ "$mcp_registered" -eq 0 ]; then
    print_field "Claude Code MCP" "$installer_cmd --claude-mcp"
  fi
}

print_pi_followup_hint() {
  local skill_installed="$1"
  if [ "$skill_installed" -eq 0 ]; then
    print_field "Pi Agent Lean skill" "$installer_cmd --pi"
  fi
}

print_vibe_followup_hint() {
  local skill_installed="$1"
  local mcp_registered="$2"
  if [ "$skill_installed" -eq 0 ] && [ "$mcp_registered" -eq 0 ]; then
    print_field "Mistral Vibe setup" "$installer_cmd --vibe --vibe-mcp"
  elif [ "$skill_installed" -eq 0 ]; then
    print_field "Mistral Vibe Lean skill" "$installer_cmd --vibe"
  elif [ "$mcp_registered" -eq 0 ]; then
    print_field "Mistral Vibe MCP" "$installer_cmd --vibe-mcp"
  fi
}

print_agy_followup_hint() {
  local skill_installed="$1"
  local mcp_registered="$2"
  if [ "$skill_installed" -eq 0 ] && [ "$mcp_registered" -eq 0 ]; then
    print_field "Antigravity setup" "$installer_cmd --agy --agy-mcp"
  elif [ "$skill_installed" -eq 0 ]; then
    print_field "Antigravity Lean skill" "$installer_cmd --agy"
  elif [ "$mcp_registered" -eq 0 ]; then
    print_field "Antigravity MCP" "$installer_cmd --agy-mcp"
  fi
}

print_opencode_followup_hint() {
  local skill_installed="$1"
  local mcp_ready="$2"
  if [ "$skill_installed" -eq 0 ] && [ "$mcp_ready" -eq 0 ]; then
    print_field "OpenCode setup" "$installer_cmd --opencode --opencode-mcp"
  elif [ "$skill_installed" -eq 0 ]; then
    print_field "OpenCode Lean skill" "$installer_cmd --opencode"
  elif [ "$mcp_ready" -eq 0 ]; then
    print_field "OpenCode MCP" "$installer_cmd --opencode-mcp"
  fi
}

print_install_references() {
  print_field "Lean Beam help" "$bin_home/lean-beam help"
  print_field "MCP help" "$bin_home/lean-beam-mcp --help"
  print_field "setup guide" "$repo_root/docs/SETUP.md"
  print_field "workflow guide" "$repo_root/skills/lean-beam/SKILL.md"
}

print_agent_setup_summary() {
  local codex_skill_installed=0
  local claude_skill_installed=0
  local pi_skill_installed=0
  local opencode_skill_installed=0
  local vibe_skill_installed=0
  local agy_skill_installed=0
  local codex_mcp_registered=0
  local claude_mcp_registered=0
  local opencode_mcp_manual=0
  local vibe_mcp_manual=0
  local agy_mcp_registered=0

  if target_list_contains_prefix "Codex" ${installed_skill_targets[@]+"${installed_skill_targets[@]}"}; then
    codex_skill_installed=1
  fi
  if target_list_contains_prefix "Claude Code" ${installed_skill_targets[@]+"${installed_skill_targets[@]}"}; then
    claude_skill_installed=1
  fi
  if target_list_contains_prefix "Pi Agent" ${installed_skill_targets[@]+"${installed_skill_targets[@]}"}; then
    pi_skill_installed=1
  fi
  if target_list_contains_prefix "OpenCode" ${installed_skill_targets[@]+"${installed_skill_targets[@]}"}; then
    opencode_skill_installed=1
  fi
  if target_list_contains_prefix "Mistral Vibe" ${installed_skill_targets[@]+"${installed_skill_targets[@]}"}; then
    vibe_skill_installed=1
  fi
  if target_list_contains_prefix "Antigravity" ${installed_skill_targets[@]+"${installed_skill_targets[@]}"}; then
    agy_skill_installed=1
  fi
  if target_list_contains_prefix "Codex" ${registered_mcp_targets[@]+"${registered_mcp_targets[@]}"}; then
    codex_mcp_registered=1
  fi
  if target_list_contains_prefix "Claude Code" ${registered_mcp_targets[@]+"${registered_mcp_targets[@]}"}; then
    claude_mcp_registered=1
  fi
  if target_list_contains_prefix "OpenCode" ${manual_mcp_targets[@]+"${manual_mcp_targets[@]}"}; then
    opencode_mcp_manual=1
  fi
  if target_list_contains_prefix "Mistral Vibe" ${manual_mcp_targets[@]+"${manual_mcp_targets[@]}"}; then
    vibe_mcp_manual=1
  fi
  if [ "$agy_plan_token" = noop ]; then
    agy_mcp_registered=2
  elif target_list_contains_prefix "Antigravity" ${registered_mcp_targets[@]+"${registered_mcp_targets[@]}"}; then
    agy_mcp_registered=1
  fi

  print_section "$style_green" "Agent Setup This Run"
  print_field "scope" "changes and registration checks performed this run"
  print_field "Codex" "skills: $(skill_state_for_summary "$codex_skill_installed"); MCP: $(mcp_state_for_summary "$codex_mcp_registered")"
  print_field "Claude Code" "skills: $(skill_state_for_summary "$claude_skill_installed"); MCP: $(mcp_state_for_summary "$claude_mcp_registered")"
  print_field "Pi Agent" "skills: $(skill_state_for_summary "$pi_skill_installed"); MCP: unsupported"
  if [ "$opencode_mcp_manual" -eq 1 ]; then
    print_field "OpenCode" "skills: $(skill_state_for_summary "$opencode_skill_installed"); MCP: opencode mcp add shown this run"
  else
    print_field "OpenCode" "skills: $(skill_state_for_summary "$opencode_skill_installed"); MCP: not registered this run"
  fi
  if [ "$vibe_mcp_manual" -eq 1 ]; then
    print_field "Mistral Vibe" "skills: $(skill_state_for_summary "$vibe_skill_installed"); MCP: manual config snippet shown this run"
  else
    print_field "Mistral Vibe" "skills: $(skill_state_for_summary "$vibe_skill_installed"); MCP: not registered this run"
  fi
  print_field "Antigravity" "skills: $(skill_state_for_summary "$agy_skill_installed"); MCP: $(mcp_state_for_summary "$agy_mcp_registered")"
  print_field "MCP restart" "restart active MCP client sessions to use this runtime"
  print_field "setup hints" "optional; existing client setup may already be complete"
  print_field "setup locations" "retain any client-home overrides when rerunning a hint"
  print_codex_followup_hint "$codex_skill_installed" "$codex_mcp_registered"
  print_claude_followup_hint "$claude_skill_installed" "$claude_mcp_registered"
  print_pi_followup_hint "$pi_skill_installed"
  print_opencode_followup_hint "$opencode_skill_installed" "$opencode_mcp_manual"
  print_vibe_followup_hint "$vibe_skill_installed" "$vibe_mcp_manual"
  print_agy_followup_hint "$agy_skill_installed" "$agy_mcp_registered"
  if [ "$codex_skill_installed" -eq 0 ] && [ "$codex_mcp_registered" -eq 0 ] \
    && [ "$claude_skill_installed" -eq 0 ] && [ "$claude_mcp_registered" -eq 0 ] \
    && [ "$pi_skill_installed" -eq 0 ] \
    && [ "$opencode_skill_installed" -eq 0 ] && [ "$opencode_mcp_manual" -eq 0 ] \
    && [ "$vibe_skill_installed" -eq 0 ] && [ "$vibe_mcp_manual" -eq 0 ] \
    && [ "$agy_skill_installed" -eq 0 ] && [ "$agy_mcp_registered" -eq 0 ]; then
    print_field "all agents" "$installer_cmd --all-skills --all-mcp"
  fi
  print_install_references
}

toml_basic_string_escape() {
  printf '%s\n' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

print_manual_mcp_steps() {
  local escaped_vibe_cmd=""
  if target_list_contains_prefix "OpenCode" ${manual_mcp_targets[@]+"${manual_mcp_targets[@]}"}; then
    print_section "$style_yellow" "Manual Step Required: OpenCode MCP"
    print_field "run" "opencode mcp add"
    print_field "name" "lean-beam"
    print_field "type" "local"
    if [ "$mcp_toolset" = "core" ]; then
      print_field "command" "$bin_home/lean-beam-mcp --toolset core"
    else
      print_field "command" "$bin_home/lean-beam-mcp"
    fi
  fi
  if target_list_contains_prefix "Mistral Vibe" ${manual_mcp_targets[@]+"${manual_mcp_targets[@]}"}; then
    escaped_vibe_cmd="$(toml_basic_string_escape "$bin_home/lean-beam-mcp")"
    print_section "$style_yellow" "Manual Step Required: Mistral Vibe MCP"
    print_field "config" "$vibe_mcp_config"
    print_field "note" "remove any empty mcp_servers = [] line before appending this table"
    printf '\n  [[mcp_servers]]\n' >&2
    printf '  name = "lean-beam"\n' >&2
    printf '  transport = "stdio"\n' >&2
    printf '  command = ["%s"]\n' "$escaped_vibe_cmd" >&2
    if [ "$mcp_toolset" = "core" ]; then
      printf '  args = ["--toolset", "core"]\n' >&2
    else
      printf '  args = []\n' >&2
    fi
    printf '  tool_timeout_sec = 600\n' >&2
  fi
}

print_install_summary() {
  print_section "$style_green" "Install Complete"
  print_field "commands" "$bin_home/{lean-beam,lean-beam-search,lean-beam-mcp}"
  print_field "runtime" "$current_root"
  print_toolchain_list "Beam installed for" "$@"
  print_field "shell PATH" "$(install_path_status)"
  print_agent_setup_summary
  print_manual_mcp_steps
}

main() {
  setup_styles
  parse_args "$@"
  validate_install_config
  prepare_install_environment

  confirm_path_edit "create Beam staging directory" "$install_root/.staging-XXXXXX"
  active_staging_root="$(mktemp -d "$install_root/.staging-XXXXXX")"
  prepare_install_version "$active_staging_root"
  active_staging_root=""

  verify_active_installation
  publish_runtime "$prepared_version_root"
  register_requested_mcp_servers
  install_requested_skills
  cleanup_install 0
  print_install_summary ${prepared_selected_toolchains[@]+"${prepared_selected_toolchains[@]}"}
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
