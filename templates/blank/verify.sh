#!/usr/bin/env bash
# 统一验收脚本。Codex 交付前运行，派发脚本和 Claude Code review 时再运行。
# 技术栈确定后，由第一张任务卡填入测试、lint、类型检查等命令。
set -euo pipefail

echo "verify.sh 尚未配置。技术栈确定后在这里填入检查命令。"
exit 1
