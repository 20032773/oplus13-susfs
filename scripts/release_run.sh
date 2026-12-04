#!/usr/bin/env bash
# 把某次編譯的刷機包存成私人 Release（artifact 90 天後會過期、Release 不會）。
# 實機確認正常、寫進 versions.lock 的正式版用這個保存。
# 用法（在專案目錄執行）：scripts/release_run.sh <run-id>
set -euo pipefail
. "$(dirname "$0")/lib.sh"

run=${1:?用法：scripts/release_run.sh <run-id>}
command -v gh >/dev/null || die "需要 gh"

sha=$(gh run view "$run" --json headSha --jq .headSha)
name=$(gh api "repos/{owner}/{repo}/actions/runs/$run/artifacts" \
	--jq '.artifacts[] | select(.expired == false and (.name | startswith("minatooplus13-")) and .name != "minatooplus13-build-report") | .name' | head -n1)
[ -n "$name" ] || die "run $run 沒有可下載的刷機包（可能已過期）"
check_neutral "Release 名稱" "$name"

if gh release view "$name" >/dev/null 2>&1; then
	ok "Release $name 已經存在"
	exit 0
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
gh run download "$run" -n "$name" -D "$tmp"
for ext in zip config txt; do
	[ -s "$tmp/$name.$ext" ] || die "artifact 裡缺少 $name.$ext"
done
check_neutral "版本資訊 txt" "$(cat "$tmp/$name.txt")"

gh release create "$name" "$tmp/$name.zip" "$tmp/$name.config" "$tmp/$name.txt" \
	--title "$name" --notes-file "$tmp/$name.txt" --target "$sha"
ok "已建立私人 Release $name（commit $sha）"
