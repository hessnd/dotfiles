#!/usr/bin/env bash
set -e

DOTFILES="$HOME/dotfiles"
NU_CONFIG_DIR="$HOME/Library/Application Support/nushell"

echo "==> Homebrew packages"
brew install nushell git node neovim lua lua-language-server zoxide fzf bat lazygit btop

echo "==> Symlinking dotfiles"
mkdir -p "$HOME/.config" "$NU_CONFIG_DIR"
ln -sfn "$DOTFILES/nushell/config.nu" "$NU_CONFIG_DIR/config.nu"
ln -sfn "$DOTFILES/tmux"             "$HOME/.config/tmux"
ln -sfn "$DOTFILES/lazygit"          "$HOME/.config/lazygit"
ln -sfn "$DOTFILES/nvim"             "$HOME/.config/nvim"
ln -sfn "$DOTFILES/ghostty"          "$HOME/.config/ghostty"
ln -sfn "$DOTFILES/btop"             "$HOME/.config/btop"
ln -sfn "$DOTFILES/rex"              "$HOME/.config/rex"

echo "==> Regenerating zoxide integration"
zoxide init nushell > "$DOTFILES/nushell/zoxide.nu"

echo "==> Making nushell the default shell"
NU_BIN="$(command -v nu)"
grep -qxF "$NU_BIN" /etc/shells || echo "$NU_BIN" | sudo tee -a /etc/shells >/dev/null
[ "$SHELL" = "$NU_BIN" ] || chsh -s "$NU_BIN"

echo "==> Global npm tools"
npm install -g @fsouza/prettierd eslint_d typescript-language-server

echo "done! open a new terminal to land in nushell."
