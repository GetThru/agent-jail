{ jail-nix, llm-agents }:
{
  pkgs,
  # Packages on the PATH of both agents, on top of basePkgs below.
  extraPkgs ? [ ],
  # A function from jail.nix's combinators to a list of extra jail options for
  # both agents, so a consumer needs no jail-nix input of its own:
  #   extraJailOptions = c: [ (c.try-fwd-env "MIX_HOME") ];
  extraJailOptions ? _: [ ],
  claude-code ? llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.claude-code,
  opencode ? llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.opencode,
  goose ? llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.goose-cli,
}:
let
  jail = jail-nix.lib.init pkgs;
  c = jail.combinators;

  basePkgs = with pkgs; [
    bashInteractive
    curl
    wget
    jq
    git
    gh
    which
    ripgrep
    gnugrep
    gnused
    gawkInteractive
    openssh
    ps
    findutils
    gzip
    unzip
    gnutar
    diffutils
    neovim
    ncurses
    # The agent manages the notebook of ZK_NOTEBOOK_DIR with zk.
    zk
  ];

  baseJailOptions = with c; [
    network
    time-zone
    mount-cwd
    (try-readwrite (noescape "~/.config/gh"))
    # jail.nix's `base` combinator mounts a tmpfs over $HOME, so git finds no
    # global config and a commit fails with "Committer identity unknown". Bind
    # the config read-only, because an agent has no reason to rewrite it.
    (try-readonly (noescape "~/.gitconfig"))
    # git resolves this path through $XDG_CONFIG_HOME. An unset variable names
    # "/git", which does not exist, so the bind does nothing.
    (try-fwd-env "XDG_CONFIG_HOME")
    (try-readonly (noescape "~/.config/git"))
    # In a linked worktree, or a checkout made with --separate-git-dir, .git is
    # a file that points at a git directory outside the current directory, so
    # `mount-cwd` leaves the objects and refs out of the jail and every git
    # command fails with "not a git repository". Ask git on the host for the
    # common directory, which holds the objects, the refs and the worktree's
    # own directory under worktrees/, and bind it read-write when it lies
    # outside the current directory.
    (add-runtime ''
      if common=$(${pkgs.git}/bin/git -C "$PWD" rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
        case "$common/" in
          "$PWD"/*) ;;
          *) RUNTIME_ARGS+=(--bind "$common" "$common") ;;
        esac
      fi
    '')
    (unsafe-add-raw-args "--dev-bind /dev/tty /dev/tty")
    # npm installs a bin shim that opens with `#!/usr/bin/env node`, and bwrap
    # mounts no /usr, so every npx MCP server dies with "bad interpreter". Bind
    # the binary from the store, because a host without /usr/bin/env would
    # otherwise fail the whole jail.
    (unsafe-add-raw-args "--ro-bind ${pkgs.coreutils}/bin/env /usr/bin/env")
    # Without this bind, npx refetches every MCP server package on each launch.
    (try-readwrite (noescape "~/.npm"))
    (try-readwrite (noescape "~/.config/nvim"))
    (try-readwrite (noescape "~/.local/share/nvim"))
    (try-readwrite (noescape "~/.local/state/nvim"))
    (try-readwrite (noescape "~/.cache/nvim"))
    (set-env "EDITOR" "${pkgs.neovim}/bin/nvim")
    (set-env "VISUAL" "${pkgs.neovim}/bin/nvim")
    # bwrap mounts no /usr/lib/locale, so glibc falls back to the C locale.
    # `set-env` writes the path and does not mount it, so glibcLocales needs
    # its own entry.
    (set-env "LOCALE_ARCHIVE" "${pkgs.glibcLocales}/lib/locale/locale-archive")
    (set-env "LANG" "en_US.UTF-8")
    (add-pkg-deps [ pkgs.glibcLocales ])
    (add-pkg-deps basePkgs)
    (add-pkg-deps extraPkgs)
    # zk reads the notebook from ZK_NOTEBOOK_DIR. When the variable is set,
    # bind the notebook read-write, so the agent can manage the notes with zk.
    # The wrapper expands the raw args at launch, as `try-fwd-env` does. An
    # unset variable adds no bind, and a missing directory stops bwrap.
    (unsafe-add-raw-args "\${ZK_NOTEBOOK_DIR:+--bind \"$ZK_NOTEBOOK_DIR\" \"$ZK_NOTEBOOK_DIR\"}")
    (try-fwd-env "ZK_NOTEBOOK_DIR")
    (try-readonly (noescape "~/.config/zk"))
    # home-manager links each file of ~/.config/zk to a store path outside the
    # closure of the jail, so each link dangles in the jail. Bind the end of
    # each link chain at the first target, so the link resolves.
    (add-runtime ''
      if [ -d "$HOME/.config/zk" ]; then
        while IFS= read -r -d "" link; do
          target=$(readlink "$link")
          case "$target" in
            /nix/store/*) RUNTIME_ARGS+=(--ro-bind-try "$(readlink -f "$link")" "$target") ;;
          esac
        done < <(${pkgs.findutils}/bin/find "$HOME/.config/zk" -type l -print0)
      fi
    '')
    # silo, a workspace manager, runs a daemon with a socket in
    # $XDG_RUNTIME_DIR/silo, and each agent reports its state there through
    # hooks or a plugin. When that directory exists, bind it and set
    # XDG_RUNTIME_DIR, which the jail otherwise leaves unset. Bind the
    # directory, not the socket: a restart of the daemon replaces the socket,
    # and a bind of the old one keeps the new one from the agent until the
    # agent restarts. Without the directory the jail binds nothing.
    # SILO_PROCESS names the agent's own entry in silo, so that two agents in
    # one workspace each keep their own state.
    (try-fwd-env "SILO_WORKSPACE")
    (try-fwd-env "SILO_PROCESS")
    (add-runtime ''
      if [ -n "''${XDG_RUNTIME_DIR:-}" ] && [ -d "$XDG_RUNTIME_DIR/silo" ]; then
        RUNTIME_ARGS+=(--bind "$XDG_RUNTIME_DIR/silo" "$XDG_RUNTIME_DIR/silo")
        RUNTIME_ARGS+=(--setenv XDG_RUNTIME_DIR "$XDG_RUNTIME_DIR")
      fi
    '')
    # goose finds user plugins in ~/.agents/plugins, as it does outside the
    # jail. Read-only, because the agent runs them and has no reason to change
    # them.
    (try-readonly (noescape "~/.agents/plugins"))
  ];

  # jail.nix's `readwrite` fails on a missing path, so the wrapper creates the
  # state paths of the agent before it enters the jail. The state paths hold
  # auth and history, so a `try-readwrite` that falls back to the tmpfs would
  # lose them.
  makeAgent =
    {
      name,
      package,
      stateDirs,
      stateFiles ? [ ],
    }:
    let
      jailed = jail name package (
        baseJailOptions
        ++ map (path: c.readwrite (c.noescape path)) (stateDirs ++ stateFiles)
        ++ extraJailOptions c
      );
      homePath = path: ''"$HOME/${pkgs.lib.removePrefix "~/" path}"'';
    in
    # bubblewrap is a Linux kernel feature, so macOS gets the agent unjailed.
    if pkgs.stdenv.isDarwin then
      package
    else
      pkgs.writeShellScriptBin name ''
        mkdir -p ${pkgs.lib.concatMapStringsSep " " homePath stateDirs}
        ${pkgs.lib.concatMapStrings (f: "[ -e ${homePath f} ] || echo '{}' > ${homePath f}\n") stateFiles}
        exec ${jailed}/bin/${name} "$@"
      '';
in
{
  claude-code = makeAgent {
    name = "claude";
    package = claude-code;
    stateDirs = [
      "~/.claude"
      "~/.local/share/claude"
      "~/.local/state/claude"
    ];
    stateFiles = [ "~/.claude.json" ];
  };

  opencode = makeAgent {
    name = "opencode";
    package = opencode;
    stateDirs = [
      "~/.config/opencode"
      "~/.local/share/opencode"
      "~/.local/state/opencode"
    ];
  };

  # goose stores auth, config and session history under the XDG directories,
  # so it needs no state files.
  goose = makeAgent {
    name = "goose";
    package = goose;
    stateDirs = [
      "~/.config/goose"
      "~/.local/share/goose"
      "~/.local/state/goose"
    ];
  };
}
