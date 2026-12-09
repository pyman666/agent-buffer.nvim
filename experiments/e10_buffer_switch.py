# E10: switching back into an agent buffer in the same window (e.g. bufferline `H`)
# restores an old view: topline jumps up, cursor parks at the old position, leftcol shifts.
# Usage: python experiments/e10_buffer_switch.py   (uses the real user config)
import time
import pynvim

n = pynvim.attach("child", argv=["nvim", "--embed", "-i", "NONE"])
n.ui_attach(160, 45, rgb=True, ext_linegrid=True)
time.sleep(3)

INFO = """
local w = vim.api.nvim_get_current_win()
local v = vim.fn.winsaveview()
return { mode = vim.api.nvim_get_mode().mode, buf = vim.fn.bufname(), width = vim.api.nvim_win_get_width(w),
  height = vim.api.nvim_win_get_height(w), lines = vim.api.nvim_buf_line_count(0),
  top = v.topline, cur = { v.lnum, vim.fn.virtcol('.') }, leftcol = v.leftcol, siso = vim.wo[w].sidescrolloff }
"""


def snap(label):
    time.sleep(0.6)
    print(f"{label:16}", n.exec_lua(INFO), flush=True)


def keys(k, wait=0.0):
    n.input(k)
    time.sleep(wait)


keys(" atp", 9)
ch = n.exec_lua("return vim.bo.channel")
n.call("chansend", ch, "Count from 1 to 120, one number per line, no tools, no other text.")
time.sleep(1)
n.call("chansend", ch, "\r")
time.sleep(20)
snap("pi insert")
keys("<Esc>")
snap("pi normal")
n.command("edit README.md")
snap("README")
keys("H", 1)
snap("H -> pi")
keys("i", 1)
snap("pi insert again")
keys("<Esc>")
snap("pi normal again")
try:
    n.command("qa!")
except Exception:
    pass
