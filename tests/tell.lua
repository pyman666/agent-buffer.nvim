-- Agent 间通信测试（headless）。
-- 覆盖：tell 的目标解析与拒绝（不存在 / 自己 / 弹窗 / 已退出）、来源标记、弹窗判据、
--       启动时注入的环境变量、RPC 入口与 bin/agent-buffer 客户端。
-- 注：headless 下终端 Buffer 的行内容恒为空，字节级送达无法观测，这里验证「发给了谁、发了什么」。
-- Run: nvim --headless -u NONE -l tests/tell.lua

local repo_root = vim.fn.getcwd()
vim.opt.rtp:prepend(repo_root)

local failures = {}
local passed = 0
local function ok(cond, name)
  if cond then
    passed = passed + 1
    print("[PASS] " .. name)
  else
    table.insert(failures, name)
    print("[FAIL] " .. name)
  end
end

local is_win = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
local long_cmd = is_win and { "cmd.exe", "/c", "for /l %i in (1,1,60) do @echo tick & ping -n 2 127.0.0.1 >nul" }
  or { "sh", "-c", "for i in $(seq 1 60); do echo tick; sleep 0.4; done" }

-- 启动即写文件退出：用来验证注入的环境变量，以及「目标已退出」的拒绝。
local env_file = vim.fn.tempname()
local env_lua = ("lua vim.fn.writefile({ vim.env.AGENT_BUFFER_ADDR or 'nil', vim.env.AGENT_BUFFER_TOKEN or 'nil', vim.env.AGENT_BUFFER_CLI or 'nil' }, [[%s]])"):format(env_file)

local ab = require("agent-buffer")
local message = require("agent-buffer.message")
local screen = require("agent-buffer.screen")

ab.setup({
  profiles = {
    long = { cmd = long_cmd },
    picky = { cmd = long_cmd, dialog_hint = "esc to close" },
    envp = { cmd = { vim.v.progpath, "--headless", "-u", "NONE", "-c", env_lua, "-c", "qa!" } },
  },
  default_profile = "long",
  auto_insert = false,
})
vim.cmd("source " .. vim.fn.fnameescape(repo_root .. "/plugin/agent-buffer.lua"))

-- open() 会复用同 profile 的存活 Buffer，两个 Agent 必须用 new()
local a = ab.open("long")
local b = ab.new("long")

-- 1) 目标解析：bufnr / #N / profile 名（最近聚焦的优先）
local sent = {}
local original_send = ab.send
ab.send = function(text, opts)
  sent[#sent + 1] = { text = text, opts = opts }
  return true
end

sent = {}
ok(message.tell("bufnr:" .. a, "hello") == true, "tell to bufnr target succeeds")
ok(sent[1].text == "hello" and sent[1].opts.bufnr == a, "tell addresses the requested buffer")
ok(sent[1].opts.submit == true, "tell submits by default")
ok(message.tell("#" .. a, "x", { submit = false }) == true and sent[2].opts.submit == false,
  "#N target works and submit = false is honored")

sent = {}
local ok_name = message.tell("long", "any")
ok(ok_name == true and sent[1].opts.bufnr == b, "profile name resolves to the most recently focused agent")
ok(message.tell("long@" .. a, "x") == true and sent[2].opts.bufnr == a, "profile@N target (the sender label) resolves")
ok(message.tell("long@999", "x") == false, "stale profile@N target is refused")

-- profile 名按「该 profile 最近聚焦」解析，不是全局最近聚焦
local c = ab.new("picky")
vim.api.nvim_set_current_buf(a)
vim.api.nvim_set_current_buf(c)
sent = {}
ok(message.tell("long", "x") == true and sent[1].opts.bufnr == a,
  "profile target follows the last focused agent of that profile")

local ok_missing, err_missing = message.tell("nosuch", "x")
ok(ok_missing == false and err_missing:find("no running agent"), "unknown target is refused")

sent = {}
local ok_empty, err_empty = message.tell("#" .. a, " \t\n ")
ok(ok_empty == false and err_empty:find("empty") and #sent == 0, "empty or whitespace-only message is refused")

-- 2) 来源标记与「发给自己」
local token_b = vim.b[b].agent_buffer.token
sent = {}
local ok_self, err_self = message.tell("#" .. b, "hi", { from_token = token_b })
ok(ok_self == false and err_self:find("yourself"), "tell refuses to send to the sender itself")

sent = {}
ok(message.tell("#" .. a, "ping", { from_token = token_b }) == true, "tell with sender token succeeds")
ok(sent[1].text == "[from long@" .. b .. "] ping", "message carries the sender label")

sent = {}
ok(message.tell("#" .. a, "hi\27[201~there\3\nnext", { from_token = token_b }) == true, "tell with control characters succeeds")
ok(sent[1] and not sent[1].text:find("\27", 1, true) and not sent[1].text:find("\3", 1, true)
  and sent[1].text:find("hi", 1, true) and sent[1].text:find("next", 1, true),
  "control characters are stripped, printable text and newlines kept")

-- 3) 弹窗守卫
local orig_in_dialog = screen.in_dialog
screen.in_dialog = function()
  return true
end
sent = {}
local ok_dialog, err_dialog = message.tell("#" .. a, "hi")
ok(ok_dialog == false and err_dialog:find("dialog"), "tell refuses a target showing a dialog")
ok(message.tell("#" .. a, "hi", { force = true }) == true, "force sends into a dialog")
sent = {}
vim.cmd("AgentBufferTell bufnr:" .. a .. " hi")
ok(#sent == 0, ":AgentBufferTell refuses a dialog target")
vim.cmd("AgentBufferTell! bufnr:" .. a .. " hi")
ok(#sent == 1 and sent[1].text == "hi" and sent[1].opts.bufnr == a, ":AgentBufferTell! sends into a dialog")
sent = {}
vim.cmd("AgentBufferTell bufnr:" .. a)
ok(#sent == 0, ":AgentBufferTell without text warns and does not send")
vim.cmd("AgentBufferTell nosuch hi")
ok(#sent == 0, ":AgentBufferTell to an unknown target does not send")
screen.in_dialog = orig_in_dialog

-- 4) 弹窗判据本身（终端 Buffer 行内容在 headless 下为空，用普通 Buffer 验证文本判据）
local scratch = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(scratch, 0, -1, false, { "history line", "  ", "esc to close" })
ok(screen.in_dialog(scratch, { dialog_hint = "Esc to close" }), "dialog_hint matches the buffer tail")
ok(screen.matches({ "", "> search", "" }, { "\n[ \t]*\n>[^\n]*\n[ \t]*\n" }), "dialog_pattern matches wrapped search line")
ok(not screen.in_dialog(scratch, { dialog_hint = { 7 } }), "malformed hint type is ignored, not fatal")

-- input_marker：光标左侧有输入框边框才算在输入框里
vim.api.nvim_set_current_buf(scratch)
vim.api.nvim_buf_set_lines(scratch, 0, -1, false, { "┃ > hello", "footer" })
vim.api.nvim_win_set_cursor(0, { 1, vim.str_byteindex("┃ > hello", 1) })
ok(screen.cursor_in_input_box(0, { "┃" }), "cursor left of the border counts as inside the input box")
vim.api.nvim_win_set_cursor(0, { 2, 0 })
ok(not screen.cursor_in_input_box(0, { "┃" }), "cursor elsewhere is outside the input box")
-- Normal 模式（光标是 Neovim 自己的）不参与判断，避免把滚动位置误判成弹窗
ok(not screen.in_dialog(scratch, { input_marker = "┃" }), "input_marker is ignored outside terminal mode")

sent = {}
ab.send = function()
  return false
end
local ok_refused, err_refused = message.tell("#" .. a, "hi")
ok(ok_refused == false and err_refused:find("not accepting input"), "tell reports a target that stops accepting input")
ab.send = original_send

-- 5) 启动时注入的环境变量
local envp = ab.open("envp")
ok(vim.wait(5000, function() return vim.fn.filereadable(env_file) == 1 end, 50), "env probe agent wrote its environment")
local env_lines = vim.fn.filereadable(env_file) == 1 and vim.fn.readfile(env_file) or {}
ok(env_lines[1] == message.address(), "AGENT_BUFFER_ADDR is the Neovim RPC address")
ok(env_lines[2] == (vim.b[envp] and vim.b[envp].agent_buffer.token), "AGENT_BUFFER_TOKEN is unique per agent")
ok(tostring(env_lines[3]):find("bin[/\\]agent%-buffer") ~= nil, "AGENT_BUFFER_CLI points at the client script")

-- 6) 已退出的 Agent 不能作为目标
vim.wait(5000, function()
  local meta = vim.b[envp] and vim.b[envp].agent_buffer
  return meta and meta.status == "exited"
end, 50)
ok(message.tell("#" .. envp, "x") == false, "tell to an exited agent is refused")

-- 7) RPC 入口（Agent 客户端走的就是这条路径）
local addr = message.address()
ok(type(addr) == "string" and addr ~= "", "Neovim exposes an RPC address")
local chan = vim.fn.sockconnect("pipe", addr, { rpc = true })
local function rpc(req)
  return vim.fn.rpcrequest(chan, "nvim_exec_lua", "return require('agent-buffer.message').handle(...)", { req })
end
local listed = rpc({ method = "list" })
local names = {}
for _, item in ipairs(listed.agents or {}) do
  names[item.name] = true
end
ok(listed.ok and names["long@" .. a] and names["long@" .. b], "rpc list returns the running agents")
ok(not names["envp@" .. envp], "rpc list omits exited agents")

local told = rpc({ method = "tell", target = "#" .. a, text = "via rpc", token = token_b })
ok(told.ok and told.to == "long@" .. a, "rpc tell reports the resolved target")

local me = rpc({ method = "whoami", token = token_b })
ok(me.ok and me.me == "long@" .. b, "rpc whoami resolves the sender")

local who_nil = rpc({ method = "whoami" })
ok(not who_nil.ok and who_nil.err:find("not inside"), "rpc whoami without a token is refused")
local exited_token = vim.b[envp] and vim.b[envp].agent_buffer and vim.b[envp].agent_buffer.token
local who_exited = rpc({ method = "whoami", token = exited_token })
ok(not who_exited.ok and who_exited.err:find("exited"), "rpc whoami reports an exited agent")

ok(rpc({ method = "nope" }).ok == false, "unknown rpc method is rejected")
vim.fn.chanclose(chan)

-- 8) 客户端脚本：与 Agent 里执行的是同一入口
local cli = repo_root .. "/bin/agent-buffer.lua"
-- 客户端要连回本进程，所以等待期间必须处理 RPC 请求：vim.system():wait() / vim.fn.system
-- 都不行（会死锁），只有 vim.wait 会处理。输出用 buffered 回调在退出时一次取回。
local function run_cli(args, prefix)
  local saved_addr, saved_token = vim.env.AGENT_BUFFER_ADDR, vim.env.AGENT_BUFFER_TOKEN
  vim.env.AGENT_BUFFER_ADDR = addr
  vim.env.AGENT_BUFFER_TOKEN = token_b
  local argv = {}
  vim.list_extend(argv, prefix or { vim.v.progpath, "-u", "NONE", "-l", cli })
  vim.list_extend(argv, args)
  local code, stdout, stderr
  vim.fn.jobstart(argv, {
    stdout_buffered = true,
    stderr_buffered = true,
    on_stdout = function(_, data)
      stdout = data
    end,
    on_stderr = function(_, data)
      stderr = data
    end,
    on_exit = function(_, c)
      code = c
    end,
  })
  vim.wait(30000, function()
    return code ~= nil
  end, 20)
  vim.env.AGENT_BUFFER_ADDR, vim.env.AGENT_BUFFER_TOKEN = saved_addr, saved_token
  return {
    code = code,
    output = table.concat(stdout or {}, "\n") .. table.concat(stderr or {}, "\n"),
  }
end

local list_out = run_cli({ "list" })
ok(list_out.code == 0 and list_out.output:find("long@" .. a), "cli list prints running agents")

local who_out = run_cli({ "whoami" })
ok(who_out.code == 0 and vim.trim(who_out.output) == "long@" .. b, "cli whoami prints the caller")

local tell_out = run_cli({ "tell", "#" .. a, "hello", "from", "cli" })
ok(tell_out.code == 0 and tell_out.output:find("sent to long@" .. a), "cli tell delivers and reports the target")

sent = {}
ab.send = function(text, opts)
  sent[#sent + 1] = { text = text, opts = opts }
  return true
end
local nosubmit_out = run_cli({ "tell", "#" .. a, "--no-submit", "hold" })
local dash_h_out = run_cli({ "tell", "#" .. a, "-h" })
ab.send = original_send
ok(nosubmit_out.code == 0 and sent[1] and sent[1].opts.submit == false, "cli --no-submit reaches the server")
ok(dash_h_out.code == 0 and sent[2] and sent[2].text:find("%-h$") ~= nil,
  "cli -h after the target is treated as message text")

local tell_help_out = run_cli({ "tell", "#" .. a, "--help" })
ok(tell_help_out.code == 0 and tell_help_out.output:find("usage:"), "cli --help is recognized after a command")
local help_out = run_cli({ "--help" })
ok(help_out.code == 0 and help_out.output:find("usage:"), "cli --help prints usage and exits cleanly")
local short_help_out = run_cli({ "-h" })
ok(short_help_out.code == 0 and short_help_out.output:find("usage:"), "cli -h prints usage and exits cleanly")
local usage_out = run_cli({})
ok(usage_out.code ~= 0, "cli without a command fails")

local bad_out = run_cli({ "tell", "nosuch", "x" })
ok(bad_out.code ~= 0 and bad_out.output:find("no running agent"), "cli tell reports target errors on stderr")

local bad_opt = run_cli({ "tell", "#" .. a, "--bogus", "x" })
ok(bad_opt.code ~= 0 and bad_opt.output:find("unknown option"), "cli rejects unknown options instead of swallowing them")

local after_dashes = run_cli({ "tell", "#" .. a, "--", "--force", "is", "text" })
ok(after_dashes.code == 0, "cli -- separator passes option-like text as the message")

if not is_win then
  local shim_out = run_cli({ "whoami" }, { repo_root .. "/bin/agent-buffer" })
  ok(shim_out.code == 0 and vim.trim(shim_out.output) == "long@" .. b, "sh shim forwards to the lua client")
else
  local cmd_out = run_cli({ "whoami" }, { "cmd.exe", "/c", repo_root .. "/bin/agent-buffer.cmd" })
  ok(cmd_out.code == 0 and vim.trim(cmd_out.output) == "long@" .. b, "cmd shim forwards to the lua client")
end

if #failures == 0 then
  print(("tell: ALL %d PASSED"):format(passed))
  vim.cmd("qa!")
else
  print(("tell: %d passed, %d FAILED:"):format(passed, #failures))
  for _, f in ipairs(failures) do
    print("  - " .. f)
  end
  vim.cmd("cq 1")
end
