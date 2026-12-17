# Run inside the Windows VM, in an Administrator PowerShell.
#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'

# ---- EDIT THESE ----
$Packages = @(
    'EclipseAdoptium.Temurin.21.JDK'   # must be a version your controller supports
    'Git.Git'
    # 'Kitware.CMake'
    # 'OpenJS.NodeJS.LTS'
    # 'Microsoft.DotNet.SDK.8'
)
$InstallVSBuildTools = $false          # $true for C++ builds (large download)
$VSWorkload = 'Microsoft.VisualStudio.Workload.VCTools'
# --------------------

function Install-Package([string]$Id, [string[]]$Extra = @()) {
    winget list --id $Id -e --accept-source-agreements | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "$Id is already installed"
        return
    }
    winget install --id $Id -e --silent --accept-package-agreements --accept-source-agreements @Extra
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "$Id returned exit code $LASTEXITCODE. Check whether it installed or needs a reboot."
    }
}

foreach ($p in $Packages) { Install-Package $p @('--scope', 'machine') }

if ($InstallVSBuildTools) {
    Install-Package 'Microsoft.VisualStudio.2022.BuildTools' @(
        '--override', "--quiet --wait --norestart --add $VSWorkload --includeRecommended"
    )
}

Write-Host 'Done. Open a NEW Administrator PowerShell before running 3-install-agent.ps1.'
