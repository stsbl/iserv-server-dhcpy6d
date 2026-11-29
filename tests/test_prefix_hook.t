use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);

sub read_file { open my $fh, '<', $_[0] or die $!; return do { local $/; <$fh> }; }
sub write_file { my ($file, $text) = @_; open my $fh, '>', $file or die $!; print {$fh} $text; close $fh; }
my $hook = 'usr/lib/dhcpcd/dhcpcd-hooks/69-iserv-dhcpy6d';
ok(-f $hook, 'configuration hook precedes upstream hook') or BAIL_OUT('missing hook');
ok(!-e 'usr/lib/dhcpcd/dhcpcd-hooks/70-dhcpy6d', 'upstream hook remains owned by dhcpy6d');
ok(!-d 'iconf/usr/lib', 'IConf does not generate files under /usr/lib');
my $dir = tempdir(CLEANUP => 1);
make_path("$dir/bin");
my $ours = read_file($hook);
# Unmodified debian/70-dhcpy6d from dhcpy6d 1.7.0-1+stsblnmu7.
my $upstream = read_file('tests/fixtures/70-dhcpy6d');
for ($ours, $upstream) {
    s{/etc/default/dhcpy6d}{$dir/defaults}g;
    s{/etc/dhcpy6d.conf}{$dir/config}g;
    s{/var/lib/dhcpy6d/environment-prefix}{$dir/environment-prefix}g;
}
write_file("$dir/ours", $ours);
write_file("$dir/upstream", $upstream);
write_file("$dir/run", ". '$dir/ours'\n. '$dir/upstream'\n");
write_file("$dir/bin/iconf", <<'SH');
#!/bin/sh
printf 'generate %s\n' "$2" >> "$TEST_DIR/log"
[ "${FAIL_CONFIG:-0}" = 0 ] || exit 1
case "$2" in
    */defaults) printf 'ENABLE_DYNAMIC_PREFIX_FROM_DHCPCD=yes\n' > "$2" ;;
    */config) printf 'new configuration\n' > "$2" ;;
esac
SH
write_file("$dir/bin/systemctl", <<'SH');
#!/bin/sh
[ "$(cat "$TEST_DIR/config")" = 'new configuration' ] || exit 1
grep -q '^PREFIX_VAL=2001:0db8:1234:56$' "$TEST_DIR/environment-prefix" || exit 1
printf 'restart with new config and prefix\n' >> "$TEST_DIR/log"
SH
write_file("$dir/bin/install", '#!/bin/sh' . "\n" . 'while [ "$#" -gt 2 ]; do shift; done' . "\n" . 'cp "$1" "$2"' . "\n");
chmod 0755, glob "$dir/bin/*";
local $ENV{PATH} = "$dir/bin:$ENV{PATH}";
local $ENV{TEST_DIR} = $dir;
local $ENV{interface} = 'wan0';
local $ENV{new_dhcp6_ia_pd1_prefix1} = '2001:db8:1234:5600::';
local $ENV{new_dhcp6_ia_pd1_prefix1_length} = 56;
for my $reason (qw(BOUND6 RENEW6 REBIND6)) {
    local $ENV{reason} = $reason;
    write_file("$dir/config", "old configuration\n");
    write_file("$dir/defaults", "ENABLE_DYNAMIC_PREFIX_FROM_DHCPCD=no\n");
    unlink "$dir/environment-prefix", "$dir/log";
    is(system('/bin/sh', "$dir/run"), 0, "$reason: hooks complete");
    is(read_file("$dir/log"), "generate $dir/defaults\ngenerate $dir/config\nrestart with new config and prefix\n", "$reason: synchronous generation precedes upstream restart");
}
{
    local $ENV{reason} = 'NOCARRIER';
    unlink "$dir/log";
    is(system('/bin/sh', "$dir/run"), 0, 'unhandled event completes');
    ok(!-e "$dir/log", 'unhandled event does not regenerate or restart');
}
{
    local $ENV{reason} = 'BOUND6';
    unlink "$dir/config", "$dir/log";
    is(system('/bin/sh', "$dir/ours"), 0, 'unconfigured service is skipped');
    ok(!-e "$dir/log", 'disabled configuration is not recreated');
}
{
    local $ENV{reason} = 'BOUND6';
    local $ENV{FAIL_CONFIG} = 1;
    write_file("$dir/config", "old configuration\n");
    unlink "$dir/log";
    isnt(system('/bin/sh', "$dir/ours"), 0, 'generation failure is reported');
    is(read_file("$dir/config"), "old configuration\n", 'failed generation retains configuration');
}
done_testing;
