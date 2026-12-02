#!/usr/bin/env python3
"""
Normalizes Mach-O __LINKEDIT layouts inside an iOS .app bundle so AltStore /
SideStore's `ldid` (`ldid.cpp(1461): _assert(): end >= size - 0x10`) can cleanly
parse and re-sign every executable and embedded framework.

Root cause in AltStore's ldid.cpp:
  size = signature ? signature->dataoff : file_size;
  end  = symtab->stroff + symtab->strsize;
  _assert(end <= size);
  _assert(end >= size - 0x10);

Both Dart's `gen_snapshot` (App.framework) and Xcode 15/16's `ld_prime` linker
can leave >16 bytes of page-alignment padding after `strtab` or place linkedit
blobs (`LC_FUNCTION_STARTS`, `LC_DYLD_EXPORTS_TRIE`, etc.) after `strtab`,
tripping `end >= size - 0x10`.
"""

import os
import shutil
import struct
import subprocess
import sys

MH_MAGIC_64 = 0xFEEDFACF
FAT_MAGIC = 0xCAFEBABE
FAT_CIGAM = 0xBEBAFECA

LC_SYMTAB = 0x02
LC_DYSYMTAB = 0x0B
LC_SEGMENT_64 = 0x19
LC_CODE_SIGNATURE = 0x1D
LC_SEGMENT_SPLIT_INFO = 0x1E
LC_DYLD_INFO = 0x22
LC_DYLD_INFO_ONLY = 0x80000022
LC_FUNCTION_STARTS = 0x26
LC_DATA_IN_CODE = 0x29
LC_DRLIB_CODE_SIGN_DRS = 0x2B
LC_LINKER_OPTIMIZATION_HINT = 0x2E
LC_DYLD_EXPORTS_TRIE = 0x80000033
LC_DYLD_CHAINED_FIXUPS = 0x80000034

LINKEDIT_DATA_CMDS = {
    LC_SEGMENT_SPLIT_INFO,
    LC_FUNCTION_STARTS,
    LC_DATA_IN_CODE,
    LC_DRLIB_CODE_SIGN_DRS,
    LC_LINKER_OPTIMIZATION_HINT,
    LC_DYLD_EXPORTS_TRIE,
    LC_DYLD_CHAINED_FIXUPS,
}


def align_up(val: int, alignment: int) -> int:
    return (val + alignment - 1) & ~(alignment - 1)


def is_macho_file(path: str) -> bool:
    if os.path.islink(path) or not os.path.isfile(path):
        return False
    try:
        with open(path, "rb") as f:
            head = f.read(4)
        if len(head) < 4:
            return False
        magic = struct.unpack("<I", head)[0]
        return magic in (MH_MAGIC_64, FAT_MAGIC, FAT_CIGAM)
    except OSError:
        return False


def ensure_thin_arm64(path: str) -> None:
    with open(path, "rb") as f:
        magic = struct.unpack("<I", f.read(4))[0]
    if magic not in (FAT_MAGIC, FAT_CIGAM):
        return
    archs_out = subprocess.check_output(["xcrun", "lipo", "-archs", path], text=True).strip().split()
    if "arm64" in archs_out:
        print(f"  [lipo] Thinning universal binary {path} ({archs_out}) -> arm64")
        tmp = path + ".arm64"
        subprocess.check_call(["xcrun", "lipo", path, "-thin", "arm64", "-output", tmp])
        os.replace(tmp, path)


def _scan_macho_layout(data: bytearray):
    magic, _cputype, _cpusubtype, _filetype, ncmds, _sizeofcmds, _flags, _res = struct.unpack_from(
        "<IIIIIIII", data, 0
    )
    if magic != MH_MAGIC_64:
        return None

    linkedit_cmd_off = None
    linkedit_fileoff = 0
    symtab_cmd_off = None
    symoff = nsyms = stroff = strsize = 0
    max_other_end = 0

    pos = 32
    for _ in range(ncmds):
        if pos + 8 > len(data):
            break
        cmd, cmdsize = struct.unpack_from("<II", data, pos)
        if cmdsize < 8 or pos + cmdsize > len(data):
            break

        if cmd == LC_SEGMENT_64 and cmdsize >= 72:
            segname = bytes(data[pos + 8 : pos + 24]).split(b"\x00", 1)[0]
            if segname == b"__LINKEDIT":
                linkedit_cmd_off = pos
                _vmaddr, _vmsize, linkedit_fileoff, _filesize = struct.unpack_from(
                    "<QQQQ", data, pos + 24
                )
        elif cmd == LC_SYMTAB and cmdsize >= 24:
            symtab_cmd_off = pos
            symoff, nsyms, stroff, strsize = struct.unpack_from("<IIII", data, pos + 8)
            if nsyms > 0 and symoff > 0:
                max_other_end = max(max_other_end, symoff + nsyms * 16)
        elif cmd == LC_DYSYMTAB and cmdsize >= 80:
            vals = struct.unpack_from("<18I", data, pos + 8)
            pairs = [
                (vals[6], vals[7], 8),
                (vals[8], vals[9], 56),
                (vals[10], vals[11], 4),
                (vals[12], vals[13], 4),
                (vals[14], vals[15], 8),
                (vals[16], vals[17], 8),
            ]
            for off, count, stride in pairs:
                if off > 0 and count > 0:
                    max_other_end = max(max_other_end, off + count * stride)
        elif cmd in (LC_DYLD_INFO, LC_DYLD_INFO_ONLY) and cmdsize >= 48:
            dvals = struct.unpack_from("<10I", data, pos + 8)
            for i in range(0, 10, 2):
                off, sz = dvals[i], dvals[i + 1]
                if off > 0 and sz > 0:
                    max_other_end = max(max_other_end, off + sz)
        elif cmd in LINKEDIT_DATA_CMDS and cmdsize >= 16:
            dataoff, datasize = struct.unpack_from("<II", data, pos + 8)
            if dataoff > 0 and datasize > 0:
                max_other_end = max(max_other_end, dataoff + datasize)

        pos += cmdsize

    return (linkedit_cmd_off, linkedit_fileoff, symtab_cmd_off, stroff, strsize, max_other_end)


def normalize_macho_linkedit(path: str, rel_label: str) -> None:
    ensure_thin_arm64(path)

    # Strip existing code signature cleanly first
    subprocess.run(
        ["codesign", "--remove-signature", path],
        check=False,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )

    with open(path, "rb") as f:
        data = bytearray(f.read())

    if len(data) < 32:
        return
    scanned = _scan_macho_layout(data)
    if scanned is None:
        return
    linkedit_cmd_off, linkedit_fileoff, symtab_cmd_off, stroff, strsize, max_other_end = scanned

    if symtab_cmd_off is None or linkedit_cmd_off is None:
        return
    if stroff == 0 and strsize == 0:
        return

    # If Xcode 15/16 ld_prime placed another __LINKEDIT table after strtab,
    # let Apple's cctools `strip -x` repack __LINKEDIT canonically first!
    if max_other_end > (stroff + strsize) and "App.framework" not in rel_label:
        res = subprocess.run(
            ["xcrun", "strip", "-x", path],
            check=False,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        if res.returncode == 0:
            subprocess.run(
                ["codesign", "--remove-signature", path],
                check=False,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            with open(path, "rb") as f:
                data = bytearray(f.read())
            scanned = _scan_macho_layout(data)
            if scanned is None:
                return
            linkedit_cmd_off, linkedit_fileoff, symtab_cmd_off, stroff, strsize, max_other_end = scanned
            if symtab_cmd_off is None or linkedit_cmd_off is None or (stroff == 0 and strsize == 0):
                return

    file_size = len(data)
    str_end = stroff + strsize

    if max_other_end <= str_end:
        gap = file_size - str_end
        if gap > 0:
            # Truncate unreferenced trailing page-alignment zero-padding after strtab
            del data[str_end:]
            new_filesize = len(data) - linkedit_fileoff
            new_vmsize = align_up(new_filesize, 0x4000)
            struct.pack_into("<Q", data, linkedit_cmd_off + 32, new_vmsize)
            struct.pack_into("<Q", data, linkedit_cmd_off + 48, new_filesize)
            with open(path, "wb") as f:
                f.write(data)
            print(
                f"  [fixed-padding] {rel_label}: trimmed {gap} trailing bytes "
                f"(str_end={str_end}, old_eof={file_size})"
            )
        else:
            print(f"  [ok] {rel_label}: str_end={str_end} == eof={file_size}")
    else:
        # Another __LINKEDIT blob sits after strtab (e.g. Xcode 15/16 ld_prime).
        # Relocate strtab cleanly to the end of __LINKEDIT so all sections stay
        # 100% disjoint for dyld4 AND strtab ends at EOF for AltStore's ldid!
        strtab_bytes = bytes(data[stroff : stroff + strsize])
        data[stroff : stroff + strsize] = b"\x00" * strsize

        base_end = max(max_other_end, linkedit_fileoff)
        if len(data) > base_end:
            del data[base_end:]
        elif len(data) < base_end:
            data.extend(b"\x00" * (base_end - len(data)))

        new_stroff = align_up(len(data), 8)
        if new_stroff > len(data):
            data.extend(b"\x00" * (new_stroff - len(data)))
        data.extend(strtab_bytes)

        # Pad strtab to 8-byte boundary and include those null bytes in strsize
        aligned_eof = align_up(len(data), 8)
        if aligned_eof > len(data):
            data.extend(b"\x00" * (aligned_eof - len(data)))
        new_strsize = len(data) - new_stroff

        struct.pack_into("<II", data, symtab_cmd_off + 16, new_stroff, new_strsize)
        new_filesize = len(data) - linkedit_fileoff
        new_vmsize = align_up(new_filesize, 0x4000)
        struct.pack_into("<Q", data, linkedit_cmd_off + 32, new_vmsize)
        struct.pack_into("<Q", data, linkedit_cmd_off + 48, new_filesize)

        with open(path, "wb") as f:
            f.write(data)
        print(
            f"  [fixed-order] {rel_label}: relocated strtab {stroff} -> {new_stroff} "
            f"(after max_other_end={max_other_end}, new_eof={len(data)})"
        )


def assert_ldid_compatible(path: str, rel_label: str) -> None:
    with open(path, "rb") as f:
        data = f.read()
    magic, _, _, _, ncmds, _, _, _ = struct.unpack_from("<IIIIIIII", data, 0)
    if magic != MH_MAGIC_64:
        return
    sig_off = None
    stroff = strsize = 0
    pos = 32
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, pos)
        if cmd == LC_CODE_SIGNATURE:
            sig_off, _ = struct.unpack_from("<II", data, pos + 8)
        elif cmd == LC_SYMTAB:
            _, _, stroff, strsize = struct.unpack_from("<IIII", data, pos + 8)
        pos += cmdsize

    size = sig_off if sig_off is not None else len(data)
    end = stroff + strsize
    if stroff != 0 or strsize != 0:
        if not (end <= size and end >= size - 0x10):
            raise RuntimeError(
                f"LDID check failed for {rel_label}: end={end}, size={size}, diff={size - end}"
            )


def main() -> None:
    if len(sys.argv) != 2:
        print("Usage: fix_macho_for_altstore.py <Payload/Runner.app>", file=sys.stderr)
        sys.exit(1)

    app_dir = os.path.abspath(sys.argv[1])
    if not os.path.isdir(app_dir):
        print(f"Not a directory: {app_dir}", file=sys.stderr)
        sys.exit(1)

    # 1. Remove any stale _CodeSignature directories
    for root, dirs, _files in os.walk(app_dir):
        if "_CodeSignature" in dirs:
            cs_dir = os.path.join(root, "_CodeSignature")
            shutil.rmtree(cs_dir)
            dirs.remove("_CodeSignature")

    # 2. Normalize all Mach-O binaries inside the app bundle
    macho_files = []
    for root, _dirs, files in os.walk(app_dir):
        for name in files:
            full = os.path.join(root, name)
            if is_macho_file(full):
                rel = os.path.relpath(full, app_dir)
                macho_files.append((full, rel))

    print(f"Normalizing {len(macho_files)} Mach-O binaries in {os.path.basename(app_dir)}...")
    for full, rel in macho_files:
        normalize_macho_linkedit(full, rel)

    # 3. Ad-hoc sign embedded dylibs and frameworks first (inside-out), then outer .app
    frameworks_dir = os.path.join(app_dir, "Frameworks")
    if os.path.isdir(frameworks_dir):
        for entry in sorted(os.listdir(frameworks_dir)):
            fw_path = os.path.join(frameworks_dir, entry)
            if entry.endswith(".framework") or entry.endswith(".dylib"):
                subprocess.check_call(["codesign", "--force", "--sign", "-", fw_path])

    subprocess.check_call(["codesign", "--force", "--sign", "-", app_dir])

    # 4. Verify ldid.cpp(1460-1461) invariant on every signed Mach-O binary!
    for full, rel in macho_files:
        assert_ldid_compatible(full, rel)
    print("All Mach-O binaries verified 100% compatible with AltStore ldid!")


if __name__ == "__main__":
    main()
