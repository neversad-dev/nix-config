{
  pkgs,
  linuxPkgs,
}: let
  imageName = "localhost/agent-sandbox";
  imageTag = "hello";
  imageRef = "${imageName}:${imageTag}";

  # Keep the test image self-contained and statically linked. Build the
  # symlink farm on Darwin; only the Linux package outputs come from the cache.
  rootfs = pkgs.runCommand "agent-sandbox-hello-rootfs" {} ''
    mkdir -p $out/bin
    ln -s ${linuxPkgs.pkgsStatic.hello}/bin/hello $out/bin/hello
    ln -s ${linuxPkgs.pkgsStatic.busybox}/bin/busybox $out/bin/busybox
    ln -s ${linuxPkgs.pkgsStatic.busybox}/bin/echo $out/bin/echo
  '';

  dockerStream = pkgs.dockerTools.streamLayeredImage {
    name = imageName;
    tag = imageTag;
    architecture = "arm64";
    contents = [rootfs];
    config = {
      Env = ["PATH=/bin"];
      Cmd = ["/bin/echo" "ok"];
    };
  };
in
  pkgs.runCommand "agent-image-hello.tar" {
    nativeBuildInputs = [pkgs.skopeo];
    meta.description = "Minimal arm64 agent sandbox image for Apple container smoke tests";
  } ''
    ${dockerStream} > docker.tar
    cat > policy.json <<'EOF'
    {"default":[{"type":"insecureAcceptAnything"}]}
    EOF
    skopeo --policy "$PWD/policy.json" copy docker-archive:docker.tar oci-archive:$out:${imageRef}
  ''
