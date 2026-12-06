#!/bin/sh
# Usage: facts/run.sh <tokio-rs/io-uring tree at the merged commit> <vmlinuz>
# Builds the probe (every CQE of fixed-buffer SENDMSG_ZC and SEND_ZC cases) and
# runs it as the guest's only command.
set -eu
case_dir=$(dirname "$(dirname "$(realpath "$0")")")
R=$(cd "$case_dir/../../.." && pwd)
repo=$(realpath "$1") kernel=$(realpath "$2")
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/probe/src" "$tmp/extra"
cp "$case_dir/facts/src/main.rs" "$tmp/probe/src/"
sed "s|@REPO@|$repo|" "$case_dir/facts/Cargo.toml.in" > "$tmp/probe/Cargo.toml"
(cd "$tmp/probe" && CARGO_TARGET_DIR=$tmp/target RUSTFLAGS="-C target-feature=+crt-static" \
	cargo build -q -j4 --release --offline --target x86_64-unknown-linux-gnu)
cp "$tmp/target/x86_64-unknown-linux-gnu/release/probe" "$tmp/extra/"
echo /probe > "$tmp/extra/cmds"
VM_EXTRA=$tmp/extra "$R/evals/vm/run.sh" "$case_dir/grade/vm-case" "$kernel"
