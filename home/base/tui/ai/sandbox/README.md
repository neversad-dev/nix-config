# Agent sandbox (macOS)

One Apple `container` microVM per Pi session, with no NIC by default. Inference goes
through a host key-injecting proxy on a UNIX socket, and Herdr status goes through a
filtered relay. See `plan.md` for the design and the security review.

## Usage

```
sandbox pi [--net none|allowlist|all] [--profile node] [--git-metadata] [--cache]
           [--slot N] [--resume|--continue|--session ID] [-- PI_ARGS...]
sandbox shell [--net ...] [--git-metadata] [--test-socket PATH]
sandbox ls [--slot N]            # all slots, or one slot, newest first
sandbox export [--slot N] FILE > out.jsonl  # review before sharing
sandbox import [--slot N] FILE.jsonl        # never overwrites
sandbox gc [--caches]            # stale leases, orphaned VMs, socket dirs
```

`just sandbox-build`, `just sandbox-run ARGS` and `just sandbox-shell ARGS` wrap these.

## State

- The project (git toplevel) is mounted read-write at `/workspace`; nothing else from the host.
- Transcripts live in `$XDG_STATE_HOME/agent-sandbox/projects/<sha256(root)>/sessions[-N]`.
- Each slot has one lease (`active[-N]/pid`). Prefer one worktree per writable session;
  `--slot` is for occasional parallel sessions on the same checkout.
- `sandbox ls` prints `slot<TAB>file` across all slots; add `--slot N` for bare names.
- The VM, tmpfs and runtime sockets are removed on exit. Project files and transcripts persist.
- `--cache` attaches a 4 GiB per-project volume at `/cache` for Linux dependency caches
  (npm, pip, Cargo, Go, Bun, Yarn, uv, `XDG_CACHE_HOME`). On first use it is created and
  prepared for the host uid/gid through a one-shot root container. Cache volumes are not
  removed by a normal `sandbox gc`; delete them explicitly with `sandbox gc --caches`
  after stopping sandbox sessions.
- Transcripts are untrusted and may be sensitive. Import only reviewed JSONL.
