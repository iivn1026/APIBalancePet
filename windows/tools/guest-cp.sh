#!/usr/bin/env bash
# Fast directory copy to/from the VirtualBox guest over guestcontrol.
#
# guestcontrol copies one file per command and is slow for many small files, so a whole tree
# travels as a single tar archive: two transfers instead of hundreds.
#
# Usage: guest-cp.sh copy <host-dir> [guest-dir]   host dir -> guest (default C:\build\<name>)
#        guest-cp.sh back <guest-dir> <host-dir>   guest dir -> host
# Environment: VM_NAME (default Windows11), VM_USER, VM_PASS.
set -euo pipefail

VM_NAME="${VM_NAME:-Windows11}"
VM_USER="${VM_USER:?VM_USER required}"
VM_PASS="${VM_PASS:?VM_PASS required}"
STAGE='C:\Users\Public\vbshare'

guest_run() {  # run a command in the guest
  VBoxManage guestcontrol "$VM_NAME" run --username "$VM_USER" --password "$VM_PASS" \
    --timeout 3600000 -- "$@"
}

case "${1:?copy|back}" in
  copy)
    host="${2:?host dir}"
    guest="${3:-C:\\build\\$(basename "$host")}"
    tar -C "$(dirname "$host")" -cf /tmp/guest-cp.tar "$(basename "$host")"
    VBoxManage guestcontrol "$VM_NAME" copyto --username "$VM_USER" --password "$VM_PASS" \
      /tmp/guest-cp.tar "$STAGE\\incoming.tar"
    rm -f /tmp/guest-cp.tar
    parent="$(printf '%s' "$guest" | tr '/' '\\' | sed 's/\\[^\\]*$//')"
    printf 'if exist %s rmdir /s /q %s\r\nC:\\Windows\\System32\\tar.exe -xf %s\\incoming.tar -C %s\r\nexit /b %%ERRORLEVEL%%\r\n' \
      "$guest" "$guest" "$STAGE" "$parent" > /tmp/guest-cp.cmd
    VBoxManage guestcontrol "$VM_NAME" copyto --username "$VM_USER" --password "$VM_PASS" \
      /tmp/guest-cp.cmd "$STAGE\\job.cmd"
    rm -f /tmp/guest-cp.cmd
    guest_run "$STAGE\\job.cmd"
    echo "copied $host -> $guest"
    ;;
  back)
    guest="${2:?guest dir}"; host="${3:?host dir}"
    command -v python3 >/dev/null &&     printf 'C:\\Windows\\System32\\tar.exe -cf %s\\outgoing.tar %s\r\nexit /b %%ERRORLEVEL%%\r\n' \
      "$STAGE" "$guest" > /tmp/guest-cp.cmd
    VBoxManage guestcontrol "$VM_NAME" copyto --username "$VM_USER" --password "$VM_PASS" \
      /tmp/guest-cp.cmd "$STAGE\\job.cmd"
    rm -f /tmp/guest-cp.cmd
    guest_run "$STAGE\\job.cmd"
    VBoxManage guestcontrol "$VM_NAME" copyfrom --username "$VM_USER" --password "$VM_PASS" \
      "$STAGE\\outgoing.tar" /tmp/guest-cp.tar
    rm -rf "$host"; mkdir -p "$host"
    tar -xf /tmp/guest-cp.tar -C "$host"; rm -f /tmp/guest-cp.tar
    echo "copied $guest -> $host"
    ;;
  *) echo "usage: $0 copy <host-dir> [guest-dir] | back <guest-dir> <host-dir>" >&2; exit 2 ;;
esac
