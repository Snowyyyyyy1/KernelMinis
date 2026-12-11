#!/usr/bin/env python3
import struct
import sys

PT_DYNAMIC = 2
PT_INTERP = 3
DT_NEEDED = 1
EM_AARCH64 = 183
ET_EXEC = 2
ET_DYN = 3


def fail(message):
    print(f"inspect_elf: {message}", file=sys.stderr)
    sys.exit(1)


def main():
    if len(sys.argv) != 2:
        fail("usage: inspect_elf.py <elf-file>")
    path = sys.argv[1]
    with open(path, "rb") as f:
        data = f.read()

    if len(data) < 64 or data[:4] != b"\x7fELF":
        fail("not an ELF file")
    if data[4] != 2:
        fail("not a 64-bit ELF file")
    if data[5] != 1:
        fail("not a little-endian ELF file")

    e_type, e_machine = struct.unpack_from("<HH", data, 16)
    e_phoff = struct.unpack_from("<Q", data, 32)[0]
    e_phentsize, e_phnum = struct.unpack_from("<HH", data, 54)
    if e_machine != EM_AARCH64:
        fail(f"unexpected machine {e_machine}, want EM_AARCH64 (183)")
    if e_type not in (ET_EXEC, ET_DYN):
        fail(f"unexpected ELF type {e_type}")

    has_interp = False
    dynamic = None
    for index in range(e_phnum):
        offset = e_phoff + index * e_phentsize
        if offset + e_phentsize > len(data):
            fail("program header extends past end of file")
        p_type = struct.unpack_from("<I", data, offset)[0]
        if p_type == PT_INTERP:
            has_interp = True
        elif p_type == PT_DYNAMIC:
            p_offset = struct.unpack_from("<Q", data, offset + 8)[0]
            p_filesz = struct.unpack_from("<Q", data, offset + 32)[0]
            dynamic = (p_offset, p_filesz)

    needed_count = 0
    if dynamic is not None:
        p_offset, p_filesz = dynamic
        if p_offset + p_filesz > len(data):
            fail("dynamic segment extends past end of file")
        for offset in range(p_offset, p_offset + p_filesz, 16):
            if offset + 16 > len(data):
                fail("truncated dynamic entry")
            d_tag, _ = struct.unpack_from("<qQ", data, offset)
            if d_tag == 0:
                break
            if d_tag == DT_NEEDED:
                needed_count += 1

    type_name = {ET_EXEC: "EXEC", ET_DYN: "DYN"}[e_type]
    print(f"ELF: 64-bit little-endian aarch64, type={type_name}")
    print(f"PT_INTERP: {'present' if has_interp else 'absent'}")
    print(f"PT_DYNAMIC: {'present' if dynamic is not None else 'absent'}")
    print(f"DT_NEEDED entries: {needed_count}")

    if has_interp or needed_count != 0:
        print("static: no")
        sys.exit(1)
    print("static: yes")


if __name__ == "__main__":
    main()
