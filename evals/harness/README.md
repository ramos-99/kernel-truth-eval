# Harness

Scripts that run one headless Claude Code session on a case, in each arm.

- `run.sh CASE ARM` clones the case's parent checkout and runs `claude -p` on it in a bwrap sandbox. ARM is `none` (the task only), `sentence` (the task plus one sentence about checking kernel source), or `skill` (the skill from the skill repo at `SKILL_REF`, invoked in the prompt).
- `run-one.sh CASE ARM` does the same under a memory limit, after waiting for free memory. Use it for real runs.
- `resume.sh RUN MINUTES` resumes a session killed by the time limit. It is for development only: a resumed run is not a result.

Each run goes to `$KT_LAB/headless/CASE-ARM$TAG-novm/`: `prompt.txt`, `out.json` (the session's result and cost), `err.txt`, the model's changes in `repo/`, and for the skill arm `skill-ref.txt`, `skill-commit.txt` and the skill as it was after the run. The session transcript is under `~/.claude/projects/`.

## Setup

- `KT_LAB` (default `~/research/kt-eval`) holds `cases/CASE/repo`, a clone of each case's project at the commit named in its case.md, and `headless/` for the runs.
- `KT_SKILL_REPO` (default `~/research/kernel-truth`) is the skill repo.
- Needs bwrap, git, systemd user scopes, and Claude Code logged in.

The sandbox hides this repo, the skill repo, the rest of the lab, other Claude Code projects, the Claude Code scratch directory and anything in `KT_HIDE` (by default `~/dev` if it exists), so a run can't read the answers, the grader or another run.

## Example

```
RUN_MIN=90 TAG=9 SKILL_REF=main CAP=10G NEED=10500 evals/harness/run-one.sh scx-cidland-eevdf skill
evals/harness/run-one.sh kubearmor-lsm-audit none
```

Grade each run as its case.md says, on a copy of `repo/` outside the run directory.
