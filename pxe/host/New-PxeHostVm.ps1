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
# cloud-init NoCloud seed. Fully creatable with built-in PowerShell:
#
#   New-VHD -Path D:\pxe\seed.vhdx -SizeBytes 64MB -Dynamic
#   $d = Mount-VHD -Path D:\pxe\seed.vhdx -Passthru | Get-Disk | Initialize-Disk -PartitionStyle MBR -PassThru |
#        New-Partition -UseMaximumSize -AssignDriveLetter | Format-Volume -FileSystem FAT32 -NewFileSystemLabel CIDATA
#   Copy-Item .\user-data.yaml  <drive>:\user-data
#   Copy-Item .\meta-data.yaml  <drive>:\meta-data
#   Dismount-VHD -Path D:\pxe\seed.vhdx
#
# --- Cloud image ------------------------------------------------------------
# Download the generic Ubuntu cloud image (latest LTS) and convert it:
#   https://cloud-images.ubuntu.com/releases/<release>/release/ubuntu-<ver>-server-cloudimg-amd64.img
# Conversion qcow2/raw -> VHDX can be done with qemu-img (e.g. inside the
# docker-desktop WSL distro: apk add qemu-img; qemu-img convert -O vhdx).
