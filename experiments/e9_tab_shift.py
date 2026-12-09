# E9: reproduce horizontal shift with the user's real config and <leader>at mappings.
# Usage: python experiments/e9_tab_shift.py   (loads ~/AppData/Local/nvim or $XDG config as usual)
import time
import pynvim

n = pynvim.attach("child", argv=["nvim", "--embed", "-i", "NONE"])
n.ui_attach(160, 45, rgb=True, ext_linegrid=True)
time.sleep(3)

INFO = """
local w = vim.api.nvim_get_current_win()
local b = vim.api.nvim_get_current_buf()
local shown = {}
for _, x in ipairs(vim.fn.win_findbuf(b)) do shown[#shown + 1] = vim.api.nvim_win_get_width(x) end
local ch = vim.bo[b].channel
return { mode = vim.api.nvim_get_mode().mode, buf = vim.fn.bufname(), width = vim.api.nvim_win_get_width(w),
  leftcol = vim.fn.winsaveview().leftcol, siso = vim.wo[w].sidescrolloff, col = vim.fn.virtcol('.'),
  tab = vim.fn.tabpagenr(), shown_widths = shown }
"""


def snap(label):
    time.sleep(0.6)
    print(f"{label:22}", n.exec_lua(INFO), flush=True)


def keys(k, wait=0.0):
    n.input(k)
    time.sleep(wait)


keys(" atp", 9)
snap("pi insert")
keys("<Esc>")
snap("pi normal")
keys("i", 1)
snap("pi insert again")
keys("<Esc>")
keys(" ato", 9)
snap("opencode insert")
keys("<Esc>")
snap("opencode normal")
ob = n.exec_lua("return vim.api.nvim_get_current_buf()")
n.command("close")
n.command(f"bdelete! {ob}")
keys("<Esc>")
snap("back to pi")
keys("kk")
snap("pi kk")
keys("i", 1)
snap("pi insert after return")
keys("<Esc>")
keys(" atp", 3)
snap("pi reopened via atp")
keys("<Esc>")
snap("pi reopened normal")
n.command("tabprevious")
snap("pi first tab")
keys("i", 1)
snap("pi first tab insert")
try:
    n.command("qa!")
except Exception:
    pass
