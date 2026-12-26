package VibeSpec;
# 项目约定配置的唯一实现：lint-diff.pl 与 lint-docs.pl 共用，默认路径与解析规则只在这里维护。
use strict;
use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(load_conf config_keys default_value);

# 默认路径：与 docs/vibe-spec.conf.template、docs/onboarding.md 保持一致
my %DEFAULT = (
    document_map        => 'docs/document-map.md',
    requirements_ledger => 'docs/requirements.md',
    requirements_dir    => 'docs/requirements',
    decisions_ledger    => 'docs/decisions.md',
    decisions_dir       => 'docs/decisions',
    bugs_ledger         => 'docs/bugs.md',
    progress_ledger     => 'docs/progress.md',
    progress_dir        => 'docs/progress',
    audits_dir          => 'docs/audits',
    architecture        => 'docs/architecture.md',
);
my @LIST_KEYS = qw(disable root_docs);

sub config_keys {
    return (sort keys %DEFAULT), @LIST_KEYS;
}

sub default_value {
    return $DEFAULT{ $_[0] };
}

sub load_conf {
    my %conf = %DEFAULT;
    my %list = map { $_ => [] } @LIST_KEYS;
    if (-e '.vibe-spec.conf' || -l '.vibe-spec.conf') {
        die ".vibe-spec.conf: 需要普通文件\n" if -l '.vibe-spec.conf' || !-f '.vibe-spec.conf';
        open my $ch, '<:raw', '.vibe-spec.conf' or die ".vibe-spec.conf: $!\n";
        while (my $l = <$ch>) {
            $l =~ s/\r?\n\z//;
            $l =~ s/\s+#.*\z//;
            next if $l =~ /^\s*(?:#|\z)/;
            die ".vibe-spec.conf:$.: 应为 key = value\n" unless $l =~ /^\s*([a-z_]+)\s*=\s*(.*?)\s*$/;
            my ($k, $v) = ($1, $2);
            if (exists $list{$k}) {
                my @vals = grep { length } map { my $x = $_; $x =~ s/^\s+|\s+$//g; $x } split /,/, $v;
                $list{$k} = \@vals;
            } elsif (exists $conf{$k}) {
                $v =~ s/^["'`]//;
                $v =~ s/["'`]\z//;
                $v =~ s{^\./}{};
                $v =~ s{/+\z}{};
                die ".vibe-spec.conf:$.: 路径须为仓库内相对路径：$v\n" if $v eq '' || $v =~ m{^/} || $v =~ m{(?:^|/)\.\.(?:/|\z)};
                $conf{$k} = $v;
            } else {
                die ".vibe-spec.conf:$.: 未知配置项 $k\n";
            }
        }
        close $ch;
    }
    for my $r (@{ $list{disable} }) {
        die ".vibe-spec.conf: 未知规则 ID：$r\n" unless $r =~ /^(?:VS(?:0[1-9]|1[0-4])|VD0[1-8])$/;
    }
    return {
        conf      => \%conf,
        disable   => { map { $_ => 1 } @{ $list{disable} } },
        root_docs => { map { $_ => 1 } @{ $list{root_docs} } },
    };
}

1;
