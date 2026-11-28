#!/usr/bin/env bash
# 元件鏡像同步（在你的電腦上執行，需要 git 與已登入的 gh）。
#
# component1：從自架站（優先）或 GitHub 鏡像抓指定分支，連同完整歷史與 main 分支，
#             推到私人 repo <你的帳號>/minatooplus13-c1。
# component2：SYNC_C2=1 時，推到私人 repo <你的帳號>/minatooplus13-c2。
#
# 常用：
#   scripts/sync_components.sh                          # 預設：builtin + builtin-old，main 停在管理器 35100 對應的 commit
#   MANAGER_VERSION=35200 scripts/sync_components.sh    # 換管理器後，依新版本號找 main 的 commit
#   C1_MAIN_REF=<commit> scripts/sync_components.sh     # 直接指定 main 要停在哪個 commit
#   MANAGER_VERSION= scripts/sync_components.sh         # main 跟最新
#   SYNC_C2=1 scripts/sync_components.sh                # 連 component2 一起鏡像
set -Eeuo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
# shellcheck source=scripts/lib.sh
. "$SCRIPT_DIR/lib.sh"

: "${C1_PRIMARY:=https://git.zako.shirkneko.top:20004/shirkneko/SukiSU}"
: "${C1_FALLBACK:=https://github.com/SukiSU-Nova/SukiSU-Nova}"
: "${C1_REFS:=builtin builtin-old}"   # 第一個是預設編譯用的分支；其他當備援
: "${C1_MAIN_BRANCH:=main}"
: "${C1_MAIN_REF:=}"
MANAGER_VERSION=${MANAGER_VERSION-35100}  # 設成空字串 = main 跟最新
: "${MANAGER_UAPI:=6}"
: "${C1_MIRROR:=minatooplus13-c1}"
: "${SYNC_C2:=0}"
: "${C2_SOURCE:=https://gitlab.com/simonpunk/susfs4ksu.git}"
: "${C2_REFS:=gki-android15-6.6}"
: "${C2_MIRROR:=minatooplus13-c2}"
: "${CACHE:=$ROOT/.cache/mirror}"
: "${SOURCE_TIMEOUT:=60}"
export GIT_TERMINAL_PROMPT=0

command -v git >/dev/null || die "需要 git"
command -v gh >/dev/null || die "需要 gh"
gh auth status >/dev/null 2>&1 || die "gh 尚未登入（gh auth login）"
: "${GH_OWNER:=$(gh api user --jq .login)}"
mkdir -p "$CACHE"

# 用 gh 的 token 推送，不依賴系統的 credential helper
gpush() { git -c credential.helper= -c 'credential.helper=!gh auth git-credential' "$@"; }

ensure_repo() { # ensure_repo <名稱>
	if gh repo view "$GH_OWNER/$1" >/dev/null 2>&1; then
		local vis
		vis=$(gh repo view "$GH_OWNER/$1" --json visibility --jq .visibility)
		[ "$vis" = "PRIVATE" ] || die "$GH_OWNER/$1 不是私人 repo（目前是 $vis），停止推送"
	else
		log "建立私人 repo $GH_OWNER/$1"
		gh repo create "$GH_OWNER/$1" --private --disable-issues --disable-wiki \
			--description "內核編譯專案元件鏡像" >/dev/null
	fi
}

# mirror_fetch <快取名稱> <來源網址> → 在 bare repo 快取裡更新所有分支與 tag
mirror_fetch() {
	local dir="$CACHE/$1.git" url=$2
	if [ ! -d "$dir" ]; then git init -q --bare "$dir"; fi
	git -C "$dir" remote remove origin 2>/dev/null || true
	git -C "$dir" remote add origin "$url"
	git -C "$dir" fetch -q --prune origin '+refs/heads/*:refs/heads/*' '+refs/tags/*:refs/tags/*'
	echo "$dir"
}

# ============================== component1 ==============================
step "component1：選擇來源"
if timeout "$SOURCE_TIMEOUT" git ls-remote --heads "$C1_PRIMARY" >/dev/null 2>&1; then
	C1_SRC=$C1_PRIMARY; C1_CACHE=c1-primary; ok "自架站可連線：$C1_SRC"
else
	warn "自架站連不上（${SOURCE_TIMEOUT}s），改用 GitHub 鏡像"
	C1_SRC=$C1_FALLBACK; C1_CACHE=c1-fallback
fi
D=$(mirror_fetch "$C1_CACHE" "$C1_SRC")
ok "已更新快取：$D"

step "component1：檢查各分支"
PUSH_SPECS=()
FIRST_REF=""
for ref in $C1_REFS; do
	if ! sha=$(git -C "$D" rev-parse -q --verify "refs/heads/$ref^{commit}" 2>/dev/null ||
		git -C "$D" rev-parse -q --verify "refs/tags/$ref^{commit}" 2>/dev/null); then
		[ -z "$FIRST_REF" ] && die "來源沒有 $ref"
		warn "來源沒有 $ref，略過"; continue
	fi
	uapi=$(c1_uapi_version "$D" "$sha")
	reason=""
	[ "$uapi" = "$MANAGER_UAPI" ] || reason="UAPI=${uapi:-讀不到}，管理器是 $MANAGER_UAPI"
	c1_has_susfs "$D" "$sha" || reason="${reason:+$reason；}kernel/Kconfig 沒有 KSU_SUSFS"
	git -C "$D" cat-file -e "$sha:kernel/setup.sh" 2>/dev/null || reason="${reason:+$reason；}沒有 kernel/setup.sh"
	if [ -n "$reason" ]; then
		[ -z "$FIRST_REF" ] && die "$ref 不符合條件：$reason"
		warn "$ref 不符合條件（$reason），不推送"; continue
	fi
	ok "$ref → $(git -C "$D" log -1 --format='%h %cs %s' "$sha")  UAPI=$uapi  有 KSU_SUSFS"
	git -C "$D" show-ref -q --verify "refs/heads/$ref" || warn "$ref 是 tag，鏡像裡會以同名分支保存"
	PUSH_SPECS+=("+$sha:refs/heads/$ref")
	[ -n "$FIRST_REF" ] || { FIRST_REF=$ref; FIRST_SHA=$sha; }
done

step "component1：決定 main 停在哪個 commit"
formula=$(c1_version_formula "$D" "$FIRST_SHA") || die "讀不到 $FIRST_REF 的版本號公式"
read -r vb vs vo <<<"$formula"
log "版本號公式（$FIRST_REF）：$vb + main commit 數 $vs $vo"
MAIN_TIP=$(git -C "$D" rev-parse "refs/heads/$C1_MAIN_BRANCH")
if [ -n "$C1_MAIN_REF" ]; then
	MAIN_SHA=$(git -C "$D" rev-parse --verify "$C1_MAIN_REF^{commit}")
	git -C "$D" merge-base --is-ancestor "$MAIN_SHA" "$MAIN_TIP" || die "$C1_MAIN_REF 不在 $C1_MAIN_BRANCH 上"
	log "使用指定的 C1_MAIN_REF"
elif [ -n "$MANAGER_VERSION" ]; then
	want_count=$(c1_count_for_version "$vb" "$vs" "$vo" "$MANAGER_VERSION")
	log "管理器版本 $MANAGER_VERSION → main 需要 $want_count 個 commit"
	MAIN_SHA=""
	# first-parent 鏈上越舊的 commit，commit 數越少 → 二分搜尋
	mapfile -t FP < <(git -C "$D" rev-list --first-parent "$MAIN_TIP")
	lo=0; hi=$((${#FP[@]} - 1))
	while [ "$lo" -le "$hi" ]; do
		mid=$(((lo + hi) / 2))
		c=$(git -C "$D" rev-list --count "${FP[$mid]}")
		if [ "$c" -eq "$want_count" ]; then MAIN_SHA=${FP[$mid]}; break
		elif [ "$c" -gt "$want_count" ]; then lo=$((mid + 1))
		else hi=$((mid - 1)); fi
	done
	[ -n "$MAIN_SHA" ] || die "main 上找不到剛好 $want_count 個 commit 的 commit（版本號 $MANAGER_VERSION 對不上）"
else
	MAIN_SHA=$MAIN_TIP
	log "main 跟最新"
fi
MAIN_COUNT=$(git -C "$D" rev-list --count "$MAIN_SHA")
SHOW_VERSION=$(c1_calc_version "$vb" "$vs" "$vo" "$MAIN_COUNT")
ok "main → $(git -C "$D" log -1 --format='%h %cs %s' "$MAIN_SHA")（commit 數 $MAIN_COUNT，內核顯示版本號 $SHOW_VERSION）"
PUSH_SPECS+=("+$MAIN_SHA:refs/heads/$C1_MAIN_BRANCH")

step "component1：推送到 $GH_OWNER/$C1_MIRROR"
ensure_repo "$C1_MIRROR"
URL="https://github.com/$GH_OWNER/$C1_MIRROR.git"
gpush -C "$D" push -q --force "$URL" "${PUSH_SPECS[@]}"
# 只推版本 tag（v*），讓 git describe 能用
mapfile -t VTAGS < <(git -C "$D" for-each-ref --format='%(refname)' 'refs/tags/v*')
if [ ${#VTAGS[@]} -gt 0 ]; then
	TAG_SPECS=(); for t in "${VTAGS[@]}"; do TAG_SPECS+=("+$t:$t"); done
	gpush -C "$D" push -q --force "$URL" "${TAG_SPECS[@]}"
fi
gh repo edit "$GH_OWNER/$C1_MIRROR" --default-branch "$C1_MAIN_BRANCH" >/dev/null 2>&1 || true
ok "推送完成"

step "component1：同步結果"
printf '%-12s %-42s %-6s %s\n' "ref" "commit" "UAPI" "說明"
for spec in "${PUSH_SPECS[@]}"; do
	s=${spec#+}; sha=${s%%:*}; r=${s#*:refs/heads/}
	printf '%-12s %-42s %-6s %s\n' "$r" "$sha" "$(c1_uapi_version "$D" "$sha")" "$(git -C "$D" log -1 --format='%cs %s' "$sha" | cut -c1-60)"
done
echo "推算的內核版本號：$SHOW_VERSION（$vb + $MAIN_COUNT $vs $vo）"

# ============================== component2 ==============================
if [ "$SYNC_C2" = "1" ]; then
	step "component2：同步"
	D2=$(mirror_fetch c2 "$C2_SOURCE")
	SPECS2=()
	for ref in $C2_REFS; do
		sha=$(git -C "$D2" rev-parse --verify "refs/heads/$ref^{commit}") || die "component2 來源沒有 $ref"
		SPECS2+=("+$sha:refs/heads/$ref")
		ok "$ref → $(git -C "$D2" log -1 --format='%h %cs %s' "$sha")"
	done
	ensure_repo "$C2_MIRROR"
	gpush -C "$D2" push -q --force "https://github.com/$GH_OWNER/$C2_MIRROR.git" "${SPECS2[@]}"
	ok "component2 推送完成：$GH_OWNER/$C2_MIRROR"
fi
