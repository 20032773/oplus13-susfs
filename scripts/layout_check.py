#!/usr/bin/env python3
"""比對兩個 vmlinux 的結構體佈局（用 pahole 讀 BTF）。

KMI 比對只看匯出符號的 CRC；模組直接存取結構體欄位時（inline 函式、巨集），
欄位位移或大小變了 CRC 不一定會變。這個檢查確認：原版每個欄位在新版裡
仍然有「相同位移、相同大小」的欄位（名稱可以不同，例如原本的保留位元被拿去用），
而且結構體總大小不變。

用法：layout_check.py <原版 vmlinux 或 .json> <新版 vmlinux> <報告檔> <嚴格結構...> -- <只報告的結構...>
嚴格結構不一致 → 結束碼 1；只報告的結構只寫進報告。

layout_check.py dump <vmlinux> <輸出 .json> <結構...>
把結構體的 pahole 輸出存成 JSON（原版內核的比對資料可以快取，不用每次重編原版）。
"""
import json, re, subprocess, sys

COMMENT = re.compile(r"/\*\s*(\d+)(?::\s*(\d+))?\s+(\d+)\s*\*/\s*$")
SIZE = re.compile(r"/\*\s*size:\s*(\d+)")


def pahole(vmlinux, name):
    r = subprocess.run(["pahole", "-F", "btf", "-C", name, vmlinux],
                       capture_output=True, text=True)
    out = r.stdout.strip()
    return out if out else None


def source(path):
    """回傳「結構名稱 → pahole 輸出」的函式；.json 是事先存好的原版資料。"""
    if path.endswith(".json"):
        with open(path, encoding="utf-8") as fp:
            saved = json.load(fp)["structs"]

        def lookup(name):
            if name not in saved:
                sys.exit(f"[x] {path} 沒有結構 {name} 的資料（快取的結構清單和這次不同）")
            return saved[name]
        return lookup
    return lambda name: pahole(path, name)


def dump(vmlinux, out, names):
    with open(out, "w", encoding="utf-8") as fp:
        json.dump({"structs": {n: pahole(vmlinux, n) for n in names}}, fp, ensure_ascii=False, indent=1)


def parse(text):
    entries, leaves, size = set(), [], None
    for line in text.splitlines():
        m = SIZE.search(line)
        if m:
            size = int(m.group(1))
            continue
        m = COMMENT.search(line)
        if not m:
            continue
        off, bit, sz = int(m.group(1)), int(m.group(2) or -1), int(m.group(3))
        entries.add((off, bit, sz))
        body = line.split("/*")[0].strip()
        if not body.startswith("}"):  # 收尾的 }; 是巢狀型別本身，不算欄位
            leaves.append((body, off, bit, sz))
    return size, entries, leaves


def main():
    if sys.argv[1:2] == ["dump"]:
        dump(sys.argv[2], sys.argv[3], sys.argv[4:])
        return
    base, ours, report = sys.argv[1:4]
    rest = sys.argv[4:]
    if "--" in rest:
        i = rest.index("--"); strict, soft = rest[:i], rest[i + 1:]
    else:
        strict, soft = rest, []
    bad = False
    lines = []
    base_of = source(base)
    for name in strict + soft:
        tb, to = base_of(name), pahole(ours, name)
        tag = "嚴格" if name in strict else "報告"
        if tb is None and to is None:
            lines.append(f"[{tag}] {name}: 兩邊的 BTF 都沒有這個結構，略過")
            continue
        if tb is None or to is None:
            lines.append(f"[{tag}] {name}: 只有一邊有這個結構")
            bad |= name in strict
            continue
        sb, eb, lb = parse(tb)
        so, eo, lo = parse(to)
        problems = []
        if sb != so:
            problems.append(f"大小 {sb} -> {so}")
        for body, off, bit, sz in lb:
            if (off, bit, sz) not in eo:
                problems.append(f"欄位 `{body}` @{off}{':' + str(bit) if bit >= 0 else ''} size {sz} 在新版沒有對應")
        if problems:
            lines.append(f"[{tag}] {name}: 不一致")
            lines += ["    " + p for p in problems[:40]]
            bad |= name in strict
        else:
            lines.append(f"[{tag}] {name}: 一致（大小 {sb}，原版 {len(lb)} 個欄位都在原位）")
    with open(report, "w", encoding="utf-8") as fp:
        fp.write("\n".join(lines) + "\n")
    print("\n".join(lines))
    sys.exit(1 if bad else 0)


main()
