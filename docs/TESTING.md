# Testing

## Fast tests

Install Bash, GnuPG, ShellCheck, shfmt, and xorriso, then run:

```bash
./test/all
```

The fast suite performs Bash parsing, ShellCheck, shfmt verification,
`git diff --check`, and 192 unit assertions when user and mount namespaces
are available. Restricted runners explicitly skip the isolated GRUB transaction
and run 191 assertions. USB marker tests use a private caller-owned directory
and run in both cases. The assertions cover option,
URL, release-filename, and HTTPS validation; publisher-key pinning; x86-64 and
aarch64 loopback parsing including SMBIOS `linux-t2` and `live_initrd`;
malicious path, kernel-argument, storage-helper, and root-image-chain
rejections; legacy and streaming boot-mode rendering; storage-aware menu
rendering; stable menu IDs; exact Ubuntu/Fedora/Enterprise Linux UEFI-stub
grammars; GRUB environment load/save contracts; transactional GRUB
install/rerun/failure-restore/rollback and stale-entry recovery in an isolated
mount namespace when available; stale private-temp cleanup; USB sector
alignment and partial-write ownership/refusals; one-shot/persistent-default
safety; and ambiguous UUID rejection.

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
  curl gpg ovmf qemu-system-x86 qemu-utils rsync shellcheck shfmt xorriso \
  imagemagick socat tesseract-ocr tesseract-ocr-eng jq openssh-client openssl
test -r /dev/kvm -a -w /dev/kvm
```

The guest needs outbound package-repository access because cloud images do not
contain every runtime dependency. The host needs enough free space for the
pinned cloud images, one 24 GiB sparse overlay per selected row, and results.
The opt-in official row assigns 8 GiB to the guest and a separate 40 GiB
sparse install-target disk; allow additional host headroom for QEMU and file
cache.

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
OMARCHY_OFFICIAL_ISO=/path/to/omarchy-4.6.1-x86.iso \
OMARCHY_OFFICIAL_SIGNATURE=/path/to/omarchy-4.6.1-x86.iso.sig \
  ./test/qemu/matrix official
```

The official row accepts only the pinned 4.6.1 ISO and signature hashes, then
verifies the detached signature with the committed pinned key before QEMU. If
the variables are omitted, the default paths are `/tmp/omarchy-4.6.1-x86.iso`
and `/tmp/omarchy-4.6.1-x86.iso.sig`. The historical 4.0.0 hashes and results
in `docs/evidence/` are not accepted by this updated gate.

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

See the sanitized [4.6.1 live boot](evidence/2026-12-15-qemu.md) and
[full installation](evidence/2026-12-15-full-install.md) reports.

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

The `usb` row also exercises the maintained fixture filename
`omarchy-test-x86_64-fast-rc.iso`; QEMU's default USB-storage device reports
512-byte logical and physical sectors, which the fixture satisfies. The
launcher validates logical, physical, and ISO9660 sector alignment, and unit
tests cover misaligned and unsupported-sector cases. Partial-write ownership
markers are exercised by unit tests; the positive USB row covers marker
creation and removal around a successful write.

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

The `official` row uses the unchanged signed Omarchy 4.6.1 ISO and gives the
guest a separate 40 GiB virtio install-target disk; that target is required so
the launcher's streaming-mode guard can prove the host staging disk is not the
only eligible install target. An 8 GiB Ubuntu guest stages it through the
production launcher. After the provisioned Ubuntu service starts, the driver
ejects the cloud-init seed and checks the empty tray via QMP so Omarchy
cannot replay Ubuntu's setup and reboot. The driver follows the official
ISO repository's QMP screendump/OCR pattern. It waits for the real “Linux by DHH” greeter,
captures it, and switches to a live TTY without pressing Return at the
installer. From that TTY it records `/etc/os-release` and `/proc/cmdline` and
proves the streaming boot medium remains mounted at `/run/archiso/bootmnt` as
iso9660 with `arch/x86_64/omarchy-root.sfs` and its `.sha256`. It verifies the full manifest with
`sha256sum -c` from the mounted medium and checks for the exact kernel
arguments `copytoram=n` and `initramfs_options=size=90%` before emitting
`QEMU_OFFICIAL_STREAMING_MEDIUM:PASS`. It then reboots. The host must return
once, show an empty one-shot value, rollback, and power off. Screenshots are
evidence of live boot, not a substitute for the serial streaming-medium,
return, and rollback markers.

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

The `official` row satisfies the live-boot gate for exactly Omarchy 4.6.1 on
the recorded Ubuntu layout with a separate virtual install-target disk. Every
new default Omarchy release needs the same unchanged-ISO test because its
loopback contract, live-root size, boot behavior, and streaming-target rules
can change. The historical 4.0.0 live-boot and full-install evidence in
`docs/evidence/` remains a record of those exact earlier runs and is not
converted into 4.6.1 evidence.

A full installation test is a separate destructive gate. It must use a newly
created disposable target disk and Omarchy's supported automation, prove the
installed system boots, and never expose a workstation or reused VM disk to the
installer.

The full-install adapter runs the official repository's real QMP/OCR
`omarchy-iso-test --install-only` flow from pinned upstream commit
`852c7d27ca675006745ccf584aa25c327e628926`. It archives that commit into the
private result tree, verifies the upstream harness SHA-256
`ec2d9286e37c461ebaa8db8e5fc35e672d33e5b92c781afd8c3f1743b8e791a3`, and
changes only the two Arch-host OVMF package paths to their Ubuntu equivalents.
A small private `magick` wrapper uses ImageMagick 6's `convert`; dependency installation is
replaced by an explicit host preflight. The configurator, disk warning,
installer dashboard, reboot prompt, first installed-system boot, console SSH
bootstrap, and clean shutdown remain the official harness's code.

Prepare a current checkout containing the pinned commit, then run:

```bash
git clone https://github.com/omacom-io/omarchy-iso.git /tmp/omarchy-iso-full
git -C /tmp/omarchy-iso-full fetch origin
./test/qemu/upstream-install
```

The defaults use the same exact `/tmp/omarchy-4.6.1-x86.iso` and detached
signature as the `official` row, 8192 MiB of RAM, localhost SSH ports
24222-24223, a fresh 40 GiB qcow2 disk, and a fresh OVMF variable store.
The adapter discovers the single base directory created by the upstream
harness under its private checkout instead of assuming a fixed label. Override
the checkout,
ports, memory, timeout, or a fresh private result path with the documented
`OMARCHY_ISO_CHECKOUT`, `OMARCHY_INSTALL_*`, and `OMARCHY_QEMU_RESULTS`
variables in the script.

This direct official-harness install composes with the separate launcher row:
the launcher row proves the unchanged streaming ISO is reached through
`omarchy-jump`, retains its boot medium for root-image verification, and
returns/rolls back; the upstream flow proves that exact signed ISO can erase a
newly created disposable disk, finish installation, and boot the installed
system. Neither test touches a workstation disk. The two are compositional
evidence rather than one continuous launcher-to-install VM run.
