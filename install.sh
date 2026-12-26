#!/usr/bin/env bash
# Project Vibe Spec 安装脚本：把 Skill 安装或升级到明确指定的目标。
# 用法：./install.sh <agents|claude|codex|project>
# 不带参数时只显示将要写入的路径，不创建任何文件。
set -euo pipefail
unset CDPATH

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILL_SOURCE="${REPO_DIR}/.agents/skills/vibe-spec"
SKILL_NAME="vibe-spec"
MANIFEST=".vibe-spec-manifest"
PRESERVED=".vibe-spec-preserved"

if [[ ! -s "$REPO_DIR/install-files.txt" || ! -f "${SKILL_SOURCE}/SKILL.md" || ! -f "${SKILL_SOURCE}/VERSION" || ! -f "${REPO_DIR}/AGENTS.md" ]]; then
  echo "Error: Skill 源码不完整（缺少分发清单、SKILL.md、VERSION 或 AGENTS.md），未改动任何文件：${REPO_DIR}" >&2
  exit 1
fi

print_usage() {
  cat <<EOF
Project Vibe Spec Installer

Usage: ./install.sh <target>

不带参数只显示各目标将写入的路径，不创建任何文件。

Targets:
  agents    Install to ~/.agents/skills/vibe-spec (Codex and agents using the open skills directory)
  claude    Install to ~/.claude/skills/vibe-spec (Claude Code)
  codex     Install to ~/.codex/skills/vibe-spec (older Codex versions)
  project   Install to <project root>/.agents/skills/vibe-spec
  --help    Show this help message
EOF
}

project_root() {
  git rev-parse --show-toplevel 2>/dev/null || printf '%s' "${PWD}"
}

# 当前目录是否就是本 Skill 的源码仓库；此时不做项目级安装，避免把技能装回自己。
in_source_repo() {
  [[ "$(cd "$(project_root)" 2>/dev/null && pwd -P)" == "$(cd "${REPO_DIR}" && pwd -P)" ]]
}

# 只读：列出各目标将写入的路径。
show_plan() {
  echo "未指定目标：以下是将要写入的路径，未创建任何文件。"
  echo "  ./install.sh agents   -> ${HOME}/.agents/skills/${SKILL_NAME}"
  echo "  ./install.sh claude   -> ${HOME}/.claude/skills/${SKILL_NAME}"
  echo "  ./install.sh codex    -> ${HOME}/.codex/skills/${SKILL_NAME}"
  if in_source_repo; then
    echo "  ./install.sh project  -> 跳过：当前目录是 vibe-spec 源码仓库"
  else
    echo "  ./install.sh project  -> $(project_root)/.agents/skills/${SKILL_NAME}"
  fi
  echo ""
  print_usage
}

# 只清理本次持有的锁目录。切换失败时先恢复原目录，恢复失败则保留现场。
cleanup_install() {
  local rc=$?
  trap - EXIT
  if [[ -d "$lock/old" && ! -e "$target_dir" ]]; then
    mv "$lock/old" "$target_dir" || {
      echo "Error: 请从 $lock/old 恢复旧版。" >&2
      exit 1
    }
  fi
  if [[ ! -d "$lock/old" || ! -d "$lock/next" ]]; then
    rm -rf "$lock"
  else
    echo "Error: 原目录保留在 $lock/old" >&2
  fi
  exit "$rc"
}

# 保留路径的每一级都不能跟随链接。中间目录撞名时也要加序号。
preserve_file() {
  local rel="$1" dir="$next/$PRESERVED" part dest n
  mkdir -p "$dir"
  while [[ "$rel" == */* ]]; do
    part="${rel%%/*}"
    rel="${rel#*/}"
    dest="$dir/$part"
    n=1
    while [[ -L "$dest" || ( -e "$dest" && ! -d "$dest" ) ]]; do
      dest="$dir/$part.$n"
      n=$((n + 1))
    done
    mkdir -p "$dest"
    dir="$dest"
  done
  dest="$dir/$rel"
  n=1
  while [[ -e "$dest" || -L "$dest" ]]; do
    dest="$dir/$rel.$n"
    n=$((n + 1))
  done
  mv "$next/$1" "$dest"
  printf '    %s\n' "$1" >> "$lock/moved"
}

# 只在副本上合并。Git 忽略的本地文件如与新版撞名也须保留。
merge_dir() {
  local src="$1" dst="$2" entry name entry_rel
  for entry in "$src"/* "$src"/.[!.]*; do
    [[ -e "$entry" ]] || continue
    name="${entry##*/}"
    if [[ -d "$entry" && ! -L "$dst/$name" && -d "$dst/$name" ]]; then
      merge_dir "$entry" "$dst/$name"
    else
      if [[ -e "$dst/$name" || -L "$dst/$name" ]]; then
        entry_rel="$dst/$name"
        preserve_file "${entry_rel#"$next"/}"
      fi
      mv "$entry" "$dst/$name"
    fi
  done
}

# 一批只启动一次 cksum，核对返回顺序，清单中的路径始终取自实际分发映射。
write_manifest() {
  local dir="$1" f crc size name i=0
  shift
  (cd "$dir" && cksum "$@") > "$lock/sums"
  {
    for f in "$@"; do
      if ! IFS=' ' read -r crc size name || [[ "$name" != "$f" || -z "$crc" || -z "$size" || "$crc$size" == *[!0-9]* ]]; then
        echo "Error: $f 校验结果不完整，未改动目标。" >&2
        exit 1
      fi
      if [[ "$dir" == "$REPO_DIR" ]]; then name="${rels[i]}"; fi
      printf '%s %s %s\n' "$crc" "$size" "${name#./}"
      i=$((i + 1))
    done
    if IFS= read -r name || [[ -n "$name" ]]; then
      echo "Error: 校验结果包含多余记录，未改动目标。" >&2
      exit 1
    fi
  } < "$lock/sums"
}

# Git 的路径以 NUL 分隔。每批限制条目数和参数长度，兼容 Bash 3.2 和 Windows。
mark_paths() {
  local path i status delimiter=""
  if [[ "$1" == stock ]]; then delimiter=$'\n'; fi
  while IFS= read -r -d "$delimiter" path; do
    status="$1"
    if [[ "$1" == tracked ]]; then
      # 只有普通索引项 H 可参与清理，隐藏变更的标记也要保留。
      [[ "$path" == "H "* ]] || status=dirty
      path="${path:2}"
    fi
    if [[ "$1" == stock ]]; then path="${path#* * }"; fi
    for ((i = 0; i < ${#batch[@]}; i++)); do
      if [[ "${batch[i]}" == "${path#./}" ]]; then
        if [[ "$status" != tracked || -z "${state[i]:-}" ]]; then state[i]="$status"; fi
        break
      fi
    done
  done
}

process_batch() {
  local i rel sig regular=() remove=() state=()
  if [[ "$git_managed" == true ]]; then
    # 分别比对工作区与索引、索引与 HEAD，任何一层的修改都要保留。
    if [[ "$has_head" == true ]]; then
      git -C "$target_dir" --literal-pathspecs ls-files -v -z --cached --modified -- "${batch[@]}" > "$lock/tracked"
      mark_paths tracked < "$lock/tracked"
      git -C "$target_dir" --literal-pathspecs diff-index --cached --no-renames --name-only -z HEAD -- "${batch[@]}" > "$lock/dirty"
      mark_paths dirty < "$lock/dirty"
    fi
    printf './%s\0' "${batch[@]}" > "$lock/paths"
    if git -C "$target_dir" check-ignore -z --stdin < "$lock/paths" > "$lock/ignored" || [[ $? == 1 ]]; then
      mark_paths ignored < "$lock/ignored"
    else
      # 子模块内部路径可能被 Git 拒绝，此时逐项确认，其余文件仍受忽略规则保护。
      for ((i = 0; i < ${#batch[@]}; i++)); do
        if git -C "$target_dir" check-ignore -q -- "./${batch[i]}"; then state[i]=ignored; fi
      done
    fi
  fi

  if [[ -f "$next/$MANIFEST" ]]; then
    for ((i = 0; i < ${#batch[@]}; i++)); do
      rel="${batch[i]}"
      [[ "${state[i]:-}" != ignored && ! -L "$next/$rel" && -f "$next/$rel" ]] || continue
      case "$rel" in
        *$'\n'*) continue ;;
        -*|*[!a-zA-Z0-9_./-]*)
          # 单文件模式避免特殊字符被不同平台的 cksum 转义。
          sig="$(cksum < "$next/$rel")"
          if grep -qxF -- "$sig $rel" "$next/$MANIFEST"; then state[i]=stock; fi ;;
        *) regular+=("$rel") ;;
      esac
    done
    if (( ${#regular[@]} )); then
      write_manifest "$next" "${regular[@]}" > "$lock/check"
      grep -Fx -f "$lock/check" "$next/$MANIFEST" > "$lock/matches" || [[ $? == 1 ]]
      mark_paths stock < "$lock/matches"
    fi
  fi

  # 保持原遍历顺序，只有分发原件和旧克隆中能由 HEAD 恢复的文件可删除。
  for ((i = 0; i < ${#batch[@]}; i++)); do
    rel="${batch[i]}"
    case "${state[i]:-}" in
      ignored) continue ;;
      stock) remove+=("./$rel") ;;
      tracked) if [[ ! -f "$next/$MANIFEST" ]]; then remove+=("./$rel"); fi ;;
      *) preserve_file "$rel" ;;
    esac
  done
  if (( ${#remove[@]} )); then (cd "$next" && rm "${remove[@]}"); fi
}

if (( $# > 1 )); then print_usage >&2; exit 1; fi
TARGET="${1:-}"
case "$TARGET" in
  agents|--agents|codex|--codex|claude|--claude)
    [[ -n "${HOME:-}" ]] || { echo "Error: HOME 不能为空。" >&2; exit 1; } ;;
esac
case "${TARGET}" in
  "")
    show_plan
    exit 0
    ;;
  agents|--agents)
    target_dir="${HOME}/.agents/skills/${SKILL_NAME}"
    agent_name="Agents (~/.agents/skills)"
    ;;
  claude|--claude)
    target_dir="${HOME}/.claude/skills/${SKILL_NAME}"
    agent_name="Claude Code"
    ;;
  codex|--codex)
    target_dir="${HOME}/.codex/skills/${SKILL_NAME}"
    agent_name="OpenAI Codex"
    ;;
  project|local|--project)
    if in_source_repo; then
      echo "Skip project install: the current directory is the vibe-spec source repository."
      exit 0
    fi
    target_dir="$(project_root)/.agents/skills/${SKILL_NAME}"
    agent_name="Project (.agents/skills)"
    ;;
  -h|--help|help)
    print_usage
    exit 0
    ;;
  *)
    echo "Unknown option: ${TARGET}" >&2
    print_usage >&2
    exit 1
    ;;
esac

parent="${target_dir%/*}"
target_version=""
git_managed=false
has_head=false
source_dir=""
complete=false
if [[ -d "$target_dir" && ! -L "$target_dir" ]]; then complete=true; fi
files=()
rels=()
batch=()
length=0
case "$target_dir" in
  /*/skills/vibe-spec|[A-Za-z]:/*/skills/vibe-spec) ;;
  *) echo "Error: 目标须为绝对路径，未改动目标。" >&2; exit 1 ;;
esac
for tool in tar find cksum grep tr cp mv mkdir rm rmdir sort cmp; do
  command -v "$tool" >/dev/null || { echo "Error: 缺少 $tool 命令，未改动目标。" >&2; exit 1; }
done
echo "Installing vibe-spec for ${agent_name}..."

src_real="$(cd "$SKILL_SOURCE" && pwd -P)"
repo_real="$(cd "$REPO_DIR" && pwd -P)"
if [[ -L "$target_dir" ]]; then
  if [[ "$(cd -P "$target_dir" 2>/dev/null && pwd -P)" == "$src_real" ]]; then
    echo "✓ Already linked to source: ${target_dir}（符号链接，始终为最新内容）"
    exit 0
  fi
  echo "Error: $target_dir 是符号链接，未改动它。" >&2
  if [[ -f "$target_dir/.agents/skills/$SKILL_NAME/SKILL.md" ]]; then
    echo "  它指向仓库根目录，请把链接改指向 .agents/skills/$SKILL_NAME/。" >&2
  fi
  exit 1
fi
if [[ -L "$parent" || -L "${parent%/*}" || ( -e "$target_dir" && ! -d "$target_dir" ) ]]; then
  echo "Error: 目标不是独立目录，未改动 $target_dir" >&2
  exit 1
fi
if [[ -d "$target_dir" ]]; then
  target_real="$(cd "$target_dir" && pwd -P)"
  if [[ "$repo_real/" == "$target_real/"* || "$target_real" == "$src_real" ]]; then
    echo "Error: 目标包含 vibe-spec 源码仓库本身，不能原地安装，未改动它。" >&2
    exit 1
  fi
fi

# 分发清单与校验共用，不打包工作区里的本地记录、额外脚本或临时文件。
while IFS= read -r f || [[ -n "$f" ]]; do
  f="${f%$'\r'}"
  case "/$f/" in */../*|*/./*|*//*)
    echo "Error: 分发路径无效，未改动目标。" >&2
    exit 1 ;;
  esac
  case "$f" in
    AGENTS.md) rel=AGENTS.base.md ;;
    docs/*) rel="$f" ;;
    .agents/skills/vibe-spec/*) rel="${f#.agents/skills/vibe-spec/}" ;;
    *) echo "Error: 分发路径无效，未改动目标。" >&2; exit 1 ;;
  esac
  if [[ "$f" == */* && "${f%/*}" != "$source_dir" ]]; then
    source_dir="${f%/*}"
    if [[ "$(cd -P "$REPO_DIR/$source_dir" 2>/dev/null && pwd -P)" != "$repo_real/$source_dir" ]]; then
      echo "Error: 分发路径不是实体目录，未改动目标。" >&2
      exit 1
    fi
  fi
  if [[ ! -s "$REPO_DIR/$f" || ! -f "$REPO_DIR/$f" || -L "$REPO_DIR/$f" ]]; then
    echo "Error: 缺少有效文件 ${f}，未改动目标。" >&2
    exit 1
  fi
  files+=("$f")
  rels+=("$rel")
  # 同版跳过之前逐级检查，不能借用外部目录中的文件判定安装完整。
  if [[ "$complete" == true ]]; then
    dir="$target_dir"
    rest="$rel"
    while [[ "$rest" == */* ]]; do
      dir="$dir/${rest%%/*}"
      if [[ -L "$dir" ]]; then complete=false; break; fi
      rest="${rest#*/}"
    done
    if [[ "$complete" == true && ( -L "$dir/$rest" || ! -f "$dir/$rest" || ! -s "$dir/$rest" ) ]]; then complete=false; fi
  fi
done < "$REPO_DIR/install-files.txt"

if [[ "${#files[@]}" -eq 0 ]]; then echo "Error: 分发清单为空，未改动目标。" >&2; exit 1; fi
local_version="$(tr -d '\r\n' < "$SKILL_SOURCE/VERSION")"
mkdir -p "$parent"
lock="$parent/.vibe-spec-install.lock"
mkdir -m 700 "$lock" || { echo "Error: 安装锁已存在或不可写，未改动目标：$lock" >&2; exit 1; }
trap cleanup_install EXIT
trap 'exit 1' HUP INT TERM
next="$lock/next"
payload="$lock/payload"
if [[ -d "$target_dir" ]]; then
  find "$target_dir" -mindepth 1 -maxdepth 1 -print0 > "$lock/entries"
fi
if [[ -s "$lock/entries" ]]; then
  if [[ -L "$target_dir/$MANIFEST" || -L "$target_dir/$PRESERVED" || -L "$target_dir/VERSION" ||
        ( -e "$target_dir/$MANIFEST" && ! -f "$target_dir/$MANIFEST" ) ||
        ( -e "$target_dir/$PRESERVED" && ! -d "$target_dir/$PRESERVED" ) ||
        ( ! -f "$target_dir/SKILL.md" && ! -f "$target_dir/$MANIFEST" ) ]]; then
    echo "Error: 目标不是可识别的 vibe-spec 安装，未改动它。" >&2
    exit 1
  fi
  if [[ ! -f "$target_dir/$MANIFEST" && -f "$target_dir/SKILL.md" && ! -L "$target_dir/SKILL.md" ]] &&
     grep -q '^name:' "$target_dir/SKILL.md" && ! grep -Eq "^name:[[:space:]]*['\"]?vibe-spec['\"]?[[:space:]]*$" "$target_dir/SKILL.md"; then
    echo "Error: 目标是其他 Skill，未改动它。" >&2
    exit 1
  fi
  if [[ -f "$target_dir/VERSION" ]]; then
    target_version="$(tr -d '\r\n' < "$target_dir/VERSION")"
  fi
  if [[ -z "$target_version" && -d "$target_dir/assets/governance-starter" && -d "$target_dir/references" ]]; then
    target_version="1.0.0"
  fi
  if [[ -e "$target_dir/.git" ]]; then
    git_root="$(git -C "$target_dir" rev-parse --show-toplevel)" || exit 1
    [[ "$git_root" -ef "$target_dir" ]] || exit 1
    git_managed=true
  fi
fi

# 同一版本也可能换过分发内容。比较两次分发清单，用户自己的修改不触发升级。
if [[ "$complete" == true && -s "$target_dir/$MANIFEST" && "$target_version" == "$local_version" ]]; then
  LC_ALL=C sort "$target_dir/$MANIFEST" > "$lock/previous"
  write_manifest "$REPO_DIR" "${files[@]}" > "$lock/source"
  LC_ALL=C sort "$lock/source" > "$lock/incoming"
  if cmp -s "$lock/previous" "$lock/incoming"; then
    echo "✓ Already up to date (v$local_version): $target_dir"
    exit 0
  fi
fi
mkdir "$payload"
COPYFILE_DISABLE=1 tar -C "$REPO_DIR" -cf - "${files[@]}" | tar -C "$payload" -xf -
mv "$payload/AGENTS.md" "$payload/AGENTS.base.md"
mv "$payload/.agents/skills/$SKILL_NAME/"* "$payload/"
rmdir "$payload/.agents/skills/$SKILL_NAME" "$payload/.agents/skills" "$payload/.agents"
# 从新版本生成清单，绝不把用户文件写入下一次升级的删除范围。
(cd "$payload" && find . ! -type d -print0) > "$lock/files"
files=()
while IFS= read -r -d '' f; do
  [[ ! -L "$payload/$f" && -f "$payload/$f" ]] || exit 1
  files+=("$f")
done < "$lock/files"
[[ "${#files[@]}" == "${#rels[@]}" ]] || exit 1
write_manifest "$payload" "${files[@]}" > "$payload/$MANIFEST"
unset files rels
if [[ -s "$lock/entries" ]]; then
  echo "↑ 已安装 v${target_version:-未知}，升级到 v${local_version}"
fi
if [[ ! -d "$target_dir" ]]; then
  mv "$payload" "$target_dir"
else
  cp -RpP "$target_dir" "$next"
  (cd "$next" && find . \( -path './.git' -o -path "./$PRESERVED" \) -prune -o ! -type d ! -path "./$MANIFEST" -print0) > "$lock/current"
  if [[ "$git_managed" == true ]]; then
    # 只把相对 HEAD 原样的已跟踪文件视为可由历史恢复。
    if git -C "$target_dir" rev-parse --verify -q HEAD >/dev/null; then has_head=true; fi
    echo "  目标是 git 仓库：.git 已保留，以后用本脚本升级，不要在该目录 git pull。"
  fi
  while IFS= read -r -d '' f; do
    rel="${f#./}"
    if (( ${#batch[@]} && (${#batch[@]} >= 32 || length + ${#rel} > 8192) )); then
      process_batch
      batch=()
      length=0
    fi
    batch+=("$rel")
    length=$((length + ${#rel} + 1))
  done < "$lock/current"
  if (( ${#batch[@]} )); then process_batch; fi
  rm -f "$next/$MANIFEST"
  (cd "$next" && find . -depth -type d -empty ! -path . ! -path './.git' ! -path './.git/*' ! -path "./$PRESERVED" ! -path "./$PRESERVED/*" -delete)
  merge_dir "$payload" "$next"
  mv "$target_dir" "$lock/old"
  mv "$next" "$target_dir"
fi
if [[ -s "$lock/moved" ]]; then
  echo "  用户文件已移入 $PRESERVED/，确认后自行处理："
  cat "$lock/moved"
fi
echo "✓ Successfully installed to: $target_dir (v$local_version)"

echo ""
echo "vibe-spec installation complete! 在会话中通过 /vibe-spec（Claude Code）或 \$vibe-spec（Codex）调用。"
