agent-jail
==========

This flake runs Claude Code, opencode and goose in a [jail.nix](https://git.sr.ht/~alexdavid/jail.nix) bubblewrap jail. The
jail mounts the current directory, the network, the git and `gh` config, and the state directories of each agent. On
macOS, the flake gives the agents without a jail.

## Usage

```nix
{
  inputs.agent-jail.url = "github:GetThru/agent-jail";
  inputs.agent-jail.inputs.nixpkgs.follows = "nixpkgs";

  outputs = { nixpkgs, agent-jail, ... }:
    let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      agents = agent-jail.lib.mkAgents {
        inherit pkgs;
        extraPkgs = [ pkgs.nodejs_22 ];
        extraJailOptions = c: [ (c.try-fwd-env "MIX_HOME") ];
      };
    in
    {
      devShells.x86_64-linux.default = pkgs.mkShell {
        packages = [ agents.claude-code agents.opencode agents.goose ];
      };
    };
}
```

## Options of `mkAgents`

- `pkgs`: the package set. It is required.
- `extraPkgs`: the packages to add to the `PATH` of every agent. The default is `[ ]`.
- `extraJailOptions`: a function from the jail.nix combinators to a list of jail options for every agent. The default is
  `_: [ ]`.
- `claude-code`: the unjailed Claude Code package. The default comes from `llm-agents.nix`.
- `opencode`: the unjailed opencode package. The default comes from `llm-agents.nix`.
- `goose`: the unjailed goose package. The default is the `goose-cli` package of `llm-agents.nix`.

## Notes

In a linked git worktree, `.git` is a file that points at the main repository's git directory. The jail asks git
for that directory at launch and binds it read-write when it lies outside the current directory, so git works in a
worktree such as `.worktrees/<branch>`.

Set `ZK_NOTEBOOK_DIR` to the root of a [zk](https://github.com/zk-org/zk) notebook before you start an agent. The jail
then binds the notebook read-write, forwards the variable, and binds `~/.config/zk` read-only. When `~/.config/zk` holds
a link to the Nix store, as home-manager writes, the jail binds the target of the link. The `zk` command is on the
`PATH` of every agent. When `ZK_NOTEBOOK_DIR` is not set, the jail binds no notebook. A missing directory stops the
jail.

Tell the agent about the notebook in your own `~/.claude/CLAUDE.md`, `~/.config/opencode/AGENTS.md`, or goose's global
hints at `~/.config/goose/.goosehints`, because the jail gives the agent only the variable.

When `$XDG_RUNTIME_DIR/silo` exists, as it does while the silo workspace manager runs, the jail binds that directory,
sets `XDG_RUNTIME_DIR` to the same path, and forwards `SILO_WORKSPACE`, so an agent's hooks or plugin can reach silo's
socket. Without the directory the jail binds nothing for silo.

The jail binds `~/.agents/plugins` read-only, so goose finds your user plugins as it does outside the jail.

Without a flake of your own, run `nix run github:GetThru/agent-jail#claude-code` or
`nix run github:GetThru/agent-jail#goose`.
