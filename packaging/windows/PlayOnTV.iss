#ifndef AppVersion
  #define AppVersion "1.4.5.2"
#endif

[Setup]
AppId={{7F4B9A2E-8C31-4E5D-9A14-3B2E6F8D1C90}
AppName=PlayOnTV
AppVersion={#AppVersion}
AppPublisher=PlayOnTV
AppPublisherURL=https://github.com/nightranger73/PlayOnTV
DefaultDirName={autopf}\PlayOnTV
DefaultGroupName=PlayOnTV
OutputDir=..\..\out
OutputBaseFilename=PlayOnTV-Setup-{#AppVersion}-win64
#if FileExists("staging\PlayOnTV.ico")
SetupIconFile=staging\PlayOnTV.ico
#endif
#if FileExists("staging\LICENSE.txt")
LicenseFile=staging\LICENSE.txt
#endif
UninstallDisplayIcon={app}\PlayOnTV.exe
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
english.AutoStartTask=Start PlayOnTV automatically when Windows starts
italian.AutoStartTask=Avvia PlayOnTV automaticamente all'avvio di Windows
french.AutoStartTask=Lancer PlayOnTV automatiquement au démarrage de Windows
german.AutoStartTask=PlayOnTV automatisch mit Windows starten
spanish.AutoStartTask=Iniciar PlayOnTV automáticamente al arrancar Windows
portuguese.AutoStartTask=Iniciar o PlayOnTV automaticamente ao arrancar o Windows

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"
Name: "autostart"; Description: "{cm:AutoStartTask}"; GroupDescription: "{cm:AdditionalOptions}"; Flags: unchecked

[Files]
Source: "staging\PlayOnTV.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "staging\PlayOnTV.ico"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "staging\assets\*"; DestDir: "{app}\assets"; Flags: ignoreversion recursesubdirs createallsubdirs skipifsourcedoesntexist
Source: "staging\locales\*"; DestDir: "{app}\locales"; Flags: ignoreversion recursesubdirs createallsubdirs skipifsourcedoesntexist
Source: "staging\launcher_config.json"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "staging\GAMEPAD_MOUSE_CHEATSHEET.md"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "staging\README.md"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "staging\LICENSE.txt"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "staging\*.dll"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "staging\mpv\*"; DestDir: "{app}\mpv"; Flags: ignoreversion recursesubdirs createallsubdirs skipifsourcedoesntexist

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "PlayOnTV"; ValueData: """{app}\PlayOnTV.exe"" --autostart"; Flags: uninsdeletevalue; Tasks: autostart

[Icons]
Name: "{group}\PlayOnTV"; Filename: "{app}\PlayOnTV.exe"; IconFilename: "{app}\PlayOnTV.exe"
Name: "{autodesktop}\PlayOnTV"; Filename: "{app}\PlayOnTV.exe"; IconFilename: "{app}\PlayOnTV.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\PlayOnTV.exe"; Description: "{cm:LaunchProgram,PlayOnTV}"; Flags: nowait postinstall skipifsilent
Filename: "{app}\PlayOnTV.exe"; Flags: nowait postinstall skipifnotsilent