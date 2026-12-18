# Runs at every start-up, as SYSTEM. In a build VM, connects to Jenkins as the node the
# host created for it, runs one build, then shuts the VM down.
#
# The host passes the settings as SMBIOS OEM strings (virt-install --sysinfo), one per
# piece: jenkins.KEY.N=PART. Windows cuts each string to 64 characters, so long values
# such as the 64-character secret come in several pieces, joined here in order of N:
#   jenkins.url.0=http://jenkins.localhost/   jenkins.name.0=winvm-1a2b3c
#   jenkins.secret.0=...  jenkins.secret.1=...  jenkins.hosts.0=192.168.122.1 jenkins.localhost
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$dir = 'C:\jenkins-agent'
Start-Transcript -Path "$dir\boot.log" -Append

$parts = @{}
foreach ($s in (Get-CimInstance Win32_ComputerSystem).OEMStringArray) {
    if ($s -match '^jenkins\.([a-z]+)\.(\d+)=(.*)$') {
        if (-not $parts[$Matches[1]]) { $parts[$Matches[1]] = @{} }
        $parts[$Matches[1]][[int]$Matches[2]] = $Matches[3]
    }
}
$cfg = @{}
foreach ($key in $parts.Keys) {
    $cfg[$key] = -join ($parts[$key].GetEnumerator() | Sort-Object Name | ForEach-Object Value)
}
if (-not ($cfg.url -and $cfg.name -and $cfg.secret)) {
    Write-Host 'No Jenkins settings from the host, so this is not a build VM. Nothing to do.'
    exit 0
}

try {
    # Let the Jenkins hostname resolve to the host
    if ($cfg.hosts) {
        $hostsFile = "$env:SystemRoot\System32\drivers\etc\hosts"
        if (-not (Select-String -Path $hostsFile -SimpleMatch $cfg.hosts -Quiet)) {
            Add-Content $hostsFile "`r`n$($cfg.hosts)"
        }
    }

    $jar = "$dir\agent.jar"
    for ($i = 0; ; $i++) {
        try { Invoke-WebRequest "$($cfg.url.TrimEnd('/'))/jnlpJars/agent.jar" -OutFile $jar -UseBasicParsing; break }
        catch { if ($i -ge 60) { throw "Cannot reach Jenkins at $($cfg.url): $_" }; Start-Sleep 5 }
    }

    $java = Get-ChildItem 'C:\Program Files\Eclipse Adoptium\*\bin\java.exe' | Select-Object -First 1
    Write-Host "Connecting to $($cfg.url) as $($cfg.name)"
    & $java.FullName -jar $jar -url $cfg.url -secret $cfg.secret -name $cfg.name `
        -webSocket -workDir 'C:\jenkins'
    Write-Host "Agent exited with code $LASTEXITCODE"
}
catch {
    Write-Host "Agent start-up failed: $_"
}
finally {
    Stop-Transcript
    # The host deletes this VM once it is off, or once its build is done
    Stop-Computer -Force
}
