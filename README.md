# TWRP Device Tree & Host Installer for Amazon Echo MT8167 (`crumpet`)

> Developed together with [@seborbie](https://github.com/seborbie).

Fork of [`R0rt1z2/twrp_device_amazon_echo-mt8167`](https://github.com/R0rt1z2/twrp_device_amazon_echo-mt8167) with full **Echo Dot 3rd Gen Refresh (`crumpet`)** RAM-TWRP Fastboot booting, a Windows installation wizard, NAND backup & transaction rollback tooling, an OEM-free persistent bootchain installer, and an on-device FireOS Root-ADB (USB + WLAN) patcher.

No BROM access is required, and no Amazon firmware binaries are stored in this repository.

> [!WARNING]
> **Permanent brick risk without BROM access:** Installing the persistent bootchain patch modifies the early boot stages (`brhgptpl_0` Preloader and `tee1`). If an error or power loss occurs during these writes—or if an unsupported hardware/firmware variant fails early boot—**there is no software recovery path without BROM access**, which can **permanently brick the device**. Always take the full NAND backup offered by the installer, keep power connected throughout flashing, and proceed at your own risk.

## Download

Prebuilt, self-contained bundles (`crumpet-twrp-fastboot.zip` + `.sha256`) are published under [**GitHub Releases**](https://github.com/Devily0204/twrp_device_amazon_echo-mt8167/releases/latest).

## What This Provides (`crumpet`)

- **RAM-only TWRP via stock LK Fastboot** (`crumpet-twrp.bin` + `tools/run_crumpet_fastboot.py`) — boots TWRP directly into RAM without touching NAND, capturing the unit's original IDME, devinfo, and preloader ATAGs.
- **Interactive Installer Wizard** (`Install-Crumpet.ps1` on Windows, `./install-crumpet.sh` on Linux/macOS) with three modes:
  1. **Bootchain patch + Boot/System images** — flashes custom `boot.img` and `system.img` pairs (e.g. EchoMuse) into the inactive A/B slot with mandatory pre-write snapshots, automatic rollback on error, optional Wi-Fi/ADB provisioning (`echomuse-install.json`), slot activation, and clean unmount/poweroff.
  2. **Bootchain patch only (`-BootchainOnly`)** — installs or verifies the Preloader/TEE1 bootchain patch (including Action-button LK Fastboot and software dummy MEID `EchoMuseDummyID1`) while leaving Boot, System, active slot, and Userdata completely untouched.
  3. **Bootchain patch + FireOS Root-ADB (`-RootAdb`)** — enables **USB + WLAN (`tcp/5555`) Root-ADB** (or USB-only with `-UsbOnly`) on stock FireOS by reading and patching the Dot's own `boot` and read-only `system` partitions in RAM-TWRP:
     - 0 bytes written to `system` or `userdata`
     - Patches `sbin/adbd` (4-byte auto-root branch) and `sepolicy` (pure-Python 2-rule patch: `allow init su:process transition` + `genfscon ramfs /`)
     - Keeps global SELinux **`Enforcing`** and ADB public-key authentication **enabled**
     - Authorizes your PC's ADB public key (`-AdbPublicKey`, `adb.public_key_file` in `echomuse-install.json`, or `%USERPROFILE%\.android\adbkey.pub`)
- **Full NAND Partition Backup & Rollback** — `tools/backup_device.py` backs up all TWRP-visible MTD partitions with double-read SHA-256 verification; `tools/install_transaction.py` snapshots affected partitions before writing and automatically restores them on failure.
- **OEM-Free Bootchain Assets** — `assets/bootchain/` contains only metadata and self-authored patches. The two signed Fire OS 6.5.4.8 (`NS6548/3252`) donor components (~2.2 MiB) are extracted and SHA-256-verified on demand via `tools/donor_ota.py` (from Amazon's official OTA CDN or a local OTA file) and cached locally under `donor-cache/`.

## Prerequisites

### Windows

- **Python 3.9+** (`pyusb`, `libusb-package`, and `keystone-engine` are installed automatically by the wizard if missing)
- **Android Platform Tools** (`adb.exe` on `PATH`, or pass `-Adb <path>`)
- **USB Drivers**:
  - Crumpet Fastboot (`VID_0BB4&PID_0C01`) bound to **WinUSB** (e.g. via [Zadig](https://zadig.akeo.ie/))
  - Standard Android USB ADB driver for TWRP recovery
- **Cables**: Micro-USB **data** cable (the USB port is under the rubber base pad) and the Echo Dot power adapter

### Linux / macOS
- **Python 3.9+** (`python3-venv` on Debian/Ubuntu; the wizard automatically creates a local `.venv` and installs `pyusb` and `keystone-engine` if missing)
- **Android Platform Tools** (`adb` on `PATH`, e.g. `sudo apt install adb`, or pass `--adb <path>`)
- **libusb 1.0** (e.g. `sudo apt install libusb-1.0-0` on Debian/Ubuntu, `brew install libusb` on macOS)
- **Linux USB permissions** (no Zadig/WinUSB needed): either run `./install-crumpet.sh` with `sudo` or add a udev rule once:
  ```bash
  echo 'SUBSYSTEM=="usb", ATTR{idVendor}=="0bb4", ATTR{idProduct}=="0c01", MODE="0666"' | sudo tee /etc/udev/rules.d/51-crumpet-fastboot.rules
  sudo udevadm control --reload-rules && sudo udevadm trigger
  ```

## Entering Fastboot on Crumpet

1. Unplug the Echo Dot from power.
2. Connect the Echo Dot to your PC with a USB data cable.
3. Press and hold the **Action button** (the dot button).
4. While holding the Action button, plug the power cable into the Echo Dot.

Once Windows detects the Fastboot USB interface (`0BB4:0C01`), you can release the button.

## Quick Start

1. Download and extract the entire `crumpet-twrp-fastboot.zip` into one folder.
2. Open PowerShell in that folder and start the interactive wizard:

```powershell
powershell.exe -NoProfile -File .\Install-Crumpet.ps1
```

You can also invoke modes directly from the command line:

```powershell
# Mode 1: Bootchain patch + Boot/System images
powershell.exe -NoProfile -File .\Install-Crumpet.ps1 -Images C:\path\to\images

# Mode 2: Bootchain patch only
powershell.exe -NoProfile -File .\Install-Crumpet.ps1 -BootchainOnly

# Mode 3: Bootchain patch + FireOS Root-ADB (USB + WLAN tcp/5555)
powershell.exe -NoProfile -File .\Install-Crumpet.ps1 -RootAdb

# Mode 3 (USB only, custom ADB public key)
powershell.exe -NoProfile -File .\Install-Crumpet.ps1 -RootAdb -UsbOnly -AdbPublicKey C:\path\to\adbkey.pub

# Offline preflight checks
powershell.exe -NoProfile -File .\Install-Crumpet.ps1 -BootchainOnly -CheckOnly
powershell.exe -NoProfile -File .\Install-Crumpet.ps1 -RootAdb -CheckOnly
```

### Linux / macOS

```bash
chmod +x ./install-crumpet.sh
./install-crumpet.sh
```

Direct mode flags on Linux / macOS:

```bash
# Mode 1: Bootchain patch + Boot/System images
./install-crumpet.sh --images /path/to/images

# Mode 2: Bootchain patch only
./install-crumpet.sh --bootchain-only

# Mode 3: Bootchain patch + FireOS Root-ADB (USB + WLAN tcp/5555)
./install-crumpet.sh --root-adb

# Mode 3 (USB only, custom ADB public key)
./install-crumpet.sh --root-adb --usb-only --adb-public-key ~/.android/adbkey.pub

# Offline preflight checks
./install-crumpet.sh --bootchain-only --check-only
./install-crumpet.sh --root-adb --check-only
```

Useful optional flags: `-Python <path>`, `-Adb <path>`, `-LibusbDir <dir>`, `-Config <json>`, `-DonorOta <ota.bin>`, `-DonorDir <dir>`, `-DownloadDonor`.

## Documentation

- [`crumpet/HOST-INSTALLER.md`](crumpet/HOST-INSTALLER.md) — full cross-platform CLI reference, rollback recovery (`--rollback`), standalone backup, donor extraction, and manual flashing.
- [`crumpet/FASTBOOT.md`](crumpet/FASTBOOT.md) — RAM-TWRP architecture, memory layout, and building the Fastboot bundle from source via `tools/package_fastboot.sh`.

## Safety Notes

- Keep power connected during NAND writes. Power loss mid-write cannot be rolled back automatically.
- Per-device backups under `private-backups/` contain device identity (`idme_nand`, serials, credentials, userdata) — keep them private and never commit them to a public repository.
- Hardware-verified on Echo Dot 3rd Gen Refresh (`crumpet`, Fire OS `NS6575/8349N`). Use at your own risk.

## Credits & Open-Source Notices

- **[devily (@Devily0204)](https://github.com/Devily0204)** — co-developer of the Crumpet TWRP device tree and host installer.
- **[@R0rt1z2](https://github.com/R0rt1z2)** — author of the upstream MT8167 TWRP device tree ([`R0rt1z2/twrp_device_amazon_echo-mt8167`](https://github.com/R0rt1z2/twrp_device_amazon_echo-mt8167)) and the foundation behind many Amazon Echo unlocks; this repository and solution would likely not exist without his work.
- `assets/root-adb/busybox` is a statically linked ARM **BusyBox v1.38.0** binary (licensed under GPLv2), used in the optional Root-ADB initramfs overlay.
