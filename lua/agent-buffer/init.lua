local config = require("agent-buffer.config")
local state = require("agent-buffer.state")
local refresh = require("agent-buffer.refresh")

local M = {}

local cleanup_wired = false
local window_options_wired = false
local saved_sidescrolloff_var = "agent_buffer_saved_sidescrolloff"

local function sync_sidescrolloff(win, baseline)
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  local is_agent = state.get(vim.api.nvim_win_get_buf(win)) ~= nil
  local has_saved, saved = pcall(vim.api.nvim_win_get_var, win, saved_sidescrolloff_var)
  if is_agent then
    if not has_saved then
      local value = baseline
      if value == nil then
        value = vim.wo[win].sidescrolloff
        local previous = vim.fn.win_getid(vim.fn.winnr("#"))
        if previous ~= 0 and previous ~= win then
          local ok, inherited = pcall(vim.api.nvim_win_get_var, previous, saved_sidescrolloff_var)
          if ok and value == 0 then
            value = inherited
          end
        end
      end
      vim.api.nvim_win_set_var(win, saved_sidescrolloff_var, value)
    end
    vim.wo[win].sidescrolloff = 0
  elseif has_saved then
    vim.wo[win].sidescrolloff = saved
    pcall(vim.api.nvim_win_del_var, win, saved_sidescrolloff_var)
  end
end

local function wire_window_options()
  if window_options_wired then
    return
  end
  window_options_wired = true
  local group = vim.api.nvim_create_augroup("agent_buffer_window_options", { clear = true })
  vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter", "TermEnter", "TermLeave" }, {
    group = group,
    callback = function()
      sync_sidescrolloff(vim.api.nvim_get_current_win())
    end,
    desc = "Keep agent terminal cursor visible without changing other buffers",
  })
  -- 切 buffer（如 bufferline 的 H/L）把 Agent 重新显示到某窗口时，Neovim 会恢复该窗口对此 buffer
  -- 的旧光标/视图；终端尺寸若期间变化（如 bufferline 出现使窗口变矮），视图会停在顶部、光标卡在旧位置、
  -- 并横向偏移。这里统一贴到终端底部（同 Terminal 的 tail 视图），输入框始终可见。
  -- 只挂 BufWinEnter：单纯在窗口间切换（<C-w>）不触发，Normal 模式下的阅读位置不受影响。
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    callback = function(ev)
      if not state.get(ev.buf) then
        return
      end
      vim.schedule(function()
        local win = vim.api.nvim_get_current_win()
        if vim.api.nvim_win_get_buf(win) ~= ev.buf or vim.api.nvim_get_mode().mode == "t" then
          return
        end
        vim.api.nvim_win_call(win, function()
          vim.api.nvim_win_set_cursor(win, { vim.api.nvim_buf_line_count(ev.buf), 0 })
          vim.cmd("normal! zb")
          vim.fn.winrestview({ leftcol = 0 })
        end)
      end)
    end,
    desc = "Show the live bottom of an agent terminal when it is displayed again",
  })
end

local function notify(msg, level)
  vim.notify("agent-buffer: " .. msg, level or vim.log.levels.INFO)
end

local function set_buffer_meta(bufnr, meta)
  vim.b[bufnr].agent_buffer = meta
  state.set(bufnr, meta)
end

-- 进程退出后的统一处理（无论正常退出还是被强杀）。
local function on_job_exit(bufnr, profile_name, code)
  -- 最后一次补检：捕获 Agent 结束前/退出瞬间的写盘（进程退出即已 flush）。
  pcall(vim.cmd.checktime)
  refresh.disable(bufnr)

  if vim.api.nvim_buf_is_valid(bufnr) then
    local meta = vim.tbl_extend("force", state.get(bufnr) or {}, {
      status = "exited",
      exit_code = code,
    })
    set_buffer_meta(bufnr, meta)
    vim.api.nvim_exec_autocmds("User", {
      pattern = "AgentBufferExit",
      data = { bufnr = bufnr, profile = profile_name, exit_code = code },
    })

    -- 正常退出（如 pi 的 /q，exit_code == 0）且开启 close_on_exit：关闭窗口 + 删除 Buffer。
    if config.options.close_on_exit and code == 0 then
      vim.schedule(function()
        if not vim.api.nvim_buf_is_valid(bufnr) then
          return
        end
        for _, win in ipairs(vim.api.nvim_list_wins()) do
          if vim.api.nvim_win_get_buf(win) == bufnr and #vim.api.nvim_list_wins() > 1 then
            pcall(vim.api.nvim_win_close, win, false)
          end
        end
        pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
        state.clear(bufnr)
        refresh.maybe_shutdown()
      end)
    end
  else
    -- Buffer 已被删除/wipe（E4：bdelete!/bwipeout! 会杀死进程并先删 Buffer）
    state.clear(bufnr)
  end
  refresh.maybe_shutdown()
end

local function agent_buffer_name(profile_name)
  local used = {}
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    used[vim.api.nvim_buf_get_name(b)] = true
  end
  local base = "term://agent-buffer/" .. profile_name
  local name, n = base, 1
  while used[name] do
    n = n + 1
    name = ("%s-%d"):format(base, n)
  end
  return name
end

local function start_job_in_buffer(bufnr, profile_name)
  local opts = config.options
  local profile = opts.profiles[profile_name]
  if not profile or not profile.cmd or #profile.cmd == 0 then
    return nil, ("profile '%s' is not configured with a valid cmd"):format(tostring(profile_name))
  end

  local cwd = profile.cwd or vim.fn.getcwd()
  local ok, job_id = pcall(vim.fn.jobstart, profile.cmd, {
    term = true,
    cwd = cwd,
    env = profile.env,
    clear_env = profile.clear_env,
    on_exit = function(_, code, _)
      on_job_exit(bufnr, profile_name, code)
    end,
  })

  if not ok or job_id <= 0 then
    local reason = ok and ("jobstart returned " .. job_id) or tostring(job_id)
    return nil, ("failed to start profile '%s': %s"):format(profile_name, reason)
  end

  local meta = {
    profile = profile_name,
    job_id = job_id,
    status = "running",
    exit_code = nil,
    cwd = cwd,
    started_at = vim.uv and vim.uv.now() or (os.time() * 1000),
  }
  set_buffer_meta(bufnr, meta)

  -- 便于辨认的 Buffer 名称（保持 buftype=terminal；改名不影响终端 job / TermClose）。
  -- tabline 只显示最后一段，所以末段用 profile 名；同名 Buffer 已存在时依次用 -2、-3…
  pcall(vim.api.nvim_buf_set_name, bufnr, agent_buffer_name(profile_name))

  refresh.enable(bufnr, {
    debounce_ms = config.options.refresh_debounce_ms,
    flush_grace_ms = config.options.refresh_flush_grace_ms,
  })

  vim.api.nvim_exec_autocmds("User", {
    pattern = "AgentBufferOpen",
    data = { bufnr = bufnr, profile = profile_name, job_id = job_id, cwd = cwd },
  })

  return job_id
end

-- 注册一次性的 Buffer 清理自动命令（删除/wipe Agent Buffer 时清状态与监听）。
local function ensure_cleanup_wired()
  if cleanup_wired then
    return
  end
  cleanup_wired = true
  vim.api.nvim_create_autocmd({ "BufWipeout", "BufDelete" }, {
    callback = function(ev)
      local bufnr = ev.buf
      if state.get(bufnr) then
        refresh.disable(bufnr)
        state.clear(bufnr)
        refresh.maybe_shutdown()
      end
    end,
  })
end

-- 删除 tabnew 留下的空 [No Name] 占位 buffer（避免 :ls / tabline 里多出无名空 buffer）。
-- 仅当它确实是「无名、未修改、普通 buftype、且不再显示在任何窗口」时才删。
local function delete_placeholder(bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  if vim.api.nvim_buf_get_name(bufnr) ~= "" then
    return
  end
  if vim.bo[bufnr].modified or vim.bo[bufnr].buftype ~= "" then
    return
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == bufnr then
      return -- 仍显示在某个窗口，不删
    end
  end
  pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
end

-- 按命令 modifier 创建承载窗口（:vertical/:horizontal/:tab，支持 topleft/botright/aboveleft/belowright）。
-- smods 结构（实测）：tab=-1 表示无 :tab（>=0 才是有），vertical/horizontal 为布尔方向，
-- split 存的是位置 modifier 字符串（"topleft"/"botright"/"aboveleft"/"belowright"），无则为 ""。
-- 返回 tabnew 可能留下的空占位 buffer（供调用方在切换走之后清理），非 tab 分支返回 nil。
local function open_window_for(smods)
  smods = smods or {}
  -- :tab modifier（tab >= 0 才算，默认哨兵是 -1，而 -1 在 Lua 里为真）
  if smods.tab and smods.tab >= 0 then
    vim.cmd("tabnew")
    -- tabnew 会在新 tab 里开一个空 [No Name] buffer，记下来稍后清掉
    return vim.api.nvim_get_current_buf()
  end
  local vertical = smods.vertical == true
  local pos = smods.split
  local has_pos = type(pos) == "string" and pos ~= ""
  -- 分屏：给了 :vertical/:horizontal，或只给了位置 modifier（位置 modifier 默认水平分屏）
  if vertical or smods.horizontal == true or has_pos then
    local dir = vertical and "vertical" or "horizontal"
    local prefix = has_pos and (pos .. " ") or ""
    vim.cmd(prefix .. dir .. " split")
  end
  return nil
end

-- 在 Agent Buffer 上做 buffer-local 的 Terminal Mode <Esc> 映射（herdr 风格：一键切回 Normal）。
-- buffer-local：只作用于 Agent Buffer，不影响其他终端或普通 Buffer。
-- 在 Agent Buffer 的 Terminal Mode 上把 <Esc> 映射为退出到 Normal。按 profile 智能分流（E8），
-- 判定为「Agent 正处于弹窗/菜单（不能输入）」时把 Esc 原样发给 Agent 关闭它：
--   input_marker（输入框左边框字符，如 "┃"）：光标行、光标左侧没有该字符 => 弹窗。
--     适用于把真实光标放在输入框里的 Agent（opencode/copilot）。
--   dialog_hint（纯文本，如 "Esc to close"）：屏幕底部几行出现该提示 => 弹窗。
--     适用于隐藏真实光标、光标位置不可信的 Agent（claude）。
--   dialog_pattern（Lua pattern）：可见区域文本（行间以 "\n" 连接、首尾补 "\n"）匹配 => 弹窗。
--     适用于弹窗既无 Esc 提示、光标也不可信的 Agent（pi：搜索行是上下空行夹着的 "> ..."）。
local function as_list(v)
  if type(v) == "string" then
    return { v }
  end
  if type(v) == "table" and #v > 0 then
    return v
  end
  return nil
end

local function cursor_in_input_box(markers)
  local win = vim.api.nvim_get_current_win()
  local cur = vim.api.nvim_win_get_cursor(win)
  local line = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), cur[1] - 1, cur[1], false)[1] or ""
  local left = line:sub(1, cur[2])
  for _, m in ipairs(markers) do
    if left:find(m, 1, true) then
      return true
    end
  end
  return false
end

local function visible_lines()
  local win = vim.api.nvim_get_current_win()
  local top = vim.fn.line("w0", win)
  local bottom = vim.fn.line("w$", win)
  return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), top - 1, bottom, false)
end

local function screen_matches(patterns)
  local text = "\n" .. table.concat(visible_lines(), "\n") .. "\n"
  for _, p in ipairs(patterns) do
    if text:find(p) then
      return true
    end
  end
  return false
end

-- 只看窗口可见区域最后 5 行非空行（pi 弹窗下还压着 3 行 footer）：弹窗的按键提示在底部，
-- 避免匹配到历史对话里的同样文字。
-- 窄窗口下提示可能被折行，故拼接后压缩空白再匹配。
local function bottom_has_hint(hints)
  local lines = visible_lines()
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

local function wire_term_esc(bufnr, profile_name)
  if not config.options.map_esc then
    return
  end
  local profile = config.options.profiles[profile_name] or {}
  local markers = as_list(profile.input_marker)
  local hints = as_list(profile.dialog_hint)
  local patterns = as_list(profile.dialog_pattern)
  if not markers and not hints and not patterns then
    vim.keymap.set("t", "<Esc>", "<C-\\><C-n>", {
      buffer = bufnr,
      silent = true,
      nowait = true,
      desc = "agent-buffer: leave terminal mode to normal",
    })
    return
  end
  vim.keymap.set("t", "<Esc>", function()
    local in_dialog = (hints and bottom_has_hint(hints))
      or (patterns and screen_matches(patterns))
      or (markers and not cursor_in_input_box(markers))
    if in_dialog then
      M.send_esc(bufnr)
    else
      vim.cmd.stopinsert()
    end
  end, {
    buffer = bufnr,
    silent = true,
    nowait = true,
    desc = "agent-buffer: <Esc> to normal from input box, else send to agent",
  })
end

-- 在 Agent Buffer 上做 buffer-local 的 Normal Mode 滚轮映射（E7：转发滚轮给 Agent）。
-- 背景：map_esc 退出到 Normal 后，滚轮由 Neovim 处理、不再交给 Agent，于是「滚轮失效」。
-- 这里把 Normal 模式的 <ScrollWheelUp>/<ScrollWheelDown> 转成 SGR 鼠标滚轮序列，
-- 用 chansend 发给 Agent，让 Agent 滚自己的历史视图。仅作用于 Agent Buffer。
local function wire_normal_scroll(bufnr)
  if not config.options.normal_scroll and not config.options.normal_scroll_keys then
    return
  end
  local function mouse_position()
    local pos = vim.fn.getmousepos()
    local col, row = 1, 1
    if type(pos) == "table" then
      col = math.max(1, tonumber(pos.wincol) or tonumber(pos.screencol) or 1)
      row = math.max(1, tonumber(pos.winrow) or tonumber(pos.screenrow) or 1)
    end
    return col, row
  end

  if config.options.normal_scroll then
    local function scroll(dir)
      -- 终端鼠标坐标使用窗口内格子；取不到时退回屏幕坐标，最后退回 1。
      local col, row = mouse_position()
      M.scroll(dir, { bufnr = bufnr, col = col, row = row, count = vim.v.count1 })
    end
    vim.keymap.set("n", "<ScrollWheelUp>", function() scroll("up") end, {
      buffer = bufnr,
      silent = true,
      desc = "agent-buffer: scroll agent history up (forward wheel)",
    })
    vim.keymap.set("n", "<ScrollWheelDown>", function() scroll("down") end, {
      buffer = bufnr,
      silent = true,
      desc = "agent-buffer: scroll agent history down (forward wheel)",
    })
  end

  -- Keep j/k's normal linewise movement; only forward excess movement at the
  -- buffer boundary so holding a key continues scrolling the Agent's own view.
  if config.options.normal_scroll_keys then
    local function keysend(dir, key)
      local count = vim.v.count1
      local line = vim.api.nvim_win_get_cursor(0)[1]
      local line_count = vim.api.nvim_buf_line_count(0)
      local available = dir == "up" and (line - 1) or (line_count - line)
      local move_count = math.min(count, math.max(0, available))
      if move_count > 0 then
        vim.cmd("normal! " .. move_count .. key)
      end

      local scroll_count = count - move_count
      if scroll_count == 0 then
        return
      end

      local send = config.options.normal_scroll_keys_send
      if send == "auto" then
        local meta = state.get(bufnr)
        send = meta and meta.profile == "opencode" and "opencode_line" or nil
      end
      -- Page/arrow input needs no coordinates; mouse protocols use the Agent window grid.
      local col, row = 1, 1
      local coordinate_send = send or config.options.normal_scroll_send
      if coordinate_send == "sgr" or coordinate_send == "x10" then
        col, row = mouse_position()
      end
      M.scroll(dir, { bufnr = bufnr, col = col, row = row, count = scroll_count, send = send })
    end
    vim.keymap.set("n", "k", function() keysend("up", "k") end, {
      buffer = bufnr,
      silent = true,
      desc = "agent-buffer: move up; forward at buffer start",
    })
    vim.keymap.set("n", "j", function() keysend("down", "j") end, {
      buffer = bufnr,
      silent = true,
      desc = "agent-buffer: move down; forward at buffer end",
    })
  end
end

-- 创建并显示一个新的 Agent Buffer（复用公共流程）。
local function create_buffer(profile_name, smods)
  profile_name = profile_name or config.options.default_profile

  local previous_win = vim.api.nvim_get_current_win()
  local previous_buf = vim.api.nvim_get_current_buf()
  local placeholder = open_window_for(smods)
  local agent_win = vim.api.nvim_get_current_win()
  local initial_sidescrolloff = vim.wo[agent_win].sidescrolloff
  local bufnr = vim.api.nvim_create_buf(true, false)
  wire_window_options()
  local displayed, err = pcall(vim.api.nvim_set_current_buf, bufnr)
  local job_id
  if displayed then
    -- Terminal 相关选项必须在 jobstart 之前设置（scrollback 在终端创建时读取）。
    vim.bo[bufnr].bufhidden = "hide"
    vim.bo[bufnr].scrollback = config.options.scrollback
    wire_term_esc(bufnr, profile_name)
    wire_normal_scroll(bufnr)
    job_id, err = start_job_in_buffer(bufnr, profile_name)
  end

  if not job_id then
    if agent_win ~= previous_win and vim.api.nvim_win_is_valid(agent_win) then
      vim.api.nvim_win_close(agent_win, true)
    end
    if vim.api.nvim_win_is_valid(previous_win) then
      if vim.api.nvim_buf_is_valid(previous_buf) and vim.api.nvim_win_get_buf(previous_win) == bufnr then
        vim.api.nvim_win_set_buf(previous_win, previous_buf)
      end
      vim.api.nvim_set_current_win(previous_win)
    end
    if vim.api.nvim_buf_is_valid(bufnr) then
      vim.api.nvim_buf_delete(bufnr, { force = true })
    end
    delete_placeholder(placeholder)
    notify(tostring(err), vim.log.levels.ERROR)
    return nil
  end

  sync_sidescrolloff(agent_win, initial_sidescrolloff)
  delete_placeholder(placeholder)
  if config.options.auto_insert then
    -- 进入 Terminal Mode。终端光标由终端自身管理：TUI Agent 会把它放在自己的输入框。
    vim.cmd.startinsert()
  end
  return bufnr
end

function M.open(profile_name, opts)
  opts = opts or {}
  profile_name = profile_name or config.options.default_profile

  -- 复用该 profile 最近使用且仍存活的 Buffer（Phase 2 行为）。
  local existing = state.find_latest_alive(profile_name)
  if existing and vim.api.nvim_buf_is_valid(existing) then
    local placeholder = open_window_for(opts.smods)
    local win = vim.api.nvim_get_current_win()
    wire_window_options()
    local has_saved = pcall(vim.api.nvim_win_get_var, win, saved_sidescrolloff_var)
    if not has_saved then
      vim.api.nvim_win_set_var(win, saved_sidescrolloff_var, vim.wo[win].sidescrolloff)
    end
    vim.cmd.buffer(existing)
    sync_sidescrolloff(win)
    delete_placeholder(placeholder)
    return existing
  end

  return create_buffer(profile_name, opts.smods)
end

function M.new(profile_name, opts)
  opts = opts or {}
  profile_name = profile_name or config.options.default_profile
  return create_buffer(profile_name, opts.smods)
end

function M.restart(opts)
  opts = opts or {}
  local bufnr = vim.api.nvim_get_current_buf()
  local meta = state.get(bufnr)
  if not meta or not meta.profile then
    notify("current buffer is not an agent buffer", vim.log.levels.WARN)
    return nil
  end

  -- E3：不能在已退出的 Terminal Buffer 里可靠重启；在当前窗口新建 Buffer，保留旧 Buffer。
  local new_bufnr = create_buffer(meta.profile, opts.smods)
  if new_bufnr then
    notify(("restarted profile '%s' in a new buffer (old buf %d kept)"):format(meta.profile, bufnr))
  end
  return new_bufnr
end

function M.kill()
  local bufnr = vim.api.nvim_get_current_buf()
  local meta = state.get(bufnr)
  if not meta or not meta.job_id then
    notify("no running agent job in current buffer", vim.log.levels.WARN)
    return false
  end
  if meta.status ~= "running" then
    notify("agent job is not running", vim.log.levels.WARN)
    return false
  end
  vim.fn.jobstop(meta.job_id)
  return true
end

---向 Agent Buffer 发送文本（E5 决策：chansend + 多行时 bracketed paste）。
---@param text string
---@param opts? { bufnr?: integer }
---@return boolean
function M.send(text, opts)
  opts = opts or {}
  local bufnr = opts.bufnr or vim.api.nvim_get_current_buf()
  local meta = state.get(bufnr)
  if not meta or not meta.job_id then
    notify("buffer is not an agent buffer", vim.log.levels.WARN)
    return false
  end
  if meta.status ~= "running" then
    notify("agent job is not running", vim.log.levels.WARN)
    return false
  end
  text = tostring(text or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
  if text == "" then
    return true
  end
  local data
  if text:find("\n") then
    -- 多行：用 bracketed paste 让 Agent 视为一次粘贴，避免每行当作一次提交
    data = "\27[200~" .. text .. "\27[201~"
  else
    data = text
  end
  vim.fn.chansend(meta.job_id, data)
  return true
end

---构造「滚动」转义序列（E7：Normal 模式下转发给 Agent，让 Agent 滚自己的历史）。
---opencode/pi 实测对鼠标序列（sgr/x10）都无反应，故也支持键盘滚动键（page/arrow）：
---  "sgr"  = SGR 鼠标滚轮 `CSI < 64/65 ; x ; y M`（需 Agent 开 ?1006h）。
---  "x10"  = X10 鼠标 `CSI M` + `(b+32)(x+32)(y+32)`（需 Agent 开 ?1000h）。
---  "page" = PageUp `CSI 5~` / PageDown `CSI 6~`。
---  "arrow"= 上 `CSI A` / 下 `CSI B`。
---  "opencode_line" = OpenCode 默认单行滚动键 Ctrl+Alt+Y / Ctrl+Alt+E。
---@param dir "up"|"down"
---@param col integer 1-based 列（鼠标模式用）
---@param row integer 1-based 行（鼠标模式用）
---@param count integer 重复次数
---@param send? string 缺省用 config.options.normal_scroll_send
---@return string
function M.wheel_sequence(dir, col, row, count, send)
  col = math.max(1, math.floor(tonumber(col) or 1))
  row = math.max(1, math.floor(tonumber(row) or 1))
  count = math.max(1, math.floor(tonumber(count) or 1))
  send = send or config.options.normal_scroll_send
  local one
  if send == "sgr" then
    local button = (dir == "up") and 64 or 65
    one = string.format("\27[<%d;%d;%dM", button, col, row)
  elseif send == "x10" then
    local button = (dir == "up") and 64 or 65
    -- X10 encodes each coordinate as a single byte with a 32-byte offset.
    one = string.format("\27[M%c%c%c", button + 32, math.min(col, 223) + 32, math.min(row, 223) + 32)
  elseif send == "arrow" then
    one = (dir == "up") and "\27[A" or "\27[B"
  elseif send == "opencode_line" then
    -- OpenCode's default Ctrl+Alt+Y/E bindings arrive as ESC + Ctrl+Y/E.
    one = (dir == "up") and "\27\25" or "\27\5"
  else
    -- page（默认）：PageUp / PageDown
    one = (dir == "up") and "\27[5~" or "\27[6~"
  end
  return one:rep(count)
end

---把滚轮事件转发给 Agent（Normal 模式下让 Agent 滚自己的历史，E7）。
---@param dir "up"|"down"
---@param opts? { bufnr?: integer, col?: integer, row?: integer, count?: integer, send?: string }
---@return boolean
function M.scroll(dir, opts)
  opts = opts or {}
  local bufnr = opts.bufnr or vim.api.nvim_get_current_buf()
  local meta = state.get(bufnr)
  if not meta or not meta.job_id then
    notify("buffer is not an agent buffer", vim.log.levels.WARN)
    return false
  end
  if meta.status ~= "running" then
    notify("agent job is not running", vim.log.levels.WARN)
    return false
  end
  if dir ~= "up" and dir ~= "down" then
    notify(("invalid scroll dir '%s'"):format(tostring(dir)), vim.log.levels.ERROR)
    return false
  end
  local col = opts.col or 1
  local row = opts.row or 1
  local count = opts.count or 1
  local data = M.wheel_sequence(dir, col, row, count, opts.send)
  vim.fn.chansend(meta.job_id, data)
  return true
end

---把一个裸 Esc 发给 Agent（关闭其弹窗/菜单；不退出 Terminal Mode）。
---@param bufnr? integer 缺省为当前 Buffer
---@return boolean
function M.send_esc(bufnr)
  local meta = state.get(bufnr or vim.api.nvim_get_current_buf())
  if not meta or not meta.job_id or meta.status ~= "running" then
    return false
  end
  vim.fn.chansend(meta.job_id, "\27")
  return true
end

---目标 Agent Buffer：当前 Buffer 若是 Agent Buffer 则用它，否则取最近运行中的。
---@return integer|nil
local function target_agent_bufnr()
  local cur = vim.api.nvim_get_current_buf()
  local meta = state.get(cur)
  if meta and meta.job_id and meta.status == "running" then
    return cur
  end
  return state.find_latest_alive_any()
end

---发送当前行（在普通 Buffer 中调用，发送到目标 Agent Buffer）。
---@return boolean
function M.send_line()
  local target = target_agent_bufnr()
  if not target then
    notify("no running agent buffer to send to", vim.log.levels.WARN)
    return false
  end
  local line = vim.api.nvim_get_current_line()
  return M.send(line, { bufnr = target })
end

---发送 Visual 选区（在普通 Buffer 中调用，发送到目标 Agent Buffer）。
---@return boolean
function M.send_visual()
  local target = target_agent_bufnr()
  if not target then
    notify("no running agent buffer to send to", vim.log.levels.WARN)
    return false
  end
  local mode = vim.fn.mode()
  local start, finish
  if mode == "v" or mode == "V" or mode == "\22" then
    start, finish = vim.fn.getpos("v"), vim.fn.getpos(".")
  else
    -- Visual mappings run before '< and '> are updated; these marks are for Ex/Lua calls after leaving Visual.
    mode = vim.fn.visualmode()
    start, finish = vim.fn.getpos("'<"), vim.fn.getpos("'>")
  end
  if mode == "" or start[2] == 0 or finish[2] == 0 then
    notify("no visual selection in current buffer", vim.log.levels.WARN)
    return false
  end
  local lines = vim.fn.getregion(start, finish, { type = mode })
  return M.send(table.concat(lines, "\n"), { bufnr = target })
end

---在垂直分屏中打开 Agent，并把当前文件路径作为上下文发送给 Agent（不带行号）。
---注意：插件只发送文本，具体如何处理由 Agent 决定（pi 等可据此定位文件）。
---@param opts? { profile?: string }
---@return integer|nil
function M.open_current_file(opts)
  opts = opts or {}
  local file = vim.api.nvim_buf_get_name(0)
  local bufnr = M.open(opts.profile, { smods = { vertical = true } })
  if not bufnr then
    return nil
  end
  if file and file ~= "" then
    -- 等 Agent 起来再发送上下文（只发路径，不带行号）
    vim.defer_fn(function()
      local meta = state.get(bufnr)
      if vim.api.nvim_buf_is_valid(bufnr) and meta and meta.status == "running" then
        M.send(file, { bufnr = bufnr })
      end
    end, 400)
  end
  return bufnr
end

function M.setup(opts)
  config.setup(opts)
  -- E1：checktime 需要目标 Buffer 的 autoread 开启才会真正重载（否则只触发 FileChangedShell）。
  vim.o.autoread = true
  ensure_cleanup_wired()
end

return M
