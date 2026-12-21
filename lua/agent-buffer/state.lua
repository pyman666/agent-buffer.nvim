local M = {}

-- bufnr -> { job_id, token, profile, status, exit_code, cwd, started_at }
M.buffers = {}

-- 最近一次聚焦过的 Agent Buffer。发送目标优先用它（「最近在用的」）：started_at
-- 只能说明「最近启动的」，同时跑两个 Agent 时两者常常不是同一个 Buffer。
local last_focused
-- 按 profile 分开记：两个同 profile 会话之间切到别的 Agent 后，按名称发送仍应发给
-- 该 profile 最近聚焦的那个，而不是最近启动的。
local last_focused_by_profile = {}

---记录「最近聚焦的 Agent Buffer」（BufEnter / WinEnter / 开新 Agent 时调用）。
---@param bufnr integer
function M.focus(bufnr)
  last_focused = bufnr
  local meta = M.buffers[bufnr]
  if meta and meta.profile then
    last_focused_by_profile[meta.profile] = bufnr
  end
end

---最近聚焦过的 Agent Buffer（可能已失效或已退出，调用方自行校验）。
---@param profile? string 给了就只在该 profile 内找
---@return integer|nil
function M.last_focused(profile)
  if profile == nil then
    return last_focused
  end
  return last_focused_by_profile[profile]
end

function M.set(bufnr, data)
  M.buffers[bufnr] = vim.tbl_extend("force", M.buffers[bufnr] or {}, data or {})
end

function M.get(bufnr)
  return M.buffers[bufnr]
end

function M.del(bufnr)
  M.buffers[bufnr] = nil
end

---清理某个 Buffer 的元数据与 `vim.b` 变量（Buffer 失效/删除时调用）。
---@param bufnr integer
function M.clear(bufnr)
  M.del(bufnr)
  M.forget(bufnr)
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.b[bufnr].agent_buffer = nil
  end
end

---从「最近聚焦」记录里摘掉一个 Buffer。
---@param bufnr integer
function M.forget(bufnr)
  if last_focused == bufnr then
    last_focused = nil
  end
  for profile, focused in pairs(last_focused_by_profile) do
    if focused == bufnr then
      last_focused_by_profile[profile] = nil
    end
  end
end

---Buffer 已失效时，删除残留状态表项。
function M.prune()
  for bufnr in pairs(M.buffers) do
    if not vim.api.nvim_buf_is_valid(bufnr) then
      M.buffers[bufnr] = nil
      M.forget(bufnr)
    end
  end
end

function M.find_latest_alive(profile)
  local latest_bufnr = nil
  local latest_time = -1
  for bufnr, info in pairs(M.buffers) do
    if info.profile == profile and vim.api.nvim_buf_is_valid(bufnr) then
      if info.status == "running" then
        local t = info.started_at or 0
        if t >= latest_time then
          latest_time = t
          latest_bufnr = bufnr
        end
      end
    end
  end
  return latest_bufnr
end

---最近一个仍存活（运行中）的 Agent Buffer，不限 profile。
---@return integer|nil
function M.find_latest_alive_any()
  local latest_bufnr = nil
  local latest_time = -1
  for bufnr, info in pairs(M.buffers) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      if info.status == "running" then
        local t = info.started_at or 0
        if t >= latest_time then
          latest_time = t
          latest_bufnr = bufnr
        end
      end
    end
  end
  return latest_bufnr
end

return M