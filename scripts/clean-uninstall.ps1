param(
    [switch]$PurgeUserData
)

$ErrorActionPreference = "Continue"

# 1. 彻底结束可能仍在后台或系统托盘运行的 DeskLink 进程
Stop-Process -Name "desklink_client","desklink-host" -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 350

# 2. 移除可能开启过的开机自启计划任务
try {
    & schtasks.exe /Delete /TN "DeskLinkHostAutoStart" /F 2>$null | Out-Null
} catch {}

# 3. 清理 Windows 防火墙放行规则
try {
    Remove-NetFirewallRule -DisplayName "DeskLink Client" -ErrorAction SilentlyContinue
    Remove-NetFirewallRule -DisplayName "DeskLink Host" -ErrorAction SilentlyContinue
} catch {}

# 4. 可选彻底清除本地账号缓存、偏好设置、诊断日志与隐私壁纸
if ($PurgeUserData) {
    $appDataDir = Join-Path $env:APPDATA "DeskLink"
    if (Test-Path $appDataDir) {
        Remove-Item -Path $appDataDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    $localSharedPrefs = Join-Path $env:APPDATA "com.example\desklink_client"
    if (Test-Path $localSharedPrefs) {
        Remove-Item -Path $localSharedPrefs -Recurse -Force -ErrorAction SilentlyContinue
    }
}
