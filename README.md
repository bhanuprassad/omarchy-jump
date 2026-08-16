# omarchy-jump

Boot the [Omarchy](https://omarchy.org/) installer from a running Linux system **without a USB stick**.

The script downloads (or reuses) the official ISO, adds a GRUB menu entry, copies the live image into RAM (`copytoram=y`), and reboots **once** into the installer.

## This is destructive

**Omarchy's default full-disk install erases the drive you select.** The current OS, all files, and all partitions on that disk are gone. There is no undo.

This script only *boots* the installer. Nothing is wiped until you confirm a disk inside Omarchy. Dual-boot only works if you already have unallocated space. The script does not shrink your existing OS.

Do not run this on a machine you are not willing to wipe. Back up first. Turn off Secure Boot and TPM in firmware.

## One-shot boot (failure returns to this OS)

The installer is scheduled with `grub-reboot` / `grub2-reboot`. That is a **one-time next boot**. The default GRUB entry is never changed.

| What happens | Next boot |
|---|---|
| Installer fails, you power off, or you reboot without installing | Previous OS |
| You run `--rollback` | Previous OS, menu entry removed |
| You confirm a full-disk install in Omarchy | This OS is gone |

Re-running the script is safe. It overwrites the same GRUB snippet.

## Requirements

- UEFI
- More than **6 GiB RAM** (the live image is ~5.5 GiB; 8+ GiB is more comfortable)
- GRUB
- `wget` or `curl`
- Root (`sudo`)

### Supported hosts

| Family | Distros | GRUB tools |
|---|---|---|
| Debian | Ubuntu, Debian, Mint, Pop!_OS, … | `update-grub`, `grub-reboot` |
| Fedora | Fedora, RHEL, Rocky, Alma, CentOS, … | `grub2-mkconfig`, `grub2-reboot` |

Immutable ostree systems (Silverblue, Kinoite) may not keep a custom GRUB entry. Use a USB there.

## Usage

```bash
git clone https://github.com/bhanuprassad/omarchy-jump.git
cd omarchy-jump
sudo ./omarchy-jump.sh
```

Type `ERASE` at the prompt to reboot into the installer once.

```bash
# Use an ISO you already downloaded
sudo ./omarchy-jump.sh --iso /path/to/omarchy-4.0.0.iso

# Stage GRUB but do not reboot
sudo ./omarchy-jump.sh --no-reboot

# Cancel the one-shot boot and remove the menu entry
sudo ./omarchy-jump.sh --rollback

# Skip the ERASE prompt (warnings still print)
sudo ./omarchy-jump.sh -y
```

Default ISO URL: <https://iso.omarchy.org/omarchy-4.0.0.iso>

## Why copytoram?

Booting the ISO from a file on the same disk you want to install to leaves that partition mounted at `/run/archiso/img_dev`. The installer then fails with:

```text
umount -R /run/archiso
```

`copytoram=y` copies the live filesystem into RAM first so the disk can be released. That is why the script refuses to run on ≤6 GiB machines — use a USB stick instead.

## After it reboots

1. Wait for the RAM copy (a few minutes).
2. Walk through the Omarchy wizard.
3. **Full disk** wipes the selected drive.
4. Stock Omarchy has SSH off until you enable it.

Use a wired or 2.4 GHz keyboard for the disk encryption password. Bluetooth will not work at unlock.

## Rollback

From the original OS:

```bash
sudo ./omarchy-jump.sh --rollback
```

This unsets GRUB's `next_entry`, deletes `/etc/grub.d/40_omarchy`, and regenerates GRUB. The ISO is left in place.

## License

Use at your own risk. You are responsible for backups and for the disk you select in the installer.
