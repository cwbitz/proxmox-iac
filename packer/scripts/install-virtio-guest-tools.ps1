# Install VirtIO drivers + qemu-guest-agent from the virtio-win CD.
# Run inside the Windows build VM (Packer provisioner / first logon).
$ErrorActionPreference = 'Stop'

$v = Get-Volume | Where-Object { $_.FileSystemLabel -like 'virtio-win*' } | Select-Object -First 1
if (-not $v) { throw 'virtio-win CD not found (expected filesystem label "virtio-win").' }
$root = "$($v.DriveLetter):\"
Write-Host "virtio-win CD at $root"

# All-in-one driver package (includes qemu-guest-agent + spice agent).
Start-Process msiexec.exe -Wait -ArgumentList @('/i', "${root}virtio-win-gt-x64.msi", '/qn', '/norestart')
# guest-agent MSI as a fallback if the bundle skipped it.
if (Test-Path "${root}guest-agent\qemu-ga-x64.msi") {
  Start-Process msiexec.exe -Wait -ArgumentList @('/i', "${root}guest-agent\qemu-ga-x64.msi", '/qn', '/norestart')
}

Set-Service -Name 'QEMU-GA' -StartupType Automatic -ErrorAction SilentlyContinue
Start-Service -Name 'QEMU-GA' -ErrorAction SilentlyContinue
Write-Host 'VirtIO drivers + qemu-guest-agent installed.'
