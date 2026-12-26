Dream sends session excerpts to your chosen model for a plain-text review.

It writes lessons, proposed file changes, supporting quotes and facts. The nightly command never applies a proposal. The model also receives the listed target files. Choose a trusted command with tools disabled; the output filter does not protect input sent to the model.

## Try it offline

Use Ruby 2.6 or newer on macOS or Linux. Unpack a verified release or use this checkout. From its root:

```sh
./dream run --config example-config.yml
./dream facts newest --config example-config.yml --json
./dream status --config example-config.yml
```

Open the printed `.md` file. The example uses a local rule that extracts one quoted lesson from `example/sessions`. It needs no login, network, other repository or omp. Replace `model_cmd` for general reviews. For system-wide use keep the folder intact and put its path on `PATH`.

## Settings

Pass `--config FILE` to every operation. YAML or JSON, no environment lookup. Paths are relative to the settings file; command arguments are literal strings resolved by the process from its working directory. Use absolute paths for scheduled commands. Unknown fields are errors. See [the contract](spec/contract.json) for fields and defaults.

| Setting | Use |
|---|---|
| `sessions_dir` | Folder of `.md`, `.markdown` or neutral `.jsonl` files. Plain notes use file modification time. |
| `sessions_cmd` | Optional argument list instead of the folder reader. Dream appends the session directory if set, then `--from ISO --to ISO`. Print one JSON object per line. |
| `model_cmd` | Argument list. Read a UTF-8 prompt from stdin, print only the answer. `propose` includes a JSON response contract in each prompt. `DREAM_MODEL_STEP=review` marks the initial request. Follow-up checks must run independently. |
| `timeout` | Positive seconds per external command. |
| `instructions` | Additional review instructions as text. |
| `targets` | List of `{name, path, files, apply_cmd?}`. `path` is a Git checkout. `files` lists relative paths or subtrees ending in `/`. Without `apply_cmd` use the built-in Git target. |
| `window_max_days`, `digest_max_bytes` | Positive lookback and UTF-8 budget. The window starts at the later of the last success or the lookback limit. |
| `data_dir`, `report_dir` | Private state and logs; reports default to `reports/` under `data_dir`. Keep output outside the input tree. |
| `summary_file` | Published owner decisions. Use the same path in both accounts. Its protected parent must already exist for decisions. |
| `alert`, `log_days` | Optional event command as an argument list; positive log retention in days. |

## Commands

`dream help exits` prints [the exit table](spec/exit-codes). `0` means success. `status` returns `1` for attention; other operations use `1` for failure, `2` for refusal, `64` for syntax, `69` for unreachable, `70` for internal error, `75` for busy, `77` for unsafe, `78` for settings, `124` for timeout, `130` or `143` for signals. Errors go to stderr. Add `--json` for machine output. Format 1 permits additional fields, not renames or removals.

| Command | Input → output |
|---|---|
| `sessions [--from ISO --to ISO]` | Inclusive start, exclusive end → JSONL `{id,time,role,text}`. Use ISO 8601 with zone. |
| `digest [--limit BYTES]` | Session JSONL on stdin → `{format,text,skipped}`. |
| `ask` | Prompt on stdin → answer text (`answer` in JSON). |
| `propose` | Digest JSON on stdin → lessons, proposals, facts and skips. |
| `check` | Review JSON on stdin → validated review or refusal. Never execute a self-test as a command. |
| `report [--date YYYY-MM-DD]` | Review JSON on stdin → Markdown path and SHA-256 of its JSON companion. |
| `run` | Read sessions, digest, propose, check quotes against source text, publish, then advance the window. A second run on the same UTC day adds a time suffix to its date. |
| `proposals [DATE\|newest]` | List with `date`, `report_hash` and `state`: open, accepted, rejected, applied or refused. |
| `facts [DATE\|newest]` | List with `date`, `report_hash`, `memory_state` and optional `memory_ref`. |
| `facts done DATE` | Stdin array of `{id,state,memory_ref?}` → updated facts. States: open, saved, failed, undone. Only the local journal changes. |
| `decide HASH --accept a,b --reject c` | Owner only. Either list may be omitted. Unlisted IDs are unchanged. |
| `apply HASH` | Owner only. Recheck accepted changes against the owner's checkout and publish outcomes. |
| `status` | Local `{format,program,state,facts:[{name,text}],messages:[{id,text,do,since}]}`. No model, network or alert calls. |
| `log [--last N] [--run ID] [--follow]` | Text or JSONL `{format,time,level,run,block,text}`. Levels: info, warning, error. |

Each report JSON contains `format`, `date`, `lessons` (strings), `skipped`, `facts` (`id`, `exact_text`, `quote`) and `proposals` (`id`, `target`, `base_rev`, `file`, `change`, `reason`, `quotes`, `self_test`). `change` is the full replacement. Quotes are literal excerpts, not proof that a suggestion is correct.

## Review safely

Keep owner settings and Git checkouts inaccessible to the agent. Give the reviewer a read-only copy of each target at the same revision. For separate accounts, have the owner obtain the JSON report through a trusted file transfer into the owner's `report_dir`. Do not grant write access to the owner checkout. Treat the report as untrusted. Read the actual replacements with `proposals --json` from that copy, not just a Markdown rendering. Use the full hash from that output.

```sh
dream proposals newest --config owner.yml --json
dream decide "$HASH" --accept a --reject b --config owner.yml
dream apply "$HASH" --config owner.yml
```

The owner must own the settings file, its directory, the target checkout and the summary directory. None can be writable by group or others. The `0644` summary stores decisions by content hash, not by date. Publish only this file to the agent as read-only. A changed report cannot reuse a decision.

Use a clean branch with a configured author and an upstream or `origin`. The Git target commits and pushes each accepted change separately. A failed push leaves the local commit for inspection. Reverse a published change with a Git revert. A custom target receives `{id,target,base_rev,file,change,reason}` on stdin and must enforce its own write policy. Never use an agent-provided command.

## Connect another agent

Use a source command with the session contract above. For a chat-start hook, run `dream status --config FILE --json` with a two-second deadline. On `0` stay silent. On `1` show each message and action. On invalid output, failure or timeout show `dream status did not answer`. This interface needs no access to state files. The optional [omp adapter](omp/README.md) owns chat integration and memory; the core never accesses a memory store.

The alert command receives one status message plus `format: 1`, `program: dream` and `event: begin` or `end` on stdin. Failed deliveries stay queued for the next update. Use the message ID and event to deduplicate retries. `status` itself is read-only.

## Verify and package

`./test/run` runs the privacy scan and isolated tests. Tests use Minitest and Node 22.18+ for the optional TypeScript adapter. `./test/pre-push HEAD` checks all reachable commits for home paths, network addresses and email addresses. It prints only the file and line of a match. Run `./release` from a clean, tested checkout to package the working files under `dist/` with a SHA-256 file. Pin the exact revision, URL and digest; use `dream help exits` as a health check. Keep the previous verified release for rollback.
