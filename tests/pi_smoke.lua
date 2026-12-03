-- 验证真实 Agent（pi）能在 Terminal Buffer 中启动并产生输出（Phase 1 可用原型目标）。
-- Run: nvim --headless -u NONE -l tests/pi_smoke.lua

local repo_root = vim.fn.getcwd()
vim.opt.rtp:prepend(repo_root)

local function log(msg)
  print("[pi-smoke] " .. msg)
end

local ab = require("agent-buffer")
-- Windows：npm CLI 的 sh 脚本不能直接 jobstart（E903），用 .cmd 变体。
local is_win = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
local pi_cmd = is_win and { "pi.cmd" } or { "pi" }
ab.setup({
  profiles = {
    pi = { cmd = pi_cmd, cwd = repo_root },
  },
  default_profile = "pi",
  auto_insert = false,
})

local buf = ab.open("pi")
if not buf then
  log("FAIL: open('pi') returned nil")
  vim.cmd("cq 1")
  return
end
local meta = vim.b[buf].agent_buffer
log(("buf=%d job_id=%d status=%s"):format(buf, meta.job_id, meta.status))

-- 等几秒，看是否有输出写入 terminal buffer
local output = ""
local deadline = vim.uv.now() + 8000
while vim.uv.now() < deadline do
  vim.wait(200)
  output = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local joined = table.concat(output, "\n")
  if #joined > 20 then
    break
  end
  -- 若 job 已退出，也停
  if vim.fn.jobwait({ meta.job_id }, 0)[1] ~= -1 then
    -- still running
  else
    break
  end
end

local joined = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
log("buffer has " .. #joined .. " chars of output")
log(("first lines: %s"):format(string.sub(joined:gsub("%s+", " "), 1, 200)))
log("job_alive=" .. tostring(vim.fn.jobwait({ meta.job_id }, 0)[1] == -1))

if #joined > 0 then
  log("PASS: pi produced output in terminal buffer")
  vim.cmd("qa!")
else
  log("FAIL: pi produced no output")
  vim.cmd("cq 1")
end
