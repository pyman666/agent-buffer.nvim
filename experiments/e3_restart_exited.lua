-- E3: Can we jobstart a new job in an already exited terminal buffer?
-- Run: nvim --headless -u NONE -l experiments/e3_restart_exited.lua

local uv = vim.uv or vim.loop

local function log(msg)
  print("[E3] " .. msg)
end

-- Create a terminal buffer that runs a short-lived command
log("Creating terminal with a quick exit command...")
local buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_set_current_buf(buf)

local is_win = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
local cmd
if is_win then
  cmd = { "cmd.exe", "/c", "echo hello & exit /b 0" }
else
  cmd = { "sh", "-c", "echo hello; exit 0" }
end

local job_id = vim.fn.jobstart(cmd, {
  term = true,
  on_exit = function(_, code, _)
    log("on_exit called: code=" .. tostring(code))
  end,
})

log("job_id=" .. tostring(job_id))
if job_id <= 0 then
  log("FAIL: jobstart failed")
  vim.cmd("cq 1")
  return
end

-- Wait for the job to exit
vim.wait(3000, function()
  local st = vim.fn.jobwait({ job_id }, 0)[1]
  return st ~= -1 -- -1 means still running
end, 50)

local st_after = vim.fn.jobwait({ job_id }, 0)[1]
log("jobwait after wait: " .. tostring(st_after))

-- Check buffer state
log("bufnr=" .. tostring(buf) .. ", buftype=" .. tostring(vim.bo[buf].buftype) .. ", bufname=" .. vim.api.nvim_buf_get_name(buf))

-- Try to start a new job in the same buffer
log("Attempting to jobstart again in the same exited terminal buffer...")
local cmd2
if is_win then
  cmd2 = { "cmd.exe", "/c", "echo RESTARTED & timeout /t 1 >nul" }
else
  cmd2 = { "sh", "-c", "echo RESTARTED; sleep 1" }
end
local job_id2 = vim.fn.jobstart(cmd2, {
  term = true,
})

log("job_id2=" .. tostring(job_id2))
if job_id2 <= 0 then
  log("RESULT: Cannot restart in exited terminal buffer (jobstart returned " .. tostring(job_id2) .. ")")
else
  log("RESULT: jobstart succeeded with job_id2=" .. tostring(job_id2) .. " (unexpected?)")
  vim.wait(2000, function()
    return vim.fn.jobwait({ job_id2 }, 0)[1] ~= -1
  end, 50)
end

-- Alternative: create a new buffer and display in current window
log("---")
log("Alternative: create NEW buffer, set as current window buffer")
local buf2 = vim.api.nvim_create_buf(true, false)
vim.api.nvim_set_current_buf(buf2)
local job_id3 = vim.fn.jobstart({ "sh", "-c", "echo NEW_BUFFER_OK; sleep 1" }, { term = true })
log("job_id3=" .. tostring(job_id3) .. " in new buf=" .. tostring(buf2))
vim.wait(1500, function()
  return vim.fn.jobwait({ job_id3 }, 0)[1] ~= -1
end, 50)

log("E3 done. Check output above.")
vim.cmd("qa!")