# desklink_updater.exe 回归测试：正常覆盖 / 文件被占用时回滚 / 更新包缺文件时不动安装目录
# 默认 relaunch=0，不会结束或启动任何 DeskLink 进程
param(
    [string]$Updater = (Join-Path (Split-Path -Parent $PSScriptRoot) "client-flutter\build\windows\x64\runner\Release\desklink_updater.exe")
)
$ErrorActionPreference = "Stop"
if (!(Test-Path $Updater)) { throw "未找到 $Updater，请先运行 scripts/build-client-windows.ps1" }
$root = Join-Path $env:TEMP ("DeskLink 更新器 测试 " + [guid]::NewGuid().ToString("N").Substring(0, 8))
$script:failed = 0

function Assert-That([bool]$Condition, [string]$Name) {
    if ($Condition) { Write-Host "  PASS $Name" -ForegroundColor Green }
    else { Write-Host "  FAIL $Name" -ForegroundColor Red; $script:failed++ }
}

function Invoke-Case([string]$Name, [string]$LockFile, [switch]$OmitStaged) {
    Write-Host $Name
    $case = Join-Path $root $Name
    $install = Join-Path $case "安装 目录"; $stage = Join-Path $case "stage"
    New-Item -ItemType Directory -Force "$install\data", "$stage\data", "$stage\new" | Out-Null
    foreach ($f in "a.txt", "data\b.txt", "z.txt") {
        [IO.File]::WriteAllText("$install\$f", "old $f")
        [IO.File]::WriteAllText("$stage\$f", "new $f")
    }
    [IO.File]::WriteAllText("$stage\new\added.txt", "new added")
    if ($OmitStaged) { Remove-Item "$stage\z.txt" }
    $job = Join-Path $case "job.txt"; $log = Join-Path $case "log.txt"
    $lines = "pid=0", "installDir=$install", "stageDir=$stage", "logPath=$log", "version=9.9.9", "relaunch=0",
        "file=a.txt", "file=data/b.txt", "file=new/added.txt", "file=z.txt"
    [IO.File]::WriteAllLines($job, $lines, (New-Object Text.UTF8Encoding $true))
    # 允许读取但禁止写入，模拟被其他程序占用
    $lock = if ($LockFile) { [IO.File]::Open("$install\$LockFile", "Open", "Read", "Read") }
    try { $p = Start-Process $Updater -ArgumentList "--apply-delta `"$job`"" -Wait -PassThru }
    finally { if ($lock) { $lock.Dispose() } }
    $state = @{}
    Get-ChildItem $install -Recurse -File | ForEach-Object {
        $state[$_.FullName.Substring($install.Length + 1)] = [IO.File]::ReadAllText($_.FullName)
    }
    [pscustomobject]@{
        Exit = $p.ExitCode; State = $state; Log = [IO.File]::ReadAllText($log)
        Leftover = (Test-Path $stage) -or (Test-Path "${stage}_backup")
    }
}

function Test-AllOld($r) {
    $r.State.Count -eq 3 -and $r.State["a.txt"] -eq "old a.txt" -and
        $r.State["data\b.txt"] -eq "old data\b.txt" -and $r.State["z.txt"] -eq "old z.txt"
}

try {
    $r = Invoke-Case "success"
    Assert-That ($r.Exit -eq 0) "exit code 0"
    Assert-That ($r.State.Count -eq 4 -and $r.State["z.txt"] -eq "new z.txt" -and $r.State["new\added.txt"] -eq "new added") "all files updated"
    Assert-That (!$r.Leftover) "temp folders removed"

    $r = Invoke-Case "locked" -LockFile "z.txt"
    Assert-That ($r.Exit -eq 2) "exit code 2"
    Assert-That (Test-AllOld $r) "previous version fully restored"
    Assert-That ($r.Log -match "ROLLED BACK") "rollback logged"
    Assert-That (!$r.Leftover) "temp folders removed"

    $r = Invoke-Case "missing" -OmitStaged
    Assert-That ($r.Exit -eq 2) "exit code 2"
    Assert-That (Test-AllOld $r) "install folder untouched"
    Assert-That ($r.Log -notmatch "updated ") "nothing copied"
} finally {
    Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:failed) { Write-Host "$script:failed check(s) failed" -ForegroundColor Red; exit 1 }
Write-Host "All updater checks passed" -ForegroundColor Green
