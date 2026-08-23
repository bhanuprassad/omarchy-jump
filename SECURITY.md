# Security policy

## Reporting a vulnerability

Please do not publish a working wrong-disk, signature-bypass, GRUB-injection, or rollback-bypass exploit before a fix is available. Open a private GitHub security advisory for this repository and include the affected commit, exact host/boot/storage layout, reproduction steps using disposable media, and the earliest point at which persistent state changed.

Do not include real disk serial numbers, usernames, firmware variables, recovery keys, MOK enrollment codes, private signing keys, or other personal identifiers in public logs.

## Security invariants

A release is blocked if any of these fail:

- the ISO is mounted or written before exact publisher-signature verification;
- Secure Boot enabled reaches a persistent mutation;
- an untrusted ISO field reaches GRUB syntax without validation;
- a user-writable staged ISO can change after verification;
- an unrelated GRUB generator or one-shot entry can be overwritten or cleared;
- GRUB regeneration failure does not restore the prior managed state;
- the one-shot value cannot be read back or cleared on the tested storage;
- USB mode can select a partitioned or signature-bearing device, mounted
  device, active swap/Btrfs/holder member, non-removable disk, or protected
  host backing disk;
- USB read-back differs from the verified ISO SHA-256; or
- a support claim lacks a reproducible disposable-VM result with hashed source
  image, firmware, variable store, launcher revision, and serial log.
