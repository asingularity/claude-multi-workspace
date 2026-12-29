#!/bin/bash
# Attach to the workspace from a shell on the host, or over plain SSH (phone,
# tablet, any machine without herdr installed).
#   ./connect_to_docker.sh          # open herdr; detach with ctrl+b then q
#   ./connect_to_docker.sh shell    # plain zsh as coder, outside herdr
CONTAINER=claude-workspace-c

# Docker's default detach sequence starts with ctrl-p, which makes every
# ctrl-p in the terminal lag by one keypress. Move it out of the way.
ARGS=(-it -u coder -e TERM -e COLORTERM --detach-keys='ctrl-^,ctrl-^')

if [ "$1" = "shell" ]; then
    exec docker exec "${ARGS[@]}" "$CONTAINER" zsh
fi
exec docker exec "${ARGS[@]}" "$CONTAINER" herdr
