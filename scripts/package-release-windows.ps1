param(
    [string]$Version = "v1.1.0",
    [string]$FfmpegPath = "D:\DevTools\ffmpeg\bin\ffmpeg.exe"
)

$ErrorActionPreference = "Stop"
$CleanVer = $Version.TrimStart('v', 'V')
$TagVer = "v$CleanVer"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$FlutterRelease = Join-Path $RepoRoot "client-flutter\build\windows\x64\runner\Release"
$HostExe = Join-Path $RepoRoot "host-windows\target\release\desklink-host.exe"
$DistDir = Join-Path $RepoRoot "dist"
$StageDir = Join-Path $DistDir "stage-windows"
$PortableZip = Join-Path $DistDir "DeskLink-$TagVer-Windows-x64-Portable.zip"
$SetupExe = Join-Path $DistDir "DeskLink-$TagVer-Windows-x64-Setup.exe"

if (!(Test-Path (Join-Path $FlutterRelease "desklink_client.exe"))) {
    throw "未找到 Flutter Release 产物，请先运行 scripts/build-client-windows.ps1 -Mode release"
}
if (!(Test-Path $HostExe)) {
    throw "未找到 desklink-host.exe，请先在 host-windows 下运行 cargo build --release"
}

New-Item -ItemType Directory -Path $DistDir -Force | Out-Null
if (Test-Path $StageDir) { Remove-Item -Path $StageDir -Recurse -Force }
if (Test-Path $PortableZip) { Remove-Item -Path $PortableZip -Force }
if (Test-Path $SetupExe) { Remove-Item -Path $SetupExe -Force }
New-Item -ItemType Directory -Path $StageDir -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $StageDir "scripts") -Force | Out-Null

# 1. 汇聚完整可执行文件与运行依赖（严格排除本机私密 config.local.json）
Get-ChildItem -Path $FlutterRelease | Where-Object { $_.Name -ne "config.local.json" } | ForEach-Object {
    Copy-Item -Path $_.FullName -Destination (Join-Path $StageDir $_.Name) -Recurse -Force
}
Copy-Item -Path $HostExe -Destination (Join-Path $StageDir "desklink-host.exe") -Force
if (Test-Path $FfmpegPath) {
    Copy-Item -Path $FfmpegPath -Destination (Join-Path $StageDir "ffmpeg.exe") -Force
}

# 2. 复制自动环境配置与彻底卸载脚本
Copy-Item -Path (Join-Path $RepoRoot "scripts\post-install-env.ps1") -Destination (Join-Path $StageDir "scripts\post-install-env.ps1") -Force
Copy-Item -Path (Join-Path $RepoRoot "scripts\clean-uninstall.ps1") -Destination (Join-Path $StageDir "scripts\clean-uninstall.ps1") -Force
Copy-Item -Path (Join-Path $RepoRoot "scripts\install-desklink.ps1") -Destination (Join-Path $StageDir "scripts\install-desklink.ps1") -Force

# 3. 编译 Inno Setup 图形安装向导 Setup.exe（支持选路径 + 原生 unins000.exe 一键彻底卸载）
$iscc = @(
    "D:\DevTools\InnoSetup\ISCC.exe",
    "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
    "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1

if ($iscc) {
    Write-Host ">>> 正在使用 Inno Setup 编译图形安装向导 ($SetupExe)..." -ForegroundColor Cyan
    $issFile = Join-Path $RepoRoot "installer\desklink-setup.iss"
    & $iscc "/DAppVersion=$CleanVer" "/DSourceDir=$StageDir" "/DOutputDir=$DistDir" $issFile
    if ($LASTEXITCODE -ne 0) {
        throw "Inno Setup 编译失败 (exit=$LASTEXITCODE)"
    }
    $setupMb = [math]::Round((Get-Item $SetupExe).Length / 1MB, 1)
    Write-Host "✅ 图形安装向导已生成：$SetupExe ($setupMb MB)" -ForegroundColor Green
} else {
    Write-Warning "未找到 Inno Setup (ISCC.exe)，已跳过 Setup.exe 生成。"
}

# 4. 同时产出绿色便携 ZIP（含一键安装与一键彻底卸载脚本）
$portableStage = Join-Path $DistDir "DeskLink-$TagVer-Windows-x64-Portable"
if (Test-Path $portableStage) { Remove-Item -Path $portableStage -Recurse -Force }
Copy-Item -Path $StageDir -Destination $portableStage -Recurse -Force

$batInstall = @"
@echo off
chcp 65001 >nul
title DeskLink 一键安装与环境配置
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\install-desklink.ps1"
if errorlevel 1 pause
"@
[System.IO.File]::WriteAllText((Join-Path $portableStage "一键安装与环境配置.bat"), $batInstall, (New-Object System.Text.UTF8Encoding($false)))

$batUninstall = @"
@echo off
chcp 65001 >nul
title 彻底卸载 DeskLink
echo 即将停止 DeskLink 后台服务、移除防火墙规则与开机自启，并清除本地配置缓存...
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\clean-uninstall.ps1" -PurgeUserData
echo.
echo 已清理完毕！你现在可以直接删除本文件夹。
pause
"@
[System.IO.File]::WriteAllText((Join-Path $portableStage "彻底卸载 DeskLink.bat"), $batUninstall, (New-Object System.Text.UTF8Encoding($false)))

Write-Host ">>> 正在压缩绿色便携包 ($PortableZip)..." -ForegroundColor Cyan
Compress-Archive -Path (Join-Path $portableStage "*") -DestinationPath $PortableZip -CompressionLevel Optimal -Force
$zipMb = [math]::Round((Get-Item $PortableZip).Length / 1MB, 1)
Write-Host "✅ 绿色便携包已生成：$PortableZip ($zipMb MB)" -ForegroundColor Green
