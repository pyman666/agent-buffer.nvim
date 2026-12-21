local M = {}

---Buffer 末尾若干行。终端 Buffer 的末尾就是屏幕上最后画出的内容，与窗口是否显示无关。
---@param bufnr integer
---@param count? integer 缺省 60 行
---@return string[]
function M.tail(bufnr, count)
  local total = vim.api.nvim_buf_line_count(bufnr)
  return vim.api.nvim_buf_get_lines(bufnr, math.max(0, total - (count or 60)), total, false)
end

---当前一屏的行：优先用显示该 Buffer 的窗口高度（inline 模式下更早的输出留在
---回滚区，拿它判断弹窗会把早已关闭的菜单当成还开着）；没有窗口时保守取 24 行，
---缩小历史误匹配的范围。
---@param bufnr integer
---@return string[]
local function screen_lines(bufnr)
  local rows = nil
  local wins = vim.fn.win_findbuf(bufnr)
  if type(wins) == "table" and #wins > 0 then
    local ok, height = pcall(vim.api.nvim_win_get_height, wins[1])
    if ok and type(height) == "number" and height > 0 then
      rows = height
    end
  end
  return M.tail(bufnr, rows or 24)
end

---光标所在行、光标左侧是否出现任一标记（输入框左边框）。
---@param win integer
---@param markers string[]
---@return boolean
function M.cursor_in_input_box(win, markers)
  local cur = vim.api.nvim_win_get_cursor(win)
  local buf = vim.api.nvim_win_get_buf(win)
  local line = vim.api.nvim_buf_get_lines(buf, cur[1] - 1, cur[1], false)[1] or ""
  local left = line:sub(1, cur[2])
  for _, m in ipairs(markers) do
    if left:find(m, 1, true) then
      return true
    end
  end
  return false
end

---末尾最后 5 行非空行压缩空白后，是否包含任一提示（不分大小写、纯文本）。
---弹窗的按键提示在底部，只看底部能避免匹配到历史对话里的同样文字。
---@param lines string[]
---@param hints string[]
---@return boolean
function M.has_hint(lines, hints)
  local tail = {}
  for i = #lines, 1, -1 do
    if lines[i]:find("%S") then
      table.insert(tail, 1, lines[i])
      if #tail >= 5 then
        break
      end
    end
  end
  local text = table.concat(tail, " "):gsub("%s+", " "):lower()
  for _, h in ipairs(hints) do
    if text:find(h:lower(), 1, true) then
      return true
    end
  end
  return false
end

---文本（行间 "\n" 连接、首尾补 "\n"）是否匹配任一 Lua pattern。
---@param lines string[]
---@param patterns string[]
---@return boolean
function M.matches(lines, patterns)
  local text = "\n" .. table.concat(lines, "\n") .. "\n"
  for _, p in ipairs(patterns) do
    if text:find(p) then
      return true
    end
  end
  return false
end

---profile 里的判据可能是单个字符串、字符串表或写错的类型；统一成纯字符串表。
---写错的类型直接忽略：判据只在 <Esc> 和投递消息时调用，不该因此抛错。
---@param v any
---@param validate? boolean 是否按 Lua pattern 校验（dialog_pattern 用）
---@return table|nil
local function strings(v, validate)
  if type(v) == "string" then
    v = { v }
  elseif type(v) ~= "table" then
    return nil
  end
  local out = {}
  for _, item in ipairs(v) do
    if type(item) == "string" and item ~= "" and (not validate or pcall(string.find, "", item)) then
      out[#out + 1] = item
    end
  end
  return #out > 0 and out or nil
end

---该 Buffer 是否显示着弹窗/菜单：按 profile 声明的三类判据判断。
---input_marker 依赖光标位置，只有 Terminal Mode 下才可信，其余情况跳过（宁可不拦，也不误拦）。
---@param bufnr integer
---@param profile table
---@return boolean
function M.in_dialog(bufnr, profile)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false
  end
  local lines = screen_lines(bufnr)
  local hints = strings(profile.dialog_hint)
  if hints and M.has_hint(lines, hints) then
    return true
  end
  local patterns = strings(profile.dialog_pattern, true)
  if patterns and M.matches(lines, patterns) then
    return true
  end
  local markers = strings(profile.input_marker)
  if not markers then
    return false
  end
  -- 只有 Terminal Mode 下光标才反映 Agent 的输入框位置。Buffer 不在当前窗口、或用户在
  -- Normal 模式里滚动过之后，光标是 Neovim 自己的，拿它判断只会误报成弹窗。
  if bufnr ~= vim.api.nvim_get_current_buf() or vim.api.nvim_get_mode().mode ~= "t" then
    return false
  end
  return not M.cursor_in_input_box(vim.api.nvim_get_current_win(), markers)
end

return M
