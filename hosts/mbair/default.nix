{
  mylib,
  myvars,
  inputs,
  outputs,
  ...
}: let
  hostname = "mbair";
  primaryUser = myvars.primaryUser;
in {
  # Host-specific configuration
  networking.hostName = hostname;
  networking.localHostName = hostname;
  networking.computerName = hostname;

  # User configuration - host specific
  users.users.${primaryUser} = {
    home = "/Users/${primaryUser}";
    description = primaryUser;
  };
  system.primaryUser = primaryUser;
  # Determinate manages nix.conf. Include this file from /etc/nix/nix.custom.conf.
  environment.etc."nix/mbair-caches.conf".text = ''
    extra-substituters = https://nix-community.cachix.org https://numtide.cachix.org https://devenv.cachix.org https://catppuccin.cachix.org
    extra-trusted-public-keys = nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs= numtide.cachix.org-1:2ps1kLBUWjxIneOy1Ik6cQjb41X0iXVXeHigGmycPPE= devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw= catppuccin.cachix.org-1:noG/4HkbhJb+lUAdKrph6LaozJvAeEEZj4N732IysmU=
  '';

  # Host-specific settings can go here
  imports = [
    ./features.nix # Shared configuration
    ./secrets.nix # Host-specific system secrets
    (mylib.relativeToRoot "modules/darwin")
    (mylib.relativeToRoot "secrets/darwin.nix")
    inputs.home-manager.darwinModules.home-manager
  ];

  # Home Manager embedded into nix-darwin
  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    backupFileExtension = "home-manager.backup";
    extraSpecialArgs =
      inputs
      // {
        inherit outputs mylib myvars;
        isHm24 = false;
      };
    users.${primaryUser} = {
      imports = [(mylib.relativeToRoot "home/hosts/darwin/mbair.nix")];
      catppuccin.cache.enable = inputs.nixpkgs.lib.mkForce false;
    };
  };
}
