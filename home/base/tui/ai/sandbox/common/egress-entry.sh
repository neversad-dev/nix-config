#!/bin/sh
set -eu

# Only guest loopback is used; the VM still runs without a network attachment.
# Keep expected client resets out of the agent terminal.
/bin/socat -lf /tmp/sandbox-egress-bridge.log TCP4-LISTEN:18080,bind=127.0.0.1,reuseaddr,fork,max-children=32 UNIX-CONNECT:/run/sandbox/egress.sock &
bridge=$!
# Wait for the listener before starting clients.
for attempt in 1 2 3 4 5; do
  if /bin/socat -T1 OPEN:/dev/null TCP4:127.0.0.1:18080,connect-timeout=1 2> /dev/null; then
    exec "$@"
  fi
  kill -0 "$bridge" || break
  sleep 0.1
done
echo 'sandbox: guest egress bridge unavailable' >&2
exit 1
