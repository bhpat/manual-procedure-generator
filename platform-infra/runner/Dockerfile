###############################################################################
# GitHub Actions Self-Hosted Runner
#
# Includes: Azure CLI, Docker CLI, Node.js 20, Python 3.12, ffmpeg, git, curl
# These match the tools needed by the CI/CD pipelines in this repo.
###############################################################################
FROM ubuntu:22.04

# Avoid interactive prompts during apt installs
ENV DEBIAN_FRONTEND=noninteractive

# ── System packages ─────────────────────────────────────────────────
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      git \
      jq \
      sudo \
      unzip \
      wget \
      zip \
      ffmpeg \
      libicu70 \
      software-properties-common \
    && rm -rf /var/lib/apt/lists/*

# ── Azure CLI ───────────────────────────────────────────────────────
RUN curl -fsSL https://aka.ms/InstallAzureCLIDeb | bash

# ── Node.js 20 (for frontend builds) ───────────────────────────────
RUN curl -fsSL https://deb.nodesource.com/setup_20.x | bash - \
    && apt-get install -y nodejs \
    && rm -rf /var/lib/apt/lists/*

# ── Python 3.12 (for backend and Teams package builds) ─────────────
RUN add-apt-repository ppa:deadsnakes/ppa -y \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
       python3.12 python3.12-venv python3.12-dev python3-pip \
    && update-alternatives --install /usr/bin/python3 python3 /usr/bin/python3.12 1 \
    && update-alternatives --install /usr/bin/python python /usr/bin/python3.12 1 \
    && rm -rf /var/lib/apt/lists/*

# ── Docker CLI (for ACR builds — uses host Docker socket) ──────────
RUN curl -fsSL https://get.docker.com | sh

# ── Runner user ─────────────────────────────────────────────────────
RUN useradd -m -s /bin/bash runner \
    && usermod -aG sudo runner \
    && usermod -aG docker runner \
    && echo "runner ALL=(ALL) NOPASSWD:ALL" >> /etc/sudoers

# ── Copy scripts ────────────────────────────────────────────────────
COPY setup.sh /home/runner/setup.sh
COPY start.sh /home/runner/start.sh
RUN chmod +x /home/runner/setup.sh /home/runner/start.sh \
    && chown -R runner:runner /home/runner

USER runner
WORKDIR /home/runner

ENTRYPOINT ["/home/runner/start.sh"]
