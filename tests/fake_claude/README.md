# fake-claude

`claude -p` in stream JSON, played from a recording, for Visor's end-to-end
test (`//tests/visor_e2e_tests`). It needs no model, account or tokens.

## What it does

Visor's ClaudeProcess and agent-wrapper start it as they start `claude`:

```
-p --input-format stream-json --output-format stream-json --verbose
   [--include-partial-messages] [--model m] [--resume <id> [--fork-session]]
   [--permission-mode mode] [--mcp-config …] [--permission-prompt-tool …] [--effort e]
```

- **Its turns:** it answers each prompt on stdin with a turn of the recording,
  `FAKE_CLAUDE_RECORDING`. Each line goes out after its recorded delay.
- **Partial messages:** the `stream_event` lines go out only with
  `--include-partial-messages`, as Claude Code does.
- **Its file:** it writes the conversation as Claude Code does, to
  `$CLAUDE_CONFIG_DIR` (or `~/.claude`)`/projects/<folder>/<session>.jsonl`.
  That's the prompt, then each `assistant` and tool-result `user` line, chained
  by `uuid` and `parentUuid`. A line's record keeps the line's own `uuid`, as
  Claude Code's does (a new one when the line has none, or one the file has).
  - `<folder>` is the real path of its working directory, with every UTF-16
    unit that isn't an ASCII letter or digit as `-`.
  - It works that name out itself (ClaudeProjectFolder.swift), never with
    Visor's code. A test fails when Visor names the folder otherwise
    (visor#592).
- **`--resume <id>`:** it looks for `<id>.jsonl` only where Claude Code looks,
  under that folder's name. If it isn't there, it says Claude's
  `No conversation found with session ID: <id>` and exits 1. Found, the next
  prompt gets the turn after the prompts the file already holds.
- **Control requests:** answered between turns: an interrupt with success, a
  model change (`set_model`) taken, its inits and messages saying that model
  from then on (one to a model named `refused…` refused, "no access to …"), a side question answered "On the side:
  <question> (after <n>)", n the questions in its history. A turn is always
  said whole, except one whose recording waits for an interrupt (below).
- **`FAKE_CLAUDE_LOG`:** a file where it notes what it began, resumed and
  answered, for a failing test's message.
- **Signed out:** with `FAKE_CLAUDE_SIGNED_OUT_RECORDING` set, it plays that
  recording instead until it is signed in. `claude auth login` says what
  Claude Code 2.1.333 says (the page to open, then "Paste code here if
  prompted > ") and reads a code from stdin. A code signs it in: a file in
  its config folder, `fake-claude-signed-in`, says so, and its turns are
  `FAKE_CLAUDE_RECORDING`'s from then on.
- **`FAKE_CLAUDE_PACE`:** scales the recorded delays (`0`: none). Its own tests
  (`//tests/fake_claude:fake_claude_tests`) play at 0. The end-to-end test
  plays at 1, so that each turn state lasts long enough to be told.

## Recordings

A recording is JSON lines. Each line is one of these:

| Line | Meaning |
| --- | --- |
| `{"in": {"type": "user", …}}` | A prompt claude read: it begins a turn. The lines after it, up to the next prompt, are that turn's. |
| `{"in": {…}}` (any other type) | Another line claude read, such as a control request. It's kept, and begins nothing. |
| `{"ms": 40, "out": {…}}` | A line claude wrote on stdout, `ms` milliseconds after the line before it. |
| `{"until": "interrupt"}` | Nothing more is said until claude is interrupted: the lines after it are what it says then. A turn that never ends by itself. |
| anything else, such as `{"comment": "…"}` | A note, skipped. |

- **Turns:** a conversation's Nth prompt is answered with the Nth turn, and
  with the last turn again once they run out.
- **What a replay fills in:**
  - every `session_id` field becomes the session's own;
  - in every string, `{{session_id}}`, `{{prompt}}` (the prompt's words),
    `{{turn}}` (its number), `{{cwd}}` and `{{attached}}` (each file the
    prompt attached, "<path> (<n> bytes)", or "<path> (unreadable)" where
    fake-claude can't read it) are replaced.

  So one hand-written turn can answer any prompt, with ids of its own each
  time.

The first fixture, `tests/visor_e2e_tests/fixtures/thinking_text_tool.jsonl`,
is written by hand from Claude Code's stream-json shapes. It has these lines:

1. `system/init`;
2. a message's `stream_event`s: `message_start`, then `content_block_start` and
   its deltas for a thinking block, a text block and a `tool_use` (its input as
   `input_json_delta`), then `message_stop`;
3. an `assistant` line for each whole block;
4. the tool's `user` `tool_result`;
5. a second message, the reply, the same way;
6. `result`.

## Recording a real run

With `FAKE_CLAUDE_RECORD=<file>` set, fake-claude records instead of playing.

- It runs the real claude with its own arguments: `FAKE_CLAUDE_REAL`, else the
  first `claude` on `PATH` that isn't itself.
- It passes everything through both ways and writes the recording to `<file>`:
  `{"in": …}` for each line on stdin, and `{"ms": …, "out": …}` for each line on
  stdout.
- When claude ends, it copies the conversation's file beside the recording, as
  `<file>.conversation.jsonl`, for reference. A replay writes its own.

So any harness can be recorded by pointing it at fake-claude.

- **agent-wrapper:**

  ```sh
  bazel build //tests/fake_claude:fake-claude
  FAKE_CLAUDE_RECORD=/tmp/run.jsonl FAKE_CLAUDE_REAL=$(command -v claude) \
  AGENT_WRAPPER_CLAUDE=$PWD/bazel-bin/tests/fake_claude/fake-claude agent-wrapper …
  ```

- **Visor's server:** put a `claude` link to it first on the server's `PATH`.
- **Afterwards:** trim the recording to the turns a test needs, and replace
  what must vary with `{{prompt}}` and `{{turn}}`. Save it under
  `tests/visor_e2e_tests/fixtures/`, and list it in that BUILD's `data` and
  `env`.

**Before you commit a recording, read it.** A recording holds the whole
conversation: the prompts, the agent's words, its tools and their results.
Keep secrets, people's names and machine names out of the repository.

For a bug, record the run that shows it. Then show the replay failing on the
commit before the fix and passing on the fix.
