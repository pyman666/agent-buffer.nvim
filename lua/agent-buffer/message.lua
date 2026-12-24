-- Agent 之间的消息投递。
-- Neovim 自己就是 RPC server（v:servername 在启动时就有），Agent 用随插件分发的
-- bin/agent-buffer 客户端连回来，由本模块找到目标 Buffer 并 chansend 进去。
local config = require("agent-buffer.config")
local screen = require("agent-buffer.screen")
local state = require("agent-buffer.state")

local M = {}

local function agent_buffer()
  -- 调用时才取：init.lua 加载期就会 require 本模块，顶层互相 require 会拿到半成品。
  return require("agent-buffer")
end

---Neovim 的 RPC 地址（终端子进程的 $NVIM 指向它）。极少数情况下还没起 server 时按需启动。
---@return string|nil
function M.address()
  local addr = vim.v.servername
  if type(addr) == "string" and addr ~= "" then
    return addr
  end
  local ok, started = pcall(vim.fn.serverstart)
  if ok and type(started) == "string" and started ~= "" then
    return started
  end
  return nil
end

---客户端脚本路径（随插件目录分发）。Windows 用 .cmd，PowerShell/cmd 也能直接运行。
---@return string|nil
function M.cli_path()
  local name = vim.fn.has("win32") == 1 and "bin/agent-buffer.cmd" or "bin/agent-buffer"
  local ok, paths = pcall(vim.api.nvim_get_runtime_file, name, false)
  return ok and paths[1] or nil
end

---Agent 进程启动时注入的环境变量，让它能找回来话。
---@param token string 该 Agent 本次运行的唯一标识
---@return table<string, string>
function M.env(token)
  local addr = M.address()
  if not addr then
    return {}
  end
  local env = {
    AGENT_BUFFER_ADDR = addr,
    AGENT_BUFFER_TOKEN = token,
    AGENT_BUFFER_NVIM = vim.v.progpath,
  }
  local cli = M.cli_path()
  if cli then
    env.AGENT_BUFFER_CLI = cli
  end
  return env
end

---可投递的目标名：`profile@bufnr`（Bufnr 部分可直接作为 tell 的 target）。
---@param bufnr integer
---@return string|nil
function M.label(bufnr)
  local meta = state.get(bufnr)
  if not meta then
    return nil
  end
  return ("%s@%d"):format(meta.profile or "?", bufnr)
end

local function running(bufnr)
  local meta = bufnr and state.get(bufnr)
  return meta ~= nil
    and meta.status == "running"
    and meta.job_id ~= nil
    and vim.api.nvim_buf_is_valid(bufnr)
end

---token -> 该 Agent 的 Buffer（已退出的不算）。
---@param token string|nil
---@return integer|nil
function M.buffer_of_token(token)
  if type(token) ~= "string" or token == "" then
    return nil
  end
  for bufnr, meta in pairs(state.buffers) do
    if meta.token == token and running(bufnr) then
      return bufnr
    end
  end
  return nil
end

---target 解析：`bufnr:N` / `#N` 指 Buffer；`profile@N` 是消息前缀里的写法；
---其余按 profile 名，优先最近聚焦的、再取最近启动的。
---@param target string
---@return integer|nil
---@return string|nil err
local function resolve(target)
  target = tostring(target or "")
  local n = target:match("^bufnr:(%d+)$") or target:match("^#(%d+)$")
  if n then
    local bufnr = tonumber(n)
    if not running(bufnr) then
      return nil, ("no running agent in buffer %s"):format(n)
    end
    return bufnr
  end
  local name, at_n = target:match("^(.+)@(%d+)$")
  if name then
    local bufnr = tonumber(at_n)
    if not running(bufnr) or state.get(bufnr).profile ~= name then
      return nil, ("no running agent '%s'"):format(target)
    end
    return bufnr
  end
  local focused = state.last_focused(target)
  if running(focused) then
    return focused
  end
  local bufnr = state.find_latest_alive(target)
  if bufnr then
    return bufnr
  end
  return nil, ("no running agent '%s' (use 'list' to see targets)"):format(target)
end

---read 用的目标解析：优先存活 Agent，找不到时接受仍保留在 Buffer 里的已退出 Agent。
---@param target string
---@return integer|nil
---@return string|nil err
local function resolve_any(target)
  local bufnr = resolve(target)
  if bufnr then
    return bufnr
  end
  target = tostring(target or "")
  local n = target:match("^bufnr:(%d+)$") or target:match("^#(%d+)$")
  if n then
    local candidate = tonumber(n)
    if candidate and state.get(candidate) and vim.api.nvim_buf_is_valid(candidate) then
      return candidate
    end
    return nil, ("no agent in buffer %s"):format(n)
  end
  local name, at_n = target:match("^(.+)@(%d+)$")
  if name then
    local candidate = tonumber(at_n)
    local meta = candidate and state.get(candidate)
    if meta and meta.profile == name and vim.api.nvim_buf_is_valid(candidate) then
      return candidate
    end
    return nil, ("no agent '%s'"):format(target)
  end
  local latest, latest_started = nil, -1
  for candidate, meta in pairs(state.buffers) do
    if meta.profile == target and vim.api.nvim_buf_is_valid(candidate) then
      local started = meta.started_at or 0
      if started >= latest_started then
        latest, latest_started = candidate, started
      end
    end
  end
  if latest then
    return latest
  end
  return nil, ("no agent '%s' (use 'list' to see targets)"):format(target)
end

---仍存活的 Agent 列表，供发送方挑选收件人。
---@return { name: string, profile: string, bufnr: integer, status: string, cwd: string? }[]
function M.list()
  local out = {}
  for bufnr, meta in pairs(state.buffers) do
    if running(bufnr) then
      out[#out + 1] = {
        name = M.label(bufnr),
        profile = meta.profile,
        bufnr = bufnr,
        status = meta.status,
        cwd = meta.cwd,
      }
    end
  end
  table.sort(out, function(a, b)
    return a.bufnr < b.bufnr
  end)
  return out
end

---消息正文清洗：\r 归一成 \n，只保留 \n / \t，其余控制字符剥掉。
---ESC 会被接收方 TUI 当输入处理，也能提前结束 bracketed paste；tell 与 spawn 共用。
---@param text any
---@return string
function M.sanitize(text)
  local body = tostring(text or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
  return (body:gsub("%c", function(c)
    if c == "\n" or c == "\t" then
      return c
    end
    return ""
  end))
end

---向另一个 Agent 投递一条消息：多行走 bracketed paste，默认末尾回车提交。
---目标正在弹窗时拒绝（和 herdr 一样，别把字打进一个不接受输入的界面），`force` 可覆盖。
---@param target string profile 名、"profile@N"、"bufnr:N" 或 "#N"
---@param text string
---@param opts? { from_token?: string, submit?: boolean, force?: boolean }
---@return boolean ok
---@return string|nil err
---@return string|nil to 目标名（成功时）
function M.tell(target, text, opts)
  opts = opts or {}
  local body = M.sanitize(text)
  if not body:find("%S") then
    return false, "message is empty"
  end
  local bufnr, err = resolve(target)
  if not bufnr then
    return false, err
  end
  local sender = M.buffer_of_token(opts.from_token)
  if sender == bufnr then
    return false, "cannot send a message to yourself"
  end
  local meta = state.get(bufnr)
  local profile = config.options.profiles[meta.profile] or {}
  if not opts.force and screen.in_dialog(bufnr, profile) then
    return false,
      ("%s is showing a dialog (send with force = true, :AgentBufferTell!, or --force)"):format(
        M.label(bufnr)
      )
  end
  if sender then
    -- 标明来源：接收方要知道这是兄弟 Agent 的消息，不是人打的字。
    body = ("[from %s] %s"):format(M.label(sender), body)
  end
  local sent = agent_buffer().send(body, {
    bufnr = bufnr,
    submit = opts.submit ~= false,
    silent = true,
  })
  if not sent then
    return false, ("%s is not accepting input"):format(M.label(bufnr))
  end
  return true, nil, M.label(bufnr)
end

---把同一条消息发给所有运行中的 Agent（排除发送方自己），逐目标返回结果。
---@param text string
---@param opts? { from_token?: string, submit?: boolean, force?: boolean }
---@return { name: string, ok: boolean, err: string|nil }[]
function M.broadcast(text, opts)
  opts = opts or {}
  local sender = M.buffer_of_token(opts.from_token)
  -- 先快照目标：发送过程中目标可能退出，边遍历边改 state.buffers 会漏发或报错
  local targets = {}
  for bufnr in pairs(state.buffers) do
    if running(bufnr) and bufnr ~= sender then
      targets[#targets + 1] = bufnr
    end
  end
  local results = {}
  for _, bufnr in ipairs(targets) do
    local ok, err = M.tell(
      "#" .. bufnr,
      text,
      { from_token = opts.from_token, submit = opts.submit, force = opts.force }
    )
    results[#results + 1] = { name = M.label(bufnr) or ("?@" .. bufnr), ok = ok, err = err }
  end
  table.sort(results, function(a, b)
    return a.name < b.name
  end)
  return results
end

---客户端入口：bin/agent-buffer 通过 nvim_exec_lua 调用，参数走 msgpack，不拼接任何引号。
---@param req { method: string, target?: string, text?: string, token?: string, submit?: boolean, force?: boolean,
---             lines?: integer, key?: string, profile?: string, visible?: boolean, cwd?: string }
---@return table
function M.handle(req)
  req = req or {}
  if req.method == "tell" then
    local ok, err, to = M.tell(req.target, req.text, {
      from_token = req.token,
      submit = req.submit,
      force = req.force,
    })
    return ok and { ok = true, to = to } or { ok = false, err = err }
  elseif req.method == "broadcast" then
    return {
      ok = true,
      results = M.broadcast(req.text, {
        from_token = req.token,
        submit = req.submit,
        force = req.force,
      }),
    }
  elseif req.method == "read" then
    local bufnr, err = resolve_any(req.target)
    if not bufnr then
      return { ok = false, err = err }
    end
    local meta = state.get(bufnr) or {}
    local text, rerr = agent_buffer().read(bufnr, { lines = req.lines })
    if not text then
      return { ok = false, err = rerr }
    end
    return {
      ok = true,
      text = text,
      bufnr = bufnr,
      status = meta.status,
      exit_code = meta.exit_code,
    }
  elseif req.method == "key" then
    local bufnr, err = resolve(req.target)
    if not bufnr then
      return { ok = false, err = err }
    end
    local ok, kerr = agent_buffer().send_keys(bufnr, req.key, { silent = true })
    return ok and { ok = true, to = M.label(bufnr) } or { ok = false, err = kerr or "key not delivered" }
  elseif req.method == "spawn" then
    local bufnr, err = agent_buffer().spawn(req.profile, {
      cwd = req.cwd,
      prompt = req.text,
      submit = req.submit,
      visible = req.visible,
      parent_token = req.token,
    })
    return bufnr and { ok = true, name = M.label(bufnr) } or { ok = false, err = err }
  elseif req.method == "list" then
    return { ok = true, agents = M.list() }
  elseif req.method == "whoami" then
    local bufnr = M.buffer_of_token(req.token)
    if bufnr then
      return { ok = true, me = M.label(bufnr) }
    end
    for _, meta in pairs(state.buffers) do
      if req.token ~= nil and meta.token == req.token then
        return { ok = false, err = "this agent has exited" }
      end
    end
    return { ok = false, err = "not inside an agent buffer" }
  end
  return { ok = false, err = ("unknown method '%s'"):format(tostring(req.method)) }
end

return M
