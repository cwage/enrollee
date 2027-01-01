# Design

## What this is

A small tool that boots a throwaway Linux VM with a TPM visible inside the
guest and a set of certificate enrollment clients already installed.

It is the device side of a CA test. Point it at any working certificate
authority, enroll, look at what comes back, throw the VM away, and do it
again from clean. It works the same whoever made the CA.

The tool knows nothing about how the CA was built. Per instance it is
given the CA's address, the root to trust, and whatever the chosen client
needs.

**The TPM is the reason the tool exists.** Keys bound to a TPM, and
enrollment that depends on attestation, are hard to test without a device
to test with. Enrollment that doesn't use the TPM works in the same VM
and comes for free.

## Why a VM

- It can be snapshotted and reset, so every test starts from the same
  clean state.
- Test clients, agents and keys stay off the workstation.
- It behaves the same on every host it runs on.

## TPM modes

| Mode | Where it works | Certificate chain the CA sees | Risk to the host |
|---|---|---|---|
| swtpm (software TPM emulator) | Any host QEMU runs on | Self-made, not a manufacturer's | None |
| Passthrough | Linux host with a real TPM | The real manufacturer chain | Real; see below |
| None | Anywhere | No TPM | None |

**The software TPM is the default on every host. Passthrough is opt-in
and exists only on Linux.** The tool then behaves the same for everyone,
and a workstation's real TPM is touched only when asked for by name.

What each mode tests:

- **swtpm:** the mechanics. TPM-bound keys, the attestation exchange, the
  enrollment flow. Its endorsement certificate is signed by a local CA
  that swtpm's own setup creates, so a CA that checks the chain against
  TPM manufacturer roots will refuse it unless that local CA is added to
  its trust.
- **Passthrough:** the same, plus a real manufacturer chain.

## Passthrough

`create --tpm passthrough` hands the guest a host TPM with QEMU's
passthrough backend
(https://www.qemu.org/docs/master/specs/tpm.html):

```
-tpmdev passthrough,id=tpm0,path=/dev/tpmrm0,cancel-path=... -device tpm-tis,tpmdev=tpm0
```

Decisions, and what a run on a Linux x86-64 host with a discrete TPM 2.0
and QEMU 10.2 showed:

- **The default device is `/dev/tpmrm0`,** the kernel's resource manager,
  not `/dev/tpm0` as in QEMU's own examples. Distributions commonly let a
  group (often `tss`) open it, so no root or udev change is needed. The
  host can keep using the TPM while the guest runs, and when QEMU closes
  the device the kernel flushes whatever the guest left loaded: after a
  stop, no transient objects or sessions remained. The guest's kernel
  runs its own resource manager on top of the host's, and that works:
  reading NV, creating, loading and using keys all did. `--tpm-device`
  selects another device.
- **`cancel-path` is always given.** QEMU looks for a sysfs `cancel` file
  and does not start without one. Drivers for TPM 2.0 chips often have
  none, so the tool passes the sysfs file when it is writable and
  `/dev/null` otherwise.
- **The guest device is `tpm-tis`,** the same as with the software TPM.
  `tpm-crb` has not been tried.
- **One running instance per chip.** The tool refuses a second.

What the guest's boot does to the host's TPM, as observed: PCRs 0 to 10
and 14 changed and stayed changed after the VM stopped; persistent
handles, NV indices and the lockout counter did not change.

What cannot be prevented:

- The guest gets the chip as the host left it, and nothing resets when
  the VM stops. Keys and NV data created during a test stay in the TPM.
- The device a CA sees is the workstation's own TPM.
- The guest can send any command a host user with access to the device
  can. Which of those succeed depends on the TPM's own authorization
  state, not on this tool:
  - With an empty owner authorization, the guest can remove persistent
    keys and owner-created NV indices that were already there.
  - Clearing the TPM needs the lockout or the platform authorization.
  - **The platform hierarchy matters most.** Firmware normally sets a
    random platform authorization, or disables the hierarchy, before the
    operating system starts. Some firmware leaves it enabled with an
    empty authorization, and then the guest can do things that cannot be
    undone: change the endorsement seed, after which the manufacturer's
    certificates no longer match any key the TPM can make, or delete the
    certificates from NV. `tpm2_hierarchycontrol -C p phEnable clear`
    on the host disables the hierarchy until the next reboot.

## Host prerequisites

Every host:

- QEMU, with hardware acceleration (KVM on Linux, the built-in
  hypervisor on macOS).
- swtpm.
- A tool to build the cloud-init seed disk (`cloud-localds`, or
  `xorriso`/`genisoimage`).
- UEFI firmware for QEMU (OVMF), if the guest image needs it.
- An SSH public key to put in the guest.

For passthrough only (Linux):

- A TPM 2.0 on the host.
- A TPM device the user can open without being root. `/dev/tpmrm0`
  usually is, through a group.
- **An inventory of what the host TPM already holds, taken before the
  first run:** persistent handles (`tpm2_getcap handles-persistent`),
  whether disk unlock is bound to the TPM, and any keys other software
  keeps there.
- A platform hierarchy that firmware has locked or disabled; see
  "Passthrough" above.

The tool should check these and say plainly which one is missing.

## The guest, once booted

- A stock cloud image. One Ubuntu LTS release first; others later.
- SSH in as a normal user with sudo, using the injected key.
- Base tools: `tpm2-tools`, `openssl`, `curl`, `jq`, `dig`, CA
  certificates, time sync.
- **Enrollment clients, all installed by default:**
  - `step`, the open-source CLI: ACME against any ACME CA, including TPM
    device attestation (`device-attest-01`).
  - Other ACME clients (`certbot`, `acme.sh`), to test a CA against
    clients from more than one maker.
  - A SCEP client (`sscep`).
  - An EST client. Which one is not chosen.
- **Vendor device agents are opt-in per instance, never default.** They
  need a vendor's package repository, usually run as services, and may
  contact the vendor's hosted endpoints as soon as they are installed.
  When one is asked for, it is installed but not started or registered.
- The CA's root is installed into the guest's trust store when the
  instance settings give one.
- The guest's hosts file is left to the user, apart from the line for its
  own hostname. A CA under test is often at a name that no DNS has, and
  the line that gives it an address has to be there after a restart.
- **Nothing enrolls on its own.** Enrollment is the thing being tested,
  so it is done by hand or by the user's own test script.
- A preflight script in the guest: the TPM is visible and reports its
  manufacturer, the endorsement key certificate can be read, the CA's
  hostnames resolve, the CA answers, the clock is right.

## Shape

- One bash script: create, start, ssh, snapshot, restore, destroy. One
  directory per instance, holding its settings and disk.
- User-mode networking with an SSH port forward. The guest only needs
  outbound access to the CA.
- **No dependency on Nix.** Ordinary tools, with a `Brewfile` for macOS.
  A `flake.nix` may exist as one way to get them, never the only way.

## macOS

The goal is that the tool works as easily on macOS as on Linux: the same
script, cloud image and cloud-init setup.

- QEMU comes from Homebrew and runs with native acceleration. swtpm is
  believed to be in Homebrew as well; not checked.
- A Mac always uses the software TPM. The Secure Enclave is not a TPM: it
  doesn't speak the TPM 2.0 interface, has no manufacturer endorsement
  certificate of the kind attestation checks, and can't be handed to a
  Linux guest.
- On Apple Silicon the guest has to be arm64 to run at usable speed.

## What is built

Run on Linux x86-64 with KVM only. The macOS and arm64 code paths in the
script have never been run.

- Built: create, start, stop, ssh, snapshot, restore, destroy; the
  software TPM; TPM passthrough; `step` and `step-kms-plugin` in the
  guest; the preflight script; the per-instance setup script
  (`create --setup`), which is how vendor agents get in.
- Not built: the other enrollment clients (`certbot`, `acme.sh`, `sscep`,
  an EST client); exporting the software TPM's local CA.

## Open questions

- Passthrough: whether `start` should check for an open platform
  hierarchy and warn or refuse; whether an enrollment with device
  attestation completes through `/dev/tpmrm0`, where the host kernel's
  resource manager may limit how many sessions a guest holds at once.
- How to export the software TPM's local CA, so a CA under test can be
  told to trust it.
- Which EST client, and whether every client is packaged for the chosen
  image on both x86-64 and arm64.
- Which guest images after the first.
- macOS: untested.
