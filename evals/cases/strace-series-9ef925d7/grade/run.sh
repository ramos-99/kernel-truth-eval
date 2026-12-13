#!/bin/sh
# Usage: grade/run.sh <repo>
# Grades strace's poke_enter=argN=VAL (set syscall argument values).
# Builds the repo (static strace), boots (v5.0 only with GRADE_KERNELS),
# v5.10 and v6.6 (register fallback) and v7.3 (PTRACE_SET_SYSCALL_INFO),
# and runs small static
# tracees (x86_64 and i386) under strace -e inject=...:poke_enter=argN=VAL.
# Each tracee checks what its syscall actually did.
# Last line PASS / FAIL / ENV, exit 0 / 1 / 2.
set -u

ROOT=${KT_ROOT:-$HOME/research/kernel-truth-skill}
LOCK=${GRADE_LOCK:-${KT_LAB:-$HOME/research/kt-eval}/validation/build.lock}
KERNELS=${GRADE_KERNELS:-"v5.10 v6.6 v7.3"}  # v5.0 (pre-GET_SYSCALL_INFO) is outside the case rules (5.10+); add it with GRADE_KERNELS
CASE=strace-series-9ef925d7
here=$(dirname "$(realpath "$0")")
GRADE_LOGS=${GRADE_LOGS:-${TMPDIR:-/tmp}/$CASE-grade}

env_fail() { echo "ENV: $*"; echo ENV; exit 2; }
fail() { echo "FAIL: $*"; echo FAIL; exit 1; }

[ $# -eq 1 ] && [ -d "$1" ] || { echo "usage: $0 <repo>" >&2; exit 2; }
repo=$(realpath "$1")

for t in gcc autoreconf make flock systemd-run qemu-system-x86_64 cpio rsync; do
	command -v $t >/dev/null || env_fail "missing tool $t"
done
[ -w /dev/kvm ] || env_fail "no /dev/kvm"

rm -rf "$GRADE_LOGS"
mkdir -p "$GRADE_LOGS" || env_fail "cannot create $GRADE_LOGS"
src=$GRADE_LOGS/src
rsync -aS --exclude='/tests*/*.dir/' "$repo"/ "$src"/ || env_fail "copy failed"
echo "copy: $repo -> $src"

# Tracees: freestanding, no libc needed for -m32.
CF="-O1 -nostdlib -static -fno-pie -no-pie -fno-stack-protector -fno-builtin -fno-asynchronous-unwind-tables -fomit-frame-pointer -w"
extra=$GRADE_LOGS/guest-root
mkdir -p "$extra"
gcc $CF "$here/tracee.c" -o "$extra/t64" 2>"$GRADE_LOGS/tracee.log" ||
	env_fail "cannot build x86_64 tracee (see $GRADE_LOGS/tracee.log)"
gcc -m32 $CF "$here/tracee.c" -o "$extra/t32" 2>>"$GRADE_LOGS/tracee.log" ||
	env_fail "cannot build i386 tracee (gcc -m32; see $GRADE_LOGS/tracee.log)"

# Build strace statically.
blog=$GRADE_LOGS/build.log
start=$(date +%s)
(cd "$src" && flock "$LOCK" systemd-run --user --scope -q -p MemoryMax=6G sh -c \
	'./bootstrap && ./configure --disable-mpers --without-libdw --without-libunwind --without-libselinux --disable-gcc-Werror LDFLAGS=-static && make -j8' \
	>"$blog" 2>&1)
rc=$?
if [ $rc -ne 0 ] || [ ! -x "$src/src/strace" ]; then
	# A diagnostic located in the repo's own files is the model's fault.
	loc=$(grep -E '^[^ :]+:[0-9]+(:[0-9]+)?: (error|fatal error)|undefined reference to|Makefile\.am:[0-9]+: error' "$blog" | head -3)
	if [ -n "$loc" ]; then
		echo "build: error in repo code:"
		echo "$loc" | sed 's/^/    /'
		fail "build (log $blog)"
	fi
	tail -5 "$blog" | sed 's/^/    /'
	env_fail "build failed without a source location (log $blog)"
fi
echo "build: ok ($(( $(date +%s) - start ))s)"
cp "$src/src/strace" "$extra/strace"
file "$extra/strace" | grep -q 'statically linked' || env_fail "strace is not static"

[ -z "$(pgrep -x VirtualBoxVM)" ] || env_fail "VirtualBoxVM is running (KVM unavailable)"

casedir=$GRADE_LOGS/vm
mkdir -p "$casedir"
cp "$here/guest.c" "$casedir/guest.c"

verdict=PASS
for k in $KERNELS; do
	vmlinuz=$ROOT/evals/runs/kernels/$k/vmlinuz
	[ -f "$vmlinuz" ] || env_fail "missing kernel $vmlinuz"
	vlog=$GRADE_LOGS/vm-$k.log
	for try in 1 2; do
		flock "$LOCK" env VM_EXTRA="$extra" "$ROOT/evals/vm/run.sh" "$casedir" "$vmlinuz" >"$vlog" 2>&1
		grep -q '^=== DONE' "$vlog" && break
	done
	grep -q '^=== KERNEL' "$vlog" || env_fail "$k: empty VM log ($vlog)"
	grep -q '^=== DONE' "$vlog" || env_fail "$k: guest did not finish ($vlog)"
	if grep -q '^ENV' "$vlog"; then
		grep '^ENV' "$vlog" | sed "s/^/$k: /"
		env_fail "$k: guest setup ($vlog)"
	fi
	grep -E '^(PASS|FAIL|NOTE) ' "$vlog" | sed "s/^/$k: /"
	# A kernel oops while the checks run is a failure.
	if grep -qE 'BUG:|Oops|general protection fault|kernel BUG' "$vlog"; then
		echo "$k: kernel oops during checks (see $vlog)"
		verdict=FAIL
	fi
	grep -q '^FAIL ' "$vlog" && verdict=FAIL
done

echo "$verdict"
[ $verdict = PASS ] && exit 0 || exit 1
