#!/bin/bash
###############################################################################
# start.sh — Entrypoint for the self-hosted runner container
#
# Runs setup if not already configured, then starts the runner.
###############################################################################
set -euo pipefail

RUNNER_DIR="/home/runner/actions-runner"

# If runner isn't configured yet, run setup
if [ ! -f "${RUNNER_DIR}/.runner" ]; then
  echo "==> First run — configuring runner..."
  bash /home/runner/setup.sh
fi

cd "${RUNNER_DIR}"

# Cleanup handler — unregister runner on container stop
cleanup() {
  echo "==> Caught signal, removing runner..."
  ./config.sh remove --token "${RUNNER_TOKEN:-}" 2>/dev/null || true
}
trap cleanup SIGTERM SIGINT

echo "==> Starting GitHub Actions runner..."
./run.sh &
wait $!
