param(
    [string]$Version = "v1.0.0",
    [string]$FfmpegPath = "D:\DevTools\ffmpeg\bin\ffmpeg.exe"
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$FlutterRelease = Join-Path $RepoRoot "client-flutter\build\windows\x64\runner\Release"
$HostExe = Join-Path $RepoRoot "host-windows\target\release\desklink-host.exe"
$DistDir = Join-Path $RepoRoot "dist"
$BundleName = "DeskLink-$Version-Windows-x64"
$StageDir = Join-Path $DistDir $BundleName
$ZipPath = Join-Path $DistDir "$BundleName.zip"

if (!(Test-Path (Join-Path $FlutterRelease "desklink_client.exe"))) {
    throw "未找到 Flutter Release 产物，请先运行 scripts/build-client-windows.ps1 -Mode release"
}
if (!(Test-Path $HostExe)) {
    throw "未找到 desklink-host.exe，请先在 host-windows 下运行 cargo build --release"
}

New-Item -ItemType Directory -Path $DistDir -Force | Out-Null
if (Test-Path $StageDir) { Remove-Item -Path $StageDir -Recurse -Force }
if (Test-Path $ZipPath) { Remove-Item -Path $ZipPath -Force }
New-Item -ItemType Directory -Path $StageDir -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $StageDir "scripts") -Force | Out-Null

# 1. 复制 Flutter 客户端 Release（严格排除本机私密 config.local.json）
Get-ChildItem -Path $FlutterRelease | Where-Object { $_.Name -ne "config.local.json" } | ForEach-Object {
    Copy-Item -Path $_.FullName -Destination (Join-Path $StageDir $_.Name) -Recurse -Force
}

# 2. 复制 Rust Windows 被控端与硬件编码 FFmpeg
Copy-Item -Path $HostExe -Destination (Join-Path $StageDir "desklink-host.exe") -Force
if (Test-Path $FfmpegPath) {
    Copy-Item -Path $FfmpegPath -Destination (Join-Path $StageDir "ffmpeg.exe") -Force
} else {
    Write-Warning "未找到 $FfmpegPath，未内嵌 ffmpeg.exe（仅影响作为被控端时的抓屏编码）"
}

# 3. 写入一键安装脚本与双击启动 .bat
Copy-Item -Path (Join-Path $RepoRoot "scripts\install-desklink.ps1") -Destination (Join-Path $StageDir "scripts\install-desklink.ps1") -Force

$batContent = @"
@echo off
chcp 65001 >nul
title DeskLink 一键安装与环境配置
echo 正在启动 DeskLink 一键安装与环境自动配置向导...
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\install-desklink.ps1"
if errorlevel 1 (
    echo.
    echo 安装过程中出现提示或异常，请查看上方日志信息。
    pause
)
"@
[System.IO.File]::WriteAllText((Join-Path $StageDir "一键安装与环境配置.bat"), $batContent, (New-Object System.Text.UTF8Encoding($false)))

$readmeTxt = @"
DeskLink $Version (Windows x64 完整一体化包)
============================================

【推荐】新笔记本 / 新电脑一键装好全部环境：
  双击运行「一键安装与环境配置.bat」
  脚本会自动完成：
    1. 安装 DeskLink 客户端、被控服务与内嵌 FFmpeg 到 %LOCALAPPDATA%\DeskLink
    2. 自动检测并补齐 Visual C++ 运行库
    3. 自动检测并安装 Tailscale（跨 Wi-Fi / 5G 零服务器点对点直连）
    4. 自动添加 Windows 防火墙放行规则
    5. 创建桌面快捷方式并自动启动 DeskLink

【启动后使用步骤】
  1. 若需跨不同 Wi-Fi 或手机 5G 远控：在右下角托盘登录你的 Tailscale 账号
  2. 在 DeskLink 点击「登录账号」，输入与你台式机相同的账号和密码（无需重新注册）
  3. 同一 Wi-Fi 下自动发现台式机；不同 Wi-Fi 下点「跨网组网」填一次台式机的 Tailscale IP（100.x.x.x）
  4. 点击「进入桌面」即可 2K 120Hz 免密直连！
"@
[System.IO.File]::WriteAllText((Join-Path $StageDir "使用说明.txt"), $readmeTxt, (New-Object System.Text.UTF8Encoding($true)))

Write-Host "正在压缩生成 $ZipPath ..." -ForegroundColor Cyan
Compress-Archive -Path (Join-Path $StageDir "*") -DestinationPath $ZipPath -CompressionLevel Optimal -Force

$sizeMb = [math]::Round((Get-Item $ZipPath).Length / 1MB, 1)
Write-Host ""
Write-Host "✅ Windows 一体化发布包已生成：$ZipPath ($sizeMb MB)" -ForegroundColor Green
