use strict;
use warnings;

use File::Temp qw(tempdir);
use Test::More;

my $dir = tempdir(CLEANUP => 1);
my ($api, $gui, $js) = ("$dir/Nodes.pm", "$dir/index.html.tpl", "$dir/pve-ups.js");

my $api_orig = "package A;\nuse strict;\n1;\n\npackage B;\nsub x { 1 }\n\n1;\n";
my $gui_orig = <<'EOF';
<html>
    <script type="text/javascript" src="/proxmoxlib.js?ver=[% wtversion %]"></script>
    <script type="text/javascript" src="/pve2/js/pvemanagerlib.js?ver=[% version %]-[% manager_mtime %]"></script>
    <script type="text/javascript" src="/pve2/ext6/locale/locale-[% lang %].js?ver=7.0.0"></script>
</html>
EOF

sub put {
    my ($file, $text) = @_;
    open(my $fh, '>', $file) or die $!;
    print $fh $text;
    close($fh);
}

sub get {
    my ($file) = @_;
    open(my $fh, '<', $file) or die $!;
    local $/ = undef;
    return scalar(<$fh>);
}

sub run {
    my $out = qx($^X bin/pve-ups-patch @_ --no-reload --api-file $api --gui-file $gui --js-file $js 2>&1);
    return ($? >> 8, $out);
}

put($api, $api_orig);
put($gui, $gui_orig);
put($js, '// js');
use Digest::MD5 qw(md5_hex);
my $ver = substr(md5_hex('// js'), 0, 12);

my ($rc) = run('status');
is($rc, 1, 'status: not applied');

($rc) = run('apply');
is($rc, 0, 'apply succeeds');

my $api_patched = get($api);
like($api_patched, qr/sub x \{ 1 \}\n\n# BEGIN pve-ups.*# END pve-ups\n1;\n\z/s, 'API block is before the final 1;');

my $gui_patched = get($gui);
like(
    $gui_patched,
    qr{pvemanagerlib\.js[^\n]*\n    <script type="text/javascript" src="/pve2/js/pve-ups\.js\?ver=$ver"></script> <!-- pve-ups -->\n    <script [^\n]*locale-},
    'script tag follows pvemanagerlib.js with the same indentation',
);

($rc) = run('status');
is($rc, 0, 'status: applied');

($rc, my $out) = run('apply');
is(() = $out =~ /already applied/g, 2, 'apply is idempotent');
is(get($api), $api_patched, 'API file unchanged by second apply');
is(get($gui), $gui_patched, 'GUI file unchanged by second apply');

# a changed JS file gets a new cache-busting version, not a second tag
put($js, '// changed');
run('apply');
my $n = substr(md5_hex('// changed'), 0, 12);
like(get($gui), qr/pve-ups\.js\?ver=$n"/, 'version follows the JS file');
is(() = get($gui) =~ /pve-ups\.js/g, 1, 'still one script tag');

# blocks written by the earlier tool name are replaced, not duplicated
put($api, $api_patched =~ s/pve-ups-patch/pve-ups-apipatch/r);
run('apply');
is(get($api), $api_patched, 'old marker is replaced');

($rc) = run('remove');
is($rc, 0, 'remove succeeds');
is(get($api), $api_orig, 'remove restores the API file byte for byte');
is(get($gui), $gui_orig, 'remove restores the GUI file byte for byte');

# unexpected file contents are left alone, and one failure does not block the other
put($api, "package A;\nsub x { 1 }\n");
($rc, $out) = run('apply');
isnt($rc, 0, 'reports failure for a file without a module end');
is(get($api), "package A;\nsub x { 1 }\n", 'and leaves it untouched');
like(get($gui), qr/pve-ups\.js/, 'the GUI patch is still applied');

put($gui, "<html></html>\n");
($rc, $out) = run('apply');
isnt($rc, 0, 'reports failure for a template without the anchor');
is(get($gui), "<html></html>\n", 'and leaves it untouched');

done_testing();
