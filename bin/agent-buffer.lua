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

target: profile name (claude), buffer (bufnr:3 / #3), or the name from a sender prefix (claude@3)
options:
  --stdin       read the message from stdin
  --force       send even if the target is showing a dialog
  --no-submit   type the message without pressing Enter
  --help, -h    print this help
  --            everything after this is message text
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

local args = argv()
local rest, flags = {}, {}
local options_done = false
for _, a in ipairs(args) do
  if options_done then
    rest[#rest + 1] = a
  elseif a == "--" then
    -- 之后全是消息文本：消息本身以 -- 开头时用它在前面断开
    options_done = true
  elseif a == "--stdin" or a == "--force" or a == "--no-submit" then
    flags[a] = true
  elseif a == "--help" or (a == "-h" and #rest == 0) then
    flags[a] = true
  elseif a:sub(1, 2) == "--" then
    -- 不认识的选项必须报错：消息里的 --force 被当成选项会悄悄关掉弹窗保护
    die(("unknown option '%s'\n%s"):format(a, usage))
  else
    rest[#rest + 1] = a
  end
end

local command = rest[1]
if not command or flags["--help"] or flags["-h"] then
  print(usage)
  os.exit((command or flags["--help"] or flags["-h"]) and 0 or 1)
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
elseif command == "tell" then
  local target = rest[2]
  if not target then
    die("tell needs a target (profile name or bufnr:N)\n" .. usage)
  end
  local text = table.concat(rest, " ", 3)
  if flags["--stdin"] then
    text = io.stdin:read("*a") or ""
  end
  if not text:find("%S") then
    die("tell needs a message (or --stdin)")
  end
  local res = call({
    method = "tell",
    target = target,
    text = text:gsub("\r\n", "\n"),
    token = vim.env.AGENT_BUFFER_TOKEN,
    submit = not flags["--no-submit"],
    force = flags["--force"] or nil,
  })
  if not res.ok then
    die(res.err)
  end
  print("sent to " .. res.to)
else
  die(("unknown command '%s'\n%s"):format(command, usage))
end
