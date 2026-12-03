# agent-kit

负责人 + 网页助手 + Claude Code + Codex 的协作工作流，打包成可以装到任何项目里的工具包。

- 负责人定方向，网页助手把想法写成 brief。
- Claude Code 当产品经理、架构师和质量把关人：写任务卡、派发、review、写里程碑总结。不写代码。
- Codex 按任务卡在独立工作目录（git worktree）里实现，写完成报告。
- 派发脚本独立做交付检查：verify.sh 是否通过、有没有改禁止文件和依赖文件。
- main 分支受 pre-commit 保护：只能直接提交文档和流程文件，代码只能从任务分支合并进来。

## 结构

```
agent-kit/
  README.md
  install.sh                      安装或更新到某个项目
  scripts/dispatch.sh             派发任务给 Codex，结束后提交并做交付检查
  scripts/watch.sh                查看任务进度
  scripts/bundle.sh               生成给网页助手的项目现状包
  scripts/handoff.sh              列出登记表里的其他项目和它们写给本项目的交接文件
  projects.tsv                    登记表：装了 agent-kit 的项目（安装时自动生成，不进 git）
  githooks/pre-commit             main 分支保护
  templates/task.md               任务卡模板
  templates/report.md             完成报告模板
  templates/milestone.md          里程碑总结模板
  templates/handoff.md            跨项目交接文件模板
  templates/blank/                PROJECT.md、ROADMAP.md、DECISIONS.md、ARCHITECTURE.md、handoff-README.md、verify.sh 的空白模板（只在项目没有时创建）
  rules/claude-workflow.md        Claude Code 的角色和流程规则 → 装进 CLAUDE.md
  rules/agents-workflow.md        Codex 的角色和工作规则 → 装进 AGENTS.md
  rules/crawler.md                爬虫规则，只装给有爬虫的项目（--crawler）
  settings/claude-settings.json   Claude Code 通用权限配置，合并进项目的 .claude/settings.json
  tests/run.sh                    自测
```

## 安装

```bash
~/agent-kit/install.sh <项目目录>              # 普通项目
~/agent-kit/install.sh <项目目录> --crawler    # 有爬虫的项目，AGENTS.md 里加爬虫规则
~/agent-kit/install.sh <项目目录> --name ela   # 指定跨项目沟通用的项目名，默认是目录名的小写
```

需要 `git`、`python3`、GNU coreutils（`timeout`、`find -printf`）。

安装做的事：

| 内容 | 行为 |
|---|---|
| 登记表 `~/agent-kit/projects.tsv` | 登记本项目的名字和仓库位置。已登记的不变；`--name` 和原来不同时改名 |
| scripts/dispatch.sh、watch.sh、bundle.sh、handoff.sh；.githooks/pre-commit；docs/templates/* | 覆盖为工具包版本 |
| CLAUDE.md、AGENTS.md | 通用规则放在 `<!-- agent-kit:start -->` … `<!-- agent-kit:end -->` 标记块里。文件不存在就新建；有标记块只替换块内；没有标记块就追加到末尾。块外的项目内容不动 |
| docs/tasks、reports、reviews、milestones、briefs、questions、proposals、market、handoff | 不存在就创建（带 .gitkeep）。已经有的目录不动 |
| docs/PROJECT.md、ROADMAP.md、DECISIONS.md、ARCHITECTURE.md、docs/handoff/README.md、scripts/verify.sh | 只在不存在时创建空白模板 |
| .claude/settings.json | 合并通用 allow / deny 项，项目原有配置全部保留 |
| git 钩子 | 没有冲突时设置 `core.hooksPath=.githooks`。已设置别的 hooksPath，或检测到 husky / pre-commit / lefthook，就不动并打印警告 |

结束时打印新建、更新、未变、跳过四个列表。

## 更新

```bash
cd ~/agent-kit && git pull        # 或手动改完提交
~/agent-kit/install.sh <项目目录> [--crawler]   # 重复运行就是更新
```

项目专属的规则写在标记块外面，更新不会碰。

## 日常使用（在项目目录里）

```bash
scripts/dispatch.sh T-001                              # 派发（Claude Code 用 Bash 后台运行）
CODEX_NET=1 scripts/dispatch.sh T-001                  # 需要联网时
scripts/dispatch.sh T-001 docs/reviews/T-001-r1.md     # 返工（先把 main 合进任务分支）
scripts/watch.sh T-001                                 # 看进度，最多等 9 分钟
scripts/bundle.sh                                      # 给网页助手生成现状包
scripts/handoff.sh                                     # 看其他项目和它们写给本项目的交接文件
```

### dispatch.sh 派发前的准备

建好工作目录（git worktree）之后、启动 Codex 之前，派发脚本做三件事：

- 任务分支已存在（返工，或准备失败后重派）时，先在工作目录里 `git merge --no-edit main`，把 main 合进任务分支：沿用的工作目录停在分支原来的提交上，看不到 main 之后对任务卡、其他文档和已合并任务的改动。成功 → 日志记一行"已把 main（<短哈希>）合进 task/T-xxx"。冲突 → `git merge --abort`，状态文件记为"准备失败"，冲突文件列表写进日志，不启动 Codex，派发脚本以非零退出；冲突由人在 main 上处理，不交给 Codex。用合并不用变基，分支上 Codex 的提交和交付检查引用的哈希都保持原样。首次派发的分支从 main 新建，不需要合并。
- 项目有 `scripts/worktree-setup.sh` 就运行 `scripts/worktree-setup.sh <主仓库路径> <工作目录路径>`（两个绝对路径），由项目自己把虚拟环境、`node_modules`、本地配置文件等没入库的东西链接或装进工作目录。脚本非零退出 → 状态文件记为"准备失败"，脚本输出在日志里，不启动 Codex、不提交、不写交付检查，派发脚本以非零退出。项目没有这个脚本就跳过，日志里写一行。
- 把工作目录的 git 目录（`<主仓库>/.git/worktrees/<任务>`）加进 Codex 沙箱的可写范围，Codex 才能在工作目录里做 `git rm --cached`、`git checkout -- <路径>`、`git stash` 这类索引操作。对象库（`<主仓库>/.git/objects`）仍然只读，`git add` 等写对象的操作照旧失败，这是预期的：提交由派发脚本统一做。

### dispatch.sh 的产出（都在 `<项目名>-wt/logs/`）

| 文件 | 内容 |
|---|---|
| `T-xxx.status` | 状态文件：任务、状态、轮次、开始时间、Codex 进程号、日志、工作目录、结束时间、退出码、提交、检查文件 |
| `T-xxx-<时间>.log` | 合并 main 的输出（分支已存在时）+ worktree-setup.sh 的输出（如有）+ Codex 完整输出 |
| `T-xxx-<时间>-last.md` | Codex 最后一条消息 |
| `T-xxx-<时间>-verify.log` | 交付检查里 verify.sh 的输出 |
| `T-xxx-<时间>-check.md` | 交付检查结果 |

状态流转：准备中（合并 main、跑 worktree-setup.sh）→ 运行中 → 检查中（Codex 已结束，脚本在提交和跑 verify.sh）→ 完成 / 失败（退出码 N）/ 被终止（信号 N）。合并 main 冲突或 worktree-setup.sh 失败时停在"准备失败"。

Codex 无论正常结束、报错还是被终止，脚本都继续：有改动就用 `--no-verify` 提交到任务分支，然后写交付检查。检查内容：完成报告是否存在、verify.sh 是否通过（脚本独立运行）、是否改了禁止文件、是否改了依赖文件、是否改了 verify.sh、未跟踪的新文件（Codex 新建的，已一并提交，review 时判断该不该入库）、全部改动文件列表。

### watch.sh 的退出码

| 退出码 | 含义 |
|---|---|
| 0 | 任务已结束，已打印最终状态和交付检查；准备失败时打印派发日志（合并冲突的文件列表或 worktree-setup.sh 的输出） |
| 3 | 等满 9 分钟仍在运行（含准备中、检查中），已打印已运行时长、距最后一次活动的分钟数、日志最后 40 行、工作目录 git status |
| 4 | 状态文件说运行中，但 Codex 进程已不存在：派发脚本可能被中断，需要负责人手动提交工作目录改动并补检查。Claude Code 不自行补救，在 docs/questions/ 写明任务编号和日志位置 |
| 1 | 参数错误或找不到状态文件 |

`WATCH_MAX_SECONDS` 和 `WATCH_INTERVAL` 可以改等待上限和间隔。

### pre-commit

只在 main 上生效。允许直接提交：docs/、CLAUDE.md、AGENTS.md、.claude/、.githooks/、scripts/、.gitignore、以 README 开头的文件。其他文件拒绝并列出文件名。合并提交不受影响。主分支名可用 `BASE_BRANCH` 环境变量改。

## 跨项目沟通（docs/handoff）

每个装了 agent-kit 的项目都有 `docs/handoff/`，放这个项目**写给其他项目**的文件。其他项目的 Claude Code 直接到这个目录读，不用负责人转述。

- 登记表：`install.sh` 每次运行都把项目登记到 `~/agent-kit/projects.tsv`（每行 `项目名<TAB>仓库绝对路径`，位置可用环境变量 `AGENT_KIT_REGISTRY` 改）。项目靠它知道还有哪些项目、对方叫什么、仓库在哪，不用负责人到两边各说一次。
- 项目名：`--name` 指定，只能用小写字母、数字和连字符。不给时沿用已登记的名字，没登记过就用目录名的小写。名字被另一个还存在的项目占用时安装报错。登记的目录已经不存在时，同名的新项目直接顶替。
- 位置：`docs/handoff/<对方项目名>/H-xxx.md`，格式见 `docs/templates/handoff.md`。
- `scripts/handoff.sh`：打印本项目的名字、登记表里的其他项目、其他项目仓库里 `docs/handoff/<本项目名>/` 下的文件（带状态和最后提交日期）。直接放在对方 `docs/handoff/` 下、没分子目录的文件单独列出。只读。
- `docs/handoff/README.md` 记这个项目的约定、发出过的文件、收到的文件读到哪了。项目已有自己的 README 时安装不覆盖；它的约定和通用规则不一样时以它为准。
- 各项目只写自己的仓库，对其他项目的仓库只读。答复写在自己这边的新文件里。
- Claude Code 每次会话开始时运行 `scripts/handoff.sh`，和 README 里收到的文件对照，发现新文件（规则在 `rules/claude-workflow.md` 的 3.8 和第 7 节）。
- 项目搬了位置：在新位置重新运行 `install.sh <新目录> --name <原名>`。不再用的项目：手动从登记表删掉那一行。
- Codex 不写也不改 `docs/handoff/`；派发脚本的交付检查把它列为禁止文件。

## 自测

```bash
~/agent-kit/tests/run.sh
```

在临时目录里模拟项目，用假的 codex 命令跑派发，覆盖：首次安装保留原有内容、重复安装结果相同、Codex 正常 / 报错 / 被终止三种情况的状态文件、提交和检查文件、worktree-setup.sh 成功 / 失败 / 不存在、返工派发先把 main 合进任务分支、合并冲突时准备失败、watch.sh 运行中和结束后的输出、pre-commit 拒绝代码提交和放行合并、登记表的登记 / 改名 / 重名，以及 handoff.sh 列出其他项目写来的文件。

## 已知限制

- Claude Code 的 `Bash(...)` 权限按命令前缀匹配。`Bash(git commit --no-verify:*)` 挡得住以这个前缀开头的命令，挡不住 `git commit -m x --no-verify` 这种写法。真正的保护靠 pre-commit 钩子和规则文件。
- `install.sh` 不碰 `.gitignore`。`<项目名>-wt/` 在项目目录外面，不需要忽略。
- watch.sh 的"距最后一次活动"依赖 GNU `find -printf`；在 macOS 上需要先装 coreutils/findutils。
- 派发脚本被 `kill -9` 时没有机会收尾，状态文件会停在"运行中"，watch.sh 退出码 4 时按提示手动处理。
