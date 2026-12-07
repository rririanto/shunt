#!/bin/bash
# Shared hook I/O helpers for Shunt (Antigravity, OpenAI Codex, and Claude Code).
#
# Host wire contracts:
#   - Antigravity: stdin has .hookEventName / .toolCall (camelCase)
#       allow -> {"decision":"allow"}
#       block -> {"decision":"deny","reason":"..."}
#   - OpenAI Codex: stdin has .hook_event_name / .turn_id
#       allow -> {}  (passes through without overriding user approval policy)
#       block -> {"decision":"block","reason":"..."}
#   - Claude Code: stdin has .tool_input (legacy/upstream format)
#       allow -> {"decision":"allow"}
#       block -> {"decision":"block","reason":"..."}

SHUNT_HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SHUNT_ROOT="$(cd "$SHUNT_HOOK_DIR/.." && pwd)"
SHUNT_BULK_READ_CMD="$SHUNT_ROOT/scripts/bulk-read"

shunt_min_lines() {
  local min="${SHUNT_MIN_LINES:-350}"
  case "$min" in ''|*[!0-9]*) min=350 ;; esac
  printf '%s' "$min"
}

shunt_max_direct_bytes() {
  local max="${SHUNT_MAX_DIRECT_BYTES:-50000}"
  case "$max" in ''|*[!0-9]*) max=50000 ;; esac
  printf '%s' "$max"
}

shunt_resolve_path() {
  local raw_path="$1" base_cwd="$2"
  [ -z "$raw_path" ] && return 0

  case "$raw_path" in
    "~")   raw_path="$HOME" ;;
    "~/"*) raw_path="$HOME/${raw_path#~/}" ;;
  esac

  case "$raw_path" in
    /*) printf '%s' "$raw_path" ;;
    *)
      if [ -n "$base_cwd" ]; then
        printf '%s/%s' "${base_cwd%/}" "$raw_path"
      else
        printf '%s' "$raw_path"
      fi
      ;;
  esac
}

shunt_allow() {
  local host="${1:-claude}"
  case "$host" in
    codex)
      echo '{}'
      ;;
    *)
      echo '{"decision": "allow"}'
      ;;
  esac
}

shunt_block() {
  local host="${1:-claude}" reason="$2"
  case "$host" in
    antigravity)
      jq -cn --arg reason "$reason" '{decision: "deny", reason: $reason}'
      ;;
    *)
      jq -cn --arg reason "$reason" '{decision: "block", reason: $reason}'
      ;;
  esac
}
