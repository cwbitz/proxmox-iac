# Provision the Windows golden image: install VirtIO drivers + qemu-guest-agent,
# install/configure cloudbase-init (ConfigDriveService), then sysprep.
# Runs at first logon from the autounattend CD; the last step shuts the VM down.
$ErrorActionPreference = 'Stop'
$log = 'C:\golden-provision.log'
function Log([string]$m) { "$(Get-Date -Format o) $m" | Tee-Object -FilePath $log -Append }

Log 'provision start'

# 1) VirtIO drivers + qemu-guest-agent from the virtio-win CD.
$v = Get-Volume | Where-Object { $_.FileSystemLabel -like 'virtio-win*' } | Select-Object -First 1
if (-not $v) { throw 'virtio-win CD not found' }
$vr = "$($v.DriveLetter):\"
Log "virtio-win CD at $vr"
Start-Process msiexec.exe -Wait -ArgumentList @('/i', "${vr}virtio-win-gt-x64.msi", '/qn', '/norestart')
Start-Process msiexec.exe -Wait -ArgumentList @('/i', "${vr}guest-agent\qemu-ga-x86_64.msi", '/qn', '/norestart')
Set-Service -Name 'QEMU-GA' -StartupType Automatic -ErrorAction SilentlyContinue
Start-Service -Name 'QEMU-GA' -ErrorAction SilentlyContinue
Log 'virtio drivers + qemu-guest-agent installed'

# 2) cloudbase-init (needs internet).
$msi = 'C:\CloudbaseInitSetup_x64.msi'
Invoke-WebRequest -UseBasicParsing -Uri 'https://www.cloudbase.it/downloads/CloudbaseInitSetup_Stable_x64.msi' -OutFile $msi
Start-Process msiexec.exe -Wait -ArgumentList @('/i', $msi, '/qn', '/norestart')
$confDir = 'C:\Program Files\Cloudbase Solutions\Cloudbase-Init\conf'
if (-not (Test-Path $confDir)) { throw "cloudbase-init conf dir missing: $confDir" }
@'
[DEFAULT]
username=Admin
groups=Administrators
inject_user_password=true
first_logon_behaviour=no
rename_admin_user=true
allow_reboot=false
metadata_services=cloudbaseinit.metadata.services.configdrive.ConfigDriveService
plugins=cloudbaseinit.plugins.common.mtu.MTUPlugin,
        cloudbaseinit.plugins.common.sethostname.SetHostNamePlugin,
        cloudbaseinit.plugins.windows.createuser.CreateUserPlugin,
        cloudbaseinit.plugins.common.networkconfig.NetworkConfigPlugin,
        cloudbaseinit.plugins.common.sshpublickeys.SetUserSSHPublicKeysPlugin,
        cloudbaseinit.plugins.windows.extendvolumes.ExtendVolumesPlugin,
        cloudbaseinit.plugins.common.userdata.UserDataPlugin,
        cloudbaseinit.plugins.common.setuserpassword.SetUserPasswordPlugin,
        cloudbaseinit.plugins.windows.winrmlistener.ConfigWinRMListenerPlugin,
        cloudbaseinit.plugins.common.localscripts.LocalScriptsPlugin
logdir=C:\Program Files\Cloudbase Solutions\Cloudbase-Init\log\
logfile=cloudbase-init.log
'@ | Set-Content -Encoding ASCII "$confDir\cloudbase-init.conf"
@'
[DEFAULT]
username=Admin
groups=Administrators
metadata_services=cloudbaseinit.metadata.services.configdrive.ConfigDriveService
plugins=cloudbaseinit.plugins.common.mtu.MTUPlugin,
        cloudbaseinit.plugins.common.sethostname.SetHostNamePlugin
allow_reboot=false
logdir=C:\Program Files\Cloudbase Solutions\Cloudbase-Init\log\
logfile=cloudbase-init-unattend.log
'@ | Set-Content -Encoding ASCII "$confDir\cloudbase-init-unattend.conf"
Set-Service -Name 'cloudbase-init' -StartupType Automatic -ErrorAction SilentlyContinue
Log 'cloudbase-init installed and configured'

# 3) Generalize and shut down so the disk can be converted to the golden image.
Log 'running sysprep'
& "$env:SystemRoot\System32\Sysprep\sysprep.exe" /generalize /oobe /shutdown /quiet
Log 'sysprep invoked'
