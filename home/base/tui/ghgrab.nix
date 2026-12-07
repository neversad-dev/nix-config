{
  lib,
  pkgs,
  ...
}: {
  # Older Nixpkgs pins (e.g. nix-on-droid's 24.05) don't provide ghgrab.
  home.packages = lib.optional (pkgs ? ghgrab && lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.ghgrab) pkgs.ghgrab;
}
