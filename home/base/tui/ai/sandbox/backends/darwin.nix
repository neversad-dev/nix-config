{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.features.ai.sandbox;

  # Kernel pinned from the kata-containers 3.32.0 arm64 static release, the
  # same build the Apple CLI downloads by default. Only the debug vmlinux
  # member is extracted; its filename is kept so `container system kernel set`
  # registers the same kernel name the CLI already uses.
  kernelName = "vmlinux-6.18.35-197-debug";
  kernel = pkgs.stdenvNoCC.mkDerivation {
    pname = "kata-kernel-arm64";
    version = "3.32.0";
    src = pkgs.fetchurl {
      url = "https://github.com/kata-containers/kata-containers/releases/download/3.32.0/kata-static-3.32.0-arm64.tar.zst";
      sha256 = "8736c054d9223974735394f822000823baef509e1c33405ec798240fa9b6e4b5";
    };
    nativeBuildInputs = [pkgs.zstd pkgs.gnutar];
    dontUnpack = true;
    installPhase = ''
      runHook preInstall
      zstd -dc "$src" | tar -x -C . ./opt/kata/share/kata-containers/${kernelName}
      install -Dm644 ./opt/kata/share/kata-containers/${kernelName} "$out/${kernelName}"
      runHook postInstall
    '';
  };

  containerBin = "${pkgs.container}/bin/container";

  # Apple's Linux runtime boots containers with this init image. Pin the OCI
  # index digest and preload it into Apple's content store so a missing local
  # image cannot silently trigger a registry fetch at first run.
  vminitImage = import ../common/vminit.nix {inherit pkgs;};

  # Idempotent: starts the apiserver (launchd job com.apple.container.apiserver),
  # preloads the pinned vminit image, and points the default kernel at the
  # pinned build. Re-runs on every login and whenever this script's store path
  # changes (i.e. on runtime/kernel/vminit bumps).
  startScript = pkgs.writeShellScript "sandbox-container-start" ''
    set -eu
    ${containerBin} system start --enable-kernel-install
    ${containerBin} image load --input ${vminitImage}
    ${containerBin} system kernel set --arch arm64 --binary ${kernel}/${kernelName} --force
  '';

  # Always the in-repo Go proxy. There is no fallback to another server and no
  # code path that puts the key in argv, an environment variable or a file the
  # guest can read: only the fixed upstream origin is reachable.
  llmProxy = cfg.llmProxy.package;
  llmProxyArgs = [
    "--socket"
    cfg.llmProxy.socketPath
    "--key-file"
    cfg.llmProxy.keyFile
  ];
in {
  config = mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isDarwin) {
    # Apple's `container` CLI (nixpkgs `container`, Swift build).
    #
    # Notes for maintainers:
    # - Not on cache.nixos.org; it builds from source (~25 min on an M2).
    #   Avoid GC'ing the store path and expect a rebuild on nixpkgs bumps.
    # - The package wraps the binaries with CONTAINER_INSTALL_ROOT pointing
    #   at its own store path. A runtime bump changes that path, which
    #   changes startScript and so restarts the agent below.
    home.packages = [pkgs.container];

    # Declarative startup. Without this, the apiserver only runs after a
    # manual `container system start`, and nothing restarts it after reboot.
    launchd.agents.sandbox-container-start = {
      enable = true;
      config = {
        ProgramArguments = ["${startScript}"];
        RunAtLoad = true;
        # Exits after start; launchd does not need to keep it alive.
        KeepAlive = false;
      };
    };

    # vminit is preloaded from a fixed-output OCI archive in common/vminit.nix.
    # Apple's CLI has no `system property set`; preloading the exact digest is
    # what prevents a registry fetch for the default init image.

    # Keep the socket directory and log file private to the user. launchd
    # cannot open a log file in a directory that does not exist yet, so this
    # runs before the agent is loaded.
    home.activation.sandboxStateDir = lib.hm.dag.entryAfter ["writeBoundary"] ''
      run mkdir -p ${escapeShellArg (dirOf cfg.llmProxy.socketPath)} ${escapeShellArg (dirOf cfg.llmProxy.logFile)}
      run chmod 0700 ${escapeShellArg (dirOf cfg.llmProxy.socketPath)} ${escapeShellArg (dirOf cfg.llmProxy.logFile)}
    '';

    # Key-injecting inference proxy on a host UNIX socket. The secret is read
    # from agenix at request time; restarting this agent is not required to
    # rotate it. RunAtLoad makes the socket available after login, and the
    # KeepAlive dict restarts it only after an unsuccessful exit.
    launchd.agents.sandbox-llm-proxy = {
      enable = true;
      config = {
        ProgramArguments = [(lib.getExe llmProxy)] ++ llmProxyArgs;
        RunAtLoad = true;
        KeepAlive = {SuccessfulExit = false;};
        ProcessType = "Background";
        ThrottleInterval = 10;
        StandardOutPath = cfg.llmProxy.logFile;
        StandardErrorPath = cfg.llmProxy.logFile;
      };
    };
  };
}
