#!/usr/bin/env bash
# Run an independent, read-only review of a plan or a diff with a flagship model
# from a different provider than the calling agent.
#
# Usage:
#   xreview.sh --mode plan|code --slug <task-slug> --self anthropic|openai|google
#              [--reviewer auto|claude|codex|gemini|cursor] [--model MODEL] [--all]
#              [--timeout SEC] [--base SHA]
#   --model sets the model of the single chosen reviewer (the one the user picked).
#   xreview.sh --mode plan|code --slug <task-slug> --prepare-only
#              (only git: base.sha, diff.patch, <mode>-prompt.md; for native subagents, e.g. Cursor)
#
# Workspace: <repo>/<skill-name>/<slug>/ (<skill-name> = this skill's folder name),
#            kept out of git via .git/info/exclude.
# Inputs:  <dir>/plan.md (both modes)
# Outputs: <dir>/plan-audit.md or <dir>/code-review.md
#          (with --all: <dir>/plan-audit.<reviewer>.md, one per reviewer)
#          <dir>/base.sha, <dir>/diff.patch (code mode)
#
# Model overrides (defaults = provider flagship at high effort):
#   XR_CLAUDE_MODEL=opus        XR_CLAUDE_EFFORT=high
#   XR_CODEX_MODEL=<codex default>  XR_CODEX_EFFORT=high
#   XR_GEMINI_MODEL=<gemini default>
#   XR_CURSOR_MODEL_ANTHROPIC=claude-opus-5-5-high
#   XR_CURSOR_MODEL_OPENAI=gpt-6.2-sol-high
#   XR_CURSOR_MODEL_GOOGLE=gemini-4-neon-high
#   (check valid Cursor slugs with: cursor-agent --list-models)
# Other env: XR_SELF (same as --self), XR_TIMEOUT (default 1200).
#
# Exit codes: 0 ok, 1 usage/setup error, 2 no reviewer available,
#             3 reviewer failed, 4 reviewer modified the working tree.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REF_DIR="$SCRIPT_DIR/../references"

mode="" slug="" self="${XR_SELF:-}" reviewer="auto" model="" all=0 prepare_only=0 base=""
timeout_s="${XR_TIMEOUT:-1200}"

die() { echo "xreview: $*" >&2; exit "${2:-1}"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode) mode="$2"; shift 2 ;;
    --slug) slug="$2"; shift 2 ;;
    --self) self="$2"; shift 2 ;;
    --reviewer) reviewer="$2"; shift 2 ;;
    --model) model="$2"; shift 2 ;;
    --all) all=1; shift ;;
    --timeout) timeout_s="$2"; shift 2 ;;
    --base) base="$2"; shift 2 ;;
    --prepare-only) prepare_only=1; shift ;;
    -h|--help) awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "$0"; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done

[[ "$mode" == plan || "$mode" == code ]] || die "--mode must be plan or code"
[[ "$slug" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || die "--slug is required: lowercase kebab-case task name"
if (( ! prepare_only )); then
  case "$self" in anthropic|openai|google) ;; *) die "--self must be anthropic, openai or google (your own provider)";; esac
fi
case "$reviewer" in auto|claude|codex|gemini|cursor) ;; *) die "unknown --reviewer: $reviewer";; esac
[[ -z "$model" ]] || (( ! all )) || die "--model applies to one reviewer; don't combine it with --all"

repo_root="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git repository"
cd "$repo_root"
SKILL_NAME="$(basename "$(dirname "$SCRIPT_DIR")")"
dir="$repo_root/$SKILL_NAME/$slug"
mkdir -p "$dir"
plan_file="$dir/plan.md"
[[ -f "$plan_file" ]] || die "plan not found: $plan_file"

exclude_file="$(git rev-parse --git-path info/exclude)"
mkdir -p "$(dirname "$exclude_file")"
grep -qxF "/$SKILL_NAME/" "$exclude_file" 2>/dev/null || echo "/$SKILL_NAME/" >> "$exclude_file"

if [[ -n "$base" ]]; then
  git rev-parse --verify -q "$base^{commit}" >/dev/null || die "invalid --base: $base"
  echo "$base" > "$dir/base.sha"
elif [[ -f "$dir/base.sha" ]]; then
  base="$(tr -d '[:space:]' < "$dir/base.sha")"
else
  base="$(git rev-parse HEAD)"
  echo "$base" > "$dir/base.sha"
fi

diff_file="$dir/diff.patch"
if [[ "$mode" == code ]]; then
  {
    git diff --binary "$base" --
    while IFS= read -r -d '' f; do
      git diff --binary --no-index -- /dev/null "$f" || true
    done < <(git ls-files --others --exclude-standard -z)
  } > "$diff_file"
  [[ -s "$diff_file" ]] || die "no changes since base $base, nothing to review"
fi

render_prompt() {
  local tpl
  if [[ "$mode" == plan ]]; then tpl="$(<"$REF_DIR/plan-audit-prompt.md")"
  else tpl="$(<"$REF_DIR/code-review-prompt.md")"; fi
  tpl="${tpl//\{\{PLAN_FILE\}\}/$plan_file}"
  tpl="${tpl//\{\{DIFF_FILE\}\}/$diff_file}"
  tpl="${tpl//\{\{BASE_SHA\}\}/$base}"
  tpl="${tpl//\{\{REPO_ROOT\}\}/$repo_root}"
  printf '%s\n' "$tpl"
}
prompt="$(render_prompt)"
printf '%s\n' "$prompt" > "$dir/$mode-prompt.md"

if (( prepare_only )); then
  echo "prompt: $dir/$mode-prompt.md"
  [[ "$mode" == code ]] && echo "diff:   $diff_file"
  exit 0
fi

provider_of() { case "$1" in claude) echo anthropic;; codex) echo openai;; gemini) echo google;; esac; }
provider_of_model() {
  case "$1" in
    *claude*|*opus*|*sonnet*|*haiku*|*fable*) echo anthropic ;;
    *gpt*|o[0-9]*|*codex*) echo openai ;;
    *gemini*) echo google ;;
  esac
}
cli_bin() { case "$1" in cursor) command -v cursor-agent || command -v agent || true;; *) command -v "$1" || true;; esac; }
has() { [[ -n "$(cli_bin "$1")" ]]; }
native_for() { case "$1" in anthropic) echo claude;; openai) echo codex;; google) echo gemini;; esac; }

# Preferred order of reviewer providers for each caller provider.
case "$self" in
  anthropic) others=(openai google) ;;
  openai)    others=(anthropic google) ;;
  google)    others=(anthropic openai) ;;
esac

# Each entry: "<cli>:<provider>"
targets=()
pick_for_provider() {
  local p="$1" n; n="$(native_for "$p")"
  if has "$n"; then targets+=("$n:$p"); return 0; fi
  if has cursor; then targets+=("cursor:$p"); return 0; fi
  return 1
}

if [[ "$reviewer" != auto ]]; then
  if [[ "$reviewer" == cursor ]]; then
    has cursor || die "cursor-agent not installed" 2
    cp="${others[0]}"
    if [[ -n "$model" ]]; then
      cp="$(provider_of_model "$model")"
      [[ -n "$cp" ]] || die "can't tell the provider of --model $model"
      [[ "$cp" != "$self" ]] || die "--model $model is the same provider as --self $self"
    fi
    targets+=("cursor:$cp")
  else
    [[ "$(provider_of "$reviewer")" != "$self" ]] || die "$reviewer is the same provider as --self $self; pick another reviewer"
    has "$reviewer" || die "$reviewer CLI not installed" 2
    targets+=("$reviewer:$(provider_of "$reviewer")")
  fi
elif (( all )); then
  for p in "${others[@]}"; do pick_for_provider "$p" || true; done
else
  for p in "${others[@]}"; do pick_for_provider "$p" && break; done
fi

(( ${#targets[@]} > 0 )) || die "no reviewer from another provider found (install one of: claude, codex, gemini, cursor-agent)" 2

if [[ -n "$model" ]]; then
  case "${targets[0]}" in
    claude:*) XR_CLAUDE_MODEL="$model" ;;
    codex:*)  XR_CODEX_MODEL="$model" ;;
    gemini:*) XR_GEMINI_MODEL="$model" ;;
    cursor:anthropic) XR_CURSOR_MODEL_ANTHROPIC="$model" ;;
    cursor:openai)    XR_CURSOR_MODEL_OPENAI="$model" ;;
    cursor:google)    XR_CURSOR_MODEL_GOOGLE="$model" ;;
  esac
fi

model_label() {
  local cli="${1%%:*}" p="${1##*:}"
  case "$cli" in
    claude) echo "${XR_CLAUDE_MODEL:-opus} (effort ${XR_CLAUDE_EFFORT:-high})" ;;
    codex)  echo "${XR_CODEX_MODEL:-codex default} (effort ${XR_CODEX_EFFORT:-high})" ;;
    gemini) echo "${XR_GEMINI_MODEL:-gemini default}" ;;
    cursor) cursor_model "$p" ;;
  esac
}
cursor_model() {
  case "$1" in
    anthropic) echo "${XR_CURSOR_MODEL_ANTHROPIC:-claude-opus-5-5-high}" ;;
    openai)    echo "${XR_CURSOR_MODEL_OPENAI:-gpt-6.2-sol-high}" ;;
    google)    echo "${XR_CURSOR_MODEL_GOOGLE:-gemini-4-neon-high}" ;;
  esac
}

run_reviewer() {
  local target="$1" out="$2" cli="${1%%:*}" p="${1##*:}" bin raw="$2.raw"
  bin="$(cli_bin "$cli")"
  local -a cmd
  case "$cli" in
    claude)
      cmd=("$bin" -p "$prompt" --model "${XR_CLAUDE_MODEL:-opus}" --effort "${XR_CLAUDE_EFFORT:-high}"
           --permission-mode dontAsk
           --allowedTools "Read,Glob,Grep,LS,Bash(git diff:*),Bash(git log:*),Bash(git show:*),Bash(git status:*),Bash(git blame:*),Bash(ls:*)"
           --disallowedTools "Edit,Write,NotebookEdit"
           --output-format text) ;;
    codex)
      cmd=("$bin" exec -s read-only --skip-git-repo-check --ephemeral
           -c "model_reasoning_effort=${XR_CODEX_EFFORT:-high}" -o "$raw")
      [[ -n "${XR_CODEX_MODEL:-}" ]] && cmd+=(-m "$XR_CODEX_MODEL")
      cmd+=("$prompt") ;;
    gemini)
      cmd=("$bin" --approval-mode plan --skip-trust -o text)
      [[ -n "${XR_GEMINI_MODEL:-}" ]] && cmd+=(-m "$XR_GEMINI_MODEL")
      cmd+=(-p "$prompt") ;;
    cursor)
      cmd=("$bin" -p --mode ask --trust --output-format text --model "$(cursor_model "$p")" "$prompt") ;;
  esac

  local log="$out.log" rc=0
  if command -v timeout >/dev/null; then
    timeout "$timeout_s" "${cmd[@]}" </dev/null >"$log.stdout" 2>"$log" || rc=$?
  else
    "${cmd[@]}" </dev/null >"$log.stdout" 2>"$log" || rc=$?
  fi
  [[ "$cli" == codex && -s "$raw" ]] || mv -f "$log.stdout" "$raw"
  rm -f "$log.stdout"

  if (( rc != 0 )) || [[ ! -s "$raw" ]]; then
    [[ -f "$raw" ]] && cat "$raw" >> "$log"
    echo "xreview: $cli ($p) failed with exit $rc; see $log" >&2
    rm -f "$raw"
    return 3
  fi
  {
    echo "<!-- reviewer: $cli | provider: $p | model: $(model_label "$target") | mode: $mode | base: $base | $(date -u +%Y-%m-%dT%H:%M:%SZ) -->"
    echo
    cat "$raw"
  } > "$out"
  rm -f "$raw" "$log"
}

tree_state() {
  { git rev-parse HEAD; git status --porcelain=v1 -uall; git diff HEAD --binary; } | git hash-object --stdin
}

before="$(tree_state)"
name="$([[ "$mode" == plan ]] && echo plan-audit || echo code-review)"
pids=() outs=()
for t in "${targets[@]}"; do
  cli="${t%%:*}"
  if (( ${#targets[@]} > 1 )); then out="$dir/$name.$cli.md"; else out="$dir/$name.md"; fi
  echo "xreview: $mode review by $cli ($(model_label "$t"), provider ${t##*:}) → $out" >&2
  run_reviewer "$t" "$out" & pids+=($!); outs+=("$out")
done

failed=0
for i in "${!pids[@]}"; do wait "${pids[$i]}" || failed=$((failed+1)); done

if [[ "$(tree_state)" != "$before" ]]; then
  echo "xreview: WARNING reviewer modified the working tree; inspect 'git status' and 'git diff' before continuing" >&2
  exit 4
fi
(( failed < ${#targets[@]} )) || exit 3

for o in "${outs[@]}"; do [[ -f "$o" ]] && echo "$o"; done
exit 0
