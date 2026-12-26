#!/usr/bin/env bash
# vibe-spec 静态校验：元数据、文件清单与布局、相对链接、占位符、关键契约断言与安装脚本冒烟。
# 兼容 bash 3.2+。只在系统临时目录下创建隔离目录，退出时清理；不读写真实的用户目录。
# 用法：bash tests/validate_skill.sh
set -euo pipefail
unset CDPATH

# 安装用例会切换工作目录，临时 HOME 必须始终指向同一个绝对路径。
TMPDIR="$(cd -- "${TMPDIR:-/tmp}" && pwd -P)"
export TMPDIR

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
skill_dir="$repo_dir/.agents/skills/vibe-spec"
skill="${skill_dir}/SKILL.md"
agents_md="${repo_dir}/AGENTS.md"
readme_md="${repo_dir}/README.md"

fail() { echo "FAIL: $*" >&2; exit 1; }

[[ "$TMPDIR/" != "$repo_dir/"* ]] || fail "TMPDIR 必须位于源码仓库之外，避免复制测试目录"

# 临时目录统一放 tmp_root 下，退出时清理；根目录须在父 shell 创建，放进 $(...) 会被子 shell 丢弃。
tmp_root=""
cleanup() { if [[ -n "$tmp_root" ]]; then rm -rf "$tmp_root"; fi; }
trap cleanup EXIT
ensure_tmp_root() {
  if [[ -z "$tmp_root" ]]; then
    tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/vibe-spec-validate.XXXXXX")"
  fi
}

# 按字符（而非字节）计数；perl 缺失时跳过依赖它的检查。
char_count() { printf '%s' "$1" | perl -CSD -ne 'print length($_)'; }
have_perl=false
command -v perl >/dev/null 2>&1 && have_perl=true

# --- 0. 脚本自身语法 ---
bash -n "$repo_dir/install.sh" || fail "install.sh 语法错误"
bash -n "$repo_dir/tests/lint-test.sh" || fail "lint-test.sh 语法错误"
bash -n "$repo_dir/tests/property-test.sh" || fail "property-test.sh 语法错误"
bash -n "$repo_dir/tests/validate_skill.sh" || fail "validate_skill.sh 语法错误"

# --- 1. SKILL.md 元数据与长度 ---
[[ -f "$skill" ]] || fail "SKILL.md 不存在"
head -n 1 "$skill" | grep -qx -- '---' || fail "SKILL.md 缺少 frontmatter 开始符"
awk 'NR > 1 && /^---$/ { found = 1; exit } END { exit !found }' "$skill" \
  || fail "SKILL.md frontmatter 未闭合"
grep -qx 'name: vibe-spec' "$skill" || fail "name 必须是 vibe-spec"
grep -q '^description: Use when ' "$skill" || fail "description 应以 'Use when ' 开头"
awk 'END { if (NR > 160) exit 1 }' "$skill" \
  || fail "SKILL.md 超过 160 行（当前 $(wc -l < "$skill" | tr -d ' ') 行）"
if [[ "$have_perl" == true ]]; then
  description="$(sed -n '/^description: /p' "$skill" | sed 's/^description: //')"
  desc_len="$(char_count "${description}")"
  ((desc_len >= 1 && desc_len <= 1024)) || fail "description 长度须为 1-1024 字符（当前 ${desc_len}）"
  dense="$(perl -CSD -ne 'chomp; print "$.: ".length($_)."\n" if length($_) > 200' "$skill")"
  [[ -z "$dense" ]] || fail "SKILL.md 存在超过 200 字符的压缩长行（行号: 长度）"${dense}
fi

# --- 2. 文件清单 ---
repo_only=(README.md install.sh install.cmd install-files.txt tests/lint-test.sh tests/property-test.sh)
required_files=("${repo_only[@]}" .agents/skills/vibe-spec/AGENTS.base.md)
while IFS= read -r file || [[ -n "$file" ]]; do
  file="${file%$'\r'}"
  for item in "${required_files[@]}"; do
    [[ "$item" != "$file" ]] || fail "分发清单含仓库专用文件或重复项：$file"
  done
  required_files+=("$file")
done < "$repo_dir/install-files.txt"
for f in "${required_files[@]}"; do
  [[ -f "$repo_dir/$f" ]] || fail "缺少必需文件: $f"
done

in_list() {
  local item="$1"
  local candidate
  shift
  for candidate in "$@"; do
    [[ "$candidate" == "$item" ]] && return 0
  done
  return 1
}

# 被 git 忽略的本地文档不属于仓库内容：不参与下列检查，也不随技能安装
ignored_files="$(git -C "$repo_dir" -c core.quotePath=false ls-files --others --ignored --exclude-standard 2>/dev/null || true)"
is_ignored() {
  [[ $'\n'"$ignored_files"$'\n' == *$'\n'"${1#"$repo_dir"/}"$'\n'* ]]
}

# --- 2b. 布局约束：根目录只留 README.md、AGENTS.md；docs/ 与 .agents/ 平级，Skill 位于 .agents/skills/vibe-spec/ ---
for unexpected in references assets agents scripts SKILL.md VERSION; do
  if [[ -e "$repo_dir/$unexpected" ]]; then fail "根目录不应有 ${unexpected}：Skill 文件放在 .agents/skills/vibe-spec/，文档放在 docs/ 下"; fi
done
while IFS= read -r -d '' md; do
  case "${md#"$repo_dir"/}" in
    AGENTS.md | README.md) ;;
    *) fail "根目录只允许 README.md 和 AGENTS.md，发现: ${md#"$repo_dir/"}" ;;
  esac
done < <(find "$repo_dir" -mindepth 1 -maxdepth 1 -name '*.md' -print0)
while IFS= read -r -d '' f; do
  case "${f#"$skill_dir"/}" in
    SKILL.md | VERSION | agents/openai.yaml | scripts/VibeSpec.pm | scripts/lint-diff.pl | scripts/lint-docs.pl | docs | AGENTS.base.md) ;;
    *) fail ".agents/skills/vibe-spec/ 下存在清单外的文件: ${f#"$skill_dir"/}" ;;
  esac
done < <(find "$skill_dir" -type f -print0)
# 技能目录里的 docs 与 AGENTS.base.md 是指向仓库根的符号链接。
# 检出时未启用符号链接的平台（如 Windows 默认）上它们是只含目标路径的文本文件：不报错，跳过相关链接检查，安装不受影响。
skill_links_broken=false
for pair in "docs|../../../docs" "AGENTS.base.md|../../../AGENTS.md"; do
  name="${pair%%|*}"
  want="${pair#*|}"
  if [[ -L "$skill_dir/$name" ]]; then
    [[ "$(readlink "$skill_dir/$name")" == "$want" ]] || fail "链接目标错误：$name"
    continue
  fi
  if [[ -f "$skill_dir/$name" && "$(cat "$skill_dir/$name")" == "${want}" ]]; then
    skill_links_broken=true
  else
    fail ".agents/skills/vibe-spec/${name} 须是指向 ${want} 的符号链接"
  fi
done

# docs/ 下不得有清单外的文档；增删文档时同步更新本清单。
while IFS= read -r -d '' doc; do
  is_ignored "$doc" && continue
  # 变量后紧跟中文时必须用花括号：bash 3.2 会把多字节字符并入变量名。
  in_list "${doc#"$repo_dir"/}" "${required_files[@]}" \
    || fail "docs/ 下存在清单外的文档: ${doc#"$repo_dir/"}"
done < <(find "$repo_dir/docs" -type f -print0)
# docs/ 下的文件名须为小写 kebab-case；记录前缀（REQ-/ADR-）与序号占位符 NNN 除外。
while IFS= read -r -d '' tpl; do
  is_ignored "$tpl" && continue
  name="${tpl##*/}"
  name="${name%.template}"
  case "$name" in
    REQ-* | ADR-*) name="${name#????NNN-}" ;;
  esac
  [[ "$name" != *[ABCDEFGHIJKLMNOPQRSTUVWXYZ_]* ]] \
    || fail "docs/ 下的文件名须用小写 kebab-case: ${tpl#"$repo_dir/"}"
done < <(find "$repo_dir/docs" -type f -print0)

# --- 2c. git 暂存区里的路径大小写须与工作区一致 ---
# 大小写不敏感的文件系统可能漏记仅改变大小写的重命名，导致 Linux 检出后找不到文件。
if git -C "$repo_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  tracked="$(git -C "$repo_dir" ls-files -- docs .agents)"
  for f in "${required_files[@]}"; do
    case "$f" in docs/* | .agents/*) ;; *) continue ;; esac
    if [[ $'\n'"$tracked"$'\n' != *$'\n'"$f"$'\n'* ]]; then
      if printf '%s\n' "$tracked" | grep -qixF -- "$f"; then
        fail "git 暂存区里的路径大小写与工作区不一致: ${f}（只改大小写的重命名要用两步 git mv）"
      fi
    fi
  done
fi

# --- 3. 每份参考文档（docs/*.md）有「何时读取」导航，且被 SKILL.md 索引 ---
while IFS= read -r -d '' ref; do
  is_ignored "$ref" && continue
  grep -q '^## 何时读取' "$ref" || fail "${ref##*/} 缺少 '## 何时读取'"
  grep -qF "docs/${ref##*/}" "$skill" || fail "SKILL.md 未索引 ${ref##*/}"
done < <(find "$repo_dir/docs" -mindepth 1 -maxdepth 1 -name '*.md' -type f -print0)

# --- 4. 相对链接有效性；技能目录里的 docs 是指向仓库根 docs/ 的符号链接，链接须物理可达 ---
# 模板文件按复制后的目标文件名解析（链接 x 可指向 x.template）
broken=()
check_file_links() {
  local file="$1" dir target targets rel
  dir="${file%/*}"
  targets="$(grep -oE '\]\([^)]+\)' "$file" | sed -e 's/^](//' -e 's/)$//' || true)"
  [[ -z "$targets" ]] && return 0
  while IFS= read -r target; do
    case "$target" in
      http://*|https://*|\#*|/*|mailto:*) continue ;;
    esac
    rel="${target%%#*}"
    [[ -z "$rel" ]] && continue
    if [[ -e "$dir/$rel" ]] \
      || { [[ "$file" == *.template ]] && [[ -e "$dir/$rel.template" ]]; }; then
      continue
    fi
    broken+=("${file#"$repo_dir"/} -> $target")
  done <<< "$targets"
}
while IFS= read -r -d '' md; do
  # 检出未启用符号链接时，技能目录里的 docs 链接无从解析，跳过
  is_ignored "$md" && continue
  if [[ "$skill_links_broken" == true && "$md" == "$skill_dir"/* ]]; then continue; fi
  # 符号链接的内容在它的真实位置检查
  if [[ -L "$md" ]]; then continue; fi
  check_file_links "$md"
done < <(find "$repo_dir" \( -name '*.md' -o -name '*.md.template' \) -not -path '*/.git/*' -not -path '*/.idea/*' -print0)
if ((${#broken[@]} > 0)); then fail "失效相对链接: ${broken[*]}"; fi

# --- 5. 脚手架占位符（模板文件本身即占位符，只查 SKILL 与参考文档） ---
if grep -qE 'TODO|TBD|FIXME' "$skill" "$repo_dir"/docs/*.md; then
  fail "SKILL.md 或 docs/ 的参考文档中发现 TODO/TBD/FIXME 占位符"
fi

# --- 6. 关键契约断言（字面匹配，避免正则误判） ---
assert_file=""
assert_text=""
assert_contains() {
  local LC_ALL=C
  if [[ "$assert_file" != "$2" ]]; then
    assert_text="$(< "$2")"
    assert_file="$2"
  fi
  [[ "$assert_text" == *"$1"* ]] || fail "$2 缺少关键内容: $1"
}

assert_contains '治理强度由本次任务决定' "$skill"
assert_contains '先按任务分级路由' "$skill"
assert_contains '## 默认自主与暂停点' "$skill"
assert_contains '验证状态与发布授权分离' "$skill"
assert_contains '不污染宿主机' "$skill"
assert_contains '熔断' "$skill"
assert_contains '幂等' "$skill"
assert_contains '@AGENTS.md' "$skill"
assert_contains '行为验收矩阵' "$skill"
assert_contains '不引入第二套同类库' "$skill"
assert_contains '不得呈现为已可用的功能' "$skill"
assert_contains '清理本次生成的临时产物' "$skill"
assert_contains '活文档只写当前成立的事实' "$skill"
assert_contains 'docs/document-map.md' "$skill"
assert_contains 'docs/audits/' "$skill"
assert_contains '.vibe-spec.conf' "$skill"

routing="$repo_dir/docs/routing.md"
assert_contains '## 何时读取' "$routing"
assert_contains '### 轻量' "$routing"
assert_contains '### 标准' "$routing"
assert_contains '### 跨模块' "$routing"
assert_contains '### 大任务' "$routing"
assert_contains '## 记录预算' "$routing"
assert_contains '## 跨会话恢复与上下文' "$routing"
assert_contains '## 串行与并行' "$routing"
assert_contains '## 自主与暂停' "$routing"
assert_contains '## 授权复用' "$routing"
assert_contains '行为验收矩阵' "$routing"
assert_contains '不构成充分授权' "$routing"
# 跨模块 6 条触发条件
for keyword in '写入入口' 'SSE' 'MCP' '运行时' '密钥' '迁移'; do
  assert_contains "$keyword" "$routing"
done

onboarding="$repo_dir/docs/onboarding.md"
assert_contains '## 写入时机' "$onboarding"
assert_contains '## 文档位置与命名' "$onboarding"
assert_contains '## 规则入口定位' "$onboarding"
assert_contains '## 规则条目的写法' "$onboarding"
assert_contains '## 编号与命名接管' "$onboarding"
assert_contains '## 重复接入：幂等协议' "$onboarding"
assert_contains '@AGENTS.md' "$onboarding"
assert_contains '只读模式' "$onboarding"
assert_contains '去掉 `.template` 后缀' "$onboarding"
assert_contains '## 机械检查与项目约定' "$onboarding"
assert_contains '.vibe-spec.conf' "$onboarding"

maintenance="$repo_dir/docs/document-maintenance.md"
assert_contains '## 更新矩阵' "$maintenance"
assert_contains '## 写作要点' "$maintenance"
assert_contains '## 写完检查' "$maintenance"
assert_contains '## 跨模块记录与验收' "$maintenance"
assert_contains '## 记录之间的链接' "$maintenance"
assert_contains 'docs/decisions/ADR-NNN-slug.md' "$maintenance"

gates="$repo_dir/docs/decision-gates.md"
assert_contains '## 暂停点清单' "$gates"
assert_contains '## 数据变更' "$gates"
assert_contains '## 需求变更' "$gates"
assert_contains '## 验证状态与发布授权分离' "$gates"
assert_contains '暂停点' "$gates"
assert_contains '回滚' "$gates"

execution="$repo_dir/docs/execution.md"
assert_contains '## 不污染宿主机' "$execution"
assert_contains '## Bug 排查' "$execution"
assert_contains '## 熔断' "$execution"
assert_contains '解除条件' "$execution"
assert_contains '## 任务委派' "$execution"
assert_contains '## 经验沉淀' "$execution"

verification="$repo_dir/docs/verification.md"
assert_contains '## 完成声明闭环' "$verification"
assert_contains '## Git 交付' "$verification"
assert_contains '## 临时产物与证据保留' "$verification"
assert_contains '端口' "$verification"
assert_contains '项目目录之外的改动' "$verification"
assert_contains '待实机回归' "$verification"
assert_contains 'force push' "$verification"

# 仓库自身的 AGENTS.md/README 兼作被治理项目的底稿
assert_contains '# 开发约束' "$agents_md"
assert_contains '## 通用规则' "$agents_md"
assert_contains '## 项目专属规则' "$agents_md"
assert_contains '@AGENTS.md' "$agents_md"
assert_contains '文档位置与命名' "$agents_md"
assert_contains '暂停点' "$agents_md"
assert_contains 'docs/decisions/' "$agents_md"
assert_contains '不污染宿主机' "$agents_md"
assert_contains '属性测试' "$agents_md"
assert_contains './AGENTS.md' "$readme_md"
assert_contains './docs/routing.md' "$readme_md"
assert_contains '不创建任何文件' "$readme_md"

# 开发规范：硬性规则须同时出现在规则文件、Skill 入口与执行细则
for rule in '最小改动' '新增代码' '临时数据表' '不能用断言' 'TEMPORARY' '类名 + 方法名 + 具体信息' 'AI 痕迹' '先定位根因' '左连接' '抽成单独的方法' '过期时间'; do
  assert_contains "$rule" "$agents_md"
done
for rule in '最小改动' '类名 + 方法名 + 具体信息' '左连接' '过期时间' '不能用断言'; do
  assert_contains "$rule" "$skill"
done
for rule in '## 测试与验证' '## 代码规范' '## 交付物像真人写的' 'UserAffinityService recoverUserAffinity error' '保证结果不变'; do
  assert_contains "$rule" "$execution"
done
# 「回归检查」旧表述与「不能用断言」冲突，不得回流
if grep -q '回归检查' "$skill" "$agents_md" "$execution" "$repo_dir/docs/verification.md"; then
  fail "「回归检查」与「测试类不能用断言」冲突，旧表述不得回流"
fi

# 交付最后必须拿出实证验收
assert_contains '实证验收' "$agents_md"
assert_contains '实证验收' "$skill"
assert_contains '实证验收' "$verification"
assert_contains '实证验收' "$execution"

# 模板关键结构
docs="$repo_dir/docs"
req_template="$docs/requirements/REQ-NNN-slug.md.template"
assert_contains '跨模块影响分析' "$req_template"
assert_contains '行为验收矩阵' "$req_template"
assert_contains '待确认问题' "$req_template"
assert_contains '状态：待澄清' "$req_template"
assert_contains '验收维度' "$req_template"
map_template="$docs/document-map.md.template"
assert_contains 'docs/decisions/ADR-NNN-slug.md' "$map_template"
assert_contains 'docs/audits/' "$map_template"
assert_contains '待修复方案确认' "$docs/bugs.md.template"
adr_template="$docs/decisions/ADR-NNN-slug.md.template"
assert_contains '## 原因' "$adr_template"
assert_contains '## 决策与影响' "$adr_template"
assert_contains '## 替代方案' "$adr_template"
assert_contains '## 验证' "$adr_template"
assert_contains '检查与构建命令' "$docs/architecture.md.template"
assert_contains '验收维度' "$docs/design/ui-guide.md.template"
assert_contains '熔断快照' "$docs/progress/slug.md.template"
audit_template="$docs/audits/slug.md.template"
assert_contains '## 已验证' "$audit_template"
assert_contains '## 限制与未验证' "$audit_template"
assert_contains '## 临时产物' "$audit_template"

# 防错前置：配置默认值与解析只有一份实现；每个机械规则都有夹具；项目约定优先的口径不得回退
for script in "$skill_dir/scripts/lint-diff.pl" "$skill_dir/scripts/lint-docs.pl"; do
  grep -q 'use VibeSpec' "$script" || fail "$(basename "$script") 未使用共享配置模块 VibeSpec.pm"
done
config_keys="$(perl -I "$skill_dir/scripts" -MVibeSpec=config_keys -e 'print "$_\n" for config_keys()')"
[[ -n "$config_keys" ]] || fail "VibeSpec.pm 未声明配置项"
for key in $config_keys; do
  grep -q "$key" "$docs/vibe-spec.conf.template" || fail "docs/vibe-spec.conf.template 缺少配置项说明: $key"
  grep -q "$key" "$docs/onboarding.md" || fail "docs/onboarding.md 缺少配置项说明: $key"
done
rule_ids="$(perl -ne 'print "$1\n" if /\bflag\(\x27((?:VS|VD)\d{2})\x27/' "$skill_dir/scripts/lint-diff.pl" "$skill_dir/scripts/lint-docs.pl" | sort -u)"
[[ -n "$rule_ids" ]] || fail "未找到任何机械规则 ID"
for rule in $rule_ids; do
  grep -q "$rule" "$repo_dir/tests/lint-test.sh" || fail "规则 $rule 缺少夹具回归（tests/lint-test.sh）"
  grep -q "$rule" "$repo_dir/docs/rule-map.md" || fail "规则 $rule 未登记到 docs/rule-map.md"
done
rule_map="$repo_dir/docs/rule-map.md"
assert_contains '## 何时读取' "$rule_map"
for n in $(seq 1 33); do
  grep -qE "^\| $n \|" "$rule_map" || fail "AGENTS.md 条目 $n 未登记到 docs/rule-map.md"
done
assert_contains 'install.sh' "$repo_dir/install.cmd"
assert_contains 'install-files.txt' "$repo_dir/install.sh"
assert_contains '项目约定优先' "$skill"
assert_contains '.vibe-spec.conf' "$agents_md"
if grep -q '既有代码与项目规范冲突时以规范为准' "$skill" "$agents_md" "$execution" "$docs/onboarding.md"; then
  fail "项目约定优先的口径回退：不得再写「既有代码与项目规范冲突时以规范为准」"
fi

# --- 7. openai.yaml 元数据（Codex 展示信息） ---
yaml="$skill_dir/agents/openai.yaml"
short_description="$(sed -n 's/^  short_description: "\(.*\)"$/\1/p' "$yaml")"
default_prompt="$(sed -n 's/^  default_prompt: "\(.*\)"$/\1/p' "$yaml")"
grep -q 'display_name: "Project Vibe Spec"' "$yaml" || fail "openai.yaml display_name 不符"
[[ -n "$short_description" && -n "$default_prompt" ]] || fail "openai.yaml 缺少 short_description 或 default_prompt"
[[ "$default_prompt" == *'$vibe-spec'* ]] || fail "openai.yaml 的 default_prompt 应以 \$vibe-spec 引用本 Skill"
if [[ "$have_perl" == true ]]; then
  short_len="$(char_count "$short_description")"
  prompt_len="$(char_count "$default_prompt")"
  ((short_len >= 20 && short_len <= 64)) || fail "openai.yaml short_description 长度须为 20-64 字符（当前 ${short_len}）"
  ((prompt_len <= 256)) || fail "openai.yaml default_prompt 超过 256 字符（当前 ${prompt_len}）"
fi

# --- 7b. 安装脚本只响应显式目标 ---
installer="$repo_dir/install.sh"
if grep -qE '^[[:space:]]*(all|auto)\)' "$installer"; then
  fail "install.sh 不应提供 all / auto 这类未经明确指定就写入的目标"
fi
grep -q '未创建任何文件' "$installer" || fail "install.sh 不带参数时应说明未创建任何文件"

# 限时执行并整组终止：失控的安装会递归自打包不结束，超时以 124 退出。
run_bounded() {
  local secs="$1"
  shift
  if [[ "$have_perl" == true ]]; then
    perl -e '
      my $secs = shift @ARGV;
      my $pid = fork();
      die "fork failed\n" unless defined $pid;
      if ($pid == 0) { setpgrp(0, 0); exec @ARGV or die "exec failed\n"; }
      $SIG{ALRM} = sub {
        kill "TERM", -$pid; sleep 2; kill "KILL", -$pid;
        print STDERR "TIMEOUT\n"; exit 124;
      };
      alarm $secs;
      waitpid($pid, 0);
      my $status = $?;
      alarm 0;
      exit(($status & 127) ? 128 + ($status & 127) : $status >> 8);
    ' -- "$secs" "$@"
  else
    "$@"
  fi
}

# --- 7c. 机械检查脚本：回归测试通过，且本仓库自身的改动零发现 ---
# 夹具由 tests/lint-test.sh 运行时生成到临时目录并清理，仓库里不存放仿真代码文件
[[ -x "$skill_dir/scripts/lint-diff.pl" && -x "$skill_dir/scripts/lint-docs.pl" ]] || fail "lint 脚本须有可执行权限"
ensure_tmp_root
for suite in lint property; do
  log="$tmp_root/$suite.log"
  bash "$repo_dir/tests/$suite-test.sh" | tee "$log" || fail "${suite} 测试执行失败"
  grep -qxF "vibe-spec $suite tests: PASS" "$log" || fail "${suite} 测试未完整执行"
done
skill_rel="${skill_dir#"$repo_dir"/}/"
lint_out=""
for script in lint-diff.pl lint-docs.pl; do
  arg=.
  if [[ "$script" == lint-diff.pl ]]; then
    if ! git -C "$repo_dir" rev-parse --show-toplevel >/dev/null 2>&1; then
      echo "SKIP: 无 Git 工作树，无法检查仓库差异"
      continue
    fi
    arg="${VIBE_BASE:-HEAD}"
  fi
  rc=0
  result="$(cd "$repo_dir" && perl "$skill_dir/scripts/$script" "$arg")" || rc=$?
  if (( rc > 1 )) || [[ "$rc" == 1 && -z "$result" ]]; then fail "$script 执行失败（退出码 $rc）"; fi
  if [[ -n "$result" ]]; then lint_out="${lint_out}${lint_out:+$'\n'}$result"; fi
done
# 位置格式为「路径:行号」。被 git 忽略的本地文档不属于仓库内容，其发现不计入；
# 检出未启用符号链接时，SKILL.md 里的 docs 链接无从解析，只放过这一类链接发现
if [[ -n "$lint_out" ]]; then
  filtered=""
  while IFS= read -r line; do
    loc="${line#*$'\t'}"
    loc="${loc%%$'\t'*}"
    if [[ "$skill_links_broken" == true && "$line" == "VD06"$'\t'"${skill_rel}SKILL.md:"* ]]; then continue; fi
    is_ignored "$repo_dir/${loc%:*}" && continue
    filtered="${filtered}${line}
"
  done <<< "$lint_out"
  lint_out="${filtered%$'\n'}"
fi
if [[ -n "$lint_out" ]]; then
  printf '%s\n' "$lint_out" | sed 's/^/  /' >&2
  fail "本仓库的改动没有通过自身的机械检查"
fi

# 用指定源码目录的安装脚本在隔离 HOME 下安装，日志写入 $3
run_installer() {
  local src="$1" target="$2" log="$3"
  ( cd "$src" && run_bounded 60 env HOME="$smoke_home" bash ./install.sh "$target" ) > "$log" 2>&1
}

must_install() {
  local rc=0
  run_installer "$1" "$2" "$3" || rc=$?
  if (( rc != 0 )); then sed "s|$smoke_home|<HOME>|g" "$3" >&2; fail "install.sh $2 失败（退出码 ${rc}）"; fi
}

# 目标目录里不得有备份、暂存目录；$2 用在失败说明里
no_residue() {
  local left
  left="$(find "$1" -name '.vibe-spec-staging*' -o -name '.vibe-spec-backup*')"
  [[ ! -e "${1%/*}/.vibe-spec-install.lock" ]] || fail "${2}后残留安装锁"
  [[ -z "$left" ]] || fail "${2}后残留：${left}"
}

# --- 8. 安装脚本冒烟：隔离的临时 HOME 下真实执行，不读写真实用户目录 ---
if [[ -n "${SKIP_INSTALL_SMOKE:-}" ]]; then
  echo "SKIP: install.sh smoke (SKIP_INSTALL_SMOKE 已设置)"
else
  ensure_tmp_root
  smoke_home="$(mktemp -d "$tmp_root/XXXXXX")"
  smoke_rc=0
  dev_files=(tests .git .github .idea .gitignore .gitattributes docs/bugs.md docs/architecture.md "${repo_only[@]}")

  # 显式目标：安装产物与源文件逐个一致，且不混入开发设施。
  run_bounded 60 env HOME="$smoke_home" bash "$repo_dir/install.sh" claude >/dev/null || smoke_rc=$?
  ((smoke_rc == 0)) || fail "install.sh claude 失败或超时（退出码 ${smoke_rc}，124 表示 60 秒内未结束）"
  smoke_target="$smoke_home/.claude/skills/vibe-spec"
  for f in "${required_files[@]}"; do
    in_list "$f" "${repo_only[@]}" && continue
    case "$f" in
      # 安装的底稿与仓库根 AGENTS.md 单独比对，检出时链接可能只是路径文本。
      AGENTS.md | "${skill_rel}AGENTS.base.md") continue ;;
      "$skill_rel"*) cmp -s "$repo_dir/$f" "$smoke_target/${f#"$skill_rel"}" || fail "安装产物与源文件不一致: $f" ;;
      docs/*) cmp -s "$repo_dir/$f" "$smoke_target/$f" || fail "安装产物缺少文档: $f" ;;
    esac
  done
  for dev in "${dev_files[@]}"; do
    if [[ -e "$smoke_target/$dev" ]]; then fail "安装产物混入不应分发的文件: $dev"; fi
  done
  if [[ -e "$smoke_target/.agents" ]]; then fail "安装产物里不应再嵌套 .agents/"; fi
  if [[ -L "$smoke_target/docs" || ! -d "$smoke_target/docs" ]]; then fail "安装产物里的 docs/ 不是真实目录（符号链接未被替换）"; fi
  stray="$(find "$smoke_target" -name '._*')"
  [[ -z "$stray" ]] || fail "安装产物包含 macOS 元数据文件: ${stray}"
  [[ -x "$smoke_target/scripts/lint-diff.pl" && -x "$smoke_target/scripts/lint-docs.pl" ]] \
    || fail "安装产物中的 lint 脚本丢失可执行权限"

  cmp -s "$repo_dir/AGENTS.md" "$smoke_target/AGENTS.base.md" || fail "安装产物缺少 AGENTS 底稿 AGENTS.base.md"
  # 安装产物的相对链接须按包内布局可达，不能残留只在本仓库成立的链接
  broken=()
  while IFS= read -r -d '' md; do check_file_links "$md"; done < <(find "$smoke_target" -type f -name '*.md' -print0)
  ((${#broken[@]} == 0)) || fail "安装产物中存在失效相对链接: ${broken[*]}"
  # 清单须列出安装文件，否则下次升级识别不出原样文件
  grep -q ' SKILL.md$' "$smoke_target/.vibe-spec-manifest" 2>/dev/null || fail "安装产物的清单 .vibe-spec-manifest 为空或缺 SKILL.md"
  grep -q ' docs/routing.md$' "$smoke_target/.vibe-spec-manifest" || fail "安装产物的清单没有列出 docs/ 下的文件"
  [[ ! -e "$smoke_target/.vibe-spec-preserved" ]] || fail "全新安装不应产生保留目录"

  # 另备三个版本做升级：各改 VERSION 与 SKILL.md，v3 再删一个模板
  v3="$smoke_home/src-v3"; v4="$smoke_home/src-v4"; v5="$smoke_home/src-v5"
  for v in "$v3" "$v4" "$v5"; do
    mkdir -p "$v"
    tar -C "$repo_dir" --exclude=./.git --exclude=./.idea -cf - . | tar -C "$v" -xf -
  done
  printf '3.0.0\n' > "$v3/.agents/skills/vibe-spec/VERSION"
  printf '\n<!-- v3 -->\n' >> "$v3/.agents/skills/vibe-spec/SKILL.md"
  rm "$v3/docs/product.md.template"
  sed '/^docs\/product\.md\.template$/d' "$repo_dir/install-files.txt" > "$v3/install-files.txt"
  printf '4.0.0\n' > "$v4/.agents/skills/vibe-spec/VERSION"
  printf '\n<!-- v4 -->\n' >> "$v4/.agents/skills/vibe-spec/SKILL.md"
  printf '5.0.0\n' > "$v5/.agents/skills/vibe-spec/VERSION"
  printf '\n<!-- v5 -->\n' >> "$v5/.agents/skills/vibe-spec/SKILL.md"

  # 原样安装升级：文件全部换成新版，已删除的模板消失，不留备份、保留或暂存目录
  must_install "$v3" claude "$smoke_home/up3.log"
  cmp -s "$v3/.agents/skills/vibe-spec/SKILL.md" "$smoke_target/SKILL.md" || fail "升级后 SKILL.md 不是新版"
  [[ ! -e "$smoke_target/docs/product.md.template" ]] || fail "升级后残留新版本已删除的文件"
  grep -qF "已安装 v$(cat "$skill_dir/VERSION")，升级到 v3.0.0" "$smoke_home/up3.log" || fail "升级提示未说明版本变化"
  no_residue "$smoke_target" "原样安装升级"

  # 用户改过或新增的文件移入保留目录，新版本照常落位
  printf 'mine\n' > "$smoke_target/NOTES.txt"
  printf '\nuser edit\n' >> "$smoke_target/SKILL.md"
  mkdir -p "$smoke_target/docs/extra"
  printf 'x\n' > "$smoke_target/docs/extra/mine.md"
  must_install "$v4" claude "$smoke_home/up4.log"
  preserved="$smoke_target/.vibe-spec-preserved"
  cmp -s "$v4/.agents/skills/vibe-spec/SKILL.md" "$smoke_target/SKILL.md" || fail "升级后 SKILL.md 不是新版"
  cmp -s <(printf 'mine\n') "$preserved/NOTES.txt" || fail "升级丢失用户新增的文件"
  grep -q 'user edit' "$preserved/SKILL.md" || fail "升级丢失用户对 SKILL.md 的修改"
  cmp -s <(printf 'x\n') "$preserved/docs/extra/mine.md" || fail "升级丢失用户新增的文档"
  [[ "$(find "$preserved" -type f | wc -l | tr -d ' ')" == 3 ]] || fail "保留目录应只有 3 个用户文件"
  grep -q 'NOTES.txt' "$smoke_home/up4.log" || fail "升级未列出移入保留目录的文件"
  no_residue "$smoke_target" "带用户文件的升级"

  # 相同版本跳过；再升级时保留目录不嵌套、不覆盖，同名新文件加序号
  must_install "$v4" claude "$smoke_home/same.log"
  grep -q 'Already up to date' "$smoke_home/same.log" || fail "相同版本重复安装未跳过"
  printf 'mine again\n' > "$smoke_target/NOTES.txt"
  printf 'junk' > "$smoke_target/docs/.DS_Store"
  must_install "$v5" claude "$smoke_home/up5.log"
  [[ "$(find "$smoke_target" -name '.vibe-spec-preserved' | wc -l | tr -d ' ')" == 1 ]] || fail "保留目录出现多份或嵌套"
  cmp -s <(printf 'mine\n') "$preserved/NOTES.txt" || fail "再次升级覆盖了先前的保留文件"
  cmp -s <(printf 'mine again\n') "$preserved/NOTES.txt.1" || fail "同名的新用户文件没有加序号保留"
  grep -q 'user edit' "$preserved/SKILL.md" || fail "再次升级丢失先前的保留文件"
  cmp -s "$v5/.agents/skills/vibe-spec/SKILL.md" "$smoke_target/SKILL.md" || fail "再次升级后 SKILL.md 不是新版"
  [[ ! -e "$smoke_target/docs/docs" ]] || fail "合并时多套了一层 docs/"
  no_residue "$smoke_target" "再次升级"

  # 旧版 git 克隆直装：.git 保留，旧的原样跟踪文件清掉，不留保留目录
  git_env=(-c core.hooksPath=/dev/null -c user.name=vibe-spec-test -c user.email=vibe-spec-test@example.invalid -c commit.gpgsign=false)
  smoke_git="$smoke_home/.agents/skills/vibe-spec"
  rm -rf "$smoke_git"
  mkdir -p "$smoke_git/references" "$smoke_git/assets/governance-starter" "$smoke_git/agents"
  printf -- '---\nname: vibe-spec\n---\n\n# old\n' > "$smoke_git/SKILL.md"
  printf 'old routing\n' > "$smoke_git/references/routing.md"
  printf 'template\n' > "$smoke_git/assets/governance-starter/README.md.template"
  printf 'interface: {}\n' > "$smoke_git/agents/openai.yaml"
  printf 'old readme\n' > "$smoke_git/README.md"
  git -C "$smoke_git" init -q
  git -C "$smoke_git" "${git_env[@]}" add -A
  git -C "$smoke_git" "${git_env[@]}" commit -q -m old
  old_head="$(git -C "$smoke_git" rev-parse --short HEAD)"
  must_install "$repo_dir" agents "$smoke_home/gitup.log"
  grep -qF "已安装 v1.0.0，升级到 v$(cat "$skill_dir/VERSION")" "$smoke_home/gitup.log" || fail "旧版布局未识别为 1.0.0"
  [[ -d "$smoke_git/.git" ]] || fail "git 直装目录升级后丢失 .git"
  [[ "$(git -C "$smoke_git" rev-parse --short HEAD)" == "$old_head" ]] || fail "升级改动了目标的提交"
  [[ ! -e "$smoke_git/references" && ! -e "$smoke_git/assets" ]] || fail "git 直装升级后残留旧版文件"
  [[ ! -e "$smoke_git/.vibe-spec-preserved" ]] || fail "干净的 git 克隆升级不应产生保留目录"
  cmp -s "$skill_dir/SKILL.md" "$smoke_git/SKILL.md" || fail "git 直装升级后 SKILL.md 不是最新"
  grep -q '不要在该目录 git pull' "$smoke_home/gitup.log" || fail "git 直装升级未说明不要再 git pull"

  # git 克隆里：已提交的自有文件和被忽略的本地文件不动，未提交的修改与未跟踪文件进保留目录
  printf 'ignored/\n' > "$smoke_git/.gitignore"
  mkdir -p "$smoke_git/ignored"
  printf 'local\n' > "$smoke_git/ignored/settings.ini"
  git -C "$smoke_git" "${git_env[@]}" add .gitignore
  git -C "$smoke_git" "${git_env[@]}" commit -q -m own
  printf 'private\n' >> "$smoke_git/SKILL.md"
  printf 'note\n' > "$smoke_git/MY-NOTES.txt"
  must_install "$v3" agents "$smoke_home/gitup2.log"
  gp="$smoke_git/.vibe-spec-preserved"
  grep -q 'private' "$gp/SKILL.md" || fail "git 直装升级丢失了未提交的修改"
  cmp -s <(printf 'note\n') "$gp/MY-NOTES.txt" || fail "git 直装升级丢失了未跟踪文件"
  [[ -f "$smoke_git/.gitignore" && ! -e "$gp/.gitignore" ]] || fail "git 直装升级动了用户已提交的自有文件"
  cmp -s <(printf 'local\n') "$smoke_git/ignored/settings.ini" || fail "git 直装升级动了被忽略的本地文件"
  [[ -d "$smoke_git/.git" ]] || fail "git 直装目录再次升级后丢失 .git"
  cmp -s "$v3/.agents/skills/vibe-spec/SKILL.md" "$smoke_git/SKILL.md" || fail "git 直装目录再次升级后 SKILL.md 不是最新"
  no_residue "$smoke_git" "git 直装升级"

  # 旧版非 git 拷贝安装（无清单、带版本标记）：旧文件全部移入保留目录，目标里不留旧版残留
  legacy_home="$smoke_home/legacy-home"
  legacy_target="$legacy_home/.claude/skills/vibe-spec"
  mkdir -p "$legacy_target/references"
  printf 'old skill\n' > "$legacy_target/SKILL.md"
  printf '1.0.0\n' > "$legacy_target/VERSION"
  printf 'old routing\n' > "$legacy_target/references/routing.md"
  printf 'old readme\n' > "$legacy_target/README.md"
  printf '*.log\n' > "$legacy_target/.gitignore"
  smoke_rc=0
  ( cd "$repo_dir" && run_bounded 60 env HOME="$legacy_home" bash ./install.sh claude ) > "$smoke_home/legacy.log" 2>&1 || smoke_rc=$?
  ((smoke_rc == 0)) || fail "旧版非 git 目录升级失败（退出码 ${smoke_rc}）"
  lp="$legacy_target/.vibe-spec-preserved"
  grep -qxF '1.0.0' "$lp/VERSION" || fail "未保留旧版版本标记"
  cmp "$skill_dir/VERSION" "$legacy_target/VERSION" || fail "升级后的版本标记错误"
  [[ ! -e "$legacy_target/references" && ! -e "$legacy_target/README.md" && ! -e "$legacy_target/.gitignore" ]] \
    || fail "旧版非 git 目录升级后残留旧版文件"
  cmp -s <(printf 'old routing\n') "$lp/references/routing.md" || fail "旧版非 git 目录升级丢失旧文件"
  cmp -s <(printf '*.log\n') "$lp/.gitignore" || fail "旧版非 git 目录升级丢失旧 .gitignore"
  cmp -s "$skill_dir/SKILL.md" "$legacy_target/SKILL.md" || fail "旧版非 git 目录升级后 SKILL.md 不是最新"
  grep -q -- '^    references/routing.md$' "$smoke_home/legacy.log" || fail "旧版非 git 目录升级未按相对路径列出保留文件"
  if grep -q 'No such file or directory' "$smoke_home/legacy.log"; then
    fail "升级无版本标记的旧目录时输出了 Shell 报错"
  fi
  no_residue "$legacy_target" "旧版非 git 目录升级"

  # 源码缺 AGENTS.md：安装失败、目标原样不动、不留暂存目录
  na_home="$smoke_home/noagents-home"
  smoke_rc=0
  ( cd "$repo_dir" && run_bounded 60 env HOME="$na_home" bash ./install.sh claude ) > "$smoke_home/na1.log" 2>&1 || smoke_rc=$?
  ((smoke_rc == 0)) || fail "缺 AGENTS.md 测试的前置安装失败（退出码 ${smoke_rc}）"
  na_target="$na_home/.claude/skills/vibe-spec"
  before="$(cksum < "$na_target/SKILL.md")"
  noagents="$smoke_home/src-noagents"
  mkdir -p "$noagents"
  tar -C "$repo_dir" --exclude=./.git --exclude=./.idea -cf - . | tar -C "$noagents" -xf -
  rm "$noagents/AGENTS.md"
  smoke_rc=0
  ( cd "$noagents" && run_bounded 60 env HOME="$na_home" bash ./install.sh claude ) > "$smoke_home/na2.log" 2>&1 || smoke_rc=$?
  ((smoke_rc != 0)) || fail "源码缺少 AGENTS.md 时安装应当失败"
  grep -q '未改动' "$smoke_home/na2.log" || fail "源码缺少 AGENTS.md 时未说明未改动目标"
  [[ "$(cksum < "$na_target/SKILL.md")" == "$before" ]] || fail "源码缺少 AGENTS.md 时仍改动了目标"
  [[ ! -e "$na_target/.vibe-spec-preserved" ]] || fail "源码缺少 AGENTS.md 时留下了保留目录"
  no_residue "$na_target" "源码缺少 AGENTS.md 的失败安装"

  # 目标目录里没有 vibe-spec：拒绝改动
  other="$smoke_home/.claude/skills/vibe-spec"
  rm -rf "$other"
  mkdir -p "$other"
  printf 'valuable\n' > "$other/important.txt"
  smoke_rc=0
  run_installer "$repo_dir" claude "$smoke_home/refuse.log" || smoke_rc=$?
  ((smoke_rc != 0)) || fail "目标目录不是 vibe-spec 时应当拒绝"
  cmp -s <(printf 'valuable\n') "$other/important.txt" || fail "拒绝时仍改动了目标目录"
  [[ "$(ls -A "$other" | tr '\n' ' ')" == "important.txt " ]] || fail "拒绝时在目标目录留下了东西"

  # 源码是 git 仓库：被忽略的本地文档不随技能安装，其余文档照常安装
  git_src="$smoke_home/src-git"
  mkdir -p "$git_src"
  tar -C "$repo_dir" --exclude=./.git --exclude=./.idea -cf - . | tar -C "$git_src" -xf -
  # 模拟未开启符号链接的检出，验证安装器读取真实来源。
  rm "$git_src/.agents/skills/vibe-spec/AGENTS.base.md" "$git_src/.agents/skills/vibe-spec/docs"
  printf '../../../AGENTS.md' > "$git_src/.agents/skills/vibe-spec/AGENTS.base.md"
  printf '../../../docs' > "$git_src/.agents/skills/vibe-spec/docs"
  printf 'local only\n' > "$git_src/docs/audits/local-only.md"
  printf 'local only\n' > "$git_src/.agents/skills/vibe-spec/scripts/debug.pl"
  printf 'docs/audits/local-only.md\n' >> "$git_src/.gitignore"
  git -C "$git_src" "${git_env[@]}" init -q
  must_install "$git_src" codex "$smoke_home/gitsrc.log"
  git_product="$smoke_home/.codex/skills/vibe-spec"
  [[ ! -e "$git_product/scripts/debug.pl" && ! -e "$git_product/docs/audits/local-only.md" ]] || fail "源码是 git 仓库时，被忽略的本地文档被装进了技能"
  cmp -s "$git_src/AGENTS.md" "$git_product/AGENTS.base.md" || fail "安装包把链接文本当作 AGENTS 底稿"
  cmp -s "$git_src/docs/routing.md" "$git_product/docs/routing.md" || fail "源码是 git 仓库时 docs/ 未完整安装"
  [[ ! -e "$git_product/.vibe-spec-preserved" ]] || fail "从 git 仓库源码安装不应产生保留目录"

  # 源文件缺失：安装失败，目标原样不动
  broken="$smoke_home/src-broken"
  mkdir -p "$broken"
  tar -C "$repo_dir" --exclude=./.git --exclude=./.idea -cf - . | tar -C "$broken" -xf -
  rm -rf "$broken/.agents/skills/vibe-spec/scripts"
  printf '9.0.0\n' > "$broken/.agents/skills/vibe-spec/VERSION"
  good="$smoke_home/.codex/skills/vibe-spec"
  must_install "$repo_dir" codex "$smoke_home/codex.log"
  printf 'keep me\n' > "$good/docs/KEEP.md"
  smoke_rc=0
  run_installer "$broken" codex "$smoke_home/broken.log" || smoke_rc=$?
  ((smoke_rc != 0)) || fail "源文件缺失时安装应当失败"
  grep -q '未改动' "$smoke_home/broken.log" || fail "安装失败时未说明目标未被改动"
  cmp -s <(printf 'keep me\n') "$good/docs/KEEP.md" || fail "安装失败后目标目录被改动"
  [[ ! -e "$good/.vibe-spec-preserved" ]] || fail "安装失败后留下了保留目录"
  no_residue "$good" "安装失败"

  # 符号链接：指向源目录（含相对写法）视为已安装；指向别处或仓库根目录时不改动，只提示
  home2="$smoke_home/home-link"
  mkdir -p "$home2/proj" "$home2/.claude/skills" "$home2/.codex/skills" "$home2/elsewhere"
  tar -C "$repo_dir" --exclude=./.git --exclude=./.idea -cf - . | tar -C "$home2/proj" -xf -
  if ln -s ../../proj/.agents/skills/vibe-spec "$home2/.claude/skills/vibe-spec" 2>/dev/null && [[ -L "$home2/.claude/skills/vibe-spec" ]]; then
    smoke_rc=0
    ( cd "$home2/proj" && run_bounded 30 env HOME="$home2" bash ./install.sh claude ) > "$home2/link1.log" 2>&1 || smoke_rc=$?
    ((smoke_rc == 0)) || fail "符号链接指向源目录时应报已安装（退出码 ${smoke_rc}）"
    grep -q 'Already linked' "$home2/link1.log" || fail "符号链接指向源目录时未识别为已安装"
    [[ -L "$home2/.claude/skills/vibe-spec" ]] || fail "符号链接被替换成了真实目录"
    ln -s "$home2/elsewhere" "$home2/.codex/skills/vibe-spec"
    smoke_rc=0
    ( cd "$home2/proj" && run_bounded 30 env HOME="$home2" bash ./install.sh codex ) > "$home2/link2.log" 2>&1 || smoke_rc=$?
    ((smoke_rc != 0)) || fail "符号链接指向别处时应当拒绝"
    [[ -L "$home2/.codex/skills/vibe-spec" && -z "$(ls -A "$home2/elsewhere")" ]] || fail "指向别处的符号链接被改动"
    rm "$home2/.codex/skills/vibe-spec"
    ln -s ../../proj "$home2/.codex/skills/vibe-spec"
    smoke_rc=0
    ( cd "$home2/proj" && run_bounded 30 env HOME="$home2" bash ./install.sh codex ) > "$home2/link3.log" 2>&1 || smoke_rc=$?
    ((smoke_rc != 0)) || fail "符号链接指向仓库根目录时应当拒绝"
    grep -q '仓库根目录' "$home2/link3.log" || fail "未提示链接应改指向 .agents/skills/vibe-spec"
    [[ -L "$home2/.codex/skills/vibe-spec" ]] || fail "指向仓库根目录的符号链接被改动"

  else
    echo "SKIP: 文件系统未提供真实符号链接，已单独校验安装包的实体文件"
  fi

  # 源码仓库就在安装目标里：拒绝原地安装，仓库内容保持原样
  self_dir="$smoke_home/self/.claude/skills/vibe-spec"
  mkdir -p "$self_dir"
  tar -C "$repo_dir" --exclude=./.git --exclude=./.idea -cf - . | tar -C "$self_dir" -xf -
  smoke_rc=0
  ( cd "$self_dir" && run_bounded 30 env HOME="$smoke_home/self" bash ./install.sh claude ) > "$smoke_home/self.log" 2>&1 || smoke_rc=$?
  ((smoke_rc != 0)) || fail "源码仓库位于安装目标时应拒绝原地安装"
  grep -q '源码仓库本身' "$smoke_home/self.log" || fail "源码仓库位于安装目标时未说明原因"
  [[ ! -e "$self_dir/SKILL.md" ]] || fail "拒绝原地安装时仍向源码仓库写入了文件"
  [[ -z "$(find "$self_dir" -maxdepth 1 -name '.vibe-spec-*')" ]] || fail "拒绝原地安装时仍留下了安装产物"

  # 不带参数：只显示将要写入的路径，不创建任何文件。
  dry_home="$(mktemp -d "$tmp_root/XXXXXX")"
  smoke_rc=0
  ( cd "$repo_dir" && run_bounded 30 env HOME="$dry_home" bash ./install.sh ) > "$dry_home/plan.log" 2>&1 \
    || smoke_rc=$?
  if (( smoke_rc != 0 )); then sed "s|$dry_home|<HOME>|g" "$dry_home/plan.log" >&2; fail "install.sh 不带参数应正常退出（退出码 ${smoke_rc}）"; fi
  grep -q '未创建任何文件' "$dry_home/plan.log" || fail "install.sh 不带参数时应说明未创建任何文件"
  if [[ -e "$dry_home/.claude" || -e "$dry_home/.codex" || -e "$dry_home/.agents" || -e "$repo_dir/.claude" || -e "$repo_dir/.agents/skills/vibe-spec/vibe-spec" ]]; then
    fail "install.sh 不带参数时写入了文件"
  fi

  # 在源码仓库副本内显式指定 project：跳过，不把技能装回自身。
  mkdir -p "$smoke_home/source"
  tar -C "$repo_dir" --exclude=./.git --exclude=./.idea -cf - . | tar -C "$smoke_home/source" -xf -
  ( cd "$smoke_home/source" \
    && run_bounded 30 env HOME="$smoke_home" bash ./install.sh project ) > "$smoke_home/project.log" 2>&1 \
    || smoke_rc=$?
  ((smoke_rc == 0)) || fail "在源码仓库副本内执行 install.sh project 应正常跳过（退出码 ${smoke_rc}）"
  grep -q 'Skip project install' "$smoke_home/project.log" || fail "install.sh project 在源码仓库内应提示跳过"
  if [[ -e "$smoke_home/source/.agents/skills/vibe-spec/scripts/scripts" || -e "$smoke_home/source/.agents/skills/vibe-spec/vibe-spec" ]]; then
    fail "install.sh project 把技能装回了它自己的源码仓库"
  fi
  if [[ -e "$repo_dir/.claude/skills/vibe-spec" || -e "$repo_dir/.agents/skills/vibe-spec/scripts/scripts" ]]; then
    fail "冒烟测试把技能装进了真实仓库"
  fi

  # 普通项目里执行 project：装到 <项目根>/.agents/skills/vibe-spec
  proj="$smoke_home/proj-app"
  mkdir -p "$proj"
  ( cd "$proj" && run_bounded 60 env HOME="$smoke_home" bash "$repo_dir/install.sh" project ) > "$smoke_home/proj.log" 2>&1 || smoke_rc=$?
  ((smoke_rc == 0)) || fail "install.sh project 失败（退出码 ${smoke_rc}）"
  [[ -f "$proj/.agents/skills/vibe-spec/SKILL.md" ]] || fail "install.sh project 没有装到 <项目根>/.agents/skills/vibe-spec"

  # 未知参数：报错退出，不写入。
  smoke_rc=0
  ( cd "$repo_dir" && HOME="$smoke_home" bash ./install.sh bogus ) >/dev/null 2>&1 || smoke_rc=$?
  ((smoke_rc == 1)) || fail "install.sh 对未知参数应以退出码 1 结束（实际 ${smoke_rc}）"

  # 从带空格的独立项目调用 Windows 批处理入口，沿用冒烟测试的临时目录和清理机制。
  case "$OSTYPE" in
    msys*|cygwin*)
      project="$smoke_home/windows project"
      git init -q "$project"
      powershell="$(command -v pwsh.exe || command -v powershell.exe)" || fail "找不到 PowerShell，无法验证 install.cmd"
      entry="$(cygpath -w "$repo_dir/install.cmd")"
      ( cd "$project" && run_bounded 90 env HOME="$smoke_home" VIBE_ENTRY="$entry" "$powershell" -NoProfile -NonInteractive -Command '
          $ErrorActionPreference = "Stop"
          & $env:VIBE_ENTRY
          if ($LASTEXITCODE -ne 0 -or (Test-Path .agents)) { throw "Dry run failed" }
          & $env:VIBE_ENTRY project
          if ($LASTEXITCODE -ne 0 -or !(Test-Path .agents/skills/vibe-spec/SKILL.md -PathType Leaf)) { throw "Project install failed" }
        ' ) || fail "install.cmd 预览或项目安装失败"
      ;;
  esac
fi

echo "vibe-spec static validation: PASS"
