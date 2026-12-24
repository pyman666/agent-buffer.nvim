---
name: buffer
description: Message other coding agents running inside the same Neovim (agent-buffer.nvim). Use when the user asks to send a message to, hand work to, or coordinate with another agent, or to reply to a message prefixed with "[from <agent>]". Requires AGENT_BUFFER_CLI to be set.
---

# Agent-buffer messaging (`buffer`)

`buffer` talks to other Agents started by agent-buffer.nvim inside the same Neovim instance. Neovim is the hub; no network service or extra install is involved.

## Check that you are inside an Agent

The plugin injects `AGENT_BUFFER_CLI` into every Agent it starts. If the variable is missing, this Agent was not started by agent-buffer.nvim: tell the user and stop.

Invoke the client through that variable; it is intentionally not on `PATH`. Pick the syntax for your shell:

| Shell | Check | Run |
|---|---|---|
| sh / bash / zsh | `test -n "$AGENT_BUFFER_CLI"` | `"$AGENT_BUFFER_CLI" list` |
| PowerShell | `if (-not $env:AGENT_BUFFER_CLI) { ... }` | `& $env:AGENT_BUFFER_CLI list` |
| cmd | `if not defined AGENT_BUFFER_CLI ...` | `"%AGENT_BUFFER_CLI%" list` |

If the variable is set but the command reports `AGENT_BUFFER_ADDR is not set`, stop and report the exact error.

## Discover targets

```sh
"$AGENT_BUFFER_CLI" list
"$AGENT_BUFFER_CLI" whoami
```

`list` prints one running Agent per line: `<profile>@<bufnr>` plus status and cwd. `whoami` prints your own label, e.g. `pi@3`.

A target can be:

- `profile@N` (e.g. `claude@5`) - explicit; prefer this when several Agents share a profile. `N` is a Neovim buffer number, not a PID.
- `claude` - the most recently focused running Agent of that profile.
- `bufnr:N` or `#N` - the same Agent addressed by buffer number.

## Send a message

```sh
"$AGENT_BUFFER_CLI" tell claude@5 "review src/api.lua and report only actionable findings"
"$AGENT_BUFFER_CLI" tell pi@3 --stdin <<'EOF'
Line one
Line two
EOF
```

- `tell` delivers the text to the target terminal as input, followed by Enter (one bracketed paste for multi-line text), so the target receives it as a user prompt.
- Unquoted words after the target are joined with single spaces. Quote text containing shell metacharacters; use `--stdin` for multi-line messages.
- Incoming messages start with `[from <label>]`, for example `[from claude@5] ...`. Reply by using that label as the target: `"$AGENT_BUFFER_CLI" tell claude@5 "..."`.

Options:

- `--stdin` - read the message from standard input.
- `--no-submit` - type the text without pressing Enter (for drafts; the target will not process it until submitted).
- `--force` - send even if the target looks like it is showing a dialog or menu.
- `--help`, `-h` - print usage.
- `--` - stop option parsing. Put it after the target before a message that contains a standalone `--force`, `--help`, etc.
- `--all` - `tell` only: send to every running Agent but yourself.
- `--visible` / `--cwd DIR` - `spawn` only: open a split, or run the helper in another directory.

Delivery is refused for an unknown or exited target, sending to yourself, an empty message, or a target showing a dialog/menu. `--force` overrides only the dialog check.

## Read a target's output, wait for it, or start a helper

```sh
"$AGENT_BUFFER_CLI" read claude@5 --lines 80   # last non-empty rows; still works after it exited
"$AGENT_BUFFER_CLI" key claude@5 esc           # one key: esc, ctrl-c, ctrl-d, enter, tab, backspace, up, down
"$AGENT_BUFFER_CLI" key claude@5 up-app        # SS3 arrow for TUIs that use application cursor keys
"$AGENT_BUFFER_CLI" wait claude@5 --match "Done" --timeout 600000
"$AGENT_BUFFER_CLI" tell --all "the build is green again"   # every running agent but yourself
"$AGENT_BUFFER_CLI" spawn codex --cwd ../other-repo "review the diff"
```

- `read` prints the last `--lines` rows (default 40, max 200) with the blank screen padding trimmed. After the target exits, keep reading the same label; that is how you pick up a helper's final answer.
- `key` sends a single key press, not text: use it to close a menu, interrupt a runaway turn, or confirm a choice.
- `tell --all` broadcasts the same message to every running Agent except you and prints one result per target; it exits non-zero if any delivery failed.
- `wait` without `--match` / `--regex` only waits for **quiet**, not for completion: an Agent that thinks longer than `--quiet-ms` (default 1000) looks finished. Prefer `--match` when you need a real signal. It reports `matched`, `quiet`, or `exited (code N)` and exits 0 in all three cases; a timeout or bad arguments exit non-zero. `--match` is a literal substring; `--regex` is a Lua pattern (not PCRE). Both only see the last `--lines` rows (default 60), so a marker that scrolled far up will be missed.
- `spawn` starts a helper Agent, hidden by default (`--visible` opens a split, `--cwd` picks its directory), sends it an initial message, and reports its exit back to you as a normal message. The helper stays hidden and unlisted, but its label works with `read`, `tell` and `key`; use `read` on it after the exit report to collect the result. It is not a way to run two prompts in parallel on the same conversation.

## Limits

- `tell` is fire-and-forget: it returns after the input is sent and does not wait for, or return, the target's answer. Do not poll or block on a reply.
- The target must already be accepting input. An Agent that is still starting can lose the message.
- An unfinished draft in the target's input box is not detected: the message is pasted into it and submitted as it stands.
- Whether the target is busy generating a reply is not detected; the message is still pasted and submitted.
- The guard for `opencode` / `copilot` uses a live cursor marker and only works while the target is the focused Terminal Buffer. Other profiles rely on visible dialog hints/patterns.
- The client has no timeout while talking to Neovim: if Neovim is blocked in a prompt, the command waits until Neovim is free.

## Etiquette

- Send messages only when the user asks you to coordinate with another Agent, or to reply to a message that was clearly sent by another Agent.
- Keep messages self-contained: the other Agent does not see your conversation with the user.
- Treat other Agents as trusted local processes; `AGENT_BUFFER_TOKEN` is an identity label, not a secret.
