# --------------------------------
# nixpal-clamav — Makefile
# --------------------------------
# Workflow:
#   make fetch URL=https://www.clamav.net/downloads/production/clamav-X.Y.Z.linux.x86_64.rpm
#   make rpm
#   make sync
# or all-in-one:
#   make all URL=https://...
# --------------------------------

PKG_NAME   := nixpal-clamav
CUSTOM_DIR := custom-confs
RPMTOP     := rpmbuild
SPECFILE   := packaging/rpm/SPECS/$(PKG_NAME).spec
BUILD_DIR  := build
STAGE_DIR  := $(BUILD_DIR)/stage

# Upstream RPM is always cached here after 'make fetch'
UPSTREAM_RPM := original-rpm/clamav.rpm

# Auto-detect ClamAV version from cached RPM:
#   1. Parse from filename (clamav-1.5.1.linux.x86_64.rpm → 1.5.1)
#   2. Fallback: query rpm metadata
CLAMAV_VER = $(shell \
	rpm_file="$$(ls -1t original-rpm/clamav-*.rpm original-rpm/clamav.rpm 2>/dev/null | head -n1)"; \
	if [ -n "$$rpm_file" ] && [ -f "$$rpm_file" ]; then \
		ver=$$(basename "$$rpm_file" | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)+' | head -n1); \
		if [ -n "$$ver" ]; then echo "$$ver"; exit 0; fi; \
		rpm -qp --qf '%{VERSION}' "$$rpm_file" 2>/dev/null; \
	fi)

BUILD_TIME  := $(shell date -u +"%Y-%m-%dT%H:%M:%S")
RPM_DATE    := $(shell date +%Y%m%d)
RPM_TS      := $(shell date +%H%M%S)
RPM_RELEASE := $(RPM_DATE).$(RPM_TS)

# --- Remote Sync ---
REMOTE_USER ?= chris
REMOTE_HOST ?= repo.nixpal.com
REMOTE_PORT ?= 65535
REMOTE_DIR  ?= ~/packages/rpm
RSYNC_FLAGS ?= -av --partial --inplace
SSH_CMD     ?= ssh -p $(REMOTE_PORT)

# URL to fetch (pass on command line)
URL ?=

# QA_RPATHS: suppress RPATH warnings for binary repackage
export QA_RPATHS := $(shell printf '0x%x' $$(( 0x0020 | 0x0001 | 0x0002 )))

# -------------------------------
# Phony targets
# -------------------------------
.PHONY: help fetch stage rpm sync release all git \
        clean clean-stage distclean _prep_dirs _patch_spec

# -------------------------------
# Help
# -------------------------------
help: ## Show this help message
	@echo ""
	@echo "Available targets:"
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' Makefile | sort | \
	awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2}'
	@echo ""
	@echo "Examples:"
	@echo "  make fetch URL=https://www.clamav.net/downloads/production/clamav-1.5.1.linux.x86_64.rpm"
	@echo "  make rpm"
	@echo "  make all URL=https://...clamav-1.5.1.linux.x86_64.rpm"
	@echo ""

# -------------------------------
# Internal helpers
# -------------------------------
_prep_dirs:
	@mkdir -p $(RPMTOP)/{BUILD,BUILDROOT,RPMS,SRPMS,SOURCES,SPECS}
	@mkdir -p $(BUILD_DIR) $(STAGE_DIR) original-rpm

_patch_spec:
	@VER="$(CLAMAV_VER)"; \
	[ -n "$$VER" ] || { echo "❌ Cannot detect version — run 'make fetch URL=...' first"; exit 1; }; \
	echo "→ Patching spec: $$VER-$(RPM_RELEASE)"; \
	sed -i "s|^Version:.*|Version:        $$VER|"                     $(SPECFILE); \
	sed -i "s|^Release:.*|Release:        $(RPM_RELEASE)|"            $(SPECFILE); \
	sed -i "s|^Source0:.*|Source0:        $(PKG_NAME)-$$VER.tar.gz|"  $(SPECFILE)

# -------------------------------
# Fetch upstream ClamAV RPM
# -------------------------------
fetch: ## Download upstream ClamAV RPM  [URL=https://...]
	@[ -n "$(URL)" ] || { \
		echo "❌ Usage: make fetch URL=https://www.clamav.net/downloads/production/clamav-X.Y.Z.linux.x86_64.rpm"; \
		exit 1; }
	@mkdir -p original-rpm
	@echo "→ Downloading: $(URL)"
	@curl -fL --retry 3 --retry-delay 2 -o "$(UPSTREAM_RPM)" "$(URL)"
	@echo "✅ Saved: $(UPSTREAM_RPM)  (version: $(CLAMAV_VER))"

# -------------------------------
# Stage: extract RPM + overlay custom files + build tarball
# -------------------------------
stage: _prep_dirs _patch_spec ## Extract upstream RPM and overlay custom configs
	@[ -f "$(UPSTREAM_RPM)" ] || { \
		echo "❌ No upstream RPM found. Run: make fetch URL=..."; exit 1; }
	@VER="$(CLAMAV_VER)"; \
	[ -n "$$VER" ] || { echo "❌ Could not detect ClamAV version"; exit 1; }; \
	STAGE="$(STAGE_DIR)/$(PKG_NAME)-$$VER"; \
	\
	echo "→ ClamAV version: $$VER"; \
	echo "→ Staging into: $$STAGE"; \
	rm -rf "$$STAGE" && mkdir -p "$$STAGE"; \
	\
	echo "→ Extracting RPM payload..."; \
	( cd "$$STAGE" && rpm2cpio "$(CURDIR)/$(UPSTREAM_RPM)" | cpio -idmu --quiet ); \
	\
	echo "→ Overlaying custom configs..."; \
	mkdir -p "$$STAGE/usr/local/etc" \
	         "$$STAGE/etc/systemd/system" \
	         "$$STAGE/usr/local/bin"; \
	install -m 0644 "$(CUSTOM_DIR)/clamd.conf"                 "$$STAGE/usr/local/etc/"; \
	install -m 0644 "$(CUSTOM_DIR)/freshclam.conf"             "$$STAGE/usr/local/etc/"; \
	install -m 0644 "$(CUSTOM_DIR)/nixpal-clamav.service"      "$$STAGE/etc/systemd/system/"; \
	install -m 0644 "$(CUSTOM_DIR)/nixpal-freshclam.service"   "$$STAGE/etc/systemd/system/"; \
	install -m 0644 "$(CUSTOM_DIR)/nixpal-freshclam.timer"     "$$STAGE/etc/systemd/system/"; \
	install -m 0755 "$(CUSTOM_DIR)/nixpal-modsec-clam-scan.sh" "$$STAGE/usr/local/bin/"; \
	\
	echo "→ Creating source tarball..."; \
	TARBALL="$(RPMTOP)/SOURCES/$(PKG_NAME)-$$VER.tar.gz"; \
	tar czf "$$TARBALL" -C "$(STAGE_DIR)" "$(PKG_NAME)-$$VER"; \
	echo "✅ Tarball: $$TARBALL"

# -------------------------------
# Build RPM
# -------------------------------
rpm: stage ## Build RPM package (run 'make fetch URL=...' first if needed)
	@VER="$(CLAMAV_VER)"; \
	echo "→ Building RPM $(PKG_NAME)-$$VER-$(RPM_RELEASE)"; \
	rpmbuild \
		--define "_topdir $(CURDIR)/$(RPMTOP)" \
		--define "_binary_payload w9.gzdio" \
		--define "_source_filedigest_algorithm 1" \
		--define "_binary_filedigest_algorithm 1" \
		--define "debug_package %{nil}" \
		-bb $(SPECFILE) || { echo "❌ rpmbuild failed"; exit 1; }; \
	echo ""; \
	echo "✅ RPM ready:"; \
	find $(RPMTOP)/RPMS -name "$(PKG_NAME)-*.rpm" | sort | sed 's/^/   /'

# -------------------------------
# Sync latest RPM to remote repo
# -------------------------------
sync: ## Sync latest .rpm to remote package repo
	@set -euo pipefail; \
	RPM_FILE="$$(find $(RPMTOP)/RPMS -name '$(PKG_NAME)-*.rpm' | sort -t- -k3 -V | tail -n1)"; \
	[ -n "$$RPM_FILE" ] || { echo "❌ No .rpm found. Run: make rpm"; exit 1; }; \
	echo "🌐 Syncing: $$RPM_FILE → $(REMOTE_USER)@$(REMOTE_HOST):$(REMOTE_DIR)"; \
	$(SSH_CMD) $(REMOTE_USER)@$(REMOTE_HOST) "mkdir -p $(REMOTE_DIR)"; \
	rsync $(RSYNC_FLAGS) -e "$(SSH_CMD)" "$$RPM_FILE" \
		"$(REMOTE_USER)@$(REMOTE_HOST):$(REMOTE_DIR)/"; \
	echo "✅ Sync complete."

# -------------------------------
# Build + sync
# -------------------------------
release: rpm sync ## Build RPM and sync to remote repo

# -------------------------------
# Fetch + clean + build (full rebuild from URL)
# -------------------------------
all: ## Full rebuild from upstream URL  [URL=https://...]
	@[ -n "$(URL)" ] || { \
		echo "❌ Usage: make all URL=https://...clamav-X.Y.Z.linux.x86_64.rpm"; exit 1; }
	@$(MAKE) fetch URL="$(URL)"
	@$(MAKE) clean-stage
	@$(MAKE) rpm

# -------------------------------
# Git helper
# -------------------------------
git: ## Commit + push με προσαρμοσμένο μήνυμα
	@read -p "Enter commit message: " MSG && \
	git add . && \
	git commit -m "$$MSG" && \
	git push

# -------------------------------
# Clean
# -------------------------------
clean-stage: ## Remove staging directory only (keep downloaded RPM)
	@rm -rf $(BUILD_DIR)
	@rm -rf $(RPMTOP)/BUILD $(RPMTOP)/BUILDROOT $(RPMTOP)/SOURCES
	@echo "🧹 Cleaned: staging (original-rpm/ kept)"

clean: clean-stage ## Remove all build artifacts (keeps SPECS/ and original-rpm/)
	@rm -rf $(RPMTOP)/RPMS $(RPMTOP)/SRPMS
	@echo "🧹 Cleaned: rpmbuild artifacts (SPECS/ and original-rpm/ kept)"

distclean: clean ## Full clean including downloaded upstream RPM
	@rm -rf original-rpm/
	@echo "🧨 Distclean done"
