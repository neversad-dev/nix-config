# Task: Produce an implementation plan (no code changes yet)

You are a senior Nix / macOS / Linux systems architect. Design a complete,
declarative, Nix-only implementation plan for running sandboxed, per-project AI
agent containers on macOS, using Apple's `container` tool (per-container
microVM isolation) instead of Docker Desktop / Docker sbx (no account login).
The plan must be structured so future NixOS hosts can reuse most of the
implementation with only a small OS-specific backend.

Deliverable: a step-by-step implementation plan where EVERY step leaves the
system in a working, testable state, with explicit verification commands and
acceptance criteria per step. Do NOT write implementation code or modify any
files. If you have tools, verify facts against local sources (e.g. run
`container --help`, read nixpkgs). If you don't have tools, use your knowledge
but explicitly flag anything uncertain (exact flags, option names) as
"VERIFY" rather than inventing them.

## Goal (end state)

- No `pi` installed on macOS at all. All agents run inside per-session Apple
  `container` microVMs ("sbx-like"), launched from a project directory.
- Each container has: limited filesystem access (project dir mounted + explicit
  extras only), controlled network egress (allowlist, not free internet), and
  the API token injected by a host-side proxy OUTSIDE the container — the
  container never sees the real API key.
- Works with Herdr (my terminal agent multiplexer) on the host: containerized
  pi still reports agent state (working/blocked/idle) to host Herdr.
- Everything configured declaratively via Nix (flake + nix-darwin + Home
  Manager). Zero Docker Desktop, zero account logins, zero Homebrew casks for
  the runtime.
- Modular layout that a future NixOS host can swap the container runtime
  backend (e.g. `podman --runtime=kata/gvisor`) while reusing the agent image,
  proxies, launcher and pi config.

## Current environment (verified facts)

- Personal nix-config flake (repo path provided). nix-darwin + embedded Home
  Manager, host `mbair`, `aarch64-darwin`. macOS 27.0.1 (build 26A434).
- Nix installed via Determinate installer; `nix.enable = false` in nix-darwin
  (`modules/darwin/nix-core.nix`), so nix-darwin does NOT manage
  nix.conf/nix-daemon. Extra platforms: `x86_64-darwin aarch64-darwin`.
- nixpkgs unstable (flake input) exports `container` 1.5.0 (Apple's container
  CLI) — installable purely via Nix. `lima` 2.3.0 also exists in nixpkgs.
- No linux-builder anywhere in the repo. Any aarch64-linux build needs a
  decision: enable `nix-darwin` linux-builder (but note: nix is
  Determinate-managed, so nix-darwin can't fully own it — investigate how to
  do this properly) OR nixpkgs `container` package already provides the CLI
  and container images can be built elsewhere. Verify what's actually needed.
- Secrets: ragenix (agenix fork) darwin-only, declared in `secrets/darwin.nix`.
  The OpenRouter key for pi is
  `osConfig.age.secrets."openrouter-pi".path` (mode 0500, owner = primary
  user). Repo has CI with evaluation-only secret stubs — the plan must keep
  `nix flake check` passing in CI (no real secret material in eval).
- Repo conventions: `flake.nix` with `pkgsFor`/`overlays`/`mylib.scanPaths`;
  feature flags e.g. `features.cli.herdr.enable`, `features.ai.enable`;
  custom packages in `pkgs/`; formatter alejandra; commands `just fmt`,
  `just darwin-build`, `just darwin`, `nix flake check --accept-flake-config`.
- macOS virtualization constraint: macOS cannot run Linux containers
  natively; Apple `container` and Lima/Podman all do this via a Linux VM on
  `Virtualization.framework`. Therefore containers MUST be Linux images
  (`aarch64-linux` for this machine).

## Current pi setup (what must move into the container)

- Package: nixpkgs `pi-coding-agent`, HM module `programs.pi-coding-agent`
  (in `home/base/tui/ai/pi.nix`).
- Config dir default `~/.pi/agent` (option `configDir`; env override
  `PI_CODING_AGENT_DIR` if non-default).
- Settings: `defaultProvider = "openrouter"`, `defaultModel = "openrouter/auto"`,
  theme `catppuccin-mocha` via `catppuccin-pi` HM module.
- Custom provider support: `settings.models.providers.*` with
  `baseUrl`, `api`, `apiKey`, `compat` strings (see HM source
  `/modules/programs/pi-coding-agent.nix`); the HM generates
  `models.json` with `providers.<name> = { baseUrl, api, apiKey, compat, models[] }`.
- Auth today: `home.activation.setPiAuth` script writes `auth.json` using the
  ragenix-decrypted secret (`osConfig.age.secrets."openrouter-pi".path`) AFTER
  linkGeneration; pi resolves `auth.json` before locking it so it must not be
  a store symlink. pi docs: https://pi.dev/docs/latest/auth — verify the
  exact shape of `auth.json`/`models.json` for API-key providers.
- Pi supports pluggable "custom-provider" entries with `baseUrl` — use this:
  inside the container, pi points at the local proxy with a dummy apiKey;
  NO TLS MITM / custom CA needed.
- Pi extensions/hooks: the herdr integration adds a pi extension (plugin)
  `herdr-agent-state.ts` (see below); anything custom the plan needs should
  be declared in Nix configs, not installed interactively.

## Current Herdr setup (must keep working)

- Package: nixpkgs `herdr` (0.9.5), HM `programs.herdr` (`home/base/tui/herdr/default.nix`).
- Herdr is an "agent multiplexer": TUI session + background server; server
  socket at `/Users/neversad/.config/herdr/herdr.sock`.
- Pi integration (`herdr integration install pi`, activation script in
  `home/base/tui/ai/pi.nix`) installs a pi extension
  `herdr-agent-state.ts` (verified from the store: it reads
  `HERDR_ENV`, `HERDR_SOCKET_PATH`, `HERDR_PANE_ID` env vars and sends
  requests `pane.report_agent` / `pane.report_agent_session` over the UNIX
  socket as JSON lines; methods include `agent_start -> session_start` etc.).
- The socket API (doc: https://herdr.dev/docs/socket-api; llms index:
  https://herdr.dev/llms.txt) can do a LOT: `pane.run`, `pane.send_input`,
  `agent.prompt`, read terminal output, `server.stop`... i.e. raw forwarding
  of `herdr.sock` into the container is a FULL sandbox escape (agent could
  run commands in any host pane). The plan MUST include a filtering relay:
  a host-side proxy that forwards ONLY `pane.report_agent` /
  `pane.report_agent_session` (and only for the specific `HERDR_PANE_ID` of
  that session) and denies everything else. Herdr's official docs describe
  remote machines via SSH bridges; the container approach needs the same
  idea but via a tiny local relay. Document the relay's allowlist and
  failure mode (e.g. what happens if it dies mid-session).
- Also verify how Herdr sets `HERDR_PANE_ID`/`HERDR_SOCKET_PATH` in pane
  env, and whether pi's `herdr-agent-state.ts` should run inside the
  container or on the host (it must run where pi runs = inside container,
  so the FILTERED relay replaces the raw socket).

## Key design constraints to satisfy

1. **API key decoupling**: container-side pi config must use the proxy
   address (TCP on host, e.g. `http://host.containers.internal:PORT` or
   `http://host.docker.internal` — VERIFY which name Apple `container`
   provides, and whether it uses host-loopback instead) with a dummy
   `apiKey`. A host-side reverse proxy (launchd agent via nix-darwin OR an
   HM `launchd.agents` / systemd-user equivalent for future NixOS) injects
   `Authorization: Bearer <real key>` and forwards to
   `https://openrouter.ai/api/v1`. Proxy reads the key from the ragenix path
   at runtime (must work on darwin where the secret is a file under the
   nix store / activation dir — VERIFY exact path and rotation story).
   Options to evaluate: `caddy` (simple Caddyfile), `nginx`, or a small
   compiled proxy in `pkgs/`. State trade-offs (declarative config-ability,
   upgrade path, TLS termination).
2. **Network egress control**: plan two tiers and pick per-launch defaults:
   (a) air-gapped: `--network=none` + only the proxy port reachable
   (private inter-container bridge with no default route), and
   (b) allowlist egress: container gets a route but `HTTP_PROXY` points at a
   host allowlist proxy (squid/tinyproxy/custom) that only allows approved
   domains (github, npm registry, cache.nixos.org, pypi, ...). Output a
   recommended default allowlist and how to override/extend per project.
   Include what breaks if tests need network (e.g. `cargo`, `npm ci`).
3. **Filesystem least privilege**: default mounts = project dir only
   (rw) + optional named volumes for pi session state / home cache. Never
   mount `$HOME` wholesale or the ragenix secret store. Include read-only
   rootfs where possible, `tmpfs` for scratch, and document what happens
   to file ownership (uid mapping) inside Apple `container`.
4. **Image building in Nix**: recommend the approach and justify it:
   - `pkgs.dockerTools.buildLayeredImage` with `pkgsFor "aarch64-linux"`
     (needs aarch64-linux builder — solve the Determinate-nix problem or
     propose `nix.buildMachines` with the container VM as builder; check
     whether `container` can even run non-streamed builds inside itself).
   - OCI output style compatible with `container` (VERIFY: does
     `container` consume OCI images directly, or via `container init`/
     `import`? check `container --help` / Apple docs).
   - Bake in: pi + catppuccin theme, herdr-agent-state.ts, git/ripgrep/jq,
     node/bun, project AGENTS.md context file. Recreate the current
     `settings.json`/`models.json` via the same HM module used on the host
     (refactor pi.nix so shared bits live in a common module usable both
     on macOS host and inside the Linux image).
5. **Module structure for future Linux**: design the Nix modules so that
   ~90% is OS-agnostic: `agents.common` (image definition, proxies, launcher
   script, pi config, egress allowlist) + `agents.backends.darwin`
   (container CLI, launchd services) + `agents.backends.nixos` (podman/systemd
   stubs, just names/options now, no implementation). Document exactly which
   options are shared vs OS-specific.
6. **Per-project UX**: a `pi-sandbox` (name TBD) launcher script: from any
   project dir, `cd proj && sandbox pi` (or as a Herdr command/keybinding)
   mounts $PWD, sets HERDR_PANE_ID pass-through, starts the container
   interactively attached (stdio/tty), names the container by project, and
   cleans up on exit. Include resume (`sandbox pi --resume`), env overrides,
   and how it composes if I want MULTIPLE agents in one project (one
   container per Herdr pane vs one container per project).
7. **Session/state semantics**: where do pi sessions persist (named volume?
   project `.pi/` dir?), what survives container stop, can I close the
   container and resume later, export/import sessions between hosts.
8. **Security review section**: threat model + residual risks (container is
   a microVM not a gVisor-style sandbox; key proxy is trusted; filtered
   herdr relay trust; mounted project files are intentionally writable —
   so an agent can still read project secrets; symlink escapes).
9. **Rollout order with verification per step** (each step: what to change,
   what to run, what "done" looks like):
   1. Install macOS container tooling from nixpkgs (Home Manager package
      list only), verify `container --help` and init system on macOS 27.
   2. Build a minimal `aarch64-linux` Nix image with a static hello-world
      binary via dockerTools; load it with `container init/import`;
      `container run --rm <img> echo ok`.
   3. Add storage, mounts, and TTY interactivity; verify `pwd`/`ls $PWD`
      inside a container matches the host project dir.
   4. Build the api-key-injecting proxy locally (no container yet); verify
      a curl request through it is authorized and the key never appears
      in shell history/env.
   5. Point a host-installed pi at the proxy (temporary, to validate
      pi's custom baseUrl + dummy key behavior and models.json shape);
      keep hosts pi until this passes.
   6. Move the pi runtime into the image (dockerTools + shared HM module);
      run `container run -it` with the proxy env; full conversation works.
   7. Add the filtered Herdr relay (allowlist only report_agent*); install
      herdr pi extension INSIDE the container; open Herdr, run sandbox in
      a pane, verify agent state shows working/blocked/idle in sidebar.
   8. Add egress control: `--network=none` air-gap mode then allowlist
      proxy mode; document the two launcher flags and test both.
   9. Polishing: named volumes, resume, multiple parallel agents, Just
      recipes (`just sandbox-build`, `just sandbox-run`), README updates.
   10. Cutover: remove `home/base/tui/ai/pi.nix` host activation for pi
       (keep the SHARED module for the image), keep herdr host-side, delete
       the `openrouter-pi` host secret once the proxy proves stable — OR
       keep a clone. Verify the flake still type-checks/flake checks
       clean in CI with stubs.
10. **Future NixOS section**: what exactly would be reused (image, proxies,
    launcher, pi config, allowlists) vs what changes (runtime command
    `container run` -> `podman run`, launchd agent -> systemd unit,
    ragenix secret path). No implementation, just the contract.

## Worktree-first workflow and follow-ons

- **Required for the initial rollout (Step 9):** create a feature worktree manually with Herdr/Worktrunk, open it as a subspace under the project, and launch one writable sandbox there. Stop Pi before host review; the VM is removed but the worktree and session remain. Review the changes locally and push/merge manually. Do not expose shared writable Git metadata as a shortcut for linked worktrees.
- **Context handoff:** distinguish resuming a transcript from starting a fresh Pi session on the same worktree with a short task handoff. Use a fresh VM for either. Allow a separate read-only review session, but enforce one writable agent per worktree and no concurrent transcript writers.
- **Follow-on A (not a cutover requirement):** allow an agent to request publishing a draft GitHub PR through a dedicated host publisher. Bind publication to the session's repo and assigned feature ref; start with host confirmation. No guest GitHub/SSH credentials, force-push, writes to protected refs, merge, or arbitrary host commands. Enforce remote branch protection as well as local checks.
- **Follow-on B (not a cutover requirement):** let a read-only parent-project agent request a feature workspace with a branch slug and brief. A host broker validates and creates the worktree, opens a Herdr child subspace, and starts a fresh sandboxed Pi in its pane with the brief. Verify supported Herdr/Worktrunk integration and retain manual fallback. Keep this capability separate from the report-only Herdr relay.

## Output format

- Numbered steps in rollout order. For each step: **Goal / Changes** (files
  to create/modify, as relative paths) / **Verification** (exact commands
  and expected output) / **Acceptance criterion**.
- A "decisions" summary table: rejected alternatives and why (Lima, Colima,
  Podman, Docker Desktop, sbx / plaintext key in container / TLS MITM).
- An "open questions / VERIFY" list for anything you're not 100% sure of
  (Apple `container` CLI flags and image import flow, `host.containers.internal`
  DNS name, Determinate-nix linux-builder path, pi auth.json exact schema,
  herdr socket relay protocol).
- Estimated step sizes (trivial/small/medium) so I can prioritize reviewing
  the riskiest ones first.

Do not produce code, do not apply changes; plan only. Ask for clarification
only if a decision is impossible without my input.
