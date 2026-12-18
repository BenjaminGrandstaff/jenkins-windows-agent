# Runs once, at the first logon of the base image install (see autounattend.xml).
# Installs the build tools and the Jenkins agent start-up task, then shuts down.
# If anything fails, it stops with the error on screen and leaves the VM running.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Start-Transcript -Path 'C:\provision.log'

$cd   = Split-Path -Parent $MyInvocation.MyCommand.Path
$tmp  = 'C:\provision'
$agentDir = 'C:\jenkins-agent'
New-Item -ItemType Directory -Force $tmp, $agentDir, 'C:\jenkins' | Out-Null

function Get-File([string]$Url, [string]$OutFile) {
    for ($i = 1; ; $i++) {
        try { Invoke-WebRequest $Url -OutFile $OutFile -UseBasicParsing; return }
        catch { if ($i -ge 10) { throw }; Write-Host "Download failed ($_), retrying ..."; Start-Sleep 15 }
    }
}
function Get-LatestAsset([string]$Repo, [string]$Pattern) {
    $release = Invoke-RestMethod "https://api.github.com/repos/$Repo/releases/latest"
    $asset = $release.assets | Where-Object name -Match $Pattern | Select-Object -First 1
    if (-not $asset) { throw "No asset matching $Pattern in the latest $Repo release" }
    $asset.browser_download_url
}
function Install([string]$Name, [string]$File, [string]$Arguments, [int[]]$OkCodes = @(0, 3010)) {
    Write-Host "Installing $Name ..."
    $p = Start-Process -FilePath $File -ArgumentList $Arguments -Wait -PassThru
    if ($OkCodes -notcontains $p.ExitCode) { throw "$Name install failed with exit code $($p.ExitCode)" }
}

try {
    # Wait for the network
    for ($i = 0; -not (Test-Connection api.github.com -Count 1 -Quiet); $i++) {
        if ($i -ge 60) { throw 'No network after 5 minutes' }
        Start-Sleep 5
    }

    Get-File 'https://api.adoptium.net/v3/installer/latest/21/ga/windows/x64/jdk/hotspot/normal/eclipse?project=jdk' "$tmp\jdk.msi"
    Install 'Java 21 (Temurin)' 'msiexec.exe' "/i `"$tmp\jdk.msi`" /qn /norestart ADDLOCAL=FeatureMain,FeatureEnvironment,FeatureJavaHome"

    Get-File (Get-LatestAsset 'git-for-windows/git' '^Git-[\d.]+-64-bit\.exe$') "$tmp\git.exe"
    Install 'Git' "$tmp\git.exe" '/VERYSILENT /NORESTART /NOCANCEL /SP- /SUPPRESSMSGBOXES'

    Get-File (Get-LatestAsset 'Kitware/CMake' 'windows-x86_64\.msi$') "$tmp\cmake.msi"
    Install 'CMake' 'msiexec.exe' "/i `"$tmp\cmake.msi`" /qn /norestart ADD_CMAKE_TO_PATH=System"

    # Microsoft's C++ compiler, linker and Windows SDK, with no editor
    Get-File 'https://aka.ms/vs/17/release/vs_buildtools.exe' "$tmp\vs_buildtools.exe"
    Install 'Visual Studio Build Tools (C++), about 20 minutes' "$tmp\vs_buildtools.exe" `
        '--quiet --wait --norestart --nocache --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended'

    Write-Host 'Setting up the Jenkins agent start-up task ...'
    Copy-Item (Join-Path $cd 'agent-boot.ps1') $agentDir -Force
    $action    = New-ScheduledTaskAction -Execute 'powershell.exe' `
                   -Argument "-NoProfile -ExecutionPolicy Bypass -File $agentDir\agent-boot.ps1"
    $trigger   = New-ScheduledTaskTrigger -AtStartup
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings  = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) `
                   -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    Register-ScheduledTask -TaskName 'jenkins-agent' -Action $action -Trigger $trigger `
        -Principal $principal -Settings $settings -Force | Out-Null

    Write-Host 'Tuning Windows for short-lived build VMs ...'
    # Every build VM is deleted after one build, so updates would only slow each one down
    $wu = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'
    New-Item -Force $wu | Out-Null
    Set-ItemProperty $wu -Name NoAutoUpdate -Value 1 -Type DWord
    Add-MpPreference -ExclusionPath 'C:\jenkins', $agentDir
    powercfg /hibernate off
    powercfg /change standby-timeout-ac 0
    powercfg /change monitor-timeout-ac 0

    # Remove the copies of the install answers, which hold the password
    Remove-Item 'C:\Windows\Panther\unattend*.xml', 'C:\Windows\Panther\autounattend*.xml' -Force -ErrorAction SilentlyContinue
    Set-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -Name AutoAdminLogon -Value '0'
    Remove-Item $tmp -Recurse -Force

    Write-Host 'Done. Shutting down; the host keeps this disk as the base image.'
    Stop-Transcript
    Stop-Computer -Force
}
catch {
    Write-Host "PROVISIONING FAILED: $_" -ForegroundColor Red
    Write-Host 'The log is C:\provision.log. Fix the cause, then build the base image again.'
    Stop-Transcript
    Read-Host 'Press Enter to close'
}
