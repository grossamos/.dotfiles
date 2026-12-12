{ pkgs, config, inputs, jail-nix, hostname, ... }:

let
  jail = jail-nix.lib.init pkgs;
  agentPkgs = [
    pkgs.bashInteractive
    pkgs.jq
    pkgs.poppler-utils
    pkgs.git
    pkgs.gnugrep
    pkgs.diffutils
    pkgs.python314
    pkgs.xh
    pkgs.pi-coding-agent
    pkgs.nix
    pkgs.gnused
    pkgs.gawk
  ];

  # jail.nix hardcodes `--tmpfs /tmp --tmpfs ~`, which lives in RAM. Stack a bind of a fresh
  # on-disk scratch dir (made by `limited`, deleted on exit) over both. Must come first so later
  # binds into ~ land inside it.
  diskScratch = with jail.combinators; unsafe-add-raw-args
    "--bind \"\$JAIL_SCRATCH/tmp\" /tmp --bind \"\$JAIL_SCRATCH/home\" ~";

  # Whole host nix store, read-only (instead of just each package's closure).
  nixStore = with jail.combinators; ro-bind "/nix/store" "/nix/store";

  agentPermissions = with jail.combinators; [
    diskScratch
    nixStore
    time-zone
    no-new-session
    mount-cwd
    network
    (readwrite (noescape "~/.pi/"))
    (readwrite (noescape "~/.claude/"))
    (readwrite (noescape "~/.claude.json"))
    (set-env "NIX_CONFIG" "experimental-features = nix-command flakes")
    (add-pkg-deps agentPkgs)
    # claudecode.nvim sets these on the `claude` it spawns, to connect it
    # back to Neovim's IDE integration server; the jail's base permission
    # clears the environment, so forward them through if present.
    (try-fwd-env "CLAUDE_CODE_SSE_PORT")
    (try-fwd-env "ENABLE_IDE_INTEGRATION")
    (try-fwd-env "FORCE_CODE_TERMINAL")
  ];

  desktopPermissions = with jail.combinators; [
    diskScratch
    nixStore
    time-zone
    network
    gui
    gpu
    (readwrite (noescape "~/.config/Claude/"))
    (readwrite (noescape "~/.cache/Claude/"))
    (rw-bind (noescape "~/.claude-desktop/") (noescape "~/files/"))
  ];

  # Run a jailed program in a transient systemd user scope capped at 50% of CPU and memory.
  # Each run gets a fresh on-disk scratch dir for /tmp and ~ (see diskScratch) that is wiped on exit.
  limited = name: drv: pkgs.writeShellScriptBin name ''
    base="$HOME/.cache/jail-scratch"
    mkdir -p "$base"
    # reap dirs left behind by crashed/killed runs (owner pid no longer alive)
    for d in "$base"/*/; do
      [ -d "$d" ] || continue
      pid=$(basename "$d"); pid=''${pid%%-*}
      kill -0 "$pid" 2>/dev/null || { chmod -R u+w "$d" 2>/dev/null; rm -rf "$d"; }
    done
    JAIL_SCRATCH=$(${pkgs.coreutils}/bin/mktemp -d "$base/$$-XXXXXX")
    export JAIL_SCRATCH
    mkdir -p "$JAIL_SCRATCH/tmp" "$JAIL_SCRATCH/home"
    cleanup() { chmod -R u+w "$JAIL_SCRATCH" 2>/dev/null; rm -rf "$JAIL_SCRATCH"; }
    trap cleanup EXIT
    trap 'exit 143' TERM HUP
    trap 'exit 130' INT
    cpus=$(${pkgs.coreutils}/bin/nproc)
    ${pkgs.systemd}/bin/systemd-run --user --scope --quiet --collect \
      -p CPUQuota=$((cpus * 50))% \
      -p MemoryMax=50% \
      -- ${drv}/bin/${name} "$@"
  '';

  jailedPi = limited "pi" (jail "pi" pkgs.pi-coding-agent agentPermissions);
  jailedClaude = limited "claude" (jail "claude" pkgs.claude-code agentPermissions);
  # Unsandboxed claude, for claudecode.nvim: the jail strips the env vars it
  # uses to connect `claude` back to Neovim's IDE integration (port, etc).
  claudeUnsandboxed = pkgs.writeShellScriptBin "claude-unsandboxed" ''
    exec ${pkgs.claude-code}/bin/claude "$@"
  '';
  claudeDesktopPkg = inputs.claude-desktop.packages.${pkgs.stdenv.hostPlatform.system}.default;
  jailedClaudeDesktop = limited "claude-desktop"
    (jail "claude-desktop" claudeDesktopPkg desktopPermissions);
in
{
  imports = [
    ./git
    ./gnome
    ./notes.nix
    ./vpn.nix
  ];

  xdg.desktopEntries.claude-desktop = {
    name = "Claude";
    genericName = "AI Assistant";
    comment = "Desktop application for Claude.ai";
    exec = "${jailedClaudeDesktop}/bin/claude-desktop %U";
    icon = "${claudeDesktopPkg}/share/icons/hicolor/256x256/apps/claude-desktop.png";
    categories = [ "Utility" "Development" ];
    mimeType = [ "x-scheme-handler/claude" ];
    startupNotify = true;
    settings.StartupWMClass = "com.anthropic.Claude";
  };

  # Directory Claude Desktop is allowed to read/write (see desktopPermissions).
  home.file.".claude-desktop/.keep".text = "";

  home.username = "amos";
  home.homeDirectory = "/home/amos";
  home.stateVersion = "26.05";

  home.packages = [
    pkgs.neovim
    pkgs.pyrefly
    pkgs.t3code
    pkgs.nil
    pkgs.ranger
    pkgs.ripgrep
    pkgs.file
    pkgs.tmux
    pkgs.herdr-desktop
    pkgs.herdr-core
    pkgs.librewolf
    pkgs.teams-for-linux
    pkgs.signal-desktop
    pkgs.whatsapp-electron
    pkgs.protonmail-desktop
    pkgs.proton-vpn
    pkgs.syncthing
    pkgs.keepassxc
    pkgs.coder
    pkgs.tree-sitter
    pkgs.libreoffice
    pkgs.unsloth-desktop
    jailedPi
    jailedClaude
    jailedClaudeDesktop
    claudeUnsandboxed

    # hyprland deps
    pkgs.hyprlock
    pkgs.hypridle
    pkgs.pipewire
    pkgs.wireplumber
    pkgs.quickshell
    pkgs.hyprpwcenter
    pkgs.hyprpolkitagent
    pkgs.hyprpaper
    pkgs.hyprlauncher
    pkgs.grim
    pkgs.slurp
    pkgs.brightnessctl
    pkgs.playerctl


    (pkgs.writeShellScriptBin "rebuild" ''
      set -e
      pushd ~/.dotfiles
      git add .
      if [ "''${1:-}" != "--noupdate" ]; then
        nix flake update
      fi
      git diff -U0 '*.nix'
      sudo nixos-rebuild switch --flake .
      gen=$(nixos-rebuild list-generations | awk '$NF == "True" { print $1; exit }')
      git commit -m "$gen"
      git push
      popd
    '')

    (pkgs.writeShellScriptBin "amphetamin" ''
      systemd-inhibit --what=idle --who=Caffeine --why=Caffeine --mode=block sleep inf
    '')
  ];

  home.file = {
    ".config/nix/nix.conf".source = ../dotfiles/nix/nix.conf;
    ".config/nvim/init.lua".source = ../dotfiles/nvim/init.lua;
    ".config/ranger/rc.conf".source = ../dotfiles/ranger/rc.conf;
    ".tmux.conf".source = ../dotfiles/tmux/.tmux.conf;
    ".tmux/plugins/tpm".source = pkgs.fetchFromGitHub {
      owner = "tmux-plugins";
      repo = "tpm";
      rev = "7bdb7ca33c9cc6440a600202b50142f401b6fe21"; 
      hash = "sha256-CeI9Wq6tHqV68woE11lIY4cLoNY8XWyXyMHTDmFKJKI="; 
    };
    ".config/hypr/hyprland.lua".source = ../dotfiles/hypr/hyprland.lua;
    ".config/hypr/background.png".source =
      if hostname == "mini" then ../images/background-pc.png else ../images/background.jpg;
    ".config/hypr/hyprpaper.conf".source = ../dotfiles/hypr/hyprpaper.conf;
    ".config/hypr/hyprlock.conf".source = ../dotfiles/hypr/hyprlock.conf;
    ".config/hypr/hypridle.conf".source = ../dotfiles/hypr/hypridle.conf;
    ".config/ghostty/config".source = ../dotfiles/ghostty/config;
    ".config/quickshell" = {
      source = ../dotfiles/quickshell;
      recursive = true;
    };
  };

  home.activation = {
    installAgentsMd = config.lib.dag.entryAfter [ "writeBoundary" ] ''
      install -Dm644 ${../dotfiles/pi/AGENTS.md} "$HOME/.pi/agent/AGENTS.md"
    '';
  };

  home.sessionVariables = {
    EDITOR = "nvim";
    NIXOS_OZONE_WL = "1";
  };

  programs.home-manager.enable = true;

  programs = {
    direnv = {
      enable = true;
      nix-direnv.enable = true;
    };

    zsh = {
      enable = true;
      enableCompletion = true;
      autosuggestion.enable = true;
      syntaxHighlighting.enable = true;

      initContent = ''
        PS1="%B%F{green}%n@%m%f%b:%B%F{blue}%~%f%b "

        bindkey -e
        bindkey '^R' history-incremental-search-backward

        bindkey "^[[1;5C" forward-word
        bindkey "^[[1;5D" backward-word

        bindkey "^[[1;3C" forward-word
        bindkey "^[[1;3D" backward-word

        bindkey -s '^[[2~' ""
      '';
    };
  };
}

