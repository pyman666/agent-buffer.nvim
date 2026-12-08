-- Phase 6 Normal 模式滚轮转发测试（headless，自断言）。
-- 覆盖：wheel_sequence() 的 SGR 序列构造（方向/坐标/count/clamp）、scroll() 的契约
--       （运行中 Agent 返回 true、非 Agent/已退出返回 false）、normal_scroll 配置开关是否
--       决定 <ScrollWheelUp>/<ScrollWheelDown> 映射的存在。
-- 注：真实 Agent 是否据此滚动其内部历史需在交互式 GUI + 真实 PTY 下验证（见 e7 文档）；
--     headless 下只验证序列构造与 API 契约。
-- Run: nvim --headless -u NONE -l tests/phase6_normal_scroll.lua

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

-- 1) wheel_sequence：SGR 序列构造（显式 send="sgr"）
--    滚轮上 b=64，滚轮下 b=65；格式 CSI < b ; col ; row M
ok(ab.wheel_sequence("up", 1, 1, 1, "sgr") == "\27[<64;1;1M", "wheel_sequence sgr up single")
ok(ab.wheel_sequence("down", 1, 1, 1, "sgr") == "\27[<65;1;1M", "wheel_sequence sgr down single")
ok(ab.wheel_sequence("up", 10, 5, 3, "sgr") == "\27[<64;10;5M\27[<64;10;5M\27[<64;10;5M",
  "wheel_sequence sgr repeats count times")
-- clamp：col/row 至少 1；count 至少 1
ok(ab.wheel_sequence("up", 0, 0, 0, "sgr") == "\27[<64;1;1M", "wheel_sequence sgr clamps col/row/count to >=1")
ok(ab.wheel_sequence("up", nil, nil, nil, "sgr") == "\27[<64;1;1M", "wheel_sequence sgr defaults col/row/count")

-- 1a) wheel_sequence：page 模式（PageUp CSI 5~ / PageDown CSI 6~）
ok(ab.wheel_sequence("up", 1, 1, 1, "page") == "\27[5~", "wheel_sequence page up single")
ok(ab.wheel_sequence("down", 1, 1, 1, "page") == "\27[6~", "wheel_sequence page down single")
ok(ab.wheel_sequence("up", 1, 1, 3, "page") == "\27[5~\27[5~\27[5~", "wheel_sequence page repeats count times")

-- 1b) wheel_sequence：arrow 模式（上 CSI A / 下 CSI B）
ok(ab.wheel_sequence("up", 1, 1, 1, "arrow") == "\27[A", "wheel_sequence arrow up single")
ok(ab.wheel_sequence("down", 1, 1, 1, "arrow") == "\27[B", "wheel_sequence arrow down single")
ok(ab.wheel_sequence("up", 1, 1, 1, "opencode_line") == "\27\25", "wheel_sequence OpenCode line up")
ok(ab.wheel_sequence("down", 1, 1, 1, "opencode_line") == "\27\5", "wheel_sequence OpenCode line down")

-- 1c) wheel_sequence：X10 编码（CSI M + button+32 + col+32 + row+32）
--     滚轮上 b=64 -> 字节 96；下 b=65 -> 97；col/row=1 -> 字节 33
ok(ab.wheel_sequence("up", 1, 1, 1, "x10") == "\27[M`!!", "wheel_sequence x10 up single")
ok(ab.wheel_sequence("down", 1, 1, 1, "x10") == "\27[Ma!!", "wheel_sequence x10 down single")
-- x10 col=2,row=3：col+32=34, row+32=35
ok(ab.wheel_sequence("up", 2, 3, 1, "x10") == "\27[M`\"#", "wheel_sequence x10 coords offset by 32")
ok(ab.wheel_sequence("up", 224, 300, 1, "x10") == "\27[M`" .. string.char(255, 255),
  "wheel_sequence x10 clamps coordinates that would wrap to invalid bytes")

-- 2) scroll() 契约：非 Agent Buffer 返回 false
ab.setup({
  profiles = { long = { cmd = long_cmd } },
  default_profile = "long",
  auto_insert = false,
  normal_scroll = true,
})
local normal = vim.api.nvim_create_buf(false, true)
vim.api.nvim_set_current_buf(normal)
ok(ab.scroll("up", { bufnr = normal }) == false, "scroll() to non-agent buffer returns false")
ok(ab.scroll("sideways", { bufnr = normal }) == false, "scroll() invalid dir returns false")

-- 3) 运行中的 Agent：scroll() 返回 true；映射存在
local agent = ab.open("long")
ok(vim.b[agent].agent_buffer.status == "running", "agent running before scroll")
ok(ab.scroll("up", { bufnr = agent }) == true, "scroll('up') to running agent returns true")
ok(ab.scroll("down", { bufnr = agent, count = 3 }) == true, "scroll('down', count=3) returns true")

-- <ScrollWheelUp>/<ScrollWheelDown> 应在 Agent Buffer 的 Normal 模式存在
local function has_mapping(bufnr, lhs)
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr, "n")) do
    if m.lhs == lhs then
      return true
    end
  end
  return false
end
ok(has_mapping(agent, "<ScrollWheelUp>"), "normal_scroll=true: <ScrollWheelUp> mapped on agent buffer")
ok(has_mapping(agent, "<ScrollWheelDown>"), "normal_scroll=true: <ScrollWheelDown> mapped on agent buffer")

-- normal_scroll_keys=true（默认）：j/k 在 buffer 边界存在映射
ok(has_mapping(agent, "k"), "normal_scroll_keys=true: k mapped on agent buffer")
ok(has_mapping(agent, "j"), "normal_scroll_keys=true: j mapped on agent buffer")

-- j/k move linewise in the buffer, forwarding only movement beyond its boundaries.
local function mapping_callback(bufnr, lhs)
  for _, mapping in ipairs(vim.api.nvim_buf_get_keymap(bufnr, "n")) do
    if mapping.lhs == lhs then
      return mapping.callback
    end
  end
end
local k_callback = mapping_callback(agent, "k")
local j_callback = mapping_callback(agent, "j")
ok(type(k_callback) == "function", "normal_scroll_keys: k callback available")
ok(type(j_callback) == "function", "normal_scroll_keys: j callback available")
if type(k_callback) == "function" and type(j_callback) == "function" then
  local test_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(test_buf, 0, -1, false, { "one", "two", "three" })
  vim.api.nvim_set_current_buf(test_buf)
  vim.keymap.set("n", "k", k_callback, { buffer = test_buf })
  vim.keymap.set("n", "j", j_callback, { buffer = test_buf })

  local scroll_calls = {}
  local original_scroll = ab.scroll
  ab.scroll = function(dir, opts)
    table.insert(scroll_calls, { dir = dir, count = opts.count, send = opts.send })
    return true
  end
  local function feed(keys)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "xt", false)
  end

  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  feed("k")
  ok(vim.api.nvim_win_get_cursor(0)[1] == 1 and #scroll_calls == 0,
    "k moves one line natively before buffer start")
  feed("k")
  ok(vim.api.nvim_win_get_cursor(0)[1] == 1
      and #scroll_calls == 1 and scroll_calls[1].dir == "up" and scroll_calls[1].count == 1,
    "k forwards one scroll at buffer start")

  scroll_calls = {}
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  feed("3k")
  ok(vim.api.nvim_win_get_cursor(0)[1] == 1
      and #scroll_calls == 1 and scroll_calls[1].dir == "up" and scroll_calls[1].count == 2,
    "counted k moves to start then forwards remaining scrolls")

  scroll_calls = {}
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  feed("2j")
  ok(vim.api.nvim_win_get_cursor(0)[1] == 3 and #scroll_calls == 0,
    "counted j moves linewise within buffer")
  feed("j")
  ok(vim.api.nvim_win_get_cursor(0)[1] == 3
      and #scroll_calls == 1 and scroll_calls[1].dir == "down" and scroll_calls[1].count == 1,
    "j forwards one scroll at buffer end")

  scroll_calls = {}
  local agent_state = require("agent-buffer.state")
  local original_profile = agent_state.get(agent).profile
  agent_state.set(agent, { profile = "opencode" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  feed("k")
  local edge_call = scroll_calls[1]
  ok(#scroll_calls == 1 and edge_call.send == "opencode_line",
    "OpenCode edge keys use its single-line scroll binding")
  agent_state.set(agent, { profile = original_profile })

  ab.scroll = original_scroll
  vim.api.nvim_set_current_buf(agent)
  vim.api.nvim_buf_delete(test_buf, { force = true })
end

-- 4) normal_scroll=false：映射不存在
--    注意：M.open 会复用同 profile 的存活 Buffer（已带映射），所以先 kill 掉第一个 Agent，
--    强制下次 open 新建 Buffer，才能验证 normal_scroll=false 时不装映射。
vim.api.nvim_set_current_buf(agent)
vim.fn.jobstop(vim.b[agent].agent_buffer.job_id)
vim.wait(1200, function() return vim.fn.jobwait({ vim.b[agent].agent_buffer.job_id }, 0)[1] ~= -1 end, 50)
ab.setup({
  profiles = { long = { cmd = long_cmd } },
  default_profile = "long",
  auto_insert = false,
  normal_scroll = false,
})
local agent2 = ab.open("long")
ok(not has_mapping(agent2, "<ScrollWheelUp>"), "normal_scroll=false: <ScrollWheelUp> NOT mapped")
ok(not has_mapping(agent2, "<ScrollWheelDown>"), "normal_scroll=false: <ScrollWheelDown> NOT mapped")
ok(has_mapping(agent2, "k"), "normal_scroll=false does not disable normal_scroll_keys")
-- 但 scroll() 仍可手动调用（映射只是便利层）
ok(ab.scroll("up", { bufnr = agent2 }) == true, "normal_scroll=false: scroll() still works manually")

-- 5) normal_scroll_keys=false：j/k 不被劫持（保留原生移动光标）
vim.api.nvim_set_current_buf(agent2)
vim.fn.jobstop(vim.b[agent2].agent_buffer.job_id)
vim.wait(1200, function() return vim.fn.jobwait({ vim.b[agent2].agent_buffer.job_id }, 0)[1] ~= -1 end, 50)
ab.setup({
  profiles = { long = { cmd = long_cmd } },
  default_profile = "long",
  auto_insert = false,
  normal_scroll = true,          -- 滚轮仍转发
  normal_scroll_keys = false,    -- 但 j/k 不劫持
})
local agent3 = ab.open("long")
ok(has_mapping(agent3, "<ScrollWheelUp>"), "normal_scroll_keys=false: wheel still mapped")
ok(not has_mapping(agent3, "k"), "normal_scroll_keys=false: k NOT hijacked")
ok(not has_mapping(agent3, "j"), "normal_scroll_keys=false: j NOT hijacked")

-- 6) input_marker：<Esc> 在输入框行（光标左侧有标记）退到 Normal，否则把 Esc 发给 Agent。
local function t_esc(bufnr)
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr, "t")) do
    if m.lhs == "<Esc>" then
      return m
    end
  end
end
ok(t_esc(agent3) and t_esc(agent3).rhs ~= nil, "no input_marker: <Esc> stays a plain <C-\\><C-n> mapping")
ab.setup({
  profiles = { long = { cmd = long_cmd }, marked = { cmd = long_cmd, input_marker = "┃" } },
  default_profile = "long",
  auto_insert = false,
})
local agent4 = ab.open("marked")
local esc = t_esc(agent4)
ok(esc and type(esc.callback) == "function", "input_marker: <Esc> mapped to a callback")
if esc and esc.callback then
  local test_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(test_buf, 0, -1, false, { "  Search sessions          esc", "  ┃  hello" })
  vim.api.nvim_set_current_buf(test_buf)
  local sent = 0
  local original_send_esc = ab.send_esc
  ab.send_esc = function() sent = sent + 1; return true end
  vim.api.nvim_win_set_cursor(0, { 1, 2 })
  esc.callback()
  ok(sent == 1, "cursor outside input box: <Esc> is sent to the agent")
  vim.api.nvim_win_set_cursor(0, { 2, #"  ┃  he" })
  esc.callback()
  ok(sent == 1, "cursor in input box: <Esc> leaves terminal mode instead of sending")
  vim.api.nvim_win_set_cursor(0, { 2, 1 })
  esc.callback()
  ok(sent == 2, "marker to the right of the cursor does not count")
  ab.send_esc = original_send_esc
end

-- 7) dialog_hint：屏幕底部几行出现提示（可被折行）=> 发 Esc；只在历史里出现不算。
ab.setup({
  profiles = { hinted = { cmd = long_cmd, dialog_hint = "Esc to close" } },
  default_profile = "hinted",
  auto_insert = false,
})
local esc5 = t_esc(ab.open("hinted"))
ok(esc5 and type(esc5.callback) == "function", "dialog_hint: <Esc> mapped to a callback")
if esc5 and esc5.callback then
  local test_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_current_buf(test_buf)
  local sent = 0
  local original_send_esc = ab.send_esc
  ab.send_esc = function() sent = sent + 1; return true end
  vim.api.nvim_buf_set_lines(test_buf, 0, -1, false, { "Resume session", "  search · Enter · Esc to", "  close", "" })
  esc5.callback()
  ok(sent == 1, "dialog_hint wrapped across bottom lines: <Esc> is sent to the agent")
  vim.api.nvim_buf_set_lines(test_buf, 0, -1, false, { "old: Esc to close", "a", "b", "c", "❯", "esc to interrupt" })
  esc5.callback()
  ok(sent == 1, "dialog_hint only in history / lowercase interrupt hint: <Esc> leaves terminal mode")
  ab.send_esc = original_send_esc
end

-- 8) dialog_pattern + 大小写无关的 dialog_hint（pi：/resume 无提示，/settings 提示在 3 行 footer 之上）
ab.setup({
  profiles = { pi_like = { cmd = long_cmd, dialog_hint = "escape/ctrl+c to cancel",
    dialog_pattern = "\n[ \t]*\n>[^\n]*\n[ \t]*\n" } },
  default_profile = "pi_like",
  auto_insert = false,
})
local esc6 = t_esc(ab.open("pi_like"))
if esc6 and esc6.callback then
  local test_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_current_buf(test_buf)
  local sent = 0
  local original_send_esc = ab.send_esc
  ab.send_esc = function() sent = sent + 1; return true end
  local footer = { "────", "~/proj (main)", "0.0%/262k" }
  vim.api.nvim_buf_set_lines(test_buf, 0, -1, false,
    vim.list_extend({ "Resume Session", "", "> count", "", "› 你好" }, footer))
  esc6.callback()
  ok(sent == 1, "dialog_pattern: blank-surrounded '>' search line sends <Esc> to the agent")
  vim.api.nvim_buf_set_lines(test_buf, 0, -1, false,
    vim.list_extend({ "────", ">", "→ Auto-compact", "Escape/Ctrl+C to cancel" }, footer))
  esc6.callback()
  ok(sent == 2, "dialog_hint is case-insensitive and sees past a 3-line footer")
  vim.api.nvim_buf_set_lines(test_buf, 0, -1, false, vim.list_extend({ "────", "> quoted line" }, footer))
  esc6.callback()
  ok(sent == 2, "'>' typed in the main editor (no blank above) still leaves terminal mode")
  ab.send_esc = original_send_esc
end

if #failures == 0 then
  print(("Phase 6 normal scroll: ALL %d PASSED"):format(passed))
  vim.cmd("qa!")
else
  print(("Phase 6 normal scroll: %d passed, %d FAILED:"):format(passed, #failures))
  for _, f in ipairs(failures) do
    print("  - " .. f)
  end
  vim.cmd("cq 1")
end
