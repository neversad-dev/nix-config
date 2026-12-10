{pkgs}:
pkgs.buildGoModule {
  pname = "agent-egress-proxy";
  version = "0.1.0";
  src = ./.;
  vendorHash = null;
  meta.mainProgram = "agent-egress-proxy";
  meta.description = "Unix-socket HTTPS CONNECT proxy for agent sandboxes";
  meta.license = pkgs.lib.licenses.mit;
}
