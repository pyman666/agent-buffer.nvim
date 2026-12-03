-- E2: 对比三种触发策略在「用户停留在 Terminal Mode」时，侧边窗口可见文件的刷新滞后：
--   (a) 仅 WinEnter/BufEnter/FocusGained/TermLeave
--   (b) 仅终端 on_lines（防抖 + checktime）
--   (c) 两者结合
-- 度量：Agent 分 3 轮「写盘 + 输出」，每轮输出后稍等，记录可见文件 Buffer 是否已反映最新内容。
-- Run: nvim --headless -u NONE -l experiments/e2_triggers.lua

local function log(msg)
  print("[E2] " .. msg)
end

local function trim(s)
  return (s:gsub("%s+$", ""))
end

local debounce_ms = 120
local flush_ms = 700 -- 给 OS flush + 一次补充 checktime 的机会
local rounds = 3

local function cleanup_all()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if win ~= vim.api.nvim_get_current_win() then
      pcall(vim.api.nvim_win_close, win, false)
    end
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
end

-- 每个策略跑一次完整场景，返回 reflected 版本号（0..rounds）
local function run_scenario(strategy)
  cleanup_all()
  local tmpfile = vim.fn.tempname()
  vim.fn.writefile({ "v0" }, tmpfile)
  vim.cmd.edit(tmpfile)
  local filebuf = vim.api.nvim_get_current_buf()
  vim.bo[filebuf].autoread = true
  vim.bo[filebuf].bufhidden = "hide"

  vim.cmd("split")
  local termbuf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_set_current_buf(termbuf) -- 之后一直停留在 terminal 窗口（模拟 Terminal Mode）

  local timer = nil
  local refresh_count = 0
  local function refresh()
    timer = nil
    vim.cmd.checktime()
    refresh_count = refresh_count + 1
  end

  if strategy == "b" or strategy == "c" then
    vim.api.nvim_buf_attach(termbuf, false, {
      on_lines = function(...)
        if timer then pcall(vim.fn.timer_stop, timer) end
        timer = vim.fn.timer_start(debounce_ms, function() refresh() end)
      end,
    })
  end
  if strategy == "a" or strategy == "c" then
    local group = vim.api.nvim_create_augroup("E2_" .. strategy, { clear = true })
    vim.api.nvim_create_autocmd({ "WinEnter", "BufEnter", "FocusGained", "TermLeave" }, {
      group = group,
      callback = function() refresh() end,
    })
  end

  local parts = {}
  for i = 1, rounds do
    table.insert(parts, ("echo v%d> \"%s\" & echo wrote v%d"):format(i, tmpfile, i))
    if i < rounds then
      table.insert(parts, "ping -n 2 127.0.0.1 >nul") -- ~1s
    end
  end
  local job_id = vim.fn.jobstart({ "cmd.exe", "/c", table.concat(parts, " & ") }, { term = true })
  vim.wait(6000, function()
    return vim.fn.jobwait({ job_id }, 0)[1] ~= -1
  end, 50)

  -- 等 flush，再补一次 checktime（仅对启用 checktime 的策略）
  vim.wait(flush_ms, function() return true end, 50)
  if strategy ~= "a" then
    vim.cmd.checktime()
    vim.wait(200, function() return true end, 20)
  end
  local cur = trim(vim.api.nvim_buf_get_lines(filebuf, 0, 1, false)[1] or "")
  local disk = trim(vim.fn.readfile(tmpfile)[1] or "")
  local reflected = (cur == "v3") and 3 or (cur == "v2") and 2 or (cur == "v1") and 1 or 0
  log(("  strategy=%s refresh_calls=%d disk=%q buf=%q reflected=%d/%d"):format(strategy, refresh_count, disk, cur, reflected, rounds))
  return reflected
end

for _, s in ipairs({ "a", "b", "c" }) do
  log(("--- strategy (%s) ---"):format(s))
  run_scenario(s)
end

log("E2 done")
vim.cmd("qa!")
