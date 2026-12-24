-- 基础测试（headless）：启动、退出、文件刷新。
--   1. open() 启动 profile，vim.b.agent_buffer.status == "running"
--   2. 隐藏/关闭显示该 Buffer 的窗口后，jobwait == -1（进程仍在运行）
--   3. 进程退出后 Buffer 仍然有效，且 exit_code 已设置
--   4. 磁盘上被外部修改的未修改 Buffer 由 0.13 原生 autoread 自动刷新；已修改 Buffer 不被覆盖
--   5. 无外部插件依赖（仅 require 本插件模块）
-- Run: nvim --headless -u NONE -l tests/smoke.lua

-- 把本仓库加入 rtp，使 require("agent-buffer") 可解析
local repo_root = vim.fn.getcwd()
vim.opt.rtp:prepend(repo_root)
-- -u NONE 不加载 runtime 的 plugin；文件刷新由 0.13 自带的 plugin/autoread.lua 启用。
-- 上游若改名/移除它，这里退化为 SKIP，而不是硬失败。
local autoread_loaded = pcall(vim.cmd, "runtime plugin/autoread.lua") and vim.g.loaded_autoread ~= nil

local failures = {}
local passed = 0
local skipped = 0

local function ok(cond, name)
  if cond then
    passed = passed + 1
    print("[PASS] " .. name)
  else
    table.insert(failures, name)
    print("[FAIL] " .. name)
  end
end

local function finalize()
  if #failures == 0 then
    if skipped > 0 then
      print(("smoke: %d PASSED, %d SKIPPED"):format(passed, skipped))
    else
      print(("smoke: ALL %d PASSED"):format(passed))
    end
    vim.cmd("qa!")
  else
    print(("smoke: %d passed, %d FAILED:"):format(passed, #failures))
    for _, f in ipairs(failures) do
      print("  - " .. f)
    end
    vim.cmd("cq 1")
  end
end

-- 一个「写盘 + 输出 + 稍后退出」的进程，用于同时测生命周期与文件刷新
local target = vim.fn.tempname()
vim.fn.writefile({ "v0" }, target)
local is_win = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
local write_cmd
if is_win then
  write_cmd = { "cmd.exe", "/c", ("echo V_FINAL> \"%s\" & echo agent-ready"):format(target) }
else
  write_cmd = { "sh", "-c", ("echo V_FINAL> \"%s\"; echo agent-ready"):format(target) }
end
-- 短进程，快速退出（覆盖退出语义）
local short_cmd = is_win and { "cmd.exe", "/c", "echo done" } or { "sh", "-c", "echo done" }
-- 中速进程：活过「隐藏窗口」那一步，又能在几秒内退出。
-- 用 echo done 之类秒退的命令做存活断言是竞态：进程可能先于断言退出。
local mid_cmd = is_win and { "cmd.exe", "/c", "ping -n 3 127.0.0.1 >nul" } or { "sh", "-c", "sleep 1.5" }
-- 长进程（覆盖窗口隐藏后仍存活）
local long_cmd = is_win and { "cmd.exe", "/c", "for /l %i in (1,1,30) do @echo tick & ping -n 2 127.0.0.1 >nul" }
  or { "sh", "-c", "for i in $(seq 1 30); do echo tick; sleep 0.4; done" }

local ab = require("agent-buffer")
ab.setup({
  profiles = {
    default = { cmd = short_cmd },
    medium = { cmd = mid_cmd },
    writer = { cmd = write_cmd },
    long = { cmd = long_cmd },
  },
  default_profile = "default",
  auto_insert = false,
})

-- 1) 启动 profile，状态 running
-- 用中速进程：echo done 这类秒退命令做「隐藏后仍存活」的断言是竞态的。
local buf = ab.open("medium")
ok(buf ~= nil, "open() returns a bufnr")
ok(vim.b[buf].agent_buffer and vim.b[buf].agent_buffer.status == "running",
  "vim.b.agent_buffer.status == 'running' after open")
local job_id = vim.b[buf].agent_buffer.job_id
ok(job_id and job_id > 0, "job_id is set and > 0")
local bufname = vim.api.nvim_buf_get_name(buf)
ok(vim.fn.fnamemodify(bufname, ":t") == "medium", "buffer name tail is the profile name (got '" .. bufname .. "')")
local second = ab.new("medium")
local second_name = vim.api.nvim_buf_get_name(second)
ok(vim.fn.fnamemodify(second_name, ":t") == "medium-2", "second buffer of same profile gets -2 suffix (got '" .. second_name .. "')")

-- 2) 隐藏显示该 Buffer 的窗口后，进程仍存活
vim.cmd("enew") -- 切到新 buffer，agent buffer 因 bufhidden=hide 被隐藏
vim.wait(100, function() return true end, 10)
local alive_after_hide = vim.fn.jobwait({ job_id }, 0)[1] == -1
ok(alive_after_hide, "job still alive after hiding its window (bufhidden=hide)")

-- 3) 等待退出：Buffer 仍有效，exit_code 已设置
vim.wait(5000, function()
  return vim.fn.jobwait({ job_id }, 0)[1] ~= -1
end, 50)
ok(vim.api.nvim_buf_is_valid(buf), "buffer still valid after process exit")
ok(vim.b[buf].agent_buffer.status == "exited", "status == 'exited' after exit")
ok(vim.b[buf].agent_buffer.exit_code ~= nil, "exit_code is set after exit")

-- 4) 文件刷新：writer profile 写盘后，可见的未修改文件 Buffer 由原生 autoread 刷新
--    0.13 的 autoread 由系统 filewatcher 驱动，无需 checktime / 防抖。
--    必须是普通文件 Buffer（buftype==""），scratch/nofile 不会被重载。
vim.cmd.edit(target)
local filebuf = vim.api.nvim_get_current_buf()
vim.bo[filebuf].autoread = true
vim.bo[filebuf].bufhidden = "hide"
vim.bo[filebuf].modified = false
-- 让 agent 在另一个窗口里跑
vim.cmd("split")
local agent_buf = ab.open("writer")
ok(agent_buf ~= nil, "writer agent opened")
if autoread_loaded then
  vim.wait(6000, function()
    local line = vim.api.nvim_buf_get_lines(filebuf, 0, 1, false)[1] or ""
    return (line:gsub("%s+$", "")) == "V_FINAL"
  end, 50)
  local refreshed_line = vim.api.nvim_buf_get_lines(filebuf, 0, 1, false)[1]
  refreshed_line = (refreshed_line:gsub("%s+$", "")) -- cmd.exe echo 会带尾随空格/CR
  ok(refreshed_line == "V_FINAL",
    "visible file buffer refreshed by native autoread (got '" .. tostring(refreshed_line) .. "')")
else
  skipped = skipped + 1
  print("[SKIP] file refresh: runtime plugin/autoread.lua not loaded")
end
vim.wait(500, function()
  return vim.fn.jobwait({ vim.b[agent_buf].agent_buffer.job_id }, 0)[1] ~= -1
end, 50)

-- 5) 已修改的 Buffer 不被覆盖
vim.bo[filebuf].modified = true
vim.api.nvim_buf_set_lines(filebuf, 0, 1, false, { "LOCAL" })
vim.cmd.checktime()
vim.wait(200)
local after = vim.api.nvim_buf_get_lines(filebuf, 0, 1, false)[1]
ok(after == "LOCAL", "modified buffer not overwritten by checktime")

finalize()
