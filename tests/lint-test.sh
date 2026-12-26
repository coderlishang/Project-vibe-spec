#!/usr/bin/env bash
# lint 脚本的回归测试：临时目录里现场生成仿真项目并叠加改动，核对每条规则该报的都报、不该报的不报。
# 夹具内容是测试数据，运行时生成到临时目录，不在仓库存放仿真代码文件。
# 用法：bash tests/lint-test.sh
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work=""

fail() { echo "FAIL: $*" >&2; exit 1; }
# 清理后原样返回进入清理前的退出码，避免失败的测试被清成 0
cleanup() {
  local rc=$?
  if [[ -n "$work" ]]; then rm -rf "$work"; fi
  exit "$rc"
}
trap cleanup EXIT

work="$(mktemp -d "${TMPDIR:-/tmp}/vibe-spec-lint-test.XXXXXX")"
git_env=(-c core.hooksPath=/dev/null -c user.name=vibe-spec-test -c user.email=vibe-spec-test@example.invalid -c commit.gpgsign=false)

# emit <root> <相对路径>：从 stdin 写入一个夹具文件
emit() {
  local dest="$1/$2"
  mkdir -p "${dest%/*}"
  cat > "$dest"
}

# 基线：一个最小但完整的被治理项目
base_project() {
  local r="$1"
  emit "$r" pom.xml <<'EOS'
<project>
    <artifactId>demo</artifactId>
    <dependencies></dependencies>
</project>
EOS
  emit "$r" src/main/java/demo/UserService.java <<'EOS'
package demo;

public class UserService {

    // 按编号加载用户，找不到返回 null
    public String loadUser(Long uid) {
        return trimName(uid + "");
    }

    private String trimName(String name) {
        return name == null ? "" : name.trim();
    }

    public String displayName(Long uid) {
        return trimName(loadUser(uid));
    }
}
EOS
  emit "$r" src/main/resources/demo/UserMapper.xml <<'EOS'
<?xml version="1.0" encoding="UTF-8"?>
<mapper namespace="demo.UserMapper">
    <select id="selectUser" resultType="map">
        SELECT u.id, u.name
        FROM user u
        LEFT JOIN user_affinity a ON a.uid = u.id
        WHERE u.id = #{uid}
    </select>
</mapper>
EOS
  emit "$r" app/Services/PayService.php <<'EOS'
<?php

namespace App\Services;

class PayService
{
    // 发起扣款，返回订单号
    public function pay(int $uid, int $amount): string
    {
        return 'ORDER-' . $uid . '-' . $amount;
    }
}
EOS
  emit "$r" app/Helpers/Text.php <<'EOS'
<?php

namespace App\Helpers;

class Text
{
    public static function mask(string $text): string
    {
        return substr($text, 0, 2) . '***';
    }
}
EOS
  emit "$r" tests/unit/UserServiceTest.java <<'EOS'
package demo;

import org.junit.jupiter.api.Test;

class UserServiceTest {

    @Test
    void loadUserReturnsRaw() {
        String name = new UserService().loadUser(7L);
        System.out.println(name);
    }
}
EOS
  emit "$r" docs/requirements.md <<'EOS'
# 需求台账

| ID | 日期 | 分类 | 标题 | 状态 | 确认口径 / ADR | 进度文档 / 验收记录 | 归档位置 | 备注 |
|----|------|------|------|------|----------------|----------------------|----------|------|
| REQ-001 | 2026-12-01 | 功能需求 | 用户查询 | 进行中 | 见 ADR-001 | docs/requirements/REQ-001-user-query.md | | |
EOS
  emit "$r" docs/requirements/REQ-001-user-query.md <<'EOS'
# REQ-001：用户查询

## 分类与状态

- 分类：功能需求
- 状态：进行中

## 已确认需求

- 包含：按编号查询用户

## 验收与结果

- 验证结果：待验证

### 行为验收矩阵

| 场景 | 前置条件 | 操作 | 预期结果 | 验证状态 |
|---|---|---|---|---|
| 已有用户 | 用户存在 | 按编号查询 | 返回用户 | 通过 |
EOS
  emit "$r" docs/decisions.md <<'EOS'
# 决策台账

| ADR | 日期 | 标题 | 状态 | 关联需求 | 用户确认 | 备注 |
|-----|------|------|------|----------|----------|------|
| ADR-001 | 2026-12-01 | 基础查询 | 已采用 | REQ-001 | 2026-12-01 | |
EOS
  emit "$r" docs/decisions/ADR-001-base-query.md <<'EOS'
# ADR-001：基础查询

- 状态：已采用
- 日期：2026-12-01
- 关联需求：`REQ-001`

## 原因

需要按编号读取用户。

## 决策与影响

沿用现有 Mapper，不引入新依赖。

## 替代方案

直接拼 SQL：维护成本高，未采用。

## 验证

在临时表上执行查询，结果符合预期。
EOS
  emit "$r" docs/bugs.md <<'EOS'
# Bug Tracker

| ID | 状态 | 问题 | 根因 / 发现 | 修复情况 | 验证 |
|----|------|------|-------------|----------|------|
EOS
  emit "$r" docs/document-map.md <<'EOS'
# 文档地图

| 职责 | 实际路径 | 更新触发条件 |
|---|---|---|
| 需求台账 | `docs/requirements.md` | 每个非 Bug 需求 |
| 决策台账 | `docs/decisions.md` | 提出或确认 ADR |
EOS
}

# 违规的代码改动：VS01–VS11、VS13、VS14 都应命中
overlay_bad() {
  local r="$1"
  emit "$r" src/main/java/demo/UserService.java <<'EOS'
package demo;

public class UserService {

    // ------------------------------------------
    // TODO 后面补缓存
    public String loadRemark(Long uid) {
        log.error("加载备注失败", uid); // load remark
        // return $user;
        String key = "remark:" + uid; // 🙂
        redisTemplate.opsForValue().set(key, "x");
        System.out.println(key);
        return buildRemark(uid) + wrapRemark(uid);
    }

    private String buildRemark(Long uid) {
        return "remark";
    }

    private String wrapRemark(Long uid) {
        return uid + "";
    }

    private String unusedRemark() {
        return "";
    }

    // loadUser
    // 按编号加载用户，找不到返回 null
    public String loadUser(Long uid) {
        return trimName(uid + "");
    }

    private String trimName(String name) {
        return name == null ? "" : name.trim();
    }

    public String displayName(Long uid) {
        return trimName(loadUser(uid));
    }
}
EOS
  emit "$r" src/main/resources/demo/UserMapper.xml <<'EOS'
<?xml version="1.0" encoding="UTF-8"?>
<mapper namespace="demo.UserMapper">
    <select id="selectUser" resultType="map">
        SELECT u.id, u.name
        FROM user u
        LEFT JOIN user_affinity a ON a.uid = u.id
        WHERE u.id = #{uid}
    </select>
    <select id="selectOrder" resultType="map">
        SELECT o.id, u.name
        FROM t_order o INNER JOIN user u ON u.id = o.uid
    </select>
    <select id="selectOrder2" resultType="map">
        SELECT o.id FROM t_order o JOIN user u ON u.id = o.uid
    </select>
</mapper>
EOS
  emit "$r" tests/unit/UserServiceTest.java <<'EOS'
package demo;

import org.junit.jupiter.api.Test;

class UserServiceTest {

    @Test
    void loadUserReturnsRaw() {
        String name = new UserService().loadUser(7L);
        System.out.println(name);
    }

    @Test
    void loadUserIsTrimmed() {
        org.junit.jupiter.api.Assertions.assertEquals("", new UserService().loadUser(0L));
    }

    @Test
    void loadRemarkHandCheck() {
        String remark = new UserService().loadRemark(7L);
        if (remark == null) {
            throw new IllegalStateException("应返回备注");
        }
    }
}
EOS
  emit "$r" app/Services/PayService.php <<'EOS'
<?php

namespace App\Services;

class PayService
{
    // 发起扣款，返回订单号
    public function pay(int $uid, int $amount): string
    {
        return 'ORDER-' . $uid . '-' . $amount;
    }

    // 记录扣款结果
    public function record(int $uid): void
    {
        Log::error('扣款失败', ['uid' => $uid]);
        Cache::put('pay:' . $uid, 1);
        Redis::set('pay:flag:' . $uid, 1);
    }
}
EOS
  emit "$r" app/Helpers/Text.php <<'EOS'
<?php

namespace App\Helpers;

class Text
{
    public static function mask(string $text): string
    {
        return  substr($text, 0, 2) . '***';
    }
}
EOS
  emit "$r" db/migration/V20261216__add_remark.sql <<'EOS'
ALTER TABLE t_order ADD COLUMN remark VARCHAR(64) NOT NULL DEFAULT '';
EOS
  emit "$r" config/app-prod.yml <<'EOS'
app:
  password: "P@ssw0rd12345"
EOS
  emit "$r" docs/requirements/REQ-001-user-query.md <<'EOS'
# REQ-001：用户查询

## 分类与状态

- 分类：功能需求
- 状态：已完成

## 已确认需求

- 包含：按编号查询用户

## 验收与结果

- 验证结果：待验证

### 行为验收矩阵

| 场景 | 前置条件 | 操作 | 预期结果 | 验证状态 |
|---|---|---|---|---|
| 已有用户 | 用户存在 | 按编号查询 | 返回用户 | 通过 |
EOS
}

# 违规的文档改动：VD01–VD08 都应命中
overlay_bad_docs() {
  local r="$1"
  emit "$r" NOTES.md <<'EOS'
# 临时笔记
EOS
  emit "$r" docs/Notes.md <<'EOS'
# 临时笔记
EOS
  emit "$r" docs/decisions/ADR-025-a.md <<'EOS'
# ADR-025：重号 A

- 状态：已采用
- 日期：2026-12-16

## 原因

演示重号。

## 决策与影响

无。

## 替代方案

无。

## 验证

无。
EOS
  emit "$r" docs/decisions/ADR-025-b.md <<'EOS'
# ADR-025：重号 B

- 状态：已采用
- 日期：2026-12-16

## 原因

演示重号。

## 决策与影响

无。

## 替代方案

无。

## 验证

无。
EOS
  emit "$r" docs/decisions/027-legacy.md <<'EOS'
# ADR-027：旧式命名

- 状态：已采用
- 日期：2026-12-16

## 原因

演示命名式样混用。

## 决策与影响

无。

## 替代方案

无。

## 验证

无。
EOS
  emit "$r" docs/decisions/ADR-028-no-verify.md <<'EOS'
# ADR-028：缺验证章节

- 状态：已采用
- 日期：2026-12-16

## 原因

演示缺章节。

## 决策与影响

无。

## 替代方案

无。
EOS
  emit "$r" docs/decisions/ADR-029-bad-status.md <<'EOS'
# ADR-029：状态取值不合法

- 状态：搞定
- 日期：2026-12-16

## 原因

演示状态取值。

## 决策与影响

无。

## 替代方案

无。

## 验证

无。
EOS
  emit "$r" docs/requirements/REQ-002-bad.md <<'EOS'
# REQ-002：缺行为验收矩阵

## 分类与状态

- 分类：功能需求
- 状态：进行中

## 已确认需求

- 包含：演示缺章节

## 验收与结果

- 验证结果：待验证
EOS
  emit "$r" docs/audits/2026-12-16-pay.md <<'EOS'
# 扣费验收记录

> 日期：2026-12-16

## 已验证

- 命令与真实结果：无

## 限制与未验证

- 无
EOS
  emit "$r" docs/guide.md <<'EOS'
# 指南

见 [缺失的文档](missing-doc.md)。
EOS
  emit "$r" docs/document-map.md <<'EOS'
# 文档地图

| 职责 | 实际路径 | 更新触发条件 |
|---|---|---|
| 需求台账 | `docs/requirements.md` | 每个非 Bug 需求 |
| 决策台账 | `docs/decisions.md` | 提出或确认 ADR |
| 其它 | `docs/not-exist.md` | 无 |
EOS
  emit "$r" docs/requirements.md <<'EOS'
# 需求台账

| ID | 日期 | 分类 | 标题 | 状态 | 确认口径 / ADR | 进度文档 / 验收记录 | 归档位置 | 备注 |
|----|------|------|------|------|----------------|----------------------|----------|------|
| REQ-001 | 2026-12-01 | 功能需求 | 用户查询 | 进行中 | 见 ADR-001 | docs/requirements/REQ-001-user-query.md | | |
| REQ-001 | 2026-12-16 | 功能需求 | 重号登记 | 进行中 | | | | |
| REQ-003 | 2026-12-16 | 功能需求 | 引用不存在的记录 | 进行中 | | docs/requirements/REQ-003-x.md | | |
EOS
}

# 只改代码、不留记录：只应命中 VS12
overlay_only_code() {
  local r="$1"
  emit "$r" src/main/java/demo/TagService.java <<'EOS'
package demo;

public class TagService {

    // 返回用户的默认标签
    public String defaultTag(Long uid) {
        return "tag-" + uid;
    }
}
EOS
}

# 完全合规的改动：两个脚本都应零发现
overlay_good() {
  local r="$1"
  emit "$r" docs/decisions/ADR-002-remark-column.md <<'EOS'
# ADR-002：订单备注列

- 状态：已采用
- 日期：2026-12-16
- 关联需求：`REQ-002`

## 原因

订单需要保存备注。

## 决策与影响

给 t_order 增加 remark 列，带默认值，不影响既有数据。

## 替代方案

单独建备注表：查询多一次关联，未采用。

## 验证

在 TEMPORARY 表上执行迁移语句，列与默认值符合预期。
EOS
  emit "$r" db/migration/V20261216__add_remark.sql <<'EOS'
ALTER TABLE t_order ADD COLUMN remark VARCHAR(64) NOT NULL DEFAULT '';
EOS
  emit "$r" docs/requirements/REQ-002-remark.md <<'EOS'
# REQ-002：订单备注

## 分类与状态

- 分类：功能需求
- 状态：进行中

## 已确认需求

- 包含：订单保存并读取备注

## 验收与结果

- 验证结果：待验证

### 行为验收矩阵

| 场景 | 前置条件 | 操作 | 预期结果 | 验证状态 |
|---|---|---|---|---|
| 有备注 | 订单存在 | 读取备注 | 返回备注 | 通过 |
EOS
  emit "$r" docs/requirements.md <<'EOS'
# 需求台账

| ID | 日期 | 分类 | 标题 | 状态 | 确认口径 / ADR | 进度文档 / 验收记录 | 归档位置 | 备注 |
|----|------|------|------|------|----------------|----------------------|----------|------|
| REQ-001 | 2026-12-01 | 功能需求 | 用户查询 | 进行中 | 见 ADR-001 | docs/requirements/REQ-001-user-query.md | | |
| REQ-002 | 2026-12-16 | 功能需求 | 订单备注 | 进行中 | 见 ADR-002 | docs/requirements/REQ-002-remark.md | | |
EOS
  emit "$r" src/main/java/demo/UserService.java <<'EOS'
package demo;

public class UserService {

    // 按编号加载用户，找不到返回 null
    public String loadUser(Long uid) {
        return trimName(uid + "");
    }

    private String trimName(String name) {
        return name == null ? "" : name.trim();
    }

    public String displayName(Long uid) {
        return trimName(loadUser(uid));
    }

    // 读取订单备注，未命中时回落到空串
    public String loadRemark(Long uid) {
        String key = "remark:" + uid;
        try {
            return redisTemplate.opsForValue().get(key);
        } catch (Exception e) {
            log.error("UserService loadRemark error, uid={}", uid, e);
            stringRedisTemplate.opsForValue().set(key, "", 10, TimeUnit.MINUTES);
            return "";
        }
    }
}
EOS
  emit "$r" src/main/resources/demo/UserMapper.xml <<'EOS'
<?xml version="1.0" encoding="UTF-8"?>
<mapper namespace="demo.UserMapper">
    <select id="selectUser" resultType="map">
        SELECT u.id, u.name
        FROM user u
        LEFT JOIN user_affinity a ON a.uid = u.id
        WHERE u.id = #{uid}
    </select>
    <select id="selectRemark" resultType="map">
        SELECT o.remark
        FROM t_order o
        LEFT
        JOIN user u ON u.id = o.uid
    </select>
</mapper>
EOS
  emit "$r" tests/unit/UserServiceTmpTableTest.java <<'EOS'
package demo;

import org.junit.jupiter.api.Test;

class UserServiceTmpTableTest {

    @Test
    void loadRemarkReturnsEmptyWhenMissing() {
        String remark = new UserService().loadRemark(7L);
        System.out.println(remark);
    }
}
EOS
  emit "$r" app/Helpers/Text.php <<'EOS'
<?php

namespace App\Helpers;

class Text
{
    public static function mask(string $text): string
    {
        // 按字符而不是字节截取，避免中文被截断
        return mb_substr($text, 0, 2) . '***';
    }
}
EOS
  emit "$r" app/Services/PayService.php <<'EOS'
<?php

namespace App\Services;

class PayService
{
    // 发起扣款，返回订单号
    public function pay(int $uid, int $amount): string
    {
        return 'ORDER-' . $this->formatAmount($uid) . '-' . $this->formatAmount($amount);
    }

    private function formatAmount(int $amount): string
    {
        return (string) $amount;
    }
}
EOS
}

# 用基线搭一个已提交的仓库，再叠加一层改动；输出仓库路径
# bash 函数名不能带连字符，叠加层用 case 分发
build() {
  set -e
  local overlay="$1"
  local root="$work/$2"
  rm -rf "$root"
  # 每个叠加层使用独立副本，提交、索引与工作区互不影响。
  local base="$work/base"
  if [[ ! -d "$base" ]]; then
    mkdir -p "$base"
    base_project "$base"
    git -C "$base" init -q
    git -C "$base" "${git_env[@]}" add -A
    git -C "$base" "${git_env[@]}" commit -q -m base
  fi
  cp -Rp "$base" "$root"
  case "$overlay" in
    bad)       overlay_bad "$root" ;;
    bad-docs)  overlay_bad_docs "$root" ;;
    only-code) overlay_only_code "$root" ;;
    good)      overlay_good "$root" ;;
    *) fail "未知叠加层: $overlay" ;;
  esac
  printf '%s\n' "$root"
}

# 核对命中的规则 ID 集合与退出码；期望为空时退出码须为 0
# lint-diff.pl 的参数是 base 版本，靠当前目录定位仓库；lint-docs.pl 的参数是仓库根目录
run_lint() {
  local script="$1" root="$2"
  if [[ "$script" == lint-diff.pl ]]; then
    (cd "$root" && perl "$repo_dir/.agents/skills/vibe-spec/scripts/$script")
  else
    (cd "$root" && perl "$repo_dir/.agents/skills/vibe-spec/scripts/$script" "$root")
  fi
}

check() {
  local name="$1" script="$2" root="$3" want="$4" out rc=0 got
  out="$(run_lint "$script" "$root")" || rc=$?
  got="$(printf '%s\n' "$out" | LC_ALL=C cut -f1 | LC_ALL=C sort -u | tr '\n' ' ')"
  got="${got% }"
  if [[ "$got" != "$want" ]]; then
    printf '%s\n' "$out" | sed 's/^/    /' >&2
    fail "${name}：期望命中 [${want}]，实际 [${got}]"
  fi
  if [[ -n "$want" && "$rc" -ne 1 ]] || [[ -z "$want" && "$rc" -ne 0 ]]; then
    fail "${name}：退出码应为 $([[ -n "$want" ]] && echo 1 || echo 0)，实际 ${rc}"
  fi
  echo "PASS: $name"
}

# 某条规则的命中条数
count_rule() {
  local script="$1" root="$2" rule="$3" want="$4" got
  got="$(run_lint "$script" "$root" | LC_ALL=C cut -f1 | grep -cx -- "$rule" || true)"
  [[ "$got" == "$want" ]] || fail "$script 中 $rule 应命中 ${want} 处，实际 ${got} 处"
  echo "PASS: $script $rule 命中 ${want} 处"
}

root="$(build bad bad)"
check "违规的代码改动 → 代码规范" lint-diff.pl "$root" "VS01 VS02 VS03 VS04 VS05 VS06 VS07 VS08 VS09 VS10 VS11 VS13 VS14"
count_rule lint-diff.pl "$root" VS01 2
count_rule lint-diff.pl "$root" VS02 2
count_rule lint-diff.pl "$root" VS06 3
count_rule lint-diff.pl "$root" VS07 3

root="$(build bad-docs bad-docs)"
check "违规的文档改动 → 文档结构" lint-docs.pl "$root" "VD01 VD02 VD03 VD04 VD05 VD06 VD07 VD08"

root="$(build only-code only-code)"
check "只改代码不留记录 → 代码规范" lint-diff.pl "$root" "VS12"
check "只改代码不留记录 → 文档结构" lint-docs.pl "$root" ""

root="$(build good good)"
check "合规的改动 → 代码规范" lint-diff.pl "$root" ""
check "合规的改动 → 文档结构" lint-docs.pl "$root" ""

# 标准级需求记录：不要求行为验收矩阵，也不要求验收记录；普通文档里的「已完成」不触发 VS13
root="$(build good standard-req)"
emit "$root" docs/requirements/REQ-009-standard.md <<'EOS'
# REQ-009：标准改动

## 分类与状态

- 分类：功能需求
- 级别：标准
- 状态：已完成
- 用户确认：2026-12-17

## 已确认需求

- 包含：按钮文案改短

## 验收与结果

- 验证结果：静态检查通过
EOS
emit "$root" docs/product.md <<'EOS'
# 产品设计

| 模块 | 状态 |
|---|---|
| 设置页 | 已完成 |
EOS
printf '| REQ-009 | 2026-12-17 | 功能需求 | 标准改动 | 已完成 | | docs/requirements/REQ-009-standard.md | | |\n' >> "$root/docs/requirements.md"
check "标准级需求不要求矩阵与验收记录 → 代码规范" lint-diff.pl "$root" ""
check "标准级需求不要求矩阵与验收记录 → 文档结构" lint-docs.pl "$root" ""

# 跨模块级需求标记完成时仍要求同一改动里有验收记录
root="$(build good cross-req)"
emit "$root" docs/requirements/REQ-009-cross.md <<'EOS'
# REQ-009：跨模块改动

## 分类与状态

- 分类：功能需求
- 级别：跨模块
- 状态：已完成

## 已确认需求

- 包含：跨模块改动

## 验收与结果

- 验证结果：待验证

### 行为验收矩阵

| 场景 | 前置条件 | 操作 | 预期结果 | 验证状态 |
|---|---|---|---|---|
| 主流程 | 用户存在 | 打开 | 正常 | 通过 |
EOS
printf '| REQ-009 | 2026-12-17 | 功能需求 | 跨模块改动 | 已完成 | | docs/requirements/REQ-009-cross.md | | |\n' >> "$root/docs/requirements.md"
check "跨模块需求完成却没有验收记录 → 代码规范" lint-diff.pl "$root" "VS13"

# 规则边界回归：构造函数、方法引用、SQL 注释、rememberForever、Python 导入、轻量台账行、点文件、行内代码示例
root="$(build good rules-regression)"
emit "$root" src/main/java/demo/Ids.java <<'EOS'
package demo;

public class Ids {
    private Ids() {
    }

    public static String of(long v) {
        return String.valueOf(v);
    }
}
EOS
emit "$root" src/main/ts/Store.ts <<'EOS'
export class Store {
    private constructor(private readonly name: string) {}

    static open(name: string): Store {
        return new Store(name);
    }
}
EOS
emit "$root" src/main/java/demo/Names.java <<'EOS'
package demo;

import java.util.List;
import java.util.function.Function;

public class Names {
    private String trimName(String name) {
        return name == null ? "" : name.trim();
    }

    public List<String> trimAll(List<String> names, String fallback) {
        Function<String, String> f = this::trimName;
        return names.stream().map(n -> trimName(n) + f.apply(fallback)).toList();
    }
}
EOS
emit "$root" app/Cache.php <<'EOS'
<?php

Cache::remember('config:one', 60, fn () => load());
EOS
emit "$root" db/note.sql <<'EOS'
-- 说明里出现 JOIN 或 INNER JOIN 不算代码
SELECT '-- JOIN' AS note, u.id
FROM user u
LEFT JOIN t_order o ON o.uid = u.id;
EOS
emit "$root" tests/app.test.js <<'EOS'
function testSum() {
    expect(sum([1, 2])).toBe(3);
}
EOS
emit "$root" app/logger.js <<'EOS'
function report() {
    console.error('请求失败');
}
EOS
emit "$root" styles/app.css <<'EOS'
.card {
  color: red;
}

.footer {
  color: blue;
}
EOS
check "构造函数、方法引用、SQL 注释、前端测试与控制台日志、合规缓存写法 → 代码规范" lint-diff.pl "$root" ""

emit "$root" app/CacheForever.php <<'EOS'
<?php

Cache::rememberForever('config:all', fn () => load());
Cache::remember('config:two', Duration::ofMinutes(5));
Cache::put('config:three', load('a', 'b'));
EOS
check "rememberForever、嵌套参数与引号逗号 → 代码规范" lint-diff.pl "$root" "VS06"

emit "$root" app/Fmt.php <<'EOS'
<?php

class Fmt
{
    public static function money(int $v): string
    {
        return self::pad($v);
    }

    private static function pad(int $v): string
    {
        return str_pad((string) $v, 4, '0', STR_PAD_LEFT);
    }
}
EOS
check "self:: 调用只在一处仍命中 VS07 → 代码规范" lint-diff.pl "$root" "VS06 VS07"

# Python 导入块中间插入 from-import 不算新增逻辑；只改台账轻量行不要求验收记录
git -C "$root" "${git_env[@]}" add -A
git -C "$root" "${git_env[@]}" commit -q -m mid
emit "$root" app/worker.py <<'EOS'
import os
from typing import Any


def run(value: Any) -> None:
    print(os.name, value)
EOS
git -C "$root" "${git_env[@]}" add -A
git -C "$root" "${git_env[@]}" commit -q -m py
perl -0pi -e 's/import os\n/import os\nfrom pathlib import Path\n/' "$root/app/worker.py"
perl -0pi -e 's/\n\.footer/\n.banner {\n  margin: 0;\n}\n\n.footer/' "$root/styles/app.css"
printf '| REQ-010 | 2026-12-17 | 功能优化 | 调整按钮文案 | 已完成 | | | | 轻量任务，静态检查通过 |\n' >> "$root/docs/requirements.md"
check "Python 导入插入、样式表中间插入与轻量台账行 → 代码规范" lint-diff.pl "$root" ""

# 只改 .gitignore 这类点文件不算代码改动，不要求需求或 Bug 记录
root="$(build good dotfile-only)"
git -C "$root" "${git_env[@]}" add -A
git -C "$root" "${git_env[@]}" commit -q -m good
printf '*.log\n' > "$root/.gitignore"
check "只改 .gitignore → 代码规范" lint-diff.pl "$root" ""

# 文档里行内代码包裹的链接示例不按真实链接检查
root="$(build good inline-link-doc)"
emit "$root" docs/guide.md <<'EOS'
# 编写示例

行内示例里的 `[需求记录](REQ-001-missing.md)` 不按链接检查。

真实链接：[需求台账](requirements.md)。
EOS
check "行内代码里的示例链接 → 文档结构" lint-docs.pl "$root" ""


# 项目既有布局与默认不同：.vibe-spec.conf 声明真实路径与关闭的冲突规则，两个脚本都应零发现
root="$work/legacy-cfg"
mkdir -p "$root"
emit "$root" .vibe-spec.conf <<'EOS'
# 旧版模板布局，项目约定优先
disable = VS01, VS02, VD02
root_docs = DOCUMENT_MAP.md
document_map = DOCUMENT_MAP.md
requirements_ledger = Requirements/LEDGER.md
requirements_dir = Requirements
decisions_ledger = Decisions/LEDGER.md
decisions_dir = Decisions
bugs_ledger = docs/BUG_TRACKER.md
progress_ledger = docs/PROGRESS.md
EOS
emit "$root" DOCUMENT_MAP.md <<'EOS'
# 文档地图

| 职责 | 实际路径 | 更新触发条件 |
|---|---|---|
| 需求台账 | `Requirements/LEDGER.md` | 每个非 Bug 需求 |
| 产品设计 | `docs/PRD.md` | 产品行为变化 |
EOS
emit "$root" Requirements/LEDGER.md <<'EOS'
# 需求台账

| ID | 日期 | 分类 | 标题 | 状态 | 确认口径 / ADR | 进度文档 / 验收记录 | 归档位置 | 备注 |
|----|------|------|------|------|----------------|----------------------|----------|------|
| REQ-20261216-001 | 2026-12-16 | 功能需求 | 旧版需求 | 已完成 | 见 DEC-20261216-001 | Requirements/REQ-20261216-001.md | | |
EOS
emit "$root" Requirements/REQ-20261216-001.md <<'EOS'
# REQ-20261216-001：旧版需求

## 背景

旧版模板格式，不套用新模板章节。
EOS
emit "$root" Decisions/LEDGER.md <<'EOS'
# 决策台账

| ADR | 日期 | 标题 | 状态 | 关联需求 | 用户确认 | 备注 |
|-----|------|------|------|----------|----------|------|
| DEC-20261216-001 | 2026-12-16 | 旧版决策 | 已采用 | REQ-20261216-001 | 2026-12-16 | |
EOS
emit "$root" Decisions/DEC-20261216-001.md <<'EOS'
# DEC-20261216-001：旧版决策

## 背景

旧版模板格式，不套用新模板章节。
EOS
emit "$root" docs/PRD.md <<'EOS'
# 产品设计

旧版模板格式。
EOS
emit "$root" docs/BUG_TRACKER.md <<'EOS'
# Bug Tracker

| ID | 状态 | 问题 | 根因 / 发现 | 修复情况 | 验证 |
|----|------|------|-------------|----------|------|
EOS
emit "$root" docs/PROGRESS.md <<'EOS'
# 项目进度

旧版模板格式。
EOS
emit "$root" docs/UI_GUIDE.md <<'EOS'
# UI Guide

旧版模板格式。
EOS
emit "$root" src/app.js <<'EOS'
function sum(items) {
  return items.reduce((a, b) => a + b, 0);
}
EOS
git -C "$root" init -q
git -C "$root" "${git_env[@]}" add -A
git -C "$root" "${git_env[@]}" commit -q -m base
# 改动：沿用既有代码风格与测试风格，SQL 用项目既有内连接，文档登记在旧版台账
emit "$root" src/app.js <<'EOS'
function sum(items) {
  return items.reduce((a, b) => a + b, 0);
}

function count(items) {
  return items.length;
}
EOS
emit "$root" src/report.sql <<'EOS'
SELECT u.id
FROM user u
INNER JOIN t_order o ON o.uid = u.id;
EOS
emit "$root" tests/app.test.js <<'EOS'
function testSum() {
    expect(sum([1, 2])).toBe(3);
}
EOS
emit "$root" Decisions/DEC-20261217-001.md <<'EOS'
# DEC-20261217-001：报表查询

## 原因

需要订单报表。

## 决策与影响

沿用现有查询。

## 替代方案

无。

## 验证

本地查询通过。
EOS
printf '| REQ-20261217-001 | 2026-12-17 | 功能优化 | 调整汇总 | 已完成 | | | | 轻量任务 |\n' >> "$root/Requirements/LEDGER.md"
check "既有布局与约定经 .vibe-spec.conf 声明 → 代码规范" lint-diff.pl "$root" ""
check "既有布局与约定经 .vibe-spec.conf 声明 → 文档结构" lint-docs.pl "$root" ""

# 配置的路径真实生效：自定义目录里的需求记录完成缺验收记录命中 VS13，补验收记录后通过
root="$work/cfg-paths"
mkdir -p "$root"
emit "$root" .vibe-spec.conf <<'EOS'
requirements_ledger = Requirements/LEDGER.md
requirements_dir = Requirements
decisions_ledger = Decisions/LEDGER.md
decisions_dir = Decisions
audits_dir = Audits
architecture = Architecture/BASELINE.md
EOS
emit "$root" Requirements/LEDGER.md <<'EOS'
# 需求台账

| ID | 日期 | 分类 | 标题 | 状态 | 确认口径 / ADR | 进度文档 / 验收记录 | 归档位置 | 备注 |
|----|------|------|------|------|----------------|----------------------|----------|------|
EOS
emit "$root" Decisions/LEDGER.md <<'EOS'
# 决策台账

| ADR | 日期 | 标题 | 状态 | 关联需求 | 用户确认 | 备注 |
|-----|------|------|------|----------|----------|------|
EOS
emit "$root" Architecture/BASELINE.md <<'EOS'
# 架构基线
EOS
git -C "$root" init -q
git -C "$root" "${git_env[@]}" add -A
git -C "$root" "${git_env[@]}" commit -q -m base
emit "$root" Requirements/REQ-001-cross.md <<'EOS'
# REQ-001：跨模块改动

## 分类与状态

- 分类：功能需求
- 级别：跨模块
- 状态：已完成

## 已确认需求

- 包含：跨模块改动

## 验收与结果

- 验证结果：通过

### 行为验收矩阵

| 场景 | 前置条件 | 操作 | 预期结果 | 验证状态 |
|---|---|---|---|---|
| 主流程 | 用户存在 | 打开 | 正常 | 通过 |
EOS
emit "$root" Decisions/ADR-001-cross.md <<'EOS'
# ADR-001：跨模块改动

- 状态：已采用
- 日期：2026-12-17
- 关联需求：`REQ-001`

## 原因

需要跨模块改动。

## 决策与影响

沿用现有模块边界。

## 替代方案

无。

## 验证

通过本地验证。
EOS
printf '\n- 新增模块说明。\n' >> "$root/Architecture/BASELINE.md"
printf '| REQ-001 | 2026-12-17 | 功能需求 | 跨模块改动 | 已完成 | 见 ADR-001 | Requirements/REQ-001-cross.md | | |\n' >> "$root/Requirements/LEDGER.md"
printf '| ADR-001 | 2026-12-17 | 跨模块改动 | 已采用 | REQ-001 | 2026-12-17 | |\n' >> "$root/Decisions/LEDGER.md"
check "配置路径：跨模块需求缺验收记录 → 代码规范" lint-diff.pl "$root" "VS13"
check "配置路径：自定义目录文档结构 → 文档结构" lint-docs.pl "$root" ""
emit "$root" Audits/cross.md <<'EOS'
# 跨模块改动 验收记录

## 已验证

- 命令与真实结果：本地检查通过。

## 限制与未验证

- 无。

## 临时产物

无。
EOS
check "配置路径：补验收记录后通过 → 代码规范" lint-diff.pl "$root" ""
check "配置路径：验收记录结构 → 文档结构" lint-docs.pl "$root" ""
# 配置的架构基线路径真实生效：移走决策记录后，架构基线变更应命中 VS11
mv "$root/Decisions/ADR-001-cross.md" "$work/adr-cfg.bak"
check "配置路径：架构基线变更缺 ADR → 代码规范" lint-diff.pl "$root" "VS11"

# 项目已有完整 CLAUDE.md：经 root_docs 声明后保留原内容，未声明时仍按默认提示
root="$work/claude-md"
mkdir -p "$root"
emit "$root" CLAUDE.md <<'EOS'
# 项目规则

项目已有完整规则，不是一行指针。
EOS
printf 'root_docs = CLAUDE.md\n' > "$root/.vibe-spec.conf"
check "已有完整 CLAUDE.md 经 root_docs 声明 → 文档结构" lint-docs.pl "$root" ""
rm "$root/.vibe-spec.conf"
check "未声明的多行 CLAUDE.md → 文档结构" lint-docs.pl "$root" "VD01"

# 既有四位编号的需求记录不因 VD02 命名或 VD05 结构检查误报
root="$work/four-digit"
mkdir -p "$root/docs/requirements"
printf '# REQ-0001：四位编号\n\n## 背景\n\n项目沿用四位编号。\n' > "$root/docs/requirements/REQ-0001-four-digit.md"
check "四位编号的需求记录不误报 → 文档结构" lint-docs.pl "$root" ""

# 配置写错时显式报错，不静默忽略
root="$(build good cfg-error)"
printf 'unknown_key = 1\n' > "$root/.vibe-spec.conf"
rc=0
out="$(cd "$root" && perl "$repo_dir/.agents/skills/vibe-spec/scripts/lint-docs.pl" . 2>&1)" || rc=$?
((rc != 0)) || fail "未知配置项应报错退出"
printf '%s\n' "$out" | grep -q '未知配置项' || fail "未知配置项未给出提示"

echo "vibe-spec lint tests: PASS"
