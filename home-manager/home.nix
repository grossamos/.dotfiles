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
    pkgs.fff
    pkgs.pi-coding-agent
    pkgs.nix
    pkgs.gnused
    pkgs.gawk
  ];

  agentPermissions = with jail.combinators; [
    time-zone
    no-new-session
    mount-cwd
    network
    (readwrite (noescape "~/.pi/"))
    (readwrite (noescape "~/.claude/"))
    (readwrite (noescape "~/.claude.json"))
    (set-env "NIX_CONFIG" "experimental-features = nix-command flakes")
    (add-pkg-deps agentPkgs)
  ];

  desktopPermissions = with jail.combinators; [
    time-zone
    network
    gui
    gpu
    (readwrite (noescape "~/.config/Claude/"))
    (readwrite (noescape "~/.cache/Claude/"))
  ];

  jailedPi = jail "pi" pkgs.pi-coding-agent agentPermissions;
  jailedClaude = jail "claude" pkgs.claude-code agentPermissions;
  claudeDesktopPkg = inputs.claude-desktop.packages.${pkgs.stdenv.hostPlatform.system}.default;
  jailedClaudeDesktop = jail "claude-desktop"
    claudeDesktopPkg
    desktopPermissions;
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

  home.username = "amos";
  home.homeDirectory = "/home/amos";
  home.stateVersion = "26.05";

  home.packages = [
    pkgs.neovim
    pkgs.ranger
    pkgs.ripgrep
    pkgs.file
    pkgs.tmux
    pkgs.librewolf
    pkgs.teams-for-linux
    pkgs.signal-desktop
    pkgs.whatsapp-electron
    pkgs.protonmail-desktop
    pkgs.proton-vpn
    pkgs.syncthing
    pkgs.keepassxc
    pkgs.coder
    pkgs.libreoffice
    pkgs.unsloth-desktop
    jailedPi
    jailedClaude
    jailedClaudeDesktop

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
      nix flake update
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
      if hostname == "mini" then ../images/background-pc.png else ../images/background.png;
    ".config/hypr/hyprpaper.conf".source = ../dotfiles/hypr/hyprpaper.conf;
    ".config/hypr/hyprlock.conf".source = ../dotfiles/hypr/hyprlock.conf;
    ".config/hypr/hypridle.conf".source = ../dotfiles/hypr/hypridle.conf;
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

