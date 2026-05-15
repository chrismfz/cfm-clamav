#!/usr/bin/env bash
set -euo pipefail

# ==========
# Settings
# ==========
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

TOPDIR="$PROJECT_DIR/rpmbuild"
SOURCES="$TOPDIR/SOURCES"
SPECS="$TOPDIR/SPECS"
BUILD="$TOPDIR/BUILD"
BUILDROOT="$TOPDIR/BUILDROOT"
RPMS="$TOPDIR/RPMS"
SRPMS="$TOPDIR/SRPMS"

SPEC_FILE="$SPECS/nixpal-clamav.spec"
CUSTOM_DIR="$PROJECT_DIR/custom-confs"

CACHE_DIR="$PROJECT_DIR/original-rpm"
RPM_PATH_DEFAULT="$CACHE_DIR/clamav.rpm"   # we store downloaded rpm here

# You can set RELEASE explicitly: RELEASE=11 ./script.sh build <url>
DEFAULT_RELEASE="1"

# ==========
# Helpers
# ==========
die() { echo "ERROR: $*" >&2; exit 1; }

need() {
  command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"
}

ensure_dirs() {
  mkdir -p "$SOURCES" "$SPECS" "$BUILD" "$BUILDROOT" "$RPMS" "$SRPMS" "$CACHE_DIR"
  [[ -f "$SPEC_FILE" ]] || die "Spec not found: $SPEC_FILE"
  [[ -d "$CUSTOM_DIR" ]] || die "Custom conf dir not found: $CUSTOM_DIR"
}

# Parse version from rpm filename (clamav-1.5.1.linux.x86_64.rpm) if possible,
# otherwise query the RPM metadata (rpm -qp).
get_version_from_rpm() {
  local rpm_file="$1"
  local base
  base="$(basename "$rpm_file")"

  if [[ "$base" =~ ^clamav-([0-9]+(\.[0-9]+){1,3})\.linux\. ]]; then
    echo "${BASH_REMATCH[1]}"
    return 0
  fi

  # Fallback: query rpm metadata
  need rpm
  rpm -qp --qf '%{VERSION}\n' "$rpm_file"
}

# Replace Version/Release/Source0 lines in spec.
# Assumes your spec has:
#   Version:        X.Y.Z
#   Release:        N
#   Source0:        nixpal-clamav-X.Y.Z.tar.gz
rewrite_spec() {
  local ver="$1"
  local rel="$2"
  local src="nixpal-clamav-${ver}.tar.gz"

  [[ -f "$SPEC_FILE" ]] || die "Spec missing: $SPEC_FILE"

  # Use sed with backups for safety; remove backups after successful run.
  sed -i.bak \
    -e "s/^Version:[[:space:]]*.*/Version:        ${ver}/" \
    -e "s/^Release:[[:space:]]*.*/Release:        ${rel}/" \
    -e "s/^Source0:[[:space:]]*.*/Source0:        ${src}/" \
    "$SPEC_FILE"

  rm -f "${SPEC_FILE}.bak"
  echo "Updated spec: Version=${ver} Release=${rel} Source0=${src}"
}

# Extract RPM payload into a staging directory
extract_rpm_payload() {
  local rpm_file="$1"
  local stage_dir="$2"

  rm -rf "$stage_dir"
  mkdir -p "$stage_dir"
  pushd "$stage_dir" >/dev/null

  # Use rpm2cpio+cpio as you already do.
  rpm2cpio "$rpm_file" | cpio -idmu >/dev/null

  popd >/dev/null
}

overlay_custom_files() {
  local stage_dir="$1"

  # 1) confs -> usr/local/etc
  mkdir -p "$stage_dir/usr/local/etc"
  cp -f "$CUSTOM_DIR/clamd.conf" "$stage_dir/usr/local/etc/clamd.conf"
  cp -f "$CUSTOM_DIR/freshclam.conf" "$stage_dir/usr/local/etc/freshclam.conf"

  # 2) systemd units -> etc/systemd/system
  mkdir -p "$stage_dir/etc/systemd/system"
  cp -f "$CUSTOM_DIR/nixpal-clamav.service"      "$stage_dir/etc/systemd/system/"
  cp -f "$CUSTOM_DIR/nixpal-freshclam.service"   "$stage_dir/etc/systemd/system/"
  cp -f "$CUSTOM_DIR/nixpal-freshclam.timer"     "$stage_dir/etc/systemd/system/"
  # 3) ModSecurity wrapper -> /usr/local/bin
  mkdir -p "$stage_dir/usr/local/bin"
  cp -f "$CUSTOM_DIR/nixpal-modsec-clam-scan.sh" \
        "$stage_dir/usr/local/bin/nixpal-modsec-clam-scan.sh"
  chmod 0755 "$stage_dir/usr/local/bin/nixpal-modsec-clam-scan.sh"

}

make_source_tarball() {
  local stage_dir="$1"
  local ver="$2"

  local src_dir="$SOURCES/nixpal-clamav-${ver}"
  local tarball="$SOURCES/nixpal-clamav-${ver}.tar.gz"

  rm -rf "$src_dir"
  rm -f "$tarball"

  # Put the staged filesystem tree under SOURCES/nixpal-clamav-VERSION/
  mkdir -p "$src_dir"
  # stage_dir contains usr/ etc/ ... copy those in
  cp -a "$stage_dir/"* "$src_dir/"

  pushd "$SOURCES" >/dev/null
  tar -czf "$tarball" "nixpal-clamav-${ver}"
  popd >/dev/null

  echo "Created tarball: $tarball"
}

run_rpmbuild() {
  local qa_rpaths
  qa_rpaths=$(( 0x0020 | 0x0001 | 0x0002 ))
  export QA_RPATHS="$qa_rpaths"

  # Keep your rpmbuild defines; you can simplify later.
  rpmbuild \
    --define "_topdir $TOPDIR" \
    --define "_binary_payload w9.gzdio" \
    --define "_source_filedigest_algorithm 1" \
    --define "_binary_filedigest_algorithm 1" \
    --define "debug_package %{nil}" \
    -bb "$SPEC_FILE"

  echo "Build complete. Output RPMs:"
  find "$RPMS" -type f -name "*.rpm" -maxdepth 3 -print | sed 's/^/ - /'
}

usage() {
  cat <<EOF
Usage:
  ./script.sh clean
  ./script.sh fetch <rpm_url> [--out <rpm_path>]
  ./script.sh stage <rpm_url_or_path> [--release N]
  ./script.sh build <rpm_url_or_path> [--release N]
  ./script.sh all   <rpm_url>         [--release N]

Notes:
- build/stage accept either a URL (https://...) or a local file path (/path/to/clamav.rpm)
- Release defaults to ${DEFAULT_RELEASE} unless you pass --release N or set RELEASE env var.

Examples:
  ./script.sh clean
  ./script.sh fetch https://www.clamav.net/downloads/production/clamav-1.5.1.linux.x86_64.rpm
  ./script.sh build https://www.clamav.net/downloads/production/clamav-1.5.1.linux.x86_64.rpm --release 10
  RELEASE=10 ./script.sh all https://www.clamav.net/downloads/production/clamav-1.5.1.linux.x86_64.rpm
EOF
}

is_url() {
  [[ "${1:-}" =~ ^https?:// ]]
}

fetch_rpm() {
  local url="$1"
  local out="${2:-$RPM_PATH_DEFAULT}"

  need curl
  mkdir -p "$(dirname "$out")"
  echo "Downloading: $url"
  curl -fL --retry 3 --retry-delay 2 -o "$out" "$url"
  echo "Saved to: $out"
}

cmd_clean() {
  ensure_dirs
  echo "Cleaning rpmbuild output and staging..."

  rm -rf "$BUILD"/* "$BUILDROOT"/* "$RPMS"/* "$SRPMS"/*
  # Keep SOURCES but remove versioned content/tarballs
  rm -rf "$SOURCES"/nixpal-clamav-* "$SOURCES"/*.tar.gz 2>/dev/null || true

  echo "Clean done."
}

cmd_fetch() {
  ensure_dirs
  local url="${1:-}"
  [[ -n "$url" ]] || die "fetch requires <rpm_url>"
  shift || true

  local out="$RPM_PATH_DEFAULT"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --out) out="$2"; shift 2;;
      *) die "Unknown option: $1";;
    esac
  done

  fetch_rpm "$url" "$out"
}

cmd_stage() {
  ensure_dirs

  local input="${1:-}"
  [[ -n "$input" ]] || die "stage requires <rpm_url_or_path>"
  shift || true

  local rel="${RELEASE:-$DEFAULT_RELEASE}"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --release) rel="$2"; shift 2;;
      *) die "Unknown option: $1";;
    esac
  done

  local rpm_file="$input"
  if is_url "$input"; then
    fetch_rpm "$input" "$RPM_PATH_DEFAULT"
    rpm_file="$RPM_PATH_DEFAULT"
  fi
  [[ -f "$rpm_file" ]] || die "RPM not found: $rpm_file"

  need rpm2cpio
  need cpio
  need tar
  need sed

  local ver
  ver="$(get_version_from_rpm "$rpm_file")"
  [[ -n "$ver" ]] || die "Could not determine version from: $rpm_file"

  echo "Detected version: $ver"
  echo "Using release:    $rel"

  local stage_dir="$TOPDIR/.stage/clamav-${ver}"
  mkdir -p "$TOPDIR/.stage"

  echo "Extracting RPM payload -> $stage_dir"
  extract_rpm_payload "$rpm_file" "$stage_dir"

  echo "Overlaying custom confs and systemd units..."
  overlay_custom_files "$stage_dir"

  echo "Creating Source tarball..."
  make_source_tarball "$stage_dir" "$ver"

  echo "Rewriting spec..."
  rewrite_spec "$ver" "$rel"

  echo "Stage done."
}

cmd_build() {
  ensure_dirs
  local input="${1:-}"
  [[ -n "$input" ]] || die "build requires <rpm_url_or_path>"
  shift || true

  # Stage will also apply --release
  cmd_stage "$input" "$@"

  echo "Running rpmbuild..."
  run_rpmbuild
}

cmd_all() {
  local url="${1:-}"
  [[ -n "$url" ]] || die "all requires <rpm_url>"
  shift || true

  cmd_clean
  cmd_build "$url" "$@"
}

main() {
  local cmd="${1:-}"
  shift || true

  case "$cmd" in
    clean) cmd_clean "$@";;
    fetch) cmd_fetch "$@";;
    stage) cmd_stage "$@";;
    build) cmd_build "$@";;
    all)   cmd_all "$@";;
    ""|-h|--help|help) usage;;
    *) die "Unknown command: $cmd (use --help)";;
  esac
}

main "$@"
