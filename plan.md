# Per-project Pi sandboxes on macOS — implementation plan

Run one Apple `container` Linux microVM per agent session, with limited mounts and no direct network egress. Keep Herdr and the real OpenRouter key on the host. Manage the runtime, image, config and services with Nix, nix-darwin and Home Manager. No Docker Desktop, Homebrew runtime casks or registry login. Keep host Pi working until cutover.

## Current status

Steps 1–9 are done and verified on `mbair` (through `7e57cf2`). The sandbox is usable alongside host Pi. **Step 10 (cutover) is deliberately on hold:** host Pi stays installed until it is scheduled. Design items that no step implemented are listed under [Deferred](#deferred); none of them blocks Step 10.

## Verified starting point

- On `mbair` (arm64, macOS 27.0.1/26A434), the pinned nixpkgs `container` 1.5.0 built from source in about 25 minutes including downloads. Its output was not on `cache.nixos.org` at the time. CLI help was checked; the runtime was **not** started. VM behavior is still an acceptance gate.
- Apple source handles `--network none` as no network attachments, with guest loopback brought up by vminit. The runtime forwards an individual host UNIX socket passed with `--volume HOST_SOCKET:GUEST_SOCKET` over vsock into the guest. `--publish-socket` is the opposite direction. Test permissions and operation with `--network none` and a read-only root before relying on this.
- Apple's documented host-loopback mechanism configures a name with `sudo container system dns create host.container.internal --localhost <ipv4-address>`. This is not automatic Docker-compatible DNS; it uses PF, loses its rule on restart and disables Private Relay. The plan does not use it.
- A Darwin `dockerTools.streamLayeredImage` with `architecture = "arm64"` and cached `aarch64-linux` contents built and streamed a Docker archive on the Mac. Skopeo converted it to an OCI-layout tar with a full reference annotation understood by the Apple loader source. Actual import and boot remain untested.
- Determinate manages Nix (`nix.enable = false`). `/etc/nix/nix.conf` includes `/etc/nix/nix.custom.conf`; the latter contained no active local settings. The pinned nix-darwin `nix.linux-builder` asserts `nix.enable`. Do not enable it or assume Darwin's existing `nix.settings` and `nix.extraOptions` change the daemon.
- The pinned HM option is `programs.pi-coding-agent.models`, not `settings.models`. It generates `models.json` with top-level `providers`. Pi 1.7.0 supports overriding a built-in provider's `baseUrl`; authentication precedence is CLI, `auth.json`, `models.json`, then environment/ambient credentials. The existing auth entry uses `type: "api_key"` and a `key` containing a `!command`. The guest needs no host auth file.
- `osConfig.age.secrets."openrouter-pi".path` evaluates to `/run/agenix/openrouter-pi`; `/run/agenix` points to the active generation. The plaintext is owned by the primary user, mode `0500`, and is not in the Nix store.
- A live Herdr pane had `HERDR_ENV=1`, `HERDR_PANE_ID`, `HERDR_SOCKET_PATH`, and a separate `SSH_AUTH_SOCK`. `herdr api schema --json` confirmed protocol 22 and that **both** report methods accept `resume_argv`, an executable host resume command. Filtering method names alone is not sufficient.
- This checkout is a linked Git worktree: `.git` points outside the project. Test it separately from a normal clone.

## Architecture and modules

The launcher uses `container run`, not `container machine`, which has host-home integration. A private per-session runtime directory carries individual service sockets. A supervised guest `socat` bridge exposes only guest loopback `127.0.0.1:8080` for inference; Pi uses `http://127.0.0.1:8080/api/v1` with a dummy key and keeps the `openrouter/auto` model. An optional egress bridge listens on guest loopback port 3128. The Herdr extension runs **inside** the guest and talks directly to its filtered UNIX socket. Neither mode needs a network interface, host TCP listener or DNS alias. Fail closed if the required socket transport is unavailable.

| Path (relative to repo)                                                | Responsibility                                                                           |
| ---------------------------------------------------------------------- | ---------------------------------------------------------------------------------------- |
| `home/base/tui/ai/sandbox/default.nix`                                 | Feature gate and shared `agents.sandbox` options; explicitly import internal modules.    |
| `home/base/tui/ai/sandbox/common/pi-config.nix`                        | Settings, provider, theme, extensions and context shared with `home/base/tui/ai/pi.nix`. |
| `home/base/tui/ai/sandbox/common/image.nix`                            | Guest closure and config files, image packing and versioned local reference.             |
| `home/base/tui/ai/sandbox/common/launcher.nix`                         | Project selection, lifecycle, helper supervision and CLI.                                |
| `home/base/tui/ai/sandbox/common/llm-proxy.nix`, `common/egress.nix`   | Inference service config and named egress profiles.                                      |
| `home/base/tui/ai/sandbox/backends/darwin.nix`                         | Apple CLI, kernel/init assets, launchd and socket transport.                             |
| `home/base/tui/ai/sandbox/backends/nixos.nix`                          | Future options and adapter contract only (deferred; not created).                        |
| `pkgs/agent-herdr-relay/`, `pkgs/agent-llm-proxy/`, `pkgs/default.nix` | Host packages and protocol/policy tests.                                                 |

Shared options cover enable, image packages and extra contents, Pi settings/models/context/extensions, resources, extra mounts, state/runtime paths, egress modes/profiles, trusted host-side project overrides, `llmProxy.keyFile` and Herdr enable/package. The relay's two-method allowlist is fixed. The adapter owns runtime health, image load/identity, mount translation, attached launch, stop/delete and socket transport. Darwin-specific options supply the runtime package, launchd bindings, pinned kernel/init and system config. NixOS stubs name the OCI runtime, isolation driver, user namespace and systemd units. `home/hosts/darwin/mbair.nix` supplies the secret **path**, not its contents. Keep Android/HM 24.05 and other `features.ai.enable` consumers unchanged. As built, only `features.ai.sandbox.enable` and `features.ai.sandbox.llmProxy.*` exist; the rest of this option surface is [deferred](#deferred).

### Inference proxy

Run a user launchd agent on a UNIX socket in a private directory. Caddy was not adopted: its runtime file-loading contract for substituting a per-request credential header could not be shown to be safe, and neither Caddy nor nginx can express the destination and header policy below without extra machinery. The chosen implementation is a small compiled Go proxy (`pkgs/agent-llm-proxy/`, standard library only) whose policy is fixed in code and covered by unit tests. The key is never placed in an environment variable.

Open the ragenix file at request time through its stable path; reject missing/invalid credentials and never write key bytes to config, argv, environment, logs or errors. Reopening the path allows atomic ragenix rotation without a daemon restart. Replace client credentials and forward to a fixed `https://openrouter.ai` upstream over verified TLS. Start with `POST /api/v1/chat/completions` only; disallow redirects, CONNECT and key/account endpoints. Test streaming/cancellation, header stripping, request and concurrency bounds, and sanitized failures. Use a dedicated credit-limited key; access to the socket permits inference and can incur costs even though it cannot disclose the key.

### Egress modes

| Launch mode            | Runtime network                 | Guest access                                                                                                                                                                  |
| ---------------------- | ------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `--net none` (default) | `--network none`, loopback only | Inference plus filtered Herdr status when launched in a pane. Model-only, not a literal air gap from OpenRouter.                                                              |
| `--net allowlist`      | Same no-NIC setup               | Adds an HTTP(S) forward proxy on a per-session socket, exposed on guest loopback via `HTTP_PROXY`/`HTTPS_PROXY` and lowercase equivalents. Set `NO_PROXY` for guest loopback. |
| `--net all` (explicit) | Apple `default` NAT network     | Unrestricted: internet, LAN and VM-network services, no proxy; prints a warning. Never selected as a fallback (added in Step 8).                                              |

A bridge or routed network is unnecessary. Proxy variables are convenience, not enforcement; the lack of a route is the boundary. Evaluate tinyproxy first, but require exact host and port checks, denial of IP literals and private/loopback/link-local/metadata destinations, and resolution bound to the connection for both IPv4 and IPv6. If tinyproxy cannot enforce those requirements, use Squid with proven policy or a narrow compiled proxy. Host DNS stays behind the forward proxy; no unrestricted DNS or raw TCP. Do not silently fall back to open internet.

Default allowlist profiles for opt-in launches: `git` (`github.com`, `codeload.github.com`, `api.github.com`, `objects.githubusercontent.com`, `raw.githubusercontent.com`, `release-assets.githubusercontent.com`) and `node` (`registry.npmjs.org`). Optional: Python (`pypi.org`, `files.pythonhosted.org`), Rust (`index.crates.io`, `static.crates.io`, `crates.io`), Go (`proxy.golang.org`, `sum.golang.org`), Nix (`cache.nixos.org`). Extend in trusted Nix host config or per launch with `--allow example.com`; never take allowlists from guest-writable project config. Hostname allowances do not make a service read-only or prevent exfiltration. As built, `common/egress.nix` has `default` (`github.com`) and `node` (`github.com`, `registry.npmjs.org`); the full `git` host list, optional profiles, host-config overrides and `--allow` are [deferred](#deferred).

`npm ci`, `cargo fetch`, `pip` and `go mod` need dependencies cached or an allowlist. Redirects to undeclared CDNs, Git SSH, tools ignoring the proxy, private dependencies needing credentials and tests calling arbitrary APIs fail. Use HTTPS for public git fetches; push from the host. Keep Linux build outputs separate from macOS `node_modules`, `.venv` and compiled targets.

### Mounts, sessions and UX

Mount the canonical project root RW at a stable guest path, preserving the launch subdirectory. Extras are explicit and RO by default; validate canonical sources and mount targets. Never mount `$HOME`, host Pi state, secret directories, host runtime/Nix sockets, or the SSH agent. Do not automatically expose the Git common dir: prefer independent checkouts, or opt in to a narrowly scoped RO Git metadata mount for linked worktree reads. Writable Git operations may not work in that configuration. Use a read-only root, size-limited tmpfs, a non-root guest user, `--cap-drop ALL`, no nested virtualization and explicit environment forwarding only. VERIFY ownership, ACLs and socket permissions rather than assuming UID 501/GID 20 maps directly. Keep host socket directories `0700` and use short socket paths.

Persist transcripts outside the project in a dedicated per-project state directory; set Pi's `--session-dir` explicitly. Keep the agent config/extensions declarative and separate from persistent state; use an ephemeral writable home for runtime files. Optional capped named volumes cache Linux dependencies. Each session gets its own VM, using project slug/hash plus a unique suffix; pane identity is separate from the runtime ID. Prefer separate worktrees for parallel edits, and prevent concurrent writes to the same transcript with slots or an exclusive lease. Project files, transcripts and optional cache survive deletion; tmpfs and runtime sockets do not. Resume with `sandbox pi --resume` or `--continue`; export reviewed JSONL only, preserve guest CWD across hosts or use Pi's fork/relocation flow. Transcripts may contain sensitive project data.

Launcher UX: `sandbox pi [--net none|allowlist] [--allow DOMAIN] [--mount PATH[:ro]] [--cpus N] [--memory SIZE] [-- pi-args]`, plus `sandbox shell` for diagnostics and direct convenience flags for `--resume`, `--continue` and `--session`. Validate host-side `AGENT_SANDBOX_NET`, `AGENT_SANDBOX_CPUS` and `AGENT_SANDBOX_MEMORY`; don't blindly pass environment through. Launch attached with `--rm -it --init`; supervise bridges and release resources on signals and exit. Clean only launcher-owned IDs and stale runtime directories; named caches require explicit GC. Herdr invokes the same host launcher in a pane, not a different container entrypoint. As built: `sandbox pi|shell` with `--net`, `--profile`, `--git-metadata`, `--cache`, `--slot`, `--resume`, `--continue`, `--session`, plus `sandbox ls|export|import|gc`; `--allow`, `--mount`, `--cpus`, `--memory` and the `AGENT_SANDBOX_*` variables are [deferred](#deferred).

### Herdr filter

Bake the pinned `herdr-agent-state.ts` into the guest from the Herdr integration asset. The host launcher selects the host socket and pane from its own pane context. Pass `HERDR_ENV=1`, the pane ID and the **guest** relay path only. Outside Herdr, omit all three and the relay. Parse bounded JSON lines and reconstruct upstream requests from a strict schema. Allow exactly `pane.report_agent` and `pane.report_agent_session`; reject mismatched pane IDs and bind all forwarded requests to the launcher's pane. Set fixed `source` and `agent`; validate state (`working`, `blocked`, `idle`) and bounded messages and identifiers. Drop guest `resume_argv`, arbitrary paths and unknown fields; prefer opaque session IDs and test that Herdr accepts them. If a path is needed, use a host-derived validated mapping, not a guest-provided path. Do not enable automated host resume. Only the trusted launcher may send a fixed `pane.release_agent` on exit.

Use bounded connections, rate, line size and timeouts; return sanitized acknowledgements/errors. The extension retries with brief timeouts. If the relay dies, Pi continues, the sidebar may go stale, and a restarted relay picks up fresh reports. Never fall back to forwarding the raw Herdr socket.

## Rollout

Run `just darwin-build mbair` before each switch and `just darwin mbair` when ready. Use `just fmt` and `just fmt-check` for implementation changes. The `sandbox` command and the `just sandbox-*` recipes now exist (Steps 3–9); interfaces under [Deferred](#deferred) do not. Use disposable projects without secrets until the security checks pass.

### 1. Install Apple container tooling — small

**Goal / Changes:** Add `pkgs.container` to the Home Manager package list in `backends/darwin.nix`, gate it in `sandbox/default.nix` and enable on `home/hosts/darwin/mbair.nix`. Start manually for the first smoke test; then declare startup, runtime config, and pinned kernel/VM-init assets in the backend. Prefer a Nix-fetched kernel and digest-pinned OCI init image loaded locally; verify `container system kernel set --tar` or `--binary` with local assets. On runtime package updates, restart services whose install root has changed.

**Verification:** `container --version` reports 1.5.0. Check `container --help`, `container run --help` and `container image load --help`. `container system start --enable-kernel-install && container system status` starts the bootstrap service. `container run --rm docker.io/library/alpine:latest uname -m` prints `aarch64` without login. Repeat after login/reboot with declared pinned startup.

**Acceptance:** Runtime is installed by Nix, starts without a manual kernel prompt in the declared configuration, and leaves host Pi working.

**Status: done** (on `mbair`, including a reboot test).

- Added `home/base/tui/ai/sandbox/default.nix` with `features.ai.sandbox.enable`, enabled in `home/hosts/darwin/mbair.nix`. `backends/darwin.nix` is imported unconditionally and gates itself with `mkIf`, because `imports` cannot depend on `config`. The Android config evaluates with the sandbox disabled.
- `backends/darwin.nix` installs `pkgs.container` 1.5.0. It is not on `cache.nixos.org`; the store path must survive GC or it rebuilds from source (~25 min).
- Kernel: `container system start` fetches `kata-static-3.32.0-arm64.tar.zst` from a URL hardcoded in the apiserver. The backend pins that tarball by sha256 (`8736c054…`, matching the GitHub release digest) and extracts `vmlinux-6.18.35-197-debug` (sha256 `fb2cfb79…`), byte-identical to the CLI's own download.
- Startup: `container system start` registers `com.apple.container.apiserver` and its plugins with launchd imperatively, and nothing restarts them after reboot. A HM `launchd.agents.sandbox-container-start` (`RunAtLoad`, one-shot) runs `container system start --enable-kernel-install` and `container system kernel set --binary <pinned> --force`. The script embeds the runtime and kernel store paths, so a runtime bump changes the agent and re-runs it on switch.
- Verified after login and reboot: agent `last exit code = 0`, `container system status` reports `running`, `container run --rm docker.io/library/alpine:latest uname -m` prints `aarch64` without registry login, `pi --version` still reports 1.7.0.
- vminit: `ghcr.io/apple/containerization/vminit:0.47.0` is pinned by digest `sha256:4c1836052eafcbc944c403fb23ded06562962d2402c9dcc651495a32300614df` in `common/vminit.nix` and preloaded into Apple's content store by `sandbox-container-start`. Apple's CLI has no `system property set`; preloading the exact digest is the pinning mechanism.
- Open: the pinned kernel is the kata **debug** build, matching the CLI default. Decide later whether to switch to the plain `vmlinux-6.18.35-197`.

### 2. Build and import a minimal Nix image — medium

**Goal / Changes:** Add `common/image.nix` and `packages.aarch64-darwin.agent-image-hello` in `flake.nix`. Use a Darwin `dockerTools.streamLayeredImage` packer with `pkgsFor "aarch64-linux"` contents (static hello/BusyBox), explicit arm64 metadata, and a Darwin derivation converting the Docker archive to OCI with Skopeo. For production use an immutable versioned reference, and refuse to let a missing local image trigger an unplanned registry pull.

**Verification:** `nix build --accept-flake-config .#agent-image-hello --dry-run`; inspect the derivations to build, as Linux **substitutions** are expected. Run `nix build --accept-flake-config .#agent-image-hello && container image load --input result`, then `container image list` and `container run --rm --network none localhost/agent-sandbox:hello echo ok`. Expect `ok`.

**Acceptance:** OCI import and arm64 boot work without `--force`, `container init/import`, Docker, or a local Linux builder. Cached Linux closures are enough for the Mac packer. For cache misses prefer a separate native ARM Linux Nix builder and verified artifact or signed cache. If a local builder is needed later, use a dedicated builder VM with SSH and Determinate's `nix.custom.conf`, or transfer the built image; verify trust and a trivial Linux build first. Do not assume Apple BuildKit is a Nix builder or reuse an agent VM as one.

**Status: done** (on `mbair`).

- Added `home/base/tui/ai/sandbox/common/image.nix` and `packages.aarch64-darwin.agent-image-hello`.
- The Darwin packer uses `dockerTools.streamLayeredImage` with `architecture = "arm64"` and cached static `aarch64-linux` hello/BusyBox outputs. A Darwin-built symlink farm provides `/bin`; no Linux builder is required.
- The Docker archive is converted to an OCI-layout tar with Skopeo using a local `insecureAcceptAnything` policy (no registry access or signatures involved in the conversion). The image reference is `localhost/agent-sandbox:hello` with `org.opencontainers.image.ref.name` set by Skopeo.
- Verified: `nix build --accept-flake-config .#agent-image-hello --dry-run` (Linux outputs were substitutions), `nix build --accept-flake-config .#agent-image-hello`, `container image load --input result`, `container image list`, and `container run --rm --network none localhost/agent-sandbox:hello echo ok` printed `ok`.
- vminit is pinned separately in `common/vminit.nix` as a fixed-output OCI archive (`sha256:4c1836052eafcbc944c403fb23ded06562962d2402c9dcc651495a32300614df`) and preloaded by `sandbox-container-start`; Apple's CLI has no `system property set`, so the preload is the pinning mechanism. `just darwin-build mbair` passes; the configuration has not been switched yet.

### 3. Verify mounts, TTY and ownership — medium

**Goal / Changes:** Add `common/launcher.nix` and diagnostic shell tooling to the image. Provide `sandbox shell`, minimal mounts and an attached non-root TTY. Test a harmless host UNIX echo service forwarded into the guest before committing to this transport.

**Verification:** In a disposable checkout run `sandbox shell`; inside run `pwd; ls; id; git status; stty size`. Resize the pane and repeat `stty size`. `touch .sandbox-probe` writes to the checkout and `touch /etc/sandbox-probe` fails; `stat -f '%Su:%Sg' .sandbox-probe` on the host reports the intended host owner. Confirm a symlink to an unmounted sentinel does not expose it. Test the linked worktree with explicit RO Git metadata separately. Check the echo socket is reachable as the guest user with `--network none` and the read-only root, and check `container ls -a` for disappearance of the test ID on exit.

**Acceptance:** TTY, checkout writes and socket transport work without mounting home or using an unrestricted network. Do not proceed if socket transport needs a weaker boundary.

**Status: done** (on `mbair`). Tested in four manual phases.

- `sandbox shell` lives in `common/launcher.nix`; a `diagnostic = true` variant of the shared image builder in `common/image.nix` adds BusyBox applets, static git, socat and `/run/sandbox/`. The tag is derived from the rootfs hash and the launcher loads the exact archive — a missing tag never falls back to the registry.
- The launcher runs `--rm --init -it --network none --read-only --cap-drop ALL --user $(id -u):$(id -g)` and mounts only the project: the git toplevel (or CWD outside a repo) read-write at `/workspace`, preserving the launch subdirectory. Nothing else is mounted; TTY resize propagates (`stty size`); `container ls -a` is empty after exit; `touch /workspace/x` works while the read-only root rejects writes; guest-created files carry the host owner's uid/gid.
- Linked worktrees fail closed: the `.git` gitfile points at an absolute host path that does not exist in the guest, so `git status` errors out with no repository accessible. The opt-in `sandbox shell --git-metadata` mounts only the common `.git` directory read-only at `/git` and sets `GIT_DIR`/`GIT_WORK_TREE`/`GIT_OPTIONAL_LOCKS=0`/`GIT_PAGER=cat`. Read operations (`status`, `log`) work; index writes fail on the read-only mount; the owning repository's working tree is never mounted. Known side effect: sibling worktree names become visible read-only under `/git/worktrees/` — inherent to mounting the common dir; use independent clones where that is unacceptable.
- Socket transport verified with a host socat echo fixture (`sandbox echo`) and `sandbox shell --test-socket PATH`, which forwards it to `/run/sandbox/echo.sock`. `ping` round-tripped with `--network none`, a read-only root and a non-root guest. Observed on Apple container 1.5.0 (re-verify on upgrades): forwarding goes over vsock via `-v HOST_SOCKET:GUEST_SOCKET`, and the guest-side socket appears root-owned carrying the host socket's mode bits, so the host socket needed mode `0666` for non-root guest access; bind mounts for directories use `--mount type=bind,...`. Keep the production proxy socket in a `0700` per-session directory.
- Symlink-escape test: symlinks in the project pointing at unmounted host paths (`/tmp/...`, `~/.ssh`) do not resolve in the guest.

### 4. Add the key-injecting host proxy — medium

**Goal / Changes:** Add `common/llm-proxy.nix`, a user launchd service in `backends/darwin.nix`, and `pkgs/agent-llm-proxy/` if required. Pass the key path from `home/hosts/darwin/mbair.nix`; change secret mode to `0400` in `secrets/darwin.nix`. Test against a mock upstream with a fake key first.

**Verification:** `curl --fail-with-body --unix-socket "$HOME/.local/state/agent-sandbox/llm.sock" -H 'Authorization: Bearer sandbox-dummy' -H 'Content-Type: application/json' -d '{"model":"openrouter/auto","messages":[{"role":"user","content":"Reply OK"}]}' http://localhost/api/v1/chat/completions` returns completion JSON. The same socket's `/api/v1/key` must return a local denial. Mock tests confirm header replacement, no redirects and secret rotation/missing-file behavior. Inspect the generated plist and logs using a fake sentinel key; it must not appear in output, environment, argv or the plist. Do not search for the real key by putting it in a command line.

**Acceptance:** Requests authenticate and stream with no guest and no key passed in shell/env or persisted outside the secret mechanism. Only approved inference routes work.

**Status: done** (on `mbair`).

- `pkgs/agent-llm-proxy/` is a Go proxy with no third-party modules. `common/llm-proxy.nix` declares `keyFile`, `socketPath` (default `$XDG_STATE_HOME/agent-sandbox/llm.sock`), `package` and `logFile`, and asserts that the key path is absolute and outside the Nix store and that the socket and log paths are absolute. `backends/darwin.nix` runs it as launchd agent `org.nix-community.home.sandbox-llm-proxy` (`RunAtLoad`, `KeepAlive = { SuccessfulExit = false; }`, `ThrottleInterval = 10`, output to the state-dir log). `home/hosts/darwin/mbair.nix` passes `osConfig.age.secrets."openrouter-pi".path`; `secrets/darwin.nix` changed that secret from `0500` to `0400`.
- Policy is fixed in code (the upstream origin is a build-time constant that only tests shadow) with no flag, header or environment override; only `POST /api/v1/chat/completions` is served (`404` for `/api/v1/key`, `/api/v1/models`, anything else; `405` for other methods; `415` without `application/json`); the client's `Authorization`, `X-Api-Key`, `Cookie` and every other header are dropped and replaced with `Authorization: Bearer <file key>`, `Content-Type: application/json`, a fixed `User-Agent` and the client's `Accept`; redirects are never followed (3xx becomes `502`); the upstream transport has no proxy and verifies TLS (`MinVersion` 1.2); bodies are capped at 8 MiB (declared and streamed), concurrency at 16 in flight, with 10 s header timeouts and per-chunk flush plus cancellation propagation for SSE.
- The key file is reopened on every request (agenix rotation needs no restart), must be non-empty, printable and trailer-free, and any failure is a sanitized `503` emitted without contacting the upstream. No key byte reaches argv, environment, plist or logs; the service log stayed empty during the live tests.
- Socket hardening: parent directory must be a real, current-user-owned directory and is forced to `0700`; a foreign or symlinked parent/socket, a non-socket path and a relative path are refused; a stale socket left by a killed instance is replaced; the socket itself is `0666` so the non-root guest can use it through vsock forwarding, which is safe because the directory stays private. The proxy logs nothing per request: the only stderr output is one line per distinct credential-read failure (error class and path, never key bytes).
- Verified live on `mbair`: completion through the socket with dummy client credentials returned `OK`, `/api/v1/key` returned the local `404` denial, `stream: true` produced chunked SSE. SIGTERM restarted the agent (new PID, socket reusable). The generated plist contains `--key-file /run/agenix/openrouter-pi` and no key bytes; `ps` argv and `ps eww` environment contain no credential; host `pi --version` still reports 1.7.0.
- Unit tests (also executed by `buildGoModule`, confirmed in the Nix build log with `ok`) cover key injection/header stripping, route/method/content-type denials, no redirect following, rejection of an untrusted upstream certificate, rotation and missing/empty/malformed keys, incremental streaming, cancellation, size and concurrency bounds, socket reachability and socket hardening. `just fmt-check` and `just darwin-build mbair` pass.
- Remaining for later steps: the `llmProxy.keyFile` secret is still the same key host Pi uses, so a dedicated credit-limited key is still worth provisioning before cutover; and the socket is not yet mounted into a guest (Step 6).

### 5. Validate host Pi through the proxy temporarily — small

**Goal / Changes:** Add a temporary loopback shim in `backends/darwin.nix` (127.0.0.1:18080 only), and a scratch profile generated from the shared HM settings. Set `programs.pi-coding-agent.models.providers.openrouter.baseUrl` and a literal `apiKey`, preserve `openrouter/auto`, and do not copy `auth.json` or host extensions.

**Verification:** With `D` the generated scratch agent directory, run `env -u OPENROUTER_API_KEY PI_OFFLINE=1 PI_CODING_AGENT_DIR="$D" pi --no-session --provider openrouter --model openrouter/auto -p 'Reply OK'` in a disposable CWD with no project Pi config. Expect a completion via the proxy. Check `test ! -e "$D/auth.json"` before launching; afterwards check any Pi-created auth state contains no credentials. Remove the temporary TCP shim when done.

**Acceptance:** Custom URL, model and dummy credential work without host auth; regular host Pi remains unchanged.

**Status: done** (on `mbair`, without a system switch).

- Used a temporary `socat` listener bound only to `127.0.0.1:18080` to reach the existing UNIX socket. No launchd shim was added. Ran a separate Pi 1.7.0 process from a disposable working directory with a scratch profile matching the Home Manager provider, model and theme settings. The scratch profile had no host auth or extensions.
- With `OPENROUTER_API_KEY` unset and `PI_OFFLINE=1`, `openrouter/auto` returned `OK`. The shim observed `POST /api/v1/chat/completions` with `Authorization: Bearer sandbox-dummy`. With the shim down, the same command failed with `ECONNREFUSED`, rather than falling back to direct OpenRouter access.
- Pi created scratch `auth.json` and `models-store.json`, both containing only `{}`. The existing Pi session and host config were left alone. Removed the scratch directory and shim, confirmed port 18080 was closed, and verified the proxy still denied `/api/v1/key` with `404` over the UNIX socket.

### 6. Run Pi in the image — medium

**Goal / Changes:** Refactor `home/base/tui/ai/pi.nix` onto `common/pi-config.nix`; build the production image in `common/image.nix`. Reuse the pinned HM Pi module to generate settings/models/context where the generated file derivations can be realized; check this explicitly. If the Linux HM assembly causes uncached builds, share its option data and render the same files with the Darwin packer, with a parity test against HM output. This is image assembly, not running HM activation in the guest. Bake Pi, Catppuccin theme, AGENTS.md context, Git, ripgrep, jq, Node/Bun, shell/terminfo, CA bundle and bridge tooling. Keep host-only Atuin and Worktrunk integrations out unless separately ported. Set `PI_OFFLINE=1` and `PI_CODING_AGENT_DIR` in the entrypoint. Add `packages.aarch64-darwin.agent-image` and `sandbox pi`.

**Verification:** `nix build --accept-flake-config .#agent-image --dry-run`; then `sandbox pi -- -p 'Reply OK'`. Run interactive `sandbox pi`: check the theme, streaming, a second turn and a simple local shell tool. In `sandbox shell` inspect allowed mounts and variable names, verify no `/run/agenix` or host auth exists, and confirm `curl --max-time 5 https://example.com` fails. Check persisted transcript presence and compare host Pi settings before/after the refactor.

**Acceptance:** Conversation and tools work over the forwarded socket with no direct route; no host credential or sensitive mount is exposed.

**Status: done** (on `mbair`).

- Built the production image on Darwin using cached Linux outputs. An isolated Darwin Home Manager evaluation generated the guest settings, models, context and theme files; no Home Manager activation runs in the guest. The host uses the shared settings with its existing auth and integrations unchanged.
- Ran the built `sandbox pi` directly from the Nix store. `Reply OK` returned `OK`; a separate turn used the shell tool to run `pwd` in `/workspace`. A transcript survived VM exit in the per-project state directory, and the VM and active-session lock were gone afterwards.
- A no-network diagnostic run of the production image found no host auth or secret paths or forwarded credential variables. Direct `curl` to `example.com` failed. The `mbair` system build passed. After switching, the user confirmed that `sandbox pi` worked interactively and accepted the Step 6 test results.

### 7. Add the filtered Herdr relay — medium, highest security review

**Goal / Changes:** Add `pkgs/agent-herdr-relay/`, register the package in `pkgs/default.nix`, bake the pinned extension into the image, and supervise a relay per pane/session from the launcher. Pair protocol tests with the Herdr version.

**Verification:** Run `herdr api schema --json`, then `sandbox pi` in a Herdr pane. Confirm working and idle during a turn; exercise blocked using a controlled `herdr:blocked` extension fixture. `herdr api snapshot` corroborates the sidebar. In a relay test against a recording mock Herdr socket, run `printf '%s\n' '{"id":"1","method":"pane.send_text","params":{}}' | socat - UNIX:/run/sandbox/herdr.sock`; expect forbidden and no upstream request. Test cross-pane IDs, forbidden fields (`resume_argv`, arbitrary paths), malformed/oversize frames and an unknown method. Kill the relay during a test session: Pi remains usable; verify fresh reports after restart.

**Acceptance:** Only sanitized status/session reports for the bound pane reach Herdr; the guest never gets raw Herdr access or a host execution channel through resume fields.

**Status: done** (on `mbair`).

- The launcher uses its own pane context and forwards only the per-session relay socket. Outside Herdr it does not forward Herdr environment variables or a socket. The relay rebuilds both allowed request types from bounded fields and discards paths, `resume_argv`, and other unapproved fields. Only trusted launcher cleanup can send a release request.
- The image uses the Pi extension from the pinned Herdr package (protocol 22), adjusted to prefer the opaque Pi session ID. Relay tests cover request reconstruction, rejection without upstream calls, and the Herdr acknowledgement envelope.
- Verified with a VM and an interactive disposable Pi session against a mock Herdr socket: session ID and idle, working and blocked reports arrived, and inference and status reports worked again after killing the relay and letting the launcher restart it. The mock also observed the launcher's release on exit. The user confirmed that sidebar reporting worked in a separate live Herdr pane, both with the test build and with the installed `sandbox pi` after switching. No separate snapshot check was recorded.

### 8. Enforce egress modes — medium

**Goal / Changes:** Add `common/egress.nix`, trusted profile overrides and the per-session proxy socket to `common/launcher.nix`. Leave model-only as default.

**Verification:** Use `sandbox shell --net none`; `curl --max-time 5 -I https://github.com` and `getent hosts github.com` fail. Use `sandbox shell --net allowlist`; `curl --max-time 10 -I https://github.com` succeeds through the proxy, `curl --max-time 5 -I https://example.com` is denied and `curl --noproxy '*' --max-time 5 -I https://github.com` fails. `npm view left-pad version` works with the Node profile. Test host/IP policy with fixtures, including a permitted name resolving to a private IP; direct-IP, IPv6, LAN, DNS and peer access stay unavailable. Inference still works under both modes.

**Acceptance:** Proxy-aware tools can reach only approved destinations and unsetting environment variables does not create a bypass. Errors never enable the default Apple network.

**Status: done** (on `mbair`). Both modes retain Apple `--network none`. Allowlist mode adds a per-session Unix socket and guest-loopback CONNECT bridge. `common/egress.nix` defines exact hostnames for the default and Node profiles. The proxy pins a validated public IPv4 address; this is a TCP destination policy, not TLS inspection or a restriction on what approved servers can do.

The Darwin build and Go policy tests passed. In a disposable guest, GitHub returned HTTP 200 through the proxy; `example.com` and IP-literal CONNECT requests returned 403. Direct GitHub access failed with the proxy bypassed, including when supplied a numeric IPv4 address. In `none`, both curl resolution and `nslookup` failed. The Node profile returned `1.3.0` from `npm view left-pad version`. The user confirmed interactive Pi inference in allowlist mode and an HTTP 200 from GitHub through the configured proxy. A separate successful Pi turn showed a `socat` connection reset after the reply; the user identified that turn as `--net none`; the reset did not affect the reply, and its source is still unidentified.

An explicit `--net all` mode attaches Apple's `default` NAT network without the egress proxy and prints a warning. It is unrestricted, not an allowlist: guests may reach the internet, LAN and VM-network services. A disposable guest reached `example.com` with HTTP 200 using this mode. Allowlist failures still exit instead of falling back to it.

### 9. Session and lifecycle polish — medium

**Goal / Changes:** Extend `common/launcher.nix` with named cache volumes, resume, parallel slots, export/import and launcher-scoped GC. Add `just sandbox-build`, `just sandbox-run` and `just sandbox-shell` in `Justfile`. Update `README.md`, `secrets/README.md` and `home/base/tui/ai/sandbox/README.md`.

**Verification:** `just sandbox-build` twice keeps the same image reference for unchanged inputs. In two Herdr panes start separate sessions; `container ls` shows two IDs. Exit one; only its ID disappears. `sandbox pi --resume` restores the intended transcript in a new VM. Round-trip a reviewed JSONL export in a second checkout/host layout. Verify abort/signal cleanup and that GC preserves active sessions. Run `just fmt-check`.

**Acceptance:** Resume, export and parallel agents work without sharing writable transcript files or mixing pane identities.

**Status: done** (on `mbair`).

Verified on `mbair`:

- `just fmt-check` passes (alejandra, prettier, shfmt, taplo), `just darwin-build mbair` builds the system, and `just sandbox-build` twice reports the same immutable ref (`localhost/agent-sandbox:pi-bq4f92vv44f694x8jw7pm2nd64b74j8k`). The Home Manager `sandbox` derivation builds, including its `writeShellApplication` shellcheck pass.
- `sandbox ls`, `ls --slot`, `export --slot`, `import --slot` and `gc` were exercised against real state: imports refuse overwrites and non-`.jsonl` files, list/export/import are slot-scoped, and a real transcript round-tripped byte-for-byte into a second project directory.
- Pi 1.7.0 `--session <path|id>` resolves IDs through `SessionManager.findById/list` under `--session-dir` (`dist/main.js:resolveSessionPath`). The launcher rejects `/` and leading `.`, so the argument cannot become a path.
- `sandbox pi --continue` and `sandbox pi --resume` both opened and rendered the previous transcript inside a fresh VM.
- The cache-volume path was validated with the built image: a 4 GiB volume is created once, prepared as guest root through `/bin/busybox`, then writable as the host uid/gid. `gc` preserves cache volumes by default; `gc --caches` refuses while sessions are live or running and deletes idle cache volumes.
- Two concurrent `sandbox pi --slot 0/1` runs held two leases and two VMs; TERM to one released only its lease and VM while the other continued. TERM to a wrapper stops/deletes its VM and removes its lease and relay-socket directory. `sandbox shell` with piped stdin runs, and TERM cleans up its VM. This required running `container run` in the background and preserving stdin on fd 9: a foreground child defers traps until it exits, and an asynchronous child otherwise gets `/dev/null` for stdin.
- `sandbox gc` preserved a running session's VM and lease, removed a synthetic stale lease/socket directory, and kept cache volumes until `gc --caches`.

- `sandbox pi` gained `--resume/-r`, `--continue/-c` and `--session ID`; IDs containing `/` or starting with `.` are rejected. `--slot 0-9` gives each slot its own `sessions-N` directory and `active-N` lease, which records the PID. Slot 0 keeps the existing layout. `$state/root` records the canonical project path.
- `--cache` attaches a size-capped (4 GiB) per-project `sandbox-cache-<project hash>` volume at `/cache`, with npm, pip, Cargo, Go, Bun, Yarn, uv and `XDG_CACHE_HOME` pointed inside it. Preparation runs once in a root, no-network, read-only-image container; the session itself still runs as the host uid/gid. Cache volumes survive VM deletion and are removed only by `sandbox gc --caches`.
- `sandbox ls` prints `slot<TAB>file` across all slots (or bare names with `--slot N`); `export`/`import` accept `--slot N` and default to slot 0. `import` copies regular files only, with no symlinks and no overwrites.
- `sandbox gc` removes leases whose PID is dead. It deletes `sandbox-pi-*` VMs only when no live lease exists, removes launcher-owned `/tmp/sbh.*`/`sbe.*` dirs once their recorded wrapper PID is gone (falling back to the empty-dir check for older dirs), keeps cache volumes by default and deletes them only with `--caches` when no session is running.
- Terminal restore: a guest TUI killed from outside cannot disable its terminal modes, which left mouse reporting active in the host pane. When a session with a TTY ends non-zero (signal, kill, crash), the launcher now resets mouse reporting, focus events, bracketed paste, synchronized output, the alternate screen and keyboard protocol flags, shows the cursor, and restores the saved `stty` state. Clean exits are untouched. Verified under a pty: one reset after external TERM, none after a clean exit.
- `sandbox shell` VMs are named `sandbox-shell-<uuid>`, so cleanup stops them by name like Pi sessions; previously a killed shell client could leave its VM running. `sandbox gc` deletes `sandbox-shell-*` VMs when no `sandbox shell` launcher is running.
- Relay and egress socket directories record the launcher PID. `container run` executes in the background under `wait` so `INT`/`TERM` can stop and delete the VM instead of deferring cleanup until the client exits.
- Added the `just sandbox-build/sandbox-run/sandbox-shell` recipes, `home/base/tui/ai/sandbox/README.md`, a top-level `README.md` section and a `secrets/README.md` note on key rotation.

### 10. Cut over and preserve CI — small

**Goal / Changes:** Gate host Pi and its auth/Herdr/Worktrunk/Atuin activations in `home/base/tui/ai/pi.nix` and disable only host Pi on `mbair`. Keep the shared module, host Herdr and other AI features. Keep `openrouter-pi` for the proxy, or provision a dedicated scoped replacement before revoking/removing the old key. Back up reviewed transcripts and remove obsolete auth/extension files from the old host agent dir; do not copy that directory into a VM. Distinguish no Pi in active host profiles from historical Nix generations or other independent installs.

**Verification:** In a fresh host shell, `command -v pi` fails while `command -v herdr` succeeds and `sandbox pi` works. Run `just darwin-build mbair` and `nix flake check --accept-flake-config`. For CI parity run `just gen-stubs`, then `nix flake check --all-systems --accept-flake-config --override-input nix-secrets path:./stub-flake-for-ci/nix-secrets --override-input wallpapers path:./stub-flake-for-ci/wallpapers`; also run the workflow's Android activation-package evaluation with those overrides. Keep tests on fake keys/mock endpoints and never switch a host with stub inputs.

**Acceptance:** No active host Pi package or host Pi auth activation; Herdr and sandbox inference work; Darwin, formatting and stub/Android evaluations pass.

**Status: on hold.** Not started by choice; host Pi stays installed until the cutover is scheduled.

## Deferred

Described in the design sections above but not implemented by any step. None blocks Step 10; pick them up as separate changes.

- **Launcher flags:** `--allow DOMAIN`, `--mount PATH[:ro]` (validated canonical sources and targets, RO by default), `--cpus N`, `--memory SIZE`, and validated host-side `AGENT_SANDBOX_NET`, `AGENT_SANDBOX_CPUS`, `AGENT_SANDBOX_MEMORY`.
- **Shared module options:** image packages and extra contents, Pi settings/models/context/extensions, resources, extra mounts, state/runtime paths, egress modes/profiles, trusted host-side project overrides, Herdr enable/package, and the Darwin runtime/launchd/kernel/init options.
- **Egress profiles:** the full `git` host list (`codeload.github.com`, `api.github.com`, `objects.githubusercontent.com`, `raw.githubusercontent.com`, `release-assets.githubusercontent.com`), the optional Python/Rust/Go/Nix profiles, and overrides from trusted host config.
- **`backends/nixos.nix`:** options and adapter-contract stub; see [Future NixOS backend](#future-nixos-backend).
- **Kernel choice:** decide whether to keep the kata debug kernel or switch to the plain `vmlinux-6.18.35-197` (Step 1).
- **Follow-ons A and B** below remain optional.

## Worktree-first workflow and follow-ons

**V1 — manual worktrees and review (part of Step 9).** Open the project in Herdr, then use the existing Worktrunk actions (`prefix+shift+g` from the default branch, `prefix+shift+c` from the current branch) to open a feature worktree. In its subspace, run `sandbox pi` with that worktree as the only writable project mount. The host owns Git metadata by default; guest Git is optional with the explicit read-only metadata mount from Step 3. Exit Pi, verify that the VM disappears but the worktree and transcript remain, then review with `git status --short` and `git diff HEAD` on the host (inspect untracked files separately). Push and merge manually.

Treat the worktree as durable and the VM as disposable. Resume the original transcript for continuity, or exit Pi and start a fresh session in a new VM on the same worktree for a fresh context window. Pass a short handoff: goal, decisions, files changed, tests run, and next step. For independent review, start a separate agent with the worktree mounted read-only. Verify one writable sandbox per canonical worktree, enforced by a host-side lease, with no concurrent transcript writers. Sequential handoffs do not require multiple live VMs.

**Follow-on A — publish draft PRs.** Add a separate host-side publisher with one operation: publish a reviewable snapshot of the assigned worktree to its recorded feature branch and open or update a draft GitHub PR. Start with host confirmation showing the exact commit, repo, base and destination. Use a scoped host credential, never guest SSH or GitHub credentials; accept only a normal push to the assigned feature ref and enforce protected refs on GitHub without bypass. No force-push, deletion, merge or arbitrary `git`/`gh` arguments. Do not execute worktree-controlled hooks or scripts on the host during publication. Verify first with a test repo: an approved feature PR succeeds; a protected branch, another session's branch, or a non-fast-forward update is denied. Manual review and push remain available.

**Follow-on B — delegate feature setup.** Launch a read-only planner in the parent project. Let it request a branch slug and task brief, not an arbitrary path, shell command or Herdr target. A host broker binds the operation to the registered project and parent Herdr workspace, resolves the base commit, shows a confirmation, creates the worktree, opens its child subspace and starts a new `sandbox pi` with the task brief passed as data. Verify the pinned Worktrunk/Herdr integration can create the subspace programmatically before automating it. Keep this capability separate from the status relay. Acceptance: the new agent reports to its own pane and sees only the new worktree; the parent checkout is unchanged; cancellation or a failed launch is reported without deleting user work. Keep manual creation as fallback. Neither follow-on blocks cutover.

## Security review

Treat the agent, project files, dependencies, extensions and model responses inside the guest as untrusted. Trust macOS, Virtualization.framework, the Apple runtime and vminitd, signed/pinned artifacts, host proxies and the launcher. A microVM is a different boundary than gVisor, not a guarantee against runtime or guest-to-host bugs. Keep the kernel, VM init and runtime patched. Do not enable nested virtualization, Rosetta, SSH forwarding or privileged modes unnecessarily.

- **Inference and egress:** The model proxy still permits spending and disclosure of anything the agent can read. A CONNECT allowlist limits destinations, not what can be uploaded there. Apply provider budgets and do not mount sensitive projects or secrets merely because general networking is disabled.
- **Herdr:** Status can be spoofed by guest code, but only for its own pane. Any change to the Herdr schema or extension requires replaying allowlist tests; never expose executable resume fields or arbitrary host paths.
- **Writable project:** The agent can change `.envrc`, build scripts, editor settings and hooks, or create symlinks that host tools later resolve differently. Review changes (and untracked files) before running host tools. Prefer disposable clones and use RO mounts for inspection. Do not run host automation over agent-writable scripts or transcripts. A symlink in the guest must not make an unmounted host path accessible; explicitly test this and reject overbroad launch-time mount sources.
- **State and terminal:** Sessions are untrusted data and may contain secrets or hostile content. Review exports and import only transcript data. Do not treat sidebar status or TTY output as authorization; review clipboard/OSC integrations before enabling them.

## Future NixOS backend

Reuse the image definition, declarative Pi files, inference/egress policy, compiled proxies, relay tests, launcher UX and session layout. Build the Linux closure natively and use OCI import or a Docker archive directly when supported. Replace Apple CLI calls with a rootless Podman adapter using the selected Kata/gVisor driver; do not claim equivalent isolation until the driver passes the mount, user namespace, socket and no-route tests. Ordinary bind-mounted UNIX sockets may work on a shared kernel but must not be assumed to cross a Kata VM: supply a verified transport or refuse to launch. Translate UID/user-namespace settings (evaluate `--userns=keep-id`), attach/cleanup, and replace launchd agents with systemd user units. Supply the platform's ragenix/agenix/runtime secret path through the same option. No NixOS implementation in this rollout.

## Decisions

| Alternative                                                  | Decision                                                                                                                                                                                                             |
| ------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Lima, Colima, Podman machine on macOS                        | Not the agent runtime: normally one shared Linux VM rather than one VM per session. A dedicated Linux builder is a separate concern.                                                                                 |
| Docker Desktop / Docker Sandboxes (`sbx`)                    | Not chosen: doesn't meet the requested runtime/install/account constraints.                                                                                                                                          |
| Host TCP alias plus PF, or a routed bridge plus `HTTP_PROXY` | Not the default: fragile lifecycle or direct egress unless independently enforced. Use no-NIC plus sockets instead.                                                                                                  |
| Real key in guest, or TLS MITM with custom CAs               | Rejected: guest-readable credentials or unnecessary trust machinery. Pi supports a custom URL.                                                                                                                       |
| Raw Herdr socket or generic forwarding                       | Rejected: full host pane authority. A method/field/pane filter is required.                                                                                                                                          |
| Linux builder by default / Dockerfile via BuildKit           | Not needed for cached Linux inputs and Darwin assembly. Keep a trusted Linux build fallback for cache misses.                                                                                                        |
| Caddy vs nginx vs compiled proxy                             | Chosen: minimal compiled Go proxy. Caddy's per-request file-based header contract was not demonstrated; nginx has no clear secret-loading advantage and neither expresses the destination/header policy. See Step 4. |
| Tinyproxy vs Squid                                           | Use the smallest proxy that validates both the hostname and actual destination; reject candidates failing the egress tests.                                                                                          |
| One container per project / whole Pi home in a volume        | Rejected: mixes pane identity or executable state. One VM per session, persist transcripts separately.                                                                                                               |

## Open questions / VERIFY

1. Apple runtime: local init provisioning (kernel pinning and launchd startup across reboot are done, see Step 1); OCI load annotation/digest behavior; guest UID, ACLs and forwarded socket permissions under `--network none` and `--read-only`; TTY resize, cleanup and optional named-volume behavior on macOS 27.
2. Nix: full guest closure cache coverage at the locked revision, HM-generated file realization on the Mac, and the Determinate builder/trust procedure if needed. Do not assume a newer Determinate local builder meets the no-login requirement without checking it.
3. Proxy: resolved. Inference (Step 4): compiled Go proxy, per-request file reload, fixed endpoint, streaming and cancellation verified. Egress (Step 8): compiled `agent-egress-proxy` CONNECT proxy pinning a validated public IPv4 destination, with `HTTP(S)_PROXY`/`NO_PROXY` set by the launcher; tinyproxy and Squid were not adopted.
4. Pi: config/auth schema and lookup order are source-verified; still exercise model selection, `openrouter/auto`, session persistence, project overrides, and theme/extension loading on the guest binary.
5. Herdr: protocol and live pane variables are verified; test opaque ID handling, the packaged extension path, blocked-state fixture, failure recovery and optional keybinding syntax against Herdr 0.9.5.

Review order was socket/no-network feasibility (Steps 1–3), then the Herdr filter (7), network policy (8) and secret proxy (4); all have passed. Host Pi stays enabled until Step 10 is scheduled.
