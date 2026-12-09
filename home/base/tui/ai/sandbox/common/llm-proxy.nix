{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.features.ai.sandbox;
in {
  options.features.ai.sandbox.llmProxy = {
    keyFile = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "/run/agenix/openrouter-pi";
      description = ''
        Absolute runtime path to the OpenRouter API key. The proxy reopens
        this path on every request, so agenix can rotate the file without a
        service restart. Never a Nix store path; the host module passes the
        decrypted secret's path, not its contents.
      '';
    };

    socketPath = mkOption {
      type = types.str;
      default = "${config.xdg.stateHome}/agent-sandbox/llm.sock";
      defaultText = literalExpression ''"''${config.xdg.stateHome}/agent-sandbox/llm.sock"'';
      description = ''
        Host UNIX socket the proxy listens on. Its parent directory is
        created mode 0700 and owned by the primary user; the socket itself is
        world-writable so the non-root guest can use it through Apple
        container's vsock forwarding (the directory remains private).
      '';
    };

    package = mkOption {
      type = types.package;
      default = pkgs.agent-llm-proxy;
      defaultText = literalExpression "pkgs.agent-llm-proxy";
      description = "Key-injecting inference proxy package.";
    };

    logFile = mkOption {
      type = types.str;
      default = "${config.xdg.stateHome}/agent-sandbox/llm-proxy.log";
      defaultText = literalExpression ''"''${config.xdg.stateHome}/agent-sandbox/llm-proxy.log"'';
      description = "File that receives the proxy's sanitized service output.";
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.llmProxy.keyFile != null;
        message = "features.ai.sandbox.llmProxy.keyFile must point at the runtime secret path.";
      }
      {
        assertion =
          cfg.llmProxy.keyFile
          == null
          || (hasPrefix "/" cfg.llmProxy.keyFile && !hasPrefix "/nix/store/" cfg.llmProxy.keyFile);
        message = "features.ai.sandbox.llmProxy.keyFile must be an absolute runtime path outside the Nix store.";
      }
      {
        assertion = hasPrefix "/" cfg.llmProxy.socketPath;
        message = "features.ai.sandbox.llmProxy.socketPath must be absolute.";
      }
      {
        assertion = hasPrefix "/" cfg.llmProxy.logFile;
        message = "features.ai.sandbox.llmProxy.logFile must be absolute.";
      }
    ];
  };
}
