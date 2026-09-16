# Install and configure cloudbase-init for the golden image.
# Run inside the Windows build VM BEFORE sysprep. The image will consume PVE's
# configdrive2 on first boot after deployment. See
# docs/design-windows-golden-image.md.
$ErrorActionPreference = 'Stop'

$msi = Join-Path $env:TEMP 'CloudbaseInitSetup_x64.msi'
$url = 'https://www.cloudbase.it/downloads/CloudbaseInitSetup_Stable_x64.msi'
Write-Host "Downloading cloudbase-init from $url"
Invoke-WebRequest -Uri $url -OutFile $msi -UseBasicParsing
Start-Process msiexec.exe -Wait -ArgumentList @('/i', $msi, '/qn', '/norestart')

$confDir = 'C:\Program Files\Cloudbase Solutions\Cloudbase-Init\conf'
if (-not (Test-Path $confDir)) { throw "cloudbase-init conf dir not found: $confDir" }

# Default pass: driven by the metadata PVE injects through configdrive2.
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

# Unattend pass: minimal (runs during sysprep/OOBE).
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
Write-Host 'cloudbase-init installed and configured.'
