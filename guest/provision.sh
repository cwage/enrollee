#!/usr/bin/env bash
# First-boot setup, run once as root by cloud-init after the base packages
# are installed. Installs things and stops there: nothing is started,
# registered or enrolled. Output goes to /var/log/enrollee-provision.log.

set -u
exec >>/var/log/enrollee-provision.log 2>&1
export DEBIAN_FRONTEND=noninteractive

GUEST_USER=''
# shellcheck disable=SC1091
. /etc/enrollee/guest.env

failed=0
section() { printf '\n== %s\n' "$*"; }
problem() {
  # The leading newline keeps the marker at the start of a line even when
  # the failed command's last output had no newline; `start` greps for it.
  printf '\nFAILED: %s\n' "$*"
  failed=1
}

section "TPM access for $GUEST_USER"
if getent group tss >/dev/null; then
  usermod -aG tss "$GUEST_USER" || problem "could not add $GUEST_USER to group tss"
else
  problem "group tss does not exist"
fi

section "CA roots"
if [ -s /etc/enrollee/ca-roots.pem ]; then
  # One file per certificate, as the trust store expects.
  awk -v dir=/usr/local/share/ca-certificates '
    /BEGIN CERTIFICATE/ { n++; f = sprintf("%s/enrollee-ca-%d.crt", dir, n) }
    n { print > f }' /etc/enrollee/ca-roots.pem
  update-ca-certificates || problem "update-ca-certificates"
else
  echo "none given"
fi

section "step CLI"
install -d -m 0755 /etc/apt/keyrings
if curl -fsSL https://packages.smallstep.com/keys/apt/repo-signing-key.gpg \
  -o /etc/apt/keyrings/smallstep.asc; then
  echo "deb [signed-by=/etc/apt/keyrings/smallstep.asc] https://packages.smallstep.com/stable/debian debs main" \
    >/etc/apt/sources.list.d/smallstep.list
  { apt-get update && apt-get install -y step-cli; } || problem "installing step-cli"
else
  problem "fetching the step package signing key"
fi

# step needs this plugin for keys held in a TPM and for TPM attestation.
# It is published as a .deb on its release page, not in the apt repository.
section "step-kms-plugin"
install_kms_plugin() {
  local arch tmp url sums deb
  arch=$(dpkg --print-architecture)
  tmp=$(mktemp -d)
  curl -fsSL https://api.github.com/repos/smallstep/step-kms-plugin/releases/latest \
    -o "$tmp/release.json" || return 1
  url=$(jq -r --arg a "$arch" \
    '[.assets[] | select(.name | test("_" + $a + "\\.deb$")) | .browser_download_url][0] // empty' \
    "$tmp/release.json")
  sums=$(jq -r \
    '[.assets[] | select(.name == "checksums.txt") | .browser_download_url][0] // empty' \
    "$tmp/release.json")
  [ -n "$url" ] && [ -n "$sums" ] || return 1
  deb=${url##*/}
  curl -fsSL -o "$tmp/$deb" "$url" || return 1
  curl -fsSL -o "$tmp/checksums.txt" "$sums" || return 1
  (cd "$tmp" && grep " $deb\$" checksums.txt | sha256sum -c -) || return 1
  apt-get install -y "$tmp/$deb" || return 1
  rm -rf "$tmp"
}
install_kms_plugin || problem "installing step-kms-plugin"

# The instance's own setup script, if one was given at creation. Anything
# beyond the standard clients is installed here.
section "instance setup script"
if [ -x /usr/local/sbin/enrollee-setup ]; then
  ENROLLEE_USER=$GUEST_USER /usr/local/sbin/enrollee-setup ||
    problem "the instance setup script exited with status $?"
else
  echo "none given"
fi

section "done"
if [ "$failed" -eq 0 ]; then echo "ok"; else echo "with failures"; fi
exit "$failed"
