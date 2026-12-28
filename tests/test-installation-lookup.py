#!/usr/bin/env python3
# Copyright (c) 2026 Lean FRO LLC. All rights reserved.
# Released under Apache 2.0 license as described in the file LICENSE.
"""Local target lookup never executes candidate compilers, providers, or construction tools."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
suffix = ".exe" if os.name == "nt" else ""
with tempfile.TemporaryDirectory(prefix="beam installation lookup-") as temporary:
    directory = Path(temporary).resolve()
    tools = directory / "elan/toolchains"
    tools.mkdir(parents=True)
    calls = directory / "foreign-invocations"
    for name in ["sdk-0", "sdk-1", "foreign"]:
        command = directory / name / "bin" / ("lean" + suffix)
        command.parent.mkdir(parents=True)
        command.write_text(f'#!/bin/sh\nprintf invoked >> "{calls}"\nexit 99\n')
        command.chmod(0o755)
    environment = dict(os.environ, ELAN_HOME=str(directory / "elan"),
                       BEAM_HOME=str(directory / "foreign"), BEAM_TEST_PYTHON=sys.executable)
    elan = shutil.which("elan")
    assert elan, "local link fixtures require elan"

    def link(alias, target):
        # Elan uses directory junctions on Windows; no developer-mode symlink privilege.
        subprocess.run([elan, "toolchain", "link", alias, directory / target],
                       env=environment, check=True, capture_output=True, timeout=15)

    def run_lookup(*arguments):
        subprocess.run([ROOT / ".lake/build/bin" / ("beam-installation-lookup-test" + suffix),
                        directory, *arguments], env=environment, check=True, timeout=90)

    for alias, target in [("fixture-alias", "sdk-0"), ("fixture-second", "sdk-1"),
                          ("foreign-alias", "foreign"),
                          ("leanprover--lean4---v4.36.0", "sdk-0")]:
        link(alias, target)
    for name in ["ordinary-local", "stable", "beta", "nightly", "lean-toolchain"]:
        ordinary = tools / name
        ordinary.mkdir()
        # A matching compiler behind an inner link must not turn this ordinary leaf into
        # a custom Elan link or admit a floating selector.
        if os.name == "nt":
            subprocess.run(["cmd", "/d", "/c", "mklink", "/J", ordinary / "bin",
                            directory / "sdk-0/bin"], check=True, capture_output=True, timeout=15)
        else:
            (ordinary / "bin").symlink_to(directory / "sdk-0/bin", target_is_directory=True)
    (directory / "project").mkdir()
    selectors = directory / "selectors"
    for name in ["absent", "valid-link", "dangling-link", "unreadable"]:
        (selectors / name).mkdir(parents=True)
    selector_target = selectors / "selector-content"
    selector_target.write_text("fixture-alias\n", encoding="utf-8")
    (selectors / "valid-link/lean-toolchain").symlink_to(selector_target)
    (selectors / "dangling-link/lean-toolchain").symlink_to(selectors / "missing-content")
    if os.name != "nt":
        (selectors / "fifo").mkdir()
        (selectors / "fifo-link").mkdir()
        os.mkfifo(selectors / "fifo/lean-toolchain", 0o600)
        (selectors / "fifo-link/lean-toolchain").symlink_to(selectors / "fifo/lean-toolchain")
    unreadable = selectors / "unreadable/lean-toolchain"
    unreadable.write_text("fixture-alias\n", encoding="utf-8")
    locked_handle = None
    if os.name == "nt":
        import ctypes
        from ctypes import wintypes
        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD,
                                      wintypes.LPVOID, wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
        kernel.CreateFileW.restype = wintypes.HANDLE
        kernel.CloseHandle.argtypes = [wintypes.HANDLE]
        locked_handle = kernel.CreateFileW(str(unreadable), 0x80000000, 0, None, 3, 0x80, None)
        assert locked_handle != wintypes.HANDLE(-1).value, ctypes.get_last_error()
    else:
        assert os.geteuid() != 0, "selector permission regression must run without root privileges"
        unreadable.parent.chmod(0)
    try:
        run_lookup()
        run_lookup("external-availability", "stage")
        second = directory / "sdk-1/bin" / ("lean" + suffix)
        second_bytes = second.read_bytes()
        second.unlink()
        try:
            run_lookup("external-availability", "missing")
        finally:
            second.write_bytes(second_bytes)
            second.chmod(0o755)
        second_sdk = directory / "sdk-1"
        parked_sdk = directory / "sdk-1-parked"
        second_sdk.rename(parked_sdk)
        try:
            run_lookup("external-availability", "dangling")
            if os.name == "nt":
                subprocess.run(["cmd", "/d", "/c", "mklink", "/J", second_sdk,
                                directory / "foreign"], check=True, capture_output=True, timeout=15)
            else:
                second_sdk.symlink_to(directory / "foreign", target_is_directory=True)
            try:
                run_lookup("external-availability", "substituted")
            finally:
                if os.name == "nt":
                    second_sdk.rmdir()
                else:
                    second_sdk.unlink()
        finally:
            parked_sdk.rename(second_sdk)
        run_lookup("external-availability", "restored")
        # The exact installed release remains present throughout every alias transition.
        run_lookup("shadowed-alias", "absent")
        link("v4.36.0", "foreign")
        run_lookup("shadowed-alias", "healthy")
        compiler = directory / "foreign/bin" / ("lean" + suffix)
        contents = compiler.read_bytes()
        compiler.unlink()
        run_lookup("shadowed-alias", "missing-compiler")
        compiler.mkdir()
        run_lookup("shadowed-alias", "nonfile-compiler")
        compiler.rmdir()
        compiler.parent.rmdir()
        compiler.parent.write_text("compiler parent must be a directory\n")
        try:
            run_lookup("shadowed-alias", "observation-error")
        finally:
            compiler.parent.unlink()
            compiler.parent.mkdir()
            compiler.write_bytes(contents)
            compiler.chmod(0o755)
        (directory / "foreign").rename(directory / "foreign-moved")
        run_lookup("shadowed-alias", "dangling")
        alias = tools / "v4.36.0"
        if os.name == "nt":
            alias.rmdir()
        else:
            alias.unlink()
        run_lookup("shadowed-alias", "removed")
    finally:
        if os.name == "nt":
            kernel.CloseHandle(locked_handle)
        else:
            unreadable.parent.chmod(0o700)
    assert not calls.exists(), "lookup invoked a candidate compiler before rejecting it"

    # Execute only a fake source installer: verify quoting and addition of exactly one target.
    recipe = subprocess.run(
        [ROOT / ".lake/build/bin" / ("beam-installation-lookup-test" + suffix), directory, "remedy"],
        env=environment, check=True, capture_output=True, text=True, timeout=30)
    remedy = json.loads(recipe.stdout)
    checkout = directory / "Beam checkout's"
    (checkout / "scripts").mkdir(parents=True)
    installer = checkout / "scripts/install-beam.sh"
    # Explicit LF is required for a POSIX shebang on native Windows Python. Record shell
    # values directly, avoiding another interpreter or MSYS argument conversion boundary.
    installer.write_text('#!/bin/sh\nprintf \'%s\\0\' "$BEAM_INSTALL_ROOT" "$@" > remedy-arguments\n',
                         encoding="utf-8", newline="\n")
    installer.chmod(0o755)
    bash = shutil.which("bash")
    if os.name == "nt":
        # Windows' ambient bash.exe can be the WSL launcher. Use the POSIX shell
        # belonging to the Git/MSYS installation already required by native qualification.
        git = shutil.which("git")
        assert git, "remedy qualification requires Git and its POSIX Bash"
        bash = next((parent / "bin/bash.exe" for parent in Path(git).resolve().parents
                     if (parent / "bin/bash.exe").is_file()), None)
    assert bash, "remedy qualification requires POSIX Bash"
    for kind, flag, name in [
        ("custom", "--add-custom-toolchain", "requested'alias"),
        ("official", "--add-toolchain", "leanprover/lean4:v4.37.1"),
    ]:
        executed = subprocess.run([bash, "-c", remedy[kind]], cwd=checkout,
                                  env=environment, capture_output=True, text=True, timeout=15)
        assert executed.returncode == 0, (executed.args, executed.stdout, executed.stderr)
        arguments = (checkout / "remedy-arguments").read_bytes().split(b"\0")
        assert arguments.pop() == b"", arguments
        assert [argument.decode("utf-8") for argument in arguments] == [remedy["installRoot"], flag, name]
    assert not calls.exists(), "rendering a remedy invoked a candidate compiler"
