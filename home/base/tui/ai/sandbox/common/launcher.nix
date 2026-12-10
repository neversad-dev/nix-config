{
  config,
  lib,
  outputs,
  pkgs,
  ...
}:
with lib; let
  cfg = config.features.ai.sandbox;
  images = outputs.packages.aarch64-darwin;
  diagnostic = images.agent-image-diagnostic;
  production = images.agent-image;

  sandbox = pkgs.writeShellApplication {
    name = "sandbox";
    runtimeInputs = [pkgs.container pkgs.git pkgs.socat];
    text = ''
      usage() {
        cat <<'EOF'
      Usage: sandbox shell [--git-metadata] [--test-socket PATH]
             sandbox pi [--git-metadata] [-- PI_ARGS...]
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
        shell | pi) ;;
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
          --)
            [ "$cmd" = pi ] || exit 2
            shift
            break
            ;;
          --test-socket)
            if [ "$cmd" != shell ] || [ $# -lt 2 ]; then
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
      tty=(--interactive)
      if [ -t 0 ] && [ -t 1 ]; then tty+=(--tty); fi
      guest_command=()
      run_options=()
      if [ "$cmd" = pi ]; then
        archive=${production}
        ref=${production.imageRef}
        socket=${escapeShellArg cfg.llmProxy.socketPath}
        if [ ! -S "$socket" ]; then
          echo 'sandbox: host inference socket missing' >&2
          exit 1
        fi
        umask 077
        project_id=$(printf '%s' "$root" | /usr/bin/shasum -a 256)
        state=${escapeShellArg config.xdg.stateHome}/agent-sandbox/projects/''${project_id%% *}
        mkdir -p "$state/sessions"
        if ! mkdir "$state/active"; then
          echo 'sandbox: project already has an active Pi session (or a stale active directory)' >&2
          exit 1
        fi
        relay_dir=""
        relay_supervisor=""
        herdr_mounted=0
        runtime_id="sandbox-pi-$(/usr/bin/uuidgen | tr '[:upper:]' '[:lower:]')"
        run_options+=(--name "$runtime_id")
        cleanup_pi() {
          container stop --time 2 "$runtime_id" >/dev/null 2>&1 || true
          container delete --force "$runtime_id" >/dev/null 2>&1 || true
          if [ -n "$relay_supervisor" ]; then
            kill "$relay_supervisor" 2>/dev/null || true
            wait "$relay_supervisor" 2>/dev/null || true
          fi
          if [ "$herdr_mounted" -eq 1 ]; then
            ${lib.getExe pkgs.agent-herdr-relay} --release --upstream "$HERDR_SOCKET_PATH" --pane "$HERDR_PANE_ID" || true
          fi
          if [ -n "$relay_dir" ]; then
            rm -f -- "$relay_dir/h.sock"
            rmdir -- "$relay_dir" || true
          fi
          rmdir "$state/active"
        }
        trap cleanup_pi EXIT
        trap 'exit 130' INT
        trap 'exit 143' TERM

        if [ "''${HERDR_ENV:-}" = 1 ] && [ -n "''${HERDR_PANE_ID:-}" ] && [ -S "''${HERDR_SOCKET_PATH:-}" ]; then
          relay_dir=$(mktemp -d /tmp/sbh.XXXXXXXX)
          relay_socket="$relay_dir/h.sock"
          (
            child=""
            trap 'if [ -n "$child" ]; then kill "$child" 2>/dev/null || true; wait "$child" 2>/dev/null || true; fi; exit 0' TERM INT
            while :; do
              ${lib.getExe pkgs.agent-herdr-relay} --socket "$relay_socket" --upstream "$HERDR_SOCKET_PATH" --pane "$HERDR_PANE_ID" &
              child=$!
              wait "$child" || true
              child=""
              sleep 1
            done
          ) &
          relay_supervisor=$!
          for _ in 1 2 3 4 5 6 7 8 9 10; do
            if [ -S "$relay_socket" ] && [ -w "$relay_socket" ]; then
              extra_mounts+=(--volume "$relay_socket:/run/sandbox/herdr.sock")
              extra_env+=(--env HERDR_ENV=1 --env "HERDR_PANE_ID=$HERDR_PANE_ID" --env HERDR_SOCKET_PATH=/run/sandbox/herdr.sock)
              herdr_mounted=1
              break
            fi
            sleep 0.1
          done
          if [ "$herdr_mounted" -ne 1 ]; then
            echo 'sandbox: Herdr status relay unavailable; continuing without Herdr' >&2
          fi
        fi
        extra_mounts+=(--volume "$socket:/run/sandbox/llm.sock"
          --mount "type=bind,source=$state/sessions,target=/sessions"
          --tmpfs "/tmp:rw,size=128m,mode=1777")
        extra_env+=(--env "TERM=''${TERM:-xterm-256color}")
        guest_command=(/bin/sandbox-pi-entry "$@")
      else
        archive=${diagnostic}
        ref=${diagnostic.imageRef}
      fi
      container image load --input "$archive"

      # Run as the host uid/gid so files created in the mounted project keep
      # the intended host ownership. The root filesystem stays read-only, so
      # no host path is writable except the project mount.
      container run \
        --rm \
        --init \
        "''${tty[@]}" \
        "''${run_options[@]}" \
        --network none \
        --read-only \
        --cap-drop ALL \
        --user "$(id -u):$(id -g)" \
        --mount type=bind,source="$root",target=/workspace \
        "''${extra_mounts[@]}" \
        "''${extra_env[@]}" \
        --workdir "$workdir" \
        "$ref" "''${guest_command[@]}"
    '';
  };
in {
  config = mkIf cfg.enable {
    home.packages = [sandbox];
  };
}
