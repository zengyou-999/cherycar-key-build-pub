#!/usr/bin/env python3
"""给 arm64 Mach-O 追加 LC_LOAD_DYLIB 和 LC_RPATH，不依赖 optool/insert_dylib。

用法：python3 inject_macho.py <Mach-O 文件> [dylib 路径] [rpath]
"""
import struct
import sys

LC_LOAD_DYLIB = 0x0C
LC_RPATH = 0x8000001C
LC_CODE_SIGNATURE = 0x1D
LC_SEGMENT_64 = 0x19
MH_MAGIC_64 = 0xFEEDFACF


def align8(n):
    return (n + 7) & ~7


def make_lc_int_string(cmd, path, header_size):
    size = align8(header_size + len(path.encode()) + 1)
    b = bytearray(size)
    struct.pack_into("<II", b, 0, cmd, size)
    struct.pack_into("<I", b, 8, header_size)
    b[header_size:header_size + len(path.encode())] = path.encode()
    return b


def main():
    path = sys.argv[1]
    dylib = sys.argv[2] if len(sys.argv) > 2 else "@rpath/IGKeyInject.dylib"
    rpath = sys.argv[3] if len(sys.argv) > 3 else "@executable_path/Frameworks"

    data = bytearray(open(path, "rb").read())
    magic = struct.unpack_from("<I", data, 0)[0]
    if magic != MH_MAGIC_64:
        raise SystemExit(f"不是 64 位 Mach-O: {hex(magic)}")

    ncmds, sizeofcmds = struct.unpack_from("<II", data, 16)
    end = 32 + sizeofcmds

    # 收集已有 dylib/rpath，避免重复追加（dyld 遇到重复 LC_RPATH 会直接拒绝加载）
    existing_dylibs = set()
    existing_rpaths = set()
    off = 32
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmd in (LC_LOAD_DYLIB, LC_RPATH):
            s_off = struct.unpack_from("<I", data, off + 8)[0]
            val = bytes(data[off + s_off:off + cmdsize]).split(b"\0")[0].decode("utf-8", "replace")
            (existing_dylibs if cmd == LC_LOAD_DYLIB else existing_rpaths).add(val)
        off += cmdsize
    if dylib in existing_dylibs:
        print(f"已存在 LC_LOAD_DYLIB {dylib}，跳过")
        dylib = None
    if rpath and rpath in existing_rpaths:
        print(f"已存在 LC_RPATH {rpath}，跳过（避免 dyld duplicate LC_RPATH 崩溃）")
        rpath = None

    # 找到所有 section/fileoff 的最小值，作为可插入空间的终点
    min_off = len(data)
    off = 32
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmd == LC_SEGMENT_64:
            nsects = struct.unpack_from("<I", data, off + 64)[0]
            so = off + 72
            for _ in range(nsects):
                ssz = struct.unpack_from("<Q", data, so + 40)[0]
                soff = struct.unpack_from("<I", data, so + 48)[0]
                if ssz and soff:
                    min_off = min(min_off, soff)
                so += 80
        elif cmd == LC_CODE_SIGNATURE:
            # 旧签名在改动后必然失效，清空它，避免 codesign 误判
            struct.pack_into("<II", data, off + 8, 0, 0)
        off += cmdsize

    lc1 = make_lc_int_string(LC_LOAD_DYLIB, dylib, 24) if dylib else b""
    lc2 = make_lc_int_string(LC_RPATH, rpath, 12) if rpath else b""
    need = len(lc1) + len(lc2)
    if need == 0:
        print("无需注入，保持原样")
        return
    if min_off - end < need:
        raise SystemExit(f"load command 区域空间不足: 需要 {need}, 可用 {min_off - end}")

    data[end:end + need] = lc1 + lc2
    added = (1 if lc1 else 0) + (1 if lc2 else 0)
    struct.pack_into("<II", data, 16, ncmds + added, sizeofcmds + need)
    open(path, "wb").write(data)
    print(f"注入完成: +{need} bytes" + (f", {dylib}" if dylib else "") + (f", {rpath}" if rpath else ""))


if __name__ == "__main__":
    main()
