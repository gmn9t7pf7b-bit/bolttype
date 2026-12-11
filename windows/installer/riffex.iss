; Riffex – Windows-Installer (Inno Setup 6). Installiert pro Benutzer, ohne Administratorrechte.
; Bauen: iscc /DAppVersion=1.1.0 /DPublishDir=..\publish installer\riffex.iss

#ifndef AppVersion
  #define AppVersion "1.2.0"
#endif
#ifndef PublishDir
  #define PublishDir "..\publish"
#endif

[Setup]
AppId={{8F3C6B52-6A0E-4C55-9E1B-5A4F2D1C7E01}
AppName=Riffex
AppVersion={#AppVersion}
AppVerName=Riffex {#AppVersion}
VersionInfoProductName=Riffex
VersionInfoVersion={#AppVersion}
AppPublisher=Riffex
DefaultDirName={localappdata}\Programs\Riffex
DisableDirPage=auto
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=..\dist
OutputBaseFilename=Riffex-{#AppVersion}-Windows-Setup
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
SetupIconFile=..\assets\Riffex.ico
UninstallDisplayIcon={app}\Riffex.exe
UninstallDisplayName=Riffex
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
CloseApplications=force
RestartApplications=no
ShowLanguageDialog=auto

[Languages]
Name: "de"; MessagesFile: "compiler:Languages\German.isl"
Name: "en"; MessagesFile: "compiler:Default.isl"

[CustomMessages]
de.Autostart=Riffex beim Anmelden starten
en.Autostart=Start Riffex when I sign in
de.Desktop=Verknüpfung auf dem Desktop
en.Desktop=Desktop shortcut
de.ClaudeMcp=In Claude Code als MCP-Server eintragen (falls Claude Code installiert ist)
en.ClaudeMcp=Register with Claude Code as MCP server (if Claude Code is installed)
de.Launch=Riffex jetzt starten
en.Launch=Start Riffex now
de.RemoveData=Auch deine API-Keys und Einstellungen von diesem PC löschen?
en.RemoveData=Also remove your API keys and settings from this PC?

[Tasks]
Name: "autostart"; Description: "{cm:Autostart}"
Name: "desktopicon"; Description: "{cm:Desktop}"; Flags: unchecked
Name: "claudemcp"; Description: "{cm:ClaudeMcp}"; Flags: unchecked

[Files]
Source: "{#PublishDir}\Riffex.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#PublishDir}\riffex-mcp.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\LICENSE"; DestDir: "{app}"; DestName: "LICENSE.txt"; Flags: ignoreversion

[Icons]
Name: "{userprograms}\Riffex"; Filename: "{app}\Riffex.exe"
Name: "{userdesktop}\Riffex"; Filename: "{app}\Riffex.exe"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "Riffex"; \
  ValueData: """{app}\Riffex.exe"" --background"; Tasks: autostart; Flags: uninsdeletevalue

[Run]
; Claude Code is an npm command (claude.cmd) – needs cmd.exe. Fails silently if Claude Code isn't installed.
Filename: "{cmd}"; Parameters: "/d /c claude mcp add --scope user riffex -- ""{app}\riffex-mcp.exe"""; \
  Flags: runhidden waituntilterminated; Tasks: claudemcp
Filename: "{app}\Riffex.exe"; Description: "{cm:Launch}"; Flags: nowait postinstall skipifsilent
; In-app update (silent, /UPDATE=1): start the new version right away.
Filename: "{app}\Riffex.exe"; Parameters: "--background"; Flags: nowait; Check: IsAppUpdate

[UninstallRun]
Filename: "{sys}\taskkill.exe"; Parameters: "/IM Riffex.exe /F"; Flags: runhidden; RunOnceId: "StopRiffex"

[UninstallDelete]
Type: files; Name: "{app}\*.exe"

[Code]
function IsAppUpdate: Boolean;
begin
  Result := ExpandConstant('{param:UPDATE|0}') = '1';
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Code: Integer;
begin
  if CurUninstallStep = usUninstall then
  begin
    if UninstallSilent or (MsgBox(CustomMessage('RemoveData'), mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES) then
    begin
      if not UninstallSilent then
        Exec(ExpandConstant('{app}\Riffex.exe'), '--remove-user-data', '', SW_HIDE, ewWaitUntilTerminated, Code);
    end;
  end;
end;
