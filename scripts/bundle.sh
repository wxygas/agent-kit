#!/usr/bin/env bash
# agent-kit：生成给网页助手的项目现状包
# 用法：在仓库任意目录下运行  ./scripts/bundle.sh
# 可选环境变量：
#   BUNDLE_DIR      输出目录，默认 ~/bundles（放在仓库外，避免 agent 读到）
#   BUNDLE_WIN_DIR  同时复制到 Windows 的目录，例如 /mnt/c/Users/你的用户名/Downloads
#   N_REPORTS       附带最近几份完成报告，默认 3
#   N_LOG           附带最近几条提交记录，默认 20

set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
cd "$REPO_ROOT"

PROJECT="$(basename "$REPO_ROOT")"
STAMP="$(date +%Y%m%d-%H%M)"
OUT_DIR="${BUNDLE_DIR:-$HOME/bundles}"
OUT="$OUT_DIR/${PROJECT}-${STAMP}.md"
WIN_DIR="${BUNDLE_WIN_DIR:-}"
N_REPORTS="${N_REPORTS:-3}"
N_LOG="${N_LOG:-20}"
MAX_KB=300

mkdir -p "$OUT_DIR"

section() { printf '\n\n---\n\n## %s\n\n' "$1" >> "$OUT"; }

add_file() {
  local f="$1" title="${2:-$1}"
  printf '\n### %s\n\n' "$title" >> "$OUT"
  if [[ -f "$f" ]]; then
    cat "$f" >> "$OUT"
    printf '\n' >> "$OUT"
  else
    printf '（文件不存在）\n' >> "$OUT"
  fi
}

latest() {
  # 按修改时间取目录下最新的 n 个 .md 文件
  [[ -d "$1" ]] || return 0
  ls -t "$1"/*.md 2>/dev/null | head -n "$2" || true
}

task_status() {
  # 读取任务卡里的"状态："一行
  grep -m1 -E '状态(:|：)' "$1" 2>/dev/null | sed -E 's/.*状态(:|：)[[:space:]]*//' || true
}

# ---------- 头部和给助手的说明 ----------
cat > "$OUT" <<EOF
# 项目现状包：${PROJECT}

- 生成时间：$(date '+%Y-%m-%d %H:%M')
- 当前分支：$(git branch --show-current)
- 最新提交：$(git log -1 --format='%h %s（%cr）')

## 给助手的说明

你是项目负责人的助手。本文件是项目仓库的现状快照。

你的任务：读懂现状，结合负责人接下来提出的方向，写一份给 Claude Code 的 brief。

规则：
1. 按文末"brief 格式"输出。
2. 不写代码，不替 Claude Code 拆任务卡，不替 Codex 设计实现。
3. 信息不足以判断时，在"需要负责人确认的问题"里列出来，不要自行假设。
4. 与 DECISIONS 里已有决策冲突时，明确指出冲突点，由负责人决定是否推翻。
EOF

# ---------- 核心文档 ----------
section "核心文档"
add_file "docs/PROJECT.md" "PROJECT.md（目标与范围）"
add_file "docs/ROADMAP.md" "ROADMAP.md（里程碑）"
add_file "docs/ARCHITECTURE.md" "ARCHITECTURE.md（架构）"

printf '\n### DECISIONS.md（最近 100 行）\n\n' >> "$OUT"
if [[ -f docs/DECISIONS.md ]]; then
  tail -n 100 docs/DECISIONS.md >> "$OUT"
else
  printf '（文件不存在）\n' >> "$OUT"
fi

# ---------- 任务概览 ----------
section "任务概览"
if [[ -d docs/tasks ]] && ls docs/tasks/*.md >/dev/null 2>&1; then
  printf '| 任务 | 状态 |\n|---|---|\n' >> "$OUT"
  for f in docs/tasks/*.md; do
    printf '| %s | %s |\n' "$(basename "$f" .md)" "$(task_status "$f")" >> "$OUT"
  done
else
  printf '（暂无任务卡）\n' >> "$OUT"
fi

# ---------- 未完成任务卡全文 ----------
section "未完成任务卡"
open_count=0
if [[ -d docs/tasks ]]; then
  for f in docs/tasks/*.md; do
    [[ -f "$f" ]] || continue
    s="$(task_status "$f")"
    if [[ ! "$s" =~ (完成|done|Done) ]]; then
      add_file "$f" "$(basename "$f" .md)"
      open_count=$((open_count + 1))
    fi
  done
fi
[[ $open_count -eq 0 ]] && printf '（没有未完成的任务）\n' >> "$OUT"

# ---------- 最近完成报告 ----------
section "最近 ${N_REPORTS} 份完成报告"
reports="$(latest docs/reports "$N_REPORTS")"
if [[ -n "$reports" ]]; then
  while IFS= read -r f; do add_file "$f" "$(basename "$f" .md)"; done <<< "$reports"
else
  printf '（暂无完成报告）\n' >> "$OUT"
fi

# ---------- 最近里程碑总结 ----------
section "最近一份里程碑总结"
ms="$(latest docs/milestones 1)"
if [[ -n "$ms" ]]; then add_file "$ms" "$(basename "$ms" .md)"; else printf '（暂无）\n' >> "$OUT"; fi

# ---------- 上一份 brief ----------
section "上一份 brief"
br="$(latest docs/briefs 1)"
if [[ -n "$br" ]]; then add_file "$br" "$(basename "$br" .md)"; else printf '（暂无）\n' >> "$OUT"; fi

# ---------- 待负责人确认的问题 ----------
section "待负责人确认的问题（docs/questions）"
qs="$(latest docs/questions 5)"
if [[ -n "$qs" ]]; then
  while IFS= read -r f; do add_file "$f" "$(basename "$f" .md)"; done <<< "$qs"
else
  printf '（暂无）\n' >> "$OUT"
fi

# ---------- Git 状态 ----------
section "Git 状态"
{
  printf '### 最近 %s 条提交\n\n```\n' "$N_LOG"
  git log -n "$N_LOG" --format='%h %ad %s' --date=short
  printf '```\n\n### 工作目录（worktree）\n\n```\n'
  git worktree list
  printf '```\n\n### 任务分支\n\n```\n'
  git branch --list 'task/*' --format='%(refname:short)  %(committerdate:relative)' || true
  printf '```\n\n### 未提交改动\n\n```\n'
  git status --short | head -n 50
  printf '```\n'
} >> "$OUT"

# ---------- 目录结构 ----------
section "目录结构（两层）"
{
  printf '```\n'
  git ls-files | cut -d/ -f1-2 | sort -u
  printf '```\n'
} >> "$OUT"

# ---------- brief 格式 ----------
section "brief 格式（助手请严格按此输出）"
cat >> "$OUT" <<'EOF'
```
# Brief B-编号：标题
日期：

## 本轮方向
负责人提出的方向要点，尽量保留原意。

## 现状判断
基于本文件，项目现在处在什么位置，哪些已完成，哪些卡住了。

## 本轮目标
本轮结束时应达到的状态，写成可以验收的结果。

## 范围内 / 范围外

## 约束
时间、技术、成本、必须遵守的已有决策。

## 给 Claude Code 的要求
需要它拆几个里程碑、先调研什么、有哪些风险要先排查。

## 需要负责人确认的问题
```
EOF

# ---------- 收尾 ----------
size_kb=$(du -k "$OUT" | cut -f1)
echo "已生成：$OUT（${size_kb} KB）"
if (( size_kb > MAX_KB )); then
  echo "提醒：文件超过 ${MAX_KB} KB，网页端可能读不全。可以调小 N_REPORTS，或精简 DECISIONS.md。"
fi

if [[ -n "$WIN_DIR" ]]; then
  cp "$OUT" "$WIN_DIR/"
  echo "已复制到：$WIN_DIR"
fi
