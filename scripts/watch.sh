#!/usr/bin/env bash
# agent-kit：查看 Codex 任务进度
#
# 用法：scripts/watch.sh T-001
#
# 每 WATCH_INTERVAL 秒（默认 30）读一次状态文件，最多等 WATCH_MAX_SECONDS 秒（默认 540，即 9 分钟）。
#
# 退出码：
#   0  任务已结束，已打印最终状态和交付检查（准备失败时打印派发日志：合并 main 的输出或 worktree-setup.sh 的输出）
#   3  任务仍在运行，已打印进度摘要（已运行时长、距最后一次活动、日志最后 40 行、git status）
#   4  状态文件显示运行中，但 Codex 进程已不存在：派发脚本可能被中断，需要手动处理
#   1  参数错误或找不到状态文件

set -uo pipefail

TASK="${1:?用法：scripts/watch.sh T-001}"
MAX="${WATCH_MAX_SECONDS:-540}"
INTERVAL="${WATCH_INTERVAL:-30}"

ROOT="$(git rev-parse --show-toplevel)" || exit 1
NAME="$(basename "$ROOT")"
WT_BASE="$(dirname "$ROOT")/${NAME}-wt"
LOG_DIR="$WT_BASE/logs"
STATUS="$LOG_DIR/$TASK.status"

if [[ ! -f "$STATUS" ]]; then
  echo "找不到状态文件 $STATUS（任务还没派发？）"
  exit 1
fi

field() { grep -m1 "^$1：" "$STATUS" | sed "s/^$1：//"; }

print_final() {
  echo "=== $TASK 最终状态 ==="
  cat "$STATUS"
  echo
  if [[ "$(field 状态)" == "准备失败" ]]; then
    local log
    log="$(field 日志)"
    echo "=== 工作目录准备失败，未启动 Codex。派发日志（$log）：合并 main 的输出或 scripts/worktree-setup.sh 的输出 ==="
    if [[ -f "$log" ]]; then cat "$log"; else echo "（日志不存在）"; fi
    return 0
  fi
  local check
  check="$(field 检查文件)"
  if [[ -z "$check" || ! -f "$check" ]]; then
    check="$(ls -t "$LOG_DIR/$TASK"-*-check.md 2>/dev/null | head -1 || true)"
  fi
  if [[ -n "$check" && -f "$check" ]]; then
    echo "=== 交付检查：$check ==="
    cat "$check"
  else
    echo "（没有找到交付检查文件）"
  fi
}

print_progress() {
  local state now start elapsed log wt last_act newest idle
  state="$(field 状态)"
  now="$(date +%s)"
  start="$(field 开始时间戳)"
  [[ "$start" =~ ^[0-9]+$ ]] || start="$now"
  elapsed=$(( now - start ))
  log="$(field 日志)"
  wt="$(field 工作目录)"
  last_act="$(stat -c %Y "$log" 2>/dev/null || echo 0)"
  if [[ -d "$wt" ]]; then
    newest="$(find "$wt" -path "$wt/.git" -prune -o -type f -printf '%T@\n' 2>/dev/null | sort -n | tail -1 | cut -d. -f1)"
    if [[ "$newest" =~ ^[0-9]+$ ]] && (( newest > last_act )); then last_act=$newest; fi
  fi
  if (( last_act > 0 )); then idle=$(( (now - last_act) / 60 )); else idle="未知"; fi
  echo "=== $TASK 仍在运行（$state） ==="
  echo "已运行：$(( elapsed / 60 )) 分钟（开始于 $(field 开始时间)）"
  echo "距最后一次活动：$idle 分钟"
  echo "Codex 进程号：$(field Codex进程号)"
  echo
  echo "--- 日志最后 40 行（$log） ---"
  if [[ -f "$log" ]]; then tail -n 40 "$log"; else echo "（日志不存在）"; fi
  echo
  echo "--- 工作目录 git status --short ---"
  if [[ -d "$wt" ]]; then git -C "$wt" status --short; else echo "（工作目录不存在）"; fi
}

waited=0
while :; do
  state="$(field 状态)"
  case "$state" in
    运行中)
      pid="$(field Codex进程号)"
      if [[ "$pid" =~ ^[0-9]+$ ]] && ! kill -0 "$pid" 2>/dev/null; then
        echo "状态文件显示运行中，但 Codex 进程 $pid 已不存在。派发脚本可能被中断。"
        echo "需要负责人手动处理：查看日志，提交工作目录的改动，补做交付检查。"
        echo "Claude Code 不要自行补救：在 docs/questions/ 写明任务编号和日志位置，等负责人处理。"
        echo
        cat "$STATUS"
        exit 4
      fi
      ;;
    准备中|检查中)
      : # 准备中：派发脚本在跑 worktree-setup.sh，Codex 还没启动；检查中：Codex 已结束，脚本在提交和跑 verify.sh。都继续等
      ;;
    *)
      print_final
      exit 0
      ;;
  esac
  if (( waited >= MAX )); then
    print_progress
    exit 3
  fi
  sleep "$INTERVAL"
  waited=$(( waited + INTERVAL ))
done
