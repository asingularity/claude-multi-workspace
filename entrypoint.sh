#!/bin/bash
# Container entrypoint. Runs as root: prepares the coder user's home, then
# supervises the two long-running services:
#   - the herdr server (as coder): owns every pane, shell and agent
#   - sshd on the host's loopback: lets herdr's thin client attach
set -e

CODER_HOME="/home/coder"
SSH_PORT="${SSH_PORT:-2222}"

# Trust all mounted directories (host user owns them, container runs as root)
git config --system --add safe.directory '*'

# Copy SSH keys from staging mount and fix permissions for the coder user.
# -T copies the *contents* into .ssh even when .ssh already exists (container
# restart); plain -r would nest a second copy at .ssh/ssh-host/.
if [ -d /etc/ssh-host ]; then
    cp -rT /etc/ssh-host "$CODER_HOME/.ssh"
    chmod 700 "$CODER_HOME/.ssh"
    chmod 600 "$CODER_HOME/.ssh"/* 2>/dev/null || true
    [ -f "$CODER_HOME/.ssh/config" ] && chmod 600 "$CODER_HOME/.ssh/config"
    chmod 644 "$CODER_HOME/.ssh"/*.pub 2>/dev/null || true
    chown -R coder:coder "$CODER_HOME/.ssh"
fi

# Allow coder to traverse /root so symlinks into it work
chmod 711 /root

# Link host gitconfig for the coder user
ln -sf /root/.gitconfig "$CODER_HOME/.gitconfig" 2>/dev/null || true

# Docker creates missing mount points (and their parents) as root; make sure
# coder owns ~/.config and the herdr state volume mounted inside it.
mkdir -p "$CODER_HOME/.config/herdr"
chown coder:coder "$CODER_HOME/.config" "$CODER_HOME/.config/herdr"

# Link Claude config for the coder user
ln -sfn /root/.claude "$CODER_HOME/.claude" 2>/dev/null || true
ln -sf /root/.claude.json "$CODER_HOME/.claude.json" 2>/dev/null || true

# Symlink so `cd /workspace` still works as a convenience alias. The Dockerfile's
# WORKDIR created /workspace as a real (empty) directory and it is this shell's
# cwd; leave it before removing it, or every child process inherits a deleted
# cwd (Node dies with "process.cwd failed ... uv_cwd").
cd /
[ -d /workspace ] && [ ! -L /workspace ] && rmdir /workspace 2>/dev/null || true
ln -sfn "${PROJECTS_DIR}" /workspace 2>/dev/null || true

# --- herdr ---------------------------------------------------------------------
# First start only: a minimal config in the state volume. After that the file
# is yours (edit it from a pane, then `herdr server reload-config`).
HERDR_CONFIG="$CODER_HOME/.config/herdr/config.toml"
if [ ! -e "$HERDR_CONFIG" ]; then
    cat > "$HERDR_CONFIG" <<'EOF'
# Written once by the container entrypoint; edit freely.
# Full list of settings: herdr --default-config
onboarding = false

[terminal]
default_shell = "zsh"

[update]
# The image pins herdr's version (HERDR_VERSION in the Dockerfile), so don't
# ask herdr.dev about newer ones. Agent-detection updates stay on.
version_check = false
EOF
    chown coder:coder "$HERDR_CONFIG"
fi

as_coder() {
    gosu coder env HOME="$CODER_HOME" USER=coder LOGNAME=coder SHELL=/usr/bin/zsh "$@"
}

# Hooks that tell herdr which conversation runs in which pane, so it can resume
# them after a restart. They are written into ~/.claude and ~/.codex, which are
# shared with the host, so the hook command must use a path that exists on both
# sides: the host's own paths, recreated here as symlinks. On the host the hook
# then runs and exits silently (it only acts inside a herdr pane).
# Skip all of this with HERDR_INTEGRATIONS=0.
if [ "${HERDR_INTEGRATIONS:-1}" != "0" ]; then
    integ_env=()
    if [ -n "$HOST_HOME" ] && [ "$HOST_HOME" != "$CODER_HOME" ] && [ "$HOST_HOME" != /root ]; then
        mkdir -p "$HOST_HOME"
        [ -e "$HOST_HOME/.claude" ] || ln -s /root/.claude "$HOST_HOME/.claude"
        [ -e "$HOST_HOME/.codex" ]  || ln -s "$CODER_HOME/.codex" "$HOST_HOME/.codex"
        integ_env=(CLAUDE_CONFIG_DIR="$HOST_HOME/.claude" CODEX_HOME="$HOST_HOME/.codex")
    fi
    for agent in claude codex; do
        as_coder env "${integ_env[@]}" herdr integration install "$agent" >/dev/null 2>&1 \
            && echo "herdr integration installed: $agent" \
            || echo "herdr integration NOT installed: $agent (resume by hand with --continue / resume)"
    done
fi

supervise_herdr() {
    set +e
    cd "${PROJECTS_DIR:-$CODER_HOME}" 2>/dev/null || cd "$CODER_HOME"
    while true; do
        # setsid: herdr's thin client only attaches to a server that leads its
        # own session (one that cannot be taken down by a closing terminal).
        setsid -w gosu coder env HOME="$CODER_HOME" USER=coder LOGNAME=coder SHELL=/usr/bin/zsh herdr server
        echo "herdr server stopped (exit $?) - restarting in 2s"
        sleep 2
    done
}

# --- sshd ----------------------------------------------------------------------
# SSH sessions do not inherit the container's environment. pam_env reads
# /etc/environment for them, so a plain `ssh` shell gets the same PATH, CUDA
# variables and Claude token as a herdr pane. Root-only: it holds the token.
env | grep -E '^(PATH|LD_LIBRARY_PATH|LANG|PROJECTS_DIR|PYTHONUNBUFFERED|CLAUDE_CODE_OAUTH_TOKEN|ANTHROPIC_API_KEY|NVIDIA_[A-Z_]+|CUDA_[A-Z_]+|NV_[A-Z_]+)=.' \
    > /etc/environment || true
chmod 600 /etc/environment

mkdir -p /run/sshd /etc/ssh/hostkeys
if [ ! -f /etc/ssh/hostkeys/ssh_host_ed25519_key ]; then
    ssh-keygen -q -t ed25519 -N '' -C workspace-container -f /etc/ssh/hostkeys/ssh_host_ed25519_key
fi
if [ ! -s /etc/ssh-host/authorized_keys ]; then
    echo "NOTE: ~/.ssh/authorized_keys on the host is empty - herdr's thin client cannot log in"
    echo "      until your laptop's public key is in it (see README, 'Connect from your laptop')."
fi

supervise_sshd() {
    set +e
    while true; do
        /usr/sbin/sshd -D -e -f /etc/ssh/sshd_workspace.conf -p "$SSH_PORT"
        echo "sshd stopped (exit $?) - restarting in 5s"
        sleep 5
    done
}

# On `docker stop`, forward SIGTERM to everything so the herdr server (and the
# panes it owns) shut down cleanly instead of waiting for Docker's SIGKILL.
trap 'echo "Shutting down..."; kill -TERM -- -1 2>/dev/null; wait; exit 0' TERM INT

supervise_herdr &
supervise_sshd &

echo "========================================"
echo "  herdr server running as coder"
echo "  sshd for the thin client: 127.0.0.1:${SSH_PORT} (keys only)"
echo "  On the host:   ./connect_to_docker.sh"
echo "  From a laptop: herdr --remote <ssh-alias>   (see README)"
echo "========================================"

# Keep the container alive (the supervisors never exit on their own)
wait
