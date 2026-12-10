{pkgs, ...}: {
  agent-egress-proxy = pkgs.callPackage ./agent-egress-proxy {};
  agent-herdr-relay = pkgs.callPackage ./agent-herdr-relay {};
  agent-llm-proxy = pkgs.callPackage ./agent-llm-proxy {};
  herdr-nvim-nav = pkgs.callPackage ./herdr-nvim-nav.nix {};
  herdr-worktrunk = pkgs.callPackage ./herdr-worktrunk.nix {};
}
