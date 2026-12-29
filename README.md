# Agent-Multi-Workspace
## Motivation

I wanted to have a way to [relatively] safely use claude/codex in a dangerously-skip-permissions way across my projects, on my workstation, and to access my projects from any device at any time in a persistent manner.

## What this gives you

An nvidia and pytorch-enabled, containerized, assumed self-hosted workspace, with multiple projects. Everything runs in one container; you attach to it from a terminal on any device.

- **[herdr](https://herdr.dev)** as the workspace: one workspace per project, panes that keep running when you disconnect, and a sidebar showing which agent is working, blocked or done
- **Claude Code and Codex** via CLI in any pane, containerized
- **Attach from anywhere**: herdr's thin client on a laptop, or plain SSH from a phone
- **Plots and images in the terminal** via `icat` (kitty graphics)
- **zsh + [Oh My Zsh](https://ohmyz.sh)** as the shell
- **Git configured** via proper ssh mounts
- **GPU access** for PyTorch / CUDA work

There is no browser UI, no open port and no password: access is SSH over Tailscale.

## Prerequisites

- Docker with Compose
- NVIDIA GPU + drivers (for GPU access)
- Tailscale account (or any other way to SSH into the workstation)

## Setup

### 1. Projects folder

By default, `~/projects` is mounted into the container. To use a different folder:

```bash
export PROJECTS_DIR=/path/to/your/projects
```

The folder is mounted at the same absolute path inside the container so that Claude Code's chat history (which is indexed by project path) stays linked correctly.

### 2. Install Tailscale

```bash
./install_tailscale.sh
```

This installs Tailscale (if not already installed) and joins your tailnet, so your other devices can reach the workstation.

### 3. Claude token (optional, recommended)

Copy `.env.example` to `.env` next to `docker-compose.yml` and fill in the Claude token described [below](#known-issue-frequent-logouts-with-multiple-sessions); compose reads it automatically and it is gitignored. Use the same values on every start: a different value makes compose recreate the container, which stops everything running inside it.

### 4. Start the container

```bash
./start_docker.sh
```

This builds the image (if needed) and starts the container. Subsequent runs reuse cached layers.

### 5. Connect

**On the workstation itself, or over plain SSH** (phone, tablet, any machine):

```bash
ssh <workstation>
~/projects/<this-repo>/connect_to_docker.sh
```

herdr fills the terminal. Detach with `ctrl+b` then `q`, or just close the terminal; everything keeps running.

**From your laptop, with herdr's thin client** (recommended): see [Connect from your laptop](#connect-from-your-laptop).

### 6. Stop

```bash
./stop_docker.sh
```

## Connect from your laptop

The thin client draws herdr's UI on your laptop and talks to the server in the container over SSH. Compared with plain SSH it adds pasting images from the laptop's clipboard into an agent.

The container runs its own small SSH server for this. It listens only on the workstation's loopback address and accepts only the keys in the workstation's `~/.ssh/authorized_keys`, so the laptop hops through the workstation to reach it.

One-time setup, all on the laptop. `<workstation>` below is whatever you type after `ssh` to reach the workstation, for example `you@my-host` (its Tailscale name).

1. **An SSH key that the workstation accepts.** You need this even if `ssh <workstation>` already works without one: Tailscale SSH lets you in keyless, but the container's SSH server only accepts keys.

   ```bash
   ls ~/.ssh/id_ed25519.pub || ssh-keygen -t ed25519
   cat ~/.ssh/id_ed25519.pub | ssh <workstation> 'mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys'
   ```

   The second line appends your public key to the workstation's `~/.ssh/authorized_keys`; nothing else there is changed, and no container restart is needed.

2. **If the key has a passphrase, let the laptop remember it.** Each attach opens two SSH connections (to the workstation, then to the container), and herdr also connects in the background where it cannot show a passphrase prompt.

   ```bash
   ssh-add --apple-use-keychain ~/.ssh/id_ed25519    # macOS; on Linux: ssh-add ~/.ssh/id_ed25519
   ```

   On macOS, add this to `~/.ssh/config` so the key is loaded again after a reboot:

   ```text
   Host *
       AddKeysToAgent yes
       UseKeychain yes
   ```

3. **An SSH alias for the container.** Add to `~/.ssh/config`:

   ```text
   Host workspace
       HostName 127.0.0.1
       Port 2222
       User coder
       ProxyJump <workstation>
   ```

   `127.0.0.1` is correct: the connection first hops to the workstation, and from there the container's SSH server is on the loopback address.

   Check it with `ssh workspace`. The first time it asks you to confirm a new host fingerprint; after that you should land in a zsh prompt as `coder`, with no passphrase prompt. If the workstation refuses the jump, replace the `ProxyJump` line with `ProxyCommand ssh <workstation> nc 127.0.0.1 2222`.

4. **herdr, and a terminal that can show images.**

   ```bash
   curl -fsSL https://herdr.dev/install.sh | sh
   ```

   This is the same `herdr` program that runs in the container; started with `--remote` it only draws the UI locally. For inline images use [kitty](https://sw.kovidgoyal.net/kitty/) or [Ghostty](https://ghostty.org) as the terminal app.

From then on, the whole workspace is one command:

```bash
herdr --remote workspace
```

The laptop's herdr and the container's herdr do not have to be the same version. If the client ever offers to install or replace herdr on the remote side, answer no and rebuild the image with a newer `HERDR_VERSION` instead (see [Rebuilding](#rebuilding)).

The port is `WORKSPACE_SSH_PORT` (default 2222) if something else on the workstation already uses it.

## Working in herdr

herdr is mouse-first: click workspaces in the sidebar, right-click for menus, drag borders to resize. `ctrl+b` then `?` lists the keyboard shortcuts.

- **One workspace per project.** From any pane:

  ```bash
  ws              # list the project folders
  ws my-project   # open that project as a workspace, or jump to it if it is open
  ```

- **Start an agent** by typing `claude` or `codex` in a pane. The sidebar picks it up and shows its state.
- **Look at a plot:** `icat results/plot.png` (short for `kitten icat`). This needs kitty or Ghostty on the device you attach from.
- **Shell helpers** from the [herdr plugin for Oh My Zsh](https://github.com/robbyrussell/herdr-ohmyzsh): `hsplit`, `htab`, `hagent`; commands that run longer than ten seconds show in the sidebar like an agent.

The shell config is `zshrc` in this repo (baked into the image). herdr's own config is `~/.config/herdr/config.toml` inside the container; it lives in a Docker volume and survives rebuilds.

## Claude Code

### Authentication

Log in from any pane:

```bash
claude login
```

It will print an OAuth URL — open it in any browser. The credential persists in your host's `~/.claude/`.

### Known issue: frequent logouts with multiple sessions

OAuth refresh tokens are single-use. When multiple concurrent Claude sessions share
the same `~/.claude/.credentials.json`, they race to refresh the token — one session
wins, the rest get 401 errors and force re-login. This is a [known upstream bug](https://github.com/anthropics/claude-code/issues/24317) with several open issues (#37678, #36911).

**Workaround 1 - use long-lived auth token. Put it in `.env`, or export before starting docker:**

```bash
export CLAUDE_CODE_OAUTH_TOKEN="..."      # recommended: long-lived subscription token (run `claude setup-token` to generate)
```

**Workaround 2 — use an API key instead of OAuth:**

If you have access to the [Claude Console](https://console.anthropic.com/), set `ANTHROPIC_API_KEY`
the same way. This bypasses OAuth entirely and has no refresh race. Note: this uses
API billing, not your subscription quota.

```bash
export ANTHROPIC_API_KEY="sk-ant-..."
```

### Running with full permissions

Panes run as a non-root `coder` user, so `--dangerously-skip-permissions` works:

```bash
claude --dangerously-skip-permissions
```

This gives Claude full autonomy — no prompts for file edits, shell commands, web searches, etc.

### Existing sessions

Your host's `~/.claude` and `~/.claude.json` are bind-mounted into the container, so existing chat history and auth carry over. Claude indexes sessions by absolute project path, which is why the projects folder is mounted at the same path inside the container.

**Note:** Don't run Claude on the same project from host and container simultaneously — this can cause file contention.

## Codex and GitHub CLI

`codex` (OpenAI Codex CLI) and `gh` (GitHub CLI) are installed in the image and usable by the `coder` user, so a Claude session running inside the container can call them. Their state is bind-mounted from the host (`~/.codex` and `~/.config/gh`), so a login done on either side is shared and survives container rebuilds.

Log in once, from any pane:

```bash
gh auth login -h github.com -p ssh --skip-ssh-key -w -s repo   # prints a one-time code; open the URL on any device
codex login                                                     # OAuth flow via http://localhost:1455
```

`codex login` needs a browser on the host itself: the container shares the host's network, so `localhost:1455` reaches it. From another machine, forward the port first (`ssh -L 1455:localhost:1455 <host>`) and open the printed URL there. Alternatives: `codex login --with-api-key` reads an OpenAI API key from stdin, or simply log in on the host, since the directory is shared.

## Session persistence

The herdr server inside the container owns every pane. **Closing your terminal, losing the network or putting the laptop to sleep doesn't stop anything**; attach again and it is all still there.

Restarting the container (or the host) does stop the running processes. herdr then restores the workspaces, tabs and panes, and resumes each Claude and Codex conversation in the pane it was in. The resume part relies on a small `SessionStart` hook that the container installs into `~/.claude/settings.json` and `~/.codex/hooks.json` at startup. Those folders are shared with the host; outside a herdr pane the hook does nothing. Set `HERDR_INTEGRATIONS=0` in the container's environment to skip installing it, and resume by hand with `claude --continue`.

### After a host reboot

The container comes back on its own (`restart: unless-stopped`). The SSH agent inside it is unavailable until you log in and run `./start_docker.sh` again, which recreates the agent socket in place (passphrase asked once per boot).

## Git

Git config and SSH keys are mounted read-only from the host. Push, pull, and clone work out of the box — no additional setup needed inside the container.

Passphrase-protected keys are served by a dedicated `ssh-agent` that `start_docker.sh` runs on the host. Its socket lives in `~/.claude-workspace/` and that directory is mounted into the container, so the agent can be restarted (after a reboot, say) without restarting the container.

## Rebuilding

```bash
./stop_docker.sh
docker compose build --no-cache
./start_docker.sh
```

Tool versions are build arguments, each in its own layer so a bump is quick:

```bash
docker compose build --build-arg HERDR_VERSION=<x.y.z>
docker compose build --build-arg CODEX_VERSION=<x.y.z>
```

herdr's layout and config, the SSH host key and Claude auth persist across rebuilds (Docker volumes and host bind-mounts).

## Logs

```bash
docker logs -f claude-workspace-c
```

Startup prints which herdr integrations were installed, then the lines from the herdr server and from sshd (including every SSH login). herdr's own logs are in `~/.config/herdr/` inside the container.
