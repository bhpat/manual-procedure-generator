# WSL Virtual Environment Setup (`.venv-wsl`)

This guide explains how to create and use the `.venv-wsl` Python virtual environment for local development on Windows using WSL. This is the **non-devcontainer** approach — use this if you prefer running services directly in WSL rather than inside a Dev Container.

> **Alternative:** If you'd rather use a pre-configured container with all tools installed, see [`.devcontainer/SETUP.md`](../.devcontainer/SETUP.md) instead.

## Prerequisites

1. **WSL 2** with a Linux distribution (e.g. Ubuntu 22.04+)
   ```bash
   wsl --install           # Windows Terminal / PowerShell (if not already installed)
   wsl --set-default-version 2
   ```

2. **Python 3.12+** inside WSL
   ```bash
   sudo apt update
   sudo apt install -y python3.12 python3.12-venv python3-pip
   ```
   If your distro doesn't ship 3.12, add the deadsnakes PPA:
   ```bash
   sudo add-apt-repository ppa:deadsnakes/ppa
   sudo apt update
   sudo apt install -y python3.12 python3.12-venv
   ```

3. **ffmpeg** (required by the pipeline for clip segmentation)
   ```bash
   sudo apt install -y ffmpeg
   ```

4. **Azure CLI** (for `az login` and resource access)
   ```bash
   curl -sL https://aka.ms/InstallAzureCLIDeb | sudo bash
   ```

5. **Node.js 20** (for the frontend only)
   ```bash
   curl -fsSL https://deb.nodesource.com/setup_20.x | sudo -E bash -
   sudo apt install -y nodejs
   ```

## Create the Virtual Environment

From the **project root** inside WSL:

```bash
cd /mnt/c/Users/<your-username>/Repos/coherent-video-guide

# Create the venv
python3.12 -m venv .venv-wsl

# Activate it
source .venv-wsl/bin/activate
```

You should see `(.venv-wsl)` in your shell prompt.

## Install Python Dependencies

With the venv activated, install all service dependencies:

```bash
# All three services at once
pip install \
  -r backend/requirements.txt \
  -r copilot/requirements.txt \
  -r pipeline/requirements.txt

# python-dotenv for loading .env files
pip install python-dotenv
```

Or install only what you need:

```bash
# Backend only
pip install -r backend/requirements.txt python-dotenv

# Bot only
pip install -r copilot/requirements.txt python-dotenv

# Pipeline only
pip install -r pipeline/requirements.txt python-dotenv
```

## Configure Environment Variables

1. Log in to Azure:
   ```bash
   az login
   ```

2. Export environment variables from your Azure deployment:
   ```bash
   source <(bash backend/scripts/export_foundry_env.sh --resource-group <your-rg>)
   ```

3. Or manually create `.env` files in `backend/` and `copilot/`:
   ```bash
   cp backend/.env.example backend/.env   # if template exists
   cp copilot/.env.example copilot/.env
   # Edit the files and fill in your Azure resource values
   ```

## Run Services

Each service runs in its own terminal with the venv activated.

### Backend API

```bash
source .venv-wsl/bin/activate
cd backend
export PORT=8000
python app.py
```

### Teams Bot

```bash
source .venv-wsl/bin/activate
cd copilot
export SKIP_AGENT_INIT=1   # skip AI Foundry agent init for local dev
export PORT=3978
python app.py
```

### Video Indexer Pipeline

```bash
source .venv-wsl/bin/activate
cd pipeline
source <(bash ../backend/scripts/export_foundry_env.sh --resource-group <your-rg>)
python video_indexer_pipeline.py --resource-group <your-rg> --verbose
```

### Frontend (Node.js — no venv needed)

```bash
cd frontend
npm install   # first time only
npm run dev
# Open http://localhost:5173
```

## VS Code Integration

To use the `.venv-wsl` interpreter in VS Code:

1. Open the project with **Remote - WSL** (`Ctrl+Shift+P` → "WSL: Open Folder in WSL")
2. Open the Command Palette (`Ctrl+Shift+P`) → **"Python: Select Interpreter"**
3. Choose the interpreter at `.venv-wsl/bin/python`
4. VS Code will use this for IntelliSense, linting, and debugging

You can also set this in `.vscode/settings.json` (workspace):
```json
{
  "python.defaultInterpreterPath": "${workspaceFolder}/.venv-wsl/bin/python"
}
```

## Updating Dependencies

When `requirements.txt` files change, update the venv:

```bash
source .venv-wsl/bin/activate
pip install \
  -r backend/requirements.txt \
  -r copilot/requirements.txt \
  -r pipeline/requirements.txt
```

## Troubleshooting

| Problem | Solution |
|---------|----------|
| `python3.12: command not found` | Install Python 3.12 via deadsnakes PPA (see Prerequisites) |
| `pip install` fails with "externally-managed-environment" | Make sure you activated the venv first: `source .venv-wsl/bin/activate` |
| `az login` hangs in WSL | Try `az login --use-device-code` |
| Permission errors on `/mnt/c/...` | Add `[automount] options = "metadata"` to `/etc/wsl.conf` and restart WSL |
| Module not found at runtime | Verify the venv is activated (`which python` should show `.venv-wsl/bin/python`) |
| ffmpeg not found (pipeline) | `sudo apt install -y ffmpeg` |

## Notes

- The `.venv-wsl/` directory is git-ignored (see `.gitignore`).
- This venv is separate from any `.venv` you might create on Windows natively. The `-wsl` suffix makes it clear which environment you're using.
- For a fully containerized setup with zero local tool installation, use the [Dev Container](../.devcontainer/SETUP.md) instead.
