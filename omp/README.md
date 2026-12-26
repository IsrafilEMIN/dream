Sessions read by the dream are sent to the model chosen in the dream config (`model_cmd`); do not point it at a model you cannot share those sessions with.

# dream omp adapter

This folder is optional. The dream core works without omp. Everything here uses only the public `dream` blocks (`sessions`, `status`, `facts`, `facts done`, `proposals`, `decide`, `apply`) and real omp interfaces: session JSONL files, extension events/commands/tools, the extension memory runtime (`ctx.memory` status/search/save), and the built-in `memory_edit` tool.

## Files

| File | Job |
|---|---|
| `sessions` | Session reader executable: `sessions DIR --from ISO --to ISO` |
| `ask` | Model command wrapper for `model_cmd`: saves the review chat and resumes it |
| `index.ts` | omp extension: chat-start warning, memory bridge command, `dream_memory` tool |
| `memory` | Memory helper executable: `review`, `save`, `undo`, `undo-finish` |
| `skills/dream-review/SKILL.md` | Public program skill (found by omp through the package manifest, never copied into a home folder) |
| `package.json` | Package manifest (`omp.extensions`) so omp loads `index.ts` as an extension package |

## Session reader

`sessions DIR --from ISO --to ISO` reads omp session files directly under `DIR` and in its project folders (`DIR/*.jsonl`, `DIR/*/*.jsonl`), skips symlinks and the adapter's own `.dream-review` chat sessions, keeps rows in `[from, to)`, and prints neutral JSONL objects `{id,time,role,text}` sorted by time. It keeps owner user messages, final assistant answers (stop reason `stop`), assistant errors (`assistant-error`) and failed tool results (`tool-error`). Tool calls, thinking blocks, injected developer/follow-up messages and malformed lines are skipped.

Example dream config:

```yaml
sessions_dir: ~/.omp/agent/sessions
sessions_cmd: [ruby, /path/to/dream/omp/sessions]
```

## Model wrapper and saved review chat

Use `omp/ask` as the first words of `model_cmd`. It reads the prompt from stdin (inherited, never put in argv), runs omp with tools off, and keeps the review chat in omp's saved session store:

```yaml
model_cmd: [ruby, /path/to/dream/omp/ask, --review-dir, ~/.local/share/dream/reviews, --model, <provider/model:effort>, --max-time, 30m]
```

- `--review-dir DIR` is required. The dream core sets `DREAM_MODEL_STEP=review` on the first review call. For that call the wrapper records `<DIR>/<YYYY-MM-DD>.session` with the new review session id. If that file already exists (a repeat dream run on the same UTC day), it records a distinct timestamped file `<DIR>/<YYYY-MM-DD>-HHMMSSffffff.session` instead.
- Calls without `DREAM_MODEL_STEP=review` (the `# Lost instruction check` and `# Rule check` follow-ups and any other model call) get a fresh independent session id and never replace or reuse the saved review chat.
- Resume the saved review chat from any directory with `omp -r <session id>`; the id is in the newest `<DIR>/<date>*.session` file.
- The wrapper always sets `-p --no-tools --no-title --agent-name dream --session-dir ~/.omp/agent/sessions/- --session-id <id> --cwd <DIR>/.dream-review` and passes only safe model flags (`--model`, `--max-time`, `--config`, `--thinking`, `--system-prompt`, `--append-system-prompt`, `--hide-thinking`).
- `OMP_BIN` overrides the omp executable (default `omp`). Missing omp exits `78`; bad arguments exit `64`.

## Status extension

`index.ts` exports an omp extension. On main-session `session_start` it runs `dream status --json --config <OMP_DREAM_SETTINGS>` with a 2-second timeout via omp's extension `pi.exec`:

- exit `0` with format 1 JSON: show nothing;
- exit `1` with format 1 JSON: show each `messages[].text` in omp's warning style;
- crash, timeout, missing config or bad JSON: show one line `dream status did not answer`.

Environment used by the extension:

| Variable | Meaning |
|---|---|
| `OMP_DREAM_SETTINGS` | explicit path to the dream YAML config passed as `--config` |
| `OMP_DREAM_BIN` | dream executable (default `dream`) |
| `OMP_BIN` | omp executable for memory helper subprocesses (default `omp`) |
| `OMP_DREAM_ADAPTER_DIR` | adapter-owned directory for pending undo plans (`--adapter-dir`) |
| `OMP_DREAM_RUBY` | Ruby executable for the `dream_memory` tool (default `ruby`) |

Installation is one package entry in omp's extension folder pointing at this folder (for example through the owner's config `places` entry `from: tool:dream/omp`). Do not copy the skill or extension into another home folder.

## Memory review, save and undo

`memory` talks to omp only through the bundled extension command `/dream-memory` over omp's newline JSON RPC mode (`--mode rpc --no-ui --no-extensions --extension index.ts`). Before prompting, it checks `get_available_commands` contains `dream-memory` and refuses if the command is missing; it also refuses any prompt result with `agentInvoked: true`. It never reads a memory database and never changes omp settings.

The extension command runs `ctx.memory.status()`, `ctx.memory.search(query, {limit})` and `ctx.memory.save({content, context, source, importance})`. Request and response files live in a private `0700` temporary directory; the extension checks ownership/mode, uses the exact `dream-memory-request.json`/`dream-memory-response.json` names, and creates the response exclusively (no overwrite). The RPC subprocess loads only the explicit extension (`--no-skills --no-rules --no-context-files --no-title --no-session`).

Commands:

```sh
ruby omp/memory review --query TOPIC [--query TOPIC...] [--limit 10] [--stale-days 180] --omp omp --config CONFIG
ruby omp/memory save DATE --omp omp --config CONFIG --dream dream
ruby omp/memory undo DATE [--fact ID...] --adapter-dir ADAPTER_DIR --omp omp --config CONFIG --dream dream
ruby omp/memory undo-finish DATE [--fact ID...] --adapter-dir ADAPTER_DIR --omp omp --config CONFIG --dream dream
```

- `review` searches the given topics, removes duplicate rows by id, marks exact and near duplicates (token overlap at least 0.8) and rows older than `stale_days`, and prints JSON with `rows[].id`, `content`, `timestamp`, `reasons`, `duplicates`, `age_days` and the memory `status`.
- `save DATE` reads `dream facts DATE --json`, saves each `open`/`failed` fact as `exact_text` plus a blank line and the mark `[dream <date>#<id>]` with context `<date>#<id>`, then reports `saved` rows with the returned `memory_ref` or `failed` rows to `dream facts done DATE --json` on stdin. Exit `1` if any fact failed.
- `undo DATE --fact ID...` (default all saved facts) prints a safe plan and stores it in `<ADAPTER_DIR>/undo-<date>-<hash>.json` (adapter-owned; no dream config or state files are read), or refuses with exit `2` and `status: "refused"`:
  - `not_found`, `ambiguous`, `truncated`: the saved entry cannot be matched or read safely;
  - `unmarked` / `unknown_fact`: a mark does not point to a readable report fact;
  - `mixed`: the entry holds text that did not come from dream facts (for example chat-originated text). Nothing is changed.
- For a safe plan, `invalidate` lists the exact memory ids and `resave` lists the other dream facts in a merged entry with their exact report text and marks. Invalidate those ids with omp's built-in `memory_edit` tool (`op: "invalidate"`), then run `undo-finish` with the same `--adapter-dir`: it reads the stored plan, re-saves the other facts, marks the chosen facts `undone`, and records the new `memory_ref` for re-saved facts. Exit `1` if a re-save fails.
- `undo` never invalidates memory itself because omp's public extension memory API has no invalidate call; removal goes through the built-in `memory_edit` tool, as the skill describes. Fact-table rows are read-only and cannot be edited.
- The `dream_memory` tool in `index.ts` exposes the same commands to the review chat (`op: "review"`, `"save"`, `"undo"`, `"undo_finish"`).

Date values can be `YYYY-MM-DD` or a repeat-run date `YYYY-MM-DD-HHMMSSffffff`. Merged-entry undo was not proven live with a real omp auto-merge; it checks exact stored text and refuses when the merged entry no longer matches (`mixed`). If omp's memory backend is not `mnemopi`, the bridge reports that the memory runtime is unavailable.
