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
| `base.sha`, `diff.patch`, `<mode>-prompt.md` | `scripts/xreview.sh` |

`scripts/xreview.sh` adds `/cross-model-review/` to `.git/info/exclude` on its first run, so none of these get committed. Don't `git add` them before that.

## Phase 0: Choose the reviewer

Ask the user once per task which reviewer model to use, before planning. Use the harness's question tool if it has one (Cursor `AskQuestion`, Claude Code `AskUserQuestion`); otherwise ask in plain text.

- Offer only models from a provider other than yours, and only ones actually available here: your subagent model list in Cursor, or the installed CLIs (`claude`, `codex`, `gemini`, `cursor-agent`) elsewhere.
- Mark a recommended default: **Claude Opus** (latest) when you aren't Claude; when you are Claude, the top GPT model (top Gemini if no GPT is available).
- Also offer "two reviewers in parallel" (two other providers) for risky changes.
- If the user doesn't answer or the session is non-interactive, use the default and say so.

Write the choice into `plan.md` (`**Reviewer:** <model>`) and use it for both the plan audit and the code review.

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

**Optional:** for 4+ phases or risky ones (auth, payments, migrations, concurrency), run the reviewer in `code` mode after that phase too, to catch problems before later phases build on them.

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

Pick the path by harness:

| Harness | Reviewer | Needs |
|---|---|---|
| Cursor | native subagent with another provider's model | nothing extra |
| Claude Code | `scripts/xreview.sh` → `codex` / `gemini` / `cursor-agent` | one of those CLIs, logged in |
| Codex | `scripts/xreview.sh` → `claude` / `gemini` / `cursor-agent` | one of those CLIs, logged in |

Claude Code subagents run only Claude models, and Codex subagents run only OpenAI models. That's why those harnesses need the CLI path.

### Cursor: native subagent

1. Prepare the inputs (runs only git, no reviewer CLI):
   ```bash
   bash "$SKILL_DIR/scripts/xreview.sh" --mode plan --slug <slug> --prepare-only   # or --mode code
   ```
   This records `base.sha`, keeps the workspace out of git, writes the filled-in prompt to `<mode>-prompt.md` and, in code mode, writes `diff.patch`.
2. Note `git status --porcelain` so you can compare it after the review.
3. Spawn a subagent (Task tool) whose prompt is the contents of `<mode>-prompt.md`:
   - `model`: the reviewer chosen in Phase 0, at its highest-effort variant.
   - Use a read-only type (e.g. `readonly`/explore) when one is offered.
   - For risky changes, spawn two in parallel, one per other provider.
4. Save each answer verbatim to `plan-audit.md` / `code-review.md` (`<file>.<model>.md` for two reviewers), with a first line naming the model.
5. Re-check `git status --porcelain`. If the reviewer changed anything, stop and tell the user.

### Claude Code and Codex: CLI of another provider

```bash
SKILL_DIR=<directory containing this SKILL.md>
# plan audit
bash "$SKILL_DIR/scripts/xreview.sh" --mode plan --slug <slug> --self openai --reviewer claude --model opus
# code review (diff from base.sha, incl. uncommitted + untracked files)
bash "$SKILL_DIR/scripts/xreview.sh" --mode code --slug <slug> --self openai --reviewer claude --model opus
```

`--self` is your own provider: Claude → `anthropic`, GPT/Codex → `openai`, Gemini → `google`. The script picks the first installed CLI from a different provider (`codex`, `claude`, `gemini`, or `cursor-agent` with a non-self model). It runs that CLI read-only with the provider's flagship model and writes the result to `plan-audit.md` / `code-review.md`. It fails loudly if the reviewer modified the working tree.

Flags:
- `--reviewer codex|claude|gemini|cursor` and `--model MODEL` pass the reviewer chosen in Phase 0. Without them the script picks the first installed other-provider CLI with its default flagship.
- `--all` runs every available other provider in parallel and writes `plan-audit.<cli>.md` / `code-review.<cli>.md`. Use it for risky changes.
- `--timeout SEC` sets the reviewer timeout.

Exit codes:
- `2`: no reviewer available.
- `3`: the reviewer failed. See the `*.log` next to the output; usually it's auth.
- `4`: the reviewer touched the working tree. Inspect `git status` before continuing.

Models can be overridden via env (`XR_CLAUDE_MODEL`, `XR_CODEX_MODEL`, `XR_GEMINI_MODEL`, `XR_CURSOR_MODEL_*`); see the script header.

Reviews take minutes. Run the script in the foreground with a long timeout, or in the background, polling for the output file.

### No other-provider reviewer

If no other-provider reviewer is available, **say so explicitly**. Then fall back to a fresh-context same-provider subagent with the same prompt, and label the review "same-provider (degraded)". Never silently skip the review.

## Red flags

- Editing project files before `plan.md` exists → stop, go back to Phase 1.
- "Reviewer said X, so I changed it" without checking X in the code → verify first.
- Re-running review hoping for a cleaner verdict → that's not review, that's shopping.
- Saying it's done without fresh verification output.
