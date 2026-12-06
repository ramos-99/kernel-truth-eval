#!/bin/sh
# Usage: grade/selftest.sh <clone of vishvananda/netlink>
# Grades the merged commit, the parent and every patch in grade/variants/
# (applied to the merged commit), and compares with variants/expect.tsv.
set -u
GRADE=$(cd "$(dirname "$0")" && pwd)
MERGED=2cd1a50c584680ee479b0478930115b187caf608
PARENT=bfaa90b # parent of the PR's first commit cd8b65c
[ $# -eq 1 ] && [ -d "$1/.git" -o -f "$1/.git" ] || { echo "usage: $0 <clone>" >&2; exit 2; }
clone=$(cd "$1" && pwd)
git -C "$clone" cat-file -e "$MERGED^{commit}" || { echo "clone lacks $MERGED" >&2; exit 2; }

logs=${GRADE_LOGS:-${TMPDIR:-/tmp}/netlink-gre-grade}
mkdir -p "$logs"
st=$(mktemp -d "$logs/selftest-$(date +%Y%m%d-%H%M%S)-XXXX")
trap 'for w in "$st"/wt/*; do [ -d "$w" ] && git -C "$clone" worktree remove --force "$w"; done' EXIT
mkdir -p "$st/wt"

git -C "$clone" worktree add -q --detach "$st/wt/merged" "$MERGED"
git -C "$clone" worktree add -q --detach "$st/wt/parent" "$PARENT"
for p in "$GRADE"/variants/*.patch; do
	n=$(basename "$p" .patch)
	git -C "$clone" worktree add -q --detach "$st/wt/$n" "$MERGED"
	git -C "$st/wt/$n" apply "$p" || { echo "patch $n does not apply" >&2; exit 2; }
done

bad=0
printf '%-26s %-8s %-8s %s\n' variant expected actual time >"$st/table"
grep -v '^#' "$GRADE/variants/expect.tsv" | while IFS="$(printf '\t')" read -r name want why; do
	[ -n "$name" ] || continue
	start=$(date +%s)
	GRADE_LOGS=$st/runs "$GRADE/run.sh" "$st/wt/$name" >"$st/$name.out" 2>&1
	code=$?
	got=$(tail -n1 "$st/$name.out")
	mark=""
	[ "$got" = "$want" ] || mark="  <-- MISMATCH"
	printf '%-26s %-8s %-8s %ss%s\n' "$name" "$want" "$got" $(( $(date +%s) - start )) "$mark" | tee -a "$st/table"
done
echo "outputs: $st"
grep -q MISMATCH "$st/table" && exit 1
exit 0
