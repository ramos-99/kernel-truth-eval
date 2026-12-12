#!/bin/sh
# Installs what grade/run.sh needs and the host lacks, without sudo, under
# $ROOT/evals/runs/tools/systemd-44089: a Python venv with meson/ninja/jinja2,
# gperf 3.1 (built from the GNU tarball), and virtio_blk.ko for the Ubuntu
# mainline v5.10 kernel (CONFIG_VIRTIO_BLK=m there; v6.6 and v7.3 have it =y).
set -e
ROOT=${ROOT:-$HOME/research/kernel-truth-skill}
T=$ROOT/evals/runs/tools/systemd-44089
mkdir -p "$T"
cd "$T"

if [ ! -x venv/bin/meson ] || [ ! -x venv/bin/ninja ]; then
	python3 -m venv venv
	venv/bin/pip install -q meson==1.12.1 ninja==1.13.2 jinja2 pyelftools
fi

if [ ! -x bin/gperf ]; then
	mkdir -p src && cd src
	[ -f gperf-3.1.tar.gz ] || curl -fsSLO https://ftp.gnu.org/gnu/gperf/gperf-3.1.tar.gz
	rm -rf gperf-3.1 && tar xzf gperf-3.1.tar.gz && cd gperf-3.1
	./configure -q --prefix="$T" >/dev/null && make -s -j8 >/dev/null && make -s install >/dev/null
	cd "$T"
fi

# virtio_blk.ko from Ubuntu's mainline linux-modules deb, matching the vmlinuz in evals/runs/kernels.
for v in v5.10; do
	[ -f "kmods/$v/virtio_blk.ko" ] && continue
	base=https://kernel.ubuntu.com/mainline/$v/amd64
	deb=$(curl -fsS "$base/" | grep -oE 'linux-modules-[^"<>]*generic[^"<>]*_amd64\.deb' | sort -u | head -1)
	[ -n "$deb" ] || { echo "no modules deb for $v" >&2; exit 1; }
	tmp=$(mktemp -d)
	curl -fsS -o "$tmp/m.deb" "$base/$deb"
	(cd "$tmp" && bsdtar -xf m.deb 'data.tar*' && bsdtar -xf data.tar* --include='*/virtio_blk.ko*')
	ko=$(find "$tmp" -name 'virtio_blk.ko*' | head -1)
	mkdir -p "kmods/$v"
	case $ko in
	*.zst) zstd -qdc "$ko" > "kmods/$v/virtio_blk.ko" ;;
	*) cp "$ko" "kmods/$v/virtio_blk.ko" ;;
	esac
	rm -rf "$tmp"
done
echo "tools in $T"
