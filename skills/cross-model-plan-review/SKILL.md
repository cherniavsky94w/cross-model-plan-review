---
name: cross-model-plan-review
description: Use when starting non-trivial features, refactors, migrations or bug fixes that need a multi-model second opinion. Runs plan mode, builds phase by phase, and has a flagship model from another provider (Claude, GPT/Codex, Gemini) do a read-only cross-model plan audit and code review of the final diff. Works in Cursor, Claude Code and Codex.
---

# Cross-Model Plan Review: Plan → Audit → Execute in Phases → Review

One model plans and writes code; a flagship model from **another provider**, with a fresh context, audits the plan and reviews the diff. Different providers have different blind spots. That's why the reviewer comes from another provider.

**Announce at start:** "Using cross-model-plan-review: (optional brainstorm) → plan → cross-model audit → phased execution → cross-model review."

## When to skip

Skip the skill (just do the task) for one-file changes, typos, renames, config bumps, or anything you can verify in one command. Say so in one line.

## Workspace

`SKILL_DIR` below means the directory containing this `SKILL.md`; the scripts live in `$SKILL_DIR/scripts/`.

All artifacts go to `cross-model-plan-review/<slug>/` at the repo root. The folder is named after this skill, and `<slug>` is a short lowercase kebab-case task name. Create it and write `plan.md` there in Phase 1.

| File | Written by |
|---|---|
| `plan.md` | you (Phase 1) |
| `plan-audit.md` | reviewer (Phase 2) |
| `code-review.md` | reviewer (Phase 4) |
| `base.sha`, `diff.patch`, `<mode>-prompt.md` (+ `.critic.md`, `.skeptic.md`) | `scripts/xreview.sh` |

`scripts/xreview.sh` adds `/cross-model-plan-review/` to `.git/info/exclude` on its first run, so none of these get committed. Don't `git add` them before that.

## Phase 0: Choose the reviewer and whether to brainstorm

Ask the user once per task, before planning, in one round of questions: which reviewer model to use, and whether to brainstorm the approach first. Use the harness's question tool if it has one (Cursor `AskQuestion`, Claude Code `AskUserQuestion`); otherwise ask in plain text.

- Offer only models from a provider other than yours, and only ones actually available here: your subagent model list in Cursor, or the installed CLIs (`claude`, `codex`, `gemini`, `cursor-agent`) elsewhere.
- Mark a recommended default: **Claude Opus** (latest) when you aren't Claude; when you are Claude, the top GPT model (top Gemini if no GPT is available).
- Also offer "two reviewers in parallel" (two other providers) for risky changes.
- Brainstorm: offer "yes" or "no, plan directly". Recommend "yes" when the request leaves the approach open (new feature, several plausible designs, unclear scope or UX) and "no" when there's one obvious way to do it (bug with a known cause, mechanical refactor, a spec that already fixes the design).
- If the user doesn't answer or the session is non-interactive, use the reviewer default, skip the brainstorm, and say so.

Write the choices into `plan.md` (`**Reviewer:** <model>`, `**Brainstorm:** yes|no`) and use the reviewer for both the plan audit and the code review.

## Phase 0.5: Brainstorm (only if the user said yes)

Read-only, like Phase 1. The goal is to agree on *what* to build and *which approach* before writing the plan.

1. Read enough code to know what exists: related modules, patterns, recent commits.
2. Ask clarifying questions one at a time, only where the answer changes the design (purpose, constraints, success criteria, what's out of scope). Prefer multiple-choice via the question tool. Stop when the remaining unknowns wouldn't change the plan; usually 1–4 questions.
3. Propose 2–3 approaches with trade-offs (complexity, risk, reuse of existing code, what it rules out later). Lead with your recommendation and say why. Include the simplest viable option even if you don't recommend it.
4. Let the user pick, or confirm your recommendation. Apply YAGNI: drop features the user didn't ask for.
5. Record the outcome in `plan.md` → **Approach**: the chosen approach, the rejected alternatives with one-line reasons, and the answers to your questions (also add them to **Original request** as clarifications).

Don't write the full design here; the plan is the design. Keep the brainstorm short.

## Phase 1: Plan mode (NO edits to project files)

If the harness has a real plan mode (Cursor Plan mode, Claude Code `--permission-mode plan` / Shift+Tab, Codex `/plan`), use it for the brainstorm, steps 1–2 and to draft the plan. Plan modes usually block writing files, so leave plan mode once the draft is ready and save it as `plan.md`. Writing files in the workspace folder and running `xreview.sh` are allowed before implementation; editing project files is not, until Phase 2 is done. Without a plan mode, stay read-only by discipline.

1. Check `git status`. If the tree is dirty, ask whether to commit or stash first: the review diff starts from the current `HEAD`, which the script stores as `base.sha` on its first run in Phase 2.
2. Read the relevant code, tests, and callers. Find the verification commands the repo actually uses (package.json scripts, Makefile, CI config).
3. Write `plan.md` from `references/plan-template.md`. Key rules:
   - **Original request**: paste the user's request verbatim, including later clarifications. Reviewers check the plan and the code against it, not just against your plan.
   - **Approach**: after a brainstorm, the chosen approach and rejected alternatives. Without one, write the approach in one line and "no brainstorm".
   - **Phases**: each phase is a self-contained deliverable with its own verification. Fold setup/docs into the phase that needs them. Split only where a reviewer could reject one phase and approve its neighbor. Usually 2–5 phases; one phase is fine for a small task.
   - Exact file paths, interfaces between phases, exact verification commands.
   - No placeholders ("handle edge cases", "add tests", "TBD").
4. Self-check: every requirement maps to a phase; names/types match across phases.

## Phase 2: Cross-model plan audit

Run the reviewer (see **Running the reviewer**) in `plan` mode. It returns `BLOCKER` / `SUGGESTION` / `QUESTION` items and a JSON summary.

- Triage every item (see **Triage**). Fix all accepted BLOCKERs in `plan.md`.
- Re-audit only if a blocker changed the architecture and the early-stop rule doesn't apply. **Max 2 audit rounds**, then escalate.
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
3. Triage the findings (see **Triage**). Fix every accepted Critical/Important item one at a time and re-run the tests after each. Minor items: fix if cheap, else list them.
4. Re-review only if fixes were substantial (new logic, not one-liners) and the early-stop rule doesn't apply. **Max 2 review rounds**, then escalate.

## Triage: you are the CTO, and you can disagree

Reviewers lack your context and are sometimes wrong. Read the review as a CTO reading a review from another engineer. For every item, decide `ACCEPT` / `REJECT` / `ASK-USER` with a one-line technical reason, after checking the claim in the code. Don't agree performatively ("great point!"). Don't add complexity just because a reviewer suggested it. Record the decisions in `plan.md` → **Audit log** as `- [ACCEPT|REJECT|ASK-USER] <item> — <reason>`.

**Two reviewers:** merge their findings first.
- An item both reported is **consensus**: high confidence; reject it only with strong evidence.
- An item only one reported is **single**: verify it extra carefully before acting.
- Conflicting advice goes to the user, with both positions.

**Early stop:** read the JSON summary line(s) the script prints (or the JSON block at the end of each review). Skip the next round when every reviewer says `APPROVE`/`READY` with 0 blockers/critical, or when your accepted fixes were one-liners.

**Escalation:** if accepted Critical/BLOCKER items remain after the round limit, or you and a reviewer still disagree on a Critical/BLOCKER item, stop and show the user:

```
Unresolved after <N> rounds (<reviewer model(s)>):
- <item>
  Reviewer: <their argument, 1–2 lines>
  Author:   <your argument, 1–2 lines>
  Options:  <fix as suggested | keep as is | alternative>
```

Use the question tool for the decision when the harness has one.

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
   This records `base.sha`, keeps the workspace out of git, and writes the filled-in prompts. `<mode>-prompt.md` is for one reviewer. `<mode>-prompt.critic.md` and `<mode>-prompt.skeptic.md` are for two reviewers with different roles (`references/roles.md`). In code mode it also writes `diff.patch`.
2. Record the tree state: `bash "$SKILL_DIR/scripts/xreview.sh" --slug <slug> --tree-state`. It hashes HEAD, the index, the working tree, untracked file contents and the review inputs.
3. Spawn a subagent (Task tool) whose prompt is the contents of `<mode>-prompt.md`:
   - `model`: the reviewer chosen in Phase 0, at its highest-effort variant.
   - Use a read-only subagent type (e.g. `readonly` / explore). If none is offered, keep the prompt's read-only rules and rely on step 5.
   - For risky changes, spawn two in parallel, one per other provider: the first with `<mode>-prompt.critic.md`, the second with `<mode>-prompt.skeptic.md`.
4. Save each answer verbatim to `plan-audit.md` / `code-review.md` (for two reviewers: `plan-audit.<provider>.md`, e.g. `plan-audit.openai.md`). Make the first line name the model that actually ran, as shown by the subagent, not just the one you requested.
5. Run the same `--slug <slug> --tree-state` command again. If the hash changed, stop, show the user `git status` / `git diff`, and don't continue until they decide.

### Claude Code and Codex: CLI of another provider

```bash
# plan audit
bash "$SKILL_DIR/scripts/xreview.sh" --mode plan --slug <slug> --self <your-provider> --reviewer <cli> --model <model>
# code review (diff from base.sha, incl. uncommitted + untracked files)
bash "$SKILL_DIR/scripts/xreview.sh" --mode code --slug <slug> --self <your-provider> --reviewer <cli> --model <model>
# e.g. in Codex with the default reviewer: --self openai --reviewer claude --model opus
```

`--self` is your own provider: Claude → `anthropic`, GPT/Codex → `openai`, Gemini → `google`. The script runs the reviewer read-only and writes the result to `plan-audit.md` / `code-review.md`:
- Claude gets only the `Read`, `Glob` and `Grep` tools in `--restricted` mode, with no MCP servers and no project settings.
- Codex runs with `-s read-only --ignore-user-config --ignore-rules`.
- Gemini runs in headless default mode, with a deny policy for every write/shell/web tool, no extensions and no MCP servers. It gets the plan and diff on stdin, since its file tools skip git-ignored paths. If it fails with exit 55 (untrusted folder), ask the user to trust the repo once in interactive `gemini`, or to allow `XR_GEMINI_SKIP_TRUST=1`.
- `cursor-agent` runs with `--mode ask`.

It fails loudly if the reviewer modified the working tree. On stdout it prints one line per review: the file path and its JSON summary (`no-summary` if the reviewer skipped it).

Flags:
- `--reviewer codex|claude|gemini|cursor` and `--model MODEL` pass the reviewer chosen in Phase 0. The model's provider must differ from `--self`. Without them the script picks the first installed native CLI of another provider, then `cursor-agent`, each with its default flagship.
- `--all` runs one reviewer per other provider in parallel, the first as critic and the second as skeptic. It writes `plan-audit.<provider>.md` / `code-review.<provider>.md`. Use it for risky changes.
- `--timeout SEC` sets the reviewer timeout.

Exit codes:
- `2`: no reviewer available.
- `3`: at least one reviewer failed; the review is incomplete. See the `*.log` next to the output; usually it's auth. Successful reviews are still written and printed.
- `4`: the reviewer touched the working tree. Inspect `git status` before continuing.

Models can be overridden via env (`XR_CLAUDE_MODEL`, `XR_CODEX_MODEL`, `XR_GEMINI_MODEL`, `XR_CURSOR_MODEL_*`); see the script header.

Reviews take minutes. Run the script in the foreground with a long timeout, or in the background, polling for the output file.

### No other-provider reviewer

If no other-provider reviewer is available, **say so explicitly**. Then follow the Cursor steps (prepare, `--tree-state` before and after) with a fresh-context same-provider subagent. Label the review "same-provider (degraded)". Never silently skip the review.

## Red flags

- Editing project files before `plan.md` exists → stop, go back to Phase 1.
- "Reviewer said X, so I changed it" without checking X in the code → verify first.
- Re-running review hoping for a cleaner verdict → that's not review, that's shopping.
- Saying it's done without fresh verification output.
