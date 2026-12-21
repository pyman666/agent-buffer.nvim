-- 功能测试（headless）。
-- 覆盖：send{submit}、:AgentBufferSend（参数 / range / bang）、profile 补全、list/is_agent_buffer、
--       state.prune、scroll silent、close_on_exit="always"、open_current_file 等首屏再发送、
--       非法 ready_pattern 的兜底、restart 与 close_on_exit 的交互、restart 前的 cmd 校验、
--       resolve_cmd 对相对路径 cmd 的 cwd 解析、notify_on_exit（hidden / always / 可见时不吵）。
-- Run: nvim --headless -u NONE -l tests/features.lua

local repo_root = vim.fn.getcwd()
vim.opt.rtp:prepend(repo_root)
vim.cmd.runtime("plugin/agent-buffer.lua")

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
local fail_cmd = is_win and { "cmd.exe", "/c", "exit 3" } or { "sh", "-c", "exit 3" }

local ab = require("agent-buffer")
local state = require("agent-buffer.state")
ab.setup({
  profiles = { long = { cmd = long_cmd, ready_pattern = "tick" } },
  default_profile = "long",
  auto_insert = false,
})

-- 1) send{submit}：回车补在 bracketed paste 之后
local agent = ab.open("long")
local orig_chansend = vim.fn.chansend
local sent_data
vim.fn.chansend = function(_, data)
  sent_data = data
  return 1
end
ok(ab.send("hello", { bufnr = agent, submit = true }) == true and sent_data == "hello\r",
  "send{submit=true} appends CR after single-line text")
ok(ab.send("a\nb", { bufnr = agent, submit = true }) == true
  and sent_data == "\27[200~a\nb\27[201~\r",
  "send{submit=true} appends CR after the bracketed-paste terminator")
ok(ab.send("plain", { bufnr = agent }) and sent_data == "plain",
  "send without submit stays paste-only")
vim.fn.chansend = orig_chansend

-- 2) profile 补全（内置 + 用户 profile）
local completions = vim.fn.getcompletion("AgentBuffer cl", "cmdline")
ok(vim.tbl_contains(completions, "claude"), "AgentBuffer completes built-in profile 'claude'")
ok(vim.tbl_contains(vim.fn.getcompletion("AgentBufferNew lo", "cmdline"), "long"),
  "AgentBufferNew completes user profile 'long'")

-- 3) :AgentBufferSend（参数 / range / bang）
local orig_send = ab.send
local sent_text, sent_opts
ab.send = function(text, opts)
  sent_text, sent_opts = text, opts or {}
  return true
end
vim.cmd("AgentBufferSend hello world")
ok(sent_text == "hello world" and not sent_opts.submit, ":AgentBufferSend passes the raw argument text")
vim.cmd("AgentBufferSend! hello")
ok(sent_text == "hello" and sent_opts.submit == true, ":AgentBufferSend! submits with Enter")
local normal = vim.api.nvim_create_buf(false, true)
vim.api.nvim_set_current_buf(normal)
vim.api.nvim_buf_set_lines(normal, 0, -1, false, { "one", "two", "three" })
vim.cmd("1,2AgentBufferSend")
ok(sent_text == "one\ntwo" and not sent_opts.submit, ":1,2AgentBufferSend sends the line range")
sent_text = nil
local original_notify = vim.notify
local notice
vim.notify = function(msg)
  notice = msg
end
vim.cmd("AgentBufferSend")
ok(sent_text == nil and notice and notice:find("nothing to send", 1, true),
  ":AgentBufferSend with no text and no range warns")
vim.notify = original_notify
ab.send = orig_send

-- 4) 只读 API：is_agent_buffer / list
ok(ab.is_agent_buffer(agent) == true, "is_agent_buffer() true for an agent buffer")
ok(ab.is_agent_buffer(normal) == false, "is_agent_buffer() false for a normal buffer")
local entry
for _, item in ipairs(ab.list()) do
  if item.bufnr == agent then
    entry = item
  end
end
ok(entry ~= nil and entry.profile == "long" and entry.status == "running" and entry.job_id ~= nil,
  "list() reports profile / status / job_id")

-- 5) list() 顺手 prune 掉失效 Buffer
local ghost = 99999
state.set(ghost, { profile = "long", status = "running", job_id = 1 })
for _, item in ipairs(ab.list()) do
  ok(item.bufnr ~= ghost, "list() prunes invalid buffer entries")
end
ok(state.get(ghost) == nil, "pruned entry is gone from state")

-- 6) scroll silent：Agent 退出后 j/k 不刷通知
vim.api.nvim_set_current_buf(agent)
vim.fn.jobstop(vim.b[agent].agent_buffer.job_id)
vim.wait(1500, function() return vim.b[agent].agent_buffer.status == "exited" end, 50)
local quiet = 0
vim.notify = function()
  quiet = quiet + 1
end
ok(ab.scroll("up", { bufnr = agent, silent = true }) == false, "silent scroll returns false when not running")
ok(quiet == 0, "silent scroll does not notify")
ok(ab.scroll("up", { bufnr = agent }) == false and quiet == 1,
  "explicit scroll still reports when not running")
vim.notify = original_notify

-- 7) close_on_exit = "always"：非 0 退出也关闭
ab.setup({
  profiles = { fail = { cmd = fail_cmd } },
  default_profile = "fail",
  close_on_exit = "always",
  auto_insert = false,
})
local fail_buf = ab.open("fail")
ok(fail_buf ~= nil, "opened the failing profile")
vim.wait(3000, function() return not vim.api.nvim_buf_is_valid(fail_buf) end, 50)
ok(not vim.api.nvim_buf_is_valid(fail_buf), "close_on_exit='always' closes the buffer on non-zero exit")

-- 8) close_on_exit = "success"：非 0 退出保留
ab.setup({
  profiles = { fail = { cmd = fail_cmd } },
  default_profile = "fail",
  close_on_exit = "success",
  auto_insert = false,
})
local kept_buf = ab.open("fail")
vim.wait(1500, function()
  local meta = kept_buf and vim.b[kept_buf].agent_buffer
  return meta and meta.status == "exited"
end, 50)
ok(vim.api.nvim_buf_is_valid(kept_buf) and vim.b[kept_buf].agent_buffer.exit_code ~= 0,
  "close_on_exit='success' keeps a crashed buffer")

-- 9) open_current_file：等首屏（ready_pattern）后再发送
ab.setup({
  profiles = { long = { cmd = long_cmd, ready_pattern = "NEVER_READY_XYZ" } },
  default_profile = "long",
  auto_insert = false,
  ready_delay_ms = 120,
  ready_timeout_ms = 700,
})
vim.cmd("enew")
local file_buf = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_name(file_buf, "ctx_file.lua")
local orig_send2 = ab.send
local captured_at, captured_text
ab.send = function(text)
  captured_at, captured_text = (vim.uv or vim.loop).now(), text
  return true
end
local started = (vim.uv or vim.loop).now()
local ctx_agent = ab.open_current_file()
ok(ctx_agent ~= nil, "open_current_file returns a buffer")
-- 用一个永不匹配的 pattern，保证各平台都走 ready_timeout_ms 兜底：Linux headless 的
-- 终端 Buffer 会拿到输出，Windows conpty 下恒为空，靠「恒为空」写测试就不跨平台了。
vim.wait(3000, function() return captured_at ~= nil end, 20)
ok(captured_text and captured_text:find("ctx_file.lua", 1, true) ~= nil,
  "open_current_file sends the current file path once the agent is ready")
ok(captured_at and (captured_at - started) >= 100,
  "open_current_file waits at least ready_delay_ms before sending")
ok(captured_at and (captured_at - started) >= 600,
  "open_current_file honors ready_timeout_ms instead of a fixed 400ms sleep")
ab.send = orig_send2

-- 10) 非法 ready_pattern：退化成「无 pattern」，不能每 60ms 抛一次错，也不能永远发不出去
ab.setup({
  profiles = { long = { cmd = long_cmd, ready_pattern = "[oops" } },
  default_profile = "long",
  auto_insert = false,
  ready_delay_ms = 100,
  ready_timeout_ms = 400,
})
local error_notices = {}
local orig_notify2 = vim.notify
vim.notify = function(msg, level, notify_opts)
  if level == vim.log.levels.ERROR then
    error_notices[#error_notices + 1] = msg
  end
  orig_notify2(msg, level, notify_opts)
end
vim.cmd("enew")
vim.api.nvim_buf_set_name(0, "bad_pattern_ctx.lua")
local orig_send3 = ab.send
local bad_pattern_text
ab.send = function(text)
  bad_pattern_text = text
  return true
end
local bad_agent = ab.open_current_file()
ok(bad_agent ~= nil, "open_current_file works with an invalid ready_pattern")
vim.wait(2500, function() return bad_pattern_text ~= nil end, 20)
ok(bad_pattern_text and bad_pattern_text:find("bad_pattern_ctx", 1, true) ~= nil,
  "invalid ready_pattern falls back to the timeout path")
ok(#error_notices == 0, "invalid ready_pattern does not spam Lua errors")
ab.send = orig_send3
vim.notify = orig_notify2

-- 11) close_on_exit="always" + restart：旧 Buffer 必须留着（主动停止不算崩溃）
-- 先收掉第 10 步的 Agent（此时 close_on_exit 仍是 false，避免它被当成崩溃删掉）
if bad_agent and vim.api.nvim_buf_is_valid(bad_agent) then
  pcall(vim.fn.jobstop, vim.b[bad_agent].agent_buffer.job_id)
  vim.wait(1000, function()
    local meta = vim.b[bad_agent].agent_buffer
    return meta and meta.status == "exited"
  end, 50)
end
ab.setup({
  profiles = { long = { cmd = long_cmd } },
  default_profile = "long",
  close_on_exit = "always",
  auto_insert = false,
})
local keep_old = ab.open("long")
local restarted = ab.restart()
ok(restarted ~= nil and restarted ~= keep_old, "restart creates a new buffer")
vim.wait(2000, function()
  local meta = keep_old and vim.b[keep_old].agent_buffer
  return meta and meta.status == "exited"
end, 50)
ok(vim.api.nvim_buf_is_valid(keep_old),
  "restart keeps the old buffer even with close_on_exit='always'")
ok(vim.api.nvim_buf_is_valid(restarted), "the restarted buffer is still alive")

-- 12) restart 先校验 cmd：新进程起不来时不能把旧进程白杀
ab.setup({
  profiles = { long = { cmd = { "definitely-not-an-agent-cli-xyz" } } },
  default_profile = "long",
  close_on_exit = false,
  auto_insert = false,
})
vim.api.nvim_set_current_buf(restarted)
local restarted_job = vim.b[restarted].agent_buffer.job_id
ok(ab.restart() == nil, "restart refuses when the profile command is not runnable")
ok(vim.fn.jobwait({ restarted_job }, 0)[1] == -1,
  "the running process survives a refused restart")

-- 13) resolve_cmd：带分隔符的相对路径按 profile.cwd 解析（jobstart 的 cwd），
-- 而不是 Neovim 的 cwd。否则 restart 会把能跑的相对路径 cmd 误判成不可运行。
local config = require("agent-buffer.config")
local probe_dir = vim.fn.tempname()
vim.fn.mkdir(probe_dir, "p")
local exe_src = vim.fn.exepath(is_win and "cmd.exe" or "sh")
local probe_name = "fake-agent" .. (is_win and ".exe" or "")
local probe_path = probe_dir .. "/" .. probe_name
local copied = exe_src ~= "" and vim.uv.fs_copyfile(exe_src, probe_path) ~= nil
if copied then
  pcall(vim.uv.fs_chmod, probe_path, 493) -- 0755
end
ok(copied, "probe executable copied into a temp dir")
ok(config.resolve_cmd("./" .. probe_name, probe_dir) ~= nil,
  "resolve_cmd resolves a relative cmd against the profile cwd")
ok(config.resolve_cmd("./" .. probe_name) == nil,
  "resolve_cmd does not resolve a relative cmd against Neovim's cwd")

-- 两个目录都有同名程序时，有 cwd 就必须选 cwd 下的那个：jobstart 也是按它启动的。
local other_dir = vim.fn.tempname()
vim.fn.mkdir(other_dir, "p")
local other_path = other_dir .. "/" .. probe_name
local copied_other = copied and vim.uv.fs_copyfile(probe_path, other_path) ~= nil
if copied_other then
  pcall(vim.uv.fs_chmod, other_path, 493)
end
local old_cwd = vim.fn.getcwd()
if copied_other then
  vim.cmd("cd " .. vim.fn.fnameescape(other_dir))
  local resolved = config.resolve_cmd("./" .. probe_name, probe_dir)
  local function norm(p)
    return p and vim.fn.fnamemodify(p, ":p"):gsub("\\", "/") or ""
  end
  ok(norm(resolved) == norm(probe_path), "resolve_cmd prefers the job cwd over Neovim's cwd")
  vim.cmd("cd " .. vim.fn.fnameescape(old_cwd))
end
vim.fn.delete(other_dir, "rf")
vim.fn.delete(probe_dir, "rf")

-- 14) restart 沿用创建 Buffer 时的 cwd，:cd 之后不换目录
local cwd_a = vim.fn.tempname() .. "-A"
local cwd_b = vim.fn.tempname() .. "-B"
vim.fn.mkdir(cwd_a, "p")
vim.fn.mkdir(cwd_b, "p")
ab.setup({
  profiles = { long = { cmd = long_cmd } },
  default_profile = "long",
  close_on_exit = false,
  auto_insert = false,
})
vim.cmd("cd " .. vim.fn.fnameescape(cwd_a))
local cwd_buf = ab.open("long")
local cwd_started = cwd_buf and vim.b[cwd_buf].agent_buffer.cwd
vim.cmd("cd " .. vim.fn.fnameescape(cwd_b))
local cwd_restarted = ab.restart()
ok(cwd_restarted ~= nil, "restart works after :cd")
ok(cwd_restarted and vim.b[cwd_restarted].agent_buffer.cwd == cwd_started,
  "restart keeps the cwd used when the old buffer was created")
if cwd_restarted then
  vim.api.nvim_set_current_buf(cwd_restarted)
  ab.kill()
  vim.wait(2000, function()
    local meta = vim.b[cwd_restarted] and vim.b[cwd_restarted].agent_buffer
    return meta and meta.status == "exited"
  end, 50)
end
vim.cmd("cd " .. vim.fn.fnameescape(old_cwd))
vim.fn.delete(cwd_a, "rf")
vim.fn.delete(cwd_b, "rf")

-- 14) notify_on_exit：默认 "hidden" —— Agent 在后台（没有窗口显示）退出时才通知
ab.setup({
  profiles = { fail = { cmd = fail_cmd } },
  default_profile = "fail",
  close_on_exit = false,
  notify_on_exit = "hidden",
  auto_insert = false,
})
local notices = {}
local orig_notify3 = vim.notify
vim.notify = function(msg, level)
  notices[#notices + 1] = { msg = msg, level = level }
end

local hidden_buf = ab.open("fail")
vim.cmd("enew") -- 挪开窗口：模拟「Agent 丢在后台跑」
vim.wait(3000, function() return #notices > 0 end, 50)
ok(
  #notices == 1
    and notices[1].msg:find("fail", 1, true) ~= nil
    and notices[1].msg:find("code 3", 1, true) ~= nil,
  "notify_on_exit='hidden' reports a background exit with the profile and exit code"
)
ok(notices[1] and notices[1].level == vim.log.levels.WARN,
  "a non-zero exit notifies at WARN level")

local shown_buf = ab.open("fail") -- 新开一个，并且留在窗口里
vim.wait(3000, function()
  local meta = vim.api.nvim_buf_is_valid(shown_buf) and vim.b[shown_buf].agent_buffer
  return meta and meta.status == "exited"
end, 50)
ok(#notices == 1, "a buffer that is on screen does not notify")

ab.setup({
  profiles = { fail = { cmd = fail_cmd } },
  default_profile = "fail",
  close_on_exit = false,
  notify_on_exit = "always",
  auto_insert = false,
})
local shown_buf2 = ab.open("fail")
vim.wait(3000, function()
  local meta = vim.api.nvim_buf_is_valid(shown_buf2) and vim.b[shown_buf2].agent_buffer
  return meta and meta.status == "exited"
end, 50)
ok(#notices == 2, "notify_on_exit='always' also notifies while the buffer is on screen")
vim.notify = orig_notify3

if #failures == 0 then
  print(("features: ALL %d PASSED"):format(passed))
  vim.cmd("qa!")
else
  print(("features: %d passed, %d FAILED:"):format(passed, #failures))
  for _, f in ipairs(failures) do
    print("  - " .. f)
  end
  vim.cmd("cq 1")
end
