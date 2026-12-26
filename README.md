# Project Vibe Spec

用于 Vibe Coding 项目工作规范：在用户目标与数据决策、代码、文档、测试、进度和 Git 交付之间保持同一份可追溯的事实来源。可逆工作默认自主推进，暂停点动作才需同意。它是一个通用 Agent Skill，基于跨工具的 `SKILL.md` 标准，可直接用于 Claude Code、Codex 以及其他支持该格式的编码 Agent。

## 开发入口

**修改本 Skill 之前先读 [AGENTS.md](./AGENTS.md)。** 全部文档在 [`docs/`](./docs/)：`docs/*.md` 是 Skill 运行时读取的参考规范，`docs/**/*.md.template` 是复制给被治理项目的模板。常用入口：

| 文档 | 内容 |
|---|---|
| [SKILL.md](./.agents/skills/vibe-spec/SKILL.md) | Skill 入口：核心约束、分级路由、暂停点判定、文档同步与验证交付 |
| [routing.md](./docs/routing.md) | 任务分类与分级、跨模块条件、记录预算、授权边界 |
| [decision-gates.md](./docs/decision-gates.md) | 暂停点清单、数据与发布授权、需求变更 |
| [execution.md](./docs/execution.md) | 实现纪律、不污染宿主机、Bug 排查、熔断、任务委派 |
| [verification.md](./docs/verification.md) | 证据复用、完成声明、验收维度、Git 交付、临时产物 |
| [document-maintenance.md](./docs/document-maintenance.md) | 文档职责与默认路径、更新矩阵、写作要点 |
| [onboarding.md](./docs/onboarding.md) | 首次接入、文档位置与命名、编号接管、幂等协议 |

## 文档布局

仓库根目录下 `docs/` 与 `.agents/` 平级：`docs/` 是规范文档和模板，`.agents/skills/vibe-spec/` 是 Skill 本体（`SKILL.md`、`agents/openai.yaml`、`scripts/`、`VERSION`），其下的 `docs` 和 `AGENTS.base.md` 是指向仓库根的符号链接。无既有约定时，被治理项目采用以下 `docs/` 布局：

```text
README.md                      # 项目入口：开发入口、启动、检查、当前能力、后续实施
AGENTS.md                      # 开发约束：通用规则 + 项目专属规则
.vibe-spec.conf                # 可选：项目约定配置，声明真实文档路径、根目录文档与关闭的机械规则
docs/
├── document-map.md            # 文档地图：职责到实际路径的唯一索引
├── architecture.md            # 技术架构基线：模块、依赖、数据、检查命令、验收维度
├── product.md                 # 产品设计
├── design/                      # 界面设计文档与设计稿（有界面时）
├── <domain>-business-flow.md  # 业务流程（按业务域）
├── requirements.md            # 需求台账
├── requirements/
│   └── REQ-NNN-slug.md        # 需求记录
├── decisions.md               # 决策台账
├── decisions/
│   └── ADR-NNN-slug.md        # 架构决策记录：原因、决策与影响、替代方案、验证
├── audits/
│   └── <slug>.md              # 验收记录：实现范围、已验证、限制与未验证、临时产物
├── progress.md                # 项目进度与大任务台账
├── progress/
│   └── <slug>.md              # 功能进度记录（大任务）
└── bugs.md                    # Bug 台账
```

只为当前必需且确实缺失的职责补文档。项目已有约定时沿用，并在文档地图写明真实路径。

## 安装

仓库同步托管在 GitHub 和 Gitee。Skill 本体在 `.agents/skills/vibe-spec/`，安装目录名统一为 `vibe-spec`，与 `SKILL.md` 的 `name` 一致。

当前版本为 **2.0.0**。安装脚本和校验脚本共用 [分发清单](install-files.txt)，仅清单内的文件进入安装包。

| 环境 | 使用方式 |
|---|---|
| macOS、Linux、WSL | 在 Bash 中运行 `bash install.sh <目标>` |
| Windows PowerShell、CMD | 安装 Git for Windows 并确保 `git.exe` 在 PATH 中，运行 `.\install.cmd <目标>` |
| Windows Git Bash、其他兼容环境 | 使用 Bash 入口，无需启用 Git 符号链接检出 |

安装需要 Bash 3.2 及以上、tar、find、cksum、sort、cmp 等常用命令。Git 仓库定位和旧克隆升级需要 Git。执行检查需 Git 和 Perl 5。精简系统需先提供这些工具。Windows 入口调用同一份 Bash 脚本，WSL 与 Windows 的用户目录可能不同。

**不要直接把仓库克隆进技能目录**：`SKILL.md` 不在仓库根目录，克隆进去宿主找不到入口。用安装脚本，它只响应显式指定的目标，不在宿主机上做未经指定的写入：

```bash
git clone https://github.com/coderlishang/Project-vibe-spec
cd Project-vibe-spec
./install.sh agents      # ~/.agents/skills/vibe-spec：Codex 及使用开放技能目录的 Agent
./install.sh claude      # ~/.claude/skills/vibe-spec：Claude Code
./install.sh codex       # ~/.codex/skills/vibe-spec：旧版 Codex
skill_repo="$PWD"
./install.sh             # 不带参数：只显示将要写入的路径，不创建任何文件
```

项目级安装要先进入目标项目，执行 `bash "$skill_repo/install.sh" project`。Windows 可从目标项目执行 `C:\path\to\Project-vibe-spec\install.cmd project`。脚本安装到项目根目录的 `.agents/skills/vibe-spec`，在源码仓库中执行会跳过。

Gitee 把 clone 地址换成 `https://gitee.com/codelishang/project-vibe-spec`。

安装后若 `/vibe-spec` 没有出现，重启 Claude Code 或执行 `/reload-skills`；Codex 重启或重新扫描后通过 `$vibe-spec` 调用。其他 Agent 只要支持 `SKILL.md` 技能格式，把 `.agents/skills/vibe-spec/` 放进其技能目录，用仓库根 `docs/` 的内容替换其中的 `docs` 符号链接，并把根 `AGENTS.md` 复制为其中的 `AGENTS.base.md`。

### 升级

从 **1.0.0** 升级到 **2.0.0** 时，在技能目录之外准备新版源码，执行同一目标的安装命令。旧版没有 `VERSION` 文件时，按 `assets/governance-starter` 与 `references` 识别 1.0.0。版本、分发清单相同且文件齐全时跳过。若同一版本更新了分发内容或缺文件，重新安装并保留用户改动。

升级在目标同级目录准备新包和原目录副本，请预留空间并避免同时编辑目标。切换失败时脚本尝试恢复旧版。若异常断电后存在 `.vibe-spec-install.lock`，先确认没有安装进程并检查其中的 `old`，保留好原文件再处理锁目录。

- **装过的目录**：`.vibe-spec-manifest` 记录上次安装的文件；被你改过的文件和后来新增的文件移入 `.vibe-spec-preserved/`。
- **旧版是 git 克隆的目录**：`.git` 原地保留，未提交的修改和未跟踪的文件同样移入 `.vibe-spec-preserved/`，其余旧文件由 git 历史恢复。升级后该目录的内容已与旧提交不一致，以后用安装脚本升级，不要在里面 `git pull`。
- **既没有清单也不是 git 克隆的旧版目录**：无法分辨哪些文件被改过，原有文件全部视为你的文件移入 `.vibe-spec-preserved/`，确认无用后再删除。
- `.vibe-spec-preserved/` 只在有需要保留的文件时出现，跨升级保留，确认后可删除。
- 目标目录里没有 vibe-spec 时脚本拒绝改动。目标是指向别处的符号链接时也不改动，只提示。

之前直接克隆进技能目录的，把仓库移出技能目录并更新到最新后，再执行对应安装命令即可升级，不需要重新克隆；源码仓库本身位于目标路径时脚本会拒绝原地安装。

被旧版模板治理过的项目继续沿用既有布局：接入审计会把真实路径写进文档地图，不做强制迁移。

## 检查

```bash
bash tests/validate_skill.sh
```

校验覆盖元数据、文件与布局约束、相对链接和关键契约断言，并在隔离的临时目录里真实执行安装脚本：核对显式目标的安装产物，确认不带参数时不写入任何文件、在源码仓库内执行 `project` 不会把技能装回自身。GitHub Actions 配置了 Ubuntu、macOS 和 Windows Git Bash 三个平台，Windows 另从 PowerShell 调用批处理入口。

修过的每个 Bug 都在属性测试里固化为不变量，由随机输入批量验证；`validate_skill.sh` 会一并执行：

```bash
bash tests/property-test.sh                 # 默认固定种子，结果可复现
PROP_SEED=7 PROP_CASES=20 bash tests/property-test.sh   # 换种子、加大用例数探索边界
```

给被治理项目做机械检查的两个脚本，每条发现输出规则 ID、位置和说明，有发现时退出码为 1：

```bash
perl .agents/skills/vibe-spec/scripts/lint-diff.pl        # 代码规范：内连接、断言、日志格式、注释、Redis 过期、方法抽取等
perl .agents/skills/vibe-spec/scripts/lint-docs.pl .      # 文档结构：布局、命名、编号、必备章节、状态取值、链接
```

它们的判定由 `bash tests/lint-test.sh` 用夹具回归：违规用例的每条规则都必须命中，合规用例必须零发现。

两个脚本的规则与路径都是默认值，项目已有规范、设计约定或文档布局优先。项目根目录放 `.vibe-spec.conf`（模板见 `docs/vibe-spec.conf.template`）声明差异：

- 路径项 `document_map`、`requirements_ledger`、`requirements_dir`、`decisions_ledger`、`decisions_dir`、`bugs_ledger`、`progress_ledger`、`progress_dir`、`audits_dir`、`architecture` 指向文档真实位置；
- `root_docs` 列出允许留在根目录的其他 Markdown 文档；
- `disable` 列出与项目既有规范或设计约定冲突的规则 ID，关闭原因写入接入记录或 `AGENTS.md`。

不要为通过检查改造项目既有目录、命名、代码风格或设计约定。

## 任务分级

治理强度由本次任务决定，不由项目规模决定：

| 级别 | 适用条件 | 记录要求 |
|---|---|---|
| 轻量 | 精确、单点、低风险 | 台账一行 |
| 标准 | 单模块、目标明确 | 简版需求记录 |
| 跨模块 | 触发跨模块条件 | 详细需求记录 + 影响分析 + 行为验收矩阵 |
| 大任务 | 多阶段、多会话、数据/迁移/外部系统 | 详细需求记录 + 功能进度文档 |

改一行文案不需要流程与文档；触及暂停点（部署、删数据、force push、对外动作、安全边界）无论多小都先取得同意，可逆改动直接推进。只要求提交、推送或创建 PR 时不套用需求流程。

## 暂停点

| 暂停点 | 触发 |
|---|---|
| 部署与发布 | 部署、发布、打 Tag、上线 |
| 破坏性数据操作 | 删除数据、存量/生产 schema 的破坏性迁移 |
| 共享历史 | force push、重写共享分支 |
| 对外动作 | 发消息、凭据、付费、跨网传输 |
| 安全边界 | 改认证授权或数据暴露面 |

其余可逆工作默认自主推进，不等确认；交付说明交代关键选择。清单与数据、发布授权细则见 [docs/decision-gates.md](./docs/decision-gates.md)。完成声明只基于实际运行过的检查，交付最后必须拿出实证验收；验证状态与发布授权分离。Agent 不污染宿主机：只在项目目录内写文件，不做全局安装，不改系统或全局配置，用完释放端口和进程。

## 使用示例

Claude Code：

```text
使用 /vibe-spec，为这个仓库建立项目契约和需求台账。
```

Codex：

```text
使用 $vibe-spec，为这个仓库建立项目契约和需求台账。
```

```text
使用 vibe-spec 接着上次的进度文档继续：先用 Git 和测试核验现状，再推进下一个阶段。
```

```text
使用 vibe-spec 把聊天历史改成向上滚动分页。这涉及历史接口、实时消息去重和滚动锚点，按跨模块处理。
```

## 当前能力与边界

- 已覆盖：任务分级路由、暂停点判定、跨模块影响分析与行为验收矩阵、需求/决策/Bug/进度台账、ADR 与验收记录、文档联动、证据复用、Git 交付与临时产物清理；开发规范覆盖最小改动、真实模拟验证、日志与注释、SQL 关联、Redis key 过期。
- 首次接入先做只读审视：轻量任务不写任何契约文件，标准及以上任务或用户明确要求接入时才补齐。已有同类文档会被沿用，缺失职责才使用模板补齐；随后把真实位置写入文档地图（默认 `docs/document-map.md`），并在 `AGENTS.md` 中关联这个索引。
- 技术架构基线默认命名为 `docs/architecture.md`。`PRD` 通常指产品需求文档，项目已有的 `docs/PRD.md` 按内容归类，不强制改名。
- 模板提供默认结构。技术栈、运行命令、远程仓库、部署方式、产品规则和具体业务流程写入目标项目自己的文档，不写死在通用 Skill 中。
