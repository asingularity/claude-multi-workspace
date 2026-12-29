# zsh config for the coder user. Baked into the image as /home/coder/.zshrc:
# edit this file in the repo and rebuild; edits made inside the container are
# lost when it is recreated.

export ZSH="$HOME/.oh-my-zsh"
ZSH_THEME="robbyrussell"

# Oh My Zsh is updated by rebuilding the image, not from inside the container.
zstyle ':omz:update' mode disabled

# herdr = the Oh My Zsh plugin for herdr (custom/plugins/herdr): completions,
# slow commands in the sidebar, hsplit / htab / hagent helpers.
plugins=(git herdr)

source "$ZSH/oh-my-zsh.sh"

# Show an image in the pane (needs kitty or Ghostty on the device you attach from)
alias icat='kitten icat'
