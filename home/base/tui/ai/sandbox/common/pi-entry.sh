#!/bin/sh
set -eu
umask 077
export HOME=/tmp/home PI_CODING_AGENT_DIR=/tmp/home/.pi/agent PI_OFFLINE=1
mkdir -p "$HOME" "$PI_CODING_AGENT_DIR"
cp -R /etc/pi/. "$PI_CODING_AGENT_DIR/"
test -S /run/sandbox/llm.sock || {
  echo 'sandbox: inference socket missing' >&2
  exit 1
}
# Keep client resets out of the TUI; the log stays in guest tmpfs.
socat -lf /tmp/sandbox-llm-bridge.log TCP4-LISTEN:8080,bind=127.0.0.1,fork,reuseaddr UNIX-CONNECT:/run/sandbox/llm.sock &
bridge=$!
trap 'kill "$bridge" 2>/dev/null || true' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
for attempt in 1 2 3 4 5; do
  status=$(curl -s --max-time 1 -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/api/v1/key) || status=000
  if [ "$status" = 404 ]; then
    pi "$@" --session-dir /sessions
    exit $?
  fi
  sleep 1
done
echo 'sandbox: inference bridge unavailable' >&2
exit 1
