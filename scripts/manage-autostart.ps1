# DeskLink 可选开机自启与高权限模式（UAC 穿透）管理脚本
# 默认关闭，完全由用户自主选择开启或移除
param(
    [ValidateSet("status", "enable-user", "enable-elevated", "disable")]
    [string]$Mode = "status"
)

$ErrorActionPreference = "Stop"
$ProjectRoot = Split-Path -Parent $PSScriptRoot
$HostExe = Join-Path $ProjectRoot "host-windows\target\release\desklink-host.exe"
$TaskName = "DeskLinkHostAutoStart"

if ($Mode -eq "status") {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    $q = schtasks.exe /Query /TN $TaskName /XML 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    if ($code -ne 0) {
        Write-Host "开机自启状态: 已关闭 (disabled)" -ForegroundColor Yellow
    } elseif ($q -match "HighestAvailable") {
        Write-Host "开机自启状态: 已开启 - 管理员高权限模式 (支持 UAC 弹窗操作)" -ForegroundColor Green
    } else {
        Write-Host "开机自启状态: 已开启 - 普通用户登录自启" -ForegroundColor Green
    }
    exit 0
}

if ($Mode -eq "disable") {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    schtasks.exe /Delete /TN $TaskName /F 2>&1 | Out-Null
    $ErrorActionPreference = $prev
    Write-Host "✅ 已彻底关闭并移除 DeskLink 开机自启任务。" -ForegroundColor Green
    exit 0
}

if (-not (Test-Path $HostExe)) {
    throw "未找到 $HostExe，请先编译 host-windows Release 版本。"
}

$cmd = "`"$HostExe`" --config `"$ProjectRoot\host-windows\config.local.json`""
if ($Mode -eq "enable-elevated") {
    schtasks.exe /Create /TN $TaskName /SC ONLOGON /TR $cmd /RL HIGHEST /F
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    Write-Host "✅ 已开启开机自启（管理员高权限模式，可远程操作 UAC 管理员弹窗）。" -ForegroundColor Green
} else {
    schtasks.exe /Create /TN $TaskName /SC ONLOGON /TR $cmd /F
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    Write-Host "✅ 已开启开机自启（普通用户登录模式）。" -ForegroundColor Green
}
