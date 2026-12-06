PACKAGE=pve-ups

DESTDIR=
PERLDIR=$(DESTDIR)/usr/share/perl5
SBINDIR=$(DESTDIR)/usr/sbin
UNITDIR=$(DESTDIR)/usr/lib/systemd/system
TPLDIR=$(DESTDIR)/usr/share/pve-manager/templates/default

PERL_MODULES=\
	PVE/UPS/NUTClient.pm \
	PVE/UPS/Status.pm \
	PVE/UPS/Config.pm \
	PVE/UPS/RRD.pm \
	PVE/UPS/Daemon.pm \
	PVE/UPS/Shutdown.pm \
	PVE/UPS/Cluster.pm \
	PVE/UPS/Notify.pm \
	PVE/UPS/EventLog.pm \
	PVE/UPS/USB.pm \
	PVE/API2/UPS.pm

all:

.PHONY: test
test:
	prove -Isrc -It/lib t

.PHONY: install
install:
	for m in $(PERL_MODULES); do install -D -m 0644 src/$$m $(PERLDIR)/$$m || exit 1; done
	install -D -m 0755 bin/pve-upsd $(SBINDIR)/pve-upsd
	install -D -m 0755 bin/pve-ups $(SBINDIR)/pve-ups
	install -D -m 0755 bin/pve-ups-setup $(SBINDIR)/pve-ups-setup
	install -D -m 0755 bin/pve-ups-patch $(SBINDIR)/pve-ups-patch
	install -d $(TPLDIR)
	install -m 0644 templates/ups-event-subject.txt.hbs templates/ups-event-body.txt.hbs templates/ups-event-body.html.hbs $(TPLDIR)/
	install -D -m 0644 js/pve-ups.js $(DESTDIR)/usr/share/pve-manager/js/pve-ups.js
	install -D -m 0644 systemd/pve-upsd.service $(UNITDIR)/pve-upsd.service

.PHONY: deb
deb:
	dpkg-buildpackage -us -uc -b

.PHONY: clean
clean:
	rm -rf debian/pve-ups debian/.debhelper debian/files debian/*.substvars debian/*.debhelper* debian/debhelper-build-stamp
