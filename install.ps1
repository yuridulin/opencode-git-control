param(
    [switch]$Copy,
    [switch]$Uninstall
)

$ErrorActionPreference = "Stop"

$source = Join-Path $PSScriptRoot "plugin"
$pluginsRoot = Join-Path $env:APPDATA "rune-opencode\plugins"
$target = Join-Path $pluginsRoot "git-control"

if ($Uninstall) {
    if (Test-Path $target) {
        $item = Get-Item $target -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            cmd /c rmdir "$target"
        } else {
            Remove-Item $target -Recurse -Force
        }
        Write-Host "Removed $target"
    } else {
        Write-Host "Not installed: $target"
    }
    exit 0
}

New-Item -ItemType Directory -Path $pluginsRoot -Force | Out-Null

if (Test-Path $target) {
    $item = Get-Item $target -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        cmd /c rmdir "$target"
    } else {
        Remove-Item $target -Recurse -Force
    }
}

if ($Copy) {
    Copy-Item -Path $source -Destination $target -Recurse -Force
    Write-Host "Copied plugin to $target"
} else {
    New-Item -ItemType Junction -Path $target -Target $source | Out-Null
    Write-Host "Linked plugin junction: $target -> $source"
}

Write-Host "Restart OpenCode (Rune) (or reload plugins in Settings -> Extensions -> Plugins) and approve 'Git Control'."
