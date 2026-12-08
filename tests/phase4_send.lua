-- Phase 4 发送 API 测试（headless，自断言）。
-- 覆盖：send() 的返回值契约、目标选择（当前 Agent Buffer / 最近运行中）、多行 bracketed paste 路径、
--       非 Agent Buffer / 已退出 Agent 的拒绝、send_line/send_visual 的目标解析。
-- 注：字节级送达在 headless 下难以观测（见 e5_result.md），此处验证 API 契约与状态判断。
-- Run: nvim --headless -u NONE -l tests/phase4_send.lua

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

local ab = require("agent-buffer")
ab.setup({
  profiles = { long = { cmd = long_cmd } },
  default_profile = "long",
  auto_insert = false,
})

-- 1) send() 到运行中的 Agent Buffer：true
local agent = ab.open("long")
ok(vim.b[agent].agent_buffer.status == "running", "agent running before send")
ok(ab.send("hello world", { bufnr = agent }) == true, "send() to running agent returns true")
ok(ab.send("line one\nline two\nline three", { bufnr = agent }) == true, "send() multi-line returns true (bracketed paste path)")

-- 2) send() 到非 Agent Buffer：false
local normal = vim.api.nvim_create_buf(false, true)
vim.api.nvim_set_current_buf(normal)
ok(ab.send("x", { bufnr = normal }) == false, "send() to non-agent buffer returns false")

-- 3) send() 无参时使用当前 Buffer；当前是普通 Buffer 时拒绝
vim.api.nvim_set_current_buf(normal)
ok(ab.send("x") == false, "send() with no bufnr on a normal buffer returns false")

-- 4) send_line 从普通 Buffer 发送到最近运行中的 Agent
vim.api.nvim_buf_set_lines(normal, 0, -1, false, { "the current line" })
vim.api.nvim_set_current_buf(normal)
ok(ab.send_line() == true, "send_line() from normal buffer targets running agent, returns true")

-- 5) kill 后 send() 拒绝
vim.api.nvim_set_current_buf(agent)
vim.fn.jobstop(vim.b[agent].agent_buffer.job_id)
vim.wait(1200, function() return vim.fn.jobwait({ vim.b[agent].agent_buffer.job_id }, 0)[1] ~= -1 end, 50)
ok(vim.b[agent].agent_buffer.status == "exited", "agent exited after jobstop")
ok(ab.send("x", { bufnr = agent }) == false, "send() to exited agent returns false")

-- 6) 无运行中 Agent 时 send_line 拒绝
vim.api.nvim_set_current_buf(normal)
ok(ab.send_line() == false, "send_line() with no running agent returns false")

-- 7) Exercise the actual Visual mapping and the selected text, not just the return value.
local ab2 = ab.open("long")
vim.api.nvim_set_current_buf(normal)
local wide = vim.fn.nr2char(0x4E2D)
vim.api.nvim_buf_set_lines(normal, 0, -1, false, { "a" .. wide .. "cdef", "ghijkl", "mnopqr" })
vim.cmd.runtime("plugin/agent-buffer.lua")
vim.keymap.set("x", "Q", "<Plug>(AgentBufferSendVisual)", { buffer = normal })

local original_send = ab.send
local sent, target
ab.send = function(text, opts)
  sent, target = text, opts.bufnr
  return true
end
local function select_and_send(keys)
  sent, target = nil, nil
  vim.api.nvim_feedkeys(vim.keycode(keys .. "Q"), "xt", false)
  return sent
end
ok(select_and_send("gg0vl") == "a" .. wide and target == ab2,
  "Visual mapping sends the current inclusive multibyte selection to the live agent")
ok(select_and_send("<Esc>2G02lvhh") == "ghi", "reversed selection does not reuse stale marks")
ok(select_and_send("<Esc>2G0Vj") == "ghijkl\nmnopqr", "linewise selection sends complete lines")
vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "xt", false)
sent = nil
ok(ab.send_visual() and sent == "ghijkl\nmnopqr", "send_visual uses the last selection outside Visual mode")
ok(select_and_send("2G0<C-v>jl") == "gh\nmn", "blockwise selection sends only selected columns")
vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "xt", false)
ab.send = original_send

if #failures == 0 then
  print(("Phase 4 send: ALL %d PASSED"):format(passed))
  vim.cmd("qa!")
else
  print(("Phase 4 send: %d passed, %d FAILED:"):format(passed, #failures))
  for _, f in ipairs(failures) do
    print("  - " .. f)
  end
  vim.cmd("cq 1")
end
