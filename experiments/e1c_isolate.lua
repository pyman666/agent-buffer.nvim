-- E1c: 复刻 E1 的完整流程，定位 checktime 为什么没有刷新。
-- 对比：write 由 terminal job 完成 vs system；以及 checktime 时 filebuf 是当前还是隐藏。
-- Run: nvim --headless -u NONE -l experiments/e1c_isolate.lua

local function log(msg)
  print("[E1c] " .. msg)
end

local is_win = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
local function trim(s)
  return (s:gsub("%s+$", ""))
end

local tmpfile = vim.fn.tempname()
vim.fn.writefile({ "line1", "line2" }, tmpfile)
vim.cmd.edit(tmpfile)
local filebuf = vim.api.nvim_get_current_buf()
vim.bo[filebuf].autoread = true
vim.bo[filebuf].bufhidden = "hide"

local mtime_before = vim.fn.getftime(tmpfile)

-- terminal job writes the file (exactly like E1)
local termbuf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_set_current_buf(termbuf)
local job_id = vim.fn.jobstart({ "cmd.exe", "/c", "echo modified> \"" .. tmpfile .. "\" & echo out" }, { term = true })
vim.wait(5000, function() return vim.fn.jobwait({ job_id }, 0)[1] ~= -1 end, 50)

local mtime_after = vim.fn.getftime(tmpfile)
log(("mtime before=%s after=%s changed=%s"):format(tostring(mtime_before), tostring(mtime_after), tostring(mtime_before ~= mtime_after)))
log(("filebuf hidden? current_buf=%d filebuf=%d"):format(vim.api.nvim_get_current_buf(), filebuf))

-- checktime while hidden (E1 original)
vim.cmd.checktime()
vim.wait(200, function() return true end, 20)
local b1 = trim(vim.api.nvim_buf_get_lines(filebuf, 0, 1, false)[1] or "")
log(("hidden: checktime -> buf=%q (disk=%q) refreshed=%s"):format(b1, trim(vim.fn.readfile(tmpfile)[1] or ""), tostring(b1 == "modified")))

-- now make filebuf current, checktime again
vim.cmd("buffer " .. filebuf)
vim.cmd.checktime()
vim.wait(200, function() return true end, 20)
local b2 = trim(vim.api.nvim_buf_get_lines(filebuf, 0, 1, false)[1] or "")
log(("current: checktime -> buf=%q refreshed=%s"):format(b2, tostring(b2 == "modified")))

vim.cmd("qa!")
