# achird-bridge

This Claude Code mod forwards session usage and tool/turn events to the achird notch app, which listens on `127.0.0.1:52733`. It is local only, and nothing leaves the machine.

Each event is a `POST /achird/mod/<event>` with the header `x-achird-token` (read once from `~/Library/Application Support/achird notch/hook-token`).

| event | body |
|---|---|
| `session.start` | `sessionId`, `hostSessionId`, `cwd`, `model`; followed by one `session.measure` |
| `session.measure` | `sessionId`, `context` (`tokens`, `window`, `percent`), `rateLimits` (`kind`, `percentUsed`, `resetsAt`) |
| `tool.call` | `sessionId`, `tool`, `agentId`; `plan` only for `mcp__ccd_turn__update_plan` |
| `turn.start` | `sessionId` (main loop only) |
| `turn.complete` | `sessionId`, `reason`, `durationMs` (main loop only) |
| `reply.poll` | `sessionId`, `hostSessionId`, `turnKey`. A desktop session polls every two seconds after its main turn ends. After five `{"idle":true}` answers in a row (no question waiting for that session) it polls every twenty seconds until the app stops saying so or a new turn starts. A turn that stopped on an error polls too, and the command it receives then carries the fixed marker `achird:stopped` instead of a question. A finished session can also receive its next task this way: the `question` field then holds a piece of its last answer, and the app stops answering idle while that answer is open in the notch. |
| `reply.ack` | The same target identifiers plus `requestId` and `result` (`accepted`, `failed` or `uncertain`). |

The mod never sends prompt text, answers, commands, or tool arguments other than the plan tool's input. The only path sent is the session `cwd` in `session.start`.

When the user sends a reply in the notch, the authenticated poll response carries it to the selected session. The mod calls `$.prompt.submit({ text, asUser: true })` in that session. A receipt retries after a lost connection without repeating the submission. A new user prompt or changed session invalidates an outstanding poll. Updating the plugin and running `/reload-plugins` activates replies for an existing Desktop Code session.

Before submitting, the mod matches the question in the command to its own last assistant reply. It keeps a normalized suffix of at most 16,384 UTF-16 units locally. The reply receipt contains identifiers and outcome only. Claude Code rejects leading slashes in plain prompts. To reply with an absolute path, put it in a sentence or mark it as inline code. The mod submits the person's exact text.

Sending never blocks the session. Every post runs from a zero-delay timer and is not awaited, and at most 8 are in flight. If the token file is missing or the app is off, nothing is sent. The mod never denies or rewrites a tool call.

## Install

The app carries this mod in its bundle but does not install it. Run these commands (Settings > Claude shows them with the full path):

```
claude plugin marketplace add "$HOME/Applications/achird notch.app/Contents/Resources/mod"
claude plugin install achird-bridge@achird-local
```

## Test

```
claude plugin validate mod/achird-bridge
claude plugin test mod/achird-bridge
```
