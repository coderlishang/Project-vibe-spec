#!/usr/bin/env perl
# vibe-spec 文档结构检查：核对文档布局、命名、编号、各类文档的必备章节与状态取值、链接与地图路径。
# 用法：scripts/lint-docs.pl [仓库根目录]，默认当前目录。
# 每条发现输出一行「规则ID<TAB>路径:行<TAB>说明」，有发现时退出码为 1。只读，不修改任何文件。
use strict;
use warnings;
use File::Find;
use Cwd qw(abs_path);
use File::Basename qw(dirname);
use lib dirname(abs_path(__FILE__));
use VibeSpec qw(load_conf default_value);

my $root = shift // '.';
chdir $root or die "chdir $root: $!\n";

# 项目约定配置：默认值与解析规则只维护在 VibeSpec.pm
my $cfg = load_conf();
my $conf = $cfg->{conf};
my %disabled = %{ $cfg->{disable} };
my %root_ok = %{ $cfg->{root_docs} };
my ($map, $req_ledger, $req_dir, $dec_ledger, $dec_dir, $bugs_ledger, $prog_ledger, $prog_dir, $audits_dir) =
    map { $conf->{$_} } qw(document_map requirements_ledger requirements_dir decisions_ledger decisions_dir bugs_ledger progress_ledger progress_dir audits_dir);
my %seen_root;
my $doc_root_re = join '|', map { quotemeta($_) } sort grep { !$seen_root{$_}++ } map { (split m{/}, $_)[0] } grep { m{/} }
    ($map, $req_ledger, $req_dir, $dec_ledger, $dec_dir, $bugs_ledger, $prog_ledger, $prog_dir, $audits_dir, $conf->{architecture});
$doc_root_re = '(?!)' if $doc_root_re eq '';

my (@out, @md);
sub flag { push @out, join("\t", @_) }
sub slurp { open my $h, '<:raw', $_[0] or return (); my @l = <$h>; close $h; @l }

find({ no_chdir => 1, wanted => sub {
    (my $p = $File::Find::name) =~ s{^\./}{};
    if ($p =~ m{(?:^|/)(?:\.git|node_modules|vendor|dist|build|target|\.idea|\.claude|\.workbuddy|\.vibe-spec-preserved|tests?/fixtures?)(?:/|$)}) {
        $File::Find::prune = 1;
        return;
    }
    push @md, $p if $p =~ /\.md$/ && -f $p && !-l $p;
} }, '.');
@md = sort @md;

# 各类记录的必备章节与状态取值
my %schema = (
    adr => {
        heads   => [[qr/^原因/], [qr/^决策/], [qr/替代/], [qr/^验证/]],
        status  => qr/^(?:待确认|提议|已采用|采用|实施中|已实施待验证|已完成|已取代|已否决|已取消)$/,
    },
    req => {
        heads   => [[qr/^分类与状态/], [qr/^已确认需求/], [qr/^验收与结果/], [qr/^行为验收矩阵/]],
        status  => qr/^(?:待澄清|待方案确认|已确认待排期|进行中|已阻塞|待验证|已完成|已取消)$/,
    },
    audit    => { heads => [[qr/^已验证/], [qr/^限制与未验证/], [qr/^临时产物/]] },
    feature  => { heads => [[qr/^阶段计划/], [qr/^进度日志/]] },
    progress => { heads => [[qr/^总体状态/], [qr/^大任务台账/]] },
);

my (%id_line, %style);
# 台账只匹配三位编号，保留前导零并与四位编号区分。
my $adr_numbers = '';
for my $p (@md) {
    vec($adr_numbers, $1, 1) = 1 if $p =~ m{^\Q$dec_dir\E/(?:ADR-)?(\d{3})-};
    my @l = slurp $p;
    my ($name) = $p =~ m{([^/]+)\z};

    # VD01 根目录文档：只允许 README.md、AGENTS.md、Skill 入口、一行指针的 CLAUDE.md 和配置的 root_docs
    if ($p !~ m{/} && $name !~ /^(?:README|AGENTS|SKILL|LICENSE[\w.-]*)\.md$/i && !$root_ok{$name}) {
        if ($name eq 'CLAUDE.md') {
            my @body = grep { /\S/ } @l;
            flag('VD01', "$p:1", 'CLAUDE.md 只写一行 @AGENTS.md 指针；项目已有完整 CLAUDE.md 时写入 .vibe-spec.conf 的 root_docs') if @body != 1 || $body[0] !~ /^\s*\@AGENTS\.md\s*\z/;
        }
        else { flag('VD01', "$p:1", '根目录只放 README.md 和 AGENTS.md，其余文档进 docs/ 或写入 .vibe-spec.conf 的 root_docs') }
    }

    # VD02 docs/ 下的小写 kebab-case 命名
    if ($p =~ m{^docs/.+} && $name !~ /^(?:readme|[a-z0-9]+(?:[.-][a-z0-9]+)*)\.md$/
        && $name !~ /^(?:ADR|REQ|BUG)-(?:\d+|NNN)-[a-z0-9]+(?:-[a-z0-9]+)*\.md$/) {
        flag('VD02', "$p:1", '文档文件名用小写 kebab-case');
    }

    # VD03 编号重复；VD04 决策记录命名式样混用
    my ($kind, $no) = ('', 0);
    if ($p =~ m{^\Q$dec_dir\E/(?:ADR-(\d+)|(\d+))-[^/]+\.md$} && $name ne 'README.md') {
        ($kind, $no) = ('ADR', defined $1 ? $1 : $2);
        $style{ defined $1 ? 'adr' : 'bare' } = 1;
    }
    elsif ($p =~ m{^\Q$req_dir\E/REQ-(\d+)-[^/]+\.md$}) { ($kind, $no) = ('REQ', $1) }
    if ($kind) {
        my $key = "$kind-" . ($no + 0);
        flag('VD03', "$p:1", "$kind 编号重复：$key") if $id_line{$key};
        $id_line{$key} //= "$p:1";
    }

    # VD06 相对链接失效；围栏代码块与行内代码里的示例不算链接
    my $fence = '';
    for my $i (0 .. $#l) {
        my $t = $l[$i];
        if ($t =~ /^\s*(```|~~~)/) {
            my $m = $1;
            $fence = $fence eq '' ? $m : ($fence eq $m ? '' : $fence);
            next;
        }
        next if $fence ne '';
        $t =~ s/`[^`]*`//g;
        while ($t =~ /(?<!!)\[[^\]]*\]\(([^)\s]+)\)/g) {
            my $to = $1;
            next if $to =~ /^(?:https?:|mailto:|#)/;
            $to =~ s/#.*\z//;
            next if $to eq '';
            my $abs = $p =~ m{/} ? do { (my $d = $p) =~ s{/[^/]+\z}{}; "$d/$to" } : $to;
            flag('VD06', "$p:" . ($i + 1), "链接目标不存在：$to") unless -e $abs;
        }
    }

    # VD05 按文档类型核对必备章节与状态取值
    # 结构检查只覆盖新命名格式的记录，项目沿用的旧命名或自定义格式不强制套用模板章节
    my $type = $p =~ m{^\Q$dec_dir\E/(?:ADR-)?\d+-[^/]+\.md$} && $name ne 'README.md' ? 'adr'
        : $p =~ m{^\Q$req_dir\E/REQ-\d{3}-[^/]+\.md$} ? 'req'
        : $p =~ m{^\Q$audits_dir\E/[^/]+\.md$} ? 'audit'
        : $p =~ m{^\Q$prog_dir\E/[a-z0-9]+(?:-[a-z0-9]+)*\.md$} ? 'feature'
        : $p eq $prog_ledger && $prog_ledger eq default_value('progress_ledger') ? 'progress' : '';
    if ($type) {
        my @heads = map { my $h = $_; $h =~ s/^#{2,4}\s+//; $h =~ s/\s+\z//; $h } grep { /^#{2,4}\s/} @l;
        # 标准级需求按简版填写，不要求行为验收矩阵；跨模块与大任务仍要求
        my $level = '';
        if ($type eq 'req') {
            for my $t (@l[0 .. ($#l < 20 ? $#l : 20)]) {
                if ($t =~ /^\s*(?:[-*>]\s*)?级别\s*(?:：|:)\s*(\S+)\s*$/) { $level = $1; last }
            }
        }
        my $i = 0;
        for my $alt (@{ $schema{$type}{heads} }) {
            $i++;
            next if $type eq 'req' && $i == 4 && $level =~ /^标准/;
            flag('VD05', "$p:1", "缺少必备章节（第 $i 个）") unless grep { my $h = $_; grep { $h =~ $_ } @$alt } @heads;
        }
        if ($schema{$type}{status}) {
            my $v;
            for my $t (@l[0 .. ($#l < 15 ? $#l : 15)]) {
                if ($t =~ /^\s*(?:[-*>]\s*)?状态\s*(?:：|:)\s*(\S+)/) { $v = $1; last }
            }
            if (!defined $v) { flag('VD05', "$p:1", '开头缺少状态行') }
            else {
                $v =~ s/(?:。|；|;|，|,).*\z//;
                flag('VD05', "$p:1", "状态取值不在约定内：$v") unless $v =~ $schema{$type}{status};
            }
        }
    }
}
flag('VD04', "$dec_dir:0", '决策记录命名式样不一致：ADR-NNN-slug 与 NNN-slug 混用') if $style{adr} && $style{bare};

# 台账：编号不重复，决策台账每行有对应的记录文件，引用到的文档路径存在
for my $pair ([$req_ledger, 'REQ'], [$dec_ledger, 'ADR'], [$bugs_ledger, 'BUG']) {
    my ($led, $prefix) = @$pair;
    next unless -f $led;
    my @l = slurp $led;
    my %seen;
    for my $i (0 .. $#l) {
        next unless $l[$i] =~ /^\|/;
        my @cell = split /\|/, $l[$i], -1;
        (my $id = $cell[1] // '') =~ s/^\s+|\s+$//g;
        if ($id =~ /^\Q$prefix\E-(\d{3})$/) {
            my $no = $1;
            flag('VD03', "$led:" . ($i + 1), "台账编号重复：$id") if $seen{$no};
            $seen{$no} = 1;
            if ($prefix eq 'ADR' && !vec($adr_numbers, $no, 1)) {
                flag('VD08', "$led:" . ($i + 1), "台账记录没有对应文件：$id");
            }
        }
        for my $t ($l[$i] =~ m{(?<![\w/])((?:$doc_root_re)/[\w./-]+\.md)}g) {
            flag('VD08', "$led:" . ($i + 1), "台账引用的文档不存在：$t") unless -e $t;
        }
    }
}

# VD07 文档地图指向的路径必须存在（占位符除外）
if (-f $map) {
    my @l = slurp $map;
    for my $i (0 .. $#l) {
        next unless $l[$i] =~ /^\|/;
        for my $t ($l[$i] =~ /`([^`]+)`/g) {
            next if $t =~ /[<>*{}]|NNN|\.\.\./;
            next unless $t =~ m{/} || $t =~ /\.md\z/;
            next if $t =~ m{^(?:https?:|mailto:|#)};
            flag('VD07', "$map:" . ($i + 1), "文档地图指向的路径不存在：$t") unless -e $t;
        }
    }
}

my %seen_out;
my @shown = grep { !$disabled{ (split /\t/)[0] } && !$seen_out{$_}++ } sort @out;
print "$_\n" for @shown;
exit(@shown ? 1 : 0);
