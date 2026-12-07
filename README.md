# shunt — for Antigravity and OpenAI Codex

A port of [Spotify's shunt plugin](https://github.com/spotify/portal-ai-plugins/tree/main/plugins/shunt) that runs in **Antigravity** and **OpenAI Codex** (the upstream Claude Code hook format still works too). The upstream version relies on Spotify's internal Portal/AiKA. This one hands work to whatever cheap worker model you already have.

When the agent tries to read a large file in full, a hook blocks the read and points it at `bulk-read`. A cheap worker model reads the files and returns a short answer, so the file contents never enter the expensive model's context. `code-write` does the same for boilerplate: the worker writes the file straight to disk.

## Install

```bash
./install.sh                 # both hosts
./install.sh --antigravity   # -> ~/.gemini/config/plugins/shunt (native plugin: skills + hooks + rule)
./install.sh --codex         # -> ~/.codex/shunt, ~/.codex/skills/{bulk-reader,code-writer},
                             #    PreToolUse hooks merged into ~/.codex/hooks.json, rule in ~/.codex/AGENTS.md
./install.sh --uninstall     # remove (can be combined with --antigravity / --codex)
```

Codex asks you to trust new hooks once. Approve them the first time you run `codex` (you can check with `/hooks`). Requires `jq`.

## How each host is wired

| | Antigravity | Codex |
|---|---|---|
| Read-tool hook | `read_file` (`Path`, `StartLine/EndLine`, `ByteOffset`) | `Read` |
| Shell hook | `run_command` (`CommandLine`) | `Bash` / `shell` / `exec_command` (string or `["bash","-lc",…]`) |
| Block output | `{"decision":"deny","reason":…}` | `{"decision":"block","reason":…}` |
| Allow output | `{"decision":"allow"}` (falls through to normal permissions) | `{}` (doesn't override your approval policy) |

The hooks detect the host from the stdin payload, so the same scripts serve all three formats.

What they block (default threshold 350 lines, `SHUNT_MIN_LINES`):
- Full reads of files over the threshold, plus line ranges wider than the threshold on such files.
- Dense or minified files over 50 KB (`SHUNT_MAX_DIRECT_BYTES`), even when they have few lines.
- `cat/head/tail/less/more/bat/nl` on large files, and wide `sed -n 'A,Bp'` slices. That includes Codex's habit of `nl -ba f | sed -n '1,600p'`, and works after `cd dir &&`.

What they let through: targeted ranges of 350 lines or fewer, `head -n ≤50` peeks (`SHUNT_PEEK_LINES`), `grep`/`rg`, filtering pipes, redirects, and shunt's own scripts. Worker processes run with `SHUNT_BYPASS=1`, so they never block themselves.

## Worker backends (`SHUNT_BACKEND`)

| Value | What runs | Default model |
|---|---|---|
| `auto` (default) | `codex` inside a Codex session, `agy` inside Antigravity, otherwise the first one available below | — |
| `agy` | `agy` headless stream-json, `--mode plan`, in an empty temp dir | `SHUNT_AGY_MODEL=gemini-4-hydrogen-low` |
| `codex` | `codex exec --ephemeral -s read-only` in an empty temp dir | `SHUNT_CODEX_MODEL=gpt-6-luna` |
| `openai-api` | Chat Completions (`OPENAI_API_KEY`, `SHUNT_OPENAI_BASE_URL`) | `SHUNT_OPENAI_MODEL=gpt-4o-mini` |
| `gemini-api` | Gemini `generateContent` (`GEMINI_API_KEY`) | `SHUNT_GEMINI_MODEL=gemini-2.5-flash-lite` |
| `ollama` | local `/api/chat`, no cloud cost (`SHUNT_OLLAMA_HOST`) | `SHUNT_OLLAMA_MODEL=qwen2.5-coder:7b` |
| `portal` | upstream Spotify `portal-cli aika:invoke-chat` | your AiKA modes |

Other settings: `SHUNT_TIMEOUT_SECONDS` (180), `SHUNT_MAX_PAYLOAD_BYTES` (2 MB; the Portal backend keeps the upstream ARG_MAX limits).

Choosing a worker: the `codex` and `agy` backends still carry each CLI's own agent system prompt (about 10–15K tokens for `agy`). That overhead is billed to the cheap worker model, not to your main context, but for the lowest cost overall, use `openai-api`, `gemini-api`, or `ollama`.

## Usage

```bash
scripts/bulk-read  --question "Which methods hit the DB?" --paths src/a.ts src/b.ts
scripts/code-write --spec "Tests for UserService" --reference tests/order.test.ts --target tests/user.test.ts
```

stderr reports the backend used and the estimated tokens saved.

## Evals

```bash
bash evals/run.sh          # offline: upstream cases run in Claude, Codex and Antigravity formats,
                           # host-specific cases, transport and backend resolution
bash evals/run.sh --live   # plus one real bulk-read round trip
```

## Layout

```
plugin.json  hooks.json  rules/AGENTS.md     # Antigravity plugin
codex/hooks.template.json                    # Codex hook entries (path filled in by install.sh)
hooks/check-file-size  hooks/check-bash-read  hooks/lib/hook-io.sh
scripts/bulk-read  scripts/code-write  scripts/lib/shunt.sh  scripts/lib/aika.sh (compatibility shim)
skills/bulk-reader  skills/code-writer
evals/
```
