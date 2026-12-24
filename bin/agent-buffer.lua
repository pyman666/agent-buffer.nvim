-- agent-buffer 客户端：在 Agent 的终端里和同一 Neovim 中的其他 Agent 说话。
-- 由 bin/agent-buffer（sh）转发，用 `nvim -l` 运行，零外部依赖。
-- 连接地址与自身身份来自启动时注入的环境变量（AGENT_BUFFER_ADDR / AGENT_BUFFER_TOKEN）。
local function die(msg)
  io.stderr:write("agent-buffer: " .. msg .. "\n")
  os.exit(1)
end

local usage = [[
usage: agent-buffer <command> [args]

  list                          list agents in this Neovim
  whoami                        print your own target name
  tell <target> [message...]    send a message to another agent
  tell --all [message...]       send the message to every running agent but yourself
  read <target> [--lines N]     print the target's recent terminal output
  key <target> <key>            send one logical key (esc, ctrl-c, enter, ...)
  wait <target> [options]       wait until the target goes quiet, prints a match, or exits
  spawn <profile> [message...]  start another agent; it reports back on exit

target: profile name (claude), buffer (bufnr:3 / #3), or the name from a sender prefix (claude@3)
options:
  --stdin            read the message from stdin
  --all              tell: send to every running agent but yourself
  --force            send even if the target is showing a dialog
  --no-submit        type the message without pressing Enter
  --visible          spawn: open a split instead of staying hidden
  --cwd DIR          spawn: working directory for the helper
  --lines N          read: how many lines (default 40); wait: how many to watch (default 60)
  --match TEXT       wait: stop when the output contains TEXT
  --regex PATTERN    wait: stop when the output matches the Lua pattern
  --quiet-ms N       wait: stop after the output has been quiet this long (default 1000)
  --timeout MS       wait: give up after this long (default 120000)
  --help, -h         print this help
  --                 everything after this is message text

keys: esc, ctrl-c, ctrl-d, enter, tab, backspace, up, down, up-app, down-app
]]

-- nvim -l 把脚本路径放在 arg[0]，ipairs 只遍历真正的参数
local function argv()
  local out = {}
  for _, v in ipairs(_G.arg or {}) do
    out[#out + 1] = v
  end
  return out
end

local function call(req)
  local addr = vim.env.AGENT_BUFFER_ADDR
  if not addr or addr == "" then
    die("AGENT_BUFFER_ADDR is not set: run this inside an agent started by agent-buffer")
  end
  -- v:servername 也可能是 TCP 地址（--listen host:port / serverstart）；Windows 命名管道
  -- 与 Unix socket 路径都不是 host:port 形态。
  local mode = "pipe"
  if addr:match(":%d+$") and not addr:match("^[/\\%.~]") and not addr:match("^%a:[/\\]") then
    mode = "tcp"
  end
  local chan = vim.fn.sockconnect(mode, addr, { rpc = true })
  if chan == 0 then
    die("cannot connect to Neovim at " .. addr)
  end
  local ok, res = pcall(
    vim.fn.rpcrequest,
    chan,
    "nvim_exec_lua",
    "return require('agent-buffer.message').handle(...)",
    { req }
  )
  vim.fn.chanclose(chan)
  if not ok then
    die(tostring(res))
  end
  return res
end

-- 取值的选项：--lines 10 这种。其余 --xxx 都是开关。
local VALUE_OPTS = {
  ["--lines"] = true,
  ["--match"] = true,
  ["--regex"] = true,
  ["--quiet-ms"] = true,
  ["--timeout"] = true,
  ["--cwd"] = true,
}

local args = argv()
local rest, flags = {}, {}
local options_done = false
local i = 1
while i <= #args do
  local a = args[i]
  if options_done then
    rest[#rest + 1] = a
  elseif a == "--" then
    -- 之后全是消息文本：消息本身以 -- 开头时用它在前面断开
    options_done = true
  elseif VALUE_OPTS[a] then
    local value = args[i + 1]
    if value == nil then
      die(("option '%s' needs a value"):format(a))
    end
    flags[a] = value
    i = i + 1
  elseif a == "--stdin" or a == "--force" or a == "--no-submit" or a == "--visible" or a == "--all" then
    flags[a] = true
  elseif a == "--help" or (a == "-h" and #rest == 0) then
    flags[a] = true
  elseif a:sub(1, 2) == "--" then
    -- 不认识的选项必须报错：消息里的 --force 被当成选项会悄悄关掉弹窗保护
    die(("unknown option '%s'\n%s"):format(a, usage))
  else
    rest[#rest + 1] = a
  end
  i = i + 1
end

local command = rest[1]
if not command or flags["--help"] or flags["-h"] then
  print(usage)
  os.exit((command or flags["--help"] or flags["-h"]) and 0 or 1)
end

---数值选项：传了但不是数字就直接报错，别静默回退到默认值。
local function number_flag(name)
  local raw = flags[name]
  if raw == nil then
    return nil
  end
  local n = tonumber(raw)
  if not n then
    die(("%s needs a number, got '%s'"):format(name, tostring(raw)))
  end
  return n
end

local function message_text(from)
  local text = table.concat(rest, " ", from)
  if flags["--stdin"] then
    text = io.stdin:read("*a") or ""
  end
  if not text:find("%S") then
    die("this command needs a message (or --stdin)")
  end
  return text:gsub("\r\n", "\n")
end

if command == "list" then
  local res = call({ method = "list" })
  for _, a in ipairs(res.agents or {}) do
    print(("%-24s %-8s %s"):format(a.name, a.status, a.cwd or ""))
  end
elseif command == "whoami" then
  local res = call({ method = "whoami", token = vim.env.AGENT_BUFFER_TOKEN })
  if not res.ok then
    die(res.err)
  end
  print(res.me)
elseif command == "tell" and flags["--all"] then
  local res = call({
    method = "broadcast",
    text = message_text(2),
    token = vim.env.AGENT_BUFFER_TOKEN,
    submit = not flags["--no-submit"],
    force = flags["--force"] or nil,
  })
  if not res.ok then
    die(res.err)
  end
  local results = res.results or {}
  if #results == 0 then
    print("no other running agents")
    os.exit(0)
  end
  local failed = 0
  for _, r in ipairs(results) do
    if r.ok then
      print("sent to " .. r.name)
    else
      failed = failed + 1
      print(("failed: %s: %s"):format(r.name, tostring(r.err)))
    end
  end
  if failed > 0 then
    os.exit(1)
  end
elseif command == "tell" then
  local target = rest[2]
  if not target then
    die("tell needs a target (profile name or bufnr:N)\n" .. usage)
  end
  local res = call({
    method = "tell",
    target = target,
    text = message_text(3),
    token = vim.env.AGENT_BUFFER_TOKEN,
    submit = not flags["--no-submit"],
    force = flags["--force"] or nil,
  })
  if not res.ok then
    die(res.err)
  end
  print("sent to " .. res.to)
elseif command == "read" then
  local target = rest[2]
  if not target then
    die("read needs a target\n" .. usage)
  end
  local res = call({
    method = "read",
    target = target,
    lines = number_flag("--lines"),
  })
  if not res.ok then
    die(res.err)
  end
  print(res.text or "")
elseif command == "key" then
  local target, key = rest[2], rest[3]
  if not target or not key then
    die("key needs a target and a key name\n" .. usage)
  end
  local res = call({ method = "key", target = target, key = key })
  if not res.ok then
    die(res.err)
  end
  print("sent " .. key .. " to " .. res.to)
elseif command == "wait" then
  local target = rest[2]
  if not target then
    die("wait needs a target\n" .. usage)
  end
  local timeout = number_flag("--timeout") or 120000
  local quiet_ms = number_flag("--quiet-ms") or 1000
  local match = flags["--match"]
  local pattern = flags["--regex"]
  if match == "" then
    die("--match needs a non-empty value")
  end
  if pattern == "" then
    die("--regex needs a non-empty pattern")
  end
  if pattern then
    -- 非法 pattern 只应在参数阶段报一次，不能等到轮询里抛裸 Lua 错误
    local ok, perr = pcall(string.find, "", pattern)
    if not ok then
      die(("invalid --regex pattern: %s"):format(perr))
    end
  end
  local interval = 200
  local deadline = vim.uv.now() + timeout
  local last_text, last_change = nil, vim.uv.now()
  while true do
    local res = call({ method = "read", target = target, lines = number_flag("--lines") or 60 })
    if not res.ok then
      die(res.err)
    end
    local text = res.text or ""
    -- 先看匹配：目标打印完标记就退出时，`--match` 仍应报 matched 而不是 exited
    if match and text:find(match, 1, true) then
      print("matched")
      os.exit(0)
    end
    if pattern and text:find(pattern) then
      print("matched")
      os.exit(0)
    end
    -- 目标先退出了：正常返回，让调用方读最后的输出，而不是报「找不到 Agent」
    if res.status and res.status ~= "running" then
      print(("exited (code %s)"):format(tostring(res.exit_code)))
      os.exit(0)
    end
    if not match and not pattern then
      if text ~= last_text then
        last_text, last_change = text, vim.uv.now()
      elseif vim.uv.now() - last_change >= quiet_ms then
        -- 「安静」不是「完成」：Agent 思考超过 quiet_ms 时这里也会返回
        print("quiet")
        os.exit(0)
      end
    end
    if vim.uv.now() >= deadline then
      die(("timed out after %dms"):format(timeout))
    end
    -- 轮询留在 CLI 里：Neovim 端不需要任何定时器
    vim.wait(interval, function()
      return false
    end)
  end
elseif command == "spawn" then
  local profile = rest[2]
  if not profile then
    die("spawn needs a profile name\n" .. usage)
  end
  local text
  if flags["--stdin"] then
    text = io.stdin:read("*a")
    if text then
      text = text:gsub("\r\n", "\n")
      if not text:find("%S") then
        text = nil
      end
    end
  elseif #rest > 2 then
    text = table.concat(rest, " ", 3)
  end
  local cwd = flags["--cwd"]
  if cwd then
    -- 相对路径按调用方（Agent）的 cwd 解析：直接交给 Neovim 会按 Neovim 自己的 cwd 算错
    cwd = vim.fn.fnamemodify(cwd, ":p")
    if #cwd > 1 and cwd:match("[/\\]$") and not cwd:match("^%a:[/\\]$") then
      cwd = cwd:sub(1, -2)
    end
    if vim.fn.isdirectory(cwd) == 0 then
      die("--cwd is not a directory: " .. cwd)
    end
  end
  local res = call({
    method = "spawn",
    profile = profile,
    text = text,
    cwd = cwd,
    token = vim.env.AGENT_BUFFER_TOKEN,
    submit = not flags["--no-submit"],
    visible = flags["--visible"] or nil,
  })
  if not res.ok then
    die(res.err)
  end
  print("spawned " .. res.name)
else
  die(("unknown command '%s'\n%s"):format(command, usage))
end
