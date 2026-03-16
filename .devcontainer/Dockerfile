###############################################################################
# Dev Container — Procedure Generation
#
# Python 3.12 base with ffmpeg, plus Node.js / Terraform / Azure CLI added
# via devcontainer features.
###############################################################################
FROM mcr.microsoft.com/devcontainers/python:1-3.12-bullseye

# System packages: ffmpeg (pipeline clip segmentation), curl, jq, build tools
RUN apt-get update && export DEBIAN_FRONTEND=noninteractive \
    && apt-get -y install --no-install-recommends \
        ffmpeg \
        curl \
        jq \
        ca-certificates \
        build-essential \
        libffi-dev \
        libssl-dev \
    && apt-get autoremove -y && apt-get clean -y \
    && rm -rf /var/lib/apt/lists/*

# Pre-install Python dependencies for all services so container start is fast.
# Each requirements.txt is copied individually to maximize Docker layer caching.
COPY backend/requirements.txt /tmp/pip-tmp/backend-requirements.txt
COPY copilot/requirements.txt /tmp/pip-tmp/copilot-requirements.txt
COPY pipeline/requirements.txt /tmp/pip-tmp/pipeline-requirements.txt

RUN pip install --no-cache-dir \
    -r /tmp/pip-tmp/backend-requirements.txt \
    -r /tmp/pip-tmp/copilot-requirements.txt \
    -r /tmp/pip-tmp/pipeline-requirements.txt \
    && rm -rf /tmp/pip-tmp

# Install python-dotenv (used across services for local dev)
RUN pip install --no-cache-dir python-dotenv
