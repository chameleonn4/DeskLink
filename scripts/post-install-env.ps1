param(
    [Parameter(Mandatory = $true)]
    [string]$InstallDir,
    [switch]$InstallTailscale,
    [switch]$ConfigureFirewall
)

$ErrorActionPreference = "Continue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# 1. 检查并补齐 Visual C++ 2015-2022 x64 运行库
$vcDll = Join-Path $env:SystemRoot "System32\vcruntime140_1.dll"
if (!(Test-Path $vcDll)) {
    $winget = Get-Command winget -ErrorAction SilentlyContinue
    if ($winget) {
        & winget install --id Microsoft.VCRedist.2015+.x64 --silent --accept-package-agreements --accept-source-agreements 2>$null
    } else {
        try {
            $vcSetup = Join-Path $env:TEMP "vc_redist.x64.exe"
            Invoke-WebRequest -Uri "https://aka.ms/vs/17/release/vc_redist.x64.exe" -OutFile $vcSetup -UseBasicParsing
            Start-Process -FilePath $vcSetup -ArgumentList "/install","/quiet","/norestart" -Wait
            Remove-Item $vcSetup -Force -ErrorAction SilentlyContinue
        } catch {}
    }
}

# 2. 自动检测并安装 Tailscale（跨 Wi-Fi / 5G 零服务器自动发现免填 IP）
if ($InstallTailscale) {
    $tsExe = @(
        "$env:ProgramFiles\Tailscale\tailscale.exe",
        "$env:ProgramFiles\Tailscale IPN\tailscale.exe"
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1

    if (!$tsExe) {
        $cmdTs = Get-Command tailscale -ErrorAction SilentlyContinue
        if ($cmdTs) { $tsExe = $cmdTs.Source }
    }

    if (!$tsExe) {
        $installed = $false
        $winget = Get-Command winget -ErrorAction SilentlyContinue
        if ($winget) {
            try {
                & winget install --id Tailscale.Tailscale --silent --accept-package-agreements --accept-source-agreements 2>$null
                if ($LASTEXITCODE -eq 0) { $installed = $true }
            } catch {}
        }
        if (!$installed) {
            try {
                $tsSetup = Join-Path $env:TEMP "tailscale-setup-latest.exe"
                Invoke-WebRequest -Uri "https://pkgs.tailscale.com/stable/tailscale-setup-latest.exe" -OutFile $tsSetup -UseBasicParsing
                Start-Process -FilePath $tsSetup -ArgumentList "/quiet" -Wait
                Remove-Item $tsSetup -Force -ErrorAction SilentlyContinue
            } catch {}
        }
    }

    # 若 Tailscale 尚未运行，拉起托盘方便用户直接点 GitHub 一键授权登录
    $tsGui = @(
        "$env:ProgramFiles\Tailscale\tailscale-ipn.exe",
        "$env:ProgramFiles\Tailscale IPN\tailscale-ipn.exe"
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($tsGui -and !(Get-Process -Name "tailscale-ipn" -ErrorAction SilentlyContinue)) {
        Start-Process -FilePath $tsGui -ErrorAction SilentlyContinue
    }
}

# 3. 自动配置 Windows 防火墙放行规则（Private & Public 全放行）
if ($ConfigureFirewall) {
    $clientExe = Join-Path $InstallDir "desklink_client.exe"
    $hostExe = Join-Path $InstallDir "desklink-host.exe"
    try {
        Remove-NetFirewallRule -DisplayName "DeskLink Client" -ErrorAction SilentlyContinue
        Remove-NetFirewallRule -DisplayName "DeskLink Host" -ErrorAction SilentlyContinue
        if (Test-Path $clientExe) {
            New-NetFirewallRule -DisplayName "DeskLink Client" -Direction Inbound -Program $clientExe -Action Allow -Profile Any -ErrorAction SilentlyContinue | Out-Null
        }
        if (Test-Path $hostExe) {
            New-NetFirewallRule -DisplayName "DeskLink Host" -Direction Inbound -Program $hostExe -Action Allow -Profile Any -ErrorAction SilentlyContinue | Out-Null
        }
    } catch {}
}
