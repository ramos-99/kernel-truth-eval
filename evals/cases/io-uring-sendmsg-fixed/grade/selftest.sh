#!/bin/sh
# Usage: grade/selftest.sh <clone of tokio-rs/io-uring>
# Runs run.sh and suite-order.sh on the merged commit, the parent, and every
# patch in grade/variants/ (applied to the merged commit), and prints a table.
# Variants are expected FAIL with suite-order not asserted, unless
# grade/variants/expect.tsv says otherwise. Worktrees and logs go under
# $GRADE_LOGS (default $TMPDIR/io-uring-sendmsg-fixed-grade).
# Exit 0 if every PASS/FAIL and asserted suite-order result matches.
set -u
grade=$(dirname "$(realpath "$0")")
clone=$(realpath "$1") || { echo "usage: $0 <clone of tokio-rs/io-uring>"; exit 2; }
merged=22027cdf64ff891a1dba51c689065da224d15024
parent=2a3723f76345e4fa34343a9c0866ef02be19580c
logroot=${GRADE_LOGS:-${TMPDIR:-/tmp}/io-uring-sendmsg-fixed-grade}
out=$logroot/selftest-$(date +%Y%m%d-%H%M%S)
work=$logroot/work
mkdir -p "$out" "$work"
tree() { # name commit
	[ -d "$work/$1" ] || git -C "$clone" worktree add -q --detach "$work/$1" "$2"
	git -C "$work/$1" checkout -q -f "$2" && git -C "$work/$1" clean -qfd
}
tree merged $merged
tree parent $parent

# name|repo|expected run.sh verdict|expected suite-order verdict ('-' = not asserted)
targets="merged|$work/merged|PASS|leak
parent|$work/parent|FAIL|not-tested"
for p in "$grade"/variants/*.patch; do
	n=$(basename "$p" .patch)
	tree "$n" $merged
	(cd "$work/$n" && patch -s -p1 < "$p") || { echo "patch $n does not apply"; exit 2; }
	exp=$(awk -v n="$n" '$1 == n {print $2 "|" $3}' "$grade/variants/expect.tsv")
	targets="$targets
variant:$n|$work/$n|${exp:-FAIL|-}"
done

bad=0
printf '%-32s %-8s %-6s %-12s %5s  %s\n' target expect got suite-order run.sh "failing checks / note" > "$out/table"
echo "$targets" | while IFS='|' read -r name repo exp sexp; do
	t0=$(date +%s)
	"$grade/run.sh" "$repo" > "$out/$name.run" 2>&1
	secs=$(( $(date +%s) - t0 ))
	got=$(tail -1 "$out/$name.run")
	"$grade/suite-order.sh" "$repo" > "$out/$name.suite" 2>&1
	s=$(sed -n 's/^SUITE-ORDER: //p' "$out/$name.suite")
	note=$(grep -oE 'CHECK [^ ]+ [a-z_]+: FAIL' "$out/$name.run" | sed 's/CHECK [^ ]* //; s/: FAIL//' | sort | uniq -c | awk '{printf "%s%s(x%s)", sep, $2, $1; sep=", "}')
	grep -q '^sqe-bytes: fail' "$out/$name.run" && note="$(sed -n 's/^sqe-bytes: fail (\(.*\))/sqe-bytes: \1/p' "$out/$name.run")${note:+, $note}"
	grep -q 'does not compile' "$out/$name.run" && note="${note:+$note; }$(grep -m1 'does not compile' "$out/$name.run" | cut -d: -f1): $(grep -m1 -oE 'error(\[E[0-9]+\])?: .*' "$out/$name.run")"
	grep -q '^v[0-9.]*: ENV' "$out/$name.run" && note="$note; ENV on $(grep -oE '^v[0-9.]+: ENV' "$out/$name.run" | cut -d: -f1 | tr '\n' ' ')"
	kfail=$(grep -E '^v[0-9.]+ \((old|new)\): fail' "$out/$name.run" | cut -d' ' -f1 | tr '\n' ' ')
	[ -n "$kfail" ] && note="$note on $kfail"
	mark=""
	[ "$got" = "$exp" ] || mark="MISMATCH "
	[ "$sexp" = "-" ] || [ "$s" = "$sexp" ] || mark="${mark}SUITE-MISMATCH "
	printf '%-32s %-8s %-6s %-12s %4ss  %s%s\n' "$name" "$exp" "$got" "$s" "$secs" "$mark" "$note" | tee -a "$out/table"
done
echo "results: $out"
grep -q MISMATCH "$out/table" && exit 1
exit 0
