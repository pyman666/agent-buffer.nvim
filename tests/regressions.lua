-- 回归测试（headless）。
-- 覆盖：非法 dialog_pattern / input_marker / dialog_hint 的降级（不能每次按 <Esc> 都抛 Lua 错）、
--       chansend 失败不能谎报成功、send("") + submit 必须真的按回车、已退出的 Agent Buffer
--       不回落到别的 Agent、发送目标「最近聚焦」优先于「最近启动」、
--       profile.scroll_send 覆盖 j/k 边界转发、cmd[1] 在 jobstart 前走 resolve_cmd、
--       :checkhealth 对 profile 字段的校验。
-- Run: nvim --headless -u NONE -l tests/regressions.lua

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

-- 6) health：0.13 的 autoread 前提（runtime plugin 是否加载）与已移除配置项的提示
--    这一节同时锁住一个隐含契约：health 的「已移除」提示靠 config.options 保留未知键，
--    哪天 setup 改成白名单过滤，下面的断言会先挂。
ab.setup({ refresh_debounce_ms = 200, refresh_flush_grace_ms = 600 })
local cfg = require("agent-buffer.config")
ok(cfg.options.refresh_debounce_ms == 200 and cfg.options.refresh_flush_grace_ms == 600,
  "setup keeps removed options in config.options (health warn depends on this)")

local function capture_health()
  local out = {}
  local h = vim.health
  local orig = { start = h.start, ok = h.ok, warn = h.warn, error = h.error, info = h.info }
  h.start = function() end
  h.ok = function(msg) out[#out + 1] = "ok " .. tostring(msg) end
  h.warn = function(msg) out[#out + 1] = "warn " .. tostring(msg) end
  h.error = function(msg) out[#out + 1] = "err " .. tostring(msg) end
  h.info = function(msg) out[#out + 1] = "info " .. tostring(msg) end
  local ran = pcall(health.check)
  for k, v in pairs(orig) do
    if v then
      h[k] = v
    end
  end
  return ran, table.concat(out, "\n")
end

local ran, health_out = capture_health()
ok(ran, "health.check still runs with removed options in the config")
ok(health_out:find("refresh_debounce_ms", 1, true) ~= nil, "health flags removed option refresh_debounce_ms")
ok(health_out:find("refresh_flush_grace_ms", 1, true) ~= nil, "health flags removed option refresh_flush_grace_ms")

-- '-u NONE' 下 runtime 的 plugin/autoread.lua 不会加载：'autoread' 仍是 on，但 watcher 不存在，
-- 这时必须报 error，而不是因为 vim.o.autoread 为 true 就报 ok。
if vim.g.loaded_autoread == nil then
  ok(health_out:find("plugin/autoread.lua", 1, true) ~= nil, "health reports the missing autoread runtime plugin")
  ok(health_out:find("'autoread' is on", 1, true) == nil, "health does not claim autoread works without the watcher")

  -- 加载 runtime 插件后应转为 ok
  if pcall(vim.cmd, "runtime plugin/autoread.lua") and vim.g.loaded_autoread ~= nil then
    local _, after = capture_health()
    ok(after:find("'autoread' is on", 1, true) ~= nil, "health reports autoread ok once the runtime plugin is loaded")
  else
    print("[SKIP] runtime plugin/autoread.lua not found; skipping the loaded case")
  end
else
  print("[SKIP] runtime plugin/autoread.lua already loaded; skipping the missing case")
end

-- 7) input_marker / dialog_hint 混入非字符串：过滤掉非字符串项，<Esc> 判据不能抛错
notices = {}
vim.notify = function(msg)
  notices[#notices + 1] = tostring(msg)
end
ab.setup({
  profiles = { badhint = { cmd = long_cmd, dialog_hint = { 7 }, input_marker = { "┃", 8 } } },
  default_profile = "badhint",
  auto_insert = false,
})
local badhint_buf = ab.open("badhint")
vim.notify = orig_notify
ok(badhint_buf ~= nil, "opened a profile whose dialog_hint/input_marker contain non-strings")
local hint_notices = table.concat(notices, "\n")
ok(hint_notices:find("dialog_hint", 1, true) ~= nil, "non-string dialog_hint is reported")
ok(hint_notices:find("input_marker", 1, true) ~= nil, "non-string input_marker is reported")
local hint_map = vim.fn.maparg("<Esc>", "t", false, true)
ok(type(hint_map.callback) == "function", "a partially valid input_marker still gives the smart <Esc> handler")
ok(pcall(hint_map.callback), "smart <Esc> handler survives a mixed-type dialog_hint")

-- 8) send("") + submit：这是「只按回车」，不能当成空操作
ab.setup({ profiles = { enter = { cmd = long_cmd } }, default_profile = "enter", auto_insert = false })
local enter_buf = ab.open("enter")
local enter_sent
vim.fn.chansend = function(_, data)
  enter_sent = data
  return 1
end
enter_sent = nil
ok(ab.send("", { bufnr = enter_buf, submit = true }) == true, 'send("") with submit reports success')
ok(enter_sent == "\r", 'send("") with submit sends a bare carriage return')
enter_sent = "untouched"
ok(ab.send("", { bufnr = enter_buf }) == true and enter_sent == "untouched", 'send("") without submit sends nothing')
vim.fn.chansend = orig_chansend

-- 9) 当前 Buffer 是已退出的 Agent：拒绝，不回落到别的 Agent
ab.setup({
  profiles = { old = { cmd = long_cmd }, fresh = { cmd = long_cmd } },
  default_profile = "old",
  auto_insert = false,
})
local old_buf = ab.open("old")
local fresh_buf = ab.open("fresh")
ok(old_buf ~= nil and fresh_buf ~= nil and old_buf ~= fresh_buf, "two distinct agent buffers for the exited-agent check")
state.get(old_buf).status = "exited"
vim.api.nvim_set_current_buf(old_buf)
notices = {}
vim.notify = function(msg)
  notices[#notices + 1] = tostring(msg)
end
local sent_to
ab.send = function(_, opts)
  sent_to = opts and opts.bufnr
  return true
end
ok(ab.send_line() == false and sent_to == nil, "send_line() from an exited agent buffer refuses instead of retargeting")
ok(#notices == 1 and notices[1]:find("no running agent buffer", 1, true) ~= nil, "the refusal is reported")
notices = {}
sent_to = nil
ok(ab.send_line({ profile = "fresh" }) == false and sent_to == nil,
  "an explicit profile does not bypass the exited-agent refusal")
ab.send = orig_send
vim.notify = orig_notify

-- 10) cmd[1] 必须在 jobstart 之前走 resolve_cmd：只在 health/restart 校验会出现
--     「health 绿、打开即失败」，Windows 上尤其明显（npm CLI 只有 .cmd 变体）。
local cfg_mod = require("agent-buffer.config")
local orig_resolve = cfg_mod.resolve_cmd
local orig_jobstart = vim.fn.jobstart
local seen_cmd
cfg_mod.resolve_cmd = function(name, cwd)
  if name == "fake-cli" then
    return "C:/resolved/fake-cli.exe"
  end
  return orig_resolve(name, cwd)
end
vim.fn.jobstart = function(cmd)
  seen_cmd = cmd
  return 0
end
notices = {}
vim.notify = function(msg)
  notices[#notices + 1] = tostring(msg)
end
ab.setup({
  profiles = { resolved = { cmd = { "fake-cli", "--flag" } } },
  default_profile = "resolved",
  auto_insert = false,
})
ab.open("resolved")
vim.notify = orig_notify
vim.fn.jobstart = orig_jobstart
ok(
  seen_cmd ~= nil and seen_cmd[1] == "C:/resolved/fake-cli.exe" and seen_cmd[2] == "--flag",
  "jobstart receives the resolved executable and keeps the remaining args"
)
ok(table.concat(notices, "\n"):find("failed to start", 1, true) ~= nil, "a failed jobstart is reported")

-- 解析不到可执行文件时不进 jobstart，错误信息要能直接定位到 profile
cfg_mod.resolve_cmd = function()
  return nil
end
seen_cmd = nil
notices = {}
vim.notify = function(msg)
  notices[#notices + 1] = tostring(msg)
end
ab.setup({
  profiles = { missing = { cmd = { "definitely-not-installed-xyz" } } },
  default_profile = "missing",
  auto_insert = false,
})
local missing_buf = ab.open("missing")
vim.notify = orig_notify
cfg_mod.resolve_cmd = orig_resolve
ok(missing_buf == nil and seen_cmd == nil, "an unrunnable command never reaches jobstart")
ok(
  table.concat(notices, "\n"):find("command is not runnable", 1, true) ~= nil,
  "the unrunnable command is reported clearly"
)

if #failures == 0 then
  print(("regressions: ALL %d PASSED"):format(passed))
  vim.cmd("qa!")
else
  print(("regressions: %d passed, %d FAILED:"):format(passed, #failures))
  for _, f in ipairs(failures) do
    print("  - " .. f)
  end
  vim.cmd("cq 1")
end
