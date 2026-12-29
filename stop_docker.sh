#!/bin/bash
# Stop and remove the workspace container. This ends every pane and agent
# inside it. Volumes (herdr layout and config, sshd host key) are kept, so the
# next start restores the workspaces and resumes the agent conversations.
cd "$(dirname "$0")"

export PROJECTS_DIR="${PROJECTS_DIR:-$HOME/projects}"

docker compose down
