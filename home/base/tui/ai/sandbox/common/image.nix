{
  pkgs,
  linuxPkgs,
  diagnostic ? false,
}: let
  target =
    if diagnostic
    then "diagnostic"
    else "hello";
  imageName = "localhost/agent-sandbox";
  imageTag =
    if diagnostic
    then "diagnostic-${builtins.substring 0 32 (builtins.baseNameOf (toString rootfs))}"
    else "hello";
  imageRef = "${imageName}:${imageTag}";

  # Build the symlink farm on Darwin; only the Linux outputs come from cache.
  rootfs = pkgs.runCommand "agent-sandbox-${target}-rootfs" {} ''
    mkdir -p $out/bin
    ln -s ${linuxPkgs.pkgsStatic.busybox}/bin/busybox $out/bin/busybox
    ${
      if diagnostic
      then ''
        for applet in sh ls pwd id stty uname touch stat cat env echo; do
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
  '';

  dockerStream = pkgs.dockerTools.streamLayeredImage {
    name = imageName;
    tag = imageTag;
    architecture = "arm64";
    contents = [rootfs];
    config = {
      Env = ["PATH=/bin"];
      Cmd =
        if diagnostic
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
