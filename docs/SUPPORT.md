# Support matrix

Support is attached to an exact bootloader, firmware state, storage layout,
distribution release, and test result. A package-family match alone is not a
support claim.

## Evidence snapshot

### Omarchy 4.6.1 on December 15, 2026

The [official KVM row](evidence/2026-12-15-qemu.md) passed on Ubuntu 26.04.1
LTS with ext4 root and boot filesystems, a FAT ESP, 8 GiB RAM and a separate
40 GiB target. It reached “Linux by DHH”, verified the root image and layers
on the mounted ISO, returned once and rolled back. The [direct full install](evidence/2026-12-15-full-install.md)
passed on a separate fresh 40 GiB VM disk and booted the installed system.

### Historical 4.0.0 results

The following rows passed on 2026-08-22 EDT (2026-08-23 UTC). Each guest
used x86-64 Q35/SMM with KVM, a fresh qcow2 overlay and fresh OVMF variables.

“Stage transaction” means signature verification, ISO parsing, managed-entry
generation, complete GRUB regeneration, exact menu-ID validation, manual
`next_entry` set/read/clear, and rollback. “One-shot boot” means GRUB actually
selected a separately signed bootable fixture, that fixture's kernel and
initramfs ran, the machine rebooted to the host, `next_entry` had no value, and
rollback removed the managed state.

| Row | Exact stock guest layout | Firmware | Expected and observed result |
|---|---|---|---|
| Ubuntu | Ubuntu 26.04 LTS; ext4 `/`, separate ext4 `/boot`, FAT ESP; GRUB 2.14 | `SecureBoot=0`, `SetupMode=1` | Stage transaction PASS; signed synthetic one-shot boot PASS |
| Debian | Debian 13 (trixie); ext4 `/`, FAT ESP; GRUB 2.12 | `SecureBoot=0`, `SetupMode=1` | Fixture staging PASS on 4.0.0-era v0.2.0 code only. No live ISO boot. Rerun pending for v0.3.0. |
| AlmaLinux | AlmaLinux 10.2 ext4 cloud image; separate ext4 `/boot`, FAT ESP | `SecureBoot=0`, `SetupMode=1` | Fixture staging PASS on 4.0.0-era v0.2.0 code only. No live ISO boot. Rerun pending for v0.3.0. |
| Fedora | Fedora 44 Cloud; Btrfs `/` and `/boot`, FAT ESP | `SecureBoot=0`, `SetupMode=1` | Expected safe rejection: `grubenv` is on Btrfs |
| Rocky | Rocky Linux 10.2 generic cloud; XFS `/` and `/boot`, FAT ESP | `SecureBoot=0`, `SetupMode=1` | Expected safe rejection: `grubenv` is on XFS |
| Secure Boot | Ubuntu 26.04 LTS with Microsoft-enrolled OVMF variables | `SecureBoot=1`, `SetupMode=0` | Both GRUB and USB modes rejected before launcher state, GRUB, `grubenv`, or ESP changes |
| USB | Ubuntu 26.04 LTS plus a 64 MiB removable QEMU USB-storage disk | `SecureBoot=0`, `SetupMode=1` | Root-disk alias, mounted, non-empty, and active-swap targets rejected unchanged; empty target raw-write and independent host read-back PASS |
| Official ISO (historical 4.0.0) | Unchanged signed Omarchy 4.0.0 ISO launched from the Ubuntu row with 9 GiB RAM | `SecureBoot=0`, `SetupMode=1` | Official greeter reached; live OS identified itself as Omarchy 4.0.0; staging filesystem released; one-shot return and rollback PASS |

The [2026-08-22 matrix](evidence/2026-08-22-qemu.md) and
[2026-08-23 installation](evidence/2026-08-23-full-install.md) record the
original 4.0.0 inputs. See [Testing](TESTING.md) for current reproduction steps.

## What these results do not prove

The synthetic fixture tests one-shot behavior with a disposable signing key.
The 4.0.0 live test checked source release after copying to RAM. The 4.6.1
test checked that the streaming medium remained mounted. Each release's
full-install test booted the ISO directly in a different VM. Neither release
has a continuous launcher-to-install run or physical machine validation.

The support limits remain unchanged.

- The 4.6.1 launcher evidence covers only the Ubuntu 26.04.1 layout above.
  Debian 13 and AlmaLinux 10.2 need fresh runs before any v0.3.0 support claim.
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
