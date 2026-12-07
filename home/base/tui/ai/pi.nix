{
  config,
  osConfig,
  lib,
  pkgs,
  catppuccin-pi,
  isHm24 ? false, # set by hosts using HM 24.05 (nix-on-droid)
  ...
}:
with lib; let
  cfg = config.features.ai;
  openrouterKey = "!cat ${escapeShellArg osConfig.age.secrets."openrouter-pi".path}";
  # `lib.modules ? importApply` became true on HM 24.05 once pkgs.lib
  # comes from unstable, so hosts flag HM 24.05 explicitly.
  hasModule = !isHm24 && lib.modules ? importApply;
in
  if hasModule
  then {
    imports = [
      catppuccin-pi.homeManagerModules.default
    ];

    config = mkIf cfg.enable {
      programs.pi.catppuccin.enable = config.features.theme.catppuccin.enable;

      home.activation.setPiTheme = lib.mkForce (lib.hm.dag.entryAfter [] "");

      home.file."${config.programs.pi-coding-agent.configDir}/settings.json".force = true;

      programs.pi-coding-agent = {
        enable = true;
        settings =
          {
            defaultProvider = "openrouter";
            defaultModel = "openrouter/auto";
          }
          // optionalAttrs config.features.theme.catppuccin.enable {
            theme = "catppuccin-mocha";
          };
      };

      # Pi resolves auth.json before locking it, so it must not point into the store.
      # Run after Home Manager removes the old managed link.
      home.activation.setPiAuth = lib.hm.dag.entryAfter ["linkGeneration"] ''
        run bash -c '
          set -eu
          umask 077
          auth="$1"
          key="$2"
          if [ -L "$auth" ]; then
            printf "Refusing to replace Pi auth symlink: %s\n" "$auth" >&2
            exit 1
          fi
          mkdir -p "$(dirname "$auth")"
          # Pi uses an atomic mkdir on this path to lock auth.json.
          lock="$auth.lock"
          if ! mkdir "$lock"; then
            printf "Cannot acquire Pi auth lock at %s; close Pi and retry activation.\n" "$lock" >&2
            exit 1
          fi
          tmp=
          cleanup() {
            if [ -n "$tmp" ]; then rm -f -- "$tmp"; fi
            rmdir "$lock"
          }
          trap cleanup EXIT
          trap "exit 1" HUP INT TERM
          input="$auth"
          [ -e "$auth" ] || input=/dev/null
          tmp=$(mktemp "$auth.XXXXXXXX")
          ${lib.getExe pkgs.jq} -es --arg key "$key" "$3" "$input" > "$tmp"
          mv -f -- "$tmp" "$auth"
        ' bash ${escapeShellArg "${config.programs.pi-coding-agent.configDir}/auth.json"} ${escapeShellArg openrouterKey} ${escapeShellArg ''
          (if length == 0 then {} elif length == 1 and (.[0] | type == "object")
           then .[0] else error("Expected a Pi auth JSON object") end)
          | .openrouter = {type: "api_key", key: $key}
        ''}
      '';

      home.activation.worktrunkPiIntegration = mkIf config.features.cli.git.extended.enable (
        lib.hm.dag.entryAfter ["linkGeneration"] ''
          export PATH="${lib.makeBinPath [pkgs.git]}:$PATH"
          run sh -c 'cd "$HOME" && echo "y" | ${lib.getExe config.programs.worktrunk.package} config plugins pi install'
        ''
      );

      home.activation.herdrPiIntegration = mkIf config.features.cli.herdr.enable (
        lib.hm.dag.entryAfter ["linkGeneration"] ''
          run ${lib.getExe config.programs.herdr.package} integration install pi
        ''
      );

      home.activation.atuinPiExtension = mkIf config.features.cli.atuin.enable (
        lib.hm.dag.entryAfter ["linkGeneration"] ''
          run ${lib.getExe config.programs.atuin.package} hook install pi
        ''
      );
    };
  }
  else {
    # nixpkgs-24.05 doesn't have lib.modules.importApply;
    # catppuccin-pi module requires newer HM. Skip entirely.
  }
