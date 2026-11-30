[CmdletBinding()]
param(
    [string]$ForkRepository = 'Oriacgz/Minecraft-rust-For-Tlauncher-and-Original-Game',
    [string]$ReleasePublicKey = $env:SUNRISE_FORK_RELEASE_PUBLIC_KEY,
    [string]$MicrosoftApplicationId = $env:SUNRISE_MSA_CLIENT_ID,
    [string]$LauncherVersion,
    [switch]$Check
)

$ErrorActionPreference = 'Stop'
$project = Split-Path $PSScriptRoot -Parent
$pinFile = Join-Path $project 'tools/ci/launcher-pin'
$pin = (Get-Content -LiteralPath $pinFile -Raw).Trim()
$source = Join-Path $project '.local/launcher-source'
$patch = Join-Path $PSScriptRoot 'offline-microsoft.patch'

if ($pin -notmatch '^[0-9a-f]{40}$') { throw 'Invalid launcher pin.' }
if ($ForkRepository -notmatch '^[A-Za-z0-9-]+/[A-Za-z0-9_.-]+$') { throw 'Use OWNER/REPO for the fork.' }
if (!$ReleasePublicKey -and $ForkRepository -eq 'Oriacgz/Minecraft-rust-For-Tlauncher-and-Original-Game') {
    $ReleasePublicKey = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'fork-release-public-key.txt') -Raw
}
if ($ReleasePublicKey -and [Convert]::FromBase64String($ReleasePublicKey.Trim()).Length -ne 32) {
    throw 'Provide the base64-encoded 32-byte Ed25519 public key.'
}
if (-not (Test-Path -LiteralPath (Join-Path $source '.git'))) {
    git init --quiet $source
    if ($LASTEXITCODE) { throw 'Could not initialize the launcher checkout.' }
    git -C $source fetch --depth 1 https://github.com/sunrise-org/sunrise-launcher.git $pin
    if ($LASTEXITCODE) { throw 'Could not fetch the pinned launcher.' }
    git -C $source checkout --detach FETCH_HEAD
    if ($LASTEXITCODE) { throw 'Could not check out the pinned launcher.' }
}
if ((git -C $source rev-parse HEAD).Trim() -ne $pin) {
    throw 'The local launcher checkout is not at the pinned launcher revision.'
}
$automaticPrepare = Join-Path $PSScriptRoot 'automatic-prepare.patch'
git -C $source apply --reverse --check --quiet $automaticPrepare 2>$null
if ($LASTEXITCODE) {
    git -C $source apply --reverse --check --quiet $patch 2>$null
    if ($LASTEXITCODE) {
        git -C $source apply --check $patch
        if ($LASTEXITCODE) { throw 'The launcher patch conflicts with local changes.' }
        git -C $source apply $patch
        if ($LASTEXITCODE) { throw 'Could not apply the launcher patch.' }
    }
    git -C $source apply --check $automaticPrepare
    if ($LASTEXITCODE) { throw 'The automatic Prepare patch conflicts with local changes.' }
    git -C $source apply $automaticPrepare
    if ($LASTEXITCODE) { throw 'Could not apply the automatic Prepare patch.' }
}

if ($LauncherVersion -and $LauncherVersion -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$') {
    throw 'Use a numeric launcher version, such as 1.1.1.'
}
$outFolder = if ($LauncherVersion) { ".local/windows-launcher-$LauncherVersion" } else { '.local/windows-launcher' }
$cargo = Get-Command cargo -ErrorAction SilentlyContinue
$cargoPath = if ($cargo) { $cargo.Source } else { Join-Path $env:USERPROFILE '.cargo/bin/cargo.exe' }
$settings = @{
    SUNRISE_FORK_RELEASE_REPOSITORY = $ForkRepository
    SUNRISE_FORK_RELEASE_PUBLIC_KEY = if ($ReleasePublicKey) { $ReleasePublicKey.Trim() } else { $null }
    SUNRISE_MSA_CLIENT_ID = $MicrosoftApplicationId
    SUNRISE_LAUNCHER_VERSION = if ($LauncherVersion) { $LauncherVersion } else { $env:SUNRISE_LAUNCHER_VERSION }
    RUSTFLAGS = (@($env:RUSTFLAGS, '-C target-feature=+crt-static') -join ' ').Trim()
}
$previous = @{}
Push-Location $source
try {
    foreach ($name in $settings.Keys) {
        $previous[$name] = [Environment]::GetEnvironmentVariable($name)
        [Environment]::SetEnvironmentVariable($name, $settings[$name])
    }

    if ($Check) {
        & $cargoPath check --locked --bin sunrise-launcher --target x86_64-pc-windows-msvc
        if ($LASTEXITCODE) { throw 'Launcher check failed.' }
        return
    }

    & $cargoPath build --locked --release --bin sunrise-launcher --target x86_64-pc-windows-msvc
    if ($LASTEXITCODE) { throw 'Launcher build failed.' }

    $out = New-Item -ItemType Directory -Force (Join-Path $project $outFolder)
    $binary = Join-Path $out.FullName 'sunrise-launcher.exe'
    Copy-Item -LiteralPath 'target/x86_64-pc-windows-msvc/release/sunrise-launcher.exe' -Destination $binary -Force
    $zip = Join-Path $out.FullName 'sunrise-launcher-windows-x64.zip'
    Compress-Archive -LiteralPath $binary -DestinationPath $zip -Force
    $sha256 = foreach ($file in @($binary,$zip)) {
        "$((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant())  $(Split-Path $file -Leaf)"
    }
    [IO.File]::WriteAllText((Join-Path $out.FullName 'SHA256SUMS'), ($sha256 -join [char]10) + [char]10, [Text.Encoding]::ASCII)
    Get-Item -LiteralPath $binary,$zip
} finally {
    foreach ($name in $previous.Keys) { [Environment]::SetEnvironmentVariable($name, $previous[$name]) }
    Pop-Location
}
