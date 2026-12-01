unit uSystemPower;

{$mode objfpc}{$H+}

interface

uses
  {$IFDEF WINDOWS}
  Windows, Registry,
  {$ENDIF}
  Classes, SysUtils, Process, FileUtil, Clipbrd,
  uTypes;

type
  TPowerAction = (paCloseApp, paReboot, paShutdown);

function LaunchAntiMicroXByProfile(const RequestedProfile: string): Integer;

function LaunchItemAndWaitGuard(
  Item: TLauncherItem;
  const DefaultBrowser: string;
  out AntiMicroXPid: Integer
): TProcess;

procedure TerminateExternalProcessTree(
  Proc: TProcess;
  const RawCommandLine: string;
  AntiMicroXPid: Integer
);

procedure StopAntiMicroXIfRunning(Pid: Integer);
function IsExternalProcessAlive(Pid: Integer): Boolean;
function IsCommandExecutableRunning(const RawCommandLine: string): Boolean;
procedure YieldLauncherWindowToBackground(aWinHandle: PtrUInt);
procedure RestoreLauncherWindowToForeground(aWinHandle: PtrUInt; aLeft, aTop, aWidth, aHeight: Integer);
procedure FocusLaunchedProcessWindow(aPid: Integer; aMaxWaitMs: Integer = 2500);
function CaptureActiveExternalWindowHandle(aLauncherHandle: PtrUInt): PtrUInt;
function IsExternalWindowHandleAlive(aWnd: PtrUInt): Boolean;
function IsLauncherWindowMinimized(aWinHandle: PtrUInt): Boolean;
function IsLauncherWindowForeground(aWinHandle: PtrUInt): Boolean;
procedure CloseExternalWindowHandle(aWnd: PtrUInt);
function CaptureExternalForegroundWindow: string;
procedure RestoreExternalForegroundWindow(const WinRef: string);
function SendTextToExternalWindow(const WinRef, TextToSend: string; SendEnter: Boolean): Boolean;
function IsAutostartEnabled: Boolean;
function SetAutostartEnabled(aEnable: Boolean): Boolean;
function ExecuteSystemPower(aAction: TPowerAction): Boolean;

implementation

const
  DEFAULT_PWA_ANTIMICROX_PROFILE = 'assets/antimicrox_pwa.gamecontroller.amgp';

function SplitCmdLineTokens(const RawCmd: string; OutParams: TStrings): string;
var
  I, Len: Integer;
  Ch, QuoteCh: Char;
  Tok: string;
  FirstDone: Boolean;

  procedure CommitTok;
  begin
    if Tok = '' then Exit;
    if not FirstDone then
    begin
      Result := Tok;
      FirstDone := True;
    end
    else if Assigned(OutParams) then
      OutParams.Add(Tok);
    Tok := '';
  end;

begin
  Result := '';
  FirstDone := False;
  Tok := '';
  QuoteCh := #0;
  Len := Length(RawCmd);
  for I := 1 to Len do
  begin
    Ch := RawCmd[I];
    if QuoteCh <> #0 then
    begin
      if Ch = QuoteCh then QuoteCh := #0
      else Tok := Tok + Ch;
    end
    else if (Ch = '"') or (Ch = '''') then
      QuoteCh := Ch
    else if (Ch = ' ') or (Ch = #9) then
      CommitTok
    else
      Tok := Tok + Ch;
  end;
  CommitTok;
end;

function PrepareRuntimeAntiMicroXProfile(const SrcProfile: string): string;
var
  SL: TStringList;
  RuntimeFile, ExePathEscaped: string;
begin
  Result := SrcProfile;
  SL := TStringList.Create;
  try
    try
      SL.LoadFromFile(SrcProfile);
      if Pos('__LAUNCHER_EXE__', SL.Text) > 0 then
      begin
        ExePathEscaped := StringReplace(ParamStr(0), '&', '&amp;', [rfReplaceAll]);
        ExePathEscaped := StringReplace(ExePathEscaped, '<', '&lt;', [rfReplaceAll]);
        ExePathEscaped := StringReplace(ExePathEscaped, '>', '&gt;', [rfReplaceAll]);
        SL.Text := StringReplace(SL.Text, '__LAUNCHER_EXE__', ExePathEscaped, [rfReplaceAll]);
        RuntimeFile := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'tvl_antimicrox_pwa.amgp';
        SL.SaveToFile(RuntimeFile);
        Result := RuntimeFile;
      end;
    except
      Result := SrcProfile;
    end;
  finally
    SL.Free;
  end;
end;

{$IFDEF WINDOWS}
{$PUSH}
{$PACKRECORDS C}
type
  TWinShellExecuteInfoW = record
    cbSize: DWORD;
    fMask: ULONG;
    hwnd: Windows.HWND;
    lpVerb: PWideChar;
    lpFile: PWideChar;
    lpParameters: PWideChar;
    lpDirectory: PWideChar;
    nShow: LongInt;
    hInstApp: THandle;
    lpIDList: Pointer;
    lpClass: PWideChar;
    hkeyClass: Windows.HKEY;
    dwHotKey: DWORD;
    hIconOrMonitor: THandle;
    hProcess: THandle;
  end;
{$POP}

const
  WIN_SEE_MASK_NOCLOSEPROCESS = $00000040;
  WIN_SEE_MASK_FLAG_NO_UI     = $00000400;
  WIN_ASFW_ANY                = DWORD($FFFFFFFF);
  WIN_PROCESS_QUERY_LIMITED   = $1000;
  WIN_STILL_ACTIVE            = 259;
  WIN_WM_CLOSE                = $0010;

type
  TWinEnumWindowsProc = function(hWnd: Windows.HWND; lParam: LPARAM): BOOL; stdcall;
  TEnumProcWinState = record
    TargetPid: DWORD;
    FoundWnd: Windows.HWND;
  end;
  PEnumProcWinState = ^TEnumProcWinState;

function WinCreateProcessW(
  lpApplicationName, lpCommandLine: PWideChar;
  lpProcessAttributes, lpThreadAttributes: Pointer;
  bInheritHandles: BOOL;
  dwCreationFlags: DWORD;
  lpEnvironment: Pointer;
  lpCurrentDirectory: PWideChar;
  lpStartupInfo, lpProcessInformation: Pointer
): BOOL; stdcall; external 'kernel32.dll' name 'CreateProcessW';

function WinShellExecuteExW(var lpExecInfo: TWinShellExecuteInfoW): BOOL; stdcall; external 'shell32.dll' name 'ShellExecuteExW';
function WinGetProcessId(Process: THandle): DWORD; stdcall; external 'kernel32.dll' name 'GetProcessId';
function WinAllowSetForegroundWindow(dwProcessId: DWORD): BOOL; stdcall; external 'user32.dll' name 'AllowSetForegroundWindow';
function WinEnumWindows(lpEnumFunc: TWinEnumWindowsProc; lParam: LPARAM): BOOL; stdcall; external 'user32.dll' name 'EnumWindows';
function WinOpenProcess(dwDesiredAccess: DWORD; bInheritHandle: BOOL; dwProcessId: DWORD): THandle; stdcall; external 'kernel32.dll' name 'OpenProcess';
function WinGetExitCodeProcess(hProcess: THandle; var lpExitCode: DWORD): BOOL; stdcall; external 'kernel32.dll' name 'GetExitCodeProcess';
function WinGetEnvironmentVariableW(lpName, lpBuffer: PWideChar; nSize: DWORD): DWORD; stdcall; external 'kernel32.dll' name 'GetEnvironmentVariableW';
function WinSetEnvironmentVariableW(lpName, lpValue: PWideChar): BOOL; stdcall; external 'kernel32.dll' name 'SetEnvironmentVariableW';
function WinGetClassNameW(hWnd: Windows.HWND; lpClassName: PWideChar; nMaxCount: LongInt): LongInt; stdcall; external 'user32.dll' name 'GetClassNameW';
function WinPostMessageW(hWnd: Windows.HWND; Msg: UINT; wParam: WPARAM; lParam: LPARAM): BOOL; stdcall; external 'user32.dll' name 'PostMessageW';

function EnumProcWindowCallback(hWnd: Windows.HWND; lParam: LPARAM): BOOL; stdcall;
var
  State: PEnumProcWinState;
  Pid: DWORD;
begin
  Result := True;
  State := PEnumProcWinState(PtrUInt(lParam));
  if State = nil then Exit;
  if not IsWindowVisible(hWnd) then Exit;
  if GetWindow(hWnd, GW_OWNER) <> 0 then Exit;
  Pid := 0;
  GetWindowThreadProcessId(hWnd, @Pid);
  if Pid = State^.TargetPid then
  begin
    State^.FoundWnd := hWnd;
    Result := False;
  end;
end;

function LaunchAntiMicroXWindowsWithParams(const AMXExe, RawParams: string; AllowElevatedFallback: Boolean; ForceShellExecute: Boolean = False): Integer;
var
  SI: TStartupInfoW;
  PI: TProcessInformation;
  SEI: TWinShellExecuteInfoW;
  WExe, WCmd, WParams, WDir, WCompatName, WRunAsInvoker: WideString;
  OldCompatBuf: array[0..511] of WideChar;
  OldCompatLen: DWORD;
  HadCompat: Boolean;
  PWorkDir: PWideChar;
  WorkDir: string;
begin
  Result := -1;
  if (AMXExe = '') or (not FileExists(AMXExe)) or DirectoryExists(AMXExe) then Exit;

  WorkDir := ExtractFileDir(AMXExe);
  WExe := UTF8Decode(AMXExe);
  WParams := UTF8Decode(RawParams);
  WCmd := UTF8Decode('"' + AMXExe + '" ' + RawParams);
  UniqueString(WCmd);

  if (WorkDir <> '') and DirectoryExists(WorkDir) then
  begin
    WDir := UTF8Decode(WorkDir);
    PWorkDir := PWideChar(WDir);
  end
  else
  begin
    WDir := '';
    PWorkDir := nil;
  end;

  // 1. Try direct CreateProcessW with __COMPAT_LAYER=RunAsInvoker so AntiMicroX launches at the
  //    same (non-elevated) integrity level as the launcher & browser: no UAC prompt on TV and
  //    taskkill can cleanly close AntiMicroX when exiting the browser.
  if not ForceShellExecute then
  begin
    WCompatName := '__COMPAT_LAYER';
    WRunAsInvoker := 'RunAsInvoker';
    FillChar(OldCompatBuf, SizeOf(OldCompatBuf), 0);
    OldCompatLen := WinGetEnvironmentVariableW(PWideChar(WCompatName), @OldCompatBuf[0], Length(OldCompatBuf));
    HadCompat := (OldCompatLen > 0) and (OldCompatLen < Length(OldCompatBuf));

    WinSetEnvironmentVariableW(PWideChar(WCompatName), PWideChar(WRunAsInvoker));
    try
      FillChar(SI, SizeOf(SI), 0);
      SI.cb := SizeOf(SI);
      SI.dwFlags := STARTF_USESHOWWINDOW;
      SI.wShowWindow := SW_HIDE;
      FillChar(PI, SizeOf(PI), 0);

      if WinCreateProcessW(
        PWideChar(WExe),
        PWideChar(WCmd),
        nil, nil, False, 0, nil,
        PWorkDir,
        @SI, @PI
      ) then
      begin
        Result := Integer(PI.dwProcessId);
        if PI.hThread <> 0 then CloseHandle(PI.hThread);
        if PI.hProcess <> 0 then CloseHandle(PI.hProcess);
        Exit;
      end;
    finally
      if HadCompat then
        WinSetEnvironmentVariableW(PWideChar(WCompatName), @OldCompatBuf[0])
      else
        WinSetEnvironmentVariableW(PWideChar(WCompatName), nil);
    end;
  end;

  if not AllowElevatedFallback then Exit;

  // 2. Fallback to ShellExecuteExW (handles elevated manifests / shims if RunAsInvoker is blocked)
  FillChar(SEI, SizeOf(SEI), 0);
  SEI.cbSize := SizeOf(SEI);
  SEI.fMask := WIN_SEE_MASK_NOCLOSEPROCESS or WIN_SEE_MASK_FLAG_NO_UI;
  SEI.lpVerb := nil;
  SEI.lpFile := PWideChar(WExe);
  SEI.lpParameters := PWideChar(WParams);
  SEI.lpDirectory := PWorkDir;
  SEI.nShow := SW_HIDE;

  if WinShellExecuteExW(SEI) then
  begin
    if SEI.hProcess <> 0 then
    begin
      Result := Integer(WinGetProcessId(SEI.hProcess));
      CloseHandle(SEI.hProcess);
    end;
  end;
end;

function LaunchAntiMicroXWindows(const AMXExe, RuntimeProfile: string): Integer;
begin
  Result := LaunchAntiMicroXWindowsWithParams(
    AMXExe,
    '--tray --hidden --profile "' + RuntimeProfile + '"',
    True
  );
end;
{$ENDIF}

function FindAntiMicroXExecutable: string;
var
  ExeDir: string;
{$IFDEF WINDOWS}
  EnvDir, Candidate: string;

  function IsValidExe(const P: string): Boolean;
  begin
    Result := (P <> '') and FileExists(P) and (not DirectoryExists(P));
  end;

  function CheckBaseDir(const BaseDir, RelPath: string): string;
  begin
    Result := '';
    if Trim(BaseDir) = '' then Exit;
    Candidate := IncludeTrailingPathDelimiter(BaseDir) + RelPath;
    if IsValidExe(Candidate) then Result := Candidate;
  end;
{$ENDIF}
begin
  Result := '';
  ExeDir := ExtractFilePath(ParamStr(0));
  {$IFDEF WINDOWS}
  if IsValidExe(ExeDir + 'antimicrox.exe') then
    Exit(ExeDir + 'antimicrox.exe');
  Candidate := FindDefaultExecutablePath('antimicrox.exe');
  if IsValidExe(Candidate) then Exit(Candidate);

  EnvDir := SysUtils.GetEnvironmentVariable('ProgramFiles');
  Result := CheckBaseDir(EnvDir, 'AntiMicroX\bin\antimicrox.exe');
  if Result <> '' then Exit;
  Result := CheckBaseDir(EnvDir, 'AntiMicroX\antimicrox.exe');
  if Result <> '' then Exit;

  EnvDir := SysUtils.GetEnvironmentVariable('ProgramFiles(x86)');
  Result := CheckBaseDir(EnvDir, 'AntiMicroX\bin\antimicrox.exe');
  if Result <> '' then Exit;
  Result := CheckBaseDir(EnvDir, 'AntiMicroX\antimicrox.exe');
  if Result <> '' then Exit;

  EnvDir := SysUtils.GetEnvironmentVariable('LOCALAPPDATA');
  Result := CheckBaseDir(EnvDir, 'Programs\AntiMicroX\bin\antimicrox.exe');
  if Result <> '' then Exit;
  Result := CheckBaseDir(EnvDir, 'Programs\AntiMicroX\antimicrox.exe');
  if Result <> '' then Exit;
  {$ELSE}
  Result := FindDefaultExecutablePath('antimicrox');
  if Result <> '' then Exit;
  if FileExists('/usr/bin/antimicrox') then Exit('/usr/bin/antimicrox');
  if FileExists('/usr/local/bin/antimicrox') then Exit('/usr/local/bin/antimicrox');
  {$ENDIF}
end;

function ResolveAntiMicroXProfilePath(const RelOrAbsPath: string): string;
begin
  Result := ResolveAssetPath(RelOrAbsPath);
end;

function IsGeckoBrowserCmd(const Browser: string): Boolean;
var
  LowB: string;
begin
  LowB := LowerCase(Browser);
  Result := (Pos('firefox', LowB) > 0) or
            (Pos('librewolf', LowB) > 0) or
            (Pos('floorp', LowB) > 0) or
            (Pos('waterfox', LowB) > 0) or
            (Pos('zen', LowB) > 0);
end;

function LaunchAntiMicroXByProfile(const RequestedProfile: string): Integer;
var
  AMXExe, ResolvedProfile, RuntimeProfile: string;
{$IFNDEF WINDOWS}
  AMXProc: TProcess;
{$ENDIF}
begin
  Result := -1;
  if Trim(RequestedProfile) = '' then Exit;
  AMXExe := FindAntiMicroXExecutable;
  ResolvedProfile := ResolveAntiMicroXProfilePath(RequestedProfile);
  if (AMXExe <> '') and (ResolvedProfile <> '') then
  begin
    RuntimeProfile := PrepareRuntimeAntiMicroXProfile(ResolvedProfile);
    {$IFDEF WINDOWS}
    Result := LaunchAntiMicroXWindows(AMXExe, RuntimeProfile);
    {$ELSE}
    AMXProc := TProcess.Create(nil);
    try
      AMXProc.Executable := AMXExe;
      AMXProc.Parameters.Add('--tray');
      AMXProc.Parameters.Add('--hidden');
      AMXProc.Parameters.Add('--profile');
      AMXProc.Parameters.Add(RuntimeProfile);
      AMXProc.Options := [poNoConsole];
      AMXProc.Execute;
      Result := AMXProc.ProcessID;
    except
      Result := -1;
    end;
    AMXProc.Free;
    {$ENDIF}
  end;
end;

function IsExternalProcessAlive(Pid: Integer): Boolean;
{$IFDEF WINDOWS}
var
  HProc: THandle;
  Code: DWORD;
begin
  Result := False;
  if Pid <= 0 then Exit;
  HProc := WinOpenProcess(WIN_PROCESS_QUERY_LIMITED, False, DWORD(Pid));
  if HProc = 0 then Exit;
  try
    Code := 0;
    if WinGetExitCodeProcess(HProc, Code) then
      Result := (Code = WIN_STILL_ACTIVE);
  finally
    CloseHandle(HProc);
  end;
end;
{$ELSE}
begin
  Result := (Pid > 0) and DirectoryExists('/proc/' + IntToStr(Pid));
end;
{$ENDIF}

function IsCommandExecutableRunning(const RawCommandLine: string): Boolean;
var
  ExeToken, ExeName, OutStr: string;
  Proc: TProcess;
  SL: TStringList;
begin
  Result := False;
  ExeToken := SplitCmdLineTokens(RawCommandLine, nil);
  if ExeToken = '' then Exit;
  ExeName := ExtractFileName(ExeToken);
  if ExeName = '' then Exit;

  Proc := TProcess.Create(nil);
  SL := TStringList.Create;
  try
    try
      {$IFDEF WINDOWS}
      if LowerCase(ExtractFileExt(ExeName)) = '' then
        ExeName := ExeName + '.exe';
      Proc.Executable := 'tasklist';
      Proc.Parameters.Add('/FI');
      Proc.Parameters.Add('IMAGENAME eq ' + ExeName);
      Proc.Parameters.Add('/NH');
      Proc.Options := [poUsePipes, poWaitOnExit, poNoConsole];
      Proc.Execute;
      SL.LoadFromStream(Proc.Output);
      OutStr := LowerCase(SL.Text);
      Result := Pos(LowerCase(ExeName), OutStr) > 0;
      {$ELSE}
      Proc.Executable := 'pgrep';
      Proc.Parameters.Add('-f');
      Proc.Parameters.Add('-i');
      Proc.Parameters.Add(ChangeFileExt(ExeName, ''));
      Proc.Options := [poUsePipes, poWaitOnExit, poNoConsole];
      Proc.Execute;
      Result := (Proc.ExitStatus = 0);
      {$ENDIF}
    except
      Result := False;
    end;
  finally
    SL.Free;
    Proc.Free;
  end;
end;

procedure YieldLauncherWindowToBackground(aWinHandle: PtrUInt);
begin
  {$IFDEF WINDOWS}
  if aWinHandle = 0 then ;
  WinAllowSetForegroundWindow(WIN_ASFW_ANY);
  {$ELSE}
  if aWinHandle = 0 then ;
  {$ENDIF}
end;

procedure RestoreLauncherWindowToForeground(aWinHandle: PtrUInt; aLeft, aTop, aWidth, aHeight: Integer);
{$IFDEF WINDOWS}
var
  TargetWnd, FgWnd: Windows.HWND;
  CurTid, FgTid: DWORD;
begin
  if aWinHandle = 0 then Exit;
  TargetWnd := Windows.HWND(aWinHandle);
  if not IsWindow(TargetWnd) then Exit;

  if IsIconic(TargetWnd) then
    ShowWindow(TargetWnd, SW_RESTORE)
  else
    ShowWindow(TargetWnd, SW_SHOW);

  FgWnd := GetForegroundWindow;
  CurTid := GetCurrentThreadId;
  if FgWnd <> 0 then
    FgTid := GetWindowThreadProcessId(FgWnd, nil)
  else
    FgTid := 0;

  if (FgTid <> 0) and (FgTid <> CurTid) then
    AttachThreadInput(CurTid, FgTid, True);
  try
    SetWindowPos(TargetWnd, HWND_TOPMOST, aLeft, aTop, aWidth, aHeight, SWP_SHOWWINDOW);
    SetWindowPos(TargetWnd, HWND_NOTOPMOST, aLeft, aTop, aWidth, aHeight, SWP_SHOWWINDOW);
    BringWindowToTop(TargetWnd);
    SetForegroundWindow(TargetWnd);
    Windows.SetFocus(TargetWnd);
  finally
    if (FgTid <> 0) and (FgTid <> CurTid) then
      AttachThreadInput(CurTid, FgTid, False);
  end;
end;
{$ELSE}
begin
  if (aWinHandle = 0) and (aLeft = 0) and (aTop = 0) and (aWidth = 0) and (aHeight = 0) then ;
end;
{$ENDIF}

procedure FocusLaunchedProcessWindow(aPid: Integer; aMaxWaitMs: Integer = 2500);
{$IFDEF WINDOWS}
var
  Elapsed: Integer;
  State: TEnumProcWinState;
begin
  if aPid <= 0 then Exit;
  WinAllowSetForegroundWindow(DWORD(aPid));
  WinAllowSetForegroundWindow(WIN_ASFW_ANY);
  Elapsed := 0;
  while Elapsed < aMaxWaitMs do
  begin
    State.TargetPid := DWORD(aPid);
    State.FoundWnd := 0;
    WinEnumWindows(@EnumProcWindowCallback, LPARAM(PtrUInt(@State)));
    if State.FoundWnd <> 0 then
    begin
      if IsIconic(State.FoundWnd) then
        ShowWindow(State.FoundWnd, SW_RESTORE);
      BringWindowToTop(State.FoundWnd);
      SetForegroundWindow(State.FoundWnd);
      Exit;
    end;
    Sleep(100);
    Inc(Elapsed, 100);
  end;
end;
{$ELSE}
begin
  // Linux window managers focus newly launched windows natively
end;
{$ENDIF}

function BuildPwaBrowserProfileDir(const BrowserExe: string): string;
var
  Tag, BaseName: string;
  I: Integer;
begin
  BaseName := LowerCase(ChangeFileExt(ExtractFileName(BrowserExe), ''));
  Tag := '';
  for I := 1 to Length(BaseName) do
    if BaseName[I] in ['a'..'z', '0'..'9', '_', '-'] then
      Tag := Tag + BaseName[I];
  if Tag = '' then Tag := 'browser';
  Result := GetUserDataDir + 'pwa_profiles' + PathDelim + Tag;
  ForceDirectories(Result);
end;

function LaunchItemAndWaitGuard(
  Item: TLauncherItem;
  const DefaultBrowser: string;
  out AntiMicroXPid: Integer
): TProcess;
var
  RequestedProfile: string;
  BrowserExe, WorkDir, ProfileDir: string;
  IsFlatpak, IsShellAppsFolder: Boolean;
begin
  Result := nil;
  AntiMicroXPid := -1;
  IsShellAppsFolder := False;

  RequestedProfile := '';
  if (Item.InputPolicy = ipAntiMicroX) and (Trim(Item.AntiMicroXProfile) <> '') then
    RequestedProfile := Trim(Item.AntiMicroXProfile)
  else if (Item.Kind = likPWA) or (Item.InputPolicy = ipAntiMicroX) then
    RequestedProfile := DEFAULT_PWA_ANTIMICROX_PROFILE;

  if RequestedProfile <> '' then
    AntiMicroXPid := LaunchAntiMicroXByProfile(RequestedProfile);

  {$IFDEF WINDOWS}
  WinAllowSetForegroundWindow(WIN_ASFW_ANY);
  {$ENDIF}

  Result := TProcess.Create(nil);
  if Item.Kind = likPWA then
  begin
    BrowserExe := Trim(Item.PwaBrowser);
    if BrowserExe = '' then BrowserExe := Trim(DefaultBrowser);
    if BrowserExe = '' then BrowserExe := 'chromium';
    IsFlatpak := Pos('flatpak', LowerCase(BrowserExe)) > 0;
    Result.Executable := SplitCmdLineTokens(BrowserExe, Result.Parameters);

    if IsGeckoBrowserCmd(BrowserExe) then
    begin
      if (not IsFlatpak) and Item.PwaIsolatedProfile then
      begin
        ProfileDir := BuildPwaBrowserProfileDir(Result.Executable);
        Result.Parameters.Add('--no-remote');
        Result.Parameters.Add('--profile');
        Result.Parameters.Add(ProfileDir);
      end
      else
        Result.Parameters.Add('--new-window');
      Result.Parameters.Add('--kiosk');
      Result.Parameters.Add(Item.PwaURL);
    end
    else
    begin
      if (not IsFlatpak) and Item.PwaIsolatedProfile then
      begin
        ProfileDir := BuildPwaBrowserProfileDir(Result.Executable);
        Result.Parameters.Add('--user-data-dir=' + ProfileDir);
        Result.Parameters.Add('--no-first-run');
        Result.Parameters.Add('--no-default-browser-check');
      end;
      Result.Parameters.Add('--app=' + Item.PwaURL);
      Result.Parameters.Add('--start-fullscreen');
    end;
  end
  else
  begin
    IsShellAppsFolder := Pos('shell:appsfolder\', LowerCase(Trim(Item.Args))) = 1;
    Result.Executable := SplitCmdLineTokens(Item.Command, Result.Parameters);
    if IsShellAppsFolder then
      Result.Parameters.Add(Trim(Item.Args))
    else if Trim(Item.Args) <> '' then
      SplitCmdLineTokens('dummy ' + Item.Args, Result.Parameters);
  end;

  WorkDir := ExtractFileDir(Result.Executable);
  if (WorkDir <> '') and DirectoryExists(WorkDir) then
    Result.CurrentDirectory := WorkDir;

  Result.ShowWindow := swoShowNormal;
  Result.Execute;

  {$IFDEF WINDOWS}
  if not IsShellAppsFolder then
    FocusLaunchedProcessWindow(Result.ProcessID, 2500);
  {$ENDIF}
end;

procedure StopAntiMicroXIfRunning(Pid: Integer);
var
  KillProc: TProcess;
{$IFDEF WINDOWS}
  AMXExe: string;
{$ENDIF}
begin
  if Pid <= 0 then Exit;
  KillProc := TProcess.Create(nil);
  try
    try
      {$IFDEF WINDOWS}
      KillProc.Executable := 'taskkill';
      KillProc.Parameters.Add('/PID');
      KillProc.Parameters.Add(IntToStr(Pid));
      KillProc.Parameters.Add('/T');
      KillProc.Parameters.Add('/F');
      {$ELSE}
      KillProc.Executable := 'kill';
      KillProc.Parameters.Add(IntToStr(Pid));
      {$ENDIF}
      KillProc.Options := [poWaitOnExit, poNoConsole];
      KillProc.Execute;
    except
      // Ignore if the AntiMicroX process was already closed manually
    end;
  finally
    KillProc.Free;
  end;

  {$IFDEF WINDOWS}
  // If AntiMicroX is still alive (e.g. elevated via UAC so taskkill got Access Denied),
  // instruct the running instance to unload the active PWA profile so gamepad mappings are cleared.
  if IsExternalProcessAlive(Pid) then
  begin
    AMXExe := FindAntiMicroXExecutable;
    if AMXExe <> '' then
      LaunchAntiMicroXWindowsWithParams(AMXExe, '--tray --hidden --unload', True, True);
  end;
  {$ENDIF}
end;

procedure TerminateExternalProcessTree(
  Proc: TProcess;
  const RawCommandLine: string;
  AntiMicroXPid: Integer
);
var
  KillProc: TProcess;
  Tokens: TStringList;
  I: Integer;
  FlatpakAppId: string;
begin
  {$IFDEF WINDOWS}
  if Assigned(Proc) and (Proc.ProcessID > 0) then
  begin
    KillProc := TProcess.Create(nil);
    try
      try
        KillProc.Executable := 'taskkill';
        KillProc.Parameters.Add('/PID');
        KillProc.Parameters.Add(IntToStr(Proc.ProcessID));
        KillProc.Parameters.Add('/T');
        KillProc.Parameters.Add('/F');
        KillProc.Options := [poWaitOnExit, poNoConsole];
        KillProc.Execute;
      except
      end;
    finally
      KillProc.Free;
    end;
  end;
  {$ELSE}
  if Pos('flatpak', LowerCase(RawCommandLine)) > 0 then
  begin
    Tokens := TStringList.Create;
    try
      SplitCmdLineTokens(RawCommandLine, Tokens);
      FlatpakAppId := '';
      for I := 0 to Tokens.Count - 1 do
      begin
        if (Pos('.', Tokens[I]) > 0) and (Pos('-', Tokens[I]) <> 1) and (Pos('/', Tokens[I]) = 0) then
        begin
          FlatpakAppId := Tokens[I];
          Break;
        end;
      end;
      if FlatpakAppId <> '' then
      begin
        KillProc := TProcess.Create(nil);
        try
          try
            KillProc.Executable := 'flatpak';
            KillProc.Parameters.Add('kill');
            KillProc.Parameters.Add(FlatpakAppId);
            KillProc.Options := [poWaitOnExit, poNoConsole];
            KillProc.Execute;
          except
          end;
        finally
          KillProc.Free;
        end;
      end;
    finally
      Tokens.Free;
    end;
  end;

  if Assigned(Proc) and (Proc.ProcessID > 0) then
  begin
    KillProc := TProcess.Create(nil);
    try
      try
        KillProc.Executable := 'pkill';
        KillProc.Parameters.Add('-TERM');
        KillProc.Parameters.Add('-P');
        KillProc.Parameters.Add(IntToStr(Proc.ProcessID));
        KillProc.Options := [poWaitOnExit, poNoConsole];
        KillProc.Execute;
      except
      end;
    finally
      KillProc.Free;
    end;
    try
      if Proc.Running then Proc.Terminate(0);
    except
    end;
    Sleep(200);
    if Proc.Running then
    begin
      KillProc := TProcess.Create(nil);
      try
        try
          KillProc.Executable := 'kill';
          KillProc.Parameters.Add('-9');
          KillProc.Parameters.Add(IntToStr(Proc.ProcessID));
          KillProc.Options := [poWaitOnExit, poNoConsole];
          KillProc.Execute;
        except
        end;
      finally
        KillProc.Free;
      end;
    end;
  end;
  {$ENDIF}
  StopAntiMicroXIfRunning(AntiMicroXPid);
end;

{$IFDEF WINDOWS}
{$PUSH}
{$PACKRECORDS C}
type
  TWinMouseInput = record
    dx, dy: LongInt;
    mouseData, dwFlags, time: DWORD;
    dwExtraInfo: PtrUInt;
  end;
  TWinKeybdInput = record
    wVk, wScan: WORD;
    dwFlags, time: DWORD;
    dwExtraInfo: PtrUInt;
  end;
  TWinInput = record
    dwType: DWORD;
    case Integer of
      0: (mi: TWinMouseInput);
      1: (ki: TWinKeybdInput);
  end;
{$POP}

function WinSendInput(cInputs: UINT; pInputs: Pointer; cbSize: Integer): UINT; stdcall; external 'user32.dll' name 'SendInput';
{$ENDIF}

function CaptureActiveExternalWindowHandle(aLauncherHandle: PtrUInt): PtrUInt;
{$IFDEF WINDOWS}
var
  FgWnd: Windows.HWND;
  FgPid: DWORD;
  ClsBuf: array[0..255] of WideChar;
  ClsLen: LongInt;
  ClsName: string;
begin
  Result := 0;
  FgWnd := GetForegroundWindow;
  if (FgWnd = 0) or (PtrUInt(FgWnd) = aLauncherHandle) then Exit;
  if (not IsWindowVisible(FgWnd)) or IsIconic(FgWnd) then Exit;
  FgPid := 0;
  GetWindowThreadProcessId(FgWnd, @FgPid);
  if (FgPid = 0) or (FgPid = GetCurrentProcessId) then Exit;
  FillChar(ClsBuf, SizeOf(ClsBuf), 0);
  ClsLen := WinGetClassNameW(FgWnd, @ClsBuf[0], 255);
  if ClsLen > 0 then
    ClsName := LowerCase(UTF8Encode(WideString(PWideChar(@ClsBuf[0]))))
  else
    ClsName := '';
  if (ClsName = 'progman') or (ClsName = 'workerw') or
     (ClsName = 'shell_traywnd') or (ClsName = 'shell_secondarytraywnd') or
     (ClsName = 'notifyiconoverflowwindow') or
     (ClsName = 'multitaskingviewframe') or (ClsName = 'taskswitcherwnd') then
    Exit;
  Result := PtrUInt(FgWnd);
end;
{$ELSE}
begin
  if aLauncherHandle = 0 then ;
  Result := 0;
end;
{$ENDIF}

function IsExternalWindowHandleAlive(aWnd: PtrUInt): Boolean;
{$IFDEF WINDOWS}
var
  TargetWnd: Windows.HWND;
begin
  if aWnd = 0 then Exit(False);
  TargetWnd := Windows.HWND(aWnd);
  Result := IsWindow(TargetWnd) and IsWindowVisible(TargetWnd) and (not IsIconic(TargetWnd));
end;
{$ELSE}
begin
  if aWnd = 0 then ;
  Result := False;
end;
{$ENDIF}

function IsLauncherWindowMinimized(aWinHandle: PtrUInt): Boolean;
begin
  {$IFDEF WINDOWS}
  Result := (aWinHandle <> 0) and IsIconic(Windows.HWND(aWinHandle));
  {$ELSE}
  if aWinHandle = 0 then ;
  Result := False;
  {$ENDIF}
end;

function IsLauncherWindowForeground(aWinHandle: PtrUInt): Boolean;
{$IFDEF WINDOWS}
var
  FgWnd: Windows.HWND;
  FgPid: DWORD;
begin
  Result := False;
  if aWinHandle = 0 then Exit;
  FgWnd := GetForegroundWindow;
  if FgWnd = 0 then Exit;
  if PtrUInt(FgWnd) = aWinHandle then Exit(True);
  FgPid := 0;
  GetWindowThreadProcessId(FgWnd, @FgPid);
  Result := (FgPid = GetCurrentProcessId) and (not IsIconic(Windows.HWND(aWinHandle)));
end;
{$ELSE}
begin
  if aWinHandle = 0 then ;
  Result := False;
end;
{$ENDIF}

procedure CloseExternalWindowHandle(aWnd: PtrUInt);
{$IFDEF WINDOWS}
var
  TargetWnd: Windows.HWND;
begin
  if aWnd = 0 then Exit;
  TargetWnd := Windows.HWND(aWnd);
  if IsWindow(TargetWnd) then
    WinPostMessageW(TargetWnd, WIN_WM_CLOSE, 0, 0);
end;
{$ELSE}
begin
end;
{$ENDIF}

function CaptureExternalForegroundWindow: string;
{$IFDEF WINDOWS}
var
  TargetWnd: Windows.HWND;
begin
  TargetWnd := GetForegroundWindow;
  if TargetWnd <> 0 then
    Result := IntToStr(PtrUInt(TargetWnd))
  else
    Result := '';
end;
{$ELSE}
var
  XdoExe, OutStr: string;
begin
  Result := '';
  XdoExe := FindDefaultExecutablePath('xdotool');
  if XdoExe <> '' then
  begin
    if RunCommand(XdoExe, ['getactivewindow'], OutStr, [poNoConsole]) then
      Result := Trim(OutStr);
  end;
end;
{$ENDIF}

procedure RestoreExternalForegroundWindow(const WinRef: string);
{$IFDEF WINDOWS}
var
  TargetWnd: Windows.HWND;
  CurTid, FgTid, TargetTid: DWORD;
begin
  TargetWnd := Windows.HWND(PtrUInt(StrToQWordDef(WinRef, 0)));
  if (TargetWnd = 0) or (not IsWindow(TargetWnd)) then Exit;
  if IsIconic(TargetWnd) then
    ShowWindow(TargetWnd, SW_RESTORE)
  else
    ShowWindow(TargetWnd, SW_SHOW);

  CurTid := GetCurrentThreadId;
  FgTid := GetWindowThreadProcessId(GetForegroundWindow, nil);
  TargetTid := GetWindowThreadProcessId(TargetWnd, nil);
  if (FgTid <> 0) and (FgTid <> CurTid) then
    AttachThreadInput(CurTid, FgTid, True);
  if (TargetTid <> 0) and (TargetTid <> CurTid) then
    AttachThreadInput(CurTid, TargetTid, True);
  try
    BringWindowToTop(TargetWnd);
    SetForegroundWindow(TargetWnd);
  finally
    if (TargetTid <> 0) and (TargetTid <> CurTid) then
      AttachThreadInput(CurTid, TargetTid, False);
    if (FgTid <> 0) and (FgTid <> CurTid) then
      AttachThreadInput(CurTid, FgTid, False);
  end;
end;
{$ELSE}
var
  XdoExe: string;
  Proc: TProcess;
begin
  if Trim(WinRef) = '' then Exit;
  XdoExe := FindDefaultExecutablePath('xdotool');
  if XdoExe <> '' then
  begin
    Proc := TProcess.Create(nil);
    try
      try
        Proc.Executable := XdoExe;
        Proc.Parameters.Add('windowactivate');
        Proc.Parameters.Add('--sync');
        Proc.Parameters.Add(WinRef);
        Proc.Options := [poWaitOnExit, poNoConsole];
        Proc.Execute;
      except
      end;
    finally
      Proc.Free;
    end;
  end;
end;
{$ENDIF}

function SendTextToExternalWindow(const WinRef, TextToSend: string; SendEnter: Boolean): Boolean;
{$IFDEF WINDOWS}
var
  WStr: UnicodeString;
  Inputs: array of TWinInput;
  I, Idx: Integer;
  Sent: UINT;
begin
  Result := False;
  RestoreExternalForegroundWindow(WinRef);
  Sleep(160);

  WStr := UTF8Decode(TextToSend);
  if (Length(WStr) = 0) and (not SendEnter) then Exit(True);

  SetLength(Inputs, Length(WStr) * 2 + Ord(SendEnter) * 2);
  FillChar(Inputs[0], Length(Inputs) * SizeOf(TWinInput), 0);
  Idx := 0;
  for I := 1 to Length(WStr) do
  begin
    Inputs[Idx].dwType := 1; // INPUT_KEYBOARD
    Inputs[Idx].ki.wScan := Ord(WStr[I]);
    Inputs[Idx].ki.dwFlags := $0004; // KEYEVENTF_UNICODE
    Inc(Idx);

    Inputs[Idx].dwType := 1;
    Inputs[Idx].ki.wScan := Ord(WStr[I]);
    Inputs[Idx].ki.dwFlags := $0004 or $0002; // KEYEVENTF_UNICODE | KEYEVENTF_KEYUP
    Inc(Idx);
  end;

  if SendEnter then
  begin
    Inputs[Idx].dwType := 1;
    Inputs[Idx].ki.wVk := 13; // VK_RETURN
    Inc(Idx);

    Inputs[Idx].dwType := 1;
    Inputs[Idx].ki.wVk := 13;
    Inputs[Idx].ki.dwFlags := $0002; // KEYEVENTF_KEYUP
  end;

  Sent := WinSendInput(Length(Inputs), @Inputs[0], SizeOf(TWinInput));
  Result := Sent > 0;
  if (not Result) and (TextToSend <> '') then
  try
    Clipboard.AsText := TextToSend;
  except
  end;
end;
{$ELSE}
  function RunInjector(const BinName: string; const Args: array of string): Boolean;
  var
    BinPath: string;
    Proc: TProcess;
    K: Integer;
  begin
    Result := False;
    BinPath := FindDefaultExecutablePath(BinName);
    if BinPath = '' then Exit;
    Proc := TProcess.Create(nil);
    try
      try
        Proc.Executable := BinPath;
        for K := 0 to High(Args) do
          Proc.Parameters.Add(Args[K]);
        Proc.Options := [poWaitOnExit, poNoConsole];
        Proc.Execute;
        Result := Proc.ExitStatus = 0;
      except
        Result := False;
      end;
    finally
      Proc.Free;
    end;
  end;

var
  IsWayland: Boolean;
begin
  Result := False;
  if TextToSend <> '' then
  try
    Clipboard.AsText := TextToSend;
  except
  end;

  RestoreExternalForegroundWindow(WinRef);
  Sleep(170);

  if (TextToSend = '') and (not SendEnter) then Exit(True);

  IsWayland :=
    (Trim(SysUtils.GetEnvironmentVariable('WAYLAND_DISPLAY')) <> '') or
    (LowerCase(Trim(SysUtils.GetEnvironmentVariable('XDG_SESSION_TYPE'))) = 'wayland');

  if IsWayland then
  begin
    if FindDefaultExecutablePath('wtype') <> '' then
    begin
      Result := True;
      if TextToSend <> '' then
        Result := RunInjector('wtype', ['--', TextToSend]);
      if Result and SendEnter then
        RunInjector('wtype', ['-k', 'Return']);
      if Result then Exit;
    end;
    if FindDefaultExecutablePath('ydotool') <> '' then
    begin
      Result := True;
      if TextToSend <> '' then
        Result := RunInjector('ydotool', ['type', '--', TextToSend]);
      if Result and SendEnter then
        RunInjector('ydotool', ['key', '28:1', '28:0']);
      if Result then Exit;
    end;
    if FindDefaultExecutablePath('xdotool') <> '' then
    begin
      Result := True;
      if TextToSend <> '' then
        Result := RunInjector('xdotool', ['type', '--clearmodifiers', '--delay', '12', '--', TextToSend]);
      if Result and SendEnter then
        RunInjector('xdotool', ['key', '--clearmodifiers', 'Return']);
      if Result then Exit;
    end;
  end
  else
  begin
    if FindDefaultExecutablePath('xdotool') <> '' then
    begin
      Result := True;
      if TextToSend <> '' then
        Result := RunInjector('xdotool', ['type', '--clearmodifiers', '--delay', '12', '--', TextToSend]);
      if Result and SendEnter then
        RunInjector('xdotool', ['key', '--clearmodifiers', 'Return']);
      if Result then Exit;
    end;
    if FindDefaultExecutablePath('ydotool') <> '' then
    begin
      Result := True;
      if TextToSend <> '' then
        Result := RunInjector('ydotool', ['type', '--', TextToSend]);
      if Result and SendEnter then
        RunInjector('ydotool', ['key', '28:1', '28:0']);
      if Result then Exit;
    end;
  end;
end;
{$ENDIF}

{$IFDEF WINDOWS}
const
  WIN_RUN_KEY = 'Software\Microsoft\Windows\CurrentVersion\Run';
  WIN_RUN_VALUE = 'PlayOnTV';

function IsAutostartEnabled: Boolean;
var
  Reg: TRegistry;
begin
  Result := False;
  Reg := TRegistry.Create(KEY_READ);
  try
    Reg.RootKey := HKEY_CURRENT_USER;
    if Reg.OpenKeyReadOnly(WIN_RUN_KEY) then
    begin
      Result := Reg.ValueExists(WIN_RUN_VALUE) and (Trim(Reg.ReadString(WIN_RUN_VALUE)) <> '');
      Reg.CloseKey;
    end;
    if not Result then
    begin
      Reg.RootKey := HKEY_LOCAL_MACHINE;
      if Reg.OpenKeyReadOnly(WIN_RUN_KEY) then
      begin
        Result := Reg.ValueExists(WIN_RUN_VALUE) and (Trim(Reg.ReadString(WIN_RUN_VALUE)) <> '');
        Reg.CloseKey;
      end;
    end;
  finally
    Reg.Free;
  end;
end;

function SetAutostartEnabled(aEnable: Boolean): Boolean;
var
  Reg: TRegistry;
begin
  Result := False;
  Reg := TRegistry.Create(KEY_WRITE or KEY_READ);
  try
    Reg.RootKey := HKEY_CURRENT_USER;
    if Reg.OpenKey(WIN_RUN_KEY, True) then
    begin
      if aEnable then
        Reg.WriteString(WIN_RUN_VALUE, '"' + ParamStr(0) + '"')
      else if Reg.ValueExists(WIN_RUN_VALUE) then
        Reg.DeleteValue(WIN_RUN_VALUE);
      Reg.CloseKey;
      Result := True;
    end;
  finally
    Reg.Free;
  end;
end;
{$ELSE}
const
  LINUX_SYS_AUTOSTART_FILE = '/etc/xdg/autostart/playontv.desktop';

function GetLinuxUserAutostartFile: string;
var
  CfgHome, HomeDir: string;
begin
  CfgHome := Trim(GetEnvironmentVariable('XDG_CONFIG_HOME'));
  if CfgHome = '' then
  begin
    HomeDir := Trim(GetEnvironmentVariable('HOME'));
    if HomeDir <> '' then
      CfgHome := IncludeTrailingPathDelimiter(HomeDir) + '.config'
    else
      CfgHome := ExcludeTrailingPathDelimiter(GetAppConfigDir(False));
  end;
  Result := IncludeTrailingPathDelimiter(CfgHome) + 'autostart/playontv.desktop';
end;

function GetLinuxAutostartExecLine: string;
var
  AppImg, ExePath: string;
begin
  AppImg := Trim(GetEnvironmentVariable('APPIMAGE'));
  if (AppImg <> '') and FileExists(AppImg) then
  begin
    if Pos(' ', AppImg) > 0 then Exit('"' + AppImg + '"')
    else Exit(AppImg);
  end;

  ExePath := ParamStr(0);
  if FileExists('/usr/bin/playontv') and (Pos('/usr/', ExePath) = 1) then
    Exit('playontv');

  if Pos(' ', ExePath) > 0 then Result := '"' + ExePath + '"'
  else Result := ExePath;
end;

function IsDesktopEntryDisabled(const aFile: string): Boolean;
var
  SL: TStringList;
  I: Integer;
  Line: string;
begin
  Result := False;
  if not FileExists(aFile) then Exit;
  SL := TStringList.Create;
  try
    SL.LoadFromFile(aFile);
    for I := 0 to SL.Count - 1 do
    begin
      Line := LowerCase(StringReplace(Trim(SL[I]), ' ', '', [rfReplaceAll]));
      if (Line = 'hidden=true') or (Line = 'x-gnome-autostart-enabled=false') then
        Exit(True);
    end;
  finally
    SL.Free;
  end;
end;

function IsAutostartEnabled: Boolean;
var
  UserFile: string;
begin
  UserFile := GetLinuxUserAutostartFile;
  if FileExists(UserFile) then
    Exit(not IsDesktopEntryDisabled(UserFile));
  Result := FileExists(LINUX_SYS_AUTOSTART_FILE) and (not IsDesktopEntryDisabled(LINUX_SYS_AUTOSTART_FILE));
end;

function SetAutostartEnabled(aEnable: Boolean): Boolean;
var
  UserFile, UserDir: string;
  SL: TStringList;
begin
  Result := False;
  UserFile := GetLinuxUserAutostartFile;
  UserDir := ExtractFilePath(UserFile);

  if aEnable then
  begin
    ForceDirectories(UserDir);
    SL := TStringList.Create;
    try
      SL.Add('[Desktop Entry]');
      SL.Add('Type=Application');
      SL.Add('Name=PlayOnTV');
      SL.Add('Comment=10-foot TV launcher with remote, gamepad, and PWA support');
      SL.Add('Exec=' + GetLinuxAutostartExecLine);
      SL.Add('Icon=playontv');
      SL.Add('Terminal=false');
      SL.Add('Hidden=false');
      SL.Add('X-GNOME-Autostart-enabled=true');
      SL.SaveToFile(UserFile);
      Result := True;
    finally
      SL.Free;
    end;
  end
  else
  begin
    // If a system-wide /etc/xdg/autostart entry exists (installed by .deb/.rpm/PKGBUILD),
    // write a per-user override with Hidden=true so disabling requires no root privileges.
    if FileExists(LINUX_SYS_AUTOSTART_FILE) then
    begin
      ForceDirectories(UserDir);
      SL := TStringList.Create;
      try
        SL.Add('[Desktop Entry]');
        SL.Add('Type=Application');
        SL.Add('Name=PlayOnTV');
        SL.Add('Exec=' + GetLinuxAutostartExecLine);
        SL.Add('Hidden=true');
        SL.Add('X-GNOME-Autostart-enabled=false');
        SL.SaveToFile(UserFile);
        Result := True;
      finally
        SL.Free;
      end;
    end
    else
    begin
      if FileExists(UserFile) then DeleteFile(UserFile);
      Result := True;
    end;
  end;
end;
{$ENDIF}

function ExecuteSystemPower(aAction: TPowerAction): Boolean;
{$IFDEF WINDOWS}
var
  hToken: THandle;
  tkp: TTokenPrivileges;
  ReturnLength: DWORD;
  Flags: UINT;
begin
  Result := False;
  if aAction = paCloseApp then Exit(True);

  ReturnLength := 0;
  FillChar(tkp, SizeOf(tkp), 0);
  if OpenProcessToken(GetCurrentProcess, TOKEN_ADJUST_PRIVILEGES or TOKEN_QUERY, hToken) then
  begin
    LookupPrivilegeValue(nil, 'SeShutdownPrivilege', tkp.Privileges[0].Luid);
    tkp.PrivilegeCount := 1;
    tkp.Privileges[0].Attributes := SE_PRIVILEGE_ENABLED;
    AdjustTokenPrivileges(
      hToken,
      False,
      PTokenPrivileges(@tkp),
      SizeOf(TTokenPrivileges),
      PTokenPrivileges(nil),
      @ReturnLength
    );
    CloseHandle(hToken);
  end;

  if aAction = paReboot then Flags := EWX_REBOOT or EWX_FORCEIFHUNG
  else Flags := EWX_SHUTDOWN or EWX_POWEROFF or EWX_FORCEIFHUNG;

  Result := ExitWindowsEx(Flags, 0);
end;
{$ELSE}
var
  Proc: TProcess;
begin
  Result := False;
  if aAction = paCloseApp then Exit(True);

  Proc := TProcess.Create(nil);
  try
    Proc.Executable := 'systemctl';
    if aAction = paReboot then Proc.Parameters.Add('reboot')
    else Proc.Parameters.Add('poweroff');
    Proc.Options := [poNoConsole];
    Proc.Execute;
    Result := True;
  finally
    Proc.Free;
  end;
end;
{$ENDIF}

end.