-- Phase 2 生命周期验收测试（headless，自断言）。
-- 覆盖 dev-plan.md Phase 2 验收标准：
--   - 同一 profile 的两个 Buffer 独立运行；重启其中一个不影响另一个。
--   - Restart 后旧 Buffer 保持完整，其他 Window 不受影响。
--   - kill / 强制删除（bdelete!）不报错，内部状态被清理。
-- Run: nvim --headless -u NONE -l tests/phase2_lifecycle.lua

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
local state = require("agent-buffer.state")
ab.setup({
  profiles = { long = { cmd = long_cmd } },
  default_profile = "long",
  auto_insert = false,
})

local function alive(jid)
  return vim.fn.jobwait({ jid }, 0)[1] == -1
end

-- 1) 同一 profile 两个实例独立运行（open 会复用存活的 Buffer，第二个实例用 new）
local b1 = ab.open("long")
local b2 = ab.new("long")
ok(b1 ~= b2, "two instances of same profile get distinct buffers")
ok(vim.b[b1].agent_buffer and vim.b[b1].agent_buffer.status == "running", "instance 1 running")
ok(vim.b[b2].agent_buffer and vim.b[b2].agent_buffer.status == "running", "instance 2 running")
local j1 = vim.b[b1].agent_buffer.job_id
local j2 = vim.b[b2].agent_buffer.job_id
ok(j1 ~= j2, "distinct job ids")

-- 2) kill 一个，另一个不受影响
vim.api.nvim_set_current_buf(b1)
ok(ab.kill() == true, "kill() returns true on running job")
vim.wait(1500, function() return not alive(j1) end, 50)
ok(not alive(j1), "job 1 stopped after kill")
ok(alive(j2), "job 2 still running (independent)")
ok(vim.b[b2].agent_buffer.status == "running", "instance 2 status still running")

-- 3) restart 默认先停掉旧进程，再在新 Buffer 里启动；旧 Buffer 保留（可回看）
vim.api.nvim_set_current_buf(b2)
local old_b2 = b2
local new_b = ab.restart()
ok(new_b ~= nil and new_b ~= old_b2, "restart returns a new buffer")
ok(vim.api.nvim_buf_is_valid(old_b2), "old buffer still valid after restart")
ok(vim.b[new_b].agent_buffer and vim.b[new_b].agent_buffer.status == "running", "new buffer running after restart")
vim.wait(1500, function() return not alive(j2) end, 50)
ok(not alive(j2), "restart stops the old process by default")

-- 3b) kill_old = false：保留当前进程（等同 :AgentBufferNew），不会变成「同时开两个」
vim.api.nvim_set_current_buf(new_b)
local j_new = vim.b[new_b].agent_buffer.job_id
local extra_b = ab.restart({ kill_old = false })
ok(extra_b ~= nil and extra_b ~= new_b, "restart(kill_old=false) still returns a new buffer")
ok(alive(j_new), "restart(kill_old=false) keeps the current process running")

-- 4) 强制删除运行中的 Agent Buffer（E4）：不报错，状态被清理，job 被杀
local b3 = ab.open("long")
local j3 = vim.b[b3].agent_buffer.job_id
ok(state.get(b3) ~= nil, "state entry exists before bdelete!")
local ok_del, err = pcall(vim.api.nvim_buf_delete, b3, { force = true })
ok(ok_del, "bdelete! on running agent buffer does not error" .. (err and (" (" .. tostring(err) .. ")") or ""))
vim.wait(1500, function() return not alive(j3) end, 50)
ok(not alive(j3), "forced delete killed the job")
ok(state.get(b3) == nil, "state entry cleaned up after forced delete")

-- 5) 清理所有剩余 Agent Buffer（b2 / new_b / extra_b 仍在运行）
for _, b in ipairs({ b2, new_b, extra_b }) do
  if vim.api.nvim_buf_is_valid(b) then
    pcall(vim.api.nvim_buf_delete, b, { force = true })
  end
end
vim.wait(500)

if #failures == 0 then
  print(("Phase 2 lifecycle: ALL %d PASSED"):format(passed))
  vim.cmd("qa!")
else
  print(("Phase 2 lifecycle: %d passed, %d FAILED:"):format(passed, #failures))
  for _, f in ipairs(failures) do
    print("  - " .. f)
  end
  vim.cmd("cq 1")
end
