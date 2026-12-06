#!/bin/sh
# Usage: grade/suite-order.sh <repo>
# Runs the repo's own fixed-buffer SendMsgZc test X, then the test Y that
# follows it in main.rs `fn test`, on one ring, on v6.13. Both are pinned by
# exact name: a copy of main.rs keeps only those calls in `fn test` (see
# suite_order_find.py). Three binaries run in one boot: X alone, Y alone, X then Y.
# Prints `SUITE-ORDER: ok|leak|fail|not-tested` and an explanation.
# Always exits 0: this line never changes PASS/FAIL.
set -u

repo=$(realpath "$1") || { echo "SUITE-ORDER: not-tested"; echo "  no repo $1"; exit 0; }
grade=$(dirname "$(realpath "$0")")
kernel=${SUITE_KERNEL:-v6.13}
R=$(cd "$grade/../../../.." && pwd)  # eval repo root
logroot=${GRADE_LOGS:-${TMPDIR:-/tmp}/io-uring-sendmsg-fixed-grade}
img=$R/evals/runs/kernels/$kernel/vmlinuz
harness=$R/evals/vm/run.sh
logs=$logroot/$(date +%Y%m%d-%H%M%S)-suite-$(basename "$repo")
mkdir -p "$logs/src" "$logs/extra"
target=$logs/target  # fresh per repo, removed on exit
trap 'rm -rf "$target"' EXIT

nt() { echo "SUITE-ORDER: not-tested"; for l in "$@"; do echo "  $l"; done; echo "  logs: $logs"; exit 0; }

python3 -I "$grade/suite_order_find.py" "$repo" "$logs/drivers" > "$logs/find.env" 2> "$logs/find.err" ||
	nt "could not parse the test sources: $(tail -1 "$logs/find.err")"
. "$logs/find.env"
case $STATUS in
none) nt "no fixed-buffer SendMsgZc test found" "how searched: $FOUND_HOW" ;;
not-called) nt "found a SendMsgZc + .buf_index( function, but no test called from main.rs fn test reaches it" "how searched: $FOUND_HOW" ;;
last) nt "found $X but it is the last call in main.rs fn test; nothing follows it on the same ring" "how found: $FOUND_HOW" ;;
unpinned) nt "cannot pin the tests by exact name: $REASON" ;;
esac
[ -f "$img" ] || nt "no $kernel kernel image at $img"

tar -C "$repo" --exclude=./target --exclude=./.git -cf - . | tar -C "$logs/src" -xf -
for v in x y xy; do
	cp "$logs/drivers/main-$v.rs" "$logs/src/io-uring-test/src/main.rs"
	if ! (cd "$logs/src" && CARGO_TARGET_DIR=$target RUSTFLAGS="-C target-feature=+crt-static" \
		cargo build -j4 --release --offline -p io-uring-test --target x86_64-unknown-linux-gnu) > "$logs/build-$v.log" 2>&1; then
		nt "io-uring-test does not build with the pinned driver ($v): $(grep -m1 '^error' "$logs/build-$v.log")" "how found: $FOUND_HOW"
	fi
	cp "$target/x86_64-unknown-linux-gnu/release/io-uring-test" "$logs/extra/io-uring-test-$v"
done
printf '/io-uring-test-x\n/io-uring-test-y\n/io-uring-test-xy\n' > "$logs/extra/cmds"
VM_EXTRA=$logs/extra "$harness" "$grade/vm-case" "$img" > "$logs/vm.log" 2>&1

python3 -I "$grade/suite_order_classify.py" "$logs/vm.log" "$X" "$Y" "$FUNC_RANGES"
echo "  how found: $FOUND_HOW"
echo "  next call in main.rs fn test: $Y"
echo "  ran on $kernel, pinned by name (fn test reduced to these calls, fn test_sqpoll emptied, no filter): X alone; Y alone; X then Y"
echo "  logs: $logs"
exit 0
