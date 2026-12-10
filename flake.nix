{
  description = "Public nix-darwin and home-manager configuration";

  nixConfig = {
    # Use shallow clones for large repositories
    fetch-git-shallow = true;
  };

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixpkgs-stable.url = "github:NixOS/nixpkgs/nixos-26.05";
    nixpkgs-24-05.url = "github:NixOS/nixpkgs/nixos-24.05";
    # Last release on glibc < 2.42 (no TCGETS2, which Android SELinux blocks
    # on ttys). Source of newer TUI packages for nix-on-droid.
    nixpkgs-25-11.url = "github:NixOS/nixpkgs/nixos-25.11";

    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager-24-05 = {
      url = "github:nix-community/home-manager/release-24.05";
      inputs.nixpkgs.follows = "nixpkgs-24-05";
    };

    nix-on-droid = {
      url = "github:nix-community/nix-on-droid/release-24.05";
      inputs.nixpkgs.follows = "nixpkgs-24-05";
      inputs.home-manager.follows = "home-manager-24-05";
    };

    # agenix.url = "github:ryantm/agenix";
    agenix.url = "github:yaxitech/ragenix"; # a rust implementation of agenix

    # Neovim framework; config lives in home/base/tui/neovim
    nvf = {
      url = "github:notashelf/nvf";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # theme
    catppuccin.url = "github:catppuccin/nix";
    catppuccin-vsc = {
      url = "https://flakehub.com/f/catppuccin/vscode/*.tar.gz";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    catppuccin-pi = {
      url = "github:otahontas/pi-coding-agent-catppuccin";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    ########################  My own repositories  #########################################

    # my private secrets, it's a private repository.
    # use ssh protocol to authenticate via ssh-agent/ssh-key, and shallow clone to save time
    nix-secrets = {
      url = "git+ssh://git@github.com/neversad-dev/nix-secrets.git?shallow=1";
      flake = false;
    };

    # my wallpapers
    wallpapers = {
      url = "github:neversad-dev/wallpapers";
      flake = false;
    };
  };

  outputs = {
    self,
    nix-darwin,
    nixpkgs,
    nixpkgs-stable,
    nixpkgs-24-05,
    home-manager,
    wallpapers,
    nvf,
    ...
  } @ inputs: let
    inherit (self) outputs;
    inherit (inputs.nixpkgs) lib;
    # Library functions, vendored locally from github:neversad-dev/nix-lib
    mylib =
      import ./lib {inherit lib;}
      // {
        relativeToRoot = lib.path.append ./.;
      };
    myvars = import ./vars;

    specialArgs =
      inputs
      // {
        inherit inputs outputs mylib myvars;
        isHm24 = false; # HM 24.05 hosts (nix-on-droid) override this
      };

    darwinSystems = {
      aarch64 = "aarch64-darwin";
    };
    linuxSystems = {
      x86_64 = "x86_64-linux";
      aarch64 = "aarch64-linux";
    };

    allSystems = builtins.attrValues darwinSystems ++ builtins.attrValues linuxSystems;
    forAllSystems = func: (nixpkgs.lib.genAttrs allSystems func);
    overlays = import ./overlays {inherit inputs;};

    # Configure nixpkgs with allowUnfree and fetcherVersion for packages output
    pkgsFor = system:
      import nixpkgs {
        inherit system;
        overlays = [
          overlays.additions
          overlays.modifications
          overlays.stable-packages
        ];
        config = {
          allowUnfree = true;
          fetcherVersion = 7;
        };
      };

    # Neovim built from the in-repo nvf modules (home/base/tui/neovim).
    # scanPaths picks up the nvf modules and skips default.nix (the HM module).
    neovimFor = system:
      (nvf.lib.neovimConfiguration {
        pkgs = pkgsFor system;
        modules = mylib.scanPaths ./home/base/tui/neovim;
        extraSpecialArgs = {inherit mylib;};
      }).neovim;
  in {
    # Example configurations (can be used directly or as templates)
    darwinConfigurations = {
      mbair = let
        system = darwinSystems.aarch64;
      in
        nix-darwin.lib.darwinSystem {
          inherit system specialArgs;
          pkgs = pkgsFor system;
          modules = [
            ./hosts/mbair
          ];
        };
    };

    # nix-on-droid (release-24.05) and its HM run fully on nixpkgs-24.05.
    # Unstable binaries break on Android: glibc >= 2.42 uses the TCGETS2
    # ioctl, which Android's SELinux blocks on ttys (no prompt/TUI, stty
    # "Permission denied"). Opt in per package via pkgs.unstable.<name>,
    # only for non-interactive CLI tools.
    nixOnDroidConfigurations.pixel6 = inputs.nix-on-droid.lib.nixOnDroidConfiguration {
      pkgs = import nixpkgs-24-05 {
        system = "aarch64-linux";
        overlays = [
          overlays.additions
          overlays.unstable-packages
          overlays.nixos-25-11-packages
          # nvf's language presets reference these; missing in 24.05.
          # Leaf packages, so aliasing them doesn't force rebuilds.
          (final: prev: {
            inherit
              (prev.nixos2511)
              bash-language-server
              prettier
              superhtml
              tombi
              basedpyright
              just-lsp
              typescript-language-server
              # superfile from 25.11: newer than 24.05's 1.1.2, still glibc 2.40
              superfile
              # not in 24.05 at all; leaf packages, so no rebuild cascade
              pay-respects
              # 24.05's tealdeer 1.6.1 can't unpack the tldr pages zip
              # (fixed upstream in later releases).
              tealdeer
              ;
            # Unstable TUIs that work on-device despite glibc >= 2.42.
            # Same derivations as the desktops/devShell: fetched from cache.
            inherit (prev.unstable) tuxedo herdr worktrunk;
          })
        ];
      };
      extraSpecialArgs = specialArgs;
      modules = [
        ./hosts/android/pixel6
      ];
    };

    # No standalone Home Manager hosts currently: macOS uses the embedded
    # nix-darwin module and nix-on-droid has its own integration.
    homeConfigurations = {};

    # Standalone Neovim package: `nix run github:neversad-dev/nix-config`
    # (or `.#nvim` / `.#default` explicitly)
    packages = forAllSystems (system: let
      pkgs = pkgsFor system;
      linuxPkgs = pkgsFor "aarch64-linux";
    in
      {
        default = neovimFor system;
        nvim = neovimFor system;
        # Key-injecting inference proxy for the agent sandbox (pure Go,
        # standard library only; tests use mock endpoints).
        agent-llm-proxy = pkgs.agent-llm-proxy;
        agent-herdr-relay = pkgs.agent-herdr-relay;
      }
      // lib.optionalAttrs (system == "aarch64-darwin") {
        # Minimal image for Apple `container` smoke tests.
        agent-image-hello = import ./home/base/tui/ai/sandbox/common/image.nix {
          inherit pkgs linuxPkgs;
        };
        agent-image-diagnostic = import ./home/base/tui/ai/sandbox/common/image.nix {
          inherit pkgs linuxPkgs;
          diagnostic = true;
        };
        agent-image = let
          piConfig = import ./home/base/tui/ai/sandbox/common/pi-config.nix {};
          # Realize only the generated config files on Darwin, not a guest
          # Home Manager activation or any of the host's Pi integrations.
          profile = home-manager.lib.homeManagerConfiguration {
            inherit pkgs;
            modules = [
              inputs.catppuccin-pi.homeManagerModules.default
              ({lib, ...}: {
                home = {
                  username = "agent";
                  homeDirectory = "/home/agent";
                  stateVersion = "26.05";
                };
                programs.pi.catppuccin.enable = true;
                home.activation.setPiTheme = lib.mkForce (lib.hm.dag.entryAfter [] "");
                programs.pi-coding-agent = {
                  enable = true;
                  package = null;
                  inherit (piConfig) settings;
                  models = piConfig.sandboxModels;
                  context = piConfig.sandboxContext;
                };
              })
            ];
          };
          herdrExtension = pkgs.runCommand "sandbox-herdr-pi-extension.ts" {} ''
            ${pkgs.lib.getExe pkgs.herdr} api schema --json | ${pkgs.lib.getExe pkgs.jq} -e '.protocol == 22' >/dev/null
            substitute ${pkgs.herdr}/share/herdr/integrations/pi/herdr-agent-state.ts "$out" \
              --replace-fail 'if (currentAgentSessionPath) {' 'if (!currentAgentSessionId && currentAgentSessionPath) {'
          '';
          files = profile.config.home.file;
          dir = profile.config.programs.pi-coding-agent.configDir;
        in
          import ./home/base/tui/ai/sandbox/common/image.nix {
            inherit pkgs linuxPkgs;
            piFiles =
              lib.genAttrs ["settings.json" "models.json" "AGENTS.md"] (
                name: files."${dir}/${name}".source
              )
              // {
                "themes/catppuccin-mocha.json" = files.".pi/agent/themes/catppuccin-mocha.json".source;
                "extensions/herdr-agent-state.ts" = herdrExtension;
              };
          };
      });

    # Format the nix code in this flake
    formatter = forAllSystems (
      system: nixpkgs.legacyPackages.${system}.alejandra
    );

    # Dev shell for working on this nix config
    # Packages here are only needed during nix-config development, not system-wide
    # Usage: `nix develop`
    devShells = forAllSystems (system: let
      pkgs = pkgsFor system;
    in {
      default = pkgs.mkShell {
        name = "nix-config";
        packages = with pkgs; [
          nh # nix helper (darwin/home switch, clean, etc.)
          alejandra # nix formatter
          prettier # markdown/yaml/json formatter
          shfmt # shell script formatter
          taplo # toml formatter
          nix-melt # TUI flake.lock viewer
          nix-tree # TUI dependency graph for a derivation
          just # command runner (repo Justfile)
          tuxedo # project TODO manager (todo.txt, see Justfile)
        ];
        shellHook = ''
          export NH_FLAKE="."       # used by nh as the default flake path
          export NH_NO_CHECKS="1"   # nix-community/nh#305
        '';
      };
    });
  };
}
