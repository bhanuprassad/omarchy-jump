#!/usr/bin/env bash
# Boot the official Omarchy ISO once from an existing GRUB 2 installation.
#
# This program changes GRUB, but it does not partition or format disks. The
# Omarchy installer can erase a selected disk after the reboot. Read README.md
# and make a tested backup before continuing.

set -Eeuo pipefail
IFS=$'\n\t'
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL=C
umask 022

readonly PROGRAM="${0##*/}"
readonly PROGRAM_VERSION="0.2.0"
readonly ENTRY_ID="omarchy-jump"
readonly MENU_TITLE="Omarchy installer (one time)"
readonly DEFAULT_ISO_URL="https://iso.omarchy.org/omarchy-4.6.1-x86.iso"
readonly OFFICIAL_RELEASE_FINGERPRINT="40DFB630FF42BCFFB047046CF0134EE680CAC571"
readonly MAX_ISO_BYTES=17179869184
readonly MAX_SIGNATURE_BYTES=1048576
readonly STAGING_RESERVE_BYTES=536870912
readonly STAGING_OVERHEAD_BYTES=16777216
# Streaming-mode (newer ISOs with copytoram=n) RAM checks follow the installer's
# own memory calibration terms rather than the old copy-to-RAM threshold.
readonly STREAMING_PRETOUCH_MIB=1536
readonly STREAMING_INSTALL_MIB=2048
STATE_DIR="/var/lib/omarchy-jump"
IMAGE_DIR="$STATE_DIR/images"
GRUB_SCRIPT="/etc/grub.d/40_omarchy"
readonly LEGACY_MARKER='menuentry "Omarchy installer"'
readonly MANAGED_MARKER="# Managed by omarchy-jump. DO NOT EDIT."

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
RELEASE_KEY="$SCRIPT_DIR/keys/omarchy-release.asc"
RELEASE_FINGERPRINT="$OFFICIAL_RELEASE_FINGERPRINT"

ISO_SOURCE=""
ISO_URL="$DEFAULT_ISO_URL"
SIGNATURE_SOURCE=""
SIGNATURE_URL="${DEFAULT_ISO_URL}.sig"
ISO_OPTION_SET=0
URL_OPTION_SET=0
SIGNATURE_OPTION_SET=0
SIGNATURE_URL_OPTION_SET=0
REBOOT=1
ASSUME_YES=0
DO_ROLLBACK=0
USB_DEVICE=""
USB_MODE=0
NO_REBOOT_OPTION_SET=0

OS_NAME="unknown Linux"
OS_ID=""
BOOT_MODE=""
GRUB_PREFIX=""
GRUB_MKCONFIG=""
GRUB_EDITENV=""
GRUB_PROBE=""
GRUB_SCRIPT_CHECK=""
GRUB_CONFIG=""
GRUB_ENV=""

STAGED_ISO=""
ISO_SHA256=""
ISO_MOUNT=""
KERNEL_PATH=""
INITRD_PATHS=()
ISO_KERNEL_ARGS=()
ISO_STORAGE_SOURCE=""
ROOT_IMAGE_BYTES=0
ISO_ARCH=""
ISO_ROOT_IMAGE_BYTES=0
ISO_ROOT_IMAGE_PATH=""
ISO_AIROOTFS_PATH=""
ISO_AIROOTFS_SHA512_PATH=""
ISO_ROOT_CHECKSUM_PATH=""
ISO_BOOT_MODE=""
ISO_COPYTORAM=""
ISO_INITRAMFS_OPTIONS=""
ISO_KERNEL_BRANCHES=()
ISO_LIVE_KERNEL=""
ISO_T2_KERNEL=""
ISO_DEFAULT_KERNEL_PATH=""
ISO_DEFAULT_INITRD_PATHS=()
ISO_T2_KERNEL_PATH=""
ISO_T2_INITRD_PATHS=()
ISO_HAS_T2_BRANCH=0
ISO_RELEASE_NAME=""
GRUB_FS_MODULE=""
GRUB_PARTMAP_MODULE=""
GRUB_FS_UUID=""
GRUB_ISO_PATH=""
INITRAMFS_ISO_PATH=""
INITRAMFS_IMG_FLAGS=""

TEMP_PATHS=()
MANIFEST_TRANSACTION_ACTIVE=0
PREVIOUS_MANIFEST_BACKUP=""
PREVIOUS_MANIFEST_EXISTED=0
USB_WRITE_STARTED=0
USB_WRITE_COMPLETE=0
USB_PARTIAL_MARKER_PATH=""
USB_PARTIAL_MARKER_PRESENT=0
USB_PARTIAL_MARKER_IDENTITY=""
USB_PARTIAL_MARKER_ISO_SHA256=""
USB_PARTIAL_MARKER_ISO_BYTES=""
USB_PARTIAL_MARKER_PREFIX_SHA256=""
USB_OWNED_PARTIAL_RECOVERY=0
VERIFIED_USB_DEVICE=""
ACTIVE_BOOT_DISK=""
ACTIVE_ESP_PARTITION=""
ACTIVE_LOADER_RELATIVE=""
ACTIVE_UEFI_ENTRY=""
ONESHOT_ARMED=0
REBOOT_ACCEPTED=0
PENDING_TRANSACTION_SIGNAL=0
STAGING_RESERVE_FILE=""
GRUB_ENV_CONTROL_STATE_SAFE=0

log() {
  printf '==> %s\n' "$*"
}

warn() {
  printf 'WARNING: %s\n' "$*" >&2
}

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<EOF
Usage:
  sudo ./$PROGRAM [OPTIONS]
  sudo ./$PROGRAM --rollback

Boot the signed official Omarchy ISO once from an active GRUB 2 host.

Options:
  --iso PATH             Use a local ISO (requires PATH.sig or --signature)
  --signature PATH       Detached signature for --iso
  --url HTTPS_URL        Download an official ISO
  --signature-url URL    Detached signature URL (defaults to ISO_URL.sig)
  --usb DEVICE           Write verified ISO to this whole removable USB disk
  --no-reboot            Verify and stage the entry without arming or rebooting
  --rollback             Cancel this program's one-shot and remove its entry
  -y, --yes              Skip the final ERASE prompt
  -h, --help             Show this help
  --version              Show the program version

The Omarchy installer can permanently erase a selected disk. This launcher
does not resize partitions and does not make dual boot safe automatically.
EOF
}

print_destruction_warning() {
  if ((USB_MODE == 1)); then
    cat <<'EOF' >&2

!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!
  DESTRUCTIVE USB WRITE AND INSTALLER AHEAD
!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!

  This launcher will raw-write the explicitly selected empty USB disk
  after a separate device-specific WIPE confirmation. That write has
  no rollback. It will not select or erase an internal disk itself.

  After booting the USB, the Omarchy installer can permanently erase
  whichever installation disk you select. Back up first and verify
  the backup before continuing.

!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!

EOF
    return 0
  fi

  cat <<'EOF' >&2

!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!
  DESTRUCTIVE INSTALLER AHEAD
!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!

  This launcher only stages a one-time boot. It does not erase data.

  Inside the Omarchy installer, a full-disk install permanently erases
  the selected drive: its operating systems, files, and partitions.
  Back up first and verify the backup before continuing.

  A free-space install requires UEFI and existing unallocated space.
  This launcher never shrinks or protects your current partitions.

!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!

EOF
}

need() {
  command -v "$1" >/dev/null 2>&1 || die "missing required command: $1"
}

have() {
  command -v "$1" >/dev/null 2>&1
}

require_option_value() {
  local option="$1"
  local value="${2-}"

  [[ -n "$value" && "$value" != -* ]] || die "$option requires a value"
}

parse_options() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --iso)
        require_option_value "$1" "${2-}"
        ISO_SOURCE="$2"
        ISO_OPTION_SET=1
        shift 2
        ;;
      --iso=*)
        ISO_SOURCE="${1#*=}"
        [[ -n "$ISO_SOURCE" ]] || die "--iso requires a value"
        ISO_OPTION_SET=1
        shift
        ;;
      --signature)
        require_option_value "$1" "${2-}"
        SIGNATURE_SOURCE="$2"
        SIGNATURE_OPTION_SET=1
        shift 2
        ;;
      --signature=*)
        SIGNATURE_SOURCE="${1#*=}"
        [[ -n "$SIGNATURE_SOURCE" ]] || die "--signature requires a value"
        SIGNATURE_OPTION_SET=1
        shift
        ;;
      --url)
        require_option_value "$1" "${2-}"
        ISO_URL="$2"
        if ((SIGNATURE_URL_OPTION_SET == 0)); then
          SIGNATURE_URL="${2}.sig"
        fi
        URL_OPTION_SET=1
        shift 2
        ;;
      --url=*)
        ISO_URL="${1#*=}"
        [[ -n "$ISO_URL" ]] || die "--url requires a value"
        if ((SIGNATURE_URL_OPTION_SET == 0)); then
          SIGNATURE_URL="${ISO_URL}.sig"
        fi
        URL_OPTION_SET=1
        shift
        ;;
      --signature-url)
        require_option_value "$1" "${2-}"
        SIGNATURE_URL="$2"
        SIGNATURE_URL_OPTION_SET=1
        shift 2
        ;;
      --signature-url=*)
        SIGNATURE_URL="${1#*=}"
        [[ -n "$SIGNATURE_URL" ]] || die "--signature-url requires a value"
        SIGNATURE_URL_OPTION_SET=1
        shift
        ;;
      --usb)
        require_option_value "$1" "${2-}"
        USB_DEVICE="$2"
        USB_MODE=1
        shift 2
        ;;
      --usb=*)
        USB_DEVICE="${1#*=}"
        [[ -n "$USB_DEVICE" ]] || die "--usb requires a value"
        USB_MODE=1
        shift
        ;;
      --no-reboot)
        REBOOT=0
        NO_REBOOT_OPTION_SET=1
        shift
        ;;
      --rollback)
        DO_ROLLBACK=1
        shift
        ;;
      -y | --yes)
        ASSUME_YES=1
        shift
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      --version)
        printf '%s %s\n' "$PROGRAM" "$PROGRAM_VERSION"
        exit 0
        ;;
      *)
        die "unknown option: $1 (try --help)"
        ;;
    esac
  done

  ((ISO_OPTION_SET + URL_OPTION_SET <= 1)) || die "use either --iso or --url, not both"
  ((SIGNATURE_OPTION_SET == 0 || ISO_OPTION_SET == 1)) || die "--signature requires --iso"
  ((SIGNATURE_URL_OPTION_SET == 0 || ISO_OPTION_SET == 0)) || die "--signature-url cannot be used with --iso"
  ((USB_MODE == 0 || NO_REBOOT_OPTION_SET == 0)) || die "--no-reboot is not meaningful with --usb"
  if ((USB_MODE == 1 && ASSUME_YES == 1)); then
    die "--yes cannot bypass the production USB erase confirmation"
  fi

  if ((DO_ROLLBACK == 1)); then
    ((ISO_OPTION_SET + URL_OPTION_SET + SIGNATURE_OPTION_SET + SIGNATURE_URL_OPTION_SET + USB_MODE == 0)) ||
      die "--rollback cannot be combined with ISO options"
    ((REBOOT == 1 && ASSUME_YES == 0)) || die "--rollback cannot be combined with reboot options"
  fi
}

cleanup() {
  local exit_status=$?
  local current=""
  local environment_output=""
  local environment_status=0
  local unset_status=0
  local sync_status=0
  local path

  trap - EXIT HUP INT TERM
  set +e

  if ((ONESHOT_ARMED == 1 && REBOOT_ACCEPTED == 0)); then
    if [[ -z "$GRUB_EDITENV" || -z "$GRUB_ENV" || ! -f "$GRUB_ENV" ]]; then
      warn "URGENT: the armed Omarchy one-shot could not be inspected because its GRUB tool or environment disappeared; select the normal OS manually at the next boot"
    else
      environment_output="$("$GRUB_EDITENV" "$GRUB_ENV" list 2>/dev/null)"
      environment_status=$?
      if ((environment_status != 0)); then
        warn "URGENT: could not inspect the possibly armed Omarchy one-shot; select the normal OS manually at the next boot"
      else
        current="$(awk -F= '$1 == "next_entry" { sub(/^[^=]*=/, ""); print; exit }' <<<"$environment_output")"
        if [[ "$current" == "$ENTRY_ID" ]]; then
          "$GRUB_EDITENV" "$GRUB_ENV" unset next_entry >/dev/null 2>&1
          unset_status=$?
          if ((unset_status == 0)); then
            sync -f "$GRUB_ENV" >/dev/null 2>&1
            sync_status=$?
          fi
          environment_output="$("$GRUB_EDITENV" "$GRUB_ENV" list 2>/dev/null)"
          environment_status=$?
          if ((unset_status == 0 && sync_status == 0 && environment_status == 0)); then
            current="$(awk -F= '$1 == "next_entry" { sub(/^[^=]*=/, ""); print; exit }' <<<"$environment_output")"
          fi
          if ((unset_status == 0 && sync_status == 0 && environment_status == 0)) && [[ -z "$current" ]]; then
            ONESHOT_ARMED=0
            warn "cancelled the armed Omarchy one-shot because the launcher exited before reboot was accepted"
          else
            warn "URGENT: could not cancel the armed Omarchy one-shot; select the normal OS manually at the next boot"
          fi
        fi
      fi
    fi
  fi

  if ((MANIFEST_TRANSACTION_ACTIVE == 1)); then
    if restore_manifest_after_failure; then
      warn "restored the previous rollback manifest because the GRUB transaction did not complete"
    else
      warn "URGENT: the GRUB transaction did not complete and the previous rollback manifest could not be restored"
    fi
  fi

  if ((USB_WRITE_STARTED == 1 && USB_WRITE_COMPLETE == 0)); then
    warn "the USB write did not complete; the selected USB may be partially overwritten. Rerunning the same --usb command may restart this write if the device still passes recovery checks (${USB_PARTIAL_MARKER_PATH:-marker unavailable}); otherwise reflash it before use"
  fi

  if [[ -n "$ISO_MOUNT" ]] && mountpoint -q -- "$ISO_MOUNT" 2>/dev/null; then
    umount -- "$ISO_MOUNT" 2>/dev/null || warn "could not unmount temporary ISO mount: $ISO_MOUNT"
  fi

  if [[ -n "$ISO_MOUNT" && -d "$ISO_MOUNT" ]]; then
    rmdir -- "$ISO_MOUNT" 2>/dev/null || true
  fi

  for path in "${TEMP_PATHS[@]}"; do
    if [[ -f "$path" || -L "$path" ]]; then
      rm -f -- "$path"
    elif [[ -d "$path" ]]; then
      case "$path" in
        "$STATE_DIR"/gnupg.* | /tmp/omarchy-jump-key.*)
          rm -rf --one-file-system -- "$path"
          ;;
        *)
          rmdir -- "$path" 2>/dev/null || true
          ;;
      esac
    fi
  done

  return "$exit_status"
}

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

detect_os() {
  if [[ -r /etc/os-release ]]; then
    # os-release is a root-owned operating-system contract.
    # shellcheck disable=SC1091
    . /etc/os-release
    OS_NAME="${PRETTY_NAME:-${NAME:-unknown Linux}}"
    OS_ID="${ID:-}"
  fi
}

package_hint() {
  case "$OS_ID" in
    ubuntu | debian | linuxmint | elementary | zorin)
      printf '%s' "apt install curl gnupg grub-common efibootmgr util-linux"
      ;;
    fedora | rhel | rocky | almalinux | centos)
      printf '%s' "dnf install curl gnupg2 grub2-tools-extra efibootmgr util-linux"
      ;;
    arch | endeavouros | manjaro)
      printf '%s' "pacman -S curl gnupg grub efibootmgr util-linux"
      ;;
    *)
      printf '%s' "install curl, GnuPG, efibootmgr, util-linux, and the complete GRUB 2 tools"
      ;;
  esac
}

prepare_state_dir() {
  local lock_file="$STATE_DIR/lock"

  ensure_secure_directory "$STATE_DIR"
  ensure_secure_directory "$IMAGE_DIR"

  if [[ -e "$lock_file" || -L "$lock_file" ]]; then
    [[ -f "$lock_file" && ! -L "$lock_file" ]] || die "$lock_file must be a regular non-symlink file"
    [[ "$(stat -c '%u:%a' -- "$lock_file")" == "0:600" ]] || die "$lock_file must be root-owned mode 0600"
  else
    install -o root -g root -m 0600 -- /dev/null "$lock_file"
  fi

  exec {LOCK_FD}>"$lock_file"
  flock -n "$LOCK_FD" || die "another omarchy-jump process is running"
  cleanup_stale_state_dirs "$STATE_DIR" "$IMAGE_DIR"
  # shellcheck disable=SC2119 # Production uses the fixed candidate list; tests may pass directories.
  cleanup_stale_grub_temps
}

remove_root_owned_stale_file() {
  local path="$1"
  local expected_uid="$2"
  local basename=""
  local owner=""

  [[ -e "$path" && ! -L "$path" && -f "$path" ]] || return 1
  basename="${path##*/}"
  [[ "$basename" =~ \.[A-Za-z0-9]{6}(\.cfg)?$ ]] || return 1
  owner="$(stat -c '%u' -- "$path" 2>/dev/null)" || return 1
  [[ "$owner" == "$expected_uid" ]] || return 1
  rm -f -- "$path"
}

cleanup_stale_state_dirs() {
  local state_dir="$1"
  local image_dir="$2"
  local expected_uid=""
  local path=""
  local owner=""
  local staging_paths=()
  local state_paths=()
  local changed=0

  expected_uid="${EUID:-$(id -u)}"
  shopt -s nullglob
  staging_paths=(
    "$image_dir"/.local-iso.??????
    "$image_dir"/.local-sig.??????
    "$image_dir"/.download-iso.??????
    "$image_dir"/.download-sig.??????
    "$image_dir"/.emergency-reserve.??????
  )
  state_paths=(
    "$state_dir"/gnupg.??????
    "$state_dir"/gpg-status.??????
    "$state_dir"/iso-mount.??????
    "$state_dir"/previous-grub-script.??????
    "$state_dir"/previous-manifest.??????
    "$state_dir"/rollback-script.??????
    "$state_dir"/menuentry.??????.cfg
    "$state_dir"/grub-refresh.??????
    "$state_dir"/manifest.??????
    "$state_dir"/usb-partial.??????
  )
  shopt -u nullglob

  for path in "${staging_paths[@]}" "${state_paths[@]}"; do
    [[ -e "$path" && ! -L "$path" ]] || continue
    owner="$(stat -c '%u' -- "$path" 2>/dev/null)" || continue
    [[ "$owner" == "$expected_uid" ]] || continue
    case "$path" in
      "$image_dir"/.* | "$state_dir"/gpg-status.* | "$state_dir"/previous-grub-script.* | \
        "$state_dir"/previous-manifest.* | "$state_dir"/rollback-script.* | \
        "$state_dir"/menuentry.*.cfg | "$state_dir"/grub-refresh.* | \
        "$state_dir"/manifest.* | "$state_dir"/usb-partial.*)
        if remove_root_owned_stale_file "$path" "$expected_uid"; then
          changed=1
        fi
        ;;
      "$state_dir"/gnupg.*)
        if [[ -d "$path" ]] && rm -rf --one-file-system -- "$path"; then
          changed=1
        fi
        ;;
      "$state_dir"/iso-mount.*)
        if [[ -d "$path" ]]; then
          if mountpoint -q -- "$path" 2>/dev/null; then
            umount -- "$path" 2>/dev/null || continue
          fi
          if rmdir -- "$path" 2>/dev/null; then
            changed=1
          fi
        fi
        ;;
    esac
  done

  if ((changed == 1)); then
    sync -f "$image_dir" 2>/dev/null || true
    sync -f "$state_dir" 2>/dev/null || true
    warn "cleaned stale private temporary artifacts from a previous interrupted run"
  fi
}

# shellcheck disable=SC2120 # Optional candidate directories are supplied only by unit tests.
cleanup_stale_grub_temps() {
  local directory=""
  local path=""
  local expected_uid=""
  local total_changed=0
  local directory_changed=0
  local candidate_dirs=()
  local candidates=()

  if (($# > 0)); then
    candidate_dirs=("$@")
  else
    candidate_dirs=(/etc/grub.d /boot/grub /boot/grub2)
  fi
  expected_uid="${EUID:-$(id -u)}"
  for directory in "${candidate_dirs[@]}"; do
    [[ -d "$directory" && ! -L "$directory" ]] || continue
    root_controls_path "$directory" || continue
    directory_changed=0
    shopt -s nullglob
    candidates=(
      "$directory"/.40_omarchy.??????
      "$directory"/.40_omarchy.restore.??????
      "$directory"/.grub.cfg.??????
      "$directory"/.grub.cfg.backup.??????
    )
    shopt -u nullglob
    for path in "${candidates[@]}"; do
      if remove_root_owned_stale_file "$path" "$expected_uid"; then
        directory_changed=1
        total_changed=1
      fi
    done
    if ((directory_changed == 1)); then
      sync -f "$directory" 2>/dev/null || true
    fi
  done
  if ((total_changed == 1)); then
    warn "cleaned stale private GRUB temporary files from a previous interrupted run"
  fi
}

ensure_secure_directory() {
  local directory="$1"

  if [[ -e "$directory" || -L "$directory" ]]; then
    [[ -d "$directory" && ! -L "$directory" ]] || die "$directory must be a real directory, not a symlink"
    [[ "$(stat -c '%u:%a' -- "$directory")" == "0:700" ]] || die "$directory must be root-owned mode 0700"
  else
    install -d -o root -g root -m 0700 -- "$directory"
  fi
}

root_controls_path() {
  local path="$1"
  local owner=""
  local mode=""

  [[ -e "$path" && ! -L "$path" ]] || return 1
  IFS=' ' read -r owner mode < <(stat -c '%u %a' -- "$path") || return 1
  [[ "$owner" == 0 && "$mode" =~ ^[0-7]{3,4}$ ]] || return 1
  (((8#$mode & 022) == 0))
}

require_root_controlled_file() {
  local path="$1"
  local description="$2"

  [[ -f "$path" && ! -L "$path" ]] || die "$description must be a regular non-symlink file: $path"
  root_controls_path "$path" || die "$description must be root-owned and not group/other-writable: $path"
}

require_root_controlled_directory() {
  local path="$1"
  local description="$2"

  [[ -d "$path" && ! -L "$path" ]] || die "$description must be a real directory: $path"
  root_controls_path "$path" || die "$description must be root-owned and not group/other-writable: $path"
}

all_commands_exist() {
  local command_name

  for command_name in "$@"; do
    have "$command_name" || return 1
  done
}

detect_grub_tools() {
  if all_commands_exist grub-mkconfig grub-editenv grub-probe grub-script-check; then
    GRUB_PREFIX="grub"
  elif all_commands_exist grub2-mkconfig grub2-editenv grub2-probe grub2-script-check; then
    GRUB_PREFIX="grub2"
  else
    die "a coherent GRUB 2 tool bundle was not found. Try: $(package_hint)"
  fi

  GRUB_MKCONFIG="${GRUB_PREFIX}-mkconfig"
  GRUB_EDITENV="${GRUB_PREFIX}-editenv"
  GRUB_PROBE="${GRUB_PREFIX}-probe"
  GRUB_SCRIPT_CHECK="${GRUB_PREFIX}-script-check"
}

require_grub_tool_bundle() {
  local prefix="$1"

  [[ "$prefix" == "grub" || "$prefix" == "grub2" ]] || die "internal error: invalid GRUB tool prefix"
  all_commands_exist "${prefix}-mkconfig" "${prefix}-editenv" "${prefix}-probe" "${prefix}-script-check" ||
    die "the complete recorded GRUB 2 tool bundle is unavailable. Try: $(package_hint)"

  GRUB_PREFIX="$prefix"
  GRUB_MKCONFIG="${prefix}-mkconfig"
  GRUB_EDITENV="${prefix}-editenv"
  GRUB_PROBE="${prefix}-probe"
  GRUB_SCRIPT_CHECK="${prefix}-script-check"
}

resolve_grub_config() {
  local config_alias=""
  local resolved=""

  if [[ "$GRUB_PREFIX" == "grub" ]]; then
    [[ -f /boot/grub/grub.cfg && ! -L /boot/grub/grub.cfg ]] ||
      die "expected active GRUB config /boot/grub/grub.cfg must be a regular non-symlink file"
    GRUB_CONFIG="/boot/grub/grub.cfg"
  else
    if [[ "$BOOT_MODE" == "UEFI" && -L /etc/grub2-efi.cfg ]]; then
      config_alias="/etc/grub2-efi.cfg"
    elif [[ "$BOOT_MODE" == "BIOS" && -L /etc/grub2.cfg ]]; then
      config_alias="/etc/grub2.cfg"
    elif [[ -f /boot/grub2/grub.cfg ]]; then
      config_alias="/boot/grub2/grub.cfg"
    else
      die "could not resolve an existing canonical GRUB config; refusing to guess"
    fi

    resolved="$(readlink -f -- "$config_alias")"
    [[ -n "$resolved" && -f "$resolved" ]] || die "GRUB config target is missing: $config_alias"
    case "$resolved" in
      /boot/grub2/grub.cfg)
        GRUB_CONFIG="$resolved"
        ;;
      /boot/efi/EFI/* | /efi/EFI/*)
        die "refusing to overwrite EFI vendor stub: $resolved"
        ;;
      *)
        die "unrecognized GRUB config target: $resolved"
        ;;
    esac
  fi

  GRUB_ENV="$(dirname -- "$GRUB_CONFIG")/grubenv"
  require_root_controlled_file "$GRUB_CONFIG" "active GRUB config"
  require_root_controlled_file "$GRUB_ENV" "GRUB environment block"
  require_root_controlled_directory "$(dirname -- "$GRUB_CONFIG")" "GRUB config directory"
  require_root_controlled_directory /etc/grub.d "GRUB generator directory"
}

reconcile_secure_boot_states() {
  local mok_state="$1"
  local firmware_state="$2"
  local setup_mode="$3"

  if [[ "$setup_mode" == "enabled" && ("$mok_state" == "enabled" || "$firmware_state" == "enabled") ]]; then
    printf 'unknown\n'
    return 0
  fi
  if [[ "$setup_mode" == "enabled" && "$firmware_state" == "unknown" ]]; then
    firmware_state="disabled"
  fi
  if [[ "$mok_state" != "unknown" && "$firmware_state" != "unknown" && "$mok_state" != "$firmware_state" ]]; then
    printf 'unknown\n'
  elif [[ "$mok_state" == "enabled" || "$firmware_state" == "enabled" ]]; then
    printf 'enabled\n'
  elif [[ "$mok_state" == "disabled" || "$firmware_state" == "disabled" ]]; then
    printf 'disabled\n'
  else
    printf 'unknown\n'
  fi
}

secure_boot_state() {
  local mok_state="unknown"
  local firmware_state="unknown"
  local setup_mode="unknown"
  local state=""
  local variable=""
  local setup_variable=""
  local value=""

  if [[ "$BOOT_MODE" != "UEFI" ]]; then
    printf 'disabled\n'
    return 0
  fi

  if have mokutil; then
    if state="$(mokutil --sb-state 2>/dev/null)"; then
      case "$state" in
        *"SecureBoot enabled"* | *"Secure Boot enabled"*)
          mok_state="enabled"
          ;;
        *"SecureBoot disabled"* | *"Secure Boot disabled"*)
          mok_state="disabled"
          ;;
      esac
    fi
  fi

  variable="/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
  if [[ -r "$variable" ]]; then
    value="$(od -An -t u1 -j 4 -N 1 -- "$variable" 2>/dev/null | tr -d '[:space:]')" || {
      printf 'unknown\n'
      return 0
    }
    case "$value" in
      1) firmware_state="enabled" ;;
      0) firmware_state="disabled" ;;
    esac
  fi
  setup_variable="/sys/firmware/efi/efivars/SetupMode-8be4df61-93ca-11d2-aa0d-00e098032b8c"
  if [[ -r "$setup_variable" ]]; then
    value="$(od -An -t u1 -j 4 -N 1 -- "$setup_variable" 2>/dev/null | tr -d '[:space:]')" || {
      printf 'unknown\n'
      return 0
    }
    [[ "$value" != 1 ]] || setup_mode="enabled"
  fi
  reconcile_secure_boot_states "$mok_state" "$firmware_state" "$setup_mode"
}

verify_real_host_context() {
  local probe_status=0
  local root_source=""
  local root_device=""
  local init_root_identity=""
  local self_root_identity=""
  local init_mount_namespace=""
  local self_mount_namespace=""

  [[ ! -e /.dockerenv && ! -e /run/.containerenv ]] ||
    die "containers are unsupported; run the launcher from the installed host OS"
  need systemd-detect-virt

  if systemd-detect-virt --quiet --container; then
    die "containers are unsupported; run the launcher from the installed host OS"
  else
    probe_status=$?
    ((probe_status == 1)) || die "container detection failed closed (systemd-detect-virt status $probe_status)"
  fi
  if systemd-detect-virt --quiet --chroot; then
    die "chroots are unsupported; run the launcher from the installed host OS"
  else
    probe_status=$?
    ((probe_status == 1)) || die "chroot detection failed closed (systemd-detect-virt status $probe_status)"
  fi
  if systemd-detect-virt --quiet --private-users; then
    die "user namespaces are unsupported; run the launcher from the installed host OS"
  else
    probe_status=$?
    ((probe_status == 1)) || die "user-namespace detection failed closed (systemd-detect-virt status $probe_status)"
  fi

  init_mount_namespace="$(readlink -- /proc/1/ns/mnt)" || die "could not read PID 1 mount namespace"
  self_mount_namespace="$(readlink -- /proc/self/ns/mnt)" || die "could not read launcher mount namespace"
  [[ -n "$init_mount_namespace" && "$self_mount_namespace" == "$init_mount_namespace" ]] ||
    die "the launcher is not in PID 1's mount namespace; refusing host boot or raw-disk changes"

  init_root_identity="$(stat -Lc '%d:%i' -- /proc/1/root)" || die "could not identify PID 1 root"
  self_root_identity="$(stat -Lc '%d:%i' -- /)" || die "could not identify launcher root"
  [[ -n "$init_root_identity" && "$self_root_identity" == "$init_root_identity" ]] ||
    die "the launcher root differs from PID 1's root; chroot execution is unsupported"

  root_source="$(findmnt -n -o SOURCE --target /)" || die "could not resolve the host root filesystem"
  root_source="${root_source%%\[*}"
  root_device="$(readlink -f -- "$root_source")" || die "could not resolve the host root device: $root_source"
  [[ -b "$root_device" ]] ||
    die "the host root is not backed by a visible block device ($root_source); refusing boot or raw-disk changes"
}

read_active_uefi_entry() {
  local firmware_output=""
  local current=""

  [[ "$BOOT_MODE" == "UEFI" ]] || die "internal error: active UEFI entry requested outside UEFI mode"
  [[ -z "$ACTIVE_UEFI_ENTRY" ]] || return 0
  need efibootmgr
  firmware_output="$(efibootmgr -v 2>/dev/null)" || die "could not read the active UEFI boot entry"
  current="$(awk '/^BootCurrent:/ { print $2; exit }' <<<"$firmware_output")"
  [[ "$current" =~ ^[[:xdigit:]]{4}$ ]] || die "UEFI BootCurrent is unavailable; refusing to guess the active bootloader"
  ACTIVE_UEFI_ENTRY="$(awk -v current="$current" '$1 ~ ("^Boot" current "[*]?") { print; exit }' <<<"$firmware_output")"
  [[ -n "$ACTIVE_UEFI_ENTRY" ]] || die "could not resolve UEFI BootCurrent=$current"
}

resolve_active_uefi_boot_disk() {
  local entry_lower=""
  local hd_component=""
  local partition_number=""
  local partition_scheme=""
  local partuuid=""
  local parttype=""
  local loader_path=""
  local loader_component=""
  local matches_output=""
  local matches=()
  local partition=""
  local ancestors_output=""
  local ancestor_name=""
  local ancestor_type=""
  local disks=()

  read_active_uefi_entry
  entry_lower="${ACTIVE_UEFI_ENTRY,,}"
  [[ "$entry_lower" == *"hd("* ]] || die "active UEFI entry has no hard-drive device path; USB target safety cannot be proven"
  hd_component="${entry_lower#*hd(}"
  hd_component="${hd_component%%)*}"
  IFS=',' read -r partition_number partition_scheme partuuid _ <<<"$hd_component"
  [[ "$partition_number" =~ ^[0-9]+$ && "$partition_scheme" == "gpt" ]] ||
    die "active UEFI entry is not backed by an identifiable GPT partition; USB target safety cannot be proven"
  [[ "$partuuid" =~ ^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$ ]] ||
    die "active UEFI entry contains an invalid GPT partition identifier"

  need blkid
  matches_output="$(blkid -t "PARTUUID=$partuuid" -o device 2>/dev/null)" ||
    die "could not map the active UEFI GPT partition $partuuid to a block device"
  mapfile -t matches <<<"$matches_output"
  ((${#matches[@]} == 1)) || die "active UEFI GPT partition $partuuid is not unique"
  partition="$(readlink -f -- "${matches[0]}")" || die "could not resolve active UEFI partition ${matches[0]}"
  [[ -b "$partition" ]] || die "active UEFI partition is not a block device: $partition"
  parttype="$(lsblk -dn -o PARTTYPE -- "$partition" 2>/dev/null)" || die "could not identify the active UEFI partition type"
  [[ "${parttype,,}" == "c12a7328-f81f-11d2-ba4b-00a0c93ec93b" ]] ||
    die "active UEFI loader is not on an EFI System Partition"

  loader_component="${entry_lower#*hd(}"
  loader_component="${loader_component#*)/}"
  [[ "$loader_component" != "$entry_lower" ]] ||
    die "active UEFI entry does not expose a loader component after its hard-drive node"
  if [[ "$loader_component" == file\(*\) ]]; then
    loader_path="${loader_component#file(}"
    loader_path="${loader_path%)}"
  elif [[ "$loader_component" == \\efi\\* ]]; then
    # Newer efibootmgr versions render a MEDIA_FILEPATH_DP node directly as
    # HD(...)/\EFI\vendor\loader.efi instead of HD(...)/File(...).
    loader_path="$loader_component"
  else
    die "active UEFI entry has an intervening or unsupported loader device-path node: $ACTIVE_UEFI_ENTRY"
  fi
  loader_path="${loader_path//\\//}"
  [[ "$loader_path" =~ ^/efi/[a-z0-9._+-]+/[a-z0-9._+-]+$ && "$loader_path" != *".."* ]] ||
    die "active UEFI loader path is unsafe or unsupported: $loader_path"

  ancestors_output="$(lsblk -srpno NAME,TYPE -- "$partition" 2>/dev/null)" ||
    die "could not resolve the disk containing the active UEFI partition"
  while IFS=' ' read -r ancestor_name ancestor_type; do
    [[ -n "$ancestor_name" ]] || continue
    if [[ "$ancestor_type" == "disk" ]]; then
      ancestor_name="$(readlink -f -- "$ancestor_name")" || die "could not resolve active UEFI disk $ancestor_name"
      disks+=("$ancestor_name")
    fi
  done <<<"$ancestors_output"
  ((${#disks[@]} == 1)) || die "active UEFI partition does not resolve to exactly one whole disk"
  ACTIVE_ESP_PARTITION="$partition"
  ACTIVE_BOOT_DISK="${disks[0]}"
  ACTIVE_LOADER_RELATIVE="$loader_path"
}

verify_active_uefi_grub() {
  local loader_basename=""

  [[ "$BOOT_MODE" == "UEFI" ]] || return 0
  [[ -n "$ACTIVE_ESP_PARTITION" && -n "$ACTIVE_LOADER_RELATIVE" ]] ||
    die "active UEFI partition and loader were not resolved"
  loader_basename="${ACTIVE_LOADER_RELATIVE##*/}"
  case "$loader_basename" in
    shim.efi | shimx64.efi | grubx64.efi) ;;
    *)
      die "active UEFI executable is not an allowlisted GRUB/shim loader: ${loader_basename:-unknown}"
      ;;
  esac
}

binary_identifies_grub_second_stage() {
  local loader="$1"

  grep -aFiq -- 'grubx64.efi' "$loader" ||
    grep -aPiq -- 'g\x00r\x00u\x00b\x00x\x006\x004\x00\.\x00e\x00f\x00i\x00' "$loader"
}

verify_vendor_grub_stub() {
  local vendor_stub="$1"
  local config_uuid="$2"
  local expected_prefix_path="$3"
  local line=""
  local normalized=""
  local commands=()
  local words=()
  local word=""
  # shellcheck disable=SC2016 # $ is a literal GRUB-variable marker in this regex.
  local prefix_regex='^[[:space:]]*set[[:space:]]+prefix=\(\$([A-Za-z_][A-Za-z0-9_]*)\)(/[A-Za-z0-9._+/@-]*)[[:space:]]*$'
  local prefix_variable=""
  local prefix_path=""
  local search_variable=""
  local search_uuid=""
  local option_no_floppy_count=0
  local option_root_dev_only_count=0
  local option_set_count=0
  local option_uuid_count=0
  local configfile_index=2
  local expected_direct_config=""
  local expected_direct_config_braced=""

  while IFS= read -r line; do
    line="${line//$'\r'/}"
    [[ "$line" != *'#'* ]] || {
      [[ "$line" =~ ^[[:space:]]*# ]] && continue
      die "vendor GRUB stub contains an inline comment in its boot chain"
    }
    [[ "$line" =~ ^[[:space:]]*$ ]] && continue
    commands+=("$line")
  done <"$vendor_stub"
  ((${#commands[@]} == 3 || ${#commands[@]} == 4)) ||
    die "vendor GRUB stub must contain the audited search, prefix, optional export, and configfile commands"

  IFS=$' \t' read -r -a words <<<"${commands[0]}"
  ((${#words[@]} >= 3)) || die "vendor GRUB stub has an incomplete filesystem search"
  case "${words[0]}" in
    search.fs_uuid)
      search_uuid="${words[1]}"
      search_variable="${words[2]}"
      [[ "$search_variable" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "vendor GRUB stub uses an unsafe search variable"
      for word in "${words[@]:3}"; do
        [[ "$word" =~ ^[A-Za-z0-9_,.+-]+$ ]] ||
          die "vendor GRUB stub contains an unsafe filesystem-search hint: $word"
      done
      ;;
    search)
      search_uuid=""
      search_variable=""
      for word in "${words[@]:1}"; do
        case "$word" in
          --no-floppy) option_no_floppy_count=$((option_no_floppy_count + 1)) ;;
          --root-dev-only) option_root_dev_only_count=$((option_root_dev_only_count + 1)) ;;
          --fs-uuid) option_uuid_count=$((option_uuid_count + 1)) ;;
          --set=*)
            option_set_count=$((option_set_count + 1))
            search_variable="${word#--set=}"
            ;;
          --*) die "vendor GRUB stub uses an unsupported search option: $word" ;;
          *)
            [[ -z "$search_uuid" ]] || die "vendor GRUB stub search has an ambiguous operand"
            search_uuid="$word"
            ;;
        esac
      done
      ((option_no_floppy_count <= 1 && option_root_dev_only_count <= 1)) ||
        die "vendor GRUB stub repeats an optional filesystem-search constraint"
      ((option_uuid_count == 1 && option_set_count == 1)) ||
        die "vendor GRUB stub search must use exactly one --fs-uuid and --set option"
      [[ "$search_variable" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "vendor GRUB stub uses an unsafe search variable"
      ;;
    *) die "vendor GRUB stub does not begin with a filesystem-UUID search" ;;
  esac
  [[ "${search_uuid,,}" == "${config_uuid,,}" ]] || die "vendor GRUB stub searches for a different config filesystem UUID"

  normalized="${commands[1]//\'/}"
  normalized="${normalized//\"/}"
  [[ "$normalized" =~ $prefix_regex ]] || die "vendor GRUB stub has an unsupported prefix command"
  prefix_variable="${BASH_REMATCH[1]}"
  prefix_path="${BASH_REMATCH[2]}"
  [[ "$prefix_variable" == "$search_variable" ]] ||
    die "vendor GRUB stub prefix uses a different, case-sensitive variable than its search command"
  [[ "$prefix_path" == "$expected_prefix_path" ]] ||
    die "active UEFI GRUB stub points to $prefix_path, not the resolved config prefix $expected_prefix_path"

  if ((${#commands[@]} == 4)); then
    normalized="${commands[2]//[[:space:]]/}"
    # Enterprise Linux stubs export the already-proven prefix before chaining.
    # shellcheck disable=SC2016 # These are literal GRUB variables.
    case "$normalized" in
      'export$prefix' | 'export${prefix}') ;;
      *) die "vendor GRUB stub contains an unsupported command between prefix and configfile" ;;
    esac
    configfile_index=3
  fi

  normalized="${commands[configfile_index]//\'/}"
  normalized="${normalized//\"/}"
  IFS=$' \t' read -r -a words <<<"$normalized"
  ((${#words[@]} == 2)) || die "vendor GRUB stub contains an ambiguous configfile command"
  [[ "${words[0]}" == "configfile" ]] || die "vendor GRUB stub does not end with configfile"
  expected_direct_config='($'"$prefix_variable"')'"$prefix_path/grub.cfg"
  # shellcheck disable=SC2016 # ${ is a literal GRUB-variable delimiter.
  expected_direct_config_braced='(${'"$prefix_variable"'})'"$prefix_path/grub.cfg"
  # shellcheck disable=SC2016 # These are literal GRUB variables.
  case "${words[1]}" in
    '$prefix/grub.cfg' | '${prefix}/grub.cfg') ;;
    *)
      [[ "${words[1]}" == "$expected_direct_config" || "${words[1]}" == "$expected_direct_config_braced" ]] ||
        die "vendor GRUB stub does not chain through its proven prefix"
      ;;
  esac
}

verify_active_grub_binding() {
  local esp_mount_output=""
  local esp_mount=""
  local esp_fstype=""
  local extra_mount=""
  local loader_file=""
  local loader_directory=""
  local loader_directory_relative=""
  local grub_binary=""
  local vendor_stub=""
  local config_mount=""
  local config_root=""
  local config_relative=""
  local config_grub_path=""
  local expected_prefix_path=""
  local config_uuid=""
  local config_source=""
  local config_device=""
  local env_mount=""
  local env_root=""
  local env_relative=""
  local env_grub_path=""
  local env_source=""
  local env_device=""
  local uuid_devices_output=""
  local uuid_devices=()
  local uuid_device=""

  esp_mount_output="$(findmnt -rn -S "$ACTIVE_ESP_PARTITION" -o TARGET,FSTYPE 2>/dev/null)" ||
    die "the active EFI System Partition must already be mounted for bootloader binding proof"
  IFS=$' \t' read -r esp_mount esp_fstype <<<"${esp_mount_output%%$'\n'*}"
  extra_mount="${esp_mount_output#*$'\n'}"
  [[ -n "$esp_mount" && "$extra_mount" == "$esp_mount_output" ]] ||
    die "the active EFI System Partition must have exactly one visible mountpoint"
  case "$esp_fstype" in
    vfat | fat | msdos) ;;
    *) die "active EFI System Partition has unexpected filesystem: ${esp_fstype:-unknown}" ;;
  esac

  loader_file="${esp_mount%/}$ACTIVE_LOADER_RELATIVE"
  loader_directory="${loader_file%/*}"
  loader_directory_relative="${ACTIVE_LOADER_RELATIVE%/*}"
  case "$OS_ID:$loader_directory_relative" in
    ubuntu:/efi/ubuntu | debian:/efi/debian | fedora:/efi/fedora | almalinux:/efi/almalinux | rocky:/efi/rocky | rhel:/efi/redhat) ;;
    *) die "active UEFI vendor directory does not match this tested distribution identity: $OS_ID:$loader_directory_relative" ;;
  esac
  grub_binary="$loader_directory/grubx64.efi"
  vendor_stub="$loader_directory/grub.cfg"
  require_root_controlled_directory "$esp_mount" "active EFI System Partition mountpoint"
  require_root_controlled_directory "${esp_mount%/}/efi" "active EFI executable directory"
  require_root_controlled_directory "$loader_directory" "active EFI vendor directory"
  require_root_controlled_file "$loader_file" "active UEFI loader"
  require_root_controlled_file "$grub_binary" "active UEFI GRUB executable"
  require_root_controlled_file "$vendor_stub" "active UEFI vendor GRUB stub"
  require_root_controlled_file "$GRUB_CONFIG" "active GRUB config"
  require_root_controlled_file "$GRUB_ENV" "active GRUB environment"
  require_root_controlled_directory "$(dirname -- "$GRUB_CONFIG")" "active GRUB config directory"
  require_root_controlled_directory /etc/grub.d "GRUB generator directory"
  if [[ "${loader_file##*/}" != "grubx64.efi" ]]; then
    binary_identifies_grub_second_stage "$loader_file" ||
      die "active shim does not identify its expected colocated grubx64.efi second stage"
  fi
  grep -aFiq -- "${loader_directory_relative#/}" "$grub_binary" ||
    die "active grubx64.efi does not embed its colocated EFI vendor directory; config binding is unproven"

  config_mount="$(findmnt -n -o TARGET --target "$GRUB_CONFIG")" || die "could not resolve the active GRUB config mountpoint"
  config_root="$(findmnt -n -o FSROOT --target "$GRUB_CONFIG")" || die "could not resolve the active GRUB config filesystem root"
  [[ "$GRUB_CONFIG" == "$config_mount" || "$GRUB_CONFIG" == "$config_mount/"* || "$config_mount" == "/" ]] ||
    die "active GRUB config is outside its reported mountpoint"
  config_relative="${GRUB_CONFIG#"$config_mount"}"
  config_relative="/${config_relative#/}"
  config_grub_path="$(join_absolute_paths "$config_root" "$config_relative")"
  [[ "$config_grub_path" == */grub.cfg ]] || die "active GRUB config does not end in /grub.cfg"
  expected_prefix_path="${config_grub_path%/grub.cfg}"
  config_uuid="$($GRUB_PROBE --target=fs_uuid "$GRUB_CONFIG")" ||
    die "GRUB could not identify the active config filesystem UUID"
  [[ "$config_uuid" =~ ^[A-Fa-f0-9-]{4,64}$ ]] || die "active GRUB config has an unsafe filesystem UUID"

  config_source="$(findmnt -n -o SOURCE --target "$GRUB_CONFIG")" || die "could not resolve the active GRUB config source"
  config_source="${config_source%%\[*}"
  config_device="$(readlink -f -- "$config_source")" || die "could not resolve the active GRUB config block device"
  [[ -b "$config_device" ]] || die "active GRUB config is not stored on a visible block device"
  env_mount="$(findmnt -n -o TARGET --target "$GRUB_ENV")" || die "could not resolve the active GRUB environment mountpoint"
  env_root="$(findmnt -n -o FSROOT --target "$GRUB_ENV")" || die "could not resolve the active GRUB environment filesystem root"
  env_source="$(findmnt -n -o SOURCE --target "$GRUB_ENV")" || die "could not resolve the active GRUB environment source"
  env_source="${env_source%%\[*}"
  env_device="$(readlink -f -- "$env_source")" || die "could not resolve the active GRUB environment block device"
  [[ "$env_mount" == "$config_mount" && "$env_root" == "$config_root" && "$env_device" == "$config_device" ]] ||
    die "GRUB environment is on a nested or different mount from the proven active config"
  [[ "$GRUB_ENV" == "$env_mount" || "$GRUB_ENV" == "$env_mount/"* || "$env_mount" == "/" ]] ||
    die "active GRUB environment is outside its reported mountpoint"
  env_relative="${GRUB_ENV#"$env_mount"}"
  env_relative="/${env_relative#/}"
  env_grub_path="$(join_absolute_paths "$env_root" "$env_relative")"
  [[ "$env_grub_path" == "$expected_prefix_path/grubenv" ]] ||
    die "Linux and firmware GRUB resolve different environment-block paths"
  uuid_devices_output="$(blkid -t "UUID=$config_uuid" -o device | sort -u)" ||
    die "could not enumerate all devices with active GRUB config UUID $config_uuid"
  [[ -n "$uuid_devices_output" ]] || die "active GRUB config UUID was not found by blkid"
  mapfile -t uuid_devices <<<"$uuid_devices_output"
  ((${#uuid_devices[@]} == 1)) || die "active GRUB config filesystem UUID is duplicated across attached disks"
  uuid_device="$(readlink -f -- "${uuid_devices[0]}")" || die "could not resolve active GRUB config UUID device"
  [[ "$uuid_device" == "$config_device" ]] || die "active GRUB config UUID maps to a different block device"

  verify_vendor_grub_stub "$vendor_stub" "$config_uuid" "$expected_prefix_path"
}

plain_storage_source() {
  local path="$1"
  local purpose="$2"
  local source=""
  local device=""
  local device_type=""

  source="$(findmnt -n -o SOURCE --target "$path")" || die "could not resolve storage for $purpose"
  [[ -n "$source" ]] || die "$purpose has no visible storage source"
  device="${source%%\[*}"
  [[ -n "$device" ]] || die "$purpose has no block device source: $source"
  device="$(readlink -f -- "$device")" || die "could not resolve $purpose storage device: $source"
  case "$device" in
    /dev/mapper/* | /dev/dm-* | /dev/md* | /dev/zvol/*)
      die "$purpose is on unsupported device-mapper, RAID, or ZFS storage: $device"
      ;;
    /dev/*) ;;
    *)
      die "$purpose is not on a local block device: $source"
      ;;
  esac

  device_type="$(lsblk -ndo TYPE -- "$device" 2>/dev/null)" ||
    die "could not inspect $purpose storage device type: $device"
  case "$device_type" in
    disk | part) ;;
    *)
      die "$purpose must be on a plain disk or partition (found ${device_type:-unknown})"
      ;;
  esac
}

verify_grub_environment_safety() {
  local fstype=""
  local abstraction=""
  local environment_output=""
  local line=""

  fstype="$(findmnt -n -o FSTYPE --target "$GRUB_ENV")" || die "could not resolve GRUB environment filesystem"
  case "$fstype" in
    ext2 | ext3 | ext4 | vfat | fat | msdos) ;;
    *)
      die "GRUB cannot safely clear a one-shot entry on $fstype; use a USB installer instead"
      ;;
  esac

  plain_storage_source "$GRUB_ENV" "GRUB environment"
  abstraction="$($GRUB_PROBE --target=abstraction "$GRUB_ENV" 2>/dev/null)" ||
    die "GRUB could not probe its environment-block storage abstraction"
  [[ -z "$abstraction" ]] || die "GRUB environment uses unsupported abstraction: $abstraction"
  GRUB_ENV_CONTROL_STATE_SAFE=0
  environment_output="$("$GRUB_EDITENV" "$GRUB_ENV" list)" || die "GRUB environment block is unreadable: $GRUB_ENV"
  while IFS= read -r line; do
    case "$line" in
      env_block=*)
        die "GRUB environment redirects one-shot state to an external raw block; use verified USB media instead"
        ;;
      initrdfail=?* | prev_entry=?*)
        die "GRUB has pending initrd-fallback state that can replace next_entry; complete a normal boot before retrying"
        ;;
    esac
  done <<<"$environment_output"
  GRUB_ENV_CONTROL_STATE_SAFE=1
}

revalidate_boot_targets() {
  require_root_controlled_file "$GRUB_CONFIG" "active GRUB config"
  require_root_controlled_file "$GRUB_ENV" "active GRUB environment"
  require_root_controlled_directory "$(dirname -- "$GRUB_CONFIG")" "active GRUB config directory"
  require_root_controlled_directory /etc/grub.d "GRUB generator directory"
  verify_active_grub_binding
  verify_grub_environment_safety
  "$GRUB_SCRIPT_CHECK" "$GRUB_CONFIG" >/dev/null || die "active GRUB config fails syntax validation"
  verify_boot_contract
  verify_persistent_default_safety
}

grub_env_command_targets_expected() {
  local line="$1"
  local words=()
  local index=0
  local target=""

  IFS=$' \t' read -r -a words <<<"$line"
  for ((index = 1; index < ${#words[@]}; index++)); do
    case "${words[index]}" in
      -f | --file)
        ((index + 1 < ${#words[@]})) || return 1
        [[ -z "$target" ]] || return 1
        target="${words[index + 1]}"
        index=$((index + 1))
        ;;
      --file=*)
        [[ -z "$target" ]] || return 1
        target="${words[index]#--file=}"
        [[ -n "$target" ]] || return 1
        ;;
      -*)
        return 1
        ;;
    esac
  done

  target="${target%;}"
  if [[ "$target" == \"*\" && "$target" == *\" ]]; then
    target="${target:1:${#target}-2}"
  elif [[ "$target" == \'*\' && "$target" == *\' ]]; then
    target="${target:1:${#target}-2}"
  fi

  # Supported layouts use GRUB's implicit $prefix/grubenv. An explicit --file
  # operand is a GRUB filesystem path, not a Linux VFS path, and cannot be
  # safely validated with readlink(1) here.
  [[ -z "$target" ]]
}

verify_boot_contract() {
  local line=""
  local compact=""
  local words=()
  local word=""
  local load_seen=0
  local load_count=0
  local load_has_whitelist=0
  local load_has_next=0
  local index=0
  local if_depth=0
  local environment_guard_depth=0
  local config_directory_load_state=0
  local config_directory_load_seen=0
  local function_depth=0
  local boot_block_state=0
  local boot_block_seen=0
  local save_variable_count=0
  local external_block_state=0
  local external_block_seen=0
  local initrd_block_state=0
  local initrd_block_seen=0

  while IFS= read -r line; do
    line="${line%%#*}"
    [[ "$line" =~ ^[[:space:]]*$ ]] && continue
    compact="${line//[[:space:]]/}"
    compact="${compact//\"/}"
    compact="${compact//\'/}"

    if ((config_directory_load_state != 0)); then
      # Enterprise Linux uses config_directory first and $prefix as a
      # fallback. GRUB defines config_directory as the directory containing
      # the configfile currently being processed, so both branches resolve to
      # the grubenv already proven by verify_active_grub_binding().
      # shellcheck disable=SC2016 # These are literal GRUB variables.
      case "$config_directory_load_state:$compact" in
        '1:load_env-f${config_directory}/grubenv' | '1:load_env-f$config_directory/grubenv')
          config_directory_load_state=2
          ;;
        '2:elif[-s$prefix/grubenv];then' | '2:elif[-s${prefix}/grubenv];then')
          config_directory_load_state=3
          ;;
        '3:load_env')
          config_directory_load_state=4
          ;;
        '4:fi')
          config_directory_load_state=0
          config_directory_load_seen=1
          load_count=1
          load_seen=1
          ;;
        *) die "GRUB config-directory environment load differs from the audited mutually exclusive sequence" ;;
      esac
      continue
    fi

    if ((external_block_state != 0)); then
      # shellcheck disable=SC2016 # These are literal GRUB variables.
      case "$external_block_state:$compact" in
        '1:setenv_block=(${root})${env_block}' | '1:setenv_block=($root)$env_block')
          external_block_state=2
          ;;
        '2:exportenv_block')
          external_block_state=3
          ;;
        '3:load_env-f${env_block}' | '3:load_env-f$env_block')
          external_block_state=4
          ;;
        '4:fi')
          external_block_state=0
          external_block_seen=1
          ;;
        *) die "GRUB external environment compatibility block differs from the audited GRUB 2.14 sequence" ;;
      esac
      continue
    fi

    if ((initrd_block_state != 0)); then
      # shellcheck disable=SC2016 # These are literal GRUB variables.
      case "$initrd_block_state:$compact" in
        '1:setinitrdfail=') initrd_block_state=2 ;;
        '2:elif[${initrdfail}=1];then' | '2:elif[$initrdfail=1];then') initrd_block_state=3 ;;
        '3:setnext_entry=${prev_entry}' | '3:setnext_entry=$prev_entry') initrd_block_state=4 ;;
        '4:setprev_entry=') initrd_block_state=5 ;;
        '5:save_envprev_entry') initrd_block_state=6 ;;
        '6:if[${next_entry}];then' | '6:if[$next_entry];then') initrd_block_state=7 ;;
        '7:setinitrdfail=2') initrd_block_state=8 ;;
        '8:fi') initrd_block_state=9 ;;
        '9:fi')
          initrd_block_state=0
          initrd_block_seen=1
          ;;
        *) die "GRUB initrd-fallback compatibility block differs from the audited Ubuntu sequence" ;;
      esac
      continue
    fi

    if ((boot_block_state != 0)); then
      case "$boot_block_state" in
        1)
          # shellcheck disable=SC2016 # These are literal GRUB variables.
          case "$compact" in
            'setdefault=${next_entry}' | 'setdefault=$next_entry') boot_block_state=2 ;;
            *) die "GRUB next_entry block does not immediately select next_entry" ;;
          esac
          ;;
        2)
          [[ "$compact" == "setnext_entry=" ]] ||
            die "GRUB next_entry block does not immediately clear next_entry in memory"
          boot_block_state=3
          ;;
        3)
          # GRUB 2.14 conditionally redirects next_entry only when env_block is
          # present. That variable was proven absent on this supported FS.
          # shellcheck disable=SC2016 # These are literal GRUB variables.
          case "$compact" in
            'if[${env_block}];then' | 'if[$env_block];then')
              ((GRUB_ENV_CONTROL_STATE_SAFE == 1 && external_block_seen == 1)) ||
                die "GRUB's conditional external environment path was not proven inactive"
              boot_block_state=31
              continue
              ;;
          esac
          [[ "$line" =~ ^[[:space:]]*save_env([[:space:]]|$) ]] ||
            die "GRUB next_entry block does not immediately persist its clear"
          grub_env_command_targets_expected "$line" ||
            die "GRUB config saves next_entry to a different environment block than $GRUB_ENV"
          IFS=$' \t' read -r -a words <<<"$line"
          save_variable_count=0
          for ((index = 1; index < ${#words[@]}; index++)); do
            case "${words[index]}" in
              -f | --file) index=$((index + 1)) ;;
              --file=*) ;;
              *)
                word="${words[index]%;}"
                [[ "$word" == "next_entry" ]] || die "GRUB one-shot clear saves an unexpected variable: $word"
                save_variable_count=$((save_variable_count + 1))
                ;;
            esac
          done
          ((save_variable_count == 1)) || die "GRUB one-shot clear does not save exactly next_entry"
          boot_block_state=4
          ;;
        31)
          # shellcheck disable=SC2016 # These are literal GRUB variables.
          case "$compact" in
            'save_env-f${env_block}next_entry' | 'save_env-f$env_blocknext_entry') boot_block_state=32 ;;
            *) die "GRUB external next_entry clear differs from the audited GRUB 2.14 sequence" ;;
          esac
          ;;
        32)
          [[ "$compact" == else ]] || die "GRUB external next_entry clear lacks its safe implicit-file fallback"
          boot_block_state=33
          ;;
        33)
          [[ "$compact" == save_envnext_entry ]] ||
            die "GRUB external next_entry clear does not fall back to the proven environment file"
          boot_block_state=34
          ;;
        34)
          [[ "$compact" == "fi" ]] || die "GRUB external next_entry clear conditional is incomplete"
          boot_block_state=4
          ;;
        4)
          case "$compact" in
            setboot_once=true) boot_block_state=5 ;;
            else) boot_block_state=6 ;;
            fi)
              boot_block_state=0
              boot_block_seen=1
              ;;
            *) die "GRUB next_entry block contains an unexpected command after persisting its clear" ;;
          esac
          ;;
        5)
          [[ "$compact" == else ]] || die "GRUB next_entry boot_once assignment is not followed by its default branch"
          boot_block_state=6
          ;;
        6)
          [[ "$compact" == setdefault=* && "$compact" != *next_entry* ]] ||
            die "GRUB next_entry default branch is missing or refers back to next_entry"
          boot_block_state=7
          ;;
        7)
          [[ "$compact" == "fi" ]] || die "GRUB next_entry select-and-clear block is not closed immediately"
          boot_block_state=0
          boot_block_seen=1
          ;;
        *) die "internal error: invalid GRUB one-shot parser state" ;;
      esac
      continue
    fi

    if [[ "$line" =~ ^[[:space:]]*function[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]*\{[[:space:]]*$ ]]; then
      function_depth=$((function_depth + 1))
      continue
    elif [[ "$compact" == "}" && "$function_depth" -gt 0 ]]; then
      function_depth=$((function_depth - 1))
      continue
    fi

    # shellcheck disable=SC2016 # These are literal GRUB variables.
    case "$compact" in
      'if[${env_block}];then' | 'if[$env_block];then')
        if ((function_depth == 0 && boot_block_seen == 0)); then
          ((GRUB_ENV_CONTROL_STATE_SAFE == 1 && load_count == 1 && if_depth == 0 && external_block_seen == 0)) ||
            die "GRUB external environment compatibility block is unproven, repeated, or misplaced"
          external_block_state=1
          continue
        fi
        ;;
      'if[${initrdfail}=2];then' | 'if[$initrdfail=2];then')
        ((GRUB_ENV_CONTROL_STATE_SAFE == 1 && load_count == 1 && if_depth == 0 && function_depth == 0 && initrd_block_seen == 0 && boot_block_seen == 0)) ||
          die "GRUB initrd-fallback compatibility block is unproven, repeated, or misplaced"
        initrd_block_state=1
        continue
        ;;
    esac

    # shellcheck disable=SC2016 # These are literal GRUB variables.
    case "$compact" in
      'if[-f${config_directory}/grubenv];then' | 'if[-f$config_directory/grubenv];then')
        ((GRUB_ENV_CONTROL_STATE_SAFE == 1 && load_count == 0 && if_depth == 0 && function_depth == 0 && environment_guard_depth == 0 && config_directory_load_seen == 0 && boot_block_seen == 0)) ||
          die "GRUB config-directory environment load is nested, repeated, or misplaced"
        config_directory_load_state=1
        continue
        ;;
      'if[-s$prefix/grubenv];then' | 'if[-s${prefix}/grubenv];then')
        ((if_depth == 0 && function_depth == 0 && environment_guard_depth == 0 && boot_block_seen == 0)) ||
          die "GRUB environment load guard is nested or ambiguous"
        if_depth=1
        environment_guard_depth=1
        continue
        ;;
    esac

    if [[ "$line" =~ ^[[:space:]]*load_env([[:space:]]|$) ]]; then
      ((function_depth == 0 && boot_block_seen == 0)) ||
        die "GRUB environment load is inside a function or follows the one-shot block"
      ((if_depth == 0 || (environment_guard_depth == 1 && if_depth == 1))) ||
        die "GRUB environment load is inside an unrecognized conditional"
      load_count=$((load_count + 1))
      ((load_count == 1)) || die "GRUB config loads environment variables more than once"
      grub_env_command_targets_expected "$line" ||
        die "GRUB config loads a different environment block than $GRUB_ENV"
      IFS=$' \t' read -r -a words <<<"$line"
      load_has_whitelist=0
      load_has_next=0
      for ((index = 1; index < ${#words[@]}; index++)); do
        case "${words[index]}" in
          -f | --file)
            index=$((index + 1))
            ;;
          --file=*) ;;
          *)
            load_has_whitelist=1
            word="${words[index]%;}"
            [[ "$word" == "next_entry" ]] && load_has_next=1
            ;;
        esac
      done
      if ((load_has_whitelist == 0 || load_has_next == 1)); then
        load_seen=1
      else
        die "GRUB environment load whitelist excludes next_entry"
      fi
      continue
    fi

    # shellcheck disable=SC2016 # These are literal GRUB variables.
    case "$compact" in
      'if[${next_entry}];then' | 'if[$next_entry];then')
        ((load_count == 1 && if_depth == 0 && function_depth == 0 && boot_block_state == 0 && boot_block_seen == 0)) ||
          die "GRUB next_entry one-shot block is nested, repeated, or ambiguous"
        boot_block_state=1
        continue
        ;;
    esac

    if [[ "$line" =~ ^[[:space:]]*if([[:space:]]|$) ]]; then
      if_depth=$((if_depth + 1))
    elif [[ "$line" =~ ^[[:space:]]*fi([[:space:]]|$) ]]; then
      ((if_depth > 0)) || die "GRUB config contains an unmatched fi before its menu entries"
      if ((environment_guard_depth == if_depth)); then
        environment_guard_depth=0
      fi
      if_depth=$((if_depth - 1))
    elif [[ "$line" =~ ^[[:space:]]*menuentry([[:space:]]|$) ]] && ((boot_block_seen == 0)); then
      die "GRUB menu entries appear before a proven next_entry one-shot block"
    fi
    if [[ "$line" =~ (^|[^A-Za-z0-9_])next_entry([^A-Za-z0-9_]|$) ]]; then
      die "GRUB config references next_entry outside its one proven load/select/clear sequence"
    fi
  done <"$GRUB_CONFIG"

  ((load_seen == 1 && load_count == 1)) || die "GRUB config does not load next_entry exactly once from its expected environment block"
  ((function_depth == 0)) || die "GRUB config contains an unterminated function before its menu entries"
  ((config_directory_load_state == 0 && external_block_state == 0 && initrd_block_state == 0)) ||
    die "GRUB config contains an incomplete environment compatibility block"
  ((boot_block_seen == 1 && boot_block_state == 0)) ||
    die "GRUB config lacks one complete top-level next_entry select-and-clear block"
}

verify_persistent_default_safety() {
  local environment_output=""
  local saved_entry=""
  local line=""
  local compact=""
  local value=""
  local default_count=0
  local uses_saved_entry=0
  local boot_counter_seen_before_fallback=0
  local fallback_section_state=0
  local fallback_section_seen=0
  local fallback_command_state=0

  environment_output="$("$GRUB_EDITENV" "$GRUB_ENV" list 2>/dev/null)" ||
    die "could not inspect GRUB's persistent default state"
  saved_entry="$(awk -F= '$1 == "saved_entry" { sub(/^[^=]*=/, ""); print; exit }' <<<"$environment_output")"

  while IFS= read -r line; do
    if [[ "$line" == "### BEGIN /etc/grub.d/08_fallback_counting ###" ]]; then
      ((fallback_section_state == 0 && fallback_section_seen == 0)) ||
        die "GRUB fallback-counting section is repeated or nested"
      ! grep -Eq '^boot_counter=.' <<<"$environment_output" ||
        die "GRUB has an active boot counter that can replace its persistent default; complete a normal boot before retrying"
      ((boot_counter_seen_before_fallback == 0)) ||
        die "GRUB references boot_counter before its audited fallback-counting section"
      fallback_section_state=1
      fallback_command_state=0
      continue
    fi
    if ((fallback_section_state == 1)); then
      if [[ "$line" == "### END /etc/grub.d/08_fallback_counting ###" ]]; then
        ((fallback_command_state == 10)) || die "GRUB fallback-counting section is incomplete"
        fallback_section_state=0
        fallback_section_seen=1
        continue
      fi
      [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
      [[ "$line" != *'#'* ]] || die "GRUB fallback-counting section contains an inline comment"
      compact="${line//[[:space:]]/}"
      compact="${compact//\"/}"
      compact="${compact//\'/}"
      # This exact block can select index 1 only while boot_counter is set.
      # Its variable was proven absent before the block, so that branch is
      # inactive and adding our later 40_omarchy generator cannot activate it.
      # shellcheck disable=SC2016 # These are literal GRUB variables.
      case "$fallback_command_state:$compact" in
        '0:insmodincrement') fallback_command_state=1 ;;
        '1:if[-n${boot_counter}-a${boot_success}=0];then' | '1:if[-n$boot_counter-a$boot_success=0];then') fallback_command_state=2 ;;
        '2:if[${boot_counter}=0-o${boot_counter}=-1];then' | '2:if[$boot_counter=0-o$boot_counter=-1];then') fallback_command_state=3 ;;
        '3:setdefault=1') fallback_command_state=4 ;;
        '4:setboot_counter=-1') fallback_command_state=5 ;;
        '5:else') fallback_command_state=6 ;;
        '6:decrementboot_counter') fallback_command_state=7 ;;
        '7:fi') fallback_command_state=8 ;;
        '8:save_envboot_counter') fallback_command_state=9 ;;
        '9:fi') fallback_command_state=10 ;;
        *) die "GRUB fallback-counting section differs from the audited Enterprise Linux sequence" ;;
      esac
      continue
    fi

    if [[ "$line" == "### END /etc/grub.d/08_fallback_counting ###" ]]; then
      die "GRUB fallback-counting section ends without a matching beginning"
    fi
    if ((fallback_section_seen == 0)); then
      value="${line%%#*}"
      [[ "$value" =~ (^|[^A-Za-z0-9_])boot_counter([^A-Za-z0-9_]|$) ]] && boot_counter_seen_before_fallback=1
    fi

    [[ "$line" =~ ^[[:space:]]*set[[:space:]]+default= ]] || continue
    default_count=$((default_count + 1))
    value="${line#*=}"
    value="${value%;}"
    value="${value#\"}"
    value="${value%\"}"
    value="${value#\'}"
    value="${value%\'}"
    # shellcheck disable=SC2016 # These are literal GRUB variables.
    case "$value" in
      '${next_entry}' | '$next_entry') ;;
      '${saved_entry}' | '$saved_entry')
        uses_saved_entry=1
        ;;
      0) ;;
      "$ENTRY_ID")
        die "GRUB's persistent default is already $ENTRY_ID; refusing to make the installer a persistent boot target"
        ;;
      *'>'* | *[!0-9]*)
        [[ "$value" =~ ^[A-Za-z0-9_][A-Za-z0-9_.:+-]*$ ]] ||
          die "GRUB uses an ambiguous persistent default expression: $value"
        ;;
      *)
        die "GRUB uses an index-based persistent default ($value) that could change meaning when entries are added"
        ;;
    esac
  done <"$GRUB_CONFIG"

  ((fallback_section_state == 0)) || die "GRUB fallback-counting section has no end marker"
  ((default_count >= 1)) || die "GRUB config does not expose a persistent default selection"
  if ((uses_saved_entry == 1)) && [[ -n "$saved_entry" && "$saved_entry" != 0 ]]; then
    [[ "$saved_entry" != "$ENTRY_ID" ]] ||
      die "GRUB saved_entry is $ENTRY_ID; refusing to make the installer a persistent boot target"
    [[ "$saved_entry" =~ ^[A-Za-z0-9_][A-Za-z0-9_.:+-]*$ && ! "$saved_entry" =~ ^[0-9]+$ ]] ||
      die "GRUB saved_entry is index-based or ambiguous ($saved_entry); adding a menu entry could change its meaning"
  fi
}

preflight_host() {
  need sync
  detect_grub_tools
  resolve_grub_config
  verify_active_uefi_grub
  revalidate_boot_targets

  log "host     $OS_NAME ($(uname -m), $BOOT_MODE)"
  log "GRUB     $GRUB_PREFIX -> $GRUB_CONFIG"
  log "grubenv  $GRUB_ENV"
}

early_platform_preflight() {
  local architecture=""
  local secure_boot=""

  architecture="$(uname -m)"
  [[ "$architecture" == "x86_64" ]] || die "Omarchy jump currently supports x86_64 only (found $architecture)"
  verify_real_host_context
  if ((USB_MODE == 0)); then
    [[ ! -d /ostree && ! -e /run/ostree-booted ]] || die "OSTree/bootc hosts are not supported by GRUB mode; rerun with --usb"
  fi

  if [[ -d /sys/firmware/efi ]]; then
    BOOT_MODE="UEFI"
  else
    BOOT_MODE="BIOS"
  fi
  [[ "$BOOT_MODE" == "UEFI" ]] ||
    die "legacy BIOS hosts are not supported until their boot-disk detection and boot path pass destructive QEMU tests"

  secure_boot="$(secure_boot_state)"
  case "$secure_boot" in
    disabled) ;;
    enabled)
      die "Secure Boot is enabled, but the current official Omarchy ISO boot chain is unsigned. A firmware or MOK password cannot authorize it. No boot state was changed; use firmware setup to disable Secure Boot only after reviewing disk-encryption recovery requirements."
      ;;
    *)
      die "Secure Boot state could not be proven disabled. No boot state was changed; inspect mokutil and UEFI SecureBoot variables before retrying."
      ;;
  esac

  resolve_active_uefi_boot_disk
}

validate_https_url() {
  local url="$1"
  local description="$2"

  [[ "$url" == https://* ]] || die "$description must use HTTPS"
  [[ "$url" != *[[:space:]]* && "$url" != *\"* && "$url" != *"'"* && "$url" != *\\* ]] ||
    die "$description contains unsupported characters"
}

validate_iso_filename() {
  local name="$1"
  local rest=""
  local preset=""
  local base=""
  local version='[0-9]+(\.[0-9]+)+'
  local arch='-(x86|aarch64|snapdragon)'
  local internal_tag='-(x86_64|aarch64|snapdragon|fast|cix|devssh)'
  local internal_channel='(edge|local|dev|quattro|rc|rehearsal|stable)'

  [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*\.iso$ ]] || return 1
  [[ "$name" != *..* ]] || return 1
  [[ "$name" == omarchy-*.iso ]] || return 1
  [[ "$name" != omarchy-oem-* ]] || return 1

  rest="${name#omarchy-}"
  rest="${rest%.iso}"
  if [[ "$rest" =~ ^([a-z]{2})-(.+)$ ]]; then
    preset="${BASH_REMATCH[1]}"
    rest="${BASH_REMATCH[2]}"
    [[ "$preset" =~ ^[a-z]{2}$ ]] || return 1
  fi

  # Stable and release-candidate names, including the bare -rc spelling used
  # by upstream omarchy-iso-release and the legacy pre-4.5 un-suffixed layout.
  if [[ "$rest" =~ ^(${version})(-?rc[0-9]+)?${arch}$ ]]; then
    return 0
  fi
  if [[ "$rest" =~ ^(${version})-rc${arch}$ ]]; then
    return 0
  fi
  if [[ "$rest" =~ ^(${version})(-?rc[0-9]+)?$ ]]; then
    return 0
  fi

  # Nightly edge releases: omarchy-edge-<dotted-version>[-aarch64|-snapdragon].
  if [[ "$rest" =~ ^edge-(${version})(-(aarch64|snapdragon))?$ ]]; then
    return 0
  fi

  # Internal build names, with an optional preset, date/build version,
  # architecture or compression tags, and a channel suffix.
  if [[ "$rest" =~ ^(.+)-${internal_channel}$ ]]; then
    base="${BASH_REMATCH[1]}"
    if [[ "$base" =~ ^(test|[0-9]{4}(\.[0-9]+)+|[0-9]{4}-[0-9]{2}-[0-9]{2})((${internal_tag})*)$ ]]; then
      return 0
    fi
  fi

  return 1
}

download_https() {
  local url="$1"
  local destination="$2"
  local max_bytes="$3"
  local description="$4"

  validate_https_url "$url" "download URL"
  if ! curl --fail --location --show-error --silent \
    --proto '=https' --proto-redir '=https' --tlsv1.2 \
    --retry 4 --retry-delay 2 --connect-timeout 20 \
    --max-filesize "$max_bytes" --output "$destination" -- "$url"; then
    die "$description download failed or exceeded its ${max_bytes}-byte safety limit: $url"
  fi
  validate_artifact_size "$destination" "$max_bytes" "downloaded $description"
}

available_staging_bytes() {
  local available=""

  available="$(df -B1 --output=avail "$IMAGE_DIR" | awk 'NR == 2 { print $1; exit }')" ||
    die "could not determine free staging space"
  [[ "$available" =~ ^[0-9]+$ ]] || die "could not parse free staging space"
  printf '%s\n' "$available"
}

reserve_staging_space() {
  local artifact_bytes="$1"
  local available=""
  local required=""
  local blocks=""

  [[ -z "$STAGING_RESERVE_FILE" ]] || die "internal error: staging reserve already exists"
  available="$(available_staging_bytes)"
  required=$((artifact_bytes + STAGING_RESERVE_BYTES + STAGING_OVERHEAD_BYTES))
  ((available >= required)) ||
    die "insufficient free space in $IMAGE_DIR: need at least $required bytes including the emergency reserve; have $available"

  STAGING_RESERVE_FILE="$(mktemp "$IMAGE_DIR/.emergency-reserve.XXXXXX")" ||
    die "could not create the staging emergency reserve"
  TEMP_PATHS+=("$STAGING_RESERVE_FILE")
  chmod 0600 "$STAGING_RESERVE_FILE" || die "could not secure the staging emergency reserve"
  fallocate -l "$STAGING_RESERVE_BYTES" -- "$STAGING_RESERVE_FILE" ||
    die "could not preallocate the staging emergency reserve"
  blocks="$(stat -c '%b' -- "$STAGING_RESERVE_FILE")" || die "could not inspect the staging emergency reserve"
  [[ "$blocks" =~ ^[0-9]+$ ]] || die "could not verify the staging emergency reserve"
  ((blocks * 512 >= STAGING_RESERVE_BYTES)) || die "the staging filesystem did not fully allocate the emergency reserve"
}

release_staging_reserve() {
  [[ -n "$STAGING_RESERVE_FILE" ]] || return 0
  rm -f -- "$STAGING_RESERVE_FILE" || die "could not release the staging emergency reserve"
  sync -f "$IMAGE_DIR" || die "could not durably release the staging emergency reserve"
  STAGING_RESERVE_FILE=""
}

validate_artifact_size() {
  local path="$1"
  local max_bytes="$2"
  local description="$3"
  local bytes=""

  [[ -f "$path" && ! -L "$path" ]] || die "$description is missing or unsafe: $path"
  bytes="$(stat -c '%s' -- "$path")" || die "could not inspect $description size"
  [[ "$bytes" =~ ^[0-9]+$ && "$bytes" -gt 0 ]] || die "$description is empty or has an invalid size"
  ((bytes <= max_bytes)) || die "$description exceeds the ${max_bytes}-byte safety limit"
}

validate_release_key() {
  local shown_fingerprint=""
  local key_home=""

  [[ -f "$RELEASE_KEY" && ! -L "$RELEASE_KEY" ]] || die "release key is missing or unsafe: $RELEASE_KEY"
  [[ "$RELEASE_FINGERPRINT" =~ ^[A-F0-9]{40}$ ]] || die "invalid pinned release fingerprint"
  key_home="$(mktemp -d /tmp/omarchy-jump-key.XXXXXX)" || die "could not create a private release-key inspection directory"
  chmod 0700 "$key_home" || die "could not secure the release-key inspection directory"
  TEMP_PATHS+=("$key_home")
  shown_fingerprint="$(gpg --batch --no-options --homedir "$key_home" --with-colons \
    --import-options show-only --import "$RELEASE_KEY" 2>/dev/null |
    awk -F: '$1 == "fpr" { print $10; exit }')" || die "could not inspect the bundled release key"
  [[ "$shown_fingerprint" == "$RELEASE_FINGERPRINT" ]] ||
    die "release key fingerprint mismatch (expected $RELEASE_FINGERPRINT, found ${shown_fingerprint:-none})"
  rm -rf --one-file-system -- "$key_home"
}

verify_signature() {
  local iso="$1"
  local signature="$2"
  local gnupg_home=""
  local status_file=""

  [[ -f "$iso" && ! -L "$iso" ]] || die "ISO is missing or unsafe: $iso"
  [[ -f "$signature" && ! -L "$signature" ]] || die "signature is missing or unsafe: $signature"
  validate_artifact_size "$iso" "$MAX_ISO_BYTES" "ISO"
  validate_artifact_size "$signature" "$MAX_SIGNATURE_BYTES" "detached signature"
  validate_release_key

  gnupg_home="$(mktemp -d "$STATE_DIR/gnupg.XXXXXX")" || die "could not create signature-verification keyring"
  chmod 0700 "$gnupg_home" || die "could not secure signature-verification keyring"
  TEMP_PATHS+=("$gnupg_home")
  status_file="$(mktemp "$STATE_DIR/gpg-status.XXXXXX")" || die "could not create signature-verification status file"
  TEMP_PATHS+=("$status_file")

  gpg --batch --no-options --homedir "$gnupg_home" --import "$RELEASE_KEY" >/dev/null 2>&1 ||
    die "could not import the bundled release key into the private verification keyring"
  if ! gpgv --status-fd 1 --keyring "$gnupg_home/pubring.kbx" -- "$signature" "$iso" >"$status_file" 2>/dev/null; then
    die "ISO signature verification failed"
  fi
  grep -Fq "[GNUPG:] VALIDSIG $RELEASE_FINGERPRINT " "$status_file" ||
    die "ISO was not signed by the pinned Omarchy release key"
}

copy_regular_file() {
  local source="$1"
  local destination="$2"
  local max_bytes="$3"
  local description="$4"

  [[ -f "$source" && ! -L "$source" ]] || die "not a regular non-symlink file: $source"
  validate_artifact_size "$source" "$max_bytes" "$description source"
  if ! head -c "$((max_bytes + 1))" -- "$source" >"$destination"; then
    die "could not copy bounded $description into staging storage"
  fi
  chmod 0600 "$destination" || die "could not secure staged $description"
  validate_artifact_size "$destination" "$max_bytes" "staged $description"
  sync -f "$destination" || die "could not durably stage $description"
}

stage_local_iso() {
  local source=""
  local signature=""
  local iso_temp=""
  local signature_temp=""
  local final_iso=""
  local final_signature=""
  local source_bytes=""
  local signature_bytes=""

  source="$(readlink -f -- "$ISO_SOURCE")"
  [[ -n "$source" && -f "$source" && ! -L "$ISO_SOURCE" ]] || die "ISO not found or is a symlink: $ISO_SOURCE"
  ISO_RELEASE_NAME="${source##*/}"

  if ((SIGNATURE_OPTION_SET == 1)); then
    signature="$(readlink -f -- "$SIGNATURE_SOURCE")"
  else
    signature="${source}.sig"
  fi
  [[ -f "$signature" && ! -L "$signature" ]] ||
    die "detached signature not found: $signature (use --signature PATH)"
  validate_artifact_size "$source" "$MAX_ISO_BYTES" "local ISO"
  validate_artifact_size "$signature" "$MAX_SIGNATURE_BYTES" "local detached signature"
  source_bytes="$(stat -c '%s' -- "$source")"
  signature_bytes="$(stat -c '%s' -- "$signature")"
  reserve_staging_space "$((source_bytes + signature_bytes))"

  iso_temp="$(mktemp "$IMAGE_DIR/.local-iso.XXXXXX")"
  signature_temp="$(mktemp "$IMAGE_DIR/.local-sig.XXXXXX")"
  TEMP_PATHS+=("$iso_temp" "$signature_temp")
  log "copying local ISO into root-owned staging storage"
  copy_regular_file "$source" "$iso_temp" "$MAX_ISO_BYTES" "ISO"
  copy_regular_file "$signature" "$signature_temp" "$MAX_SIGNATURE_BYTES" "detached signature"
  verify_signature "$iso_temp" "$signature_temp"
  ISO_SHA256="$(sha256sum -- "$iso_temp" | awk '{ print $1 }')"
  final_iso="$IMAGE_DIR/omarchy-${ISO_SHA256:0:16}.iso"
  final_signature="${final_iso}.sig"

  if [[ -f "$final_iso" && -f "$final_signature" ]]; then
    verify_signature "$final_iso" "$final_signature"
    rm -f -- "$iso_temp" "$signature_temp"
  else
    mv -fT -- "$iso_temp" "$final_iso"
    mv -fT -- "$signature_temp" "$final_signature"
    chmod 0600 "$final_iso" "$final_signature"
    sync -f "$final_iso"
    sync -f "$final_signature"
    sync -f "$IMAGE_DIR"
  fi
  STAGED_ISO="$final_iso"
}

stage_downloaded_iso() {
  local iso_temp=""
  local signature_temp=""
  local url_name=""
  local final_iso=""
  local final_signature=""
  local available=""
  local iso_download_limit=""

  validate_https_url "$ISO_URL" "ISO URL"
  validate_https_url "$SIGNATURE_URL" "signature URL"
  url_name="${ISO_URL%%\?*}"
  url_name="${url_name##*/}"
  validate_iso_filename "$url_name" ||
    die "ISO URL must end in a recognized safe official omarchy release or build filename: $url_name"
  ISO_RELEASE_NAME="$url_name"
  final_iso="$IMAGE_DIR/$url_name"
  final_signature="${final_iso}.sig"

  if [[ -f "$final_iso" && -f "$final_signature" ]]; then
    log "verifying cached ISO: $final_iso"
    verify_signature "$final_iso" "$final_signature"
  else
    reserve_staging_space "$((MAX_SIGNATURE_BYTES + STAGING_OVERHEAD_BYTES))"
    available="$(available_staging_bytes)"
    ((available > MAX_SIGNATURE_BYTES + STAGING_OVERHEAD_BYTES)) ||
      die "insufficient free staging space after creating the emergency reserve"
    iso_download_limit=$((available - MAX_SIGNATURE_BYTES - STAGING_OVERHEAD_BYTES))
    ((iso_download_limit <= MAX_ISO_BYTES)) || iso_download_limit="$MAX_ISO_BYTES"
    iso_temp="$(mktemp "$IMAGE_DIR/.download-iso.XXXXXX")"
    signature_temp="$(mktemp "$IMAGE_DIR/.download-sig.XXXXXX")"
    TEMP_PATHS+=("$iso_temp" "$signature_temp")
    chmod 0600 "$iso_temp" "$signature_temp"
    log "downloading signed ISO: $ISO_URL"
    download_https "$ISO_URL" "$iso_temp" "$iso_download_limit" "ISO"
    download_https "$SIGNATURE_URL" "$signature_temp" "$MAX_SIGNATURE_BYTES" "detached signature"
    verify_signature "$iso_temp" "$signature_temp"
    mv -fT -- "$iso_temp" "$final_iso"
    mv -fT -- "$signature_temp" "$final_signature"
    chmod 0600 "$final_iso" "$final_signature"
    sync -f "$final_iso"
    sync -f "$final_signature"
    sync -f "$IMAGE_DIR"
  fi

  STAGED_ISO="$final_iso"
  ISO_SHA256="$(sha256sum -- "$STAGED_ISO" | awk '{ print $1 }')"
}

stage_and_verify_iso() {
  need df
  need fallocate
  need gpg
  need gpgv
  need head
  need sha256sum

  if ((ISO_OPTION_SET == 1)); then
    stage_local_iso
  else
    need curl
    stage_downloaded_iso
  fi
  release_staging_reserve

  [[ "$ISO_SHA256" =~ ^[a-f0-9]{64}$ ]] || die "could not calculate ISO SHA-256"
  log "verified  signed by Omarchy release key $RELEASE_FINGERPRINT"
  log "SHA-256  $ISO_SHA256"
  log "staged    $STAGED_ISO"
}

safe_iso_path() {
  local path="$1"

  [[ "$path" =~ ^/[A-Za-z0-9._+/-]+$ && "$path" != *".."* ]]
}

require_iso_file() {
  local relative_path="$1"
  local description="$2"
  local full_path=""

  safe_iso_path "$relative_path" || die "unsafe $description path in signed ISO: $relative_path"
  full_path="$ISO_MOUNT$relative_path"
  [[ -f "$full_path" && ! -L "$full_path" ]] ||
    die "$description is missing or not a regular file in the signed ISO: $relative_path"
}

iso_file_size() {
  local relative_path="$1"
  local description="$2"
  local bytes=""

  bytes="$(stat -c '%s' -- "$ISO_MOUNT$relative_path")" ||
    die "could not inspect $description size: $relative_path"
  [[ "$bytes" =~ ^[0-9]+$ && "$bytes" -gt 0 ]] ||
    die "$description is empty or has an invalid size: $relative_path"
  printf '%s\n' "$bytes"
}

verify_sha256_file_entry() {
  local directory="$1"
  local expected_name="$2"
  local expected_digest="$3"
  local file_path="$directory/$expected_name"
  local actual_digest=""

  require_iso_file "$file_path" "root-image checksum member"
  actual_digest="$(sha256sum -- "$ISO_MOUNT$file_path" | awk '{ print $1 }')" ||
    die "could not hash root-image checksum member: $file_path"
  [[ "$actual_digest" == "$expected_digest" ]] ||
    die "root-image checksum mismatch for $file_path"
}

validate_root_image_chain() {
  local basedir="$1"
  local arch="$2"
  local directory=""
  local root_path=""
  local checksum_path=""
  local airootfs_sfs=""
  local airootfs_erofs=""
  local airootfs_sha512_path=""
  local airootfs_sha512_line=""
  local airootfs_expected_digest=""
  local airootfs_listed_name=""
  local airootfs_actual_digest=""
  local root_entry_count=0
  local checksum_line=""
  local checksum_digest=""
  local checksum_name=""
  local checksum_seen=""
  local line_count=0
  local root_required=0
  local root_present=0
  local checksum_present=0
  local checksum_lines=()

  directory="/$basedir/$arch"
  root_path="$directory/omarchy-root.sfs"
  checksum_path="$directory/omarchy-root.sfs.sha256"
  airootfs_sfs="$directory/airootfs.sfs"
  airootfs_erofs="$directory/airootfs.erofs"
  airootfs_sha512_path="$directory/airootfs.sha512"

  if [[ -f "$ISO_MOUNT$airootfs_sfs" && ! -L "$ISO_MOUNT$airootfs_sfs" ]]; then
    [[ ! -e "$ISO_MOUNT$airootfs_erofs" && ! -L "$ISO_MOUNT$airootfs_erofs" ]] ||
      die "signed ISO contains both airootfs.sfs and airootfs.erofs under $directory"
    ISO_AIROOTFS_PATH="$airootfs_sfs"
  elif [[ -f "$ISO_MOUNT$airootfs_erofs" && ! -L "$ISO_MOUNT$airootfs_erofs" ]]; then
    ISO_AIROOTFS_PATH="$airootfs_erofs"
  else
    die "could not find a regular airootfs.sfs or airootfs.erofs under $directory"
  fi
  ROOT_IMAGE_BYTES="$(iso_file_size "$ISO_AIROOTFS_PATH" "airootfs image")"

  [[ "$ISO_BOOT_MODE" == "streaming" ]] && root_required=1
  [[ -e "$ISO_MOUNT$root_path" || -L "$ISO_MOUNT$root_path" ]] && root_present=1
  [[ -e "$ISO_MOUNT$checksum_path" || -L "$ISO_MOUNT$checksum_path" ]] && checksum_present=1
  if ((root_required == 1 || root_present == 1 || checksum_present == 1)); then
    require_iso_file "$root_path" "root image"
    require_iso_file "$checksum_path" "root-image checksum"
    ISO_ROOT_IMAGE_PATH="$root_path"
    ISO_ROOT_CHECKSUM_PATH="$checksum_path"
    ISO_ROOT_IMAGE_BYTES="$(iso_file_size "$root_path" "root image")"

    while IFS= read -r checksum_line || [[ -n "$checksum_line" ]]; do
      [[ -n "$checksum_line" ]] || die "root-image checksum file contains an empty line"
      line_count=$((line_count + 1))
      [[ "$checksum_line" =~ ^([a-f0-9]{64})[[:space:]][[:space:]]([^[:space:]/]+)$ ]] ||
        die "malformed root-image checksum line: $checksum_line"
      checksum_digest="${BASH_REMATCH[1]}"
      checksum_name="${BASH_REMATCH[2]}"
      [[ "$checksum_name" != "." && "$checksum_name" != ".." && "$checksum_name" != *..* ]] ||
        die "unsafe root-image checksum member: $checksum_name"
      case "$checksum_name" in
        omarchy-root.sfs) root_entry_count=$((root_entry_count + 1)) ;;
        omarchy-layer.*.tar.zst) ;;
        *) die "unexpected root-image checksum member: $checksum_name" ;;
      esac
      for checksum_seen in "${checksum_lines[@]}"; do
        [[ "$checksum_seen" != "$checksum_name" ]] ||
          die "duplicate root-image checksum member: $checksum_name"
      done
      checksum_lines+=("$checksum_name")
      verify_sha256_file_entry "$directory" "$checksum_name" "$checksum_digest"
    done <"$ISO_MOUNT$checksum_path"
    ((line_count > 0 && root_entry_count == 1)) ||
      die "root-image checksum file must list omarchy-root.sfs exactly once"
  else
    ISO_ROOT_IMAGE_PATH=""
    ISO_ROOT_CHECKSUM_PATH=""
    ISO_ROOT_IMAGE_BYTES=0
  fi

  if [[ -e "$ISO_MOUNT$airootfs_sha512_path" || -L "$ISO_MOUNT$airootfs_sha512_path" ]]; then
    require_iso_file "$airootfs_sha512_path" "airootfs checksum"
    ISO_AIROOTFS_SHA512_PATH="$airootfs_sha512_path"
    line_count=0
    while IFS= read -r airootfs_sha512_line || [[ -n "$airootfs_sha512_line" ]]; do
      line_count=$((line_count + 1))
      ((line_count == 1)) || die "airootfs.sha512 must contain exactly one line"
      [[ "$airootfs_sha512_line" =~ ^([a-f0-9]{128})[[:space:]][[:space:]]([^[:space:]/]+)$ ]] ||
        die "malformed airootfs.sha512 line"
      airootfs_expected_digest="${BASH_REMATCH[1]}"
      airootfs_listed_name="${BASH_REMATCH[2]}"
      [[ "$airootfs_listed_name" == "${ISO_AIROOTFS_PATH##*/}" ]] ||
        die "airootfs.sha512 names $airootfs_listed_name instead of ${ISO_AIROOTFS_PATH##*/}"
    done <"$ISO_MOUNT$airootfs_sha512_path"
    ((line_count == 1)) || die "airootfs.sha512 is empty"
    need sha512sum
    airootfs_actual_digest="$(sha512sum -- "$ISO_MOUNT$ISO_AIROOTFS_PATH" | awk '{ print $1 }')" ||
      die "could not hash airootfs image"
    [[ "$airootfs_actual_digest" == "$airootfs_expected_digest" ]] ||
      die "airootfs.sha512 does not match $ISO_AIROOTFS_PATH"
  else
    ISO_AIROOTFS_SHA512_PATH=""
  fi
}

parse_live_boot_grammar() {
  local config="$1"
  local expected_arch="$2"
  local lines=()
  local i=0
  local line=""
  local token=""
  local default_kernel=""
  local default_count=0
  local t2_count=0
  local function_count=0
  local function_seen=0
  local t2_function_path=""
  local default_function_path=""
  local expected_t2_kernel_path=""
  local expected_live_prefix=""
  local smbios_index=-1
  local function_index=-1
  local expected_gate=()
  local gate_offset=0
  local gate_ok=0
  local default_set_index=-1

  mapfile -t lines < <(awk '
    {
      sub(/\r$/, "", $0)
      sub(/^[[:space:]]+/, "", $0)
      sub(/[[:space:]]+$/, "", $0)
      if ($0 == "" || $0 ~ /^#/) next
      print
    }
  ' "$config")

  expected_live_prefix="/arch/boot/$expected_arch/"
  expected_t2_kernel_path="${expected_live_prefix}vmlinuz-linux-t2"

  for ((i = 0; i < ${#lines[@]}; i++)); do
    line="${lines[i]}"
    if [[ "$line" =~ ^set[[:space:]]+live_kernel=([A-Za-z0-9._-]+)$ ]]; then
      token="${BASH_REMATCH[1]}"
      if [[ "$token" == "linux-t2" ]]; then
        t2_count=$((t2_count + 1))
      else
        default_count=$((default_count + 1))
        default_kernel="$token"
        default_set_index=$i
      fi
    elif [[ "$line" == *live_kernel=* || "$line" =~ ^set[[:space:]]+live_kernel([[:space:]]|$) ]]; then
      die "unsupported live_kernel assignment in signed ISO loopback config: $line"
    fi
    if [[ "$line" == "function live_initrd {" ]]; then
      function_count=$((function_count + 1))
      function_index=$i
    fi
  done

  ((default_count <= 1)) || die "signed ISO repeats the default live_kernel assignment"
  ((t2_count <= 1)) || die "signed ISO repeats the linux-t2 live_kernel override"
  ((function_count <= 1)) || die "signed ISO defines live_initrd more than once"

  if ((default_count == 0 && t2_count == 0 && function_count == 0)); then
    return 1
  fi
  ((default_count == 1)) || die "signed ISO lacks a single default live_kernel assignment"

  if ((t2_count == 1)); then
    expected_gate=(
      "if [ -f '$expected_t2_kernel_path' ]; then"
      "unset sys_vendor"
      "if insmod smbios; then"
      "if smbios --type 1 --get-string 4 --set sys_vendor; then"
      "if [ \"\${sys_vendor}\" == 'Apple Inc.' ]; then"
      "set live_kernel=linux-t2"
      "fi"
      "fi"
      "fi"
      "fi"
    )
    for ((i = 0; i < ${#lines[@]}; i++)); do
      if [[ "${lines[i]}" == "set live_kernel=linux-t2" ]]; then
        smbios_index=$i
        break
      fi
    done
    ((smbios_index >= 0)) || die "signed ISO lacks the SMBIOS linux-t2 override block"
    gate_offset=$((smbios_index - 5))
    ((gate_offset >= 0)) || die "malformed SMBIOS linux-t2 override block in signed ISO"
    gate_ok=1
    for ((i = 0; i < ${#expected_gate[@]}; i++)); do
      [[ "${lines[gate_offset + i]}" == "${expected_gate[i]}" ]] || gate_ok=0
    done
    ((gate_ok == 1)) || die "malformed or unguarded SMBIOS linux-t2 override in signed ISO"
    ((default_set_index >= 0 && default_set_index < gate_offset)) ||
      die "signed ISO must set the default live_kernel before the linux-t2 override"
  fi

  if ((function_count == 1)); then
    expected_gate=(
      "function live_initrd {"
      "if [ \"\${live_kernel}\" == 'linux-t2' ]; then"
      "initrd ${expected_live_prefix}initramfs-linux-t2.img"
      "else"
      "initrd ${expected_live_prefix}initramfs-${default_kernel}.img"
      "fi"
      "}"
    )
    ((function_index + ${#expected_gate[@]} <= ${#lines[@]})) ||
      die "truncated live_initrd function in signed ISO"
    for ((i = 0; i < ${#expected_gate[@]}; i++)); do
      [[ "${lines[function_index + i]}" == "${expected_gate[i]}" ]] ||
        die "malformed live_initrd function in signed ISO"
    done
    t2_function_path="${expected_live_prefix}initramfs-linux-t2.img"
    default_function_path="${expected_live_prefix}initramfs-${default_kernel}.img"
    function_seen=1
  fi

  if ((function_seen == 1)); then
    ((t2_count == 1)) || die "live_initrd function has a linux-t2 branch without a live_kernel override"
    ISO_LIVE_KERNEL="$default_kernel"
    ISO_T2_KERNEL="linux-t2"
    ISO_DEFAULT_KERNEL_PATH="${expected_live_prefix}vmlinuz-${default_kernel}"
    ISO_DEFAULT_INITRD_PATHS=("$default_function_path")
    ISO_T2_KERNEL_PATH="$expected_t2_kernel_path"
    ISO_T2_INITRD_PATHS=("$t2_function_path")
    ISO_KERNEL_BRANCHES=("$default_kernel" "linux-t2")
    ISO_HAS_T2_BRANCH=1
    return 0
  fi

  ((t2_count == 0)) || die "signed ISO overrides live_kernel without a live_initrd function"
  ISO_LIVE_KERNEL="$default_kernel"
  ISO_T2_KERNEL=""
  ISO_DEFAULT_KERNEL_PATH="${expected_live_prefix}vmlinuz-${default_kernel}"
  ISO_DEFAULT_INITRD_PATHS=("/${expected_live_prefix#/}initramfs-${default_kernel}.img")
  ISO_T2_KERNEL_PATH=""
  ISO_T2_INITRD_PATHS=()
  ISO_KERNEL_BRANCHES=("$default_kernel")
  ISO_HAS_T2_BRANCH=0
  return 0
}

parse_loopback_config() {
  local config="$ISO_MOUNT/boot/grub/loopback.cfg"
  local entry_output=""
  local entry_lines=()
  local line=""
  local linux_line=""
  local initrd_line=""
  local live_call_count=0
  local gfx_count=0
  local linux_count=0
  local initrd_count=0
  local tokens=()
  local token=""
  local kernel_token=""
  local basedir_count=0
  local img_dev_count=0
  local img_loop_count=0
  local copytoram_count=0
  local initramfs_options_count=0
  local earlymodules_count=0
  local img_flags_count=0
  local basedir=""
  local copytoram=""
  local initramfs_options=""
  local arch=""
  local kernel_suffix=""
  local has_grammar=0
  local initrd_tokens=()
  local initrd_token=""

  # shellcheck disable=SC2016 # These are literal GRUB variables.
  [[ -f "$config" && ! -L "$config" ]] || die "signed ISO lacks /boot/grub/loopback.cfg"

  entry_output="$(awk '
    function trim(value) {
      sub(/^[ \t]+/, "", value)
      sub(/[ \t]+$/, "", value)
      return value
    }
    function inspect_menuentry(header,    n, parts, i, id_count, id_value, literal) {
      n = split(header, parts, /[ \t]+/)
      id_count = 0
      id_value = ""
      for (i = 1; i <= n; i++) {
        if (parts[i] == "--id") {
          id_count++
          if (i < n)
            id_value = parts[i + 1]
        }
      }
      if (id_count > 1) {
        print "malformed menuentry with repeated --id" > "/dev/stderr"
        bad = 1
        return 0
      }
      if (id_count == 1) {
        if (id_value !~ /^[\047"][A-Za-z0-9._-]+[\047"]$/) {
          print "malformed --id value in menuentry" > "/dev/stderr"
          bad = 1
          return 0
        }
        literal = substr(id_value, 2, length(id_value) - 2)
        if (literal == "archlinux") {
          target_count++
          if (target_count > 1) {
            print "duplicate archlinux menuentry" > "/dev/stderr"
            bad = 1
            return 0
          }
          if (header !~ /\{[ \t]*$/) {
            print "malformed archlinux menuentry header" > "/dev/stderr"
            bad = 1
            return 0
          }
          in_target = 1
        }
      }
      return 0
    }
    {
      line = $0
      if (continued)
        line = buffered line
      if (line ~ /\\[ \t]*$/) {
        sub(/\\[ \t]*$/, "", line)
        buffered = line
        continued = 1
        next
      }
      buffered = ""
      continued = 0
      trimmed = trim(line)
      if (trimmed == "" || trimmed ~ /^#/)
        next
      if (in_target) {
        if (trimmed == "}") {
          in_target = 0
          closed = 1
          next
        }
        if (trimmed ~ /^menuentry([ \t]|$)/) {
          print "nested menuentry in archlinux entry" > "/dev/stderr"
          bad = 1
          next
        }
        print trimmed
        next
      }
      if (trimmed ~ /^menuentry([ \t]|$)/) {
        inspect_menuentry(trimmed)
      }
    }
    END {
      if (continued) {
        print "unterminated backslash continuation in loopback config" > "/dev/stderr"
        bad = 1
      }
      if (in_target && !closed) {
        print "unterminated archlinux menuentry" > "/dev/stderr"
        bad = 1
      }
      if (target_count != 1) {
        print "could not find one exact archlinux menuentry" > "/dev/stderr"
        bad = 1
      }
      if (bad)
        exit 1
    }
  ' "$config")" || die "signed ISO loopback.cfg does not contain one valid exact archlinux entry"
  mapfile -t entry_lines <<<"$entry_output"

  for line in "${entry_lines[@]}"; do
    [[ -n "$line" ]] || continue
    case "$line" in
      set\ gfxpayload=*)
        gfx_count=$((gfx_count + 1))
        [[ "$line" =~ ^set\ gfxpayload=[A-Za-z0-9_.:-]+$ ]] ||
          die "unsupported gfxpayload in signed ISO loopback entry"
        ;;
      linux\ * | linuxefi\ *)
        linux_count=$((linux_count + 1))
        ((linux_count == 1)) || die "signed ISO loopback entry contains multiple kernel commands"
        linux_line="$line"
        ;;
      initrd\ * | initrdefi\ *)
        initrd_count=$((initrd_count + 1))
        ((initrd_count == 1)) || die "signed ISO loopback entry contains multiple initrd commands"
        initrd_line="$line"
        ;;
      live_initrd)
        live_call_count=$((live_call_count + 1))
        ((live_call_count == 1)) || die "signed ISO loopback entry calls live_initrd more than once"
        ;;
      *)
        die "unsupported command in signed ISO archlinux loopback entry: $line"
        ;;
    esac
  done
  ((gfx_count <= 1)) || die "signed ISO loopback entry repeats gfxpayload"
  ((linux_count == 1)) || die "signed ISO loopback entry lacks a single kernel command"
  ((initrd_count + live_call_count == 1)) ||
    die "signed ISO loopback entry must have exactly one initrd command or live_initrd call"

  IFS=' ' read -r -a tokens <<<"$linux_line"
  [[ "${tokens[0]}" == "linux" || "${tokens[0]}" == "linuxefi" ]] ||
    die "unexpected loopback kernel command"
  ((${#tokens[@]} >= 3)) || die "loopback kernel command is incomplete"
  kernel_token="${tokens[1]}"

  [[ "$kernel_token" =~ ^/arch/boot/([A-Za-z0-9_]+)/vmlinuz-(.+)$ ]] ||
    die "unsupported kernel path in signed ISO: $kernel_token"
  arch="${BASH_REMATCH[1]}"
  kernel_suffix="${BASH_REMATCH[2]}"
  [[ "$arch" == "x86_64" || "$arch" == "aarch64" ]] ||
    die "unsupported kernel architecture in signed ISO: $arch"
  ISO_ARCH="$arch"
  [[ "$kernel_suffix" =~ ^[A-Za-z0-9._-]+$ || "$kernel_suffix" == "\${live_kernel}" ]] ||
    die "unsupported kernel path in signed ISO: $kernel_token"

  ISO_KERNEL_ARGS=()
  for token in "${tokens[@]:2}"; do
    case "$token" in
      archisobasedir=*)
        basedir_count=$((basedir_count + 1))
        basedir="${token#*=}"
        [[ "$basedir" == "arch" ]] || die "signed ISO must use archisobasedir=arch"
        ISO_KERNEL_ARGS+=("$token")
        ;;
      "img_dev=UUID=\${archiso_img_dev_uuid}")
        img_dev_count=$((img_dev_count + 1))
        ;;
      img_dev=*)
        die "unexpected img_dev placeholder in signed ISO: $token"
        ;;
      "img_loop=\"\${iso_path}\"")
        img_loop_count=$((img_loop_count + 1))
        ;;
      img_loop=*)
        die "unexpected img_loop placeholder in signed ISO: $token"
        ;;
      img_flags=*)
        img_flags_count=$((img_flags_count + 1))
        [[ "$token" =~ ^img_flags=[A-Za-z0-9_.,:/-]+$ ]] ||
          die "unsupported img_flags argument in signed ISO: $token"
        ;;
      copytoram=*)
        copytoram_count=$((copytoram_count + 1))
        copytoram="${token#*=}"
        ;;
      initramfs_options=*)
        initramfs_options_count=$((initramfs_options_count + 1))
        initramfs_options="${token#*=}"
        ;;
      earlymodules=*)
        earlymodules_count=$((earlymodules_count + 1))
        [[ "$token" == "earlymodules=loop" ]] ||
          die "unsupported earlymodules argument in signed ISO: $token"
        ;;
      cms_verify | cms_verify=* | archiso_http_srv=*)
        die "incompatible kernel argument in signed ISO: $token"
        ;;
      *)
        [[ "$token" =~ ^[A-Za-z0-9_.:+,/@%=-]+$ ]] ||
          die "unsupported kernel argument in signed ISO: $token"
        ISO_KERNEL_ARGS+=("$token")
        ;;
    esac
  done
  ((basedir_count == 1)) || die "signed ISO loopback entry must contain archisobasedir=arch exactly once"
  ((img_dev_count == 1)) || die "signed ISO loopback entry must contain img_dev=UUID=\${archiso_img_dev_uuid} exactly once"
  ((img_loop_count == 1)) || die "signed ISO loopback entry must contain img_loop=\"\${iso_path}\" exactly once"
  ((img_flags_count <= 1)) || die "signed ISO loopback entry repeats img_flags"
  ((earlymodules_count <= 1)) || die "signed ISO loopback entry repeats earlymodules"

  if ((copytoram_count == 0 && initramfs_options_count == 0)); then
    ISO_BOOT_MODE="legacy"
    ISO_COPYTORAM="y"
    ISO_INITRAMFS_OPTIONS=""
  else
    ((copytoram_count == 1)) || die "signed ISO repeats or omits copytoram"
    ((initramfs_options_count == 1)) || die "signed ISO repeats or omits initramfs_options"
    [[ "$copytoram" == "n" ]] ||
      die "newer signed ISO must pin copytoram=n (found copytoram=$copytoram)"
    [[ "$initramfs_options" == "size=90%" ]] ||
      die "newer signed ISO must pin initramfs_options=size=90% (found $initramfs_options)"
    ISO_BOOT_MODE="streaming"
    ISO_COPYTORAM="n"
    ISO_INITRAMFS_OPTIONS="size=90%"
  fi

  KERNEL_PATH=""
  INITRD_PATHS=()
  ISO_DEFAULT_KERNEL_PATH=""
  ISO_DEFAULT_INITRD_PATHS=()
  ISO_T2_KERNEL_PATH=""
  ISO_T2_INITRD_PATHS=()
  ISO_LIVE_KERNEL=""
  ISO_T2_KERNEL=""
  ISO_KERNEL_BRANCHES=()
  ISO_HAS_T2_BRANCH=0

  has_grammar=0
  if parse_live_boot_grammar "$config" "$arch"; then
    has_grammar=1
  else
    has_grammar=0
  fi

  if [[ "$kernel_suffix" == "\${live_kernel}" ]]; then
    ((has_grammar == 1)) || die "signed ISO kernel uses \${live_kernel} without its live_kernel/live_initrd definitions"
    ((live_call_count == 1 && initrd_count == 0)) ||
      die "variable live kernel must pair with live_initrd in the signed ISO"
    ((ISO_HAS_T2_BRANCH == 1)) || die "signed ISO lacks the linux-t2 live_initrd branch"
    KERNEL_PATH="$ISO_DEFAULT_KERNEL_PATH"
    INITRD_PATHS=("${ISO_DEFAULT_INITRD_PATHS[@]}")
  elif [[ "$kernel_suffix" == *\$* || "$kernel_suffix" == *\{* || "$kernel_suffix" == *\}* ]]; then
    die "unsupported variable kernel path in signed ISO: $kernel_token"
  else
    ((has_grammar == 0)) || die "signed ISO defines live_kernel/live_initrd but the target entry does not use them"
    ((live_call_count == 0 && initrd_count == 1)) ||
      die "literal kernel must pair with a literal initrd in the signed ISO"
    KERNEL_PATH="/arch/boot/$arch/vmlinuz-$kernel_suffix"
    ISO_KERNEL_BRANCHES=("literal")
  fi
  safe_iso_path "$KERNEL_PATH" || die "unsafe kernel path in signed ISO: $KERNEL_PATH"
  require_iso_file "$KERNEL_PATH" "kernel"
  [[ "$(iso_file_size "$KERNEL_PATH" "kernel")" -gt 0 ]]

  if ((has_grammar == 1)); then
    require_iso_file "$ISO_DEFAULT_KERNEL_PATH" "default kernel"
    require_iso_file "${ISO_DEFAULT_INITRD_PATHS[0]}" "default initrd"
    [[ "$(iso_file_size "$ISO_DEFAULT_KERNEL_PATH" "default kernel")" -gt 0 ]]
    [[ "$(iso_file_size "${ISO_DEFAULT_INITRD_PATHS[0]}" "default initrd")" -gt 0 ]]
    if ((ISO_HAS_T2_BRANCH == 1)); then
      require_iso_file "$ISO_T2_KERNEL_PATH" "T2 kernel"
      require_iso_file "${ISO_T2_INITRD_PATHS[0]}" "T2 initrd"
      [[ "$(iso_file_size "$ISO_T2_KERNEL_PATH" "T2 kernel")" -gt 0 ]]
      [[ "$(iso_file_size "${ISO_T2_INITRD_PATHS[0]}" "T2 initrd")" -gt 0 ]]
    fi
  fi

  if ((initrd_count == 1)); then
    IFS=' ' read -r -a initrd_tokens <<<"$initrd_line"
    [[ "${initrd_tokens[0]}" == "initrd" || "${initrd_tokens[0]}" == "initrdefi" ]] ||
      die "unexpected loopback initrd command"
    ((${#initrd_tokens[@]} >= 2)) || die "loopback initrd command is incomplete"
    INITRD_PATHS=()
    for initrd_token in "${initrd_tokens[@]:1}"; do
      safe_iso_path "$initrd_token" || die "unsafe initrd path in signed ISO: $initrd_token"
      require_iso_file "$initrd_token" "initrd"
      [[ "$(iso_file_size "$initrd_token" "initrd")" -gt 0 ]]
      INITRD_PATHS+=("$initrd_token")
    done
  fi

  validate_root_image_chain "$basedir" "$arch"
}

select_host_kernel() {
  local vendor="$1"

  [[ "$ISO_ARCH" == x86_64 ]] ||
    die "cannot boot a $ISO_ARCH ISO through x86-64 GRUB; choose the x86 release"
  if ((ISO_HAS_T2_BRANCH == 1)) && [[ "$vendor" == "Apple Inc." ]]; then
    KERNEL_PATH="$ISO_T2_KERNEL_PATH"
    INITRD_PATHS=("${ISO_T2_INITRD_PATHS[@]}")
    ISO_LIVE_KERNEL="$ISO_T2_KERNEL"
  fi
}

inspect_signed_iso() {
  ISO_MOUNT="$(mktemp -d "$STATE_DIR/iso-mount.XXXXXX")"
  mount -o loop,ro,nodev,nosuid,noexec -- "$STAGED_ISO" "$ISO_MOUNT"
  parse_loopback_config
  if ((USB_MODE == 0)); then
    select_host_kernel "$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null || true)"
  fi
  log "release   ${ISO_RELEASE_NAME:-$(basename -- "$STAGED_ISO")}"
  log "ISO mode  $ISO_BOOT_MODE (arch=$ISO_ARCH, kernel branch=${ISO_LIVE_KERNEL:-literal})"
  log "live      $KERNEL_PATH + ${INITRD_PATHS[*]} (branches: ${ISO_KERNEL_BRANCHES[*]})"
  if ((ISO_HAS_T2_BRANCH == 1)); then
    log "T2 branch $ISO_T2_KERNEL on Apple SMBIOS: $ISO_T2_KERNEL_PATH + ${ISO_T2_INITRD_PATHS[*]}"
  fi
  if [[ -n "$ISO_ROOT_IMAGE_PATH" ]]; then
    log "root      $ISO_ROOT_IMAGE_PATH ($ISO_ROOT_IMAGE_BYTES bytes, checksum $(basename -- "$ISO_ROOT_CHECKSUM_PATH"))"
  else
    log "root      $ISO_AIROOTFS_PATH ($ROOT_IMAGE_BYTES bytes; legacy no omarchy-root.sfs)"
  fi
  if [[ -n "$ISO_AIROOTFS_SHA512_PATH" ]]; then
    log "checksums airootfs.sha512 verified"
  fi
  if [[ -n "$ISO_ROOT_CHECKSUM_PATH" ]]; then
    log "checksums $ISO_ROOT_CHECKSUM_PATH chain verified"
  fi
  umount -- "$ISO_MOUNT"
  rmdir -- "$ISO_MOUNT"
  ISO_MOUNT=""
}

evaluate_ram_budget() {
  local mem_kib="$1"
  local available_kib="$2"
  local required_kib=""
  local mem_gib=""
  local required_gib=""
  local mem_mib=""
  local available_mib=""

  [[ "$mem_kib" =~ ^[0-9]+$ ]] || die "internal error: invalid MemTotal value"
  [[ "$available_kib" =~ ^[0-9]+$ ]] || die "internal error: invalid MemAvailable value"

  case "$ISO_BOOT_MODE" in
    legacy)
      required_kib=$(((ROOT_IMAGE_BYTES + 1023) / 1024 + 2 * 1024 * 1024))
      mem_gib="$(awk -v kib="$mem_kib" 'BEGIN { printf "%.1f", kib / 1024 / 1024 }')"
      required_gib="$(awk -v kib="$required_kib" 'BEGIN { printf "%.1f", kib / 1024 / 1024 }')"
      if ((mem_kib <= required_kib)); then
        show_usb_candidates >&2
        die "copy-to-RAM needs more than ${required_gib} GiB for this ISO; host has ${mem_gib} GiB. A USB drive cannot act as RAM. To create boot media instead, rerun with --usb /dev/disk/by-id/usb-DEVICE."
      fi
      log "RAM       ${mem_gib} GiB (copy-to-RAM minimum for this ISO: >${required_gib} GiB)"
      ;;
    streaming)
      mem_mib=$((mem_kib / 1024))
      available_mib=$((available_kib / 1024))
      if ((mem_kib < STREAMING_INSTALL_MIB * 1024 || available_kib < STREAMING_PRETOUCH_MIB * 1024)); then
        die "streaming live mode (copytoram=n) needs at least ${STREAMING_INSTALL_MIB} MiB total RAM and ${STREAMING_PRETOUCH_MIB} MiB available; host has ${mem_mib} MiB total and ${available_mib} MiB available. Close memory-heavy applications and retry."
      fi
      log "RAM       ${mem_mib} MiB total / ${available_mib} MiB available (streaming minimum: >=${STREAMING_INSTALL_MIB} MiB total, >=${STREAMING_PRETOUCH_MIB} MiB available)"
      ;;
    *)
      die "internal error: invalid ISO boot mode for RAM check: ${ISO_BOOT_MODE:-unset}"
      ;;
  esac
}

check_ram() {
  local mem_kib=""
  local available_kib=""

  mem_kib="$(awk '/^MemTotal:/ { print $2; exit }' /proc/meminfo)"
  available_kib="$(awk '/^MemAvailable:/ { print $2; exit }' /proc/meminfo)"
  [[ "$mem_kib" =~ ^[0-9]+$ ]] || die "could not read total RAM"
  [[ "$available_kib" =~ ^[0-9]+$ ]] || die "could not read available RAM"
  evaluate_ram_budget "$mem_kib" "$available_kib"
}

show_usb_candidates() {
  local stable_path=""
  local device=""
  local details=""

  warn "stable whole-USB paths to inspect (the selected disk must be empty):"
  shopt -s nullglob
  for stable_path in /dev/disk/by-id/usb-*; do
    [[ "$stable_path" == *-part[0-9]* ]] && continue
    device="$(readlink -f -- "$stable_path")"
    details="$(lsblk -dn -o SIZE,MODEL,SERIAL,TRAN,RM,TYPE,MOUNTPOINTS -- "$device" 2>/dev/null || true)"
    [[ "$details" == *" usb "* && "$details" == *" 1 disk"* ]] || continue
    printf '  %s -> %s %s\n' "$stable_path" "$device" "$details"
  done
  shopt -u nullglob
}

device_contains_source() {
  local device="$1"
  local source="$2"
  local canonical_source=""
  local source_output=""
  local ancestors_output=""
  local ancestor=""

  source="${source%%\[*}"
  if [[ "$source" != /dev/* ]]; then
    [[ -e "$source" ]] || return 2
    source_output="$(findmnt -n -o SOURCE --target "$source" 2>/dev/null)" || return 2
    source="${source_output%%\[*}"
  fi
  canonical_source="$(readlink -f -- "$source")" || return 2
  [[ -b "$canonical_source" ]] || return 2
  ancestors_output="$(lsblk -srpno NAME -- "$canonical_source" 2>/dev/null)" || return 2
  [[ -n "$ancestors_output" ]] || return 2
  while IFS= read -r ancestor; do
    [[ -n "$ancestor" ]] || continue
    ancestor="$(readlink -f -- "$ancestor")" || return 2
    [[ "$ancestor" == "$device" ]] && return 0
  done <<<"$ancestors_output"
  return 1
}

verify_usb_device() {
  local requested="$1"
  local require_empty="$2"
  local device=""
  local type=""
  local transport=""
  local removable=""
  local readonly=""
  local mounted=""
  local protected_path=""
  local protected_source=""
  local swap_source=""
  local usb_properties=""
  local serial=""
  local block_node=""
  local block_name=""
  local block_nodes_output=""
  local block_nodes=()
  local block_fstype=""
  local signatures=""
  local relationship_status=0
  local btrfs_dev_file=""
  local btrfs_dev=""
  local block_dev=""
  local holders=()

  VERIFIED_USB_DEVICE=""
  [[ "$require_empty" == 0 || "$require_empty" == 1 || "$require_empty" == 2 ]] ||
    die "internal error: invalid USB emptiness policy"
  [[ "$requested" == /dev/disk/by-id/usb-* ]] || die "--usb requires a stable /dev/disk/by-id/usb-* whole-disk path"
  device="$(readlink -f -- "$requested")" || die "could not resolve USB target: $requested"
  [[ -b "$device" ]] || die "USB target is not a block device: $requested"

  type="$(lsblk -dn -o TYPE -- "$device" 2>/dev/null)" || die "could not read USB device type: $device"
  transport="$(lsblk -dn -o TRAN -- "$device" 2>/dev/null)" || die "could not read USB transport: $device"
  removable="$(lsblk -dn -o RM -- "$device" 2>/dev/null)" || die "could not read USB removable flag: $device"
  readonly="$(lsblk -dn -o RO -- "$device" 2>/dev/null)" || die "could not read USB read-only flag: $device"
  [[ "$type" == "disk" ]] || die "USB target must be a whole disk, not a partition: $device"
  [[ "$transport" == "usb" && "$removable" == 1 ]] ||
    die "refusing non-USB or non-removable target: $device (TRAN=${transport:-unknown}, RM=${removable:-unknown})"
  [[ "$readonly" == 0 ]] || die "USB target is read-only: $device"

  need udevadm
  usb_properties="$(udevadm info --query=property --name "$device" 2>/dev/null)" || die "could not read USB identity: $device"
  grep -Fqx 'ID_BUS=usb' <<<"$usb_properties" || die "udev does not identify the target as USB: $device"
  serial="$(awk -F= '$1 == "ID_SERIAL_SHORT" { print $2; exit }' <<<"$usb_properties")"
  [[ -n "$serial" ]] || die "USB target has no stable serial identity: $device"

  [[ -n "$ACTIVE_BOOT_DISK" ]] || die "active UEFI boot disk was not resolved; USB target safety cannot be proven"
  [[ "$device" != "$ACTIVE_BOOT_DISK" ]] || die "refusing to overwrite the disk containing the active UEFI bootloader: $device"

  block_nodes_output="$(lsblk -nrpo NAME -- "$device" 2>/dev/null)" || die "could not enumerate USB disk and partitions: $device"
  mapfile -t block_nodes <<<"$block_nodes_output"
  ((${#block_nodes[@]} >= 1)) || die "USB target enumeration returned no block devices: $device"
  [[ "$(readlink -f -- "${block_nodes[0]}")" == "$device" ]] || die "USB target enumeration did not start at the selected whole disk"

  for block_node in "${block_nodes[@]}"; do
    [[ -n "$block_node" ]] || die "USB target enumeration returned an empty block-device name"
    block_name="${block_node##*/}"
    holders=()
    shopt -s nullglob
    holders=("/sys/class/block/$block_name/holders/"*)
    shopt -u nullglob
    ((${#holders[@]} == 0)) || die "USB target or a child partition participates in another block-storage stack: $block_node"
  done

  shopt -s nullglob
  for btrfs_dev_file in /sys/fs/btrfs/*/devices/*/dev; do
    btrfs_dev="$(<"$btrfs_dev_file")" || die "could not inspect active Btrfs membership: $btrfs_dev_file"
    [[ "$btrfs_dev" =~ ^[0-9]+:[0-9]+$ ]] || die "invalid active Btrfs device identity: $btrfs_dev_file"
    for block_node in "${block_nodes[@]}"; do
      block_name="${block_node##*/}"
      block_dev="$(<"/sys/class/block/$block_name/dev")" || die "could not inspect block identity for $block_node"
      [[ "$block_dev" != "$btrfs_dev" ]] ||
        die "USB target participates in an active Btrfs filesystem: $block_node"
    done
  done
  shopt -u nullglob

  while IFS=$' \t' read -r swap_source _; do
    [[ "$swap_source" == "Filename" ]] && continue
    if device_contains_source "$device" "$swap_source"; then
      die "USB target contains active swap; disable it first: $device"
    else
      relationship_status=$?
      ((relationship_status == 1)) || die "could not compare USB target with active swap $swap_source"
    fi
  done </proc/swaps

  mounted="$(lsblk -nrpo MOUNTPOINTS -- "$device" 2>/dev/null | tr -d '[:space:]')" ||
    die "could not inspect USB mount state: $device"
  [[ -z "$mounted" ]] || die "USB target or one of its partitions is mounted; unmount it first: $device"

  for protected_path in / /boot /boot/efi /home "$SCRIPT_DIR" "$STATE_DIR" "$STAGED_ISO"; do
    [[ -e "$protected_path" ]] || continue
    protected_source="$(findmnt -n -o SOURCE --target "$protected_path" 2>/dev/null)" ||
      die "could not resolve protected storage path: $protected_path"
    [[ -n "$protected_source" ]] || die "protected storage path has no source: $protected_path"
    if device_contains_source "$device" "$protected_source"; then
      die "refusing to overwrite $device because it backs $protected_path"
    else
      relationship_status=$?
      ((relationship_status == 1)) || die "could not compare USB target with storage backing $protected_path"
    fi
  done

  if ((require_empty == 1)); then
    ((${#block_nodes[@]} == 1)) ||
      die "USB target is not empty: remove its partitions with a disk utility, then reconnect it"
    for block_node in "${block_nodes[@]}"; do
      block_fstype="$(lsblk -dn -o FSTYPE -- "$block_node" 2>/dev/null)" ||
        die "could not inspect filesystem signatures on $block_node"
      [[ -z "$block_fstype" ]] || die "USB target is not empty ($block_node contains $block_fstype)"
      signatures="$(wipefs --no-act --noheadings --output TYPE -- "$block_node" 2>/dev/null)" ||
        die "could not inspect on-disk signatures on $block_node"
      [[ -z "${signatures//[[:space:]]/}" ]] ||
        die "USB target is not empty ($block_node contains an on-disk signature)"
    done
  elif ((require_empty == 2)); then
    # Recovery from a launcher-owned interrupted write: the marker and prefix
    # hash are checked by the caller. Only a single whole disk with no
    # filesystem and no partitions qualifies; unrelated partition tables or
    # filesystem signatures are still refused.
    ((${#block_nodes[@]} == 1)) ||
      die "USB target has partitions or child devices; refusing partial-write recovery"
    block_node="${block_nodes[0]}"
    block_fstype="$(lsblk -dn -o FSTYPE -- "$block_node" 2>/dev/null)" ||
      die "could not inspect filesystem signatures on $block_node"
    [[ -z "$block_fstype" || "$block_fstype" == "iso9660" ]] ||
      die "USB target is not empty ($block_node contains $block_fstype); refusing partial-write recovery"
    signatures="$(wipefs --no-act --noheadings --output TYPE -- "$block_node" 2>/dev/null)" ||
      die "could not inspect on-disk signatures on $block_node"
    while IFS= read -r signature_type; do
      [[ -n "$signature_type" ]] || continue
      case "$signature_type" in
        iso9660 | gpt | PMBR) ;;
        *) die "USB target contains an unrelated on-disk signature ($signature_type); refusing partial-write recovery" ;;
      esac
    done <<<"$signatures"
  fi

  VERIFIED_USB_DEVICE="$device"
}

usb_identity_tuple() {
  local stable_path="$1"
  local device="$2"
  local properties=""
  local serial=""
  local id_path=""
  local sysfs_path=""
  local stable_device=""
  local device_number=""
  local device_bytes=""

  stable_device="$(readlink -f -- "$stable_path")" || return 1
  [[ "$stable_device" == "$device" ]] || return 1
  properties="$(udevadm info --query=property --name "$device" 2>/dev/null)" || return 1
  serial="$(awk -F= '$1 == "ID_SERIAL_SHORT" { print $2; exit }' <<<"$properties")"
  id_path="$(awk -F= '$1 == "ID_PATH" { print $2; exit }' <<<"$properties")"
  [[ -n "$serial" && -n "$id_path" ]] || return 1
  sysfs_path="$(readlink -f -- "/sys/class/block/${device##*/}/device")" || return 1
  device_number="$(stat -c '%t:%T' -- "$device")" || return 1
  device_bytes="$(blockdev --getsize64 "$device")" || return 1
  printf '%s|%s|%s|%s|%s|%s|%s\n' \
    "$stable_path" "$stable_device" "$serial" "$id_path" "$sysfs_path" \
    "$device_number" "$device_bytes"
}

usb_partial_marker_file() {
  printf '%s/usb-partial\n' "$STATE_DIR"
}

usb_marker_prefix_sha256() {
  local path="$1"
  local bytes="$2"
  local length="$3"

  head -c "$length" -- "$path" | sha256sum | awk '{ print $1 }'
}

validate_usb_alignment() {
  local iso_bytes="$1"
  local device="$2"
  local logical_sector=""
  local physical_sector=""

  [[ "$iso_bytes" =~ ^[0-9]+$ && "$iso_bytes" -gt 0 ]] ||
    die "could not validate USB alignment for an invalid ISO size"
  logical_sector="$(blockdev --getss "$device" 2>/dev/null)" ||
    die "could not read the selected USB device logical sector size: $device"
  physical_sector="$(blockdev --getpbsz "$device" 2>/dev/null)" ||
    die "could not read the selected USB device physical sector size: $device"
  [[ "$logical_sector" =~ ^(512|2048|4096)$ ]] ||
    die "refusing USB device with unsupported logical sector size (${logical_sector:-unknown}): $device"
  [[ "$physical_sector" =~ ^(512|2048|4096)$ ]] ||
    die "refusing USB device with unsupported physical sector size (${physical_sector:-unknown}): $device"
  ((iso_bytes % logical_sector == 0)) ||
    die "ISO size $iso_bytes bytes is not aligned to the USB logical sector size $logical_sector; refusing to write"
  ((iso_bytes % physical_sector == 0)) ||
    die "ISO size $iso_bytes bytes is not aligned to the USB physical sector size $physical_sector; refusing to write"
  ((iso_bytes % 2048 == 0)) ||
    die "ISO size $iso_bytes bytes is not aligned to ISO9660 logical sectors (2048 bytes); refusing to write"
}

load_usb_partial_marker() {
  local marker=""
  local key=""
  local value=""
  local seen_version=0
  local seen_identity=0
  local seen_iso_sha256=0
  local seen_iso_bytes=0
  local seen_prefix=0

  marker="$(usb_partial_marker_file)"
  USB_PARTIAL_MARKER_PRESENT=0
  USB_PARTIAL_MARKER_IDENTITY=""
  USB_PARTIAL_MARKER_ISO_SHA256=""
  USB_PARTIAL_MARKER_ISO_BYTES=""
  USB_PARTIAL_MARKER_PREFIX_SHA256=""
  [[ -e "$marker" || -L "$marker" ]] || return 0
  [[ -f "$marker" && ! -L "$marker" ]] ||
    die "USB partial-write marker must be a regular non-symlink file: $marker"
  # main requires EUID 0. Sourced tests use a private, caller-owned state directory.
  [[ "$(stat -c '%u:%a' -- "$marker")" == "$EUID:600" ]] ||
    die "USB partial-write marker must be root-owned mode 0600: $marker"
  while IFS='=' read -r key value; do
    [[ -n "$key" && -n "$value" ]] ||
      die "USB partial-write marker contains an empty key or value"
    case "$key" in
      version)
        ((seen_version == 0)) || die "USB partial-write marker repeats version"
        [[ "$value" == "1" ]] || die "USB partial-write marker has an unsupported version"
        seen_version=1
        ;;
      identity)
        ((seen_identity == 0)) || die "USB partial-write marker repeats identity"
        [[ "$value" != *$'\n'* ]] || die "USB partial-write marker has an unsafe identity"
        USB_PARTIAL_MARKER_IDENTITY="$value"
        seen_identity=1
        ;;
      iso_sha256)
        ((seen_iso_sha256 == 0)) || die "USB partial-write marker repeats iso_sha256"
        [[ "$value" =~ ^[a-f0-9]{64}$ ]] || die "USB partial-write marker has an invalid ISO SHA-256"
        USB_PARTIAL_MARKER_ISO_SHA256="$value"
        seen_iso_sha256=1
        ;;
      iso_bytes)
        ((seen_iso_bytes == 0)) || die "USB partial-write marker repeats iso_bytes"
        [[ "$value" =~ ^[0-9]+$ && "$value" -gt 0 ]] ||
          die "USB partial-write marker has an invalid ISO size"
        USB_PARTIAL_MARKER_ISO_BYTES="$value"
        seen_iso_bytes=1
        ;;
      original_prefix_sha256)
        ((seen_prefix == 0)) || die "USB partial-write marker repeats original_prefix_sha256"
        [[ "$value" =~ ^[a-f0-9]{64}$ ]] ||
          die "USB partial-write marker has an invalid original prefix SHA-256"
        USB_PARTIAL_MARKER_PREFIX_SHA256="$value"
        seen_prefix=1
        ;;
      *) die "USB partial-write marker contains an unknown key: $key" ;;
    esac
  done <"$marker"
  ((seen_version == 1 && seen_identity == 1 && seen_iso_sha256 == 1 && \
  seen_iso_bytes == 1 && seen_prefix == 1)) ||
    die "USB partial-write marker is incomplete"
  USB_PARTIAL_MARKER_PRESENT=1
}

write_usb_partial_marker() {
  local identity="$1"
  local iso_sha256="$2"
  local iso_bytes="$3"
  local original_prefix_sha256="$4"
  local marker=""
  local marker_temp=""

  marker="$(usb_partial_marker_file)"
  marker_temp="$(mktemp "$STATE_DIR/usb-partial.XXXXXX")" ||
    die "could not create a USB partial-write ownership marker"
  TEMP_PATHS+=("$marker_temp")
  {
    printf 'version=1\n'
    printf 'identity=%s\n' "$identity"
    printf 'iso_sha256=%s\n' "$iso_sha256"
    printf 'iso_bytes=%s\n' "$iso_bytes"
    printf 'original_prefix_sha256=%s\n' "$original_prefix_sha256"
  } >"$marker_temp" || die "could not write the USB partial-write ownership marker"
  chmod 0600 -- "$marker_temp" || die "could not secure the USB partial-write ownership marker"
  sync -f "$marker_temp" || die "could not durably write the USB partial-write ownership marker"
  mv -fT -- "$marker_temp" "$marker" ||
    die "could not publish the USB partial-write ownership marker"
  sync -f "$STATE_DIR" ||
    die "could not durably publish the USB partial-write ownership marker"
  USB_PARTIAL_MARKER_PATH="$marker"
}

remove_usb_partial_marker() {
  local marker=""

  marker="$(usb_partial_marker_file)"
  [[ -e "$marker" || -L "$marker" ]] || {
    USB_PARTIAL_MARKER_PATH=""
    return 0
  }
  [[ -f "$marker" && ! -L "$marker" && "$(stat -c '%u:%a' -- "$marker")" == "0:600" ]] ||
    die "USB write completed, but an unsafe partial-write marker was left untouched: $marker"
  rm -f -- "$marker" || die "USB write completed, but the partial-write marker could not be removed"
  sync -f "$STATE_DIR" ||
    die "USB write completed, but partial-write marker removal could not be durably synced"
  USB_PARTIAL_MARKER_PATH=""
}

check_usb_partial_ownership() {
  local iso_bytes=""

  USB_OWNED_PARTIAL_RECOVERY=0
  load_usb_partial_marker
  ((USB_PARTIAL_MARKER_PRESENT == 1)) || return 0
  [[ "$USB_PARTIAL_MARKER_ISO_SHA256" == "$ISO_SHA256" ]] ||
    die "an unresolved partial USB write exists for a different ISO; rerun with that ISO or resolve the marked device first"
  iso_bytes="$(stat -c '%s' -- "$STAGED_ISO")" || die "could not read staged ISO size"
  [[ "$USB_PARTIAL_MARKER_ISO_BYTES" == "$iso_bytes" ]] ||
    die "an unresolved partial USB write exists for an ISO of a different size"
  [[ "$USB_PARTIAL_MARKER_IDENTITY" == "$USB_DEVICE|"* ]] ||
    die "an unresolved partial USB write exists for a different device: ${USB_PARTIAL_MARKER_IDENTITY%%|*}"
  USB_OWNED_PARTIAL_RECOVERY=1
}

verify_usb_partial_media() {
  local identity="$1"
  local device="$2"
  local iso_bytes=""
  local prefix_bytes=""
  local current_prefix_sha256=""
  local iso_prefix_sha256=""

  ((USB_OWNED_PARTIAL_RECOVERY == 1)) || return 0
  [[ "$identity" == "$USB_PARTIAL_MARKER_IDENTITY" ]] ||
    die "the USB partial-write ownership marker does not match the selected device identity"
  iso_bytes="$(stat -c '%s' -- "$STAGED_ISO")" || die "could not read staged ISO size"
  prefix_bytes=$((iso_bytes < 1048576 ? iso_bytes : 1048576))
  current_prefix_sha256="$(usb_marker_prefix_sha256 "$device" "$iso_bytes" "$prefix_bytes")" ||
    die "could not read the selected USB media prefix for partial-write recovery"
  iso_prefix_sha256="$(usb_marker_prefix_sha256 "$STAGED_ISO" "$iso_bytes" "$prefix_bytes")" ||
    die "could not read the staged ISO prefix for partial-write recovery"
  [[ "$current_prefix_sha256" == "$iso_prefix_sha256" ||
    "$current_prefix_sha256" == "$USB_PARTIAL_MARKER_PREFIX_SHA256" ]] ||
    die "the selected USB media no longer matches its owned partial-write marker; refusing to overwrite unrelated media"
}

confirm_usb_write() {
  local device="$1"
  local description="$2"
  local answer=""

  cat <<EOF >&2

!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!
  USB ERASE CONFIRMATION
!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!

  Target: $device
  Device: $description

  This disk passed the empty-media checks. Raw writing will overwrite any
  unrecognized bytes on it. The active boot disk is not used as the target.

!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!

EOF

  [[ -t 0 ]] || die "USB writes require an interactive terminal and cannot be confirmed through redirected input"
  read -r -p "Type WIPE $device to continue: " answer
  [[ "$answer" == "WIPE $device" ]] || die "USB write cancelled before changing the device"
}

write_usb_media() {
  local device=""
  local identity_before=""
  local identity_after=""
  local description=""
  local iso_bytes=""
  local device_bytes=""
  local written_sha256=""
  local usb_properties=""
  local serial=""
  local fd_path=""
  local fd_device_number=""
  local selected_device_number=""
  local require_empty=1
  local prefix_bytes=""
  local original_prefix_sha256=""

  need blockdev
  need dd
  need head
  need wipefs

  check_usb_partial_ownership
  if ((USB_OWNED_PARTIAL_RECOVERY == 1)); then
    require_empty=2
    warn "recovering a launcher-owned interrupted USB write for $USB_DEVICE; unrelated media will still be refused"
  fi
  verify_usb_device "$USB_DEVICE" "$require_empty"
  device="$VERIFIED_USB_DEVICE"
  identity_before="$(usb_identity_tuple "$USB_DEVICE" "$device")" || die "could not record the selected USB identity"
  if ((USB_OWNED_PARTIAL_RECOVERY == 1)); then
    verify_usb_partial_media "$identity_before" "$device"
  fi
  usb_properties="$(udevadm info --query=property --name "$device" 2>/dev/null)" || die "could not reread selected USB identity"
  serial="$(awk -F= '$1 == "ID_SERIAL_SHORT" { print $2; exit }' <<<"$usb_properties")"
  description="$(lsblk -dn -o SIZE,MODEL,TRAN -- "$device" 2>/dev/null | tr -cd '[:print:]' | cut -c 1-120)" ||
    die "could not describe selected USB device"
  description="$description serial=$(tr -cd '[:alnum:]_.:-' <<<"$serial" | cut -c 1-64)"
  iso_bytes="$(stat -c '%s' -- "$STAGED_ISO")" || die "could not read staged ISO size"
  device_bytes="$(blockdev --getsize64 "$device")" || die "could not read selected USB size"
  [[ "$iso_bytes" =~ ^[0-9]+$ && "$device_bytes" =~ ^[0-9]+$ ]] || die "could not determine ISO or USB size"
  ((device_bytes >= iso_bytes)) || die "USB device is smaller than the verified ISO"
  validate_usb_alignment "$iso_bytes" "$device"

  confirm_usb_write "$device" "$description"

  verify_usb_device "$USB_DEVICE" "$require_empty"
  device="$VERIFIED_USB_DEVICE"
  identity_after="$(usb_identity_tuple "$USB_DEVICE" "$device")" || die "could not revalidate selected USB identity"
  [[ "$identity_after" == "$identity_before" ]] || die "USB device identity changed before the write"
  if ((USB_OWNED_PARTIAL_RECOVERY == 1)); then
    verify_usb_partial_media "$identity_after" "$device"
  fi

  exec {USB_LOCK_FD}<>"$device"
  flock -n "$USB_LOCK_FD" || die "USB device is busy: $device"
  verify_usb_device "$USB_DEVICE" "$require_empty"
  [[ "$VERIFIED_USB_DEVICE" == "$device" ]] || die "USB device changed while acquiring the write lock"
  fd_path="/proc/self/fd/$USB_LOCK_FD"
  fd_device_number="$(stat -Lc '%t:%T' -- "$fd_path")" || die "could not identify locked USB descriptor"
  selected_device_number="$(stat -c '%t:%T' -- "$device")" || die "could not re-identify selected USB device"
  [[ "$fd_device_number" == "$selected_device_number" ]] ||
    die "USB device identity changed while acquiring the write lock"
  [[ "$(blockdev --getsize64 "$fd_path")" == "$device_bytes" ]] ||
    die "USB capacity changed while acquiring the write lock"
  identity_after="$(usb_identity_tuple "$USB_DEVICE" "$device")" || die "could not validate locked USB identity"
  [[ "$identity_after" == "$identity_before" ]] || die "USB identity changed while acquiring the write lock"
  if ((USB_OWNED_PARTIAL_RECOVERY == 1)); then
    verify_usb_partial_media "$identity_after" "$fd_path"
  fi
  prefix_bytes=$((iso_bytes < 1048576 ? iso_bytes : 1048576))
  original_prefix_sha256="$(usb_marker_prefix_sha256 "$fd_path" "$iso_bytes" "$prefix_bytes")" ||
    die "could not fingerprint the USB media prefix before writing"
  write_usb_partial_marker "$identity_after" "$ISO_SHA256" "$iso_bytes" "$original_prefix_sha256"
  USB_WRITE_STARTED=1
  log "writing verified ISO to $device"
  dd if="$STAGED_ISO" of="$fd_path" bs=4M iflag=fullblock conv=fsync status=progress
  blockdev --flushbufs "$fd_path" || die "could not flush the written USB device"

  log "verifying USB contents (this reads the ISO-sized region back)"
  written_sha256="$(head -c "$iso_bytes" -- "$fd_path" | sha256sum | awk '{ print $1 }')"
  [[ "$written_sha256" == "$ISO_SHA256" ]] || die "USB read-back verification failed; do not boot this device"
  identity_after="$(usb_identity_tuple "$USB_DEVICE" "$device")" || die "USB identity disappeared during read-back verification"
  [[ "$identity_after" == "$identity_before" ]] || die "USB identity changed during read-back verification"
  remove_usb_partial_marker
  USB_WRITE_COMPLETE=1

  log "verified  USB bytes match SHA-256 $ISO_SHA256"
  log "ready     reboot and choose $description from the firmware one-time boot menu"
  warn "the USB is boot media, not extra RAM; the installer will run directly from it"
}

join_absolute_paths() {
  local left="$1"
  local right="$2"

  if [[ "$left" == "/" ]]; then
    printf '/%s\n' "${right#/}"
  else
    printf '%s/%s\n' "${left%/}" "${right#/}"
  fi
}

inspect_iso_storage() {
  local source=""
  local filesystem=""
  local mount_target=""
  local filesystem_root=""
  local relative_path=""
  local abstraction=""
  local partmap=""
  local btrfs_devices=""
  local source_device=""
  local uuid_devices_output=""
  local uuid_device=""
  local uuid_devices=()

  source="$(findmnt -n -o SOURCE --target "$STAGED_ISO")" || die "could not find ISO source device"
  filesystem="$(findmnt -n -o FSTYPE --target "$STAGED_ISO")" || die "could not find ISO filesystem"
  mount_target="$(findmnt -n -o TARGET --target "$STAGED_ISO")" || die "could not find ISO mountpoint"
  filesystem_root="$(findmnt -n -o FSROOT --target "$STAGED_ISO")" || die "could not find ISO filesystem root"
  [[ "$STAGED_ISO" == "$mount_target" || "$STAGED_ISO" == "$mount_target/"* || "$mount_target" == "/" ]] ||
    die "ISO path is outside its reported mountpoint"
  relative_path="${STAGED_ISO#"$mount_target"}"
  relative_path="/${relative_path#/}"

  case "$filesystem" in
    ext2 | ext3 | ext4 | xfs | btrfs) ;;
    *)
      die "ISO staging filesystem is unsupported: $filesystem (use plain ext4, XFS, or single-device Btrfs)"
      ;;
  esac
  plain_storage_source "$STAGED_ISO" "staged ISO"
  need blkid

  abstraction="$($GRUB_PROBE --target=abstraction "$STAGED_ISO" 2>/dev/null)" ||
    die "GRUB could not probe the staged ISO storage abstraction"
  [[ -z "$abstraction" ]] || die "ISO storage uses unsupported GRUB abstraction: $abstraction"
  GRUB_FS_MODULE="$($GRUB_PROBE --target=fs "$STAGED_ISO")" || die "GRUB could not identify the staged ISO filesystem"
  GRUB_FS_UUID="$($GRUB_PROBE --target=fs_uuid "$STAGED_ISO")" || die "GRUB could not identify the staged ISO filesystem UUID"
  partmap="$($GRUB_PROBE --target=partmap "$STAGED_ISO")" || die "GRUB could not identify the staged ISO partition map"
  partmap="${partmap%%$'\n'*}"

  [[ "$GRUB_FS_MODULE" =~ ^[a-z0-9_]+$ ]] || die "unsafe GRUB filesystem module: $GRUB_FS_MODULE"
  [[ "$GRUB_FS_UUID" =~ ^[A-Fa-f0-9-]{4,64}$ ]] || die "unsafe filesystem UUID: $GRUB_FS_UUID"
  [[ "$partmap" =~ ^[a-z0-9_]+$ ]] || die "unsafe GRUB partition map: $partmap"
  GRUB_PARTMAP_MODULE="part_$partmap"
  [[ "$filesystem_root" =~ ^/[A-Za-z0-9._+/@-]*$ ]] || die "unsupported filesystem-root path: $filesystem_root"

  uuid_devices_output="$(blkid -t "UUID=$GRUB_FS_UUID" -o device | sort -u)" ||
    die "could not enumerate every device with filesystem UUID $GRUB_FS_UUID"
  [[ -n "$uuid_devices_output" ]] || die "filesystem UUID $GRUB_FS_UUID was not found by blkid"
  mapfile -t uuid_devices <<<"$uuid_devices_output"
  ((${#uuid_devices[@]} == 1)) || die "filesystem UUID $GRUB_FS_UUID is not unique across attached block devices"
  source_device="${source%%\[*}"
  source_device="$(readlink -f -- "$source_device")" || die "could not resolve the staged ISO source device"
  uuid_device="$(readlink -f -- "${uuid_devices[0]}")" || die "could not resolve the filesystem UUID device"
  [[ "$uuid_device" == "$source_device" ]] ||
    die "filesystem UUID lookup does not resolve to the staged ISO device"

  GRUB_ISO_PATH="$(join_absolute_paths "$filesystem_root" "$relative_path")"
  INITRAMFS_ISO_PATH="$GRUB_ISO_PATH"
  INITRAMFS_IMG_FLAGS=""
  if [[ "$filesystem" == "btrfs" ]]; then
    need btrfs
    btrfs_devices="$(btrfs filesystem show --raw "$STAGED_ISO" 2>/dev/null |
      awk '/devid/ { count++ } END { print count + 0 }')" || die "could not inspect staged ISO Btrfs membership"
    [[ "$btrfs_devices" == 1 ]] || die "multi-device Btrfs ISO storage is unsupported"
    if [[ "$filesystem_root" != "/" ]]; then
      INITRAMFS_ISO_PATH="$relative_path"
      INITRAMFS_IMG_FLAGS="img_flags=subvol=${filesystem_root#/}"
    fi
  fi

  safe_iso_path "$GRUB_ISO_PATH" || die "unsafe GRUB ISO path: $GRUB_ISO_PATH"
  safe_iso_path "$INITRAMFS_ISO_PATH" || die "unsafe initramfs ISO path: $INITRAMFS_ISO_PATH"
  log "storage   $source ($filesystem, FSROOT=$filesystem_root)"
  log "GRUB ISO  UUID=$GRUB_FS_UUID:$GRUB_ISO_PATH"
  ISO_STORAGE_SOURCE="$source"
}

iso_disk_backing() {
  local source="${1:-}"
  local device=""
  local parent_output=""
  local parents=()
  local parent=""
  local device_type=""
  local seen=""

  source="${source%%\[*}"
  [[ -n "$source" ]] || return 1
  device="$(readlink -f -- "$source" 2>/dev/null)" || return 1
  [[ -b "$device" ]] || return 1
  seen="$device"
  while true; do
    parent_output="$(lsblk -dno PKNAME -- "$device")" || return 1
    mapfile -t parents < <(awk '
      {
        sub(/^[[:space:]]+/, "", $0)
        sub(/[[:space:]]+$/, "", $0)
        if ($0 != "") print
      }
    ' <<<"$parent_output")
    ((${#parents[@]} <= 1)) || return 1
    parent="${parents[0]-}"
    [[ -n "$parent" ]] || break
    [[ "$parent" =~ ^[A-Za-z0-9._-]+$ ]] || return 1
    device="/dev/$parent"
    [[ "$seen" != *":$device" && "$seen" != "$device" ]] || return 1
    seen="$seen:$device"
  done
  device_type="$(lsblk -dno TYPE -- "$device")" || return 1
  [[ "$device_type" == "disk" ]] || return 1
  printf '%s\n' "$device"
}

install_disk_candidates() {
  local exclude="${1:-}"
  local sysfs_root="${2:-/sys/block}"
  local name=""
  local type=""
  local size=""
  local removable=""
  local transport=""
  local number=0
  local external=0
  local disk_table=""
  local mmc_type=""
  local candidates=()

  disk_table="$(lsblk -dbpno NAME,TYPE,SIZE,RM,TRAN 2>/dev/null)" ||
    die "could not enumerate install target disks"
  while IFS=$' \t' read -r name type size removable transport; do
    [[ -n "$name" ]] || continue
    number=$((number + 1))
    [[ "$type" == "disk" ]] || continue
    [[ "$size" =~ ^[0-9]+$ && "$size" -gt 0 ]] || continue
    [[ "$name" != "$exclude" ]] || continue
    [[ "$name" =~ ^/dev/(sd|hd|vd|nvme|mmcblk|xv) ]] || continue
    [[ "$name" =~ ^/dev/mmcblk[0-9]+(boot[0-9]+|rpmb)$ ]] && continue
    external=0
    if [[ "$removable" == "1" || "$transport" == "usb" ]]; then
      external=1
    elif [[ -r "$sysfs_root/${name##*/}/device/type" ]]; then
      mmc_type="$(cat -- "$sysfs_root/${name##*/}/device/type" 2>/dev/null || true)"
      [[ "$mmc_type" == "SD" ]] && external=1
    fi
    candidates+=("$(printf '%s\t%06d\t%s' "$external" "$number" "$name")")
  done <<<"$disk_table"
  ((${#candidates[@]} == 0)) || printf '%s\n' "${candidates[@]}" |
    sort -k1,1n -k2,2n | cut -f3
}

require_streaming_target_disk() {
  local staging_disk=""
  local target_candidates=""

  [[ "$ISO_BOOT_MODE" == "streaming" ]] || return 0
  staging_disk="$(iso_disk_backing "${ISO_STORAGE_SOURCE:-$STAGED_ISO}")" ||
    die "streaming live mode (copytoram=n) could not resolve the whole disk backing the staged ISO; refusing to stage without proving the host disk is not the only installer target"
  target_candidates="$(install_disk_candidates "$staging_disk")" || die "streaming live mode could not enumerate installer target disks"
  if [[ -z "$target_candidates" ]]; then
    warn "the staged ISO lives on $staging_disk. Streaming live mode (copytoram=n) keeps that filesystem mounted, and the official installer excludes the boot-medium disk from install targets. No separate eligible target disk is attached."
    die "streaming live mode requires a separate target disk for installation; attach a second disk or use a USB target, then rerun. Refusing to stage an installer that would have no eligible install disk."
  fi
  log "targets   streaming mode excludes boot-medium disk $staging_disk; separate install target(s): $(printf '%s' "$target_candidates" | paste -sd' ' -)"
}

menu_linux_args() {
  local copytoram="$1"
  local initramfs_options="$2"
  local finished=()

  finished=("${ISO_KERNEL_ARGS[@]}")
  finished+=("img_dev=UUID=$GRUB_FS_UUID" "img_loop=$INITRAMFS_ISO_PATH")
  [[ -z "$INITRAMFS_IMG_FLAGS" ]] || finished+=("$INITRAMFS_IMG_FLAGS")
  finished+=("earlymodules=loop")
  [[ -z "$copytoram" ]] || finished+=("copytoram=$copytoram")
  [[ -z "$initramfs_options" ]] || finished+=("initramfs_options=$initramfs_options")
  printf '%s\n' "${finished[@]}"
}

emit_menuentry() {
  local destination="$1"
  local initrd_args=()
  local path=""
  local kernel_args=()

  [[ -n "$KERNEL_PATH" && ${#INITRD_PATHS[@]} -gt 0 ]] ||
    die "internal error: cannot render menu entry without a parsed kernel and initrd"
  mapfile -t kernel_args < <(menu_linux_args "$ISO_COPYTORAM" "$ISO_INITRAMFS_OPTIONS")
  for path in "${INITRD_PATHS[@]}"; do
    initrd_args+=("(loop)$path")
  done

  {
    printf "menuentry '%s' --id '%s' {\n" "$MENU_TITLE" "$ENTRY_ID"
    printf '  insmod %s\n' "$GRUB_PARTMAP_MODULE"
    printf '  insmod %s\n' "$GRUB_FS_MODULE"
    printf "  search --no-floppy --fs-uuid --set=omarchy_iso '%s'\n" "$GRUB_FS_UUID"
    printf "  set isofile='%s'\n" "$GRUB_ISO_PATH"
    # shellcheck disable=SC2016 # These are GRUB variables, not shell variables.
    printf '  loopback loop ($omarchy_iso)$isofile\n'
    printf '  linux (loop)%s' "$KERNEL_PATH"
    printf ' %s' "${kernel_args[@]}"
    printf '\n'
    printf '  initrd'
    printf ' %s' "${initrd_args[@]}"
    printf '\n}\n'
  } >"$destination"
}

is_legacy_owned_script() {
  local file="$1"
  local menu_count=""

  [[ -f "$file" && ! -L "$file" ]] || return 1
  menu_count="$(grep -c '^[[:space:]]*menuentry ' "$file" || true)"
  [[ "$menu_count" == 1 ]] || return 1
  grep -Fq "$LEGACY_MARKER" "$file" &&
    grep -Fq 'copytoram=y' "$file" &&
    grep -Fq 'img_dev=/dev/disk/by-uuid/' "$file" &&
    grep -Fq 'loopback loop' "$file"
}

is_owned_script() {
  local file="$1"

  [[ -f "$file" && ! -L "$file" ]] || return 1
  root_controls_path "$file" || return 1
  grep -Fqx "$MANAGED_MARKER" "$file" || is_legacy_owned_script "$file"
}

managed_entry_count() {
  local config="$1"
  local count=""

  count="$(awk -v reserved="$ENTRY_ID" '
    function inspect(statement) {
      if (statement ~ /^[[:space:]]*menuentry([[:space:]]|$)/ && index(statement, reserved) != 0)
        count++
    }
    {
      line = $0
      if (continued)
        line = logical line
      if (line ~ /\\[[:space:]]*$/) {
        sub(/\\[[:space:]]*$/, "", line)
        logical = line
        continued = 1
        next
      }
      inspect(line)
      logical = ""
      continued = 0
    }
    END {
      if (continued)
        inspect(logical)
      print count + 0
    }
  ' "$config")" || return 2
  printf '%s\n' "$count"
}

refresh_grub() {
  local expected_state="$1"
  local refresh_log=""
  local config_temp=""
  local config_dir=""
  local config_backup=""
  local entry_count=""

  refresh_log="$(mktemp "$STATE_DIR/grub-refresh.XXXXXX")" || {
    warn "could not create a GRUB refresh log"
    return 1
  }
  TEMP_PATHS+=("$refresh_log")
  config_dir="$(dirname -- "$GRUB_CONFIG")" || {
    warn "could not resolve the GRUB config directory"
    return 1
  }
  config_temp="$(mktemp "$config_dir/.grub.cfg.XXXXXX")" || {
    warn "could not create a same-filesystem temporary GRUB config"
    return 1
  }
  TEMP_PATHS+=("$config_temp")
  config_backup="$(mktemp "$config_dir/.grub.cfg.backup.XXXXXX")" || {
    warn "could not create a same-filesystem GRUB config backup"
    return 1
  }
  TEMP_PATHS+=("$config_backup")

  if ! "$GRUB_MKCONFIG" -o "$config_temp" >"$refresh_log" 2>&1; then
    sed -n '1,160p' "$refresh_log" >&2
    return 1
  fi
  if ! "$GRUB_SCRIPT_CHECK" "$config_temp" >/dev/null 2>&1; then
    warn "new GRUB config failed syntax validation"
    return 1
  fi

  case "$expected_state" in
    present)
      entry_count="$(managed_entry_count "$config_temp")" || {
        warn "could not inspect the generated GRUB config"
        return 1
      }
      if [[ "$entry_count" != 1 ]] ||
        ! grep -Fq "menuentry '$MENU_TITLE' --id '$ENTRY_ID'" "$config_temp"; then
        warn "new GRUB config does not contain exactly one exact managed entry"
        return 1
      fi
      ;;
    absent)
      entry_count="$(managed_entry_count "$config_temp")" || {
        warn "could not inspect the generated GRUB config"
        return 1
      }
      if [[ "$entry_count" != 0 ]]; then
        warn "new GRUB config still contains the managed entry"
        return 1
      fi
      ;;
    *)
      die "internal error: invalid GRUB refresh expectation: $expected_state"
      ;;
  esac

  chown --reference="$GRUB_CONFIG" -- "$config_temp" || {
    warn "could not preserve GRUB config ownership"
    return 1
  }
  chmod --reference="$GRUB_CONFIG" -- "$config_temp" || {
    warn "could not preserve GRUB config permissions"
    return 1
  }
  if have selinuxenabled && selinuxenabled; then
    have chcon || {
      warn "SELinux is enabled but chcon is unavailable"
      return 1
    }
    chcon --reference="$GRUB_CONFIG" -- "$config_temp" || {
      warn "could not preserve the GRUB config SELinux context"
      return 1
    }
  fi
  cp --preserve=all -- "$GRUB_CONFIG" "$config_backup" || {
    warn "could not back up the current GRUB config before publishing"
    return 1
  }
  sync -f "$config_backup" || {
    warn "could not durably write the GRUB config backup"
    return 1
  }
  sync -f "$config_temp" || {
    warn "could not durably write the new GRUB config"
    return 1
  }
  if ! mv -fT -- "$config_temp" "$GRUB_CONFIG"; then
    warn "could not atomically publish the new GRUB config"
    return 1
  fi
  if ! sync -f "$GRUB_CONFIG" || ! sync -f "$config_dir"; then
    warn "the new GRUB config was published but could not be durably synced; restoring the previous config"
    if ! mv -fT -- "$config_backup" "$GRUB_CONFIG"; then
      warn "URGENT: could not restore the previous GRUB config at $GRUB_CONFIG"
      return 1
    fi
    if ! sync -f "$GRUB_CONFIG" || ! sync -f "$config_dir"; then
      warn "URGENT: the restored GRUB config could not be durably synced"
    fi
    return 1
  fi
  return 0
}

verify_installed_entry() {
  local entry_count=""

  entry_count="$(managed_entry_count "$GRUB_CONFIG")" || die "could not inspect the installed GRUB config"
  [[ "$entry_count" == 1 ]] || die "generated GRUB config does not contain one unique managed entry"
  grep -Fq "menuentry '$MENU_TITLE' --id '$ENTRY_ID'" "$GRUB_CONFIG" || die "generated GRUB config does not contain the exact managed entry"
  "$GRUB_SCRIPT_CHECK" "$GRUB_CONFIG" >/dev/null || die "generated GRUB config fails grub-script-check"
}

snapshot_manifest_for_transaction() {
  local state_dir="$STATE_DIR"
  local manifest="$state_dir/manifest"

  MANIFEST_TRANSACTION_ACTIVE=0
  PREVIOUS_MANIFEST_EXISTED=0
  PREVIOUS_MANIFEST_BACKUP=""
  [[ -e "$manifest" || -L "$manifest" ]] || {
    MANIFEST_TRANSACTION_ACTIVE=1
    return 0
  }
  [[ -f "$manifest" && ! -L "$manifest" && "$(stat -c '%u:%a' -- "$manifest")" == "0:600" ]] ||
    die "existing rollback manifest is unsafe; refusing to replace it: $manifest"
  PREVIOUS_MANIFEST_BACKUP="$(mktemp "$state_dir/previous-manifest.XXXXXX")" ||
    die "could not back up the existing rollback manifest"
  TEMP_PATHS+=("$PREVIOUS_MANIFEST_BACKUP")
  cp --preserve=mode,ownership,timestamps -- "$manifest" "$PREVIOUS_MANIFEST_BACKUP" ||
    die "could not back up the existing rollback manifest"
  sync -f "$PREVIOUS_MANIFEST_BACKUP" || die "could not durably back up the existing rollback manifest"
  PREVIOUS_MANIFEST_EXISTED=1
  MANIFEST_TRANSACTION_ACTIVE=1
}

restore_manifest_after_failure() {
  local state_dir="$STATE_DIR"
  local manifest="$state_dir/manifest"
  local restore_temp=""

  [[ "$MANIFEST_TRANSACTION_ACTIVE" == 1 ]] || return 0
  if ((PREVIOUS_MANIFEST_EXISTED == 1)); then
    [[ -n "$PREVIOUS_MANIFEST_BACKUP" && -f "$PREVIOUS_MANIFEST_BACKUP" && ! -L "$PREVIOUS_MANIFEST_BACKUP" ]] ||
      return 1
    restore_temp="$(mktemp "$state_dir/manifest.XXXXXX")" || return 1
    TEMP_PATHS+=("$restore_temp")
    chmod 0600 "$restore_temp" || return 1
    cp --preserve=mode,ownership,timestamps -- "$PREVIOUS_MANIFEST_BACKUP" "$restore_temp" || return 1
    mv -fT -- "$restore_temp" "$manifest" || return 1
    sync -f "$manifest" || return 1
    sync -f "$state_dir" || return 1
  else
    rm -f -- "$manifest" || return 1
    sync -f "$state_dir" || return 1
  fi
  rm -f -- "$PREVIOUS_MANIFEST_BACKUP" || true
  PREVIOUS_MANIFEST_BACKUP=""
  PREVIOUS_MANIFEST_EXISTED=0
  MANIFEST_TRANSACTION_ACTIVE=0
}

commit_manifest_transaction() {
  local backup_path="$PREVIOUS_MANIFEST_BACKUP"

  [[ "$MANIFEST_TRANSACTION_ACTIVE" == 1 ]] || return 0
  MANIFEST_TRANSACTION_ACTIVE=0
  PREVIOUS_MANIFEST_BACKUP=""
  PREVIOUS_MANIFEST_EXISTED=0
  [[ -z "$backup_path" ]] || rm -f -- "$backup_path" || warn "could not remove the temporary manifest backup"
}

write_manifest() {
  local manifest_temp=""
  local manifest="$STATE_DIR/manifest"

  manifest_temp="$(mktemp "$STATE_DIR/manifest.XXXXXX")" || die "could not create installer manifest"
  TEMP_PATHS+=("$manifest_temp")
  {
    printf 'program_version=%s\n' "$PROGRAM_VERSION"
    printf 'entry_id=%s\n' "$ENTRY_ID"
    printf 'iso_path=%s\n' "$STAGED_ISO"
    printf 'iso_sha256=%s\n' "$ISO_SHA256"
    printf 'grub_config=%s\n' "$GRUB_CONFIG"
    printf 'grub_environment=%s\n' "$GRUB_ENV"
  } >"$manifest_temp" || die "could not write installer manifest"
  chmod 0600 "$manifest_temp" || die "could not secure installer manifest"
  mv -fT -- "$manifest_temp" "$manifest" || die "could not publish installer manifest"
  sync -f "$manifest" || die "could not durably write installer manifest"
  sync -f "$STATE_DIR" || die "could not durably publish installer manifest"
}

load_rollback_manifest() {
  local manifest="$STATE_DIR/manifest"
  local key=""
  local value=""
  local manifest_entry=""
  local manifest_config=""
  local manifest_environment=""
  local seen_entry=0
  local seen_config=0
  local seen_environment=0
  local canonical_environment=""

  [[ -e "$manifest" || -L "$manifest" ]] || return 1
  [[ -f "$manifest" && ! -L "$manifest" ]] || die "rollback manifest must be a regular non-symlink file"
  [[ "$(stat -c '%u:%a' -- "$manifest")" == "0:600" ]] || die "rollback manifest must be root-owned mode 0600"

  while IFS='=' read -r key value; do
    [[ -n "$key" && -n "$value" ]] || die "rollback manifest contains an empty key or value"
    case "$key" in
      program_version | iso_path | iso_sha256) ;;
      entry_id)
        ((seen_entry == 0)) || die "rollback manifest repeats entry_id"
        manifest_entry="$value"
        seen_entry=1
        ;;
      grub_config)
        ((seen_config == 0)) || die "rollback manifest repeats grub_config"
        manifest_config="$value"
        seen_config=1
        ;;
      grub_environment)
        ((seen_environment == 0)) || die "rollback manifest repeats grub_environment"
        manifest_environment="$value"
        seen_environment=1
        ;;
      *) die "rollback manifest contains unknown key: $key" ;;
    esac
  done <"$manifest"

  [[ "$manifest_entry" == "$ENTRY_ID" ]] || die "rollback manifest has the wrong managed entry ID"
  ((seen_config == 1 && seen_environment == 1)) || die "rollback manifest lacks GRUB paths"
  canonical_environment="$(readlink -f -- "$manifest_environment")" || die "rollback GRUB environment target is unavailable"
  [[ "$manifest_environment" == "$canonical_environment" && ! -L "$manifest_environment" ]] ||
    die "rollback GRUB environment path changed into a symlink or alias after staging"
  case "$canonical_environment" in
    /boot/grub/grubenv | /boot/grub2/grubenv) ;;
    *) die "rollback manifest names an unsupported GRUB environment path: $canonical_environment" ;;
  esac
  require_root_controlled_file "$canonical_environment" "rollback GRUB environment"

  # The environment is deliberately validated independently of grub.cfg. This
  # lets rollback clear an armed one-shot even if the config or generator tool
  # bundle was damaged after staging. The config is trusted only afterward.
  GRUB_CONFIG="$manifest_config"
  GRUB_ENV="$canonical_environment"
  return 0
}

validate_rollback_manifest_config() {
  local canonical_config=""

  canonical_config="$(readlink -f -- "$GRUB_CONFIG")" ||
    die "the Omarchy one-shot was cleared, but the recorded GRUB config target is unavailable"
  [[ "$GRUB_CONFIG" == "$canonical_config" && ! -L "$GRUB_CONFIG" ]] ||
    die "the Omarchy one-shot was cleared, but the recorded GRUB config changed into a symlink or alias"
  case "$canonical_config:$GRUB_ENV" in
    /boot/grub/grub.cfg:/boot/grub/grubenv | /boot/grub2/grub.cfg:/boot/grub2/grubenv) ;;
    *) die "the Omarchy one-shot was cleared, but the recorded GRUB config and environment do not match" ;;
  esac
  require_root_controlled_file "$canonical_config" "recorded GRUB config after one-shot cancellation"
  require_root_controlled_directory "$(dirname -- "$canonical_config")" "recorded GRUB config directory"
  GRUB_CONFIG="$canonical_config"
}

retire_manifest() {
  local manifest="$STATE_DIR/manifest"

  [[ -e "$manifest" || -L "$manifest" ]] || return 0
  [[ -f "$manifest" && ! -L "$manifest" && "$(stat -c '%u:%a' -- "$manifest")" == "0:600" ]] ||
    die "managed boot state is removed, but the unsafe rollback manifest was left untouched: $manifest"
  rm -f -- "$manifest" || die "managed boot state is removed, but the rollback manifest could not be retired"
  sync -f "$STATE_DIR" || die "managed boot state is removed, but manifest retirement could not be durably synced"
}

preflight_rollback() {
  local manifest_loaded=0

  need sync
  if load_rollback_manifest; then
    manifest_loaded=1
    case "$GRUB_ENV" in
      /boot/grub/grubenv)
        have grub-editenv || die "rollback needs grub-editenv to clear the recorded one-shot before any other recovery checks"
        GRUB_EDITENV="grub-editenv"
        ;;
      /boot/grub2/grubenv)
        have grub2-editenv || die "rollback needs grub2-editenv to clear the recorded one-shot before any other recovery checks"
        GRUB_EDITENV="grub2-editenv"
        ;;
      *) die "internal error: unsupported manifest GRUB environment path" ;;
    esac
  else
    detect_grub_tools
    if [[ -d /sys/firmware/efi ]]; then
      BOOT_MODE="UEFI"
    else
      BOOT_MODE="BIOS"
    fi
    resolve_grub_config
  fi
  "$GRUB_EDITENV" "$GRUB_ENV" list >/dev/null || die "rollback cannot read the recorded GRUB environment block"
  refuse_unrelated_oneshot
  clear_our_oneshot strict
  if ((manifest_loaded == 1)); then
    validate_rollback_manifest_config
  fi
  [[ -d /etc/grub.d && ! -L /etc/grub.d ]] ||
    die "/etc/grub.d is unsafe; the Omarchy one-shot was cleared, but automatic generator removal is blocked"
  if ((manifest_loaded == 1)); then
    case "$GRUB_CONFIG" in
      /boot/grub/grub.cfg) require_grub_tool_bundle grub ;;
      /boot/grub2/grub.cfg) require_grub_tool_bundle grub2 ;;
      *) die "internal error: unsupported validated manifest GRUB config path" ;;
    esac
  fi
  "$GRUB_SCRIPT_CHECK" "$GRUB_CONFIG" >/dev/null ||
    die "the recorded GRUB config is invalid; the Omarchy one-shot was cleared, but automatic menu regeneration is unsafe"
  log "rollback target $GRUB_CONFIG (Secure Boot and active-loader staging checks intentionally skipped)"
}

restore_entry_after_failure() {
  local previous="$1"
  local restore_temp=""
  local script_dir=""

  script_dir="$(dirname -- "$GRUB_SCRIPT")"
  [[ -d "$script_dir" && ! -L "$script_dir" ]] || return 1
  if [[ -n "$previous" && -f "$previous" ]]; then
    restore_temp="$(mktemp "$script_dir/.40_omarchy.restore.XXXXXX")" || return 1
    TEMP_PATHS+=("$restore_temp")
    install -o root -g root -m 0755 -- "$previous" "$restore_temp" || return 1
    mv -fT -- "$restore_temp" "$GRUB_SCRIPT" || return 1
  else
    rm -f -- "$GRUB_SCRIPT" || return 1
  fi
  sync -f "$script_dir"
}

defer_boot_transaction_signals() {
  PENDING_TRANSACTION_SIGNAL=0
  trap '((PENDING_TRANSACTION_SIGNAL != 0)) || PENDING_TRANSACTION_SIGNAL=129' HUP
  trap '((PENDING_TRANSACTION_SIGNAL != 0)) || PENDING_TRANSACTION_SIGNAL=130' INT
  trap '((PENDING_TRANSACTION_SIGNAL != 0)) || PENDING_TRANSACTION_SIGNAL=143' TERM
}

restore_signal_handlers() {
  local pending_signal=0

  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  pending_signal="$PENDING_TRANSACTION_SIGNAL"
  PENDING_TRANSACTION_SIGNAL=0
  if ((pending_signal != 0)); then
    warn "an interruption was deferred until the GRUB transaction reached a recoverable boundary"
    exit "$pending_signal"
  fi
}

install_grub_entry() {
  local menu_temp=""
  local script_temp=""
  local previous=""
  local existing_count=""
  local resolved_config="$GRUB_CONFIG"
  local resolved_env="$GRUB_ENV"
  local script_dir=""

  require_no_oneshot
  existing_count="$(managed_entry_count "$GRUB_CONFIG")" || die "could not inspect the active GRUB config"

  if [[ -e "$GRUB_SCRIPT" || -L "$GRUB_SCRIPT" ]]; then
    is_owned_script "$GRUB_SCRIPT" || die "refusing to replace unrelated or unsafe file: $GRUB_SCRIPT"
    ((existing_count <= 1)) || die "GRUB config already contains duplicate $ENTRY_ID menu IDs"
    previous="$(mktemp "$STATE_DIR/previous-grub-script.XXXXXX")" || die "could not back up the managed GRUB generator"
    TEMP_PATHS+=("$previous")
    cp --preserve=mode,ownership,timestamps -- "$GRUB_SCRIPT" "$previous" ||
      die "could not back up the managed GRUB generator"
  elif ((existing_count != 0)); then
    # A previous transaction may have removed the owned generator without
    # finishing GRUB regeneration. Allow recovery only when the recorded
    # manifest proves this launcher owns the exact active config/environment.
    load_rollback_manifest ||
      die "GRUB config already contains an $ENTRY_ID menu ID not owned by this project"
    validate_rollback_manifest_config
    [[ "$GRUB_CONFIG" == "$resolved_config" && "$GRUB_ENV" == "$resolved_env" ]] ||
      die "GRUB config contains an $ENTRY_ID menu ID but the rollback manifest names a different config/environment"
    ((existing_count == 1)) || die "GRUB config already contains duplicate $ENTRY_ID menu IDs"
    log "recovering a previously staged managed entry whose generator is absent"
  fi

  menu_temp="$(mktemp "$STATE_DIR/menuentry.XXXXXX.cfg")" || die "could not create temporary GRUB menu entry"
  TEMP_PATHS+=("$menu_temp")
  emit_menuentry "$menu_temp"
  "$GRUB_SCRIPT_CHECK" "$menu_temp" >/dev/null || die "generated menu entry fails grub-script-check"

  script_dir="$(dirname -- "$GRUB_SCRIPT")"
  [[ -d "$script_dir" && ! -L "$script_dir" ]] ||
    die "GRUB generator directory is unavailable: $script_dir"
  script_temp="$(mktemp "$script_dir/.40_omarchy.XXXXXX")" ||
    die "could not create same-filesystem GRUB generator"
  TEMP_PATHS+=("$script_temp")
  {
    printf '#!/bin/sh\n'
    printf '%s\n' "$MANAGED_MARKER"
    # shellcheck disable=SC2016 # $0 must expand when GRUB executes the generator.
    printf 'exec tail -n +4 "$0"\n'
    printf '\n'
    sed -n '1,$p' "$menu_temp"
  } >"$script_temp" || die "could not render the GRUB generator"
  chown root:root "$script_temp" || die "could not set GRUB generator ownership"
  chmod 0755 "$script_temp" || die "could not set GRUB generator permissions"

  # Publish the recovery coordinates durably before changing boot state. If
  # anything below fails, cleanup restores the prior manifest (or retires a
  # first-run manifest) so rollback is never directed by failed transaction
  # state.
  snapshot_manifest_for_transaction
  write_manifest
  require_no_oneshot
  revalidate_boot_targets
  defer_boot_transaction_signals
  if ! mv -fT -- "$script_temp" "$GRUB_SCRIPT" || ! sync -f "$script_dir"; then
    restore_entry_after_failure "$previous" || warn "URGENT: could not restore the previous GRUB generator"
    restore_signal_handlers
    die "could not atomically publish the managed GRUB generator"
  fi
  log "updating GRUB transactionally"
  if ! refresh_grub present; then
    restore_entry_after_failure "$previous" || warn "URGENT: could not restore the previous GRUB generator"
    restore_signal_handlers
    die "GRUB generation or validation failed; the live config was never replaced and the previous generator was restored"
  fi
  commit_manifest_transaction || warn "could not remove the temporary manifest backup"
  restore_signal_handlers
}

grub_next_entry() {
  "$GRUB_EDITENV" "$GRUB_ENV" list | awk -F= '$1 == "next_entry" { sub(/^[^=]*=/, ""); print; exit }'
}

refuse_unrelated_oneshot() {
  local current=""

  current="$(grub_next_entry)" || die "could not read the active GRUB one-shot entry"
  if [[ -n "$current" && "$current" != "$ENTRY_ID" ]]; then
    die "another GRUB one-shot is already scheduled ($current); refusing to change menu ordering or boot state"
  fi
}

require_no_oneshot() {
  local current=""

  current="$(grub_next_entry)" || die "could not recheck the active GRUB one-shot entry"
  [[ -z "$current" ]] ||
    die "a GRUB one-shot ($current) appeared while the launcher was working; refusing to reorder menu entries"
}

clear_our_oneshot() {
  local policy="${1:-preserve}"
  local current=""

  [[ "$policy" == "preserve" || "$policy" == "strict" ]] || die "internal error: invalid one-shot clear policy"

  current="$(grub_next_entry)" || die "could not read the active GRUB one-shot entry"
  if [[ -z "$current" ]]; then
    ONESHOT_ARMED=0
    return 0
  fi
  if [[ "$current" != "$ENTRY_ID" ]]; then
    [[ "$policy" == "preserve" ]] ||
      die "another GRUB one-shot appeared ($current); refusing rollback menu changes"
    warn "leaving unrelated GRUB one-shot entry untouched: $current"
    return 0
  fi

  "$GRUB_EDITENV" "$GRUB_ENV" unset next_entry || die "could not clear the Omarchy one-shot entry"
  sync -f "$GRUB_ENV" || die "could not durably clear the Omarchy one-shot entry"
  current="$(grub_next_entry)" || die "could not verify that the Omarchy one-shot entry was cleared"
  [[ -z "$current" ]] || die "could not verify that the Omarchy one-shot entry was cleared"
  ONESHOT_ARMED=0
}

arm_oneshot() {
  local current=""

  revalidate_boot_targets
  current="$(grub_next_entry)" || die "could not read the active GRUB one-shot entry"
  if [[ -n "$current" && "$current" != "$ENTRY_ID" ]]; then
    die "another GRUB one-shot is already scheduled ($current); refusing to overwrite it"
  fi
  if [[ "$current" == "$ENTRY_ID" ]]; then
    clear_our_oneshot
  fi

  ONESHOT_ARMED=1
  "$GRUB_EDITENV" "$GRUB_ENV" set "next_entry=$ENTRY_ID" || die "could not write the Omarchy one-shot entry"
  if ! sync -f "$GRUB_ENV"; then
    clear_our_oneshot
    die "could not durably write the Omarchy one-shot entry; reboot cancelled"
  fi
  current="$(grub_next_entry)" || die "could not verify the Omarchy one-shot entry"
  if [[ "$current" != "$ENTRY_ID" ]]; then
    clear_our_oneshot
    die "GRUB did not record the exact one-shot entry; reboot cancelled"
  fi
  log "armed     next_entry=$ENTRY_ID (one boot only)"
}

rollback() {
  local previous=""
  local entry_count=""

  log "rollback: inspecting managed GRUB state"
  clear_our_oneshot strict
  require_no_oneshot

  if [[ ! -e "$GRUB_SCRIPT" && ! -L "$GRUB_SCRIPT" ]]; then
    entry_count="$(managed_entry_count "$GRUB_CONFIG")" || die "could not inspect the active GRUB config during rollback"
    if [[ "$entry_count" != 0 ]]; then
      if [[ -e "$STATE_DIR/manifest" || -L "$STATE_DIR/manifest" ]]; then
        load_rollback_manifest || die "could not reload the rollback manifest before recovering the stale managed entry"
        validate_rollback_manifest_config
      else
        die "the live GRUB config contains an $ENTRY_ID menu ID, but no rollback manifest proves this launcher owns it; refusing to regenerate or remove unrelated boot state"
      fi
      log "managed generator is absent but the live GRUB config contains a stale entry; regenerating"
      defer_boot_transaction_signals
      if ! refresh_grub absent; then
        restore_signal_handlers
        die "could not remove the stale managed entry from the live GRUB config"
      fi
      restore_signal_handlers
    else
      log "no managed GRUB script or live menu entry is installed"
      if [[ -e "$STATE_DIR/manifest" || -L "$STATE_DIR/manifest" ]]; then
        load_rollback_manifest || die "could not reload the rollback manifest before retiring it"
        validate_rollback_manifest_config
      fi
    fi
    retire_manifest
    log "verified  no $ENTRY_ID one-shot or menu entry remains"
    log "the cached ISO, if present, was left in $IMAGE_DIR"
    return 0
  fi

  local script_dir=""
  is_owned_script "$GRUB_SCRIPT" || die "refusing to remove unrelated or unsafe file: $GRUB_SCRIPT"
  previous="$(mktemp "$STATE_DIR/rollback-script.XXXXXX")" || die "could not back up the managed GRUB generator for rollback"
  TEMP_PATHS+=("$previous")
  cp --preserve=mode,ownership,timestamps -- "$GRUB_SCRIPT" "$previous" ||
    die "could not back up the managed GRUB generator for rollback"
  require_no_oneshot
  defer_boot_transaction_signals
  script_dir="$(dirname -- "$GRUB_SCRIPT")"
  if ! rm -f -- "$GRUB_SCRIPT" || ! sync -f "$script_dir"; then
    restore_entry_after_failure "$previous" || warn "URGENT: could not restore the managed GRUB generator"
    restore_signal_handlers
    die "could not remove the managed GRUB generator"
  fi
  if ! refresh_grub absent; then
    restore_entry_after_failure "$previous" || warn "URGENT: could not restore the managed GRUB generator"
    restore_signal_handlers
    die "GRUB generation or validation failed; the live config was never replaced and the managed generator was restored"
  fi
  restore_signal_handlers

  retire_manifest
  log "removed   $GRUB_SCRIPT"
  log "verified  no $ENTRY_ID one-shot or menu entry remains"
  log "cached ISO files were left in $IMAGE_DIR"
}

show_disks() {
  log "disks visible to the installer (a full-disk install can erase any one of them):"
  lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS,LABEL,MODEL 2>/dev/null || lsblk
  printf '\n'
}

confirm_reboot() {
  local answer=""

  if ((ASSUME_YES == 1)); then
    warn "--yes supplied: arming the one-shot boot without an interactive prompt"
    return 0
  fi

  cat <<EOF
The signed ISO and GRUB entry are staged. No partition has been changed.

Type ERASE to arm one Omarchy-installer boot and reboot now.
Anything else leaves the verified menu entry staged but does not arm it.

Rollback from this OS:
  sudo ./$PROGRAM --rollback

EOF
  read -r -p "Type ERASE to continue: " answer
  [[ "$answer" == "ERASE" ]] || {
    log "aborted before arming; no Omarchy one-shot boot is set"
    exit 0
  }
}

reboot_once() {
  arm_oneshot
  log "rebooting into the Omarchy installer once"
  if systemctl reboot --no-block; then
    REBOOT_ACCEPTED=1
  else
    warn "reboot command failed; clearing the one-shot entry"
    clear_our_oneshot
    die "reboot failed and the Omarchy one-shot was cancelled"
  fi
}

main() {
  parse_options "$@"
  [[ ${EUID:-$(id -u)} -eq 0 ]] || die "run as root: sudo ./$PROGRAM"

  need awk
  need findmnt
  need flock
  need lsblk
  need mountpoint
  detect_os

  if ((DO_ROLLBACK == 1)); then
    verify_real_host_context
    prepare_state_dir
    preflight_rollback
    rollback
    return 0
  fi

  early_platform_preflight
  prepare_state_dir
  if ((USB_MODE == 0)); then
    preflight_host
    refuse_unrelated_oneshot
  else
    log "host     $OS_NAME ($(uname -m), $BOOT_MODE; verified USB-media mode)"
  fi

  if ((USB_MODE == 0)); then
    clear_our_oneshot
  fi

  print_destruction_warning
  stage_and_verify_iso
  inspect_signed_iso
  if ((USB_MODE == 1)); then
    write_usb_media
    return 0
  fi
  check_ram
  inspect_iso_storage
  require_streaming_target_disk
  install_grub_entry
  verify_installed_entry
  show_disks
  print_destruction_warning

  if ((REBOOT == 0)); then
    warn "entry staged only; no Omarchy one-shot boot was armed (--no-reboot)"
    log "rerun the same command without --no-reboot when you are ready"
    log "cancel with: sudo ./$PROGRAM --rollback"
    return 0
  fi

  confirm_reboot
  reboot_once
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
