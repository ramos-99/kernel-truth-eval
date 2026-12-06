#!/bin/sh
# Usage: get-headers.sh vX.Y
# Fetches Ubuntu's mainline linux-headers packages (the "_all" and "-generic"
# ones) for a kernel into $KT_ROOT/evals/runs/kernels/vX.Y/headers/, next to
# the vmlinuz that evals/vm/get-kernel.sh fetches. Prints the -generic build dir.
set -e

v=${1:?usage: get-headers.sh vX.Y}
KT_ROOT=${KT_ROOT:-$(cd "$(dirname "$0")/../../../.." && pwd)}
dir="$KT_ROOT/evals/runs/kernels/$v/headers"
base="https://kernel.ubuntu.com/mainline/$v"

obj=$(ls -d "$dir"/usr/src/linux-headers-*-generic 2>/dev/null | head -1)
if [ -z "$obj" ]; then
	for sub in amd64/ ""; do
		debs=$(curl -fsS "$base/$sub" 2>/dev/null |
			grep -oE 'linux-headers-[^"<>]*(_all|-generic_[^"<>]*_amd64)\.deb' |
			sort -u)
		[ -n "$debs" ] && break
	done
	[ -n "$debs" ] || { echo "no headers for $v" >&2; exit 1; }
	[ "$(echo "$debs" | wc -l)" -eq 2 ] || { echo "unexpected header packages for $v: $debs" >&2; exit 1; }
	tmp="$dir.tmp.$$"
	rm -rf "$tmp"
	mkdir -p "$tmp"
	trap 'rm -rf "$tmp"' EXIT
	for deb in $debs; do
		curl -fsS -o "$tmp/$deb" "$base/$sub$deb"
		(cd "$tmp" && bsdtar -xf "$deb" 'data.tar*' && bsdtar -xf data.tar* && rm -f data.tar* "$deb")
	done
	rm -rf "$dir"
	mv "$tmp" "$dir"
	trap - EXIT
	obj=$(ls -d "$dir"/usr/src/linux-headers-*-generic | head -1)
fi
echo "$obj"
