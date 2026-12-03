-- E1: 在 Terminal Buffer 上 attach on_lines，Agent 输出时是否触发？
--     加防抖后对可刷新 Buffer 执行 checktime，能刷新文件吗？
--     漏刷的情况（写盘后不再有输出）有哪些？
-- Run: nvim --headless -u NONE -l experiments/e1_file_refresh.lua
-- Result record: experiments/e1_result.md

local function log(msg)
  print("[E1] " .. msg)
end

local is_win = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1

local function trim(s)
  return (s:gsub("%s+$", ""))
end

-- 1) 造一个真实文件，并在普通 Buffer 里打开（可刷新条件：loaded、buftype==""、未修改）
local tmpfile = vim.fn.tempname()
vim.fn.writefile({ "line1", "line2" }, tmpfile)
vim.cmd.edit(tmpfile)
local filebuf = vim.api.nvim_get_current_buf()
vim.bo[filebuf].autoread = true
vim.bo[filebuf].bufhidden = "hide"
log(("filebuf=%d buftype=%s modified=%s file=%s"):format(
  filebuf, vim.bo[filebuf].buftype, tostring(vim.bo[filebuf].modified), tmpfile))

-- 2) 创建 Terminal Buffer，运行一个“先写盘、后输出”的进程（模拟 Agent 改文件）
local termbuf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_set_current_buf(termbuf)

local on_lines_count = 0
local attach_ok, attach_err = pcall(vim.api.nvim_buf_attach, termbuf, false, {
  on_lines = function(...)
    on_lines_count = on_lines_count + 1
    log("  on_lines fired, count=" .. on_lines_count)
  end,
})
log("attach ok=" .. tostring(attach_ok) .. (attach_ok and "" or (" err=" .. tostring(attach_err))))

local cmd
if is_win then
  cmd = { "cmd.exe", "/c", "echo modified> \"" .. tmpfile .. "\" & echo agent-output-after-write" }
else
  cmd = { "sh", "-c", "echo modified> \"" .. tmpfile .. "\"; echo agent-output-after-write" }
end

local job_id = vim.fn.jobstart(cmd, { term = true })
log("job_id=" .. tostring(job_id))
if job_id <= 0 then
  log("FAIL: jobstart failed")
  vim.cmd("cq 1")
  return
end

vim.wait(5000, function()
  return vim.fn.jobwait({ job_id }, 0)[1] ~= -1
end, 50)
log("job exited. on_lines_count=" .. on_lines_count)

-- 3) 检查磁盘文件与 Buffer 内容是否不同（此时尚未 checktime）
local disk_line = trim(vim.fn.readfile(tmpfile)[1] or "")
local buf_line = trim(vim.api.nvim_buf_get_lines(filebuf, 0, 1, false)[1] or "")
log(("before checktime: disk=%q buf=%q same=%s"):format(disk_line, buf_line, tostring(disk_line == buf_line)))

-- 4) 模拟防抖后执行 checktime
local debounce_ms = 100
vim.wait(debounce_ms, function() return true end, 20)
vim.cmd.checktime()
vim.wait(300, function() return true end, 20)
local buf_line2 = trim(vim.api.nvim_buf_get_lines(filebuf, 0, 1, false)[1] or "")
log(("after checktime:  disk=%q buf=%q same=%s"):format(disk_line, buf_line2, tostring(disk_line == buf_line2)))
log("REFRESH_OK=" .. tostring(disk_line == buf_line2))

-- 5) 已修改的 Buffer 不应被覆盖
vim.api.nvim_buf_set_lines(filebuf, 0, 1, false, { "LOCAL_EDIT" })
vim.bo[filebuf].modified = true
local pre_edit_line = trim(vim.api.nvim_buf_get_lines(filebuf, 0, 1, false)[1] or "")
vim.cmd.checktime()
vim.wait(200, function() return true end, 20)
local post_edit_line = trim(vim.api.nvim_buf_get_lines(filebuf, 0, 1, false)[1] or "")
log(("modified buffer: pre=%q post=%q preserved=%s"):format(
  pre_edit_line, post_edit_line, tostring(post_edit_line == "LOCAL_EDIT")))
log("MODIFIED_PRESERVED=" .. tostring(post_edit_line == "LOCAL_EDIT"))

-- 6) 漏刷场景：Agent 只写盘、不再输出。on_lines 不会再触发，只能靠其他信号。
--    这里记录：写盘但无输出的情况下，仅靠 on_lines 无法刷新（预期 limitation）。
log("CASE: agent writes to disk but emits no further output -> on_lines stops firing; refresh relies on other triggers")

log("E1 done")
vim.cmd("qa!")
