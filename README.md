# omarchy-jump

`omarchy-jump` is a safety-focused launcher for the unchanged, official [Omarchy](https://omarchy.org/) ISO. It can stage a one-time GRUB boot from an existing Linux installation without a USB drive, or create verified USB media that avoids copying the entire live root into RAM.

This is not a port of Omarchy to Ubuntu, Fedora, or another distribution. It only gets the official installer started.

> [!CAUTION]
> The Omarchy installer can permanently erase the drive you select. A full-disk install removes the current operating system, every file, and every partition on that drive. Make and test a backup first.

## What is different about this launcher

- Verifies the ISO's detached OpenPGP signature against the pinned official Omarchy release-key fingerprint before mounting or booting it.
- Copies local images into root-owned staging storage so another user cannot change the verified boot artifact before reboot.
- Uses the ISO's official `boot/grub/loopback.cfg` contract and rejects unsafe or unfamiliar kernel arguments.
- Locates the ISO filesystem by UUID instead of assuming GRUB's current root contains it.
- Handles single-device Btrfs subvolume paths separately for GRUB and the ArchISO initramfs.
- Writes its GRUB generator atomically, validates the resulting config, and restores the prior managed entry if regeneration fails.
- Uses a stable menu ID, verifies `next_entry` after arming it, and clears only this launcher's one-shot state.
- Refuses ambiguous bootloaders, unsafe GRUB environment storage, Secure Boot, OSTree/bootc, encrypted/LVM/RAID ISO storage, and other unverified layouts.
- Can write the already verified ISO to an explicitly selected removable USB disk, with wrong-disk guards and full read-back verification.

## Requirements

Common requirements:

- x86-64 UEFI machine running on the real host (not a container, chroot, or
  private user namespace)
- root access and Secure Boot proven disabled
- `awk`, `blkid`, `df`, `efibootmgr`, `fallocate`, `findmnt`, `flock`, `gpg`,
  `gpgv`, `head`, `lsblk`, `mountpoint`, `sha256sum`, `sync`,
  `systemd-detect-virt`, and standard GNU/Linux utilities
- `curl` for downloads; local `--iso` plus `--signature` does not require it
- `mokutil` is optional; the launcher also reads authenticated UEFI variables
  directly and fails closed if neither probe can establish the state

The no-USB GRUB path also requires:

- an active GRUB 2 bootloader, not merely GRUB packages installed beside another bootloader
- a coherent `grub-*` or `grub2-*` tool bundle
- staging storage that GRUB and the Omarchy initramfs can both address; the
  implemented first-release parsers accept plain ext2/3/4, XFS, and
  single-device Btrfs, but only the layouts in the support matrix are verified
- a GRUB environment block on a plain writable ext or FAT filesystem
- enough RAM for the ISO live-root image plus a 2 GiB safety margin; the launcher calculates the exact threshold from the signed ISO

Normal UEFI Pop!_OS installations use systemd-boot and are not supported by the no-USB path. The USB-media mode does not require GRUB.

USB mode additionally uses `blockdev`, `dd`, `udevadm`, and `wipefs`. The
script prints a package-manager hint when its coherent GRUB tool bundle is
missing; see [docs/TESTING.md](docs/TESTING.md) for development and QEMU
dependencies.

## Install and inspect

Clone the repository, inspect the script and pinned key, then run the fast tests:

```bash
git clone https://github.com/bhanuprassad/omarchy-jump.git
cd omarchy-jump
./test/all
```

The fast-test dependencies beyond normal runtime tools are ShellCheck and
shfmt. Building ISO fixtures and running QEMU also require xorriso; see the
testing guide for the full host list.

## No-USB one-time boot

Stage the current signed official ISO and reboot once into its installer:

```bash
sudo ./omarchy-jump.sh
```

The script prints both disk-erasure warnings, lists every visible disk, and requires the exact word `ERASE` before it arms GRUB. The default GRUB entry is not changed.

Useful variants:

```bash
# Verify and stage without setting next_entry or rebooting
sudo ./omarchy-jump.sh --no-reboot

# Use an official ISO and detached signature already downloaded
sudo ./omarchy-jump.sh \
  --iso /path/to/omarchy-4.0.0.iso \
  --signature /path/to/omarchy-4.0.0.iso.sig

# Use another official signed release URL
sudo ./omarchy-jump.sh --url https://iso.omarchy.org/omarchy-VERSION.iso

# Non-interactive final confirmation; disk warnings still print
sudo ./omarchy-jump.sh --yes
```

The default release URL is `https://iso.omarchy.org/omarchy-4.0.0.iso`. Its signature is fetched from the same URL with `.sig` appended.

## Low-RAM USB fallback

A USB drive cannot safely substitute for RAM in ArchISO's `copytoram` flow. If the calculated RAM check fails, use the verified ISO as normal boot media instead:

```bash
ls -l /dev/disk/by-id/usb-*
sudo ./omarchy-jump.sh --usb /dev/disk/by-id/usb-YOUR_DEVICE
```

The USB option:

- accepts only a whole block device reported as both USB and removable
- requires media with no partitions, recognized filesystems, or other
  `wipefs` signatures
- rejects mounted partitions, active swap, read-only media, block-stack
  holders, active Btrfs members, and any device backing `/`, `/boot`, the
  active UEFI loader, the staged ISO, or launcher state
- shows the exact size, model, and serial before writing
- requires an interactive `WIPE /dev/DEVICE`; production `--yes` cannot bypass this prompt
- verifies the ISO-sized region from the USB against the signed ISO's SHA-256 after writing
- does not modify GRUB or automatically change firmware boot order

The empty-media requirement is a wrong-disk safeguard, not a promise that raw
writing is nondestructive: unrecognized residual bytes in the ISO-sized region
are overwritten and there is no rollback. An interrupted or failed write can
leave partially written media that must be reflashed. After verification,
reboot and choose it from the firmware's one-time boot menu. The USB is normal
boot media, not swap or temporary RAM; avoiding `copytoram` does not guarantee
that Omarchy will install successfully on an arbitrarily low-RAM machine.

## Rollback

From the original host OS:

```bash
sudo ./omarchy-jump.sh --rollback
```

Rollback reads and verifies the exact active GRUB environment, clears `next_entry` only when it equals `omarchy-jump`, removes only a generator bearing this project's marker (or the strictly recognized legacy entry), regenerates GRUB, and confirms the menu ID is gone. Cached ISO files remain under `/var/lib/omarchy-jump/images`.

If another program has scheduled a different GRUB one-shot entry, staging and rollback both refuse to regenerate the menu. This preserves index-based one-shots whose meaning could otherwise change.

## Secure Boot

There is deliberately no “Secure Boot password” option. The current official Omarchy ISO uses unsigned EFI, kernel, and initramfs components. A firmware administrator password cannot be passed portably from Linux, while a MOK enrollment code only authorizes enrollment of a signing certificate; it does not make unsigned components trusted.

When Secure Boot is enabled, the launcher exits before downloading an ISO,
creating state, changing GRUB, or writing USB media. The operator may disable
Secure Boot in firmware after accounting for BitLocker/LUKS recovery
requirements, but this project will not automate that policy change. Do not
use `mokutil --disable-validation`, borrow another distribution's shim, or
store firmware/MOK secrets in this script.

Omarchy has an upstream plan for a Microsoft-signed shim, signed bootloader, and signed live UKI. This project can add a matching UEFI `BootNext` backend after that chain is released and verified; the current GRUB loopback path would bypass it.

## Supported configurations

Support claims are based on exact QEMU guests and storage layouts, not distro-family labels. See [docs/SUPPORT.md](docs/SUPPORT.md) for the current matrix and rejected configurations. See [docs/TESTING.md](docs/TESTING.md) for reproduction commands and evidence requirements.

The latest sanitized release-candidate results are in the
[launcher QEMU matrix](docs/evidence/2026-08-22-qemu.md) and the separate
[official full-install result](docs/evidence/2026-08-23-full-install.md).

## How it works

The signed ISO is staged under `/var/lib/omarchy-jump/images`. The launcher reads the official loopback entry, adds `copytoram=y`, and emits a managed GRUB entry that:

1. loads the probed partition-map and filesystem modules;
2. searches for the staging filesystem by UUID;
3. opens the verified ISO with GRUB loopback;
4. boots the ISO kernel/initramfs with storage-aware `img_loop` and optional Btrfs `img_flags`; and
5. copies the live root image to RAM so the source disk can be released before installation.

See [docs/DESIGN.md](docs/DESIGN.md) for trust boundaries, transaction ordering, and failure behavior.

## Upstream status

The official project directs feature proposals to [Omarchy Suggestions](https://github.com/basecamp/omarchy/discussions/categories/suggestions). This community-maintained launcher was submitted there as [discussion #7850](https://github.com/basecamp/omarchy/discussions/7850), requesting—if maintainers want it—a small user-driven guide link under Omarchy's existing “Omarchy on…” page. The launcher does not belong in `basecamp/omarchy/install/`, which contains target-side installation steps; ISO orchestration lives in [`omacom-io/omarchy-iso`](https://github.com/omacom-io/omarchy-iso).

No upstream acceptance is claimed. The clean local QEMU matrix, a one-shot
live boot of the unchanged current official ISO, and a separate disposable
full install using the official repository's acceptance harness have passed.
The immutable [`v0.2.0`](https://github.com/bhanuprassad/omarchy-jump/releases/tag/v0.2.0) release is the version proposed to maintainers. See
[docs/UPSTREAM.md](docs/UPSTREAM.md) for the verified contribution route,
completed release checklist, test-composition limitation, and discussion
record.

## License

MIT. See [LICENSE](LICENSE).
