# enrollee

Boots a throwaway Linux VM with a TPM in the guest and certificate
enrollment clients installed. It is the device side of a CA test: point it
at any working certificate authority, enroll, look at what comes back,
throw the VM away, and start again from clean.

It works the same whoever made the CA. Per instance it is given the CA's
address and the root to trust, and nothing else about the CA.

## Requirements

A Linux x86-64 host with KVM, and:

- QEMU, and UEFI firmware for it (OVMF/edk2).
  Many QEMU packages include the firmware.
- swtpm, for the software TPM. To use the host's own TPM instead, see
  [The host's own TPM](#the-hosts-own-tpm).
- `xorriso` (or `genisoimage`, `mkisofs`, `cloud-localds`).
- `ssh`, `ssh-keygen`, `curl`.

Check a host with:

```
bin/enrollee doctor
```

It lists each requirement and says which one is missing.

## Use

```
bin/enrollee create dev1 --ca-url https://ca.example.test/acme/acme/directory --ca-root root.pem
bin/enrollee start dev1
bin/enrollee preflight dev1
bin/enrollee ssh dev1
```

`create` downloads the Ubuntu cloud image once (about 600 MB) and checks
it against the publisher's checksum. `start` waits until first-boot setup
has finished, which takes about a minute the first time.

Both `--ca-url` and `--ca-root` are optional. `--ca-url` can be given more
than once and is only used by the preflight check. `--ca-root` takes a PEM
file with one or more certificates, which are added to the guest's trust
store. Both are fixed at creation; to change them, make a new instance.

Nothing in the guest enrolls, registers or starts on its own.

### Adding your own setup

```
bin/enrollee create dev2 --setup my-setup.sh
```

`--setup` takes a script of yours and runs it once, as root, at the end of
first-boot setup. Use it for whatever a test needs beyond the standard
guest: another client, a vendor's device agent and its configuration, test
files. It must start with a `#!` line. `ENROLLEE_USER` holds the login
user's name. If the script exits non-zero, `start` reports it and exits
non-zero too.

Keep to the rule the rest of the guest follows: install and configure, but
do not start, register or enroll. That stays a step done by hand or by the
test.

The script is copied into the instance directory and into the guest
(readable by root only), so it can carry a token. Keep such scripts out of
this repository.

### Starting from clean each time

```
bin/enrollee stop dev1
bin/enrollee snapshot dev1 clean
bin/enrollee start dev1
# ... run a test ...
bin/enrollee stop dev1
bin/enrollee restore dev1 clean
```

A snapshot holds the disk, the software TPM's state and the firmware
variables together, and a restore puts all three back. Keys created in the
TPM after the snapshot are gone after a restore; keys created before it
still work. The instance must be stopped for both.

With `--tpm passthrough` the TPM is the host's and is not part of a
snapshot; see [The host's own TPM](#the-hosts-own-tpm).

### Other commands

| Command | What it does |
|---|---|
| `list` | All instances, with state, TPM mode and SSH address |
| `ssh NAME [command...]` | A shell, or one command, in the guest |
| `ssh-config NAME` | An `ssh_config` block, for `scp`, `rsync` or test scripts |
| `stop NAME --force` | Cut the power instead of shutting down |
| `snapshots NAME` | List saved states |
| `destroy NAME` | Delete the instance, its TPM state and its snapshots |

## The guest

- Ubuntu 24.04, login user `lab` with passwordless sudo. SSH uses a key
  made for the instance and is reachable only from the host, on a local
  port.
- `tpm2-tools`, `openssl`, `curl`, `jq`, `dig`, `chrony`.
- `step` from its publisher's package repository, and `step-kms-plugin`
  from its release page.
- `enrollee-preflight` checks that the TPM answers and its endorsement key
  certificates can be read, that each CA address resolves and answers,
  that the clock is synchronized, and that the clients are installed.
- `/etc/hosts` is yours to add to. A line added there, such as the name of
  a CA that no DNS has, stays across a stop and start. Only the line for
  the guest's own hostname is kept up to date.
- First-boot setup logs to `/var/log/enrollee-provision.log`.

## The TPM

`--tpm swtpm` (the default) gives the guest a software TPM 2.0. Its
endorsement key certificates are signed by a CA that swtpm creates on the
host the first time it is used, not by a TPM manufacturer. A CA that
checks the chain against manufacturer roots will refuse it unless that
local CA is added to its trust.

`--tpm none` gives the guest no TPM.

### The host's own TPM

```
bin/enrollee create dev3 --tpm passthrough
```

`--tpm passthrough` hands the guest the host's real TPM 2.0, so a CA sees
a real device with its manufacturer's certificate chain. Linux hosts only.
`bin/enrollee doctor` says whether this host can do it.

The guest gets `/dev/tpmrm0` unless `--tpm-device` names another device.
Your user must be able to open the device; on most distributions that
means being in the group that owns it (often `tss`).

This is the one mode that reaches outside the VM. Know what it does before
using it on a machine you care about:

- **Nothing is undone.** Keys and NV data a test creates stay in the TPM.
  `restore` puts the disk back but not the TPM, and `destroy` removes
  nothing from it. Clean up from inside the guest, or on the host, with
  `tpm2_evictcontrol` and `tpm2_nvundefine`.
- **The host's PCRs change.** The guest's firmware and boot loader add
  their measurements on top of the host's, and the values stay that way
  until the host reboots. Anything on the host that seals to or reports
  PCR values while they are in that state will see the changed values.
- **The guest is trusted with the chip.** Software in the guest can send
  the TPM any command you could send from the host: change authorization
  values, fill it with keys, trip its lockout or clear it. A vendor agent
  installed with `--setup` acts on the real TPM.
- **One at a time.** Only one running instance can have the TPM.

Before the first run, on the host:

- Look at what the TPM already holds (`tpm2_getcap handles-persistent`,
  `tpm2_getcap handles-nv-index`) and whether the host's disk unlock
  depends on it.
- Check that firmware has locked the TPM's platform hierarchy. Some
  firmware leaves it open, and a guest can then make changes that cannot
  be undone, such as replacing the endorsement key so the manufacturer's
  certificates no longer match. If
  `tpm2_getcap properties-variable` shows `phEnable: 1`, disable it until
  the next reboot with:

  ```
  tpm2_hierarchycontrol -C p phEnable clear
  ```

  If that command is refused, firmware already set a platform
  authorization and nothing more is needed.
- Save the endorsement key certificates somewhere off the TPM. They are
  public; `enrollee-preflight` lists the NV indices that hold them, and
  `tpm2_nvread` reads each one.

## Where things live

| Path | Contents |
|---|---|
| `instances/NAME/settings.env` | The instance's settings |
| `instances/NAME/disk.qcow2` | Its disk, a thin layer over the cached image |
| `instances/NAME/tpm/` | Its software TPM state |
| `instances/NAME/ssh_key` | Its SSH key |
| `instances/NAME/console.log` | The guest's serial console, for boot problems |
| `cache/` | Downloaded base images |

Both directories are gitignored. Set `ENROLLEE_HOME` to keep them somewhere
other than the checkout.

Other environment variables: `ENROLLEE_UEFI_CODE` and `ENROLLEE_UEFI_VARS` name
the firmware files when they are not found automatically, and
`ENROLLEE_ACCEL=tcg` runs without hardware acceleration (slowly).
