if vim.g.loaded_agent_buffer then
  return
end
vim.g.loaded_agent_buffer = true

---补全 profile 名（内置 + 用户自定义；setup 之前为空时安静返回）。
local function profile_complete(arglead)
  local ok, config = pcall(require, "agent-buffer.config")
  if not ok then
    return {}
  end
  local out = {}
  for name in pairs(config.options.profiles or {}) do
    if name:sub(1, #arglead) == arglead then
      out[#out + 1] = name
    end
  end
  table.sort(out)
  return out
end

vim.api.nvim_create_user_command("AgentBuffer", function(opts)
  local profile = opts.args ~= "" and opts.args or nil
  require("agent-buffer").open(profile, { smods = opts.smods })
end, {
  nargs = "?",
  complete = function(arglead)
    return profile_complete(arglead)
  end,
  desc = "Open or jump to agent buffer for profile (default profile if omitted)",
})

vim.api.nvim_create_user_command("AgentBufferNew", function(opts)
  local profile = opts.args ~= "" and opts.args or nil
  require("agent-buffer").new(profile, { smods = opts.smods })
end, {
  nargs = "?",
  complete = function(arglead)
    return profile_complete(arglead)
  end,
  desc = "Create a new agent buffer",
})

vim.api.nvim_create_user_command("AgentBufferSend", function(opts)
  require("agent-buffer").send_command(opts.args, opts)
end, {
  nargs = "*",
  range = true,
  bang = true,
  desc = "Send text (or the given line range) to the target agent; ! also submits with Enter",
})

---补全 tell 的 target（profile 名与存活 Agent 的 label）；消息参数是自由文本，不补全。
local function tell_complete(arglead, cmdline)
  local args = cmdline:match("^%s*%S+%s*(.*)$") or ""
  local prior = args:sub(1, #args - #arglead)
  if prior:find("%S") then
    return {}
  end
  local out = profile_complete(arglead)
  local ok, message = pcall(require, "agent-buffer.message")
  if ok then
    local seen = {}
    for _, name in ipairs(out) do
      seen[name] = true
    end
    for _, agent in ipairs(message.list()) do
      if agent.name:sub(1, #arglead) == arglead and not seen[agent.name] then
        seen[agent.name] = true
        out[#out + 1] = agent.name
      end
    end
  end
  table.sort(out)
  return out
end

vim.api.nvim_create_user_command("AgentBufferTell", function(opts)
  local target, text = opts.args:match("^(%S+)%s+(.*)$")
  if not target then
    vim.notify("agent-buffer: usage: :AgentBufferTell <profile|profile@N|bufnr:N> <text>", vim.log.levels.WARN)
    return
  end
  local ok, err = require("agent-buffer").tell(target, text, { force = opts.bang == true })
  if not ok then
    vim.notify("agent-buffer: " .. tostring(err), vim.log.levels.WARN)
  end
end, {
  nargs = "+",
  bang = true,
  complete = tell_complete,
  desc = "Send text to another agent buffer (submits with Enter); ! also sends into a dialog",
})

vim.api.nvim_create_user_command("AgentBufferRestart", function(opts)
  require("agent-buffer").restart({ smods = opts.smods })
end, {
  desc = "Restart the current agent (stops the old process, opens a new buffer)",
})

vim.api.nvim_create_user_command("AgentBufferKill", function()
  require("agent-buffer").kill()
end, {
  desc = "Kill running agent job in current buffer",
})

-- <Plug> 映射：用户自行绑定按键（不内置 keymap）。
-- 例：vim.keymap.set("n", "<leader>al", "<Plug>(AgentBufferSendLine)", { remap = true })
vim.api.nvim_set_keymap("n", "<Plug>(AgentBufferSendLine)",
  "<Cmd>lua require('agent-buffer').send_line()<CR>", { silent = true, desc = "Send current line to agent buffer" })
vim.api.nvim_set_keymap("x", "<Plug>(AgentBufferSendVisual)",
  "<Cmd>lua require('agent-buffer').send_visual()<CR>", { silent = true, desc = "Send visual selection to agent buffer" })
-- 带提交：发完补一个回车，选中代码 → 直接提问的闭环。
vim.api.nvim_set_keymap("n", "<Plug>(AgentBufferSendLineAndSubmit)",
  "<Cmd>lua require('agent-buffer').send_line({ submit = true })<CR>",
  { silent = true, desc = "Send current line to agent buffer and press Enter" })
vim.api.nvim_set_keymap("x", "<Plug>(AgentBufferSendVisualAndSubmit)",
  "<Cmd>lua require('agent-buffer').send_visual({ submit = true })<CR>",
  { silent = true, desc = "Send visual selection to agent buffer and press Enter" })
vim.api.nvim_set_keymap("n", "<Plug>(AgentBufferOpen)",
  "<Cmd>lua require('agent-buffer').open()<CR>", { silent = true, desc = "Open/jump to default agent buffer" })

-- 离开 Terminal Mode 回到 Normal（mouse-free，原生 <C-\><C-n> 的可绑定形式）。
-- 插件不默认占用按键；想要更顺手的键（如 <Esc>）可自行映射到此 <Plug>。
vim.api.nvim_set_keymap("t", "<Plug>(AgentBufferTermNormal)",
  "<C-\\><C-n>", { silent = true, desc = "Leave terminal mode to normal mode" })
-- 把裸 Esc 发给 Agent（智能 <Esc> 误判、弹窗没关掉时手动兜底）。
vim.api.nvim_set_keymap("t", "<Plug>(AgentBufferSendEsc)",
  "<Cmd>lua require('agent-buffer').send_esc()<CR>", { silent = true, desc = "Send a literal Esc to the agent" })
