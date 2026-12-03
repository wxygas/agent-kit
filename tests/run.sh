#!/usr/bin/env bash
# agent-kit 自测：在临时目录里模拟项目，验证安装、派发、watch 和 pre-commit。
# 用法：tests/run.sh      全部通过时退出码 0
set -uo pipefail

KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export PATH="$KIT/tests/fake-codex:$PATH"
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
export CODEX_BIN=codex
unset CODEX_NET CODEX_ARGS
# 登记表放在临时目录，不碰真的 ~/agent-kit/projects.tsv
export AGENT_KIT_REGISTRY="$TMP/projects.tsv"

pass=0
fail=0
ok() { echo "  通过：$1"; pass=$((pass + 1)); }
ng() { echo "  失败：$1"; fail=$((fail + 1)); }
check() { # <描述> <bash 表达式>
  if eval "$2" >/dev/null 2>&1; then ok "$1"; else ng "$1"; fi
}

# 建一个带代码、任务卡和 verify.sh 的项目，提交后安装 agent-kit
make_project() {
  local P="$1"
  mkdir -p "$P/docs/tasks" "$P/scripts" "$P/src"
  git -C "$P" init -q -b main
  printf '状态：进行中\n\n# T-001：测试任务\n' > "$P/docs/tasks/T-001.md"
  printf '#!/usr/bin/env bash\necho verify ok\nexit 0\n' > "$P/scripts/verify.sh"
  chmod +x "$P/scripts/verify.sh"
  echo "print('app')" > "$P/src/app.py"
  echo "requests==1" > "$P/requirements.txt"
  git -C "$P" add -A && git -C "$P" commit -q -m init
  "$KIT/install.sh" "$P" >/dev/null
  git -C "$P" add -A && git -C "$P" commit -q -m "agent-kit"
}

snapshot() { (cd "$1" && find . -path ./.git -prune -o -type f -print0 | sort -z | xargs -0 sha256sum); }
# 交付检查文件里"未跟踪的新文件"一节的正文
untracked_section() { sed -n '/^## 未跟踪的新文件/,/^## 全部改动文件/p' "$1" | sed '1d;$d'; }
# 派发日志（排除 -verify.log）：T-001-<日期>-<时间>.log
dispatch_log() { ls -t "$1"/T-001-*[0-9].log 2>/dev/null | head -1; }

echo "## 测试 1：首次安装保留项目原有内容"
P="$TMP/p-install"
mkdir -p "$P/src" "$P/.claude"
git -C "$P" init -q -b main
printf '# 我的项目\n\n项目专属说明：保留我。\n' > "$P/CLAUDE.md"
mkdir -p "$P/docs/handoff/other"
printf '# 项目自己的交接约定\n' > "$P/docs/handoff/README.md"
printf '# H-001\n' > "$P/docs/handoff/other/H-001.md"
echo "print('app')" > "$P/src/app.py"
cat > "$P/.claude/settings.json" <<'EOF'
{
  "permissions": {
    "allow": ["Bash(npm test:*)"],
    "deny": ["Edit(src/**)", "Write(src/**)"]
  },
  "model": "sonnet"
}
EOF
git -C "$P" add -A && git -C "$P" commit -q -m init
"$KIT/install.sh" "$P" --crawler > "$TMP/install1.out" 2>&1
check "install.sh 退出码 0" "[[ $? -eq 0 ]] && grep -q '安装完成' '$TMP/install1.out'"
check "CLAUDE.md 原有内容保留" "grep -q '项目专属说明：保留我。' '$P/CLAUDE.md'"
check "CLAUDE.md 有且只有一个标记块" "[[ \$(grep -c 'agent-kit:start' '$P/CLAUDE.md') -eq 1 && \$(grep -c 'agent-kit:end' '$P/CLAUDE.md') -eq 1 ]]"
check "CLAUDE.md 含 Claude 规则" "grep -q 'Claude Code 的角色与工作规则' '$P/CLAUDE.md'"
check "AGENTS.md 新建且含 Codex 规则和爬虫规则" "grep -q 'Codex 的角色与工作规则' '$P/AGENTS.md' && grep -q '## 爬虫规则' '$P/AGENTS.md'"
check "settings.json 原有项保留且通用项已合并" "python3 - '$P/.claude/settings.json' <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
a, n = d['permissions']['allow'], d['permissions']['deny']
assert 'Bash(npm test:*)' in a and 'Edit(src/**)' in n and d['model'] == 'sonnet'
assert 'Bash(scripts/watch.sh:*)' in a and 'Bash(git config:*)' in n and 'Edit(.githooks/**)' in n
PY"
check "docs 目录、空白模板和 verify.sh 已创建" "[[ -f '$P/docs/PROJECT.md' && -f '$P/docs/ROADMAP.md' && -f '$P/docs/DECISIONS.md' && -f '$P/docs/ARCHITECTURE.md' && -d '$P/docs/questions' && -x '$P/scripts/verify.sh' && -x '$P/scripts/dispatch.sh' && -x '$P/scripts/watch.sh' && -x '$P/.githooks/pre-commit' && -f '$P/docs/templates/task.md' ]]"
check "已有的 docs/handoff 不动：README 和已有文件保留，不加 .gitkeep" "grep -qx '# 项目自己的交接约定' '$P/docs/handoff/README.md' && [[ -f '$P/docs/handoff/other/H-001.md' && ! -e '$P/docs/handoff/.gitkeep' ]]"
check "交接文件模板已安装，规则里有跨项目沟通" "[[ -f '$P/docs/templates/handoff.md' ]] && grep -q '跨项目沟通' '$P/CLAUDE.md' && grep -q 'docs/handoff/' '$P/AGENTS.md'"
PN="$TMP/p-handoff-new"
mkdir -p "$PN" && git -C "$PN" init -q -b main
"$KIT/install.sh" "$PN" >/dev/null 2>&1
check "没有 docs/handoff 的项目：新建目录和 README" "[[ -f '$PN/docs/handoff/.gitkeep' ]] && grep -q '收到的文件' '$PN/docs/handoff/README.md'"
check "core.hooksPath 设为 .githooks" "[[ \$(git -C '$P' config --get core.hooksPath) == .githooks ]]"
check "汇总里有新建和更新列表" "grep -q '新建' '$TMP/install1.out' && grep -q '更新' '$TMP/install1.out'"

echo "## 测试 2：再次安装结果相同"
snapshot "$P" > "$TMP/snap1"
"$KIT/install.sh" "$P" --crawler > "$TMP/install2.out" 2>&1
snapshot "$P" > "$TMP/snap2"
check "两次安装后文件完全相同" "cmp -s '$TMP/snap1' '$TMP/snap2'"
check "标记块没有重复追加" "[[ \$(grep -c 'agent-kit:start' '$P/CLAUDE.md') -eq 1 && \$(grep -c 'agent-kit:start' '$P/AGENTS.md') -eq 1 ]]"
check "settings.json 没有重复项" "python3 - '$P/.claude/settings.json' <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for k in ('allow', 'deny'):
    v = d['permissions'][k]; assert len(v) == len(set(v))
PY"
check "第二次汇总把脚本列为未变" "grep -A20 '未变' '$TMP/install2.out' | grep -q 'scripts/dispatch.sh'"

echo "## 测试 3a：Codex 正常完成"
P="$TMP/p-ok"; make_project "$P"
(cd "$P" && FAKE_CODEX_MODE=ok scripts/dispatch.sh T-001 > "$TMP/ok.out" 2>&1); rc=$?
STATUS="$TMP/p-ok-wt/logs/T-001.status"
CHECK="$(ls "$TMP"/p-ok-wt/logs/T-001-*-check.md 2>/dev/null | head -1)"
check "脚本退出码 0" "[[ $rc -eq 0 ]]"
check "状态文件：完成" "grep -q '^状态：完成' '$STATUS'"
check "状态文件有开始时间和进程号" "grep -qE '^开始时间：[0-9]{4}-' '$STATUS' && grep -qE '^Codex进程号：[0-9]+' '$STATUS'"
check "任务分支有交付提交" "git -C '$P' log task/T-001 --format=%s | grep -q 'T-001: Codex 交付'"
check "提交包含 Codex 写的文件" "git -C '$P' show --name-only --format= task/T-001 | grep -q 'src/new.py'"
check "检查文件存在且记录报告存在" "[[ -n '$CHECK' ]] && grep -q '存在：docs/reports/T-001.md' '$CHECK'"
check "检查文件记录 verify.sh 通过" "grep -q '^通过' '$CHECK'"
check "检查文件结论无异常" "grep -q '无异常' '$CHECK'"
check "检查文件列出全部改动文件" "grep -q -- '- src/new.py' '$CHECK' && grep -q -- '- docs/reports/T-001.md' '$CHECK'"
LOG="$(dispatch_log "$TMP/p-ok-wt/logs")"
check "没有 worktree-setup.sh：日志记录跳过，并照常启动 Codex" "grep -q '项目没有 scripts/worktree-setup.sh，跳过' '$LOG' && grep -q 'fake codex 启动' '$LOG'"
check "首次派发：分支从 main 新建，日志记录不需要合并，没有合并记录" "grep -q '不需要合并' '$LOG' && ! grep -q '已把 main' '$LOG'"
GITDIR="$(git -C "$TMP/p-ok-wt/T-001" rev-parse --path-format=absolute --git-dir)"
check "工作目录的 git 目录是 .git/worktrees/T-001" "[[ '$GITDIR' == */.git/worktrees/T-001 ]]"
check "可写范围参数正确传给 codex" "grep -qF -- '-c sandbox_workspace_write.writable_roots=[\"$GITDIR\"]' '$LOG'"
check "检查文件未跟踪一节列出 Codex 新建的文件" "untracked_section '$CHECK' | grep -qx -- '- src/new.py' && untracked_section '$CHECK' | grep -qx -- '- docs/reports/T-001.md'"
check "检查文件未跟踪一节不含已入库文件" "! untracked_section '$CHECK' | grep -q 'src/app.py'"

echo "## 测试 3b：Codex 报错退出"
P="$TMP/p-fail"; make_project "$P"
(cd "$P" && FAKE_CODEX_MODE=fail scripts/dispatch.sh T-001 > "$TMP/fail.out" 2>&1); rc=$?
STATUS="$TMP/p-fail-wt/logs/T-001.status"
CHECK="$(ls "$TMP"/p-fail-wt/logs/T-001-*-check.md 2>/dev/null | head -1)"
check "脚本仍然走完（退出码 0）" "[[ $rc -eq 0 ]]"
check "状态文件：失败（退出码 2）" "grep -q '^状态：失败（退出码 2）' '$STATUS'"
check "半成品也提交到了任务分支" "git -C '$P' show --name-only --format= task/T-001 | grep -q 'src/partial.py'"
check "检查文件记录报告缺失" "grep -q '^缺失' '$CHECK'"
check "检查文件列出禁止文件 docs/tasks/T-001.md" "grep -q -- '- docs/tasks/T-001.md' '$CHECK'"
check "检查文件列出中文文件名的禁止文件（不被转义）" "grep -q -- '- docs/questions/中文问题.md' '$CHECK'"
check "检查文件列出依赖文件 requirements.txt" "grep -q -- '- requirements.txt' '$CHECK'"
check "结论里提到 Codex 失败" "grep -q 'Codex 失败' '$CHECK'"
check "检查文件未跟踪一节列出新文件（含中文文件名），不含被改的已入库文件" "untracked_section '$CHECK' | grep -qx -- '- src/partial.py' && untracked_section '$CHECK' | grep -qx -- '- docs/questions/中文问题.md' && ! untracked_section '$CHECK' | grep -q 'requirements.txt'"

echo "## 测试 3c + 4：Codex 运行中被终止，watch 在运行中和结束后的输出"
P="$TMP/p-kill"; make_project "$P"
STATUS="$TMP/p-kill-wt/logs/T-001.status"
(cd "$P" && FAKE_CODEX_MODE=hang scripts/dispatch.sh T-001 > "$TMP/kill.out" 2>&1) &
DISPATCH_PID=$!
for _ in $(seq 1 100); do
  [[ -f "$STATUS" ]] && grep -q '^状态：运行中' "$STATUS" && break
  sleep 0.2
done
check "运行中：状态文件=运行中且有进程号" "grep -q '^状态：运行中' '$STATUS' && grep -qE '^Codex进程号：[0-9]+' '$STATUS'"
sleep 1
(cd "$P" && WATCH_MAX_SECONDS=1 WATCH_INTERVAL=1 scripts/watch.sh T-001 > "$TMP/watch-running.out" 2>&1); rc=$?
check "watch 运行中：退出码 3" "[[ $rc -eq 3 ]]"
check "watch 运行中：打印已运行时长、最后活动、日志和 git status" "grep -q '已运行' '$TMP/watch-running.out' && grep -q '距最后一次活动' '$TMP/watch-running.out' && grep -q '日志最后 40 行' '$TMP/watch-running.out' && grep -q 'git status' '$TMP/watch-running.out' && grep -q 'fake codex 挂起中' '$TMP/watch-running.out'"
PID="$(grep '^Codex进程号：' "$STATUS" | sed 's/.*：//')"
kill -TERM "$PID"
wait "$DISPATCH_PID"; rc=$?
CHECK="$(ls "$TMP"/p-kill-wt/logs/T-001-*-check.md 2>/dev/null | head -1)"
check "被终止：脚本仍然走完（退出码 0）" "[[ $rc -eq 0 ]]"
check "被终止：状态文件=被终止（信号 15）" "grep -q '^状态：被终止（信号 15）' '$STATUS'"
check "被终止：已有改动提交到任务分支" "git -C '$P' show --name-only --format= task/T-001 | grep -q 'src/wip.py'"
check "被终止：检查文件存在并提到被终止" "[[ -n '$CHECK' ]] && grep -q '被终止' '$CHECK'"
(cd "$P" && WATCH_MAX_SECONDS=1 WATCH_INTERVAL=1 scripts/watch.sh T-001 > "$TMP/watch-done.out" 2>&1); rc=$?
check "watch 已结束：退出码 0" "[[ $rc -eq 0 ]]"
check "watch 已结束：打印最终状态和检查文件内容" "grep -q '最终状态' '$TMP/watch-done.out' && grep -q '^状态：被终止' '$TMP/watch-done.out' && grep -q '交付检查' '$TMP/watch-done.out' && grep -q '全部改动文件' '$TMP/watch-done.out'"

echo "## 测试 3d：worktree-setup.sh 失败 → 准备失败；修好后重派 → 正常完成"
P="$TMP/p-setup"; make_project "$P"
LOGS="$TMP/p-setup-wt/logs"
STATUS="$LOGS/T-001.status"
cat > "$P/scripts/worktree-setup.sh" <<'SH'
#!/usr/bin/env bash
echo "setup 收到：$1 $2"
echo "setup 故意失败" >&2
exit 1
SH
git -C "$P" add scripts/worktree-setup.sh && git -C "$P" commit -q -m setup-bad
(cd "$P" && FAKE_CODEX_MODE=ok scripts/dispatch.sh T-001 > "$TMP/setup-fail.out" 2>&1); rc=$?
LOG="$(dispatch_log "$LOGS")"
check "准备失败：派发脚本非零退出" "[[ $rc -ne 0 ]]"
check "准备失败：状态文件=准备失败，没有进程号，有结束时间" "grep -q '^状态：准备失败' '$STATUS' && grep -q '^Codex进程号：$' '$STATUS' && grep -qE '^结束时间：[0-9]{4}-' '$STATUS'"
check "准备失败：日志里有脚本输出，没有 Codex 启动记录" "grep -q 'setup 故意失败' '$LOG' && grep -q '退出码 1' '$LOG' && ! grep -q 'fake codex' '$LOG'"
check "准备失败：没有写交付检查文件" "[[ -z \"\$(ls '$LOGS'/T-001-*-check.md 2>/dev/null)\" ]]"
check "准备失败：任务分支没有新提交" "[[ \$(git -C '$P' rev-parse task/T-001) == \$(git -C '$P' rev-parse main) ]]"
check "准备失败：工作目录没有未提交改动" "[[ -z \"\$(git -C '$TMP/p-setup-wt/T-001' status --porcelain)\" ]]"
check "准备失败：stdout 提示日志位置和状态文件" "grep -q '脚本输出：' '$TMP/setup-fail.out' && grep -q '状态文件：' '$TMP/setup-fail.out'"
(cd "$P" && WATCH_MAX_SECONDS=1 WATCH_INTERVAL=1 scripts/watch.sh T-001 > "$TMP/watch-setup.out" 2>&1); rc=$?
check "watch 准备失败：退出码 0，打印状态和脚本输出" "[[ $rc -eq 0 ]] && grep -q '^状态：准备失败' '$TMP/watch-setup.out' && grep -q 'setup 故意失败' '$TMP/watch-setup.out'"
sleep 1 # 日志文件名精确到秒，确保重派产生新文件
cat > "$P/scripts/worktree-setup.sh" <<'SH'
#!/usr/bin/env bash
echo "setup 收到：$1 $2"
[[ "$1" == /* && "$2" == /* ]] || { echo "参数不是绝对路径" >&2; exit 3; }
[[ -d "$1/.git" && -f "$2/.git" ]] || { echo "参数不是主仓库和工作目录" >&2; exit 3; }
mkdir -p "$2/.venv-link-target" && echo "setup 完成"
SH
git -C "$P" commit -q -am setup-ok
(cd "$P" && FAKE_CODEX_MODE=ok scripts/dispatch.sh T-001 > "$TMP/setup-ok.out" 2>&1); rc=$?
LOG="$(dispatch_log "$LOGS")"
CHECK="$(ls -t "$LOGS"/T-001-*-check.md 2>/dev/null | head -1)"
ROOT_REAL="$(git -C "$P" rev-parse --show-toplevel)"
WT_EXPECT="$(dirname "$ROOT_REAL")/p-setup-wt/T-001"
check "准备成功：派发脚本退出码 0，状态完成" "[[ $rc -eq 0 ]] && grep -q '^状态：完成' '$STATUS'"
check "准备成功：脚本收到主仓库和工作目录两个绝对路径" "grep -qF -- 'setup 收到：$ROOT_REAL $WT_EXPECT' '$LOG'"
check "准备成功：日志里先是准备输出，再是 Codex 输出" "grep -q '工作目录准备完成' '$LOG' && [[ \$(grep -n 'setup 完成' '$LOG' | cut -d: -f1) -lt \$(grep -n 'fake codex 启动' '$LOG' | cut -d: -f1) ]]"
check "准备成功：交付提交存在且检查文件无异常" "git -C '$P' log task/T-001 --format=%s | grep -q 'T-001: Codex 交付' && [[ -n '$CHECK' ]] && grep -q '无异常' '$CHECK'"
check "重派：分支已存在，先把 main 的新提交合进来（快进），交付提交的父提交是 main" "grep -qF -- '已把 main（$(git -C "$P" rev-parse --short main)）合进 task/T-001' '$LOG' && [[ \$(git -C '$P' rev-parse task/T-001^) == \$(git -C '$P' rev-parse main) ]] && grep -q 'setup-ok' <(git -C '$P' log -1 --format=%s task/T-001^)"
check "重派：日志里合并记录在 worktree-setup.sh 输出之前" "[[ \$(grep -n '已把 main' '$LOG' | cut -d: -f1) -lt \$(grep -n 'setup 收到' '$LOG' | cut -d: -f1) ]]"

echo "## 测试 3e：Codex 只改已入库文件，未跟踪一节为\"无\""
P="$TMP/p-modify"; make_project "$P"
(cd "$P" && FAKE_CODEX_MODE=modify scripts/dispatch.sh T-001 > "$TMP/modify.out" 2>&1); rc=$?
CHECK="$(ls "$TMP"/p-modify-wt/logs/T-001-*-check.md 2>/dev/null | head -1)"
check "脚本退出码 0，提交包含 src/app.py" "[[ $rc -eq 0 ]] && git -C '$P' show --name-only --format= task/T-001 | grep -q 'src/app.py'"
check "检查文件有未跟踪一节且正文为无" "grep -q '^## 未跟踪的新文件（已一并提交；review 时判断是否该入库）' '$CHECK' && [[ \$(untracked_section '$CHECK' | grep -v '^$') == 无 ]]"

echo "## 测试 3f：返工派发先把 main 合进任务分支"
P="$TMP/p-rework"; make_project "$P"
LOGS="$TMP/p-rework-wt/logs"; WTD="$TMP/p-rework-wt/T-001"; STATUS="$LOGS/T-001.status"
(cd "$P" && FAKE_CODEX_MODE=ok scripts/dispatch.sh T-001 > "$TMP/rework1.out" 2>&1)
FIRST="$(git -C "$P" rev-parse task/T-001)"
# 审查者在 main 上改任务卡、写 review，提交
printf '状态：返工\n\n# T-001：测试任务\n\n任务卡已修改：第二轮基线。\n' > "$P/docs/tasks/T-001.md"
printf '# T-001 review r1\n\n- 问题一：请修改 src/app.py\n' > "$P/docs/reviews/T-001-r1.md"
git -C "$P" add -A && git -C "$P" commit -q -m "review r1"
MAIN="$(git -C "$P" rev-parse main)"
sleep 1 # 日志文件名精确到秒
(cd "$P" && FAKE_CODEX_MODE=modify scripts/dispatch.sh T-001 docs/reviews/T-001-r1.md > "$TMP/rework2.out" 2>&1); rc=$?
LOG="$(dispatch_log "$LOGS")"
CHECK="$(ls -t "$LOGS"/T-001-*-check.md 2>/dev/null | head -1)"
check "返工：派发脚本退出码 0，状态完成，轮次是返工" "[[ $rc -eq 0 ]] && grep -q '^状态：完成' '$STATUS' && grep -q '^轮次：返工' '$STATUS'"
check "返工：工作目录里的任务卡是 main 上修改后的版本" "grep -q '任务卡已修改：第二轮基线' '$WTD/docs/tasks/T-001.md'"
check "返工：日志记一行已把 main（短哈希）合进 task/T-001，且在 Codex 启动之前" "grep -qF -- '已把 main（$(git -C "$P" rev-parse --short main)）合进 task/T-001' '$LOG' && [[ \$(grep -n '已把 main' '$LOG' | cut -d: -f1) -lt \$(grep -n 'fake codex 启动' '$LOG' | cut -d: -f1) ]]"
check "返工：stdout 也打印了合并记录" "grep -q '已把 main' '$TMP/rework2.out'"
check "返工：交付提交之下是合并提交，第一父提交是首轮交付，第二父提交是 main" "[[ \$(git -C '$P' log -1 --format=%s task/T-001) == 'T-001: Codex 返工交付' && \$(git -C '$P' rev-parse task/T-001~1^1) == '$FIRST' && \$(git -C '$P' rev-parse task/T-001~1^2) == '$MAIN' ]]"
check "返工：首轮提交哈希没有被改写（不是变基）" "git -C '$P' merge-base --is-ancestor '$FIRST' task/T-001"
check "返工：交付检查无异常，改动列表不含 main 上改的任务卡" "[[ -n '$CHECK' ]] && grep -q '无异常' '$CHECK' && ! grep -q 'docs/tasks/T-001.md' '$CHECK' && grep -q -- '- src/app.py' '$CHECK'"
sleep 1
(cd "$P" && FAKE_CODEX_MODE=modify scripts/dispatch.sh T-001 docs/reviews/T-001-r1.md > "$TMP/rework3.out" 2>&1); rc=$?
LOG="$(dispatch_log "$LOGS")"
check "再次返工而 main 没动：日志记录无需合并，没有新的合并提交，照常启动 Codex" "[[ $rc -eq 0 ]] && grep -q '无需合并' '$LOG' && ! grep -q '已把 main' '$LOG' && [[ \$(git -C '$P' log -1 --format=%s task/T-001~1) == 'T-001: Codex 返工交付' ]] && grep -q 'fake codex 启动' '$LOG'"

echo "## 测试 3g：返工派发时合并冲突 → 准备失败"
P="$TMP/p-conflict"; make_project "$P"
LOGS="$TMP/p-conflict-wt/logs"; WTD="$TMP/p-conflict-wt/T-001"; STATUS="$LOGS/T-001.status"
(cd "$P" && FAKE_CODEX_MODE=modify scripts/dispatch.sh T-001 > "$TMP/conflict1.out" 2>&1)
FIRST="$(git -C "$P" rev-parse task/T-001)"
# main 上改同一文件的同一处（模拟另一任务已合并进 main；绕过 pre-commit 只是为了造冲突）
echo "# changed on main" >> "$P/src/app.py"
printf '# T-001 review r1\n\n- 问题一\n' > "$P/docs/reviews/T-001-r1.md"
git -C "$P" add -A && git -C "$P" commit -q --no-verify -m "conflict on main"
sleep 1
(cd "$P" && FAKE_CODEX_MODE=modify scripts/dispatch.sh T-001 docs/reviews/T-001-r1.md > "$TMP/conflict2.out" 2>&1); rc=$?
LOG="$(dispatch_log "$LOGS")"
check "冲突：派发脚本非零退出" "[[ $rc -ne 0 ]]"
check "冲突：状态文件=准备失败，没有进程号，有结束时间" "grep -q '^状态：准备失败' '$STATUS' && grep -q '^Codex进程号：$' '$STATUS' && grep -qE '^结束时间：[0-9]{4}-' '$STATUS'"
check "冲突：日志列出冲突文件，没有 Codex 启动记录" "grep -q '冲突文件' '$LOG' && grep -qx -- '- src/app.py' '$LOG' && ! grep -q 'fake codex' '$LOG'"
check "冲突：任务分支没有新提交" "[[ \$(git -C '$P' rev-parse task/T-001) == '$FIRST' ]]"
check "冲突：工作目录不在合并中，git status 干净" "! git -C '$WTD' rev-parse -q --verify MERGE_HEAD >/dev/null && [[ -z \"\$(git -C '$WTD' status --porcelain)\" ]]"
check "冲突：没有写新的交付检查文件（只有首轮那一份）" "[[ \$(ls '$LOGS'/T-001-*-check.md | wc -l) -eq 1 ]]"
check "冲突：stdout 提示冲突、日志位置和状态文件" "grep -q '冲突' '$TMP/conflict2.out' && grep -q '日志：' '$TMP/conflict2.out' && grep -q '状态文件：' '$TMP/conflict2.out'"
(cd "$P" && WATCH_MAX_SECONDS=1 WATCH_INTERVAL=1 scripts/watch.sh T-001 > "$TMP/watch-conflict.out" 2>&1); rc=$?
check "watch 冲突：退出码 0，打印准备失败和冲突文件" "[[ $rc -eq 0 ]] && grep -q '^状态：准备失败' '$TMP/watch-conflict.out' && grep -q -- '- src/app.py' '$TMP/watch-conflict.out'"

echo "## 测试 5：pre-commit 保护 main"
P="$TMP/p-hook"; make_project "$P"
echo "x" >> "$P/src/app.py"
git -C "$P" add src/app.py
git -C "$P" commit -q -m code > "$TMP/hook.out" 2>&1; rc=$?
check "main 上直接提交代码被拒绝" "[[ $rc -ne 0 ]]"
check "拒绝信息列出了文件名" "grep -q 'src/app.py' '$TMP/hook.out'"
git -C "$P" reset -q src/app.py && git -C "$P" checkout -q -- src/app.py
echo "note" > "$P/docs/note.md"
git -C "$P" add docs/note.md
git -C "$P" commit -q -m doc > /dev/null 2>&1; rc=$?
check "main 上提交 docs/ 文件正常" "[[ $rc -eq 0 ]]"
echo "中文文件名" > "$P/docs/市场调研.md"
git -C "$P" add "docs/市场调研.md"
git -C "$P" commit -q -m zh-doc > /dev/null 2>&1; rc=$?
check "main 上提交中文文件名的 docs/ 文件正常" "[[ $rc -eq 0 ]]"
echo "x" > "$P/src/中文代码.py"
git -C "$P" add "src/中文代码.py"
git -C "$P" commit -q -m zh-code > "$TMP/hook-zh.out" 2>&1; rc=$?
check "main 上提交中文文件名的代码文件被拒绝" "[[ $rc -ne 0 ]] && grep -q '中文代码.py' '$TMP/hook-zh.out'"
git -C "$P" reset -q "src/中文代码.py" && rm -f "$P/src/中文代码.py"
git -C "$P" checkout -q -b task/T-009
echo "y" >> "$P/src/app.py"
git -C "$P" commit -q -am feat > /dev/null 2>&1; rc=$?
check "任务分支上提交代码不受影响" "[[ $rc -eq 0 ]]"
git -C "$P" checkout -q main
git -C "$P" merge -q --no-ff task/T-009 -m merge > "$TMP/merge.out" 2>&1; rc=$?
check "合并提交正常" "[[ $rc -eq 0 ]] && git -C '$P' rev-parse -q --verify HEAD^2 >/dev/null && grep -q 'y' '$P/src/app.py'"

echo "## 测试 9：登记表和 handoff.sh"
REG="$TMP/reg/projects.tsv"
A="$TMP/reg/Alpha-Dev"; B="$TMP/reg/beta"; C="$TMP/reg/other/beta"
mkdir -p "$A" "$B" "$C"
for d in "$A" "$B" "$C"; do git -C "$d" init -q -b main; done
AGENT_KIT_REGISTRY="$REG" "$KIT/install.sh" "$A" --name alpha > "$TMP/reg-a.out" 2>&1
AGENT_KIT_REGISTRY="$REG" "$KIT/install.sh" "$B" > "$TMP/reg-b.out" 2>&1
check "--name 指定的名字和默认的目录名都登记了" "grep -qxP 'alpha\t$A' '$REG' && grep -qxP 'beta\t$B' '$REG'"
check "handoff.sh 已安装并加进权限" "[[ -x '$A/scripts/handoff.sh' ]] && grep -q 'Bash(scripts/handoff.sh:\*)' '$A/.claude/settings.json'"
cp "$REG" "$TMP/reg-before"
AGENT_KIT_REGISTRY="$REG" "$KIT/install.sh" "$A" > "$TMP/reg-a2.out" 2>&1
check "重复安装不给 --name：沿用已登记的名字，登记表不变" "cmp -s '$REG' '$TMP/reg-before' && grep -q '项目名 alpha' '$TMP/reg-a2.out'"
AGENT_KIT_REGISTRY="$REG" "$KIT/install.sh" "$C" > "$TMP/reg-c.out" 2>&1; rc=$?
check "名字被另一个项目占用：安装报错，不装任何文件" "[[ $rc -ne 0 ]] && grep -q '已经登记给' '$TMP/reg-c.out' && [[ ! -e '$C/CLAUDE.md' ]] && cmp -s '$REG' '$TMP/reg-before'"
AGENT_KIT_REGISTRY="$REG" "$KIT/install.sh" "$C" --name 'Bad Name' > "$TMP/reg-bad.out" 2>&1; rc=$?
check "不合规的名字被拒绝" "[[ $rc -ne 0 ]] && cmp -s '$REG' '$TMP/reg-before'"
AGENT_KIT_REGISTRY="$REG" "$KIT/install.sh" "$C" --name gamma > /dev/null 2>&1
AGENT_KIT_REGISTRY="$REG" "$KIT/install.sh" "$C" --name delta > "$TMP/reg-rename.out" 2>&1
check "改名：旧名字去掉，只留新名字" "grep -qxP 'delta\t$C' '$REG' && ! grep -q '^gamma' '$REG' && grep -q '从 gamma 改成 delta' '$TMP/reg-rename.out'"
mkdir -p "$B/docs/handoff/alpha" "$C/docs/handoff/alpha"
printf '# H-001\n\n状态：待对方处理\n' > "$B/docs/handoff/alpha/H-001.md"
printf '# H-001\n\n状态：已结束\n' > "$C/docs/handoff/alpha/H-001.md"
printf '# A-001\n\n给：alpha 项目\n' > "$C/docs/handoff/A-001.md"
git -C "$B" add -A && git -C "$B" commit -q -m handoff
(cd "$A" && AGENT_KIT_REGISTRY="$REG" scripts/handoff.sh) > "$TMP/handoff-a.out" 2>&1; rc=$?
check "handoff.sh 报出本项目名和其他项目" "[[ $rc -eq 0 ]] && grep -q '^本项目：alpha（' '$TMP/handoff-a.out' && grep -qP '^beta\t$B' '$TMP/handoff-a.out' && grep -qP '^delta\t$C' '$TMP/handoff-a.out'"
check "handoff.sh 列出写给本项目的文件、状态和提交情况" "grep -A1 -F '$B/docs/handoff/alpha/H-001.md' '$TMP/handoff-a.out' | grep -q '状态：待对方处理；最后提交' && grep -A1 -F '$C/docs/handoff/alpha/H-001.md' '$TMP/handoff-a.out' | grep -q '状态：已结束；还没提交'"
check "handoff.sh 单独列出没分子目录的文件" "grep -A1 -F '$C/docs/handoff/A-001.md' '$TMP/handoff-a.out' | grep -q '给：alpha 项目'"
(cd "$B" && AGENT_KIT_REGISTRY="$REG" scripts/handoff.sh) > "$TMP/handoff-b.out" 2>&1
check "没有人写给本项目时不列别人的文件" "grep -q '^本项目：beta（' '$TMP/handoff-b.out' && ! grep -q 'alpha/H-001.md' '$TMP/handoff-b.out'"
git -C "$A" add -A && git -C "$A" commit -q -m kit
git -C "$A" worktree add -q "$TMP/reg/alpha-wt" -b task/T-001
(cd "$TMP/reg/alpha-wt" && AGENT_KIT_REGISTRY="$REG" scripts/handoff.sh) > "$TMP/handoff-wt.out" 2>&1
check "在任务工作目录里运行也认得出本项目" "grep -q '^本项目：alpha（' '$TMP/handoff-wt.out'"
(cd "$A" && AGENT_KIT_REGISTRY="$TMP/reg/none.tsv" scripts/handoff.sh) > "$TMP/handoff-none.out" 2>&1; rc=$?
check "找不到登记表时报错并提示重新安装" "[[ $rc -ne 0 ]] && grep -q 'install.sh' '$TMP/handoff-none.out'"
rm -rf "$B"
mkdir -p "$TMP/reg/new/beta" && git -C "$TMP/reg/new/beta" init -q -b main
AGENT_KIT_REGISTRY="$REG" "$KIT/install.sh" "$TMP/reg/new/beta" > /dev/null 2>&1; rc=$?
check "登记的目录已不存在：同名新项目顶替" "[[ $rc -eq 0 ]] && grep -qxP 'beta\t$TMP/reg/new/beta' '$REG' && [[ \$(grep -c '^beta' '$REG') -eq 1 ]]"

echo
echo "通过 $pass 项，失败 $fail 项"
(( fail == 0 ))
