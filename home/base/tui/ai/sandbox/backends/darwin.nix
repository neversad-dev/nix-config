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

  # Idempotent: starts the apiserver (launchd job com.apple.container.apiserver)
  # and points the default kernel at the pinned build. Re-runs on every login
  # and whenever this script's store path changes (i.e. on runtime/kernel bumps).
  startScript = pkgs.writeShellScript "sandbox-container-start" ''
    set -eu
    ${containerBin} system start --enable-kernel-install
    ${containerBin} system kernel set --arch arm64 --binary ${kernel}/${kernelName} --force
  '';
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

    # Expected digest of the init image (ghcr.io/apple/containerization/vminit:0.47.0).
    # Not pinned yet: Step 2 loads this exact digest locally. Recorded so a
    # drift in the registry is detectable.
    # sha256:4c1836052eafcbc944c403fb23ded06562962d2402c9dcc651495a32300614df
  };
}
