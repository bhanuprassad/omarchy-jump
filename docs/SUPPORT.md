# Support matrix

Support is attached to an exact bootloader, firmware state, storage layout,
distribution release, and test result. A package-family match alone is not a
support claim.

## Evidence snapshot

The following disposable-QEMU results passed on 2026-08-22 EDT
(2026-08-23 UTC) for the historical Omarchy 4.0.0 release. Every guest used
x86-64 Q35/SMM with KVM, a fresh qcow2 overlay, a fresh copy of the selected
OVMF variable store, its distribution's vendor shim/GRUB UEFI entry, and a
signed test-only ISO fixture. They are preserved as 4.0.0 evidence; the launcher
now supports both legacy 4.0.0-style ISOs and newer streaming ISOs including
4.6.1, and the updated QEMU gates in `test/qemu/` must produce separate evidence
for 4.6.1 rather than rewriting these results.

“Stage transaction” means signature verification, ISO parsing, managed-entry
generation, complete GRUB regeneration, exact menu-ID validation, manual
`next_entry` set/read/clear, and rollback. “One-shot boot” means GRUB actually
selected a separately signed bootable fixture, that fixture's kernel and
initramfs ran, the machine rebooted to the host, `next_entry` had no value, and
rollback removed the managed state.

| Row | Exact stock guest layout | Firmware | Expected and observed result |
|---|---|---|---|
| Ubuntu | Ubuntu 26.04 LTS; ext4 `/`, separate ext4 `/boot`, FAT ESP; GRUB 2.14 | `SecureBoot=0`, `SetupMode=1` | Stage transaction PASS; signed synthetic one-shot boot PASS |
| Debian | Debian 13 (trixie); ext4 `/`, FAT ESP; GRUB 2.12 | `SecureBoot=0`, `SetupMode=1` | Stage transaction PASS |
| AlmaLinux | AlmaLinux 10.2 ext4 cloud image; separate ext4 `/boot`, FAT ESP | `SecureBoot=0`, `SetupMode=1` | Stage transaction PASS |
| Fedora | Fedora 44 Cloud; Btrfs `/` and `/boot`, FAT ESP | `SecureBoot=0`, `SetupMode=1` | Expected safe rejection: `grubenv` is on Btrfs |
| Rocky | Rocky Linux 10.2 generic cloud; XFS `/` and `/boot`, FAT ESP | `SecureBoot=0`, `SetupMode=1` | Expected safe rejection: `grubenv` is on XFS |
| Secure Boot | Ubuntu 26.04 LTS with Microsoft-enrolled OVMF variables | `SecureBoot=1`, `SetupMode=0` | Both GRUB and USB modes rejected before launcher state, GRUB, `grubenv`, or ESP changes |
| USB | Ubuntu 26.04 LTS plus a 64 MiB removable QEMU USB-storage disk | `SecureBoot=0`, `SetupMode=1` | Root-disk alias, mounted, non-empty, and active-swap targets rejected unchanged; empty target raw-write and independent host read-back PASS |
| Official ISO (historical 4.0.0) | Unchanged signed Omarchy 4.0.0 ISO launched from the Ubuntu row with 9 GiB RAM | `SecureBoot=0`, `SetupMode=1` | Official greeter reached; live OS identified itself as Omarchy 4.0.0; staging filesystem released; one-shot return and rollback PASS |

The historical official-ISO row is 4.0.0 copy-to-RAM evidence only. Newer
streaming ISOs such as 4.6.1 use `copytoram=n` and retain the mounted boot
medium (`/run/archiso/bootmnt` with `omarchy-root.sfs` and its checksum chain),
so the updated `official` gate expects a separate 40 GiB install-target disk,
an 8 GiB guest, the real “Linux by DHH” greeter, and
`QEMU_OFFICIAL_STREAMING_MEDIUM:PASS` instead of the old source-release
unmount check. That updated row is not represented by the historical 4.0.0
report.

The cloud-image source URLs and expected digests are pinned in
[`test/qemu/matrix`](../test/qemu/matrix). Reproduce one row or the whole
matrix as described in [TESTING.md](TESTING.md); each current run writes a
private `matrix.tsv`, per-row `result.env`, and complete serial log.
The sanitized clean-commit snapshot is recorded in
[the 2026-08-22 evidence report](evidence/2026-08-22-qemu.md).
A separate disposable-disk run of the official ISO repository's pinned
interactive harness completed installation and booted the installed system on
2026-08-23; see the
[full-install evidence report](evidence/2026-08-23-full-install.md).

## What these results do not prove

The synthetic one-shot fixture is intentionally tiny and signed by an
ephemeral test key accepted only by a disposable copy of the launcher. It
isolates the one-shot GRUB state machine and return/rollback behavior. The
separate historical official row proves that unchanged Omarchy 4.0.0 reached
its greeter, released the staged host filesystem, and returned without
installation. It does not by itself prove that a full Omarchy installation
succeeds, and it does not claim the 4.6.1 streaming contract. The updated
4.6.1 official row instead asserts the retained streaming boot medium and a
separate install target; it must produce its own recorded result before any
4.6.1 support claim is made.

The separate historical full-install gate proves that the exact signed 4.0.0
ISO completed the official repository's interactive install-only acceptance
path on a fresh 40 GiB virtual disk and booted the installed Omarchy system. It
ran the ISO directly through the upstream harness, not through this launcher's
GRUB entry. Together the two tests are compositional evidence; they are not one
continuous launcher-to-install run in the same VM.

Therefore:

- Ubuntu 26.04, Debian 13, and AlmaLinux 10.2 are verified only for the exact
  layouts above.
- Fedora and Rocky default cloud layouts are verified rejections, not
  supported no-USB layouts.
- Arch, openSUSE, Pop!_OS, encrypted/LVM/RAID variants, and other releases have
  no positive row yet.
- The full-install result does not expand the exact host-layout support matrix
  or constitute a complete installed-package-manifest acceptance run.

## Explicitly rejected today

- Secure Boot enabled: the current official Omarchy live boot chain is not a
  complete trusted Secure Boot chain
- legacy BIOS; only UEFI has the necessary tested boot-disk binding
- systemd-boot, rEFInd, Limine, or an ambiguous active bootloader for GRUB mode
- normal UEFI Pop!_OS installations for GRUB mode, because they use
  systemd-boot/kernelstub
- OSTree, bootc, Silverblue, Kinoite, and Bazzite hosts for GRUB mode
- ISO staging storage on LUKS/device-mapper, LVM, MD RAID, multipath, ZFS,
  network, FUSE, overlay, tmpfs, NTFS, or exFAT
- multi-device Btrfs
- GRUB environment blocks on Btrfs, XFS, encrypted storage, LVM, RAID, or any
  filesystem whose one-shot clear semantics are not proven safe
- ARM and other non-x86-64 machines for the launcher host; the ISO parser
  validates x86-64 and aarch64 loopback layouts, but the current launcher runs
  only on x86-64 UEFI hosts
- streaming (newer 4.6.1-style) no-USB staging when the staging host disk is
  the only eligible install target, because the official installer excludes
  the boot-medium disk from install targets
- an ISO without a detached signature from the pinned official release key
- malformed, duplicate, or unrelated loopback menu-entry layouts,
  conflicting or duplicated `copytoram`/`initramfs_options` values, missing or
  hash-mismatched root-image/checksum chain files, and unsafe ISO filenames

These are fail-closed boundaries, not assertions that future support is
impossible. Each needs a purpose-built backend and its own boot/rollback tests.

## USB-media mode

USB writing does not depend on the host GRUB installation or root filesystem,
but it still requires an x86-64 UEFI host, an identifiable active UEFI boot
disk, Secure Boot disabled for the current ISO, a valid official signature,
and an explicitly selected empty whole removable USB disk. “Empty” means no
partitions, filesystems, or signatures recognized by the kernel and `wipefs`.
The raw write can still overwrite unrecognized residual bytes. Before writing,
the ISO size must align to the device's logical sector, physical sector, and
ISO9660 2048-byte sectors; unsupported or misaligned media are refused.

The launcher records a root-owned ownership marker before writing. If the write
is interrupted, rerunning the exact same `--usb` command and ISO can resume
only that owned partial write after the device identity, allowed residual
signatures, and prefix hash are rechecked; unrelated or ambiguous media are
refused. The marker is removed only after read-back verification succeeds.

The USB is boot media. It is not swap, zram, or an extension of physical RAM.
For legacy copy-to-RAM ISOs the no-USB GRUB entry injects `copytoram=y`; newer
streaming ISOs retain upstream `copytoram=n` and `initramfs_options=size=90%`
and keep the boot medium mounted. In streaming mode the USB is the boot medium
and is excluded from install targets, so a separate destination disk is still
required.
