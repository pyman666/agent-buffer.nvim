-- E1f: 真实插件场景 —— 模拟 Agent 在 Terminal Buffer 里“写盘 + 输出”，
--       on_lines 防抖后 checktime，能否刷新另一个 Window 里可见的文件 Buffer？
-- Run: nvim --headless -u NONE -l experiments/e1f_realistic.lua

local function log(msg)
  print("[E1f] " .. msg)
end

local function trim(s)
  return (s:gsub("%s+$", ""))
end

-- 1) 文件 + 文件 Buffer（放在一个 split 里，保持可见）
local tmpfile = vim.fn.tempname()
vim.fn.writefile({ "original", "line2" }, tmpfile)
vim.cmd.edit(tmpfile)
local filebuf = vim.api.nvim_get_current_buf()
vim.bo[filebuf].autoread = true
vim.bo[filebuf].bufhidden = "hide"

-- 2) 建一个 terminal buffer 并让它与文件 Buffer 各占一个窗口（模拟侧边窗口可见文件）
vim.cmd("split")
local termbuf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_set_current_buf(termbuf)

-- 3) on_lines 防抖 + checktime
local debounce_ms = 60
local timer = nil
local function refresh()
  timer = nil
  vim.cmd.checktime()
  log("  [checktime fired] file buf line1=" .. trim(vim.api.nvim_buf_get_lines(filebuf, 0, 1, false)[1] or ""))
end
local on_lines_count = 0
vim.api.nvim_buf_attach(termbuf, false, {
  on_lines = function(...)
    on_lines_count = on_lines_count + 1
    if timer then pcall(vim.fn.timer_stop, timer) end
    timer = vim.fn.timer_start(debounce_ms, function() refresh() end)
  end,
})

-- 4) Agent 脚本：写盘 -> 输出 -> 停顿 -> 写盘 -> 输出
local job_id = vim.fn.jobstart({ "cmd.exe", "/c",
  ("echo AGENT_V1> \"%s\" & echo wrote v1 & ping -n 2 127.0.0.1 >nul & echo AGENT_V2> \"%s\" & echo wrote v2"):format(tmpfile, tmpfile)
}, { term = true })
log("job_id=" .. tostring(job_id))

-- 5) 轮询观察：等待两轮写盘 + 输出都完成
vim.wait(4000, function()
  local st = vim.fn.jobwait({ job_id }, 0)[1]
  return st ~= -1
end, 50)

local cur = trim(vim.api.nvim_buf_get_lines(filebuf, 0, 1, false)[1] or "")
log("on_lines_count=" .. on_lines_count)
log(("after job exit: disk=%q buf=%q"):format(trim(vim.fn.readfile(tmpfile)[1] or ""), cur))

-- 给 flush 一点时间，再 checktime 一次
vim.wait(800, function() return true end, 50)
vim.cmd.checktime()
vim.wait(300, function() return true end, 20)
local cur2 = trim(vim.api.nvim_buf_get_lines(filebuf, 0, 1, false)[1] or "")
log(("after +flush checktime: disk=%q buf=%q"):format(trim(vim.fn.readfile(tmpfile)[1] or ""), cur2))
log("REFRESH_FINAL=" .. tostring(cur2 == "AGENT_V2"))

vim.cmd("qa!")
