FROM nvidia/cuda:12.8.1-devel-ubuntu22.04

ENV DEBIAN_FRONTEND=noninteractive
ENV PYTHONUNBUFFERED=1

# Install Python 3.12 from deadsnakes PPA (matches host).
# The three X libraries and tmux are leftovers from the code-server era; they
# stay because touching this layer re-downloads PyTorch (multi-GB) below it.
RUN apt-get update && apt-get install -y --no-install-recommends \
    software-properties-common && \
    add-apt-repository ppa:deadsnakes/ppa && \
    apt-get update && apt-get install -y --no-install-recommends \
    python3.12 python3.12-venv python3.12-dev \
    git curl wget tmux htop jq openssh-client \
    # code-server needs these
    libx11-6 libxkbfile1 libsecret-1-0 \
    && rm -rf /var/lib/apt/lists/*

RUN update-alternatives --install /usr/bin/python3 python3 /usr/bin/python3.12 1 && \
    update-alternatives --install /usr/bin/python python /usr/bin/python3.12 1

# Bootstrap pip for 3.12
RUN curl -sS https://bootstrap.pypa.io/get-pip.py | python3.12

# Install PyTorch with CUDA 12.8
RUN pip install --no-cache-dir \
    torch==2.11.0+cu128 \
    torchaudio==2.11.0+cu128 \
    torchvision==0.26.0+cu128 \
    --index-url https://download.pytorch.org/whl/cu128

# Install remaining dependencies
RUN pip install --no-cache-dir \
    e3nn==0.5.9 \
    numpy==2.4.0 \
    scipy==1.16.3 \
    matplotlib==3.10.8 \
    PyYAML==6.0.3 \
    pytest==9.0.2 \
    line_profiler==5.0.0

# Install Node.js (used by the Codex CLI; Claude Code has its own native binary)
RUN curl -fsSL https://deb.nodesource.com/setup_20.x | bash - && \
    apt-get install -y nodejs && \
    rm -rf /var/lib/apt/lists/*

# Install Claude Code via the native installer.
# WORKDIR must be set before running — installing from / causes the installer
# to scan the whole filesystem and hang (per Anthropic's Docker troubleshooting).
# The installer drops the binary at ~/.local/bin/claude; symlink into /usr/local/bin
# so it's on PATH for all users (root, coder) without further setup.
WORKDIR /tmp
RUN curl -fsSL https://claude.ai/install.sh | bash && \
    ln -s /root/.local/bin/claude /usr/local/bin/claude

# Install gosu for dropping privileges
RUN apt-get update && apt-get install -y --no-install-recommends gosu && rm -rf /var/lib/apt/lists/*

# Create non-root user (Claude Code refuses --dangerously-skip-permissions as root)
# UID must match host user so bind-mounted files (~/.claude) are accessible
ARG HOST_UID=1000
RUN useradd -m -s /bin/bash -u ${HOST_UID} coder

# CLIs for the agents: GitHub CLI (apt repo) and OpenAI Codex CLI (npm, global
# so it is on PATH for coder), plus bubblewrap for Codex's Linux sandbox. Both
# CLIs log in as coder; their state lives in ~/.codex and ~/.config/gh, which
# docker-compose.yml bind-mounts from the host.
# Same layer: zsh (coder's shell), an SSH server (herdr's thin client attaches
# through it) and kitty's terminfo entry (TERM=xterm-kitty over plain SSH).
# The host keys apt generates are deleted: the entrypoint creates the real one
# in a volume, so it survives rebuilds.
RUN mkdir -p -m 755 /etc/apt/keyrings && \
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /etc/apt/keyrings/githubcli-archive-keyring.gpg && \
    chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg && \
    echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list && \
    apt-get update && apt-get install -y --no-install-recommends gh bubblewrap \
        zsh openssh-server kitty-terminfo && \
    rm -f /etc/ssh/ssh_host_* && \
    rm -rf /var/lib/apt/lists/*

# Separate layer so a new Codex only rebuilds from here down:
#   docker compose build --build-arg CODEX_VERSION=<x.y.z>
ARG CODEX_VERSION=latest
RUN npm install -g @openai/codex@${CODEX_VERSION}

# herdr: the terminal workspace manager that owns every pane and shows which
# agent is working, blocked or done (https://herdr.dev). It replaces code-server
# and tmux. Pinned; bump with
#   docker compose build --build-arg HERDR_VERSION=<x.y.z>
# The Mac/Linux thin client does not have to be the same version.
ARG HERDR_VERSION=0.9.5
RUN curl -fsSL -o /usr/local/bin/herdr \
        "https://github.com/herdrdev/herdr/releases/download/v${HERDR_VERSION}/herdr-linux-x86_64" && \
    chmod 755 /usr/local/bin/herdr && herdr --version

# kitten (standalone part of the kitty terminal): `kitten icat plot.png` draws
# an image in a pane when the terminal you attach from is kitty or Ghostty.
ARG KITTY_VERSION=0.51.1
RUN curl -fsSL -o /usr/local/bin/kitten \
        "https://github.com/kovidgoyal/kitty/releases/download/v${KITTY_VERSION}/kitten-linux-amd64" && \
    chmod 755 /usr/local/bin/kitten && kitten --version

# zsh + Oh My Zsh for coder, with the herdr plugin for Oh My Zsh (slow shell
# commands show in the sidebar; hsplit/htab/hagent helpers). ~/.config is
# created here so the mounts below it get a coder-owned parent.
ARG HERDR_OMZ_REF=bbc072ada531e6306276900a866a4b44a9b92e74
RUN usermod -s /usr/bin/zsh coder && \
    git clone --depth 1 https://github.com/ohmyzsh/ohmyzsh.git /home/coder/.oh-my-zsh && \
    git clone https://github.com/robbyrussell/herdr-ohmyzsh.git /home/coder/.oh-my-zsh/custom/plugins/herdr && \
    git -C /home/coder/.oh-my-zsh/custom/plugins/herdr checkout -q "${HERDR_OMZ_REF}" && \
    mkdir -p /home/coder/.config/herdr /etc/ssh/hostkeys && \
    chown -R coder:coder /home/coder/.oh-my-zsh /home/coder/.config
COPY --chown=coder:coder zshrc /home/coder/.zshrc

# SSH server config (loopback only, keys only) and the `ws` project switcher
COPY sshd_config /etc/ssh/sshd_workspace.conf
COPY ws.sh /usr/local/bin/ws

# Entrypoint: prepares coder's home, then supervises the herdr server and sshd
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh /usr/local/bin/ws

# UTF-8 for zsh themes and herdr's UI
ENV LANG=C.UTF-8

WORKDIR /workspace

ENTRYPOINT ["/entrypoint.sh"]
