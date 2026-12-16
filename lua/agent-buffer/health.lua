-- :checkhealth agent-buffer
-- 只做体检，不改任何状态：版本、setup、autoread、每个 profile 的可执行文件、当前 Buffer。
local M = {}

local config = require("agent-buffer.config")
local resolve_cmd = config.resolve_cmd

function M.check()
  local health = vim.health
  health.start("agent-buffer")

  if vim.fn.has("nvim-0.11") == 1 then
    health.ok(("Neovim %s（需要 0.11+）"):format(tostring(vim.version())))
  else
    health.error(("需要 Neovim 0.11+，当前为 %s"):format(tostring(vim.version())))
  end

  if config.setup_done then
    health.ok("require('agent-buffer').setup() 已执行")
  else
    health.warn("还没有调用 require('agent-buffer').setup()：profile 与 default_profile 尚未生效")
  end

  if vim.g.loaded_agent_buffer then
    health.ok("plugin/agent-buffer.lua 已加载（命令与 <Plug> 可用）")
  else
    health.warn("plugin/agent-buffer.lua 未加载：确认插件在 'runtimepath' 里，且没被 lazy 到首次打开才加载")
  end

  if vim.o.autoread then
    health.ok("'autoread' 已开启（Agent 写盘后 Buffer 才会重载）")
  else
    health.warn("'autoread' 关闭：Agent 写盘后不会自动重载；setup() 会把它打开")
  end

  local opts = config.options

  health.start("profiles")
  local names = vim.tbl_keys(opts.profiles or {})
  table.sort(names)
  if #names == 0 then
    health.warn("没有任何 profile")
  end
  for _, name in ipairs(names) do
    local p = opts.profiles[name] or {}
    if type(p.cmd) ~= "table" or #p.cmd == 0 or type(p.cmd[1]) ~= "string" then
      health.error(("[%s] cmd 无效：需要非空字符串数组，如 { \"claude\" }"):format(name))
    else
      local path = resolve_cmd(p.cmd[1], p.cwd)
      if path then
        health.ok(("[%s] %s → %s"):format(name, table.concat(p.cmd, " "), path))
      else
        health.warn(("[%s] PATH 上找不到 '%s'：装好该 CLI，或删除/改名这个 profile"):format(name, p.cmd[1]))
      end
    end
  end

  local dp = opts.default_profile
  if dp == nil then
    health.warn("default_profile 为空：省略 profile 时无法打开 Agent")
  elseif opts.profiles[dp] then
    health.ok("default_profile = " .. dp)
  else
    health.warn(("default_profile = '%s' 不存在于 profiles 中"):format(tostring(dp)))
  end

  health.start("runtime")
  local ok, list = pcall(function()
    return require("agent-buffer").list()
  end)
  if ok then
    local running = 0
    for _, item in ipairs(list) do
      if item.status == "running" then
        running = running + 1
      end
    end
    health.ok(("%d 个 Agent Buffer，其中 %d 个运行中"):format(#list, running))
    for _, item in ipairs(list) do
      local suffix = item.exit_code ~= nil and (" (exit %d)"):format(item.exit_code) or ""
      health.info(("buf %d  %-10s %s%s"):format(item.bufnr, tostring(item.profile), item.status, suffix))
    end
  else
    health.error("无法读取 Agent Buffer 列表：" .. tostring(list))
  end

  local policy = opts.close_on_exit
  if
    policy ~= false
    and policy ~= true
    and policy ~= "success"
    and policy ~= "always"
  then
    health.warn(("close_on_exit = %s 无效：取 true / false / \"success\" / \"always\""):format(vim.inspect(policy)))
  end

  local notify_policy = opts.notify_on_exit
  if notify_policy ~= false and notify_policy ~= "hidden" and notify_policy ~= "always" then
    health.warn(
      ("notify_on_exit = %s 无效：取 false / \"hidden\" / \"always\""):format(vim.inspect(notify_policy))
    )
  end

  local send = opts.normal_scroll_send
  if not vim.tbl_contains({ "page", "arrow", "sgr", "x10", "opencode_line" }, send) then
    health.warn(("normal_scroll_send = %s 无效：取 page / arrow / sgr / x10 / opencode_line"):format(tostring(send)))
  end

  local delay, timeout = opts.ready_delay_ms, opts.ready_timeout_ms
  if type(delay) ~= "number" or type(timeout) ~= "number" or delay < 0 or timeout < delay then
    health.warn(("ready_delay_ms = %s / ready_timeout_ms = %s 不合理：需要 0 ≤ delay ≤ timeout"):format(
      tostring(delay),
      tostring(timeout)
    ))
  end
end

return M
