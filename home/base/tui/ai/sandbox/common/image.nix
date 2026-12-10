{
  pkgs,
  linuxPkgs,
  diagnostic ? false,
  piFiles ? null,
}: let
  production = piFiles != null;
  target =
    if production
    then "pi"
    else if diagnostic
    then "diagnostic"
    else "hello";
  imageName = "localhost/agent-sandbox";
  imageTag =
    if diagnostic || production
    then "${target}-${builtins.substring 0 32 (builtins.baseNameOf (toString rootfs))}"
    else "hello";
  imageRef = "${imageName}:${imageTag}";

  # Build the symlink farm on Darwin; only the Linux outputs come from cache.
  rootfs = pkgs.runCommand "agent-sandbox-${target}-rootfs" {} ''
    mkdir -p $out/bin
    ln -s ${linuxPkgs.pkgsStatic.busybox}/bin/busybox $out/bin/busybox
    ${
      if diagnostic || production
      then ''
        for applet in sh ls pwd id stty uname touch stat cat env echo mkdir cp sleep grep head tail find rm chmod nslookup;  do
          ln -s busybox $out/bin/$applet
        done
        # git for `git status` in the mounted checkout; dockerTools pulls in
        # its closure.
        ln -s ${linuxPkgs.gitMinimal}/bin/git $out/bin/git
        # socat to probe the forwarded host echo socket during diagnostics.
        ln -s ${linuxPkgs.socat}/bin/socat $out/bin/socat
        mkdir -p $out/run/sandbox
      ''
      else ''
        ln -s ${linuxPkgs.pkgsStatic.hello}/bin/hello $out/bin/hello
        ln -s ${linuxPkgs.pkgsStatic.busybox}/bin/busybox $out/bin/echo
      ''
    }
    ${pkgs.lib.optionalString production ''
      mkdir -p $out/etc/pi $out/tmp $out/sessions
      ${pkgs.lib.concatStringsSep "\n" (pkgs.lib.mapAttrsToList (name: source: "install -Dm644 ${source} $out/etc/pi/${name}") piFiles)}
      install -m755 ${./pi-entry.sh} $out/bin/sandbox-pi-entry
      install -m755 ${./egress-entry.sh} $out/bin/sandbox-egress-entry
      for pkg in ${toString (with linuxPkgs; [pi-coding-agent nodejs ripgrep jq curl.bin ncurses])}; do
        for bin in "$pkg"/bin/*; do
          ln -sf "$bin" "$out/bin/"
        done
      done
      ln -s ${linuxPkgs.cacert}/etc/ssl/certs/ca-bundle.crt $out/etc/ca-bundle.crt
    ''}
  '';

  dockerStream = pkgs.dockerTools.streamLayeredImage {
    name = imageName;
    tag = imageTag;
    architecture = "arm64";
    contents = [rootfs];
    config = {
      Env =
        ["PATH=/bin"]
        ++ pkgs.lib.optionals production [
          "SSL_CERT_FILE=/etc/ca-bundle.crt"
          "CURL_CA_BUNDLE=/etc/ca-bundle.crt"
          "TERMINFO=${linuxPkgs.ncurses}/share/terminfo"
        ];
      Cmd =
        if diagnostic || production
        then ["/bin/sh"]
        else ["/bin/echo" "ok"];
    };
  };
in
  pkgs.runCommand "agent-image-${target}.tar" {
    nativeBuildInputs = [pkgs.skopeo];
    passthru = {inherit imageRef;};
    meta.description = "Minimal arm64 agent sandbox image (${target}) for Apple container smoke tests";
  } ''
    ${dockerStream} > docker.tar
    cat > policy.json <<'EOF'
    {"default":[{"type":"insecureAcceptAnything"}]}
    EOF
    skopeo --policy "$PWD/policy.json" copy docker-archive:docker.tar oci-archive:$out:${imageRef}
  ''
