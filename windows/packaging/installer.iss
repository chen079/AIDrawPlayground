; Inno Setup 6 Script for AI Draw Playground (Windows x64)
; Invoked in CI with:
;   iscc /DAppVersion=1.6.0 /DSourceDir=... /DOutputDir=... /DOutputBaseFilename=... windows\packaging\installer.iss

#ifndef AppVersion
  #define AppVersion "1.8.2"
#endif
#ifndef SourceDir
  #define SourceDir "..\..\build\windows\x64\runner\Release"
#endif
#ifndef OutputDir
  #define OutputDir "..\..\release-dist-windows"
#endif
#ifndef OutputBaseFilename
  #define OutputBaseFilename "ai-draw-playground-windows-x64-setup"
#endif

[Setup]
AppId={{B9D9F6F8-3C1A-4B92-8C7B-58F0E95F8901}
AppName=AI Draw Playground
AppVersion={#AppVersion}
AppPublisher=chen079
AppPublisherURL=https://github.com/chen079/AIDrawPlayground
AppSupportURL=https://github.com/chen079/AIDrawPlayground/issues
AppUpdatesURL=https://github.com/chen079/AIDrawPlayground/releases
DefaultDirName={autopf}\AI Draw Playground
DefaultGroupName=AI Draw Playground
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir={#OutputDir}
OutputBaseFilename={#OutputBaseFilename}
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\ai_draw_playground.exe
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\AI Draw Playground"; Filename: "{app}\ai_draw_playground.exe"
Name: "{autodesktop}\AI Draw Playground"; Filename: "{app}\ai_draw_playground.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\ai_draw_playground.exe"; Description: "{cm:LaunchProgram,AI Draw Playground}"; Flags: nowait postinstall skipifsilent
