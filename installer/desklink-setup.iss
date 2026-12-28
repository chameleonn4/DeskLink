; DeskLink Windows 标准图形安装向导（Inno Setup 6）
; 支持自定义安装目录、全自动环境配置（VC++ / Tailscale / 防火墙）以及一键彻底卸载干净

#ifndef AppVersion
  #define AppVersion "1.1.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\dist\stage-windows"
#endif
#ifndef OutputDir
  #define OutputDir "..\dist"
#endif

[Setup]
AppId={{8E2D7D5B-9A41-4F2A-B73E-6B1C45F1D902}
AppName=DeskLink
AppVersion={#AppVersion}
AppVerName=DeskLink {#AppVersion}
AppPublisher=DeskLink Open Source
AppPublisherURL=https://github.com/chameleonn4/DeskLink
AppSupportURL=https://github.com/chameleonn4/DeskLink/issues
AppUpdatesURL=https://github.com/chameleonn4/DeskLink/releases
DefaultDirName={autopf}\DeskLink
DefaultGroupName=DeskLink
DisableDirPage=no
DisableProgramGroupPage=yes
AllowNoIcons=yes
OutputDir={#OutputDir}
OutputBaseFilename=DeskLink-v{#AppVersion}-Windows-x64-Setup
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=admin
UninstallDisplayName=DeskLink 远程控制 ({#AppVersion})
UninstallDisplayIcon={app}\desklink_client.exe
CloseApplications=yes
RestartApplications=no

[Languages]
Name: "zhcn"; MessagesFile: "compiler:Default.isl"

[Messages]
zhcn.SetupAppTitle=DeskLink 安装向导
zhcn.SetupWindowTitle=DeskLink {#AppVersion} 安装向导
zhcn.ButtonBack=< 上一步
zhcn.ButtonNext=下一步 >
zhcn.ButtonInstall=立即安装
zhcn.ButtonCancel=取消
zhcn.ButtonFinish=完成
zhcn.ButtonBrowse=浏览...
zhcn.WelcomeLabel1=欢迎使用 DeskLink 安装向导
zhcn.WelcomeLabel2=本向导将在你的电脑上安装 DeskLink {#AppVersion}（2K 120Hz 个人零订阅远程控制），并可一键自动配齐 Tailscale 跨网组件与 Windows 防火墙规则。%n%n建议先关闭正在运行的 DeskLink，然后点击「下一步」继续。
zhcn.WizardSelectDir=选择安装位置
zhcn.SelectDirDesc=你想将 DeskLink 安装到哪个文件夹？
zhcn.SelectDirLabel3=安装程序将把 DeskLink 安装到以下文件夹中：
zhcn.SelectDirBrowseLabel=若要更改安装位置（例如安装到 D 盘），请点击「浏览...」按钮；确认无误后点击「下一步」。
zhcn.DiskSpaceGBLabel=至少需要 [gb] GB 可用磁盘空间。
zhcn.DiskSpaceMBLabel=至少需要 [mb] MB 可用磁盘空间。
zhcn.WizardSelectTasks=选择附加环境与快捷方式
zhcn.SelectTasksDesc=勾选需要安装向导自动为你完成的配置项：
zhcn.SelectTasksLabel2=推荐保持默认全选，安装完毕即可直接登录使用：
zhcn.WizardReady=准备安装
zhcn.ReadyLabel1=安装向导已准备好将 DeskLink 安装到你的电脑。
zhcn.ReadyLabel2a=点击「立即安装」开始安装与自动环境配置，或点击「上一步」修改安装路径与选项。
zhcn.WizardInstalling=正在安装 DeskLink
zhcn.InstallingLabel=请稍候，正在写入程序文件并自动配置运行环境...
zhcn.FinishedHeadingLabel=DeskLink 安装完成
zhcn.FinishedLabelNoIcons=DeskLink 已成功安装到你的电脑。
zhcn.FinishedLabel=DeskLink 已成功安装并完成环境配置。%n%n提示：如需跨 Wi-Fi / 5G 远控，只需在右下角托盘点一次 Tailscale（支持 GitHub 一键授权登录），然后在 DeskLink 登录同一账号即可免填 IP 自动发现台式机！
zhcn.ConfirmUninstall=确定要彻底卸载 DeskLink 吗？%n%n卸载程序将自动停止后台服务、清理防火墙规则与开机自启计划任务，并移除程序目录。
zhcn.UninstallStatusLabel=正在彻底卸载 DeskLink 并清理相关系统配置...
zhcn.UninstalledAll=DeskLink 已从你的电脑中彻底卸载干净。

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式（DeskLink）"; GroupDescription: "快捷方式："
Name: "installtailscale"; Description: "自动检测并安装 Tailscale（跨不同 Wi-Fi / 5G 零服务器免填 IP 直连）"; GroupDescription: "自动环境配置（推荐全选）："
Name: "addfirewall"; Description: "自动添加 Windows 防火墙放行规则（确保校园网/外网 WebRTC 一次连上）"; GroupDescription: "自动环境配置（推荐全选）："

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\DeskLink"; Filename: "{app}\desklink_client.exe"; WorkingDir: "{app}"
Name: "{group}\卸载 DeskLink"; Filename: "{uninstallexe}"
Name: "{autodesktop}\DeskLink"; Filename: "{app}\desklink_client.exe"; WorkingDir: "{app}"; Tasks: desktopicon
; 在安装目录根目录也提供直观的一键卸载快捷入口（实际调用 Inno Setup 原生 unins000.exe）
Name: "{app}\Uninstall DeskLink"; Filename: "{uninstallexe}"; Comment: "一键彻底卸载 DeskLink 及所有配置"

[Run]
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""{app}\scripts\post-install-env.ps1"" -InstallDir ""{app}"" -InstallTailscale -ConfigureFirewall"; StatusMsg: "正在自动配置 VC++ 运行库、Tailscale 与 Windows 防火墙（请稍候）..."; Flags: runhidden waituntilterminated; Tasks: installtailscale addfirewall
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""{app}\scripts\post-install-env.ps1"" -InstallDir ""{app}"" -InstallTailscale"; StatusMsg: "正在自动配置 VC++ 运行库与 Tailscale（请稍候）..."; Flags: runhidden waituntilterminated; Tasks: installtailscale and not addfirewall
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""{app}\scripts\post-install-env.ps1"" -InstallDir ""{app}"" -ConfigureFirewall"; StatusMsg: "正在自动配置 VC++ 运行库与 Windows 防火墙..."; Flags: runhidden waituntilterminated; Tasks: addfirewall and not installtailscale
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""{app}\scripts\post-install-env.ps1"" -InstallDir ""{app}"""; StatusMsg: "正在检查 VC++ 运行库环境..."; Flags: runhidden waituntilterminated; Tasks: not installtailscale and not addfirewall
Filename: "{app}\desklink_client.exe"; WorkingDir: "{app}"; Description: "立即启动 DeskLink"; Flags: nowait postinstall skipifsilent runasoriginaluser
Filename: "{app}\desklink_client.exe"; WorkingDir: "{app}"; Flags: nowait skipifnotsilent runasoriginaluser
Filename: "{app}\desklink_client.exe"; WorkingDir: "{app}"; Flags: nowait skipifnotsilent

[UninstallRun]
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""{app}\scripts\clean-uninstall.ps1"""; Flags: runhidden waituntilterminated; RunOnceId: "DeskLinkCleanServices"

[UninstallDelete]
Type: filesandordirs; Name: "{app}\data"
Type: filesandordirs; Name: "{app}\scripts"
Type: files; Name: "{app}\Uninstall DeskLink.lnk"
Type: dirifempty; Name: "{app}"

[Code]
function InitializeSetup(): Boolean;
var
  ResultCode: Integer;
begin
  // 安装/覆盖升级前先优雅结束正在运行的 DeskLink 进程，避免 DLL 占用报错
  Exec('taskkill.exe', '/F /IM desklink_client.exe', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Exec('taskkill.exe', '/F /IM desklink-host.exe', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Result := True;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  ResultCode: Integer;
begin
  if CurUninstallStep = usUninstall then
  begin
    Exec('taskkill.exe', '/F /IM desklink_client.exe', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
    Exec('taskkill.exe', '/F /IM desklink-host.exe', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  end
  else if CurUninstallStep = usPostUninstall then
  begin
    if MsgBox('是否同时彻底删除本地账号缓存、主题偏好与诊断日志（%APPDATA%\DeskLink）？' + #13#10 + '选择「是」将不留任何配置文件残留。', mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES then
    begin
      Exec('powershell.exe', '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "Remove-Item -Path (Join-Path $env:APPDATA ''DeskLink'') -Recurse -Force -ErrorAction SilentlyContinue; Remove-Item -Path (Join-Path $env:APPDATA ''com.example\desklink_client'') -Recurse -Force -ErrorAction SilentlyContinue"', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
    end;
  end;
end;
