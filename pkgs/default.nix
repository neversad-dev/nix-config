{pkgs, ...}: {
  agent-llm-proxy = pkgs.callPackage ./agent-llm-proxy {};
  herdr-nvim-nav = pkgs.callPackage ./herdr-nvim-nav.nix {};
  herdr-worktrunk = pkgs.callPackage ./herdr-worktrunk.nix {};
}
