-- 文件变更检测（实验 E1/E2 决定，策略 c）：
--   - 终端 on_lines（防抖）→ checktime：覆盖「停留在 Terminal Mode」期间的刷新。
--   - WinEnter/BufEnter/FocusGained/TermLeave（全局，仅在存在 Agent Buffer 时）→ checktime：
--     覆盖离开 Terminal Mode / 重新回到窗口时的刷新。
--   - checktime 只重载「已加载、buftype==""、未被修改」且磁盘上确实变化的 Buffer；
--     已修改的 Buffer 由 Neovim 原生行为保护（绝不覆盖），无需插件判断。
--   - 不使用轮询、不使用文件系统 watcher。
--   - 已知局限（写入 dev-plan/文档）：写盘发生在 checktime 竞态窗口内可能漏一次但会收敛；
--     Agent 写盘后不再输出 → 直到下次 checktime 才刷新。

local M = {}

-- 当前挂载了刷新监听的 Agent Buffer：bufnr -> true。
-- 即使 on_lines attach 失败也置 true，用于保持全局 focus 事件（见 enable）。
local attached = {}
-- 每个 Agent Buffer 的防抖/补检定时器 id：bufnr -> { debounce = id|nil, followup = id|nil }
local timers = {}
-- 全局 focus 事件是否已启用（存在至少一个 Agent Buffer 时）
local focus_events_active = false
local focus_augroup = nil

local debounce_ms = 200
local flush_grace_ms = 600

---checktime。timer 路径（防抖 / 补检）静默：本地 Buffer 已修改而 Agent 又写了盘时，
---每次防抖都会刷一条 W12，甚至触发 hit-enter；focus 路径是用户主动操作，保留原生提示。
---@param silent? boolean
local function do_checktime(silent)
  if silent then
    vim.cmd("silent! checktime")
  else
    vim.cmd.checktime()
  end
end

local function stop_timers(bufnr)
  local t = timers[bufnr]
  if t then
    if t.debounce then
      pcall(vim.fn.timer_stop, t.debounce)
    end
    if t.followup then
      pcall(vim.fn.timer_stop, t.followup)
    end
    timers[bufnr] = nil
  end
end

local function enable_focus_events()
  if focus_events_active then
    return
  end
  focus_events_active = true
  focus_augroup = vim.api.nvim_create_augroup("AgentBufferRefreshFocus", { clear = true })
  vim.api.nvim_create_autocmd({ "WinEnter", "BufEnter", "FocusGained", "TermLeave" }, {
    group = focus_augroup,
    callback = function()
      do_checktime(false)
    end,
  })
end

local function disable_focus_events()
  if not focus_events_active then
    return
  end
  focus_events_active = false
  if focus_augroup then
    pcall(vim.api.nvim_del_augroup_by_id, focus_augroup)
    focus_augroup = nil
  end
end

---为 Agent Buffer 启用文件刷新监听。
---@param bufnr integer
---@param opts? { debounce_ms?: integer; flush_grace_ms?: integer }
function M.enable(bufnr, opts)
  opts = opts or {}
  local db = opts.debounce_ms or debounce_ms
  local grace = opts.flush_grace_ms or flush_grace_ms

  if not attached[bufnr] then
    attached[bufnr] = true
    local t = {}
    timers[bufnr] = t

    local ok, result = pcall(vim.api.nvim_buf_attach, bufnr, false, {
      on_lines = function()
        -- Lua buffer callbacks detach by returning true, even if a new listener has since attached.
        if timers[bufnr] ~= t then
          return true
        end
        if t.debounce then
          pcall(vim.fn.timer_stop, t.debounce)
        end
        t.debounce = vim.fn.timer_start(db, function()
          if timers[bufnr] ~= t then
            return
          end
          t.debounce = nil
          do_checktime(true)
          if timers[bufnr] ~= t then
            return
          end
          -- E1：一次 checktime 可能赶在 OS flush/mtime 更新之前而漏检；
          --     安排一次 follow-up 补检，让「写一次后停顿」也能收敛。
          if t.followup then
            pcall(vim.fn.timer_stop, t.followup)
          end
          t.followup = vim.fn.timer_start(grace, function()
            if timers[bufnr] ~= t then
              return
            end
            t.followup = nil
            do_checktime(true)
          end)
        end)
      end,
    })
    if not ok or not result then
      vim.notify(
        ("agent-buffer: failed to attach refresh on_lines to buffer %d: %s")
          :format(bufnr, ok and "buffer is not loaded" or tostring(result)),
        vim.log.levels.WARN
      )
    end
  end

  enable_focus_events()
end

---禁用（Buffer 退出/被删除/wipe 时）。停止定时器；仍加载的 Buffer 在下次回调时解除监听。
---@param bufnr integer
function M.disable(bufnr)
  if attached[bufnr] then
    attached[bufnr] = nil
    stop_timers(bufnr)
  end
end

---当前是否有 Agent Buffer 存活（供外部判断是否还有全局监听需要）。
---@return boolean
function M.has_active()
  return next(attached) ~= nil
end

---当最后一个 Agent Buffer 被删除时，关闭全局 focus 事件。
function M.maybe_shutdown()
  if not M.has_active() then
    disable_focus_events()
  end
end

return M
