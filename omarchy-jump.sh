#!/usr/bin/env bash
# omarchy-jump.sh
# Boot the Omarchy installer from a running Linux system (no USB).
# Works on Ubuntu, Debian, and Fedora-family (Fedora, RHEL, Rocky, Alma).
# Requires >6 GiB RAM so the live image can copy to RAM (copytoram=y).
# Without that, installing onto the same disk the ISO lives on fails
# with: umount -R /run/archiso
#
# DESTRUCTIVE. This only boots the installer, but Omarchy's default
# full-disk option permanently erases the selected drive — this OS,
# all files, dual-boot partitions, and the recovery of this script.
# There is no undo. Back up first. Do not run this on a machine you
# are not willing to wipe.
#
# The installer is a ONE-TIME next-boot only (grub-reboot / grub2-reboot).
# The default GRUB entry is never changed. If the installer fails, you
# power off, or you reboot without installing, the next boot is this OS.
# Re-running the script is safe. Use --rollback to drop the menu entry.
#
# Usage:
#   sudo ./omarchy-jump.sh
#   sudo ./omarchy-jump.sh --iso /path/to/omarchy-4.0.0.iso
#   sudo ./omarchy-jump.sh --url https://iso.omarchy.org/omarchy-4.0.0.iso
#   sudo ./omarchy-jump.sh --no-reboot
#   sudo ./omarchy-jump.sh --rollback  # cancel one-shot + remove GRUB entry
#   sudo ./omarchy-jump.sh -y          # skip the final confirmation
#                                     # (warnings still print)
set -euo pipefail

MIN_RAM_KIB=$((6 * 1024 * 1024))   # 6 GiB
DEFAULT_URL="https://iso.omarchy.org/omarchy-4.0.0.iso"
GRUB_SCRIPT="/etc/grub.d/40_omarchy"
MENU_TITLE="Omarchy installer"
ISO_URL="$DEFAULT_URL"
ISO_PATH=""
REBOOT=1
ASSUME_YES=0
DO_ROLLBACK=0

# filled by detect_distro / detect_grub
OS_NAME=""
OS_ID=""
OS_LIKE=""
OS_FAMILY=""          # debian | fedora
GRUB_MKCONFIG=""
GRUB_REBOOT=""
GRUB_CFG=""

usage() {
  sed -n '2,26p' "$0" | sed 's/^# \?//'
  exit "${1:-0}"
}

log()  { printf '==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

print_destruction_warning() {
  cat <<'EOF' >&2

!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!
  DESTRUCTIVE ACTION
!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!

  This script reboots into the Omarchy installer.

  Omarchy's default "full disk" install WILL ERASE the drive
  you select: the current OS, all user files, and all partitions.
  That cannot be undone.

  Dual-boot only works if you already have free unallocated
  space. This script does not shrink or preserve your OS.

  Back up anything you care about before continuing.
  Disable Secure Boot and TPM in firmware first.

!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!

EOF
}
need() { command -v "$1" >/dev/null 2>&1 || die "missing command: $1"; }
have() { command -v "$1" >/dev/null 2>&1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --iso)        ISO_PATH="${2:-}"; shift 2 ;;
    --iso=*)      ISO_PATH="${1#*=}"; shift ;;
    --url)        ISO_URL="${2:-}"; shift 2 ;;
    --url=*)      ISO_URL="${1#*=}"; shift ;;
    --no-reboot)     REBOOT=0; shift ;;
    --rollback)      DO_ROLLBACK=1; shift ;;
    -y|--yes)        ASSUME_YES=1; shift ;;
    -h|--help)       usage 0 ;;
    *)               die "unknown option: $1 (try --help)" ;;
  esac
done

[[ ${EUID:-$(id -u)} -eq 0 ]] || die "run as root: sudo $0"

detect_distro() {
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    OS_NAME="${PRETTY_NAME:-${NAME:-unknown}}"
    OS_ID="${ID:-}"
    OS_LIKE="${ID_LIKE:-}"
  else
    OS_NAME="unknown"
    OS_ID=""
    OS_LIKE=""
  fi

  local blob=" $OS_ID $OS_LIKE "
  if [[ "$blob" == *" debian "* || "$blob" == *" ubuntu "* ]]; then
    OS_FAMILY=debian
  elif [[ "$blob" == *" fedora "* || "$blob" == *" rhel "* || "$blob" == *" centos "* ]]; then
    OS_FAMILY=fedora
  else
    case "$OS_ID" in
      debian|ubuntu|linuxmint|pop|elementary|raspbian|zorin|kali|mx|devuan)
        OS_FAMILY=debian ;;
      fedora|rhel|centos|rocky|almalinux|ol|nobara|bazzite|amzn)
        OS_FAMILY=fedora ;;
      *)
        OS_FAMILY="" ;;
    esac
  fi
}

# Prefer the native GRUB tools for the family; fall back to whatever exists.
detect_grub() {
  local dest=""

  if [[ "$OS_FAMILY" == fedora ]] || have grub2-mkconfig; then
    OS_FAMILY="${OS_FAMILY:-fedora}"
    have grub2-mkconfig || die "Fedora-family system but grub2-mkconfig is missing (install grub2-tools)"
    have grub2-reboot   || die "Fedora-family system but grub2-reboot is missing (install grub2-tools)"
    GRUB_MKCONFIG=grub2-mkconfig
    GRUB_REBOOT=grub2-reboot
    if [[ -L /etc/grub2-efi.cfg ]]; then
      dest="$(readlink -f /etc/grub2-efi.cfg)"
    elif [[ -L /etc/grub2.cfg ]]; then
      dest="$(readlink -f /etc/grub2.cfg)"
    elif [[ -f /boot/grub2/grub.cfg ]]; then
      dest=/boot/grub2/grub.cfg
    elif [[ -f /boot/efi/EFI/fedora/grub.cfg ]]; then
      dest=/boot/efi/EFI/fedora/grub.cfg
    elif [[ -f /boot/efi/EFI/redhat/grub.cfg ]]; then
      dest=/boot/efi/EFI/redhat/grub.cfg
    elif [[ -f /boot/efi/EFI/centos/grub.cfg ]]; then
      dest=/boot/efi/EFI/centos/grub.cfg
    else
      dest=/boot/grub2/grub.cfg
    fi
  elif have update-grub || have grub-mkconfig; then
    OS_FAMILY="${OS_FAMILY:-debian}"
    if have update-grub; then
      GRUB_MKCONFIG=update-grub
    else
      GRUB_MKCONFIG=grub-mkconfig
    fi
    have grub-reboot || die "Debian-family system but grub-reboot is missing (install grub-common)"
    GRUB_REBOOT=grub-reboot
    dest=/boot/grub/grub.cfg
  else
    die "unsupported bootloader setup.
Need GRUB on Ubuntu/Debian (update-grub, grub-reboot)
or Fedora/RHEL (grub2-mkconfig, grub2-reboot).
This looks like: ${OS_NAME:-unknown}"
  fi

  GRUB_CFG="$dest"
  [[ -d /etc/grub.d ]] || die "missing /etc/grub.d — is GRUB installed?"
}

refresh_grub() {
  if [[ "$GRUB_MKCONFIG" == update-grub ]]; then
    update-grub
  else
    mkdir -p "$(dirname "$GRUB_CFG")"
    "$GRUB_MKCONFIG" -o "$GRUB_CFG"
  fi
}

grubenv_path() {
  local f
  for f in /boot/grub/grubenv /boot/grub2/grubenv \
           /boot/efi/EFI/fedora/grubenv /boot/efi/EFI/redhat/grubenv; do
    [[ -e "$f" ]] && { printf '%s\n' "$f"; return 0; }
  done
  if [[ "$OS_FAMILY" == fedora ]]; then
    printf '%s\n' /boot/grub2/grubenv
  else
    printf '%s\n' /boot/grub/grubenv
  fi
}

grub_editenv() {
  if have grub2-editenv; then
    grub2-editenv "$@"
  elif have grub-editenv; then
    grub-editenv "$@"
  else
    die "missing grub-editenv / grub2-editenv"
  fi
}

# One-shot only: never change the saved/default entry.
clear_oneshot() {
  local env
  env="$(grubenv_path)"
  [[ -e "$env" ]] || return 0
  grub_editenv "$env" unset next_entry 2>/dev/null || true
}

rollback_omarchy() {
  log "rollback: cancel one-shot boot and remove the Omarchy GRUB entry"
  clear_oneshot
  if [[ -e "$GRUB_SCRIPT" ]]; then
    rm -f "$GRUB_SCRIPT"
    log "removed $GRUB_SCRIPT"
    refresh_grub >/dev/null
  else
    log "no $GRUB_SCRIPT — nothing to remove"
  fi
  log "default OS is unchanged. Next boot is your previous system."
  log "ISO files (if any) were left in place."
}

detect_distro
detect_grub
log "system  $OS_NAME ($OS_FAMILY)"
log "grub    $GRUB_MKCONFIG -> $GRUB_CFG"

if [[ "$DO_ROLLBACK" -eq 1 ]]; then
  rollback_omarchy
  exit 0
fi

print_destruction_warning
command -v wget >/dev/null 2>&1 || command -v curl >/dev/null 2>&1 \
  || die "need wget or curl to download the ISO"

if [[ -d /ostree || -f /run/ostree-booted ]]; then
  log "warning: ostree/Silverblue-style system. Custom GRUB entries may not persist; a USB is safer."
fi

# --- real user / home (when invoked via sudo) ---
REAL_USER="${SUDO_USER:-${USER:-root}}"
REAL_HOME="$(getent passwd "$REAL_USER" | cut -d: -f6)"
[[ -n "$REAL_HOME" && -d "$REAL_HOME" ]] || REAL_HOME="/root"

# --- RAM ---
mem_kib="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)"
mem_gib="$(awk -v k="$mem_kib" 'BEGIN { printf "%.1f", k/1024/1024 }')"
if (( mem_kib <= MIN_RAM_KIB )); then
  die "need more than 6 GiB RAM for copytoram (this machine has ${mem_gib} GiB).
Use a USB stick instead: flash the ISO with caligula, BalenaEtcher, or dd."
fi
if (( mem_kib < 8 * 1024 * 1024 )); then
  log "warning: ${mem_gib} GiB RAM is tight (live image is ~5.5 GiB). Close other apps."
fi

# --- firmware ---
[[ -d /sys/firmware/efi ]] || die "UEFI firmware required (this looks like BIOS/legacy)"
if command -v mokutil >/dev/null 2>&1; then
  sb="$(mokutil --sb-state 2>/dev/null || true)"
  if grep -qi 'enabled' <<<"$sb"; then
    log "warning: Secure Boot is enabled. Omarchy needs it (and TPM) off in firmware."
  fi
fi

# --- find or download ISO ---
if [[ -z "$ISO_PATH" ]]; then
  shopt -s nullglob
  candidates=(
    "$REAL_HOME/Downloads"/omarchy-*.iso
    "$REAL_HOME/Downloads"/omarchy.iso
    /var/tmp/omarchy.iso
  )
  shopt -u nullglob
  if [[ ${#candidates[@]} -gt 0 && -f "${candidates[-1]}" ]]; then
    ISO_PATH="${candidates[-1]}"
    log "using existing ISO: $ISO_PATH"
  else
    ISO_PATH="$REAL_HOME/Downloads/omarchy.iso"
    mkdir -p "$(dirname "$ISO_PATH")"
    log "downloading $ISO_URL -> $ISO_PATH"
    if command -v wget >/dev/null 2>&1; then
      wget -c -O "$ISO_PATH" "$ISO_URL"
    else
      curl -fL --retry 3 -C - -o "$ISO_PATH" "$ISO_URL"
    fi
    chown "$REAL_USER":"$REAL_USER" "$ISO_PATH" 2>/dev/null || true
  fi
fi

[[ -f "$ISO_PATH" ]] || die "ISO not found: $ISO_PATH"
ISO_PATH="$(readlink -f "$ISO_PATH")"

# --- filesystem GRUB will read the ISO from ---
SRC_MP="$(df --output=target "$ISO_PATH" | tail -n1)"
SRC_DEV="$(df --output=source "$ISO_PATH" | tail -n1)"
SRC_FSTYPE="$(df --output=fstype "$ISO_PATH" | tail -n1)"
SRC_UUID="$(blkid -s UUID -o value "$SRC_DEV" || true)"
[[ -n "$SRC_UUID" ]] || die "could not get UUID for $SRC_DEV"

# path of the ISO relative to that filesystem (what GRUB must use)
if [[ "$SRC_MP" == "/" ]]; then
  GRUB_ISO="$ISO_PATH"
else
  GRUB_ISO="${ISO_PATH#"$SRC_MP"}"
fi
[[ "$GRUB_ISO" == /* ]] || GRUB_ISO="/$GRUB_ISO"

case "$SRC_FSTYPE" in
  ext2|ext3|ext4) GRUB_FS_MOD="ext2" ;;
  xfs)            GRUB_FS_MOD="xfs" ;;
  btrfs)          GRUB_FS_MOD="btrfs" ;;
  vfat|fat|msdos) GRUB_FS_MOD="fat" ;;
  ntfs)           GRUB_FS_MOD="ntfs" ;;
  *)              GRUB_FS_MOD="$SRC_FSTYPE" ;;
esac

GRUB_LVM=""
if [[ "$SRC_DEV" == /dev/mapper/* || "$SRC_DEV" == /dev/dm-* ]]; then
  GRUB_LVM="    insmod lvm"
fi

# --- parse kernel / initrd / cmdline from the ISO ---
mnt="$(mktemp -d /tmp/omarchy-iso.XXXXXX)"
cleanup() { umount "$mnt" 2>/dev/null || true; rmdir "$mnt" 2>/dev/null || true; }
trap cleanup EXIT
mount -o loop,ro "$ISO_PATH" "$mnt"

grub_cfg=""
for candidate in "$mnt/boot/grub/grub.cfg" "$mnt/boot/grub/grub.conf"; do
  [[ -f "$candidate" ]] && grub_cfg="$candidate" && break
done
[[ -n "$grub_cfg" ]] || die "no grub.cfg inside ISO (not a bootable Omarchy image?)"

# first linux / initrd pair from the ISO menu
kernel_rel="$(awk '/^[[:space:]]*linux[[:space:]]/ { print $2; exit }' "$grub_cfg")"
initrd_rel="$(awk '/^[[:space:]]*initrd[[:space:]]/ { print $2; exit }' "$grub_cfg")"
kargs="$(awk '/^[[:space:]]*linux[[:space:]]/ {
  $1=""; $2=""; sub(/^[[:space:]]+/, ""); print; exit
}' "$grub_cfg")"

[[ -n "$kernel_rel" && -n "$initrd_rel" ]] || die "could not parse kernel/initrd from ISO grub.cfg"
[[ -f "$mnt/$kernel_rel" ]] || die "ISO missing kernel: $kernel_rel"
[[ -f "$mnt/$initrd_rel" ]] || die "ISO missing initrd: $initrd_rel"
umount "$mnt"
trap - EXIT
rmdir "$mnt"

# --- write GRUB snippet ---
log "ISO     $ISO_PATH"
log "GRUB    $GRUB_ISO on UUID=$SRC_UUID ($SRC_FSTYPE $SRC_DEV)"
log "kernel  $kernel_rel"
log "initrd  $initrd_rel"
log "RAM     ${mem_gib} GiB (copytoram=y)"

cat > "$GRUB_SCRIPT" <<EOF
#!/bin/sh
exec tail -n +3 \$0
menuentry "$MENU_TITLE" {
    insmod part_gpt
    insmod part_msdos
    insmod $GRUB_FS_MOD
$GRUB_LVM
    insmod loopback
    insmod iso9660
    set isofile="$GRUB_ISO"
    loopback loop \$isofile
    linux (loop)$kernel_rel img_dev=/dev/disk/by-uuid/$SRC_UUID img_loop=\$isofile earlymodules=loop copytoram=y $kargs
    initrd (loop)$initrd_rel
}
EOF
chmod +x "$GRUB_SCRIPT"

log "updating GRUB"
refresh_grub >/dev/null
if ! grep -q "menuentry \"$MENU_TITLE\"" "$GRUB_CFG" 2>/dev/null; then
  # Fedora BLS sometimes writes the real menu to a different file; search both.
  if ! grep -Rqs "menuentry \"$MENU_TITLE\"" /boot/grub /boot/grub2 /boot/efi/EFI 2>/dev/null; then
    die "GRUB config was generated but '$MENU_TITLE' is missing"
  fi
fi

print_destruction_warning
log "one-shot boot: default OS is unchanged. A failed/aborted installer reboot returns here."
log "disks on this machine (a full-disk install can wipe any of these):"
lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT,LABEL 2>/dev/null || lsblk
echo

if [[ "$REBOOT" -eq 0 ]]; then
  warn "installer is staged, but nothing has been erased yet."
  log "skipping reboot (--no-reboot). When ready:"
  echo "  sudo $GRUB_REBOOT \"$MENU_TITLE\" && sudo reboot"
  echo "To cancel and drop the GRUB entry:"
  echo "  sudo $0 --rollback"
  exit 0
fi

if [[ "$ASSUME_YES" -eq 1 ]]; then
  warn "--yes given: one-shot reboot into the installer without a prompt."
  warn "confirming the installer disk will still erase that drive."
else
  cat <<EOF
This is a ONE-TIME boot. If the installer fails or you reboot without
installing, the next boot is your current OS automatically.

Type ERASE to reboot into the installer once.
Anything else aborts. Nothing is erased until you confirm a disk
inside the Omarchy installer.

To undo this later from the current OS:
  sudo $0 --rollback

EOF
  read -r -p "Type ERASE to continue: " ans
  [[ "$ans" == ERASE ]] || {
    log "aborted. Nothing was erased. ISO and GRUB entry are in place."
    echo "  sudo $GRUB_REBOOT \"$MENU_TITLE\" && sudo reboot"
    echo "  sudo $0 --rollback"
    exit 0
  }
fi

# next_entry only — does not change the saved default
"$GRUB_REBOOT" "$MENU_TITLE"
log "next boot is the installer once; after that, default OS again"
log "rebooting"
reboot
