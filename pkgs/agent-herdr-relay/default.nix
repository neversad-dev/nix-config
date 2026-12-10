{pkgs}:
pkgs.buildGoModule {
  pname = "agent-herdr-relay";
  version = "0.1.0";
  src = ./.;
  vendorHash = null;
  meta.mainProgram = "agent-herdr-relay";
  meta.description = "Pane-bound status relay for sandboxed Pi";
  meta.license = pkgs.lib.licenses.mit;
}
