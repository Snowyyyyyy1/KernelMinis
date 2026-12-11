#!/usr/bin/env python3
"""Privatize the cgo ABI symbols of a Go c-archive (.a).

A process cannot safely host two Go runtimes built with -buildmode=c-archive:
both archives define the same small set of GLOBAL cgo-ABI symbols
(_crosscall2, __cgo_topofstack, __cgo_panic, _xx_cgo_panicmem, the _x_cgo_*
family, ...).  The static linker keeps a single copy, so cgo callbacks from
one runtime enter the other's goroutine/m structures and corrupt the heap
(observed as `fatal error: bad sweepgen in refill` -> SIGABRT on iOS).

Go's own runtime symbols are local to go.o, so only this fixed ABI surface
collides.  Every reference to these symbols lives inside the same archive,
so renaming them consistently across all members makes the archive fully
self-contained.  New names keep the same length as the old ones and are
patched in place inside each object's string table (LC_SYMTAB), which avoids
any Mach-O structural rewrite.

Usage: privatize_go_carchive.py <archive.a> [more.a ...]
"""

import struct
import subprocess
import sys
import tempfile
from pathlib import Path

MH_MAGIC_64 = 0xFEEDFACF
LC_SYMTAB = 0x2

# The complete set of global symbols the Go toolchain emits for the cgo ABI.
# Derived from the intersection of defined globals between librclone.a and
# SwiptermKit's LibSwipterm (gomobile bind) archives; kept explicit so the
# mapping is auditable.  Replacements are the same length and cannot collide
# with either runtime's names.
RENAMES = {
    "__cgo_get_context_function": "__rcg_get_context_function",
    "__cgo_get_symbolizer_function": "__rcg_get_symbolizer_function",
    "__cgo_get_traceback_function": "__rcg_get_traceback_function",
    "__cgo_panic": "__rcg_panic",
    "__cgo_release_context": "__rcg_release_context",
    "__cgo_set_stacklo": "__rcg_set_stacklo",
    "__cgo_sys_thread_start": "__rcg_sys_thread_start",
    "__cgo_topofstack": "__rcg_topofstack",
    "__cgo_try_pthread_create": "__rcg_try_pthread_create",
    "__cgo_wait_runtime_init_done": "__rcg_wait_runtime_init_done",
    "__cgo_yield": "__rcg_yield",
    "_crosscall1": "_crosscallA",
    "_crosscall2": "_crosscallB",
    "_darwin_arm_init_mach_exception_handler": "_rarwin_arm_init_mach_exception_handler",
    "_darwin_arm_init_thread_exception_port": "_rarwin_arm_init_thread_exception_port",
    "_x_cgo_bindm": "_x_rcg_bindm",
    "_x_cgo_call_symbolizer_function": "_x_rcg_call_symbolizer_function",
    "_x_cgo_call_traceback_function": "_x_rcg_call_traceback_function",
    "_x_cgo_callers": "_x_rcg_callers",
    "_x_cgo_getstackbound": "_x_rcg_getstackbound",
    "_x_cgo_init": "_x_rcg_init",
    "_x_cgo_notify_runtime_init_done": "_x_rcg_notify_runtime_init_done",
    "_x_cgo_pthread_key_created": "_x_rcg_pthread_key_created",
    "_x_cgo_set_traceback_functions": "_x_rcg_set_traceback_functions",
    "_x_cgo_setenv": "_x_rcg_setenv",
    "_x_cgo_sys_thread_create": "_x_rcg_sys_thread_create",
    "_x_cgo_thread_start": "_x_rcg_thread_start",
    "_x_cgo_unsetenv": "_x_rcg_unsetenv",
    "_x_crosscall2_ptr": "_x_crosscallB_ptr",
    "_xx_cgo_panicmem": "_xx_rcg_panicmem",
}

for old, new in RENAMES.items():
    if len(new) > len(old):
        sys.exit(f"replacement for {old} is longer than the original")


def patch_macho(data: bytes) -> bytes:
    """Rename RENAMES keys inside one Mach-O object's string table."""
    if len(data) < 32:
        return data
    magic = struct.unpack_from("<I", data, 0)[0]
    if magic != MH_MAGIC_64:
        return data  # not a Mach-O arm64 object; leave untouched
    ncmds = struct.unpack_from("<I", data, 16)[0]
    off = 32
    strtab = None
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmd == LC_SYMTAB:
            _symoff, _nsyms, stroff, strsize = struct.unpack_from("<IIII", data, off + 8)
            strtab = (stroff, strsize)
            break
        off += cmdsize
    if strtab is None:
        return data
    stroff, strsize = strtab
    table = data[stroff : stroff + strsize]

    patched = False
    for old, new in RENAMES.items():
        needle = b"\x00" + old.encode() + b"\x00"
        replacement = b"\x00" + new.encode() + b"\x00"
        replacement += b"\x00" * (len(old) - len(new))
        if table.count(needle) == 0:
            continue
        patched = True
        table = table.replace(needle, replacement)

    if not patched:
        return data
    return data[:stroff] + table + data[stroff + strsize :]


def process_archive(archive: Path) -> None:
    listing = subprocess.run(
        ["ar", "t", str(archive)], capture_output=True, text=True, check=True
    )
    members = [m for m in listing.stdout.splitlines() if m and not m.startswith("__")]
    if not members:
        sys.exit(f"{archive}: no members found")

    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        for m in members:
            with open(tmp / m, "wb") as f:
                subprocess.run(["ar", "p", str(archive), m], stdout=f, check=True)

        changed = 0
        for m in members:
            p = tmp / m
            original = p.read_bytes()
            patched = patch_macho(original)
            if patched != original:
                p.write_bytes(patched)
                changed += 1

        # Rebuild the archive in the original member order so the symbol
        # index (__.SYMDEF) is regenerated against the renamed symbols.
        out = tmp / "out.a"
        subprocess.run(
            ["libtool", "-static", "-o", str(out)] + [str(tmp / m) for m in members],
            check=True,
        )
        out.replace(archive)

    # Post-check: none of the old ABI names may remain defined in the archive.
    subprocess.run(["ranlib", str(archive)], check=True)
    nm = subprocess.run(["nm", "-gU", str(archive)], capture_output=True, text=True, check=True)
    all_defs = set()
    for line in nm.stdout.splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[-2] in ("T", "t", "D", "d", "S", "s", "B", "b"):
            all_defs.add(parts[-1])
    for old in RENAMES:
        if old in all_defs:
            sys.exit(f"{archive}: {old} still defined after privatization")
    print(f"{archive}: patched {changed}/{len(members)} members")


def main() -> None:
    for arg in sys.argv[1:]:
        process_archive(Path(arg))


if __name__ == "__main__":
    main()
