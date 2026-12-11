#!/usr/bin/env bash
# Tests xreview.sh against stub reviewer CLIs. Run: bash tests/xreview.test.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
XR="$ROOT/skills/cross-model-plan-review/scripts/xreview.sh"
pass=0 fail=0
TMPDIRS=()
trap 'rm -rf ${TMPDIRS[@]+"${TMPDIRS[@]}"}' EXIT

check() {
  local name="$1"; shift
  if "$@"; then pass=$((pass+1)); echo "ok   $name"; else fail=$((fail+1)); echo "FAIL $name"; fi
}

# Stub CLI env knobs:
#   STUB_MUTATE=<file>     append to <file> (relative to cwd) during the review
#   STUB_FAIL=<cli>        that CLI exits 1 without output
#   STUB_RC=<cli>:<code>   that CLI exits <code> without output
#   STUB_SLEEP=<sec>       ignore TERM, spawn a child that sleeps <sec>, wait for it
setup() {
  T="$(mktemp -d)"; TMPDIRS+=("$T")
  BIN="$T/bin"; mkdir -p "$BIN"
  export CALLS="$T/calls"; : > "$CALLS"
  for cli in claude codex gemini cursor-agent; do
    cat > "$BIN/$cli" <<'EOF'
#!/usr/bin/env bash
name="$(basename "$0")"
line="$name"; for a in "$@"; do line+=" [$a]"; done
printf '%s\n' "$line" >> "$CALLS"
[[ "$name" == gemini ]] && cat > "$CALLS.gemini.stdin"
[[ -n "${STUB_MUTATE:-}" ]] && echo x >> "$STUB_MUTATE"
[[ "${STUB_FAIL:-}" == "$name" ]] && exit 1
[[ -n "${STUB_RC:-}" && "${STUB_RC%%:*}" == "$name" ]] && exit "${STUB_RC##*:}"
if [[ -n "${STUB_SLEEP:-}" ]]; then
  trap '' TERM
  sleep "$STUB_SLEEP" & echo $! > "$CALLS.child"; wait
fi
out="" prev=""
for a in "$@"; do [[ "$prev" == "-o" && "$name" == codex ]] && out="$a"; prev="$a"; done
model="" prev=""
for a in "$@"; do [[ "$prev" == "--model" ]] && model="$a"; prev="$a"; done
msg="$(printf '## Verdict APPROVE from %s %s\n{"verdict": "APPROVE", "blockers": 0}' "$name" "$model")"
if [[ -n "$out" ]]; then echo "$msg" > "$out"; else echo "$msg"; fi
EOF
    chmod +x "$BIN/$cli"
  done
  REPO="$T/repo"; mkdir -p "$REPO"; cd "$REPO" || exit 1
  git init -q && git config user.email t@t && git config user.name t
  echo a > a.txt && git add . && git commit -qm init
  D="cross-model-plan-review/demo"; mkdir -p "$D"; echo "# plan" > "$D/plan.md"
}

only() { # keep only the given stub CLIs on PATH
  local f n x k
  for f in "$BIN"/*; do
    n="$(basename "$f")"; k=0
    for x in "$@"; do [[ "$x" == "$n" ]] && k=1; done
    (( k )) || rm -f "$f"
  done
}

xr() { PATH="$BIN:/usr/bin:/bin" "$XR" "$@"; }

# 1. anthropic caller -> codex picked, read-only sandbox, output written
setup
xr --mode plan --slug demo --self anthropic >/dev/null 2>"$T/err"; rc=$?
check "success exits 0" test "$rc" -eq 0
check "anthropic self picks codex" grep -q '^codex \[exec\] \[-s\] \[read-only\]' "$CALLS"
check "plan-audit.md written with header" grep -q 'reviewer: codex' "$D/plan-audit.md"
check "plan-audit.md has reviewer output" grep -q 'APPROVE from codex' "$D/plan-audit.md"
check "base.sha recorded" test "$(cat "$D/base.sha")" = "$(git rev-parse HEAD)"
check "workspace excluded from git" grep -qxF '/cross-model-plan-review/' .git/info/exclude
check "workspace not in git status" test -z "$(git status --porcelain)"
check "claude not called" bash -c "! grep -q '^claude' '$CALLS'"

# 2. openai caller -> claude picked with only read tools, no shell, no MCP
setup
xr --mode plan --slug demo --self openai >/dev/null 2>&1
check "openai self picks claude" grep -q '^claude \[-p\]' "$CALLS"
check "claude restricted to read tools" grep -q '\[--restricted\] \[--strict-mcp-config\] \[--tools\] \[Read,Glob,Grep\]' "$CALLS"
check "claude dontAsk, no session saved" grep -q '\[dontAsk\] \[--no-session-persistence\]' "$CALLS"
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

# 4. --all runs one reviewer per other provider, gemini gets inputs on stdin
setup
xr --mode plan --slug demo --self anthropic --all >/dev/null 2>&1
check "--all writes openai review" grep -q 'from codex' "$D/plan-audit.openai.md"
check "--all writes google review" grep -q 'from gemini' "$D/plan-audit.google.md"
check "gemini in default (read-only headless) mode" grep -q '^gemini \[--approval-mode\] \[default\]' "$CALLS"
check "gemini gets plan.md on stdin" grep -q '# plan' "$CALLS.gemini.stdin"

# 5. --all with only cursor-agent: one file per provider, no collision
setup; only cursor-agent
xr --mode plan --slug demo --self anthropic --all >/dev/null 2>&1
check "cursor --all openai file" grep -q 'gpt-' "$D/plan-audit.openai.md"
check "cursor --all google file" grep -q 'gemini-' "$D/plan-audit.google.md"

# 6. auto order: native CLIs of every other provider before cursor-agent
setup; only gemini cursor-agent claude
xr --mode plan --slug demo --self anthropic >/dev/null 2>&1
check "gemini preferred over cursor-agent" grep -q '^gemini' "$CALLS"
check "cursor-agent not used" bash -c "! grep -q '^cursor-agent' '$CALLS'"

# 7. fallback to cursor-agent with other-provider model
setup; only cursor-agent claude
xr --mode plan --slug demo --self anthropic >/dev/null 2>&1
check "cursor fallback uses openai model in ask mode" grep -q '^cursor-agent \[-p\] \[--mode\] \[ask\].*\[gpt-' "$CALLS"
check "same-provider claude not used" bash -c "! grep -q '^claude' '$CALLS'"

# 8. no reviewer available / same-provider reviewer
setup; only claude
xr --mode plan --slug demo --self anthropic >/dev/null 2>&1; rc=$?
check "no other-provider reviewer exits 2" test "$rc" -eq 2
setup
xr --mode plan --slug demo --self anthropic --reviewer claude >/dev/null 2>&1; rc=$?
check "same-provider --reviewer rejected" test "$rc" -eq 1

# 9. mutations are caught: new file, and edit of an existing untracked file
setup
STUB_MUTATE=mutated.txt xr --mode plan --slug demo --self anthropic >/dev/null 2>&1; rc=$?
check "new file exits 4" test "$rc" -eq 4
setup
echo keep > notes.txt
STUB_MUTATE=notes.txt xr --mode plan --slug demo --self anthropic >/dev/null 2>&1; rc=$?
check "edit of existing untracked file exits 4" test "$rc" -eq 4
setup
echo staged > a.txt && git add a.txt
STUB_MUTATE=a.txt xr --mode plan --slug demo --self anthropic >/dev/null 2>&1; rc=$?
check "edit of already-modified file exits 4" test "$rc" -eq 4

# 10. --tree-state changes on untracked content edits
setup
echo one > u.txt
s1="$(xr --tree-state)"; echo two >> u.txt; s2="$(xr --tree-state)"
check "--tree-state sees untracked edits" test "$s1" != "$s2"

# 11. prepare-only writes prompt with placeholders filled, calls nothing
setup
echo z > z.txt
xr --mode code --slug demo --prepare-only >/dev/null 2>&1
check "prepare-only works without --self" test -s "$D/code-prompt.md"
check "prepare-only calls no CLI" test ! -s "$CALLS"
check "prompt placeholders filled" bash -c "! grep -q '{{' '$D/code-prompt.md' && grep -q 'diff.patch' '$D/code-prompt.md'"

# 12. workspace folder follows the skill folder name
setup
cp -R "$ROOT/skills/cross-model-plan-review" "$T/my-review"
mkdir -p my-review/demo && echo "# plan" > my-review/demo/plan.md
PATH="$BIN:/usr/bin:/bin" "$T/my-review/scripts/xreview.sh" --mode plan --slug demo --self anthropic >/dev/null 2>&1
check "renamed skill uses its own folder" test -s my-review/demo/plan-audit.md

# 13. input validation
setup
xr --mode plan --slug "../x" --self anthropic >/dev/null 2>&1; rc=$?
check "path-like slug rejected" test "$rc" -eq 1
xr --mode plan --slug demo --self >/dev/null 2>&1; rc=$?
check "flag without value rejected" test "$rc" -eq 1
xr --mode plan --slug demo --self anthropic --timeout abc >/dev/null 2>&1; rc=$?
check "bad timeout rejected" test "$rc" -eq 1
xr --mode plan --slug demo --self anthropic --all --reviewer codex >/dev/null 2>&1; rc=$?
check "--all with --reviewer rejected" test "$rc" -eq 1
setup
rm -rf cross-model-plan-review && mkdir -p "$T/elsewhere/demo" && echo "# p" > "$T/elsewhere/demo/plan.md"
ln -s "$T/elsewhere" cross-model-plan-review
xr --mode plan --slug demo --self anthropic >/dev/null 2>&1; rc=$?
check "symlinked workspace rejected" test "$rc" -eq 1

# 14. --base stores the resolved commit, not the ref
setup
first="$(git rev-parse HEAD)"; echo c > c.txt && git add c.txt && git commit -qm c
xr --mode code --slug demo --self anthropic --base HEAD~1 >/dev/null 2>&1
check "--base resolved to sha" test "$(cat "$D/base.sha")" = "$first"

# 15. --model sets the chosen reviewer's model and is provider-checked
setup
xr --mode plan --slug demo --self openai --reviewer claude --model claude-opus-5-5 >/dev/null 2>&1
check "--model passed to claude" grep -q '\[--model\] \[claude-opus-5-5\]' "$CALLS"
setup
xr --mode plan --slug demo --self openai --model gemini-4-neon >/dev/null 2>&1
check "--model without --reviewer picks that provider's CLI" grep -q '^gemini.*\[-m\] \[gemini-4-neon\]' "$CALLS"
setup; only cursor-agent
xr --mode plan --slug demo --self openai --reviewer cursor --model gemini-4-neon-xhigh >/dev/null 2>&1
check "--model passed to cursor-agent" grep -q '\[--model\] \[gemini-4-neon-xhigh\]' "$CALLS"
check "cursor provider follows --model" grep -q 'provider: google' "$D/plan-audit.md"
setup
xr --mode plan --slug demo --self anthropic --model claude-opus-5-5 >/dev/null 2>&1; rc=$?
check "same-provider --model rejected" test "$rc" -eq 1
xr --mode plan --slug demo --self openai --reviewer codex --model claude-opus-5-5 >/dev/null 2>&1; rc=$?
check "--model/--reviewer mismatch rejected" test "$rc" -eq 1
setup; only cursor-agent
XR_CURSOR_MODEL_OPENAI=claude-opus-5-5 xr --mode plan --slug demo --self anthropic --reviewer cursor >/dev/null 2>&1; rc=$?
check "same-provider cursor env model rejected" test "$rc" -eq 1

# 16. failures: exit 3, partial --all failure reported, stale output removed
setup
xr --mode plan --slug demo --self anthropic >/dev/null 2>&1
STUB_FAIL=codex xr --mode plan --slug demo --self anthropic >/dev/null 2>&1; rc=$?
check "reviewer failure exits 3" test "$rc" -eq 3
check "stale review removed on failure" test ! -e "$D/plan-audit.md"
check "failure log kept" test -e "$D/plan-audit.md.log"
setup
STUB_FAIL=gemini xr --mode plan --slug demo --self anthropic --all >"$T/out" 2>&1; rc=$?
check "partial --all failure exits 3" test "$rc" -eq 3
check "successful --all review kept" test -s "$D/plan-audit.openai.md"

# 17. codex and gemini run isolated from user config, MCP, extensions
setup
xr --mode plan --slug demo --self anthropic --all >/dev/null 2>&1
check "codex ignores user config and rules" grep -q '^codex.*\[--ignore-user-config\] \[--ignore-rules\]' "$CALLS"
check "gemini uses read-only policy" grep -q '^gemini.*\[--policy\] \[[^]]*gemini-readonly-policy.toml\]' "$CALLS"
check "gemini without extensions and MCP" grep -q '\[--extensions\] \[none\] \[--allowed-mcp-server-names\] \[__none__\]' "$CALLS"

# 18. roles: --all gives critic + skeptic, single gets full
check "--all first reviewer is critic" grep -q 'role: critic' "$D/plan-audit.openai.md"
check "--all second reviewer is skeptic" grep -q 'role: skeptic' "$D/plan-audit.google.md"
check "skeptic prompt has skeptic role" grep -q 'Your role: SKEPTIC' "$D/plan-prompt.skeptic.md"
check "full prompt has full role" grep -q 'Your role: complete reviewer' "$D/plan-prompt.md"
check "no unfilled placeholders" bash -c "! grep -q '{{' '$D'/plan-prompt*.md"

# 19. conventions files are passed to the reviewer
setup
echo rules > AGENTS.md && mkdir -p .cursor/rules && echo r > .cursor/rules/style.mdc && git add -A && git commit -qm conv
xr --mode plan --slug demo --prepare-only >/dev/null 2>&1
check "AGENTS.md listed in prompt" grep -q "$REPO/AGENTS.md" "$D/plan-prompt.md"
check ".cursor/rules listed in prompt" grep -q "$REPO/.cursor/rules/style.mdc" "$D/plan-prompt.md"
setup
xr --mode plan --slug demo --prepare-only >/dev/null 2>&1
check "no conventions -> 'none found'" grep -q 'none found' "$D/plan-prompt.md"

# 20. JSON summary printed on stdout
setup
xr --mode plan --slug demo --self anthropic >"$T/out" 2>/dev/null
check "stdout has file + json summary" grep -q 'plan-audit.md {"verdict": "APPROVE", "blockers": 0}' "$T/out"

# 21. stale outputs from earlier runs are removed
setup
echo old > "$D/plan-audit.google.md"
xr --mode plan --slug demo --self anthropic >/dev/null 2>&1
check "stale per-provider review removed" test ! -e "$D/plan-audit.google.md"

# 22. a symlinked artifact is replaced, never followed
setup
echo precious > "$T/outside.txt"
echo z > z.txt
ln -s "$T/outside.txt" "$D/diff.patch"
xr --mode code --slug demo --self anthropic >/dev/null 2>&1
check "symlink target untouched" grep -qx precious "$T/outside.txt"
check "diff.patch is a regular file now" bash -c "[[ -f '$D/diff.patch' && ! -L '$D/diff.patch' ]]"

# 23. unknown / wrong-provider Cursor model rejected
setup; only cursor-agent
XR_CURSOR_MODEL_OPENAI=mystery-model xr --mode plan --slug demo --self anthropic >/dev/null 2>&1; rc=$?
check "unknown cursor model rejected" test "$rc" -eq 1
XR_CURSOR_MODEL_GOOGLE=gpt-6.2-sol-high xr --mode plan --slug demo --self anthropic --all >/dev/null 2>&1; rc=$?
check "wrong-provider cursor model rejected" test "$rc" -eq 1

# 24. local git config edits are detected
setup
STUB_MUTATE=.git/config xr --mode plan --slug demo --self anthropic >/dev/null 2>&1; rc=$?
check ".git/config edit exits 4" test "$rc" -eq 4

# 25. timeout kills a reviewer that ignores TERM, including its children
setup
start=$SECONDS
STUB_SLEEP=60 XR_TIMEOUT=1 XR_KILL_GRACE=1 xr --mode plan --slug demo --self anthropic >/dev/null 2>&1; rc=$?
check "timed-out reviewer exits 3" test "$rc" -eq 3
check "timeout enforced quickly" test $((SECONDS - start)) -lt 15
check "timed-out reviewer child killed" bash -c "! kill -0 \$(cat '$CALLS.child') 2>/dev/null"

# 26. interrupting xreview.sh kills reviewer process groups
setup
STUB_SLEEP=60 XR_KILL_GRACE=1 PATH="$BIN:/usr/bin:/bin" "$XR" --mode plan --slug demo --self anthropic >/dev/null 2>&1 &
xpid=$!
for _ in $(seq 50); do [[ -s "$CALLS.child" ]] && break; sleep 0.1; done
kill -TERM "$xpid"; wait "$xpid"; rc=$?
sleep 0.5
check "interrupted run exits 130" test "$rc" -eq 130
check "reviewer child killed on interrupt" bash -c "! kill -0 \$(cat '$CALLS.child') 2>/dev/null"

# 27. user diff config (external diff, textconv) doesn't leak into diff.patch or tree state
setup
echo b >> a.txt
git config diff.external false
xr --mode code --slug demo --self anthropic >/dev/null 2>&1; rc=$?
check "external diff ignored: exits 0" test "$rc" -eq 0
check "external diff ignored: real patch" grep -q '^+b' "$D/diff.patch"
s1="$(xr --slug demo --tree-state)"; s2="$(xr --slug demo --tree-state)"
check "tree state stable with external diff" test "$s1" = "$s2"

# 28. Gemini untrusted-folder exit explains the fix; --skip-trust is opt-in
setup
STUB_RC=gemini:55 xr --mode plan --slug demo --self openai --reviewer gemini >/dev/null 2>"$T/err"; rc=$?
check "gemini exit 55 exits 3" test "$rc" -eq 3
check "gemini exit 55 explains trust" grep -q 'XR_GEMINI_SKIP_TRUST' "$T/err"
check "gemini no --skip-trust by default" bash -c "! grep -q 'skip-trust' '$CALLS'"
: > "$CALLS"
XR_GEMINI_SKIP_TRUST=1 xr --mode plan --slug demo --self openai --reviewer gemini >/dev/null 2>&1
check "gemini --skip-trust opt-in" grep -q '\[--skip-trust\]' "$CALLS"

# 29. without timeout(1), the watchdog enforces the deadline and leaves no sleeper behind
setup
NOTO="$T/notimeout"; mkdir -p "$NOTO"
for f in /usr/bin/* /bin/*; do
  n="$(basename "$f")"
  [[ "$n" == timeout || "$n" == gtimeout || -e "$NOTO/$n" ]] || ln -s "$f" "$NOTO/$n"
done
XR_TIMEOUT=4242 PATH="$BIN:$NOTO" "$XR" --mode plan --slug demo --self anthropic >/dev/null 2>&1; rc=$?
check "no-timeout fallback run exits 0" test "$rc" -eq 0
check "no-timeout fallback leaves no sleeper" bash -c "! pgrep -fx 'sleep 4242' >/dev/null"
start=$SECONDS
STUB_SLEEP=60 XR_TIMEOUT=1 XR_KILL_GRACE=1 PATH="$BIN:$NOTO" "$XR" --mode plan --slug demo --self anthropic >/dev/null 2>&1; rc=$?
check "no-timeout fallback times out with exit 3" test "$rc" -eq 3
check "no-timeout fallback enforced quickly" test $((SECONDS - start)) -lt 15

# 30. invalid --base names the bad ref
setup
xr --mode plan --slug demo --self anthropic --base nope123 >/dev/null 2>"$T/err"
check "invalid --base names the ref" grep -q 'invalid --base: nope123' "$T/err"

echo; echo "passed: $pass, failed: $fail"
(( fail == 0 ))
