#requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Images,
    [string]$Config,
    [string]$Python,
    [string]$Adb,
    [string]$LibusbDir,
    [string]$DonorDir,
    [string]$DonorOta,
    [string]$AdbPublicKey,
    [switch]$DownloadDonor,
    [switch]$BootchainOnly,
    [switch]$RootAdb,
    [switch]$UsbOnly,
    [switch]$CheckOnly
)

$ErrorActionPreference = 'Stop'
$bundle = $PSScriptRoot
$step = 'Bundle'

function Find-Program([string]$Path, [string[]]$Names, [string]$HelpText) {
    $candidates = if ($Path) { @($Path) } else { $Names }
    foreach ($name in $candidates) {
        if (Test-Path -LiteralPath $name -PathType Leaf) {
            return (Resolve-Path -LiteralPath $name).Path
        }
        $command = Get-Command -Name $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($command) { return $command.Source }
    }
    throw $HelpText
}

function Invoke-Checked([string]$Program, [string[]]$Arguments, [string]$Description) {
    $ErrorActionPreference = 'Continue'
    $output = @(& $Program @Arguments 2>&1)
    $code = $LASTEXITCODE
    $message = ($output | ForEach-Object { $_.ToString() }) -join "`n"
    if ($code -ne 0) { throw "$Description (exit code $code). $message" }
    return $message.Trim()
}

function Get-HostAdbPublicKey([string]$ProfileDirectory) {
    if (-not $ProfileDirectory) { throw 'Could not locate the Windows user profile.' }
    $keyDirectory = Join-Path $ProfileDirectory '.android'
    $privateKey = Join-Path $keyDirectory 'adbkey'
    $publicKey = "$privateKey.pub"
    if ((Test-Path -LiteralPath $privateKey -PathType Leaf) -and
        (Test-Path -LiteralPath $publicKey -PathType Leaf)) {
        Write-Host "Using the existing public ADB key: $publicKey"
        return $publicKey
    }
    if ((Test-Path -LiteralPath $privateKey) -or (Test-Path -LiteralPath $publicKey)) {
        throw "The ADB key pair in $keyDirectory is incomplete. Restore the missing file or set adb.public_key_file to another valid public key."
    }

    $staging = Join-Path $keyDirectory ('.crumpet-keygen-' + [guid]::NewGuid().ToString('N'))
    $null = [IO.Directory]::CreateDirectory($staging)
    $stagedPrivate = Join-Path $staging 'adbkey'
    $stagedPublic = "$stagedPrivate.pub"
    try {
        $null = Invoke-Checked $adbPath @('keygen', $stagedPrivate) 'Could not generate the ADB key pair'
        if (-not (Test-Path -LiteralPath $stagedPrivate -PathType Leaf) -or
            -not (Test-Path -LiteralPath $stagedPublic -PathType Leaf)) {
            throw 'ADB keygen did not produce both key files.'
        }
        # File.Move fails if another ADB process already created a destination.
        [IO.File]::Move($stagedPrivate, $privateKey)
        [IO.File]::Move($stagedPublic, $publicKey)
    } finally {
        [IO.File]::Delete($stagedPrivate)
        [IO.File]::Delete($stagedPublic)
        [IO.Directory]::Delete($staging)
    }
    Write-Host "Created an ADB key pair. Public key: $publicKey"
    return $publicKey
}

function Resolve-ConfigAdbPublicKey([string]$ConfigFile) {
    if (-not $ConfigFile -or -not (Test-Path -LiteralPath $ConfigFile -PathType Leaf)) { return $null }
    $resolvedCfg = (Resolve-Path -LiteralPath $ConfigFile).Path
    $settings = Get-Content -LiteralPath $resolvedCfg -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $settings -or -not $settings.adb -or -not $settings.adb.public_key_file) { return $null }
    $rawKey = ([string]$settings.adb.public_key_file).Trim()
    if (-not $rawKey) { return $null }
    if ($rawKey -eq '~' -or $rawKey.StartsWith('~/') -or $rawKey.StartsWith('~\')) {
        $homeDir = [Environment]::GetFolderPath('UserProfile')
        $rawKey = if ($rawKey.Length -gt 2) { Join-Path $homeDir $rawKey.Substring(2) } else { $homeDir }
    }
    $candidate = if ([IO.Path]::IsPathRooted($rawKey)) { $rawKey } else { Join-Path (Split-Path -Parent $resolvedCfg) $rawKey }
    if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
        throw "ADB public key configured in $resolvedCfg was not found: $candidate"
    }
    return (Resolve-Path -LiteralPath $candidate).Path
}

function Get-AdbDevices {
    $listing = Invoke-Checked $adbPath @('devices') 'Could not read the ADB device list'
    foreach ($line in $listing -split '\r?\n') {
        if ($line -match '^(\S+)\s+(recovery|sideload|device|offline|unauthorized|bootloader)(?:\s|$)') {
            [pscustomobject]@{ Serial = $Matches[1]; State = $Matches[2] }
        }
    }
}

function Wait-ForTwrp {
    while ($true) {
        $devices = @(Get-AdbDevices)
        if ($devices.Count -eq 1 -and $devices[0].State -eq 'recovery') { return $devices[0].Serial }
        if ($devices.Count -gt 1) {
            $summary = ($devices | ForEach-Object { "$($_.Serial) ($($_.State))" }) -join ', '
            Write-Host "Multiple ADB devices found: $summary." -ForegroundColor Yellow
            Write-Host 'Keep only the target Dot connected (or run "adb disconnect <ip:port>" for stale network devices).' -ForegroundColor Yellow
        } elseif ($devices.Count -eq 1) {
            Write-Host "ADB reports '$($devices[0].State)'. Waiting for TWRP in normal recovery mode." -ForegroundColor Yellow
        } else {
            Write-Host 'ADB cannot see the Dot. Check that TWRP is running and the USB ADB driver is working.' -ForegroundColor Yellow
        }
        if ((Read-Host 'Press Enter to check again, or Q to quit') -match '^q$') { throw 'Cancelled.' }
    }
}

function Test-FastbootInterface {
    try {
        $usb = @(Get-PnpDevice -PresentOnly -ErrorAction Stop | Where-Object InstanceId -Match '^USB\\VID_0BB4&PID_0C01(?:[&\\]|$)')
        if ($usb.Count -eq 0) {
            Write-Host 'Windows cannot see the Crumpet Fastboot interface (0BB4:0C01).' -ForegroundColor Yellow
            return $false
        }
        foreach ($device in $usb) {
            $driver = Get-PnpDeviceProperty -InstanceId $device.InstanceId -KeyName 'DEVPKEY_Device_Service' -ErrorAction SilentlyContinue
            $service = if ($driver -and $driver.Data) { $driver.Data } else { 'driver service not detected' }
            Write-Host "Windows detects Crumpet Fastboot. Driver service: $service. Status: $($device.Status)."
            if ($service -ne 'WinUSB' -or $device.Status -ne 'OK') {
                Write-Host 'Check the driver binding in Device Manager. Zadig can install the driver if needed.' -ForegroundColor Yellow
            }
        }
        return $true
    } catch {
        Write-Host 'Could not read the Windows driver status. Check it in Device Manager.' -ForegroundColor Yellow
        return $false
    }
}

function Find-LibusbDirectory {
    $dirs = if ($LibusbDir) { @($LibusbDir) } else {
        @($bundle, (Join-Path $bundle 'libusb'), (Split-Path -Parent $adbPath)) + ($env:Path -split ';')
    }
    foreach ($dir in $dirs) {
        if (-not $dir) { continue }
        $candidate = Join-Path -Path $dir.Trim('"') -ChildPath 'libusb-1.0.dll' -ErrorAction SilentlyContinue
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf -ErrorAction SilentlyContinue)) {
            Write-Host "Found libusb-1.0.dll: $candidate"
            return (Resolve-Path -LiteralPath $dir.Trim('"')).Path
        }
    }
    if ($LibusbDir) { throw "libusb-1.0.dll is missing from the specified directory: $LibusbDir" }
    return $null
}

function Start-RamTwrp {
    $usbDirectory = Find-LibusbDirectory
    try {
        $null = Invoke-Checked $pythonPath ($pythonArgs + @('-c', 'import usb.core; import usb.backend.libusb1')) 'PyUSB is missing'
    } catch {
        Write-Host 'Installing the PyUSB dependency to start TWRP.'
        $null = Invoke-Checked $pythonPath ($pythonArgs + @('-m', 'pip', 'install', 'pyusb')) 'Could not install PyUSB'
    }
    $backendCheck = @'
import os
import sys
from pathlib import Path
import usb.backend.libusb1

dll_directory = None
library_path = None
if len(sys.argv) > 1:
    library_path = Path(sys.argv[1]).resolve() / 'libusb-1.0.dll'
    dll_directory = os.add_dll_directory(str(library_path.parent))
    backend = usb.backend.libusb1.get_backend(find_library=lambda name: str(library_path))
else:
    backend = usb.backend.libusb1.get_backend()
    if backend is None:
        import libusb_package
        library_path = libusb_package.get_library_path()
        backend = libusb_package.get_libusb1_backend()
if backend is None:
    raise SystemExit('Could not load libusb. Check that the DLL matches the Python architecture.')
if library_path is not None:
    print(library_path.parent)
'@
    $backendArgs = $pythonArgs + @('-c', $backendCheck)
    if ($usbDirectory) { $backendArgs += $usbDirectory }
    try {
        $usbDirectory = Invoke-Checked $pythonPath $backendArgs 'Python cannot use libusb'
    } catch {
        if ($LibusbDir) { throw }
        Write-Host 'Installing the matching libusb DLL using libusb-package.'
        $null = Invoke-Checked $pythonPath ($pythonArgs + @('-m', 'pip', 'install', '--only-binary=:all:', 'libusb-package')) 'Could not install the libusb DLL. Check internet access and pip in the selected Python environment'
        $usbDirectory = Invoke-Checked $pythonPath ($pythonArgs + @('-c', $backendCheck)) 'Could not load libusb after automatic setup'
    }
    if ($usbDirectory) { Write-Host "Using libusb from: $usbDirectory" }
    $runnerArgs = $pythonArgs + @(
        (Join-Path $bundle 'tools/run_crumpet_fastboot.py'),
        '--bundle', (Join-Path $bundle 'crumpet-twrp.bin'),
        '--adb', $adbPath,
        '--execute'
    )
    if ($usbDirectory) { $runnerArgs += @('--libusb-dir', $usbDirectory) }
    Write-Host 'Starting RAM-TWRP through Fastboot. Waiting for the USB ADB connection (up to 120 seconds).'
    $null = Invoke-Checked $pythonPath $runnerArgs 'Could not start RAM-TWRP. Check the Fastboot driver binding and the starter message below'
    Write-Host 'RAM-TWRP has started.'
}

function Ensure-Keystone {
    try {
        $null = Invoke-Checked $pythonPath ($pythonArgs + @('-c', 'import keystone')) 'Keystone is missing'
    } catch {
        Write-Host 'Installing Keystone to build the boot patch.'
        $null = Invoke-Checked $pythonPath ($pythonArgs + @('-m', 'pip', 'install', 'keystone-engine')) 'Could not install Keystone'
    }
}

function Ensure-DonorBootchain {
    $donorTool = Join-Path $bundle 'tools/donor_ota.py'
    $cacheDir = Join-Path $bundle 'donor-cache'
    if ($DonorDir) {
        $resolved = (Resolve-Path -LiteralPath $DonorDir).Path
        $null = Invoke-Checked $pythonPath ($pythonArgs + @($donorTool, '--check', $resolved)) "Donor directory is invalid: $resolved"
        return $resolved
    }
    if ($DonorOta) {
        $resolvedOta = (Resolve-Path -LiteralPath $DonorOta).Path
        Write-Host "Extracting and verifying NS6548/3252 donor bootchain components from $resolvedOta."
        $null = Invoke-Checked $pythonPath ($pythonArgs + @($donorTool, '--ota', $resolvedOta, '--out', $cacheDir)) 'Could not extract verified NS6548/3252 donor files from the specified OTA'
        return $cacheDir
    }
    try {
        $null = Invoke-Checked $pythonPath ($pythonArgs + @($donorTool, '--check', $cacheDir)) 'Donor cache missing'
        Write-Host "Using cached NS6548/3252 donor components from $cacheDir."
        return $cacheDir
    } catch {
        # Not cached yet; offer download or local OTA path.
    }
    if ($DownloadDonor) {
        Write-Host 'Downloading verified Fire OS 6.5.4.8 (NS6548/3252) donor bootchain components (~2.2 MiB) from Amazon CDN.'
        $null = Invoke-Checked $pythonPath ($pythonArgs + @($donorTool, '--download', '--out', $cacheDir)) 'Could not download verified NS6548/3252 donor files'
        return $cacheDir
    }
    Write-Host 'The bootchain patch needs two signed Fire OS 6.5.4.8 (NS6548/3252) donor components (~2.2 MiB),'
    Write-Host 'which are not bundled in this repository and will be cached locally under donor-cache.'
    while ($true) {
        $choice = (Read-Host 'Download from Amazon''s official Fire OS 6.5.4.8 OTA CDN? Enter/Y = Download, path = Local NS6548 OTA file, N = Cancel').Trim().Trim('"')
        if ($choice -match '^(n|no)$') {
            throw 'Cancelled: signed Fire OS 6.5.4.8 (NS6548/3252) donor components are required.'
        }
        if ($choice -match '^(|y|yes)$') {
            Write-Host 'Downloading verified Fire OS 6.5.4.8 (NS6548/3252) donor bootchain components (~2.2 MiB)...'
            $null = Invoke-Checked $pythonPath ($pythonArgs + @($donorTool, '--download', '--out', $cacheDir)) 'Could not download verified NS6548/3252 donor files'
            return $cacheDir
        }
        if (Test-Path -LiteralPath $choice -PathType Leaf) {
            $resolvedOta = (Resolve-Path -LiteralPath $choice).Path
            Write-Host "Extracting verified NS6548/3252 donor components from $resolvedOta..."
            $null = Invoke-Checked $pythonPath ($pythonArgs + @($donorTool, '--ota', $resolvedOta, '--out', $cacheDir)) 'Could not extract verified NS6548/3252 donor files from that file'
            return $cacheDir
        }
        Write-Host "File not found: $choice" -ForegroundColor Yellow
    }
}

function Backup-Device {
    $backupArgs = $pythonArgs + @(
        (Join-Path $bundle 'tools/backup_device.py'),
        '--adb', $adbPath, '--serial', $serial, '--output', $fullBackupPath
    )
    Write-Host "Backing up all TWRP-visible NAND partitions to the PC: $fullBackupPath"
    & $pythonPath @backupArgs
    if ($LASTEXITCODE -ne 0) {
        throw 'The full partition backup failed. Installation stopped. Check the message and manifest.json in the backup directory.'
    }
}

try {
    foreach ($file in @('tools/install_slot.py', 'tools/install_transaction.py', 'tools/install_bootchain.py', 'tools/donor_ota.py', 'tools/sepolicy_patch.py', 'tools/patch_fireos_root_adb.py', 'tools/backup_device.py', 'tools/finish_install.py', 'tools/run_crumpet_fastboot.py', 'assets/rollback/tools.json', 'assets/rollback/crumpet-rollback-mtd', 'assets/rollback/crumpet-rollback-ubi', 'assets/bootchain/profile.json', 'assets/root-adb/manifest.json', 'assets/root-adb/slot-entry.bin', 'assets/root-adb/busybox', 'recovery-tools.json', 'echomuse-install.json', 'crumpet-twrp.bin', 'crumpet-twrp.json')) {
        if (-not (Test-Path -LiteralPath (Join-Path $bundle $file) -PathType Leaf)) {
            throw "Missing bundle file: $file. Extract the entire ZIP into one directory."
        }
    }

    $step = 'Python and ADB'
    $pythonPath = Find-Program $Python @('py.exe', 'python.exe') 'Python is missing. Install Python 3.9+ and restart the wizard, or specify -Python.'
    $pythonArgs = @()
    if ([IO.Path]::GetFileName($pythonPath) -ieq 'py.exe') { $pythonArgs = @('-3') }
    $version = Invoke-Checked $pythonPath ($pythonArgs + @('-c', 'import sys; print(sys.version.split()[0]); sys.exit(sys.version_info < (3, 9))')) 'Python 3.9 or newer is required'
    $adbPath = Find-Program $Adb @((Join-Path $bundle 'platform-tools/adb.exe'), 'adb.exe') 'adb.exe is missing. Install Android Platform Tools, add them to PATH, or specify -Adb.'
    $null = Invoke-Checked $adbPath @('version') 'ADB could not start. Check the Platform Tools installation'
    Write-Host "Python $version and ADB are ready."

    $step = 'Installation mode'
    if ($BootchainOnly -and $RootAdb) {
        throw '-BootchainOnly and -RootAdb cannot be combined.'
    }
    if ($BootchainOnly -and ($Images -or ($Config -and $Config -ne '-'))) {
        throw '-BootchainOnly cannot be combined with -Images or -Config.'
    }
    if ($RootAdb -and $Images) {
        throw '-RootAdb cannot be combined with -Images.'
    }
    if ($UsbOnly -and -not $RootAdb) {
        throw '-UsbOnly can only be used together with -RootAdb.'
    }
    if (-not $BootchainOnly -and -not $RootAdb -and -not $Images -and -not $Config) {
        Write-Host 'Installation mode:'
        Write-Host '  1 - Bootchain patch + Boot/System images (default)'
        Write-Host '  2 - Bootchain patch only (keep existing Boot/System slots untouched)'
        Write-Host '  3 - Bootchain patch + FireOS Root-ADB (USB + WLAN, patches Boot from this Dot)'
        do {
            $modeChoice = (Read-Host 'Select mode: Enter/1 = Images, 2/B = Boot patch only, 3/R = FireOS Root-ADB, Q = Quit').Trim()
        } while ($modeChoice -notmatch '^(|1|2|b|boot|bootchain|3|r|root|rootadb|q|quit)$')
        if ($modeChoice -match '^(q|quit)$') { throw 'Cancelled.' }
        if ($modeChoice -match '^(2|b|boot|bootchain)$') { $BootchainOnly = $true }
        if ($modeChoice -match '^(3|r|root|rootadb)$') { $RootAdb = $true }
    }

    $resolvedConfig = $null
    $adbKeyArgs = @()
    $rootAdbPublicKey = $null
    if ($BootchainOnly) {
        Write-Host 'Mode: Bootchain patch only. Boot/System slots, active slot, and Userdata will not be modified.'
        if ($CheckOnly) { exit 0 }
    } elseif ($RootAdb) {
        $step = 'Root-ADB assets and key'
        $checkArgs = $pythonArgs + @((Join-Path $bundle 'tools/patch_fireos_root_adb.py'), '--check-assets')
        if ($AdbPublicKey) {
            if (-not (Test-Path -LiteralPath $AdbPublicKey -PathType Leaf)) { throw "ADB public key not found: $AdbPublicKey" }
            $rootAdbPublicKey = (Resolve-Path -LiteralPath $AdbPublicKey).Path
            Write-Host "Using specified public ADB key: $rootAdbPublicKey"
        } elseif ($Config -ne '-') {
            $cfgCandidate = if ($Config) { $Config } else { Join-Path $bundle 'echomuse-install.json' }
            if ($Config -and -not (Test-Path -LiteralPath $cfgCandidate -PathType Leaf)) { throw "JSON file not found: $Config" }
            $cfgKey = Resolve-ConfigAdbPublicKey $cfgCandidate
            if ($cfgKey) {
                $rootAdbPublicKey = $cfgKey
                Write-Host "Using public ADB key from $(Split-Path -Leaf $cfgCandidate): $rootAdbPublicKey"
            }
        }
        if ($rootAdbPublicKey) { $checkArgs += @('--adb-public-key', $rootAdbPublicKey) }
        $assetStatus = Invoke-Checked $pythonPath $checkArgs 'Root-ADB assets or ADB public key are invalid'
        $transportDesc = if ($UsbOnly) { 'USB only' } else { 'USB + WLAN (tcp/5555)' }
        Write-Host "Mode: Bootchain patch + FireOS Root-ADB ($transportDesc). $assetStatus."
        if ($CheckOnly) { exit 0 }
        if (-not $rootAdbPublicKey) {
            $rootAdbPublicKey = Get-HostAdbPublicKey ([Environment]::GetFolderPath('UserProfile'))
            $null = Invoke-Checked $pythonPath ($pythonArgs + @((Join-Path $bundle 'tools/patch_fireos_root_adb.py'), '--check-assets', '--adb-public-key', $rootAdbPublicKey)) 'Could not validate the selected public ADB key'
        }
    } else {
        $step = 'Images and configuration'
        if (-not $Images) {
            $Images = (Read-Host 'Directory containing boot.img and system.img').Trim().Trim('"')
        }
        if (-not $Images -or -not (Test-Path -LiteralPath $Images -PathType Container)) { throw "Image directory not found: $Images" }
        $Images = (Resolve-Path -LiteralPath $Images).Path
        if (-not $Config -and -not $CheckOnly) {
            Write-Host "Press Enter to use $bundle\echomuse-install.json. Enter '-' to install images without data setup."
            $Config = (Read-Host 'Path to the JSON file').Trim().Trim('"')
            if (-not $Config) { $Config = Join-Path $bundle 'echomuse-install.json' }
        }
        $installArgs = $pythonArgs + @((Join-Path $bundle 'tools/install_slot.py'), '--images', $Images, '--adb', $adbPath)
        if ($Config -and $Config -ne '-') {
            if (-not (Test-Path -LiteralPath $Config -PathType Leaf)) { throw "JSON file not found: $Config" }
            $resolvedConfig = (Resolve-Path -LiteralPath $Config).Path
            $installArgs += @('--config', $resolvedConfig)
        }
        $setup = Invoke-Checked $pythonPath ($installArgs + @('--check')) 'Image files or configuration are missing or invalid'
        if ($setup -eq 'EchoMuse data setup enabled') {
            Write-Host 'Both image files are present. Wi-Fi and the optional ADB key will be configured.'
        } else {
            Write-Host 'Both image files are present. Data setup is disabled (write_data).'
            Write-Host 'Data setup must be enabled when installing a clean EchoMuse system for the first time.'
        }
        if ($CheckOnly) { exit 0 }

        if ($setup -eq 'EchoMuse data setup enabled') {
            $settings = Get-Content -LiteralPath $resolvedConfig -Raw -Encoding UTF8 | ConvertFrom-Json
            if (-not $settings.adb.public_key_file) {
                do {
                    $keyChoice = (Read-Host 'Authorize this PC for USB root ADB? Y = use or create its ADB key, Enter/N = skip').Trim()
                } while ($keyChoice -notmatch '^(|y|yes|n|no)$')
                if ($keyChoice -match '^(y|yes)$') {
                    $step = 'ADB key setup'
                    $publicKey = Get-HostAdbPublicKey ([Environment]::GetFolderPath('UserProfile'))
                    $adbKeyArgs = @('--adb-public-key', $publicKey)
                    $null = Invoke-Checked $pythonPath ($installArgs + $adbKeyArgs + @('--check')) 'Could not validate the selected public ADB key'
                }
            }
        }
    }

    $step = 'Fastboot and recovery'
    $devices = @(Get-AdbDevices)
    if (@($devices | Where-Object State -eq 'recovery').Count -eq 0) {
        Write-Host 'To enter Fastboot on the Dot:'
        Write-Host '  1. Unplug the Dot from power.'
        Write-Host '  2. Connect the Dot to this PC with a USB data cable.'
        Write-Host '  3. Press and hold the Action button (dot button).'
        Write-Host '  4. While holding the Action button, plug the power cable into the Dot.'
        while ($true) {
            $choice = Read-Host 'Press Enter to check Fastboot, T to check TWRP instead, or Q to quit'
            if ($choice -ieq 'q') { throw 'Cancelled.' }
            if ($choice -ieq 't') { break }
            if (Test-FastbootInterface) {
                $step = 'Start RAM-TWRP'
                Start-RamTwrp
                break
            }
            Write-Host 'Check the Action button and the USB data cable.' -ForegroundColor Yellow
        }
    }
    $serial = Wait-ForTwrp
    $step = 'TWRP and target slot'
    $recovery = @('-s', $serial, 'shell')
    $device = Invoke-Checked $adbPath ($recovery + @('getprop ro.product.device')) 'Could not read the TWRP device name'
    $twrp = Invoke-Checked $adbPath ($recovery + @('getprop ro.twrp.version')) 'Could not read the TWRP version'
    if ($device -ne 'crumpet' -or -not $twrp) { throw "Unsupported recovery. Device: '$device', TWRP: '$twrp'." }
    $null = Invoke-Checked $adbPath ($recovery + @('test -x /sbin/crumpet-bootchain')) 'The bootchain helper is missing from RAM-TWRP. Start RAM-TWRP from the current ZIP'
    if (-not $BootchainOnly -and -not $RootAdb) {
        $null = Invoke-Checked $adbPath ($recovery + @('grep -q -- --raw /sbin/crumpet-flash.sh')) 'The slot helper is missing or older than this bundle. Start RAM-TWRP from the current ZIP'
    }
    $active = Invoke-Checked $adbPath ($recovery + @('/sbin/crumpet-active-slot.sh')) 'Could not read the active slot from misc'
    if ($active -notin @('a', 'b')) { throw "Invalid active slot: '$active'." }
    $target = if ($active -eq 'a') { 'B' } else { 'A' }

    $rootAdbInfo = $null
    if ($RootAdb) {
        $step = 'Inspect FireOS slots for Root-ADB'
        $inspectRaw = Invoke-Checked $pythonPath ($pythonArgs + @(
            (Join-Path $bundle 'tools/patch_fireos_root_adb.py'),
            '--adb', $adbPath, '--serial', $serial, '--inspect-json'
        )) 'Could not find a supported Stock FireOS system slot on this Dot'
        $rootAdbInfo = $inspectRaw | ConvertFrom-Json
    }

    $step = 'Backup selection'
    Write-Host 'Optional full partition backup, including both slots, Userdata, and device data.'
    Write-Host 'The backup contains personal data. It excludes raw NAND OOB/ECC data and the BBT area not exposed as a partition.'
    do {
        $backupChoice = (Read-Host 'Back up to the PC before installation? Enter/Y = Yes, N = No').Trim()
    } while ($backupChoice -notmatch '^(|y|yes|n|no)$')
    $fullBackupPath = $null
    if ($backupChoice -notmatch '^(n|no)$') {
        $defaultBackup = Join-Path $bundle ('private-backups/full-' + [guid]::NewGuid().ToString('N'))
        Write-Host "Press Enter to use $defaultBackup"
        $fullBackupPath = (Read-Host 'New backup directory on the PC').Trim().Trim('"')
        if (-not $fullBackupPath) { $fullBackupPath = $defaultBackup }
        $fullBackupPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($fullBackupPath)
        if (Test-Path -LiteralPath $fullBackupPath) { throw 'The backup destination already exists. Choose a new directory for each backup.' }
    }
    if ($BootchainOnly) {
        $backupPath = Join-Path $bundle ('private-backups/bootchain-' + [guid]::NewGuid().ToString('N'))
        Write-Host "TWRP $twrp, active slot $($active.ToUpperInvariant())."
        Write-Host 'Mode: Bootchain patch only.'
        Write-Host 'The Preloader/TEE1 boot patch will be checked and installed if needed, including Action-button Fastboot.'
        Write-Host 'It uses the software dummy MEID EchoMuseDummyID1.'
        Write-Host 'Boot/System partitions, active slot selection, and Userdata will NOT be modified.'
        Write-Host "Device-specific backups and logs: $backupPath. Keep this directory private."
        Write-Host 'Original Boot0 and TEE1 are backed up before the first write. On failure, attempted blocks are rolled back and verified.'
        if ((Read-Host 'Type YES to install the bootchain patch, or anything else to cancel') -ine 'YES') { throw 'Cancelled.' }
    } elseif ($RootAdb) {
        $backupPath = Join-Path $bundle ('private-backups/root-adb-' + [guid]::NewGuid().ToString('N'))
        $rootTarget = $rootAdbInfo.target_slot.ToUpperInvariant()
        $transportDesc = if ($UsbOnly) { 'USB only' } else { 'USB + WLAN (tcp/5555)' }
        Write-Host "TWRP $twrp, active slot $($active.ToUpperInvariant()). Target Boot slot: $rootTarget."
        if ($rootAdbInfo.fingerprint) { Write-Host "Detected FireOS on slot ${rootTarget}: $($rootAdbInfo.fingerprint)" }
        Write-Host $rootAdbInfo.reason
        Write-Host "Mode: Bootchain patch + FireOS Root-ADB ($transportDesc)."
        Write-Host "Authorized host ADB public key: $rootAdbPublicKey (ADB key authentication stays enabled; SELinux stays Enforcing)."
        Write-Host 'The Preloader/TEE1 boot patch will be checked and installed if needed, including Action-button Fastboot.'
        Write-Host 'It uses the software dummy MEID EchoMuseDummyID1.'
        Write-Host "Only boot_$($rootAdbInfo.target_slot) is patched from this Dot's own kernel and system files (0 writes to system and Userdata)."
        Write-Host "Device-specific backups and logs: $backupPath. Keep this directory private."
        Write-Host "Original Boot0, TEE1, and boot_$($rootAdbInfo.target_slot) are backed up before writing and automatically rolled back on failure."
        if ((Read-Host 'Type YES to install Bootchain patch + FireOS Root-ADB, or anything else to cancel') -ine 'YES') { throw 'Cancelled.' }
    } else {
        $backupPath = Join-Path $bundle ('private-backups/transaction-' + [guid]::NewGuid().ToString('N'))
        Write-Host "TWRP $twrp, active slot $($active.ToUpperInvariant()). Target slot: $target."
        Write-Host 'The Preloader/TEE1 boot patch will be checked and installed if needed, including Action-button Fastboot.'
        Write-Host 'It uses the software dummy MEID EchoMuseDummyID1.'
        Write-Host "Device-specific backups and logs: $backupPath. Keep this directory private."
        Write-Host 'A mandatory rollback snapshot of the affected areas will be created before the first installation write.'
        Write-Host 'On failure, the prior bootchain, target-slot Boot/System data, and previous slot selection will be restored.'
        Write-Host 'Boot retry counters and newly written EchoMuse Wi-Fi/ADB settings will not be reset.'
        Write-Host "Files from $Images will overwrite Boot and System in slot $target. That slot will then be activated."
        if ((Read-Host 'Type YES to flash, or anything else to cancel') -ine 'YES') { throw 'Cancelled.' }
    }
    $step = 'Boot patch'
    $now = @(Get-AdbDevices)
    if ($now.Count -ne 1 -or $now[0].Serial -ne $serial -or $now[0].State -ne 'recovery') { throw 'The ADB connection has changed.' }
    if ((Invoke-Checked $adbPath ($recovery + @('/sbin/crumpet-active-slot.sh')) 'Could not read the active slot again') -ne $active) { throw 'The active slot has changed since the preview.' }
    if ($fullBackupPath) {
        $step = 'Full partition backup'
        Backup-Device
    }
    $step = 'Prepare boot patch'
    Ensure-Keystone
    $donorCachePath = Ensure-DonorBootchain
    if ($BootchainOnly) {
        $step = 'Bootchain patch installation'
        $bootchainArgs = $pythonArgs + @(
            (Join-Path $bundle 'tools/install_bootchain.py'),
            '--adb', $adbPath, '--serial', $serial,
            '--work', $backupPath, '--donor-dir', $donorCachePath,
            '--ensure', '--dummy-meid', '--execute', '--yes'
        )
        & $pythonPath @bootchainArgs
        if ($LASTEXITCODE -ne 0) {
            throw "Bootchain patch installation failed. Check the message above and events.jsonl in $backupPath. Keep TWRP powered if rollback is incomplete."
        }
        $step = 'Finish and poweroff'
        $finishArgs = $pythonArgs + @(
            (Join-Path $bundle 'tools/finish_install.py'),
            '--adb', $adbPath, '--serial', $serial
        )
        & $pythonPath @finishArgs
        if ($LASTEXITCODE -ne 0) {
            throw 'Bootchain patch succeeded, but unmount/poweroff failed. Check TWRP before disconnecting power.'
        }
        Write-Host 'Bootchain patch is installed and verified. Boot/System slots were not modified and writable NAND filesystems are unmounted.'
        Write-Host 'Poweroff was requested and TWRP disconnected USB. Disconnect power, then reconnect it without holding the Action button.' -ForegroundColor Green
    } elseif ($RootAdb) {
        $step = 'Bootchain patch + FireOS Root-ADB installation'
        $rootAdbArgs = $pythonArgs + @(
            (Join-Path $bundle 'tools/patch_fireos_root_adb.py'),
            '--adb', $adbPath, '--serial', $serial,
            '--adb-public-key', $rootAdbPublicKey,
            '--expect-active-slot', $active,
            '--work', $backupPath, '--donor-dir', $donorCachePath,
            '--execute', '--yes'
        )
        if ($UsbOnly) { $rootAdbArgs += '--usb-only' }
        & $pythonPath @rootAdbArgs
        if ($LASTEXITCODE -ne 0) {
            throw "FireOS Root-ADB installation failed. Check the rollback message above and events.jsonl in $backupPath. Keep TWRP powered if rollback is incomplete."
        }
        $transportDesc = if ($UsbOnly) { 'USB' } else { 'USB + WLAN (tcp/5555)' }
        Write-Host "Bootchain patch and FireOS Root-ADB ($transportDesc) are installed and verified on slot $($rootAdbInfo.target_slot.ToUpperInvariant())."
        Write-Host 'System and Userdata were not modified, and writable NAND filesystems are unmounted.'
        Write-Host 'Poweroff was requested and TWRP disconnected USB. Disconnect power, then reconnect it without holding the Action button.' -ForegroundColor Green
    } else {
        $step = "Installation with rollback protection in slot $target"
        $transactionArgs = $pythonArgs + @((Join-Path $bundle 'tools/install_transaction.py'),
            '--images', $Images, '--adb', $adbPath, '--serial', $serial,
            '--expect-active-slot', $active, '--work', $backupPath,
            '--donor-dir', $donorCachePath)
        if ($resolvedConfig) { $transactionArgs += @('--config', $resolvedConfig) }
        $transactionArgs += $adbKeyArgs
        & $pythonPath @transactionArgs
        if ($LASTEXITCODE -ne 0) {
            throw "Installation failed. Check the rollback message above and transaction.json in $backupPath. Keep TWRP powered if rollback is incomplete."
        }
        Write-Host "Slot $target is installed and active. Writes are complete and writable NAND filesystems are unmounted."
        Write-Host 'Poweroff was requested and TWRP disconnected USB. Disconnect power, then reconnect it without holding the Action button.' -ForegroundColor Green
    }
} catch {
    [Console]::Error.WriteLine("${step}: $($_.Exception.Message)")
    exit 1
}
