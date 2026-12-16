# Changelog

## v0.3.0 — 2026-12-15

**Upgrade before using Omarchy 4.6.1 or later.** v0.2.0 supports only
4.0.0-style copy-to-RAM ISOs. Do not use v0.2.0 with 4.6.1+.

[PR #1](https://github.com/bhanuprassad/omarchy-jump/pull/1) added support
for the signed Omarchy 4.6.1 x86 streaming ISO.

- The launcher preserves `copytoram=n` and `initramfs_options=size=90%`,
  verifies the live root image and layer checksums, and checks the signed
  kernel and initrd pair before staging.
- No-USB streaming requires a second eligible disk. The installer excludes
  the disk holding the mounted ISO. With one internal disk, use `--usb` or
  supply a signed legacy ISO with `--iso` and `--signature`.
- GRUB transactions restore prior rollback metadata on failure and check
  ownership before recovering stale entries. USB writes check sector
  alignment and record device identity for interrupted-write recovery.
- The isolated GRUB test now runs without a host `/etc/grub.d` directory.

The [Ubuntu 26.04.1 live boot](docs/evidence/2026-12-15-qemu.md) verified the
mounted medium, one-shot return and rollback. In a [separate VM](docs/evidence/2026-12-15-full-install.md),
the upstream harness booted the ISO directly, installed Omarchy on a fresh
virtual disk and booted the installed system. See the
[support matrix](docs/SUPPORT.md) for tested layouts and exclusions.
