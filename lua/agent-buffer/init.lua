local config = require("agent-buffer.config")
local message = require("agent-buffer.message")
local screen = require("agent-buffer.screen")
local state = require("agent-buffer.state")

local M = {}

local cleanup_wired = false
local window_options_wired = false

-- 主动停止（:AgentBufferRestart / :AgentBufferKill）的 Buffer。
-- 退出回调里若看到这个标记，就只标记 exited、不按 close_on_exit 删 Buffer——
-- 否则 close_on_exit = "always" 时 restart 会把明确说要「保留」的旧 Buffer 直接删掉。
local intentional_stops = {}

-- Agent 窗口的 sidescrolloff 固定为 0：TUI 常把终端光标停在最右列，Normal 模式下非零
-- sidescrolloff（如 LazyVim 默认 8）会把画面左推。窗口原值存在 w: 变量里，换回普通 Buffer 时恢复。
-- Terminal Mode 自身会临时强制 0、离开时再恢复窗口值，所以 TermEnter/TermLeave 也要同步。
local SAVED_SISO = "agent_buffer_saved_sidescrolloff"

local function saved_sidescrolloff(win)
  local ok, value = pcall(vim.api.nvim_win_get_var, win, SAVED_SISO)
  return ok and value or nil
end

-- 在 Agent Buffer 显示进 win 之前调用：记下窗口原值（已记过则保留）。
local function remember_sidescrolloff(win)
  if saved_sidescrolloff(win) == nil then
    vim.api.nvim_win_set_var(win, SAVED_SISO, vim.wo[win].sidescrolloff)
  end
end

local function sync_sidescrolloff(win)
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  local saved = saved_sidescrolloff(win)
  if state.get(vim.api.nvim_win_get_buf(win)) then
    if saved == nil then
      -- 从 Agent 窗口 :split 出的新窗口会继承 0；原值取自来源窗口记下的值。
      local from = vim.fn.win_getid(vim.fn.winnr("#"))
      saved = (from ~= 0 and from ~= win and saved_sidescrolloff(from)) or vim.wo[win].sidescrolloff
      vim.api.nvim_win_set_var(win, SAVED_SISO, saved)
    end
    vim.wo[win].sidescrolloff = 0
  elseif saved ~= nil then
    vim.wo[win].sidescrolloff = saved
    vim.api.nvim_win_del_var(win, SAVED_SISO)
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
    callback = function(ev)
      sync_sidescrolloff(vim.api.nvim_get_current_win())
      -- 记下最近聚焦的 Agent Buffer：在普通 Buffer 里发送时优先给它，
      -- 而不是按 started_at 取「最近启动」那个（同时跑两个 Agent 时两者常常不同）。
      local buf = ev.buf or vim.api.nvim_get_current_buf()
      if buf and state.get(buf) then
        state.focus(buf)
      end
    end,
    desc = "Keep agent terminal cursor visible without changing other buffers",
  })
  -- 切 buffer（如 bufferline 的 H/L）把 Agent 重新显示到某窗口时，Neovim 会恢复该窗口对此 buffer
  -- 的旧光标/视图；终端尺寸若期间变化，视图会停在顶部、光标卡在旧位置、并横向偏移。
  -- 这里统一贴到终端底部（同 Terminal 的 tail 视图）。只挂 BufWinEnter：单纯在窗口间切换不触发，
  -- Normal 模式下的阅读位置不受影响。
  -- 例外：同一个 Agent 已经显示在别的窗口（`:split` / `:tab` 复用）时不动——那个窗口多半正在看
  -- 历史，把新窗口拽到底部只会让人莫名其妙。只有「唯一显示窗口」才贴底。
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    callback = function(ev)
      if not state.get(ev.buf) then
        return
      end
      vim.schedule(function()
        if #vim.fn.win_findbuf(ev.buf) > 1 then
          return
        end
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

---Lua pattern 是否合法。非法 pattern 会在每次匹配时抛错（而不是安静不匹配）。
---@param pattern any
---@return boolean
local function is_valid_pattern(pattern)
  return type(pattern) == "string" and pcall(string.find, "", pattern) ~= false
end

---发字节给 Agent job。job 可能刚好在状态检查之后退出，chansend 会返回 0 或抛错，
---所以不能不看返回值就当发成功了。
---@param job_id integer
---@param data string
---@param opts? { silent?: boolean }
---@return boolean
local function chansend(job_id, data, opts)
  opts = opts or {}
  local ok, sent = pcall(vim.fn.chansend, job_id, data)
  if not ok then
    if not opts.silent then
      notify("failed to send to the agent: " .. tostring(sent), vim.log.levels.ERROR)
    end
    return false
  end
  if type(sent) ~= "number" or sent <= 0 then
    if not opts.silent then
      notify("agent is not accepting input (it may have just exited)", vim.log.levels.WARN)
    end
    return false
  end
  return true
end

local function set_buffer_meta(bufnr, meta)
  vim.b[bufnr].agent_buffer = meta
  state.set(bufnr, meta)
end

---该 Buffer 当前是否显示在某个窗口里（决定 hidden 模式要不要通知）。
---@param bufnr integer
---@return boolean
local function is_displayed(bufnr)
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == bufnr then
      return true
    end
  end
  return false
end

---毫秒 → 「3m 12s」；不足 1 秒返回 nil（瞬时退出不加时长，省得出现 "after 0s"）。
---@param ms? number
---@return string|nil
local function format_duration(ms)
  if type(ms) ~= "number" or ms < 1000 then
    return nil
  end
  local seconds = math.floor(ms / 1000)
  if seconds < 60 then
    return ("%ds"):format(seconds)
  end
  local minutes = math.floor(seconds / 60)
  if minutes < 60 then
    return ("%dm %02ds"):format(minutes, seconds % 60)
  end
  return ("%dh %02dm"):format(math.floor(minutes / 60), minutes % 60)
end

---Agent 退出通知。正常退出 INFO、非 0 退出 WARN；主动停止 / 退出 Neovim 时静默。
---@param profile_name string
---@param code integer
---@param started_at? number
---@param intentional boolean
---@param displayed boolean 退出时是否有窗口显示该 Buffer
---@param reported? boolean 已把退出报告发给父 Agent 时不再重复通知
local function notify_exit(profile_name, code, started_at, intentional, displayed, reported)
  local policy = config.options.notify_on_exit
  if policy == false or intentional or reported then
    return
  end
  -- 默认 "hidden"：人正看着这个 Buffer 时不吵他
  if displayed and policy ~= "always" then
    return
  end
  -- 退出 Neovim 时窗口都在拆，通知没意义（vim.v.exiting 在 headless 里是 vim.NIL）
  local exiting = vim.v.exiting
  if type(exiting) == "number" and exiting ~= 0 then
    return
  end
  local now = vim.uv and vim.uv.now() or nil
  local took = format_duration(now and started_at and (now - started_at) or nil)
  local msg
  if code == 0 then
    msg = ("%s exited cleanly"):format(profile_name)
  else
    msg = ("%s exited with code %d"):format(profile_name, code)
  end
  if took then
    msg = msg .. " after " .. took
  end
  notify(msg, code == 0 and vim.log.levels.INFO or vim.log.levels.WARN)
end

-- 进程退出后的统一处理（无论正常退出还是被强杀）。
local function on_job_exit(bufnr, profile_name, code)
  -- 退出瞬间的状态：通知要用退出前的 started_at，可见性也要在关窗口前取。
  local prev = state.get(bufnr) or {}
  local displayed = vim.api.nvim_buf_is_valid(bufnr) and is_displayed(bufnr)
  local intentional = intentional_stops[bufnr] == true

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
    -- spawn 出来的 helper：退出时把结果回报给父 Agent。回报成功就不再弹通知，
    -- 否则同一个退出会同时出现「发给父 Agent 的消息」和一条桌面通知。
    -- 父 Agent 已退出 / 正在弹窗时 tell 会失败，这时退回普通通知。
    -- 退出 Neovim 时 RPC 已经不能用，父 Agent 也不在了，回报没有意义。
    local report_to = prev.report_to
    local reported = false
    local exiting = vim.v.exiting
    if report_to and report_to ~= bufnr and not (type(exiting) == "number" and exiting ~= 0) then
      pcall(function()
        local label = message.label(bufnr) or profile_name
        local ok = message.tell(
          "#" .. report_to,
          ("[agent-buffer] helper %s exited (code %d)"):format(label, code),
          {}
        )
        reported = ok == true
      end)
    end
    notify_exit(profile_name, code, prev.started_at, intentional, displayed, reported)

    -- close_on_exit: true / "success" = 正常退出（exit_code == 0）；"always" = 任何退出都关。
    -- 主动停止（restart / kill）不算：用户明确要保留那个 Buffer 回看输出。
    intentional_stops[bufnr] = nil
    local policy = config.options.close_on_exit
    local should_close = not intentional
      and (policy == "always" or (code == 0 and (policy == true or policy == "success")))
    if should_close then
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
      end)
    end
  else
    -- Buffer 已被删除/wipe（bdelete!/bwipeout! 会杀死进程并先删 Buffer）
    intentional_stops[bufnr] = nil
    state.clear(bufnr)
  end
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

local function start_job_in_buffer(bufnr, profile_name, cwd_override, job_opts)
  job_opts = job_opts or {}
  local opts = config.options
  local profile = opts.profiles[profile_name]
  if not profile or not profile.cmd or #profile.cmd == 0 then
    return nil, ("profile '%s' is not configured with a valid cmd"):format(tostring(profile_name))
  end

  local cwd = cwd_override or profile.cwd or vim.fn.getcwd()
  -- cmd[1] 统一解析成可执行路径：Windows 上 npm CLI 只有 .cmd 变体，
  -- jobstart 不会自己补 PATHEXT（README 里的覆盖示例也因此能直接写裸命令）。
  local exe = config.resolve_cmd(profile.cmd[1], cwd)
  if not exe then
    return nil,
      ("profile '%s': command is not runnable: %s"):format(profile_name, tostring(profile.cmd[1]))
  end
  local cmd = vim.deepcopy(profile.cmd)
  cmd[1] = exe
  -- 每次启动一个唯一 token：Agent 用它自称（消息来源）并识别「发给自己」。
  local token = ("%d-%d"):format(bufnr, vim.uv and vim.uv.hrtime() or (os.time() * 1000))
  -- 与 profile.env 合并：插件注入的是 RPC 地址和客户端路径，让 Agent 能找回来话。
  local env = vim.tbl_extend("force", {}, profile.env or {}, message.env(token))
  if job_opts.parent_label then
    env.AGENT_BUFFER_PARENT = job_opts.parent_label
  end
  local ok, job_id = pcall(vim.fn.jobstart, cmd, {
    term = true,
    cwd = cwd,
    env = next(env) and env or nil,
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
    token = token,
    status = "running",
    exit_code = nil,
    cwd = cwd,
    started_at = vim.uv and vim.uv.now() or (os.time() * 1000),
    -- spawn 出来的 helper 退出时回报给父 Agent（普通 open/new 没有这一项）
    report_to = job_opts.report_to,
  }
  set_buffer_meta(bufnr, meta)
  -- 刚开出来的 Agent 就是当前 Buffer：直接记为最近聚焦（本次 BufEnter 发生时
  -- 状态还没写入，光靠 autocmd 会漏掉第一个）。
  -- 隐藏 spawn 不抢焦点：它在 nvim_buf_call 里启动，当前 Buffer 恰好是它。
  if job_opts.focus ~= false and vim.api.nvim_get_current_buf() == bufnr then
    state.focus(bufnr)
  end

  -- 便于辨认的 Buffer 名称（保持 buftype=terminal；改名不影响终端 job / TermClose）。
  -- tabline 只显示最后一段，所以末段用 profile 名；同名 Buffer 已存在时依次用 -2、-3…
  pcall(vim.api.nvim_buf_set_name, bufnr, agent_buffer_name(profile_name))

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
        intentional_stops[bufnr] = nil
        state.clear(bufnr)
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

local function as_list(v)
  if type(v) == "string" then
    return { v }
  end
  if type(v) == "table" and #v > 0 then
    return v
  end
  return nil
end

---过滤出合法的 Lua pattern；非法项剔除并提示，否则每次 <Esc> 都抛一次 Lua 错。
---@param patterns string|string[]|nil
---@param profile_name string
---@param field string
---@return table|nil
local function valid_patterns(patterns, profile_name, field)
  local list = as_list(patterns)
  if not list then
    return nil
  end
  local out = {}
  for _, p in ipairs(list) do
    if is_valid_pattern(p) then
      out[#out + 1] = p
    else
      notify(
        ("profile '%s': %s is not a valid Lua pattern, ignored: %s"):format(profile_name, field, tostring(p)),
        vim.log.levels.WARN
      )
    end
  end
  return #out > 0 and out or nil
end

local function visible_lines()
  local win = vim.api.nvim_get_current_win()
  local top = vim.fn.line("w0", win)
  local bottom = vim.fn.line("w$", win)
  return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), top - 1, bottom, false)
end

-- Terminal Mode 的 buffer-local <Esc>：默认一键回 Normal（herdr 风格）。profile 配了以下任一判据时
-- 智能分流——判定 Agent 正处于弹窗/菜单（不能输入）就把 Esc 原样发给 Agent 关闭它：
--   input_marker  （输入框左边框字符，如 "┃"）光标行、光标左侧没有它 => 弹窗；适合真实光标在输入框的
--                  Agent（opencode/copilot）。
--   dialog_hint   （纯文本，如 "Esc to close"，不分大小写）底部几行出现 => 弹窗；适合隐藏光标的 Agent（claude）。
--   dialog_pattern（Lua pattern）可见文本（行间 "\n" 连接、首尾补 "\n"）匹配 => 弹窗（pi 的 /resume）。
---把 string | string[] 过滤成「只含字符串」的表。
---input_marker / dialog_hint 会直接进 :lower() 和 string.find：混进数字会让每次 <Esc>
---都抛一次 Lua 错，所以在绑定键位之前就剔掉，并提示是哪个 profile 的哪个字段。
---@param v any
---@param profile_name string
---@param field string
---@return table|nil
local function string_list(v, profile_name, field)
  local list = as_list(v)
  if not list then
    return nil
  end
  local out = {}
  for _, item in ipairs(list) do
    if type(item) == "string" and item ~= "" then
      out[#out + 1] = item
    else
      notify(
        ("profile '%s': %s must be a string or a list of strings (ignored %s)"):format(
          profile_name,
          field,
          vim.inspect(item)
        ),
        vim.log.levels.WARN
      )
    end
  end
  return #out > 0 and out or nil
end

local function wire_term_esc(bufnr, profile_name)
  if not config.options.map_esc then
    return
  end
  local profile = config.options.profiles[profile_name] or {}
  local markers = string_list(profile.input_marker, profile_name, "input_marker")
  local hints = string_list(profile.dialog_hint, profile_name, "dialog_hint")
  -- 非法 Lua pattern 会让每次按 <Esc> 都抛一次错（screen_matches 里直接 find）：
  -- 在这里就先校验，非法项剔除并提示，降级成其它判据。
  local patterns = valid_patterns(profile.dialog_pattern, profile_name, "dialog_pattern")
  local smart = markers or hints or patterns

  local rhs = "<C-\\><C-n>"
  if smart then
    rhs = function()
      local in_dialog = (hints and screen.has_hint(visible_lines(), hints))
        or (patterns and screen.matches(visible_lines(), patterns))
        or (markers and not screen.cursor_in_input_box(vim.api.nvim_get_current_win(), markers))
      if in_dialog then
        M.send_esc(bufnr)
      else
        vim.cmd.stopinsert()
      end
    end
  end
  vim.keymap.set("t", "<Esc>", rhs, {
    buffer = bufnr,
    silent = true,
    nowait = true,
    desc = smart and "agent-buffer: <Esc> to normal from input box, else send to agent"
      or "agent-buffer: leave terminal mode to normal",
  })
end

-- 在 Agent Buffer 上做 buffer-local 的 Normal Mode 滚轮映射（转发滚轮给 Agent）。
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
      M.scroll(dir, { bufnr = bufnr, col = col, row = row, count = vim.v.count1, silent = true })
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
        -- 由 profile 自己声明（内置 opencode 用它的单行滚动键）；没声明就回落到
        -- normal_scroll_send。不按 profile 名硬编码，用户改名/自定义也不失效。
        local meta = state.get(bufnr)
        local profile = (meta and meta.profile and config.options.profiles[meta.profile]) or {}
        send = profile.scroll_send
      end
      -- Page/arrow input needs no coordinates; mouse protocols use the Agent window grid.
      local col, row = 1, 1
      local coordinate_send = send or config.options.normal_scroll_send
      if coordinate_send == "sgr" or coordinate_send == "x10" then
        col, row = mouse_position()
      end
      M.scroll(dir, { bufnr = bufnr, col = col, row = row, count = scroll_count, send = send, silent = true })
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
local function create_buffer(profile_name, smods, cwd)
  profile_name = profile_name or config.options.default_profile

  local previous_win = vim.api.nvim_get_current_win()
  local previous_buf = vim.api.nvim_get_current_buf()
  local placeholder = open_window_for(smods)
  local agent_win = vim.api.nvim_get_current_win()
  local bufnr = vim.api.nvim_create_buf(true, false)
  wire_window_options()
  remember_sidescrolloff(agent_win)
  local displayed, err = pcall(vim.api.nvim_set_current_buf, bufnr)
  local job_id
  if displayed then
    -- Terminal 相关选项必须在 jobstart 之前设置（scrollback 在终端创建时读取）。
    vim.bo[bufnr].bufhidden = "hide"
    vim.bo[bufnr].scrollback = config.options.scrollback
    wire_term_esc(bufnr, profile_name)
    wire_normal_scroll(bufnr)
    job_id, err = start_job_in_buffer(bufnr, profile_name, cwd)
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

  sync_sidescrolloff(agent_win)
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
  state.prune()

  -- 复用该 profile 最近使用且仍存活的 Buffer。
  local existing = state.find_latest_alive(profile_name)
  if existing and vim.api.nvim_buf_is_valid(existing) then
    local placeholder = open_window_for(opts.smods)
    local win = vim.api.nvim_get_current_win()
    wire_window_options()
    remember_sidescrolloff(win)
    vim.cmd.buffer(existing)
    sync_sidescrolloff(win)
    delete_placeholder(placeholder)
    -- auto_insert 是「打开即进 Terminal Mode」，复用已有 Buffer 也算打开。
    if config.options.auto_insert then
      vim.cmd.startinsert()
    end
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

  -- 先确认新进程起得来，再动旧进程：cmd 不存在时 jobstart 会失败，
  -- 若先 jobstop 就等于把用户手上还在跑的 Agent 白杀了。
  local profile = config.options.profiles[meta.profile]
  local cmd = profile and profile.cmd
  -- 相对路径的 cmd 由 jobstart 按 cwd 解析，校验时也用同一个目录。
  -- 优先级：profile.cwd > 创建这个 Buffer 时的 cwd > 当前 cwd。:cd 之后 restart
  -- 不该悄悄换目录。
  local cwd = (profile and profile.cwd) or meta.cwd or vim.fn.getcwd()
  if type(cmd) ~= "table" or type(cmd[1]) ~= "string" or not config.resolve_cmd(cmd[1], cwd) then
    notify(
      ("cannot restart: command for profile '%s' is not runnable (see :checkhealth agent-buffer)"):format(
        meta.profile
      ),
      vim.log.levels.ERROR
    )
    return nil
  end

  -- 旧进程还活着时默认先停掉：「restart」不该悄悄变成「再开一个」。
  -- 想保留旧进程请用 :AgentBufferNew，或 restart({ kill_old = false })。
  local killed = false
  if meta.status == "running" and meta.job_id and opts.kill_old ~= false then
    intentional_stops[bufnr] = true
    -- jobstop 失败（进程已不在等）时撤掉标记：否则这个 Buffer 之后正常退出
    -- 也会被当成「主动停止」而不再走 close_on_exit。
    if pcall(vim.fn.jobstop, meta.job_id) then
      killed = true
    else
      intentional_stops[bufnr] = nil
    end
  end

  -- 不能在已退出的 Terminal Buffer 里可靠重启；在当前窗口新建 Buffer，保留旧 Buffer。
  local new_bufnr = create_buffer(meta.profile, opts.smods, cwd)
  if new_bufnr then
    notify(("restarted profile '%s' in a new buffer%s (old buf %d kept)"):format(
      meta.profile,
      killed and " after stopping the old process" or "",
      bufnr
    ))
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
  -- 主动 kill 同样保留 Buffer（close_on_exit 不该把输出一起删掉）
  intentional_stops[bufnr] = true
  local ok, err = pcall(vim.fn.jobstop, meta.job_id)
  if not ok then
    intentional_stops[bufnr] = nil
    notify("failed to stop the agent job: " .. tostring(err), vim.log.levels.ERROR)
    return false
  end
  return true
end

---向 Agent Buffer 发送文本（chansend；多行用 bracketed paste）。
---@param text string
---@param opts? { bufnr?: integer, submit?: boolean, silent?: boolean } submit 为 true 时末尾补回车（直接提交）
---@return boolean 真正送出去了才为 true（job 刚好退出时 chansend 会失败）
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
    -- 空文本 + submit 是「只按回车」：常见用法是确认 Agent 的菜单/默认选项。
    -- 直接 return true 会静默吞掉这个动作。
    if opts.submit then
      return chansend(meta.job_id, "\r", { silent = opts.silent })
    end
    return true
  end
  local data
  if text:find("\n") then
    -- 多行：用 bracketed paste 让 Agent 视为一次粘贴，避免每行当作一次提交
    data = "\27[200~" .. text .. "\27[201~"
  else
    data = text
  end
  if opts.submit then
    -- 回车放在 bracketed paste 结束符之后：是真正的「提交」，不会被当成粘贴内容
    data = data .. "\r"
  end
  return chansend(meta.job_id, data, { silent = opts.silent })
end

---构造「滚动」转义序列（Normal 模式下转发给 Agent，让 Agent 滚自己的历史）。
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

---把滚轮事件转发给 Agent（Normal 模式下让 Agent 滚自己的历史）。
---@param dir "up"|"down"
---@param opts? { bufnr?: integer, col?: integer, row?: integer, count?: integer, send?: string, silent?: boolean }
---@return boolean
function M.scroll(dir, opts)
  opts = opts or {}
  local bufnr = opts.bufnr or vim.api.nvim_get_current_buf()
  local meta = state.get(bufnr)
  if not meta or not meta.job_id then
    if not opts.silent then
      notify("buffer is not an agent buffer", vim.log.levels.WARN)
    end
    return false
  end
  if meta.status ~= "running" then
    -- j/k / 滚轮是高频键：Agent 已退出时静默交回原生移动，别每按一次刷一条通知。
    if not opts.silent then
      notify("agent job is not running", vim.log.levels.WARN)
    end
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
  return chansend(meta.job_id, data, { silent = opts.silent })
end

---向另一个 Agent Buffer 投递消息（target 为 profile 名、"profile@N"、"bufnr:N" 或 "#N"）。
---目标正在弹窗时默认拒绝（别把字打进不接受输入的界面），`force = true` 覆盖。
---@param target string
---@param text string
---@param opts? { submit?: boolean, force?: boolean }
---@return boolean ok
---@return string|nil err
---@return string|nil to 目标名（成功时）
function M.tell(target, text, opts)
  opts = opts or {}
  return message.tell(target, text, { submit = opts.submit, force = opts.force })
end

---把一个裸 Esc 发给 Agent（关闭其弹窗/菜单；不退出 Terminal Mode）。
---@param bufnr? integer 缺省为当前 Buffer
---@return boolean
function M.send_esc(bufnr)
  local meta = state.get(bufnr or vim.api.nvim_get_current_buf())
  if not meta or not meta.job_id or meta.status ~= "running" then
    return false
  end
  return chansend(meta.job_id, "\27")
end

-- 逻辑按键 -> 终端字节：别让调用方自己拼 \27。
-- 方向键有两套编码：普通模式是 CSI（\27[A），开了 DECCKM（application cursor keys）
-- 的 TUI 只认 SS3（\27OA）；两套都给，免得按了没反应。
local KEY_BYTES = {
  esc = "\27",
  ["ctrl-c"] = "\3",
  ["ctrl-d"] = "\4",
  enter = "\r",
  tab = "\t",
  backspace = "\127",
  up = "\27[A",
  down = "\27[B",
  ["up-app"] = "\27OA",
  ["down-app"] = "\27OB",
}

---发一个逻辑按键给 Agent（"esc" / "ctrl-c" / "ctrl-d" / "enter" / "tab" / "backspace" /
---"up" / "down"，以及 DECCKM 下的 "up-app" / "down-app"）。
---@param bufnr? integer 缺省为当前 Buffer
---@param key string
---@param opts? { silent?: boolean }
---@return boolean ok
---@return string|nil err
function M.send_keys(bufnr, key, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local bytes = KEY_BYTES[key]
  if not bytes then
    return false, ("unknown key '%s'"):format(tostring(key))
  end
  local meta = state.get(bufnr)
  if not meta or meta.status ~= "running" or not meta.job_id then
    return false, "agent is not running"
  end
  local ok = chansend(meta.job_id, bytes, { silent = opts and opts.silent })
  return ok, ok and nil or "key not delivered"
end

---读终端末尾的文本（供脚本 / 另一个 Agent 看最近输出）。
---@param bufnr? integer 缺省为当前 Buffer
---@param opts? { lines?: integer } 默认 40 行，最多 200
---@return string|nil text
---@return string|nil err
function M.read(bufnr, opts)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  opts = opts or {}
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return nil, "buffer is gone"
  end
  if not state.get(bufnr) then
    return nil, "not an agent buffer"
  end
  local lines = math.max(1, math.min(200, math.floor(tonumber(opts.lines) or 40)))
  -- 终端 Buffer 的行是整屏：内容底下是没画到的空白。先多读一屏，把尾部空白裁掉，
  -- 再取最后 lines 行——否则 50 行窗口只输出 5 行时，默认 40 行会全是空白。
  local pad = math.max(200, vim.o.lines or 0)
  local tail = screen.tail(bufnr, lines + pad)
  while #tail > 0 and tail[#tail]:match("^%s*$") do
    tail[#tail] = nil
  end
  while #tail > lines do
    table.remove(tail, 1)
  end
  -- 内容上方也可能留着没画过的空白行
  while #tail > 0 and tail[1]:match("^%s*$") do
    table.remove(tail, 1)
  end
  return table.concat(tail, "\n"), nil
end

---目标 Agent Buffer：显式 profile > 当前 Buffer > 最近聚焦过的 > 最近启动的。
---「最近聚焦」比「最近启动」更符合直觉：同时跑两个 Agent 时，从普通 Buffer 发送
---应该发给刚才在用的那个，而不是更早/更晚启动的那个。
---@param opts? { profile?: string }
---@return integer|nil
local function target_agent_bufnr(opts)
  opts = opts or {}
  local function running(bufnr)
    local meta = bufnr and state.get(bufnr)
    return meta ~= nil
      and meta.status == "running"
      and meta.job_id ~= nil
      and vim.api.nvim_buf_is_valid(bufnr)
  end
  local cur = vim.api.nvim_get_current_buf()
  if running(cur) then
    if not opts.profile or state.get(cur).profile == opts.profile then
      return cur
    end
  elseif state.get(cur) then
    -- 当前 Buffer 就是已退出的 Agent：明确拒绝，别把内容发给另一个 Agent。
    return nil
  end
  if opts.profile then
    local focused = state.last_focused(opts.profile)
    if running(focused) then
      return focused
    end
    return state.find_latest_alive(opts.profile)
  end
  local focused = state.last_focused()
  if running(focused) then
    return focused
  end
  return state.find_latest_alive_any()
end

---发送当前行（在普通 Buffer 中调用，发送到目标 Agent Buffer）。
---@param opts? { submit?: boolean, profile?: string } profile 用于多 Agent 场景定向发送
---@return boolean
function M.send_line(opts)
  opts = opts or {}
  local target = target_agent_bufnr(opts)
  if not target then
    notify("no running agent buffer to send to", vim.log.levels.WARN)
    return false
  end
  local line = vim.api.nvim_get_current_line()
  return M.send(line, { bufnr = target, submit = opts.submit })
end

---发送 Visual 选区（在普通 Buffer 中调用，发送到目标 Agent Buffer）。
---@param opts? { submit?: boolean, profile?: string }
---@return boolean
function M.send_visual(opts)
  opts = opts or {}
  local target = target_agent_bufnr(opts)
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
  return M.send(table.concat(lines, "\n"), { bufnr = target, submit = opts.submit })
end

---`:AgentBufferSend` 的实现：发送参数文本；给 range 时发送行范围；bang 表示回车提交。
---@param args string 命令参数（`opts.args`，保留原始空格）
---@param cmd? table `nvim_create_user_command` 的 opts（用 range / bang）
---@return boolean
function M.send_command(args, cmd)
  cmd = cmd or {}
  local target = target_agent_bufnr()
  if not target then
    notify("no running agent buffer to send to", vim.log.levels.WARN)
    return false
  end
  local text = args or ""
  if cmd.range and cmd.range > 0 then
    text = table.concat(vim.api.nvim_buf_get_lines(0, cmd.line1 - 1, cmd.line2, false), "\n")
  end
  if text == "" then
    notify("nothing to send (pass text or use a range)", vim.log.levels.WARN)
    return false
  end
  return M.send(text, { bufnr = target, submit = cmd.bang == true })
end

---当前 Buffer 是否为 Agent Buffer（只读判断，供用户插件/状态栏使用）。
---@param bufnr? integer 缺省为当前 Buffer
---@return boolean
function M.is_agent_buffer(bufnr)
  return state.get(bufnr or vim.api.nvim_get_current_buf()) ~= nil
end

---列出仍有效的 Agent Buffer（只读快照，不暴露内部状态表）。
---@return { bufnr: integer, profile: string, job_id: integer, status: string, exit_code: integer?, cwd: string?, started_at: number? }[]
function M.list()
  state.prune()
  local out = {}
  for bufnr, info in pairs(state.buffers) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      out[#out + 1] = {
        bufnr = bufnr,
        profile = info.profile,
        job_id = info.job_id,
        status = info.status,
        exit_code = info.exit_code,
        cwd = info.cwd,
        started_at = info.started_at,
      }
    end
  end
  table.sort(out, function(a, b)
    return (a.started_at or 0) < (b.started_at or 0)
  end)
  return out
end

---终端 Buffer 尾部的可见文本（最近 60 行，够覆盖一屏 TUI）。
---只读末尾窗口，避免 scrollback 很大时每次轮询都整段拷贝。
---@param bufnr integer
---@return string
local function screen_tail(bufnr)
  return table.concat(screen.tail(bufnr), "\n")
end

---等待发送的 timer：bufnr -> timer id（同一 Buffer 只保留一个，避免重复发路径）。
local ready_timers = {}

---等 Agent 显示出首屏（或匹配 profile.ready_pattern）后再发送文本。
---固定 sleep 不可靠：claude/codex 冷启动常超过 400ms，发早了会落进还没进入 raw mode 的 TUI 而丢失。
---轮询用 Neovim timer：至少等 ready_delay_ms，期间出现内容（或匹配 ready_pattern）就发，最多等到
---ready_timeout_ms 强制发送（Agent 可能不打印任何东西也已经在等输入）。
---@param bufnr integer
---@param text string
---@param submit? boolean
local function send_when_ready(bufnr, text, submit)
  local uv = vim.uv or vim.loop
  local opts = config.options
  local profile_name = (state.get(bufnr) or {}).profile
  local profile = profile_name and opts.profiles[profile_name] or {}
  local pattern = profile.ready_pattern
  -- 非法 Lua pattern 会让 timer 每 60ms 抛一次错，而且永远发不出去（stop() 执行不到）。
  -- 启动前先校验一次，非法就退化成「无 pattern」并提示用户。
  if pattern ~= nil and not is_valid_pattern(pattern) then
    notify(
      ("profile '%s': ready_pattern is not a valid Lua pattern, ignored: %s"):format(
        tostring(profile_name),
        tostring(pattern)
      ),
      vim.log.levels.WARN
    )
    pattern = nil
  end
  local min_delay = opts.ready_delay_ms or 150
  local timeout = opts.ready_timeout_ms or 4000
  local started = uv.now()
  -- bufnr 会被复用：只认启动时的那个 job，别把旧文件路径发给新 Agent。
  local token = (state.get(bufnr) or {}).job_id

  local timer_id
  local function stop()
    local id = ready_timers[bufnr]
    if id then
      pcall(vim.fn.timer_stop, id)
      ready_timers[bufnr] = nil
    end
  end
  local function stop_own()
    if timer_id and ready_timers[bufnr] == timer_id then
      pcall(vim.fn.timer_stop, timer_id)
      ready_timers[bufnr] = nil
    end
  end

  stop()
  timer_id = vim.fn.timer_start(60, function()
    -- 新一次 send_when_ready 已经换掉 timer 时，旧回调不能再停掉新的。
    if ready_timers[bufnr] ~= timer_id then
      return
    end
    -- timer 回调里抛错会每 60ms 刷一条，而且永远执行不到 stop()。
    local ok, err = pcall(function()
      local meta = state.get(bufnr)
      if not meta or meta.job_id ~= token then
        stop_own()
        return
      end
      local alive = meta.status == "running" and vim.api.nvim_buf_is_valid(bufnr)
      local elapsed = uv.now() - started
      local ready = false
      if elapsed >= min_delay then
        local tail = alive and screen_tail(bufnr) or ""
        -- 有 ready_pattern 就精确匹配；否则只要有实际内容（非空白）就算首屏已出。
        if pattern then
          ready = tail:find(pattern) ~= nil
        else
          ready = tail:find("%S") ~= nil
        end
      end
      if not alive or ready or elapsed >= timeout then
        stop_own()
        if alive then
          M.send(text, { bufnr = bufnr, submit = submit })
        end
      end
    end)
    if not ok then
      stop_own()
      notify("send_when_ready failed: " .. tostring(err), vim.log.levels.ERROR)
    end
  end, { ["repeat"] = -1 })
  ready_timers[bufnr] = timer_id
end

---在垂直分屏中打开 Agent，并把当前文件路径作为上下文发送给 Agent（不带行号）。
---注意：插件只发送文本，具体如何处理由 Agent 决定（pi 等可据此定位文件）。
---@param opts? { profile?: string, submit?: boolean }
---@return integer|nil
function M.open_current_file(opts)
  opts = opts or {}
  local file = vim.api.nvim_buf_get_name(0)
  local bufnr = M.open(opts.profile, { smods = { vertical = true } })
  if not bufnr then
    return nil
  end
  if file and file ~= "" then
    -- 等 Agent 打出首屏再发上下文（只发路径，不带行号）
    send_when_ready(bufnr, file, opts.submit)
  end
  return bufnr
end

---由另一个 Agent 派生一个 helper：默认不占窗口、不抢焦点，退出时把结果回报给父 Agent。
---初始 prompt 复用 open_current_file 的「等首屏再发」逻辑。
---@param profile_name string
---@param opts? { cwd?: string, prompt?: string, submit?: boolean, visible?: boolean, parent_token?: string }
---@return integer|nil bufnr
---@return string|nil err
function M.spawn(profile_name, opts)
  opts = opts or {}
  profile_name = profile_name or config.options.default_profile
  local profile = config.options.profiles[profile_name]
  if not profile or not profile.cmd or #profile.cmd == 0 then
    return nil, ("profile '%s' is not configured"):format(tostring(profile_name))
  end
  local parent = message.buffer_of_token(opts.parent_token)
  local bufnr = vim.api.nvim_create_buf(true, false)
  vim.bo[bufnr].bufhidden = "hide"
  vim.bo[bufnr].scrollback = config.options.scrollback
  -- 隐藏 helper 不进 :ls / bufferline：它属于父 Agent，人要看时用 spawn 返回的 bufnr。
  vim.bo[bufnr].buflisted = opts.visible == true
  wire_term_esc(bufnr, profile_name)
  wire_normal_scroll(bufnr)

  -- jobstart(term=true) 要求目标 Buffer 是当前的；nvim_buf_call 可以在不显示它的前提下
  -- 满足这个条件，于是 helper 不会抢走当前窗口。
  local ok, res = pcall(vim.api.nvim_buf_call, bufnr, function()
    local job_id, err = start_job_in_buffer(bufnr, profile_name, opts.cwd, {
      focus = false,
      parent_label = parent and message.label(parent) or nil,
      report_to = parent,
    })
    return { job_id = job_id, err = err }
  end)
  if not ok or type(res) ~= "table" or not res.job_id then
    if vim.api.nvim_buf_is_valid(bufnr) then
      pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
    end
    return nil, (not ok and tostring(res)) or (type(res) == "table" and res.err) or "failed to start"
  end

  if opts.visible then
    -- 窗口可能拒绝换 Buffer（winfixbuf、浮窗、太多窗口）：进程已经起来了，
    -- 提示用户但不要丢掉 helper。
    local ok_open = pcall(vim.cmd, "vertical sbuffer " .. bufnr)
    if not ok_open then
      notify(
        ("spawned %s but could not open it in a split"):format(message.label(bufnr) or profile_name),
        vim.log.levels.WARN
      )
    end
  end
  if opts.prompt and opts.prompt ~= "" then
    -- 和 tell 同一套清洗：ESC 会提前结束 bracketed paste
    local prompt = message.sanitize(opts.prompt)
    if prompt:find("%S") then
      send_when_ready(bufnr, prompt, opts.submit ~= false)
    end
  end
  return bufnr
end

function M.setup(opts)
  config.setup(opts)
  if vim.fn.has("nvim-0.13") == 0 then
    vim.notify_once(
      ("agent-buffer: requires Neovim 0.13+ (running %s); automatic file reload is unavailable")
        :format(tostring(vim.version())),
      vim.log.levels.WARN
    )
  end
  ensure_cleanup_wired()
  state.prune()
end

return M
