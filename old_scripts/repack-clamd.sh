#!/bin/bash

# Detect project directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_DIR="$SCRIPT_DIR/rpmbuild/SOURCES"
# Assume the original source directory is named as follows:
BUILD_DIR="$SOURCE_DIR/nixpal-clamav-1.4.2"
TARBALL="$SOURCE_DIR/nixpal-clamav-1.4.2.tar.gz"
SPEC_FILE="$SCRIPT_DIR/rpmbuild/SPECS/nixpal-clamav.spec"

echo "📌 Detected project directory: $SCRIPT_DIR"
echo "📂 Using source directory: $SOURCE_DIR"

# Check if the source directory exists
if [ ! -d "$BUILD_DIR" ]; then
    echo "❌ ERROR: Source directory $BUILD_DIR not found!"
    exit 1
fi

# (Optional) Rename the directory if needed.
# In your original script you attempt to rename it to the same name.
# If your source tree needs renaming from, say, a different name, adjust here.
# For now, we assume BUILD_DIR is already correctly named.

# Force-copy custom configuration files into the source tree
echo "🔄 Copying custom configuration files into source tree..."

# 1. Copy clamd.conf and freshclam.conf to usr/local/etc/
DEST_CONF="$BUILD_DIR/usr/local/etc"
mkdir -p "$DEST_CONF"
cp -f "$SCRIPT_DIR/custom-confs/clamd.conf" "$DEST_CONF/"
cp -f "$SCRIPT_DIR/custom-confs/freshclam.conf" "$DEST_CONF/"

# 2. Copy systemd unit files to etc/systemd/system/
DEST_SYSTEMD="$BUILD_DIR/etc/systemd/system"
mkdir -p "$DEST_SYSTEMD"
cp -f "$SCRIPT_DIR/custom-confs/nixpal-clamav.service" "$DEST_SYSTEMD/"
cp -f "$SCRIPT_DIR/custom-confs/nixpal-freshclam.service" "$DEST_SYSTEMD/"
cp -f "$SCRIPT_DIR/custom-confs/nixpal-freshclam.timer" "$DEST_SYSTEMD/"

echo "✅ Custom configuration files copied."

# Clean up any old tarball
if [ -f "$TARBALL" ]; then
    echo "🗑 Removing old tarball..."
    rm -f "$TARBALL"
fi

# Create new tarball with the correct structure
echo "📦 Creating new source tarball..."
cd "$SOURCE_DIR"
tar czf "$TARBALL" "$(basename "$BUILD_DIR")"
echo "✅ Tarball created: $TARBALL"

# Set QA_RPATHS to also ignore the "invalid RPATH" error (0x0002)
export QA_RPATHS=$(( 0x0020 | 0x0001 | 0x0002 ))
echo "🚀 Running rpmbuild with QA_RPATHS=$QA_RPATHS..."

rpmbuild --define "_topdir $SCRIPT_DIR/rpmbuild" \
         --define "_binary_payload w9.gzdio" \
         --define "_source_filedigest_algorithm 1" \
         --define "_binary_filedigest_algorithm 1" \
         --define "debug_package %{nil}" \
         -bb "$SPEC_FILE"

echo "🎉 Build completed!"
