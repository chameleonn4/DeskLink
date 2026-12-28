param(
    [string]$InstallDir = "$env:LOCALAPPDATA\DeskLink",
    [switch]$SkipTailscale,
    [switch]$NoLaunch
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Write-Step([string]$msg) {
    Write-Host ""
    Write-Host ">>> $msg" -ForegroundColor Cyan
}

function Write-Ok([string]$msg) {
    Write-Host "  [OK] $msg" -ForegroundColor Green
}

function Write-Warn([string]$msg) {
    Write-Host "  [提示] $msg" -ForegroundColor Yellow
}

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "   DeskLink Windows 一键安装与环境自动配置向导" -ForegroundColor White
Write-Host "   自动完成：软件安装 / VC++ 运行库 / Tailscale / 防火墙放行" -ForegroundColor Gray
Write-Host "============================================================" -ForegroundColor Cyan

# 定位安装包源目录（脚本位于 <bundle>\scripts\install-desklink.ps1 或 <bundle>\install-desklink.ps1）
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$SourceDir = if (Test-Path (Join-Path $ScriptDir "desklink_client.exe")) {
    $ScriptDir
} elseif (Test-Path (Join-Path (Split-Path -Parent $ScriptDir) "desklink_client.exe")) {
    Split-Path -Parent $ScriptDir
} else {
    throw "未在当前目录找到 desklink_client.exe，请先完整解压 DeskLink 安装包后再运行本脚本。"
}

# 1. 停止正在运行的旧进程并安装程序文件
Write-Step "1/5 正在安装 DeskLink 到 $InstallDir"
Stop-Process -Name "desklink_client","desklink-host" -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 400

if (!(Test-Path $InstallDir)) {
    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
}

$copyItems = @(
    "desklink_client.exe",
    "desklink_updater.exe",
    "desklink-host.exe",
    "ffmpeg.exe",
    "flutter_windows.dll",
    "flutter_webrtc_plugin.dll",
    "libwebrtc.dll",
    "native_assets.json",
    "data"
)
foreach ($item in $copyItems) {
    $src = Join-Path $SourceDir $item
    if (Test-Path $src) {
        $dst = Join-Path $InstallDir $item
        if (Test-Path $dst) {
            Remove-Item -Path $dst -Recurse -Force -ErrorAction SilentlyContinue
        }
        Copy-Item -Path $src -Destination $dst -Recurse -Force
    }
}
Write-Ok "核心程序、硬件编码引擎与依赖库安装完成"

# 2. 检查并自动补齐 VC++ 2015-2022 运行库
Write-Step "2/5 检查 Visual C++ 运行库环境"
$vcDll = Join-Path $env:SystemRoot "System32\vcruntime140_1.dll"
if (Test-Path $vcDll) {
    Write-Ok "已安装 Visual C++ 运行库"
} else {
    Write-Warn "未检测到 vcruntime140_1.dll，正在自动安装 Visual C++ 运行库..."
    $winget = Get-Command winget -ErrorAction SilentlyContinue
    if ($winget) {
        & winget install --id Microsoft.VCRedist.2015+.x64 --silent --accept-package-agreements --accept-source-agreements
    } else {
        $vcInstaller = Join-Path $env:TEMP "vc_redist.x64.exe"
        Invoke-WebRequest -Uri "https://aka.ms/vs/17/release/vc_redist.x64.exe" -OutFile $vcInstaller -UseBasicParsing
        Start-Process -FilePath $vcInstaller -ArgumentList "/install","/quiet","/norestart" -Wait
        Remove-Item $vcInstaller -Force -ErrorAction SilentlyContinue
    }
    Write-Ok "Visual C++ 运行库配置完成"
}

# 3. 检查并自动安装 Tailscale（跨 Wi-Fi / 5G 零服务器点对点组网必备）
Write-Step "3/5 检查跨网直连组件（Tailscale）"
if ($SkipTailscale) {
    Write-Warn "已按参数跳过 Tailscale 安装"
} else {
    $tailscaleExe = @(
        "$env:ProgramFiles\Tailscale\tailscale.exe",
        "$env:ProgramFiles\Tailscale IPN\tailscale.exe"
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1

    if (!$tailscaleExe) {
        $cmdTs = Get-Command tailscale -ErrorAction SilentlyContinue
        if ($cmdTs) { $tailscaleExe = $cmdTs.Source }
    }

    if ($tailscaleExe) {
        Write-Ok "已检测到 Tailscale ($tailscaleExe)"
    } else {
        Write-Warn "本机尚未安装 Tailscale，正在自动下载安装（安装过程中可能会弹出一次管理员授权）..."
        $installedTs = $false
        $winget = Get-Command winget -ErrorAction SilentlyContinue
        if ($winget) {
            try {
                & winget install --id Tailscale.Tailscale --silent --accept-package-agreements --accept-source-agreements
                if ($LASTEXITCODE -eq 0) { $installedTs = $true }
            } catch {}
        }
        if (!$installedTs) {
            try {
                $tsSetup = Join-Path $env:TEMP "tailscale-setup-latest.exe"
                Invoke-WebRequest -Uri "https://pkgs.tailscale.com/stable/tailscale-setup-latest.exe" -OutFile $tsSetup -UseBasicParsing
                Start-Process -FilePath $tsSetup -ArgumentList "/quiet" -Wait
                Remove-Item $tsSetup -Force -ErrorAction SilentlyContinue
                $installedTs = $true
            } catch {
                Write-Warn "自动安装 Tailscale 失败（可能是网络受限），请稍后手动从 https://tailscale.com/download 安装。"
            }
        }
        if ($installedTs) {
            Write-Ok "Tailscale 安装完成！请在系统托盘打开 Tailscale 登录你的同一组网账号。"
        }
    }

    # 如果 Tailscale GUI 存在且未运行，顺手拉起方便用户直接登录
    $tsGui = @(
        "$env:ProgramFiles\Tailscale\tailscale-ipn.exe",
        "$env:ProgramFiles\Tailscale IPN\tailscale-ipn.exe"
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($tsGui -and !(Get-Process -Name "tailscale-ipn" -ErrorAction SilentlyContinue)) {
        Start-Process -FilePath $tsGui -ErrorAction SilentlyContinue
    }
}

# 4. 自动放行 Windows 防火墙（确保校园网/公用 Wi-Fi 首连 WebRTC 一次成功）
Write-Step "4/5 配置 Windows 防火墙自动放行规则"
$clientExe = Join-Path $InstallDir "desklink_client.exe"
$hostExe = Join-Path $InstallDir "desklink-host.exe"
$fwCmd = @"
Remove-NetFirewallRule -DisplayName 'DeskLink Client' -ErrorAction SilentlyContinue
Remove-NetFirewallRule -DisplayName 'DeskLink Host' -ErrorAction SilentlyContinue
New-NetFirewallRule -DisplayName 'DeskLink Client' -Direction Inbound -Program '$clientExe' -Action Allow -Profile Any | Out-Null
New-NetFirewallRule -DisplayName 'DeskLink Host' -Direction Inbound -Program '$hostExe' -Action Allow -Profile Any | Out-Null
"@

try {
    if (Test-IsAdmin) {
        Invoke-Expression $fwCmd
        Write-Ok "已自动添加 DeskLink 防火墙放行规则"
    } else {
        Write-Warn "即将请求一次管理员权限，用于自动添加防火墙放行规则（若点击取消也可稍后首次弹窗时手动允许）..."
        Start-Process powershell.exe -Verb RunAs -Wait -ArgumentList @(
            "-NoProfile",
            "-ExecutionPolicy", "Bypass",
            "-Command", $fwCmd
        )
        Write-Ok "防火墙规则配置流程完成"
    }
} catch {
    Write-Warn "未完成自动防火墙规则配置（跳过不影响安装，首次连接时点击系统弹窗「允许访问」即可）"
}

# 5. 创建桌面与开始菜单快捷方式
Write-Step "5/5 创建桌面快捷方式与开始菜单入口"
$wsh = New-Object -ComObject WScript.Shell
$desktopLink = Join-Path ([Environment]::GetFolderPath("Desktop")) "DeskLink.lnk"
$startMenuDir = Join-Path ([Environment]::GetFolderPath("StartMenu")) "Programs"
$startMenuLink = Join-Path $startMenuDir "DeskLink.lnk"

foreach ($lnkPath in @($desktopLink, $startMenuLink)) {
    $sc = $wsh.CreateShortcut($lnkPath)
    $sc.TargetPath = $clientExe
    $sc.WorkingDirectory = $InstallDir
    $sc.Description = "DeskLink 2K 120Hz 个人零订阅远程控制"
    $sc.Save()
}
Write-Ok "已创建桌面快捷方式：DeskLink"

Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host "  ✅ DeskLink 安装与全部环境配置完成！" -ForegroundColor Green
Write-Host "  下一步只需：" -ForegroundColor White
Write-Host "   1. 在右下角托盘登录你的 Tailscale 账号（跨 Wi-Fi/5G 时必需）" -ForegroundColor White
Write-Host "   2. 在 DeskLink 登录你的同账号和密码，点右上角「跨网组网」填一次台式机 IP" -ForegroundColor White
Write-Host "   3. 点击「进入桌面」即可 2K 120Hz 免密直连！" -ForegroundColor White
Write-Host "============================================================" -ForegroundColor Green

if (!$NoLaunch) {
    Start-Process -FilePath $clientExe -WorkingDirectory $InstallDir
}
