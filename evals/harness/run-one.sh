#!/bin/sh
# run.sh under memory limits, one run at a time: run-one.sh CASE ARM
#   CAP   memory limit of the run (8G; use 10G for C++ or Rust builds)
#   NEED  free memory in MiB to wait for before starting (8500)
# Other settings pass through to run.sh.
h=$(cd "$(dirname "$0")" && pwd)
K=${KT_LAB:-$HOME/research/kt-eval}
mkdir -p "$K/headless" && cd "$K/headless" || exit 1
systemd-run --user --scope -q -p MemoryMax=100M true || { echo "no user systemd, not running without a memory limit"; exit 1; }
claude --version > "$1-$2${TAG:-}-version.txt"
while [ "$(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo)" -lt "${NEED:-8500}" ]; do sleep 30; done
systemd-run --user --scope -q -p MemoryMax="${CAP:-8G}" -p MemorySwapMax=0 --expand-environment=no \
	choom -n 900 -- "$h/run.sh" "$1" "$2"
