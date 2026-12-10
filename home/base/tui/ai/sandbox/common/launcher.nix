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
  production = images.agent-image;
  profiles = import ./egress.nix;

  sandbox = pkgs.writeShellApplication {
    name = "sandbox";
    runtimeInputs = [pkgs.container pkgs.coreutils pkgs.git pkgs.socat];
    text = ''
      usage() {
        cat <<'EOF'
      Usage: sandbox shell [--git-metadata] [--test-socket PATH]
             sandbox pi [--git-metadata] [--cache] [-- PI_ARGS...]
             sandbox echo PATH
             sandbox ls [--slot N]
             sandbox export [--slot N] SESSION_FILE > out.jsonl
             sandbox import [--slot N] FILE.jsonl
             sandbox gc [--caches]

      sandbox pi also accepts --resume/-r, --continue/-c, --session ID and
      --slot N (0-9; separate transcript dir and lease for parallel sessions;
      prefer one worktree per writable session). --cache adds a size-capped
      per-project dependency cache volume at /cache; it persists until
      'sandbox gc --caches'. Without --slot, 'sandbox ls' lists all slots.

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

      Both launch commands accept --net none (default), --net allowlist or
      --net all. All attaches Apple's default NAT network without a proxy:
      guests can reach the internet, LAN and services exposed to the VM network.
      With allowlist, --profile node also permits registry.npmjs.org.
      The default allowlist permits github.com. Inference is unchanged.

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
        gc)
          shift
          caches=0
          while [ $# -gt 0 ]; do
            case "$1" in
              --caches) caches=1; shift ;;
              *) usage >&2; exit 2 ;;
            esac
          done
          # Launcher-scoped only: leases whose owner PID is gone, their
          # sandbox-pi-* VMs, and empty per-session socket dirs in /tmp.
          base=${escapeShellArg config.xdg.stateHome}/agent-sandbox/projects
          live=()
          for lease in "$base"/*/active "$base"/*/active-[0-9]; do
            [ -d "$lease" ] || continue
            pid=$(cat "$lease/pid" 2>/dev/null || true)
            if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
              live+=("$pid")
              continue
            fi
            echo "sandbox gc: removing stale lease $lease"
            rm -f -- "$lease/pid"
            rmdir -- "$lease" || true
          done
          for id in $(container ls --all --quiet 2>/dev/null | grep '^sandbox-pi-' || true); do
            if [ "''${#live[@]}" -eq 0 ]; then
              echo "sandbox gc: deleting $id"
              container delete --force "$id" >/dev/null 2>&1 || true
            else
              echo "sandbox gc: keeping $id (active sessions exist; stop it manually if orphaned)"
            fi
          done
          # Diagnostic shells hold no lease; keep their VMs only while some
          # `sandbox shell` launcher is still running.
          if ! /usr/bin/pgrep -u "$(id -u)" -f '/bin/sandbox shell( |$)' >/dev/null 2>&1; then
            for id in $(container ls --all --quiet 2>/dev/null | grep '^sandbox-shell-' || true); do
              echo "sandbox gc: deleting $id"
              container delete --force "$id" >/dev/null 2>&1 || true
            done
          fi
          for d in /tmp/sbh.* /tmp/sbe.*; do
            [ -d "$d" ] && [ -O "$d" ] || continue
            # Launcher-owned dirs record their wrapper PID. Remove sockets and
            # the directory once that PID is gone; without a PID record keep
            # the conservative socket check used by older launchers.
            if [ -f "$d/pid" ]; then
              pid=$(cat "$d/pid" 2>/dev/null || true)
              if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then continue; fi
              rm -f -- "$d/pid" "$d/h.sock" "$d/e.sock"
            fi
            if [ -S "$d/h.sock" ] || [ -S "$d/e.sock" ]; then continue; fi
            if rmdir -- "$d" 2>/dev/null; then echo "sandbox gc: removed $d"; fi
          done
          if [ "$caches" -eq 1 ]; then
            # Cache volumes are per project and explicit: only delete them
            # when no lease is live and no sandbox VM is running.
            if [ "''${#live[@]}" -ne 0 ] || container ls --quiet 2>/dev/null | grep -q '^sandbox-pi-'; then
              echo 'sandbox gc: refusing --caches while sandbox sessions are running' >&2
              exit 1
            fi
            for vol in $(container volume list --quiet 2>/dev/null | grep '^sandbox-cache-' || true); do
              echo "sandbox gc: deleting cache volume $vol"
              container volume delete "$vol" >/dev/null 2>&1 || true
            done
          elif container volume list --quiet 2>/dev/null | grep -q '^sandbox-cache-'; then
            echo 'sandbox gc: cache volumes kept (rerun with --caches to delete them)'
          fi
          exit 0
          ;;
        ls | export | import)
          action=$cmd
          slot=0
          slot_set=0
          shift
          while [ $# -gt 0 ]; do
            case "$1" in
              --slot)
                case "''${2:-}" in
                  [0-9]) slot=$2 ;;
                  *) echo 'sandbox: --slot requires a digit 0-9' >&2; exit 2 ;;
                esac
                slot_set=1
                shift 2
                ;;
              -h | --help) usage; exit 0 ;;
              --) shift; break ;;
              -*) echo "sandbox: unknown option: $1" >&2; exit 2 ;;
              *) break ;;
            esac
          done
          if root=$(git rev-parse --show-toplevel 2>/dev/null); then root=$(cd "$root" && pwd -P); else root=$(pwd -P); fi
          project_id=$(printf '%s' "$root" | /usr/bin/shasum -a 256)
          state=${escapeShellArg config.xdg.stateHome}/agent-sandbox/projects/''${project_id%% *}
          sessions_for() {
            if [ "$1" = 0 ]; then printf '%s/sessions' "$state"; else printf '%s/sessions-%s' "$state" "$1"; fi
          }
          if [ "$action" = ls ]; then
            [ $# -eq 0 ] || { usage >&2; exit 2; }
            if [ "$slot_set" -eq 1 ]; then
              dir=$(sessions_for "$slot")
              for f in "$dir"/*.jsonl; do
                [ -f "$f" ] && [ ! -L "$f" ] || continue
                printf '%s\t%s\n' "$(stat -c %Y "$f")" "$(basename "$f")"
              done | sort -rn -k1,1 | cut -f2-
            else
              {
                for s in 0 1 2 3 4 5 6 7 8 9; do
                  dir=$(sessions_for "$s")
                  for f in "$dir"/*.jsonl; do
                    [ -f "$f" ] && [ ! -L "$f" ] || continue
                    printf '%s\t%s\t%s\n' "$(stat -c %Y "$f")" "$s" "$(basename "$f")"
                  done
                done
              } | sort -rn -k1,1 | cut -f2- | awk -F '\t' '{ printf "%s\t%s\n", $1, $2 }'
            fi
            exit 0
          fi
          [ $# -eq 1 ] || { usage >&2; exit 2; }
          sessions=$(sessions_for "$slot")
          file=$1
          if [ "$action" = export ]; then
            # Transcript data only: plain *.jsonl files, never directories,
            # symlinks or anything else from the state dir.
            case "$file" in */* | .* | "") echo 'sandbox: export takes a session file name (see sandbox ls)' >&2; exit 2 ;; esac
            src="$sessions/$file"
            if [ -L "$src" ] || [ ! -f "$src" ]; then echo "sandbox: no such session in slot $slot: $file" >&2; exit 1; fi
            cat -- "$src"
          else
            case "$file" in *.jsonl) ;; *) echo 'sandbox: import requires a .jsonl file' >&2; exit 2 ;; esac
            if [ -L "$file" ] || [ ! -f "$file" ]; then echo "sandbox: not a regular file: $file" >&2; exit 1; fi
            umask 077
            mkdir -p "$sessions"
            dest="$sessions/$(basename "$file")"
            if [ -e "$dest" ]; then echo "sandbox: refusing to overwrite $dest" >&2; exit 1; fi
            cp -- "$file" "$dest"
            echo "sandbox: imported to $dest (Pi may need /fork or relocation if its recorded cwd differs)"
          fi
          exit 0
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
      slot=0
      cache=0
      pi_flags=()
      net_mode=none
      profile=default
      while [ $# -gt 0 ]; do
        case "$1" in
          --net)
            case "''${2:-}" in
              none | allowlist | all) net_mode=$2 ;;
              *) echo 'sandbox: --net requires none, allowlist or all' >&2; exit 2 ;;
            esac
            shift 2
            ;;
          --profile)
            case "''${2:-}" in
              default | node) profile=$2 ;;
              *) echo 'sandbox: --profile requires default or node' >&2; exit 2 ;;
            esac
            shift 2
            ;;
          --git-metadata)
            git_metadata=1
            shift
            ;;
          --cache)
            [ "$cmd" = pi ] || { usage >&2; exit 2; }
            cache=1
            shift
            ;;
          --slot)
            case "''${2:-}" in
              [0-9]) slot=$2 ;;
              *) echo 'sandbox: --slot requires a digit 0-9' >&2; exit 2 ;;
            esac
            shift 2
            ;;
          --resume | -r | --continue | -c)
            [ "$cmd" = pi ] || { usage >&2; exit 2; }
            pi_flags+=("$1")
            shift
            ;;
          --session)
            [ "$cmd" = pi ] || { usage >&2; exit 2; }
            # Pi session IDs/files only; must not name a host path.
            case "''${2:-}" in
              "" | */* | .*) echo 'sandbox: --session requires a session id or file name' >&2; exit 2 ;;
            esac
            pi_flags+=(--session "$2")
            shift 2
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

      if [ "$profile" != default ] && [ "$net_mode" != allowlist ]; then
        echo 'sandbox: --profile requires --net allowlist' >&2
        exit 2
      fi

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
      tty_saved=""
      tty_dirty=0
      if [ -t 0 ] && [ -t 1 ]; then
        tty+=(--tty)
        tty_saved=$(stty -g 2>/dev/null || true)
      fi
      # shellcheck disable=SC2329 # invoked from cleanup traps
      restore_tty() {
        # A guest TUI killed from outside cannot undo its terminal modes, and
        # a killed `container run` client cannot undo raw mode. Reset both
        # once the client is gone: mouse reporting (1000/1002/1003/1005/1006/
        # 1015), focus events, bracketed paste, synchronized output, the
        # alternate screen, kitty keyboard flags and modifyOtherKeys; then
        # show the cursor and restore the saved line discipline.
        [ -n "$tty_saved" ] || return 0
        # A clean exit already restored everything; skip the reset so it
        # cannot disturb the shell prompt.
        [ "$tty_dirty" -eq 1 ] || return 0
        printf '\033[?1000l\033[?1002l\033[?1003l\033[?1005l\033[?1006l\033[?1015l\033[?1004l\033[?2004l\033[?2026l\033[?1049l\033[<u\033[>4;0m\033[?25h' 2>/dev/null || true
        stty "$tty_saved" 2>/dev/null || true
      }
      guest_command=()
      run_options=()
      runtime_id=""
      run_pid=""
      egress_dir=""
      egress_pid=""
      # shellcheck disable=SC2329 # invoked from an EXIT trap
      cleanup_runtime() {
        # `container run --rm` removes the VM when its client exits; stop and
        # delete by name first so a stuck client cannot orphan it.
        if [ -n "$runtime_id" ]; then
          container stop --time 2 "$runtime_id" >/dev/null 2>&1 || true
          container delete --force "$runtime_id" >/dev/null 2>&1 || true
        fi
        if [ -n "$run_pid" ]; then
          kill "$run_pid" 2>/dev/null || true
          wait "$run_pid" 2>/dev/null || true
        fi
        restore_tty
      }
      # shellcheck disable=SC2329 # invoked from an EXIT trap
      cleanup_egress() {
        if [ -n "$egress_pid" ]; then
          kill "$egress_pid" 2>/dev/null || true
          wait "$egress_pid" 2>/dev/null || true
        fi
        if [ -n "$egress_dir" ]; then
          rm -f -- "$egress_dir/e.sock" "$egress_dir/pid"
          rmdir -- "$egress_dir" || true
        fi
      }
      trap cleanup_egress EXIT
      trap 'exit 130' INT
      trap 'exit 143' TERM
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
        # Slot 0 keeps the original layout; other slots get their own
        # transcript directory and lease so parallel sessions never share a
        # writable transcript (or pick up another slot's via --continue).
        if [ "$slot" = 0 ]; then sessions="$state/sessions" active="$state/active"
        else sessions="$state/sessions-$slot" active="$state/active-$slot"; fi
        mkdir -p "$sessions"
        if ! mkdir "$active"; then
          echo "sandbox: slot $slot already has an active Pi session (use --slot N, or 'sandbox gc' for a stale lease)" >&2
          exit 1
        fi
        printf '%s\n' "$$" >"$active/pid"
        printf '%s\n' "$root" >"$state/root"
        project_hash=''${project_id%% *}
        relay_dir=""
        relay_supervisor=""
        herdr_mounted=0
        runtime_id="sandbox-pi-$(/usr/bin/uuidgen | tr '[:upper:]' '[:lower:]')"
        run_options+=(--name "$runtime_id")
        # shellcheck disable=SC2329 # invoked from an EXIT trap
        cleanup_pi() {
          cleanup_egress
          cleanup_runtime
          if [ -n "$relay_supervisor" ]; then
            kill "$relay_supervisor" 2>/dev/null || true
            wait "$relay_supervisor" 2>/dev/null || true
          fi
          if [ "$herdr_mounted" -eq 1 ]; then
            ${lib.getExe pkgs.agent-herdr-relay} --release --upstream "$HERDR_SOCKET_PATH" --pane "$HERDR_PANE_ID" || true
          fi
          if [ -n "$relay_dir" ]; then
            rm -f -- "$relay_dir/h.sock" "$relay_dir/pid"
            rmdir -- "$relay_dir" || true
          fi
          rm -f -- "$active/pid"
          rmdir "$active"
        }
        trap cleanup_pi EXIT
        trap 'exit 130' INT
        trap 'exit 143' TERM

        if [ "''${HERDR_ENV:-}" = 1 ] && [ -n "''${HERDR_PANE_ID:-}" ] && [ -S "''${HERDR_SOCKET_PATH:-}" ]; then
          relay_dir=$(mktemp -d /tmp/sbh.XXXXXXXX)
          printf '%s\n' "$$" >"$relay_dir/pid"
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
          --mount "type=bind,source=$sessions,target=/sessions"
          --tmpfs "/tmp:rw,size=128m,mode=1777")
        extra_env+=(--env "TERM=''${TERM:-xterm-256color}")
        guest_command=(/bin/sandbox-pi-entry "''${pi_flags[@]}" "$@")
      else
        archive=${production}
        ref=${production.imageRef}
        run_options+=(--tmpfs "/tmp:rw,size=128m,mode=1777")
        extra_env+=(--env HOME=/tmp)
        guest_command=(/bin/sh)
        # Diagnostics get the same signal handling as Pi but no lease. They
        # still need a name so cleanup can stop the VM if the client dies.
        runtime_id="sandbox-shell-$(/usr/bin/uuidgen | tr '[:upper:]' '[:lower:]')"
        run_options+=(--name "$runtime_id")
        # shellcheck disable=SC2329 # invoked from an EXIT trap
        cleanup_shell() {
          cleanup_egress
          cleanup_runtime
        }
        trap cleanup_shell EXIT
        trap 'exit 130' INT
        trap 'exit 143' TERM
      fi
      container image load --input "$archive"

      if [ "$cache" -eq 1 ]; then
        cache_vol="sandbox-cache-$project_hash"
        if ! container volume list --quiet 2>/dev/null | grep -qx "$cache_vol"; then
          if ! container volume create -s 4G --label "sandbox-cache=$project_hash" "$cache_vol" >/dev/null; then
            echo 'sandbox: could not create cache volume' >&2
            exit 1
          fi
          # The ext4 volume root is root-owned. Prepare the writable tree once
          # as guest root (no network, read-only image), then run as the host
          # uid/gid like every other sandbox process.
          if ! container run --rm --network none --read-only --entrypoint /bin/busybox \
            -v "$cache_vol:/cache" "$ref" sh -c "/bin/busybox mkdir -p /cache/npm /cache/pip /cache/cargo /cache/go /cache/bun /cache/yarn /cache/uv /cache/xdg && /bin/busybox chown -R $(id -u):$(id -g) /cache"; then
            container volume delete "$cache_vol" >/dev/null 2>&1 || true
            echo 'sandbox: could not prepare cache volume' >&2
            exit 1
          fi
        fi
        extra_mounts+=(-v "$cache_vol:/cache")
        extra_env+=(
          --env npm_config_cache=/cache/npm
          --env PIP_CACHE_DIR=/cache/pip
          --env CARGO_HOME=/cache/cargo
          --env GOMODCACHE=/cache/go/pkg/mod
          --env GOCACHE=/cache/go/build
          --env BUN_INSTALL_CACHE_DIR=/cache/bun
          --env YARN_CACHE_FOLDER=/cache/yarn
          --env UV_CACHE_DIR=/cache/uv
          --env XDG_CACHE_HOME=/cache/xdg
        )
      fi

      network=(--network none)
      if [ "$net_mode" = all ]; then
        # Explicit opt-in only; failures in other modes never select this.
        network=(--network default)
        echo 'sandbox: warning: unrestricted network enabled' >&2
      fi

      if [ "$net_mode" = allowlist ]; then
        case "$profile" in
          default) hosts=${escapeShellArg (concatStringsSep "," profiles.default)} ;;
          node) hosts=${escapeShellArg (concatStringsSep "," profiles.node)} ;;
        esac
        egress_dir=$(mktemp -d /tmp/sbe.XXXXXXXX)
        printf '%s\n' "$$" >"$egress_dir/pid"
        egress_socket="$egress_dir/e.sock"
        ${lib.getExe pkgs.agent-egress-proxy} --socket "$egress_socket" --allow "$hosts" &
        egress_pid=$!
        for _ in 1 2 3 4 5 6 7 8 9 10; do
          if [ -S "$egress_socket" ] && [ -w "$egress_socket" ]; then break; fi
          sleep 0.1
        done
        if ! kill -0 "$egress_pid" 2>/dev/null || [ ! -S "$egress_socket" ] || [ ! -w "$egress_socket" ]; then
          echo 'sandbox: host egress proxy unavailable' >&2
          exit 1
        fi
        extra_mounts+=(--volume "$egress_socket:/run/sandbox/egress.sock")
        proxy_url=http://127.0.0.1:18080
        extra_env+=(--env "HTTPS_PROXY=$proxy_url" --env "https_proxy=$proxy_url"
          --env "HTTP_PROXY=$proxy_url" --env "http_proxy=$proxy_url"
          --env "NO_PROXY=localhost,127.0.0.1" --env "no_proxy=localhost,127.0.0.1")
        guest_command=(/bin/sandbox-egress-entry "''${guest_command[@]}")
      fi

      # Run as the host uid/gid so files created in the mounted project keep
      # the intended host ownership. The root filesystem stays read-only, so
      # no host path is writable except the project mount.
      # Run in the background and wait so TERM/INT to the wrapper can run the
      # cleanup traps; a foreground child defers traps until it exits.
      # Background commands would otherwise get /dev/null for stdin, so keep a
      # duplicate of the real stdin for the interactive session.
      exec 9<&0
      container run \
        --rm \
        --init \
        "''${tty[@]}" \
        "''${run_options[@]}" \
        "''${network[@]}" \
        --read-only \
        --cap-drop ALL \
        --user "$(id -u):$(id -g)" \
        --mount type=bind,source="$root",target=/workspace \
        "''${extra_mounts[@]}" \
        "''${extra_env[@]}" \
        --workdir "$workdir" \
        "$ref" "''${guest_command[@]}" <&9 &
      run_pid=$!
      tty_dirty=1
      run_status=0
      wait "$run_pid" || run_status=$?
      run_pid=""
      # Only a zero exit means the guest TUI shut down on its own terms.
      if [ "$run_status" -eq 0 ]; then tty_dirty=0; fi
      exit "$run_status"
    '';
  };
in {
  config = mkIf cfg.enable {
    home.packages = [sandbox];
  };
}
