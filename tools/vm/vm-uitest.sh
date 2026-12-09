#!/bin/sh
# vm-uitest — run the AglogUITests suite in the CI VM, autonomously.
#
# The pre-suite steps encode the lessons of 2026-12-03:
#   1. KEYCHAIN DELETE: every app rebuild changes the ad-hoc code signature,
#      so a keychain item created by a previous build triggers an ACL modal
#      mid-suite (a test hangs until a human clicks). Deleting the item first
#      means the app's SecItemAdd CREATES fresh under its own signature —
#      creation never prompts. Run this AFTER any rebuild/sync.
#   2. DAEMON: the suite reuses a running `aglog serve` on :8787 (its own
#      spawn never came healthy in the runner context); the harness owns
#      the daemon lifecycle.
#   3. Reverse tunnel VM:6363 -> host test TerminusDB (:6364) must be up
#      (see the harness notes in the worklog; `ssh -f -N -R ...` from host).
#
# Usage (from the host):  aglog-apple/tools/vm/vm-uitest.sh [--no-sync]
#   --no-sync: skip the rsync (source already current in the VM).

set -e
VM="admin@192.168.64.6"
TOKEN_FILE="/Volumes/Development/hermes-rw/aglog-apple/build/serve-token.txt"
SYNC=1
[ "$1" = "--no-sync" ] && SYNC=0

if [ "$SYNC" = "1" ]; then
  echo "=== rsync source -> VM ==="
  rsync -a --delete --exclude 'build/' --exclude '.build/' --exclude '.git/' \
    /Volumes/Development/hermes-rw/aglog-apple/ "$VM":~/aglog-apple/
fi

echo "=== pre-suite: clear the stale keychain item (rebuild = new signature) ==="
ssh "$VM" 'security delete-generic-password -s "edu.upenn.parcc.aglog" >/dev/null 2>&1 && echo "keychain item deleted" || echo "no stale item (clean)"'

echo "=== pre-suite: daemon on :8787 (reuse path) ==="
ssh "$VM" "if ! pgrep -f 'aglog serve' >/dev/null; then
  nohup /Users/hermes/.local/bin/aglog serve --port 8787 --token \"\$(cat /Volumes/Development/hermes-rw/aglog-apple/build/serve-token.txt)\" >/tmp/vm-daemon.log 2>&1 &
  sleep 3
fi
pgrep -fl 'aglog serve' | head -1"

echo "=== suite ==="
ssh "$VM" 'cd ~/aglog-apple && xcodebuild -scheme Aglog -destination "platform=macOS" -derivedDataPath ~/dd -only-testing:AglogUITests test 2>&1 \
  | grep -E "Test Case .*(passed|failed)|failed -|TEST (SUCCEEDED|FAILED)" | tail -24'
