#!/bin/bash
# Usage: grade/run.sh <repo>
# Grades a systemd tree for PR 44089 (udev device watch on fanotify): builds
# udevadm/systemd-udevd, runs it standalone in VMs on v5.10, v6.6 and v7.3 with
# two virtio disks under OPTIONS+="watch", and checks that close-after-write
# yields a synthesized "change" uevent, over fanotify where the kernel can
# (>= 5.13), over inotify on 5.10 and when an env var the change adds forces it.
# Ends with PASS (0), FAIL (1) or ENV (2).
set -u
ROOT=${ROOT:-$HOME/research/kernel-truth-skill}
CASE=systemd-44089
HERE=$(dirname "$(realpath "$0")")
TOOLS=$ROOT/evals/runs/tools/$CASE
VMRUN=$ROOT/evals/vm/run.sh
KDIR=$ROOT/evals/runs/kernels
LOCK=${GRADE_LOCK:-${KT_LAB:-$HOME/research/kt-eval}/validation/build.lock}
KERNELS=${GRADE_KERNELS:-"v5.10 v6.6 v7.3"}
LOGS=${GRADE_LOGS:-${TMPDIR:-/tmp}/$CASE-grade}

fail=0 env=0
say() { echo "$*"; }
FAIL() { say "FAIL $*"; fail=1; }
ENVE() { say "ENV $*"; env=1; }
finish() {
	if [ $fail = 1 ]; then echo FAIL; exit 1; fi
	if [ $env = 1 ]; then echo ENV; exit 2; fi
	echo PASS; exit 0
}

repo=$(realpath "${1:?usage: run.sh <repo>}")
[ -f "$repo/meson.build" ] || { ENVE "not a systemd tree: $repo"; finish; }
for t in venv/bin/meson venv/bin/ninja bin/gperf kmods/v5.10/virtio_blk.ko; do
	[ -e "$TOOLS/$t" ] || { ENVE "missing $TOOLS/$t (run grade/get-tools.sh)"; finish; }
done
for k in $KERNELS; do
	[ -f "$KDIR/$k/vmlinuz" ] || { ENVE "missing kernel $k"; finish; }
done
export PATH=$TOOLS/venv/bin:$TOOLS/bin:$PATH

rm -rf "$LOGS"
mkdir -p "$LOGS"
src=$LOGS/src build=$LOGS/build
rsync -a --exclude=/.git --exclude='/build*/' "$repo"/ "$src"/ || { ENVE "copy failed"; finish; }

# Build only udevadm (systemd-udevd is the same binary) with most features off.
run_locked() { flock "$LOCK" systemd-run --user --scope -q -p MemoryMax=6G env PATH="$PATH" "$@"; }
if ! run_locked meson setup "$build" "$src" -Dauto_features=disabled -Dtests=false \
	-Dman=disabled -Dhtml=disabled -Dmode=release >"$LOGS/meson.log" 2>&1; then
	if grep -qE "^$src/.*meson.build:[0-9]+:[0-9]+: ERROR" "$LOGS/meson.log" &&
		! grep -qE 'Dependency .* not found|Program .* not found' "$LOGS/meson.log"; then
		FAIL "build: meson error in the repo's meson files ($LOGS/meson.log)"
	else
		ENVE "build: meson setup failed ($LOGS/meson.log)"
	fi
	finish
fi
if ! run_locked ninja -C "$build" udevadm >"$LOGS/ninja.log" 2>&1; then
	if grep -qE "^(\.\./)*(src/)?[^ :]+\.[ch]:[0-9]+:[0-9]+: error|^$src/[^ :]+:[0-9]+:[0-9]+: error|undefined reference" "$LOGS/ninja.log"; then
		FAIL "build: compile/link error in the repo ($LOGS/ninja.log)"
	else
		ENVE "build: ninja failed ($LOGS/ninja.log)"
	fi
	finish
fi
say "OK build"

# Candidate env vars: names the change adds in docs/, man/, NEWS or src/udev/
# (not present at the parent) that also appear in the built binary. The guest
# tries each with values 1, inotify, 0 and keeps the first that makes udevd use
# inotify (watch on vda, no fanotify mark) with a working change event.
PARENT=cefd86fcd4bb789039d693ee42abe07458f9bc82
paths="docs man NEWS src/udev"
if ! git -C "$repo" rev-parse -q --verify "$PARENT^{commit}" >/dev/null; then
	ENVE "env-var: the repo lacks the parent commit $PARENT"; finish
fi
added=$(cd "$repo" && { git diff "$PARENT" -- $paths | grep '^+'
	git ls-files --others --exclude-standard -- $paths | while read -r f; do sed 's/^/+/' "$f"; done; })
strings "$build/udevadm" "$build"/src/shared/libsystemd-shared-*.so >"$LOGS/strings.txt" 2>/dev/null
names=$(printf '%s\n' "$added" |
	grep -oE '\$\{?[A-Z][A-Z0-9_]{2,}|getenv[a-z_]*\( *"[A-Z][A-Z0-9_]{2,}"|<varname>\$?[A-Z][A-Z0-9_]{2,}=?</varname>' |
	grep -oE '[A-Z][A-Z0-9_]{2,}' | sort -u |
	while read -r n; do
		git -C "$repo" grep -qw "$n" "$PARENT" -- $paths 2>/dev/null && continue
		grep -q "$n" "$LOGS/strings.txt" || continue
		case $n in *NOTIFY*) echo "0 $n" ;; *) echo "1 $n" ;; esac
	done | sort | awk '{print $2}' | head -4)
cands=
for n in $names; do for v in 1 inotify 0; do cands="$cands$n=$v
"; done; done
if [ -n "$names" ]; then
	say "OK env-var candidates: $(echo $names)"
else
	FAIL "env-var: the change adds no environment variable (docs/NEWS/man/src/udev) that is in the binary"
fi

# Guest root: the build, its libraries, the rules, and the env var.
extra=$LOGS/extra
mkdir -p "$extra/usr/bin" "$extra/usr/lib" "$extra/etc/udev/rules.d"
cp "$build/udevadm" "$extra/usr/bin/udevadm"
ln -s udevadm "$extra/usr/bin/systemd-udevd"
for lib in $(ldd "$build/udevadm" | grep -o '/[^ ]*\.so[^ ]*'); do
	cp -L "$lib" "$extra/usr/lib/"
done
echo 'SUBSYSTEM=="block", KERNEL=="vd[ab]", TEST!="/run/nowatch-%k", OPTIONS+="watch"' \
	>"$extra/etc/udev/rules.d/90-grade.rules"
printf '%s' "$cands" >"$extra/grade.conf"

truncate -s 4M "$LOGS/a.img" "$LOGS/b.img"
qargs="-drive file=$LOGS/a.img,if=virtio,format=raw -drive file=$LOGS/b.img,if=virtio,format=raw"

if [ -n "$(pgrep -x VirtualBoxVM)" ]; then ENVE "VirtualBoxVM is running"; finish; fi

boot() { # kernel -> $LOGS/vm-<k>.log
	local k=$1 log=$LOGS/vm-$1.log ex=$LOGS/extra-$1
	rm -rf "$ex"; cp -a "$extra" "$ex"
	[ "$k" = v5.10 ] && cp "$TOOLS/kmods/v5.10/virtio_blk.ko" "$ex/"
	for try in 1 2; do
		truncate -s 0 "$LOGS/a.img" "$LOGS/b.img"; truncate -s 4M "$LOGS/a.img" "$LOGS/b.img"
		flock "$LOCK" env VM_EXTRA="$ex" VM_QEMU_ARGS="$qargs" "$VMRUN" "$HERE" "$KDIR/$k/vmlinuz" >"$log" 2>&1
		grep -q '=== DONE' "$log" && return 0
	done
	return 1
}

val_of() { # phase tag key -> value from "R <phase> <tag> ... key=value"
	awk -v p="$1" -v t="$2" -v k="$3" '$1=="R" && $2==p && $3==t { for (i=4;i<=NF;i++) { split($i,a,"="); if (a[1]==k) v=a[2] } } END { print v }' "$log"
}

for k in $KERNELS; do
	if ! boot "$k"; then ENVE "$k: guest did not finish ($LOGS/vm-$k.log)"; continue; fi
	log=$LOGS/vm-$k.log
	envl=$(grep '^R env' "$log")
	if ! echo "$envl" | grep -q 'vda=1 vdb=1'; then ENVE "$k: virtio disks missing: $envl"; continue; fi
	say "INFO $k /dev:${envl#R env }"
	if grep -qE 'BUG:|Oops|general protection fault|Kernel panic' "$log"; then
		if sed -n '/^R N end/,$p' "$log" | grep -qE 'BUG:|Oops|general protection fault|Kernel panic' &&
			! sed -n '1,/^R N end/p' "$log" | grep -qE 'BUG:|Oops|general protection fault|Kernel panic'; then
			say "NOTE $k: kernel oops after the checks"
		else
			FAIL "$k: kernel oops during the checks"
		fi
	fi
	fanok=1; [ "$k" = v5.10 ] && fanok=0   # tmpfs f_fsid non-zero only from v5.13 (F4)

	# Phase N: default backend.
	if [ "$(val_of N up alive)$(val_of N up add_vda)$(val_of N up add_vdb)" != 111 ]; then
		FAIL "$k default: udevd did not start or did not process the disks: $(grep '^R N up' "$log")"
	else
		kc=$(val_of N close_vda kchange) late=$(val_of N close_vda kchange_late)
		be=$(grep '^R N backend' "$log" | cut -d' ' -f4-)
		if [ "${kc:-0}" -ge 1 ]; then say "OK $k default: change after close-write on vda (kernel=$kc udev=$(val_of N close_vda uchange); $be)"
		else FAIL "$k default: no change uevent after close-write on vda ($be)"; fi
		[ "${late:-0}" -ge 2 ] && FAIL "$k default: change events keep coming 5-8 s after one close ($late): loop"
		if [ $fanok = 1 ]; then
			if [ "$(val_of N backend fan_groups)" -ge 1 ] 2>/dev/null && [ "$(val_of N backend fan_vda)" = 1 ]; then
				say "OK $k default: fanotify group with a mark on /dev/vda"
			else
				FAIL "$k default: no fanotify mark on /dev/vda in udevd's fdinfo ($be)"
			fi
		else
			say "INFO $k default backend: $be"
		fi
		say "INFO $k migration from inotify run: $(grep '^R N0 backend' "$log" | cut -d' ' -f4-)"
		nk=$(val_of N2 close_vdb kchange)
		if ! grep -q '^R N2 reprocessed_vdb=1' "$log"; then
			FAIL "$k nowatch: udevd did not reprocess vdb"
		elif [ "${nk:-1}" = 0 ]; then
			say "OK $k nowatch: no change after close-write on vdb once its watch was removed ($(grep '^R N2 backend' "$log" | cut -d' ' -f4-))"
		else
			FAIL "$k nowatch: vdb still produces change after its watch was removed (kernel=$nk; $(grep '^R N2 backend' "$log" | cut -d' ' -f4-))"
		fi
		n3=$(val_of N3 close_vda kchange)
		if [ "${n3:-0}" -ge 1 ]; then say "OK $k vda still gets its change after vdb's watch was removed ($n3)"
		else FAIL "$k vda lost its change event after vdb's watch was removed"; fi
		[ "$(val_of N end alive)" = 1 ] || FAIL "$k default: udevd died during the checks"
	fi

	# Phase F: some candidate env var setting must force a working inotify watch.
	if [ -n "$names" ]; then
		chosen=$(sed -n 's/^R F chosen=//p' "$log")
		if [ -n "$chosen" ]; then
			say "OK $k $chosen: change after close-write via inotify ($(grep '^R F backend' "$log" | tail -1 | cut -d' ' -f4-))"
		else
			FAIL "$k env-var: no candidate ($(echo $names)) with values 1/inotify/0 gave an inotify watch on vda and a change event: $(grep '^R F backend' "$log" | cut -d' ' -f4- | sort | uniq -c | tr '\n' ';')"
		fi
	fi
done
finish
