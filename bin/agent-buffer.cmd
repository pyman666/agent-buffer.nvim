@echo off
rem agent-buffer client entry for Windows cmd/PowerShell: forwards to agent-buffer.lua.
rem AGENT_BUFFER_NVIM is injected by the plugin (= the running Neovim binary).
if not defined AGENT_BUFFER_NVIM set "AGENT_BUFFER_NVIM=nvim"
"%AGENT_BUFFER_NVIM%" -u NONE -l "%~dp0agent-buffer.lua" %*
