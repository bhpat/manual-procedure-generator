#!/bin/bash
###############################################################################
# setup.sh — Bootstrap a GitHub Actions self-hosted runner (Linux)
#
# This script registers a new runner instance with your GitHub repository.
# Run it inside the runner container or on a bare VM.
#
# Required environment variables:
#   GITHUB_OWNER   — GitHub org or user (e.g. my-org)
#   GITHUB_REPO    — Repository name    (e.g. my-repo)
#   RUNNER_TOKEN   — Registration token  (from GitHub Settings > Actions > Runners)
#   RUNNER_NAME    — Display name for the runner (default: hostname)
#   RUNNER_LABELS  — Comma-separated labels (default: self-hosted,linux,x64)
#
# Usage:
#   export GITHUB_OWNER=<your-github-owner>
#   export GITHUB_REPO=<your-github-repo>
#   export RUNNER_TOKEN=<token>
#   bash setup.sh
###############################################################################
set -euo pipefail

RUNNER_VERSION="${RUNNER_VERSION:-2.321.0}"
RUNNER_ARCH="${RUNNER_ARCH:-linux-x64}"
RUNNER_NAME="${RUNNER_NAME:-$(hostname)}"
RUNNER_LABELS="${RUNNER_LABELS:-self-hosted,linux,x64}"
RUNNER_WORK_DIR="${RUNNER_WORK_DIR:-_work}"

# Validate required vars
for var in GITHUB_OWNER GITHUB_REPO RUNNER_TOKEN; do
  if [ -z "${!var:-}" ]; then
    echo "ERROR: $var is not set" >&2
    exit 1
  fi
done

RUNNER_URL="https://github.com/${GITHUB_OWNER}/${GITHUB_REPO}"
RUNNER_TARBALL="actions-runner-${RUNNER_ARCH}-${RUNNER_VERSION}.tar.gz"
DOWNLOAD_URL="https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/${RUNNER_TARBALL}"

echo "==> Downloading GitHub Actions runner v${RUNNER_VERSION}..."
curl -fsSL -o "/tmp/${RUNNER_TARBALL}" "${DOWNLOAD_URL}"

echo "==> Extracting runner..."
mkdir -p /home/runner/actions-runner
tar xzf "/tmp/${RUNNER_TARBALL}" -C /home/runner/actions-runner
rm -f "/tmp/${RUNNER_TARBALL}"

cd /home/runner/actions-runner

echo "==> Configuring runner '${RUNNER_NAME}' for ${RUNNER_URL}..."
./config.sh \
  --url "${RUNNER_URL}" \
  --token "${RUNNER_TOKEN}" \
  --name "${RUNNER_NAME}" \
  --labels "${RUNNER_LABELS}" \
  --work "${RUNNER_WORK_DIR}" \
  --unattended \
  --replace

echo "==> Runner configured. Starting..."
