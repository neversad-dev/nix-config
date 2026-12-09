{pkgs}:
pkgs.buildGoModule {
  pname = "agent-llm-proxy";
  version = "0.1.0";

  src = ./.;

  # No third-party modules: only the standard library.
  vendorHash = null;

  ldflags = ["-s" "-w"];

  # The package tests use fake keys and local mock TLS servers only.
  meta.mainProgram = "agent-llm-proxy";
  meta.description = "Key-injecting OpenRouter inference proxy on a UNIX socket";
  meta.license = pkgs.lib.licenses.mit;
}
