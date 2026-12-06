# enrollee

Boots a throwaway Linux VM with a TPM in the guest and certificate
enrollment clients installed, for testing enrollment against any CA.

- `README.md` is for someone using the tool: what it is, what it needs
  and how to use it.
- `docs/design.md` holds the design, what is and isn't built, and the
  open questions.

## Layout

| Path | Contents |
|---|---|
| `bin/enrollee` | The whole tool, one bash script |
| `guest/provision.sh` | First-boot setup, run inside the guest |
| `guest/preflight.sh` | The preflight check, run inside the guest |
| `Brewfile` | Host tools for macOS |
| `instances/`, `cache/` | Per-instance data and downloaded images; gitignored |

## Checking a change

```
shellcheck bin/enrollee guest/*.sh
shfmt -i 2 -ci -d bin/enrollee guest/*.sh
```

Both must come back clean. There is no test suite: a change to the script
or the guest setup is tested by creating and starting an instance.
`bin/enrollee doctor` checks the host first.

## Rules

- **Keep it vendor-neutral.** Nothing in this repository is specific to
  one CA product, one company's install, or one person's machine.
  Anything a particular vendor needs goes in a user's own `--setup`
  script, not here.
- **No credentials, hostnames of real installs, or customer names**, in
  code, docs or examples. Per-instance settings, disks, keys and tokens
  live under the gitignored directories.
- **Nothing in the guest enrolls, registers or starts on its own.**
  Enrollment is the thing being tested.
- **No dependency on Nix.** The tool runs with ordinary host tools. A
  `flake.nix` may exist as one way to get them, never the only way.
- **Say only what has been run.** Linux x86-64 with KVM is the only host
  it has been run on. Don't describe macOS or arm64 as working until
  someone has run it there.
- `bin/enrollee` is written for bash 3.2 as well as current bash.
- Keep build status, progress and "not built yet" lists out of the
  README; they go in `docs/design.md`.
- When behaviour changes, update `README.md` and `docs/design.md` in the
  same change.
