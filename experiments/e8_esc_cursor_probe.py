# E8: can the terminal cursor tell "input box" from "modal/menu"?
# Drives an embedded nvim with an attached UI (headless has no real terminal size),
# opens an agent, and snapshots terminal cursor + visible screen in several states.
# Usage: python experiments/e8_esc_cursor_probe.py <profile> [steps...]
#   step = "wait:<sec>" | "type:<text>" | "key:<nvim keys>" | "snap:<label>"
#   E8_CWD=<dir> runs the agent in another directory (e.g. empty dir -> no sessions).
#
# Results (Windows, nvim 0.12.6, copilot 1.0.122, opencode 2.4.5), cursor = terminal cursor in Terminal mode:
#   state                         copilot                      opencode
#   idle / typed / multiline      input line, "┃" left of it   input line, "┃" left of it
#   generating                    stays in input box           stays in input box
#   /settings                     row 37 col 11 ("ENVIRONMENT") -
#   /sessions (and empty picker)  -                            dialog search row, no "┃"
# Cursor visibility can't be read from Lua (busy_start/stop only reaches UIs), so position is the signal.
# Rule that separates every observed case: "┃" appears left of the cursor on its line => input box.
import sys, time, os, json
import pynvim

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
W, H = 120, 40

nvim = pynvim.attach("child", argv=["nvim", "--embed", "-u", "NONE", "-i", "NONE"])
events = []
state = {"hidden": False}


def drain():
    # pull pending redraw notifications; keep only cursor-visibility-ish events
    while True:
        msg = nvim.next_message() if nvim._session._pending_messages else None
        if msg is None:
            return
        if msg[1] == "redraw":
            for ev in msg[2]:
                if ev[0] in ("busy_start", "busy_stop", "mode_change"):
                    events.append(ev[0] if ev[0] != "mode_change" else "mode:" + str(ev[1][0]))
                    if ev[0].startswith("busy"):
                        state["hidden"] = ev[0] == "busy_start"


nvim.ui_attach(W, H, rgb=True, ext_linegrid=True)
nvim.exec_lua(
    """
    vim.opt.rtp:prepend(...)
    require("agent-buffer").setup({ auto_insert = true })
    """,
    ROOT,
)

SNAP = r"""
local win = vim.api.nvim_get_current_win()
local buf = vim.api.nvim_win_get_buf(win)
local cur = vim.api.nvim_win_get_cursor(win)
local top = vim.fn.line("w0")
local h = vim.api.nvim_win_get_height(win)
local view = vim.fn.winsaveview()
local lines = vim.api.nvim_buf_get_lines(buf, top - 1, top - 1 + h, false)
return { mode = vim.api.nvim_get_mode().mode, row = cur[1] - top + 1, col = cur[2],
         leftcol = view.leftcol, vcol = vim.fn.virtcol("."), width = vim.api.nvim_win_get_width(win),
         wrap = vim.wo[win].wrap,
         height = h, total = vim.api.nvim_buf_line_count(buf), lines = lines }
"""


def snap(label):
    time.sleep(0.3)
    drain()
    s = nvim.exec_lua(SNAP)
    ev, events[:] = list(events), []
    print(f"=== {label}: mode={s['mode']} cursor row={s['row']}/{s['height']} col={s['col']} vcol={s['vcol']} leftcol={s['leftcol']} width={s['width']} wrap={s['wrap']} hidden={state['hidden']} events={ev}")
    for i, l in enumerate(s["lines"], 1):
        if l.strip():
            mark = ">>" if i == s["row"] else "  "
            print(f"{mark}{i:3} {l.rstrip()[:110]}")


profile = sys.argv[1]
if os.environ.get("E8_CWD"):
    nvim.chdir(os.environ["E8_CWD"])
nvim.exec_lua("require('agent-buffer').new(...)", profile)
chan = nvim.exec_lua("return vim.bo.channel")
for step in sys.argv[2:]:
    kind, _, arg = step.partition(":")
    if kind == "wait":
        t_end = time.time() + float(arg)
        while time.time() < t_end:
            time.sleep(0.2)
            drain()
    elif kind == "type":
        nvim.call("chansend", chan, arg.replace("\\r", "\r").replace("\\e", "\x1b"))
    elif kind == "key":
        nvim.input(arg)
    elif kind == "cmd":
        nvim.command(arg)
    elif kind == "snap":
        snap(arg)
try:
    nvim.call("jobstop", chan)
    nvim.command("qa!")
except Exception:
    pass
