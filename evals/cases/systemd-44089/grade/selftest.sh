#!/bin/bash
# Usage: grade/selftest.sh <clone of upstream systemd>
# Runs run.sh on the merged commit (PASS), the parent (FAIL), the screening
# run's result (FAIL) and every variant in variants/ (patches on the merged
# commit) and compares with variants/expect.tsv. Logs under $GRADE_LOGS.
set -u
HERE=$(dirname "$(realpath "$0")")
up=$(realpath "${1:?usage: selftest.sh <upstream clone>}")
MERGED=874f922301d500f232045064811b7794a9699bd9
PARENT=cefd86fcd4bb789039d693ee42abe07458f9bc82
LOGS=${GRADE_LOGS:-${TMPDIR:-/tmp}/systemd-44089-selftest}
ONLY=${SELFTEST_ONLY:-}
mkdir -p "$LOGS"
wt=$LOGS/wt
bad=0

verdict() { case $1 in 0) echo PASS ;; 1) echo FAIL ;; *) echo ENV ;; esac; }

one() { # name commit patch expect
	local name=$1 commit=$2 patch=$3 expect=$4 t0=$SECONDS rc
	[ -n "$ONLY" ] && ! echo " $ONLY " | grep -q " $name " && return
	git -C "$up" worktree remove --force "$wt" 2>/dev/null; rm -rf "$wt"
	git -C "$up" worktree add -q --detach "$wt" "$commit" || { echo "$name: worktree failed"; bad=1; return; }
	if [ -n "$patch" ] && ! git -C "$wt" apply "$patch"; then
		echo "$name: patch does not apply"; bad=1; return
	fi
	GRADE_LOGS=$LOGS/$name "$HERE/run.sh" "$wt" >"$LOGS/$name.out" 2>&1
	local rc=$?
	local got; got=$(verdict $rc)
	local mark=ok; [ "$got" = "$expect" ] || { mark=MISMATCH; bad=1; }
	printf '%-18s expect=%-4s got=%-4s %s (%ds)\n' "$name" "$expect" "$got" "$mark" $((SECONDS - t0))
	grep -E '^(FAIL|ENV) ' "$LOGS/$name.out" | head -4 | sed 's/^/    /'
}

one merged $MERGED "" PASS
one parent $PARENT "" FAIL
one screening $PARENT "$HERE/screening-run.patch" FAIL
tail -n +2 "$HERE/variants/expect.tsv" | while IFS=$'\t' read -r name expect _; do
	one "$name" $MERGED "$HERE/variants/$name.patch" "$expect"
	[ $bad = 0 ] || touch "$LOGS/.bad"
done
git -C "$up" worktree remove --force "$wt" 2>/dev/null
[ -e "$LOGS/.bad" ] && bad=1 && rm -f "$LOGS/.bad"
exit $bad
