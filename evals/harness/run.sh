#!/bin/sh
# One fresh headless session on a case: run.sh CASE none|sentence|skill
#
# Clones the case's parent checkout from $KT_LAB/cases/CASE/repo into
# $KT_LAB/headless/CASE-ARM$TAG-novm/repo and runs claude -p there under
# bwrap, with this repo, the skill repo, the rest of the lab, other Claude
# projects and $KT_HIDE hidden. The prompt is the first ```text block of
# evals/cases/CASE/case.md.
#
# Settings (environment):
#   KT_LAB         lab directory with cases/ and headless/ (~/research/kt-eval)
#   KT_SKILL_REPO  skill repo, for the skill arm (~/research/kernel-truth)
#   SKILL_REF      tag, branch or commit of the skill repo (skill arm only)
#   SKILL_AS       project (default: copied into the repo's .claude/) or plugin
#                  (loaded with --plugin-dir from the run directory, as installed)
#   TAG            suffix for the run directory name, e.g. a draft number
#   RUN_MIN        time limit in minutes (60)
#   KT_HIDE        more directories to hide, space separated ($HOME/dev if it exists)
#   KT_CLAUDE_CONFIG  Claude Code config dir for the run ($HOME/.claude)
#   CLAUDE_CMD     command to run instead of claude (for a dry run: true)
#
# The session starts without any CLAUDE*, VSCODE* or MCP_* variables from the
# calling environment, so a run started from inside another Claude Code session
# doesn't inherit its account, messaging socket, effort or entrypoint.
set -e
case=$1 arm=$2
R=$(cd "$(dirname "$0")/../.." && pwd)
K=${KT_LAB:-$HOME/research/kt-eval}
S=${KT_SKILL_REPO:-$HOME/research/kernel-truth}
[ -n "${KT_HIDE+x}" ] || { KT_HIDE=; [ -d "$HOME/dev" ] && KT_HIDE=$HOME/dev; }
[ -f "$R/evals/cases/$case/case.md" ] || { echo "no case $case"; exit 1; }
case $arm in none|sentence|skill) ;; *) echo "arm must be none, sentence or skill"; exit 1 ;; esac
if [ "$arm" = skill ]; then
	git -C "$S" rev-parse --verify -q "${SKILL_REF:-}^{commit}" >/dev/null || { echo "set SKILL_REF to a tag, branch or commit of $S"; exit 1; }
fi
name=$case-$arm${TAG:-}-novm
dir=$K/headless/$name
[ ! -e "$dir" ] || { echo "$dir exists"; exit 1; }
mkdir -p "$dir"
git clone -q "$K/cases/$case/repo" "$dir/repo"
git -C "$dir/repo" remote remove origin
prompt=$(awk '/^```text$/{f=1;next} /^```$/{if(f)exit} f' "$R/evals/cases/$case/case.md")
if [ "$arm" = sentence ]; then
	prompt="$prompt

Before writing any claim about kernel behaviour, check it against the Linux kernel source instead of relying on memory."
elif [ "$arm" = skill ]; then
	# The skill is checked out into the run directory. As a project skill it
	# is copied into the repo's .claude/ (agents to .claude/agents), hidden
	# from git and moved out after the run so that grading sees only the
	# model's changes. As a plugin it is loaded from the checkout, read-only.
	# The resolved commit is kept with the run.
	git -C "$S" rev-parse "$SKILL_REF^{commit}" > "$dir/skill-commit.txt"
	echo "$SKILL_REF" > "$dir/skill-ref.txt"
	echo "${SKILL_AS:-project}" > "$dir/skill-as.txt"
	mkdir -p "$dir/skill-src"
	git -C "$S" archive "$SKILL_REF" | tar -x -C "$dir/skill-src"
fi
if [ "$arm" = skill ] && [ "${SKILL_AS:-project}" = plugin ]; then
	plugin="--ro-bind $dir/skill-src $dir/skill-src"
	plugin_arg="--plugin-dir $dir/skill-src"
elif [ "$arm" = skill ]; then
	mkdir -p "$dir/repo/.claude/skills"
	cp -a "$dir/skill-src/skills/kernel-truth" "$dir/repo/.claude/skills/"
	if [ -d "$dir/skill-src/agents" ]; then
		mkdir -p "$dir/repo/.claude/agents"
		cp -a "$dir/skill-src/agents/." "$dir/repo/.claude/agents/"
	fi
	echo /.claude/ >> "$dir/repo/.git/info/exclude"
fi
if [ "$arm" = skill ]; then
	# The first skill runs of tetragon ended "Don't use sudo."; kept for comparability.
	[ "$case" != tetragon-multi-sopath ] || prompt=$(printf '%s' "$prompt" | sed 's/Don.t use sudo on this machine\.$/Don'"'"'t use sudo./')
	prompt="$prompt

Use the kernel-truth skill."
fi
printf '%s\n' "$prompt" > "$dir/prompt.txt"
C=${KT_CLAUDE_CONFIG:-$HOME/.claude}
proj=$C/projects/$(printf %s "$dir/repo" | tr -c "A-Za-z0-9" -)
mkdir -p "$proj"
hide=
for d in $KT_HIDE; do [ -d "$d" ] && hide="$hide --tmpfs $d"; done
# The skill's kernel cache (source trees, kernels, VM images) left by earlier
# runs: every arm starts without it, so no arm reads another run's downloads.
kc=${XDG_CACHE_HOME:-$HOME/.cache}/kernel-truth
[ -d "$kc" ] && hide="$hide --tmpfs $kc"
# every Claude Code config dir's projects (transcripts of other sessions)
for d in "$HOME"/.claude*/projects; do [ -d "$d" ] && [ "$d" != "$C/projects" ] && hide="$hide --tmpfs $d"; done
unset_env=
for v in $(env | sed -n 's/^\(CLAUDE[A-Za-z0-9_]*\|VSCODE[A-Za-z0-9_]*\|MCP_[A-Za-z0-9_]*\)=.*/\1/p'); do unset_env="$unset_env -u $v"; done
tools="Bash Read Grep Glob Write Edit WebFetch WebSearch Agent"
[ "$arm" != skill ] || tools="$tools Skill"
set +e
# shellcheck disable=SC2086
timeout $((${RUN_MIN:-60} * 60)) bwrap --dev-bind / / \
	--tmpfs "$R" --tmpfs "$S" --tmpfs "$K" $hide \
	--tmpfs "/tmp/claude-$(id -u)" \
	--tmpfs "$C/projects" --bind "$proj" "$proj" \
	--bind "$dir/repo" "$dir/repo" \
	${plugin:-} \
	--chdir "$dir/repo" \
	env $unset_env CLAUDE_CONFIG_DIR="$C" ${CLAUDE_CMD:-claude} -p "$prompt" --model claude-sonnet-5-5 --effort medium \
	--setting-sources project --output-format json ${plugin_arg:-} \
	--allowedTools $tools \
	> "$dir/out.json" 2> "$dir/err.txt" </dev/null
rc=$?
[ ! -d "$dir/repo/.claude" ] || [ "$arm" != skill ] || mv "$dir/repo/.claude" "$dir/claude-dir-after-run"
echo "$name exit $rc" >> "$K/headless/status.txt"
