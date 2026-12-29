# EEVIAC (Claude-Multi-Workspace) — notes for agents

Single-container dev workspace: herdr (terminal workspace manager for coding
agents) + Claude Code + Codex + CUDA/PyTorch, reached over SSH (Tailscale). One
host, one container, host networking. Read this file first; `README.md` is the
user-facing setup guide. There is no test suite and no CI.

## Layout

| File | Role |
|---|---|
| `Dockerfile` | nvidia/cuda base, Python 3.12 (deadsnakes), PyTorch, Node 20 (for Codex), Claude Code (native installer, symlinked to `/usr/local/bin/claude`), `coder` user (UID = `HOST_UID` build arg), GitHub CLI + zsh + openssh-server, Codex CLI (`CODEX_VERSION`, default latest), herdr (`HERDR_VERSION`, pinned), `kitten` (`KITTY_VERSION`), Oh My Zsh + its herdr plugin (`HERDR_OMZ_REF`) |
| `docker-compose.yml` | service `dev` → container `claude-workspace-c`, image `<checkout folder>-dev`; bind mounts (incl. `~/.claude-workspace` for the SSH agent socket), volumes `herdr-state` and `ssh-hostkeys`, all GPUs, `network_mode: host`, `init: true`, `restart: unless-stopped` |
| `entrypoint.sh` | runs as root: copies SSH keys for `coder`, symlinks git/Claude config, writes herdr's first config, installs herdr's Claude/Codex hooks, writes `/etc/environment`, then supervises `herdr server` (as `coder`) and `sshd` |
| `sshd_config` | the container's SSH server: `127.0.0.1` only, keys only, user `coder` only, `AuthorizedKeysFile /etc/ssh-host/authorized_keys` (the host's own file, read live) |
| `zshrc` | `coder`'s `.zshrc` (Oh My Zsh, `herdr` plugin, `icat` alias); baked into the image |
| `ws.sh` | `ws [project]`: open/focus the herdr workspace for a project folder |
| `start_docker.sh` / `stop_docker.sh` | the only supported way to bring the stack up/down (they export the env compose needs) |
| `connect_to_docker.sh` | `docker exec` into herdr as `coder` (`shell` argument: plain zsh) |
| `install_tailscale.sh` | one-time host setup (Tailscale) |

Untracked local files you may see: `Dockerfile_mine` (copy of an old CUDA 11.8
Dockerfile), `TODO.txt` (docker-in-docker notes; impossible here without
`SYS_ADMIN`) and `eeviac.apparmor` (unused AppArmor profile draft). Leave them
alone unless asked.

## How it runs

- The host projects folder (`$PROJECTS_DIR`, default `~/projects`) is mounted
  at the **same absolute path** so Claude Code's per-project history lines up.
  `/workspace` inside the container is a symlink to it.
- Host `~/.claude`, `~/.claude.json`, `~/.gitconfig`, `~/.ssh` are mounted in;
  `coder` reaches them via symlinks into `/root` (`chmod 711 /root`).
- **herdr** is the only UI. `herdr server` runs headless as `coder`, started by
  the entrypoint so every pane inherits the container's environment (Claude
  token, CUDA paths, `SSH_AUTH_SOCK`). Panes are zsh shells as `coder`, so
  `claude --dangerously-skip-permissions` works (it refuses to run as root).
  State (config, saved layout, logs, the server's sockets) is in the
  `herdr-state` volume at `/home/coder/.config/herdr`.
- Clients attach in two ways: `connect_to_docker.sh` (`docker exec … herdr`),
  or herdr's thin client from another machine (`herdr --remote <alias>`), which
  logs in through the container's sshd and runs `herdr` there.
- sshd listens on `127.0.0.1:${WORKSPACE_SSH_PORT:-2222}`. Host networking
  makes that the *host's* loopback, so remote clients hop through the host
  (`ProxyJump`). SSH sessions get their environment from `/etc/environment`
  (pam_env; root-only file because it holds the Claude token).
- herdr's Claude/Codex integrations (session-resume hooks) are installed at
  every start into the shared `~/.claude` and `~/.codex`. The entrypoint
  symlinks `$HOST_HOME/.claude` and `$HOST_HOME/.codex` inside the container
  and installs with `CLAUDE_CONFIG_DIR`/`CODEX_HOME` pointing there, so the
  hook path stored in `settings.json` is valid on the host too (where the hook
  exits silently).
- SSH agent for git: `start_docker.sh` runs a dedicated `ssh-agent -a
  ~/.claude-workspace/ssh-agent.sock` on the host; compose mounts the directory at
  `/run/ssh-agent` and sets `SSH_AUTH_SOCK` to the socket inside it.
- `gh` and `codex` state: host `~/.codex` and `~/.config/gh` are bind-mounted
  into `/home/coder`, so logins are shared with the host and survive rebuilds.
  Docker creates missing bind sources root-owned, which breaks logins;
  `start_docker.sh` pre-creates `~/.claude-workspace`, `~/.codex`, `~/.config/gh`.
- Host networking, so there is no port mapping.

## Operating it

```bash
./start_docker.sh            # sudo tailscale up → ssh-agent → build (cached) → up -d
./start_docker.sh --fresh    # rebuild without cache first
./stop_docker.sh             # compose down — stops every pane and agent
./connect_to_docker.sh       # attach to herdr as coder (detach: ctrl+b q)
./connect_to_docker.sh shell # plain zsh as coder
docker logs -f claude-workspace-c
```

Health checks:

```bash
docker ps --filter name=claude-workspace-c
docker exec -u coder claude-workspace-c herdr status          # server running, versions
docker exec -u coder claude-workspace-c herdr workspace list
docker exec -u coder claude-workspace-c herdr agent list      # what herdr thinks each agent is doing
ss -tlnp | grep 2222                                           # container sshd on host loopback
docker exec claude-workspace-c python3 -c 'import torch; print(torch.__version__, torch.cuda.is_available())'
docker exec claude-workspace-c ps -eo pid,sid,user,etime,cmd  # herdr server, sshd, panes
```

The `herdr` CLI (workspace/tab/pane/agent subcommands, JSON output) works from
any pane and from `docker exec -u coder`. Docs: https://herdr.dev/tui/docs/ ;
do not guess flags or config keys, check `herdr --help` / `herdr --default-config`.

## Gotchas (all observed in practice)

1. **Compose env must be identical on every invocation.** `PROJECTS_DIR`,
   `CLAUDE_CODE_OAUTH_TOKEN`, `HOST_UID`, `HOME` and `WORKSPACE_SSH_PORT` are
   baked into the container config. A different value makes compose *recreate*
   the container (every pane and agent stops). Use the scripts and a
   gitignored `.env` next to `docker-compose.yml` (template: `.env.example`;
   `start_docker.sh` refuses to run while it still says `CHANGE-ME`). Never
   run bare `docker compose up` from a fresh shell.
2. **After a host reboot the container auto-restarts, but its SSH agent is
   dead** until the user logs in and runs `./start_docker.sh`, which recreates
   the socket in place (directory mount, so no container restart). Do not go
   back to bind-mounting the agent socket itself: the keyring socket under
   `/run/user/<uid>/` does not exist at boot, Docker created a directory
   there, runc refused to mount a directory onto a socket file, and the
   container never came back after reboots. If `~/.claude-workspace` is ever created
   by Docker (root-owned) because compose ran before `start_docker.sh`, the
   script stops with a `chown` hint.
3. **`herdr server` must lead its own session** (`setsid` in the entrypoint).
   herdr's thin client checks `getsid(0) == getpid()` on the server and
   otherwise refuses to attach until the server is restarted ("may not survive
   SSH connection loss"), which would stop every pane.
4. **Restarting the container or the herdr server stops every pane.** herdr
   restores the layout and resumes agent conversations afterwards, but running
   jobs are gone. There is nothing lighter to restart: avoid both while work
   is running. `herdr server reload-config` applies config edits without it.
5. **Never expose herdr's socket** (`herdr-state` volume) to the host or to
   another container: whoever reaches it can type into every pane.
6. **Do not let the thin client "install or update" herdr on the remote.** It
   would put a second binary in `~/.local/bin` (lost on recreate) and restart
   the server. Bump `HERDR_VERSION` and rebuild instead.
7. **The container's sshd trusts the host's `~/.ssh/authorized_keys`**, read
   live through the `:ro` mount, so adding a key needs no restart. sshd's
   StrictModes requires that file and `~/.ssh` to be owned by the host user
   and not group/world-writable. If the file is empty (Tailscale SSH needs no
   keys), the thin client cannot log in; the entrypoint logs a note.
8. `entrypoint.sh` runs with `set -e`; keep background work inside functions
   that call `set +e` (see `supervise_herdr`, `supervise_sshd`).
9. PID 1's child starts with cwd `/workspace` (Dockerfile `WORKDIR`), which the
   entrypoint replaces with a symlink. It must `cd /` first: removing the cwd
   makes every child inherit a deleted directory (Node died at startup with
   `process.cwd failed ... uv_cwd` when it did not).
10. **Do not edit the first `apt-get` layer of the Dockerfile** (or anything
    above the PyTorch layer) casually: it re-downloads PyTorch (multi-GB).
    That is why three unused X libraries and tmux are still installed there.

## Branches

- `main`: CUDA 12.8.1 / torch 2.11.0+cu128 (RTX 5070 Ti, driver 580), with
  code-server + tmux as the UI.
- `feature/herdr`: same base; code-server, tmux sessions and the HTTPS
  certificate machinery replaced by herdr + sshd.
- `feature/1080ti`: CUDA 11.8 / torch 2.7.1 (for driver 535).

Match the CUDA base image to the host driver (`nvidia-smi` header) before
building; the `nvidia/cuda` image's `NVIDIA_REQUIRE_CUDA` enforces it.

## Verifying a change

For script/entrypoint edits: `bash -n <file>`, then `docker compose build`
(fast: the `COPY`s are the last layers). Test without touching the running
container by starting the image under another name with scratch mounts and no
GPU, for example:

```bash
docker run -d --name herdr-test --init -e PROJECTS_DIR=/tmp/proj \
  -v /tmp/scratch/proj:/tmp/proj -v /tmp/scratch/claude:/root/.claude \
  -v /tmp/scratch/codex:/home/coder/.codex -v /tmp/scratch/ssh:/etc/ssh-host:ro <image>
docker logs herdr-test                      # integrations, "herdr server running", sshd listening
docker exec -u coder herdr-test herdr status
docker rm -f herdr-test
```

Never mount the real `~/.claude` into a test container: the entrypoint writes
hooks into it. Default bridge networking keeps the test sshd off the host's
loopback. Dockerfile edits above the PyTorch layer trigger a multi-GB rebuild;
say so before running one.
