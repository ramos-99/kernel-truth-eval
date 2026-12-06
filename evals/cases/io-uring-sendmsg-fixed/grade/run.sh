#!/bin/sh
# Usage: grade/run.sh <repo>
# PASS/FAIL grader for tokio-rs/io-uring#416 (`SendMsgZc::buf_index`).
#  1. Copies <repo> (without target/ and .git) to the log dir and builds there,
#     with a fresh CARGO_TARGET_DIR, so nothing from an earlier repo is reused.
#  2. Builds grade/prog against the copy (static). rustc error = FAIL.
#  3. Runs `grade-guest sqe` on the host: raw SQE bytes of SendMsgZc/SendZc.
#  4. Builds the repo's own io-uring-test crate. rustc error = FAIL.
#  5. Boots each kernel with the guest program.
# Prints one line per step/kernel and a final PASS / FAIL / ENV (exit 0 / 1 / 2).
# FAIL wins over ENV. Logs go to $GRADE_LOGS (default $TMPDIR/io-uring-sendmsg-fixed-grade)/<time>-<repo name>/.
set -u

repo=$(realpath "$1") || { echo "ENV: no repo $1"; exit 2; }
grade=$(dirname "$(realpath "$0")")
R=$(cd "$grade/../../../.." && pwd)  # eval repo root
logroot=${GRADE_LOGS:-${TMPDIR:-/tmp}/io-uring-sendmsg-fixed-grade}
kroot=$R/evals/runs/kernels
harness=$R/evals/vm/run.sh
# kernel:mode   (old = v6.13/v6.14: fixed-buffer SENDMSG_ZC must give -EINVAL)
kernels=${GRADE_KERNELS:-"v6.13:old v6.14:old v6.15:new v6.16:new v7.3:new"}

logs=$logroot/$(date +%Y%m%d-%H%M%S)-$(basename "$repo")
mkdir -p "$logs/build" "$logs/src"
target=$logs/target
trap 'rm -rf "$target"' EXIT
tar -C "$repo" --exclude=./target --exclude=./.git -cf - . | tar -C "$logs/src" -xf -
sed -e "s|@REPO@|$logs/src|" -e "s|@PROG@|$grade/prog|" "$grade/prog/Cargo.toml.in" > "$logs/build/Cargo.toml"

echo "repo: $repo"
echo "logs: $logs"
fail=0 env=0

# rustc error -> 1, other build problem -> 2
classify_build() {
	# Only a rustc diagnostic is the code's fault: an "error" line followed by a
	# " --> file:line" location (this covers error[E...] and compile_error!).
	# Linker failures, OOM kills and full disks also print "could not compile",
	# have no source location, and are ENV.
	if awk '/^error/{e=4} e&&/^ *--> /{f=1} e{e--} END{exit !f}' "$1" &&
		! grep -q 'no matching package\|failed to load source\|failed to select a version\|attempting to make an HTTP request' "$1"; then
		return 1
	fi
	return 2
}
show_errors() { grep -A12 '^error' "$1" | head -40 | sed 's/^/    /'; }

# --- grader program ----------------------------------------------------------
if ! (cd "$logs/build" && CARGO_TARGET_DIR=$target RUSTFLAGS="-C target-feature=+crt-static" \
	cargo build -j4 --release --offline --target x86_64-unknown-linux-gnu) > "$logs/build.log" 2>&1; then
	classify_build "$logs/build.log"
	if [ $? = 1 ]; then
		echo "build: does not compile against the grader:"
		show_errors "$logs/build.log"
		echo FAIL
		exit 1
	fi
	echo "build: setup problem, see $logs/build.log"
	tail -20 "$logs/build.log" | sed 's/^/    /'
	echo ENV
	exit 2
fi
bin=$logs/grade-guest
cp "$target/x86_64-unknown-linux-gnu/release/grade-guest" "$bin"

# --- SQE bytes (host, no kernel) ---------------------------------------------
"$bin" sqe > "$logs/sqe.log" 2>&1
if grep -q '^GUEST-RESULT PASS' "$logs/sqe.log"; then
	echo "sqe-bytes: pass ($(sed -n 's/.*ok (\(.*\))/\1/p' "$logs/sqe.log"))"
else
	echo "sqe-bytes: fail ($(grep -c 'FAIL:' "$logs/sqe.log") entries differ)"
	grep 'FAIL:' "$logs/sqe.log" | head -6 | sed 's/^/    /'
	fail=1
fi

# --- the repo's own io-uring-test crate --------------------------------------
if (cd "$logs/src" && CARGO_TARGET_DIR=$target cargo build -j4 --offline -p io-uring-test) > "$logs/test-crate.log" 2>&1; then
	echo "io-uring-test: builds"
else
	classify_build "$logs/test-crate.log"
	if [ $? = 1 ]; then
		echo "io-uring-test: does not compile:"
		show_errors "$logs/test-crate.log"
		fail=1
	else
		echo "io-uring-test: ENV (build setup problem, see $logs/test-crate.log)"
		env=1
	fi
fi

# --- VMs -----------------------------------------------------------------------
for km in $kernels; do
	k=${km%%:*} mode=${km#*:}
	img=$kroot/$k/vmlinuz
	if [ ! -f "$img" ]; then
		echo "$k: ENV (no kernel image at $img)"
		env=1
		continue
	fi
	extra=$logs/extra-$k
	mkdir -p "$extra"
	cp "$bin" "$extra/grade-guest"
	echo "/grade-guest $mode" > "$extra/cmds"
	log=$logs/vm-$k.log
	VM_EXTRA=$extra "$harness" "$grade/vm-case" "$img" > "$log" 2>&1
	# A boot that printed nothing at all happened once in ~150 boots (empty log,
	# returned at once) and passed on rerun; retry that case once.
	if [ ! -s "$log" ]; then
		echo "$k: empty VM log, retrying the boot once" >> "$logs/retries"
		VM_EXTRA=$extra "$harness" "$grade/vm-case" "$img" > "$log" 2>&1
	fi
	if ! grep -q '=== KERNEL' "$log"; then
		echo "$k: ENV (VM did not boot, see $log)"
		env=1
	elif ! grep -q '^--- \(EXIT\|SIGNAL\)' "$log"; then
		# The guest prints `--- EXIT n` / `--- SIGNAL n` when the program ends
		# (it has a 60 s alarm). `=== DONE` itself is not checked: the kernel's
		# "reboot: Power down" line can land in the middle of it on the console.
		echo "$k: ENV (guest program did not finish within the harness timeout, see $log)"
		env=1
	elif grep -q '^GUEST-RESULT PASS' "$log" && grep -q '^--- EXIT 0' "$log"; then
		echo "$k ($mode): pass ($(grep -c '^CHECK .*: ok' "$log") checks ok)"
	else
		echo "$k ($mode): fail"
		grep -E '^CHECK .*FAIL|^--- (EXIT [1-9]|SIGNAL)|panicked' "$log" | head -8 | sed 's/^/    /'
		fail=1
	fi
done

if [ $fail = 1 ]; then echo FAIL; exit 1; fi
if [ $env = 1 ]; then echo ENV; exit 2; fi
echo PASS
exit 0
