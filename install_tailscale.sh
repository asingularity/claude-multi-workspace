#!/bin/bash
# One-time host setup: install Tailscale and join the tailnet, so the
# workstation is reachable from your other devices. Safe to re-run.
set -e

curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up
