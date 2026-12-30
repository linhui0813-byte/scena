param(
    [string]$ExePath = "",
    [switch]$Unregister
)

$ErrorActionPreference = "Stop"
$regRoot = "HKCU:\Software\Classes\scena"

if ($Unregister) {
    if (Test-Path $regRoot) {
        Remove-Item -Path $regRoot -Recurse -Force
        Write-Host "Unregistered HKCU scena:// protocol handler."
    } else {
        Write-Host "No HKCU scena:// protocol handler registered."
    }
    exit 0
}

if ([string]::IsNullOrWhiteSpace($ExePath)) {
    $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    $appDir = Split-Path -Parent $scriptDir
    $preferredRid = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "win-arm64" } else { "win-x64" }
    $fallbackRid = if ($preferredRid -eq "win-arm64") { "win-x64" } else { "win-arm64" }
    $preferred = Join-Path $appDir "bin\Release\net9.0-windows10.0.26100.0\$preferredRid\Scena.Windows.exe"
    $fallback = Join-Path $appDir "bin\Release\net9.0-windows10.0.26100.0\$fallbackRid\Scena.Windows.exe"
    if (Test-Path $preferred) {
        $ExePath = $preferred
    } elseif (Test-Path $fallback) {
        $ExePath = $fallback
    } else {
        throw "Provide -ExePath pointing to Scena.Windows.exe (checked $preferredRid and $fallbackRid)."
    }
}

$resolved = (Resolve-Path $ExePath).Path
New-Item -Path $regRoot -Force | Out-Null
Set-ItemProperty -Path $regRoot -Name "(Default)" -Value "URL:Scena Protocol"
Set-ItemProperty -Path $regRoot -Name "URL Protocol" -Value ""

$iconKey = Join-Path $regRoot "DefaultIcon"
New-Item -Path $iconKey -Force | Out-Null
Set-ItemProperty -Path $iconKey -Name "(Default)" -Value "`"$resolved`",0"

$cmdKey = Join-Path $regRoot "shell\open\command"
New-Item -Path $cmdKey -Force | Out-Null
Set-ItemProperty -Path $cmdKey -Name "(Default)" -Value "`"$resolved`" -- `"%1`""

Write-Host "Registered unpackaged HKCU scena:// handler -> $resolved"
