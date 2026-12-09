{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.features.ai.sandbox;
in {
  # Imported unconditionally: `imports` is evaluated before `config`, so
  # `imports = mkIf cfg.enable [...]` would recurse (see lib/modules.nix,
  # "you probably reference `config` in `imports`"). Each backend gates
  # itself with mkIf instead.
  imports = [
    ./backends/darwin.nix
    ./common/launcher.nix
    ./common/llm-proxy.nix
  ];

  options.features.ai.sandbox = {
    enable = mkEnableOption "per-project agent sandboxes (one Apple container microVM per session)";
  };

  config = mkIf cfg.enable {
    # The runtime is macOS-only for now. The NixOS backend is a stub
    # (backends/nixos.nix) and has no implementation yet.
    assertions = [
      {
        assertion = pkgs.stdenv.hostPlatform.isDarwin;
        message = "features.ai.sandbox.enable is only implemented for Darwin hosts.";
      }
    ];
  };
}
