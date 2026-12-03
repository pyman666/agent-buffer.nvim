-- E5（Phase 4 第一项任务）：向 Agent Terminal 发送多行文本，对比三种方式：
--   A) nvim_paste(text, true, -1)        —— Neovim 粘贴 API
--   B) chansend(job, "\27[200~..text.."\27[201~") —— 手动 bracketed paste
--   C) chansend(job, text)               —— 原始换行（计划里明言不要盲目用）
-- 子进程：node，raw mode（像 TUI Agent），把 stdin 收到的字节逐 chunk 追加写入 argv[1] 日志文件。
-- 注意：Windows jobstart 会把多行 node -e 脚本的引号/换行弄乱，故把子进程脚本写入文件再运行。
-- Run: nvim --headless -u NONE -l experiments/e5_send_experiment.lua

local function log(msg)
  print("[E5] " .. msg)
end

local CHILD_JS = [=[
const fs = require('fs');
const logfile = process.argv[1];
fs.appendFileSync(logfile, 'BOOT\n');
let raw = false;
try { process.stdin.setRawMode(true); raw = true; } catch (e) {
  fs.appendFileSync(logfile, 'ERR rawmode: ' + e.message + '\n');
}
process.stdin.resume();
process.stdin.on('data', d => {
  let s = d.toString('utf8');
  let esc = s.replace(/\x1b/g, '\\x1b').replace(/\r/g, '\\r').replace(/\n/g, '\\n');
  fs.appendFileSync(logfile, (raw ? '[raw] ' : '[cooked] ') + JSON.stringify(esc) + '\n');
});
]=]

-- 把子进程脚本写入临时 .js 文件，规避 Windows 内联参数引用问题
local childjs = vim.fn.tempname() .. ".js"
vim.fn.writefile(vim.split(CHILD_JS, "\n"), childjs)

local function run_method(label, send_fn)
  local logfile = vim.fn.tempname()
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_set_current_buf(buf)
  local job_id = vim.fn.jobstart({ "node", childjs, logfile }, { term = true })
  vim.wait(800, function() return true end, 20)

  local ok, err = pcall(send_fn, job_id)
  vim.wait(700, function() return true end, 20)
  vim.fn.jobstop(job_id)
  vim.wait(300, function() return true end, 20)

  log(("--- %s ---"):format(label))
  log(("  send ok=%s%s"):format(tostring(ok), (ok and "" or (" err=" .. tostring(err)))))
  if vim.fn.filereadable(logfile) == 1 then
    for _, line in ipairs(vim.fn.readfile(logfile)) do
      if line ~= "" then
        log("  " .. line)
      end
    end
  else
    log("  <no log> (child did not run?)")
  end
  vim.fn.delete(logfile)
end

local text = "line one\nline two\nline three"

run_method("A nvim_paste(text, true, -1)", function()
  return vim.api.nvim_paste(text, true, -1)
end)

run_method("B chansend \\27[200~..text..\\27[201~", function(job_id)
  vim.fn.chansend(job_id, "\27[200~" .. text .. "\27[201~")
  return true
end)

run_method("C chansend text (raw newlines)", function(job_id)
  vim.fn.chansend(job_id, text)
  return true
end)

vim.fn.delete(childjs)
log("E5 done")
vim.cmd("qa!")
