# Secure Boot validation (QEMU/OVMF)

Date: 2026-12-14 (WSL2 Ubuntu 24.04)
Scope: Task 3 local/test validation using throwaway test keys (QEMU-only). **No physical hardware enrollment. No production keys.**

## Artifacts used
- Kernel (real CerynthOS build artifact, PE/EFI bzImage): `kernel/build/arch/x86/boot/bzImage` (Linux 7.1.0+)
- Test keys (gitignored): `security/secure-boot/keys/test/` (PK/KEK/db, throwaway, QEMU only)
- Scripts: `scripts/generate-test-keys.sh`, `scripts/sign-kernel.sh`, `scripts/verify-kernel.sh`, `scripts/secure-boot-update.sh`
- Firmware: `/usr/share/OVMF/OVMF_CODE_4M.secboot.fd` + enrolled `OVMF_VARS_4M.fd` (via `virt-fw-vars`)
- QEMU: `qemu-system-x86_64` (TCG, q35, SMM on, Secure Boot enabled)

## Sign/verify
- Signed `bzImage` with test db key (`sbsign`): OK.
- Verified signature against test db cert (`sbverify`): `Signature verification OK`.
- Signed with wrong key: verification against enrolled db cert **failed** (expected).

## QEMU/OVMF Secure Boot matrix
Enrolled PK/KEK/db into OVMF vars (`virt-fw-vars --set-pk/--add-kek/--add-db --sb`). SecureBootEnable=ON.

| Case | Image | Result | Evidence |
|---|---|---:|---|
| Authorized signed kernel | `bzImage.signed` (db key) | PASS (accepted/started) | `BdsDxe: starting Boot0001 "UEFI QEMU HARDDISK QM00001" ...` (no Access Denied) |
| Unsigned kernel | `bzImage.unsigned` | PASS (rejected) | `BdsDxe: failed to load ... Access Denied` |
| Wrong-key signed kernel | `bzImage.wrong` (unauthorized key) | PASS (rejected) | `BdsDxe: failed to load ... Access Denied` |
| Revoked authorized key (dbx) | `bzImage.signed` with db cert added to dbx | PASS (rejected) | `BdsDxe: failed to load ... Access Denied` |

Note: the accepted signed kernel was started by firmware (EFI stub handoff). A full Linux userspace boot was not observed because the test booted the bare bzImage without initramfs/rootfs/serial console cmdline under TCG; the Secure Boot acceptance/rejection decision is the validated criterion.

## Update + rollback
Using `scripts/secure-boot-update.sh` on real signed bzImage artifacts:
- Unsigned/bad update: verification failed, existing working kernel unchanged (PASS).
- Signed update: verified, previous kernel backed up, new kernel atomically installed (PASS).
- Rollback: previous kernel restored; SHA256 matched original working kernel (PASS).

## Remaining external gates
- Physical hardware Secure Boot enrollment (PK/KEK/db/dbx) on authorized target.
- Production signing keys in HSM/KMS/offline storage (no production keys in repo).
- Full CerynthOS VM/disk boot with signed kernel + initramfs/rootfs and bootloader entry update on a real bootable image.
