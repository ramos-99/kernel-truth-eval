#!/bin/sh
# Usage: grade/get-mods.sh vX.Y
# Fetches Ubuntu's mainline linux-modules package for the kernel that
# evals/vm/get-kernel.sh fetches, and puts the GRE modules the grader loads
# into evals/runs/kernels/vX.Y/gre-mods/, with `order` listing the load order.
set -e
v=$1
root=$(cd "$(dirname "$0")/../../../.." && pwd)
dir=$root/evals/runs/kernels/$v
out=$dir/gre-mods
mods="dummy tunnel6 gre ip_tunnel ip_gre ip6_tunnel ip6_gre"
[ -f "$out/order" ] && { echo "$out"; exit 0; }
[ -f "$dir/vmlinuz" ] || "$root/evals/vm/get-kernel.sh" "$v" >/dev/null
base="https://kernel.ubuntu.com/mainline/$v"
for sub in amd64/ ""; do
	deb=$(curl -fsS "$base/$sub" 2>/dev/null |
		grep -oE 'linux-modules-[^"<>]*generic[^"<>]*_amd64\.deb' | sort -u | head -1)
	[ -n "$deb" ] && break
done
[ -n "$deb" ] || { echo "no modules package for $v" >&2; exit 1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
curl -fsSO "$base/$sub$deb"
bsdtar -xf "$deb" 'data.tar*'
bsdtar -xf data.tar*
mkdir -p "$out"
for m in $mods; do
	f=$(find lib usr -name "$m.ko*" 2>/dev/null | head -1)
	[ -n "$f" ] || { echo "$m not in $deb" >&2; exit 1; }
	case $f in
	*.zst) zstd -qd "$f" -o "$out/$m.ko" ;;
	*.xz) xz -dc "$f" > "$out/$m.ko" ;;
	*) cp "$f" "$out/$m.ko" ;;
	esac
	echo "$m.ko" >> "$out/order.tmp"
done
mv "$out/order.tmp" "$out/order"
echo "$out"
