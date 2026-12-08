{
  config,
  lib,
  outputs,
  pkgs,
  ...
}:
with lib; let
  cfg = config.features.ai.sandbox;
  image = outputs.packages.aarch64-darwin.agent-image-diagnostic;
  imageRef = image.imageRef;

  sandbox = pkgs.writeShellApplication {
    name = "sandbox";
    runtimeInputs = [pkgs.container pkgs.git pkgs.socat];
    text = ''
      usage() {
        cat <<'EOF'
      Usage: sandbox shell [--git-metadata] [--test-socket PATH]
             sandbox echo PATH

      sandbox shell     Start an isolated, non-root diagnostic shell. The
                        enclosing git worktree (or the current directory, if
                        not in a repository) is mounted read-write at
                        /workspace; everything else stays hidden.

                        --git-metadata  Linked worktrees only: also mount
                                        the owning repository's Git metadata
                                        read-only at /git and point GIT_DIR
                                        at it, so git status/log work.
                                        Opt-in; never enabled by default.
                        --test-socket P Forward host UNIX socket P into the
                                        guest at /run/sandbox/echo.sock
                                        (diagnostic for the socket transport).

      sandbox echo PATH Run a harmless echo service on the host UNIX socket
                        PATH (foreground; Ctrl-C to stop). Used with
                        --test-socket to validate guest->host socket forwarding.
      EOF
      }

      cmd="''${1:-}"
      case "$cmd" in
        echo)
          if [ $# -ne 2 ]; then
            usage >&2
            exit 2
          fi
          sock=$2
          if [ -e "$sock" ]; then
            echo "sandbox: refusing to use existing path: $sock" >&2
            exit 1
          fi
          # World-writable: the guest-side forwarded socket inode appears
          # root-owned; guest-side write permission derives from the host
          # socket's mode bits (observed). Diagnostic use only.
          exec socat UNIX-LISTEN:"$sock",fork,unlink-early,mode=0666 SYSTEM:cat
          ;;
        shell) ;;
        -h | --help | "")
          usage
          exit 0
          ;;
        *)
          usage >&2
          exit 2
          ;;
      esac
      shift

      git_metadata=0
      test_socket=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --git-metadata)
            git_metadata=1
            shift
            ;;
          --test-socket)
            if [ $# -lt 2 ]; then
              echo "sandbox: --test-socket requires a path" >&2
              exit 2
            fi
            test_socket=$2
            if [ ! -S "$test_socket" ]; then
              echo "sandbox: not a socket: $test_socket" >&2
              exit 1
            fi
            shift 2
            ;;
          -h | --help)
            usage
            exit 0
            ;;
          *)
            usage >&2
            exit 2
            ;;
        esac
      done

      # Resolve the canonical project root on the host and preserve the
      # launch subdirectory inside /workspace.
      if root=$(git rev-parse --show-toplevel 2>/dev/null); then
        root=$(cd "$root" && pwd -P)
        sub=$(git rev-parse --show-prefix)
        workdir="/workspace/''${sub%/}"
        in_repo=1
      else
        root=$(pwd -P)
        workdir=/workspace
        in_repo=0
      fi

      extra_mounts=()
      extra_env=()

      if [ "$git_metadata" -eq 1 ]; then
        if [ "$in_repo" -ne 1 ]; then
          echo "sandbox: --git-metadata requires a git worktree" >&2
          exit 1
        fi
        git_dir=$(git rev-parse --path-format=absolute --absolute-git-dir)
        common_dir=$(git rev-parse --path-format=absolute --git-common-dir)
        if [ "$git_dir" = "$common_dir" ]; then
          echo "sandbox: --git-metadata: not a linked worktree; .git is already visible inside /workspace" >&2
          exit 1
        fi
        # Linked worktree: the .git file in /workspace points at an absolute
        # host path. Mount only the repository's Git metadata (objects, refs,
        # worktrees/) read-only at /git and point git at it. The owning
        # repository's working tree is never mounted.
        extra_mounts+=(--mount "type=bind,source=$common_dir,target=/git,readonly")
        extra_env+=(
          --env "GIT_DIR=/git/worktrees/$(basename "$git_dir")"
          --env "GIT_WORK_TREE=/workspace"
          --env "GIT_OPTIONAL_LOCKS=0"
          --env "GIT_PAGER=cat"
        )
      fi

      if [ -n "$test_socket" ]; then
        # Forward the host UNIX socket into the guest. Apple's runtime
        # tunnels -v socket mounts over vsock; verified with --network none.
        extra_mounts+=(--volume "$test_socket:/run/sandbox/echo.sock")
      fi

      # Load the exact Nix-built image locally; never allow a missing image to
      # trigger a registry pull. The immutable tag is derived from the rootfs.
      container image load --input ${image}

      # Run as the host uid/gid so files created in the mounted project keep
      # the intended host ownership. The root filesystem stays read-only, so
      # no host path is writable except the project mount.
      exec container run \
        --rm \
        --init \
        --interactive \
        --tty \
        --network none \
        --read-only \
        --cap-drop ALL \
        --user "$(id -u):$(id -g)" \
        --mount type=bind,source="$root",target=/workspace \
        "''${extra_mounts[@]}" \
        "''${extra_env[@]}" \
        --workdir "$workdir" \
        ${imageRef}
    '';
  };
in {
  config = mkIf cfg.enable {
    home.packages = [sandbox];
  };
}
