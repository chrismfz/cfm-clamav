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
RPMTOP        := rpmbuild
SPECFILE      := packaging/rpm/SPECS/$(PKG_NAME).spec
BUILD_DIR     := build
STAGE_DIR     := $(BUILD_DIR)/stage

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
RSYNC_FLAGS   ?= -av --partial --inplace
SSH_CMD       ?= ssh -p $(REMOTE_PORT)

# URL passed on the command line for `make fetch` / `make all`
URL           ?=

# Suppress RPATH warnings for binary repackage
export QA_RPATHS := $(shell printf '0x%x' $$(( 0x0020 | 0x0001 | 0x0002 )))

.PHONY: help fetch stage rpm srpm sync release all \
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
	@echo "  make fetch URL=https://www.clamav.net/downloads/production/clamav-1.5.2.linux.x86_64.rpm"
	@echo "  make rpm"
	@echo "  make all URL=https://...clamav-1.5.2.linux.x86_64.rpm"
	@echo ""

# -------------------------------
# Internal helpers
# -------------------------------
_prep_dirs:
	@mkdir -p $(RPMTOP)/{BUILD,BUILDROOT,RPMS,SRPMS,SOURCES,SPECS}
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
# Stage: extract RPM + overlay custom files + build tarball
# -------------------------------
stage: _prep_dirs _check_ver ## Extract upstream RPM and overlay CFM configs/units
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
	           "$$STAGE/usr/local/bin"; \
	install -m 0644 $(CUSTOM_DIR)/clamd.conf              "$$STAGE/etc/cfm-clamav/"; \
	install -m 0644 $(CUSTOM_DIR)/freshclam.conf          "$$STAGE/etc/cfm-clamav/"; \
	install -m 0644 $(CUSTOM_DIR)/cfm-clamd.service       "$$STAGE/etc/systemd/system/"; \
	install -m 0644 $(CUSTOM_DIR)/cfm-freshclam.service   "$$STAGE/etc/systemd/system/"; \
	install -m 0644 $(CUSTOM_DIR)/cfm-freshclam.timer     "$$STAGE/etc/systemd/system/"; \
	install -m 0755 $(CUSTOM_DIR)/cfm-modsec-clam-scan.sh "$$STAGE/usr/local/bin/"; \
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
# Sync latest RPM to remote repo
# -------------------------------
sync: ## Sync newest .rpm to remote package repo
	@set -e; \
	RPM_FILE="$$(find $(RPMTOP)/RPMS -name '$(PKG_NAME)-*.rpm' -printf '%T@ %p\n' | sort -n | tail -n1 | cut -d' ' -f2-)"; \
	if [ -z "$$RPM_FILE" ]; then echo "❌ No .rpm found. Run: make rpm"; exit 1; fi; \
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
	@if [ -z "$(URL)" ]; then \
	    echo "❌ Usage: make all URL=https://...clamav-X.Y.Z.linux.x86_64.rpm"; exit 1; \
	fi
	@$(MAKE) fetch URL="$(URL)"
	@$(MAKE) clean-stage
	@$(MAKE) rpm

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
