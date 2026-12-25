# DeskLink Windows 原生客户端一键构建脚本
# 通过临时纯 ASCII 盘符映射规避 Windows MSBuild 对中文路径的编码解析限制
param(
    [ValidateSet("release", "debug")]
    [string]$Mode = "release"
)

$ErrorActionPreference = "Stop"
$ProjectRoot = Split-Path -Parent $PSScriptRoot
$env:Path = "D:\DevTools\flutter\bin;$env:Path"

# 寻找一个未占用的盘符（从 W 往前找）
$driveLetter = $null
foreach ($c in @('W','V','U','T','S','R','Q','P','O','N','M')) {
    if (-not (Test-Path "${c}:\")) {
        $driveLetter = "${c}:"
        break
    }
}
if (-not $driveLetter) {
    throw "未找到可用临时盘符"
}

Write-Host "映射临时纯 ASCII 构建盘符 $driveLetter -> $ProjectRoot" -ForegroundColor Cyan
subst $driveLetter "$ProjectRoot"
try {
    Push-Location "$driveLetter\client-flutter"
    # 若存在不同盘符的旧 CMake 缓存或未生成 ephemeral，则先清理重生成
    $ephemeralCore = Join-Path "$driveLetter\client-flutter" "windows\flutter\ephemeral\cpp_client_wrapper\core_implementations.cc"
    $cmakeCache = Join-Path "$driveLetter\client-flutter" "build\windows\x64\CMakeCache.txt"
    $needClean = -not (Test-Path $ephemeralCore)
    if (-not $needClean -and (Test-Path $cmakeCache)) {
        $cacheText = Get-Content $cmakeCache -Raw
        if ($cacheText -notlike "*$driveLetter/client-flutter*" -and $cacheText -notlike "*$driveLetter\client-flutter*") {
            $needClean = $true
        }
    }
    if ($needClean) {
        Write-Host "清理旧构建缓存并刷新依赖..." -ForegroundColor Yellow
        flutter.bat clean
        flutter.bat pub get
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    }
    flutter.bat build windows --$Mode
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    Pop-Location
    Write-Host ""
    Write-Host "✅ 构建完成！输出目录：" -ForegroundColor Green
    $outSub = if ($Mode -eq "release") { "Release" } else { "Debug" }
    Write-Host "   $ProjectRoot\client-flutter\build\windows\x64\runner\$outSub\desklink_client.exe" -ForegroundColor Green
} finally {
    Set-Location $ProjectRoot
    subst $driveLetter /D | Out-Null
}
