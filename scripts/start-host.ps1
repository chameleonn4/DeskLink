# DeskLink Windows 台式机被控端一键启动脚本
param(
    [string]$RelayUrl = "",
    [string]$AccessCode = ""
)

$ErrorActionPreference = "Stop"
$ProjectRoot = Split-Path -Parent $PSScriptRoot
$HostExe = Join-Path $ProjectRoot "host-windows\target\release\desklink-host.exe"

if (-not (Test-Path $HostExe)) {
    Write-Host "未检测到 Release 可执行文件，正在编译 desklink-host..." -ForegroundColor Yellow
    $env:RUSTUP_HOME = "D:\DevTools\rust\rustup"
    $env:CARGO_HOME = "D:\DevTools\rust\cargo"
    $env:Path = "D:\DevTools\rust\cargo\bin;$env:Path"
    Push-Location (Join-Path $ProjectRoot "host-windows")
    cargo build --release
    Pop-Location
}

$argsList = @()
if ($RelayUrl) { $argsList += @("--relay-url", $RelayUrl) }
if ($AccessCode) { $argsList += @("--access-code", $AccessCode) }

Write-Host "正在启动 DeskLink Windows Host (2K 120Hz NVENC 零拷贝引擎)..." -ForegroundColor Cyan
& $HostExe @argsList
