-- Phase 8 回归测试（headless，自断言）。
-- 覆盖：非法 dialog_pattern 的降级（不能每次按 <Esc> 都抛 Lua 错）、chansend 失败不能谎报成功、
--       发送目标「最近聚焦」优先于「最近启动」、profile.scroll_send 覆盖 j/k 边界转发、
--       :checkhealth 对 profile 字段的校验。
-- Run: nvim --headless -u NONE -l tests/phase8_regressions.lua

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

local ab = require("agent-buffer")
local state = require("agent-buffer.state")

local orig_notify = vim.notify
local orig_chansend = vim.fn.chansend

-- 1) 非法 dialog_pattern：不能每按一次 <Esc> 抛错，要降级成普通退出 Terminal Mode
local notices = {}
vim.notify = function(msg)
  notices[#notices + 1] = tostring(msg)
end
ab.setup({
  profiles = { bad = { cmd = long_cmd, dialog_pattern = "(" } },
  default_profile = "bad",
  auto_insert = false,
})
local bad_buf = ab.open("bad")
vim.notify = orig_notify
ok(bad_buf ~= nil, "opened a profile whose dialog_pattern is not a valid Lua pattern")
local joined_notices = table.concat(notices, "\n")
ok(joined_notices:find("dialog_pattern", 1, true) ~= nil, "invalid dialog_pattern is reported once")
local esc_map = vim.fn.maparg("<Esc>", "t", false, true)
ok(type(esc_map.callback) ~= "function", "invalid dialog_pattern degrades to a plain terminal-mode exit")
ok(esc_map.rhs == "<C-\\><C-n>", "degraded <Esc> still maps to <C-\\><C-n>")

-- 合法 + 非法混着写：保留合法的判据，回调不能抛错
ab.setup({
  profiles = { mixed = { cmd = long_cmd, dialog_pattern = { "(", "\\n>%s*搜索" } } },
  default_profile = "mixed",
  auto_insert = false,
})
local mixed_buf = ab.open("mixed")
ok(mixed_buf ~= nil, "opened a profile with a mixed pattern list")
local mixed_map = vim.fn.maparg("<Esc>", "t", false, true)
ok(type(mixed_map.callback) == "function", "valid pattern keeps the smart <Esc> handler")
ok(pcall(mixed_map.callback), "smart <Esc> handler does not throw on a mixed pattern list")

-- 2) chansend 失败不能谎报成功
ab.setup({
  profiles = { long = { cmd = long_cmd } },
  default_profile = "long",
  auto_insert = false,
})
local agent = ab.open("long")
ok(vim.b[agent].agent_buffer.status == "running", "agent running before the send checks")

notices = {}
vim.notify = function(msg)
  notices[#notices + 1] = tostring(msg)
end
vim.fn.chansend = function()
  return 0
end
ok(ab.send("hello", { bufnr = agent }) == false, "send() returns false when chansend refuses the data")
ok(#notices == 1 and notices[1]:find("not accepting input", 1, true) ~= nil, "send() reports the failed send")
notices = {}
ok(ab.scroll("up", { bufnr = agent, silent = true }) == false and #notices == 0,
  "silent scroll returns false without notifying")
notices = {}
vim.fn.chansend = function()
  error("E900: Invalid channel id")
end
ok(ab.send("hello", { bufnr = agent }) == false, "send() returns false when chansend throws")
ok(#notices == 1 and notices[1]:find("failed to send", 1, true) ~= nil, "send() reports the chansend error")
vim.fn.chansend = orig_chansend
vim.notify = orig_notify

-- 3) 发送目标：最近聚焦的 Agent 优先于最近启动的
ab.setup({
  profiles = { a = { cmd = long_cmd }, b = { cmd = long_cmd } },
  default_profile = "a",
  auto_insert = false,
})
local buf_a = ab.open("a")
local buf_b = ab.open("b")
ok(buf_a ~= nil and buf_b ~= nil and buf_a ~= buf_b, "two distinct agent buffers")
-- 回到 a：它成了「最近聚焦」的那个，但仍是最早启动的
vim.api.nvim_set_current_buf(buf_a)
ok(state.last_focused() == buf_a, "focus tracking records the agent buffer we just entered")
local normal = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(normal, 0, -1, false, { "the current line" })
vim.api.nvim_set_current_buf(normal)

local orig_send = ab.send
local target
ab.send = function(_, opts)
  target = opts.bufnr
  return true
end
ok(ab.send_line() == true, "send_line() from a normal buffer finds a target")
ok(target == buf_a, "send_line() prefers the most recently focused agent over the most recently started one")
target = nil
ok(ab.send_line({ profile = "b" }) == true and target == buf_b, "send_line({ profile }) targets that profile")
target = nil
ok(ab.send_line({ profile = "nope" }) == false and target == nil, "unknown profile has no target")
ab.send = orig_send

-- 4) profile.scroll_send 覆盖 j/k 到边界后的转发方式
ab.setup({
  profiles = { scroller = { cmd = long_cmd, scroll_send = "arrow" } },
  default_profile = "scroller",
  auto_insert = false,
})
local scroller = ab.open("scroller")
vim.api.nvim_set_current_buf(scroller)
vim.api.nvim_win_set_cursor(0, { vim.api.nvim_buf_line_count(scroller), 0 })
local sent_data
vim.fn.chansend = function(_, data)
  sent_data = data
  return 1
end
local j_map = vim.fn.maparg("j", "n", false, true)
ok(type(j_map.callback) == "function", "j has a buffer-local handler on an agent buffer")
sent_data = nil
j_map.callback()
ok(sent_data == "\27[B", "profile.scroll_send = 'arrow' drives j at the buffer end")

-- 显式配置的 normal_scroll_keys_send 优先于 profile.scroll_send
ab.setup({
  profiles = { scroller = { cmd = long_cmd, scroll_send = "arrow" } },
  default_profile = "scroller",
  auto_insert = false,
  normal_scroll_keys_send = "page",
})
sent_data = nil
vim.fn.maparg("j", "n", false, true).callback()
ok(sent_data == "\27[6~", "normal_scroll_keys_send wins over profile.scroll_send")
vim.fn.chansend = orig_chansend

-- 5) :checkhealth 把配置里的错报出来
local warnings = {}
local health = require("agent-buffer.health")
local orig_health_warn = vim.health and vim.health.warn
if vim.health then
  vim.health.warn = function(msg)
    warnings[#warnings + 1] = tostring(msg)
  end
end
ab.setup({
  profiles = {
    broken = {
      cmd = long_cmd,
      dialog_pattern = "(",
      input_marker = 42,
      dialog_patter = "typo",
      scroll_send = "nope",
    },
  },
  default_profile = "broken",
  auto_insert = false,
  normal_scroll_keys_send = "bogus",
})
local health_ok = pcall(health.check)
if vim.health then
  vim.health.warn = orig_health_warn
end
ok(health_ok, ":checkhealth agent-buffer runs without error")
local joined_warnings = table.concat(warnings, "\n")
ok(joined_warnings:find("dialog_pattern", 1, true) ~= nil, "health flags an invalid dialog_pattern")
ok(joined_warnings:find("input_marker", 1, true) ~= nil, "health flags a non-string input_marker")
ok(joined_warnings:find("dialog_patter", 1, true) ~= nil, "health flags a misspelled profile field")
ok(joined_warnings:find("scroll_send", 1, true) ~= nil, "health flags an invalid profile scroll_send")
ok(joined_warnings:find("normal_scroll_keys_send", 1, true) ~= nil, "health flags an invalid normal_scroll_keys_send")

if #failures == 0 then
  print(("Phase 8 regressions: ALL %d PASSED"):format(passed))
  vim.cmd("qa!")
else
  print(("Phase 8 regressions: %d passed, %d FAILED:"):format(passed, #failures))
  for _, f in ipairs(failures) do
    print("  - " .. f)
  end
  vim.cmd("cq 1")
end
