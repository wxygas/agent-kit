#!/usr/bin/env bash
# 跨项目沟通：列出登记表里的其他项目，以及它们仓库里写给本项目的交接文件。
# 用法：scripts/handoff.sh
# 登记表由 agent-kit 的 install.sh 维护，每行：项目名<TAB>仓库绝对路径。
# 位置默认 ~/agent-kit/projects.tsv，可用环境变量 AGENT_KIT_REGISTRY 改。
# 只读：不改本项目和其他项目的任何文件。
set -euo pipefail

REG="${AGENT_KIT_REGISTRY:-$HOME/agent-kit/projects.tsv}"

# 本项目的仓库位置。在任务工作目录（worktree）里运行时，取主仓库的位置。
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
common="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
[[ -n "$common" && "${common##*/}" == ".git" ]] && ROOT="${common%/.git}"

if [[ ! -f "$REG" ]]; then
  echo "找不到登记表：$REG"
  echo "请负责人对本项目重新运行 agent-kit 的 install.sh。"
  exit 1
fi

ME=""
names=()
paths=()
while IFS=$'\t' read -r name path _; do
  [[ -z "$name" || "$name" == \#* || -z "$path" ]] && continue
  if [[ "$path" == "$ROOT" ]]; then
    ME="$name"
  else
    names+=("$name"); paths+=("$path")
  fi
done < "$REG"

if [[ -z "$ME" ]]; then
  echo "本项目（$ROOT）不在登记表 $REG 里。"
  echo "请负责人对本项目重新运行 agent-kit 的 install.sh。"
  exit 1
fi

# 一份交接文件的一行说明：路径、状态、最后提交日期
describe() { # <仓库> <文件绝对路径> <要显示的字段：状态|给>
  local repo="$1" f="$2" field="$3" value date
  value="$(grep -m1 "^${field}：" "$f" 2>/dev/null || true)"
  [[ -z "$value" ]] && value="${field}：（文件里没写）"
  date="$(git -C "$repo" log -1 --format=%cs -- "$f" 2>/dev/null || true)"
  if [[ -z "$date" ]]; then
    date="还没提交"
  elif [[ -n "$(git -C "$repo" status --porcelain -- "$f" 2>/dev/null)" ]]; then
    date="最后提交 $date，之后有未提交的改动"
  else
    date="最后提交 $date"
  fi
  printf '%s\n    %s；%s\n' "$f" "$value" "$date"
}

echo "本项目：$ME（$ROOT）"
echo "本项目写给其他项目的文件放在：docs/handoff/<对方项目名>/H-xxx.md"
echo
echo "## 登记表里的其他项目"
if (( ${#names[@]} == 0 )); then
  echo "（没有）"
fi
for i in "${!names[@]}"; do
  if [[ -d "${paths[$i]}" ]]; then
    printf '%s\t%s\n' "${names[$i]}" "${paths[$i]}"
  else
    printf '%s\t%s（目录不存在，请告诉负责人）\n' "${names[$i]}" "${paths[$i]}"
  fi
done

echo
echo "## 其他项目写给本项目的文件"
found=0
for i in "${!names[@]}"; do
  dir="${paths[$i]}/docs/handoff/$ME"
  [[ -d "$dir" ]] || continue
  while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    describe "${paths[$i]}" "$f" "状态"
    found=1
  done < <(find "$dir" -maxdepth 1 -type f -name '*.md' ! -name 'README*' | sort)
done
(( found )) || echo "（没有）"

# 有的项目沿用旧约定，文件直接放在 docs/handoff/ 下，不分子目录。给谁的要看文件里"给："一行。
loose=0
for i in "${!names[@]}"; do
  dir="${paths[$i]}/docs/handoff"
  [[ -d "$dir" ]] || continue
  while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    if (( ! loose )); then
      echo
      echo "## 没有按项目分目录的文件（看\"给：\"一行判断是不是给本项目的）"
      loose=1
    fi
    describe "${paths[$i]}" "$f" "给"
  done < <(find "$dir" -maxdepth 1 -type f -name '*.md' ! -name 'README*' | sort)
done
exit 0
