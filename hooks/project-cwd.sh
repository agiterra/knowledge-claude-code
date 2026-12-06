#!/bin/bash
# project-cwd.sh — sourced by the Stop, SessionEnd and PreCompact hooks. kh_project_cwd <cwd> prints the project root.
# WHY (2026-12-06, Brioche VAULT-PUSH-STALE ahead=8): a hook's stdin .cwd is the session's CURRENT dir, and it moves
# with every `cd`. Brioche's session sat in ~/Brioche/.knowledge, so the Stop hook looked for
# ~/Brioche/.knowledge/.knowledge, found no dir, and exited silently every turn: no auto-save, no push, for hours.
# Order: an absolute KNOWLEDGE_VAULT leaves cwd as it is (resolve-vault ignores cwd then); else CLAUDE_PROJECT_DIR when it
# holds a real vault; else the nearest ancestor of cwd (cwd included) whose .knowledge holds meta/session-state.md;
# else cwd unchanged (old behaviour). A shared root found this way is still refused by checkpoint.sh's guard.
kh_project_cwd() {
  local c=$1 d
  case "${KNOWLEDGE_VAULT:-}" in /*) printf '%s' "$c"; return 0 ;; esac
  if [ -n "${CLAUDE_PROJECT_DIR:-}" ] && [ -f "$CLAUDE_PROJECT_DIR/.knowledge/meta/session-state.md" ]; then
    printf '%s' "$CLAUDE_PROJECT_DIR"; return 0
  fi
  d=$c
  while [ -n "$d" ] && [ "$d" != / ]; do
    [ -f "$d/.knowledge/meta/session-state.md" ] && { printf '%s' "$d"; return 0; }
    d=$(dirname "$d")
  done
  printf '%s' "$c"
}
