#!/usr/bin/env bash
# agent-kit：安装或更新到一个项目
#
# 用法：~/agent-kit/install.sh <项目目录> [--crawler]
#
# 可以重复运行，第二次运行等于更新：
#   - scripts/dispatch.sh、watch.sh、bundle.sh、.githooks/pre-commit、docs/templates/*：覆盖
#   - CLAUDE.md、AGENTS.md：只替换 <!-- agent-kit:start --> … <!-- agent-kit:end --> 块内内容，块外不动
#   - docs/PROJECT.md、ROADMAP.md、DECISIONS.md、ARCHITECTURE.md、docs/handoff/README.md、scripts/verify.sh：只在不存在时创建
#   - .claude/settings.json：合并通用 allow / deny 项，保留项目原有配置
#   - git 钩子：没有冲突时设置 core.hooksPath=.githooks
# 需要 python3（处理 JSON 和标记块）。

set -euo pipefail

KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT="${1:?用法：install.sh <项目目录> [--crawler]}"
shift
CRAWLER=0
for a in "$@"; do
  case "$a" in
    --crawler) CRAWLER=1 ;;
    *) echo "未知参数：$a"; exit 1 ;;
  esac
done

if [[ ! -d "$PROJECT" ]]; then
  echo "项目目录不存在：$PROJECT"
  exit 1
fi
PROJECT="$(cd "$PROJECT" && pwd)"
command -v python3 >/dev/null 2>&1 || { echo "需要 python3"; exit 1; }

created=()
updated=()
unchanged=()
skipped=()

# copy_file <源> <目标相对路径> [mode]
copy_file() {
  local src="$1" rel="$2" mode="${3:-}" dst="$PROJECT/$2"
  mkdir -p "$(dirname "$dst")"
  # 先删再复制：目标可能是只读文件（例如 r-xr-xr-x 的旧脚本），直接 cp 会被拒绝
  if [[ ! -e "$dst" ]]; then
    cp "$src" "$dst"; created+=("$rel")
  elif ! cmp -s "$src" "$dst"; then
    rm -f "$dst"; cp "$src" "$dst"; updated+=("$rel")
  else
    unchanged+=("$rel")
  fi
  [[ -n "$mode" ]] && chmod "$mode" "$dst"
  return 0
}

# create_if_missing <源> <目标相对路径> [mode]
create_if_missing() {
  local src="$1" rel="$2" mode="${3:-}" dst="$PROJECT/$2"
  mkdir -p "$(dirname "$dst")"
  if [[ -e "$dst" ]]; then
    skipped+=("$rel（已存在，保留项目自己的版本）")
  else
    cp "$src" "$dst"; created+=("$rel")
    [[ -n "$mode" ]] && chmod "$mode" "$dst"
  fi
  return 0
}

# ---------- 1. 脚本 ----------
copy_file "$KIT/scripts/dispatch.sh" scripts/dispatch.sh 755
copy_file "$KIT/scripts/watch.sh" scripts/watch.sh 755
copy_file "$KIT/scripts/bundle.sh" scripts/bundle.sh 755

# ---------- 2. git 钩子文件 ----------
copy_file "$KIT/githooks/pre-commit" .githooks/pre-commit 755

# ---------- 3. 模板 ----------
copy_file "$KIT/templates/task.md" docs/templates/task.md
copy_file "$KIT/templates/report.md" docs/templates/report.md
copy_file "$KIT/templates/milestone.md" docs/templates/milestone.md
copy_file "$KIT/templates/handoff.md" docs/templates/handoff.md

# ---------- 4. CLAUDE.md / AGENTS.md 标记块 ----------
# 退出码：0 新建，1 更新，2 未变
write_block() { # <目标相对路径> <规则文件...>
  local rel="$1"; shift
  local rc=0
  python3 - "$PROJECT/$rel" "$@" <<'PY' || rc=$?
import sys, pathlib
dst = pathlib.Path(sys.argv[1])
parts = [pathlib.Path(p).read_text(encoding="utf-8").rstrip("\n") for p in sys.argv[2:]]
START, END = "<!-- agent-kit:start -->", "<!-- agent-kit:end -->"
note = "<!-- 本块由 agent-kit 维护，用 install.sh 更新；块外内容归项目自己，安装时不会改动。 -->"
block = START + "\n" + note + "\n\n" + "\n\n".join(parts) + "\n" + END + "\n"
if not dst.exists():
    dst.write_text(block, encoding="utf-8")
    sys.exit(0)
old = dst.read_text(encoding="utf-8")
if START in old and END in old:
    head, rest = old.split(START, 1)
    _, tail = rest.split(END, 1)
    tail = tail[1:] if tail.startswith("\n") else tail
    new = head + block + tail
else:
    new = old.rstrip("\n") + "\n\n" + block if old.strip() else block
if new == old:
    sys.exit(2)
dst.write_text(new, encoding="utf-8")
sys.exit(1)
PY
  case $rc in
    0) created+=("$rel") ;;
    1) updated+=("$rel（标记块）") ;;
    2) unchanged+=("$rel") ;;
    *) echo "写 $rel 失败"; exit 1 ;;
  esac
}
write_block CLAUDE.md "$KIT/rules/claude-workflow.md"
if (( CRAWLER )); then
  write_block AGENTS.md "$KIT/rules/agents-workflow.md" "$KIT/rules/crawler.md"
else
  write_block AGENTS.md "$KIT/rules/agents-workflow.md"
fi

# ---------- 5. docs 目录 ----------
for d in tasks reports reviews milestones briefs questions proposals market handoff; do
  if [[ ! -d "$PROJECT/docs/$d" ]]; then
    mkdir -p "$PROJECT/docs/$d"
    touch "$PROJECT/docs/$d/.gitkeep"
    created+=("docs/$d/")
  fi
done

# ---------- 6. 只在不存在时创建的文件 ----------
create_if_missing "$KIT/templates/blank/PROJECT.md" docs/PROJECT.md
create_if_missing "$KIT/templates/blank/ROADMAP.md" docs/ROADMAP.md
create_if_missing "$KIT/templates/blank/DECISIONS.md" docs/DECISIONS.md
create_if_missing "$KIT/templates/blank/ARCHITECTURE.md" docs/ARCHITECTURE.md
create_if_missing "$KIT/templates/blank/handoff-README.md" docs/handoff/README.md
create_if_missing "$KIT/templates/blank/verify.sh" scripts/verify.sh 755

# ---------- 7. .claude/settings.json 合并 ----------
mkdir -p "$PROJECT/.claude"
rc=0
python3 - "$PROJECT/.claude/settings.json" "$KIT/settings/claude-settings.json" <<'PY' || rc=$?
import sys, json, pathlib
dst, src = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
kit = json.loads(src.read_text(encoding="utf-8"))
existed = dst.exists()
if existed:
    text = dst.read_text(encoding="utf-8")
    data = json.loads(text) if text.strip() else {}
else:
    text, data = "", {}
perm = data.setdefault("permissions", {})
changed = False
for key in ("allow", "deny"):
    have = perm.setdefault(key, [])
    for item in kit.get("permissions", {}).get(key, []):
        if item not in have:
            have.append(item); changed = True
out = json.dumps(data, ensure_ascii=False, indent=2) + "\n"
if not existed:
    dst.write_text(out, encoding="utf-8"); sys.exit(0)
if not changed:
    sys.exit(2)
dst.write_text(out, encoding="utf-8"); sys.exit(1)
PY
case $rc in
  0) created+=(".claude/settings.json") ;;
  1) updated+=(".claude/settings.json（合并通用项）") ;;
  2) unchanged+=(".claude/settings.json") ;;
  *) echo "合并 .claude/settings.json 失败（JSON 格式有问题？）"; exit 1 ;;
esac

# ---------- 8. git 钩子路径 ----------
if git -C "$PROJECT" rev-parse --git-dir >/dev/null 2>&1; then
  current="$(git -C "$PROJECT" config --get core.hooksPath || true)"
  tool=""
  [[ -d "$PROJECT/.husky" ]] && tool="husky（.husky/）"
  [[ -z "$tool" && -f "$PROJECT/package.json" ]] && grep -q '"husky"' "$PROJECT/package.json" && tool="husky（package.json）"
  [[ -z "$tool" && -f "$PROJECT/.pre-commit-config.yaml" ]] && tool="pre-commit（.pre-commit-config.yaml）"
  [[ -z "$tool" && ( -f "$PROJECT/lefthook.yml" || -f "$PROJECT/.lefthook.yml" ) ]] && tool="lefthook"
  if [[ "$current" == ".githooks" ]]; then
    unchanged+=("git core.hooksPath=.githooks")
  elif [[ -n "$current" ]]; then
    skipped+=("git 钩子：项目已设置 core.hooksPath=$current，未覆盖。要启用 agent-kit 的 pre-commit，请手动合并或改为 .githooks")
    echo "警告：core.hooksPath 已是 $current，与 .githooks 冲突，未改动。"
  elif [[ -n "$tool" ]]; then
    skipped+=("git 钩子：检测到 $tool，未设置 core.hooksPath。请把 .githooks/pre-commit 的逻辑接入该工具")
    echo "警告：检测到钩子工具 $tool，未设置 core.hooksPath=.githooks。"
  else
    git -C "$PROJECT" config core.hooksPath .githooks
    updated+=("git core.hooksPath=.githooks")
  fi
else
  skipped+=("git 钩子：$PROJECT 不是 git 仓库")
  echo "警告：$PROJECT 不是 git 仓库，跳过钩子设置。"
fi

# ---------- 9. 汇总 ----------
echo
echo "agent-kit 安装完成：$PROJECT$( (( CRAWLER )) && echo "（含爬虫规则）" )"
print_list() { local title="$1"; shift; echo "$title（$#）"; (( $# )) && printf '  %s\n' "$@"; return 0; }
print_list "新建" "${created[@]+"${created[@]}"}"
print_list "更新" "${updated[@]+"${updated[@]}"}"
print_list "未变" "${unchanged[@]+"${unchanged[@]}"}"
print_list "跳过" "${skipped[@]+"${skipped[@]}"}"
