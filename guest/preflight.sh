#!/usr/bin/env bash
# Readiness checks for an enrollment test, run inside the guest.
# Changes nothing. Exits non-zero if any check fails.

set -u

TPM_MODE=swtpm CA_URLS=''
# shellcheck disable=SC1091
[ -r /etc/enrollee/guest.env ] && . /etc/enrollee/guest.env
export TPM2TOOLS_TCTI=${TPM2TOOLS_TCTI:-device:/dev/tpmrm0}

fails=0
pass() { printf 'PASS  %s\n' "$*"; }
fail() {
  printf 'FAIL  %s\n' "$*"
  fails=$((fails + 1))
}
skip() { printf 'SKIP  %s\n' "$*"; }
info() { printf '      %s\n' "$*"; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

echo "== TPM"
if [ "$TPM_MODE" = none ]; then
  skip "this instance was created without a TPM"
elif [ ! -c /dev/tpmrm0 ]; then
  fail "no TPM device (/dev/tpmrm0) in the guest"
elif [ ! -r /dev/tpmrm0 ] || [ ! -w /dev/tpmrm0 ]; then
  fail "/dev/tpmrm0 exists but $(id -un) cannot open it (needs group tss; log in again if just added)"
else
  pass "TPM device present and accessible"
  if props=$(tpm2_getcap properties-fixed 2>"$tmp/err"); then
    value_of() {
      printf '%s\n' "$props" |
        awk -v k="$1:" '$1 == k {f = 1; next} f && $1 == "value:" {gsub(/"/, "", $2); print $2; exit}'
    }
    pass "TPM answers: family $(value_of TPM2_PT_FAMILY_INDICATOR), manufacturer $(value_of TPM2_PT_MANUFACTURER)"
  else
    fail "TPM does not answer: $(head -n1 "$tmp/err")"
  fi

  # Endorsement key certificates live in NV indices 0x01c00000-0x01c07fff
  # (TCG EK Credential Profile). Other things can live there too, so only
  # entries that parse as X.509 are counted.
  found=0
  for h in $(tpm2_getcap handles-nv-index 2>/dev/null | sed -n 's/^- //p'); do
    if [ $((h)) -lt $((0x01c00000)) ] || [ $((h)) -gt $((0x01c07fff)) ]; then continue; fi
    tpm2_nvread -C o "$h" -o "$tmp/nv.der" >/dev/null 2>&1 ||
      tpm2_nvread -C "$h" "$h" -o "$tmp/nv.der" >/dev/null 2>&1 || continue
    openssl x509 -inform der -in "$tmp/nv.der" -noout 2>/dev/null || continue
    found=$((found + 1))
    info "$h: $(openssl x509 -inform der -in "$tmp/nv.der" -noout -issuer -enddate | tr '\n' ' ')"
  done
  if [ "$found" -gt 0 ]; then
    pass "endorsement key certificate readable ($found found)"
  else
    fail "no endorsement key certificate could be read from the TPM"
  fi
fi

echo "== CA"
if [ -z "$CA_URLS" ]; then
  skip "no CA address was given when the instance was created (--ca-url)"
fi
for url in $CA_URLS; do
  host=${url#*://}
  host=${host%%/*}
  host=${host%%:*}
  if getent ahosts "$host" >/dev/null 2>&1; then
    pass "$host resolves"
  else
    fail "$host does not resolve"
    continue
  fi
  code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "$url" 2>"$tmp/err")
  rc=$?
  if [ "$rc" -eq 0 ]; then
    pass "$url answers (HTTP $code)"
  elif [ "$rc" -eq 60 ]; then
    fail "$url answers, but this guest does not trust its certificate (was --ca-root given?)"
  else
    fail "$url does not answer: $(head -n1 "$tmp/err")"
  fi
done

echo "== Clock"
# Time sync can lag a few seconds behind boot; give it a moment.
synced=no
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
  synced=$(timedatectl show -p NTPSynchronized --value 2>/dev/null)
  [ "$synced" = yes ] && break
  sleep 2
done
if [ "$synced" = yes ]; then
  pass "clock is synchronized ($(date -u '+%Y-%m-%d %H:%M:%S UTC'))"
else
  fail "clock is not synchronized yet ($(date -u '+%Y-%m-%d %H:%M:%S UTC'))"
fi

echo "== Enrollment clients"
for c in step step-kms-plugin; do
  if command -v "$c" >/dev/null 2>&1; then
    pass "$c: $("$c" version 2>&1 | head -n1)"
  else
    fail "$c is not installed (see /var/log/enrollee-provision.log)"
  fi
done

echo
if [ "$fails" -eq 0 ]; then
  echo "All checks passed."
else
  echo "$fails check(s) failed."
  exit 1
fi
