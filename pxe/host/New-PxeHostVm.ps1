# Hyper-V creation scripts for the PXE mining setup (run on the 5900X, admin).
#
# Two VMs:
#   pxe-host  - the PXE service VM (Ubuntu cloud image + CIDATA seed).
#               Static MAC 00-15-5D-50-58-01 so it can always be found in
#               the host's neighbour table. Address comes from the router
#               by DHCP like everything else on the LAN.
#   pxe-test  - a DISKLESS proof VM: no hard drive at all, network boot
#               only, Secure Boot off (the distro ipxe.efi is not
#               Microsoft-signed). Proves the whole chain end to end.
#
# Both attach to the existing external switch "External 2.5GB" (the LAN).
# Nothing here touches the running pearl-miner container or any other VM.

$SwitchName = 'External 2.5GB'
$VmRoot     = 'D:\pxe'

function New-PxeHostVm {
    param(
        [Parameter(Mandatory)] [string] $OsVhdx,    # converted Ubuntu cloud image
        [Parameter(Mandatory)] [string] $SeedVhdx   # FAT32 volume labelled CIDATA
    )
    New-VM -Name 'pxe-host' -Generation 2 -MemoryStartupBytes 8GB -SwitchName $SwitchName -Path $VmRoot -NoVHD | Out-Null
    Set-VMProcessor -VMName 'pxe-host' -Count 4
    Add-VMHardDiskDrive -VMName 'pxe-host' -Path $OsVhdx
    Add-VMHardDiskDrive -VMName 'pxe-host' -Path $SeedVhdx
    Set-VMNetworkAdapter -VMName 'pxe-host' -StaticMacAddress '00155D505801'
    # Ubuntu cloud images boot under the Microsoft UEFI CA template.
    Set-VMFirmware -VMName 'pxe-host' -EnableSecureBoot On -SecureBootTemplate MicrosoftUEFICertificateAuthority
    $disk = Get-VMHardDiskDrive -VMName 'pxe-host' | Select-Object -First 1
    Set-VMFirmware -VMName 'pxe-host' -FirstBootDevice $disk
    Set-VM -VMName 'pxe-host' -AutomaticStartAction Start -AutomaticStopAction Save
}

function New-PxeTestVm {
    New-VM -Name 'pxe-test' -Generation 2 -MemoryStartupBytes 16GB -SwitchName $SwitchName -Path $VmRoot -NoVHD | Out-Null
    Set-VMProcessor -VMName 'pxe-test' -Count 4
    Set-VMNetworkAdapter -VMName 'pxe-test' -StaticMacAddress '00155D505802'
    Set-VMFirmware -VMName 'pxe-test' -EnableSecureBoot Off
    $nic = Get-VMNetworkAdapter -VMName 'pxe-test'
    Set-VMFirmware -VMName 'pxe-test' -FirstBootDevice $nic
    Set-VM -VMName 'pxe-test' -AutomaticStartAction Nothing -AutomaticStopAction ShutDown
}

# --- CIDATA seed volume -----------------------------------------------------
# A tiny FAT32 VHD labelled CIDATA carrying user-data / meta-data is the
# cloud-init NoCloud seed.
#
# NO KEY MATERIAL LIVES IN THIS REPO. user-data.yaml in git contains the
# literal placeholder __PXEOPS_SSH_PUBLIC_KEY__ where pxeops's SSH public
# key belongs (pxeops has passwordless sudo, so a real key must never be
# committed). New-PxeSeedVolume below is the ONLY supported way to build
# the seed: it injects the operator's real public key at build time and
# refuses -- loudly -- if no key is supplied, if the key does not look
# like an SSH public key, or if the placeholder survives substitution.
# Do not Copy-Item user-data.yaml onto a seed by hand.

function New-PxeSeedVolume {
    param(
        [Parameter(Mandatory)] [string] $SeedVhdx,      # path of the seed VHDX to create
        [Parameter(Mandatory)] [string] $HostDir,       # this repo's pxe/host directory
        [string] $SshPublicKey,                          # the operator's public key text
        [string] $SshPublicKeyFile                       # ...or a .pub / authorized_keys file to read it from
    )
    if (-not $SshPublicKey -and $SshPublicKeyFile) {
        $SshPublicKey = (Get-Content -Raw $SshPublicKeyFile).Trim()
    }
    if (-not $SshPublicKey) {
        throw "No SSH public key supplied. Pass -SshPublicKey or -SshPublicKeyFile; the seed is NOT built with the placeholder or with no key."
    }
    if ($SshPublicKey -notmatch '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521)\s+\S+') {
        throw "Supplied key does not look like an SSH public key. Seed NOT built."
    }
    $userData = Get-Content -Raw (Join-Path $HostDir 'user-data.yaml')
    if ($userData -notmatch '__PXEOPS_SSH_PUBLIC_KEY__') {
        throw "user-data.yaml does not contain the __PXEOPS_SSH_PUBLIC_KEY__ placeholder -- refusing to guess where the key goes. Seed NOT built."
    }
    $userData = $userData.Replace('__PXEOPS_SSH_PUBLIC_KEY__', $SshPublicKey.Trim())
    if ($userData -match '__PXEOPS_SSH_PUBLIC_KEY__') {
        throw "Placeholder still present after substitution. Seed NOT built."
    }

    New-VHD -Path $SeedVhdx -SizeBytes 64MB -Dynamic | Out-Null
    $drive = Mount-VHD -Path $SeedVhdx -Passthru | Get-Disk |
        Initialize-Disk -PartitionStyle MBR -PassThru |
        New-Partition -UseMaximumSize -AssignDriveLetter |
        Format-Volume -FileSystem FAT32 -NewFileSystemLabel CIDATA
    try {
        # cloud-init NoCloud wants the files named exactly user-data / meta-data.
        Set-Content -NoNewline -Encoding ascii -Path "$($drive.DriveLetter):\user-data" -Value $userData
        Copy-Item (Join-Path $HostDir 'meta-data.yaml') "$($drive.DriveLetter):\meta-data"
    } finally {
        Dismount-VHD -Path $SeedVhdx
    }
    Write-Host "Seed built at $SeedVhdx with the operator key injected (key itself is never committed)."
}

# Usage:
#   New-PxeSeedVolume -SeedVhdx D:\pxe\seed.vhdx -HostDir <repo>\pxe\host `
#                     -SshPublicKeyFile $env:USERPROFILE\.ssh\id_ed25519.pub
#   New-PxeHostVm -OsVhdx D:\pxe\ubuntu.vhdx -SeedVhdx D:\pxe\seed.vhdx
#
# --- Cloud image ------------------------------------------------------------
# Download the generic Ubuntu cloud image (latest LTS) and convert it:
#   https://cloud-images.ubuntu.com/releases/<release>/release/ubuntu-<ver>-server-cloudimg-amd64.img
# Conversion qcow2/raw -> VHDX can be done with qemu-img (e.g. inside the
# docker-desktop WSL distro: apk add qemu-img; qemu-img convert -O vhdx).
