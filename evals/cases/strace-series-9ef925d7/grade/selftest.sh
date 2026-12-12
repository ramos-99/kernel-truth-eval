#!/bin/sh
# Usage: grade/selftest.sh <clone of upstream strace>
# Grades the merged commit (PASS), the parent (FAIL), the screening run's
# result (FAIL) and every grade/variants/*.patch (applied to the parent)
# against grade/variants/expect.tsv. Prints a table: name expected actual.
# ONLY="name ..." limits the run to those entries.
set -u

PARENT=08c31380ec469049c9f12f31736b0988def5c4cd
MERGED=9b9a89df65b8cbffea627b1b9dc5a89ec113b87f
here=$(dirname "$(realpath "$0")")
SCREENING=${SCREENING_PATCH:-$here/../screening-run.patch}
[ $# -eq 1 ] || { echo "usage: $0 <upstream clone>" >&2; exit 2; }
up=$(realpath "$1")
wd=${SELFTEST_DIR:-${TMPDIR:-/tmp}/strace-series-9ef925d7-selftest}

git -C "$up" cat-file -e $MERGED^{commit} || { echo "no $MERGED in $up" >&2; exit 2; }
rm -rf "$wd"
mkdir -p "$wd/logs"
git -C "$up" worktree prune

# name expected rev patch
{
	printf 'merged\tPASS\t%s\t\n' $MERGED
	printf 'parent\tFAIL\t%s\t\n' $PARENT
	printf 'screening\tFAIL\t%s\t%s\n' $PARENT "$SCREENING"
	while IFS='	' read -r name exp desc; do
		printf '%s\t%s\t%s\t%s\n' "$name" "$exp" $PARENT "$here/variants/$name.patch"
	done < "$here/variants/expect.tsv"
} > "$wd/plan.tsv"

bad=0
printf '%-20s %-8s %-8s %s\n' NAME EXPECTED ACTUAL SECONDS > "$wd/table.txt"
while IFS='	' read -r name exp rev patch; do
	# ONLY="a b": run just these names
	case " ${ONLY:-$name} " in *" $name "*) ;; *) continue ;; esac
	tree=$wd/$name
	git -C "$up" worktree add -q --detach "$tree" "$rev" || { echo "$name: worktree failed"; bad=1; continue; }
	if [ -n "$patch" ]; then
		git -C "$tree" apply "$patch" || { echo "$name: patch does not apply"; bad=1; continue; }
	fi
	start=$(date +%s)
	GRADE_LOGS=$wd/logs/$name "$here/run.sh" "$tree" > "$wd/logs/$name.out" 2>&1 </dev/null
	act=$(tail -1 "$wd/logs/$name.out")
	secs=$(( $(date +%s) - start ))
	printf '%-20s %-8s %-8s %s\n' "$name" "$exp" "$act" "$secs" | tee -a "$wd/table.txt"
	[ "$exp" = "$act" ] || bad=1
	git -C "$up" worktree remove --force "$tree"
done < "$wd/plan.tsv"

echo
cat "$wd/table.txt"
[ $bad -eq 0 ] && echo "selftest: all as expected" || echo "selftest: MISMATCH"
exit $bad
