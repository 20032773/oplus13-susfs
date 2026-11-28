#!/usr/bin/env python3
"""掃描 .ko 模組引用的符號（__versions 段），和 KMI 變動清單比對。

用法：kmi_scan.py <報告目錄> <vendor_boot.img> <模組目錄>...
"""
import os, struct, sys, gzip, collections


# ---------- LZ4 legacy（vendor ramdisk 常用的格式） ----------
def lz4_block(src, max_out):
    out = bytearray(); i = 0; n = len(src)
    while i < n:
        tok = src[i]; i += 1
        lit = tok >> 4
        if lit == 15:
            while True:
                b = src[i]; i += 1; lit += b
                if b != 255: break
        out += src[i:i + lit]; i += lit
        if i >= n: break
        off = src[i] | (src[i + 1] << 8); i += 2
        ml = tok & 15
        if ml == 15:
            while True:
                b = src[i]; i += 1; ml += b
                if b != 255: break
        ml += 4
        start = len(out) - off
        for k in range(ml):
            out.append(out[start + k])
    return bytes(out)


def lz4_legacy(data):
    assert data[:4] == b"\x02\x21\x4c\x18"
    i = 4; out = bytearray()
    while i + 4 <= len(data):
        sz = struct.unpack_from("<I", data, i)[0]
        if sz == 0x184C2102:  # 下一段又是 magic（多個 ramdisk 片段串接）
            i += 4; continue
        i += 4
        if sz == 0 or i + sz > len(data): break
        out += lz4_block(data[i:i + sz], 8 << 20); i += sz
    return bytes(out)


def decompress(frag):
    if frag[:4] == b"\x02\x21\x4c\x18": return lz4_legacy(frag)
    if frag[:2] == b"\x1f\x8b": return gzip.decompress(frag)
    return frag


def cpio_files(buf):
    i = 0
    while i + 110 <= len(buf):
        if buf[i:i + 6] not in (b"070701", b"070702"): break
        h = buf[i:i + 110]
        fsize = int(h[54:62], 16); nsize = int(h[94:102], 16)
        name = buf[i + 110:i + 110 + nsize - 1].decode(errors="replace")
        i = (i + 110 + nsize + 3) & ~3
        data = buf[i:i + fsize]
        i = (i + fsize + 3) & ~3
        if name == "TRAILER!!!":
            # 可能還有下一個 cpio（串接的片段），往後找 magic
            j = buf.find(b"070701", i)
            if j < 0: break
            i = j; continue
        yield name, data


def vendor_boot_modules(path):
    d = open(path, "rb").read()
    assert d[:8] == b"VNDRBOOT", "不是 vendor_boot"
    ver, page = struct.unpack_from("<II", d, 8)
    rd_size = struct.unpack_from("<I", d, 24)[0]
    hdr_size = struct.unpack_from("<I", d, 8 + 4 * 5 + 2048 + 4 + 16)[0]
    off = (hdr_size + page - 1) // page * page
    rd = d[off:off + rd_size]
    # 依 lz4 magic 切成片段再分別解壓
    mods = {}
    pos = [p for p in range(len(rd)) if rd[p:p + 4] == b"\x02\x21\x4c\x18" and (p == 0 or True)]
    raw = decompress(rd) if rd[:4] != b"\x02\x21\x4c\x18" else lz4_legacy(rd)
    for name, data in cpio_files(raw):
        if name.endswith(".ko"):
            mods[os.path.basename(name)] = data
    return mods


# ---------- ELF __versions ----------
def ko_versions(data):
    if data[:4] != b"\x7fELF" or data[4] != 2: return None
    shoff = struct.unpack_from("<Q", data, 0x28)[0]
    shentsize, shnum, shstrndx = struct.unpack_from("<HHH", data, 0x3A)
    def sh(i):
        return struct.unpack_from("<IIQQQQIIQQ", data, shoff + i * shentsize)
    strtab = sh(shstrndx)
    names = data[strtab[4]:strtab[4] + strtab[5]]
    res = {}
    for i in range(shnum):
        s = sh(i)
        nm = names[s[0]:names.index(b"\0", s[0])].decode()
        if nm == "__versions":
            sec = data[s[4]:s[4] + s[5]]
            for k in range(0, len(sec), 64):
                crc = struct.unpack_from("<Q", sec, k)[0] & 0xffffffff
                sym = sec[k + 8:k + 64].split(b"\0")[0].decode()
                res[sym] = crc
    return res


def main():
    rep, vb = sys.argv[1], sys.argv[2]
    dirs = sys.argv[3:]
    changed = {}
    for line in open(os.path.join(rep, "kmi-crc-changed.txt"), encoding="utf-8"):
        p = line.split()
        if p: changed[p[0]] = (int(p[1], 16), int(p[4], 16) if len(p) > 4 else None)
    missing = {l.strip() for l in open(os.path.join(rep, "kmi-missing.txt"), encoding="utf-8") if l.strip()}

    mods = {}
    for d in dirs:
        for root, _, files in os.walk(d):
            for f in files:
                if f.endswith(".ko"):
                    mods[os.path.relpath(os.path.join(root, f), d).replace("\\", "/")] = open(os.path.join(root, f), "rb").read()
    vbm = vendor_boot_modules(vb)
    for k, v in vbm.items():
        mods["vendor_boot/" + k] = v
    print(f"模組總數：{len(mods)}（vendor_boot ramdisk {len(vbm)} 個）")

    users = collections.defaultdict(list)
    nover = []; total_refs = 0; crc_match_base = crc_mismatch_base = 0
    for name, data in sorted(mods.items()):
        v = ko_versions(data)
        if v is None or not v:
            nover.append(name); continue
        total_refs += len(v)
        for sym, crc in v.items():
            if sym in changed:
                users[sym].append(name)
                if crc == changed[sym][0]: crc_match_base += 1
                else: crc_mismatch_base += 1
            if sym in missing:
                users[sym].append(name)
    print(f"讀到 __versions 的模組：{len(mods) - len(nover)}，引用總數 {total_refs}")
    if nover: print("沒有 __versions 的模組：", " ".join(nover[:20]))
    print(f"變動符號被引用：{sum(len(v) for v in users.values())} 次（CRC 等於 6.6.144 原版 {crc_match_base}、不等於 {crc_mismatch_base}）")
    if users:
        for sym in sorted(users):
            kind = "CRC 變動" if sym in changed else "符號不見"
            print(f"  [{kind}] {sym}: {', '.join(sorted(set(users[sym])))}")
    else:
        print("沒有任何模組引用這 88 個變動或不見的符號")


main()
