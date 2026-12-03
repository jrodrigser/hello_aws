#!/bin/bash
set -euo pipefail

INSTALLER_NAME="Anaconda3-2026.07-1-Linux-aarch64.sh"
INSTALLER_PATH="/home/ubuntu/$INSTALLER_NAME"
CONDA_DIR="/home/ubuntu/anaconda3"

if [ "$(uname -m)" != "aarch64" ]; then
    echo "This Anaconda installer requires an aarch64 instance." >&2
    exit 1
fi

apt-get update
apt-get install -y ca-certificates curl

runuser -u ubuntu -- curl -fL "https://repo.anaconda.com/archive/$INSTALLER_NAME" -o "$INSTALLER_PATH"
runuser -u ubuntu -- bash "$INSTALLER_PATH" -b -p "$CONDA_DIR"
runuser -u ubuntu -- env HOME=/home/ubuntu "$CONDA_DIR/bin/conda" init bash
runuser -u ubuntu -- rm "$INSTALLER_PATH"