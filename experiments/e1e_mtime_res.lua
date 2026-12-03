-- E1e: 测量 getftime 的 mtime 分辨率，验证 checktime 是否会被“同秒写盘”骗过。
-- Run: nvim --headless -u NONE -l experiments/e1e_mtime_res.lua

local function log(msg)
  print("[E1e] " .. msg)
end

local function write_disk(path, text)
  vim.fn.system({ "cmd.exe", "/c", "echo " .. text .. "> \"" .. path .. "\"" })
end

-- 在 temp 目录
local tmpfile = vim.fn.tempname()
vim.fn.writefile({ "x" }, tmpfile)
write_disk(tmpfile, "1")
local t1 = vim.fn.getftime(tmpfile)
vim.wait(1100, function() return true end, 50)
write_disk(tmpfile, "2")
local t2 = vim.fn.getftime(tmpfile)
vim.wait(1100, function() return true end, 50)
write_disk(tmpfile, "3")
local t3 = vim.fn.getftime(tmpfile)
log(("temp dir: writes at 0s,1.1s,2.2s -> mtime %d %d %d  (d12=%d d23=%d)"):format(t1, t2, t3, t2 - t1, t3 - t2))

-- 在当前工作目录（普通目录）
local cwd = vim.fn.getcwd()
local localfile = cwd .. "/e1e_mtime_tmp.txt"
vim.fn.writefile({ "x" }, localfile)
write_disk(localfile, "1")
local l1 = vim.fn.getftime(localfile)
vim.wait(1100, function() return true end, 50)
write_disk(localfile, "2")
local l2 = vim.fn.getftime(localfile)
vim.wait(1100, function() return true end, 50)
write_disk(localfile, "3")
local l3 = vim.fn.getftime(localfile)
log(("cwd dir: writes at 0s,1.1s,2.2s -> mtime %d %d %d  (d12=%d d23=%d)"):format(l1, l2, l3, l2 - l1, l3 - l2))
vim.fn.delete(localfile)

vim.cmd("qa!")
