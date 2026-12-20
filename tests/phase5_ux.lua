-- Phase 5 UX 行为测试（headless，自断言）。
-- 覆盖：close_on_exit（Agent 正常退出关闭 Buffer/窗口）、open_current_file（vsplit + 发送上下文）、
--       光标定位到底部（auto_insert 时）。
-- Run: nvim --headless -u NONE -l tests/phase5_ux.lua

local repo_root = vim.fn.getcwd()
vim.opt.rtp:prepend(repo_root)

local failures = {}
local passed = 0
local function ok(cond, name)
  if cond then
    passed = passed + 1
    print("[PASS] " .. name)
  else
    table.insert(failures, name)
    print("[FAIL] " .. name)
  end
end

local is_win = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
local short_cmd = is_win and { "cmd.exe", "/c", "echo done" } or { "sh", "-c", "echo done" }
local long_cmd = is_win and { "cmd.exe", "/c", "for /l %i in (1,1,60) do @echo tick & ping -n 2 127.0.0.1 >nul" }
  or { "sh", "-c", "for i in $(seq 1 60); do echo tick; sleep 0.4; done" }

local ab = require("agent-buffer")

-- 1) close_on_exit = true：正常退出后 Buffer 被删除
ab.setup({ profiles = { s = { cmd = short_cmd } }, default_profile = "s", close_on_exit = true, auto_insert = false })
local buf1 = ab.open("s")
local jid1 = vim.b[buf1].agent_buffer.job_id
vim.wait(5000, function() return vim.fn.jobwait({ jid1 }, 0)[1] ~= -1 end, 50)
local closed = vim.wait(2000, function() return not vim.api.nvim_buf_is_valid(buf1) end, 50)
ok(closed, "close_on_exit: buffer deleted after clean exit")

-- 2) close_on_exit = false（默认）：正常退出后 Buffer 保留
ab.setup({ profiles = { s = { cmd = short_cmd } }, default_profile = "s", close_on_exit = false, auto_insert = false })
local buf2 = ab.open("s")
local jid2 = vim.b[buf2].agent_buffer.job_id
vim.wait(5000, function() return vim.fn.jobwait({ jid2 }, 0)[1] ~= -1 end, 50)
vim.wait(500)
ok(vim.api.nvim_buf_is_valid(buf2), "default (close_on_exit=false): buffer kept after exit")
ok(vim.b[buf2].agent_buffer and vim.b[buf2].agent_buffer.status == "exited", "default: status recorded as exited")

-- 3) open_current_file：vsplit 打开 Agent，返回 bufnr，Agent 运行
local filebuf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_name(filebuf, "testfile.lua")
vim.api.nvim_buf_set_lines(filebuf, 0, -1, false, { "line1", "line2", "line3" })
vim.api.nvim_set_current_buf(filebuf)
vim.api.nvim_win_set_cursor(0, { 2, 0 })
ab.setup({ profiles = { s = { cmd = long_cmd } }, default_profile = "s", auto_insert = false })
local wins_before = #vim.api.nvim_list_wins()
local abuf = ab.open_current_file()
ok(abuf ~= nil, "open_current_file returns a bufnr")
ok(#vim.api.nvim_list_wins() == wins_before + 1, "open_current_file created a vertical split")
ok(vim.b[abuf].agent_buffer and vim.b[abuf].agent_buffer.status == "running", "open_current_file agent running")

-- 4) auto_insert=true：打开不报错且 Buffer 有效/运行。
--    注：startinsert 在 headless 下是 no-op（模式不切换，见 e6_result），
--        Terminal Mode 的实际切换是交互式行为（TUI Agent 会把光标放到输入框）。
vim.cmd("enew")
vim.api.nvim_set_current_buf(abuf)
ab.setup({ profiles = { s = { cmd = long_cmd } }, default_profile = "s", auto_insert = true })
local buf4 = ab.open("s")
ok(vim.api.nvim_buf_is_valid(buf4), "auto_insert: buffer valid after open")
ok(vim.b[buf4].agent_buffer and vim.b[buf4].agent_buffer.status == "running", "auto_insert: agent running")

-- Agent windows disable sidescrolloff to avoid horizontal scrolling when leaving Terminal Mode,
-- then restore the window's original value when showing a non-agent buffer.
vim.cmd("enew")
local normal_buf = vim.api.nvim_get_current_buf()
vim.wo.sidescrolloff = 8
ab.setup({ profiles = { scroll = { cmd = long_cmd } }, default_profile = "scroll", auto_insert = false })
local scroll_agent = ab.new("scroll")
local source_win = vim.api.nvim_get_current_win()
ok(vim.wo.sidescrolloff == 0, "agent window sets sidescrolloff to zero")
vim.cmd("enew")
ok(vim.wo.sidescrolloff == 8, "leaving agent buffer restores sidescrolloff")
local reopened_agent = ab.open("scroll")
ok(reopened_agent == scroll_agent and vim.wo.sidescrolloff == 0, "reopening agent buffer reapplies sidescrolloff")

vim.cmd("split")
local split_win = vim.api.nvim_get_current_win()
ok(vim.wo.sidescrolloff == 0, "split agent window disables sidescrolloff")
vim.cmd("enew")
ok(vim.wo.sidescrolloff == 8, "split window restores inherited sidescrolloff on normal buffer")
vim.api.nvim_win_close(split_win, true)
vim.api.nvim_set_current_win(source_win)
vim.api.nvim_win_set_buf(source_win, normal_buf)
ok(vim.wo.sidescrolloff == 8, "original normal window keeps its sidescrolloff")

-- Switching back into an agent buffer (e.g. bufferline H) shows its live bottom, not a stale view.
vim.api.nvim_set_current_buf(scroll_agent)
vim.wait(3000, function() return vim.api.nvim_buf_line_count(scroll_agent) > vim.api.nvim_win_get_height(0) + 5 end, 50)
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vim.cmd("normal! zt")
vim.api.nvim_set_current_buf(normal_buf)
vim.api.nvim_set_current_buf(scroll_agent)
vim.wait(200, function() return false end, 20)
local last = vim.api.nvim_buf_line_count(scroll_agent)
local view = vim.fn.winsaveview()
ok(view.lnum == last and view.col == 0 and view.leftcol == 0
    and view.topline == math.max(1, last - vim.api.nvim_win_get_height(0) + 1),
  ("re-displayed agent buffer jumps to its bottom (lnum %d/%d top %d left %d)"):format(view.lnum, last, view.topline, view.leftcol))

-- A failed launch must leave the original editor layout and buffers intact.
local missing = vim.fn.tempname()
ab.setup({ profiles = { bad_cmd = { cmd = { missing } }, bad_cwd = { cmd = long_cmd, cwd = missing } } })
vim.api.nvim_set_current_buf(filebuf)
local original_win = vim.api.nvim_get_current_win()
local wins, tabs = #vim.api.nvim_list_wins(), #vim.api.nvim_list_tabpages()
local buffers = vim.api.nvim_list_bufs()
local original_notify = vim.notify
local notice
vim.notify = function(msg, level)
  notice = { msg, level }
end
for _, case in ipairs({
  { "bad_cmd", {}, "current window", "command is not runnable" },
  { "bad_cmd", { vertical = true }, "split", "command is not runnable" },
  { "bad_cwd", { tab = 0 }, "tab", "E475" },
}) do
  local profile, smods, where, expected = unpack(case)
  notice = nil
  local called, result = pcall(ab.open, profile, { smods = smods })
  ok(called and result == nil and notice and notice[2] == vim.log.levels.ERROR
      and notice[1]:find(profile, 1, true) and notice[1]:find(expected, 1, true),
    "failed launch in " .. where .. " returns nil and reports the error")
  ok(vim.api.nvim_get_current_win() == original_win and vim.api.nvim_get_current_buf() == filebuf
      and #vim.api.nvim_list_wins() == wins and #vim.api.nvim_list_tabpages() == tabs
      and vim.deep_equal(vim.api.nvim_list_bufs(), buffers),
    "failed launch in " .. where .. " restores the previous window and leaves no new buffers")
end
vim.notify = original_notify

if #failures == 0 then
  print(("Phase 5 UX: ALL %d PASSED"):format(passed))
  vim.cmd("qa!")
else
  print(("Phase 5 UX: %d passed, %d FAILED:"):format(passed, #failures))
  for _, f in ipairs(failures) do
    print("  - " .. f)
  end
  vim.cmd("cq 1")
end
