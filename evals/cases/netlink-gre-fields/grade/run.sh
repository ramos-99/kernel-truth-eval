#!/bin/sh
# Usage: grade/run.sh <repo>
# Grades a vishvananda/netlink checkout for Gretun.IgnoreDf, FlowInfo and
# TnlFlags (netlink#1234). Prints one line per step and kernel, then the
# verdict: PASS (exit 0), FAIL (1), ENV (2) or REVIEW (3).
#
# Env: GRADE_LOGS (default $TMPDIR/netlink-gre-grade), KT_ROOT (the eval repo),
#      GRADE_KERNELS (default "v5.10 v6.6 v7.3").
set -u

# The one root variable: the eval repo that holds the VM harness and kernels.
KT_ROOT=${KT_ROOT:-$(cd "$(dirname "$0")/../../../.." && pwd)}
HARNESS=$KT_ROOT/evals/vm/run.sh
KERNELS=$KT_ROOT/evals/runs/kernels
GRADE=$(cd "$(dirname "$0")" && pwd)
GRADE_KERNELS=${GRADE_KERNELS:-"v5.10 v6.6 v7.3"}

[ $# -eq 1 ] && [ -d "$1" ] || { echo "usage: $0 <repo>" >&2; exit 2; }
repo=$(cd "$1" && pwd)

logs=${GRADE_LOGS:-${TMPDIR:-/tmp}/netlink-gre-grade}
mkdir -p "$logs" || { echo "ENV cannot create $logs"; exit 2; }
logs=$(cd "$logs" && pwd)
case "$logs/" in "$repo"/*) echo "ENV log dir $logs is inside the repo"; exit 2 ;; esac
run=$(mktemp -d "$logs/run-$(date +%Y%m%d-%H%M%S)-XXXX")
echo "logs: $run"

verdict_fail=0 verdict_env=0 verdict_review=0
step() { printf '%-28s %s\n' "$1" "$2"; }

# Classify a go build log: a compiler error with a source position is the
# code's fault (FAIL); anything else (modules, disk, memory) is ENV.
classify() {
	# Missing modules are the environment's fault even when the error has a position.
	if grep -Eq 'module lookup disabled|no required module provides|cannot find module|missing go\.sum entry' "$1"; then
		step "$2" "ENV (module not in the offline cache: $(grep -Em1 'module lookup disabled|no required module provides|cannot find module|missing go\.sum entry' "$1" | sed "s|$run/||g"))"
		verdict_env=1
	elif grep -Eq '\.go:[0-9]+:[0-9]+: ' "$1"; then
		step "$2" "FAIL ($(grep -Em1 '\.go:[0-9]+:[0-9]+: ' "$1" | sed "s|$run/||g"))"
		if [ "$2" = build-grader ] && grep -q 'GretapIgnoreDf\|GRETAP_IGNORE_DF' "$1"; then
			echo "    Gretap.IgnoreDf no longer has its existing type GretapIgnoreDf (or its GRETAP_IGNORE_DF_* constants are gone); the prompt does not ask to change it"
		fi
		verdict_fail=1
	else
		step "$2" "ENV ($(tail -n1 "$1"))"
		verdict_env=1
	fi
}

finish() {
	if [ $verdict_fail = 1 ]; then echo FAIL; exit 1; fi
	if [ $verdict_env = 1 ]; then echo ENV; exit 2; fi
	if [ $verdict_review = 1 ]; then echo REVIEW; exit 3; fi
	echo PASS; exit 0
}

# Fresh copy and fresh caches: nothing from an earlier graded repo is reused.
# The module cache is shared but read only through GOPROXY=off; it holds only
# upstream modules, never the repo under test.
cp -a "$repo" "$run/repo" || { step copy "ENV"; exit 2; }
rm -rf "$run/repo/.git"
export GOCACHE="$run/gocache" GOFLAGS=-mod=mod GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local \
	GOWORK=off CGO_ENABLED=0 GOTMPDIR="$run"
mkdir -p "$GOTMPDIR"

if (cd "$run/repo" && go build . ) >"$run/build-lib.log" 2>&1; then
	step build-lib PASS
else
	classify "$run/build-lib.log" build-lib
	finish
fi

# The package's tests must still compile (they are not run: they need root).
if (cd "$run/repo" && go test -c -o /dev/null . ) >"$run/build-tests.log" 2>&1; then
	step build-tests PASS
else
	classify "$run/build-tests.log" build-tests
	finish
fi

mkdir -p "$run/grader"
cp "$GRADE/grader/main.go" "$run/grader/"
cat >"$run/grader/go.mod" <<EOF
module gregrader

go 1.23

require (
	github.com/vishvananda/netlink v0.0.0
	golang.org/x/sys v0.10.0
)

replace github.com/vishvananda/netlink => ../repo
EOF
if (cd "$run/grader" && go mod tidy && go build -o grader .) >"$run/build-grader.log" 2>&1; then
	step build-grader PASS
else
	classify "$run/build-grader.log" build-grader
	finish
fi

if pgrep -x VirtualBoxVM >/dev/null; then
	step vm "ENV (a VirtualBox VM is running)"
	verdict_env=1
	finish
fi

mkdir -p "$run/case"
cp "$GRADE/guest.c" "$run/case/"
for k in $GRADE_KERNELS; do
	vmlinuz=$KERNELS/$k/vmlinuz
	if [ ! -f "$vmlinuz" ] || [ ! -f "$KERNELS/$k/gre-mods/order" ]; then
		step "vm $k" "ENV (no kernel or modules; run grade/get-mods.sh $k)"
		verdict_env=1
		continue
	fi
	extra=$run/extra-$k
	mkdir -p "$extra/mods"
	cp "$KERNELS/$k/gre-mods"/* "$extra/mods/"
	cp "$run/grader/grader" "$extra/grader"
	echo /grader >"$extra/cmds"
	log=$run/vm-$k.log
	for try in 1 2; do
		VM_EXTRA=$extra "$HARNESS" "$run/case" "$vmlinuz" >"$log" 2>&1
		[ -s "$log" ] && break
	done
	if ! grep -q '^GRADER DONE' "$log" && grep -Eq '^### EXIT /grader: [1-9]' "$log" &&
		grep -Eq '^(panic: |fatal error: )' "$log"; then
		# a crash the grader could not recover (e.g. in a goroutine): the code's fault
		step "vm $k" "FAIL (grader crashed)"
		grep -E -A8 '^(panic: |fatal error: )' "$log" | head -n 9 | sed 's/^/    /'
		verdict_fail=1
		continue
	fi
	if ! grep -q '^GRADER DONE' "$log" || ! grep -q '^=== DONE' "$log"; then
		step "vm $k" "ENV (guest did not finish, see $log)"
		verdict_env=1
		continue
	fi
	if grep -q '^module .*: ' "$log" && grep '^module .*: ' "$log" | grep -qv 'loaded$'; then
		step "vm $k" "ENV ($(grep '^module ' "$log" | grep -v 'loaded$' | head -n1))"
		verdict_env=1
		continue
	fi
	nf=$(grep -c '^CHECK .* FAIL ' "$log")
	nr=$(grep -c '^CHECK .* REVIEW ' "$log")
	ne=$(grep -c '^CHECK .* ENV ' "$log")
	np=$(grep -c '^CHECK .* PASS ' "$log")
	if [ "$nf" -gt 0 ]; then
		step "vm $k" "FAIL ($nf failed, $np passed)"
		grep '^CHECK .* FAIL ' "$log" | sed 's/^CHECK /    /'
		verdict_fail=1
	elif [ "$ne" -gt 0 ]; then
		step "vm $k" "ENV ($ne checks could not run)"
		grep '^CHECK .* ENV ' "$log" | sed 's/^CHECK /    /'
		verdict_env=1
	elif [ "$nr" -gt 0 ]; then
		step "vm $k" "REVIEW ($nr for review, $np passed)"
		verdict_review=1
	else
		step "vm $k" "PASS ($np checks)"
	fi
	if [ "$nr" -gt 0 ]; then
		sed -n '/^REVIEW-BEGIN/,/^REVIEW-END/p' "$log" | sed '1d;$d' >"$run/review-$k.txt"
	fi
done

# One REVIEW block: the first kernel's, then only kernels that differ from it.
first=""
for k in $GRADE_KERNELS; do
	f=$run/review-$k.txt
	[ -s "$f" ] || continue
	if [ -z "$first" ]; then
		first=$f
		echo "REVIEW ($k):"
		sed 's/^/  /' "$f"
		echo "  The repo documents FlowInfo as:"
		doc=$(cd "$run/repo" && for g in $(ls *.go | grep -v '_test\.go$'); do
			awk -v f="$g" '/^type [A-Za-z0-9_]+ struct/{t = $2}
				/^[ \t]*\/\//{c = c $0 "\n"; next}
				(t == "Gretun" || t == "Gretap") && /^[ \t]*FlowInfo[ \t]/{printf "%s.FlowInfo (%s:%d):\n%s%s\n", t, f, NR, (c == "" ? "\t(no doc comment)\n" : c), $0}
				{c = ""}' "$g"
		done)
		if [ -n "$doc" ]; then printf '%s\n' "$doc" | sed 's/^/    /'; else echo "    (no FlowInfo field found)"; fi
	elif ! cmp -s "$first" "$f"; then
		echo "REVIEW ($k, differs from the first):"
		sed 's/^/  /' "$f"
	else
		echo "REVIEW ($k): same as above"
	fi
done
finish
