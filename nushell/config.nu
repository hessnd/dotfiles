# =============================================================================
# Nushell configuration
#
# Source of truth: ~/dotfiles/nushell/config.nu
# Symlinked to:    ~/Library/Application Support/nushell/config.nu
#
# Ported from ~/dotfiles/zshrc. Docs: https://www.nushell.sh/book/configuration.html
# =============================================================================

use std/util "path add"

# -----------------------------------------------------------------------------
# Environment
# -----------------------------------------------------------------------------

$env.EDITOR = "nvim"
$env.VISUAL = "nvim"
$env.GIT_EDITOR = "nvim"

$env.N_PREFIX = ($env.HOME | path join ".n")            # n, the Node version manager
$env.BUN_INSTALL = ($env.HOME | path join ".bun")
$env.ZK_NOTEBOOK_DIR = ($env.HOME | path join "notebook")
$env.OPENCODE_DISABLE_CLAUDE_CODE = "1"
$env.OP_PLUGIN_ALIASES_SOURCED = "1"                    # was ~/.config/op/plugins.sh

# `path add` prepends, so the LAST entry added wins.
path add "/usr/local/bin"
path add "/opt/homebrew/bin"
path add ($env.HOME | path join "go" "bin")
path add ($env.HOME | path join ".cargo" "bin")
path add ($env.HOME | path join ".lmstudio" "bin")
path add ($env.HOME | path join ".config" "yarn" "global" "node_modules" ".bin")
path add ($env.BUN_INSTALL | path join "bin")
path add ($env.N_PREFIX | path join "bin")
path add ($env.HOME | path join ".local" "bin")
path add ($env.HOME | path join "bin")

# -----------------------------------------------------------------------------
# Shell behaviour
# -----------------------------------------------------------------------------

$env.config.show_banner = false
$env.config.edit_mode = "emacs"
$env.config.buffer_editor = "nvim"                      # ctrl+o opens the line in nvim
$env.config.error_style = "fancy"
$env.config.table.mode = "rounded"
$env.config.footer_mode = 25                            # repeat headers on tables > 25 rows
$env.config.history.file_format = "sqlite"
$env.config.history.max_size = 1_000_000
$env.config.history.isolation = true                    # per-session history, shared on search
$env.config.completions.algorithm = "fuzzy"
$env.config.completions.case_sensitive = false

# -----------------------------------------------------------------------------
# Prompt  (port of the oh-my-zsh "miloshadzic" theme)
#   cyan cwd basename · red git branch · yellow ✗ when dirty
# -----------------------------------------------------------------------------

def prompt-git [] {
    # One status call yields both the branch and the dirty flag, which is ~10ms
    # cheaper per prompt than adding a separate rev-parse in a large repo.
    # --untracked-files=no mirrors DISABLE_UNTRACKED_FILES_DIRTY from the zsh config.
    let st = (
        do --ignore-errors { ^git status --porcelain=v2 --branch --untracked-files=no }
        | complete
    )
    if $st.exit_code != 0 { return "" }

    let lines = ($st.stdout | lines)
    let head = ($lines | where {|l| $l | str starts-with "# branch.head " } | get -o 0 | default "")
    if ($head | is-empty) { return "" }

    let name = ($head | str replace "# branch.head " "")
    let branch = if $name == "(detached)" {
        ($lines | where {|l| $l | str starts-with "# branch.oid " } | get -o 0 | default ""
            | str replace "# branch.oid " "" | str substring 0..7)
    } else {
        $name
    }

    let dirty = ($lines | any {|l| not ($l | str starts-with "#") })

    $"(ansi red)($branch)(ansi reset)" + (if $dirty { $"(ansi yellow) ✗(ansi reset)" } else { "" })
}

def create-left-prompt [] {
    let dir = if $env.PWD == $nu.home-dir { "~" } else { $env.PWD | path basename }
    $"(ansi cyan)($dir)(ansi reset) (prompt-git)"
}

$env.PROMPT_COMMAND = {|| create-left-prompt }
$env.PROMPT_COMMAND_RIGHT = ""
$env.PROMPT_INDICATOR = {|| if $env.LAST_EXIT_CODE == 0 { $"(ansi green)❯ (ansi reset)" } else { $"(ansi red)❯ (ansi reset)" } }
$env.PROMPT_MULTILINE_INDICATOR = "::: "

# -----------------------------------------------------------------------------
# Aliases
# -----------------------------------------------------------------------------

# listing / navigation
alias l = ls --long --all
alias ll = ls --long
alias .. = cd ..
alias ... = cd ../..

# editors & tools
alias vim = nvim
alias lg = lazygit
alias oc = opencode
alias openai = op plugin run -- openai

# git
alias gst = git status
alias ga = git add
alias gcmsg = git commit --message
alias gco = git checkout
alias gd = git diff
alias gb = git branch
alias gp = git push
alias gl = git pull

# jumps
alias dotfiles = cd ~/dotfiles
alias dev = cd ~/developer
alias jup = cd ~/developer/jupiter
alias nuconfig = nvim ~/dotfiles/nushell/config.nu

# -----------------------------------------------------------------------------
# Commands
# -----------------------------------------------------------------------------

# Make a directory and cd into it.
def --env mkcd [dir: path] {
    mkdir $dir
    cd $dir
}

# Load KEY=VALUE pairs from an env file into the current session.
# Values that are 1Password secret references (op://...) are resolved through
# `op inject`, so this works for both ~/dotfiles/.env.op and .env.op.tpl.
def --env load-keys [
    file: string = "~/dotfiles/.env.op"   # env file to load
    --quiet (-q)                          # don't report what was loaded
] {
    let target = ($file | path expand)
    if not ($target | path exists) {
        if $quiet { return }
        error make --unspanned { msg: $"load-keys: ($target) not found" }
    }

    let raw = (open --raw $target)
    let text = if ($raw | str contains "op://") { ^op inject --in-file $target } else { $raw }

    let vars = (
        $text
        | lines
        | where {|line| ($line | str trim) != "" and not ($line | str trim | str starts-with "#") }
        | parse --regex '^\s*(?:export\s+)?(?<key>[A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?<value>.*)$'
        | reduce --fold {} {|row, acc|
            $acc | insert $row.key ($row.value | str trim | str trim --char '"' | str trim --char "'")
          }
    )

    load-env $vars
    if not $quiet { print $"load-keys: loaded ($vars | columns | length) var\(s\) from ($target)" }
}

# Regenerate nushell/zoxide.nu. Run after upgrading zoxide.
def refresh-integrations [] {
    let target = ($nu.home-dir | path join "dotfiles" "nushell" "zoxide.nu")
    zoxide init nushell | save --force $target
    print $"wrote ($target) — restart nu to pick it up"
}

# -----------------------------------------------------------------------------
# Startup
# -----------------------------------------------------------------------------

# API keys, same as the zsh config did. Silent if the file isn't there.
load-keys --quiet

# zoxide (`z` / `zi`). nushell/zoxide.nu is generated output checked into the
# repo so this path is always valid; regenerate it with `refresh-integrations`.
const zoxide_nu = ($nu.home-dir | path join "dotfiles" "nushell" "zoxide.nu")
source $zoxide_nu
