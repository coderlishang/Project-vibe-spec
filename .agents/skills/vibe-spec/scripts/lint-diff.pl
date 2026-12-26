#!/usr/bin/env perl
# vibe-spec 代码规范检查：对当前仓库相对 <base> 的改动做机械检查。
# 用法：scripts/lint-diff.pl [base]；base 默认 HEAD，覆盖已暂存、未暂存的改动和未跟踪文件。
# 每条发现输出一行「规则ID<TAB>路径:行<TAB>说明」，有发现时退出码为 1。只读，不修改任何文件。
use strict;
use warnings;
use Cwd qw(abs_path);
use File::Basename qw(dirname);
use lib dirname(abs_path(__FILE__));
use VibeSpec qw(load_conf);

my $base = shift // 'HEAD';

sub git_lines {
    open my $h, '-|', @_ or die "git: $!\n";
    my @l = <$h>;
    close $h or die "Git 命令失败：@_\n";
    s/\r?\n\z// for @l;
    @l;
}

my @top = git_lines('git', 'rev-parse', '--show-toplevel');
die "not a git repository\n" unless @top && -d $top[0];
chdir $top[0] or die "chdir $top[0]: $!\n";
die "无效的基线参数\n" if @ARGV || $base =~ /^-/;
# 首次提交前 HEAD 不存在，按空树检查已暂存和新增文件。
open my $rev, '-|', 'git', 'rev-parse', '--verify', '--quiet', "$base^{commit}" or die "git: $!\n";
my $commit = <$rev>;
if (close $rev && defined $commit) {
    $commit =~ s/\r?\n\z//;
    $base = $commit;
} elsif ($base eq 'HEAD' && git_lines('git', 'symbolic-ref', '-q', 'HEAD')) {
    ($base) = git_lines('git', 'hash-object', '-t', 'tree', '/dev/null');
} else {
    die "unknown revision: $base\n";
}

# 项目约定配置：默认值与解析规则只维护在 VibeSpec.pm
my $cfg = load_conf();
my $conf = $cfg->{conf};
my %disabled = %{ $cfg->{disable} };
my ($req_ledger, $req_dir, $dec_ledger, $dec_dir, $bugs_ledger, $prog_ledger, $prog_dir, $audits_dir, $arch) =
    map { $conf->{$_} } qw(requirements_ledger requirements_dir decisions_ledger decisions_dir bugs_ledger progress_ledger progress_dir audits_dir architecture);

# 取出调用实参：$p 指向左括号，按顶层逗号切分
sub args_after {
    my ($s, $p) = @_;
    my ($d, $q, $cur, @a) = (0, '', '');
    for (my $i = $p; $i < length $s; $i++) {
        my $c = substr($s, $i, 1);
        if ($q ne '') { $cur .= $c; $q = '' if $c eq $q; next }
        if ($c eq '"' || $c eq "'") { $q = $c; $cur .= $c; next }
        if    ($c eq '(') { $d++ }
        elsif ($c eq ')') { $d--; if ($d == 0) { push @a, $cur; last } }
        elsif ($c eq ',' && $d == 1) { push @a, $cur; $cur = ''; next }
        $cur .= $c;
    }
    return grep { /\S/ } @a;
}

# 插入点之后只剩这类收尾行时，视为加在了类或块的末尾
sub tail_line {
    my $l = shift // '';
    $l =~ s/\r?\n\z//;
    return $l =~ m{^\s*$}
        || $l =~ m{^\s*[\}\)\]>]+[;,)]*\s*(?://.*)?$}
        || $l =~ m{^\s*</[^>]+>\s*;?\s*$}
        || $l =~ m{^\s*(?:end\b|endif|endfunc|endclass|endsub|next\b)}
        || $l =~ m{^\s*(?://|#|\*|/\*|<!--)};
}

# 行尾注释：引号外的 //、# 或 SQL 的 -- 之后的部分；shebang 和 Perl 的 // 定义或运算符不算注释
sub split_cmt {
    my ($t, $hash, $perl, $sql) = @_;
    return ($t, undef) if $t =~ /^#!/;
    return ($t, undef) unless index($t, '//') >= 0 || ($hash && index($t, '#') >= 0) || ($sql && index($t, '--') >= 0);
    my $q = '';
    for (my $i = 0; $i < length $t; $i++) {
        my $c = substr($t, $i, 1);
        if ($q ne '') { $q = '' if $c eq $q; next }
        if ($c eq '"' || $c eq "'") { $q = $c; next }
        if ($sql && substr($t, $i, 2) eq '--') {
            return (substr($t, 0, $i), substr($t, $i + 2));
        }
        if (substr($t, $i, 2) eq '//') {
            my $prev = substr($t, 0, $i) =~ /([^\s])\s*\z/ ? $1 : '';
            my $next = substr($t, $i + 2, 1) // '';
            return (substr($t, 0, $i), substr($t, $i + 2))
                unless $perl && $prev =~ /[\w)\]}'"`]/ && $next =~ /^[\s)]/;
            $i++;
            next;
        }
        return (substr($t, 0, $i), substr($t, $i + 1)) if $hash && $c eq '#' && ($i == 0 || substr($t, $i - 1, 1) =~ /\s/);
    }
    ($t, undef);
}

my $cjk = qr/\xE3\x80[\x80-\xBF]|\xE4[\x80-\xBF][\x80-\xBF]|[\xE5-\xE9][\x80-\xBF][\x80-\xBF]/;

# 收集改动：已跟踪文件取新增行和 hunk 位置，未跟踪文件整份视为新增
my (%add, %hunk, %seen, %changed, @files);
# 夹具与夹具生成脚本（tests/lint-test.sh、tests/property-test.sh）里的违规是测试数据，不检查
my $is_fixture = qr{(?:^|/)(?:fixtures?|__fixtures__|__mocks__|snapshots?)/|(?:^|/)tests/(?:lint|property)-test\.sh$};
sub track { push @files, $_[0] unless $seen{$_[0]}++; $changed{$_[0]} = 1 unless $_[0] =~ $is_fixture }

# 文件名只取自 NUL 分隔的统计区，按同一条命令的补丁顺序配对。
my @diff = ('git', 'diff', '--no-ext-diff', '--no-textconv', '--no-renames', '--no-color', '--numstat', '-z');
my (%stat, %statw, @paths);
for my $ignore_space (0, 1) {
    last if $ignore_space && !%stat;
    open my $dh, '-|', @diff, ($ignore_space ? '-w' : ('-U0', '-p')), $base, '--' or die "git diff: $!\n";
    {
        local $/ = "\0";
        while (my $row = <$dh>) {
            chomp $row;
            last if $row eq '';
            my ($a, $d, $path) = split /\t/, $row, 3;
            die "无法解析 Git 文件统计\n" unless defined $path;
            if ($ignore_space) {
                $statw{$path} = $a + $d if $a ne '-';
            } else {
                push @paths, $path;
                track($path);
                $stat{$path} = $a + $d if $a ne '-';
            }
        }
    }
    my ($f, $n);
    while (my $l = <$dh>) {
        $l =~ s/\r?\n\z//;
        if ($l =~ /^diff --git /) {
            $f = shift @paths;
            die "Git 补丁与文件列表不一致\n" unless defined $f;
            # 夹具保留文件统计，无需保存不会参与规则检查的补丁内容。
            undef $f if $f =~ $is_fixture;
            undef $n;
            next;
        }
        next unless defined $f;
        if ($l =~ /^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/) {
            $n = $3 - 1;
            push @{ $hunk{$f} }, [$1, defined $2 ? $2 : 1, $3];
            next;
        }
        next unless defined $n && $l =~ /^\+/;
        $n++;
        $add{$f}{$n} = substr($l, 1);
    }
    close $dh or die "git diff 失败\n";
    die "Git 补丁不完整\n" if @paths;
}


open my $uh, '-|', 'git', '-c', 'core.quotepath=false', 'ls-files', '--others', '--exclude-standard', '-z' or die "git ls-files: $!\n";
{
    local $/ = "\0";
    while (my $u = <$uh>) {
        chomp $u;
        next if -l $u || !-f $u || $u =~ $is_fixture;
        track($u);
        # 未跟踪文件整份检查，无需为每行构建补丁和行号表。
        $add{$u} = undef;
    }
}
close $uh or die "git ls-files 失败\n";

my @out;
sub flag { push @out, join("\t", @_) }
my $has_audit = grep { -f $_ && !-l $_ && m{^\Q$audits_dir\E/[^/]+\.md$} } keys %changed;

my $import_like = qr{^\s*(?:import\b|from\s+[\w.]+\s+import\b|use\s|package\s|require\(|from\s+.+\s+require\b|#?include\b|using\b|const\s+\w+\s*=\s*require\()};
my @log_heads = (
    qr/(?:\\?[A-Za-z_]*Log|\\?[A-Za-z_]*Logger)::(?:error|warning|warn|info|debug|notice|critical|alert|emergency)\s*\(/,
    qr/\$[A-Za-z_]*(?:log|Log)[A-Za-z_]*->(?:error|warning|warn|info|debug|notice)\s*\(/,
    qr/(?<![A-Za-z0-9_])(?:log|logger|LOGGER|Log)[A-Za-z0-9_]*(?:::|->|\.)\s*(?:error|warn|warning|info|debug)\s*\(/,
);

for my $f (@files) {
    next if $f =~ $is_fixture || !exists $add{$f} || -l $f || !-f $f;
    my (@content, %req_file);
    my $indexed = 0;
    open my $fh, '<:raw', $f or die "$f: $!\n";
    my $whole = !defined $add{$f};
    next if $whole && -B $fh;
    @content = <$fh>;
    close $fh;
    # 逐行推算行首是否处在块注释内
    my @blk;
    my $in_block = sub {
        my $ln = shift;
        for (my $i = @blk; $i < $ln; $i++) {
            my $st = $i ? $blk[ $i - 1 ] : 0;
            my $l = $content[$i] // '';
            my $q = '';
            for (my $j = 0; $j < length $l; $j++) {
                my $c = substr($l, $j, 1);
                if ($q ne '') { $q = '' if $c eq $q; next }
                if ($c eq '"' || $c eq "'") { $q = $c; next }
                if ($st) { $st = 0 if substr($l, $j, 2) eq '*/' }
                elsif (substr($l, $j, 2) eq '/*') { $st = 1; $j++ }
            }
            $blk[$i] = $st;
        }
        $blk[ $ln - 1 ];
    };
    my @lines = $whole ? () : sort { $a <=> $b } keys %{ $add{$f} };
    my $count = $whole ? scalar @content : scalar @lines;
    next unless $count;

    my $is_doc  = $f =~ /\.(?:md|md\.template|txt|rst)$/i;
    my $is_test = $f =~ m{(?:^|/)(?:tests?|specs?|__tests__)(?:/|$)}i
        || $f =~ /\.(?:test|spec)\.[cm]?[jt]sx?$/i
        || $f =~ m{/(?:[^/]*)(?:Test|Tests|IT|Spec|TestCase)\.(?:java|kt|groovy|php|scala|cs)$}
        || $f =~ m{(?:^|/)test_[^/]*\.py$};
    # VS02 只针对 JVM 测试类（临时数据表规则来自后端测试约定）；VS09 只针对编程语言源文件
    my $jvm_test = $f =~ /\.(?:java|kt|groovy|scala)$/i
        && ($f =~ m{(?:^|/)(?:tests?|specs?)(?:/|$)}i || $f =~ m{(?:^|/)[^/]*(?:Test|Tests|IT|Spec|TestCase)\.});
    my $is_src = $f =~ /\.(?:java|kt|kts|groovy|scala|cs|php|py|rb|js|jsx|ts|tsx|mjs|cjs|go|rs|swift|c|h|cc|cpp|cxx|hpp|m|mm|dart|lua|vue|svelte)$/i;
    my $is_sql = $f =~ /\.(?:sql|ddl)$/i || $f =~ m{(?i:(?:mapper|mybatis|sqlmap|dao)[^/]*\.xml$)};
    my $perl = $f =~ /\.(?:pl|pm|t|raku|pod)$/i;
    my $hash = $f =~ /\.(?:py|rb|sh|bash|zsh|ya?ml|tf|pl|r|coffee|ps1|properties|ini|toml|cfg|conf)$/i
        || $f =~ m{(?:^|/)(?:Dockerfile|Makefile|Rakefile|Gemfile|CMakeLists\.txt|\.gitignore|\.env\.example)$};

    my ($enclosing, $scanned) = ('', 0);
    my (%calls, @methods);
    for my $i (0 .. $count - 1) {
        my $n = $whole ? $i + 1 : $lines[$i];
        my $t = $whole ? $content[$n - 1] : $add{$f}{$n};
        $t =~ s/\r?\n\z// if $whole;
        next if $t =~ /\0/ || length $t > 2000;
        my ($code, $cmt) = split_cmt($t, $hash, $perl, $is_sql);
        my $line_cmt;
        # 行首 * 只有处在 /* */ 块注释内才是注释，通配符、乘法不算
        my $star = $t =~ m{^\s*\*(?!/)} && $in_block->($n);
        if ($star || $t =~ m{^\s*(?://|/\*+|<!--)(.*)$} || ($hash && $t =~ m{^\s*#(?![!=])\s?(.*)$})
            || ($is_sql && $t =~ m{^\s*--\s?(.*)$})) {
            $line_cmt = $star ? do { (my $x = $t) =~ s/^\s*\*+//; $x } : $1;
            $code = '';
        }

        # VS01 内连接：未标明类型的 JOIN 视为内连接；字符串字面量里的词不算 SQL；跨行 LEFT JOIN 看上一行行尾
        my $sqlcode = $code;
        $sqlcode =~ s/'(?:[^'\\]|\\.|'')*'//g;
        $sqlcode =~ s/"(?:[^"\\]|\\.)*"//g;
        if (!$is_doc && $sqlcode =~ /\bjoin\b/i) {
            my $pre = $n > 1 && $content[ $n - 2 ] ? $content[ $n - 2 ] : '';
            $pre =~ s/\s+\z//;
            while ($sqlcode =~ /\bjoin\b/ig) {
                my $before = substr($sqlcode, 0, $-[0]);
                $before = $pre if $before =~ /^\s*$/;
                next if $before =~ /\b(?:left|right|full|cross|outer)\s*\z/i;
                next unless $is_sql || $before =~ /\binner\s*\z/i || $sqlcode =~ /\b(?:select|from|where|on)\b/i;
                flag('VS01', "$f:$n", '不能用内连接，要用左连接');
                last;
            }
        }

        # VS02 测试类断言，包括用 throw 手写的断言式检查
        if ($jvm_test && $code =~ /(?:\bassert(?:s?[A-Z]\w*|Equals?|True|False|Null|Not\w+|That)?\s*\(|->assert\w*\s*\(|->expect\w*\s*\(|\bAssertions?\s*[.:]{1,2}\s*\w+|\bexpect\w*\s*\(|\bassert\s+[^=]|\bAssert\s*\.\s*\w+\s*\(|\bthrow\s+new\s+(?:AssertionError|IllegalStateException|RuntimeException)\s*\()/) {
            flag('VS02', "$f:$n", '测试类不能用断言，要用临时数据表做真实模拟验证');
        }

        # VS03 日志消息格式：类名 + 方法名 + 具体信息
        if (!$is_doc) {
            for my $re (@log_heads) {
                next unless $code =~ $re;
                my $rest = substr($code, $+[0]);
                if ($rest =~ /^\s*(['"])(.*?)\1/) {
                    my $msg = $2;
                    flag('VS03', "$f:$n", '日志消息须为「类名 + 方法名 + 具体信息」')
                        unless $msg =~ /^\s*[A-Z][A-Za-z0-9_\\\\]*\s+[A-Za-z_][A-Za-z0-9_]*\s+\S/;
                }
                last;
            }
        }

        # VS04 非中文注释；VS05 复述代码的废话注释
        if (!$is_doc) {
            my @cmts = defined $line_cmt ? ($line_cmt) : (defined $cmt ? ($cmt) : ());
            for my $c (@cmts) {
                next if $c =~ $cjk || $c !~ /[A-Za-z]{2,}\s+[A-Za-z]{2,}/;
                (my $s = $c) =~ s/^\s*[-*#\/>!\s]+//;
                next if $s =~ /^(?:@|noqa\b|eslint|prettier|istanbul|coverage|phpstan|psalm|phpcs|checkstyle|noinspection|SPDX|https?:|region\b|endregion\b|type:|-\*-|frozen_string_literal|encoding:|coding:)/i;
                next if $c =~ /copyright|licen[cs]e|all rights reserved/i;
                (my $bare = $s) =~ s/\@\w+//g;
                flag('VS04', "$f:$n", '注释用中文') if $bare =~ /[A-Za-z]{2,}\s+[A-Za-z]{2,}/;
            }
            if (defined $line_cmt) {
                (my $ident = $line_cmt) =~ s{^[\s/*<!\-#]+}{};
                $ident =~ s{[\s/*]+$}{};
                if ($ident =~ m{^[A-Za-z_][A-Za-z0-9_]*$}) {
                    for (my $k = $n; $k < $n + 5 && $k < @content; $k++) {
                        my $nx = $content[$k];
                        next if $nx =~ m{^\s*(?://|\*|/\*|\z)};
                        flag('VS05', "$f:$n", '复述代码的废话注释') if $nx =~ /\b\Q$ident\E\b/;
                        last;
                    }
                }
            }
        }

        # VS06 Redis key 无过期时间
        if (!$is_doc) {
            while ($code =~ /((?:\b[A-Za-z_]*[Rr]edis[A-Za-z_]*\s*(?:::|->|\.)|\b[A-Za-z_]*[Cc]ache[A-Za-z_]*\s*(?:::|->)|opsForValue\(\)\s*(?:->|\.))\s*)(set|put|add|setIfAbsent|rememberForever|remember|forever|getAndSet|increment|incr)\s*\(/g) {
                my $meth = $2;
                my @args = args_after($code, pos($code) - 1);
                my $bad = ($meth eq 'remember' ? @args < 3 : $meth =~ /^(?:forever|rememberForever|increment|incr)$/ ? 1 : @args <= 2 ? 1 : 0);
                flag('VS06', "$f:$n", 'Redis key 必须带过期时间，禁止永久') if $bad;
                last if $bad;
            }
        }

        # VS07 只在一处调用的私有方法
        if (!$is_doc && !$is_test && $code !~ /;\s*$/) {
            my $name;
            if ($code =~ /\bprivate\s+(?:static\s+)?function\s+(\w+)\s*\(/) { $name = $1 }
            elsif ($code =~ /\bprivate\s+(?:static\s+)?(?:final\s+)?(?:[\w<>?,.\[\]]+\s+)+(\w+)\s*\(/) { $name = $1 }
            elsif ($code =~ /^\s*private\s+(?:static\s+)?(?:async\s+)?(?:get\s+|set\s+)?(\w+)\s*\(/) { $name = $1 }
            my $annotated = 0;
            if (defined $name) {
                # 构造函数不是可抽取的方法：TS 的 constructor 与和所在类同名、无返回类型的声明
                while ($scanned < $n - 1) {
                    $enclosing = $1 if $content[$scanned++] =~ /\b(?:class|interface|enum|record|struct)\s+([A-Za-z_]\w*)/;
                }
                undef $name if $name eq 'constructor' || ($enclosing ne '' && $name eq $enclosing);
            }
            if (defined $name) {
                for (my $k = $n - 1; $k >= 1 && $n - $k <= 4; $k++) {
                    my $pl = $content[ $k - 1 ];
                    next if $pl =~ m{^\s*(?:\z|//|/\*|\*)};
                    $annotated = $pl =~ /^\s*\@/;
                    last;
                }
                if (!$annotated && $name !~ /^(?:__\w+|setUp|tearDown|setUpBeforeClass|tearDownAfterClass|serialize|unserialize)$/) {
                    push @methods, $n, $name;
                    $calls{$name} = 0;
                }
            }
        }

        # VS08 AI 痕迹与调试残留
        if (!$is_doc) {
            flag('VS08', "$f:$n", '装饰性分隔注释')
                if $t =~ m{^\s*(?://|#|/\*+|\*)\s*[-=\xE2\x94\x80=_~*]{2,}[-=\xE2\x94\x80=_~\s]*$};
            flag('VS08', "$f:$n", '代码中有表情符号') if $t =~ /\xF0\x9F[\x80-\xBF][\x80-\xBF]/;
            if (defined $line_cmt && $line_cmt =~ /^\s*(?:\$\w+\s*(?:=|\+=|->)|return\b|if\s*\(|foreach\s*\(|for\s*\(|echo\b|console\.|Log::|[\w\$\->:]+\s*\([^;]*\)\s*;?\s*$)/ && $line_cmt =~ /[;()]|->|=/) {
                flag('VS08', "$f:$n", '注释掉的代码');
            }
            if (!$is_test && $code =~ /(?:\bSystem\.out\.print|var_dump\s*\(|print_r\s*\(|\bdd\s*\(|console\.log\s*\(|dump\s*\()/) {
                flag('VS08', "$f:$n", '调试输出');
            }
            flag('VS08', "$f:$n", '遗留 TODO/FIXME') if grep { /\b(?:TO[D]O|FIX[M]E)\b/ } grep { defined } ($line_cmt, $cmt);
        }

        # VS13 跨模块/大任务需求标记完成却没有验收记录；标准需求只在记录里写结果，产品、架构、ADR 等普通文档不强制
        if ($is_doc && !$has_audit && $t =~ /状态(?:：|:)\s*已完成|\|\s*已完成\s*(?:\||\s*$)/) {
            my $standard = 0;
            if ($f =~ m{^\Q$req_dir\E/REQ-\d{3}-[^/]+\.md$}) {
                my $level = '';
                for my $l (@content[0 .. ($#content < 20 ? $#content : 20)]) {
                    if ($l =~ /^\s*(?:[-*>]\s*)?级别\s*(?:：|:)\s*(\S+)\s*$/) { $level = $1; last }
                }
                $standard = 1 if $level =~ /^标准/;
            }
            elsif ($f eq $req_ledger) {
                my @cell = split /\|/, $t, -1;
                my $id = $cell[1] // '';
                $id =~ s/^\s+|\s+$//g;
                if ($id =~ /^REQ-\d{3}$/) {
                    # 只在台账首次需要匹配时遍历，重复编号沿用原先的首个文件。
                    if (!$indexed && -d $req_dir) {
                        opendir my $dir, $req_dir or die "$req_dir: $!\n";
                        while (defined(my $entry = readdir $dir)) {
                            next unless $entry =~ /^(REQ-\d{3})-.+\.md\z/;
                            $req_file{$1} = $entry unless exists $req_file{$1};
                        }
                        closedir $dir;
                        $indexed = 1;
                    }
                    $standard = 1 unless exists $req_file{$id};
                    if (exists $req_file{$id}) {
                        my $rf = "$req_dir/$req_file{$id}";
                        my $rl = '';
                        if (open my $rh, '<:raw', $rf) { local $/; $rl = <$rh> // ''; close $rh }
                        $standard = 1 if $rl =~ /^\s*(?:[-*>]\s*)?级别\s*(?:：|:)\s*标准\s*$/m;
                    }
                }
                else { $standard = 1 }
            }
            else { $standard = 1 }
            flag('VS13', "$f:$n", '标记完成时同一改动里要有验收记录（audits 目录）') unless $standard;
        }

        # VS14 疑似密钥
        if (!$is_doc && $f !~ /\.(?:example|template|lock)$/ && $t =~ /(AKIA[0-9A-Z]{16}|-----BEGIN [A-Z ]*PRIVATE KEY-----|(?i:\b(?:password|passwd|secret|api[_-]?key|access[_-]?token|private[_-]?key)\s*[:=]\s*["'][^"'\s]{8,}["']))/) {
            flag('VS14', "$f:$n", '疑似密钥或口令，不得写入代码');
        }
    }

    # VS07 只统计候选名称。重载共享引用次数，但逐声明报告。
    if (%calls) {
        for (@content) {
            my $l = $_;
            while ($l =~ /(?<![\w\$])(\w+)\s*\(/g) { ++$calls{$1} if exists $calls{$1} }
            # self::m(...) 已计入直接调用。
            while ($l =~ /::(\w+)(?![\w(])/g) { ++$calls{$1} if exists $calls{$1} }
        }
        while (@methods) {
            my $cnt = $calls{pop @methods};
            my $n = pop @methods;
            flag('VS07', "$f:$n", '私有方法未被调用') if $cnt <= 1;
            flag('VS07', "$f:$n", '只在一个位置调用，不抽成单独的方法') if $cnt == 2;
        }
    }

    # VS09 纯新增代码插在既有内容中间；声明行与类/块末尾（其后只剩收尾行）除外
    if ($is_src && !$whole) {
        my $last_code;
        for my $hunk (@{ $hunk{$f} }) {
            my ($os, $ol, $ns) = @$hunk;
            next unless $ol == 0 && $os > 0;
            my $k = $ns;
            $k++ while exists $add{$f}{$k} && $add{$f}{$k} =~ $import_like;
            next unless exists $add{$f}{$k};

            # 旧文件只读一次，所有插入点共用最后一个非收尾行的位置。
            unless (defined $last_code) {
                my @old = git_lines('git', 'show', "$base:$f");
                pop @old while @old && tail_line($old[-1]);
                $last_code = scalar @old;
            }
            flag('VS09', "$f:$ns", '新增代码放在类或文件的末尾') if $os < $last_code;
        }
    }
    delete $add{$f};
}

# 文件级检查
my @changed = keys %changed;
my $has = sub { grep { /$_[0]/ } @changed };
my @records = grep { -f $_ && !-l $_ } @changed;
my $record_re = join '|', map { quotemeta($_) . (m{/$} ? '[^/]+\.md\z' : '\z') }
    ($req_ledger, "$req_dir/", $dec_ledger, "$dec_dir/", $bugs_ledger, "$audits_dir/", $prog_ledger, "$prog_dir/");
if (($has->(qr{(?:^|/)(?:migrations?|db[/\\]migrate|flyway|liquibase)/}) || $has->(qr{\.sql$})
    || $has->(qr{(?:^|/)(?:pom\.xml|package\.json|composer\.json|build\.gradle(?:\.kts)?|go\.mod|Cargo\.toml|Gemfile)$})
    || $has->(qr{^\Q$arch\E$})) && !(grep { m{^\Q$dec_dir\E/(?:ADR-|DEC-)?\d+-[^/]*\.md$} } @records)) {
    flag('VS11', "$dec_dir:0", '迁移、依赖或架构基线有变更，同一改动里没有 ADR');
}
if ((grep { !/\.(?:md|md\.template|txt|json|ya?ml|lock)$/ && !m{^docs/} && !m{(?:^|/)\.[^/]+$} } @changed)
    && !(grep { /^(?:$record_re)/ } @records)
    # 只有缺少记录时才查询台账，排除 Git 忽略的本地记录。
    && git_lines('git', '--literal-pathspecs', 'ls-files', '--cached', '--others', '--exclude-standard', '--', $req_ledger, $bugs_ledger)) {
    flag('VS12', 'docs:0', '改动了代码，同一改动里没有需求、Bug 或决策记录');
}
flag('VS10', "$_:0", '仅空白字符变化') for grep { $stat{$_} && !($statw{$_} // 0) } sort keys %stat;

my %seen_out;
my @shown = grep { !$disabled{ (split /\t/)[0] } && !$seen_out{$_}++ } sort @out;
print "$_\n" for @shown;
exit(@shown ? 1 : 0);
