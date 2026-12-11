#!/usr/bin/env bash
# Run an independent, read-only review of a plan or a diff with a flagship model
# from a different provider than the calling agent.
#
# Usage:
#   xreview.sh --mode plan|code --slug <task-slug> --self anthropic|openai|google
#              [--reviewer auto|claude|codex|gemini|cursor] [--model MODEL] [--all]
#              [--timeout SEC] [--base SHA]
#   xreview.sh --mode plan|code --slug <task-slug> --prepare-only
#              (only git: base.sha, diff.patch and the filled-in prompts
#               <mode>-prompt.md / .critic.md / .skeptic.md; for native subagents, e.g. Cursor)
#   xreview.sh [--slug <task-slug>] --tree-state
#              (prints a hash of HEAD, index, working tree, untracked files, local git config
#               and review inputs; compare before/after a native subagent review)
#
#   --model sets the model of the single chosen reviewer (the one the user picked);
#   its provider must differ from --self.
#   --all runs one reviewer per other provider; the first gets the "critic" role,
#   the second the "skeptic" role (references/roles.md).
#
# Workspace: <repo>/<skill-name>/<slug>/ (<skill-name> = this skill's folder name),
#            kept out of git via .git/info/exclude.
# Inputs:  <dir>/plan.md (both modes)
# Outputs: <dir>/plan-audit.md or <dir>/code-review.md
#          (with --all: <dir>/plan-audit.<provider>.md, one per reviewer)
#          stdout: one line per review: <file> <json summary or "no-summary">
#
# Model overrides (defaults = provider flagship at high effort):
#   XR_CLAUDE_MODEL=opus        XR_CLAUDE_EFFORT=high
#   XR_CODEX_MODEL=<codex default>  XR_CODEX_EFFORT=high
#   XR_GEMINI_MODEL=<gemini default>  XR_GEMINI_SKIP_TRUST=1 (opt-in; loads repo .gemini settings)
#   XR_CURSOR_MODEL_ANTHROPIC=claude-opus-5-5-high
#   XR_CURSOR_MODEL_OPENAI=gpt-6.2-sol-high
#   XR_CURSOR_MODEL_GOOGLE=gemini-4-neon-high
#   (check valid Cursor slugs with: cursor-agent --list-models)
# Other env: XR_SELF (same as --self), XR_TIMEOUT (default 1200), XR_KILL_GRACE (default 10).
#
# Exit codes: 0 ok, 1 usage/setup error, 2 no reviewer available,
#             3 a reviewer failed, 4 reviewer modified the working tree.

set -euo pipefail
shopt -u patsub_replacement 2>/dev/null || true

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REF_DIR="$SCRIPT_DIR/../references"

mode="" slug="" self="${XR_SELF:-}" reviewer="auto" model="" all=0 prepare_only=0 tree_only=0 base=""
timeout_s="${XR_TIMEOUT:-1200}" grace_s="${XR_KILL_GRACE:-10}"

die() { echo "xreview: $*" >&2; exit "${2:-1}"; }
need() { (( $# >= 2 )) || die "$1 requires a value"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode) need "$@"; mode="$2"; shift 2 ;;
    --slug) need "$@"; slug="$2"; shift 2 ;;
    --self) need "$@"; self="$2"; shift 2 ;;
    --reviewer) need "$@"; reviewer="$2"; shift 2 ;;
    --model) need "$@"; model="$2"; shift 2 ;;
    --all) all=1; shift ;;
    --timeout) need "$@"; timeout_s="$2"; shift 2 ;;
    --base) need "$@"; base="$2"; shift 2 ;;
    --prepare-only) prepare_only=1; shift ;;
    --tree-state) tree_only=1; shift ;;
    -h|--help) awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "$0"; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done

repo_root="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git repository"
cd "$repo_root"
git_dir="$(git rev-parse --absolute-git-dir)"

SKILL_NAME="$(basename "$(dirname "$SCRIPT_DIR")")"
[[ -z "$slug" || "$slug" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || die "--slug must be a lowercase kebab-case task name"
dir="$repo_root/$SKILL_NAME/${slug:-.none}"

hash_file() { if [[ -e "$1" || -L "$1" ]]; then printf '%s %s\n' "$1" "$(git hash-object --no-filters -- "$1" 2>/dev/null || echo unreadable)"; fi; }

tree_state() {
  {
    git rev-parse -q --verify HEAD || echo "no-head"
    git symbolic-ref -q HEAD || echo "detached"
    git diff --cached --binary --no-ext-diff --no-textconv --no-color
    git diff --binary --no-ext-diff --no-textconv --no-color
    git ls-files --others --exclude-standard -z | while IFS= read -r -d '' f; do hash_file "$f"; done
    hash_file "$git_dir/config"
    hash_file "$git_dir/info/exclude"
    find "$git_dir/hooks" -type f 2>/dev/null | sort | while IFS= read -r f; do hash_file "$f"; done
    for f in "$dir/plan.md" "$dir/diff.patch" "$dir/base.sha" "$dir"/*-prompt*.md; do hash_file "$f"; done
  } | git hash-object --stdin
}

if (( tree_only )); then
  tree_state
  exit 0
fi

[[ "$mode" == plan || "$mode" == code ]] || die "--mode must be plan or code"
[[ -n "$slug" ]] || die "--slug is required"
if (( ! prepare_only )); then
  case "$self" in anthropic|openai|google) ;; *) die "--self must be anthropic, openai or google (your own provider)";; esac
fi
case "$reviewer" in auto|claude|codex|gemini|cursor) ;; *) die "unknown --reviewer: $reviewer";; esac
[[ "$timeout_s" =~ ^[1-9][0-9]*$ ]] || die "--timeout must be a positive number of seconds"
[[ "$grace_s" =~ ^[0-9]+$ ]] || die "XR_KILL_GRACE must be a number of seconds"
(( ! all )) || [[ -z "$model" && "$reviewer" == auto ]] || die "--all picks reviewers itself; don't combine it with --reviewer or --model"

for p in "$repo_root/$SKILL_NAME" "$dir"; do
  [[ ! -L "$p" ]] || die "refusing to use symlinked workspace path: $p"
done
plan_file="$dir/plan.md"
[[ -f "$plan_file" && ! -L "$plan_file" ]] || die "plan not found: $plan_file"

# publish PATH: atomically replace PATH with stdin; a symlink at PATH is replaced, never followed.
publish() {
  local tmp; tmp="$(mktemp "$dir/.xreview.XXXXXX")"
  cat > "$tmp"
  mv -f "$tmp" "$1"
}

exclude_file="$git_dir/info/exclude"
[[ ! -L "$exclude_file" ]] || die "refusing to write symlinked $exclude_file"
mkdir -p "$(dirname "$exclude_file")"
if ! grep -qxF "/$SKILL_NAME/" "$exclude_file" 2>/dev/null; then
  [[ -s "$exclude_file" && -n "$(tail -c1 "$exclude_file")" ]] && echo >> "$exclude_file"
  echo "/$SKILL_NAME/" >> "$exclude_file"
fi

name="$([[ "$mode" == plan ]] && echo plan-audit || echo code-review)"
rm -f "$dir/$name.md" "$dir/$name".*.md "$dir/$name.md.log" "$dir/$name".*.md.log

resolve_commit() { git rev-parse -q --verify "$1^{commit}" 2>/dev/null; }
if [[ -n "$base" ]]; then
  base_arg="$base"
  base="$(resolve_commit "$base_arg")" || die "invalid --base: $base_arg"
  echo "$base" | publish "$dir/base.sha"
elif [[ -f "$dir/base.sha" && ! -L "$dir/base.sha" ]]; then
  stored="$(tr -d '[:space:]' < "$dir/base.sha")"
  base="$(resolve_commit "$stored")" || die "base.sha holds an unknown commit: $stored"
else
  base="$(resolve_commit HEAD)" || die "repository has no commits yet; commit once before planning"
  echo "$base" | publish "$dir/base.sha"
fi

diff_file="$dir/diff.patch"
if [[ "$mode" == code ]]; then
  untracked="$(mktemp)"
  git ls-files --others --exclude-standard -z > "$untracked" || die "failed to list untracked files"
  build_diff() {
    git diff --binary --no-ext-diff --no-textconv --no-color "$base" -- || die "git diff failed"
    local f rc
    while IFS= read -r -d '' f; do
      [[ -e "$f" || -L "$f" ]] || die "untracked file vanished while diffing: $f"
      rc=0; git diff --binary --no-ext-diff --no-textconv --no-color --no-index -- /dev/null "$f" || rc=$?
      (( rc <= 1 )) || die "failed to diff untracked file: $f"
    done < "$untracked"
  }
  build_diff | publish "$diff_file"
  rm -f "$untracked"
  [[ -s "$diff_file" ]] || die "no changes since base $base, nothing to review"
fi

conventions() {
  local found=() f
  for f in AGENTS.md CLAUDE.md GEMINI.md CONVENTIONS.md CONTRIBUTING.md .cursorrules .github/copilot-instructions.md; do
    [[ -f "$f" ]] && found+=("$repo_root/$f")
  done
  if [[ -d .cursor/rules ]]; then
    while IFS= read -r f; do found+=("$repo_root/$f"); done < <(find .cursor/rules -type f \( -name '*.md' -o -name '*.mdc' \) | sort | head -20)
  fi
  if (( ${#found[@]} )); then local joined; joined="$(IFS=,; echo "${found[*]}")"; echo "${joined//,/, }"; else echo "none found"; fi
}
conventions_list="$(conventions)"

role_text() { awk -v r="## $1" '$0==r {on=1; next} /^## / {on=0} on && NF' "$REF_DIR/roles.md"; }

render_prompt() {
  local tpl
  if [[ "$mode" == plan ]]; then tpl="$(<"$REF_DIR/plan-audit-prompt.md")"
  else tpl="$(<"$REF_DIR/code-review-prompt.md")"; fi
  tpl="${tpl//\{\{PLAN_FILE\}\}/$plan_file}"
  tpl="${tpl//\{\{DIFF_FILE\}\}/$diff_file}"
  tpl="${tpl//\{\{BASE_SHA\}\}/$base}"
  tpl="${tpl//\{\{REPO_ROOT\}\}/$repo_root}"
  tpl="${tpl//\{\{CONVENTIONS\}\}/$conventions_list}"
  tpl="${tpl//\{\{ROLE\}\}/$(role_text "$1")}"
  printf '%s\n' "$tpl"
}
for r in full critic skeptic; do
  suffix="$([[ "$r" == full ]] && echo "" || echo ".$r")"
  render_prompt "$r" | publish "$dir/$mode-prompt$suffix.md"
done

if (( prepare_only )); then
  echo "prompt: $dir/$mode-prompt.md (roles: $mode-prompt.critic.md, $mode-prompt.skeptic.md)"
  [[ "$mode" == code ]] && echo "diff:   $diff_file"
  exit 0
fi

provider_of() { case "$1" in claude) echo anthropic;; codex) echo openai;; gemini) echo google;; esac; }
provider_of_model() {
  local m; m="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  case "$m" in
    *claude*|*opus*|*sonnet*|*haiku*|*fable*) echo anthropic ;;
    *gpt*|o[0-9]*|*/o[0-9]*|*codex*) echo openai ;;
    *gemini*) echo google ;;
  esac
}
cli_bin() { case "$1" in cursor) command -v cursor-agent || true;; *) command -v "$1" || true;; esac; }
has() { [[ -n "$(cli_bin "$1")" ]]; }
native_for() { case "$1" in anthropic) echo claude;; openai) echo codex;; google) echo gemini;; esac; }

cursor_model() {
  case "$1" in
    anthropic) echo "${XR_CURSOR_MODEL_ANTHROPIC:-claude-opus-5-5-high}" ;;
    openai)    echo "${XR_CURSOR_MODEL_OPENAI:-gpt-6.2-sol-high}" ;;
    google)    echo "${XR_CURSOR_MODEL_GOOGLE:-gemini-4-neon-high}" ;;
  esac
}

# Preferred order of reviewer providers for each caller provider.
case "$self" in
  anthropic) others=(openai google) ;;
  openai)    others=(anthropic google) ;;
  google)    others=(anthropic openai) ;;
esac

if [[ -n "$model" ]]; then
  mp="$(provider_of_model "$model")"
  [[ -n "$mp" ]] || die "can't tell the provider of --model $model"
  [[ "$mp" != "$self" ]] || die "--model $model is the same provider as --self $self"
  if [[ "$reviewer" != auto && "$reviewer" != cursor ]]; then
    [[ "$(provider_of "$reviewer")" == "$mp" ]] || die "--model $model doesn't belong to --reviewer $reviewer"
  fi
  others=("$mp")
fi

# Each entry: "<cli>:<provider>"
targets=()
if [[ "$reviewer" == cursor ]]; then
  has cursor || die "cursor-agent not installed" 2
  targets+=("cursor:${others[0]}")
elif [[ "$reviewer" != auto ]]; then
  [[ "$(provider_of "$reviewer")" != "$self" ]] || die "$reviewer is the same provider as --self $self; pick another reviewer"
  has "$reviewer" || die "$reviewer CLI not installed" 2
  targets+=("$reviewer:$(provider_of "$reviewer")")
elif (( all )); then
  for p in "${others[@]}"; do
    n="$(native_for "$p")"
    if has "$n"; then targets+=("$n:$p"); elif has cursor; then targets+=("cursor:$p"); fi
  done
else
  for p in "${others[@]}"; do
    n="$(native_for "$p")"
    if has "$n"; then targets+=("$n:$p"); break; fi
  done
  if (( ${#targets[@]} == 0 )) && has cursor; then targets+=("cursor:${others[0]}"); fi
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
for t in "${targets[@]}"; do
  if [[ "$t" == cursor:* ]]; then
    cm="$(cursor_model "${t##*:}")"
    [[ "$(provider_of_model "$cm")" == "${t##*:}" ]] || die "Cursor model '$cm' is not a ${t##*:} model; set it with --model or XR_CURSOR_MODEL_*"
  fi
done

model_label() {
  local cli="${1%%:*}" p="${1##*:}"
  case "$cli" in
    claude) echo "${XR_CLAUDE_MODEL:-opus} (effort ${XR_CLAUDE_EFFORT:-high})" ;;
    codex)  echo "${XR_CODEX_MODEL:-codex default} (effort ${XR_CODEX_EFFORT:-high})" ;;
    gemini) echo "${XR_GEMINI_MODEL:-gemini default}" ;;
    cursor) cursor_model "$p" ;;
  esac
}

if command -v timeout >/dev/null; then timeout_bin=timeout
elif command -v gtimeout >/dev/null; then timeout_bin=gtimeout
else timeout_bin=""; fi

# with_deadline CMD...: run CMD; TERM after $timeout_s seconds, KILL $grace_s seconds later.
with_deadline() {
  if [[ -n "$timeout_bin" ]]; then "$timeout_bin" -k "$grace_s" "$timeout_s" "$@"; return; fi
  "$@" <&0 & local pid=$!
  (
    sp=""
    trap '[[ -n "$sp" ]] && kill "$sp" 2>/dev/null; exit 0' TERM
    sleep "$timeout_s" & sp=$!
    wait "$sp"; kill -TERM "$pid" 2>/dev/null
    sleep "$grace_s" & sp=$!; wait "$sp"; kill -KILL "$pid" 2>/dev/null
  ) & local watchdog=$!
  local rc=0; wait "$pid" || rc=$?
  kill "$watchdog" 2>/dev/null || true
  wait "$watchdog" 2>/dev/null || true
  return "$rc"
}

# Gemini's file tools skip git-ignored paths, so it gets plan and diff on stdin.
gemini_stdin() {
  printf 'Contents of %s:\n\n' "$plan_file"; cat "$plan_file"
  if [[ "$mode" == code ]]; then printf '\n\nContents of %s:\n\n' "$diff_file"; cat "$diff_file"; fi
}

json_summary() {
  local line
  line="$(grep -E '^\{ *"verdict"' "$1" | tail -1 || true)"
  echo "${line:-no-summary}"
}

run_dir="$(mktemp -d)"

run_reviewer() {
  local target="$1" out="$2" role="$3" cli="${1%%:*}" p="${1##*:}" bin rc=0 prompt
  local raw="$run_dir/${p}.raw" stdout="$run_dir/${p}.stdout" log="$run_dir/${p}.log"
  local suffix; suffix="$([[ "$role" == full ]] && echo "" || echo ".$role")"
  prompt="$(<"$dir/$mode-prompt$suffix.md")"
  bin="$(cli_bin "$cli")"
  local -a cmd
  case "$cli" in
    claude)
      cmd=("$bin" -p "$prompt" --model "${XR_CLAUDE_MODEL:-opus}" --effort "${XR_CLAUDE_EFFORT:-high}"
           --restricted --strict-mcp-config --tools "Read,Glob,Grep"
           --permission-mode dontAsk --no-session-persistence --output-format text) ;;
    codex)
      cmd=("$bin" exec -s read-only --ignore-user-config --ignore-rules --skip-git-repo-check --ephemeral
           -c "model_reasoning_effort=${XR_CODEX_EFFORT:-high}" -o "$raw")
      [[ -n "${XR_CODEX_MODEL:-}" ]] && cmd+=(-m "$XR_CODEX_MODEL")
      cmd+=("$prompt") ;;
    gemini)
      cmd=("$bin" --approval-mode default --policy "$REF_DIR/gemini-readonly-policy.toml"
           --extensions none --allowed-mcp-server-names __none__ -o text)
      [[ -n "${XR_GEMINI_MODEL:-}" ]] && cmd+=(-m "$XR_GEMINI_MODEL")
      [[ "${XR_GEMINI_SKIP_TRUST:-0}" == 1 ]] && cmd+=(--skip-trust)
      cmd+=(-p "$prompt") ;;
    cursor)
      cmd=("$bin" -p --mode ask --trust --output-format text --model "$(cursor_model "$p")" "$prompt") ;;
  esac

  if [[ "$cli" == gemini ]]; then
    with_deadline "${cmd[@]}" < <(gemini_stdin) >"$stdout" 2>"$log" || rc=$?
  else
    with_deadline "${cmd[@]}" </dev/null >"$stdout" 2>"$log" || rc=$?
  fi
  [[ "$cli" == codex && -s "$raw" ]] || mv -f "$stdout" "$raw"

  if (( rc != 0 )) || [[ ! -s "$raw" ]]; then
    { cat "$log"; [[ -f "$raw" ]] && cat "$raw"; } | publish "$out.log"
    echo "xreview: $cli ($p) failed with exit $rc; see $out.log" >&2
    if [[ "$cli" == gemini && $rc -eq 55 ]]; then
      echo "xreview: Gemini refuses untrusted folders; trust $repo_root once in interactive gemini, or set XR_GEMINI_SKIP_TRUST=1 (this also loads the repo's .gemini settings)" >&2
    fi
    return 3
  fi
  {
    echo "<!-- reviewer: $cli | provider: $p | model: $(model_label "$target") | role: $role | mode: $mode | base: $base | $(date -u +%Y-%m-%dT%H:%M:%SZ) -->"
    echo
    cat "$raw"
  } | publish "$out"
}

before="$(tree_state)"
pids=() outs=()
# shellcheck disable=SC2329  # used by stop_reviewers
descendants() {
  local child
  for child in $(pgrep -P "$1" 2>/dev/null); do echo "$child"; descendants "$child"; done
}
# shellcheck disable=SC2329  # invoked via trap
stop_reviewers() {
  local pid tree=()
  for pid in ${pids[@]+"${pids[@]}"}; do tree+=("$pid"); while IFS= read -r c; do tree+=("$c"); done < <(descendants "$pid"); done
  if (( ${#tree[@]} )); then
    kill -TERM "${tree[@]}" 2>/dev/null || true
    sleep "$grace_s"
    kill -KILL "${tree[@]}" 2>/dev/null || true
  fi
  rm -rf "$run_dir"
  exit 130
}
trap stop_reviewers INT TERM
for i in "${!targets[@]}"; do
  t="${targets[$i]}"
  if (( all )); then
    out="$dir/$name.${t##*:}.md"
    role="$([[ $i -eq 0 ]] && echo critic || echo skeptic)"
    (( ${#targets[@]} > 1 )) || role=full
  else
    out="$dir/$name.md"; role=full
  fi
  echo "xreview: $mode review by ${t%%:*} ($(model_label "$t"), provider ${t##*:}, role $role) → $out" >&2
  run_reviewer "$t" "$out" "$role" & pids+=($!); outs+=("$out")
done

failed=0
for i in "${!pids[@]}"; do wait "${pids[$i]}" || failed=$((failed+1)); done
trap - INT TERM
rm -rf "$run_dir"

if [[ "$(tree_state)" != "$before" ]]; then
  echo "xreview: WARNING reviewer modified the working tree; inspect 'git status' and 'git diff' before continuing" >&2
  exit 4
fi

for o in "${outs[@]}"; do [[ -f "$o" ]] && echo "$o $(json_summary "$o")"; done
if (( failed > 0 )); then
  echo "xreview: $failed of ${#targets[@]} reviewer(s) failed; the review is incomplete" >&2
  exit 3
fi
exit 0
