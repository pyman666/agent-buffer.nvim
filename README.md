# agent-buffer.nvim

[中文说明](./README.zh-CN.md)

<div align="center">
  <img src="https://github.com/user-attachments/assets/aaabe341-4bc2-4f3a-b12e-5a90cdbe5a88" alt="agent-buffer.nvim preview" width="800" />
  <br />
</div>

<div align="center">
  <img src="https://img.shields.io/badge/Neovim-0.13%2B-57A143?logo=neovim&logoColor=white" alt="Neovim" />
  <img src="https://img.shields.io/badge/Lua-%E2%9C%93-2C2D72?logo=lua&logoColor=white" alt="Lua" />
  <img src="https://img.shields.io/badge/Windows-11-0078D4?logo=windows&logoColor=white" alt="Windows" />
  <img src="https://img.shields.io/badge/macOS-%E2%9C%93-000000?logo=apple&logoColor=white" alt="macOS" />
  <img src="https://img.shields.io/badge/Linux-%E2%9C%93-FCC624?logo=linux&logoColor=black" alt="Linux" />
  <img src="https://img.shields.io/badge/deps-0-4EAA25" alt="Zero dependencies" />
  <img src="https://img.shields.io/badge/license-MIT-3DA639?logo=opensourceinitiative&logoColor=white" alt="MIT" />
</div>

A lightweight Neovim plugin: **an Agent is just a terminal process running inside a Neovim buffer.**

Not tied to any specific Agent, no chat UI, no Agent manager. Buffers, windows, and tabs are left to
Neovim's native mechanisms. Agents can also reach each other through Neovim — message, broadcast, read
output, send a key, wait, or spawn one another — with no extra process and no MCP.

> **Want the full AI-native Neovim experience out of the box?**
> If you enjoy crafting your own Neovim config, `agent-buffer.nvim` is all you need — a pure, zero-dependency Agent runtime.
> If you love the `agent-buffer.nvim` philosophy and want a complete, lightweight AI-native Neovim distribution (multi-agent workflows, side-by-side Diff Review, Test/Debug handoff, and AI self-configuration), check out **[aVim](https://github.com/avim-dev/aVim)** — born directly out of `agent-buffer.nvim`.

## Features

- **Any CLI Agent as a plain terminal buffer** — buffers, windows and tabs stay 100% Neovim (`:ls`, `:split`,
  `:tab`, `:bdelete!`); no chat UI, no Agent manager
- **Six built-in profiles, ready to run** — `pi`, `claude`, `opencode`, `codex`, `copilot`, `agy`; per-OS
  command resolution (`.cmd`/`.exe` on Windows), custom profiles with `env` / `cwd`, session resume via the CLI's
  own flags
- **Editor → Agent sending** — `:AgentBufferSend[!]`, send the current line or Visual selection, and
  `open_current_file()` to open an Agent and hand it the file path as context
- **Agent lifecycle** — `:AgentBuffer`, `:AgentBufferNew`, `:AgentBufferRestart` (checks that the new command
  is runnable before stopping the old process), `:AgentBufferKill`, plus optional close-on-exit and exit
  notifications
- **Agents that talk to each other** — every Agent ships with a tiny client: `tell` a sibling, `read` its
  output, send a `key`, `wait` for it, broadcast with `tell --all`, or `spawn` another Agent from inside one.
  Neovim is the hub, so there is no extra process, no MCP and no setup; see
  [Talking to another Agent](#talking-to-another-agent)
- **Scroll forwarding** — mouse wheel and `j`/`k` in Normal Mode scroll the Agent's own history instead of a
  stale terminal buffer
- **Smart `<Esc>`** — one key leaves Terminal Mode; when the Agent is showing a dialog and the profile declares
  a dialog hint, pattern or input marker, `<Esc>` closes the dialog instead
- **Native file refresh** — files changed by the Agent reload automatically through Neovim 0.13's
  filewatcher-driven `autoread`; unsaved edits are never overwritten
- **Zero dependencies, no global keymaps** — public Lua APIs, `<Plug>` mappings and `:checkhealth agent-buffer`

## Demo

The same walkthrough on both hosts: [YouTube](https://www.youtube.com/watch?v=jbRW2yf5rEk) ·
[Bilibili](https://www.bilibili.com/video/BV1hMmRzGEoh/)

## How it compares

Most AI plugins put a layer between you and the agent: a chat UI, a prompt library, diff review,
Copilot suggestions. This one does the opposite — the agent is a plain terminal buffer and Neovim
keeps ownership of buffers, windows and tabs. That is a deliberate trade-off, not a claim that the
plugins below are worse: if you want diffs, prompts or Next Edit Suggestions, use one of them.

| | **agent-buffer.nvim** | [sidekick.nvim](https://github.com/folke/sidekick.nvim) | [claudecode.nvim](https://github.com/coder/claudecode.nvim) | [claude-code.nvim](https://github.com/greggh/claude-code.nvim) |
|---|---|---|---|---|
| Scope | any CLI agent as a terminal buffer, with built-in Agent ↔ Agent messaging | Copilot NES + AI CLI wrapper | Claude Code IDE protocol | Claude Code in a window |
| Agents | any | ~11 built in | Claude Code only | Claude Code only |
| Dependencies | none | copilot LSP; optional snacks.nvim, tmux/zellij, lsof | snacks.nvim (optional, enhanced terminal) | plenary.nvim |
| Agent ↔ Agent messaging | built in: any Agent can message any other through Neovim (no MCP, no extra process) | – | – | – |
| Neovim ↔ agent link | plain terminal buffer | plugin-managed terminal window | WebSocket MCP (the protocol the VS Code extension uses) | plugin-managed terminal window |
| Who owns buffers/windows/tabs | Neovim (`:ls`, `:bdelete!`, `:split`, `:tab`) | the plugin | the plugin (split + diff windows) | the plugin (split/float) |
| Keymaps | no global keymaps; `<Plug>` + buffer-local defaults | recommended set in README | none for diffs, snippet in README | toggle/window keys built in |
| Windows | first-class (`.cmd`, E903) | not covered in its docs | WSL only | not covered in its docs |
| Neovim | 0.13+ | 0.11.2+ | 0.8+ | 0.7+ |

All four can be installed side by side; nothing here conflicts with them.

## Requirements

- Neovim **0.13+** (file refresh uses its filewatcher-driven `autoread`)
- Zero external dependencies (Neovim built-in API only)

## Versioning

Releases are `0.<n>.<patch>`, where `<n>` tracks the Neovim generation the plugin targets:

| Series | Targets | Branch | Status |
|---|---|---|---|
| `0.13.x` | Neovim 0.13+ (native `autoread`) | `main` | active |
| `0.12.x` | Neovim 0.11 / 0.12 (`checktime` refresh) | `pre-0.13` | maintenance: bug fixes only |

Raising the minimum Neovim is a breaking change: it starts a new series on a new branch, and `main` always tracks
the newest one. Older series keep getting patch releases (`0.12.1`, `0.12.2`, …) but no new features. To pin a
series with lazy.nvim, use `tag = "v0.12.0"` (or `branch = "pre-0.13"`).

**Upgrading from a pre-0.13 release**: `refresh_debounce_ms` / `refresh_flush_grace_ms` are gone — delete them
if you set them (`:checkhealth agent-buffer` warns about leftovers). On Neovim 0.12 and older the plugin still
loads, but file changes no longer reload on their own.

## Installation (lazy.nvim)

```lua
{
  "pyman666/agent-buffer.nvim", -- or a local dir
  config = function()
    require("agent-buffer").setup({
      default_profile = "claude", -- optional; auto-picked if omitted (claude first)
      auto_insert = true,         -- enter Terminal Mode on open (cursor lands in the Agent input)
      close_on_exit = true,       -- close buffer + window on a clean exit (e.g. pi's /q); "always" also on crashes
      notify_on_exit = "hidden",  -- notify when an Agent finishes while no window shows it (default)
      normal_scroll = true,       -- forward mouse-wheel to the Agent in Normal Mode (scroll its history)
      ready_timeout_ms = 4000,    -- open_current_file: give up waiting for the first screen after this long
    })
  end,
}
```

**Popular Agent profiles are built in, out of the box** (no hand-writing): `pi`, `claude`, `opencode`, `codex`, `copilot` (GitHub Copilot CLI), `agy` (Google Antigravity CLI).
Commands are adapted per OS (Windows uses the `.cmd`/`.exe` variant to avoid E903; macOS/Linux use the bare command name).
If `default_profile` is omitted, `claude` is picked automatically (otherwise the first one).

To override or add profiles and enable session resume, pass `profiles` (deep-merged with the built-ins:
same name overrides, new names are added):

```lua
require("agent-buffer").setup({
  profiles = {
    -- Override the built-in claude to resume the last session (-c is the Agent's own flag; agy also uses -c)
    claude = { cmd = { "claude", "-c" } },      -- codex uses { "codex", "resume", "--last" }, copilot uses { "copilot", "--continue" }
    myagent = { cmd = { "my-agent-cli" } }, -- add a custom Agent
  },
  default_profile = "claude",
})
```

> **Cursor**: with `auto_insert = true` the buffer opens straight into Terminal Mode; the terminal cursor is
> managed by the terminal itself (the TUI Agent places it in its own input box). Navigate the output with
> native commands in Terminal-Normal mode.

**Options worth knowing**

| Option | Default | Meaning |
|---|---|---|
| `close_on_exit` | `false` | `true`/`"success"` close the buffer only on a clean exit; `"always"` also on crashes / Ctrl-C. `:AgentBufferRestart` / `:AgentBufferKill` never trigger it — you asked to stop, so the output stays |
| `notify_on_exit` | `"hidden"` | `"hidden"` notifies only when no window shows the Agent (so a background run can't finish unnoticed); `"always"` notifies even while you watch; `false` never. The message carries the profile, exit code and run time. Restart/Kill and quitting Neovim stay silent |
| `ready_delay_ms` / `ready_timeout_ms` | `150` / `4000` | `open_current_file`: wait for the Agent's first screen, then send the path; `ready_pattern` (per profile) can pin the exact marker |
| `normal_scroll_keys` | `true` | `j`/`k` move natively first, then forward the remaining count to the Agent at the buffer edge |

Without `ready_pattern`, any non-blank output counts as "ready". An Agent that prints a banner and *then*
enters raw mode can still lose the paste — give slow starters a `ready_pattern` (Lua pattern) in their profile.

Run `:checkhealth agent-buffer` to verify the version, `autoread`, every profile's executable (including the
Windows `.cmd` variant) and the current Agent buffers.

## Quick start

```lua
-- 1) Install + one line of config (pi/claude/opencode/codex/copilot/agy built in, out of the box)
require("agent-buffer").setup({ default_profile = "claude" })
```

```vim
" 2) Open/jump to an Agent (:vertical splits at the side)
:vertical AgentBuffer claude

" 3) Select a line / visual selection in a normal buffer and send it to the Agent
:lua require("agent-buffer").send_line()
:'<,'>lua require("agent-buffer").send_visual()
```

Or bind keys (recommended):

```lua
vim.keymap.set("n", "<leader>al", "<Plug>(AgentBufferSendLine)", { remap = true })
vim.keymap.set("x", "<leader>av", "<Plug>(AgentBufferSendVisual)", { remap = true })
vim.keymap.set("n", "<leader>ao", "<Plug>(AgentBufferOpen)", { remap = true })
vim.keymap.set("t", "<Esc><Esc>", "<Plug>(AgentBufferTermNormal)", { remap = true }) -- optional: leave Terminal Mode
```

An Agent is just a normal Terminal Buffer: `<C-\><C-n>` returns to Normal; `:hide`/`:split`/`:tab`/`:bdelete`
behave natively. By default `<Esc>` also returns to Normal, see [`<Esc>` in Agent buffers](#esc-in-agent-buffers).

## `<Esc>` in Agent buffers

With the default `map_esc = true`, `<Esc>` in Terminal Mode returns to Normal Mode. The mapping is
**buffer-local** and only affects Agent buffers. Afterwards move between windows with `<C-w>h/j/k/l` or `<C-w>w`;
press `i`/`a` in the Agent window to re-enter its input box.

**Smart `<Esc>`**: dialogs and menus inside an Agent (session pickers, settings, model selection, …) also close
with `<Esc>`. While such a dialog is open the Agent cannot take input anyway, so for built-in profiles the
plugin sends `<Esc>` to the Agent when it recognizes a dialog, and returns to Normal otherwise:

| Profile | How a dialog is recognized |
|---|---|
| `opencode`, `copilot` | the terminal cursor is **not** right of the input-box border `┃` on its line |
| `claude` | `Esc to close` / `Esc to clear` near the bottom of the screen |
| `pi` | the `/resume` search row, or `escape/ctrl+c to cancel` near the bottom |
| `codex` | `esc clear search/close` / `esc back` near the bottom |
| `agy` | `Keyboard:` / `Clear Search/Exit` / `esc to cancel` / `esc to dismiss` / `esc dismiss` / `esc to close` near the bottom |

Custom profiles can opt in with any of:

```lua
profiles = {
  myagent = {
    cmd = { "my-agent" },
    input_marker = "┃",               -- dialog when this is not left of the cursor on its line
    dialog_hint = "esc to close",      -- dialog when found in the bottom 5 non-empty lines (case-insensitive)
    dialog_pattern = "\n>[^\n]*\n",    -- dialog when this Lua pattern matches the visible text ("\n"-joined)
    scroll_send = "arrow",            -- what j/k forward at the buffer edge (page/arrow/sgr/x10/opencode_line)
  },
}
```

Patterns are validated when the buffer is opened: a broken `dialog_pattern` / `ready_pattern` is dropped with a
warning instead of throwing on every `<Esc>`, and `:checkhealth agent-buffer` lists it (along with misspelled
profile keys, which are otherwise silently ignored).

If a dialog is not recognized, map `<Plug>(AgentBufferSendEsc)` (Terminal Mode) to send `<Esc>` manually.
Set `map_esc = false` to restore native behavior (leave with `<C-\><C-n>` or `<Plug>(AgentBufferTermNormal)`).

## Commands

| Command | Behavior |
|---|---|
| `:AgentBuffer [profile]` | Jump to the most recent live buffer for that profile; create one if none. Supports `:vertical`/`:tab` modifiers |
| `:AgentBufferNew [profile]` | Always create a new Agent buffer |
| `:AgentBufferSend[!] [text]` | Send `text` to the target Agent; with a range (`:'<,'>AgentBufferSend`) send those lines; `!` also presses Enter |
| `:AgentBufferTell[!] <target> <text>` | Send a message to another Agent buffer (`claude`, `bufnr:3`, `claude@3` or `#3`); submits with Enter; `!` sends even into a dialog |
| `:AgentBufferRestart` | Restart the current buffer's profile: stops the old process, opens a new buffer (the old one is kept) |
| `:AgentBufferKill` | Terminate the current buffer's process |

`profile` completes from the built-in and your own profiles on both `:AgentBuffer` and `:AgentBufferNew`.
`send`-type commands target the current Agent buffer; when called from a normal buffer they go to the
**most recently focused** running Agent (falling back to the most recently started one).
`:AgentBufferRestart` checks that the profile's command is runnable **before** stopping the old process, so a
broken profile never leaves you with nothing running.

`<C-\><C-n>` leaves Terminal Mode (native). Hiding/closing a window **does not** stop the process
(`bufhidden=hide`). Deleting a **running** Agent buffer makes Neovim raise E89; an explicit `:bdelete!`
actually terminates it.

## Talking to another Agent

Agents started by this plugin can message each other. Neovim is the hub: it already runs an RPC server, and
each Agent process is started with a few environment variables pointing back at it. Nothing extra is installed.

The client can `tell` a sibling, `read` its output, send a single `key`, `wait` for it, broadcast with
`tell --all`, and `spawn` another Agent from inside one.

From inside an Agent's terminal:

```sh
"$AGENT_BUFFER_CLI" list                         # who is here: claude@3, pi@5, ...
"$AGENT_BUFFER_CLI" whoami                       # your own target name
"$AGENT_BUFFER_CLI" tell claude@5 "review src/api.lua and report only actionable findings"
"$AGENT_BUFFER_CLI" tell bufnr:5 --stdin <<'EOF' # long message from stdin
...
EOF
"$AGENT_BUFFER_CLI" read claude@5 --lines 80     # the target's recent output (works after it exited)
"$AGENT_BUFFER_CLI" key claude@5 esc             # one key: esc, ctrl-c, ctrl-d, enter, tab, backspace, up, down
"$AGENT_BUFFER_CLI" key claude@5 up-app          # same arrow, SS3 form for TUIs using application cursor keys
"$AGENT_BUFFER_CLI" wait claude@5 --quiet-ms 1500        # until it stops printing
"$AGENT_BUFFER_CLI" wait claude@5 --match "Done" --timeout 600000
"$AGENT_BUFFER_CLI" tell --all "the build is green again" # every running agent but yourself
"$AGENT_BUFFER_CLI" spawn codex --cwd ../other-repo "review the diff"
"$AGENT_BUFFER_CLI" spawn codex --visible "review the diff in src/api.lua"
```

`read` prints the last `--lines` (default 40) rows of the target's terminal with the blank screen padding
trimmed, and keeps working after the target exits (`wait` reports `exited (code N)` in that case). `wait` without
`--match`/`--regex` only waits for **quiet**: an Agent that thinks longer than `--quiet-ms` (default 1000) looks
finished, so prefer `--match` when you need a real completion signal. `--match` is a literal substring and `--regex` is a **Lua pattern** (not PCRE: use `%d`, `%s`, and so on);
both only look at the last `--lines` rows (default 60 for `wait`), so a marker that scrolled far up will not
be seen.

`spawn` starts another Agent from inside an Agent. It is hidden by default (no window, no focus change, not
listed in `:ls`); pass `--visible` to open it in a split, `--cwd DIR` to run it elsewhere. The initial message
is sent once the helper's first screen appears, and when the helper exits the parent receives a normal message:
`[agent-buffer] helper codex@7 exited (code 0)` — that message replaces the exit notification. The helper gets
`AGENT_BUFFER_PARENT` naming the parent, so it can `tell` back before exiting. Its buffer stays behind (unlisted)
so you can `read` the last output — unless `close_on_exit` is on, which deletes it like any other Agent; delete it
with `:bdelete` when you are done. A running helper is still an
ordinary Agent, so `:AgentBuffer <profile>` can jump to it — use `:AgentBufferNew` when you want a fresh one.
`wait` polls the target's output from the client process — Neovim itself runs no timers for it.

The client is `$AGENT_BUFFER_CLI` (shipped as `bin/agent-buffer`, or `bin/agent-buffer.cmd` on Windows; in
cmd/PowerShell use `%AGENT_BUFFER_CLI%`). It is not added to `PATH`, so invoke it through that variable; it
works even when nothing is on `PATH`. Messages arrive as ordinary terminal input: multi-line text goes in as
one bracketed paste and Enter is pressed after it, so the receiving Agent treats the message as a prompt. A
message sent by another Agent is prefixed with `[from claude@3]` — that name is itself a valid target for the
reply. Control characters such as ESC are stripped from the message text. Options: `--stdin`, `--force`,
`--no-submit`, `--visible` / `--cwd` (spawn), `--help` / `-h`; `--` ends option parsing, so put it after the
target whenever the message contains a standalone option-like word (`--help`, `--force`, ...).

Delivery is refused when the target is not running, when it is the sender itself, when the message is empty,
and when the target is showing a dialog or menu — judged by the profile's `dialog_hint` / `dialog_pattern`
and, when the target is the current buffer in Terminal Mode, `input_marker`. `--force` overrides that check.
`input_marker` needs the target's live cursor, so it is skipped while the target is not the focused Terminal
Buffer; profiles that only set `input_marker` (built-in `opencode` and `copilot`) are therefore only guarded
while you are looking at that Agent. Three things are **not** detected: an Agent that is busy generating a
reply, an unfinished draft already sitting in the target's input box (the message is pasted and submitted as
it stands, so clear the box first if you care about the draft), and an Agent that has just started and is not
accepting input yet. The client waits for Neovim without a timeout, so if Neovim is blocked in a prompt the
command (and the Agent that ran it) waits until Neovim is free.

| Env var (inside an Agent) | Meaning |
|---|---|
| `AGENT_BUFFER_ADDR` | Neovim RPC address (`$NVIM`-compatible) |
| `AGENT_BUFFER_TOKEN` | this run's identity, used by `whoami` and for the sender prefix |
| `AGENT_BUFFER_CLI` | path to the `agent-buffer` client |
| `AGENT_BUFFER_NVIM` | the Neovim binary, so the client runs without `nvim` on `PATH` |
| `AGENT_BUFFER_PARENT` | only for spawned helpers: the parent's target name |

`AGENT_BUFFER_ADDR` grants the same RPC access as `$NVIM` to the Agent and everything it runs, and
`AGENT_BUFFER_TOKEN` is an identity label, not a secret: anything running inside an Agent can call the client
and can put any `[from ...]` prefix on its message. Treat agents started by this plugin as trusted processes.

From the editor: `:AgentBufferTell claude@5 text` (`:AgentBufferTell!` skips the dialog check) or
`ab.tell("claude@5", "text", { force = true })`.

### Install the skill (optional)

The repo ships a small Agent skill at `skills/buffer/SKILL.md` (skill name `buffer`). It checks `AGENT_BUFFER_CLI`
and teaches the Agent the commands above, so you can invoke it by its short name `buffer` (for example `@buffer` or
`/buffer`, depending on your Agent, or just ask for the `buffer` skill) instead of spelling out the client each
time. It is not installed automatically: copy `skills/buffer` from the plugin directory into your Agent's skills
directory if you want it.

```sh
mkdir -p ~/.agents/skills
cp -r <plugin-dir>/skills/buffer ~/.agents/skills/
# Claude Code reads ~/.claude/skills instead:
mkdir -p ~/.claude/skills
ln -s ~/.agents/skills/buffer ~/.claude/skills/buffer
```

With lazy.nvim, `<plugin-dir>` is `~/.local/share/nvim/lazy/agent-buffer.nvim`. On Windows copy `skills\buffer`
from the plugin directory to `%USERPROFILE%\.agents\skills\buffer` (or `%USERPROFILE%\.claude\skills\buffer` for
Claude Code). For project-only use, copy it into `.agents/skills/buffer` or `.claude/skills/buffer` in that
project. Restart the Agent after installing. The directory layout (`<name>/SKILL.md`) is what skill loaders look
for; the invocation name comes from `name` in the frontmatter.

## Lua API

```lua
local ab = require("agent-buffer")
ab.open("pi")                     -- open/jump (reuses a live buffer); accepts { smods = { vertical = true } }
ab.new("pi")                      -- always create new
ab.restart()                      -- restart the current profile (new buffer, old one kept)
ab.restart({ kill_old = false })  -- keep the running process instead of stopping it first
ab.kill()                         -- terminate the current Agent buffer's process
ab.send(text, { bufnr, submit })  -- send text (multi-line uses bracketed paste); submit = true presses Enter
ab.send_line({ submit, profile })   -- send the current line to the target Agent buffer
ab.send_visual({ submit, profile }) -- send the Visual selection to the target Agent buffer
ab.send_command("text", opts)     -- backing implementation of :AgentBufferSend
ab.tell(target, text, { submit, force }) -- message another agent (profile, "bufnr:N" or "claude@3")
ab.read(bufnr, { lines })         -- the buffer's recent terminal output as text
ab.send_keys(bufnr, "esc")        -- one logical key (esc, ctrl-c, ctrl-d, enter, tab, backspace, up, down, up-app, down-app)
ab.spawn("codex", { prompt = "review the diff", cwd = "../repo", visible = false }) -- start a helper agent
ab.open_current_file()            -- open an Agent in a vertical split and send the current file path as context
ab.scroll("up", { silent })       -- forward a mouse-wheel event to the Agent (scroll its own history)
ab.send_esc()                     -- send a literal Esc to the Agent (close its dialog)
ab.is_agent_buffer(bufnr)         -- true when the buffer is an Agent buffer
ab.list()                         -- snapshot: { bufnr, profile, job_id, status, exit_code, cwd, started_at }[]
```

`restart` keeps the working directory the old buffer was created in; a later `:cd` does not move the
restarted Agent. An explicit `profile.cwd` still wins.

`send_line` / `send_visual` default to *not* submitting (the selection is pasted into the Agent's input, you
write the question and press Enter yourself); pass `submit = true` to send and submit in one go.
With several Agents running, pass `profile = "claude"` to address one of them explicitly.

`send("", { submit = true })` presses Enter on its own, which is handy for confirming an Agent's default
menu choice. Sending from an Agent buffer whose process has already exited is refused instead of being
silently retargeted to another Agent.

## `<Plug>` mappings (bind your own keys; the plugin ships no global keymaps)

```lua
vim.keymap.set("n", "<leader>al", "<Plug>(AgentBufferSendLine)", { remap = true })
vim.keymap.set("x", "<leader>av", "<Plug>(AgentBufferSendVisual)", { remap = true })
-- Same, but also press Enter after sending (paste + submit in one step)
vim.keymap.set("n", "<leader>aL", "<Plug>(AgentBufferSendLineAndSubmit)", { remap = true })
vim.keymap.set("x", "<leader>aV", "<Plug>(AgentBufferSendVisualAndSubmit)", { remap = true })
vim.keymap.set("n", "<leader>ao", "<Plug>(AgentBufferOpen)", { remap = true })
vim.keymap.set("t", "<Esc><Esc>", "<Plug>(AgentBufferTermNormal)", { remap = true }) -- optional: leave Terminal Mode
vim.keymap.set("t", "<C-]>", "<Plug>(AgentBufferSendEsc)", { remap = true })        -- optional: send Esc to the Agent
```

### Multi-Agent binding example

With several Agent profiles, a two-level "action + agent" scheme is the least effort:
`<leader>a` + action + agent. Actions `v`/`s`/`t`/`f` = vertical split / horizontal split / new tab / current
file; agents `p`/`c`/`o`/`x`/`g`/`a` = pi / claude / opencode / codex / copilot / agy. Every combo completes to 3 keys with no bare
2-key prefix, so there is no multi-key timeout delay.

```lua
local agents = {
  p = { profile = "pi",       name = "pi" },
  c = { profile = "claude",   name = "claude" },
  o = { profile = "opencode", name = "opencode" },
  x = { profile = "codex",    name = "codex" },
  g = { profile = "copilot",  name = "copilot" },
  a = { profile = "agy",      name = "agy" },
}
local actions = {
  v = { desc = "vertical split", open = function(prof) vim.cmd("vertical AgentBuffer " .. prof) end },
  s = { desc = "horizontal split", open = function(prof) vim.cmd("horizontal AgentBuffer " .. prof) end },
  t = { desc = "new tab", open = function(prof) vim.cmd("tab AgentBuffer " .. prof) end },
  f = { desc = "current file", open = function(prof)
    require("agent-buffer").open_current_file({ profile = prof })
  end },
}
for akey, action in pairs(actions) do
  for gkey, agent in pairs(agents) do
    vim.keymap.set("n", "<leader>a" .. akey .. gkey, function()
      action.open(agent.profile)
    end, { desc = agent.name })
  end
end

-- Optional: register group names with which-key (otherwise the action level shows "+4 keymap")
local wk_ok, wk = pcall(require, "which-key")
if wk_ok then
  local spec = { { "<leader>a", group = "agent" } }
  for akey, action in pairs(actions) do
    table.insert(spec, { "<leader>a" .. akey, group = action.desc })
  end
  wk.add(spec)
end

-- Send-type actions use <Plug> (agent-agnostic; goes to the current / most recently focused running Agent)
vim.keymap.set("x", "<leader>aa", "<Plug>(AgentBufferSendVisual)", { remap = true })
```

## Buffer metadata and events

Every Agent buffer exposes `vim.b.agent_buffer`:

```lua
vim.b.agent_buffer = {
  profile = "pi",
  job_id = 3,
  status = "running", -- "running" | "exited"
  exit_code = nil,    -- set on exit
  cwd = "/path/to/project",
  started_at = 12948504, -- vim.uv.now() in milliseconds (integer, used for ordering)
}
```

And fires `User AgentBufferOpen` / `User AgentBufferExit` autocommand events (details in `event.data`).
statusline, bufferline, and similar plugins can integrate based on these.

## File change detection

Native Neovim 0.13 behavior — the plugin adds nothing here:

- `'autoread'` is on by default and driven by OS filewatcher events, so buffers the Agent edits on disk
  reload on their own. The plugin keeps no timer, no `checktime` autocmd and no watcher of its own.
- **Modified buffers are not overwritten**: Neovim shows its native `W12` warning each time the file
  changes on disk, so you decide which version to keep.
- Applies to loaded regular file buffers (`buftype == ""`); scratch/terminal buffers are not reloaded.
- Filesystems that don't deliver fs events (some network mounts) fall back to the old timing: reload
  on focus/`:checktime` rather than immediately.
- While a reload is pending Neovim sets `vim.bo.busy`, which the default statusline shows.

## Known limitations

**Showing one Agent in several windows (e.g. bufferline `H`/`L` across tabs).** A terminal has a single size;
when the same Agent buffer is visible in several windows (including other tabs), Neovim sizes it to the largest
one, so smaller windows show it cropped or shifted. A common way to hit this: open Agents in their own tabs
(`:tab AgentBuffer …`) and then cycle buffers with `H`/`L` (`:bnext`/`:bprevious`) in another tab — that
displays the Agent a second time instead of switching to its tab. Switch tabs (`gt`/`gT`) to move between
tab-based Agents; keep `H`/`L` for layouts where everything lives in one tab (`:vertical`/`:horizontal`).

**`gg` / `k` may not reach an Agent's earlier output** (the wheel is forwarded by default, see below).

Two separate things are going on, and they may have different causes:

- `gg` / `k` in Normal Mode scroll the Neovim terminal buffer and its own scrollback. Full-screen TUIs
  that use the alternate screen usually don't leave earlier output in that normal scrollback, so there may
  be nothing older to reach. Whether an Agent keeps a scrollable history at all depends on that Agent.
- The mouse-wheel reaching the Agent depends on the terminal mode and how mouse input is handled. In an
  external terminal the wheel can drive the Agent because the Agent enables mouse tracking
  (`?1000h`; `?1006h` selects the SGR mouse *encoding*, usually combined with a tracking mode) or the
  terminal's alternate-scroll mode (`?1007h`) converts the wheel to arrow keys.

- In this plugin the Agent buffer opens in **Terminal Mode**, where mouse events can be passed to the
  Agent. But `map_esc = true` (default) maps `<Esc>` to leave to **Normal Mode** — and in Normal Mode the
  wheel is handled by Neovim, no longer passed to the Agent as terminal mouse input. **Confirmed by
  testing:** staying in Terminal Mode and using the wheel does scroll the Agent's earlier history, so the
  wheel "stopping" is caused by dropping to Normal Mode.
- **Fix — `normal_scroll = true` (default)**: in Normal Mode the plugin forwards `<ScrollWheelUp>` /
  `<ScrollWheelDown>` to the Agent via `chansend` (PageUp/PageDown by default; set `normal_scroll_send` to
  `sgr`/`x10`/`arrow`/`opencode_line` if your Agent wants that), so the wheel can drive the Agent's own
  history without leaving Normal Mode. Set it to `false` to disable.
- **`normal_scroll_keys = true` (default)**: `j` / `k` still move line by line in the terminal buffer;
  at the buffer's start/end, further movement is forwarded to the Agent. Agents declare their own bindings
  via `scroll_send` in the profile (the built-in `opencode` profile does); other Agents use
  `normal_scroll_send`. Set `normal_scroll_keys_send` to override or `normal_scroll_keys = false` to keep
  native `j` / `k` behavior everywhere.
- **Also works**: stay in Terminal Mode (don't press `<Esc>`; keep `i`) and use the wheel — Neovim passes
  mouse events through there natively.
- **codex users**: pass `--no-alt-screen` (e.g. profile `{ "codex", "--no-alt-screen" }`) — codex then runs
  inline and preserves terminal scrollback, so `gg`/`k` reach older output too.

This is **not a plugin bug** and the `scrollback` option does not apply (it governs the terminal buffer's
own scrollback).

## Testing

```sh
nvim --headless -u NONE -l tests/smoke.lua         # core start/exit/file refresh
nvim --headless -u NONE -l tests/lifecycle.lua     # multi-instance/restart/kill/delete cleanup
nvim --headless -u NONE -l tests/send.lua          # send API contract
nvim --headless -u NONE -l tests/ux.lua            # close_on_exit, open_current_file, cursor
nvim --headless -u NONE -l tests/normal_scroll.lua # wheel/j-k forwarding
nvim --headless -u NONE -l tests/features.lua      # send!submit, :AgentBufferSend, list(), health paths
nvim --headless -u NONE -l tests/regressions.lua   # dialog-pattern fallback, send target, chansend failures
nvim --headless -u NONE -l tests/tell.lua          # agent-to-agent messaging, RPC entry, client script
nvim --headless -u NONE -l tests/pi_smoke.lua      # real pi start + output
```

## License

[MIT](./LICENSE)
