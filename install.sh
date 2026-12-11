#!/usr/bin/env bash
# Install the cross-model-review skill for Cursor, Claude Code and/or Codex.
#
#   ./install.sh                     # user-level, all three harnesses (symlinks)
#   ./install.sh --only cursor,claude
#   ./install.sh --project ~/code/app   # into that repo instead of $HOME
#   ./install.sh --copy              # copy instead of symlink
#   ./install.sh --uninstall
set -euo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/skills/cross-model-review"
NAME="cross-model-review"
only="cursor,claude,codex" project="" copy=0 uninstall=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --only) only="$2"; shift 2 ;;
    --project) project="$(cd "$2" && pwd)"; shift 2 ;;
    --copy) copy=1; shift ;;
    --uninstall) uninstall=1; shift ;;
    -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 1 ;;
  esac
done

target_dir() {
  if [[ -n "$project" ]]; then
    case "$1" in
      cursor) echo "$project/.cursor/skills" ;;
      claude) echo "$project/.claude/skills" ;;
      codex)  echo "$project/.agents/skills" ;;
    esac
  else
    case "$1" in
      cursor) echo "$HOME/.cursor/skills" ;;
      claude) echo "$HOME/.claude/skills" ;;
      codex)  echo "${CODEX_HOME:-$HOME/.codex}/skills" ;;
    esac
  fi
}

IFS=',' read -ra harnesses <<< "$only"
for h in "${harnesses[@]}"; do
  case "$h" in cursor|claude|codex) ;; *) echo "unknown harness: $h" >&2; exit 1 ;; esac
  dest="$(target_dir "$h")/$NAME"
  if (( uninstall )); then
    rm -rf "$dest" && echo "removed  $dest"
    continue
  fi
  mkdir -p "$(dirname "$dest")"
  rm -rf "$dest"
  if (( copy )); then cp -R "$SRC" "$dest"; else ln -s "$SRC" "$dest"; fi
  echo "$h: $dest"
done

(( uninstall )) && exit 0
chmod +x "$SRC/scripts/xreview.sh"

echo
echo "Reviewer CLIs found (need at least one from a provider other than your main agent's):"
for c in claude codex gemini cursor-agent; do
  if command -v "$c" >/dev/null; then echo "  + $c"; else echo "  - $c (not installed)"; fi
done
