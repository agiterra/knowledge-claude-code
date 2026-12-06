#!/bin/bash
# Stop hook: opportunistically checkpoint the vault if it's dirty.
#
# Why: SessionEnd (session-end.sh) catches graceful exits, but vault writes
# made during a session aren't persisted to the remote until exit. If the
# session crashes, loses power, or runs long enough that a teammate borrows
# the personai mid-session (e.g. via agiterra/seance), they see the LAST
# pushed state — typically yesterday's session-end snapshot.
#
# This hook fires at every agent-turn boundary (Stop event). If the vault
# has uncommitted changes, it runs the same checkpoint.sh that session-end
# uses — atomic, well-tested. Clean vault = no-op (sub-millisecond exit).
#
# Loss window improves from "the whole session" to "one agent turn."
#
# Failure mode discipline (v0.7.7, 2026-05-29): this hook is opportunistic.
# The agent's turn must NEVER fail because of a checkpoint hiccup. The
# original `set -euo pipefail` combined with `2>&1 | tail -3` swallowed
# stderr AND propagated any non-zero exit, which CC surfaced as
# "Failed with non-blocking status code: No stderr output" — useless
# without the underlying error message. v0.7.7 drops `-e`, ends with an
# explicit `exit 0`, and redirects the checkpoint run's output to
# $VAULT_DIR/.last-checkpoint.log for post-hoc debugging.

set -uo pipefail

INPUT=$(cat)
CWD=$(echo "$INPUT" | jq -r '.cwd // empty')
. "$(dirname "$0")/project-cwd.sh" && [ -n "$CWD" ] && CWD=$(kh_project_cwd "$CWD")

[ -n "$CWD" ] || exit 0

# Vault via the shared knowledge-tools primitive (absolute KNOWLEDGE_VAULT wins; else $CWD/.knowledge).
__RV="$(dirname "$0")/../node_modules/@agiterra/knowledge-tools/scripts/resolve-vault.sh"
if [ -f "$__RV" ]; then . "$__RV"; else VAULT_DIR="${KNOWLEDGE_VAULT:-.knowledge}"; case "$VAULT_DIR" in /*) :;; *) VAULT_DIR="$CWD/$VAULT_DIR";; esac; fi
# A shared checkout reached only via cwd (KNOWLEDGE_VAULT unset) is never written — not even this hook's own
# log (2026-10-02, Brioche 649049; predicate from knowledge-tools >= 0.2.14, absent on the fallback path).
if type vault_is_implicit_shared_root >/dev/null 2>&1 && vault_is_implicit_shared_root; then
    echo "checkpoint-on-stop: $VAULT_DIR is a SHARED root's vault reached via cwd (KNOWLEDGE_VAULT unset) — not writing" >&2
    exit 0
fi
[ -d "$VAULT_DIR" ] || exit 0
[ -d "$VAULT_DIR/.git" ] || [ -f "$VAULT_DIR/../.git/HEAD" ] || true   # tolerate either layout

# Fast path: if the vault has no uncommitted changes AND nothing unpushed, exit silently.
# git status --porcelain is sub-millisecond on a clean tree.
# ⛔ 2026-10-19 (Baguette, VAULT-PUSH-STALE ahead=8): a clean tree is not a pushed tree. An agent that commits its
#   own vault writes leaves the tree clean every turn, so this hook exited before checkpoint.sh — which DOES push
#   an ahead branch (its 2026-09-23 fix) — ever ran. The 09-23 fix was right and applied one layer too low.
if [ -z "$(git -C "$VAULT_DIR" status --porcelain . 2>/dev/null)" ]; then
    ahead=$(git -C "$VAULT_DIR" rev-list --count '@{u}..HEAD' 2>/dev/null || echo 0)
    [ "${ahead:-0}" -gt 0 ] 2>/dev/null || exit 0
fi

# Find checkpoint.sh in the plugin cache. Same resolver as session-end.sh.
CHECKPOINT=""
# Own plugin copy first (this hook's version), else the NEWEST cached version by VERSION order.
# A bare glob loop took the lexically FIRST match: 0.7.13 before 0.7.18, and 0.7.9 after it (Herald 2026-09-24).
d="$(dirname "$0")/../node_modules/@agiterra/knowledge-tools/scripts/checkpoint.sh"
[ -f "$d" ] && CHECKPOINT="$d"
if [ -z "$CHECKPOINT" ]; then
    d=$(ls -d ~/.claude/plugins/cache/*/knowledge/*/node_modules/@agiterra/knowledge-tools/scripts/checkpoint.sh 2>/dev/null | sort -V | tail -1)
    [ -n "$d" ] && [ -f "$d" ] && CHECKPOINT="$d"
fi

if [ -z "$CHECKPOINT" ]; then
    # Fallback: sibling knowledge-tools checkout (local dev).
    PLUGIN_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
    MARKETPLACE_DIR="$(dirname "$(dirname "$PLUGIN_ROOT")")"
    for d in "$MARKETPLACE_DIR"/knowledge-tools/scripts/checkpoint.sh; do
        [ -f "$d" ] && CHECKPOINT="$d" && break
    done
fi

if [ -z "$CHECKPOINT" ]; then
    # No checkpoint script available — silent skip. Session-end will catch it
    # later if/when the script becomes available.
    exit 0
fi

TIMESTAMP=$(date +%Y-%m-%d\ %H:%M)
LOG="$VAULT_DIR/.last-checkpoint.log"
bash "$CHECKPOINT" --cwd "$CWD" --message "Auto-save vault on stop ($TIMESTAMP)" \
    > "$LOG" 2>&1 || true
exit 0
