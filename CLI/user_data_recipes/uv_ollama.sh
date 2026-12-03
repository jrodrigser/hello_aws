#!/bin/bash
set -euo pipefail

# Set these before launching the EC2 instance.
REPO_URL="https://github.com/sachstimo/evaluating-xai-credit-explanations"
REPO_REF="main"
APP_DIR="/home/ubuntu/REPOSITORY"

UV_BIN_DIR="/home/ubuntu/.local/bin"

if [[ "$REPO_URL" == *"OWNER/REPOSITORY"* ]]; then
    echo "Set REPO_URL to the repository's clone URL before launching." >&2
    exit 1
fi

if ! id ubuntu >/dev/null 2>&1; then
    echo "Expected an Ubuntu-based EC2 AMI with an ubuntu user." >&2
    exit 1
fi

apt-get update
apt-get install -y ca-certificates curl git python3 python3-venv

install -d -o ubuntu -g ubuntu "$(dirname "$APP_DIR")"
runuser -u ubuntu -- git clone --branch "$REPO_REF" --depth 1 "$REPO_URL" "$APP_DIR"

# Install uv and create/install the project environment as ubuntu, not root.
runuser -u ubuntu -- env \
    HOME=/home/ubuntu \
    UV_INSTALL_DIR="$UV_BIN_DIR" \
    sh -c 'curl -LsSf https://astral.sh/uv/install.sh | sh'

runuser -u ubuntu -- env \
    HOME=/home/ubuntu \
    PATH="$UV_BIN_DIR:$PATH" \
    APP_DIR="$APP_DIR" \
    bash -c '
        set -euo pipefail
        cd "$APP_DIR"
        if [[ ! -f requirements.txt ]]; then
            echo "No requirements.txt found in $APP_DIR" >&2
            exit 1
        fi
        uv venv .venv
        source .venv/bin/activate
        uv pip install -r requirements.txt
    '

# Ollama's installer configures the system service; run it as root.
curl -fsSL https://ollama.com/install.sh | sh
systemctl enable --now ollama