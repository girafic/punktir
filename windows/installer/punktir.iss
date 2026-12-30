; The installer for Windows, made with Inno Setup 6.3 or later:
;
;   iscc /DVersion=0.53.0 /DSource=<folder with punktir.exe> /O<target> punktir.iss
;
; It installs for the one who runs it and does not need an administrator. Those
; who want it for everyone start it with /ALLUSERS. Settings and logins stay when
; the app is removed.
;
; The app starts it too, for an update, see windows_updater.dart:
;
;   setup.exe /VERYSILENT /SUPPRESSMSGBOXES /UPDATE=<punktir.exe> [/OPEN=yes]
;
; It waits then until the app has closed, and opens it again if that is wanted.

#ifndef Version
  #error Which version? /DVersion=0.53.0
#endif
#ifndef Source
  #error Which folder has the finished app? /DSource=...
#endif

[Setup]
; Never change it, Windows recognizes the app by it.
AppId={{8D9B4C1E-52F6-4B0B-9C5D-3E1F7A60D2A4}
AppName=Punktir
AppVersion={#Version}
AppVerName=Punktir {#Version}
VersionInfoVersion={#Version}
AppPublisher=girafic
AppPublisherURL=https://github.com/girafic/punktir
AppSupportURL=https://github.com/girafic/punktir/issues
AppUpdatesURL=https://github.com/girafic/punktir/releases
OutputBaseFilename=punktir-{#Version}-windows-x64-setup
DefaultDirName={autopf}\Punktir
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=commandline
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
; Set by the app while it runs, see handover.cpp. The installer then asks to
; close it, and the app can ask about unsaved changes itself.
AppMutex=de.girafic.punktir
CloseApplications=no
ChangesAssociations=yes
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\punktir.exe
UninstallDisplayName=Punktir
WizardStyle=modern
WizardImageFile=side-100.bmp,side-150.bmp,side-200.bmp
WizardSmallImageFile=corner-100.bmp,corner-150.bmp,corner-200.bmp
Compression=lzma2/max
SolidCompression=yes
ShowLanguageDialog=auto
SetupLogging=yes

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "ca"; MessagesFile: "compiler:Languages\Catalan.isl"
Name: "cs"; MessagesFile: "compiler:Languages\Czech.isl"
Name: "da"; MessagesFile: "compiler:Languages\Danish.isl"
Name: "de"; MessagesFile: "compiler:Languages\German.isl"
Name: "es"; MessagesFile: "compiler:Languages\Spanish.isl"
Name: "fi"; MessagesFile: "compiler:Languages\Finnish.isl"
Name: "fr"; MessagesFile: "compiler:Languages\French.isl"
Name: "he"; MessagesFile: "compiler:Languages\Hebrew.isl"
Name: "it"; MessagesFile: "compiler:Languages\Italian.isl"
Name: "ja"; MessagesFile: "compiler:Languages\Japanese.isl"
Name: "nb"; MessagesFile: "compiler:Languages\Norwegian.isl"
Name: "nl"; MessagesFile: "compiler:Languages\Dutch.isl"
Name: "pl"; MessagesFile: "compiler:Languages\Polish.isl"
Name: "pt"; MessagesFile: "compiler:Languages\Portuguese.isl"
Name: "ptbr"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"
Name: "tr"; MessagesFile: "compiler:Languages\Turkish.isl"
Name: "uk"; MessagesFile: "compiler:Languages\Ukrainian.isl"

[Tasks]
Name: "files"; Description: "{cm:AssocFileExtension,Punktir,.penpot}"
Name: "desktop"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[InstallDelete]
; What an older version had and this one does not.
Type: filesandordirs; Name: "{app}\data"
Type: files; Name: "{app}\*.dll"

[Files]
Source: "{#Source}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Punktir"; Filename: "{app}\punktir.exe"
Name: "{autodesktop}\Punktir"; Filename: "{app}\punktir.exe"; Tasks: desktop

[Registry]
; What a Penpot file is and how it opens.
Root: HKA; Subkey: "Software\Classes\Punktir.penpot"; ValueType: string; ValueData: "Penpot"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\Punktir.penpot\DefaultIcon"; ValueType: string; ValueData: "{app}\punktir.exe,0"
Root: HKA; Subkey: "Software\Classes\Punktir.penpot\shell\open\command"; ValueType: string; ValueData: """{app}\punktir.exe"" ""%1"""
; In the menu “Open with”, always.
Root: HKA; Subkey: "Software\Classes\.penpot\OpenWithProgids"; ValueType: string; ValueName: "Punktir.penpot"; ValueData: ""; Flags: uninsdeletevalue uninsdeletekeyifempty
Root: HKA; Subkey: "Software\Classes\Applications\punktir.exe\SupportedTypes"; ValueType: string; ValueName: ".penpot"; ValueData: ""; Flags: uninsdeletekey
; With a double click, if wanted. [Code] takes it back.
Root: HKA; Subkey: "Software\Classes\.penpot"; ValueType: string; ValueData: "Punktir.penpot"; Tasks: files
; In the settings of Windows, under the default apps.
Root: HKA; Subkey: "Software\Punktir\Capabilities"; ValueType: string; ValueName: "ApplicationName"; ValueData: "Punktir"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Punktir\Capabilities"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "Punktir"
Root: HKA; Subkey: "Software\Punktir\Capabilities\FileAssociations"; ValueType: string; ValueName: ".penpot"; ValueData: "Punktir.penpot"
Root: HKA; Subkey: "Software\Punktir"; Flags: uninsdeletekeyifempty
Root: HKA; Subkey: "Software\RegisteredApplications"; ValueType: string; ValueName: "Punktir"; ValueData: "Software\Punktir\Capabilities"; Flags: uninsdeletevalue

[Run]
Filename: "{app}\punktir.exe"; Description: "{cm:LaunchProgram,Punktir}"; Flags: nowait postinstall skipifsilent

[Code]
const
  { As long as it is there, the app does not start, see updates.cpp. }
  UpdateMutex = 'de.girafic.punktir.update';

{ The program that has started the update, empty without one. }
function UpdatedApp(): String;
begin
  Result := ExpandConstant('{param:UPDATE}');
end;

{ The app leaves this file when someone has tried to open it meanwhile. }
function WishFile(): String;
begin
  Result := AddBackslash(GetTempDir()) + 'de.girafic.punktir.open';
end;

function InitializeSetup(): Boolean;
var
  Tries: Integer;
begin
  Result := True;
  if UpdatedApp() = '' then Exit;
  { Longer than any window takes to close. After that, Setup itself notices that
    the app is running, and gives up. }
  Tries := 0;
  while CheckForMutexes('de.girafic.punktir') and (Tries < 300) do begin
    Sleep(100);
    Tries := Tries + 1;
  end;
  DeleteFile(WishFile());
  CreateMutex(UpdateMutex);
end;

{ Also if something went wrong. Then the old one is still there. }
procedure DeinitializeSetup();
var
  Code: Integer;
begin
  if (UpdatedApp() = '') or CheckForMutexes('de.girafic.punktir') then Exit;
  if FileExists(WishFile()) or (ExpandConstant('{param:OPEN|no}') = 'yes') then
    ExecAsOriginalUser(UpdatedApp(), '--updated', '', SW_SHOWNORMAL, ewNoWait, Code);
  DeleteFile(WishFile());
end;

{ Only takes the double click back if no other app has got it since. }
procedure CurUninstallStepChanged(Step: TUninstallStep);
var
  Owner: String;
begin
  if Step <> usUninstall then Exit;
  if RegQueryStringValue(HKA, 'Software\Classes\.penpot', '', Owner) and
     (Owner = 'Punktir.penpot') then
    RegDeleteValue(HKA, 'Software\Classes\.penpot', '');
end;

procedure DeinitializeUninstall();
begin
  RegDeleteKeyIfEmpty(HKA, 'Software\Classes\.penpot');
end;
