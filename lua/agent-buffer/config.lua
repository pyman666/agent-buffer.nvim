local M = {}

-- 内置常用 Agent profile，开箱即用（用户可覆盖/追加，见 setup 的合并逻辑）。
-- cmd 只放裸命令，不带会话恢复 flag——默认开新会话更安全；想恢复的用户自己加
-- （如 pi/claude/opencode 加 -c，codex 用 resume --last，copilot 用 --continue，见 README）。
-- Windows：npm CLI 的 sh 包装脚本不能直接 jobstart（E903），用 .cmd 变体；
--         macOS/Linux 用原命令名。
local function builtin_profiles()
  local is_win = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
  local function exe(name)
    return is_win and (name .. ".cmd") or name
  end
  return {
    -- pi：多数弹窗底部有 "escape/ctrl+c to cancel"；/resume 没有，靠上下空行夹着的 "> 搜索" 行识别。
    pi       = {
      cmd = { exe("pi") },
      dialog_hint = "escape/ctrl+c to cancel",
      dialog_pattern = "\n[ \t]*\n>[^\n]*\n[ \t]*\n",
    },
    claude   = { cmd = { exe("claude") }, dialog_hint = { "Esc to close", "Esc to clear" } },
    -- OpenCode 默认的单行滚动键（Ctrl+Alt+Y / Ctrl+Alt+E）：j/k 到 buffer 边界后用它们
    -- 滚 Agent 自己的历史。用 profile 字段声明，不要在代码里按 profile 名硬编码。
    opencode = { cmd = { exe("opencode") }, input_marker = "┃", scroll_send = "opencode_line" },
    codex    = { cmd = { exe("codex") }, dialog_hint = { "esc clear search/close", "esc back" } },
    copilot  = { cmd = { exe("copilot") }, input_marker = "┃" },
    -- Antigravity CLI（agy 是独立二进制，Windows 上也是 agy.exe，由 resolve_cmd 自动补 .exe）。
    -- 弹窗底栏分两套：组件自拼的 "Keyboard: ... esc Clear Search/Exit"（esc 与动作词分开渲染）
    -- 以及带提示的 "esc to cancel" / "esc dismiss" 等。
    agy      = {
      cmd = { "agy" },
      dialog_hint = {
        "keyboard:",
        "clear search/exit",
        "clear search/back",
        "esc to cancel",
        "esc cancel",
        "esc to dismiss",
        "esc dismiss",
        "esc to close",
        "esc to discard",
        "esc to exit",
        "esc to clear",
        "esc to go back",
        "esc to step back",
      },
    },
  }
end

M.defaults = {
  scrollback = 100000,
  -- profiles 默认为内置常用 Agent（开箱即用）；setup 时与用户 profiles 深度合并
  -- （用户同名 profile 覆盖内置，用户新增的追加），见 setup。
  -- 单个 profile 字段：cmd（必填）/ cwd / env / clear_env；<Esc> 判定 input_marker /
  -- dialog_hint / dialog_pattern；open_current_file 的首屏判据 ready_pattern（Lua pattern）；
  -- normal_scroll_keys_send = "auto" 时 j/k 边界后的滚动输入用 profile.scroll_send。
  profiles = {},
  -- 默认 profile：nil 时 setup 会挑一个内置的（claude 优先，否则第一个），无需用户手写。
  default_profile = nil,
  -- 创建/打开 Agent Buffer 时是否自动进入 Terminal Mode
  auto_insert = false,
  -- 在 Agent Buffer 上把 <Esc> 映射为退出 Terminal Mode（<C-\><C-n>）。
  -- 仅 buffer-local（只作用 Agent Buffer，不影响其他终端），herdr 风格一键切回 Normal。
  -- 代价：映射后 Agent 收不到裸 <Esc>（chat 类 Agent 输入框很少需要；确需时可临时
  -- :setlocal nowrap... 或关闭本项）。设 false 恢复原生行为（靠 <C-\><C-n> 手动退出）。
  map_esc = true,
  -- Agent 正常退出（exit_code == 0，如 pi 的 /q）时自动关闭其 Buffer 与窗口。
  -- true / "success" = 只在正常退出时关；"always" = 任何退出（崩溃、Ctrl-C）都关；false = 从不。
  close_on_exit = false,
  -- Agent 退出时发一条通知（带 profile、退出码、运行时长）。
  -- "hidden" = 只在没有窗口显示该 Buffer 时通知（人正看着就别吵，默认）；
  -- "always" = 任何退出都通知；false = 从不。
  -- 主动停止（restart / kill）与退出 Neovim 时不通知：前者是你自己按的，后者窗口都没了。
  notify_on_exit = "hidden",
  -- Normal 模式下把滚轮转发给 Agent（用 chansend 发序列），让 Agent 滚自己的历史。
  -- 背景：map_esc 退出到 Normal 后，滚轮由 Neovim 处理、不再交给 Agent，于是「滚轮失效」。
  -- 开启后，在 Agent Buffer 的 Normal 模式滚轮会驱动 Agent 自己滚动，无需切回 Terminal Mode。
  -- 仅作用于 Agent Buffer（buffer-local），不影响普通 Buffer 的滚轮。
  normal_scroll = true,
  -- Normal 模式下保留 j/k 的逐行移动；到 buffer 首/尾后才把剩余次数按 normal_scroll_keys_send 转发给 Agent。
  -- 仅作用于 Agent Buffer（buffer-local）；alt-screen TUI 通常只有当前屏幕行，因此边界处可继续滚 Agent 历史。
  -- gg/G 不做：Agent 内部历史位置无法从终端 buffer 得知。
  -- 设 false 可关闭（恢复 j/k 原生移动光标）。
  normal_scroll_keys = true,
  -- j/k 到达 buffer 边界后的滚动输入；auto = 用 profile.scroll_send（没声明则沿用
  -- normal_scroll_send）。例如内置 opencode 声明了 scroll_send = "opencode_line"。
  -- 也可显式设为 "page"、"arrow"、"sgr"、"x10" 或 "opencode_line"。
  normal_scroll_keys_send = "auto",
  -- 转发给 Agent 的「滚动」用哪种字节序列。opencode/pi 实测对鼠标序列（sgr/x10）都无反应，
  -- 故提供键盘滚动键作为备选（很多 TUI 的历史滚动也响应这些键）：
  --   "sgr"  = SGR 鼠标滚轮（CSI < 64/65 ; x ; y M），需 Agent 开 ?1006h。
  --   "x10"  = 老式 X10 鼠标（CSI M + 3 偏移字节），需 Agent 开 ?1000h。
  --   "page" = PageUp/PageDown（CSI 5~ / CSI 6~）。
  --   "arrow"= 上/下方向键（CSI A / CSI B）。
  normal_scroll_send = "page",
  -- open_current_file：等 Agent 打出首屏后再发文件路径。先等 ready_delay_ms（让 TUI 进入
  -- raw mode 并接受输入），最多等 ready_timeout_ms；profile.ready_pattern 可精确指定首屏特征。
  ready_delay_ms = 150,
  ready_timeout_ms = 4000,
}

M.options = vim.deepcopy(M.defaults)

---路径是否绝对（POSIX / Windows 盘符 / UNC）
---@param path string
---@return boolean
local function is_absolute(path)
  return path:match("^/") ~= nil or path:match("^%a:[/\\]") ~= nil or path:match("^\\\\") ~= nil
end

---在 PATH 上找命令；Windows 下补 .cmd / .bat / .exe（npm CLI 的 sh 包装不能直接 jobstart）。
---绝对路径也能处理（executable() 直接判断文件本身）。
---带路径分隔符的相对路径是按 `jobstart` 的 cwd（= profile.cwd）解析的，不是 Neovim 的
---cwd，所以传了 cwd 时也要按它再试一次，否则会误判「不可运行」。
---@param cmd string
---@param cwd? string jobstart 用的工作目录（profile.cwd）
---@return string|nil
function M.resolve_cmd(cmd, cwd)
  if type(cmd) ~= "string" or cmd == "" then
    return nil
  end
  local exts = { "" }
  if vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1 then
    exts = { "", ".cmd", ".bat", ".exe" }
  end
  -- 带分隔符的相对路径由 jobstart 按它的 cwd（profile.cwd / restart 的旧 cwd）解析，
  -- 所以有 cwd 时只看 cwd 下的那个文件；退回到 Neovim 的 cwd 会解析到另一个同名程序。
  local candidates = {}
  if cwd and cwd ~= "" and cmd:find("[/\\]") and not is_absolute(cmd) then
    candidates[1] = (cwd .. "/" .. cmd):gsub("\\", "/")
  else
    candidates[1] = cmd
  end
  for _, base in ipairs(candidates) do
    for _, ext in ipairs(exts) do
      if vim.fn.executable(base .. ext) == 1 then
        return vim.fn.exepath(base .. ext)
      end
    end
  end
  return nil
end

function M.setup(opts)
  opts = opts or {}
  -- 内置 profile 先铺底，用户 profiles 深度合并覆盖/追加（用户同名 profile 赢）
  local profiles = vim.tbl_deep_extend("force", builtin_profiles(), opts.profiles or {})
  -- 先用 defaults 合并非 profiles 字段，再把合并好的 profiles 塞进去
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts)
  M.options.profiles = profiles
  M.setup_done = true

  -- default_profile 解析：nil 或指向不存在的 profile 时自动回退（claude 优先，否则第一个）。
  local function resolve_default()
    if profiles.claude then
      return "claude"
    end
    for name in pairs(profiles) do
      return name  -- 兜底：取第一个 profile 名
    end
    return nil
  end

  local dp = M.options.default_profile
  if not dp or not profiles[dp] then
    if dp then
      vim.notify(
        ("agent-buffer: default_profile '%s' not found, falling back"):format(tostring(dp)),
        vim.log.levels.WARN
      )
    end
    M.options.default_profile = resolve_default()
  end
end

return M