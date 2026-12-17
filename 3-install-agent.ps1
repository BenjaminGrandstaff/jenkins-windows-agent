# Run inside the Windows VM, in a new Administrator PowerShell.
# Create the node in Jenkins first: this script asks for its secret.
#Requires -RunAsAdministrator
param(
    # ---- EDIT THESE (or pass them as parameters) ----
    [string]$JenkinsUrl = 'http://192.168.122.1:8080/',   # must be reachable from the VM
    [string]$NodeName   = 'win-jenkins',                  # must match the node name in Jenkins
    [string]$WorkDir    = 'C:\jenkins',                   # no spaces
    [string]$WinSWUrl   = 'https://github.com/winsw/winsw/releases/download/v2.12.0/WinSW-x64.exe'
    # -------------------------------------------------
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$JenkinsUrl = $JenkinsUrl.TrimEnd('/') + '/'
$java = (Get-Command java).Source
$exe  = Join-Path $WorkDir 'jenkins-agent.exe'
$xml  = Join-Path $WorkDir 'jenkins-agent.xml'
$jar  = Join-Path $WorkDir 'agent.jar'
$secretFile = Join-Path $WorkDir 'secret.txt'

New-Item -ItemType Directory -Force $WorkDir | Out-Null

# Remove an earlier install so the script can be run again
if (Get-Service 'jenkins-agent' -ErrorAction SilentlyContinue) {
    Stop-Service 'jenkins-agent'
    & $exe uninstall
    if ($LASTEXITCODE -ne 0) { throw 'Could not remove the existing service' }
}

Invoke-WebRequest "${JenkinsUrl}jnlpJars/agent.jar" -OutFile $jar -UseBasicParsing
Invoke-WebRequest $WinSWUrl -OutFile $exe -UseBasicParsing

# Keep the secret in a file only SYSTEM and Administrators can read
$secure = Read-Host 'Agent secret (from the node page in Jenkins)' -AsSecureString
$secret = [Net.NetworkCredential]::new('', $secure).Password.Trim()
if (-not $secret) { throw 'No secret entered' }
New-Item -ItemType File -Force $secretFile | Out-Null
icacls $secretFile /inheritance:r /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not restrict access to the secret file' }
Set-Content $secretFile $secret -Encoding Ascii -NoNewline

$agentArgs = "-jar $jar -url $JenkinsUrl -secret @$secretFile -name `"$NodeName`" -webSocket -workDir $WorkDir"
$esc = { param($s) [Security.SecurityElement]::Escape($s) }

@"
<service>
  <id>jenkins-agent</id>
  <name>Jenkins Agent</name>
  <description>Jenkins build agent</description>
  <executable>$(& $esc $java)</executable>
  <arguments>$(& $esc $agentArgs)</arguments>
  <workingdirectory>$(& $esc $WorkDir)</workingdirectory>
  <onfailure action="restart" delay="10 sec"/>
  <log mode="roll"/>
</service>
"@ | Set-Content $xml -Encoding UTF8

& $exe install
if ($LASTEXITCODE -ne 0) { throw 'Service install failed' }
& $exe start
if ($LASTEXITCODE -ne 0) { throw 'Service start failed' }

Write-Host "Service started. Check that $NodeName is online in Jenkins. Logs: $WorkDir\*.log"
