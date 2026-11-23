# Crumpet host installer and image writing

The VM builds `crumpet-twrp-fastboot.zip` from this repository and its freshly
built `recovery.img`. It contains a RAM TWRP Fastboot bundle, the separate
host installer `tools/install_bootchain.py`, and all self-authored loader sources.
No OEM bootchain binaries, device IDME, devinfo, MAC addresses or captured MEID
are packaged in the repository or ZIP.

## Start RAM TWRP

Install Python 3.9+ and `pip install -r requirements.txt`, plus adb and libusb.
On Windows the stock Fastboot interface `0BB4:0C01` needs WinUSB/libusb; ADB
uses its normal driver. Pass `--adb PATH` and `--libusb-dir DIRECTORY` to the
Fastboot runner when necessary.

Hold Action while applying power to enter **LK Fastboot**. The button
must be held during startup; it is not a power switch. The updated custom
loader supports this entry too: GPIO42 selects the original LK, with native
preloader ATAGs, boot mode 99 and authenticated ATF/MTEE from TEE2. Without
Action it follows the active system slot as before. The runner checks
`product=CRUMPET`, locked state and LK `6f7225e-20230407_002912`.

```sh
python tools/run_crumpet_fastboot.py --bundle crumpet-twrp.bin --check
python tools/run_crumpet_fastboot.py --bundle crumpet-twrp.bin --execute
```

This step writes RAM only and captures the same unit's original LK IDME and
read-only devinfo and preloader ATAGs for TWRP. Its RAM map ends at `0x4f7c0000`
to keep the patched firmware's secure region outside Linux allocations.
No BROM access is needed. The expected ADB transport
is `0123456789ABCDEF`, product `omni_crumpet`, TWRP `3.7.0_9-0`.

## Separate persistent bootchain installation (experimental)

```sh
# Option A: extract the two signed Fire OS 6.5.4.8 (NS6548/3252) donor parts
# (~2.2 MiB via HTTP Range) from Amazon's official OTA CDN into donor-cache:
python tools/donor_ota.py --download --out donor-cache

# Option B: extract offline from a locally downloaded NS6548/3252 OTA file:
python tools/donor_ota.py --ota /path/to/update-kindle-crumpet-NS6548_user_3252_0005805749380.bin --out donor-cache

python tools/install_bootchain.py --work my-dot-plan --dummy-meid
python tools/install_bootchain.py --work my-dot-install --dummy-meid --execute --yes
```

All stock bootchain reference checks use SHA-256 hashes in
`assets/bootchain/profile.json`, and the stock OEM preloader code is read
directly from the target unit's own `brhgptpl_0` (or embedded in its patched
`tee1` when `--ensure` verifies an already-installed unit). Only the two signed
Fire OS 6.5.4.8 (`NS6548/3252`) donor components (`preloader_donor.img` and
`donor_atf.bin`) are fetched externally via `tools/donor_ota.py` (or
`--donor-ota` / `--donor-dir` / `--download-donor`) and verified against pinned
SHA-256 hashes. The Windows wizard (`Install-Crumpet.ps1`) offers to download
them automatically when `donor-cache` is not yet populated.

The PowerShell wizard runs this installer before writing Boot/System, with
`--ensure --dummy-meid --execute --yes`. It shows the bootchain operation and
dummy-ID choice before its flash confirmation. Backups and logs are saved under
`private-backups/bootchain-<unique id>` in the extracted bundle. Keep these
per-device files private. Missing Keystone is installed with pip into the selected
Python environment before the patch is built.

Before the installation confirmation, the wizard asks whether to create a full
partition backup. Enter selects Yes. You can choose a new PC directory, with a
unique folder under `private-backups` as the default. The backup runs before
the bootchain patch and Boot/System writes. Declining the full backup retains
the bootchain installer's own mandatory Boot0/TEE1 backups.

`tools/backup_device.py` streams every `/proc/mtd` partition to the PC, including
both slots, IDME, persist, misc and userdata. NAND filesystems are unmounted
during capture and their previous mounts are restored afterwards. Each file's
size and SHA-256 are checked against a second read from the device. A changed
device, read error, checksum mismatch or failed unmount/remount stops installation.
The output contains `manifest.json`, `SHA256SUMS`, the MTD layout, properties,
kernel logs and recovery DTB. Only a successfully verified backup is marked
`complete`. An interrupted or failed backup remains incomplete.

These are ECC-corrected main-data partition images with physical offsets
preserved. NAND OOB/ECC bytes and the unexposed BBT tail are excluded. Keep the
backup private because it contains device identity, credentials and user data.
Restoration requires the matching device geometry and NAND/UBI-aware restore
tools. The wizard does not perform a restore. A standalone capture can be run
while this RAM-TWRP is active with

```sh
python tools/backup_device.py --output /path/to/new-private-backup
```

`--ensure` accepts either the qualified stock bootchain or an exact match of
the complete patch freshly generated for this unit. The latter completes with
zero NAND writes. A mixed, unknown or differently patched bootchain fails before
any write. A failed bootchain step stops the wizard before Boot/System flashing
and slot activation.

Each `--work` directory must be new. It contains private original IDME/devinfo,
complete Boot0/TEE1 backups, captured preloader ATAGs, generated firmware and `install-plan.json`. Keep it
outside a public repository. A plan run performs reads and RAM writes only.

Original MEID capture is **not qualified**. `--dummy-meid` explicitly chooses
the software dummy value `EchoMuseDummyID1`; this passed the previously
tested Alexa/audio functions on one test Dot, not a universal compatibility
qualification. No eFuse programming is performed.

The installer uses the Crumpet PVT memory/NAND geometry and fixed physical
ranges of Boot0, IDME, misc, TEE1, boot A/B, TEE2 and LK A (for button Fastboot). It checks those ranges,
valid GPT checksums, and absence of overlaps with them. Other GPT entries may
change names, sizes, GUIDs or attributes; MTD indices are resolved by name.
Partitions outside the required ranges are not required to match stock.

The LK version is gated **before** the Fastboot RAM hook runs. In TWRP the
installer validates the captured identity/devinfo against this unit's IDME.
The button path will execute LK A from NAND, so its original executable body
is checked at installation; LK B is not read. Boot A/B and TEE2 contents are
not read or pinned to stock hashes during installation. At boot the loader's
image bounds checks and OEM authentication of ATF/MTEE still apply; a different
image is not automatically compatible merely because installation accepts it.

Use the updated RAM bundle for its original preloader-ATAG capture. The
installer enables button Fastboot by default. `--no-button-fastboot` retains
the older direct-slot-only behavior for compatibility with old captures.
The qualified ATAG memory profile is one 256 MiB rank. The bridge's secure
reservation is preserved in both the LK arguments and the TWRP RAM map.
This path passed Action-to-Fastboot and a subsequent normal EchoMuse slot-A
boot on test unit G090XG10010701FP on 2026-11-17; other units are not yet
hardware-qualified. LK A and the system slots are not written by this installer.

The original Boot0 NAND/BRLYT configuration and preloader bytes must still
match the supported source. Only the six TEE1 blocks being replaced must match
their stock source; untouched TEE1 blocks may differ and are preserved. This
is an installation from the supported original bootchain, not an updater for
arbitrary previously patched target blocks. Required board/devinfo checks,
per-device identity binding and all write/rollback verification remain.
With `--ensure`, an exact match of this unit's generated patch is also accepted.
The hardware Devinfo security word is carried through with the device's original
value. Its BROM-download-disable bit is irrelevant to the Fastboot/TWRP entry.
The host installer checks the two qualified rollback words separately.

The installer preserves this unit's original BRLYT/GPT and GUIDs and writes
only the preloader region in Boot0 and TEE1 blocks 0,1,2,3,4,11. It checks all
target blocks for bad blocks before erasing, verifies each upload and NAND
readback, then compares both full partitions. A failed operation attempts
verified rollback of every attempted region. Interrupted power cannot be
rolled back automatically; do not disconnect power during installation.
The restricted `/sbin/crumpet-bootchain` helper is built into this TWRP; the
host checks its hash against `recovery-tools.json` from the same VM build.

The loader follows the active slot from native A/B metadata. The signed donor
preloader owns the seven-try/fallback policy. Runtime boot/TEE2 whole-image
hash checks are disabled; Block 11 integrity, image bounds and OEM ATF/MTEE
authentication remain. Authentication failure halts; there is no TEE-less
fallback. TEE2 is shared firmware, not slot B. Installation creates no NAND
profile over UBI and does not write UBI, misc, boot A/B or identity partitions.

## Write other boot and system/slot images from TWRP

### Install Boot and System images from a PC

On Windows, run `powershell.exe -NoProfile -File .\Install-Crumpet.ps1` from
the extracted bundle. On Linux/macOS, run `./install-crumpet.sh` (which launches
`tools/install_crumpet.py`, supports the same three interactive/CLI modes via
`--images`, `--bootchain-only`, and `--root-adb`, and automatically creates a
bundle-local `.venv` for `pyusb`/`keystone-engine` on PEP 668 Linux systems). All wizard prompts and messages are in English. Type
`YES` to confirm flashing; backup choices use `Y`/`N`, with Enter selecting Yes.
When launched without `-Images`, `-Config`, `-BootchainOnly`, or `-RootAdb`, the wizard asks
which mode to run:
1. **Bootchain patch + Boot/System images** (`1`/Enter)
2. **Bootchain patch only** (`2`/`B` or `-BootchainOnly`, keeping Boot/System slots, active slot, and
   Userdata untouched)
3. **Bootchain patch + FireOS Root-ADB (USB + WLAN `tcp/5555`)** (`3`/`R` or `-RootAdb`; add `-UsbOnly`
   to disable TCP/5555, or `-AdbPublicKey <path>` to choose a specific `adbkey.pub`). No OEM images are
   bundled or downloaded for Root-ADB: `tools/patch_fireos_root_adb.py` reads the unit's own `boot` and
   read-only `system` files (`sbin/adbd`, `init.rc`, `sepolicy`, `init.usb.rc`, `init.mt8167.usb.rc`),
   applies the 4-byte `adbd` auto-root patch and 2-rule SELinux patch (`tools/sepolicy_patch.py`),
   embeds the ADB public key (`-AdbPublicKey`, or `adb.public_key_file` from `echomuse-install.json` / `-Config`,
   falling back to this PC's `adbkey.pub`), verifies readback, and writes only `boot_<target>` with rollback
   protection (0 writes to `system` or `userdata`; ADB key authentication and global SELinux `Enforcing`
   remain active). The wizard checks Python 3.9+, Android Platform Tools, and (in full
mode) the image directory and JSON. It guides you to Fastboot, starts RAM-TWRP
using the bundled runner, waits for its ADB connection, checks the recovery and
shows the current/target slot before flashing. If PyUSB is missing, the wizard
installs it into the selected Python environment with pip. A failed RAM start
stops the wizard before flashing.
Use `-Python` or `-Adb` to specify a tool outside PATH, and
`-CheckOnly -Images <dir> -Config <file>` (or `-BootchainOnly -CheckOnly`) to
validate offline. In full mode, the wizard uses
`install_transaction.py` to snapshot the affected data and coordinate the
bootchain and slot installers, optional data setup and activation.
After successful activation, it flushes pending writes, unmounts all writable
NAND filesystems (including aliases such as `/sdcard`) and requests TWRP poweroff.
It checks that the recovery ADB transport disappears before reporting the final
status. An unmount or shutdown error stops that success message and shows the
failure and attempts rollback while recovery remains reachable. Finally disconnect and reconnect power without holding Action for a
normal cold start.
During Fastboot, the wizard uses Windows Plug and Play to detect the Crumpet
USB interface and report its driver service. It also searches for
`libusb-1.0.dll` for the RAM-TWRP starter and passes the detected directory to it.
If no usable DLL is available, it installs the matching DLL through the Python
package `libusb-package` and passes that library's directory to the runner.
This requires pip and internet access. Use `-LibusbDir <dir>` to select your own
DLL. An unusable explicitly selected DLL stops the wizard with an error.
Zadig is a tool for setting up the Windows USB driver.

#### Automatic rollback in the Windows wizard

Before its first installation write, the wizard always creates a private PC
snapshot of the original preloader/TEE1, the entire target boot partition and
the target system volume's logical bytes. It verifies sizes and hashes with a
second device read. It also verifies enough PC disk space and enough available
recovery RAM to stage the largest rollback volume plus 32 MiB. A failed snapshot
or preflight stops the installation. This required snapshot is separate from
the optional full-partition backup.

The transaction activates slots with its bundled, hash-verified MTD helper,
including when an older RAM recovery is still running. Slot records are written
in ascending NAND page order and verified before the old record is retired.
The earlier page-zero-last method failed on the second test unit: only the
tail was programmed and the original slot record remained active. A spare after
the current record is preferred when available. Source builds include this
correction in the regular recovery helper as well. For the supplied older RAM
payload, use the wizard/transaction for activation rather than the older
`crumpet-bcb.sh activate` path.

An installation error triggers restoration of the saved bootchain and target
boot/system data, and reselects the previously active slot. A boot patch that
was already present before this run is retained. Restored data is read back
and verified. Only changed raw erase blocks are rewritten. Temporary image
paths are recorded and cleaned up. Boot retry counters and success flags are
not restored. Pending Wi-Fi/ADB settings staged for the target slot remain
available for its next EchoMuse boot.
No runtime boot/voice test triggers a later automatic rollback.

Native stderr is included in command errors. If a UBI helper reports a failure
after restoring data, the transaction checks the entire volume hash, cleared
update/corruption markers, and the system block device before confirming the
restore with a logged helper warning. A matching data prefix is insufficient.
The UBI helper also handles a concurrent device-node creation by ueventd by
rechecking the existing node's type and device number.

`transaction.json`, `events.jsonl`, snapshots and the exact native rollback
helpers remain under `private-backups/transaction-...`. The helpers are
hash-verified and loaded into RAM, so this also works with the supplied RAM
recovery without replacing its payload. UBI restoration uses the existing
volume and logical bytes; it does not recreate the partition/volume layout or
restore NAND OOB/ECC, wear-level counters or eFuses.

If power/USB is lost, restoration may not complete. The script reports
`rollback-required`, keeps the snapshots, and does not claim successful
restoration. Keep or restart this bundle's RAM-TWRP on the same device and retry:

```sh
python tools/install_transaction.py --rollback --work private-backups/transaction-...
```

Use `--adb` and `--serial` if needed. Device identity, layout and all backup
hashes must match before restoration. Normal completion requests poweroff;
after a failed installation and successful rollback, TWRP remains running
with NAND filesystems unmounted. Inspect the error before restarting.

The bundle includes `tools/install_slot.py` and a blank
`echomuse-install.json`. The boot and system images are separate files.
Start RAM-TWRP from this bundle. To provision EchoMuse data, set `write_data`
to `true` in `echomuse-install.json` and enter a WPA2-Personal SSID and password. Set
`adb.public_key_file` to the path to the PC's `adbkey.pub` or leave it empty.
Relative key paths are resolved next to the JSON. If the field is empty, the
Windows wizard offers to use the current PC's ADB key. It reuses a complete pair
from `%USERPROFILE%\.android` or runs `adb keygen` there for a new pair. Existing
keys are kept. The wizard uses the public key for this run and leaves the JSON
as entered. Keep `adbkey` on the PC. Press Enter to skip USB root ADB setup.
Direct CLI installs with an empty field skip key setup by default; pass
`--adb-public-key` to select a public key for that run.

```sh
python tools/install_slot.py --images /path/to/EchoMuse --config echomuse-install.json --check
python tools/install_transaction.py --images /path/to/EchoMuse --config echomuse-install.json --expect-active-slot a --work private-backups/transaction-unique
```

Replace `a` with the actual current active slot. The transaction command also
installs the boot patch if needed and powers off after successful installation.
Calling the lower-level `install_slot.py` directly only writes/activates a slot;
it does not provide the wizard's overall rollback transaction.

The installer flashes `boot.img` and `system.img` to their respective slot
partitions. It does not identify the OS or check image hashes or headers.
`write_data` controls provisioning for any image pair. With `false` (the
default), or without `--config`, only the images are installed. A fresh clean
EchoMuse installation requires provisioned data at first boot. Other systems
can have their own setup and may ignore the EchoMuse data directory.

The installer checks free space separately before each image upload. It uses
the mounted Userdata volume when it has at least that image's size plus an
8 MiB reserve free. Otherwise it uses a private RAM tmpfs sized for that image,
requiring available recovery RAM of at least the image size plus 32 MiB.
The selected storage is printed for each image. Each staged image is removed
after its verified flash, before checking space and uploading the next image.
If neither storage has enough space, installation stops without activating the slot.
It flashes the inactive slot with storage readback for write errors. When
`write_data` is enabled, it stages settings in the target slot's provisioning
directory, then activates the slot. Current EchoMuse images apply those settings
on boot and mount `echomuse-clean-v1-shared/data` from Userdata in both slots.
The application, models, Wi-Fi, keys, and pairing are shared. Boot-control
directories are separate. With shared data already initialized, a blank ADB key
field preserves the existing key. EchoMuse discovers the controller by mDNS
and uses the controller's normal approval process.
Use compatible EchoMuse image pairs in both slots. Flashing a different system
image does not replace the application or models already in shared Userdata.

Keep the filled JSON local because it contains your Wi-Fi password.

### Write individual images

TWRP **Install Image** offers Boot A, Boot B, System A Image and System B Image.
Boot images must use the Android boot-image format and fit 15,990,784 bytes;
kernel and ramdisk belong inside `boot.img`, not separate NAND partitions.
System images are written to the existing UBI volume with `UBI_IOCVOLUP`;
the UBI layout is preserved. Arbitrary image content does not imply that its
kernel, DTB, filesystem or userspace will boot on this device.

The same path is available through ADB. First check the active slot:

```sh
adb -s 0123456789ABCDEF shell /sbin/crumpet-bcb.sh status
adb -s 0123456789ABCDEF shell /sbin/crumpet-active-slot.sh
adb -s 0123456789ABCDEF push boot.img /tmp/boot.img
# Example only when A is INACTIVE; otherwise target boot_b.
adb -s 0123456789ABCDEF shell /sbin/crumpet-flash.sh boot_a /tmp/boot.img
```

`crumpet-flash.sh system_a /tmp/system.img` similarly writes an inactive system
volume. An optional third SHA256 argument checks the chosen source image;
there is no factory-image hash whitelist for this image-writing path. Both
backends verify readback. Writes to the active boot/system slot are refused.
`crumpet-backup.sh boot_a /tmp/original-boot-a.img` can back up a boot partition.

For a matching boot+system pair, push a directory with `target-slot` (`a` or
`b`), `boot.img`, `system.img`, and exactly their two entries in `SHA256SUMS`.
`/sbin/crumpet-apply-plan.sh /tmp/plan` validates both hashes and writes the
inactive pair; add `--activate` to switch A/B metadata only after both writes
succeed. Do not activate a slot with an unmatched boot/system pair.

The installer does not reboot automatically. Sync and unmount writable volumes
before a controlled cold start. USB waiting after an early-loader failure is
not evidence of stock Fastboot; check USB enumeration and UART. BROM is not
required for this installation and is not assumed available on other units.
