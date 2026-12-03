-- E4: 对运行中的 Agent Buffer 执行 :bdelete / :bdelete! / :bwipeout!，
--      观察 job 是否停止、TermClose 是否触发、Buffer 是否卸载/删除。
-- Run: nvim --headless -u NONE -l experiments/e4_lifecycle.lua

local function log(msg)
  print("[E4] " .. msg)
end

-- 运行中的长进程（每 0.4s 输出一次，保证可确认存活）
local function start_long_job(bufnr)
  local cmd = { "cmd.exe", "/c", "for /l %i in (1,1,20) do @echo tick%i & ping -n 2 127.0.0.1 >nul" }
  local job_id
  job_id = vim.fn.jobstart(cmd, {
    term = true,
    on_exit = function(_, code, _)
      log("  [on_exit] job " .. tostring(job_id) .. " code=" .. tostring(code))
    end,
  })
  return job_id
end

local termclose_events = {}
local function arm_termclose(bufnr)
  termclose_events = {}
  vim.api.nvim_create_autocmd("TermClose", {
    buffer = bufnr,
    callback = function()
      table.insert(termclose_events, vim.v.event and vim.v.event.status or "?")
      log("  [TermClose] fired")
    end,
  })
end

local function job_alive(job_id)
  return vim.fn.jobwait({ job_id }, 0)[1] == -1
end

local function cleanup()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
end

local function scenario(name, action)
  cleanup()
  log(("--- %s ---"):format(name))
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_set_current_buf(buf)
  vim.bo[buf].bufhidden = "hide"
  local job_id = start_long_job(buf)
  arm_termclose(buf)
  vim.wait(600, function() return true end, 50) -- 让 job 起来
  local alive_before = job_alive(job_id)
  log("  job_id=" .. tostring(job_id) .. " alive_before=" .. tostring(alive_before) .. " bufloaded=" .. tostring(vim.api.nvim_buf_is_loaded(buf)))

  local ok, err = pcall(action, buf)
  if not ok then
    log("  action raised: " .. tostring(err))
  end

  vim.wait(1200, function() return true end, 50)
  local alive_after = job_alive(job_id)
  local valid = vim.api.nvim_buf_is_valid(buf)
  local loaded = valid and vim.api.nvim_buf_is_loaded(buf) or false
  log(("  after %s: alive=%s valid=%s loaded=%s termclose=%d"):format(name, tostring(alive_after), tostring(valid), tostring(loaded), #termclose_events))
end

-- 1) :bdelete（普通）
scenario("bdelete", function(_) vim.cmd("bdelete") end)
-- 2) :bdelete!
scenario("bdelete!", function(_) vim.cmd("bdelete!") end)
-- 3) :bwipeout!
scenario("bwipeout!", function(_) vim.cmd("bwipeout!") end)

log("E4 done")
vim.cmd("qa!")
