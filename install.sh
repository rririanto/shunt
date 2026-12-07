#!/bin/bash
# Install Shunt for Antigravity and/or OpenAI Codex.
#
#   ./install.sh                 # both hosts
#   ./install.sh --antigravity   # Antigravity only  (~/.gemini/config/plugins/shunt)
#   ./install.sh --codex         # Codex only        (~/.codex/shunt, ~/.codex/skills, ~/.codex/hooks.json)
#   ./install.sh --uninstall     # remove from both (add --antigravity / --codex to limit)

set -euo pipefail

SRC="$(cd "$(dirname "$0")" && pwd)"
AGY_DEST="${SHUNT_AGY_PLUGIN_DIR:-$HOME/.gemini/config/plugins/shunt}"
CODEX_HOME="${CODEX_HOME:-$HOME/.codex}"
CODEX_DEST="$CODEX_HOME/shunt"
MARK_BEGIN="<!-- shunt:begin -->"
MARK_END="<!-- shunt:end -->"

do_agy=false; do_codex=false; uninstall=false
for a in "$@"; do
  case "$a" in
    --antigravity) do_agy=true ;;
    --codex)       do_codex=true ;;
    --uninstall)   uninstall=true ;;
    -h|--help)     sed -n '2,8p' "$0"; exit 0 ;;
    *) echo "Unknown option: $a" >&2; exit 1 ;;
  esac
done
if [ "$do_agy" = false ] && [ "$do_codex" = false ]; then do_agy=true; do_codex=true; fi

command -v jq >/dev/null || { echo "jq is required (brew install jq)" >&2; exit 1; }

copy_runtime() {   # $1 = destination root
  local dest="$1"
  mkdir -p "$dest"
  for item in hooks scripts skills rules plugin.json hooks.json README.md; do
    [ -e "$SRC/$item" ] || continue
    rm -rf "${dest:?}/$item"
    cp -R "$SRC/$item" "$dest/$item"
  done
  chmod +x "$dest"/hooks/check-* "$dest"/scripts/bulk-read "$dest"/scripts/code-write
  # Bake the absolute install path into skills so agents can call the scripts directly
  find "$dest/skills" -name SKILL.md -print0 | while IFS= read -r -d '' f; do
    sed -i '' -e "s|__SHUNT_ROOT__|$dest|g" "$f" 2>/dev/null || sed -i -e "s|__SHUNT_ROOT__|$dest|g" "$f"
  done
}

strip_codex_hooks() {  # removes prior shunt entries from hooks.json (stdin -> stdout)
  jq '
    if (.hooks.PreToolUse | type) == "array" then
      .hooks.PreToolUse |= map(select(([.hooks[]?.command // ""] | map(test("check-(file-size|bash-read)")) | any) | not))
      | if (.hooks.PreToolUse | length) == 0 then del(.hooks.PreToolUse) else . end
    else . end'
}

strip_agents_block() {  # $1 = file
  [ -f "$1" ] || return 0
  awk -v b="$MARK_BEGIN" -v e="$MARK_END" '$0==b{skip=1;next} $0==e{skip=0;next} !skip' "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}

# ── Antigravity ──
if [ "$do_agy" = true ]; then
  if [ "$uninstall" = true ]; then
    rm -rf "$AGY_DEST"; echo "Antigravity: removed $AGY_DEST"
  else
    copy_runtime "$AGY_DEST"
    echo "Antigravity: installed plugin to $AGY_DEST"
  fi
fi

# ── Codex ──
if [ "$do_codex" = true ]; then
  hooks_file="$CODEX_HOME/hooks.json"
  if [ "$uninstall" = true ]; then
    rm -rf "$CODEX_DEST" "$CODEX_HOME/skills/bulk-reader" "$CODEX_HOME/skills/code-writer"
    if [ -f "$hooks_file" ]; then strip_codex_hooks < "$hooks_file" > "$hooks_file.tmp" && mv "$hooks_file.tmp" "$hooks_file"; fi
    strip_agents_block "$CODEX_HOME/AGENTS.md"
    echo "Codex: removed shunt runtime, skills, hooks and AGENTS.md block"
  else
    mkdir -p "$CODEX_HOME/skills"
    copy_runtime "$CODEX_DEST"
    for s in bulk-reader code-writer; do
      rm -rf "$CODEX_HOME/skills/$s"; cp -R "$CODEX_DEST/skills/$s" "$CODEX_HOME/skills/$s"
    done

    [ -f "$hooks_file" ] && cp "$hooks_file" "$hooks_file.shunt.bak" || echo '{}' > "$hooks_file"
    new_hooks=$(sed "s|__SHUNT_ROOT__|$CODEX_DEST|g" "$SRC/codex/hooks.template.json")
    strip_codex_hooks < "$hooks_file" | jq --argjson add "$new_hooks" '
      .hooks = (.hooks // {})
      | .hooks.PreToolUse = ((.hooks.PreToolUse // []) + $add.hooks.PreToolUse)' > "$hooks_file.tmp"
    mv "$hooks_file.tmp" "$hooks_file"

    agents="$CODEX_HOME/AGENTS.md"; touch "$agents"; strip_agents_block "$agents"
    { echo "$MARK_BEGIN"; cat "$SRC/rules/AGENTS.md"; echo "$MARK_END"; } >> "$agents"

    echo "Codex: installed runtime to $CODEX_DEST, skills to $CODEX_HOME/skills, hooks merged into $hooks_file (backup: hooks.json.shunt.bak)"
    echo "Codex: new hooks must be trusted once — run 'codex' and approve them when prompted (or check /hooks)."
  fi
fi
