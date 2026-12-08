{pkgs}: let
  # Apple's Linux runtime boots every container with this init image.
  # Pin the exact OCI index digest, not the mutable tag. The tag is kept as
  # the image reference so Apple's content store can associate the local copy
  # with the default vminit image name.
  imageName = "ghcr.io/apple/containerization/vminit";
  imageTag = "0.47.0";
  imageDigest = "sha256:4c1836052eafcbc944c403fb23ded06562962d2402c9dcc651495a32300614df";
  imageRef = "${imageName}:${imageTag}";
in
  pkgs.runCommand "agent-vminit-${imageTag}.tar" {
    nativeBuildInputs = [
      pkgs.gnutar
      pkgs.skopeo
    ];
    SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
    outputHash = "sha256-ajUfiMuon4UtwNGeBJBAx6jUrw2Ot4OKosMgV3qrEiU=";
    outputHashAlgo = "sha256";
    outputHashMode = "flat";
    meta.description = "Pinned Apple container vminit OCI archive for local preloading";
  } ''
    skopeo --insecure-policy copy --all docker://${imageName}@${imageDigest} oci:oci:${imageRef}
    tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --mode=go=r,u+w -cf "$out" -C oci .
  ''
