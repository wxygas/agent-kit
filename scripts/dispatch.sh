#!/usr/bin/env bash
# agent-kit：把任务派发给 Codex
#
# 用法：
#   scripts/dispatch.sh T-001                              首次派发
#   scripts/dispatch.sh T-001 docs/reviews/T-001-r1.md     返工
#
# 环境变量：
#   CODEX_NET=1     允许 Codex 联网（安装依赖、访问外部网站时需要）。默认不联网。
#   CODEX_ARGS      额外传给 codex exec 的参数，例如 "-m 模型名"
#   CODEX_BIN       codex 命令，默认 codex
#   BASE_BRANCH     主分支名，默认 main
#   VERIFY_TIMEOUT  交付检查里 verify.sh 的超时秒数，默认 1800
#
# 产出都在 <项目名>-wt/logs/ 下：
#   T-xxx.status               状态文件：准备中 → 运行中 → 检查中 → 完成 / 失败 / 被终止；准备失败时停在"准备失败"
#   T-xxx-<时间>.log           合并 main 的输出（分支已存在时）+ worktree-setup.sh 的输出（如有）+ Codex 完整输出
#   T-xxx-<时间>-last.md       Codex 最后一条消息
#   T-xxx-<时间>-verify.log    交付检查中 verify.sh 的输出
#   T-xxx-<时间>-check.md      交付检查结果
#
# 启动 Codex 之前的准备（任一步失败 → 状态记为"准备失败"，不启动 Codex，不提交，不写交付检查，本脚本以非零退出）：
#   1. 任务分支已存在（返工，或准备失败后重派）：先 git merge --no-edit main 把 main 合进任务分支，工作目录里的
#      任务卡、其他文档和已合并的其他任务才是最新的。冲突 → git merge --abort，冲突文件列表写进日志，由人在 main 上
#      处理，不交给 Codex。首次派发的分支从 main 新建，不需要合并。
#   2. 项目有 scripts/worktree-setup.sh 就运行它准备工作目录的运行环境：
#      scripts/worktree-setup.sh <主仓库路径> <工作目录路径>
#
# Codex 无论正常结束、报错退出还是被终止，脚本都继续：提交改动到任务分支，然后做交付检查。

set -uo pipefail
# 故意不用 set -e：Codex 启动之后的任何失败都不能让脚本中途退出。

TASK="${1:?用法：scripts/dispatch.sh T-001 [review 文件]}"
REVIEW="${2:-}"
CODEX_ARGS="${CODEX_ARGS:-}"
CODEX_NET="${CODEX_NET:-0}"
CODEX_BIN="${CODEX_BIN:-codex}"
BASE_BRANCH="${BASE_BRANCH:-main}"
VERIFY_TIMEOUT="${VERIFY_TIMEOUT:-1800}"

ROOT="$(git rev-parse --show-toplevel)" || exit 1
NAME="$(basename "$ROOT")"
WT_BASE="$(dirname "$ROOT")/${NAME}-wt"
WT="$WT_BASE/$TASK"
BRANCH="task/$TASK"
CARD="docs/tasks/$TASK.md"
LOG_DIR="$WT_BASE/logs"

cd "$ROOT" || exit 1

# ---------- 前置检查：这里失败可以直接退出，Codex 还没启动 ----------
if ! git ls-files --error-unmatch "$CARD" >/dev/null 2>&1; then
  echo "任务卡 $CARD 不存在或还没提交。"
  exit 1
fi
if ! git diff --quiet HEAD -- "$CARD"; then
  echo "任务卡 $CARD 有未提交的改动，请先提交。"
  exit 1
fi
if [[ -n "$REVIEW" && ! -f "$REVIEW" ]]; then
  echo "找不到 review 文件：$REVIEW"
  exit 1
fi
if ! command -v "$CODEX_BIN" >/dev/null 2>&1; then
  echo "找不到 codex 命令：$CODEX_BIN"
  exit 1
fi

mkdir -p "$WT_BASE" "$LOG_DIR"

# 首次派发时建工作目录和分支；分支已存在（返工，或准备失败后重派）就沿用，工作目录没了就在分支上重建
BRANCH_EXISTED=0
git show-ref --verify --quiet "refs/heads/$BRANCH" && BRANCH_EXISTED=1
if [[ ! -d "$WT" ]]; then
  if (( BRANCH_EXISTED )); then
    git worktree add "$WT" "$BRANCH" || exit 1
  else
    git worktree add "$WT" -b "$BRANCH" || exit 1
  fi
fi

STAMP="$(date +%Y%m%d-%H%M%S)"
LOG="$LOG_DIR/${TASK}-${STAMP}.log"
LAST_MSG="$LOG_DIR/${TASK}-${STAMP}-last.md"
VERIFY_LOG="$LOG_DIR/${TASK}-${STAMP}-verify.log"
CHECK="$LOG_DIR/${TASK}-${STAMP}-check.md"
STATUS="$LOG_DIR/${TASK}.status"
ROUND="首次"
[[ -n "$REVIEW" ]] && ROUND="返工（$REVIEW）"
START_EPOCH="$(date +%s)"
START_TIME="$(date '+%Y-%m-%d %H:%M:%S')"
CODEX_PID=""

# 状态文件：键：值，每行一个。watch.sh 按"状态："和"Codex进程号："读取。
write_status() { # 状态 [结束时间] [退出码] [提交] [检查文件]
  cat > "$STATUS" <<EOF
任务：$TASK
状态：$1
轮次：$ROUND
开始时间：$START_TIME
开始时间戳：$START_EPOCH
Codex进程号：$CODEX_PID
日志：$LOG
工作目录：$WT
结束时间：${2:-}
退出码：${3:-}
提交：${4:-}
检查文件：${5:-}
EOF
}

PROMPT="你在任务 $TASK 的独立工作目录中。
先读 AGENTS.md，再读 $CARD。按任务卡实现。
交付前运行 scripts/verify.sh，必须通过。
完成后按 docs/templates/report.md 的格式写 docs/reports/$TASK.md。
不要修改任务卡，不要执行 git commit。"

if [[ -n "$REVIEW" ]]; then
  PROMPT="$PROMPT

这是返工。下面是 review 提出的问题，逐条修复，并在完成报告末尾追加返工记录：

$(cat "$REVIEW")"
fi

# ---------- 准备 1：分支已存在时把 main 合进任务分支 ----------
# 沿用的工作目录停在分支原来的提交上，main 之后的改动（改过的任务卡、其他文档、已合并的其他任务）都看不到。
# 用合并不用变基：分支上已有 Codex 的提交，交付检查引用过它们的哈希，变基会改写；合并也和 review 时看
# git diff main...task/T-xxx 的方式一致。冲突需要人判断，不交给 Codex：放弃合并，记为"准备失败"。
write_status "准备中"
: >"$LOG"
if (( BRANCH_EXISTED )); then
  BASE_SHORT="$(git rev-parse --short "$BASE_BRANCH" 2>/dev/null)"
  BEFORE="$(git -C "$WT" rev-parse HEAD)"
  echo "把 $BASE_BRANCH（$BASE_SHORT）合进 $BRANCH：" >>"$LOG"
  if git -C "$WT" merge --no-edit "$BASE_BRANCH" >>"$LOG" 2>&1; then
    if [[ "$(git -C "$WT" rev-parse HEAD)" == "$BEFORE" ]]; then
      MERGE_LINE="$BRANCH 已包含 $BASE_BRANCH（$BASE_SHORT），无需合并"
    else
      MERGE_LINE="已把 $BASE_BRANCH（$BASE_SHORT）合进 $BRANCH（现在是 $(git -C "$WT" rev-parse --short HEAD)）"
    fi
    echo "$MERGE_LINE" >>"$LOG"
    echo "$MERGE_LINE"
  else
    # core.quotepath=off：中文文件名原样输出
    conflicts="$(git -C "$WT" -c core.quotepath=off diff --name-only --diff-filter=U 2>/dev/null)"
    if git -C "$WT" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; then
      git -C "$WT" merge --abort >>"$LOG" 2>&1
    fi
    if [[ -n "$conflicts" ]]; then
      {
        echo "合并冲突，已放弃合并（git merge --abort）。冲突文件："
        printf '%s\n' "$conflicts" | sed 's/^/- /'
        echo "冲突需要人在 $BASE_BRANCH 上处理，不交给 Codex。"
      } >>"$LOG"
      REASON="把 $BASE_BRANCH 合进 $BRANCH 时冲突（冲突文件见日志），已放弃合并"
    else
      echo "合并失败（不是冲突，原因见上面 git 的输出）。" >>"$LOG"
      REASON="把 $BASE_BRANCH 合进 $BRANCH 失败（原因见日志）"
    fi
    write_status "准备失败" "$(date '+%Y-%m-%d %H:%M:%S')"
    echo "工作目录准备失败：$REASON，未启动 Codex。"
    echo "日志：$LOG"
    echo "状态文件：$STATUS"
    exit 1
  fi
else
  echo "首次派发，分支 $BRANCH 从 $BASE_BRANCH 新建，不需要合并" >>"$LOG"
fi

# ---------- 准备 2：工作目录的运行环境 ----------
# 工作目录只含入库文件；测试和构建常依赖未入库的东西（虚拟环境、node_modules、本地配置）。
# 项目有 scripts/worktree-setup.sh 就在这里统一准备，失败在 Codex 开工前暴露。
SETUP="$ROOT/scripts/worktree-setup.sh"
if [[ -f "$SETUP" ]]; then
  echo "运行 scripts/worktree-setup.sh $ROOT $WT" >>"$LOG"
  if bash "$SETUP" "$ROOT" "$WT" >>"$LOG" 2>&1; then
    echo "工作目录准备完成" >>"$LOG"
  else
    SETUP_EXIT=$?
    echo "工作目录准备失败（scripts/worktree-setup.sh 退出码 $SETUP_EXIT）" >>"$LOG"
    write_status "准备失败" "$(date '+%Y-%m-%d %H:%M:%S')"
    echo "工作目录准备失败：scripts/worktree-setup.sh 退出码 $SETUP_EXIT，未启动 Codex。"
    echo "脚本输出：$LOG"
    echo "状态文件：$STATUS"
    exit 1
  fi
else
  echo "项目没有 scripts/worktree-setup.sh，跳过运行环境准备" >>"$LOG"
fi

# 工作目录的 .git 是个文件，指向 <主仓库>/.git/worktrees/<名字>；那个目录在 codex exec -C <工作目录> 的
# 可写范围之外，Codex 做 git rm --cached、git checkout -- <路径>、git stash 这类索引操作会因 index 只读而失败。
# 这里把它加进沙箱可写根。对象库在 <主仓库>/.git/objects（common dir），仍然只读：git add 等写对象的操作
# 照旧失败，这是预期的，提交由本脚本统一做。
WT_GITDIR="$(git -C "$WT" rev-parse --path-format=absolute --git-dir)" || exit 1
toml_path="${WT_GITDIR//\\/\\\\}"
toml_path="${toml_path//\"/\\\"}"
SANDBOX_ARGS=(-c "sandbox_workspace_write.writable_roots=[\"$toml_path\"]")

NET_ARGS=()
if [[ "$CODEX_NET" == "1" ]]; then
  NET_ARGS=(-c 'sandbox_workspace_write.network_access=true')
fi

# ---------- 启动 Codex ----------
# stdin 接 /dev/null：codex exec 会把管道输入拼进 prompt。输出追加到日志文件（前面是准备阶段的输出）。
# shellcheck disable=SC2086
"$CODEX_BIN" exec -C "$WT" -s workspace-write "${SANDBOX_ARGS[@]}" "${NET_ARGS[@]}" -o "$LAST_MSG" $CODEX_ARGS "$PROMPT" </dev/null >>"$LOG" 2>&1 &
CODEX_PID=$!
write_status "运行中"

echo "派发 $TASK → $WT"
echo "轮次：$ROUND"
[[ "$CODEX_NET" == "1" ]] && echo "本次允许联网"
echo "日志：$LOG"
echo "状态文件：$STATUS"
echo "Codex 进程号：$CODEX_PID"
echo "进度查看：scripts/watch.sh $TASK"

# 脚本自己收到终止信号时，转发给 Codex，然后照常收尾
trap 'echo "派发脚本收到终止信号，转发给 Codex（进程 $CODEX_PID）"; kill -TERM "$CODEX_PID" 2>/dev/null' INT TERM
wait "$CODEX_PID"
CODEX_EXIT=$?
while kill -0 "$CODEX_PID" 2>/dev/null; do
  wait "$CODEX_PID"
  CODEX_EXIT=$?
done
trap - INT TERM

if (( CODEX_EXIT == 0 )); then
  RESULT="完成"
elif (( CODEX_EXIT >= 128 )); then
  RESULT="被终止（信号 $((CODEX_EXIT - 128))）"
else
  RESULT="失败（退出码 $CODEX_EXIT）"
fi
END_TIME="$(date '+%Y-%m-%d %H:%M:%S')"
echo "Codex 结束：$RESULT"
write_status "检查中" "$END_TIME" "$CODEX_EXIT"

# ---------- 提交：Codex 不提交，由脚本统一提交 ----------
COMMIT="无改动"
untracked=""
if cd "$WT"; then
  if [[ -n "$(git status --porcelain)" ]]; then
    # git add -A 会把新文件一并提交，事后从 diff 看不出哪些是 Codex 新建的。先记下来写进交付检查。
    untracked="$(git -c core.quotepath=off status --porcelain --untracked-files=all | sed -n 's/^?? //p')"
    git add -A
    if [[ -n "$REVIEW" ]]; then MSG="$TASK: Codex 返工交付"; else MSG="$TASK: Codex 交付"; fi
    if git commit -q --no-verify -m "$MSG"; then
      COMMIT="$(git rev-parse --short HEAD)"
      echo "已提交到分支 $BRANCH（$COMMIT）"
    else
      COMMIT="提交失败"
      echo "提交失败，请手动检查 $WT"
    fi
  else
    echo "Codex 没有产生任何改动。"
  fi
else
  COMMIT="工作目录不可用"
  echo "进不了工作目录 $WT"
fi

# ---------- 交付检查 ----------
# 都在工作目录里做；工作目录不可用时只写基本信息。
concerns=()
report_line="（工作目录不可用）"
verify_line="（工作目录不可用）"
forbidden_lines="（工作目录不可用）"
dep_lines="（工作目录不可用）"
verify_changed="（工作目录不可用）"
untracked_lines="（工作目录不可用）"
changed_lines="（工作目录不可用）"

if [[ -d "$WT" ]] && cd "$WT"; then
  # core.quotepath=off：中文文件名原样输出，否则会被转义加引号，匹配不上禁止路径
  changed="$(git -c core.quotepath=off diff --name-only "$BASE_BRANCH...HEAD" 2>/dev/null)"
  if [[ $? -ne 0 ]]; then
    changed="$(git -c core.quotepath=off diff --name-only HEAD~1 2>/dev/null || true)"
    concerns+=("无法与 $BASE_BRANCH 比较（分支不存在？），改动列表改用最近一次提交")
  fi

  FORBIDDEN=(docs/handoff/ docs/tasks/ docs/reviews/ docs/briefs/ docs/questions/ docs/milestones/ docs/proposals/
             docs/ROADMAP.md docs/DECISIONS.md docs/PROJECT.md docs/ARCHITECTURE.md
             CLAUDE.md AGENTS.md .claude/ .githooks/ scripts/dispatch.sh scripts/watch.sh scripts/bundle.sh scripts/handoff.sh)
  DEP_RE='^(package\.json|package-lock\.json|npm-shrinkwrap\.json|yarn\.lock|pnpm-lock\.yaml|bun\.lockb|bun\.lock|requirements[^/]*\.txt|pyproject\.toml|poetry\.lock|Pipfile|Pipfile\.lock|uv\.lock|setup\.py|setup\.cfg|go\.mod|go\.sum|Cargo\.toml|Cargo\.lock|Gemfile|Gemfile\.lock|composer\.json|composer\.lock|mix\.exs|mix\.lock|pubspec\.yaml|pubspec\.lock)$'

  forbidden_hits=()
  dep_hits=()
  verify_changed="否"
  while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    for p in "${FORBIDDEN[@]}"; do
      if [[ "$p" == */ ]]; then
        [[ "$f" == "$p"* ]] && { forbidden_hits+=("$f"); break; }
      else
        [[ "$f" == "$p" ]] && { forbidden_hits+=("$f"); break; }
      fi
    done
    base="${f##*/}"
    [[ "$base" =~ $DEP_RE ]] && dep_hits+=("$f")
    [[ "$f" == "scripts/verify.sh" ]] && verify_changed="是"
  done <<< "$changed"

  if [[ -f "docs/reports/$TASK.md" ]]; then
    report_line="存在：docs/reports/$TASK.md"
  else
    report_line="缺失"
    concerns+=("完成报告 docs/reports/$TASK.md 缺失")
  fi

  if [[ -f scripts/verify.sh ]]; then
    if [[ -x scripts/verify.sh ]]; then
      timeout "$VERIFY_TIMEOUT" scripts/verify.sh >"$VERIFY_LOG" 2>&1
    else
      timeout "$VERIFY_TIMEOUT" bash scripts/verify.sh >"$VERIFY_LOG" 2>&1
    fi
    rc=$?
    if (( rc == 0 )); then
      verify_line="通过"
    elif (( rc == 124 )); then
      verify_line="超时（${VERIFY_TIMEOUT} 秒）"
      concerns+=("verify.sh 超时，输出见 $VERIFY_LOG")
    else
      verify_line="未通过（退出码 $rc）"
      concerns+=("verify.sh 未通过（退出码 $rc），输出见 $VERIFY_LOG")
    fi
    verify_line="$verify_line，输出：$VERIFY_LOG"
  else
    verify_line="缺失（scripts/verify.sh 不存在）"
    concerns+=("scripts/verify.sh 不存在")
  fi

  if (( ${#forbidden_hits[@]} )); then
    forbidden_lines="$(printf -- '- %s\n' "${forbidden_hits[@]}")"
    concerns+=("改动了禁止文件：${forbidden_hits[*]}")
  else
    forbidden_lines="无"
  fi
  if (( ${#dep_hits[@]} )); then
    dep_lines="$(printf -- '- %s\n' "${dep_hits[@]}")"
    concerns+=("改动了依赖文件：${dep_hits[*]}（需在任务卡中找到允许依据）")
  else
    dep_lines="无"
  fi
  [[ "$verify_changed" == "是" ]] && concerns+=("改动了 scripts/verify.sh（需在任务卡中找到允许依据）")
  if [[ -n "$untracked" ]]; then
    untracked_lines="$(printf '%s\n' "$untracked" | sed 's/^/- /')"
  else
    untracked_lines="无"
  fi
  if [[ -n "$changed" ]]; then
    changed_lines="$(printf '%s\n' "$changed" | sed 's/^/- /')"
  else
    changed_lines="（无）"
  fi
else
  concerns+=("工作目录 $WT 不可用，无法做交付检查")
fi

[[ "$RESULT" != "完成" ]] && concerns+=("Codex $RESULT")

if (( ${#concerns[@]} )); then
  conclusion="$(printf -- '- %s\n' "${concerns[@]}")"
else
  conclusion="无异常"
fi

cat > "$CHECK" <<EOF
# $TASK 交付检查

- 时间：$(date '+%Y-%m-%d %H:%M:%S')
- 轮次：$ROUND
- Codex 结果：$RESULT
- 提交：$COMMIT（分支 $BRANCH）
- 日志：$LOG

## 结论

$conclusion

## 完成报告

$report_line

## verify.sh（由派发脚本独立运行）

$verify_line

## 禁止文件改动

$forbidden_lines

## 依赖文件改动

$dep_lines

## scripts/verify.sh 改动

$verify_changed

## 未跟踪的新文件（已一并提交；review 时判断是否该入库）

$untracked_lines

## 全部改动文件（git diff --name-only $BASE_BRANCH...HEAD）

$changed_lines
EOF

write_status "$RESULT" "$END_TIME" "$CODEX_EXIT" "$COMMIT" "$CHECK"

echo
echo "=== 交付检查：$CHECK ==="
cat "$CHECK"
exit 0
