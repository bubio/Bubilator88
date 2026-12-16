; Bubilator88 Windows installer (Inno Setup 6.7+ / 7.x)
;
; Proposed location in the repository: windows\installer\Bubilator88.iss
;
; This wraps the exact publish folder that scripts\build-windows-package.ps1
; already smoke-tests (NativeAOT shell + Swift runtime DLLs + self-contained
; Windows App SDK + ONNX models). It does not change the payload layout:
; every DLL stays next to Bubilator88.exe, exactly as in the ZIP.
;
; Build (from the repository root, after build-windows-package.ps1):
;   iscc /DAppVersion=1.4.0 /DVersionInfoVersion=1.4.0.0 ^
;        /DSourceDir=dist\publish-win-x64 /DOutputDir=dist ^
;        windows\installer\Bubilator88.iss
;
; Design decisions in this draft:
;   * Per-user install only (no admin prompt, no all-users mode).
;     Installs to %LOCALAPPDATA%\Programs\Bubilator88.
;   * User data is NOT touched: settings, ROMs, downloaded models and
;     saves live in %LOCALAPPDATA%\Bubilator88 and survive uninstall.
;   * File associations are opt-in via a task, and only register
;     OpenWithProgids (the app becomes a candidate handler; it does not
;     steal an existing default). .m3u/.m3u8 are included the same way,
;     since they are generic playlist extensions.
;   * The ZIP remains the portable distribution; this is an additional
;     artifact, not a replacement.

#ifndef AppVersion
  #define AppVersion "0.0.0-dev"
#endif
#ifndef VersionInfoVersion
  ; Must be numeric x.y.z.w; pass the tag version with a trailing .0.
  #define VersionInfoVersion "0.0.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\..\dist\publish-win-x64"
#endif
#ifndef OutputDir
  #define OutputDir "..\..\dist"
#endif
#ifndef LicenseFile
  #define LicenseFile "..\..\LICENSE"
#endif

#define MyAppName "Bubilator88"
#define MyAppExeName "Bubilator88.exe"
#define MyAppPublisher "bubio"
#define MyAppURL "https://github.com/bubio/Bubilator88"

[Setup]
; AppId identifies the installed program for upgrades/uninstall.
; NEVER change this GUID once an installer has shipped.
AppId={{ADDF416E-6061-4505-A3CB-96106F9E6515}
AppName={#MyAppName}
AppVersion={#AppVersion}
AppVerName={#MyAppName} {#AppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppURL}/issues
AppUpdatesURL={#MyAppURL}/releases
VersionInfoVersion={#VersionInfoVersion}
VersionInfoProductName={#MyAppName}
VersionInfoCompany={#MyAppPublisher}

; Per-user only: no UAC prompt on install or upgrade.
PrivilegesRequired=lowest
DefaultDirName={localappdata}\Programs\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
UninstallDisplayIcon={app}\{#MyAppExeName}
UninstallDisplayName={#MyAppName}

; x64 payload. x64compatible also allows Windows 11 on Arm (x64 emulation);
; drop to plain x64 if Arm emulation turns out to be a support burden.
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Matches TargetPlatformMinVersion in Bubilator88.Windows.csproj.
MinVersion=10.0.17763

LicenseFile={#LicenseFile}
SetupIconFile={#SourceDir}\Assets\AppIcon.ico
OutputDir={#OutputDir}
OutputBaseFilename=Bubilator88-Windows-x64-{#AppVersion}-Setup
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
ChangesAssociations=yes

; Upgrading while the app is running: ask Restart Manager to close it.
; The app is single-instance, so a second copy is never the problem.
CloseApplications=yes
CloseApplicationsFilter={#MyAppExeName}
RestartApplications=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "japanese"; MessagesFile: "compiler:Languages\Japanese.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked
Name: "fileassoc"; Description: "Associate .d88 / .d77 disk images and .m3u playlists with Bubilator88"; GroupDescription: "File associations:"

[Files]
; The whole publish folder, layout unchanged. ignoreversion because the
; payload is versioned as a unit (DLLs do not carry meaningful versions).
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; WorkingDir: "{app}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; WorkingDir: "{app}"; Tasks: desktopicon

[Registry]
; --- File associations (opt-in task) -------------------------------------
; HKA resolves to HKCU in this per-user install. OpenWithProgids only:
; Bubilator88 becomes a candidate in "Open with" and the default only when
; nothing else claims the extension. Existing defaults are left alone.
; The ProgID keys themselves are removed on uninstall (uninsdeletekey);
; the OpenWithProgids values are removed with uninsdeletevalue.

; .d88
Root: HKA; Subkey: "Software\Classes\.d88\OpenWithProgids"; ValueType: string; ValueName: "Bubilator88.DiskImage"; ValueData: ""; Flags: uninsdeletevalue; Tasks: fileassoc
; .d77
Root: HKA; Subkey: "Software\Classes\.d77\OpenWithProgids"; ValueType: string; ValueName: "Bubilator88.DiskImage"; ValueData: ""; Flags: uninsdeletevalue; Tasks: fileassoc
; .m3u / .m3u8 (generic playlist extensions: candidate only, never default-stealing)
Root: HKA; Subkey: "Software\Classes\.m3u\OpenWithProgids"; ValueType: string; ValueName: "Bubilator88.Playlist"; ValueData: ""; Flags: uninsdeletevalue; Tasks: fileassoc
Root: HKA; Subkey: "Software\Classes\.m3u8\OpenWithProgids"; ValueType: string; ValueName: "Bubilator88.Playlist"; ValueData: ""; Flags: uninsdeletevalue; Tasks: fileassoc

; ProgID: disk image
Root: HKA; Subkey: "Software\Classes\Bubilator88.DiskImage"; ValueType: string; ValueName: ""; ValueData: "PC-8801 disk image"; Flags: uninsdeletekey; Tasks: fileassoc
Root: HKA; Subkey: "Software\Classes\Bubilator88.DiskImage\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\{#MyAppExeName},0"; Tasks: fileassoc
Root: HKA; Subkey: "Software\Classes\Bubilator88.DiskImage\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#MyAppExeName}"" ""%1"""; Tasks: fileassoc

; ProgID: playlist
Root: HKA; Subkey: "Software\Classes\Bubilator88.Playlist"; ValueType: string; ValueName: ""; ValueData: "PC-8801 disk playlist"; Flags: uninsdeletekey; Tasks: fileassoc
Root: HKA; Subkey: "Software\Classes\Bubilator88.Playlist\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\{#MyAppExeName},0"; Tasks: fileassoc
Root: HKA; Subkey: "Software\Classes\Bubilator88.Playlist\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#MyAppExeName}"" ""%1"""; Tasks: fileassoc

; SupportedTypes so Explorer's "Open with" lists the app even before the
; association task has ever run on this machine.
Root: HKA; Subkey: "Software\Classes\Applications\{#MyAppExeName}\SupportedTypes"; ValueType: string; ValueName: ".d88"; ValueData: ""; Flags: uninsdeletevalue; Tasks: fileassoc
Root: HKA; Subkey: "Software\Classes\Applications\{#MyAppExeName}\SupportedTypes"; ValueType: string; ValueName: ".d77"; ValueData: ""; Flags: uninsdeletevalue; Tasks: fileassoc
Root: HKA; Subkey: "Software\Classes\Applications\{#MyAppExeName}\SupportedTypes"; ValueType: string; ValueName: ".m3u"; ValueData: ""; Flags: uninsdeletevalue; Tasks: fileassoc
Root: HKA; Subkey: "Software\Classes\Applications\{#MyAppExeName}\SupportedTypes"; ValueType: string; ValueName: ".m3u8"; ValueData: ""; Flags: uninsdeletevalue; Tasks: fileassoc

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#MyAppName}}"; Flags: nowait postinstall skipifsilent unchecked

; Deliberately no [UninstallDelete] for %LOCALAPPDATA%\Bubilator88:
; settings.json, ROMs, downloaded AI models and save data must survive
; uninstall and reinstall.
