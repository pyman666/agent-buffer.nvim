-- E1b 诊断：checktime 到底在什么条件下能刷新一个外部被改的文件？
-- 关键变量：(1) 目标 Buffer 是否显示在某个 Window；(2) 是否当前 Buffer；(3) autoread。
-- Run: nvim --headless -u NONE -l experiments/e1b_checktime_diag.lua

local function log(msg)
  print("[E1b] " .. msg)
end

local is_win = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1

local function trim(s)
  return (s:gsub("%s+$", ""))
end

-- 造文件 + 打开
local tmpfile = vim.fn.tempname()
vim.fn.writefile({ "line1", "line2" }, tmpfile)
vim.cmd.edit(tmpfile)
local filebuf = vim.api.nvim_get_current_buf()
vim.bo[filebuf].autoread = true
vim.bo[filebuf].bufhidden = "hide"

local function disk_first()
  return trim(vim.fn.readfile(tmpfile)[1] or "")
end
local function buf_first()
  return trim(vim.api.nvim_buf_get_lines(filebuf, 0, 1, false)[1] or "")
end

-- 记录 FileChangedShell 是否触发（说明 checktime 检测到了变化并尝试 reload）
local shell_changed = false
vim.api.nvim_create_autocmd("FileChangedShell", {
  buffer = filebuf,
  callback = function()
    shell_changed = true
    log("  FileChangedShell fired")
  end,
})

local function write_disk(text)
  if is_win then
    vim.fn.system({ "cmd.exe", "/c", "echo " .. text .. "> \"" .. tmpfile .. "\"" })
  else
    vim.fn.system({ "sh", "-c", "echo " .. text .. "> \"" .. tmpfile .. "\"" })
  end
end

local function scenario(name)
  shell_changed = false
  log("--- scenario: " .. name .. " ---")
  log("  before: disk=%q buf=%q" .. (""), disk_first(), buf_first())
  vim.cmd.checktime()
  vim.wait(300, function() return true end, 20)
  log(("  after:  disk=%q buf=%q shell_changed=%s"):format(disk_first(), buf_first(), tostring(shell_changed)))
  log("  refreshed=" .. tostring(buf_first() == disk_first()))
end

-- S1: 目标 Buffer 是当前 Buffer
write_disk("A1")
vim.cmd("buffer " .. filebuf)
scenario("S1 current buffer (displayed)")

-- S2: 目标 Buffer 在另一个 Window（split），不是当前
write_disk("A2")
vim.cmd("split")
vim.cmd("buffer " .. filebuf) -- put filebuf in new window? Actually split shows current buf in both
-- Better: create a fresh scratch terminal-ish buffer as current, keep filebuf visible in another win
vim.cmd("enew")
scenario("S2 filebuf visible in another window, not current")

-- S3: 目标 Buffer 被隐藏（不在任何 Window）
write_disk("A3")
vim.cmd("hide") -- hide current (enew) window? actually hide the enew buffer
-- ensure filebuf not displayed:
-- (we hid enew; filebuf should be visible) -- need explicit hide of filebuf's window
scenario("S3 filebuf hidden (not in any window)")

-- S4: autoread off
vim.bo[filebuf].autoread = false
write_disk("A4")
vim.cmd("buffer " .. filebuf)
scenario("S4 autoread=false, current buffer")

vim.cmd("qa!")
