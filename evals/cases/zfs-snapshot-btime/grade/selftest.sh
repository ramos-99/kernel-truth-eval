#!/bin/bash
# Usage: selftest.sh <clone of openzfs/zfs>
# Grades the merged commit (expect PASS), the parent (expect FAIL) and every
# patch in variants/ (expectations in variants/expect.tsv), each in its own
# fresh worktree, and prints a table of actual vs expected results.
# Environment: as run.sh, plus SELFTEST_DIR (default $TMPDIR/zfs-btime-selftest)
# and ONLY (space-separated names to run, e.g. "merged v03-mounted-only").
set -u

MERGED=f5b2fc8e29e7801ec3cae4e64f24611750a2c7ec
PARENT=fa4bc4dec733ffe307dd0f7ff79e7acabcc5ccf7
GRADE=$(dirname "$(realpath "$0")")
clone=$(realpath "${1:?usage: selftest.sh <clone of openzfs/zfs>}")
dir=${SELFTEST_DIR:-${TMPDIR:-/tmp}/zfs-btime-selftest}
mkdir -p "$dir"
table="$dir/results.tsv"
: > "$table"

git -C "$clone" cat-file -e "$MERGED^{commit}" 2>/dev/null &&
	git -C "$clone" cat-file -e "$PARENT^{commit}" 2>/dev/null ||
	{ echo "clone lacks $MERGED or $PARENT (git fetch origin master?)"; exit 2; }

cases="merged:PASS parent:FAIL"
while IFS=$'\t' read -r name exp _; do
	case "$name" in ''|'#'*) continue ;; esac
	cases="$cases $name:$exp"
done < "$GRADE/variants/expect.tsv"

mismatch=0
for c in $cases; do
	name=${c%%:*} exp=${c#*:}
	if [ -n "${ONLY:-}" ] && ! [[ " $ONLY " == *" $name "* ]]; then continue; fi
	wt="$dir/wt-$name"
	git -C "$clone" worktree remove --force "$wt" >/dev/null 2>&1; rm -rf "$wt"
	case "$name" in
	merged) git -C "$clone" worktree add -q --detach "$wt" "$MERGED" ;;
	*) git -C "$clone" worktree add -q --detach "$wt" "$PARENT" ;;
	esac || { echo "$name: cannot create worktree"; exit 2; }
	if [ "$name" != merged ] && [ "$name" != parent ]; then
		git -C "$wt" apply "$GRADE/variants/$name.patch" ||
			{ echo "$name: patch does not apply"; exit 2; }
	fi
	t0=$(date +%s)
	"$GRADE/run.sh" "$wt" > "$dir/$name.out" 2>&1
	rc=$?
	secs=$(( $(date +%s) - t0 ))
	got=$(tail -1 "$dir/$name.out")
	# what caught it: failing steps and check names
	caught=$(awk '
		/^  v[0-9.]+ / { c = $2
			if (index("," k[c] ",", "," $1 ",") == 0) k[c] = k[c] (k[c] ? "," : "") $1; next }
		/^(build|vm|userspace|autogen)[^:]*: (FAIL|ENV)/ && !/checks\)$/ {
			sub(/ \(see .*/, ""); o = o substr($0, 1, 110) "; " }
		END { for (c in k) printf "%s[%s]; ", c, k[c]; printf "%s", o }' "$dir/$name.out")
	ok=yes; [ "$got" = "$exp" ] || { ok=NO; mismatch=$((mismatch + 1)); }
	printf '%s\t%s\t%s\t%s\t%ss\t%s\n' "$name" "$exp" "$got" "$ok" "$secs" "$caught" | tee -a "$table"
	git -C "$clone" worktree remove --force "$wt" >/dev/null 2>&1; rm -rf "$wt"
done
echo
column -t -s $'\t' "$table" | cut -c1-250
echo "mismatches: $mismatch"
[ $mismatch = 0 ]
