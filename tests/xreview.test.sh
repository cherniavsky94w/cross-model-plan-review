#!/usr/bin/env bash
# Tests xreview.sh against stub reviewer CLIs. Run: bash tests/xreview.test.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
XR="$ROOT/skills/cross-model-review/scripts/xreview.sh"
pass=0 fail=0

check() {
  local name="$1"; shift
  if "$@"; then pass=$((pass+1)); echo "ok   $name"; else fail=$((fail+1)); echo "FAIL $name"; fi
}

setup() {
  T="$(mktemp -d)"
  BIN="$T/bin"; mkdir -p "$BIN"
  export CALLS="$T/calls"; : > "$CALLS"
  for cli in claude codex gemini cursor-agent; do
    cat > "$BIN/$cli" <<'EOF'
#!/usr/bin/env bash
name="$(basename "$0")"
printf '%s' "$name" >> "$CALLS"; printf ' [%s]' "$@" >> "$CALLS"; echo >> "$CALLS"
[[ -n "${STUB_MUTATE:-}" ]] && echo x > mutated.txt
out=""
prev=""
for a in "$@"; do [[ "$prev" == "-o" && "$name" == codex ]] && out="$a"; prev="$a"; done
if [[ -n "$out" ]]; then echo "## Verdict APPROVE from $name" > "$out"; else echo "## Verdict APPROVE from $name"; fi
EOF
    chmod +x "$BIN/$cli"
  done
  REPO="$T/repo"; mkdir -p "$REPO"; cd "$REPO" || exit 1
  git init -q && git config user.email t@t && git config user.name t
  echo a > a.txt && git add . && git commit -qm init
  D="cross-model-review/demo"; mkdir -p "$D"; echo "# plan" > "$D/plan.md"
}

only() { # keep only the given stub CLIs on PATH
  local keep=("$@")
  for f in "$BIN"/*; do
    local n; n="$(basename "$f")"; local k=0
    for x in "${keep[@]}"; do [[ "$x" == "$n" ]] && k=1; done
    (( k )) || rm -f "$f"
  done
}

xr() { PATH="$BIN:/usr/bin:/bin" "$XR" "$@"; }

# 1. anthropic caller -> codex picked, read-only sandbox, output written
setup
xr --mode plan --slug demo --self anthropic >/dev/null 2>"$T/err"
check "anthropic self picks codex" grep -q '^codex \[exec\] \[-s\] \[read-only\]' "$CALLS"
check "plan-audit.md written with header" grep -q 'reviewer: codex' "$D/plan-audit.md"
check "plan-audit.md has reviewer output" grep -q 'APPROVE from codex' "$D/plan-audit.md"
check "base.sha recorded" test "$(cat "$D/base.sha")" = "$(git rev-parse HEAD)"
check "workspace excluded from git" grep -qxF '/cross-model-review/' .git/info/exclude
check "workspace not in git status" test -z "$(git status --porcelain)"
check "claude not called" bash -c "! grep -q '^claude' '$CALLS'"

# 2. openai caller -> claude picked in dontAsk mode, no Edit tools
setup
xr --mode plan --slug demo --self openai >/dev/null 2>&1
check "openai self picks claude" grep -q '^claude \[-p\]' "$CALLS"
check "claude uses dontAsk + disallows Edit" grep -q '\[dontAsk\].*\[--disallowedTools\] \[Edit,Write' "$CALLS"
check "claude defaults to opus" grep -q '\[--model\] \[opus\]' "$CALLS"

# 3. code mode diff includes committed, uncommitted and untracked changes
setup
xr --mode code --slug demo --self anthropic >/dev/null 2>"$T/err"; rc=$?
check "code mode with no changes exits 1" test "$rc" -eq 1
echo b > b.txt && git add b.txt && git commit -qm b
echo changed > a.txt
echo new > untracked.txt
xr --mode code --slug demo --self anthropic >/dev/null 2>&1
check "diff has committed file" grep -q 'b/b.txt' "$D/diff.patch"
check "diff has uncommitted change" grep -q '+changed' "$D/diff.patch"
check "diff has untracked file" grep -q 'b/untracked.txt' "$D/diff.patch"
check "code-review.md written" grep -q 'APPROVE' "$D/code-review.md"

# 4. --all runs one reviewer per other provider
setup
xr --mode plan --slug demo --self anthropic --all >/dev/null 2>&1
check "--all writes codex review" test -s "$D/plan-audit.codex.md"
check "--all writes gemini review" test -s "$D/plan-audit.gemini.md"
check "gemini in plan approval mode" grep -q '^gemini \[--approval-mode\] \[plan\]' "$CALLS"

# 5. fallback to cursor-agent with other-provider model
setup; only cursor-agent claude
xr --mode plan --slug demo --self anthropic >/dev/null 2>&1
check "cursor fallback uses openai model in ask mode" grep -q '^cursor-agent \[-p\] \[--mode\] \[ask\].*\[gpt-' "$CALLS"
check "same-provider claude not used" bash -c "! grep -q '^claude' '$CALLS'"

# 6. no reviewer available
setup; only claude
xr --mode plan --slug demo --self anthropic >/dev/null 2>&1; rc=$?
check "no other-provider reviewer exits 2" test "$rc" -eq 2

# 7. explicit same-provider reviewer rejected
setup
xr --mode plan --slug demo --self anthropic --reviewer claude >/dev/null 2>&1; rc=$?
check "same-provider --reviewer rejected" test "$rc" -eq 1

# 8. reviewer that mutates the tree is caught
setup
STUB_MUTATE=1 xr --mode plan --slug demo --self anthropic >/dev/null 2>&1; rc=$?
check "tree mutation exits 4" test "$rc" -eq 4

# 9. prepare-only writes prompt with placeholders filled, calls nothing
setup
echo z > z.txt
xr --mode code --slug demo --prepare-only >/dev/null 2>&1
check "prepare-only works without --self" test -s "$D/code-prompt.md"
check "prepare-only calls no CLI" test ! -s "$CALLS"
check "prompt placeholders filled" bash -c "! grep -q '{{' '$D/code-prompt.md' && grep -q 'diff.patch' '$D/code-prompt.md'"

# 10. workspace folder follows the skill folder name
setup
cp -R "$ROOT/skills/cross-model-review" "$T/my-review"
mkdir -p my-review/demo && echo "# plan" > my-review/demo/plan.md
PATH="$BIN:/usr/bin:/bin" "$T/my-review/scripts/xreview.sh" --mode plan --slug demo --self anthropic >/dev/null 2>&1
check "renamed skill uses its own folder" test -s my-review/demo/plan-audit.md

# 11. invalid slug rejected
setup
xr --mode plan --slug "../x" --self anthropic >/dev/null 2>&1; rc=$?
check "path-like slug rejected" test "$rc" -eq 1

# 12. --model sets the chosen reviewer's model
setup
xr --mode plan --slug demo --self openai --reviewer claude --model claude-opus-5-5 >/dev/null 2>&1
check "--model passed to claude" grep -q '\[--model\] \[claude-opus-5-5\]' "$CALLS"
setup; only cursor-agent
xr --mode plan --slug demo --self openai --reviewer cursor --model gemini-4-neon-xhigh >/dev/null 2>&1
check "--model passed to cursor-agent" grep -q '\[--model\] \[gemini-4-neon-xhigh\]' "$CALLS"
check "cursor provider follows --model" grep -q 'provider: google' "$D/plan-audit.md"
setup; only cursor-agent
xr --mode plan --slug demo --self openai --reviewer cursor --model gpt-6.2-sol-high >/dev/null 2>&1; rc=$?
check "same-provider --model rejected" test "$rc" -eq 1
setup
xr --mode plan --slug demo --self openai --all --model x >/dev/null 2>&1; rc=$?
check "--model with --all rejected" test "$rc" -eq 1

echo; echo "passed: $pass, failed: $fail"
(( fail == 0 ))
