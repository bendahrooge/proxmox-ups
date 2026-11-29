use strict;
use warnings;

use Test::More;

use PVE::UPS::USB;

my $out = <<'OUT';
Cannot load SNMP library (libnetsnmp.so.40) : file not found. SNMP search disabled.
[nutdev1]
	driver = "usbhid-ups"
	port = "auto"
	vendorid = "051D"
	productid = "0002"
	product = "Back-UPS ES 600M1 FW:928.a11 .D USB FW:a10"
	serial = "0B2451L03452  "
	vendor = "American Power Conversion"
	bus = "001"
	device = "002"
	###NOTMATCHED-YET###bcdDevice = "0090"
[nutdev2]
	driver = "nutdrv_qx"
	port = "auto"
	vendorid = "0665"
	productid = "5161"
	serial = ""
	bus = "003"
OUT

is_deeply(
    PVE::UPS::USB::parse_scan($out),
    [
        {
            driver => 'usbhid-ups',
            vendorid => '051D',
            productid => '0002',
            product => 'Back-UPS ES 600M1 FW:928.a11 .D USB FW:a10',
            serial => '0B2451L03452',
            vendor => 'American Power Conversion',
            bus => '001',
            device => '002',
        },
        { driver => 'nutdrv_qx', vendorid => '0665', productid => '5161', bus => '003' },
    ],
    'two devices, values trimmed, empty and unknown keys dropped',
);
is_deeply(PVE::UPS::USB::parse_scan("Cannot load XML library\n"), [], 'no devices');
is_deeply(PVE::UPS::USB::parse_scan(undef), [], 'no output');

done_testing();
