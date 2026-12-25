#!/usr/bin/env bash
# Directory-based fast copy of a directory tree over `VBoxManage guestcontrol cp`.
#
# The guestcontrol IPC transport is slow for many small files, so this packs the tree into a
# single tar (two files total) instead of one copy command per file.
#
# Usage: guest-cp.sh copy <host-dir> <guest-dir>     copy host dir -> guest dir (replaces it)
#        guest-cp.sh back <guest-dir> <host-dir>     copy guest dir -> host dir (replaces it)
#
# Environment: VM_NAME (default Windows11), VM_USER, VM_PASS.
set -euo pipefail

VM_NAME="${VM_NAME:-Windows11}"
VM_USER="${VM_USER:?VM_USER required}"
VM_PASS="${VM_PASS:?VM_PASS required}"

cmd="${1:?copy|back}"

guest_tar() {  # $1 = guest tar path
  VBoxManage guestcontrol "$VM_NAME" run --exe 'C:\Windows\System32\tar.exe' \
    --username "$VM_USER" --password "$VM_PASS" --timeout 3600000 -- tar.exe "$@"
}

case "$cmd" in
  copy)
    host="${2:?host dir}"; guest="${3:?guest dir}"
    tmp="$(mktemp -t guestcp)"
    tar -C "$(dirname "$host")" -cf "$tmp" "$(basename "$host")"
    guest_tar -C 'C:\Users\Public' -xf 'C:\Users\Public\vbshare\incoming.tar' 2>/dev/null || true
    VBoxManage guestcontrol "$VM_NAME" copyto --username "$VM_USER" --password "$VM_PASS" \
      "$tmp" 'C:\Users\Public\vbshare\incoming.tar'
    rm -f "$tmp"
    guest_tar -xf 'C:\Users\Public\vbshare\incoming.tar' -C 'C:\Users\Public'
    guest_tar -xf 'C:\Users\Public\vbshare\incoming.tar' --one-top-level >/dev/null 2>&1 || true
    echo "copied $host -> $guest (via C:\\Users\\Public)"
    ;;
  back)
    guest="${2:?guest dir}"; host="${3:?host dir}"
    guest_tar -cf 'C:\Users\Public\vbshare\outgoing.tar' -C "$guest" .
    out="$(mktemp -t guestcp)"
    VBoxManage guestcontrol "$VM_NAME" copyfrom --username "$VM_USER" --password "$VM_PASS" \
      'C:\Users\Public\vbshare\outgoing.tar' "$out"
    rm -rf "$host"; mkdir -p "$host"
    tar -xf "$out" -C "$host"; rm -f "$out"
    echo "copied $guest -> $host"
    ;;
  *)
    echo "usage: $0 copy <host-dir> <guest-dir> | back <guest-dir> <host-dir>" >&2
    exit 2
    ;;
esac
