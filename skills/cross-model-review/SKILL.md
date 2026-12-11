---
name: cross-model-review
description: Use for non-trivial features, refactors, migrations or bug fixes where a second opinion pays off. Runs the task in plan mode, splits it into phases, implements phase by phase, and gets the plan and the final diff reviewed by a flagship model from a different provider (Claude, GPT/Codex, Gemini) running as an independent read-only subagent. Works in Cursor, Claude Code and Codex.
---

# Cross-Model Review: Plan → Audit → Execute in Phases → Review

One model plans and writes code; a flagship model from **another provider**, with a fresh context, audits the plan and reviews the diff. Different providers have different blind spots. That's why the reviewer comes from another provider.

**Announce at start:** "Using cross-model-review: plan → cross-model audit → phased execution → cross-model review."

## When to skip

Skip the skill (just do the task) for one-file changes, typos, renames, config bumps, or anything you can verify in one command. Say so in one line.

## Workspace

All artifacts go to `cross-model-review/<slug>/` at the repo root. The folder is named after this skill, and `<slug>` is a short lowercase kebab-case task name. Create it and write `plan.md` there in Phase 1.

| File | Written by |
|---|---|
| `plan.md` | you (Phase 1) |
| `plan-audit.md` | reviewer (Phase 2) |
| `code-review.md` | reviewer (Phase 4) |
| `base.sha` | `scripts/xreview.sh` on first run |

`scripts/xreview.sh` adds `/cross-model-review/` to `.git/info/exclude` on its first run, so none of these get committed. Don't `git add` them before that.

## Phase 1: Plan mode (NO edits to project files)

If the harness has a real plan mode (Cursor Plan mode, Claude Code `--permission-mode plan` / Shift+Tab, Codex `/plan`), use it. Otherwise stay read-only by discipline.

1. Check `git status`. If the tree is dirty, ask whether to commit or stash first: the review diff starts from the current `HEAD`, which the script stores as `base.sha` on its first run in Phase 2.
2. Read the relevant code, tests, and callers. Find the verification commands the repo actually uses (package.json scripts, Makefile, CI config).
3. Write `plan.md` from `references/plan-template.md`. Key rules:
   - **Phases**: each phase is a self-contained deliverable with its own verification. Fold setup/docs into the phase that needs them. Split only where a reviewer could reject one phase and approve its neighbor. Usually 2–5 phases; one phase is fine for a small task.
   - Exact file paths, interfaces between phases, exact verification commands.
   - No placeholders ("handle edge cases", "add tests", "TBD").
4. Self-check: every requirement maps to a phase; names/types match across phases.

## Phase 2: Cross-model plan audit

Run the reviewer (see **Running the reviewer**) in `plan` mode. It returns `BLOCKER` / `SUGGESTION` / `QUESTION` items.

- Evaluate each item against the code. Don't just accept it: reviewers lack your context and are sometimes wrong. Accept, reject (one-line reason), or ask the user.
- Fix all accepted BLOCKERs in `plan.md`. Re-audit **only if** a blocker changed the architecture. **Max 2 audit rounds**, then escalate leftovers to the user.
- Show the user the final phase list plus a short audit summary (what you accepted and what you rejected). Proceed unless the user asked to approve plans first, or open QUESTIONs need their answer.

## Phase 3: Execute phase by phase

For each phase in order:

1. Implement only that phase's scope. Use TDD where the repo has tests (failing test → minimal code → pass).
2. Run that phase's verification commands and read the output. Never claim "passes" without fresh output.
3. Tick the phase in `plan.md` (`- [x]`), note deviations under **Deviations** with the reason.
4. Commit if the user/repo workflow commits per change (`git commit -m "<phase summary>"`). Otherwise leave it in the working tree; the review diff includes uncommitted and untracked files.

If a phase reveals the plan is wrong, stop. Update `plan.md`, note it under Deviations, and tell the user if scope changed.

**Optional:** for 4+ phases or risky ones (auth, payments, migrations, concurrency), run `xreview.sh --mode code` after that phase too, to catch problems before later phases build on them.

## Phase 4: Cross-model code review

1. Run the full verification suite once more.
2. Run the reviewer in `code` mode on the whole diff from `base.sha`.
3. Triage the findings the same way as in Phase 2. Fix every accepted Critical/Important item one at a time and re-run the tests after each. Minor items: fix if cheap, else list them.
4. Re-review only if fixes were substantial (new logic, not one-liners). **Max 2 review rounds.**

## Phase 5: Report

Tell the user, briefly:
- What changed, phase by phase.
- Verification commands run and their results.
- Which reviewer/model audited the plan and reviewed the code, what you accepted, and what you rejected and why.
- Anything left open.

## Running the reviewer

The reviewer must be **(a)** a different provider than you, **(b)** that provider's flagship model, **(c)** read-only, **(d)** in a fresh context that knows only the plan, the diff and the repo.

Know your own provider: Claude → `anthropic`, GPT/Codex → `openai`, Gemini → `google`.

### Option A: native subagent with model choice (preferred in Cursor)

If your harness can spawn a subagent with an explicit model (e.g. Cursor's Task/subagent tool with a `model` parameter, or a custom subagent with `model:` frontmatter), spawn one with another provider's flagship model (highest-effort variant). Use a read-only/explore type when one is offered. Give it the prompt from `references/plan-audit-prompt.md` or `references/code-review-prompt.md` with the placeholders filled in. Run `xreview.sh` with `--prepare-only` first, in either mode. It records `base.sha`, excludes the workspace from git, writes the filled-in prompt to `<mode>-prompt.md` and, in code mode, writes `diff.patch`. Then pass that prompt to the subagent and save its answer as `plan-audit.md` / `code-review.md`.

Claude Code subagents can only run Claude models, and Codex has no model-switching subagent. In those harnesses, use Option B.

### Option B: CLI of another provider (works everywhere)

```bash
SKILL_DIR=<directory containing this SKILL.md>
# plan audit
bash "$SKILL_DIR/scripts/xreview.sh" --mode plan --slug <slug> --self anthropic
# code review (diff from base.sha, incl. uncommitted + untracked files)
bash "$SKILL_DIR/scripts/xreview.sh" --mode code --slug <slug> --self anthropic
```

The script picks the first installed CLI from a different provider (`codex`, `claude`, `gemini`, or `cursor-agent` with a non-self model). It runs that CLI read-only with the provider's flagship model and writes the result to `plan-audit.md` / `code-review.md`. It fails loudly if the reviewer modified the working tree. Flags: `--reviewer codex|claude|gemini|cursor`, `--all` (every available other provider in parallel, written to `plan-audit.<cli>.md` / `code-review.<cli>.md`; use it for risky changes), `--timeout SEC`. Exit codes: 2 = no reviewer available, 3 = reviewer failed (see `*.log` next to the output; usually auth), 4 = reviewer touched the working tree (inspect `git status` before continuing). Models can be overridden via env (`XR_CLAUDE_MODEL`, `XR_CODEX_MODEL`, `XR_GEMINI_MODEL`, `XR_CURSOR_MODEL_*`); see the script header.

Reviews take minutes. Run the script in the foreground with a long timeout, or in the background, polling for the output file.

If no other-provider reviewer is available, **say so explicitly**. Then fall back to a fresh-context same-provider subagent with the same prompt, and label the review "same-provider (degraded)". Never silently skip the review.

## Red flags

- Editing project files before `plan.md` exists → stop, go back to Phase 1.
- "Reviewer said X, so I changed it" without checking X in the code → verify first.
- Re-running review hoping for a cleaner verdict → that's not review, that's shopping.
- Saying it's done without fresh verification output.
