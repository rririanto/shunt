#!/bin/bash
# Shunt eval runner: hook routing for Claude / Antigravity / Codex wire formats + transport.
#
#   bash evals/run.sh              # hooks + transport (no network, no tokens)
#   bash evals/run.sh --live       # also one real bulk-read round trip on the auto backend

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
FIX="$SCRIPT_DIR/.fixtures"
PASSED=0; FAILED=0
LIVE=false; [ "${1:-}" = "--live" ] && LIVE=true

pass() { printf "  \033[32mPASS\033[0m  %-44s %s\n" "$1" "$2"; PASSED=$((PASSED+1)); }
fail() { printf "  \033[31mFAIL\033[0m  %-44s %s\n" "$1" "$2"; FAILED=$((FAILED+1)); }

gen() { if [ "$2" -eq 0 ]; then : > "$1"; else seq 1 "$2" | awk '{print "line "NR}' > "$1"; fi; }

rm -rf "$FIX"; mkdir -p "$FIX"
for n in small:100 boundary:350 over:351 large:1200 huge:5000 empty:0 medium:250; do
  gen "$FIX/${n%%:*}.txt" "${n##*:}"
done
# minified one-liner: few lines, many bytes
head -c 80000 /dev/zero | tr '\0' 'x' > "$FIX/minified.js"

# run_hook <hook> <json> [env...] -> prints normalized decision (allow|block)
run_hook() {
  local hook="$1" json="$2"; shift 2
  local out d
  out=$(printf '%s' "$json" | env "$@" bash "$ROOT/hooks/$hook" 2>/dev/null)
  d=$(printf '%s' "$out" | jq -r '.decision // "allow"' 2>/dev/null)
  case "$d" in allow|approve) echo allow ;; block|deny) echo block ;; *) echo "invalid:$out" ;; esac
}

# raw_decision <hook> <json> -> prints the literal decision field ("" for {})
raw_decision() { printf '%s' "$2" | bash "$ROOT/hooks/$1" 2>/dev/null | jq -r '.decision // ""'; }

expect() { local name="$1" want="$2" got="$3"; [ "$want" = "$got" ] && pass "$name" "$want" || fail "$name" "want=$want got=$got"; }

# Converts an upstream (Claude) eval input into each host's wire shape
to_host() {  # host hook claude_input
  local host="$1" hook="$2" in="$3"
  case "$host" in
    claude) printf '%s' "$in" ;;
    codex)
      printf '%s' "$in" | jq -c --arg t "$([ "$hook" = check-file-size ] && echo Read || echo Bash)" \
        '. + {hook_event_name:"PreToolUse", turn_id:"t1", session_id:"s1", tool_name:$t, cwd:"/tmp"}' ;;
    antigravity)
      if [ "$hook" = check-file-size ]; then
        printf '%s' "$in" | jq -c '{hookEventName:"PreToolUse", cwd:"/tmp",
          toolCall:{name:"read_file", args:(if .tool_input.file_path != null then {Path:.tool_input.file_path} else {} end)}}'
      else
        printf '%s' "$in" | jq -c '{hookEventName:"PreToolUse", cwd:"/tmp",
          toolCall:{name:"run_command", args:(if .tool_input.command != null then {CommandLine:.tool_input.command} else {} end)}}'
      fi ;;
  esac
}

run_upstream_suite() {  # hook evals_file
  local hook="$1" file="$2" host n i name want input envs
  n=$(jq '.evals | length' "$file")
  for host in claude codex antigravity; do
    echo ""; echo "$hook  [$host format]"; echo "────────────────────────────────────────────────────────────"
    for ((i=0; i<n; i++)); do
      name=$(jq -r ".evals[$i].name" "$file")
      # Antigravity read_file has no offset/limit (it uses StartLine/EndLine, covered below)
      if [ "$host" = antigravity ] && jq -e ".evals[$i].input.tool_input | has(\"offset\") or has(\"limit\")" "$file" >/dev/null; then
        continue
      fi
      want=$(jq -r ".evals[$i].expected_decision" "$file")
      input=$(jq -c ".evals[$i].input" "$file" | sed "s|{{FIXTURES}}|$FIX|g")
      input=$(to_host "$host" "$hook" "$input")
      envs=$(jq -r ".evals[$i].env // {} | to_entries[] | \"\(.key)=\(.value)\"" "$file")
      # shellcheck disable=SC2086
      expect "$name" "$want" "$(run_hook "$hook" "$input" $envs)"
    done
  done
}

run_upstream_suite check-file-size "$SCRIPT_DIR/hook-evals.json"
run_upstream_suite check-bash-read "$SCRIPT_DIR/bash-hook-evals.json"

ag_read() { local a='{}'; [ $# -ge 2 ] && a="$2"; jq -cn --arg p "$1" --argjson a "$a" '{hookEventName:"PreToolUse", cwd:"'"$FIX"'", toolCall:{name:"read_file", args:({Path:$p} + $a)}}'; }
ag_cmd()  { jq -cn --arg c "$1" '{hookEventName:"PreToolUse", cwd:"'"$FIX"'", toolCall:{name:"run_command", args:{CommandLine:$c}}}'; }
cx_cmd()  { jq -cn --argjson c "$1" '{hook_event_name:"PreToolUse", turn_id:"t", tool_name:"Bash", cwd:"'"$FIX"'", tool_input:{command:$c}}'; }

echo ""; echo "Antigravity-specific"; echo "────────────────────────────────────────────────────────────"
expect "ag-range-small-on-large"     allow "$(run_hook check-file-size "$(ag_read "$FIX/large.txt" '{"StartLine":100,"EndLine":200}')")"
expect "ag-range-too-wide"           block "$(run_hook check-file-size "$(ag_read "$FIX/large.txt" '{"StartLine":1,"EndLine":800}')")"
expect "ag-startline-only-default"   block "$(run_hook check-file-size "$(ag_read "$FIX/huge.txt" '{"StartLine":1}')")"
expect "ag-byteoffset-continuation"  allow "$(run_hook check-file-size "$(ag_read "$FIX/large.txt" '{"ByteOffset":4000}')")"
expect "ag-relative-path-via-cwd"    block "$(run_hook check-file-size "$(ag_read "large.txt")")"
expect "ag-minified-dense-file"      block "$(run_hook check-file-size "$(ag_read "$FIX/minified.js")")"
expect "ag-deny-wire-value"          deny  "$(raw_decision check-file-size "$(ag_read "$FIX/large.txt")")"
expect "ag-allow-wire-value"         allow "$(raw_decision check-file-size "$(ag_read "$FIX/small.txt")")"
expect "ag-cd-and-cat"               block "$(run_hook check-bash-read "$(ag_cmd "cd $FIX && cat large.txt")")"
expect "ag-sed-wide-slice"           block "$(run_hook check-bash-read "$(ag_cmd "sed -n '1,900p' $FIX/large.txt")")"
expect "ag-sed-narrow-slice"         allow "$(run_hook check-bash-read "$(ag_cmd "sed -n '1,120p' $FIX/large.txt")")"
expect "ag-bulk-read-not-blocked"    allow "$(run_hook check-bash-read "$(ag_cmd "$ROOT/scripts/bulk-read --question q --paths $FIX/large.txt")")"
expect "ag-worker-bypass"            allow "$(run_hook check-file-size "$(ag_read "$FIX/large.txt")" SHUNT_BYPASS=1)"

echo ""; echo "Codex-specific"; echo "────────────────────────────────────────────────────────────"
expect "cx-allow-is-empty-object"    ""    "$(raw_decision check-bash-read "$(cx_cmd '"git status"')")"
expect "cx-block-wire-value"         block "$(raw_decision check-bash-read "$(cx_cmd "\"cat $FIX/large.txt\"")")"
expect "cx-argv-bash-lc-cat"         block "$(run_hook check-bash-read "$(cx_cmd "[\"bash\",\"-lc\",\"cat $FIX/large.txt\"]")")"
expect "cx-argv-sed-wide"            block "$(run_hook check-bash-read "$(cx_cmd "[\"bash\",\"-lc\",\"sed -n '1,400p' $FIX/large.txt\"]")")"
expect "cx-nl-pipe-sed-wide"         block "$(run_hook check-bash-read "$(cx_cmd "\"nl -ba $FIX/large.txt | sed -n '1,600p'\"")")"
expect "cx-nl-pipe-sed-narrow"       allow "$(run_hook check-bash-read "$(cx_cmd "\"nl -ba $FIX/large.txt | sed -n '1,200p'\"")")"
expect "cx-rg-allowed"               allow "$(run_hook check-bash-read "$(cx_cmd "\"rg -n foo $FIX/large.txt\"")")"
expect "cx-relative-cat"             block "$(run_hook check-bash-read "$(cx_cmd '"cat large.txt"')")"

rm -rf "$FIX"

echo ""; echo "Transport (portal backend, stubbed CLI)"; echo "────────────────────────────────────────────────────────────"
out=$(bash "$SCRIPT_DIR/transport-evals.sh" 2>&1) || true
printf '%s\n' "$out" | grep -v '^## '
counts=$(printf '%s\n' "$out" | grep '^## ' | tail -1)
PASSED=$((PASSED + $(echo "$counts" | awk '{print $2+0}')))
FAILED=$((FAILED + $(echo "$counts" | awk '{print $3+0}')))
[ -z "$counts" ] && fail "transport-evals" "suite did not report"

echo ""; echo "Backend resolution"; echo "────────────────────────────────────────────────────────────"
res() { env -i HOME="$HOME" PATH="$PATH" "$@" bash -c ". '$ROOT/scripts/lib/shunt.sh'; shunt_resolve_backend"; }
expect "explicit-backend"        ollama "$(res SHUNT_BACKEND=ollama)"
expect "inside-codex-session"    codex  "$(res CODEX_THREAD_ID=x)"
expect "inside-antigravity"      agy    "$(res ANTIGRAVITY_AGENT=1)"

if [ "$LIVE" = true ]; then
  echo ""; echo "Live round trip (backend=${SHUNT_BACKEND:-auto})"; echo "────────────────────────────────────────────────────────────"
  ans=$("$ROOT/scripts/bulk-read" --question "What is the name of the exported class? Answer with the name only." \
        --paths "$SCRIPT_DIR/fixtures/user-service.ts" 2>"$SCRIPT_DIR/.live-err") && rc=0 || rc=$?
  cat "$SCRIPT_DIR/.live-err"; rm -f "$SCRIPT_DIR/.live-err"
  if [ "$rc" -eq 0 ] && [ -n "$ans" ]; then pass "live-bulk-read" "$(echo "$ans" | head -c 60 | tr '\n' ' ')"; else fail "live-bulk-read" "rc=$rc"; fi
fi

echo ""; echo "════════════════════════════════════════════════════════════"
printf "Total: \033[32m%d passed\033[0m, \033[31m%d failed\033[0m\n" "$PASSED" "$FAILED"
[ "$FAILED" -gt 0 ] && exit 1; exit 0
