if vim.g.loaded_agent_buffer then
  return
end
vim.g.loaded_agent_buffer = true

vim.api.nvim_create_user_command("AgentBuffer", function(opts)
  local profile = opts.args ~= "" and opts.args or nil
  require("agent-buffer").open(profile, { smods = opts.smods })
end, {
  nargs = "?",
  desc = "Open or jump to agent buffer for profile (default profile if omitted)",
})

vim.api.nvim_create_user_command("AgentBufferNew", function(opts)
  local profile = opts.args ~= "" and opts.args or nil
  require("agent-buffer").new(profile, { smods = opts.smods })
end, {
  nargs = "?",
  desc = "Create a new agent buffer",
})

vim.api.nvim_create_user_command("AgentBufferRestart", function(opts)
  require("agent-buffer").restart({ smods = opts.smods })
end, {
  desc = "Restart agent job in a new buffer (keeps old buffer)",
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
vim.api.nvim_set_keymap("n", "<Plug>(AgentBufferOpen)",
  "<Cmd>lua require('agent-buffer').open()<CR>", { silent = true, desc = "Open/jump to default agent buffer" })

-- 离开 Terminal Mode 回到 Normal（mouse-free，原生 <C-\><C-n> 的可绑定形式）。
-- 插件不默认占用按键；想要更顺手的键（如 <Esc>）可自行映射到此 <Plug>。
vim.api.nvim_set_keymap("t", "<Plug>(AgentBufferTermNormal)",
  "<C-\\><C-n>", { silent = true, desc = "Leave terminal mode to normal mode" })
-- 把裸 Esc 发给 Agent（智能 <Esc> 误判、弹窗没关掉时手动兜底）。
vim.api.nvim_set_keymap("t", "<Plug>(AgentBufferSendEsc)",
  "<Cmd>lua require('agent-buffer').send_esc()<CR>", { silent = true, desc = "Send a literal Esc to the agent" })
