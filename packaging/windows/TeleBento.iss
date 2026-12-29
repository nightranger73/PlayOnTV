#ifndef AppVersion
  #define AppVersion "1.6.5"
#endif

[Setup]
AppId={{A8C4E2B1-5F93-4D7A-B126-9E04C8A3F512}
AppName=TeleBento
AppVersion={#AppVersion}
AppPublisher=TeleBento
AppPublisherURL=https://github.com/nightranger73/TeleBento
DefaultDirName={autopf}\TeleBento
DefaultGroupName=TeleBento
OutputDir=..\..\out
OutputBaseFilename=TeleBento-Setup-{#AppVersion}-win64
#if FileExists("staging\TeleBento.ico")
SetupIconFile=staging\TeleBento.ico
#endif
#if FileExists("staging\LICENSE.txt")
LicenseFile=staging\LICENSE.txt
#endif
UninstallDisplayIcon={app}\TeleBento.exe
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
Compression=lzma2
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
CloseApplications=yes
RestartApplications=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "italian"; MessagesFile: "compiler:Languages\Italian.isl"
Name: "french"; MessagesFile: "compiler:Languages\French.isl"
Name: "german"; MessagesFile: "compiler:Languages\German.isl"
Name: "spanish"; MessagesFile: "compiler:Languages\Spanish.isl"
Name: "portuguese"; MessagesFile: "compiler:Languages\Portuguese.isl"

[CustomMessages]
english.AdditionalOptions=Additional options:
italian.AdditionalOptions=Opzioni aggiuntive:
french.AdditionalOptions=Options supplémentaires :
german.AdditionalOptions=Zusätzliche Optionen:
spanish.AdditionalOptions=Opciones adicionales:
portuguese.AdditionalOptions=Opções adicionais:
english.AutoStartTask=Start TeleBento automatically when Windows starts
italian.AutoStartTask=Avvia TeleBento automaticamente all'avvio di Windows
french.AutoStartTask=Lancer TeleBento automatiquement au démarrage de Windows
german.AutoStartTask=TeleBento automatisch mit Windows starten
spanish.AutoStartTask=Iniciar TeleBento automáticamente al arrancar Windows
portuguese.AutoStartTask=Iniciar o TeleBento automaticamente ao arrancar o Windows
english.UninstallOldPlayOnTV=A previous installation of PlayOnTV was detected on this computer.%n%nTeleBento is the new name of PlayOnTV. Do you want to uninstall PlayOnTV before installing TeleBento?
italian.UninstallOldPlayOnTV=È stata rilevata una precedente installazione di PlayOnTV su questo computer.%n%nTeleBento è il nuovo nome di PlayOnTV. Vuoi disinstallare PlayOnTV prima di installare TeleBento?
french.UninstallOldPlayOnTV=Une installation précédente de PlayOnTV a été détectée sur cet ordinateur.%n%nTeleBento est le nouveau nom de PlayOnTV. Voulez-vous désinstaller PlayOnTV avant d'installer TeleBento ?
german.UninstallOldPlayOnTV=Eine frühere Installation von PlayOnTV wurde auf diesem Computer erkannt.%n%nTeleBento ist der neue Name von PlayOnTV. Möchten Sie PlayOnTV deinstallieren, bevor TeleBento installiert wird?
spanish.UninstallOldPlayOnTV=Se ha detectado una instalación anterior de PlayOnTV en este equipo.%n%nTeleBento es el nuevo nombre de PlayOnTV. ¿Desea desinstalar PlayOnTV antes de instalar TeleBento?
portuguese.UninstallOldPlayOnTV=Foi detetada uma instalação anterior do PlayOnTV neste computador.%n%nTeleBento é o novo nome do PlayOnTV. Pretende desinstalar o PlayOnTV antes de instalar o TeleBento?

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"
Name: "autostart"; Description: "{cm:AutoStartTask}"; GroupDescription: "{cm:AdditionalOptions}"; Flags: unchecked

[Files]
Source: "staging\TeleBento.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "staging\TeleBento.ico"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "staging\assets\*"; DestDir: "{app}\assets"; Flags: ignoreversion recursesubdirs createallsubdirs skipifsourcedoesntexist
Source: "staging\locales\*"; DestDir: "{app}\locales"; Flags: ignoreversion recursesubdirs createallsubdirs skipifsourcedoesntexist
Source: "staging\launcher_config.json"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "staging\GAMEPAD_MOUSE_CHEATSHEET.md"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "staging\README.md"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "staging\LICENSE.txt"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "staging\*.dll"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "staging\mpv\*"; DestDir: "{app}\mpv"; Flags: ignoreversion recursesubdirs createallsubdirs skipifsourcedoesntexist

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "TeleBento"; ValueData: """{app}\TeleBento.exe"" --autostart"; Flags: uninsdeletevalue; Tasks: autostart

[Icons]
Name: "{group}\TeleBento"; Filename: "{app}\TeleBento.exe"; IconFilename: "{app}\TeleBento.exe"
Name: "{autodesktop}\TeleBento"; Filename: "{app}\TeleBento.exe"; IconFilename: "{app}\TeleBento.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\TeleBento.exe"; Description: "{cm:LaunchProgram,TeleBento}"; Flags: nowait postinstall skipifsilent
Filename: "{app}\TeleBento.exe"; Flags: nowait postinstall skipifnotsilent

[Code]
const
  OLD_PLAYONTV_UNINST_KEY = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{7F4B9A2E-8C31-4E5D-9A14-3B2E6F8D1C90}_is1';

function GetOldPlayOnTVUninstallString(): String;
begin
  Result := '';
  if RegQueryStringValue(HKCU, OLD_PLAYONTV_UNINST_KEY, 'UninstallString', Result) and (Result <> '') then
    Exit;
  if RegQueryStringValue(HKLM, OLD_PLAYONTV_UNINST_KEY, 'UninstallString', Result) and (Result <> '') then
    Exit;
  if RegQueryStringValue(HKCU32, OLD_PLAYONTV_UNINST_KEY, 'UninstallString', Result) and (Result <> '') then
    Exit;
  if RegQueryStringValue(HKLM32, OLD_PLAYONTV_UNINST_KEY, 'UninstallString', Result) and (Result <> '') then
    Exit;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  UninstStr: String;
  ResultCode: Integer;
begin
  Result := '';
  UninstStr := GetOldPlayOnTVUninstallString();
  if UninstStr <> '' then
  begin
    if WizardSilent or
       (MsgBox(CustomMessage('UninstallOldPlayOnTV'), mbConfirmation, MB_YESNO) = IDYES) then
    begin
      ShellExec('', RemoveQuotes(UninstStr), '/SILENT /NORESTART /SUPPRESSMSGBOXES', '',
                SW_SHOWNORMAL, ewWaitUntilTerminated, ResultCode);
      RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'PlayOnTV');
    end;
  end;
end;