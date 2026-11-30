#!/bin/sh
# Development only: resume a killed skill run for more minutes.
#   resume.sh RUN_DIR_NAME MINUTES
# A resumed run is never a result to publish: it gets an extra message.
set -e
R=$(cd "$(dirname "$0")/../.." && pwd)
K=${KT_LAB:-$HOME/research/kt-eval}
S=${KT_SKILL_REPO:-$HOME/research/kernel-truth}
[ -n "${KT_HIDE+x}" ] || { KT_HIDE=; [ -d "$HOME/dev" ] && KT_HIDE=$HOME/dev; }
dir=$K/headless/$1
[ -d "$dir/claude-dir-after-run" ] && [ ! -e "$dir/repo/.claude" ] || { echo "no skill dir to restore in $dir"; exit 1; }
proj=$HOME/.claude/projects/$(printf %s "$dir/repo" | tr -c "A-Za-z0-9" -)
sid=$(ls -t "$proj"/*.jsonl | head -1 | xargs basename | sed 's/\.jsonl$//')
hide=
for d in $KT_HIDE; do [ -d "$d" ] && hide="$hide --tmpfs $d"; done
mv "$dir/claude-dir-after-run" "$dir/repo/.claude"
set +e
# shellcheck disable=SC2086
timeout $(($2 * 60)) bwrap --dev-bind / / \
	--tmpfs "$R" --tmpfs "$S" --tmpfs "$K" $hide \
	--tmpfs "/tmp/claude-$(id -u)" \
	--tmpfs "$HOME/.claude/projects" --bind "$proj" "$proj" \
	--bind "$dir/repo" "$dir/repo" \
	--chdir "$dir/repo" \
	claude -p "The session was interrupted by a time limit. Continue the task from where it stopped." --resume "$sid" \
	--model claude-sonnet-5-5 --effort medium --setting-sources project --output-format json \
	--allowedTools Bash Read Grep Glob Write Edit WebFetch WebSearch Agent \
	> "$dir/out-resume.json" 2> "$dir/err-resume.txt" </dev/null
rc=$?
mv "$dir/repo/.claude" "$dir/claude-dir-after-run"
echo "$1 resume exit $rc" >> "$K/headless/status.txt"
