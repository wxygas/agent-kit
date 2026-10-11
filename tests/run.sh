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

echo "## 测试 1：首次安装保留项目原有内容"
P="$TMP/p-install"
mkdir -p "$P/src" "$P/.claude"
git -C "$P" init -q -b main
printf '# 我的项目\n\n项目专属说明：保留我。\n' > "$P/CLAUDE.md"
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

echo
echo "通过 $pass 项，失败 $fail 项"
(( fail == 0 ))
