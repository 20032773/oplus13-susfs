#!/usr/bin/env bash
# minatooplus13 內核編譯腳本
# 在 GitHub Actions 上執行，也可以在 Linux 本機執行（缺少的工具會列出來，不會自動安裝）。
#
# 流程：下載 → 檢查 UAPI → 整合三個元件 → 補 component2 巨集 → 刪 protected exports
#       → 修 setlocalversion → 產生 .config → 驗證關鍵選項 → 只編 Image
#       → KMI 比對 → 命名檢查 → 打包
set -Eeuo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
# shellcheck source=scripts/lib.sh
. "$SCRIPT_DIR/lib.sh"

NAME=minatooplus13
LOS_KERNEL_REPO=https://github.com/LineageOS/android_kernel_oneplus_sm8750
LOS_MODULES_REPO=https://github.com/LineageOS/android_kernel_oneplus_sm8750-modules

# ----------------------------- 參數（環境變數） -----------------------------
: "${KERNEL_REPO:=$LOS_KERNEL_REPO}"
: "${KERNEL_REF:=lineage-24.0}"            # 分支、tag、完整或縮寫 commit 都可以
: "${MODULES_REPO:=$LOS_MODULES_REPO}"
: "${MODULES_REF:=lineage-24.0}"
: "${C1_REPO:=https://github.com/20032773/minatooplus13.git}"
: "${C1_PREFIX:=mirror/c1/}"               # 鏡像分支前綴；C1_REPO 改成獨立鏡像 repo 時設成 none
[ "$C1_PREFIX" = none ] && C1_PREFIX=""
: "${C2_PREFIX:=}"                         # component2 也放在本專案時設成 mirror/c2/
: "${C1_REF:=builtin}"
: "${C1_MAIN_BRANCH:=main}"                # 版本號以這個分支的 commit 數計算
: "${C2_REPO:=https://gitlab.com/simonpunk/susfs4ksu.git}"
: "${C2_REF:=gki-android15-6.6}"
: "${C3_REPO:=https://github.com/vc-teahouse/Baseband-guard}"
: "${C3_REF:=main}"
: "${AK3_REPO:=https://github.com/osm0sis/AnyKernel3}"
: "${AK3_REF:=master}"
# 一加 13（SM8750）的 CPU 不能執行 32 位元程式，master 附的工具是 32 位元，要換成官方 arm64-tools 分支
: "${AK3_TOOLS_REF:=arm64-tools}"
: "${USE_CCACHE:=0}"                       # 1 = 主要內核用 ccache（設定完全相同時才有效，例如每晚的正式組合）
: "${THINLTO_JOBS:=$(nproc 2>/dev/null || echo 2)}"  # ThinLTO 平行數；lld 預設只用「實體核心數」
: "${MANAGER_UAPI:=6}"
: "${ENABLE_BBG:=1}"
: "${COMPONENTS:=1}"                      # 0 = 純內核：不整合三個元件（升級基底後先測這版）
[ "$COMPONENTS" = 1 ] || ENABLE_BBG=0
: "${ENABLE_RCU_LAZY:=0}"
: "${ENABLE_BBRV3:=0}"                     # 1 = 套 patches/bbrv3，預設擁塞控制改 bbr3
: "${CPU_FLAG:=}"                          # 例如 -mcpu=oryon-1（指令集 + 排程模型）或 -mtune=oryon-1（只排程）；空白 = 不加
: "${ENABLE_KPM:=0}"                       # 1 = CONFIG_KPM=y（還要用管理器刷 zip 時勾選 KPM 修補才會生效）
: "${ENABLE_NET_EXTRAS:=0}"                # 1 = CAKE qdisc + TTL/HL 改寫
: "${ENABLE_WQ_POWER_EFFICIENT:=0}"        # 1 = 開機參數 workqueue.power_efficient=1
: "${POWER_PATCHES:=}"                     # 省電補丁（patches/power，逗號分隔）：s2idle、alarmtimer、minfreq_limit、cache_hot_buddy；空白 = 不加
: "${KMI_CHECK:=1}"
: "${KMI_BASE_REPO:=$LOS_KERNEL_REPO}"
: "${KMI_BASE_REF:=}"                      # 空白：KERNEL_REPO 是 LOS 時用同一個 commit，否則用 lineage-24.0
: "${KMI_BASE_MODULES_REPO:=$LOS_MODULES_REPO}"
: "${KMI_VERIFIED:=$ROOT/configs/kmi-verified.txt}"  # 已驗證「手機模組沒有引用」的 KMI 變動符號；設成 none 停用
[ "$KMI_VERIFIED" = none ] && KMI_VERIFIED=""
: "${KMI_BASE_MODULES_REF:=}"              # 空白：跟 MODULES_REF 相同
: "${USE_LOCK:=0}"
: "${LOCK_FILE:=$ROOT/versions.lock}"
# USE_LOCK=1：編譯選項也照 lock（鍵名同 txt），手動設定的選項不算數；
# 舊格式的 lock 沒有這些鍵時沿用手動選項。要在下面的編譯器設定之前套用。
LOCK_OPTS=""
if [ "$USE_LOCK" = "1" ] && [ -f "$LOCK_FILE" ]; then
	LOCK_OPTS=$(lock_options "$LOCK_FILE") || die "versions.lock 的編譯選項有問題（見上一行）"
	while IFS= read -r _kv; do
		if [ -n "$_kv" ]; then printf -v "${_kv%%=*}" '%s' "${_kv#*=}"; fi
	done <<<"$LOCK_OPTS"
fi
: "${JOBS:=$(nproc 2>/dev/null || echo 2)}"
: "${CLANG_EXPECT:=r596125}"                 # r596125 = Clang 22.0.2（LOS 官方內核用的版本）；r563880c = Clang 21
: "${CLANG_DIR:=$ROOT/.cache/clang-$CLANG_EXPECT}"
case "$CLANG_EXPECT" in
	r596125) _clang_branch=android17-release ;;
	*) _clang_branch=android16-qpr2-release ;;
esac
: "${CLANG_URL:=https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86/+archive/refs/heads/$_clang_branch/clang-$CLANG_EXPECT.tar.gz}"
: "${KBUILD_BUILD_USER:=minato}"
: "${KBUILD_BUILD_HOST:=minatooplus13}"
: "${WORK:=$ROOT/work}"
: "${OUT_DIR:=$ROOT/out}"
: "${CCACHE_DIR:=$ROOT/.cache/ccache}"
: "${KMI_CACHE_DIR:=$ROOT/.cache/kmi-base}"  # 原版內核的比對資料（symvers + 結構體佈局）；同一組原版就不用重編
: "${BUILD_TZ:=Asia/Taipei}"
: "${GIT_AUTH_TOKEN:=}"                    # 讀取私人鏡像 repo 用；不會印出來
: "${C1_ONLINE_HOST:=git.zako.shirkneko.top}" # 編譯時擋掉對這個主機的連線（避免卡住、讓版本號固定）
export KBUILD_BUILD_USER KBUILD_BUILD_HOST

REPORT="$OUT_DIR/report"
LOG="$REPORT/build.log"
SRC="$WORK/src"                 # 主要內核：$SRC/kernel 與 $SRC/sm8750-modules（必須相鄰）
KSRC="$SRC/kernel"
KOUT="$WORK/out-main"
STOCK_OUT="$WORK/out-stock"     # 用乾淨樹產生的原版 .config（只跑 Kconfig，不編）
KMI_SRC="$WORK/kmi"             # KMI 比對用的乾淨內核
KMI_KSRC="$KMI_SRC/kernel"
KMI_OUT="$WORK/out-kmi"
SHIM="$WORK/shim"

mkdir -p "$WORK" "$OUT_DIR" "$REPORT"
rm -f "$REPORT"/* "$OUT_DIR"/*.zip "$OUT_DIR"/*.config "$OUT_DIR"/*.txt "$OUT_DIR"/*.env 2>/dev/null || true
exec > >(tee -a "$LOG") 2>&1

CURRENT_STEP="初始化"
trap 'rc=$?; printf "\n[x] 流程失敗（步驟：%s，結束碼 %s）\n" "$CURRENT_STEP" "$rc" >&2' ERR

# --------------------------------- 工具 ---------------------------------
need_tools() {
	local missing=() t
	for t in git curl make bc bison flex zip unzip gawk cpio pahole perl tar python3 sed grep awk sort patch base64; do
		command -v "$t" >/dev/null 2>&1 || missing+=("$t")
	done
	if [ ${#missing[@]} -gt 0 ]; then
		die "缺少工具：${missing[*]}（Ubuntu 套件：git curl make bc bison flex zip unzip gawk cpio dwarves perl tar python3 binutils libssl-dev libelf-dev）"
	fi
	pahole --version | sed 's/^/[*] pahole /'
}

setup_git_auth() {
	export GIT_TERMINAL_PROMPT=0
	[ -n "$GIT_AUTH_TOKEN" ] || return 0
	local owner
	owner=$(printf '%s' "$C1_REPO" | sed -nE 's#^https://github\.com/([^/]+)/.*#\1#p')
	[ -n "$owner" ] || return 0
	# 只對 https://github.com/<owner>/ 底下的 repo 帶認證，token 不寫進任何 .git/config
	export GIT_CONFIG_COUNT=1
	export GIT_CONFIG_KEY_0="http.https://github.com/${owner}/.extraheader"
	GIT_CONFIG_VALUE_0="AUTHORIZATION: basic $(printf 'x-access-token:%s' "$GIT_AUTH_TOKEN" | base64 | tr -d '\n')"
	export GIT_CONFIG_VALUE_0
	# 診斷 token 能不能讀 component1 鏡像（只印 HTTP 狀態，不印 token）
	local repo code
	repo=$(printf '%s' "$C1_REPO" | sed -nE 's#^https://github\.com/([^/]+/[^/]+)$#\1#p')
	repo=${repo%.git}
	code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 30 \
		-H "Authorization: Bearer $GIT_AUTH_TOKEN" "https://api.github.com/repos/$repo" || echo 000)
	case "$code" in
		200) ok "token 可以讀取 $repo" ;;
		401) die "token 無效或已過期（HTTP 401）：請重建 token 並重設 MIRROR_TOKEN" ;;
		403|404)
			warn "token 讀不到 $repo（HTTP $code），以下是診斷資訊（不含 token）："
			local hdr
			hdr=$(curl -sS -D - -o /dev/null --max-time 30 -H "Authorization: Bearer $GIT_AUTH_TOKEN" https://api.github.com/user || true)
			printf '%s\n' "$hdr" | grep -iE '^HTTP/|^x-oauth-scopes:|^github-authentication-token-expiration:|^x-accepted-github-permissions:' | sed 's/^/    /'
			case "$GIT_AUTH_TOKEN" in
				github_pat_*) echo "    token 類型：fine-grained" ;;
				ghp_*) echo "    token 類型：classic" ;;
				*) echo "    token 類型：無法辨識（開頭不是 github_pat_ 或 ghp_，可能貼錯了）" ;;
			esac
			echo "    token 看得到的 repo："
			curl -sS --max-time 30 -H "Authorization: Bearer $GIT_AUTH_TOKEN" \
				'https://api.github.com/user/repos?per_page=100&affiliation=owner' |
				python3 -c 'import json,sys
d=json.load(sys.stdin)
print("\n".join("      " + r["full_name"] + (" (private)" if r.get("private") else "") for r in d) if isinstance(d, list) and d else "      （沒有）")' || true
			die "token 讀不到 $repo（用獨立鏡像 repo 時，fine-grained token 的 Repository access 要勾這個 repo、Contents 要 Read-only）"
			;;
		*) warn "無法確認 token（HTTP $code），繼續嘗試" ;;
	esac
}

setup_shim() {
	rm -rf "$SHIM"; mkdir -p "$SHIM"
	local real_curl
	real_curl=$(command -v curl)
	cat > "$SHIM/curl" <<EOF
#!/bin/sh
# 編譯期間擋掉 component1 自架站的 API 查詢：避免 Actions 卡住，版本號改用本地 main 的 commit 數。
for a in "\$@"; do
	case "\$a" in *${C1_ONLINE_HOST}*) exit 7 ;; esac
done
exec "$real_curl" "\$@"
EOF
	chmod +x "$SHIM/curl"
	# component3 的 setup.sh 需要 gawk
	ln -sf "$(command -v gawk)" "$SHIM/awk"
	export PATH="$SHIM:$PATH"
}

# 編譯器 / 連結器包裝（放在 $SHIM，只透過 kmake 的 CC= / LD= 使用）
KMAKE_TOOLS=()
setup_wrappers() {
	# ThinLTO 平行數：lld 預設用實體核心數，2 vCPU 的機器若是 1 核 2 執行緒就只會開 1 條
	cat > "$SHIM/ld-jobs" <<EOF
#!/bin/sh
exec ld.lld "\$@" --thinlto-jobs=$THINLTO_JOBS
EOF
	chmod +x "$SHIM/ld-jobs"
	KMAKE_TOOLS=(LD="$SHIM/ld-jobs")
	log "CPU：$(nproc) 個執行緒，每核 $(lscpu 2>/dev/null | sed -nE 's/^Thread\(s\) per core:[[:space:]]*//p') 執行緒；ThinLTO 平行數 $THINLTO_JOBS"
	[ "$USE_CCACHE" = 1 ] || return 0
	command -v ccache >/dev/null || die "USE_CCACHE=1 但找不到 ccache"
	cat > "$SHIM/cc-cache" <<'EOF'
#!/bin/sh
# 用 .incbin 嵌入其他檔案的原始檔（configs.c、system_certificates.S、vdso…）不走 ccache：
# ccache 只追蹤原始檔與標頭，被嵌入的檔案變了它看不出來（upstream 拿掉 ThinLTO 快取也是同一個原因）
for a in "$@"; do
	case "$a" in
	*.c|*.S) if [ -f "$a" ] && grep -qi incbin "$a"; then exec clang "$@"; fi ;;
	esac
done
exec ccache clang "$@"
EOF
	chmod +x "$SHIM/cc-cache"
	KMAKE_TOOLS+=(CC="$SHIM/cc-cache")
	mkdir -p "$CCACHE_DIR"
	# compiler_check 用版本字串，不用每次對 clang 執行檔算雜湊；generated 標頭每次都是新檔，放寬 mtime 檢查（內容仍會比對）
	export CCACHE_DIR CCACHE_BASEDIR="$WORK" CCACHE_COMPILERCHECK="string:$CLANG_VERSION" \
		CCACHE_SLOPPINESS=include_file_mtime,include_file_ctime CCACHE_MAXSIZE=3G
	ccache --zero-stats >/dev/null
	log "ccache：$(ccache --version | head -n1)，快取 $(du -sh "$CCACHE_DIR" 2>/dev/null | cut -f1)"
}

setup_clang() {
	if [ ! -x "$CLANG_DIR/bin/clang" ]; then
		log "下載 Clang：$CLANG_URL"
		mkdir -p "$CLANG_DIR"
		curl -fsSL --retry 3 --retry-delay 10 -o "$WORK/clang.tar.gz" "$CLANG_URL"
		tar -xzf "$WORK/clang.tar.gz" -C "$CLANG_DIR"
		rm -f "$WORK/clang.tar.gz"
	fi
	export PATH="$CLANG_DIR/bin:$PATH"
	CLANG_VERSION=$(clang --version | head -n1)
	log "編譯器：$CLANG_VERSION"
	case "$CLANG_VERSION" in
		*"$CLANG_EXPECT"*) ;;
		*) die "編譯器版本不是 $CLANG_EXPECT" ;;
	esac
	command -v ld.lld >/dev/null || die "找不到 ld.lld"
}

# --------------------------------- git ---------------------------------
# resolve_ref <repo> <ref> [分支前綴] → 完整 40 碼 commit
# 有前綴時（例如 mirror/c1/），分支名稱先找「前綴+ref」
resolve_ref() {
	local repo=$1 ref=$2 prefix=${3:-} out sha="" owner name
	if [[ $ref =~ ^[0-9a-f]{40}$ ]]; then echo "$ref"; return 0; fi
	out=$(retry git ls-remote "$repo" "refs/heads/$prefix$ref" "refs/heads/$ref" "refs/tags/$ref" "refs/tags/$ref^{}") ||
		die "git ls-remote 失敗：$repo"
	[ -n "$prefix" ] && sha=$(awk -v r="refs/heads/$prefix$ref" '$2==r{print $1}' <<<"$out")
	[ -n "$sha" ] || sha=$(awk -v r="refs/tags/$ref^{}" '$2==r{print $1}' <<<"$out")
	[ -n "$sha" ] || sha=$(awk -v r="refs/tags/$ref" '$2==r{print $1}' <<<"$out")
	[ -n "$sha" ] || sha=$(awk -v r="refs/heads/$ref" '$2==r{print $1}' <<<"$out")
	if [ -z "$sha" ] && [[ $ref =~ ^[0-9a-f]{7,39}$ ]] && [[ $repo =~ ^https://github\.com/([^/]+)/([^/]+)$ ]]; then
		owner=${BASH_REMATCH[1]}; name=${BASH_REMATCH[2]%.git}
		sha=$(curl -fsSL --max-time 30 \
			${GIT_AUTH_TOKEN:+-H "Authorization: Bearer $GIT_AUTH_TOKEN"} \
			"https://api.github.com/repos/$owner/$name/commits/$ref" 2>/dev/null |
			python3 -c 'import json,sys; print(json.load(sys.stdin).get("sha",""))' 2>/dev/null || true)
	fi
	[[ $sha =~ ^[0-9a-f]{40}$ ]] || die "無法解析 ref：$ref（$repo）"
	echo "$sha"
}

# fetch_shallow <目錄> <repo> <commit>：只抓一個 commit，強制 checkout 並清掉所有修改
fetch_shallow() {
	local dir=$1 repo=$2 sha=$3
	if [ ! -d "$dir/.git" ]; then
		rm -rf "$dir"; mkdir -p "$dir"
		git -C "$dir" init -q
		git -C "$dir" remote add origin "$repo"
	else
		git -C "$dir" remote set-url origin "$repo"
	fi
	if ! git -C "$dir" cat-file -e "$sha^{commit}" 2>/dev/null; then
		# 網路偶爾失敗時先重抓一次；伺服器不接受用 commit 抓時才改抓完整分支
		if ! git -C "$dir" fetch -q --depth=1 origin "$sha" && ! { sleep 10; git -C "$dir" fetch -q --depth=1 origin "$sha"; }; then
			warn "無法直接抓 commit $sha，改抓完整分支"
			retry git -C "$dir" fetch -q origin '+refs/heads/*:refs/remotes/origin/*' '+refs/tags/*:refs/tags/*'
		fi
	fi
	git -C "$dir" checkout -q -f --detach "$sha"
	git -C "$dir" clean -q -ffdx
	git -C "$dir" reset -q --hard "$sha"
}

# fetch_full <目錄> <repo> [分支前綴]：完整歷史；有前綴時只抓「前綴*」分支並去掉前綴
# （例如 mirror/c1/main → origin/main）
fetch_full() {
	local dir=$1 repo=$2 prefix=${3:-}
	rm -rf "$dir"; mkdir -p "$dir"
	git -C "$dir" init -q
	git -C "$dir" remote add origin "$repo"
	# 之後元件 setup.sh 裡的 git pull 也只會碰到同一組分支
	git -C "$dir" config remote.origin.fetch "+refs/heads/$prefix*:refs/remotes/origin/*"
	retry git -C "$dir" fetch -q origin
	[ -n "$prefix" ] || retry git -C "$dir" fetch -q origin '+refs/tags/*:refs/tags/*'
}

# --------------------------------- 設定 ---------------------------------
# kmake <src> <out> [參數...]
kmake() {
	local src=$1 out=$2; shift 2
	make -C "$src" O="$out" ARCH=arm64 LLVM=1 LLVM_IAS=1 LOCALVERSION= "${KMAKE_TOOLS[@]}" "$@"
}

# gen_config <src> <out> [我們的 fragment...]：照 LOS kernel.mk 的方式產生 .config
gen_config() {
	local src=$1 out=$2 f; shift 2
	rm -rf "$out"; mkdir -p "$out"
	cp "$src/arch/arm64/configs/gki_defconfig" "$out/.config"
	kmake "$src" "$out" olddefconfig >/dev/null
	for f in "$src/arch/arm64/configs/vendor/sun_perf.config" \
		"$src/arch/arm64/configs/vendor/oplus/sun_perf.config" "$@"; do
		[ -f "$f" ] || die "找不到設定檔：$f"
		log "合併設定：${f#"$src"/}"
		# -m 模式下 merge_config.sh 寫入的是 $KCONFIG_CONFIG，所以明確指定成 $out/.config
		(cd "$out" && KCONFIG_CONFIG="$out/.config" "$src/scripts/kconfig/merge_config.sh" -m -O "$out" "$out/.config" "$f" >/dev/null)
		kmake "$src" "$out" olddefconfig >/dev/null
	done
}

cfg_val() { sed -n "s/^CONFIG_$2=//p" "$1/.config"; }

# ------------------------------- 版本鎖 -------------------------------
lock_get() { sed -nE "s/^$1=([0-9a-f]{40}).*/\1/p" "$LOCK_FILE" | head -n1; }

# ======================================================================
step "環境檢查"
need_tools
setup_git_auth
setup_shim
setup_clang
setup_wrappers
if [ -n "$CPU_FLAG" ]; then
	echo 'int x;' | "$CLANG_DIR/bin/clang" --target=aarch64-linux-gnu $CPU_FLAG -mgeneral-regs-only -Werror -x c -c - -o /dev/null ||
		die "編譯器不支援 $CPU_FLAG"
	log "CPU 調校：$CPU_FLAG"
fi
log "JOBS=$JOBS  KBUILD_BUILD_USER=$KBUILD_BUILD_USER  KBUILD_BUILD_HOST=$KBUILD_BUILD_HOST"

# ======================================================================
step "解析版本"
C1_MAIN_SHA=""
if [ "$USE_LOCK" = "1" ]; then
	[ -f "$LOCK_FILE" ] || die "找不到 $LOCK_FILE"
	KERNEL_SHA=$(lock_get base); MODULES_SHA=$(lock_get modules)
	C1_SHA=$(lock_get component1); C1_MAIN_SHA=$(lock_get component1_main)
	C2_SHA=$(lock_get component2); C3_SHA=$(lock_get component3)
	for v in KERNEL_SHA MODULES_SHA C1_SHA C1_MAIN_SHA C2_SHA C3_SHA; do
		[ -n "${!v}" ] || die "versions.lock 缺少 $v 對應的 commit"
	done
	# base 不在 LOS 官方 repo 時（例如自己合併的 LTS 分支），lock 會用 base_repo 記錄來源
	LOCK_BASE_REPO=$(sed -nE 's#^base_repo=(https://[^[:space:]]+)$#\1#p' "$LOCK_FILE" | head -n1)
	if [ -n "$LOCK_BASE_REPO" ]; then
		KERNEL_REPO=$LOCK_BASE_REPO
		log "versions.lock 指定內核來源：$KERNEL_REPO"
	fi
	grep -qE '^verified=yes' "$LOCK_FILE" || warn "versions.lock 標記為尚未實機確認（verified 不是 yes）"
	if [ -n "$LOCK_OPTS" ]; then
		log "versions.lock 編譯選項（取代手動選項）：$(printf '%s ' $LOCK_OPTS)"
	else
		warn "versions.lock 沒有記錄編譯選項，沿用手動選的選項"
	fi
	# AnyKernel3 也照 lock（舊的 lock 沒有這兩行時沿用 master / arm64-tools）
	ak3_lock=$(lock_get anykernel); ak3_tools_lock=$(lock_get anykernel_tools)
	[ -n "$ak3_lock" ] && AK3_REF=$ak3_lock
	[ -n "$ak3_tools_lock" ] && AK3_TOOLS_REF=$ak3_tools_lock
	KERNEL_REF="lock"; MODULES_REF="lock"; C1_REF="lock"; C2_REF="lock"; C3_REF="lock"
else
	KERNEL_SHA=$(resolve_ref "$KERNEL_REPO" "$KERNEL_REF")
	MODULES_SHA=$(resolve_ref "$MODULES_REPO" "$MODULES_REF")
	if [ "$COMPONENTS" = 1 ]; then
		C1_SHA=$(resolve_ref "$C1_REPO" "$C1_REF" "$C1_PREFIX")
		C2_SHA=$(resolve_ref "$C2_REPO" "$C2_REF" "$C2_PREFIX")
		C3_SHA=$(resolve_ref "$C3_REPO" "$C3_REF")
	else
		C1_REF=none; C2_REF=none; C3_REF=none; C1_SHA=none; C1_MAIN_SHA=none; C2_SHA=none; C3_SHA=none
	fi
fi
if [ -z "$KMI_BASE_REF" ]; then
	if [ "${KERNEL_REPO%.git}" = "$LOS_KERNEL_REPO" ]; then KMI_BASE_REF=$KERNEL_SHA; else KMI_BASE_REF=lineage-24.0; fi
fi
: "${KMI_BASE_MODULES_REF:=$MODULES_SHA}"
log "base       $KERNEL_REF  $KERNEL_SHA"
log "modules    $MODULES_REF  $MODULES_SHA"
log "component1 $C1_REF  $C1_SHA"
log "component2 $C2_REF  $C2_SHA"
log "component3 $C3_REF  $C3_SHA (啟用=$ENABLE_BBG)"

# ======================================================================
step "下載內核與 modules"
fetch_shallow "$KSRC" "$KERNEL_REPO" "$KERNEL_SHA"
fetch_shallow "$SRC/sm8750-modules" "$MODULES_REPO" "$MODULES_SHA"
KVER=$(make -s -C "$KSRC" kernelversion | tail -n1)
[[ $KVER =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "讀不到內核版本：$KVER"
log "內核版本：$KVER"
# 確認 sm8750-modules 的符號連結都接得上
broken=$(cd "$KSRC" && find . -path ./.git -prune -o -xtype l -print 2>/dev/null || true)
log "斷掉的符號連結數：$(printf '%s' "$broken" | grep -c . || true)"
[ -z "$broken" ] || printf '%s\n' "$broken" | while read -r l; do log "  $l -> $(readlink "$KSRC/$l")"; done

# 用還沒改過的樹產生原版 .config，之後拿來比對設定差異
gen_config "$KSRC" "$STOCK_OUT"

# ======================================================================
if [ "$COMPONENTS" = 1 ]; then
step "component1：下載並檢查 UAPI"
fetch_full "$KSRC/KernelSU" "$C1_REPO" "$C1_PREFIX"
git -C "$KSRC/KernelSU" checkout -q --detach "$C1_SHA"
if [ -z "$C1_MAIN_SHA" ]; then
	C1_MAIN_SHA=$(git -C "$KSRC/KernelSU" rev-parse "origin/$C1_MAIN_BRANCH")
fi
git -C "$KSRC/KernelSU" branch -f "$C1_MAIN_BRANCH" "$C1_MAIN_SHA"
C1_UAPI=$(c1_uapi_version "$KSRC/KernelSU" HEAD)
[ -n "$C1_UAPI" ] || die "讀不到 component1 的 UAPI 版本"
log "component1 UAPI=$C1_UAPI，管理器 UAPI=$MANAGER_UAPI"
[ "$C1_UAPI" = "$MANAGER_UAPI" ] || die "UAPI 版本不符：內核端 $C1_UAPI ≠ 管理器 $MANAGER_UAPI。請先確認管理器版本，或改用其他 component1 ref。"
c1_has_susfs "$KSRC/KernelSU" HEAD || die "component1 的 kernel/Kconfig 沒有 KSU_SUSFS 選項（不是有整合 component2 的版本）"
if formula=$(c1_version_formula "$KSRC/KernelSU" HEAD); then
	read -r vb vs vo <<<"$formula"
	C1_MAIN_COUNT=$(git -C "$KSRC/KernelSU" rev-list --count "$C1_MAIN_BRANCH")
	C1_EXPECT_VERSION=$(c1_calc_version "$vb" "$vs" "$vo" "$C1_MAIN_COUNT")
	log "預期版本號：$vb $vs $vo + main commit 數 $C1_MAIN_COUNT = $C1_EXPECT_VERSION"
else
	C1_EXPECT_VERSION=""
	warn "讀不到 component1 的版本號公式"
fi

step "component1：整合"
# setup.sh 裡的 git pull 在 detached HEAD 下會失敗，屬正常；之後會 checkout 指定的 commit
if [[ ! $C1_REF =~ ^[0-9a-f]{7,40}$ ]] && [ "$C1_REF" != lock ]; then export KSU_BUILD_REF="$C1_REF"; fi
(cd "$KSRC" && sh KernelSU/kernel/setup.sh "$C1_SHA")
[ "$(git -C "$KSRC/KernelSU" rev-parse HEAD)" = "$C1_SHA" ] || die "component1 的 checkout 被 setup.sh 改掉了"
git -C "$KSRC/KernelSU" branch -f "$C1_MAIN_BRANCH" "$C1_MAIN_SHA" 2>/dev/null || true

# 上游 bug（57f6030c 起）：kbuild-config/compat.mk 用 security.h 有沒有 "struct selinux_state " 判斷 avc_has_perm()
# 要不要帶 &selinux_state，但 6.4+ 拿掉了這個參數、結構本身還在 → 6.6 被誤判，supercall/perm.c 編譯失敗。
# 改成直接看 avc.h 的 avc_has_perm() 原型。這個旗標的其他用途都另外限定 < 6.4，不受影響。上游修好後自動略過。
C1_COMPAT_MK="$KSRC/KernelSU/kernel/kbuild-config/compat.mk"
C1_BAD_PROBE='grep -q "struct selinux_state " $(srctree)/security/selinux/include/security.h'
if [ -f "$C1_COMPAT_MK" ] && grep -qF "$C1_BAD_PROBE" "$C1_COMPAT_MK"; then
	if grep -q 'avc_has_perm(struct selinux_state' "$KSRC/security/selinux/include/avc.h"; then
		log "component1 compat.mk：這棵樹的 avc_has_perm() 仍帶 selinux_state，判斷結果正確，不修改"
	else
		sed -i 's#grep -q "struct selinux_state " $(srctree)/security/selinux/include/security.h#grep -q "avc_has_perm.struct selinux_state" $(srctree)/security/selinux/include/avc.h#' "$C1_COMPAT_MK"
		grep -qF "$C1_BAD_PROBE" "$C1_COMPAT_MK" && die "修正 component1 compat.mk 失敗"
		ok "已修正 component1 compat.mk 的 selinux_state 判斷（改看 avc_has_perm 原型）"
	fi
fi

# ======================================================================
step "component2：整合"
fetch_shallow "$WORK/c2" "$C2_REPO" "$C2_SHA"
C2_PATCH=$(ls "$WORK/c2/kernel_patches/"50_add_susfs_in_gki-android15-6.6.patch 2>/dev/null || true)
[ -n "$C2_PATCH" ] || die "找不到 component2 的 50_ 補丁"
cp -r "$WORK/c2/kernel_patches/fs/." "$KSRC/fs/"
cp -r "$WORK/c2/kernel_patches/include/linux/." "$KSRC/include/linux/"
if (cd "$KSRC" && git apply --check "$C2_PATCH" 2>/dev/null); then
	(cd "$KSRC" && git apply "$C2_PATCH")
	ok "git apply 成功"
else
	warn "git apply 失敗，改用 patch -p1 -F3"
	if ! (cd "$KSRC" && patch -p1 -F3 --no-backup-if-mismatch < "$C2_PATCH"); then
		(cd "$KSRC" && find . -name '*.rej' -not -path './.git/*' -print -exec cat {} \;)
		die "component2 補丁套不上，請看上面的 .rej"
	fi
	ok "patch -p1 -F3 成功（有 fuzz，請人工確認）"
fi
C2_VERSION=$(sed -nE 's/^#define SUSFS_VERSION "([^"]+)".*/\1/p' "$KSRC/include/linux/susfs.h" | head -n1)
log "component2 版本：$C2_VERSION"

step "component2：補上關閉 log 時缺少的巨集"
if [ "$(grep -c 'define SUSFS_LOGI_RL' "$KSRC/fs/susfs.c")" -ge 2 ]; then
	ok "上游已修正，略過"
elif grep -qE '^#define SUSFS_LOGE\(fmt, \.\.\.\)[[:space:]]*$' "$KSRC/fs/susfs.c"; then
	sed -i -E '/^#define SUSFS_LOGE\(fmt, \.\.\.\)[[:space:]]*$/a #define SUSFS_LOGI_RL(fmt, ...)\n#define SUSFS_LOGE_RL(fmt, ...)' "$KSRC/fs/susfs.c"
	[ "$(grep -c 'define SUSFS_LOGI_RL' "$KSRC/fs/susfs.c")" -ge 2 ] || die "補巨集失敗"
	ok "已補上 SUSFS_LOGI_RL / SUSFS_LOGE_RL 空巨集"
else
	die "fs/susfs.c 的 log 巨集結構和預期不同，請人工確認"
fi

# ======================================================================
if [ "$ENABLE_BBG" = "1" ]; then
	step "component3：整合"
	fetch_full "$KSRC/Baseband-guard" "$C3_REPO"
	git -C "$KSRC/Baseband-guard" checkout -q --detach "$C3_SHA"
	(cd "$KSRC" && sh Baseband-guard/setup.sh "$C3_SHA")
	[ "$(git -C "$KSRC/Baseband-guard" rev-parse HEAD)" = "$C3_SHA" ] || die "component3 的 checkout 被 setup.sh 改掉了"
fi
else
	step "純內核模式：不整合三個元件"
	C1_EXPECT_VERSION=""; C2_VERSION=""
fi

# ======================================================================
step "刪除 protected exports 清單"
n=$(ls "$KSRC"/android/abi_gki_protected_exports_* 2>/dev/null | wc -l)
rm -f "$KSRC"/android/abi_gki_protected_exports_*
ok "已刪除 $n 個檔案"

step "修改 setlocalversion"
if grep -q "printf '%s' -dirty" "$KSRC/scripts/setlocalversion"; then
	sed -i "s/printf '%s' -dirty/printf '%s' ''/" "$KSRC/scripts/setlocalversion"
	ok "已移除 -dirty"
else
	warn "setlocalversion 裡沒有 -dirty 那行，略過"
fi

# ======================================================================
if [ "$ENABLE_BBRV3" = "1" ]; then
	step "BBRv3：套用補丁"
	for p in "$ROOT"/patches/bbrv3/*.patch; do
		(cd "$KSRC" && git apply --check "$p") || die "BBRv3 補丁套不上：$(basename "$p")"
		(cd "$KSRC" && git apply "$p")
		ok "已套用 $(basename "$p")"
	done
	[ -f "$KSRC/net/ipv4/tcp_bbr3.c" ] || die "套完補丁沒有 net/ipv4/tcp_bbr3.c"
fi

# 省電補丁：各自獨立、預設不加；實機一次只開一個比較耗電
POWER_APPLIED=""
if [ -n "${POWER_PATCHES//[ ,]/}" ]; then
	step "省電補丁"
	for name in ${POWER_PATCHES//,/ }; do
		case "$name" in
		s2idle) f=avoid_extra_s2idle_wake_attempts ;;   # 同一次休眠只喚醒 s2idle 一次
		alarmtimer) f=minimise_wakeup_time ;;           # 鬧鐘快到時只保持喚醒到鬧鐘觸發（原本固定 2 秒）
		minfreq_limit) f=scaling_min_freq_limit ;;      # 新增 scaling_min_freq_limit（預設不限制，要寫入數值才有作用）
		cache_hot_buddy) f=disable_cache_hot_buddy ;;   # 排程功能 CACHE_HOT_BUDDY 預設關
		*) die "不認得的省電補丁：$name（可用：s2idle、alarmtimer、minfreq_limit、cache_hot_buddy）" ;;
		esac
		case ",$POWER_APPLIED," in *",$name,"*) continue ;; esac
		p="$ROOT/patches/power/$f.patch"
		(cd "$KSRC" && git apply --check "$p") || die "省電補丁套不上：$f.patch"
		(cd "$KSRC" && git apply "$p")
		ok "已套用 $f.patch"
		POWER_APPLIED="${POWER_APPLIED:+$POWER_APPLIED,}$name"
	done
fi

# ======================================================================
step "產生 .config"
if [ "$COMPONENTS" = 1 ]; then
	FRAGS=("$ROOT/configs/op13.config")
else
	grep -vE '^(# )?CONFIG_(KSU|KPM)' "$ROOT/configs/op13.config" > "$WORK/op13-pure.config"
	FRAGS=("$WORK/op13-pure.config")
fi
[ "$ENABLE_BBG" = "1" ] && FRAGS+=("$ROOT/configs/bbg.config")
[ "$COMPONENTS" = 1 ] && [ "$ENABLE_KPM" = "1" ] && FRAGS+=("$ROOT/configs/kpm.config")
[ "$ENABLE_NET_EXTRAS" = "1" ] && FRAGS+=("$ROOT/configs/net-extras.config")
# 開機參數：在原版 CONFIG_CMDLINE 後面追加（EXTEND 模式，bootloader 的參數還會接在後面）
CMDLINE_EXTRA=""
[ "$ENABLE_RCU_LAZY" = "1" ] && CMDLINE_EXTRA+=" rcu_nocbs=all rcutree.enable_rcu_lazy=1"
[ "$ENABLE_WQ_POWER_EFFICIENT" = "1" ] && CMDLINE_EXTRA+=" workqueue.power_efficient=1"
if [ -n "$CMDLINE_EXTRA" ]; then
	stock_cmdline=$(cfg_val "$STOCK_OUT" CMDLINE); stock_cmdline=${stock_cmdline#\"}; stock_cmdline=${stock_cmdline%\"}
	echo "CONFIG_CMDLINE=\"$stock_cmdline$CMDLINE_EXTRA\"" > "$WORK/cmdline.config"
	FRAGS+=("$WORK/cmdline.config")
	log "開機參數追加：$CMDLINE_EXTRA"
fi
[ "$ENABLE_BBRV3" = "1" ] && FRAGS+=("$ROOT/configs/bbrv3.config")
gen_config "$KSRC" "$KOUT" "${FRAGS[@]}"

step "驗證關鍵選項"
fail=0
want() { # want <選項> <期望值>
	local got
	got=$(cfg_val "$KOUT" "$1")
	if [ "$got" = "$2" ]; then ok "CONFIG_$1=$got"; else warn "CONFIG_$1 期望 $2，實際「${got:-未設定}」"; fail=1; fi
}
unset_ok() { # unset_ok <選項>：必須是未設定
	local got
	got=$(cfg_val "$KOUT" "$1")
	if [ -z "$got" ]; then ok "CONFIG_$1 未設定"; else warn "CONFIG_$1 應為未設定，實際 $got"; fail=1; fi
}
want LTO_CLANG_THIN y
unset_ok LTO_NONE
want AUTOFDO_CLANG y
if [ "$COMPONENTS" = 1 ]; then
	want KSU y
	want KSU_SUSFS y
	unset_ok KSU_SUSFS_ENABLE_LOG
	if [ "$ENABLE_KPM" = "1" ]; then want KPM y; want KALLSYMS_ALL y; else unset_ok KPM; fi
else
	unset_ok KSU
fi
want HZ 250
if [ "$ENABLE_NET_EXTRAS" = "1" ]; then
	want NET_SCH_CAKE y
	want NETFILTER_XT_TARGET_HL y
fi
if [ -n "$CMDLINE_EXTRA" ]; then
	for a in $CMDLINE_EXTRA; do
		case "$(cfg_val "$KOUT" CMDLINE)" in *"$a"*) ok "CONFIG_CMDLINE 含 $a" ;; *) warn "CONFIG_CMDLINE 沒有 $a"; fail=1 ;; esac
	done
fi
want CFI_CLANG y
want MODVERSIONS y
if [ "$ENABLE_BBRV3" = "1" ]; then
	want TCP_CONG_BBR3 y
	want DEFAULT_TCP_CONG '"bbr3"'
	want TCP_CONG_BBR y
else
	want DEFAULT_TCP_CONG '"bbr"'
fi
want LOCALVERSION '"-minatooplus13"'
unset_ok LOCALVERSION_AUTO
want DEBUG_INFO_BTF y
if [ "$ENABLE_BBG" = "1" ]; then
	want BBG y
	unset_ok BBG_BLOCK_BOOT
	unset_ok BBG_BLOCK_RECOVERY
	lsm=$(cfg_val "$KOUT" LSM)
	case "$lsm" in
		*baseband_guard\") ok "CONFIG_LSM 結尾是 baseband_guard" ;;
		*) warn "CONFIG_LSM 不含 baseband_guard：$lsm"; fail=1 ;;
	esac
fi
# 除錯選項必須和原版一致（關掉會改結構體、破壞 KMI）
for o in SCHED_DEBUG SCHEDSTATS PAGE_OWNER SLUB_DEBUG KFENCE KASAN_HW_TAGS DEBUG_FS; do
	want "$o" "$(cfg_val "$STOCK_OUT" "$o")"
done
[ "$fail" = 0 ] || die "有選項沒有生效"

step "比對設定差異（和原版）"
python3 - "$STOCK_OUT/.config" "$KOUT/.config" "$REPORT/config-diff.txt" <<'PY'
import re, sys
def load(p):
    d = {}
    for line in open(p, encoding="utf-8", errors="replace"):
        m = re.match(r"^CONFIG_([A-Za-z0-9_]+)=(.*)$", line)
        if m: d[m.group(1)] = m.group(2)
        m = re.match(r"^# CONFIG_([A-Za-z0-9_]+) is not set$", line)
        if m: d[m.group(1)] = "n"
    return d
a, b = load(sys.argv[1]), load(sys.argv[2])
# 允許變動的選項：元件本身、LTO/AutoFDO、版本字串、TCP 預設、tmpfs xattr、cmdline（開機參數追加）、選用功能
# MODULE_SCMVERSION 依賴 LOCALVERSION_AUTO：只影響編模組時的 modinfo，struct module 的 scmversion 欄位是無條件存在的
allow = re.compile(r"^(KSU(_.*)?|KPM|BBG(_.*)?|LSM|LTO(_.*)?|HAS_LTO_CLANG|AUTOFDO_CLANG|"
                   r"LOCALVERSION|LOCALVERSION_AUTO|MODULE_SCMVERSION|DEFAULT_BBR|DEFAULT_BBR3|TCP_CONG_BBR3|DEFAULT_CUBIC|DEFAULT_TCP_CONG|"
                   r"TMPFS_XATTR|TMPFS_POSIX_ACL|CMDLINE|NET_SCH_CAKE|NETFILTER_XT_TARGET_HL|IP_NF_TARGET_TTL|IP6_NF_TARGET_HL)$")
lines, bad = [], []
for k in sorted(set(a) | set(b)):
    va, vb = a.get(k, "n"), b.get(k, "n")
    if va == vb: continue
    tag = "ok " if allow.match(k) else "BAD"
    lines.append(f"{tag} CONFIG_{k}: {va} -> {vb}")
    if tag == "BAD": bad.append(k)
open(sys.argv[3], "w", encoding="utf-8").write("\n".join(lines) + "\n")
print("\n".join(lines))
if bad:
    print("[x] 有預期外的設定變動：" + " ".join(bad), file=sys.stderr)
    sys.exit(1)
PY
ok "設定差異都在允許範圍內"

# ======================================================================
step "編譯 Image"
AFDO="$KSRC/android/gki/aarch64/afdo/kernel.afdo"
[ -f "$AFDO" ] || die "找不到 AutoFDO profile：$AFDO"
SECONDS=0
KCF=()
[ -n "$CPU_FLAG" ] && KCF=(KCFLAGS="$CPU_FLAG")
# AutoFDO profile 的內容也算進 ccache 的雜湊（profile 換了就不會拿到舊的物件檔）
export CCACHE_EXTRAFILES="$AFDO"
kmake "$KSRC" "$KOUT" -j"$JOBS" CLANG_AUTOFDO_PROFILE="$AFDO" "${KCF[@]}" Image
log "編譯耗時 $((SECONDS / 60)) 分 $((SECONDS % 60)) 秒"
if [ "$USE_CCACHE" = 1 ]; then
	ccache_stat() { ccache --print-stats 2>/dev/null | awk -v k="$1" '$1==k{print $2}' || true; }
	cc_dh=$(ccache_stat direct_cache_hit); cc_ph=$(ccache_stat preprocessed_cache_hit); cc_miss=$(ccache_stat cache_miss)
	cc_miss=${cc_miss:-0}
	log "ccache：命中 $(( ${cc_dh:-0} + ${cc_ph:-0} ))、未命中 $cc_miss，快取 $(du -sh "$CCACHE_DIR" | cut -f1)"
	# workflow 看未命中數決定要不要存新的快取
	printf 'CCACHE_MISS=%s\n' "$cc_miss" > "$OUT_DIR/ccache.env"
fi
IMAGE="$KOUT/arch/arm64/boot/Image"
[ -f "$IMAGE" ] || die "沒有產生 Image"
log "Image 大小：$(du -h "$IMAGE" | cut -f1)"

step "檢查編譯紀錄"
if [ "$COMPONENTS" = 1 ]; then
c1_ver=$(sed -nE 's/^-- SukiSU(-Nova)? version: ([0-9]+).*/\2/p' "$LOG" | tail -n1)
[ -n "$c1_ver" ] || die "編譯紀錄裡找不到 component1 版本號"
case "$c1_ver" in 13000|30000) die "component1 版本號是 $c1_ver（退回預設值，代表讀不到 commit 數）" ;; esac
log "component1 版本號：$c1_ver"
if [ -n "$C1_EXPECT_VERSION" ] && [ "$c1_ver" != "$C1_EXPECT_VERSION" ]; then
	warn "component1 版本號 $c1_ver 和預期的 $C1_EXPECT_VERSION 不同"
fi
grep -q 'using SUSFS_INLINE_HOOK' "$LOG" || die "編譯紀錄沒有 using SUSFS_INLINE_HOOK"
ok "hook 模式：SUSFS_INLINE_HOOK"
c2_log=$(sed -nE 's/^-- SUSFS_VERSION: (.+)$/\1/p' "$LOG" | tail -n1)
[ -n "$c2_log" ] || die "編譯紀錄沒有 SUSFS_VERSION"
log "component2 版本（編譯紀錄）：$c2_log"
if [ "$ENABLE_BBG" = "1" ]; then
	grep -q 'Baseband_guard was found in CONFIG_LSM' "$LOG" || die "編譯紀錄沒有 Baseband_guard was found in CONFIG_LSM"
	ok "component3 已在 CONFIG_LSM 中啟用"
fi
else
	log "純內核模式：略過元件的編譯紀錄檢查"
fi

step "確認 ThinLTO 與 AutoFDO 有套用"
probe="$KOUT/kernel/sched/.core.o.cmd"
[ -f "$probe" ] || die "找不到 $probe"
grep -q -- '-flto=thin' "$probe" || die "$probe 沒有 -flto=thin"
grep -q -- '-fprofile-sample-use=' "$probe" || die "$probe 沒有 -fprofile-sample-use"
if [ -n "$CPU_FLAG" ]; then
	grep -q -- "$CPU_FLAG" "$probe" || die "$probe 沒有 $CPU_FLAG"
	ok "含 $CPU_FLAG 的 .o.cmd：$(find "$KOUT" -name '*.o.cmd' -exec grep -l -- "$CPU_FLAG" {} + | wc -l) 個"
fi
n_lto=$(find "$KOUT" -name '*.o.cmd' -exec grep -l -- '-flto=thin' {} + | wc -l)
n_fdo=$(find "$KOUT" -name '*.o.cmd' -exec grep -l -- '-fprofile-sample-use=' {} + | wc -l)
ok "含 -flto=thin 的 .o.cmd：$n_lto 個；含 -fprofile-sample-use 的：$n_fdo 個"

step "確認版本字串"
KRELEASE=$(kmake "$KSRC" "$KOUT" -s kernelrelease | tail -n1)
LINUX_VERSION=$(grep -aoE "Linux version ${KVER//./\\.}[^ ]* \([^)]*\) \(.*" "$IMAGE" | head -n1 | tr -d '\000')
[ -n "$LINUX_VERSION" ] || die "Image 裡找不到 Linux version 字串"
log "$LINUX_VERSION"
img_release=$(printf '%s' "$LINUX_VERSION" | awk '{print $3}')
img_userhost=$(printf '%s' "$LINUX_VERSION" | sed -nE 's/^Linux version [^ ]+ \(([^)]*)\).*/\1/p')
[ "$KRELEASE" = "${KVER}-${NAME}" ] || die "kernelrelease 是 $KRELEASE，不是 ${KVER}-${NAME}"
[ "$img_release" = "${KVER}-${NAME}" ] || die "Image 裡的 uname 是 $img_release，不是 ${KVER}-${NAME}"
[ "$img_userhost" = "${KBUILD_BUILD_USER}@${KBUILD_BUILD_HOST}" ] || die "Image 裡的 user@host 是 $img_userhost"
ok "uname -r = $img_release"

# ======================================================================
KMI_RESULT="skipped"
KMI_BASE_STATE=skipped
# 結構體佈局比對：嚴格（不一致就失敗）與只報告的結構
LAYOUT_STRICT=(sock sk_buff inet_connection_sock tcp_sock tcp_skb_cb tcp_congestion_ops inet_sock tcp_request_sock)
LAYOUT_SOFT=(rate_sample tcp_bbr_info)
if [ "$KMI_CHECK" = "1" ]; then
	step "KMI 比對：原版內核"
	KMI_BASE_SHA=$(resolve_ref "$KMI_BASE_REPO" "$KMI_BASE_REF")
	KMI_MOD_SHA=$(resolve_ref "$KMI_BASE_MODULES_REPO" "$KMI_BASE_MODULES_REF")
	log "原版內核 $KMI_BASE_REF  $KMI_BASE_SHA"
	log "原版 modules $KMI_MOD_SHA"
	# 原版的比對資料只取決於：原版與 modules 的 commit、編譯器、pahole、產生設定與編譯的方式、要比對的結構。
	# 這些都一樣時直接用快取（每晚的原版通常沒變，省掉約 28 分鐘）
	kmi_recipe=$({ declare -f gen_config kmake; cat "$ROOT/scripts/layout_check.py"; echo "${LAYOUT_STRICT[*]} | ${LAYOUT_SOFT[*]}"; } | sha256sum | cut -c1-12)
	KMI_BASE_KEY=$(printf '%s-%s-%s-%s-%s' "${KMI_BASE_SHA:0:12}" "${KMI_MOD_SHA:0:12}" "$CLANG_EXPECT" "$(pahole --version)" "$kmi_recipe" | tr -c 'A-Za-z0-9._-' '_')
	# 每組原版各放一個子目錄（快取裡最多留 3 組），換 KMI_BASE_REF 再換回來也不用重編
	KMI_BASE_DIR="$KMI_CACHE_DIR/$KMI_BASE_KEY"
	KMI_BASE_SYMVERS="$KMI_BASE_DIR/vmlinux.symvers"
	KMI_BASE_LAYOUT="$KMI_BASE_DIR/layout.json"
	if [ -s "$KMI_BASE_SYMVERS" ] && [ -s "$KMI_BASE_LAYOUT" ]; then
		ok "原版比對資料用快取（$KMI_BASE_KEY），不重編原版"
		KMI_BASE_STATE=cache
	else
		log "快取裡沒有這組原版（$KMI_BASE_KEY），重新編譯"
		fetch_shallow "$KMI_KSRC" "$KMI_BASE_REPO" "$KMI_BASE_SHA"
		fetch_shallow "$KMI_SRC/sm8750-modules" "$KMI_BASE_MODULES_REPO" "$KMI_MOD_SHA"
		gen_config "$KMI_KSRC" "$KMI_OUT"
		SECONDS=0
		# 原版不進 ccache（設定不同、很少重編，只會占掉主要內核的快取空間）
		(export CCACHE_DISABLE=1; kmake "$KMI_KSRC" "$KMI_OUT" -j"$JOBS" Image)
		log "原版編譯耗時 $((SECONDS / 60)) 分 $((SECONDS % 60)) 秒"
		[ -f "$KMI_OUT/vmlinux.symvers" ] || die "找不到 $KMI_OUT/vmlinux.symvers"
		# 先寫到暫存目錄，兩個檔都產生成功才改名（中途失敗不會留下不完整的快取）
		rm -rf "$KMI_BASE_DIR" "$KMI_BASE_DIR.tmp"; mkdir -p "$KMI_BASE_DIR.tmp"
		cp "$KMI_OUT/vmlinux.symvers" "$KMI_BASE_DIR.tmp/vmlinux.symvers"
		python3 "$ROOT/scripts/layout_check.py" dump "$KMI_OUT/vmlinux" "$KMI_BASE_DIR.tmp/layout.json" "${LAYOUT_STRICT[@]}" "${LAYOUT_SOFT[@]}"
		mv "$KMI_BASE_DIR.tmp" "$KMI_BASE_DIR"
		# 只留最新的 3 組
		find "$KMI_CACHE_DIR" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\n' | sort -rn | tail -n +4 | cut -d' ' -f2- |
			while IFS= read -r old; do rm -rf "$old"; done
		KMI_BASE_STATE=built
	fi
	# workflow 看這個檔決定要不要把新的原版資料存進快取（後面的步驟失敗也照存）
	printf 'KMI_BASE_STATE=%s\nKMI_BASE_KEY=%s\n' "$KMI_BASE_STATE" "$KMI_BASE_KEY" > "$OUT_DIR/kmi-base.env"

	step "KMI 比對：vmlinux.symvers"
	[ -f "$KOUT/vmlinux.symvers" ] || die "找不到 $KOUT/vmlinux.symvers"
	python3 - "$KMI_BASE_SYMVERS" "$KOUT/vmlinux.symvers" "$REPORT" "$KMI_VERIFIED" <<'PY'
import os, re, sys
def load(p):
    d = {}
    for line in open(p, encoding="utf-8"):
        f = line.rstrip("\n").split("\t")
        if len(f) >= 4:
            d[f[1]] = (f[0], f[3], f[4] if len(f) > 4 else "")
    return d
base, ours, rep = load(sys.argv[1]), load(sys.argv[2]), sys.argv[3]
verified = set()
if len(sys.argv) > 4 and os.path.isfile(sys.argv[4]):
    for line in open(sys.argv[4], encoding="utf-8"):
        line = line.strip()
        if line and not line.startswith(("#", "[")):
            verified.add(line)
changed = sorted(s for s in base if s in ours and base[s] != ours[s])
missing = sorted(s for s in base if s not in ours)
added = sorted(s for s in ours if s not in base)
with open(os.path.join(rep, "kmi-crc-changed.txt"), "w") as fp:
    for s in changed:
        fp.write(f"{s}\t{base[s][0]} {base[s][1]} {base[s][2]}\t->\t{ours[s][0]} {ours[s][1]} {ours[s][2]}\n")
with open(os.path.join(rep, "kmi-missing.txt"), "w") as fp:
    fp.writelines(f"{s}\n" for s in missing)
with open(os.path.join(rep, "kmi-added.txt"), "w") as fp:
    fp.writelines(f"{s}\t{ours[s][0]}\n" for s in added)
unexpected = [s for s in added if not s.startswith("sukisu_") and s not in verified]
bad_changed = [s for s in changed if s not in verified]
bad_missing = [s for s in missing if s not in verified]
n_ver = len(changed) - len(bad_changed) + len(missing) - len(bad_missing) + len([s for s in added if s in verified])
summary = (f"base_symbols={len(base)} ours_symbols={len(ours)} same={len(base)-len(changed)-len(missing)} "
           f"crc_changed={len(changed)} missing={len(missing)} added={len(added)} added_unexpected={len(unexpected)} "
           f"verified_unused={n_ver} crc_changed_unverified={len(bad_changed)} missing_unverified={len(bad_missing)}")
open(os.path.join(rep, "kmi-summary.txt"), "w").write(summary + "\n")
print(summary)
for s in bad_changed: print("  CRC 變動（未驗證）：" + s)
for s in bad_missing: print("  缺少（未驗證）：" + s)
for s in unexpected: print("  新增（未驗證）：" + s)
if n_ver:
    print(f"  已驗證清單放行 {n_ver} 個（手機上的模組都沒有引用，見 configs/kmi-verified.txt）")
for s in added:
    if s.startswith("sukisu_"): print("  新增：" + s)
if bad_changed or bad_missing:
    print("[x] KMI 不一致：有不在已驗證清單裡的符號 CRC 變動或不見了", file=sys.stderr); sys.exit(1)
if unexpected:
    print("[x] 有預期外的新增符號：" + " ".join(unexpected), file=sys.stderr); sys.exit(1)
PY
	KMI_RESULT="pass $(cat "$REPORT/kmi-summary.txt")"

	step "KMI 比對：結構體佈局（BTF）"
	# 模組直接存取欄位時 CRC 不一定會變；確認常被模組存取的網路結構，每個原版欄位都還在原位
	if python3 "$ROOT/scripts/layout_check.py" "$KMI_BASE_LAYOUT" "$KOUT/vmlinux" "$REPORT/layout-check.txt" \
		"${LAYOUT_STRICT[@]}" -- "${LAYOUT_SOFT[@]}"; then
		ok "結構體佈局一致"
		LAYOUT_RESULT=pass
	else
		# 嚴格清單裡的結構有欄位移位 = 手機上的模組會讀錯欄位，不管是哪個改動造成的都不能出貨
		# （只在報告清單的結構有差異時不會走到這裡）
		hint=""
		if [ "$ENABLE_BBRV3" = "1" ]; then hint="；有開 BBRv3，先檢查 patches/bbrv3"; fi
		die "結構體佈局和原版不同（見 layout-check.txt$hint）"
	fi
	grep -q 'verified_unused=0 ' "$REPORT/kmi-summary.txt" || warn "KMI 有變動，但都在已驗證清單內（手機模組未引用）"
	ok "KMI 一致"
fi

# ======================================================================
step "打包"
STAMP=$(TZ="$BUILD_TZ" date +%Y%m%d-%H%M)
FULL="${NAME}-${KVER}-${STAMP}"
AK3_SHA=$(resolve_ref "$AK3_REPO" "$AK3_REF")
fetch_shallow "$WORK/ak3" "$AK3_REPO" "$AK3_SHA"
log "AnyKernel3：$AK3_REF $AK3_SHA"
PKG="$WORK/pkg"
rm -rf "$PKG"; mkdir -p "$PKG"
cp -r "$WORK/ak3/tools" "$WORK/ak3/META-INF" "$WORK/ak3/LICENSE" "$PKG/"
AK3_TOOLS_SHA=$(resolve_ref "$AK3_REPO" "$AK3_TOOLS_REF")
fetch_shallow "$WORK/ak3-tools" "$AK3_REPO" "$AK3_TOOLS_SHA"
log "AnyKernel3 工具：$AK3_TOOLS_REF $AK3_TOOLS_SHA"
for f in "$WORK/ak3-tools"/*; do
	[ -f "$f" ] || continue
	cp -f "$f" "$PKG/tools/$(basename "$f")"
done
# 每個執行檔都必須是 64 位元 AArch64（ELF class 2、machine 0xb7）
for f in "$PKG"/tools/*; do
	[ "$(head -c4 "$f" | od -An -c | tr -d ' ')" = '177ELF' ] || continue
	cls=$(od -An -tu1 -j4 -N1 "$f" | tr -d ' ')
	mach=$(od -An -tu2 -j18 -N2 --endian=little "$f" | tr -d ' ')
	[ "$cls" = 2 ] && [ "$mach" = 183 ] || die "tools/$(basename "$f") 不是 64 位元 AArch64（class=$cls machine=$mach）"
done
ok "刷機包工具都是 64 位元 AArch64"
sed "s/@KVER@/$KVER/" "$ROOT/anykernel/anykernel.sh" > "$PKG/anykernel.sh"
cp "$IMAGE" "$PKG/Image"
# 只寫 boot：確認打包內容沒有其他分區的映像
for f in dtbo.img dtb vendor_dlkm.img system_dlkm.img ramdisk; do
	[ ! -e "$PKG/$f" ] || die "刷機包裡不能有 $f"
done
grep -qE '^BLOCK=boot;' "$PKG/anykernel.sh" || die "anykernel.sh 的 BLOCK 不是 boot"
grep -qE '^[[:space:]]*(write_boot|flash_generic|flash_dtbo)' "$PKG/anykernel.sh" && die "anykernel.sh 不能呼叫 write_boot / flash_generic"
ZIP="$OUT_DIR/$FULL.zip"
(cd "$PKG" && zip -qr9 -X "$ZIP" .)
cp "$KOUT/.config" "$OUT_DIR/$FULL.config"

KSTRING=$(sed -n 's/^kernel.string=//p' "$PKG/anykernel.sh")
cat > "$OUT_DIR/$FULL.txt" <<EOF
# $NAME 版本資訊
release=${KVER}-${NAME}
build=$STAMP
kernel_string=$KSTRING
base_ref=$KERNEL_REF
base=$KERNEL_SHA
modules_ref=$MODULES_REF
modules=$MODULES_SHA
component1_ref=$C1_REF
component1=$C1_SHA
component1_main=$C1_MAIN_SHA
component2_ref=$C2_REF
component2=$C2_SHA
component3_ref=$C3_REF
component3=$C3_SHA
component3_enabled=$ENABLE_BBG
rcu_lazy=$ENABLE_RCU_LAZY
bbrv3=$ENABLE_BBRV3
cpu_flag=${CPU_FLAG:-none}
kpm=$ENABLE_KPM
net_extras=$ENABLE_NET_EXTRAS
wq_power_efficient=$ENABLE_WQ_POWER_EFFICIENT
power_patches=${POWER_APPLIED:-none}
compiler=$CLANG_EXPECT
layout=${LAYOUT_RESULT:-skip}
anykernel=$AK3_SHA
anykernel_tools=$AK3_TOOLS_SHA
kmi=$KMI_RESULT
kmi_base=$KMI_BASE_STATE
linux_version=$LINUX_VERSION
EOF

step "命名檢查"
nfail=0
check_neutral "uname -r（$img_release）" "$img_release" || nfail=1
check_neutral "user@host（$img_userhost）" "$img_userhost" || nfail=1
check_neutral "刷機包檔名（$(basename "$ZIP")）" "$(basename "$ZIP")" || nfail=1
check_neutral ".config 檔名" "$FULL.config" || nfail=1
check_neutral "kernel.string（$KSTRING）" "$KSTRING" || nfail=1
check_neutral "版本資訊 txt 內容" "$(cat "$OUT_DIR/$FULL.txt")" || nfail=1
check_neutral "artifact / release 名稱（$FULL）" "$FULL" || nfail=1
if unzip -Z1 "$ZIP" | grep -iE 'readme|nova|susfs|sukisu|kernelsu|ksu|baseband'; then
	warn "刷機包裡有 README 或帶元件名稱的檔案（如上）"; nfail=1
else
	ok "刷機包內容檢查通過：$(unzip -Z1 "$ZIP" | grep -vc '/$') 個檔案"
fi
[ "$nfail" = 0 ] || die "命名檢查沒有通過"

cat > "$OUT_DIR/build.env" <<EOF
FULL_NAME=$FULL
KVER=$KVER
RELEASE=${KVER}-${NAME}
ZIP=$ZIP
EOF
step "完成"
log "刷機包：$ZIP"
log "Linux version：$LINUX_VERSION"
log "KMI：$KMI_RESULT"
