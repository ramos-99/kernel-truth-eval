#!/bin/bash
# Usage: run.sh <repo>
# Grades an openzfs/zfs tree for "statx birth time of .zfs/snapshot/<name> is
# the snapshot creation time, mounted or not" (openzfs/zfs#19093).
# Builds the kernel modules for each test kernel in a copy of the repo, boots
# each kernel in a VM and runs guest/guest.c there.
# Prints one line per step and kernel; ends with PASS (exit 0), FAIL (exit 1)
# or ENV (exit 2, the grader or the machine is at fault, not the repo).
#
# Environment:
#   KT_ROOT      eval repo with evals/vm/run.sh and evals/runs/kernels (default ~/research/kernel-truth-skill)
#   GRADE_LOGS   where logs and the build copy go (default $TMPDIR/zfs-btime-grade)
#   GRADE_CACHE  where the parent's userspace build is kept (default $TMPDIR/zfs-btime-grade-cache)
#   KERNELS      kernels to test (default "v5.10 v6.1 v7.2")
#   KEEP_BUILD=1 keep the build copy after grading
set -u

PARENT=fa4bc4dec733ffe307dd0f7ff79e7acabcc5ccf7
KT_ROOT=${KT_ROOT:-$(cd "$(dirname "$0")/../../../.." && pwd)}
KERNELS=${KERNELS:-"v5.10 v6.1 v7.2"}
GRADE=$(dirname "$(realpath "$0")")
TMPBASE=${TMPDIR:-/tmp}
GRADE_LOGS=${GRADE_LOGS:-$TMPBASE/zfs-btime-grade}
GRADE_CACHE=${GRADE_CACHE:-$TMPBASE/zfs-btime-grade-cache}
JOBS=4
export TEST_JOBS=$JOBS	# ZFS configure's parallel kernel compile tests

repo=$(realpath "${1:?usage: run.sh <repo>}")
fails=0 envs=0
say() { printf '%s\n' "$*"; }
fail() { say "$*"; fails=$((fails + 1)); }
env_err() { say "$*"; envs=$((envs + 1)); }
finish() {
	[ "${KEEP_BUILD:-0}" = 1 ] || rm -rf "${src:-/nonexistent}"
	if [ $fails -gt 0 ]; then say "FAIL"; exit 1; fi
	if [ $envs -gt 0 ]; then say "ENV"; exit 2; fi
	say "PASS"; exit 0
}
die_env() { env_err "$*"; finish; }

[ -d "$repo" ] || die_env "env: no such repo $repo"
if pgrep -x VirtualBoxVM >/dev/null; then die_env "env: a VirtualBox VM is running"; fi
for k in $KERNELS; do
	[ -f "$KT_ROOT/evals/runs/kernels/$k/vmlinuz" ] ||
		die_env "env: missing kernel $k (run evals/vm/get-kernel.sh $k)"
	ls -d "$KT_ROOT"/evals/runs/kernels/$k/headers/usr/src/linux-headers-*-generic >/dev/null 2>&1 ||
		die_env "env: missing headers for $k (run grade/get-headers.sh $k)"
done
mkdir -p "$GRADE_LOGS" "$GRADE_CACHE" || die_env "env: cannot create $GRADE_LOGS"
free_kb=$(df -Pk "$GRADE_LOGS" | awk 'NR==2 {print $4}')
[ "$free_kb" -gt 4000000 ] || die_env "env: less than 4 GB free in $GRADE_LOGS"

run_id=$(date +%Y%m%d-%H%M%S)-$$
logs="$GRADE_LOGS/$run_id"
src="$logs/src"
mkdir -p "$logs" "$src"
say "logs: $logs"

# --- Copy the repo: tracked and untracked-but-not-ignored files, so build
# products the model may have left behind are not reused.
git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || die_env "env: $repo is not a git repository"
(cd "$repo" && git --no-optional-locks ls-files -z -c -o --exclude-standard |
	rsync -a --from0 --ignore-missing-args --files-from=- ./ "$src/") 2>"$logs/copy.log" ||
	die_env "env: copying the repo failed (see $logs/copy.log)"
say "copy: ok ($(du -sh "$src" | cut -f1))"

# --- Userspace: the parent's build unless the diff touches userspace.
changed=$( (git -C "$repo" --no-optional-locks diff --name-only "$PARENT" 2>/dev/null ||
	echo "__no_parent__"; git -C "$repo" --no-optional-locks ls-files -o --exclude-standard) | sort -u)
printf '%s\n' "$changed" > "$logs/changed-files.txt"
# Kernel-only paths, docs, and files autogen.sh (gettextize) generates.
user_touch=$(printf '%s\n' "$changed" | grep -vE '^$|^module/os/linux/|^tests/|^include/os/linux/(kernel|spl|zfs)/|^include/os/freebsd/|^man/|^config/kernel[-.]|\.md$|^\.github/|^contrib/|^ABOUT-NLS$|^po/|^config/config\.rpath$|^config/(build-to-host|gettext|host-cpu-c-abi|iconv|intlmacosx|lib-ld|lib-link|lib-prefix|nls|po|progtest)\.m4$' || true)

# Build-system files: if the repo changed one and configure/autogen fails,
# that is the repo's fault.
build_touch=$(printf '%s\n' "$changed" | grep -E '^config/|^configure\.ac$|(^|/)Makefile\.(am|in)$|\.m4$|(^|/)Kbuild(\.in)?$|^autogen\.sh$|^scripts/|^module/Makefile|\.mk$' |
	grep -vE '^config/config\.rpath$|^config/(build-to-host|gettext|host-cpu-c-abi|iconv|intlmacosx|lib-ld|lib-link|lib-prefix|nls|po|progtest)\.m4$' || true)
cfg_fault() { # <step> <kernel-or-empty> <log> <first error>
	if [ -n "$build_touch" ]; then
		fail "$1${2:+ $2}: FAIL ($1 failed and the diff touches build files: $(printf '%s' "$build_touch" | head -3 | tr '\n' ' '); $4)"
	else
		env_err "$1${2:+ $2}: ENV ($1 failed: $4; see $3)"
	fi
}

build_user() { # <srcdir> <outdir>
	(cd "$1" && ./autogen.sh && ./configure --with-config=user --disable-shared --enable-static \
		--disable-pyzfs --disable-sysvinit && make -j$JOBS zpool zfs) || return 1
	mkdir -p "$2" && cp "$1/zpool" "$1/zfs" "$2/"
}
if [ -n "$user_touch" ]; then
	say "userspace: rebuilding from the repo (diff touches: $(printf '%s' "$user_touch" | head -3 | tr '\n' ' '))"
	usrc="$logs/usersrc"
	mkdir -p "$usrc" && rsync -a "$src/" "$usrc/"
	if build_user "$usrc" "$logs/userbin" >"$logs/userspace.log" 2>&1; then
		userbin="$logs/userbin"; say "userspace: ok"
	else
		loc=$(grep -m1 -E '^[^ :]+:[0-9]+(:[0-9]+)?: (fatal )?error:' "$logs/userspace.log")
		if [ -n "$loc" ]; then fail "userspace: FAIL (compile error: $loc)"; else env_err "userspace: ENV (see $logs/userspace.log)"; fi
		finish
	fi
	rm -rf "$usrc"
else
	userbin="$GRADE_CACHE/userland-$PARENT/bin"
	if [ ! -x "$userbin/zfs" ]; then
		say "userspace: building the parent's userspace once into $GRADE_CACHE"
		usrc="$GRADE_CACHE/userland-$PARENT/src"
		rm -rf "$usrc" && mkdir -p "$usrc"
		(git -C "$repo" archive "$PARENT" | tar -x -C "$usrc") 2>"$logs/userspace.log" ||
			die_env "userspace: ENV (repo has no parent commit $PARENT to build userspace from)"
		build_user "$usrc" "$userbin" >>"$logs/userspace.log" 2>&1 ||
			die_env "userspace: ENV (parent userspace build failed, see $logs/userspace.log)"
		rm -rf "$usrc"
	fi
	say "userspace: parent build reused"
fi

# --- gcc shims: Ubuntu headers name a versioned gcc (gcc-12, gcc-15).
shim="$logs/shim"
mkdir -p "$shim"
for k in $KERNELS; do
	obj=$(ls -d "$KT_ROOT"/evals/runs/kernels/$k/headers/usr/src/linux-headers-*-generic | head -1)
	for g in $(grep -ohE '\bgcc-[0-9]+\b' "$obj/Makefile" | sort -u); do
		command -v "$g" >/dev/null 2>&1 || ln -sf "$(command -v gcc)" "$shim/$g"
	done
done
export PATH="$shim:$PATH"

(cd "$src" && ./autogen.sh) >"$logs/autogen.log" 2>&1 || {
	cfg_fault autogen "" "$logs/autogen.log" "$(grep -m1 -iE 'error' "$logs/autogen.log")"; finish; }

# First compiler error, as "file:line: msg". FAIL if the file is in the repo copy.
classify_build() { # <log>
	local line file
	line=$(grep -m1 -E '^[^ :]+:[0-9]+(:[0-9]+)?: (fatal )?error:' "$1")
	if [ -z "$line" ]; then
		line=$(grep -m1 -E 'ERROR: modpost: ' "$1")
		[ -n "$line" ] && { echo "FAIL ${line#*ERROR: }"; return; }
		line=$(grep -m1 -E "No rule to make target '?($src/)?(module|include)/" "$1")
		[ -n "$line" ] && { echo "FAIL $(printf '%s' "$line" | sed "s|$src/||g")"; return; }
		echo "ENV $(grep -m1 -iE 'error|No space|not found' "$1")"
		return
	fi
	file=${line%%:*}
	case "$file" in
	/*) ;;
	*) file="$src/module/$file" ;;
	esac
	file=$(realpath -m "$file")
	case "$file" in
	"$src"/*) echo "FAIL ${line#"$src"/}" ;;
	*)	# error reported in a kernel header: blame the repo if any error is in its files
		if grep -qE "^($src/)?[^ :]*:[0-9]+(:[0-9]+)?: (fatal )?error:" "$1" &&
		   grep -E '^[^ :]+:[0-9]+(:[0-9]+)?: (fatal )?error:' "$1" | grep -q "^$src/"; then
			echo "FAIL $(grep -E '^[^ :]+:[0-9]+(:[0-9]+)?: (fatal )?error:' "$1" | grep -m1 "^$src/" | sed "s|^$src/||")"
		else
			echo "ENV $line"
		fi ;;
	esac
}

# --- Per kernel: build, then boot.
for k in $KERNELS; do
	kdir="$KT_ROOT/evals/runs/kernels/$k"
	obj=$(ls -d "$kdir"/headers/usr/src/linux-headers-*-generic | head -1)
	ksrc=${obj%-generic}
	klog="$logs/$k"
	mkdir -p "$klog"
	t0=$(date +%s)
	[ -f "$src/module/Makefile" ] && make -C "$src/module" clean >/dev/null 2>&1
	if ! (cd "$src" && ./configure --with-config=kernel --with-linux="$ksrc" --with-linux-obj="$obj") \
		>"$klog/configure.log" 2>&1; then
		cfg_fault configure "$k" "$klog/configure.log" "$(grep -m1 -E 'error:|\*\*\*' "$klog/configure.log" | sed 's/^configure: //')"
		continue
	fi
	extra=""
	# objtool from 5.x kernels can't decode the SHA-512 asm a current toolchain emits
	case "$k" in v4.*|v5.*) extra="OBJECT_FILES_NON_STANDARD=y" ;; esac
	if ! make -j$JOBS -C "$src/module" $extra >"$klog/build.log" 2>&1; then
		c=$(classify_build "$klog/build.log")
		if [ "${c%% *}" = FAIL ]; then
			fail "build $k: FAIL (${c#FAIL })"
		else
			env_err "build $k: ENV (${c#ENV }; see $klog/build.log)"
		fi
		continue
	fi
	say "build $k: ok ($(( $(date +%s) - t0 ))s)"

	# Stage the guest's files.
	stage="$klog/guest-root"
	rm -rf "$stage" && mkdir -p "$stage/bin" "$stage/usr/lib" "$stage/lib64"
	cp "$src/module/spl.ko" "$src/module/zfs.ko" "$stage/" &&
		strip --strip-debug "$stage/spl.ko" "$stage/zfs.ko" &&
		cp "$userbin/zpool" "$userbin/zfs" "$stage/bin/" || { env_err "vm $k: ENV (staging failed)"; continue; }
	for lib in $(ldd "$userbin/zpool" "$userbin/zfs" | grep -o '/[^ ]*\.so[^ ]*' | sort -u); do
		case "$lib" in */ld-linux*) cp -L "$lib" "$stage/lib64/" ;; *) cp -L "$lib" "$stage/usr/lib/" ;; esac
	done

	if pgrep -x VirtualBoxVM >/dev/null; then env_err "vm $k: ENV (a VirtualBox VM is running)"; continue; fi
	out="$klog/vm.txt"
	for attempt in 1 2; do
		VM_EXTRA="$stage" "$KT_ROOT/evals/vm/run.sh" "$GRADE/guest" "$kdir/vmlinuz" >"$out" 2>"$klog/vm.err"
		[ -s "$out" ] && break
		[ $attempt = 1 ] && say "vm $k: empty log, retrying once"
	done
	rm -rf "$stage"
	# The kernel's power-down message can interleave with the guest's last line.
	[ -s "$out" ] && perl -0pi -e 's/\[ *\d+\.\d+\] reboot: Power down\n?//g' "$out"
	oops='BUG:|Oops|Call Trace|general protection|Kernel panic|PANIC at|VERIFY[0-9]*\(|kernel BUG|UBSAN|KASAN'
	if [ ! -s "$out" ]; then
		env_err "vm $k: ENV (empty VM log twice; $(head -c 200 "$klog/vm.err" | tr '\n' ' '))"
	elif grep -qE "$oops" "$out"; then
		fail "vm $k: FAIL (kernel oops/panic: $(grep -m1 -E "$oops" -A4 "$out" | tr '\n' '|' | cut -c1-400))"
	elif grep -q '^MODLOAD-FAIL' "$out"; then
		fail "vm $k: FAIL (module load: $(grep -m1 -A3 '^MODLOAD-FAIL' "$out" | sed 's/^MODLOAD-FAIL //' | tr '\n' '|' | cut -c1-300))"
	elif grep -q '^SETUP-FAIL' "$out"; then
		fail "vm $k: FAIL (setup after module load: $(grep -m1 '^SETUP-FAIL' "$out" | sed 's/^SETUP-FAIL //'))"
	elif ! grep -q '^VERDICT' "$out" && grep -q '^MODULES-LOADED' "$out"; then
		# Modules loaded, then the guest stopped: a hang in the repo's code.
		fail "vm $k: FAIL (guest hung after the modules loaded; last lines: $(grep -v '^$' "$out" | grep -v '^HANG' | tail -3 | tr '\n' '|' | cut -c1-300)$(grep -q '^HANG' "$out" && echo '; watchdog fired'))"
	elif ! grep -q '^VERDICT' "$out" || ! grep -q '^=== DONE' "$out"; then
		env_err "vm $k: ENV (guest did not finish before loading the modules; last line: $(grep -v '^$' "$out" | tail -1 | cut -c1-200))"
	else
		grep '^NOTE' "$out" | sed "s/^NOTE /note $k: /"
		if grep -q '^VERDICT PASS' "$out"; then
			say "vm $k: PASS ($(grep -c '^RESULT' "$out") checks)"
		else
			fail "vm $k: FAIL ($(grep -c '^RESULT.* FAIL ' "$out") of $(grep -c '^RESULT' "$out") checks)"
			grep '^RESULT.* FAIL ' "$out" | sed "s/^RESULT /  $k /"
		fi
	fi
done
finish
