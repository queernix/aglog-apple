#!/bin/sh
# start-aglog-ci — one-command VM lifecycle for the aglog CI Tart VM.
#
# Run from YOUR GUI Terminal (Virtualization.framework needs your unlocked
# login keychain — an SSH session cannot start macOS VMs; see
# docs/operations.md / the Tart FAQ). Safe to re-run any time: if the VM is
# already up it just refreshes the published address.
#
# What it does:
#   1. starts `tart run aglog-ci` detached (if not already running)
#   2. waits for the VM to answer on SSH (port 22)
#   3. writes the IP to the agent-shared file below, where the Hermes agent
#      picks it up and takes over (SSH admin:admin per the image docs —
#      the agent installs its own key on first connect).
#
# After a host reboot this is the ONLY step: run this script, done.

VM="aglog-ci"
IPFILE="/Volumes/Development/hermes-rw/aglog-artifacts/tart-vm.ip"
LOG="/tmp/tart-${VM}.log"

if ! pgrep -f "tart run ${VM}" >/dev/null 2>&1; then
  echo "starting ${VM} (detached; log: ${LOG})..."
  nohup tart run "$VM" >"$LOG" 2>&1 &
  disown
else
  echo "${VM} already running — refreshing published IP."
fi

IP=""
for i in $(seq 1 90); do           # up to ~3 min for a cold boot
  IP=$(tart ip "$VM" 2>/dev/null)
  if [ -n "$IP" ] && nc -z -w 2 "$IP" 22 >/dev/null 2>&1; then
    break
  fi
  sleep 2
done

if [ -n "$IP" ] && nc -z -w 2 "$IP" 22 >/dev/null 2>&1; then
  echo "$IP" > "$IPFILE"
  echo "VM up and SSH-reachable at ${IP} — published to ${IPFILE}"
else
  echo "VM did not become SSH-reachable within ~3 min; check ${LOG}" >&2
  exit 1
fi
