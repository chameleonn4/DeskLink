param(
    [string]$Repo = "chameleonn4/DeskLink"
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "   DeskLink 在线一键安装向导 (GitHub Releases)" -ForegroundColor White
Write-Host "============================================================" -ForegroundColor Cyan

$apiUrl = "https://api.github.com/repos/$Repo/releases/latest"
Write-Host ">>> 正在获取最新版本信息 ($Repo)..." -ForegroundColor Cyan
$release = Invoke-RestMethod -Uri $apiUrl -Headers @{ "User-Agent" = "DeskLink-Installer" }

$setupAsset = $release.assets | Where-Object { $_.name -like "*Setup.exe" } | Select-Object -First 1
if ($setupAsset) {
    $outExe = Join-Path $env:TEMP $setupAsset.name
    Write-Host ">>> 正在下载图形安装向导 $($setupAsset.name) ($([math]::Round($setupAsset.size / 1MB, 1)) MB)..." -ForegroundColor Cyan
    Invoke-WebRequest -Uri $setupAsset.browser_download_url -OutFile $outExe -UseBasicParsing
    Write-Host ">>> 正在启动图形安装向导（可自定义安装目录并自动配齐 Tailscale 与防火墙）..." -ForegroundColor Green
    Start-Process -FilePath $outExe -Wait
    Remove-Item -Path $outExe -Force -ErrorAction SilentlyContinue
    return
}

$zipAsset = $release.assets | Where-Object { $_.name -like "*Windows-x64*.zip" } | Select-Object -First 1
if (!$zipAsset) {
    throw "未在最新 Release ($($release.tag_name)) 中找到 Windows 安装包。"
}

$tmpRoot = Join-Path $env:TEMP ("DeskLink-Setup-" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
$zipPath = Join-Path $tmpRoot $zipAsset.name
$extractDir = Join-Path $tmpRoot "extracted"
New-Item -ItemType Directory -Path $tmpRoot -Force | Out-Null
try {
    Invoke-WebRequest -Uri $zipAsset.browser_download_url -OutFile $zipPath -UseBasicParsing
    Expand-Archive -Path $zipPath -DestinationPath $extractDir -Force
    $installer = Get-ChildItem -Path $extractDir -Filter "install-desklink.ps1" -Recurse | Select-Object -First 1 -ExpandProperty FullName
    & $installer
} finally {
    Remove-Item -Path $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
}
