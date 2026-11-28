#!/usr/bin/env bash
# 從 LOS 刷機包（.zip 或 payload.bin）解出原版 boot.img，救磚用。
#
# 用法：scripts/extract_boot.sh <LOS 刷機包.zip | payload.bin> [輸出目錄]
#       PARTS=boot,init_boot scripts/extract_boot.sh ...   # 一起解出其他分區（逗號分隔，預設只有 boot）
#
# 需要下列其中一個解包工具（腳本不會自己偷偷下載）：
#   1. payload-dumper-go   https://github.com/ssut/payload-dumper-go （Go 單一執行檔，支援 Windows / Linux）
#   2. payload_dumper      https://github.com/vm03/payload_dumper  （Python 版）
# 兩個都沒有時，腳本會先印出 payload-dumper-go 最新版的下載網址與大小，問你要不要下載。
set -Eeuo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
# shellcheck source=scripts/lib.sh
. "$SCRIPT_DIR/lib.sh"

[ $# -ge 1 ] || die "用法：$0 <LOS 刷機包.zip | payload.bin> [輸出目錄]"
IN=$1
OUT=${2:-$ROOT/out/stock-boot}
TOOLS="$ROOT/.cache/tools"
: "${PARTS:=boot}"
mkdir -p "$OUT" "$TOOLS"
[ -f "$IN" ] || die "找不到 $IN"

case "$IN" in
	*.zip)
		log "從刷機包取出 payload.bin"
		TMP=$(mktemp -d)
		unzip -o -q "$IN" payload.bin -d "$TMP"
		PAYLOAD="$TMP/payload.bin"
		;;
	*) PAYLOAD=$IN ;;
esac

find_pdg() {
	local p
	for p in "$TOOLS/payload-dumper-go" "$TOOLS/payload-dumper-go.exe"; do
		[ -x "$p" ] && { echo "$p"; return 0; }
	done
	command -v payload-dumper-go 2>/dev/null || command -v payload-dumper-go.exe 2>/dev/null || return 1
}

download_pdg() {
	local os arch json url name size ans
	case "$(uname -s)" in
		Linux*) os=linux ;;
		MINGW*|MSYS*|CYGWIN*) os=windows ;;
		Darwin*) os=darwin ;;
		*) die "不支援的系統：$(uname -s)" ;;
	esac
	case "$(uname -m)" in
		x86_64|amd64) arch=amd64 ;;
		aarch64|arm64) arch=arm64 ;;
		*) die "不支援的架構：$(uname -m)" ;;
	esac
	json=$(curl -fsSL --max-time 30 https://api.github.com/repos/ssut/payload-dumper-go/releases/latest)
	read -r name url size < <(printf '%s' "$json" | python3 -c '
import json, sys
os_, arch = sys.argv[1], sys.argv[2]
r = json.load(sys.stdin)
for a in r.get("assets", []):
    n = a["name"]
    if f"_{os_}_{arch}" in n and (n.endswith(".tar.gz") or n.endswith(".zip")):
        print(n, a["browser_download_url"], a["size"]); break
' "$os" "$arch")
	[ -n "${url:-}" ] || die "找不到適合 $os/$arch 的 payload-dumper-go"
	echo "來源：https://github.com/ssut/payload-dumper-go （$(printf '%s' "$json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])')）"
	echo "檔案：$name（$((size / 1024 / 1024)) MB）"
	echo "網址：$url"
	read -r -p "要下載到 $TOOLS 嗎？[y/N] " ans
	[ "$ans" = "y" ] || [ "$ans" = "Y" ] || die "已取消；也可以自己安裝 payload-dumper-go 後再執行"
	curl -fL -o "$TOOLS/$name" "$url"
	case "$name" in
		*.tar.gz) tar -xzf "$TOOLS/$name" -C "$TOOLS" ;;
		*.zip) unzip -o -q "$TOOLS/$name" -d "$TOOLS" ;;
	esac
	rm -f "$TOOLS/$name"
}

if PDG=$(find_pdg); then
	log "使用 $PDG"
	"$PDG" -p "$PARTS" -o "$OUT" "$PAYLOAD"
elif command -v payload_dumper >/dev/null 2>&1; then
	log "使用 payload_dumper（Python）"
	payload_dumper --partitions "$PARTS" --out "$OUT" "$PAYLOAD"
else
	warn "找不到 payload-dumper-go 或 payload_dumper"
	download_pdg
	PDG=$(find_pdg) || die "下載後仍找不到 payload-dumper-go"
	"$PDG" -p "$PARTS" -o "$OUT" "$PAYLOAD"
fi

for p in ${PARTS//,/ }; do
	[ -f "$OUT/$p.img" ] || die "沒有解出 $p.img"
	ok "原版 $p.img：$OUT/$p.img"
	sha256sum "$OUT/$p.img" 2>/dev/null || true
done
echo "救磚：進 fastboot 後執行  fastboot flash boot \"$OUT/boot.img\""
