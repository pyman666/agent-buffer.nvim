-- 实验对象：Neovim Terminal Buffer 是否随窗口 resize 自适应（bug #3）。
-- 方法：终端里跑一个 node 脚本，打印 stdout 的 columns/rows（TUI 视角尺寸）；
--       resize 窗口后再打印一次，对比是否变化。
-- Run: nvim --headless -u NONE -l experiments/e6_resize.lua

local repo = vim.fn.getcwd()
vim.opt.rtp:prepend(repo)

-- node 脚本：启动打印一次尺寸；轮询发现变化再打印。
-- 用 getWindowSize()（Windows 下 process.stdout.columns 常为 undefined）。
local node_script = table.concat({
  "let last='';",
  "function sz(){try{return process.stdout.getWindowSize().join('x')}catch(e){return 'err'}}",
  "function p(t){process.stdout.write(t+'\\n')}",
  "p('init '+sz());",
  "setInterval(function(){var s=sz();if(s!==last){last=s;p('now '+s)}},150);",
}, " ")

local script_path = repo .. "/experiments/_e6_probe.js"
local f = io.open(script_path, "w")
f:write(node_script)
f:close()

-- 1) 创建终端（分屏，模拟实际使用）
vim.cmd("vsplit")
local win = vim.api.nvim_get_current_win()
local bufnr = vim.api.nvim_create_buf(true, false)
vim.api.nvim_set_current_buf(bufnr)
vim.bo[bufnr].bufhidden = "hide"
local job_id = vim.fn.jobstart({ "node", script_path }, { term = true })

local function read_screen()
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  return table.concat(lines, " | ")
end

vim.wait(1200) -- 等首次输出
print("=== after open ===")
print(read_screen())
print("win width before =", vim.api.nvim_win_get_width(win))

-- 2) resize 窗口
vim.api.nvim_win_set_width(win, 100)
vim.wait(800) -- 等轮询发现变化
print("=== after resize to 100 ===")
print("win width now =", vim.api.nvim_win_get_width(win))
print(read_screen())

-- 3) 再缩回去
vim.api.nvim_win_set_width(win, 40)
vim.wait(800)
print("=== after resize to 40 ===")
print("win width now =", vim.api.nvim_win_get_width(win))
print(read_screen())

vim.fn.jobstop(job_id)
vim.wait(100)
os.remove(script_path)
vim.cmd("qa!")
