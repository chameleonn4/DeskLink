param(
    [string]$Repo = "chameleonn4/DeskLink",
    [string]$InstallDir = "$env:LOCALAPPDATA\DeskLink",
    [switch]$SkipTailscale
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "   DeskLink 在线一键部署工具 (GitHub Releases)" -ForegroundColor White
Write-Host "============================================================" -ForegroundColor Cyan

$apiUrl = "https://api.github.com/repos/$Repo/releases/latest"
Write-Host ">>> 正在获取最新版本信息 ($Repo)..." -ForegroundColor Cyan
$release = Invoke-RestMethod -Uri $apiUrl -Headers @{ "User-Agent" = "DeskLink-Installer" }

$asset = $release.assets | Where-Object { $_.name -like "*Windows-x64*.zip" } | Select-Object -First 1
if (!$asset) {
    throw "未在最新 Release ($($release.tag_name)) 中找到 Windows-x64 安装包。"
}

$tmpRoot = Join-Path $env:TEMP ("DeskLink-Setup-" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
$zipPath = Join-Path $tmpRoot $asset.name
$extractDir = Join-Path $tmpRoot "extracted"
New-Item -ItemType Directory -Path $tmpRoot -Force | Out-Null

try {
    Write-Host ">>> 正在下载 $($asset.name) ($([math]::Round($asset.size / 1MB, 1)) MB)..." -ForegroundColor Cyan
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $zipPath -UseBasicParsing

    Write-Host ">>> 正在解压安装包..." -ForegroundColor Cyan
    Expand-Archive -Path $zipPath -DestinationPath $extractDir -Force

    $installer = Join-Path $extractDir "scripts\install-desklink.ps1"
    if (!(Test-Path $installer)) {
        $installer = Get-ChildItem -Path $extractDir -Filter "install-desklink.ps1" -Recurse | Select-Object -First 1 -ExpandProperty FullName
    }
    if (!$installer) {
        throw "安装包内缺少 install-desklink.ps1"
    }

    $params = @{ InstallDir = $InstallDir }
    if ($SkipTailscale) { $params.SkipTailscale = $true }
    & $installer @params
} finally {
    Remove-Item -Path $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
}
