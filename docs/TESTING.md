# Testing

## Fast tests

Install Bash, GnuPG, ShellCheck, shfmt, and xorriso, then run:

```bash
./test/all
```

The fast suite performs Bash parsing, ShellCheck, shfmt verification,
`git diff --check`, and 50 unit assertions. The assertions cover option and
HTTPS validation, publisher-key pinning, signed loopback parsing, malicious
path and kernel-argument rejection, storage-aware menu rendering, stable menu
IDs, exact Ubuntu/Fedora/Enterprise Linux UEFI-stub grammars, GRUB environment
load/save contracts, one-shot/persistent-default safety, and ambiguous UUID
rejection.

Build the small signed staging fixture alone with:

```bash
fixture_dir="$(mktemp -d)"
./test/fixture-iso "$fixture_dir"
```

The fixture uses an ephemeral test-only OpenPGP key. The QEMU payload builder
patches only its private disposable copy of the script and key file with that
fingerprint. The production executable has no runtime trust-anchor override.

## QEMU prerequisites

The destructive matrix writes only fresh VM overlays and a dedicated virtual
USB disk, but it intentionally requires hardware virtualization and refuses a
silent TCG fallback. On an Ubuntu/Debian host, the needed tools are typically:

```bash
sudo apt install \
  curl gpg ovmf qemu-system-x86 qemu-utils rsync shellcheck shfmt xorriso
test -r /dev/kvm -a -w /dev/kvm
```

The guest needs outbound package-repository access because cloud images do not
contain every runtime dependency. The host needs enough free space for the
pinned cloud images, one 24 GiB sparse overlay per selected row, and results.
The opt-in official row assigns 9 GiB to the guest; allow additional host
headroom for QEMU and file cache.

The default cache is `/tmp/omarchy-jump-qemu-cache`. The runner makes the cache
and result root private to the invoking user, rejects symlinked paths and
hard-linked cached images, downloads into a private temporary file over HTTPS,
checks the pinned digest, and atomically publishes the file. Override locations
only with directories dedicated to this test; the result directory must be
absent or empty when the run starts:

```bash
OMARCHY_QEMU_CACHE=/safe/private/cache \
OMARCHY_QEMU_RESULTS=/safe/private/results \
  ./test/qemu/matrix ubuntu
```

## Running the matrix

Run every default row:

```bash
./test/qemu/matrix
```

This default run covers the five distro layouts plus Secure Boot, USB, and the
synthetic one-shot. The large official release gate is explicit:

```bash
OMARCHY_OFFICIAL_ISO=/path/to/omarchy-4.0.0.iso \
OMARCHY_OFFICIAL_SIGNATURE=/path/to/omarchy-4.0.0.iso.sig \
  ./test/qemu/matrix official
```

The official row accepts only the pinned 4.0.0 ISO and signature hashes, then
verifies the detached signature with the committed pinned key before QEMU. If
the variables are omitted, the default paths are `/tmp/omarchy-4.0.0.iso` and
`/tmp/omarchy-4.0.0.iso.sig`.

Or select one or more rows:

```bash
./test/qemu/matrix ubuntu debian alma fedora rocky
./test/qemu/matrix secureboot usb oneshot
```

Valid row names are `ubuntu`, `debian`, `alma`, `fedora`, `rocky`,
`secureboot`, `usb`, `oneshot`, and `official`. The matrix continues after a
failed row, prints all results, and exits nonzero if any selected row failed.

Each run creates:

- `matrix.tsv`, with one PASS/FAIL record per selected row;
- `ROW/result.env`, containing artifact, firmware, QEMU binary, serial-log, and
  variable-store hashes plus timestamps, exit status, and repository commit;
- `ROW/serial.log`, the complete guest console; and
- private overlays, OVMF variable stores, seed media, and USB read-back details
  under each row's `work` directory.

Do not publish an entire result directory. It contains a test signing key and
may contain host-specific paths. Publish a sanitized serial log, `matrix.tsv`,
and `result.env` only after reviewing them for usernames, cache paths, disk
serials, firmware identifiers, and credentials.

The repository's current example of a sanitized, commit-bound summary is
[the 2026-08-22 evidence report](evidence/2026-08-22-qemu.md).

## What each row proves

For the positive distro rows, the guest boots the distribution's explicit
vendor shim/GRUB loader through OVMF and records the active UEFI entry, firmware
state, storage graph, GRUB packages, vendor stubs, and GRUB environment
contract. It then stages the signed fixture, validates the exact menu ID,
sets/reads/clears `next_entry`, rolls back, and proves the managed entry is
gone.

The Fedora and Rocky rows are successful only when the launcher refuses their
stock unsafe `grubenv` filesystem before persistent launcher state. A rejected
layout is evidence that fail-closed behavior works; it is not a positive
support claim.

The `secureboot` row uses `OVMF_CODE_4M.secboot.fd` with the Microsoft-enrolled
`OVMF_VARS_4M.ms.fd` template and proves `SecureBoot=1`, `SetupMode=0`. It runs
both GRUB and USB launcher modes and hashes the GRUB config, environment block,
and every ESP file before and after each refusal.

The `usb` row attaches a 64 MiB disk through QEMU's USB-storage controller with
a stable serial. It verifies unchanged leading sectors for wrong-root,
mounted, non-empty-filesystem, and active-swap refusals. The positive path uses
the real interactive `WIPE /dev/DEVICE` contract, raw-writes the fixture,
performs the guest read-back, and independently compares the ISO-sized bytes
from the host.

The `oneshot` row constructs a separately bootable ISO inside the Ubuntu guest
from its stock kernel and a static BusyBox initramfs, signs it with the
ephemeral fixture key, and invokes the production reboot path. The sequence is:

1. host OS stages and arms `omarchy-jump`;
2. GRUB consumes the one-shot and boots the signed fixture;
3. the fixture emits `QEMU_ONESHOT_FIXTURE_BOOTED` and reboots;
4. the normal host returns, proves `next_entry` has no value, rolls back, and
   emits `QEMU_ONESHOT_RETURN:PASS`.

Some GRUB builds preserve an empty `next_entry=` record after consumption. The
safety property is that the value is empty—not that the key's serialized line
must be absent.

The `official` row uses the unchanged signed Omarchy 4.0.0 ISO. A 9 GiB Ubuntu
guest stages it through the production launcher, then the driver follows the
official ISO repository's QMP screendump/OCR pattern. It waits for the real
“Beautiful, Modern & Opinionated” greeter, captures it, and switches to a live
TTY without pressing Return at the installer. From that TTY it records Omarchy
4.0.0 `/etc/os-release`, proves `/dev/vda1` (the staged ISO filesystem) has no
mount, and reboots. The host must return once, show an empty one-shot value,
rollback, and power off. Screenshots are evidence of live boot, not a substitute
for the serial source-release and rollback markers.

## Evidence rules for a new support row

A new support claim must capture:

- distribution name, exact version, source URL, size, and expected image
  digest;
- firmware code and fresh variable-store hashes, `SecureBoot`, and `SetupMode`;
- GRUB package versions, `BootCurrent`, active loader, config path, and
  environment path;
- partition table, `lsblk --fs`, `findmnt`, and storage abstractions;
- launcher commit and dirty state, fixture fingerprint/SHA-256, full serial
  log, and process exit status;
- exact menu-ID validation and `grubenv` evidence before arm, after arm, after
  boot where applicable, and after rollback; and
- proof that rollback left neither a managed menu entry nor a non-empty
  `next_entry=omarchy-jump` value.

VM disks and OVMF variable stores must be newly created or copied from
immutable bases for every row. Reusing a guest can hide boot-order, environment,
partition, and cache state.

## Official ISO and installation gates

The `official` row satisfies the live-boot gate for exactly Omarchy 4.0.0 on the
recorded Ubuntu layout. Every new default Omarchy release needs the same
unchanged-ISO test because its loopback contract, live-root size, and boot
behavior can change.

A full installation test is a separate destructive gate. It must use a newly
created disposable target disk and Omarchy's supported automation, prove the
installed system boots, and never expose a workstation or reused VM disk to the
installer.

The full-install adapter runs the official repository's real QMP/OCR
`omarchy-iso-test --install-only` flow from pinned upstream commit
`0c1333837f73835ee34c9310b94bb38c0a2250c7`. It archives that commit into the
private result tree, verifies the upstream harness hash, and changes only the
two Arch-host OVMF package paths to their Ubuntu equivalents. A small private
`magick` wrapper uses ImageMagick 6's `convert`; dependency installation is
replaced by an explicit host preflight. The configurator, disk warning,
installer dashboard, reboot prompt, first installed-system boot, console SSH
bootstrap, and clean shutdown remain the official harness's code.

Prepare a current checkout containing the pinned commit, then run:

```bash
git clone https://github.com/omacom-io/omarchy-iso.git /tmp/omarchy-iso-quattro
git -C /tmp/omarchy-iso-quattro fetch origin quattro
./test/qemu/upstream-install
```

The defaults use the same exact `/tmp/omarchy-4.0.0.iso` and detached signature
as the `official` row, 9216 MiB of RAM, localhost SSH ports 24222-24223, a fresh
40 GiB qcow2 disk, and a fresh OVMF variable store. Override the checkout,
ports, memory, timeout, or a fresh private result path with the documented
`OMARCHY_ISO_CHECKOUT`, `OMARCHY_INSTALL_*`, and `OMARCHY_QEMU_RESULTS`
variables in the script.

This direct official-harness install composes with the separate launcher row:
the launcher row proves the unchanged ISO is reached through `omarchy-jump`
and releases its source; the upstream flow proves that exact signed ISO can
erase a newly created disposable disk, finish installation, and boot the
installed system. Neither test touches a workstation disk.
