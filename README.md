# cross-model-plan-review

An agent skill for non-trivial coding tasks. The agent plans the task in plan mode, splits the work into phases, and implements it phase by phase. A flagship model from a **different provider**, running as an independent read-only subagent with a fresh context, audits the plan before coding and reviews the final diff after it. The skill works in **Cursor**, **Claude Code** and **Codex**.

```
(optional brainstorm) → plan (read-only) → cross-model plan audit → execute phase by phase → cross-model code review → report
```

Different model families miss different things, so a reviewer from another provider catches more than a second pass by the same model.

What the workflow adds on top of "ask another model":
- **Reviewer choice.** The agent asks you which reviewer model to use. The default is Claude Opus, or the top GPT model when the main agent is Claude.
- **Optional brainstorm.** The agent asks whether to brainstorm first. If you say yes, it asks a few clarifying questions, proposes 2–3 approaches with trade-offs, and records the chosen approach and rejected alternatives in the plan, so the reviewer can check whether a rejected option was simpler.
- **Spec check.** Reviewers get your original request verbatim and the repo's own rules (`AGENTS.md`, `CLAUDE.md`, `.cursor/rules`, …), so they check for drift from the request and don't flag what your conventions allow.
- **Two reviewers with different roles** for risky changes: a *critic* (what breaks) and a *skeptic* (scope, over-engineering, simpler alternatives). Findings both reviewers report count as consensus.
- **CTO triage.** The authoring agent accepts or rejects each finding with a reason, instead of applying everything.
- **Bounded loops.** Each review ends with a JSON summary that drives early stop. Each phase gets at most 2 review rounds, and unresolved disagreements are escalated to you with both arguments.

## How the reviewer is launched

| Main agent | Reviewer |
|---|---|
| Cursor (any model) | Native subagent with another provider's flagship model. No extra CLIs or API keys needed. |
| Claude Code (Claude) | `codex exec` (GPT), then `gemini`, then `cursor-agent --model gpt-…` |
| Codex (GPT) | `claude -p --model opus`, then `gemini`, then `cursor-agent --model claude-…` |

All CLI reviewers run read-only:
- Claude gets only `Read`, `Glob` and `Grep` in `--restricted` mode, with no MCP servers. This needs a recent Claude Code; tested with 2.1.341.
- Codex runs with `-s read-only --ignore-user-config --ignore-rules`.
- Gemini runs headless with a deny policy for write, shell and web tools, and with no extensions or MCP servers. It refuses folders you never trusted in Gemini; trust the repo once in interactive `gemini`, or opt in with `XR_GEMINI_SKIP_TRUST=1` (this also loads the repo's `.gemini` settings).
- `cursor-agent` runs with `--mode ask`.

The script also hashes HEAD, the index, the working tree, untracked files, local git config and the review inputs before and after the review. It fails with exit code 4 if anything changed.

## Install

Install with the [`skills`](https://skills.sh) CLI:

```bash
npx skills add cherniavsky94w/cross-model-plan-review -g -a cursor -a claude-code -a codex   # user-level
npx skills add cherniavsky94w/cross-model-plan-review -a cursor -a claude-code -a codex      # into the current project
npx skills update                                                    # pull new versions
```

Cursor and Codex read the skill from `~/.agents/skills` (or `.agents/skills` in a project). Claude Code gets a symlink in `~/.claude/skills`.

Claude Code can also install it as a plugin:

```
/plugin marketplace add cherniavsky94w/cross-model-plan-review
/plugin install cross-model-plan-review@cross-model-plan-review
```

In Cursor nothing else is needed. For Claude Code and Codex you need at least one reviewer CLI from a provider other than your main agent's, installed and logged in:

```bash
npm i -g @openai/codex && codex login            # GPT reviewer
npm i -g @anthropic-ai/claude-code && claude      # Claude reviewer (/login)
npm i -g @google/gemini-cli && gemini             # Gemini reviewer
curl https://cursor.com/install -fsS | bash && cursor-agent login   # any model via Cursor
```

## Use

Ask the agent for a non-trivial change and mention the skill, for example "use cross-model-plan-review to add rate limiting to the API". The agent also picks the skill up from its description. Before planning, it asks you which reviewer model to use and whether to brainstorm the approach first. The default reviewer is Claude Opus, or the top GPT model when the main agent is Claude. Artifacts land in `cross-model-plan-review/<slug>/` at the repo root (`plan.md`, `plan-audit.md`, `diff.patch`, `code-review.md`). The script keeps that folder out of git through `.git/info/exclude`. The folder is named after the skill folder, so if you rename the skill, the workspace follows.

You can also run the reviewer by hand:

```bash
~/.agents/skills/cross-model-plan-review/scripts/xreview.sh --mode plan --slug my-task --self openai --reviewer claude --model opus
~/.agents/skills/cross-model-plan-review/scripts/xreview.sh --mode code --slug my-task --self anthropic --all
~/.agents/skills/cross-model-plan-review/scripts/xreview.sh --help
```

### Choosing models

Pass the reviewer model with `--model` (its provider must differ from `--self`). Without it, each reviewer uses its provider's flagship model at high effort, which env vars can override:

| Variable | Default |
|---|---|
| `XR_CLAUDE_MODEL` / `XR_CLAUDE_EFFORT` | `opus` / `high` |
| `XR_CODEX_MODEL` / `XR_CODEX_EFFORT` | Codex default / `high` |
| `XR_GEMINI_MODEL` | Gemini CLI default |
| `XR_GEMINI_SKIP_TRUST` | `0` (set `1` to pass `--skip-trust`) |
| `XR_CURSOR_MODEL_OPENAI` | `gpt-6.2-sol-high` |
| `XR_CURSOR_MODEL_ANTHROPIC` | `claude-opus-5-5-high` |
| `XR_CURSOR_MODEL_GOOGLE` | `gemini-4-neon-high` |
| `XR_TIMEOUT` | `1200` seconds |

Check valid Cursor slugs with `cursor-agent --list-models`.

## Layout

```
skills/cross-model-plan-review/
  SKILL.md                         # the workflow the agent follows
  references/plan-template.md      # plan.md structure (phases, verify commands)
  references/plan-audit-prompt.md  # reviewer prompt: BLOCKER / SUGGESTION / QUESTION
  references/code-review-prompt.md # reviewer prompt: Critical / Important / Minor
  references/roles.md              # full / critic / skeptic reviewer roles
  references/gemini-readonly-policy.toml  # deny policy for Gemini reviewers
  scripts/xreview.sh               # picks and runs the other-provider reviewer
.claude-plugin/                    # Claude Code plugin + marketplace manifest
tests/xreview.test.sh              # tests with stub CLIs: bash tests/xreview.test.sh
```

The workflow borrows from [superpowers](https://github.com/obra/superpowers): writing-plans for task right-sizing and the no-placeholder rule, requesting-code-review for severity calibration and read-only review, receiving-code-review for checking feedback before applying it, and verification-before-completion.

## License

[MIT](LICENSE)
