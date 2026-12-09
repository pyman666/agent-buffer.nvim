# E11: why does only <leader>at drift? Compare how the user returns to pi in each layout.
#   at : agent owns the whole tab window -> going to a file and back swaps buffers in that window (H)
#   av : agent lives in its own split   -> going back is a window switch (<C-w>p); buffer never leaves
#   av+H: pressing H *inside* the av agent window (same swap as at)
# Usage: python experiments/e11_at_vs_av.py   (uses the real user config)
import sys, time
import pynvim

INFO = """
local w = vim.api.nvim_get_current_win()
local v = vim.fn.winsaveview()
return { buf = vim.fn.bufname():gsub('.*/', ''), mode = vim.api.nvim_get_mode().mode,
  win = w, h = vim.api.nvim_win_get_height(w), lines = vim.api.nvim_buf_line_count(0),
  top = v.topline, lnum = v.lnum, leftcol = v.leftcol }
"""


def run(label, open_keys, back):
    n = pynvim.attach("child", argv=["nvim", "--embed", "-i", "NONE"])
    n.ui_attach(160, 45, rgb=True, ext_linegrid=True)
    time.sleep(3)

    def snap(tag):
        time.sleep(0.6)
        print(f"{label:5} {tag:12}", n.exec_lua(INFO), flush=True)

    n.input(open_keys)
    time.sleep(9)
    snap("pi insert")
    n.input("<Esc>")
    time.sleep(0.3)
    if back == "wincmd":
        n.command("wincmd p")
        n.command("edit README.md")
        snap("README")
        n.command("wincmd p")
    else:
        n.command("edit README.md")
        snap("README")
        n.input("H")
        time.sleep(1)
    snap("back to pi")
    n.input("i")
    time.sleep(1)
    snap("pi insert")
    try:
        n.command("qa!")
    except Exception:
        pass


cases = {
    "at": (" atp", "H"),
    "av": (" avp", "wincmd"),
    "av+H": (" avp", "H"),
}
for name in sys.argv[1:] or cases:
    run(name, *cases[name])
