# Support matrix

Support is attached to an exact bootloader, firmware state, storage layout,
distribution release, and test result. A package-family match alone is not a
support claim.

## Evidence snapshot

The following disposable-QEMU results passed on 2026-08-22 EDT
(2026-08-23 UTC). Every guest used x86-64 Q35/SMM with KVM, a fresh qcow2
overlay, a fresh copy of the selected OVMF variable store, its distribution's
vendor shim/GRUB UEFI entry, and a signed test-only ISO fixture.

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
| Official ISO | Unchanged signed Omarchy 4.0.0 ISO launched from the Ubuntu row with 9 GiB RAM | `SecureBoot=0`, `SetupMode=1` | Official greeter reached; live OS identified itself as Omarchy 4.0.0; staging filesystem released; one-shot return and rollback PASS |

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
separate official row proves that unchanged Omarchy 4.0.0 reaches its greeter,
releases the staged host filesystem, and returns without installation. It does
not by itself prove that a full Omarchy installation succeeds.

The separate full-install gate proves that the same exact signed ISO completes
the official repository's interactive install-only acceptance path on a fresh
40 GiB virtual disk and boots the installed Omarchy system. It boots the ISO
directly through the upstream harness, not through this launcher's GRUB entry.
Together the two tests are compositional evidence; they are not one continuous
launcher-to-install run in the same VM.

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
- ARM and other non-x86-64 machines
- an ISO without a detached signature from the pinned official release key

These are fail-closed boundaries, not assertions that future support is
impossible. Each needs a purpose-built backend and its own boot/rollback tests.

## USB-media mode

USB writing does not depend on the host GRUB installation or root filesystem,
but it still requires an x86-64 UEFI host, an identifiable active UEFI boot
disk, Secure Boot disabled for the current ISO, a valid official signature,
and an explicitly selected empty whole removable USB disk. “Empty” means no
partitions, filesystems, or signatures recognized by the kernel and `wipefs`.
The raw write can still overwrite unrecognized residual bytes.

The USB is boot media. It is not swap, zram, or an extension of physical RAM.
The installer reads from it directly instead of using this launcher's
`copytoram` GRUB path.
