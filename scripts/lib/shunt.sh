#!/bin/bash
# Pluggable worker transport for Shunt (Antigravity, OpenAI Codex, APIs, Ollama, and Portal).
#
# Supported SHUNT_BACKEND values:
#   - auto       (default) Picks codex inside Codex sessions, agy inside Antigravity sessions,
#                else first available: agy -> codex -> openai-api -> gemini-api -> ollama -> portal
#   - agy        Antigravity CLI headless streaming mode (--model gemini-4-hydrogen-low)
#   - codex      OpenAI Codex CLI ephemeral read-only mode (-m gpt-6-luna)
#   - openai-api OpenAI-compatible Chat Completions HTTP API (OPENAI_API_KEY)
#   - gemini-api Google Gemini generateContent HTTP API (GEMINI_API_KEY)
#   - ollama     Local Ollama HTTP API (zero cloud token cost)
#   - portal     Upstream Spotify Portal CLI (aika:invoke-chat)

SHUNT_TIMEOUT_SECONDS="${SHUNT_TIMEOUT_SECONDS:-180}"

if [ -z "${SHUNT_MAX_PAYLOAD_BYTES:-}" ]; then
  case "$(uname -s)" in
    Linux) SHUNT_MAX_PAYLOAD_BYTES=2000000 ;;
    *)     SHUNT_MAX_PAYLOAD_BYTES=2000000 ;;
  esac
fi

SHUNT_PORTAL_MAX_PAYLOAD_BYTES="${SHUNT_PORTAL_MAX_PAYLOAD_BYTES:-}"
if [ -z "$SHUNT_PORTAL_MAX_PAYLOAD_BYTES" ]; then
  case "$(uname -s)" in
    Linux) SHUNT_PORTAL_MAX_PAYLOAD_BYTES=120000 ;;
    *)     SHUNT_PORTAL_MAX_PAYLOAD_BYTES=400000 ;;
  esac
fi

SHUNT_AGY_BIN="${SHUNT_AGY_BIN:-agy}"
SHUNT_AGY_MODEL="${SHUNT_AGY_MODEL:-gemini-4-hydrogen-low}"

SHUNT_CODEX_BIN="${SHUNT_CODEX_BIN:-codex}"
SHUNT_CODEX_MODEL="${SHUNT_CODEX_MODEL:-gpt-6-luna}"

SHUNT_OPENAI_BASE_URL="${SHUNT_OPENAI_BASE_URL:-https://api.openai.com/v1}"
SHUNT_OPENAI_MODEL="${SHUNT_OPENAI_MODEL:-gpt-4o-mini}"

SHUNT_GEMINI_MODEL="${SHUNT_GEMINI_MODEL:-gemini-2.5-flash-lite}"

SHUNT_OLLAMA_HOST="${SHUNT_OLLAMA_HOST:-http://127.0.0.1:11434}"
SHUNT_OLLAMA_MODEL="${SHUNT_OLLAMA_MODEL:-qwen2.5-coder:7b}"

if [ -n "${PORTAL_CLI_BIN:-}" ]; then
  read -ra SHUNT_PORTAL_CMD <<< "$PORTAL_CLI_BIN"
elif command -v portal-cli >/dev/null 2>&1; then
  SHUNT_PORTAL_CMD=(portal-cli)
else
  SHUNT_PORTAL_CMD=(npx --yes @spotify/portal-cli)
fi

shunt_portal() {
  "${SHUNT_PORTAL_CMD[@]}" "$@" ${SHUNT_PORTAL_INSTANCE:+--instance "$SHUNT_PORTAL_INSTANCE"}
}

# Cleanup tracking for temp files and temp directories
SHUNT_TMPPATHS=()
shunt_cleanup() {
  local p
  for p in "${SHUNT_TMPPATHS[@]}"; do
    [ -n "$p" ] && rm -rf "$p"
  done
}

shunt_tmpfile() {
  local f
  f=$(mktemp) || return 1
  SHUNT_TMPPATHS+=("$f")
  trap shunt_cleanup EXIT
  printf -v "$1" '%s' "$f"
}

shunt_tmpdir() {
  local d
  d=$(mktemp -d) || return 1
  SHUNT_TMPPATHS+=("$d")
  trap shunt_cleanup EXIT
  printf -v "$1" '%s' "$d"
}

shunt_mode_instructions() {
  local mode_name="$1"
  case "$mode_name" in
    bulk-reader)
      cat <<'EOF'
You are a precise code analyst. Read the provided files and answer the question concisely.
Output structured bullets only. No greetings, no prose, no preambles, no summaries.
Lead every bullet with the exact name, type, or line number. Use nested bullets for details.
Skip anything the caller did not ask for.
Do NOT execute shell commands, read external files, or call tools — every file is already provided inline in <file> blocks below.
EOF
      ;;
    code-writer)
      cat <<'EOF'
You generate code files based on a spec and reference files.
Match the existing patterns, conventions, naming, and style exactly.
Output ONLY the raw code — no explanations, no commentary, and no markdown code fences unless explicitly asked.
If the spec is ambiguous, make reasonable choices that match the patterns in the reference code.
Do NOT execute shell commands, write files yourself, or call tools — output the generated code directly in your response.
EOF
      ;;
    *)
      printf 'Follow the instructions precisely and concisely. Do not invoke tools.\n'
      ;;
  esac
}

shunt_resolve_backend() {
  local requested="${SHUNT_BACKEND:-auto}"
  if [ "$requested" != "auto" ]; then
    printf '%s' "$requested"
    return 0
  fi

  # Prefer matching the active host session first
  if [ -n "${CODEX_THREAD_ID:-}${CODEX_SANDBOX:-}${CODEX_CI:-}" ] && command -v "$SHUNT_CODEX_BIN" >/dev/null 2>&1; then
    printf 'codex'
    return 0
  fi
  if [ -n "${ANTIGRAVITY_LS_ADDRESS:-}${ANTIGRAVITY_AGENT:-}${ANTIGRAVITY_CONVERSATION_ID:-}" ] && command -v "$SHUNT_AGY_BIN" >/dev/null 2>&1; then
    printf 'agy'
    return 0
  fi

  # General availability fallback
  if command -v "$SHUNT_AGY_BIN" >/dev/null 2>&1; then
    printf 'agy'
  elif command -v "$SHUNT_CODEX_BIN" >/dev/null 2>&1; then
    printf 'codex'
  elif [ -n "${OPENAI_API_KEY:-}" ]; then
    printf 'openai-api'
  elif [ -n "${GEMINI_API_KEY:-}" ]; then
    printf 'gemini-api'
  elif command -v ollama >/dev/null 2>&1; then
    printf 'ollama'
  else
    printf 'portal'
  fi
}

shunt_preflight() {
  if ! command -v jq >/dev/null 2>&1; then
    echo "Error: missing required command: jq (install via: brew install jq)" >&2
    return 1
  fi

  local backend
  backend="$(shunt_resolve_backend)"
  case "$backend" in
    agy)
      if ! command -v "$SHUNT_AGY_BIN" >/dev/null 2>&1; then
        echo "Error: SHUNT_BACKEND=agy but '$SHUNT_AGY_BIN' was not found on PATH." >&2
        return 1
      fi
      ;;
    codex)
      if ! command -v "$SHUNT_CODEX_BIN" >/dev/null 2>&1; then
        echo "Error: SHUNT_BACKEND=codex but '$SHUNT_CODEX_BIN' was not found on PATH." >&2
        return 1
      fi
      ;;
    openai-api)
      if [ -z "${OPENAI_API_KEY:-}" ]; then
        echo "Error: SHUNT_BACKEND=openai-api requires OPENAI_API_KEY." >&2
        return 1
      fi
      command -v curl >/dev/null 2>&1 || { echo "Error: curl is required for openai-api." >&2; return 1; }
      ;;
    gemini-api)
      if [ -z "${GEMINI_API_KEY:-}" ]; then
        echo "Error: SHUNT_BACKEND=gemini-api requires GEMINI_API_KEY." >&2
        return 1
      fi
      command -v curl >/dev/null 2>&1 || { echo "Error: curl is required for gemini-api." >&2; return 1; }
      ;;
    ollama)
      command -v curl >/dev/null 2>&1 || { echo "Error: curl is required for ollama." >&2; return 1; }
      ;;
    portal)
      if ! command -v "${SHUNT_PORTAL_CMD[0]}" >/dev/null 2>&1; then
        echo "Error: no active worker backend found (tried agy, codex, API keys, ollama, ${SHUNT_PORTAL_CMD[0]})." >&2
        echo "  Install/configure Antigravity CLI (agy), Codex CLI (codex), or set SHUNT_BACKEND." >&2
        return 1
      fi
      ;;
    *)
      echo "Error: unknown SHUNT_BACKEND '$backend' (expected: auto, agy, codex, openai-api, gemini-api, ollama, portal)." >&2
      return 1
      ;;
  esac
  return 0
}

shunt_report_error() {
  local label="$1" response="$2"
  local message remediation

  message=$(printf '%s' "$response" | jq -r '(.error | if type == "object" then .message else . end) // empty' 2>/dev/null)
  remediation=$(printf '%s' "$response" | jq -r '.remediation // empty' 2>/dev/null)

  if [ -n "$message" ] && [ "$message" != "null" ]; then
    echo "Error: $label: $message" >&2
    [ -n "$remediation" ] && echo "  $remediation" >&2
  else
    echo "Error: $label" >&2
    [ -n "$response" ] && printf '%s\n' "$response" >&2
  fi
}

shunt_build_combined_prompt() {
  local mode_name="$1" message_file="$2" out_file="$3"
  {
    printf '<system_instructions>\n'
    shunt_mode_instructions "$mode_name"
    printf '</system_instructions>\n\n'
    cat "$message_file"
  } > "$out_file"
}

shunt_invoke_agy() {
  local mode_name="$1" message_file="$2"
  local prompt_file req_file stream_file err_file iso_dir rc status text err_msg

  shunt_tmpfile prompt_file || return 1
  shunt_tmpfile req_file || return 1
  shunt_tmpfile stream_file || return 1
  shunt_tmpfile err_file || return 1
  shunt_tmpdir iso_dir || return 1

  shunt_build_combined_prompt "$mode_name" "$message_file" "$prompt_file"
  jq -cn --rawfile content "$prompt_file" '{event: "user", message: {content: $content}}' > "$req_file" || return 1

  (
    cd "$iso_dir" && \
    SHUNT_BYPASS=1 "$SHUNT_AGY_BIN" \
      --input-format stream-json \
      --output-format stream-json \
      --mode plan \
      --model "$SHUNT_AGY_MODEL" \
      < "$req_file" > "$stream_file" 2> "$err_file"
  )
  rc=$?

  if [ "$rc" -ne 0 ] && [ ! -s "$stream_file" ]; then
    shunt_report_error "agy worker failed (exit $rc)" "$(cat "$err_file")"
    return 1
  fi

  local result_line
  result_line=$(jq -c 'select(.event == "result") | .result' "$stream_file" 2>/dev/null | tail -n 1)
  if [ -z "$result_line" ]; then
    shunt_report_error "agy worker returned no terminal result event" "$(cat "$err_file" "$stream_file")"
    return 1
  fi

  status=$(printf '%s' "$result_line" | jq -r '.status // empty' 2>/dev/null)
  if [ "$status" != "SUCCESS" ]; then
    err_msg=$(printf '%s' "$result_line" | jq -r '.error // empty' 2>/dev/null)
    shunt_report_error "agy worker status=$status" "${err_msg:-$(cat "$err_file")}"
    return 1
  fi

  text=$(printf '%s' "$result_line" | jq -r '.response // empty' 2>/dev/null)
  if [ -z "$text" ]; then
    shunt_report_error "agy worker returned empty response" "$result_line"
    return 1
  fi

  printf '%s\n' "$text"
}

shunt_invoke_codex() {
  local mode_name="$1" message_file="$2"
  local prompt_file out_file err_file iso_dir rc text

  shunt_tmpfile prompt_file || return 1
  shunt_tmpfile out_file || return 1
  shunt_tmpfile err_file || return 1
  shunt_tmpdir iso_dir || return 1

  shunt_build_combined_prompt "$mode_name" "$message_file" "$prompt_file"

  local model_args=()
  if [ -n "${SHUNT_CODEX_MODEL:-}" ] && [ "${SHUNT_CODEX_MODEL}" != "default" ]; then
    model_args=(-m "$SHUNT_CODEX_MODEL")
  fi

  SHUNT_BYPASS=1 "$SHUNT_CODEX_BIN" exec \
    --ephemeral \
    --skip-git-repo-check \
    --ignore-rules \
    -s read-only \
    -C "$iso_dir" \
    "${model_args[@]}" \
    -o "$out_file" \
    - < "$prompt_file" >/dev/null 2> "$err_file"
  rc=$?

  if [ "$rc" -ne 0 ]; then
    shunt_report_error "codex exec failed (exit $rc)" "$(cat "$err_file")"
    return 1
  fi

  text=$(cat "$out_file" 2>/dev/null)
  if [ -z "$text" ]; then
    shunt_report_error "codex exec returned empty output" "$(cat "$err_file")"
    return 1
  fi

  printf '%s\n' "$text"
}

shunt_invoke_openai_api() {
  local mode_name="$1" message_file="$2"
  local sys_file req_file resp_file err_file rc text

  shunt_tmpfile sys_file || return 1
  shunt_tmpfile req_file || return 1
  shunt_tmpfile resp_file || return 1
  shunt_tmpfile err_file || return 1

  shunt_mode_instructions "$mode_name" > "$sys_file"
  jq -cn \
    --arg model "$SHUNT_OPENAI_MODEL" \
    --rawfile sys "$sys_file" \
    --rawfile usr "$message_file" \
    '{
      model: $model,
      temperature: 0.2,
      messages: [
        {role: "system", content: $sys},
        {role: "user", content: $usr}
      ]
    }' > "$req_file" || return 1

  curl -sS --fail-with-body \
    --max-time "$SHUNT_TIMEOUT_SECONDS" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer ${OPENAI_API_KEY}" \
    --data-binary @"$req_file" \
    "${SHUNT_OPENAI_BASE_URL%/}/chat/completions" > "$resp_file" 2> "$err_file"
  rc=$?

  if [ "$rc" -ne 0 ]; then
    shunt_report_error "openai-api request failed" "$(cat "$resp_file" "$err_file")"
    return 1
  fi

  text=$(jq -r '.choices[0].message.content // empty' "$resp_file" 2>/dev/null)
  if [ -z "$text" ]; then
    shunt_report_error "openai-api returned empty content" "$(cat "$resp_file")"
    return 1
  fi

  printf '%s\n' "$text"
}

shunt_invoke_gemini_api() {
  local mode_name="$1" message_file="$2"
  local sys_file req_file resp_file err_file rc text

  shunt_tmpfile sys_file || return 1
  shunt_tmpfile req_file || return 1
  shunt_tmpfile resp_file || return 1
  shunt_tmpfile err_file || return 1

  shunt_mode_instructions "$mode_name" > "$sys_file"
  jq -cn \
    --rawfile sys "$sys_file" \
    --rawfile usr "$message_file" \
    '{
      systemInstruction: {parts: [{text: $sys}]},
      contents: [{role: "user", parts: [{text: $usr}]}],
      generationConfig: {temperature: 0.2}
    }' > "$req_file" || return 1

  curl -sS --fail-with-body \
    --max-time "$SHUNT_TIMEOUT_SECONDS" \
    -H "Content-Type: application/json" \
    -H "x-goog-api-key: ${GEMINI_API_KEY}" \
    --data-binary @"$req_file" \
    "https://generativelanguage.googleapis.com/v1beta/models/${SHUNT_GEMINI_MODEL}:generateContent" \
    > "$resp_file" 2> "$err_file"
  rc=$?

  if [ "$rc" -ne 0 ]; then
    shunt_report_error "gemini-api request failed" "$(cat "$resp_file" "$err_file")"
    return 1
  fi

  text=$(jq -r '[.candidates[0].content.parts[]?.text // empty] | join("")' "$resp_file" 2>/dev/null)
  if [ -z "$text" ]; then
    shunt_report_error "gemini-api returned empty content" "$(cat "$resp_file")"
    return 1
  fi

  printf '%s\n' "$text"
}

shunt_invoke_ollama() {
  local mode_name="$1" message_file="$2"
  local sys_file req_file resp_file err_file rc text

  shunt_tmpfile sys_file || return 1
  shunt_tmpfile req_file || return 1
  shunt_tmpfile resp_file || return 1
  shunt_tmpfile err_file || return 1

  shunt_mode_instructions "$mode_name" > "$sys_file"
  jq -cn \
    --arg model "$SHUNT_OLLAMA_MODEL" \
    --rawfile sys "$sys_file" \
    --rawfile usr "$message_file" \
    '{
      model: $model,
      stream: false,
      options: {temperature: 0.2},
      messages: [
        {role: "system", content: $sys},
        {role: "user", content: $usr}
      ]
    }' > "$req_file" || return 1

  curl -sS --fail-with-body \
    --max-time "$SHUNT_TIMEOUT_SECONDS" \
    -H "Content-Type: application/json" \
    --data-binary @"$req_file" \
    "${SHUNT_OLLAMA_HOST%/}/api/chat" > "$resp_file" 2> "$err_file"
  rc=$?

  if [ "$rc" -ne 0 ]; then
    shunt_report_error "ollama request failed" "$(cat "$resp_file" "$err_file")"
    return 1
  fi

  text=$(jq -r '.message.content // empty' "$resp_file" 2>/dev/null)
  if [ -z "$text" ]; then
    shunt_report_error "ollama returned empty content" "$(cat "$resp_file")"
    return 1
  fi

  printf '%s\n' "$text"
}

shunt_invoke_portal() {
  local mode_name="$1" message_file="$2"
  local override_var mode_id mode_key payload bytes stderr_file response rc err text mode limit

  limit="${SHUNT_PORTAL_MAX_PAYLOAD_BYTES:-400000}"
  # Respect explicit SHUNT_MAX_PAYLOAD_BYTES override when running portal mode/tests
  if [ "${SHUNT_MAX_PAYLOAD_BYTES:-2000000}" != "2000000" ]; then
    limit="$SHUNT_MAX_PAYLOAD_BYTES"
  fi

  override_var="SHUNT_$(printf '%s' "$mode_name" | tr '[:lower:]-' '[:upper:]_')_MODE_ID"
  mode_id="${!override_var:-}"

  if [ -n "$mode_id" ]; then mode_key="mode_id"; else mode_key="mode_name"; fi
  payload=$(jq -n \
    --arg key "$mode_key" \
    --arg ref "${mode_id:-$mode_name}" \
    --rawfile message "$message_file" \
    '{($key): $ref, message: $message}')

  bytes=$(printf '%s' "$payload" | wc -c | tr -d ' ')
  if [ "$bytes" -gt "$limit" ]; then
    echo "Error: request is $bytes bytes, over the $limit byte limit." >&2
    echo "invoke-chat input is passed on the command line, so it must fit in ARG_MAX." >&2
    echo "Send fewer or smaller files, or raise SHUNT_MAX_PAYLOAD_BYTES if there is headroom." >&2
    return 1
  fi

  stderr_file=$(mktemp)
  response=$(shunt_portal actions aika:invoke-chat --json \
    --timeout-seconds "$SHUNT_TIMEOUT_SECONDS" \
    --input "$payload" 2>"$stderr_file")
  rc=$?
  err=$(cat "$stderr_file"; rm -f "$stderr_file")

  if [ "$rc" -ne 0 ]; then
    shunt_report_error "aika:invoke-chat failed" "${response:-$err}"
    case "$response $err" in
      *"timed out"*)
        echo "The invocation exceeded ${SHUNT_TIMEOUT_SECONDS}s. Raise SHUNT_TIMEOUT_SECONDS or split the work into smaller calls." >&2
        ;;
    esac
    return 1
  fi

  if ! printf '%s' "$response" | jq -e . >/dev/null 2>&1; then
    shunt_report_error "aika:invoke-chat returned unparseable output" "$response"
    return 1
  fi

  mode=$(printf '%s' "$response" | jq -r '.mode.name // empty' 2>/dev/null)
  if [ -z "$mode" ]; then
    echo "Error: the \"$mode_name\" mode was not applied; the answer was discarded." >&2
    if [ -n "$mode_id" ]; then
      echo "$override_var=$mode_id may be stale — unset it to resolve by name instead." >&2
    fi
    return 1
  fi

  text=$(printf '%s' "$response" | jq -r '.text // empty' 2>/dev/null)
  if [ -z "$text" ]; then
    shunt_report_error "aika:invoke-chat returned no text" "$response"
    return 1
  fi

  printf '%s\n' "$text"
}

shunt_invoke() {
  local mode_name="$1" message_file="$2"
  local bytes backend

  bytes=$(wc -c < "$message_file" | tr -d ' ')
  backend="$(shunt_resolve_backend)"

  if [ "$backend" != "portal" ] && [ "$bytes" -gt "$SHUNT_MAX_PAYLOAD_BYTES" ]; then
    echo "Error: request is $bytes bytes, over the $SHUNT_MAX_PAYLOAD_BYTES byte limit." >&2
    echo "Send fewer or smaller files, or raise SHUNT_MAX_PAYLOAD_BYTES." >&2
    return 1
  fi

  SHUNT_LAST_BACKEND="$backend"
  case "$backend" in
    agy)        shunt_invoke_agy "$mode_name" "$message_file" ;;
    codex)      shunt_invoke_codex "$mode_name" "$message_file" ;;
    openai-api) shunt_invoke_openai_api "$mode_name" "$message_file" ;;
    gemini-api) shunt_invoke_gemini_api "$mode_name" "$message_file" ;;
    ollama)     shunt_invoke_ollama "$mode_name" "$message_file" ;;
    portal)     shunt_invoke_portal "$mode_name" "$message_file" ;;
    *)
      echo "Error: unsupported backend '$backend'" >&2
      return 1
      ;;
  esac
}
