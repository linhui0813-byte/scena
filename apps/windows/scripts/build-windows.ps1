param(
    [ValidateSet("Debug", "Release")]
    [string]$Configuration = "Release",
    [ValidateSet("win-arm64", "win-x64")]
    [string]$Runtime = "win-arm64",
    [string]$KernelDir = "",
    [string]$LibmpvDir = "",
    [switch]$SkipTests,
    [switch]$AllowMissingCore,
    [switch]$SelfContained,
    [switch]$FrameworkDependent,
    [switch]$Publish
)

$ErrorActionPreference = "Stop"
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$appDir = Split-Path -Parent $scriptDir
$repoRoot = Split-Path -Parent (Split-Path -Parent $appDir)
$csproj = Join-Path $appDir "Scena.Windows.csproj"
$testProj = Join-Path $appDir "Scena.Windows.Tests\Scena.Windows.Tests.csproj"

function Find-CoreDll([string]$dir) {
    if ([string]::IsNullOrWhiteSpace($dir)) { return $null }
    foreach ($name in @("spina_kernel.dll", "scena_core.dll")) {
        $candidate = Join-Path $dir $name
        if (Test-Path $candidate) { return (Resolve-Path $candidate).Path }
    }
    return $null
}

$resolvedCoreDll = Find-CoreDll $KernelDir
if (-not $resolvedCoreDll) {
    $resolvedCoreDll = Find-CoreDll (Join-Path $appDir "Native\$Runtime")
}
if (-not $resolvedCoreDll) {
    $resolvedCoreDll = Find-CoreDll (Join-Path $repoRoot "core\target\release")
}

if (-not $resolvedCoreDll -and -not $AllowMissingCore) {
    Write-Error ("Native Rust core DLL (spina_kernel.dll / scena_core.dll) not found for $Runtime. " +
        "Stage it in apps\windows\Native\$Runtime, pass -KernelDir <dir>, build core/ with cargo build --release, " +
        "or pass -AllowMissingCore to build without native core verification.")
    exit 2
}

$useSelfContained = if ($FrameworkDependent) {
    $false
} elseif ($SelfContained -or $Publish) {
    $true
} else {
    $false
}

$scArgs = if ($useSelfContained) {
    @("--self-contained", "-p:WindowsAppSDKSelfContained=true")
} else {
    @("--no-self-contained", "-p:WindowsAppSDKSelfContained=false")
}

$buildArgs = @("build", $csproj, "-c", $Configuration, "-r", $Runtime) + $scArgs
if ($KernelDir -ne "") {
    $buildArgs += "-p:ScenaKernelDir=$KernelDir"
}
if ($LibmpvDir -ne "") {
    $buildArgs += "-p:ScenaLibmpvDir=$LibmpvDir"
}

Write-Host "==> Building Scena.Windows ($Configuration, $Runtime, SelfContained=$useSelfContained)"
& dotnet @buildArgs
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

if ($Publish) {
    $pubArgs = @("publish", $csproj, "-c", $Configuration, "-r", $Runtime) + $scArgs
    if ($KernelDir -ne "") {
        $pubArgs += "-p:ScenaKernelDir=$KernelDir"
    }
    if ($LibmpvDir -ne "") {
        $pubArgs += "-p:ScenaLibmpvDir=$LibmpvDir"
    }
    Write-Host "==> Publishing Scena.Windows ($Configuration, $Runtime, SelfContained=$useSelfContained)"
    & dotnet @pubArgs
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

if (-not $SkipTests -and (Test-Path $testProj)) {
    if ($resolvedCoreDll) {
        $env:SCENA_CORE_DLL = $resolvedCoreDll
        Write-Host "==> Testing Scena.Windows.Tests ($Configuration, $Runtime) with SCENA_CORE_DLL=$resolvedCoreDll"
        & dotnet test $testProj -c $Configuration -r $Runtime
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    } elseif ($AllowMissingCore) {
        Write-Warning "==> Skipping Scena.Windows.Tests because no native core DLL was found and -AllowMissingCore was specified."
    } else {
        Write-Error "Native core DLL disappeared before test execution."
        exit 2
    }
}
