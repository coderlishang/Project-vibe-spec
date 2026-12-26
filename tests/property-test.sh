#!/usr/bin/env bash
# 属性测试：把修复过的每个 Bug 固化为不变量，用随机输入批量验证。
# 每条属性针对一类输入随机生成用例：修复前会失败，修复后恒成立；失败时打印种子便于复现。
# 夹具全部运行时生成到系统临时目录并清理，不在仓库存放仿真代码文件。
# 用法：bash tests/property-test.sh；PROP_SEED 指定随机种子，PROP_CASES 指定 lint 属性用例数，PROP_INSTALL_CASES 指定安装属性用例数。
set -euo pipefail
unset CDPATH

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
skill_dir="$repo_dir/.agents/skills/vibe-spec"
seed="${PROP_SEED:-20261217}"
cases="${PROP_CASES:-8}"
install_cases="${PROP_INSTALL_CASES:-4}"
work=""

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

TMPDIR="$(cd -- "${TMPDIR:-/tmp}" && pwd -P)"
export TMPDIR
[[ "$TMPDIR/" != "$repo_dir/"* ]] || fail "TMPDIR 必须位于源码仓库之外，避免复制测试目录"

cleanup() {
  local rc=$?
  if [[ -n "$work" ]]; then rm -rf "$work" || true; fi
  exit "$rc"
}
trap cleanup EXIT
work="$(mktemp -d "$TMPDIR/vibe-spec-property.XXXXXX")"
git_env=(-c core.hooksPath=/dev/null -c user.name=vibe-spec-test -c user.email=vibe-spec-test@example.invalid -c commit.gpgsign=false)

# 最小被治理项目：台账、文档地图与一个基线文件，作为提交基线
base_repo() {
  local r="$work/base"
  if [[ -d "$r" ]]; then
    cp -Rp "$r" "$1"
    return
  fi
  mkdir -p "$r/docs/requirements" "$r/src"
  cat > "$r/docs/requirements.md" <<'EOS'
# 需求台账

| ID | 日期 | 分类 | 标题 | 状态 | 确认口径 / ADR | 进度文档 / 验收记录 | 归档位置 | 备注 |
|----|------|------|------|------|----------------|----------------------|----------|------|
EOS
  cat > "$r/docs/document-map.md" <<'EOS'
# 文档地图

| 职责 | 实际路径 | 更新触发条件 |
|---|---|---|
| 需求台账 | `docs/requirements.md` | 每个非 Bug 需求 |
EOS
  printf 'class Base {\n}\n' > "$r/src/Base.java"
  git -C "$r" init -q
  git -C "$r" "${git_env[@]}" add -A
  git -C "$r" "${git_env[@]}" commit -q -m base
  cp -Rp "$r" "$1"
}

# 参数为 diff 或 docs 与仓库根；仅解析标准输出，Git 的换行警告留在标准错误
run_lint() {
  if [[ "$1" == diff ]]; then
    (cd "$2" && perl "$skill_dir/scripts/lint-diff.pl") || [[ $? == 1 ]]
  else
    (cd "$2" && perl "$skill_dir/scripts/lint-docs.pl" "$2") || [[ $? == 1 ]]
  fi
}

has_rule() { printf '%s\n' "$1" | awk -F'\t' -v r="$2" '$1==r{f=1} END{exit(f?0:1)}'; }
rule_count() { printf '%s\n' "$1" | awk -F'\t' -v r="$2" '$1==r{c++} END{print c+0}'; }
rule_set() { printf '%s\n' "$1" | awk -F'\t' 'NF{print $1}' | sort -u | paste -sd, -; }
filter_set() { printf '%s\n' "$1" | tr ',' '\n' | awk -v d="$2" 'BEGIN{n=split(d,a,","); for(i=1;i<=n;i++) off[a[i]]=1} NF && !off[$0]{print}' | paste -sd, -; }

must_not_flag() { # 参数：属性说明、diff 或 docs、仓库根、规则 ID
  local out
  out="$(run_lint "$2" "$3")"
  if has_rule "$out" "$4"; then
    printf '%s\n' "$out" | sed 's/^/    /' >&2
    fail "${1}：不应命中 ${4}（种子 ${seed}）"
  fi
}

must_flag() {
  local out
  out="$(run_lint "$2" "$3")"
  if ! has_rule "$out" "$4"; then
    printf '%s\n' "$out" | sed 's/^/    /' >&2
    fail "${1}：应命中 $4 但没有（种子 ${seed}）"
  fi
}

# 目录内所有文件的内容指纹，用于断言安装前后完全一致
snapshot() {
  (cd "$1" && find . -type f -exec cksum {} + | LC_ALL=C sort)
}

# 安装产物中应有的相对路径；用于区分旧版残留与新版文件
is_installed_rel() {
  case "$1" in
    SKILL.md|VERSION|AGENTS.base.md) return 0 ;;
    agents/*|scripts/*) [[ -f "$skill_dir/$1" ]] ;;
    docs/*) [[ -f "$repo_dir/$1" ]] ;;
    *) return 1 ;;
  esac
}

source_of_rel() {
  case "$1" in
    SKILL.md) printf '%s' "$skill_dir/SKILL.md" ;;
    AGENTS.base.md) printf '%s' "$repo_dir/AGENTS.md" ;;
    VERSION) printf '%s' "$skill_dir/VERSION" ;;
    agents/*|scripts/*) printf '%s' "$skill_dir/$1" ;;
    docs/*) printf '%s' "$repo_dir/$1" ;;
    *) return 1 ;;
  esac
}

manifest_has() {
  local line p
  while IFS= read -r line; do
    p="${line#* }"; p="${p#* }"
    [[ "$p" == "$2" ]] && return 0
  done < "$1"
  return 1
}

# Bug：旧版非 git 目录升级把旧文件留在原地并写进清单；无版本标记时 Shell 输出报错
# 不变量：任意旧版布局升级后，旧文件全部进入保留目录且内容不变，目标只剩新版文件，重复安装幂等
prop_legacy_upgrade() {
  local i home target old log rc rel snap
  for ((i = 0; i < install_cases; i++)); do
    home="$work/legacy-$i/home"
    target="$home/.claude/skills/vibe-spec"
    old="$work/legacy-$i/old"
    mkdir -p "$old" "$target"
    perl - "$seed" "$i" "$old" <<'PERL'
use strict; use warnings;
use File::Path qw(make_path);
my ($seed, $i, $out) = @ARGV;
srand($seed * 131 + $i * 17 + 1);
my @words = qw(alpha beta gamma delta omega route cache state ledger);
my @fixed = ('agents/openai.yaml', 'docs/routing.md', 'README.md', '.gitignore', 'references/old-notes.md', 'assets/old/x.template', 'notes dir/keep me.txt');
my @rels = ('SKILL.md');
my %seen = ('SKILL.md' => 1);
my $n = 2 + int(rand(4));
for (1 .. $n) {
    my $p = $fixed[int(rand(@fixed))];
    next if $seen{$p}++;
    push @rels, $p;
}
$n = 2 + int(rand(4));
for (1 .. $n) {
    my $w = $words[int(rand(@words))] . int(rand(100));
    my @pools = (
        "notes/$w.txt", "old/$w.md", ".local-$w", "docs/extra/$w.md",
        "docs/legacy-$w.md", "assets/$w/$w.template", "references/$w.md",
        "dir $w/$w.txt",
    );
    my $p = $pools[int(rand(@pools))];
    next if $seen{$p}++;
    push @rels, $p;
}
for my $rel (@rels) {
    my $path = "$out/$rel";
    (my $dir = $path) =~ s{/[^/]+\z}{};
    make_path($dir);
    my $body = "legacy $rel\n";
    $body .= "line " . int(rand(10000)) . "\n" for 1 .. 1 + int(rand(3));
    open my $h, '>:raw', $path or die "$path: $!";
    print $h $body;
    close $h;
}
PERL
    cp -R "$old/." "$target/"
    log="$work/legacy-$i.log"
    rc=0
    ( cd "$repo_dir" && env HOME="$home" bash ./install.sh claude ) > "$log" 2>&1 || rc=$?
    ((rc == 0)) || { sed 's/^/    /' "$log" >&2; fail "旧版目录升级失败（用例 ${i}）"; }
    if grep -q 'No such file or directory' "$log"; then
      fail "升级无版本标记的旧目录时输出了 Shell 报错（用例 ${i}）"
    fi
    [[ -z "$(find "$target" -maxdepth 1 -name '.vibe-spec-staging.*' || true)" ]] || fail "升级后残留暂存目录（用例 ${i}）"
    while IFS= read -r rel; do
      rel="${rel#"$old"/}"
      cmp -s "$old/$rel" "$target/.vibe-spec-preserved/$rel" || fail "旧文件未完整保留：${rel}（用例 ${i}）"
      if ! is_installed_rel "$rel"; then
        [[ ! -e "$target/$rel" ]] || fail "旧文件残留在目标中：${rel}（用例 ${i}）"
        manifest_has "$target/.vibe-spec-manifest" "$rel" && fail "清单记录了旧文件：${rel}（用例 ${i}）"
      fi
    done < <(find "$old" -type f)
    cmp -s "$skill_dir/SKILL.md" "$target/SKILL.md" || fail "升级后 SKILL.md 不是最新（用例 ${i}）"
    snap="$(snapshot "$target")"
    rc=0
    ( cd "$repo_dir" && env HOME="$home" bash ./install.sh claude ) > "$log" 2>&1 || rc=$?
    ((rc == 0)) || fail "重复安装失败（用例 ${i}）"
    grep -q 'Already up to date' "$log" || fail "重复安装未识别为已是最新（用例 ${i}）"
    [[ "$(snapshot "$target")" == "$snap" ]] || fail "重复安装改动了目标（用例 ${i}）"
  done
  pass "属性：任意旧版布局升级后旧文件全量保留且无残留，重复安装幂等（${seed}）"
}

# Bug：源码缺少 SKILL.md、VERSION、AGENTS.md、docs 或 scripts 时失败却留下暂存目录或改动目标
# 不变量：安装失败、退出码非零、说明未改动，既有安装逐字节不变，全新环境不写入文件，不留暂存目录
prop_missing_source() {
  local comp state src home target log rc before
  for comp in SKILL.md VERSION AGENTS.md docs scripts; do
    for state in fresh existing; do
      src="$work/miss-$comp-$state/src"
      mkdir -p "$src"
      tar -C "$repo_dir" --exclude=./.git --exclude=./.idea -cf - . | tar -C "$src" -xf -
      case "$comp" in
        SKILL.md|VERSION) rm "$src/.agents/skills/vibe-spec/$comp" ;;
        AGENTS.md) rm "$src/AGENTS.md" ;;
        docs) rm -rf "$src/docs" ;;
        scripts) rm -rf "$src/.agents/skills/vibe-spec/scripts" ;;
      esac
      home="$work/miss-$comp-$state/home"
      target="$home/.claude/skills/vibe-spec"
      if [[ "$state" == existing ]]; then
        rc=0
        ( cd "$repo_dir" && env HOME="$home" bash ./install.sh claude ) > /dev/null 2>&1 || rc=$?
        ((rc == 0)) || fail "缺 $comp 测试的前置安装失败"
        printf '1.0.0\n' > "$target/VERSION"
        before="$(snapshot "$target")"
      fi
      log="$work/miss-$comp-$state.log"
      rc=0
      ( cd "$src" && env HOME="$home" bash ./install.sh claude ) > "$log" 2>&1 || rc=$?
      ((rc != 0)) || fail "缺少 $comp 时安装应当失败（${state}）"
      grep -q '未改动' "$log" || fail "缺少 $comp 时未说明未改动（${state}）"
      [[ -z "$(find "$target" -maxdepth 1 -name '.vibe-spec-staging.*' 2>/dev/null || true)" ]] \
        || fail "缺少 $comp 时残留暂存目录（${state}）"
      if [[ "$state" == existing ]]; then
        [[ "$(snapshot "$target")" == "$before" ]] || fail "缺少 $comp 时改动了既有安装"
        [[ ! -e "$target/.vibe-spec-preserved" ]] || fail "缺少 $comp 时留下了保留目录"
      else
        [[ -z "$(ls -A "$target" 2>/dev/null || true)" ]] || fail "缺少 $comp 时向全新环境写入了文件"
      fi
    done
  done
  pass "属性：源码缺少任一组成部分时安装失败且目标逐字节不变（${seed}）"
}

# Bug：升级时改过的安装文件或新增的用户文件需要保留，目标恢复为新版原样文件
# 不变量：随机改动与新增的文件全部原样进入保留目录，目标里的安装文件全部等于新版源码
prop_manifest_upgrade() {
  local i home target log rc rel exp
  for ((i = 0; i < install_cases; i++)); do
    home="$work/manifest-$i/home"
    target="$home/.claude/skills/vibe-spec"
    exp="$work/manifest-$i/expected"
    mkdir -p "$exp"
    rc=0
    ( cd "$repo_dir" && env HOME="$home" bash ./install.sh claude ) > "$work/manifest-$i-init.log" 2>&1 || rc=$?
    ((rc == 0)) || fail "属性前置安装失败（用例 ${i}）"
    perl - "$seed" "$i" "$target" "$exp" <<'PERL'
use strict; use warnings;
use File::Path qw(make_path);
use File::Find qw(find);
my ($seed, $i, $target, $exp) = @ARGV;
srand($seed * 547 + $i * 29 + 19);
my @installed;
find({ no_chdir => 1, wanted => sub {
    return unless -f $_;
    my $rel = substr($_, length($target) + 1);
    return if $rel eq '.vibe-spec-manifest' || $rel eq 'VERSION';
    push @installed, $rel;
} }, $target);
@installed = sort @installed;
my %taken = map { $_ => 1 } @installed;
my @words = qw(alpha beta gamma delta omega note memo draft);
my @pools = ('notes/%s.txt', 'my docs/%s.md', '.local-%s', 'dir %s/%s.txt');
my @changed;
my $n = 1 + int(rand(3));
for (1 .. $n) {
    my $rel = $installed[int(rand(@installed))];
    next if $taken{"changed:$rel"}++;
    push @changed, $rel;
}
my @added;
$n = 1 + int(rand(3));
for (1 .. $n) {
    my $w = $words[int(rand(@words))] . int(rand(1000));
    my $pat = $pools[int(rand(@pools))];
    my $rel = $pat =~ /%s.*%s/ ? sprintf($pat, $w, $w) : sprintf($pat, $w);
    next if $taken{$rel}++;
    push @added, $rel;
}
for my $rel (@changed) {
    open my $h, '<:raw', "$target/$rel" or die $!;
    local $/;
    my $body = <$h>;
    close $h;
    $body .= "\nuser edit $i\n";
    open my $w, '>:raw', "$target/$rel" or die $!;
    print $w $body;
    close $w;
    my $dst = "$exp/$rel";
    (my $dir = $dst) =~ s{/[^/]+\z}{};
    make_path($dir);
    open my $o, '>:raw', $dst or die $!;
    print $o $body;
    close $o;
}
for my $rel (@added) {
    my $body = "user file $rel $i\n";
    my $dst = "$exp/$rel";
    (my $dir = $dst) =~ s{/[^/]+\z}{};
    make_path($dir);
    open my $o, '>:raw', $dst or die $!;
    print $o $body;
    close $o;
    (my $tdir = "$target/$rel") =~ s{/[^/]+\z}{};
    make_path($tdir);
    open my $t, '>:raw', "$target/$rel" or die $!;
    print $t $body;
    close $t;
}
open my $l, '>:raw', "$exp.list" or die $!;
print $l "$_\n" for @changed, @added;
close $l;
PERL
    printf '1.0.0\n' > "$target/VERSION"
    log="$work/manifest-$i.log"
    rc=0
    ( cd "$repo_dir" && env HOME="$home" bash ./install.sh claude ) > "$log" 2>&1 || rc=$?
    ((rc == 0)) || { sed 's/^/    /' "$log" >&2; fail "带用户文件的升级失败（用例 ${i}）"; }
    while IFS= read -r rel; do
      [[ -n "$rel" ]] || continue
      cmp -s "$exp/$rel" "$target/.vibe-spec-preserved/$rel" || fail "升级丢失用户内容：${rel}（用例 ${i}）"
      if is_installed_rel "$rel"; then
        cmp -s "$(source_of_rel "$rel")" "$target/$rel" || fail "升级后安装文件不是新版：${rel}（用例 ${i}）"
      else
        [[ ! -e "$target/$rel" ]] || fail "用户新增文件残留在目标中：${rel}（用例 ${i}）"
        manifest_has "$target/.vibe-spec-manifest" "$rel" && fail "清单记录了用户文件：${rel}（用例 ${i}）"
      fi
    done < "$exp.list"
    [[ -z "$(find "$target" -maxdepth 1 -name '.vibe-spec-staging.*' || true)" ]] || fail "升级后残留暂存目录（用例 ${i}）"
  done
  pass "属性：升级保留随机改动的安装文件与随机新增的用户文件（${seed}）"
}

# Bug：SQL 的 -- 注释与字符串字面量里的 JOIN 关键词触发 VS01 误报
# 不变量：注释与字符串中的 JOIN 永不命中 VS01，真实未标明类型的 JOIN 必命中
prop_sql_comments() {
  local i root
  for ((i = 0; i < cases; i++)); do
    root="$work/sql-$i"
    base_repo "$root"
    mkdir -p "$root/db"
    perl - "$seed" "$i" "$root/db/case_$i.sql" <<'PERL'
use strict; use warnings;
my ($seed, $i, $path) = @ARGV;
srand($seed * 1009 + $i * 37 + 3);
my @kw = ('JOIN', 'join', 'INNER JOIN', 'Left Join', 'RIGHT OUTER JOIN');
my @cn = ('说明', '查询备注', '历史字段', '兼容旧表', '测试样例');
my $make_line = sub {
    my $r = shift;
    my $k = $kw[int(rand(@kw))];
    return (' ' x int(rand(5))) . '-- ' . $cn[int(rand(@cn))] . " $k 不应被当成 SQL" if $r == 0;
    return "SELECT u.id FROM user u; -- " . $cn[int(rand(@cn))] . " $k" if $r == 1;
    return "SELECT u.id FROM user u LEFT JOIN t_order o ON o.uid = u.id; -- " . $cn[int(rand(@cn))] . " $k" if $r == 2;
    return "SELECT '$k' AS note, u.id FROM user u LEFT JOIN t_order o ON o.uid = u.id;" if $r == 3;
    return "SELECT '-- $k' AS tag FROM user u;";
};
my @plan = (0, 1, 2, 3, 4);
for (my $j = $#plan; $j > 0; $j--) {
    my $k = int(rand($j + 1));
    @plan[$j, $k] = @plan[$k, $j];
}
push @plan, int(rand(5)) for 1 .. int(rand(3));
my @lines = map { $make_line->($_) } @plan;
open my $h, '>:raw', $path or die "$path: $!";
print $h "$_\n" for @lines;
close $h;
PERL
    must_not_flag "SQL 注释与字符串里的 JOIN 不命中 VS01（用例 ${i}）" diff "$root" VS01
  done
  root="$work/sql-control"
  base_repo "$root"
  mkdir -p "$root/db"
  printf 'SELECT u.id FROM user u JOIN t_order o ON o.uid = u.id;\n' > "$root/db/bad.sql"
  must_flag "未标明类型的 JOIN 必须命中 VS01" diff "$root" VS01
  pass "属性：SQL 注释与字符串里的 JOIN 不触发 VS01，真实内连接必命中（${seed}）"
}

# Bug：私有构造函数被判为未调用的私有方法
# 不变量：Java 与 TypeScript 的私有构造函数永不命中 VS07，未调用的私有方法仍命中
prop_constructors() {
  local i root
  for ((i = 0; i < cases; i++)); do
    root="$work/ctor-$i"
    base_repo "$root"
    perl - "$seed" "$i" "$root" <<'PERL'
use strict; use warnings;
use File::Path qw(make_path);
my ($seed, $i, $root) = @ARGV;
srand($seed * 997 + $i * 53 + 7);
my @pre = qw(Alpha Beta Gamma Delta Omega Order User Cache Store);
my @suf = qw(Ids Names Store Cache Util Guard);
my $cls = $pre[int(rand(@pre))] . $suf[int(rand(@suf))] . int(rand(100));
my $kind = int(rand(3));
my ($rel, $code);
if ($kind == 0) {
    $rel = "src/main/java/demo/$cls.java";
    $code = "package demo;\n\npublic class $cls {\n    private $cls() {\n    }\n\n    public static String of(long v) {\n        return String.valueOf(v);\n    }\n}\n";
} elsif ($kind == 1) {
    $rel = "src/main/ts/$cls.ts";
    $code = "export class $cls {\n    private constructor(private readonly name: string) {}\n\n    static open(name: string): $cls {\n        return new $cls(name);\n    }\n}\n";
} else {
    $rel = "src/main/java/demo/$cls.java";
    $code = "package demo;\n\npublic class $cls {\n    private static final long BASE = 1L;\n\n    private $cls(long base) {\n    }\n\n    public static String of(long v) {\n        return String.valueOf(v);\n    }\n}\n";
}
(my $dir = "$root/$rel") =~ s{/[^/]+\z}{};
make_path($dir);
open my $h, '>:raw', "$root/$rel" or die $!;
print $h $code;
close $h;
PERL
    must_not_flag "私有构造函数不命中 VS07（用例 ${i}）" diff "$root" VS07
  done
  root="$work/ctor-control"
  base_repo "$root"
  cat > "$root/src/Unused.java" <<'EOS'
package demo;

public class Unused {
    private String helper(String v) {
        return v;
    }
}
EOS
  must_flag "未被调用的私有方法仍命中 VS07" diff "$root" VS07
  pass "属性：私有构造函数不触发 VS07，未调用的私有方法必命中（${seed}）"
}

# Bug：方法引用未被计入调用次数，以及 self:: 调用被重复计数
# 不变量：定义 + 直接调用 + 方法引用合计两处引用不算单点；只有一处引用（含 self:: 调用）必命中 VS07
prop_method_refs() {
  local i root kind out
  for ((i = 0; i < cases; i++)); do
    root="$work/ref-$i"
    base_repo "$root"
    kind=$((i % 3))
    perl - "$seed" "$i" "$root" "$kind" <<'PERL'
use strict; use warnings;
use File::Path qw(make_path);
my ($seed, $i, $root, $kind) = @ARGV;
srand($seed * 883 + $i * 61 + 11);
my @words = qw(trim clean normalize format render label mask);
my $m = $words[int(rand(@words))] . 'Value';
my @pre = qw(Order User Note Card);
my $cls = $pre[int(rand(@pre))] . 'Helper' . int(rand(100));
my ($rel, $code);
if ($kind == 0) {
    $rel = "src/main/java/demo/$cls.java";
    $code = "package demo;\n\nimport java.util.List;\nimport java.util.function.Function;\n\npublic class $cls {\n    private String $m(String name) {\n        return name == null ? \"\" : name.trim();\n    }\n\n    public List<String> use(List<String> names, String fallback) {\n        Function<String, String> f = this::$m;\n        return names.stream().map(n -> $m(n) + f.apply(fallback)).toList();\n    }\n}\n";
} elsif ($kind == 1) {
    $rel = "app/$cls.php";
    $code = "<?php\n\nclass $cls\n{\n    public static function run(int \$v): string\n    {\n        return self::$m(\$v);\n    }\n\n    private static function $m(int \$v): string\n    {\n        return (string) \$v;\n    }\n}\n";
} else {
    $rel = "src/main/java/demo/$cls.java";
    $code = "package demo;\n\nimport java.util.function.Function;\n\npublic class $cls {\n    private String $m(String name) {\n        return name == null ? \"\" : name.trim();\n    }\n\n    public Function<String, String> ref() {\n        return this::$m;\n    }\n}\n";
}
(my $dir = "$root/$rel") =~ s{/[^/]+\z}{};
make_path($dir);
open my $h, '>:raw', "$root/$rel" or die $!;
print $h $code;
close $h;
PERL
    if ((kind == 0)); then
      must_not_flag "方法引用与直接调用合计两处引用不算单点（用例 ${i}）" diff "$root" VS07
    elif ((kind == 1)); then
      must_flag "self:: 调用只在一处仍命中 VS07（用例 ${i}）" diff "$root" VS07
    else
      out="$(run_lint diff "$root")"
      if ! printf '%s\n' "$out" | grep -q '只在一个位置调用'; then
        printf '%s\n' "$out" | sed 's/^/    /' >&2
        fail "仅方法引用一处应判为「只在一个位置调用」（用例 ${i}）"
      fi
    fi
  done
  pass "属性：方法引用计入调用次数，self:: 调用不重复计数（${seed}）"
}

# Bug：Cache::rememberForever 永久缓存漏报；参数计数被嵌套括号和引号逗号干扰
# 不变量：永久与自增类方法任意参数都命中 VS06，带过期时间参数的方法按参数个数精确判定命中行
prop_redis_ttl() {
  local i root wantfile rel want out got
  for ((i = 0; i < cases; i++)); do
    root="$work/ttl-$i"
    base_repo "$root"
    wantfile="$work/ttl-$i.want"
    perl - "$seed" "$i" "$root" "$wantfile" <<'PERL'
use strict; use warnings;
use File::Path qw(make_path);
my ($seed, $i, $root, $wantfile) = @ARGV;
srand($seed * 761 + $i * 71 + 5);
my @receivers = (
    ['php', 'Cache::'], ['php', '$cache->'], ['php', 'Redis::'], ['php', '$redis->'], ['php', 'CacheManager::'],
    ['java', 'redisTemplate.'], ['java', 'stringRedisTemplate.opsForValue().'], ['java', 'redis.'],
);
my @always = qw(forever rememberForever increment incr);
my @with_ttl = qw(set put add setIfAbsent getAndSet remember);
my ($lang, $recv) = @{ $receivers[int(rand(@receivers))] };
my @plain = ("'k'", '1', '60', 'TimeUnit.MINUTES', '$value');
my @nested = ('Duration.ofMinutes(5)', 'fn () => 1', 'load("a", "b")');
my @quoted = ("'a,b'", "'k,v'");
my @stmts;
my $m1 = $always[$i % scalar(@always)];
my @a1;
push @a1, $plain[int(rand(@plain))] for 1 .. int(rand(5));
push @stmts, { line => "$recv$m1(" . join(', ', @a1) . ');', bad => 1 };
my $m2 = $with_ttl[($i + 1) % scalar(@with_ttl)];
my $first2 = int(rand(2)) ? $plain[int(rand(@plain))] : $quoted[int(rand(@quoted))];
my $nested2 = $nested[int(rand(@nested))];
push @stmts, { line => "$recv$m2($first2, $nested2);", bad => 1 };
my $m3 = $with_ttl[int(rand(@with_ttl))];
my $n3 = int(rand(5));
my @a3;
push @a3, $plain[int(rand(@plain))] for 1 .. $n3;
$a3[-1] = $quoted[int(rand(@quoted))] if $n3 >= 2 && int(rand(2));
my $bad3 = ($m3 eq 'remember' ? $n3 < 3 : $n3 <= 2) ? 1 : 0;
push @stmts, { line => "$recv$m3(" . join(', ', @a3) . ');', bad => $bad3 };
my @expect;
my $lineno;
if ($lang eq 'php') {
    make_path("$root/app");
    my $rel = "app/Ttl$i.php";
    open my $h, '>:raw', "$root/$rel" or die $!;
    print $h "<?php\n\n";
    $lineno = 3;
    for my $s (@stmts) {
        print $h $s->{line}, "\n";
        push @expect, $lineno if $s->{bad};
        $lineno++;
    }
    close $h;
    open my $w, '>:raw', $wantfile or die $!;
    print $w "$rel\nEXPECT ", join(',', @expect), "\n";
    close $w;
} else {
    make_path("$root/src/main/java/demo");
    my $rel = "src/main/java/demo/Ttl$i.java";
    open my $h, '>:raw', "$root/$rel" or die $!;
    print $h "package demo;\n\npublic class Ttl$i {\n    void run() {\n";
    $lineno = 5;
    for my $s (@stmts) {
        print $h "        $s->{line}\n";
        push @expect, $lineno if $s->{bad};
        $lineno++;
    }
    print $h "    }\n}\n";
    close $h;
    open my $w, '>:raw', $wantfile or die $!;
    print $w "$rel\nEXPECT ", join(',', @expect), "\n";
    close $w;
}
PERL
    rel="$(sed -n '1p' "$wantfile")"
    want="$(sed -n 's/^EXPECT //p' "$wantfile")"
    out="$(run_lint diff "$root")"
    got="$(printf '%s\n' "$out" | awk -F'\t' -v f="$rel" '$1=="VS06" && substr($2, 1, length(f)+1)==f ":" { n=$2; sub(/^.*:/, "", n); print n }' | sort -n | paste -sd, -)"
    if [[ "$got" != "$want" ]]; then
      printf '%s\n' "$out" | sed 's/^/    /' >&2
      fail "VS06 命中行应为 ${want}，实际 ${got:-无}（用例 ${i}）"
    fi
  done
  pass "属性：VS06 按方法与参数个数精确判定，永久缓存与嵌套参数不误判（${seed}）"
}

# Bug：Python from-import、include、const require 等导入行插入被误判为新增代码不在末尾
# 不变量：在导入块任意位置插入导入行永不命中 VS09，类中间插入普通语句必命中
prop_import_insertion() {
  local i kind root
  local langs=(java python php c js csharp go)
  for ((i = 0; i < cases; i++)); do
    kind="${langs[$((i % ${#langs[@]}))]}"
    root="$work/import-$i"
    base_repo "$root"
    perl - "$seed" "$i" "$root" "$kind" "$work/import-$i.plan" <<'PERL'
use strict; use warnings;
use File::Path qw(make_path);
my ($seed, $i, $root, $kind, $plan) = @ARGV;
srand($seed * 701 + $i * 67 + 23);
my @words = qw(alpha beta gamma delta omega route state);
my $w = $words[int(rand(@words))] . int(rand(100));
my ($rel, $body, $new, $after);
if ($kind eq 'java') {
    $rel = "src/main/java/demo/Imports$i.java";
    $body = "package demo;\n\nimport java.util.List;\nimport java.util.Set;\n\n\npublic class Imports$i {\n    public List<String> run() {\n        return List.of();\n    }\n}\n";
    $new = 'import java.util.Map;';
    $after = int(rand(5));
} elsif ($kind eq 'python') {
    $rel = "app/mod_$i.py";
    $body = "import os\nimport sys\n\n\ndef run():\n    return os.name\n";
    $new = int(rand(2)) == 0 ? "from pathlib import Path" : "import json";
    $after = int(rand(3));
} elsif ($kind eq 'php') {
    $rel = "app/Imports$i.php";
    $body = "<?php\n\nuse App\\One;\nuse App\\Two;\n\nfunction run() {\n    return One::class;\n}\n";
    $new = 'use App\\Three;';
    $after = 2 + int(rand(3));
} elsif ($kind eq 'c') {
    $rel = "src/im$i.c";
    $body = "#include <stdio.h>\n#include <string.h>\n\nint main(void) {\n    return 0;\n}\n";
    $new = '#include <stdlib.h>';
    $after = int(rand(3));
} elsif ($kind eq 'js') {
    $rel = "src/im$i.js";
    $body = "const fs = require('fs');\nconst path = require('path');\n\nfunction run() {\n    return fs.existsSync(path);\n}\n";
    $new = "const os = require('os');";
    $after = int(rand(3));
} elsif ($kind eq 'csharp') {
    $rel = "src/Imports$i.cs";
    $body = "using System;\nusing System.IO;\n\nnamespace Demo {\n    public class Imports$i {\n    }\n}\n";
    $new = 'using System.Text;';
    $after = int(rand(3));
} else {
    $rel = "cmd/im$i/main.go";
    $body = "package main\n\nimport \"fmt\"\n\nfunc main() {\n    fmt.Println(\"hi\")\n}\n";
    $new = "import \"os\"";
    $after = 1 + int(rand(3));
}
(my $dir = "$root/$rel") =~ s{/[^/]+\z}{};
make_path($dir);
open my $h, '>:raw', "$root/$rel" or die $!;
print $h $body;
close $h;
open my $p, '>:raw', $plan or die $!;
print $p "$rel\n$after\n$new\n";
close $p;
PERL
    git -C "$root" "${git_env[@]}" add -A
    git -C "$root" "${git_env[@]}" commit -q -m fixture
    perl - "$root" "$work/import-$i.plan" <<'PERL'
use strict; use warnings;
my ($root, $plan) = @ARGV;
open my $p, '<:raw', $plan or die $!;
my ($rel, $after, $new) = <$p>;
close $p;
chomp $rel; chomp $after; chomp $new;
open my $h, '<:raw', "$root/$rel" or die $!;
my @l = <$h>;
close $h;
splice @l, $after, 0, "$new\n";
open my $o, '>:raw', "$root/$rel" or die $!;
print $o @l;
close $o;
PERL
    must_not_flag "导入块插入导入行不命中 VS09（${kind}，用例 ${i}）" diff "$root" VS09
  done
  root="$work/import-control"
  base_repo "$root"
  cat > "$root/src/Order.java" <<'EOS'
package demo;

public class Order {
    public String id() {
        return "x";
    }

    public String name() {
        return "y";
    }
}
EOS
  git -C "$root" "${git_env[@]}" add -A
  git -C "$root" "${git_env[@]}" commit -q -m fixture
  perl -0pi -e 's/    public String name\(\)/    int extra = 1;\n\n    public String name()/' "$root/src/Order.java"
  must_flag "类中间插入普通语句命中 VS09" diff "$root" VS09
  pass "属性：导入块任意位置插入导入行不触发 VS09，普通语句插入仍触发（${seed}）"
}

# Bug：只有台账一行、没有需求记录文件的轻量任务标记完成被要求验收记录
# 不变量：轻量台账行与标准级需求完成不命中 VS13，跨模块需求完成且无验收记录必命中
prop_completion_records() {
  local i root kind
  for ((i = 0; i < cases; i++)); do
    root="$work/vs13-$i"
    base_repo "$root"
    kind=$((i % 3))
    perl - "$seed" "$i" "$root" "$kind" <<'PERL'
use strict; use warnings;
use File::Path qw(make_path);
my ($seed, $i, $root, $kind) = @ARGV;
srand($seed * 577 + $i * 31 + 17);
my @words = qw(按钮 文案 提示 布局 颜色 排序 间距);
my $title = $words[int(rand(@words))] . '调整' . int(rand(100));
my $id = sprintf('REQ-%03d', 100 + $i);
open my $l, '>>:raw', "$root/docs/requirements.md" or die $!;
print $l "| $id | 2026-12-17 | 功能优化 | $title | 已完成 | | | | 用例 $i |\n";
close $l;
if ($kind > 0) {
    my $level = $kind == 1 ? '标准' : '跨模块';
    my $doc = "# ${id}：${title}\n\n## 分类与状态\n\n- 分类：功能需求\n- 级别：${level}\n- 状态：已完成\n\n## 已确认需求\n\n- 包含：${title}\n\n## 验收与结果\n\n- 验证结果：通过\n";
    $doc .= "\n### 行为验收矩阵\n\n| 场景 | 前置条件 | 操作 | 预期结果 | 验证状态 |\n|---|---|---|---|---|\n| 主流程 | 无 | 打开 | 正常 | 通过 |\n" if $kind == 2;
    make_path("$root/docs/requirements");
    open my $h, '>:raw', "$root/docs/requirements/$id-case.md" or die $!;
    print $h $doc;
    close $h;
}
PERL
    if ((kind == 2)); then
      must_flag "跨模块需求完成且无验收记录必须命中 VS13（用例 ${i}）" diff "$root" VS13
    else
      must_not_flag "轻量与标准级需求完成不命中 VS13（用例 ${i}）" diff "$root" VS13
    fi
  done
  pass "属性：只有台账一行的轻量任务与标准级需求完成不要求验收记录（${seed}）"
}

# Bug：只改 .gitignore 等点文件被当成代码改动而要求需求记录
# 不变量：只改点文件永不命中 VS12，改动真实代码文件必命中
prop_dotfile_changes() {
  local i root name
  for ((i = 0; i < cases; i++)); do
    root="$work/vs12-$i"
    base_repo "$root"
    name="$(perl -e 'srand(shift); my @n = (".gitignore", ".editorconfig", ".prettierignore", ".prop" . int(rand(1000))); print $n[int(rand(@n))]' "$((seed + i * 13))")"
    printf '*.tmp\n' > "$root/$name"
    must_not_flag "只改点文件 $name 不命中 VS12（用例 ${i}）" diff "$root" VS12
  done
  root="$work/vs12-control"
  base_repo "$root"
  printf 'public class Extra {\n}\n' > "$root/src/Extra.java"
  must_flag "改动代码文件必须命中 VS12" diff "$root" VS12
  pass "属性：只改点文件不触发 VS12，改动代码文件必触发（${seed}）"
}

# Bug：行内代码里的链接示例被当作真实链接检查
# 不变量：行内代码与围栏代码块里的链接永不命中 VD06，真实失效链接必命中
prop_markdown_links() {
  local i root
  for ((i = 0; i < cases; i++)); do
    root="$work/vd06-$i"
    mkdir -p "$root/docs"
    printf '# 目标\n' > "$root/docs/target.md"
    perl - "$seed" "$i" "$root" <<'PERL'
use strict; use warnings;
my ($seed, $i, $root) = @ARGV;
srand($seed * 673 + $i * 43 + 9);
my @out = ('# 指南', '');
my $fence = $i % 2 ? '~~~' : '```markdown';
push @out, '行内示例：`[需求记录](missing-' . int(rand(10000)) . '.md)` 只是写法演示。', '';
push @out, $fence, '[示例](missing-' . int(rand(10000)) . '.md)', $fence, '';
push @out, '真实链接：[目标](target.md) 与 `[假](missing-' . int(rand(10000)) . '.md)`。', '';
for (1 .. int(rand(3))) {
    my $fake = 'missing-' . int(rand(10000)) . '.md';
    my $r = int(rand(3));
    if ($r == 0) {
        push @out, "行内示例：`[需求记录]($fake)` 只是写法演示。";
    } elsif ($r == 1) {
        push @out, $fence, "[示例]($fake)", $fence;
    } else {
        push @out, "真实链接：[目标](target.md) 与 `[假]($fake)`。";
    }
    push @out, '';
}
open my $h, '>:raw', "$root/docs/guide.md" or die $!;
print $h join("\n", @out), "\n";
close $h;
PERL
    must_not_flag "行内代码与围栏里的示例链接不命中 VD06（用例 ${i}）" docs "$root" VD06
  done
  root="$work/vd06-control"
  mkdir -p "$root/docs"
  printf '# 指南\n\n真实链接：[缺失](nope-123.md)。\n' > "$root/docs/guide.md"
  must_flag "真实失效链接必须命中 VD06" docs "$root" VD06
  pass "属性：代码块与行内代码里的链接不触发 VD06，真实失效链接必触发（${seed}）"
}

# Bug：文档地图把含大写 N 的真实路径当成 NNN 占位符跳过
# 不变量：文档地图只跳过含 NNN 占位符的路径，真实路径（含大写 N）缺失必命中 VD07
prop_map_paths() {
  local i root expect_file out want got
  for ((i = 0; i < cases; i++)); do
    root="$work/vd07-$i"
    mkdir -p "$root/docs"
    expect_file="$work/vd07-$i.expect"
    perl - "$seed" "$i" "$root" "$expect_file" <<'PERL'
use strict; use warnings;
use File::Path qw(make_path);
my ($seed, $i, $root, $expect_file) = @ARGV;
srand($seed * 619 + $i * 47 + 13);
my @rows = ('# 文档地图', '', '| 职责 | 实际路径 | 更新触发条件 |', '|---|---|---|');
my $missing = 0;
my @plan = (0, 1, 2);
push @plan, int(rand(3)) for 1 .. int(rand(3));
for (my $j = $#plan; $j > 0; $j--) {
    my $k = int(rand($j + 1));
    @plan[$j, $k] = @plan[$k, $j];
}
for my $j (0 .. $#plan) {
    my $k = $j + 1;
    my $w = 'note' . int(rand(1000));
    my $r = $plan[$j];
    if ($r == 0) {
        my $rel = "docs/$w.md";
        make_path("$root/docs");
        open my $h, '>:raw', "$root/$rel" or die $!;
        print $h "# $w\n";
        close $h;
        push @rows, "| 文档 $k | `$rel` | 变化时 |";
    } elsif ($r == 1) {
        my $rel = "docs/Note$k-$w.md";
        push @rows, "| 文档 $k | `$rel` | 变化时 |";
        $missing++;
    } else {
        push @rows, "| 文档 $k | `docs/decisions/ADR-NNN-$w.md` | 变化时 |";
    }
}
open my $h, '>:raw', "$root/docs/document-map.md" or die $!;
print $h join("\n", @rows), "\n";
close $h;
open my $e, '>:raw', $expect_file or die $!;
print $e "$missing\n";
close $e;
PERL
    out="$(run_lint docs "$root")"
    want="$(cat "$expect_file")"
    got="$(rule_count "$out" VD07)"
    if [[ "$got" != "$want" ]]; then
      printf '%s\n' "$out" | sed 's/^/    /' >&2
      fail "文档地图 VD07 数量应为 ${want}，实际 ${got}（用例 ${i}）"
    fi
  done
  pass "属性：文档地图只检查真实路径，含 NNN 占位符跳过（${seed}）"
}

# 约定优先：.vibe-spec.conf 关闭的规则不再报告，未关闭的发现保持不变
prop_config_disable() {
  local root="$work/cfg-prop" i out dis got_diff got_docs want_diff want_docs rules_diff rules_docs all_rules
  root="$work/cfg-prop"
  base_repo "$root"
  mkdir -p "$root/db" "$root/tests/unit" "$root/docs/decisions"
  cat > "$root/src/UserService.java" <<'EOS'
package demo;

public class UserService {
    private String unused(String v) {
        return v;
    }

    public void run() {
        log.error("bad message");
        redisTemplate.opsForValue().set("k", "v");
        String password = "supersecret123";
        // english comment words here
        // TODO 后续处理
        System.out.println("debug");
    }
}
EOS
  printf 'SELECT u.id\nFROM user u\nJOIN t_order o ON o.uid = u.id;\n' > "$root/db/query.sql"
  printf 'class T {\n    void t() {\n        assertEquals(1, 1);\n    }\n}\n' > "$root/tests/unit/TTest.java"
  printf '# 变更\n' > "$root/CHANGELOG.md"
  printf '# Bad\n' > "$root/docs/REQ_BAD.md"
  printf '# 指南\n\n[缺失](missing-x.md)\n' > "$root/docs/guide.md"
  printf '\n| 缺失 | `docs/absent.md` | 变化时 |\n' >> "$root/docs/document-map.md"
  printf '# ADR-001：缺章节\n\n- 状态：待确认\n' > "$root/docs/decisions/ADR-001-bad.md"
  printf '# 决策台账\n\n| ADR | 日期 | 标题 | 状态 | 关联需求 | 用户确认 | 备注 |\n|---|---|---|---|---|---|---|\n| ADR-002 | 2026-12-17 | 无文件 | 待确认 | | | |\n' > "$root/docs/decisions.md"
  printf '# REQ-001：跨模块\n\n## 分类与状态\n\n- 分类：功能需求\n- 级别：跨模块\n- 状态：已完成\n\n## 已确认需求\n\n- 包含：演示\n\n## 验收与结果\n\n- 验证结果：通过\n\n### 行为验收矩阵\n\n| 场景 | 前置条件 | 操作 | 预期结果 | 验证状态 |\n|---|---|---|---|---|\n| 主流程 | 无 | 打开 | 正常 | 通过 |\n' > "$root/docs/requirements/REQ-001-cross.md"
  rules_diff="$(rule_set "$(run_lint diff "$root")")"
  rules_docs="$(rule_set "$(run_lint docs "$root")")"
  [[ -n "$rules_diff" && -n "$rules_docs" ]] || fail "配置属性夹具未产生违规：diff=[$rules_diff] docs=[$rules_docs]"
  all_rules="$(printf '%s\n%s\n' "$rules_diff" "$rules_docs" | tr ',' '\n' | grep -v '^$' | sort -u | paste -sd, -)"
  for ((i = 0; i < cases; i++)); do
    dis="$(perl -e 'srand(shift); my @r = split /,/, shift; my @d = grep { rand() < 0.5 } @r; @d = ($r[int(rand(@r))]) unless @d; print join(",", sort @d)' "$((seed * 97 + i * 31 + 7))" "$all_rules")"
    printf 'disable = %s\n' "$dis" > "$root/.vibe-spec.conf"
    got_diff="$(rule_set "$(run_lint diff "$root")")"
    got_docs="$(rule_set "$(run_lint docs "$root")")"
    want_diff="$(filter_set "$rules_diff" "$dis")"
    want_docs="$(filter_set "$rules_docs" "$dis")"
    if [[ "$got_diff" != "$want_diff" || "$got_docs" != "$want_docs" ]]; then
      fail "禁用 [${dis}] 后代码规则应为 [${want_diff}] 实际 [${got_diff}]，文档规则应为 [${want_docs}] 实际 [${got_docs}]（用例 ${i}）"
    fi
  done
  rm -f "$root/.vibe-spec.conf"
  pass "属性：.vibe-spec.conf 关闭的规则不再报告，未关闭的发现保持不变（${seed}）"
}

# 失败时先输出隔离安装的错误，避免清理临时目录后只剩用例名。
expect_install() {
  local home="$1" target="$2" label="$3" rc=0
  HOME="$home" bash "$repo_dir/install.sh" "$target" > "$home/log" 2>&1 || rc=$?
  if (( rc != 0 )); then
    cat "$home/log" >&2
    fail "${label}（退出码 ${rc}，种子 ${seed}）"
  fi
}

# 升级不得越界，清单只持有分发文件，替换失败必须原样恢复。
prop_install_boundaries() {
  local i home target tag file outside rc diagnostic newline_file suite
  for ((i = 0; i < install_cases; i++)); do
    tag="$(perl -e 'srand(shift); print int rand 100000' "$((seed + i))")"
    home="$work/home $tag $i"
    target="$home/.agents/skills/vibe-spec"
    mkdir -p "$target"
    printf 'old %s\n' "$tag" > "$target/SKILL.md"
    outside="$home/outside"
    printf '%s\n' "$tag" > "$outside"
    mkdir "$home/.agents/skills/.vibe-spec-install.lock"
    if diagnostic="$(expect_install "$home" agents "锁冲突 $tag" 2>&1)"; then fail "误抢安装锁"; fi
    [[ "$diagnostic" == *"安装锁已存在"* && "$diagnostic" == *"锁冲突 ${tag}"*"退出码 1"*"种子 ${seed}"* ]] ||
      { printf '%s\n' "$diagnostic" >&2; fail "未报告锁冲突原因或复现信息"; }
    rmdir "$home/.agents/skills/.vibe-spec-install.lock"
    # 在隔离副本中验证两个入口，避免测试把自己的解包目录归档。
    mkdir -p "$home/tests" "$home/tmp $tag"
    for suite in property-test.sh validate_skill.sh; do
      cp "$repo_dir/tests/$suite" "$home/tests/$suite"
      if (cd "$home" && TMPDIR="./tmp $tag" bash "tests/$suite") > "$home/log" 2>&1; then
        fail "$suite 接受了仓库内的临时目录"
      fi
      grep -qF 'TMPDIR 必须位于源码仓库之外' "$home/log" || { cat "$home/log" >&2; fail "$suite 未检查临时目录"; }
    done
    printf 'name: other-%s\n' "$tag" > "$target/SKILL.md"
    if HOME="$home" bash "$repo_dir/install.sh" agents > "$home/log" 2>&1; then fail "错误替换其他 Skill"; fi
    grep -qF '目标是其他 Skill' "$home/log" || { cat "$home/log" >&2; fail "未执行到目标身份检查"; }
    grep -qx "name: other-$tag" "$target/SKILL.md" || fail "其他 Skill 被改动"
    printf 'old %s\n' "$tag" > "$target/SKILL.md"
    if ln -s "$outside" "$home/probe" 2>/dev/null && [[ -L "$home/probe" ]]; then
      ln -s "$outside" "$target/.vibe-spec-manifest"
      if HOME="$home" bash "$repo_dir/install.sh" agents > "$home/log" 2>&1; then fail "清单链接未拒绝（${tag}）"; fi
      [[ "$(cat "$outside")" == "$tag" && -L "$target/.vibe-spec-manifest" ]] || fail "改动了外部文件（${tag}）"
      rm "$target/.vibe-spec-manifest"
      ln -s "$home" "$target/.vibe-spec-preserved"
      if HOME="$home" bash "$repo_dir/install.sh" agents > "$home/log" 2>&1; then fail "保留目录链接未拒绝（${tag}）"; fi
      rm "$target/.vibe-spec-preserved"
    fi
    file="notes $tag [second].txt"
    cp "$outside" "$target/$file"
    newline_file=""
    case "$(uname -s)" in
      MINGW*|MSYS*|CYGWIN*) ;;
      *) newline_file="notes $tag"$'\n'"second.txt"; cp "$outside" "$target/$newline_file" ;;
    esac
    mkdir "$target/.vibe-spec-staging.$tag"
    cp "$outside" "$target/.vibe-spec-staging.$tag/local"
    expect_install "$home" agents "特殊路径升级失败（${tag}）"
    cmp "$outside" "$target/.vibe-spec-preserved/$file" || fail "含空格与方括号的文件名未保留"
    if [[ -n "$newline_file" ]]; then
      cmp "$outside" "$target/.vibe-spec-preserved/$newline_file" || fail "换行文件名未保留"
    fi
    cmp "$outside" "$target/.vibe-spec-preserved/.vibe-spec-staging.$tag/local" || fail "误删同名前缀目录"
    printf 'custom %s\n' "$tag" >> "$target/docs/routing.md"
    printf 'old %s\n' "$tag" > "$target/scripts/VibeSpec.pm"
    grep -v ' scripts/VibeSpec.pm$' "$target/.vibe-spec-manifest" > "$home/edited"
    printf '%s scripts/VibeSpec.pm\n' "$(cksum < "$target/scripts/VibeSpec.pm")" >> "$home/edited"
    mv "$home/edited" "$target/.vibe-spec-manifest"
    expect_install "$home" agents "同版旧包升级失败"
    cmp "$skill_dir/scripts/VibeSpec.pm" "$target/scripts/VibeSpec.pm" || fail "同版旧包未更新"
    grep -qx "custom $tag" "$target/.vibe-spec-preserved/docs/routing.md" || fail "同版更新丢失用户修改"
    rm "$target/scripts/VibeSpec.pm"
    expect_install "$home" agents "同版本补齐失败"
    cmp "$skill_dir/scripts/VibeSpec.pm" "$target/scripts/VibeSpec.pm" || fail "同版本缺文件未恢复"
    if [[ -L "$home/probe" ]]; then
      mv "$target/docs" "$home/external-$tag"
      ln -s "$home/external-$tag" "$target/docs"
      expect_install "$home" agents "同版链接目录修复失败"
      [[ ! -L "$target/docs" && -L "$target/.vibe-spec-preserved/docs.1" ]] || fail "链接未隔离或覆盖保留目录"
      cmp "$repo_dir/docs/routing.md" "$home/external-$tag/routing.md" || fail "外部目录被改动"
    fi
    mkdir "$home/bin"
    cat > "$home/bin/mv" <<'EOS'
#!/usr/bin/env bash
case "$1" in */.vibe-spec-install.lock/next) exit 77 ;; esac
exec /bin/mv "$@"
EOS
    chmod +x "$home/bin/mv"
    printf '1.%s\n' "$tag" > "$target/VERSION"
    cp -Rp "$target" "$home/before"
    rc=0
    HOME="$home" PATH="$home/bin:$PATH" bash "$repo_dir/install.sh" agents > "$home/log" 2>&1 || rc=$?
    [[ "$rc" == 77 && ! -e "$home/.agents/skills/.vibe-spec-install.lock" ]] || { cat "$home/log" >&2; fail "切换失败未正确返回或清理（${tag}）"; }
    diff -r "$home/before" "$target" || fail "切换失败未还原（${tag}）"
    rm "$home/bin/mv"
    printf '%s\n' '#!/usr/bin/env bash' 'echo "1 1 wrong-path"' > "$home/bin/cksum"
    chmod +x "$home/bin/cksum"
    if HOME="$home" PATH="$home/bin:$PATH" bash "$repo_dir/install.sh" agents > "$home/log" 2>&1; then
      fail "不完整的校验结果被接受（${tag}）"
    fi
    [[ ! -e "$home/.agents/skills/.vibe-spec-install.lock" ]] || fail "校验失败未释放锁"
    diff -r "$home/before" "$target" || fail "校验失败改动了目标"
    printf '%s\n' '#!/usr/bin/env bash' '"$REAL_CKSUM" "$@" || exit 1' 'echo "1 1 extra"' > "$home/bin/cksum"
    if REAL_CKSUM="$(command -v cksum)" HOME="$home" PATH="$home/bin:$PATH" bash "$repo_dir/install.sh" agents > "$home/log" 2>&1; then
      fail "多余校验结果被接受（${tag}）"
    fi
    grep -qF '多余记录' "$home/log" || { cat "$home/log" >&2; fail "校验异常未报告原因"; }
    [[ ! -e "$home/.agents/skills/.vibe-spec-install.lock" ]] || fail "校验异常未释放锁"
    diff -r "$home/before" "$target" || fail "校验异常改动了目标"
  done
  pass "属性：拒绝越界写入，保留特殊路径，同版可修复，切换失败可恢复（${seed}）"
}

prop_git_upgrades() {
  local i home target name version j count
  for ((i = 0; i < install_cases; i++)); do
    home="$work/git-home-$i"
    target="$home/.claude/skills/vibe-spec"
    name="local $((seed + 13 * i)).ini"
    mkdir -p "$target"
    git -C "$target" init -q
    printf 'old\n' > "$target/SKILL.md"
    count=$((33 + (seed + i) % 10))
    for ((j = 0; j < count; j++)); do printf 'base\n' > "$target/old [$j]"; done
    git -C "$target" "${git_env[@]}" add -A
    git -C "$target" "${git_env[@]}" commit -qm old
    printf 'staged\n' > "$target/old [1]"
    git -C "$target" --literal-pathspecs add -- 'old [1]'
    printf 'dirty\n' > "$target/old [32]"
    git -C "$target" update-index --assume-unchanged -- 'old [2]'
    git -C "$target" update-index --skip-worktree -- 'old [3]'
    printf 'hidden %s\n' "$name" > "$target/old [2]"
    printf 'sparse %s\n' "$name" > "$target/old [3]"
    expect_install "$home" claude "Git 旧版升级失败"
    for ((j = 0; j < count; j++)); do
      [[ ! -e "$target/old [$j]" ]] || fail "旧克隆残留文件（${j}）"
      case "$j" in
        1) grep -qx staged "$target/.vibe-spec-preserved/old [$j]" || fail "丢失暂存修改" ;;
        2) grep -qxF "hidden $name" "$target/.vibe-spec-preserved/old [$j]" || fail "丢失假定未变文件的修改" ;;
        3) grep -qxF "sparse $name" "$target/.vibe-spec-preserved/old [$j]" || fail "丢失跳过工作区文件的修改" ;;
        32) grep -qx dirty "$target/.vibe-spec-preserved/old [$j]" || fail "丢失工作区修改" ;;
        *) [[ ! -e "$target/.vibe-spec-preserved/old [$j]" ]] || fail "未修改原件误入保留区" ;;
      esac
    done
    printf '*.ini\n' > "$target/.gitignore"
    git -C "$target" "${git_env[@]}" add .gitignore
    git -C "$target" "${git_env[@]}" commit -qm own
    printf '%s\n' "$name" > "$target/$name"
    for version in 1.0 1.1; do
      printf '%s\n' "$version" > "$target/VERSION"
      expect_install "$home" claude "Git 连续升级失败"
      [[ -f "$target/.gitignore" && "$(cat "$target/$name")" == "$name" ]] || fail "连续升级删除用户文件（${name}）"
      if manifest_has "$target/.vibe-spec-manifest" "$name" || manifest_has "$target/.vibe-spec-manifest" .gitignore; then
        fail "清单混入用户文件（${name}）"
      fi
    done
  done
  pass "属性：连续升级 Git 克隆保留已提交文件和忽略文件（${seed}）"
}

prop_diff_inputs() {
  local i root name out rule
  for ((i = 0; i < cases; i++)); do
    root="$work/paths-$i"
    mkdir -p "$root"
    git -C "$root" init -q
    printf 'docs/bugs.md\n' > "$root/.gitignore"
    mkdir -p "$root/docs"
    printf 'local %s\n' "$i" > "$root/docs/bugs.md"
    name="测试 $((seed + i)) [x].sql"
    printf '++ counter\nSELECT * FROM a LEFT JOIN b ON a.id=b.id JOIN c ON c.id=a.id;\n' > "$root/$name"
    git -C "$root" add -A
    out="$(run_lint diff "$root")"
    if has_rule "$out" VS12; then fail "本地忽略的台账不应触发 VS12"; fi
    [[ "$out" == *"VS01"$'\t'"$name:2"$'\t'* ]] || fail "首次提交漏报或路径错误（${name}）[$out]"
    mkdir -p "$root/docs/decisions" "$root/docs/audits" "$root/docs/requirements"
    printf '旧决策\n' > "$root/docs/decisions/ADR-001-old.md"
    printf '旧验收\n' > "$root/docs/audits/old.md"
    printf '级别：跨模块\n' > "$root/docs/requirements/REQ-001-case.md"
    printf '台账\n' > "$root/docs/requirements.md"
    git -C "$root" "${git_env[@]}" add -A
    git -C "$root" "${git_env[@]}" commit -qm base
    rm "$root/docs/decisions/ADR-001-old.md" "$root/docs/audits/old.md"
    printf 'SELECT * FROM a JOIN b ON a.id=b.id;\n' >> "$root/$name"
    printf 'if (( $# > 1 )); then exit 1; fi\n' > "$root/check.sh"
    printf 'redis.set("k", v, 60); redis.set("x", v);\n' > "$root/local.js"
    printf '模板\n' > "$root/docs/requirements.md.template"
    git -C "$root" add -A
    git -C "$root" config diff.noprefix true
    if (( i == 0 )); then
      git -C "$root" config core.autocrlf true
      printf 'SELECT %s;\n' "$seed" >> "$root/$name"
    fi
    out="$(run_lint diff "$root")"
    [[ "$(rule_set "$out")" == "VS01,VS06,VS11,VS12" ]] || fail "差异检查输出混入额外信息：$out"
    printf '状态：已完成\n' >> "$root/docs/requirements/REQ-001-case.md"
    must_flag "删除验收记录不能证明完成" diff "$root" VS13
    printf 'disable = VS%d\n' "$((15 + (seed + i) % 85))" > "$root/.vibe-spec.conf"
    for rule in docs diff; do
      if out="$(run_lint "$rule" "$root" 2>&1)"; then fail "错误配置未返回失败"; fi
      [[ "$out" == *"未知规则 ID"* ]] || fail "未知规则未拒绝（${rule}）"
    done
  done
  pass "属性：空仓库和特殊路径准确定位，删除与模板不充当证据，错误配置明确失败（${seed}）"
}

# 多处插入只检查声明以外的行，重载按声明报告，编号须逐位匹配。
prop_bulk_scans() {
  local root="$work/bulk" out tag id
  base_repo "$root"
  tag="m$((seed % 10000))"
  printf -v id '%03d' "$((100 + seed % 800))"
  printf 'class Demo {\nint a;\nint b;\n}\n// 末尾\n' > "$root/src/Demo.java"
  git -C "$root" "${git_env[@]}" add -A
  git -C "$root" "${git_env[@]}" commit -qm baseline
  printf 'class Demo {\nimport demo.X;\nint a;\nint x;\nint b;\nint y;\n}\n// 末尾\n' > "$root/src/Demo.java"
  printf 'class Outer {\r\nprivate Outer() {}\r\nprivate void %s() {}\r\nprivate void %s(int i) {}\r\nprivate void %sX() {}\r\nvoid use() { %sX(); this::%sX; }\r\n}\r\n' \
    "$tag" "$tag" "$tag" "$tag" "$tag" > "$root/src/Outer.java"
  mkdir -p "$root/docs/decisions"
  printf '| ADR-%s | 条目 |\n' "$id" > "$root/docs/decisions.md"
  printf '旧记录\n' > "$root/docs/decisions/ADR-0$id-case.md"
  out="$(run_lint diff "$root")"
  [[ "$(rule_count "$out" VS09)" == 1 && "$out" == *$'VS09\tsrc/Demo.java:4\t'* ]] || fail "插入点不准确（${seed}）"
  [[ "$(rule_count "$out" VS07)" == 2 && "$out" == *$'VS07\tsrc/Outer.java:3\t'* && "$out" == *$'VS07\tsrc/Outer.java:4\t'* ]] || fail "重载或引用计数错误（${seed}）"
  must_flag "四位编号不能代替三位编号" docs "$root" VD08
  mv "$root/docs/decisions/ADR-0$id-case.md" "$root/docs/decisions/ADR-$id-case.md"
  must_not_flag "三位编号正确匹配" docs "$root" VD08
  pass "属性：多插入点、重载方法与决策编号匹配（${seed}）"
}

prop_bulk_scans
prop_install_boundaries
prop_git_upgrades
prop_diff_inputs
prop_legacy_upgrade
prop_missing_source
prop_manifest_upgrade
prop_sql_comments
prop_constructors
prop_method_refs
prop_redis_ttl
prop_import_insertion
prop_completion_records
prop_dotfile_changes
prop_markdown_links
prop_map_paths
prop_config_disable

echo "vibe-spec property tests: PASS"
