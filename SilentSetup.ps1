# Remediation.ps1 - Intune Proactive Remediations (silent)
# Fully remove SCCM client + clear WSUS bindings for Intune use. Best-effort, idempotent.

$ErrorActionPreference = 'SilentlyContinue'

function Stop-IfExists { param([string]$svc)
  $s = Get-Service -Name $svc -ErrorAction SilentlyContinue
  if ($s -and $s.Status -ne 'Stopped') { Stop-Service $svc -Force }
}
function Kill-Procs { param([string[]]$names)
  foreach ($n in $names) { Get-Process -Name $n -ErrorAction SilentlyContinue | Stop-Process -Force }
}
function Remove-RegKey { param([string]$path) if (Test-Path $path) { Remove-Item $path -Recurse -Force } }
function Remove-RegValue { param([string]$path,[string]$name)
  if (Test-Path $path) { Remove-ItemProperty -Path $path -Name $name -ErrorAction SilentlyContinue }
}
function Remove-Folder { param([string]$p)
  if (Test-Path $p) {
    Takeown /F $p /A /R /D Y | Out-Null
    Icacls $p /grant Administrators:F /T /C | Out-Null
    Remove-Item $p -Recurse -Force
  }
}
function Remove-WmiNamespace {
  param([string]$Namespace)
  try {
    $leaf   = ($Namespace -split '\\')[-1]
    $parent = ($Namespace -replace ("\\$leaf$"),"")
    $n = Get-CimInstance -Namespace $parent -ClassName __Namespace -Filter "Name='$leaf'" -ErrorAction SilentlyContinue
    if ($n) { Remove-CimInstance $n -ErrorAction SilentlyContinue }
  } catch {}
}

# 1) Attempt official uninstall first
$ccmsetup = "$env:WINDIR\ccmsetup\ccmsetup.exe"
if (Test-Path $ccmsetup) {
  Start-Process $ccmsetup -ArgumentList "/uninstall" -WindowStyle Hidden -Wait
  Start-Sleep -Seconds 30
}

# 2) Stop/kill services and processes
'ccmexec','ccmsetup','smstsmgr' | ForEach-Object { Stop-IfExists $_ }
Kill-Procs @('ccmexec','ccmsetup','cmhealthworker','scclient','scnotification','tsexec')

# Delete lingering services
foreach ($svc in 'CcmExec','smstsmgr') {
  if (Get-Service -Name $svc -ErrorAction SilentlyContinue) { sc.exe delete $svc | Out-Null }
}

# 3) Remove WMI namespaces
'root\ccm\softwareupdates','root\ccm\policy','root\ccm','root\cimv2\sms' | ForEach-Object { Remove-WmiNamespace $_ }

# 4) Remove scheduled tasks
'\Microsoft\Configuration Manager\','\Microsoft\Windows\CCM\' | ForEach-Object {
  try {
    Get-ScheduledTask -TaskPath $_ -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false
  } catch {}
}

# 5) Registry cleanup
Remove-RegKey 'HKLM:\SOFTWARE\Microsoft\CCM'
Remove-RegKey 'HKLM:\SOFTWARE\Microsoft\CCMSetup'
Remove-RegKey 'HKLM:\SOFTWARE\Microsoft\SMS'
Remove-RegKey 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\SMS'
Remove-RegKey 'HKLM:\SYSTEM\CurrentControlSet\Services\CcmExec'
Remove-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' 'CCMSetupAutoUpgrade'

# 6) File system cleanup
Remove-Folder "$env:WINDIR\CCM"
Remove-Folder "$env:WINDIR\CCMCache"
Remove-Folder "$env:WINDIR\ccmsetup"
Remove-Folder "$env:WINDIR\CcmTemp"
Remove-Folder "$env:ProgramFiles\Microsoft Configuration Manager"
Remove-Item  "$env:WINDIR\SMSCFG.ini" -Force -ErrorAction SilentlyContinue

# 6.1) Remove Software Center Start Menu shortcuts (if any)
$shortcuts = @(
  "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Microsoft System Center\Software Center.lnk",
  "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Software Center.lnk",
  "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Software Center.lnk"
)
foreach ($shortcut in $shortcuts) {
  if (Test-Path $shortcut) {
    Remove-Item $shortcut -Force -ErrorAction SilentlyContinue
  }
}

# 6.2) Remove Software Center folders (user and shared)
Remove-Folder "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Microsoft System Center"
Remove-Folder "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Configuration Manager"
Remove-Folder "$env:APPDATA\Microsoft\System Center"
Remove-Folder "$env:LOCALAPPDATA\Microsoft\System Center"

# 6.3) Remove specific lingering Software Center shortcut and folder
$scShortcut = "C:\ProgramData\Microsoft\Windows\Start Menu\Programs\Microsoft Configuration Manager\Configuration Manager.lnk"
if (Test-Path $scShortcut) {
    Remove-Item $scShortcut -Force -ErrorAction SilentlyContinue
}
$scFolder = "C:\ProgramData\Microsoft\Windows\Start Menu\Programs\Microsoft Configuration Manager"
if (Test-Path $scFolder) {
    Remove-Item $scFolder -Recurse -Force -ErrorAction SilentlyContinue
}

# 7) Firewall rules (best effort)
try {
  Get-NetFirewallRule -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -like '*Configuration Manager*' -or $_.Group -like '*Configuration Manager*' -or $_.DisplayName -like '*SMS Agent*' } |
    Remove-NetFirewallRule -ErrorAction SilentlyContinue
} catch {}

# 8) Reset Windows Update / WSUS for NinjaOne
Stop-Service -Name wuauserv -Force
Remove-Item 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' -Recurse -Force
$au = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update'
Remove-ItemProperty -Path $au -Name 'WUServer','WUStatusServer' -ErrorAction SilentlyContinue
$wu = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate'
Remove-ItemProperty -Path $wu -Name 'AccountDomainSid','PingID','SusClientId','SusClientIdValidation' -ErrorAction SilentlyContinue
Start-Service -Name wuauserv

# Nudge a scan (silent)
$uso = "$env:WINDIR\System32\UsoClient.exe"
if (Test-Path $uso) { Start-Process $uso -ArgumentList 'StartScan' -WindowStyle Hidden }

exit 0
