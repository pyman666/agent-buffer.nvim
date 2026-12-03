-- E1d: 验证 checktime 依赖 mtime（秒级）。若写盘发生在与 Buffer 加载同一秒，checktime 是否漏检？
-- A) 延迟 1.2s 后写盘（mtime 必变），checktime while hidden -> 应刷新
-- B) 立即写盘（同秒，mtime 不变），checktime while hidden -> 预期漏检
-- C) 同秒写盘，但通过 `buffer filebuf`(BufEnter) 触发 autoread -> 是否刷新？
-- Run: nvim --headless -u NONE -l experiments/e1d_mtime.lua

local function log(msg)
  print("[E1d] " .. msg)
end

local function trim(s)
  return (s:gsub("%s+$", ""))
end

local tmpfile = vim.fn.tempname()
vim.fn.writefile({ "line1", "line2" }, tmpfile)
vim.cmd.edit(tmpfile)
local filebuf = vim.api.nvim_get_current_buf()
vim.bo[filebuf].autoread = true
vim.bo[filebuf].bufhidden = "hide"

local function write_disk(text)
  vim.fn.system({ "cmd.exe", "/c", "echo " .. text .. "> \"" .. tmpfile .. "\"" })
end
local function buf_first()
  return trim(vim.api.nvim_buf_get_lines(filebuf, 0, 1, false)[1] or "")
end

-- --- A: 延迟写盘，mtime 变化，checktime while hidden ---
write_disk("A_old") -- 先写一次让 mtime 前进，再读取
vim.cmd("buffer " .. filebuf)
vim.wait(1200, function() return true end, 50) -- 跨过秒边界
local mt0 = vim.fn.getftime(tmpfile)
write_disk("A_new")
vim.wait(50, function() return true end, 10)
vim.cmd("enew") -- hide filebuf
local mt1 = vim.fn.getftime(tmpfile)
vim.cmd.checktime()
vim.wait(200, function() return true end, 20)
log(("A delayed-write: mtime %d->%d changed=%s, hidden checktime -> buf=%q refreshed=%s"):format(
  mt0, mt1, tostring(mt0 ~= mt1), buf_first(), tostring(buf_first() == "A_new")))

-- --- B: 同秒写盘，mtime 不变，checktime while hidden ---
write_disk("B_old")
vim.cmd("buffer " .. filebuf)
vim.wait(1200, function() return true end, 50) -- 确保到新的秒
vim.bo[filebuf].modified = false
local mb0 = vim.fn.getftime(tmpfile)
write_disk("B_new") -- 同一秒内写
local mb1 = vim.fn.getftime(tmpfile)
vim.cmd("enew") -- hide
vim.cmd.checktime()
vim.wait(200, function() return true end, 20)
log(("B same-second-write: mtime %d->%d changed=%s, hidden checktime -> buf=%q refreshed=%s"):format(
  mb0, mb1, tostring(mb0 ~= mb1), buf_first(), tostring(buf_first() == "B_new")))

-- --- C: 同秒写盘，BufEnter 触发 autoread ---
vim.cmd("buffer " .. filebuf) -- BufEnter with autoread
vim.wait(300, function() return true end, 20)
log(("C same-second-write + BufEnter: buf=%q refreshed=%s"):format(buf_first(), tostring(buf_first() == "B_new")))

vim.cmd("qa!")
