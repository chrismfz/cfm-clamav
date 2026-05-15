#!/bin/bash

# Variables for remote sync
REMOTE_USER="chris"
REMOTE_HOST="repo.nixpal.com"
REMOTE_PORT="65535"
REMOTE_DIR="~/packages"

# Define the RPM build directory
RPM_DIR="$(pwd)/rpmbuild"

# Function to sync files
sync_files() {
    local dir=$1
    if [ -d "$dir" ]; then
        echo "Syncing files from $dir to $REMOTE_USER@$REMOTE_HOST:$REMOTE_DIR..."
        rsync --progress -e "ssh -p $REMOTE_PORT" "$dir/"* "$REMOTE_USER@$REMOTE_HOST:$REMOTE_DIR"
    else
        echo "Warning: $dir not found, skipping..."
    fi
}

# Start sync process
echo "Starting remote file synchronization..."

# Sync RPM files
sync_files "$RPM_DIR/RPMS/x86_64"

echo "Sync completed successfully."
