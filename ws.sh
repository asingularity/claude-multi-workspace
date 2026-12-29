#!/bin/bash
# ws - open a project as a herdr workspace (or jump to it if it is already open).
#   ws            list the project folders
#   ws <project>  open/focus the workspace for $PROJECTS_DIR/<project>
# Run it from any herdr pane.
set -e
root="${PROJECTS_DIR:-$HOME}"

if [ -z "$1" ]; then
    ls -1 "$root"
    exit 0
fi

name="${1%/}"
dir="$root/$name"
[ -d "$dir" ] || { echo "ws: no such project: $dir" >&2; exit 1; }

id=$(herdr workspace list 2>/dev/null |
     jq -r --arg n "$name" 'first(.result.workspaces[]? | select(.label == $n) | .workspace_id) // empty')
if [ -n "$id" ]; then
    herdr workspace focus "$id" >/dev/null
else
    herdr workspace create --cwd "$dir" --label "$name" --focus >/dev/null
fi
