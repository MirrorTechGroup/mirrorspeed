; MirrorSpeed VPN — Inno Setup 安装包脚本
; 构建: ISCC mirrorspeed.iss（需先 flutter build windows --release）
; 产物: client\build\MirrorSpeed-Setup-<ver>.exe

#define MyAppName      "MirrorSpeed VPN"
#define MyAppVersion   "3.1.2"
#define MyAppPublisher "MirrorSpeed"
#define MyAppExeName   "mirrorspeed_vpn.exe"
#define MyAppURL       "https://mirrorspeed.com"

[Setup]
AppId={{7E4A9C21-5B38-4E6F-9D2A-M1RR0R5P33D0}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
DefaultDirName={autopf}\MirrorSpeed
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
OutputDir=..\build
OutputBaseFilename=MirrorSpeed-Setup-{#MyAppVersion}
Compression=lzma2/ultra64
SolidCompression=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
CloseApplications=force
RestartApplications=no
MinVersion=10.0
; exe 清单要求管理员（AWG/sing-box TUN），安装完直接以调用者身份启动
[Languages]
Name: "english";      MessagesFile: "compiler:Default.isl"
Name: "chinesesimp";  MessagesFile: "compiler:Languages\ChineseSimplified.isl"
Name: "russian";      MessagesFile: "compiler:Languages\Russian.isl"
Name: "spanish";      MessagesFile: "compiler:Languages\Spanish.isl"
Name: "french";       MessagesFile: "compiler:Languages\French.isl"
Name: "farsi";        MessagesFile: "compiler:Languages\Farsi.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; \
  Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#MyAppName}";        Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}";  Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Registry]
; mirrorspeed:// 协议（OAuth 回跳）。应用启动时也会自注册，安装期写入更稳。
Root: HKCR; Subkey: "mirrorspeed"; ValueType: string; ValueName: ""; ValueData: "URL:MirrorSpeed Protocol"; Flags: uninsdeletekey
Root: HKCR; Subkey: "mirrorspeed"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCR; Subkey: "mirrorspeed\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\{#MyAppExeName},0"
Root: HKCR; Subkey: "mirrorspeed\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#MyAppExeName}"" ""%1"""

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#MyAppName}}"; \
  Flags: nowait postinstall skipifsilent runasoriginaluser
