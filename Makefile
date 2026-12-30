# --------------------------------
# cfm-clamav — Makefile
# --------------------------------
# Workflow:
#   make fetch URL=https://www.clamav.net/downloads/production/clamav-X.Y.Z.linux.x86_64.rpm
#   make rpm
#   make sync
# or all-in-one:
#   make all URL=https://...
# --------------------------------

PKG_NAME      := cfm-clamav
CUSTOM_DIR    := custom-confs
SA_DIR        := spamassassin
RPMTOP        := rpmbuild
SPECFILE      := packaging/rpm/SPECS/$(PKG_NAME).spec
BUILD_DIR     := build
STAGE_DIR     := $(BUILD_DIR)/stage

# --- Debian package ---
DEB_SRC       := packaging/debian/DEBIAN
DEBROOT       := $(BUILD_DIR)/debroot
DEB_OUT       := $(BUILD_DIR)/deb
DEB_ARCH      ?= amd64

# Upstream RPM is always cached here after 'make fetch'
UPSTREAM_RPM  := original-rpm/clamav.rpm

# Auto-detect ClamAV version from the cached RPM:
#   1. Parse from filename (clamav-1.5.2.linux.x86_64.rpm -> 1.5.2)
#   2. Fallback: query rpm metadata
CLAMAV_VER = $(shell \
    rpm_file="$$(ls -1t original-rpm/clamav-*.rpm original-rpm/clamav.rpm 2>/dev/null | head -n1)"; \
    if [ -n "$$rpm_file" ] && [ -f "$$rpm_file" ]; then \
        ver=$$(basename "$$rpm_file" | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)+' | head -n1); \
        if [ -n "$$ver" ]; then echo "$$ver"; exit 0; fi; \
        rpm -qp --qf '%{VERSION}' "$$rpm_file" 2>/dev/null; \
    fi)

# Release = YYYYMMDD.HHMMSS so we can rebuild the same upstream version
# multiple times a day and dnf still treats each one as newer.
# Overridable on the command line: make rpm RPM_RELEASE=20260515.1
RPM_DATE      := $(shell date +%Y%m%d)
RPM_TS        := $(shell date +%H%M%S)
RPM_RELEASE   ?= $(RPM_DATE).$(RPM_TS)

# --- Remote sync ---
REMOTE_USER   ?= chris
REMOTE_HOST   ?= repo.nixpal.com
REMOTE_PORT   ?= 65535
REMOTE_DIR    ?= ~/packages/rpm
REMOTE_DIR_DEB ?= ~/packages/deb
RSYNC_FLAGS   ?= -av --partial --inplace
SSH_CMD       ?= ssh -p $(REMOTE_PORT)

# URL passed on the command line for `make fetch` / `make all`
URL           ?=

# Suppress RPATH warnings for binary repackage
export QA_RPATHS := $(shell printf '0x%x' $$(( 0x0020 | 0x0001 | 0x0002 )))

.PHONY: help test fetch check-sigs stage rpm srpm deb sync release all \
        clean clean-stage distclean _prep_dirs _check_ver

# -------------------------------
# Help
# -------------------------------
help: ## Show this help message
	@echo ""
	@echo "Available targets:"
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | sort | \
	  awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2}'
	@echo ""
	@echo "Examples:"
	@echo "  make fetch URL=https://www.clamav.net/downloads/production/clamav-1.5.5.linux.x86_64.rpm"
	@echo "  make rpm"
	@echo "  make all URL=https://...clamav-1.5.5.linux.x86_64.rpm"
	@echo ""

# -------------------------------
# Tests (need: spamassassin, libwww-perl, libhttp-daemon-perl)
# -------------------------------
test: ## Test the SpamAssassin plugins and their installer
	@prove tests/

# -------------------------------
# Internal helpers
# -------------------------------
_prep_dirs:
	@mkdir -p $(RPMTOP)/BUILD $(RPMTOP)/BUILDROOT $(RPMTOP)/RPMS \
	          $(RPMTOP)/SRPMS $(RPMTOP)/SOURCES $(RPMTOP)/SPECS
	@mkdir -p $(BUILD_DIR) $(STAGE_DIR) original-rpm

_check_ver:
	@if [ -z "$(CLAMAV_VER)" ]; then \
	    echo "❌ Cannot detect ClamAV version — run 'make fetch URL=...' first"; \
	    exit 1; \
	fi

# -------------------------------
# Fetch upstream ClamAV RPM
# -------------------------------
fetch: ## Download upstream ClamAV RPM  [URL=https://...]
	@if [ -z "$(URL)" ]; then \
	    echo "❌ Usage: make fetch URL=https://www.clamav.net/downloads/production/clamav-X.Y.Z.linux.x86_64.rpm"; \
	    exit 1; \
	fi
	@mkdir -p original-rpm
	@echo "→ Downloading: $(URL)"
	@curl -fL --retry 3 --retry-delay 2 -o "$(UPSTREAM_RPM)" "$(URL)"
	@echo "✅ Saved: $(UPSTREAM_RPM)  (version: $(CLAMAV_VER))"

# -------------------------------
# Check signature URLs answer 200.
#   freshclam.conf: a dead URL is FATAL — freshclam aborts and skips every
#   database listed after it (urlhaus 410, Dec 2026).
#   cfm-custom-sigs.conf: a dead URL is a warning — the script keeps the
#   copy in use and carries on with the rest.
# Skip with: make rpm SKIP_SIG_CHECK=1
# -------------------------------
check-sigs: ## Verify signature URLs (freshclam.conf fatal, cfm-custom-sigs.conf warning)
	@[ -n "$(SKIP_SIG_CHECK)" ] && { echo "⚠️  Signature URL check skipped"; exit 0; }; \
	fail=0; \
	echo "→ freshclam.conf"; \
	for u in $$(awk '/^[[:space:]]*DatabaseCustomURL/ {print $$2}' $(CUSTOM_DIR)/freshclam.conf); do \
		code=$$(curl -s -o /dev/null -I -L -m 20 -w '%{http_code}' "$$u"); \
		if [ "$$code" = "200" ]; then echo "  ✅ $$code $$u"; \
		else echo "  ❌ $$code $$u"; fail=1; fi; \
	done; \
	echo "→ cfm-custom-sigs.conf"; \
	for u in $$(sed -e 's/#.*//' $(CUSTOM_DIR)/cfm-custom-sigs.conf); do \
		code=$$(curl -s -o /dev/null -I -L -m 20 -w '%{http_code}' "$$u"); \
		if [ "$$code" = "200" ]; then echo "  ✅ $$code $$u"; \
		else echo "  ⚠️  $$code $$u (script will keep the copy in use)"; fi; \
	done; \
	[ $$fail -eq 0 ] || { echo "❌ Dead signature URL(s) in $(CUSTOM_DIR)/freshclam.conf"; exit 1; }

# -------------------------------
# Stage: extract RPM + overlay custom files + build tarball
# -------------------------------
stage: check-sigs _prep_dirs _check_ver ## Extract upstream RPM and overlay CFM configs/units
	@if [ ! -f "$(UPSTREAM_RPM)" ]; then \
	    echo "❌ No upstream RPM found. Run: make fetch URL=..."; exit 1; \
	fi
	@VER="$(CLAMAV_VER)"; \
	STAGE="$(STAGE_DIR)/$(PKG_NAME)-$$VER"; \
	echo "→ ClamAV version: $$VER"; \
	echo "→ Staging into:   $$STAGE"; \
	rm -rf "$$STAGE" && mkdir -p "$$STAGE"; \
	echo "→ Extracting upstream RPM payload..."; \
	( cd "$$STAGE" && rpm2cpio "$(CURDIR)/$(UPSTREAM_RPM)" | cpio -idmu --quiet ); \
	echo "→ Overlaying CFM configs, units, and helper..."; \
	install -d "$$STAGE/etc/cfm-clamav" \
	           "$$STAGE/etc/systemd/system" \
	           "$$STAGE/usr/local/bin" \
	           "$$STAGE/usr/local/sbin"; \
	install -m 0644 $(CUSTOM_DIR)/clamd.conf              "$$STAGE/etc/cfm-clamav/"; \
	install -m 0644 $(CUSTOM_DIR)/freshclam.conf          "$$STAGE/etc/cfm-clamav/"; \
	install -m 0644 $(CUSTOM_DIR)/cfm-custom-sigs.conf    "$$STAGE/etc/cfm-clamav/"; \
	install -m 0644 $(CUSTOM_DIR)/cfm-clamd.service       "$$STAGE/etc/systemd/system/"; \
	install -m 0644 $(CUSTOM_DIR)/cfm-freshclam.service   "$$STAGE/etc/systemd/system/"; \
	install -m 0644 $(CUSTOM_DIR)/cfm-freshclam.timer     "$$STAGE/etc/systemd/system/"; \
	install -m 0644 $(CUSTOM_DIR)/cfm-custom-sigs.service "$$STAGE/etc/systemd/system/"; \
	install -m 0644 $(CUSTOM_DIR)/cfm-custom-sigs.timer   "$$STAGE/etc/systemd/system/"; \
	install -m 0755 $(CUSTOM_DIR)/cfm-modsec-clam-scan.sh "$$STAGE/usr/local/bin/"; \
	install -m 0755 $(CUSTOM_DIR)/cfm-custom-sigs.sh      "$$STAGE/usr/local/sbin/"; \
	install -m 0755 $(CUSTOM_DIR)/cfm-clamav-spamassassin.sh "$$STAGE/usr/local/sbin/"; \
	install -d "$$STAGE/usr/share/cfm-clamav/spamassassin"; \
	install -m 0644 $(SA_DIR)/*.pm $(SA_DIR)/*.cf "$$STAGE/usr/share/cfm-clamav/spamassassin/"; \
	TARBALL="$(RPMTOP)/SOURCES/$(PKG_NAME)-$$VER.tar.gz"; \
	echo "→ Creating source tarball: $$TARBALL"; \
	tar czf "$$TARBALL" -C "$(STAGE_DIR)" "$(PKG_NAME)-$$VER"; \
	echo "✅ Staged."

# -------------------------------
# Build binary RPM
# -------------------------------
rpm: stage ## Build binary RPM
	@VER="$(CLAMAV_VER)"; \
	echo "→ Building $(PKG_NAME)-$$VER-$(RPM_RELEASE)"; \
	rpmbuild \
	    --define "_topdir $(CURDIR)/$(RPMTOP)" \
	    --define "version $$VER" \
	    --define "build_release $(RPM_RELEASE)" \
	    --define "_binary_payload w9.gzdio" \
	    --define "_source_filedigest_algorithm 1" \
	    --define "_binary_filedigest_algorithm 1" \
	    --define "debug_package %{nil}" \
	    -bb $(SPECFILE) || { echo "❌ rpmbuild failed"; exit 1; }
	@# The package must install on a server without SpamAssassin (see the spec).
	@f="$$(ls -t $(RPMTOP)/RPMS/*/$(PKG_NAME)-*.rpm | head -n1)"; \
	deps="$$(rpm -qp --requires "$$f")" || { echo "❌ Cannot read $$f"; exit 1; }; \
	if echo "$$deps" | grep -iE '^perl|spamassassin'; then \
	    echo "❌ $$f requires the above: do not publish it"; exit 1; \
	fi
	@echo ""
	@echo "✅ RPM ready:"
	@find $(RPMTOP)/RPMS -name '$(PKG_NAME)-*.rpm' | sort | sed 's/^/   /'

# -------------------------------
# Build source RPM
# -------------------------------
srpm: stage ## Build source RPM
	@VER="$(CLAMAV_VER)"; \
	echo "→ Building source RPM $(PKG_NAME)-$$VER-$(RPM_RELEASE)"; \
	rpmbuild \
	    --define "_topdir $(CURDIR)/$(RPMTOP)" \
	    --define "version $$VER" \
	    --define "build_release $(RPM_RELEASE)" \
	    -bs $(SPECFILE) || { echo "❌ rpmbuild failed"; exit 1; }
	@find $(RPMTOP)/SRPMS -name '$(PKG_NAME)-*.src.rpm' | sort | sed 's/^/   /'

# -------------------------------
# Build Debian package
# -------------------------------
# Same staged tree as the RPM (rpm2cpio extract + CFM overlay), packed
# with dpkg-deb. No fakeroot needed: --root-owner-group forces root:root
# ownership on every file (dpkg-deb >= 1.19, i.e. any current distro).
deb: stage ## Build Debian package (.deb)
	@VER="$(CLAMAV_VER)"; \
	STAGE="$(STAGE_DIR)/$(PKG_NAME)-$$VER"; \
	PKGROOT="$(DEBROOT)/$(PKG_NAME)_$$VER"; \
	DEB_FILE="$(DEB_OUT)/$(PKG_NAME)_$$VER-$(RPM_RELEASE)_$(DEB_ARCH).deb"; \
	echo "→ Building $(PKG_NAME)_$$VER-$(RPM_RELEASE)_$(DEB_ARCH).deb"; \
	rm -rf "$$PKGROOT" && mkdir -p "$$PKGROOT/DEBIAN" "$(DEB_OUT)"; \
	echo "→ Copying upstream payload..."; \
	cp -a "$$STAGE/usr" "$$PKGROOT/"; \
	rm -rf "$$PKGROOT/usr/lib/.build-id"; \
	echo "→ Installing CFM configs and units..."; \
	install -d -m 0755 "$$PKGROOT/etc/cfm-clamav" \
	                   "$$PKGROOT/usr/lib/systemd/system"; \
	install -m 0644 "$$STAGE/etc/cfm-clamav/clamd.conf"     "$$PKGROOT/etc/cfm-clamav/"; \
	install -m 0644 "$$STAGE/etc/cfm-clamav/freshclam.conf" "$$PKGROOT/etc/cfm-clamav/"; \
	install -m 0644 "$$STAGE/etc/cfm-clamav/cfm-custom-sigs.conf" "$$PKGROOT/etc/cfm-clamav/"; \
	install -m 0644 "$$STAGE/etc/systemd/system/cfm-clamd.service"     "$$PKGROOT/usr/lib/systemd/system/"; \
	install -m 0644 "$$STAGE/etc/systemd/system/cfm-freshclam.service" "$$PKGROOT/usr/lib/systemd/system/"; \
	install -m 0644 "$$STAGE/etc/systemd/system/cfm-freshclam.timer"   "$$PKGROOT/usr/lib/systemd/system/"; \
	install -m 0644 "$$STAGE/etc/systemd/system/cfm-custom-sigs.service" "$$PKGROOT/usr/lib/systemd/system/"; \
	install -m 0644 "$$STAGE/etc/systemd/system/cfm-custom-sigs.timer"   "$$PKGROOT/usr/lib/systemd/system/"; \
	echo "→ Writing DEBIAN control files..."; \
	cp -a "$(DEB_SRC)/." "$$PKGROOT/DEBIAN/"; \
	sed -i "s/^Version:.*/Version: $$VER-$(RPM_RELEASE)/" "$$PKGROOT/DEBIAN/control"; \
	sed -i "s/^Architecture:.*/Architecture: $(DEB_ARCH)/" "$$PKGROOT/DEBIAN/control"; \
	chmod 0755 "$$PKGROOT/DEBIAN/preinst" "$$PKGROOT/DEBIAN/postinst" \
	           "$$PKGROOT/DEBIAN/prerm"   "$$PKGROOT/DEBIAN/postrm"; \
	dpkg-deb --root-owner-group --build "$$PKGROOT" "$$DEB_FILE" >/dev/null \
	    || { echo "❌ dpkg-deb failed"; exit 1; }
	@echo ""
	@echo "✅ DEB ready:"
	@find $(DEB_OUT) -name '$(PKG_NAME)_*.deb' | sort | sed 's/^/   /'

# -------------------------------
# Sync latest packages to remote repo
# -------------------------------
sync: ## Sync newest .rpm and .deb (whichever exist) to remote repo
	@set -e; \
	RPM_FILE="$$(find $(RPMTOP)/RPMS -name '$(PKG_NAME)-*.rpm' -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -n1 | cut -d' ' -f2-)"; \
	DEB_FILE="$$(find $(DEB_OUT) -name '$(PKG_NAME)_*.deb' -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -n1 | cut -d' ' -f2-)"; \
	if [ -z "$$RPM_FILE" ] && [ -z "$$DEB_FILE" ]; then \
	    echo "❌ Nothing to sync. Run: make rpm / make deb"; exit 1; \
	fi; \
	if [ -n "$$RPM_FILE" ]; then \
	    echo "🌐 Syncing: $$RPM_FILE → $(REMOTE_USER)@$(REMOTE_HOST):$(REMOTE_DIR)"; \
	    $(SSH_CMD) $(REMOTE_USER)@$(REMOTE_HOST) "mkdir -p $(REMOTE_DIR)"; \
	    rsync $(RSYNC_FLAGS) -e "$(SSH_CMD)" "$$RPM_FILE" \
	        "$(REMOTE_USER)@$(REMOTE_HOST):$(REMOTE_DIR)/"; \
	fi; \
	if [ -n "$$DEB_FILE" ]; then \
	    echo "🌐 Syncing: $$DEB_FILE → $(REMOTE_USER)@$(REMOTE_HOST):$(REMOTE_DIR_DEB)"; \
	    $(SSH_CMD) $(REMOTE_USER)@$(REMOTE_HOST) "mkdir -p $(REMOTE_DIR_DEB)"; \
	    rsync $(RSYNC_FLAGS) -e "$(SSH_CMD)" "$$DEB_FILE" \
	        "$(REMOTE_USER)@$(REMOTE_HOST):$(REMOTE_DIR_DEB)/"; \
	fi; \
	echo "✅ Sync complete."

# -------------------------------
# Build + sync
# -------------------------------
release: rpm deb sync ## Build RPM + DEB and sync both to remote repo

# -------------------------------
# Fetch + clean + build (full rebuild from URL)
# -------------------------------
all: ## Full rebuild from upstream URL (rpm + deb)  [URL=https://...]
	@if [ -z "$(URL)" ]; then \
	    echo "❌ Usage: make all URL=https://...clamav-X.Y.Z.linux.x86_64.rpm"; exit 1; \
	fi
	@$(MAKE) fetch URL="$(URL)"
	@$(MAKE) clean-stage
	@$(MAKE) rpm RPM_RELEASE="$(RPM_RELEASE)"
	@$(MAKE) deb RPM_RELEASE="$(RPM_RELEASE)"

# -------------------------------
# Clean
# -------------------------------
clean-stage: ## Remove staging directory only (keep downloaded RPM + built pkgs)
	@rm -rf $(STAGE_DIR) $(DEBROOT)
	@rmdir $(BUILD_DIR) 2>/dev/null || true
	@rm -rf $(RPMTOP)/BUILD $(RPMTOP)/BUILDROOT $(RPMTOP)/SOURCES
	@echo "🧹 Cleaned: staging (original-rpm/ and built packages kept)"

clean: clean-stage ## Remove all build artifacts (keeps SPECS/ and original-rpm/)
	@rm -rf $(RPMTOP)/RPMS $(RPMTOP)/SRPMS $(DEB_OUT) $(BUILD_DIR)
	@echo "🧹 Cleaned: rpmbuild + deb artifacts (SPECS/ and original-rpm/ kept)"

distclean: clean ## Full clean including downloaded upstream RPM
	@rm -rf original-rpm/
	@echo "🧨 Distclean done"
