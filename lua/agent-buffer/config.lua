local M = {}

M.defaults = {
  scrollback = 100000,
  profiles = {
    default = {
      cmd = nil, -- user must set; example: { "pi" }
      cwd = nil,
      env = nil,
      clear_env = nil,
    },
  },
  default_profile = "default",
  -- 创建/打开 Agent Buffer 时是否自动进入 Terminal Mode（Phase 3 最终默认：false）
  auto_insert = false,
  -- 在 Agent Buffer 上把 <Esc> 映射为退出 Terminal Mode（<C-\><C-n>）。
  -- 仅 buffer-local（只作用 Agent Buffer，不影响其他终端），herdr 风格一键切回 Normal。
  -- 代价：映射后 Agent 收不到裸 <Esc>（chat 类 Agent 输入框很少需要；确需时可临时
  -- :setlocal nowrap... 或关闭本项）。设 false 恢复原生行为（靠 <C-\><C-n> 手动退出）。
  map_esc = true,
  -- Agent 正常退出（exit_code == 0，如 pi 的 /q）时自动关闭其 Buffer 与窗口
  close_on_exit = false,
  -- 文件刷新：on_lines 防抖毫秒（E1/E2，策略 c）
  refresh_debounce_ms = 200,
  -- 文件刷新：写盘后补检的宽限毫秒（E1：一次 checktime 可能赶在 OS flush 前漏检）
  refresh_flush_grace_ms = 600,
}

M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  if not M.options.profiles[M.options.default_profile] then
    vim.notify(
      ("agent-buffer: default_profile '%s' not found in profiles"):format(tostring(M.options.default_profile)),
      vim.log.levels.WARN
    )
  end
end

return M