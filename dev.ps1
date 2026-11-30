$ErrorActionPreference = "Stop"

$exe = Join-Path $env:LOCALAPPDATA "Programs\OpenCode Rune\opencode-desktop.exe"
if (-not (Test-Path $exe)) {
    throw "OpenCode (Rune) not found at $exe"
}

$pluginDir = Join-Path $PSScriptRoot "plugin"
Write-Host "Starting OpenCode (Rune) with --plugin-dir $pluginDir --plugin-hot"
& $exe --plugin-dir $pluginDir --plugin-hot
