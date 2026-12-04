# shellcheck shell=bash
# 共用函式：sync_components.sh 與 build.sh 都會 source 這個檔案。

log()  { printf '[*] %s\n' "$*"; }
ok()   { printf '[+] %s\n' "$*"; }
warn() { printf '[!] %s\n' "$*" >&2; }
die()  { printf '[x] %s\n' "$*" >&2; exit 1; }
step() { printf '\n==================== %s ====================\n' "$*"; CURRENT_STEP="$*"; }

# retry <命令...>：網路操作偶爾失敗時重試，最多 3 次（間隔 15、30 秒）
retry() {
	local n=1
	until "$@"; do
		[ "$n" -ge 3 ] && return 1
		warn "第 $n 次失敗，$((n * 15)) 秒後重試：$*"
		sleep $((n * 15))
		n=$((n + 1))
	done
}

# lock_options <versions.lock>：把 lock 記錄的編譯選項轉成「變數=值」行（build.sh 與 workflow 共用）。
# 鍵名和版本資訊 txt 相同；值是 none 代表空白。
# 沒有任何選項鍵（舊格式）→ 不輸出、回傳 0；只有一部分或格式不對 → 印出原因、回傳 1。
lock_options() {
	local file=$1 m key var pattern val
	local -a out=() missing=()
	local -a map=(
		'compiler CLANG_EXPECT ^r[0-9]+[a-z]?$'
		'cpu_flag CPU_FLAG ^(none|-m(cpu|tune)=[a-z0-9.-]+)$'
		'bbrv3 ENABLE_BBRV3 ^[01]$'
		'kpm ENABLE_KPM ^[01]$'
		'net_extras ENABLE_NET_EXTRAS ^[01]$'
		'wq_power_efficient ENABLE_WQ_POWER_EFFICIENT ^[01]$'
		'rcu_lazy ENABLE_RCU_LAZY ^[01]$'
		'component3_enabled ENABLE_BBG ^[01]$'
		'power_patches POWER_PATCHES ^(none|[a-z0-9_]+(,[a-z0-9_]+)*)$'
	)
	for m in "${map[@]}"; do
		read -r key var pattern <<<"$m"
		val=$(sed -n "s/^$key=//p" "$file" | head -n1 | tr -d '\r')
		if [ -z "$val" ]; then missing+=("$key"); continue; fi
		if ! [[ $val =~ $pattern ]]; then
			printf '[x] versions.lock 的 %s=%s 格式不對\n' "$key" "$val" >&2
			return 1
		fi
		[ "$val" = none ] && val=""
		out+=("$var=$val")
	done
	[ ${#out[@]} -eq 0 ] && return 0
	if [ ${#missing[@]} -gt 0 ]; then
		printf '[x] versions.lock 缺少編譯選項：%s\n' "${missing[*]}" >&2
		return 1
	fi
	# lock 記錄的是含三個元件的完整組合
	printf '%s\n' "${out[@]}" COMPONENTS=1
}

# ---------------------------------------------------------------------------
# 命名檢查：輸出物（uname、檔名、kernel.string、txt）不能出現的字。
# 長字串用子字串比對；"su" 太短，只比對獨立的詞（前後不是英文字母）。
# ---------------------------------------------------------------------------
FORBIDDEN_SUBSTR_RE='root|ksu|kernelsu|sukisu|nova|susfs|magisk|hide'
FORBIDDEN_TOKEN_RE='(^|[^a-z])su([^a-z]|$)'

# check_neutral <說明> <文字>；有違規字就回傳 1 並印出原因
check_neutral() {
	local label=$1 text=$2 lower hit
	lower=$(printf '%s' "$text" | tr '[:upper:]' '[:lower:]')
	hit=$(printf '%s\n' "$lower" | grep -oE "$FORBIDDEN_SUBSTR_RE" | sort -u | tr '\n' ' ' || true)
	if printf '%s\n' "$lower" | grep -qE "$FORBIDDEN_TOKEN_RE"; then hit="$hit su"; fi
	if [ -n "${hit// /}" ]; then
		printf '[x] 命名檢查失敗：%s 含有不允許的字（%s）\n' "$label" "$hit" >&2
		return 1
	fi
	printf '[+] 命名檢查通過：%s\n' "$label"
}

# ---------------------------------------------------------------------------
# component1 相關檢查（在 git 物件上做，不需要 checkout）
# ---------------------------------------------------------------------------

# 從一段文字抽出 UAPI 版本數字（支援三種寫法）
#   DECLARE(__u32, KERNEL_SU_UAPI_VERSION, 6);
#   #define KERNEL_SU_UAPI_VERSION 6
#   static const __u32 KERNEL_SU_UAPI_VERSION = 6;
_extract_uapi() {
	sed -nE \
		-e 's/.*DECLARE\([^,]+,[[:space:]]*KERNEL_SU_UAPI_VERSION[[:space:]]*,[[:space:]]*\(?([0-9]+)\)?[[:space:]]*\).*/\1/p' \
		-e 's/^[[:space:]]*#[[:space:]]*define[[:space:]]+KERNEL_SU_UAPI_VERSION[[:space:]]+\(?([0-9]+)\)?.*/\1/p' \
		-e 's/.*[[:space:]]KERNEL_SU_UAPI_VERSION[[:space:]]*=[[:space:]]*([0-9]+)[[:space:]]*;.*/\1/p' |
		head -n1
}

# c1_uapi_version <git 目錄> <rev>
c1_uapi_version() {
	local d=$1 rev=$2 f v
	for f in uapi/supercall.h kernel/include/uapi/supercall.h kernel/uapi/supercall.h; do
		v=$(git -C "$d" show "$rev:$f" 2>/dev/null | _extract_uapi || true)
		if [ -n "$v" ]; then echo "$v"; return 0; fi
	done
	v=$(git -C "$d" grep -h 'KERNEL_SU_UAPI_VERSION' "$rev" -- '*.h' 2>/dev/null | _extract_uapi || true)
	[ -n "$v" ] && echo "$v"
	return 0
}

# c1_has_susfs <git 目錄> <rev>：kernel/Kconfig 是否有 KSU_SUSFS 選項
c1_has_susfs() {
	git -C "$1" show "$2:kernel/Kconfig" 2>/dev/null | grep -qE '^[[:space:]]*config[[:space:]]+KSU_SUSFS[[:space:]]*$'
}

# c1_version_formula <git 目錄> <rev> → 印出「base sign offset」，例如「30000 + 996」
c1_version_formula() {
	local d=$1 rev=$2 f txt base off sign
	for f in kernel/kbuild-config/version.mk kernel/Kbuild kernel/Makefile; do
		txt=$(git -C "$d" show "$rev:$f" 2>/dev/null || true)
		printf '%s\n' "$txt" | grep -qE '^VERSION_OFFSET[[:space:]]*:=' || continue
		base=$(printf '%s\n' "$txt" | sed -nE 's/^VERSION_BASE[[:space:]]*:=[[:space:]]*([0-9]+).*/\1/p' | head -n1)
		off=$(printf '%s\n' "$txt" | sed -nE 's/^VERSION_OFFSET[[:space:]]*:=[[:space:]]*([0-9]+).*/\1/p' | head -n1)
		sign=$(printf '%s\n' "$txt" | sed -nE 's/.*expr \$\(VERSION_BASE\) \+ \$\(LOCAL_COUNT\) ([+-]) \$\(VERSION_OFFSET\).*/\1/p' | head -n1)
		if [ -n "$base" ] && [ -n "$off" ] && [ -n "$sign" ]; then
			echo "$base $sign $off"
			return 0
		fi
	done
	return 1
}

# c1_calc_version <base> <sign> <offset> <commit 數>
c1_calc_version() {
	if [ "$2" = "+" ]; then echo $(($1 + $4 + $3)); else echo $(($1 + $4 - $3)); fi
}

# c1_count_for_version <base> <sign> <offset> <版本號> → 需要的 commit 數
c1_count_for_version() {
	if [ "$2" = "+" ]; then echo $(($4 - $1 - $3)); else echo $(($4 - $1 + $3)); fi
}
