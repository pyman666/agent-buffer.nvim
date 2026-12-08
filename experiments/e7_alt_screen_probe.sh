#!/bin/bash
# E7: 探测各 CLI Agent 启动时是否发「进入备用屏幕」转义序列（CSI ?1049h）。
#     谁发了 alt-screen，谁在 Neovim Terminal Buffer 里就滚不到输出最开头（见 e7_scrollback_alt_screen.md）。
#
# 用法:  ./experiments/e7_alt_screen_probe.sh <agent> [args...]
#   例:  ./experiments/e7_alt_screen_probe.sh claude
#        ./experiments/e7_alt_screen_probe.sh claude -c     # resume
#        ./experiments/e7_alt_screen_probe.sh opencode
#
# 原理: 借 timeout 抓取 Agent 启动后前几秒的原始输出字节（无 TTY 时部分 Agent 不渲染，得 0 字节），
#       再用 Python 在字节里找 b"\x1b[?1049h"（xterm 进入备用屏 smcup）。需 bash + python3。

agent="$1"; shift
[ -z "$agent" ] && { echo "usage: $0 <agent> [args...]"; exit 1; }

# 抓取产物写到临时目录，避免污染仓库工作区
tmpdir="$(mktemp -d 2>/dev/null || echo "${TMPDIR:-/tmp}/e7probe.$$")"
mkdir -p "$tmpdir"
out="$tmpdir/probe_${agent}.bin"
timeout 6 "$agent" "$@" > "$out" 2>&1 </dev/null

export PROBE_OUT="$out" PROBE_AGENT="$agent"
python - <<'PY'
import os
agent = os.environ["PROBE_AGENT"]
d = open(os.environ["PROBE_OUT"], "rb").read()
altscreen = b"\x1b[?1049h" in d
# xterm 进入备用屏的几种常见形式：CSI ?1049h / CSI ?47h / ESC 7(smcup)
smcup = altscreen or b"\x1b7" in d or b"\x1b[?47h" in d
print(f"{agent:10s} len={len(d):6d}  alt_screen(?1049h)={altscreen}  any_smcup={smcup}")
PY
