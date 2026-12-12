{ ============================================================================
  uSystemPower.pas
  Process launching (native apps, UWP shell apps, isolated PWAs), graceful
  process termination (WM_CLOSE/SIGTERM before force-kill so browser cookies
  flush to disk), external window lifecycle tracking, virtual keyboard text
  injection, OS autostart registration, and system power actions.
  ============================================================================ }
unit uSystemPower;

{$mode objfpc}{$H+}

interface

uses
  {$IFDEF WINDOWS}
  Windows, Registry,
  {$ENDIF}
  {$IFDEF UNIX}
  Unix, BaseUnix, dynlibs,
  {$ENDIF}
  Classes, SysUtils, Process, FileUtil, Clipbrd, Zipper,
  uTypes;

type
  TPowerAction = (paCloseApp, paSleep, paReboot, paShutdown);
  TUISoundKind = (uskNav, uskSelect, uskBack, uskTab, uskError);
  TPtrUIntArray = array of PtrUInt;
  TBackupFileList = array of string;

function AcquireSingleInstanceLock: Boolean;
procedure ReleaseSingleInstanceLock;
procedure SanitizeAppImageChildEnvironment(Proc: TProcess);
procedure SetScreenSaverInhibit(aEnable: Boolean);
procedure PulseScreenSaverKeepAlive;
function GetBackupDirectory: string;
function GetDefaultBackupArchiveName: string;
function ListAvailableBackups: TBackupFileList;
function CreateFullBackupArchive(
  aConfig: TLauncherConfig;
  const aDestFile: string;
  out aFilesCount: Integer;
  out aErrMsg: string
): Boolean;
function RestoreFullBackupArchive(
  const aArchiveFile: string;
  aTargetConfig: TLauncherConfig;
  const aConfigFile: string;
  out aAssetsRestored: Integer;
  out aErrMsg: string
): Boolean;

function LaunchItemAndWaitGuard(
  Item: TLauncherItem;
  const DefaultBrowser: string
): TProcess;

procedure TerminateExternalProcessTree(
  Proc: TProcess;
  const RawCommandLine: string
);

function IsWaylandSession: Boolean;
function IsExternalProcessAlive(Pid: Integer): Boolean;
function IsCommandExecutableRunning(const RawCommandLine: string): Boolean;
procedure YieldLauncherWindowToBackground(aWinHandle: PtrUInt);
procedure MinimizeLauncherWindowNoActivate(aWinHandle: PtrUInt);
procedure BringExternalWindowToForeground(aWnd: PtrUInt);
procedure RestoreLauncherWindowToForeground(aWinHandle: PtrUInt; aLeft, aTop, aWidth, aHeight: Integer);
procedure ForceOverlayWindowToForeground(aWinHandle: PtrUInt; aKeepTopMost: Boolean = True; const aWindowTitle: string = '');
procedure FocusLaunchedProcessWindow(aPid: Integer; aMaxWaitMs: Integer = 2500);
procedure SnapshotVisibleTopLevelWindows(aLauncherHandle: PtrUInt; out aWnds: TPtrUIntArray);
function IsWindowInSnapshot(aWnd: PtrUInt; const aWnds: TPtrUIntArray): Boolean;
function FindProcessWindowHandle(aPid: Integer): PtrUInt;
function FindNewExternalWindowHandle(aLauncherHandle: PtrUInt; const aPreLaunchWnds: TPtrUIntArray): PtrUInt;
function GetActiveExternalWindowIfTrackable(aLauncherHandle: PtrUInt): PtrUInt;
function GetWindowPid(aWnd: PtrUInt): Integer;
function FindLiveChildProcessId(aParentPid: Integer): Integer;
function CaptureActiveExternalWindowHandle(aLauncherHandle: PtrUInt): PtrUInt;
function IsExternalWindowHandleAlive(aWnd: PtrUInt): Boolean;
function IsExternalWindowMinimized(aWnd: PtrUInt): Boolean;
function IsLauncherWindowMinimized(aWinHandle: PtrUInt): Boolean;
function IsLauncherWindowForeground(aWinHandle: PtrUInt): Boolean;
function IsWindowHandleForeground(aWinHandle: PtrUInt): Boolean;
procedure CloseExternalWindowHandle(aWnd: PtrUInt);
function CaptureExternalForegroundWindow: string;
procedure RestoreExternalForegroundWindow(const WinRef: string);
function SendTextToExternalWindow(const WinRef, TextToSend: string; SendEnter: Boolean): Boolean;
function IsAutostartEnabled: Boolean;
function SetAutostartEnabled(aEnable: Boolean): Boolean;
function IsNetworkConnected: Boolean;
function ExecuteSystemPower(aAction: TPowerAction): Boolean;
procedure PlayUiSound(AKind: TUISoundKind; AEnabled: Boolean = True);

implementation

function StripOuterQuotes(const S: string): string;
begin
  Result := Trim(S);
  if (Length(Result) >= 2) and
     (((Result[1] = '"') and (Result[Length(Result)] = '"')) or
      ((Result[1] = '''') and (Result[Length(Result)] = ''''))) then
    Result := Copy(Result, 2, Length(Result) - 2);
end;

function SplitCmdLineTokens(const RawCmd: string; OutParams: TStrings): string;
var
  I, Len: Integer;
  Ch, QuoteCh: Char;
  Tok, Trimmed, Unquoted: string;
  FirstDone: Boolean;
  {$IFDEF WINDOWS}
  ExePos: Integer;
  CandExe, RestArgs: string;
  {$ENDIF}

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
  Trimmed := Trim(RawCmd);
  if Trimmed = '' then Exit;

  // Preserve full executable paths that contain spaces (e.g. C:\Program Files\...\chrome.exe)
  Unquoted := StripOuterQuotes(Trimmed);
  if (Unquoted <> '') and FileExists(Unquoted) then
    Exit(Unquoted);

  {$IFDEF WINDOWS}
  // Handle unquoted Windows executable paths with spaces followed by arguments
  if (Trimmed[1] <> '"') and (Trimmed[1] <> '''') then
  begin
    ExePos := Pos('.exe ', LowerCase(Trimmed));
    if ExePos > 0 then
    begin
      CandExe := Copy(Trimmed, 1, ExePos + 3);
      if FileExists(CandExe) then
      begin
        Result := CandExe;
        RestArgs := Trim(Copy(Trimmed, ExePos + 5, MaxInt));
        if (RestArgs <> '') and Assigned(OutParams) then
          SplitCmdLineTokens('dummy ' + RestArgs, OutParams);
        Exit;
      end;
    end;
  end;
  {$ENDIF}

  FirstDone := False;
  Tok := '';
  QuoteCh := #0;
  Len := Length(Trimmed);
  for I := 1 to Len do
  begin
    Ch := Trimmed[I];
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
  TWinProcessEntry32W = record
    dwSize: DWORD;
    cntUsage: DWORD;
    th32ProcessID: DWORD;
    th32DefaultHeapID: PtrUInt;
    th32ModuleID: DWORD;
    cntThreads: DWORD;
    th32ParentProcessID: DWORD;
    pcPriClassBase: LongInt;
    dwFlags: DWORD;
    szExeFile: array[0..259] of WideChar;
  end;
{$POP}

type
  TWinEnumWindowsProc = function(hWnd: Windows.HWND; lParam: LPARAM): BOOL; stdcall;
  TDwmGetWindowAttributeFunc = function(hWnd: Windows.HWND; dwAttribute: DWORD; pvAttribute: Pointer; cbAttribute: DWORD): LongInt; stdcall;
  TEnumProcWinState = record
    TargetPid: DWORD;
    FoundWnd: Windows.HWND;
  end;
  PEnumProcWinState = ^TEnumProcWinState;
  TEnumSnapshotState = record
    LauncherHandle: PtrUInt;
    CurPid: DWORD;
    Wnds: TPtrUIntArray;
    Count: Integer;
  end;
  PEnumSnapshotState = ^TEnumSnapshotState;
  TEnumNewWinState = record
    LauncherHandle: PtrUInt;
    PreLaunchWnds: TPtrUIntArray;
    FoundWnd: Windows.HWND;
  end;
  PEnumNewWinState = ^TEnumNewWinState;

var
  GDwmChecked: Boolean = False;
  GDwmGetWindowAttribute: TDwmGetWindowAttributeFunc = nil;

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
function WinSendInput(cInputs: UINT; pInputs: Pointer; cbSize: Integer): UINT; stdcall; external 'user32.dll' name 'SendInput';
procedure WinSwitchToThisWindow(hWnd: Windows.HWND; fAltTab: BOOL); stdcall; external 'user32.dll' name 'SwitchToThisWindow';
function WinCreateToolhelp32Snapshot(dwFlags, th32ProcessID: DWORD): THandle; stdcall; external 'kernel32.dll' name 'CreateToolhelp32Snapshot';
function WinProcess32FirstW(hSnapshot: THandle; var lppe: TWinProcessEntry32W): BOOL; stdcall; external 'kernel32.dll' name 'Process32FirstW';
function WinProcess32NextW(hSnapshot: THandle; var lppe: TWinProcessEntry32W): BOOL; stdcall; external 'kernel32.dll' name 'Process32NextW';

function IsWindowCloaked(hWnd: Windows.HWND): Boolean;
const
  DWMWA_CLOAKED = 14;
var
  ModHandle: THandle;
  Cloaked: DWORD;
begin
  Result := False;
  if not GDwmChecked then
  begin
    GDwmChecked := True;
    ModHandle := GetModuleHandle('dwmapi.dll');
    if ModHandle = 0 then
      ModHandle := LoadLibrary('dwmapi.dll');
    if ModHandle <> 0 then
      Pointer(GDwmGetWindowAttribute) := GetProcAddress(ModHandle, 'DwmGetWindowAttribute');
  end;
  if Assigned(GDwmGetWindowAttribute) then
  begin
    Cloaked := 0;
    if GDwmGetWindowAttribute(hWnd, DWMWA_CLOAKED, @Cloaked, SizeOf(Cloaked)) = 0 then
      Result := (Cloaked <> 0);
  end;
end;

function IsWndInArray(aWnd: PtrUInt; const aArr: TPtrUIntArray): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(aArr) do
    if aArr[I] = aWnd then
      Exit(True);
end;

function IsTrackableExternalWindow(
  hWnd: Windows.HWND;
  aLauncherHandle: PtrUInt;
  aStrictSizeAndStyle: Boolean
): Boolean;
var
  Pid: DWORD;
  OwnerWnd: Windows.HWND;
  ExStyle: LongInt;
  R: Windows.TRect;
  ClsBuf: array[0..255] of WideChar;
  ClsLen: LongInt;
  ClsName: string;
begin
  Result := False;
  if (hWnd = 0) or (PtrUInt(hWnd) = aLauncherHandle) then Exit;
  if (not IsWindow(hWnd)) or (not IsWindowVisible(hWnd)) or IsIconic(hWnd) then Exit;
  if IsWindowCloaked(hWnd) then Exit;

  Pid := 0;
  GetWindowThreadProcessId(hWnd, @Pid);
  if (Pid = 0) or (Pid = GetCurrentProcessId) then Exit;

  if aStrictSizeAndStyle then
  begin
    OwnerWnd := GetWindow(hWnd, GW_OWNER);
    if (OwnerWnd <> 0) and IsWindowVisible(OwnerWnd) then Exit;
    ExStyle := GetWindowLong(hWnd, GWL_EXSTYLE);
    if (ExStyle and WS_EX_TOOLWINDOW) <> 0 then Exit;
    FillChar(R, SizeOf(R), 0);
    if (not GetWindowRect(hWnd, R)) or ((R.Right - R.Left) < 80) or ((R.Bottom - R.Top) < 50) then
      Exit;
  end;

  FillChar(ClsBuf, SizeOf(ClsBuf), 0);
  ClsLen := WinGetClassNameW(hWnd, @ClsBuf[0], 255);
  if ClsLen > 0 then
    ClsName := LowerCase(UTF8Encode(WideString(PWideChar(@ClsBuf[0]))))
  else
    ClsName := '';

  if (ClsName = 'progman') or (ClsName = 'workerw') or
     (ClsName = 'shell_traywnd') or (ClsName = 'shell_secondarytraywnd') or
     (ClsName = 'notifyiconoverflowwindow') or
     (ClsName = 'multitaskingviewframe') or (ClsName = 'taskswitcherwnd') or
     (ClsName = 'foregroundstaging') or
     (ClsName = 'windows.ui.core.corewindow') or
     (ClsName = 'shell_inputswitchtopmost') or
     (ClsName = 'xaml_windowedpopupclass') or
     (ClsName = 'popupshadow') or
     (ClsName = 'tooltips_class32') or
     (ClsName = '#32768') or
     (ClsName = 'ime') or (ClsName = 'msctfime ui') then
    Exit;

  Result := True;
end;

function EnumProcWindowCallback(hWnd: Windows.HWND; lParam: LPARAM): BOOL; stdcall;
var
  State: PEnumProcWinState;
  Pid: DWORD;
  OwnerWnd: Windows.HWND;
  ExStyle: LongInt;
  R: Windows.TRect;
begin
  Result := True;
  State := PEnumProcWinState(PtrUInt(lParam));
  if State = nil then Exit;
  if (not IsWindowVisible(hWnd)) or IsIconic(hWnd) or IsWindowCloaked(hWnd) then Exit;
  OwnerWnd := GetWindow(hWnd, GW_OWNER);
  if (OwnerWnd <> 0) and IsWindowVisible(OwnerWnd) then Exit;
  ExStyle := GetWindowLong(hWnd, GWL_EXSTYLE);
  if (ExStyle and WS_EX_TOOLWINDOW) <> 0 then Exit;
  FillChar(R, SizeOf(R), 0);
  if (not GetWindowRect(hWnd, R)) or ((R.Right - R.Left) < 60) or ((R.Bottom - R.Top) < 40) then Exit;
  Pid := 0;
  GetWindowThreadProcessId(hWnd, @Pid);
  if Pid = State^.TargetPid then
  begin
    State^.FoundWnd := hWnd;
    Result := False;
  end;
end;

function EnumSnapshotWindowsCallback(hWnd: Windows.HWND; lParam: LPARAM): BOOL; stdcall;
var
  State: PEnumSnapshotState;
  Pid: DWORD;
begin
  Result := True;
  State := PEnumSnapshotState(PtrUInt(lParam));
  if State = nil then Exit;
  if (hWnd = 0) or (PtrUInt(hWnd) = State^.LauncherHandle) then Exit;
  if (not IsWindowVisible(hWnd)) or IsIconic(hWnd) or IsWindowCloaked(hWnd) then Exit;
  Pid := 0;
  GetWindowThreadProcessId(hWnd, @Pid);
  if (Pid = 0) or (Pid = State^.CurPid) then Exit;
  if State^.Count >= Length(State^.Wnds) then
    SetLength(State^.Wnds, State^.Count + 32);
  State^.Wnds[State^.Count] := PtrUInt(hWnd);
  Inc(State^.Count);
end;

function EnumNewExternalWindowCallback(hWnd: Windows.HWND; lParam: LPARAM): BOOL; stdcall;
var
  State: PEnumNewWinState;
begin
  Result := True;
  State := PEnumNewWinState(PtrUInt(lParam));
  if State = nil then Exit;
  if not IsTrackableExternalWindow(hWnd, State^.LauncherHandle, True) then Exit;
  if IsWndInArray(PtrUInt(hWnd), State^.PreLaunchWnds) then Exit;
  State^.FoundWnd := hWnd;
  Result := False;
end;
{$ENDIF}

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

function IsWaylandSession: Boolean;
begin
  {$IFDEF WINDOWS}
  Result := False;
  {$ELSE}
  Result := (Trim(SysUtils.GetEnvironmentVariable('WAYLAND_DISPLAY')) <> '') or
            (LowerCase(Trim(SysUtils.GetEnvironmentVariable('XDG_SESSION_TYPE'))) = 'wayland');
  {$ENDIF}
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
const
  WIN_INPUT_KEYBOARD = 1;
  WIN_KEYEVENTF_EXTENDEDKEY = $0001;
  WIN_KEYEVENTF_KEYUP = $0002;
  WIN_VK_MENU = $12;
var
  TargetWnd, FgWnd: Windows.HWND;
  CurTid, FgTid: DWORD;
  Attached: BOOL;
  Inputs: array[0..1] of TWinInput;
begin
  if aWinHandle = 0 then Exit;
  TargetWnd := Windows.HWND(aWinHandle);
  if not IsWindow(TargetWnd) then Exit;

  if IsIconic(TargetWnd) then
    ShowWindow(TargetWnd, SW_RESTORE)
  else
    ShowWindow(TargetWnd, SW_SHOW);

  // Elevate to TOPMOST first so we rise cleanly above windowed apps & taskbar before acquiring focus
  SetWindowPos(TargetWnd, HWND_TOPMOST, aLeft, aTop, aWidth, aHeight, SWP_SHOWWINDOW);

  FgWnd := GetForegroundWindow;
  CurTid := GetCurrentThreadId;
  if FgWnd <> 0 then
    FgTid := GetWindowThreadProcessId(FgWnd, nil)
  else
    FgTid := 0;

  Attached := False;
  if (FgTid <> 0) and (FgTid <> CurTid) then
    Attached := AttachThreadInput(CurTid, FgTid, True);
  try
    BringWindowToTop(TargetWnd);
    SetForegroundWindow(TargetWnd);
    Windows.SetActiveWindow(TargetWnd);
    Windows.SetFocus(TargetWnd);
  finally
    if Attached then
      AttachThreadInput(CurTid, FgTid, False);
  end;

  // Fallback 1: SwitchToThisWindow un-minimizes and bypasses Windows foreground lock cleanly
  if GetForegroundWindow <> TargetWnd then
  begin
    WinSwitchToThisWindow(TargetWnd, True);
    SetForegroundWindow(TargetWnd);
  end;

  // Fallback 2: Unlock Windows foreground lock with a zero-effect Alt tap (PlayOnTV has no menu bar)
  if GetForegroundWindow <> TargetWnd then
  begin
    FillChar(Inputs, SizeOf(Inputs), 0);
    Inputs[0].dwType := WIN_INPUT_KEYBOARD;
    Inputs[0].ki.wVk := WIN_VK_MENU;
    Inputs[0].ki.dwFlags := WIN_KEYEVENTF_EXTENDEDKEY;
    Inputs[1].dwType := WIN_INPUT_KEYBOARD;
    Inputs[1].ki.wVk := WIN_VK_MENU;
    Inputs[1].ki.dwFlags := WIN_KEYEVENTF_EXTENDEDKEY or WIN_KEYEVENTF_KEYUP;
    WinSendInput(2, @Inputs[0], SizeOf(TWinInput));
    BringWindowToTop(TargetWnd);
    SetForegroundWindow(TargetWnd);
    Windows.SetActiveWindow(TargetWnd);
    Windows.SetFocus(TargetWnd);
  end;

  // Drop TOPMOST only AFTER focus is acquired so PlayOnTV covers taskbar without blocking future apps
  SetWindowPos(TargetWnd, HWND_NOTOPMOST, aLeft, aTop, aWidth, aHeight, SWP_SHOWWINDOW);
end;
{$ELSE}
var
  XdoExe, WmctrlExe, OutStr, PidStr, LineStr, WidHex: string;
  SL, Tokens: TStringList;
  I: Integer;
begin
  if (aWinHandle = 0) and (aLeft = 0) and (aTop = 0) and (aWidth = 0) and (aHeight = 0) then ;
  if IsWaylandSession then Exit;
  PidStr := IntToStr(Int64(GetProcessID));
  XdoExe := FindDefaultExecutablePath('xdotool');
  if XdoExe <> '' then
  begin
    RunCommand(XdoExe, ['search', '--pid', PidStr, 'windowactivate'], OutStr, [poNoConsole]);
    Exit;
  end;
  WmctrlExe := FindDefaultExecutablePath('wmctrl');
  if WmctrlExe <> '' then
  begin
    if RunCommand(WmctrlExe, ['-lp'], OutStr, [poNoConsole]) then
    begin
      SL := TStringList.Create;
      Tokens := TStringList.Create;
      try
        SL.Text := OutStr;
        for I := 0 to SL.Count - 1 do
        begin
          LineStr := Trim(SL[I]);
          if LineStr = '' then Continue;
          Tokens.Clear;
          WidHex := SplitCmdLineTokens(LineStr, Tokens);
          if (Tokens.Count >= 2) and (Tokens[1] = PidStr) and (WidHex <> '') then
          begin
            RunCommand(WmctrlExe, ['-i', '-a', WidHex], OutStr, [poNoConsole]);
            Break;
          end;
        end;
      finally
        Tokens.Free;
        SL.Free;
      end;
    end;
  end;
end;
{$ENDIF}

procedure ForceOverlayWindowToForeground(aWinHandle: PtrUInt; aKeepTopMost: Boolean = True; const aWindowTitle: string = '');
{$IFDEF WINDOWS}
const
  WIN_INPUT_KEYBOARD = 1;
  WIN_KEYEVENTF_EXTENDEDKEY = $0001;
  WIN_KEYEVENTF_KEYUP = $0002;
  WIN_VK_MENU = $12;
var
  TargetWnd, FgWnd: Windows.HWND;
  CurTid, FgTid: DWORD;
  Attached: BOOL;
  Inputs: array[0..1] of TWinInput;
begin
  if aWindowTitle = '' then ;
  if aWinHandle = 0 then Exit;
  TargetWnd := Windows.HWND(aWinHandle);
  if not IsWindow(TargetWnd) then Exit;

  if IsIconic(TargetWnd) then
    ShowWindow(TargetWnd, SW_RESTORE)
  else
    ShowWindow(TargetWnd, SW_SHOW);

  // Raise above fullscreen browsers/apps without altering centered overlay bounds
  SetWindowPos(TargetWnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE or SWP_NOSIZE or SWP_SHOWWINDOW);

  FgWnd := GetForegroundWindow;
  CurTid := GetCurrentThreadId;
  if FgWnd <> 0 then
    FgTid := GetWindowThreadProcessId(FgWnd, nil)
  else
    FgTid := 0;

  Attached := False;
  if (FgTid <> 0) and (FgTid <> CurTid) then
    Attached := AttachThreadInput(CurTid, FgTid, True);
  try
    BringWindowToTop(TargetWnd);
    SetForegroundWindow(TargetWnd);
    Windows.SetActiveWindow(TargetWnd);
    Windows.SetFocus(TargetWnd);
  finally
    if Attached then
      AttachThreadInput(CurTid, FgTid, False);
  end;

  // Fallback 1: SwitchToThisWindow bypasses Windows foreground lock cleanly
  if GetForegroundWindow <> TargetWnd then
  begin
    WinSwitchToThisWindow(TargetWnd, True);
    SetForegroundWindow(TargetWnd);
    Windows.SetActiveWindow(TargetWnd);
    Windows.SetFocus(TargetWnd);
  end;

  // Fallback 2: Hold Alt briefly while acquiring foreground so key-up lands on our borderless overlay
  if GetForegroundWindow <> TargetWnd then
  begin
    FillChar(Inputs, SizeOf(Inputs), 0);
    Inputs[0].dwType := WIN_INPUT_KEYBOARD;
    Inputs[0].ki.wVk := WIN_VK_MENU;
    Inputs[0].ki.dwFlags := WIN_KEYEVENTF_EXTENDEDKEY;
    Inputs[1].dwType := WIN_INPUT_KEYBOARD;
    Inputs[1].ki.wVk := WIN_VK_MENU;
    Inputs[1].ki.dwFlags := WIN_KEYEVENTF_EXTENDEDKEY or WIN_KEYEVENTF_KEYUP;
    WinSendInput(1, @Inputs[0], SizeOf(TWinInput));
    BringWindowToTop(TargetWnd);
    SetForegroundWindow(TargetWnd);
    Windows.SetActiveWindow(TargetWnd);
    Windows.SetFocus(TargetWnd);
    WinSendInput(1, @Inputs[1], SizeOf(TWinInput));
  end;

  if not aKeepTopMost then
    SetWindowPos(TargetWnd, HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE or SWP_NOSIZE or SWP_SHOWWINDOW);
end;
{$ELSE}
var
  XdoExe, WmctrlExe, OutStr, PidStr, LineStr, WidHex, TargetWid: string;
  SL, Tokens: TStringList;
  I: Integer;

  function LastNonEmptyLine(const S: string): string;
  var
    Lines: TStringList;
    K: Integer;
  begin
    Result := '';
    Lines := TStringList.Create;
    try
      Lines.Text := S;
      for K := Lines.Count - 1 downto 0 do
      begin
        if Trim(Lines[K]) <> '' then
          Exit(Trim(Lines[K]));
      end;
    finally
      Lines.Free;
    end;
  end;

begin
  if (aWinHandle = 0) and (not aKeepTopMost) then ;
  if IsWaylandSession then Exit;
  PidStr := IntToStr(Int64(GetProcessID));

  XdoExe := FindDefaultExecutablePath('xdotool');
  if XdoExe <> '' then
  begin
    TargetWid := '';
    if Trim(aWindowTitle) <> '' then
    begin
      if RunCommand(XdoExe, ['search', '--onlyvisible', '--name', Trim(aWindowTitle)], OutStr, [poNoConsole]) then
        TargetWid := LastNonEmptyLine(OutStr);
    end;
    if TargetWid = '' then
    begin
      if RunCommand(XdoExe, ['search', '--onlyvisible', '--pid', PidStr], OutStr, [poNoConsole]) then
        TargetWid := LastNonEmptyLine(OutStr);
    end;
    if TargetWid <> '' then
    begin
      RunCommand(XdoExe, ['windowraise', TargetWid, 'windowactivate', TargetWid, 'windowfocus', TargetWid], OutStr, [poNoConsole]);
      Exit;
    end;
  end;

  WmctrlExe := FindDefaultExecutablePath('wmctrl');
  if WmctrlExe <> '' then
  begin
    if RunCommand(WmctrlExe, ['-lp'], OutStr, [poNoConsole]) then
    begin
      TargetWid := '';
      SL := TStringList.Create;
      Tokens := TStringList.Create;
      try
        SL.Text := OutStr;
        for I := 0 to SL.Count - 1 do
        begin
          LineStr := Trim(SL[I]);
          if LineStr = '' then Continue;
          Tokens.Clear;
          WidHex := SplitCmdLineTokens(LineStr, Tokens);
          if (Tokens.Count >= 2) and (Tokens[1] = PidStr) and (WidHex <> '') then
          begin
            TargetWid := WidHex;
            if (Trim(aWindowTitle) <> '') and (Pos(LowerCase(Trim(aWindowTitle)), LowerCase(LineStr)) > 0) then
              Break;
          end;
        end;
      finally
        Tokens.Free;
        SL.Free;
      end;
      if TargetWid <> '' then
        RunCommand(WmctrlExe, ['-i', '-a', TargetWid], OutStr, [poNoConsole]);
    end;
  end;
end;
{$ENDIF}

function IsWindowHandleForeground(aWinHandle: PtrUInt): Boolean;
{$IFDEF WINDOWS}
var
  FgWnd: Windows.HWND;
begin
  Result := False;
  if aWinHandle = 0 then Exit;
  FgWnd := GetForegroundWindow;
  Result := (FgWnd <> 0) and (PtrUInt(FgWnd) = aWinHandle);
end;
{$ELSE}
begin
  if aWinHandle = 0 then ;
  Result := False;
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
    if not IsExternalProcessAlive(aPid) then Exit;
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
  if (aPid = 0) and (aMaxWaitMs = 0) then ;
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

function ResolvePwaBrowserCmd(
  const Preferred, Fallback: string;
  OutParams: TStrings
): string;

  function TryResolveCandidate(const RawCand: string): string;
  var
    TmpParams: TStringList;
    ExeTok, Found: string;
    I: Integer;
  begin
    Result := '';
    if Trim(RawCand) = '' then Exit;
    TmpParams := TStringList.Create;
    try
      ExeTok := SplitCmdLineTokens(RawCand, TmpParams);
      if ExeTok = '' then Exit;
      if FileExists(ExeTok) then
      begin
        Result := ExeTok;
        if Assigned(OutParams) then
          for I := 0 to TmpParams.Count - 1 do
            OutParams.Add(TmpParams[I]);
        Exit;
      end;
      Found := FindDefaultExecutablePath(ExeTok);
      {$IFDEF WINDOWS}
      if (Found = '') and (ExtractFileExt(ExeTok) = '') then
        Found := FindDefaultExecutablePath(ExeTok + '.exe');
      {$ENDIF}
      if Found <> '' then
      begin
        Result := Found;
        if Assigned(OutParams) then
          for I := 0 to TmpParams.Count - 1 do
            OutParams.Add(TmpParams[I]);
      end;
    finally
      TmpParams.Free;
    end;
  end;

  {$IFDEF WINDOWS}
  function TryWinAppPath(const ExeName: string): string;
  var
    Reg: TRegistry;
    Val: string;
  begin
    Result := '';
    Reg := TRegistry.Create(KEY_READ);
    try
      Reg.RootKey := HKEY_LOCAL_MACHINE;
      if Reg.OpenKeyReadOnly('SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\' + ExeName) then
      begin
        Val := StripOuterQuotes(Reg.ReadString(''));
        Reg.CloseKey;
        if (Val <> '') and FileExists(Val) then Exit(Val);
      end;
      Reg.RootKey := HKEY_CURRENT_USER;
      if Reg.OpenKeyReadOnly('SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\' + ExeName) then
      begin
        Val := StripOuterQuotes(Reg.ReadString(''));
        Reg.CloseKey;
        if (Val <> '') and FileExists(Val) then Exit(Val);
      end;
    finally
      Reg.Free;
    end;
  end;

  function FindInstalledWindowsBrowser: string;
  const
    APP_NAMES: array[0..5] of string = (
      'chrome.exe', 'msedge.exe', 'brave.exe', 'firefox.exe', 'vivaldi.exe', 'opera.exe'
    );
  var
    PF, PF86, LocalApp, Cand: string;
    Paths: array[0..11] of string;
    I: Integer;
  begin
    Result := '';
    PF := GetEnvironmentVariable('ProgramFiles');
    PF86 := GetEnvironmentVariable('ProgramFiles(x86)');
    LocalApp := GetEnvironmentVariable('LOCALAPPDATA');

    if PF <> '' then
    begin
      Paths[0] := PF + '\Google\Chrome\Application\chrome.exe';
      Paths[4] := PF + '\Microsoft\Edge\Application\msedge.exe';
      Paths[5] := PF + '\BraveSoftware\Brave-Browser\Application\brave.exe';
      Paths[7] := PF + '\Mozilla Firefox\firefox.exe';
      Paths[10] := PF + '\Vivaldi\Application\vivaldi.exe';
    end;
    if PF86 <> '' then
    begin
      Paths[1] := PF86 + '\Google\Chrome\Application\chrome.exe';
      Paths[3] := PF86 + '\Microsoft\Edge\Application\msedge.exe';
      Paths[8] := PF86 + '\Mozilla Firefox\firefox.exe';
    end;
    if LocalApp <> '' then
    begin
      Paths[2] := LocalApp + '\Google\Chrome\Application\chrome.exe';
      Paths[6] := LocalApp + '\BraveSoftware\Brave-Browser\Application\brave.exe';
      Paths[9] := LocalApp + '\Vivaldi\Application\vivaldi.exe';
      Paths[11] := LocalApp + '\Programs\Opera\opera.exe';
    end;

    for I := 0 to High(Paths) do
      if (Paths[I] <> '') and FileExists(Paths[I]) then
        Exit(Paths[I]);

    for I := 0 to High(APP_NAMES) do
    begin
      Cand := TryWinAppPath(APP_NAMES[I]);
      if Cand <> '' then Exit(Cand);
    end;
  end;
  {$ELSE}
  function FindInstalledLinuxBrowser: string;
  const
    LINUX_BROWSERS: array[0..7] of string = (
      'chromium', 'chromium-browser', 'google-chrome', 'google-chrome-stable',
      'microsoft-edge', 'brave-browser', 'vivaldi', 'firefox'
    );
  var
    I: Integer;
    Found: string;
  begin
    Result := '';
    for I := 0 to High(LINUX_BROWSERS) do
    begin
      Found := FindDefaultExecutablePath(LINUX_BROWSERS[I]);
      if Found <> '' then Exit(Found);
    end;
  end;
  {$ENDIF}

var
  RawFallback: string;
begin
  Result := TryResolveCandidate(Preferred);
  if Result <> '' then Exit;

  Result := TryResolveCandidate(Fallback);
  if Result <> '' then Exit;

  {$IFDEF WINDOWS}
  Result := FindInstalledWindowsBrowser;
  {$ELSE}
  Result := FindInstalledLinuxBrowser;
  {$ENDIF}
  if Result <> '' then Exit;

  RawFallback := Trim(Preferred);
  if RawFallback = '' then RawFallback := Trim(Fallback);
  if RawFallback = '' then RawFallback := 'chromium';
  Result := SplitCmdLineTokens(RawFallback, OutParams);
end;

// Launches a native app or kiosk PWA and returns the running TProcess handle.
// Caller owns the returned TProcess; on launch failure the instance is freed
// automatically before the exception propagates.
function LaunchItemAndWaitGuard(
  Item: TLauncherItem;
  const DefaultBrowser: string
): TProcess;
var
  BrowserExe, WorkDir, ProfileDir: string;
  IsFlatpak, IsShellAppsFolder: Boolean;
begin
  Result := nil;
  if Item = nil then Exit;
  IsShellAppsFolder := False;

  {$IFDEF WINDOWS}
  WinAllowSetForegroundWindow(WIN_ASFW_ANY);
  {$ENDIF}

  Result := TProcess.Create(nil);
  try
    if Item.Kind = likPWA then
    begin
      BrowserExe := ResolvePwaBrowserCmd(Item.PwaBrowser, DefaultBrowser, Result.Parameters);
      Result.Executable := BrowserExe;
      IsFlatpak := (Pos('flatpak', LowerCase(BrowserExe)) > 0) or
                   (Pos('flatpak', LowerCase(Item.PwaBrowser)) > 0) or
                   ((Trim(Item.PwaBrowser) = '') and (Pos('flatpak', LowerCase(DefaultBrowser)) > 0));

      if IsGeckoBrowserCmd(BrowserExe + ' ' + Result.Parameters.Text) then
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
          Result.Parameters.Add('--profile-directory=Default');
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

    if Trim(Result.Executable) = '' then
      raise Exception.Create('Executable or browser not found');

    WorkDir := ExtractFileDir(Result.Executable);
    if (WorkDir <> '') and DirectoryExists(WorkDir) then
      Result.CurrentDirectory := WorkDir;

    // Strip AppImage Qt5/linker overrides so host Qt6/GTK apps & browsers run cleanly
    SanitizeAppImageChildEnvironment(Result);

    Result.ShowWindow := swoShowNormal;
    Result.Execute;

    {$IFDEF WINDOWS}
    if Result.ProcessID > 0 then
      WinAllowSetForegroundWindow(DWORD(Result.ProcessID));
    WinAllowSetForegroundWindow(WIN_ASFW_ANY);
    {$ENDIF}
  except
    on E: Exception do
    begin
      LogDiag('ERROR', 'LaunchItemAndWaitGuard failed for "' + Item.Title + '": ' + E.Message);
      // Prevent leaking TProcess if ResolvePwaBrowserCmd or Result.Execute raises
      FreeAndNil(Result);
      raise;
    end;
  end;
end;

procedure TerminateExternalProcessTree(
  Proc: TProcess;
  const RawCommandLine: string
);
var
  KillProc: TProcess;
  Tokens: TStringList;
  I, WaitMs: Integer;
  FlatpakAppId: string;
  {$IFDEF WINDOWS}
  ProcWnd: PtrUInt;
  {$ENDIF}
begin
  {$IFDEF WINDOWS}
  if Assigned(Proc) and (Proc.ProcessID > 0) then
  begin
    // 1. Graceful shutdown FIRST (WM_CLOSE) so browsers (Chrome/Edge/Firefox) flush
    //    SQLite login cookies, Local State, and session storage to disk before exiting.
    ProcWnd := FindProcessWindowHandle(Proc.ProcessID);
    if ProcWnd <> 0 then
      CloseExternalWindowHandle(ProcWnd);

    KillProc := TProcess.Create(nil);
    try
      try
        KillProc.Executable := 'taskkill';
        KillProc.Parameters.Add('/PID');
        KillProc.Parameters.Add(IntToStr(Proc.ProcessID));
        KillProc.Parameters.Add('/T');
        KillProc.Options := [poWaitOnExit, poNoConsole];
        KillProc.Execute;
      except
      end;
    finally
      KillProc.Free;
    end;

    // Give the browser/app up to 3 seconds to commit cookies/settings and exit cleanly
    WaitMs := 0;
    while (WaitMs < 3000) and IsExternalProcessAlive(Proc.ProcessID) do
    begin
      Sleep(100);
      Inc(WaitMs, 100);
    end;

    // 2. Force-kill ONLY if the process is still hung after graceful close timeout
    if IsExternalProcessAlive(Proc.ProcessID) then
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
  end;
  {$ELSE}
  // 1. Send SIGTERM to the main browser/app process FIRST (do NOT kill child NetworkService
  //    processes prematurely so Chromium/Firefox can flush login cookies to disk).
  if Assigned(Proc) and (Proc.ProcessID > 0) then
  begin
    try
      if Proc.Running then Proc.Terminate(0);
    except
    end;
    WaitMs := 0;
    while (WaitMs < 3000) and Proc.Running do
    begin
      Sleep(100);
      Inc(WaitMs, 100);
    end;
  end;

  // 2. Fallback for Flatpak apps that did not exit after graceful SIGTERM
  if Pos('flatpak', LowerCase(RawCommandLine)) > 0 then
  begin
    if (not Assigned(Proc)) or Proc.Running then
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
  end;

  // 3. Force-kill ONLY if the process is still alive after the 3-second graceful timeout
  if Assigned(Proc) and (Proc.ProcessID > 0) and Proc.Running then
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
    Sleep(250);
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
end;

procedure MinimizeLauncherWindowNoActivate(aWinHandle: PtrUInt);
begin
  {$IFDEF WINDOWS}
  if (aWinHandle <> 0) and IsWindow(Windows.HWND(aWinHandle)) and (not IsIconic(Windows.HWND(aWinHandle))) then
    ShowWindow(Windows.HWND(aWinHandle), SW_SHOWMINNOACTIVE);
  {$ELSE}
  if aWinHandle = 0 then ;
  {$ENDIF}
end;

procedure BringExternalWindowToForeground(aWnd: PtrUInt);
{$IFDEF WINDOWS}
var
  TargetWnd: Windows.HWND;
begin
  if aWnd = 0 then Exit;
  TargetWnd := Windows.HWND(aWnd);
  if not IsWindow(TargetWnd) then Exit;
  WinAllowSetForegroundWindow(WIN_ASFW_ANY);
  if IsIconic(TargetWnd) then
    ShowWindow(TargetWnd, SW_RESTORE)
  else
    ShowWindow(TargetWnd, SW_SHOW);
  BringWindowToTop(TargetWnd);
  SetForegroundWindow(TargetWnd);
end;
{$ELSE}
begin
  if aWnd = 0 then ;
end;
{$ENDIF}

procedure SnapshotVisibleTopLevelWindows(aLauncherHandle: PtrUInt; out aWnds: TPtrUIntArray);
{$IFDEF WINDOWS}
var
  State: TEnumSnapshotState;
begin
  SetLength(aWnds, 0);
  State := Default(TEnumSnapshotState);
  State.LauncherHandle := aLauncherHandle;
  State.CurPid := GetCurrentProcessId;
  WinEnumWindows(@EnumSnapshotWindowsCallback, LPARAM(PtrUInt(@State)));
  SetLength(State.Wnds, State.Count);
  aWnds := State.Wnds;
end;
{$ELSE}
begin
  if aLauncherHandle = 0 then ;
  SetLength(aWnds, 0);
end;
{$ENDIF}

function IsWindowInSnapshot(aWnd: PtrUInt; const aWnds: TPtrUIntArray): Boolean;
var
  I: Integer;
begin
  Result := False;
  if aWnd = 0 then Exit;
  for I := 0 to High(aWnds) do
    if aWnds[I] = aWnd then
      Exit(True);
end;

function FindProcessWindowHandle(aPid: Integer): PtrUInt;
{$IFDEF WINDOWS}
var
  State: TEnumProcWinState;
begin
  Result := 0;
  if aPid <= 0 then Exit;
  State.TargetPid := DWORD(aPid);
  State.FoundWnd := 0;
  WinEnumWindows(@EnumProcWindowCallback, LPARAM(PtrUInt(@State)));
  Result := PtrUInt(State.FoundWnd);
end;
{$ELSE}
begin
  if aPid = 0 then ;
  Result := 0;
end;
{$ENDIF}

function FindNewExternalWindowHandle(aLauncherHandle: PtrUInt; const aPreLaunchWnds: TPtrUIntArray): PtrUInt;
{$IFDEF WINDOWS}
var
  FgWnd: Windows.HWND;
  State: TEnumNewWinState;
begin
  Result := 0;
  FgWnd := GetForegroundWindow;
  if IsTrackableExternalWindow(FgWnd, aLauncherHandle, False) and
     (not IsWndInArray(PtrUInt(FgWnd), aPreLaunchWnds)) then
    Exit(PtrUInt(FgWnd));

  State := Default(TEnumNewWinState);
  State.LauncherHandle := aLauncherHandle;
  State.PreLaunchWnds := aPreLaunchWnds;
  State.FoundWnd := 0;
  WinEnumWindows(@EnumNewExternalWindowCallback, LPARAM(PtrUInt(@State)));
  Result := PtrUInt(State.FoundWnd);
end;
{$ELSE}
begin
  if (aLauncherHandle = 0) and (Length(aPreLaunchWnds) = 0) then ;
  Result := 0;
end;
{$ENDIF}

function GetActiveExternalWindowIfTrackable(aLauncherHandle: PtrUInt): PtrUInt;
{$IFDEF WINDOWS}
var
  FgWnd: Windows.HWND;
begin
  Result := 0;
  FgWnd := GetForegroundWindow;
  if IsTrackableExternalWindow(FgWnd, aLauncherHandle, False) then
    Result := PtrUInt(FgWnd);
end;
{$ELSE}
begin
  if aLauncherHandle = 0 then ;
  Result := 0;
end;
{$ENDIF}

function GetWindowPid(aWnd: PtrUInt): Integer;
{$IFDEF WINDOWS}
var
  Pid: DWORD;
begin
  Result := 0;
  if (aWnd = 0) or (not IsWindow(Windows.HWND(aWnd))) then Exit;
  Pid := 0;
  GetWindowThreadProcessId(Windows.HWND(aWnd), @Pid);
  Result := Integer(Pid);
end;
{$ELSE}
begin
  if aWnd = 0 then ;
  Result := 0;
end;
{$ENDIF}

function FindLiveChildProcessId(aParentPid: Integer): Integer;
{$IFDEF WINDOWS}
const
  TH32CS_SNAPPROCESS = $00000002;
var
  Snap: THandle;
  PE: TWinProcessEntry32W;
  CurPid: DWORD;
  ExeLow: string;
begin
  Result := 0;
  if aParentPid <= 0 then Exit;
  CurPid := GetCurrentProcessId;
  Snap := WinCreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (Snap = 0) or (Snap = INVALID_HANDLE_VALUE) then Exit;
  try
    FillChar(PE, SizeOf(PE), 0);
    PE.dwSize := SizeOf(PE);
    if WinProcess32FirstW(Snap, PE) then
    begin
      repeat
        if (PE.th32ParentProcessID = DWORD(aParentPid)) and
           (PE.th32ProcessID <> 0) and
           (PE.th32ProcessID <> CurPid) and
           (PE.th32ProcessID <> DWORD(aParentPid)) then
        begin
          ExeLow := LowerCase(UTF8Encode(WideString(PWideChar(@PE.szExeFile[0]))));
          if (ExeLow <> 'conhost.exe') and
             (ExeLow <> 'werfault.exe') and
             (ExeLow <> 'crashpad_handler.exe') and
             IsExternalProcessAlive(Integer(PE.th32ProcessID)) then
          begin
            Result := Integer(PE.th32ProcessID);
            Break;
          end;
        end;
      until not WinProcess32NextW(Snap, PE);
    end;
  finally
    CloseHandle(Snap);
  end;
end;
{$ELSE}
begin
  if aParentPid = 0 then ;
  Result := 0;
end;
{$ENDIF}

function CaptureActiveExternalWindowHandle(aLauncherHandle: PtrUInt): PtrUInt;
{$IFDEF WINDOWS}
var
  FgWnd: Windows.HWND;
begin
  Result := 0;
  FgWnd := GetForegroundWindow;
  if IsTrackableExternalWindow(FgWnd, aLauncherHandle, False) then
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
  Result := IsWindow(TargetWnd) and
            IsWindowVisible(TargetWnd) and
            (not IsIconic(TargetWnd)) and
            (not IsWindowCloaked(TargetWnd));
end;
{$ELSE}
begin
  if aWnd = 0 then ;
  Result := False;
end;
{$ENDIF}

function IsExternalWindowMinimized(aWnd: PtrUInt): Boolean;
{$IFDEF WINDOWS}
var
  TargetWnd: Windows.HWND;
begin
  if aWnd = 0 then Exit(False);
  TargetWnd := Windows.HWND(aWnd);
  Result := IsWindow(TargetWnd) and IsIconic(TargetWnd);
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
  AttachedFg, AttachedTarget: Boolean;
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
  AttachedFg := False;
  AttachedTarget := False;

  if (FgTid <> 0) and (FgTid <> CurTid) then
    AttachedFg := AttachThreadInput(CurTid, FgTid, True);
  // Avoid double-attaching the same thread when foreground and target share a TID
  if (TargetTid <> 0) and (TargetTid <> CurTid) and (TargetTid <> FgTid) then
    AttachedTarget := AttachThreadInput(CurTid, TargetTid, True);
  try
    BringWindowToTop(TargetWnd);
    SetForegroundWindow(TargetWnd);
  finally
    if AttachedTarget then
      AttachThreadInput(CurTid, TargetTid, False);
    if AttachedFg then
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
    except
      Result := False;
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
    except
      Result := False;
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
    try
      SL.LoadFromFile(aFile);
      for I := 0 to SL.Count - 1 do
      begin
        Line := LowerCase(StringReplace(Trim(SL[I]), ' ', '', [rfReplaceAll]));
        if (Line = 'hidden=true') or (Line = 'x-gnome-autostart-enabled=false') then
          Exit(True);
      end;
    except
      Result := False;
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
      except
        Result := False;
      end;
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
        try
          SL.Add('[Desktop Entry]');
          SL.Add('Type=Application');
          SL.Add('Name=PlayOnTV');
          SL.Add('Exec=' + GetLinuxAutostartExecLine);
          SL.Add('Hidden=true');
          SL.Add('X-GNOME-Autostart-enabled=false');
          SL.SaveToFile(UserFile);
          Result := True;
        except
          Result := False;
        end;
      finally
        SL.Free;
      end;
    end
    else
    begin
      try
        if FileExists(UserFile) then DeleteFile(UserFile);
        Result := True;
      except
        Result := False;
      end;
    end;
  end;
end;
{$ENDIF}

function IsNetworkConnected: Boolean;
{$IFDEF WINDOWS}
type
  TInternetGetConnectedStateFunc = function(lpdwFlags: PDWORD; dwReserved: DWORD): LongBool; stdcall;
var
  Lib: Windows.HMODULE;
  Fn: TInternetGetConnectedStateFunc;
  Flags: DWORD;
begin
  Result := False;
  Lib := LoadLibrary('wininet.dll');
  if Lib = 0 then Exit;
  try
    Pointer(Fn) := GetProcAddress(Lib, 'InternetGetConnectedState');
    if Assigned(Fn) then
    begin
      Flags := 0;
      Result := Fn(@Flags, 0);
    end;
  finally
    FreeLibrary(Lib);
  end;
end;
{$ELSE}
var
  SR: TSearchRec;
  SL: TStringList;
  StatePath, CarrierPath, ValStr: string;
begin
  Result := False;
  if FindFirst('/sys/class/net/*', faAnyFile, SR) = 0 then
  try
    SL := TStringList.Create;
    try
      repeat
        if (SR.Name = '.') or (SR.Name = '..') or (SR.Name = 'lo') then Continue;
        StatePath := '/sys/class/net/' + SR.Name + '/operstate';
        if FileExists(StatePath) then
        begin
          try
            SL.LoadFromFile(StatePath);
            ValStr := LowerCase(Trim(SL.Text));
            if ValStr = 'up' then Exit(True);
          except
          end;
        end;
        CarrierPath := '/sys/class/net/' + SR.Name + '/carrier';
        if FileExists(CarrierPath) then
        begin
          try
            SL.LoadFromFile(CarrierPath);
            if Trim(SL.Text) = '1' then Exit(True);
          except
          end;
        end;
      until FindNext(SR) <> 0;
    finally
      SL.Free;
    end;
  finally
    FindClose(SR);
  end;
end;
{$ENDIF}

function ExecuteSystemPower(aAction: TPowerAction): Boolean;
{$IFDEF WINDOWS}
type
  TSetSuspendStateFunc = function(Hibernate, ForceCritical, DisableWakeEvent: LongBool): LongBool; stdcall;
var
  hToken: THandle;
  tkp: TTokenPrivileges;
  ReturnLength: DWORD;
  Flags: UINT;
  PowrLib: Windows.HMODULE;
  SetSuspendFn: TSetSuspendStateFunc;
begin
  Result := False;
  if aAction = paCloseApp then Exit(True);

  // Release screensaver/display-sleep inhibitor before suspending or shutting down
  SetScreenSaverInhibit(False);

  if aAction = paSleep then
  begin
    PowrLib := LoadLibrary('powrprof.dll');
    if PowrLib <> 0 then
    try
      Pointer(SetSuspendFn) := GetProcAddress(PowrLib, 'SetSuspendState');
      if Assigned(SetSuspendFn) then
        Result := SetSuspendFn(False, False, False);
    finally
      FreeLibrary(PowrLib);
    end;
    Exit;
  end;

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
  PowerBin, Verb: string;
begin
  Result := False;
  if aAction = paCloseApp then Exit(True);

  // Release idle inhibitor first so systemd-logind / desktop allows suspend or poweroff
  SetScreenSaverInhibit(False);

  if aAction = paSleep then Verb := 'suspend'
  else if aAction = paReboot then Verb := 'reboot'
  else Verb := 'poweroff';

  PowerBin := FindDefaultExecutablePath('systemctl');
  if PowerBin = '' then
    PowerBin := FindDefaultExecutablePath('loginctl');
  if PowerBin = '' then
    PowerBin := 'systemctl';

  Proc := TProcess.Create(nil);
  try
    try
      Proc.Executable := PowerBin;
      Proc.Parameters.Add(Verb);
      SanitizeAppImageChildEnvironment(Proc);
      Proc.Options := [poNoConsole];
      Proc.Execute;
      Result := True;
    except
      // Fail gracefully on non-systemd distributions or restricted environments
      Result := False;
    end;
  finally
    Proc.Free;
  end;
end;
{$ENDIF}

{$IFDEF WINDOWS}
var
  GInstanceMutex: THandle = 0;

function AcquireSingleInstanceLock: Boolean;
begin
  Result := True;
  if GInstanceMutex <> 0 then Exit;
  // Local\ namespace keeps lock per interactive user session; nil security
  // attributes guarantee bInheritHandle = False so child apps never inherit it.
  GInstanceMutex := CreateMutexW(nil, True, PWideChar(WideString('Local\PlayOnTV_SingleInstance_Mutex')));
  if GInstanceMutex = 0 then Exit(True);
  if GetLastError = ERROR_ALREADY_EXISTS then
  begin
    CloseHandle(GInstanceMutex);
    GInstanceMutex := 0;
    Exit(False);
  end;
end;

procedure ReleaseSingleInstanceLock;
begin
  if GInstanceMutex <> 0 then
  begin
    ReleaseMutex(GInstanceMutex);
    CloseHandle(GInstanceMutex);
    GInstanceMutex := 0;
  end;
end;

procedure SanitizeAppImageChildEnvironment(Proc: TProcess);
begin
  // Not applicable on Windows
  if Proc = nil then Exit;
end;
{$ELSE}
const
  UNIX_FD_CLOEXEC = 1;
  UNIX_LOCK_EX = 2;
  UNIX_LOCK_NB = 4;
  UNIX_LOCK_UN = 8;

var
  GInstanceLockFD: LongInt = -1;

// Acquires a non-blocking kernel flock on ~/.config/PlayOnTV/playontv.lock.
// Sets FD_CLOEXEC so launched games/browsers never inherit the lock descriptor.
function AcquireSingleInstanceLock: Boolean;
var
  LockDir, LockPath: string;
  FdFlags: LongInt;
begin
  Result := True;
  if GInstanceLockFD >= 0 then Exit;
  try
    LockDir := ExcludeTrailingPathDelimiter(GetUserDataDir);
    if LockDir <> '' then ForceDirectories(LockDir);
    LockPath := IncludeTrailingPathDelimiter(GetUserDataDir) + 'playontv.lock';
    GInstanceLockFD := FpOpen(LockPath, O_Creat or O_RdWr, &600);
    if GInstanceLockFD < 0 then Exit(True); // Fail-open on read-only filesystem
    if FpFlock(GInstanceLockFD, UNIX_LOCK_EX or UNIX_LOCK_NB) <> 0 then
    begin
      FpClose(GInstanceLockFD);
      GInstanceLockFD := -1;
      Exit(False);
    end;
    FdFlags := FpFcntl(GInstanceLockFD, F_GetFd);
    if FdFlags >= 0 then
      FpFcntl(GInstanceLockFD, F_SetFd, FdFlags or UNIX_FD_CLOEXEC);
  except
    Result := True;
  end;
end;

procedure ReleaseSingleInstanceLock;
begin
  if GInstanceLockFD >= 0 then
  begin
    FpFlock(GInstanceLockFD, UNIX_LOCK_UN);
    FpClose(GInstanceLockFD);
    GInstanceLockFD := -1;
  end;
end;

// When running inside a PlayOnTV AppImage, restores LD_LIBRARY_PATH and Qt5
// plugin variables back to their pre-AppRun host values for child processes so
// host Qt6/GTK/Electron apps and system browsers never load PlayOnTV's Qt5 libs.
procedure SanitizeAppImageChildEnvironment(Proc: TProcess);
const
  RESTORE_KEYS: array[0..3] of string = (
    'LD_LIBRARY_PATH',
    'QT_PLUGIN_PATH',
    'QT_QPA_PLATFORM_PLUGIN_PATH',
    'QT_QPA_PLATFORM'
  );
var
  InAppImage, AppDirVal, Entry, Key, Val, OrigVal, CleanLd: string;
  I, K, EqPos: Integer;
  IsManaged: Boolean;

  function StripAppDirFromColonList(const RawList, PrefixDir: string): string;
  var
    Parts: TStringList;
    Idx: Integer;
    Item: string;
  begin
    Result := '';
    if RawList = '' then Exit;
    Parts := TStringList.Create;
    try
      Parts.StrictDelimiter := True;
      Parts.Delimiter := ':';
      Parts.DelimitedText := RawList;
      for Idx := 0 to Parts.Count - 1 do
      begin
        Item := Trim(Parts[Idx]);
        if Item = '' then Continue;
        if (PrefixDir <> '') and (Pos(PrefixDir, Item) = 1) then Continue;
        if Result <> '' then Result := Result + ':';
        Result := Result + Item;
      end;
    finally
      Parts.Free;
    end;
  end;

begin
  if Proc = nil then Exit;
  InAppImage := Trim(SysUtils.GetEnvironmentVariable('PLAYONTV_IN_APPIMAGE'));
  AppDirVal := ExcludeTrailingPathDelimiter(Trim(SysUtils.GetEnvironmentVariable('APPDIR')));
  if (InAppImage <> '1') and (AppDirVal = '') and (Trim(SysUtils.GetEnvironmentVariable('APPIMAGE')) = '') then
    Exit;

  Proc.Environment.Clear;
  for I := 1 to GetEnvironmentVariableCount do
  begin
    Entry := GetEnvironmentString(I);
    EqPos := Pos('=', Entry);
    if EqPos <= 1 then Continue;
    Key := Copy(Entry, 1, EqPos - 1);
    Val := Copy(Entry, EqPos + 1, Length(Entry));

    // Never leak internal AppImage/PlayOnTV helper variables to launched child apps
    if (Key = 'PLAYONTV_IN_APPIMAGE') or (Pos('PLAYONTV_ORIG_', Key) = 1) or
       (Key = 'APPIMAGE') or (Key = 'APPDIR') or (Key = 'ARGV0') then
      Continue;

    IsManaged := False;
    for K := 0 to High(RESTORE_KEYS) do
      if Key = RESTORE_KEYS[K] then
      begin
        IsManaged := True;
        Break;
      end;
    if IsManaged then Continue;

    Proc.Environment.Add(Key + '=' + Val);
  end;

  for K := 0 to High(RESTORE_KEYS) do
  begin
    Key := RESTORE_KEYS[K];
    if InAppImage = '1' then
    begin
      OrigVal := SysUtils.GetEnvironmentVariable('PLAYONTV_ORIG_' + Key);
      if (OrigVal <> '') and (OrigVal <> '__UNSET__') then
        Proc.Environment.Add(Key + '=' + OrigVal);
    end
    else
    begin
      // Fallback when running under a generic AppRun without PLAYONTV_ORIG_* snapshots
      Val := SysUtils.GetEnvironmentVariable(Key);
      if Key = 'LD_LIBRARY_PATH' then
      begin
        CleanLd := StripAppDirFromColonList(Val, AppDirVal);
        if CleanLd <> '' then
          Proc.Environment.Add(Key + '=' + CleanLd);
      end
      else if (Val <> '') and ((AppDirVal = '') or (Pos(AppDirVal, Val) <> 1)) then
        Proc.Environment.Add(Key + '=' + Val);
    end;
  end;
end;
{$ENDIF}

{$IFDEF WINDOWS}
const
  WIN_ES_CONTINUOUS = DWORD($80000000);
  WIN_ES_SYSTEM_REQUIRED = DWORD($00000001);
  WIN_ES_DISPLAY_REQUIRED = DWORD($00000002);

function WinSetThreadExecutionState(esFlags: DWORD): DWORD; stdcall;
  external 'kernel32.dll' name 'SetThreadExecutionState';

var
  GScreenInhibitActive: Boolean = False;

// Prevents Windows screensaver and display/system idle sleep while PlayOnTV is active.
procedure SetScreenSaverInhibit(aEnable: Boolean);
begin
  GScreenInhibitActive := aEnable;
  try
    if aEnable then
      WinSetThreadExecutionState(WIN_ES_CONTINUOUS or WIN_ES_SYSTEM_REQUIRED or WIN_ES_DISPLAY_REQUIRED)
    else
      WinSetThreadExecutionState(WIN_ES_CONTINUOUS);
  except
  end;
end;

procedure PulseScreenSaverKeepAlive;
begin
  if not GScreenInhibitActive then Exit;
  try
    WinSetThreadExecutionState(WIN_ES_CONTINUOUS or WIN_ES_SYSTEM_REQUIRED or WIN_ES_DISPLAY_REQUIRED);
  except
  end;
end;
{$ELSE}
const
  DBUS_BUS_SESSION = 0;
  DBUS_TYPE_UINT32 = Ord('u');
  DBUS_TYPE_STRING = Ord('s');

type
  TX11OpenDisplayFn = function(DisplayName: PChar): Pointer; cdecl;
  TX11CloseDisplayFn = function(Display: Pointer): LongInt; cdecl;
  TX11ResetScreenSaverFn = function(Display: Pointer): LongInt; cdecl;
  TX11FlushFn = function(Display: Pointer): LongInt; cdecl;

  TDBusErrorInitFn = procedure(Err: Pointer); cdecl;
  TDBusErrorIsSetFn = function(Err: Pointer): LongBool; cdecl;
  TDBusErrorFreeFn = procedure(Err: Pointer); cdecl;
  TDBusBusGetPrivateFn = function(BusType: LongInt; Err: Pointer): Pointer; cdecl;
  TDBusConnSetExitFn = procedure(Conn: Pointer; ExitOnDisconnect: LongBool); cdecl;
  TDBusConnIsConnectedFn = function(Conn: Pointer): LongBool; cdecl;
  TDBusConnReadWriteFn = function(Conn: Pointer; TimeoutMs: LongInt): LongBool; cdecl;
  TDBusConnSendBlockFn = function(Conn, Msg: Pointer; TimeoutMs: LongInt; Err: Pointer): Pointer; cdecl;
  TDBusConnSendFn = function(Conn, Msg, Serial: Pointer): LongBool; cdecl;
  TDBusConnFlushFn = procedure(Conn: Pointer); cdecl;
  TDBusConnCloseFn = procedure(Conn: Pointer); cdecl;
  TDBusConnUnrefFn = procedure(Conn: Pointer); cdecl;
  TDBusMsgNewCallFn = function(BusName, Path, Iface, Method: PChar): Pointer; cdecl;
  TDBusMsgIterInitAppendFn = procedure(Msg, Iter: Pointer); cdecl;
  TDBusMsgIterAppendBasicFn = function(Iter: Pointer; ArgType: LongInt; Value: Pointer): LongBool; cdecl;
  TDBusMsgIterInitFn = function(Msg, Iter: Pointer): LongBool; cdecl;
  TDBusMsgIterGetTypeFn = function(Iter: Pointer): LongInt; cdecl;
  TDBusMsgIterGetBasicFn = procedure(Iter, Value: Pointer); cdecl;
  TDBusMsgUnrefFn = procedure(Msg: Pointer); cdecl;

var
  GScreenInhibitActive: Boolean = False;
  GInhibitProc: TProcess = nil;
  GKeepAliveProc: TProcess = nil;

  // Dynamic X11 screensaver / DPMS handle
  GX11InhibitLib: TLibHandle = NilHandle;
  GX11OpenDisplay: TX11OpenDisplayFn = nil;
  GX11CloseDisplay: TX11CloseDisplayFn = nil;
  GX11ResetScreenSaver: TX11ResetScreenSaverFn = nil;
  GX11Flush: TX11FlushFn = nil;
  GX11LoadTried: Boolean = False;

  // Dynamic libdbus-1 persistent session inhibitor (GNOME / KDE / Xfce / Wayland / X11)
  GDBusLib: TLibHandle = NilHandle;
  GDBusLoadTried: Boolean = False;
  GDBusReady: Boolean = False;
  GDBusConn: Pointer = nil;
  GDBusHasCookieSS: Boolean = False;
  GDBusCookieSS: LongWord = 0;
  GDBusHasCookieGnome: Boolean = False;
  GDBusCookieGnome: LongWord = 0;
  GDBusHasCookiePM: Boolean = False;
  GDBusCookiePM: LongWord = 0;

  GDBusErrorInit: TDBusErrorInitFn = nil;
  GDBusErrorIsSet: TDBusErrorIsSetFn = nil;
  GDBusErrorFree: TDBusErrorFreeFn = nil;
  GDBusBusGetPrivate: TDBusBusGetPrivateFn = nil;
  GDBusConnSetExit: TDBusConnSetExitFn = nil;
  GDBusConnIsConnected: TDBusConnIsConnectedFn = nil;
  GDBusConnReadWrite: TDBusConnReadWriteFn = nil;
  GDBusConnSendBlock: TDBusConnSendBlockFn = nil;
  GDBusConnSend: TDBusConnSendFn = nil;
  GDBusConnFlush: TDBusConnFlushFn = nil;
  GDBusConnClose: TDBusConnCloseFn = nil;
  GDBusConnUnref: TDBusConnUnrefFn = nil;
  GDBusMsgNewCall: TDBusMsgNewCallFn = nil;
  GDBusMsgIterInitAppend: TDBusMsgIterInitAppendFn = nil;
  GDBusMsgIterAppendBasic: TDBusMsgIterAppendBasicFn = nil;
  GDBusMsgIterInit: TDBusMsgIterInitFn = nil;
  GDBusMsgIterGetType: TDBusMsgIterGetTypeFn = nil;
  GDBusMsgIterGetBasic: TDBusMsgIterGetBasicFn = nil;
  GDBusMsgUnref: TDBusMsgUnrefFn = nil;

procedure EnsureX11ScreenSaverLoaded;
begin
  if GX11LoadTried then Exit;
  GX11LoadTried := True;
  GX11InhibitLib := LoadLibrary('libX11.so.6');
  if GX11InhibitLib = NilHandle then
    GX11InhibitLib := LoadLibrary('libX11.so');
  if GX11InhibitLib <> NilHandle then
  begin
    Pointer(GX11OpenDisplay) := GetProcedureAddress(GX11InhibitLib, 'XOpenDisplay');
    Pointer(GX11CloseDisplay) := GetProcedureAddress(GX11InhibitLib, 'XCloseDisplay');
    Pointer(GX11ResetScreenSaver) := GetProcedureAddress(GX11InhibitLib, 'XResetScreenSaver');
    Pointer(GX11Flush) := GetProcedureAddress(GX11InhibitLib, 'XFlush');
  end;
end;

procedure EnsureDBusLoaded;
begin
  if GDBusLoadTried then Exit;
  GDBusLoadTried := True;
  GDBusLib := LoadLibrary('libdbus-1.so.3');
  if GDBusLib = NilHandle then
    GDBusLib := LoadLibrary('libdbus-1.so');
  if GDBusLib = NilHandle then Exit;

  Pointer(GDBusErrorInit) := GetProcedureAddress(GDBusLib, 'dbus_error_init');
  Pointer(GDBusErrorIsSet) := GetProcedureAddress(GDBusLib, 'dbus_error_is_set');
  Pointer(GDBusErrorFree) := GetProcedureAddress(GDBusLib, 'dbus_error_free');
  Pointer(GDBusBusGetPrivate) := GetProcedureAddress(GDBusLib, 'dbus_bus_get_private');
  Pointer(GDBusConnSetExit) := GetProcedureAddress(GDBusLib, 'dbus_connection_set_exit_on_disconnect');
  Pointer(GDBusConnIsConnected) := GetProcedureAddress(GDBusLib, 'dbus_connection_get_is_connected');
  Pointer(GDBusConnReadWrite) := GetProcedureAddress(GDBusLib, 'dbus_connection_read_write');
  Pointer(GDBusConnSendBlock) := GetProcedureAddress(GDBusLib, 'dbus_connection_send_with_reply_and_block');
  Pointer(GDBusConnSend) := GetProcedureAddress(GDBusLib, 'dbus_connection_send');
  Pointer(GDBusConnFlush) := GetProcedureAddress(GDBusLib, 'dbus_connection_flush');
  Pointer(GDBusConnClose) := GetProcedureAddress(GDBusLib, 'dbus_connection_close');
  Pointer(GDBusConnUnref) := GetProcedureAddress(GDBusLib, 'dbus_connection_unref');
  Pointer(GDBusMsgNewCall) := GetProcedureAddress(GDBusLib, 'dbus_message_new_method_call');
  Pointer(GDBusMsgIterInitAppend) := GetProcedureAddress(GDBusLib, 'dbus_message_iter_init_append');
  Pointer(GDBusMsgIterAppendBasic) := GetProcedureAddress(GDBusLib, 'dbus_message_iter_append_basic');
  Pointer(GDBusMsgIterInit) := GetProcedureAddress(GDBusLib, 'dbus_message_iter_init');
  Pointer(GDBusMsgIterGetType) := GetProcedureAddress(GDBusLib, 'dbus_message_iter_get_arg_type');
  Pointer(GDBusMsgIterGetBasic) := GetProcedureAddress(GDBusLib, 'dbus_message_iter_get_basic');
  Pointer(GDBusMsgUnref) := GetProcedureAddress(GDBusLib, 'dbus_message_unref');

  GDBusReady :=
    Assigned(GDBusErrorInit) and Assigned(GDBusErrorIsSet) and Assigned(GDBusErrorFree) and
    Assigned(GDBusBusGetPrivate) and Assigned(GDBusConnSetExit) and Assigned(GDBusConnIsConnected) and
    Assigned(GDBusConnReadWrite) and Assigned(GDBusConnSendBlock) and Assigned(GDBusConnSend) and
    Assigned(GDBusConnFlush) and Assigned(GDBusConnClose) and Assigned(GDBusConnUnref) and
    Assigned(GDBusMsgNewCall) and Assigned(GDBusMsgIterInitAppend) and
    Assigned(GDBusMsgIterAppendBasic) and Assigned(GDBusMsgIterInit) and
    Assigned(GDBusMsgIterGetType) and Assigned(GDBusMsgIterGetBasic) and Assigned(GDBusMsgUnref);
end;

function DBusCallInhibit2Str(Conn: Pointer; const Dest, Path, Iface: string; out Cookie: LongWord): Boolean;
var
  Msg, Reply: Pointer;
  ErrBuf: array[0..63] of Byte;
  IterBuf: array[0..127] of Byte;
  AppName, ReasonStr: PChar;
begin
  Result := False;
  Cookie := 0;
  if (Conn = nil) or (not GDBusReady) then Exit;
  Msg := GDBusMsgNewCall(PChar(Dest), PChar(Path), PChar(Iface), PChar('Inhibit'));
  if Msg = nil then Exit;
  FillChar(ErrBuf, SizeOf(ErrBuf), 0);
  FillChar(IterBuf, SizeOf(IterBuf), 0);
  GDBusErrorInit(@ErrBuf[0]);
  try
    GDBusMsgIterInitAppend(Msg, @IterBuf[0]);
    AppName := PChar('PlayOnTV');
    ReasonStr := PChar('PlayOnTV media session active');
    GDBusMsgIterAppendBasic(@IterBuf[0], DBUS_TYPE_STRING, @AppName);
    GDBusMsgIterAppendBasic(@IterBuf[0], DBUS_TYPE_STRING, @ReasonStr);
    Reply := GDBusConnSendBlock(Conn, Msg, 1200, @ErrBuf[0]);
    if Reply <> nil then
    begin
      try
        FillChar(IterBuf, SizeOf(IterBuf), 0);
        if GDBusMsgIterInit(Reply, @IterBuf[0]) and
           (GDBusMsgIterGetType(@IterBuf[0]) = DBUS_TYPE_UINT32) then
        begin
          GDBusMsgIterGetBasic(@IterBuf[0], @Cookie);
          Result := True;
        end;
      finally
        GDBusMsgUnref(Reply);
      end;
    end;
  finally
    GDBusErrorFree(@ErrBuf[0]);
    GDBusMsgUnref(Msg);
  end;
end;

function DBusCallInhibitGnome(Conn: Pointer; out Cookie: LongWord): Boolean;
var
  Msg, Reply: Pointer;
  ErrBuf: array[0..63] of Byte;
  IterBuf: array[0..127] of Byte;
  AppId, ReasonStr: PChar;
  TopXid, Flags: LongWord;
begin
  Result := False;
  Cookie := 0;
  if (Conn = nil) or (not GDBusReady) then Exit;
  Msg := GDBusMsgNewCall(
    PChar('org.gnome.SessionManager'),
    PChar('/org/gnome/SessionManager'),
    PChar('org.gnome.SessionManager'),
    PChar('Inhibit')
  );
  if Msg = nil then Exit;
  FillChar(ErrBuf, SizeOf(ErrBuf), 0);
  FillChar(IterBuf, SizeOf(IterBuf), 0);
  GDBusErrorInit(@ErrBuf[0]);
  try
    GDBusMsgIterInitAppend(Msg, @IterBuf[0]);
    AppId := PChar('PlayOnTV');
    TopXid := 0;
    ReasonStr := PChar('PlayOnTV media session active');
    // Flags: 4 (inhibit suspend) + 8 (inhibit idle -> blocks screen dim, DPMS blanking & lock)
    Flags := 12;
    GDBusMsgIterAppendBasic(@IterBuf[0], DBUS_TYPE_STRING, @AppId);
    GDBusMsgIterAppendBasic(@IterBuf[0], DBUS_TYPE_UINT32, @TopXid);
    GDBusMsgIterAppendBasic(@IterBuf[0], DBUS_TYPE_STRING, @ReasonStr);
    GDBusMsgIterAppendBasic(@IterBuf[0], DBUS_TYPE_UINT32, @Flags);
    Reply := GDBusConnSendBlock(Conn, Msg, 1200, @ErrBuf[0]);
    if Reply <> nil then
    begin
      try
        FillChar(IterBuf, SizeOf(IterBuf), 0);
        if GDBusMsgIterInit(Reply, @IterBuf[0]) and
           (GDBusMsgIterGetType(@IterBuf[0]) = DBUS_TYPE_UINT32) then
        begin
          GDBusMsgIterGetBasic(@IterBuf[0], @Cookie);
          Result := True;
        end;
      finally
        GDBusMsgUnref(Reply);
      end;
    end;
  finally
    GDBusErrorFree(@ErrBuf[0]);
    GDBusMsgUnref(Msg);
  end;
end;

procedure DBusCallUnInhibit(Conn: Pointer; const Dest, Path, Iface, MethodName: string; Cookie: LongWord);
var
  Msg: Pointer;
  IterBuf: array[0..127] of Byte;
begin
  if (Conn = nil) or (not GDBusReady) then Exit;
  Msg := GDBusMsgNewCall(PChar(Dest), PChar(Path), PChar(Iface), PChar(MethodName));
  if Msg = nil then Exit;
  try
    FillChar(IterBuf, SizeOf(IterBuf), 0);
    GDBusMsgIterInitAppend(Msg, @IterBuf[0]);
    GDBusMsgIterAppendBasic(@IterBuf[0], DBUS_TYPE_UINT32, @Cookie);
    GDBusConnSend(Conn, Msg, nil);
  finally
    GDBusMsgUnref(Msg);
  end;
end;

procedure StopDBusScreenInhibitors;
begin
  if (GDBusConn <> nil) and GDBusReady then
  begin
    try
      if GDBusConnIsConnected(GDBusConn) then
      begin
        if GDBusHasCookieSS then
          DBusCallUnInhibit(GDBusConn, 'org.freedesktop.ScreenSaver', '/ScreenSaver',
            'org.freedesktop.ScreenSaver', 'UnInhibit', GDBusCookieSS);
        if GDBusHasCookieGnome then
          DBusCallUnInhibit(GDBusConn, 'org.gnome.SessionManager', '/org/gnome/SessionManager',
            'org.gnome.SessionManager', 'Uninhibit', GDBusCookieGnome);
        if GDBusHasCookiePM then
          DBusCallUnInhibit(GDBusConn, 'org.freedesktop.PowerManagement.Inhibit',
            '/org/freedesktop/PowerManagement/Inhibit',
            'org.freedesktop.PowerManagement.Inhibit', 'UnInhibit', GDBusCookiePM);
        GDBusConnFlush(GDBusConn);
      end;
      GDBusConnClose(GDBusConn);
      GDBusConnUnref(GDBusConn);
    except
    end;
  end;
  GDBusConn := nil;
  GDBusHasCookieSS := False;
  GDBusCookieSS := 0;
  GDBusHasCookieGnome := False;
  GDBusCookieGnome := 0;
  GDBusHasCookiePM := False;
  GDBusCookiePM := 0;
end;

procedure StartDBusScreenInhibitors;
var
  ErrBuf: array[0..63] of Byte;
begin
  EnsureDBusLoaded;
  if not GDBusReady then Exit;

  if GDBusConn <> nil then
  begin
    try
      if GDBusConnIsConnected(GDBusConn) then
      begin
        GDBusConnReadWrite(GDBusConn, 0);
        Exit;
      end;
    except
    end;
    StopDBusScreenInhibitors;
  end;

  FillChar(ErrBuf, SizeOf(ErrBuf), 0);
  GDBusErrorInit(@ErrBuf[0]);
  try
    GDBusConn := GDBusBusGetPrivate(DBUS_BUS_SESSION, @ErrBuf[0]);
    if (GDBusConn = nil) or GDBusErrorIsSet(@ErrBuf[0]) then
    begin
      if GDBusConn <> nil then
      begin
        GDBusConnClose(GDBusConn);
        GDBusConnUnref(GDBusConn);
        GDBusConn := nil;
      end;
      Exit;
    end;
  finally
    GDBusErrorFree(@ErrBuf[0]);
  end;

  // Never allow libdbus to terminate PlayOnTV if the desktop session bus disconnects
  GDBusConnSetExit(GDBusConn, False);

  // Acquire persistent inhibit cookies across GNOME, KDE Plasma, Xfce, MATE, Cinnamon & Wayland
  GDBusHasCookieSS := DBusCallInhibit2Str(
    GDBusConn, 'org.freedesktop.ScreenSaver', '/ScreenSaver',
    'org.freedesktop.ScreenSaver', GDBusCookieSS
  );
  GDBusHasCookieGnome := DBusCallInhibitGnome(GDBusConn, GDBusCookieGnome);
  GDBusHasCookiePM := DBusCallInhibit2Str(
    GDBusConn, 'org.freedesktop.PowerManagement.Inhibit',
    '/org/freedesktop/PowerManagement/Inhibit',
    'org.freedesktop.PowerManagement.Inhibit', GDBusCookiePM
  );

  // If no desktop inhibitor service answered (e.g. minimal X11 WM), release unused bus socket
  if (not GDBusHasCookieSS) and (not GDBusHasCookieGnome) and (not GDBusHasCookiePM) then
    StopDBusScreenInhibitors;
end;

procedure StartSystemdIdleInhibitor;
var
  InhibitBin: string;
begin
  if Assigned(GInhibitProc) then
  begin
    if GInhibitProc.Running then Exit;
    FreeAndNil(GInhibitProc);
  end;
  InhibitBin := FindDefaultExecutablePath('systemd-inhibit');
  if InhibitBin = '' then Exit;
  GInhibitProc := TProcess.Create(nil);
  try
    GInhibitProc.Executable := InhibitBin;
    GInhibitProc.Parameters.Add('--what=idle:sleep');
    GInhibitProc.Parameters.Add('--who=PlayOnTV');
    GInhibitProc.Parameters.Add('--why=PlayOnTV active');
    GInhibitProc.Parameters.Add('--mode=block');
    GInhibitProc.Parameters.Add('sleep');
    GInhibitProc.Parameters.Add('2147483647');
    SanitizeAppImageChildEnvironment(GInhibitProc);
    GInhibitProc.Options := [poNoConsole];
    GInhibitProc.Execute;
  except
    FreeAndNil(GInhibitProc);
  end;
end;

procedure StopSystemdIdleInhibitor;
begin
  StopDBusScreenInhibitors;
  if Assigned(GInhibitProc) then
  begin
    try
      if GInhibitProc.Running then
        GInhibitProc.Terminate(0);
    except
    end;
    FreeAndNil(GInhibitProc);
  end;
  if Assigned(GKeepAliveProc) then
  begin
    try
      if GKeepAliveProc.Running then
        GKeepAliveProc.Terminate(0);
    except
    end;
    FreeAndNil(GKeepAliveProc);
  end;
end;

// Maintains persistent D-Bus/systemd-logind locks (blocking screen dim, DPMS off, screensaver,
// and idle sleep on GNOME/KDE/Xfce/Wayland) and resets raw X11 DPMS/screensaver natively.
procedure PulseScreenSaverKeepAlive;
var
  Dpy: Pointer;
  DbusBin: string;
begin
  if not GScreenInhibitActive then Exit;

  // 1. Keep systemd-logind idle+sleep inhibitor alive
  StartSystemdIdleInhibitor;

  // 2. Keep persistent native D-Bus session inhibitors alive (GNOME/KDE/Xfce/Wayland/X11)
  StartDBusScreenInhibitors;

  // 3. Native X11 XResetScreenSaver (instant, zero subprocesses; resets raw X11 DPMS & screensaver)
  if Trim(SysUtils.GetEnvironmentVariable('DISPLAY')) <> '' then
  begin
    EnsureX11ScreenSaverLoaded;
    if Assigned(GX11OpenDisplay) and Assigned(GX11ResetScreenSaver) and Assigned(GX11CloseDisplay) then
    try
      Dpy := GX11OpenDisplay(nil);
      if Dpy <> nil then
      try
        GX11ResetScreenSaver(Dpy);
        if Assigned(GX11Flush) then GX11Flush(Dpy);
      finally
        GX11CloseDisplay(Dpy);
      end;
    except
    end;
  end;

  // 4. Fallback D-Bus SimulateUserActivity only when no persistent libdbus lock could be acquired
  if Assigned(GKeepAliveProc) and (not GKeepAliveProc.Running) then
    FreeAndNil(GKeepAliveProc);
  if (GDBusConn = nil) and (GKeepAliveProc = nil) then
  begin
    DbusBin := FindDefaultExecutablePath('dbus-send');
    if DbusBin <> '' then
    begin
      GKeepAliveProc := TProcess.Create(nil);
      try
        GKeepAliveProc.Executable := DbusBin;
        GKeepAliveProc.Parameters.Add('--session');
        GKeepAliveProc.Parameters.Add('--dest=org.freedesktop.ScreenSaver');
        GKeepAliveProc.Parameters.Add('--type=method_call');
        GKeepAliveProc.Parameters.Add('/ScreenSaver');
        GKeepAliveProc.Parameters.Add('org.freedesktop.ScreenSaver.SimulateUserActivity');
        SanitizeAppImageChildEnvironment(GKeepAliveProc);
        GKeepAliveProc.Options := [poNoConsole];
        GKeepAliveProc.Execute;
      except
        FreeAndNil(GKeepAliveProc);
      end;
    end;
  end;
end;

// Enables or disables Linux screensaver, screen dimming, DPMS, and sleep prevention.
procedure SetScreenSaverInhibit(aEnable: Boolean);
begin
  GScreenInhibitActive := aEnable;
  if aEnable then
    PulseScreenSaverKeepAlive
  else
    StopSystemdIdleInhibitor;
end;
{$ENDIF}

{ ============================================================================
  Full Backup & Quick Restore (ZIP on Windows, TAR.GZ on Linux; cross-format restore)
  ============================================================================ }

function GetBackupDirectory: string;
begin
  Result := IncludeTrailingPathDelimiter(GetUserDataDir) + 'backups' + PathDelim;
  ForceDirectories(ExcludeTrailingPathDelimiter(Result));
end;

function GetDefaultBackupArchiveName: string;
begin
  {$IFDEF WINDOWS}
  Result := 'PlayOnTV-backup-' + FormatDateTime('yyyymmdd-hhnnss', Now) + '.zip';
  {$ELSE}
  Result := 'PlayOnTV-backup-' + FormatDateTime('yyyymmdd-hhnnss', Now) + '.tar.gz';
  {$ENDIF}
end;

function IsSupportedBackupArchiveName(const aFileName: string): Boolean;
var
  LowName: string;
begin
  LowName := LowerCase(Trim(aFileName));
  Result := (ExtractFileExt(LowName) = '.zip') or
            (ExtractFileExt(LowName) = '.tgz') or
            ((Length(LowName) > 7) and (Copy(LowName, Length(LowName) - 6, 7) = '.tar.gz'));
end;

// Lists backup archives in <UserDataDir>/backups sorted newest-first.
function ListAvailableBackups: TBackupFileList;
type
  TBackupEntry = record
    FullPath: string;
    ModTime: LongInt;
  end;
var
  Dir: string;
  SR: TSearchRec;
  Entries: array of TBackupEntry;
  Tmp: TBackupEntry;
  I, J, N: Integer;
begin
  SetLength(Result, 0);
  SetLength(Entries, 0);
  Dir := GetBackupDirectory;
  if not DirectoryExists(ExcludeTrailingPathDelimiter(Dir)) then Exit;

  if FindFirst(Dir + '*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      if (SR.Attr and faDirectory) <> 0 then Continue;
      if not IsSupportedBackupArchiveName(SR.Name) then Continue;
      N := Length(Entries);
      SetLength(Entries, N + 1);
      Entries[N].FullPath := Dir + SR.Name;
      Entries[N].ModTime := SR.Time;
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;

  // Sort newest-first (by mtime descending, then filename descending)
  for I := 0 to High(Entries) - 1 do
    for J := I + 1 to High(Entries) do
      if (Entries[J].ModTime > Entries[I].ModTime) or
         ((Entries[J].ModTime = Entries[I].ModTime) and (CompareText(Entries[J].FullPath, Entries[I].FullPath) > 0)) then
      begin
        Tmp := Entries[I];
        Entries[I] := Entries[J];
        Entries[J] := Tmp;
      end;

  SetLength(Result, Length(Entries));
  for I := 0 to High(Entries) do
    Result[I] := Entries[I].FullPath;
end;

function IsBackupImageExt(const aExt: string): Boolean;
var
  E: string;
begin
  E := LowerCase(Trim(aExt));
  Result := (E = '.png') or (E = '.jpg') or (E = '.jpeg') or (E = '.webp') or
            (E = '.bmp') or (E = '.ico') or (E = '.svg') or (E = '.xpm') or (E = '.gif');
end;

function CopyBinaryFileSafe(const aSrcFile, aDstFile: string): Boolean;
var
  Src, Dst: TFileStream;
  DstDir: string;
begin
  Result := False;
  if not FileExists(aSrcFile) then Exit;
  try
    DstDir := ExcludeTrailingPathDelimiter(ExtractFileDir(aDstFile));
    if DstDir <> '' then ForceDirectories(DstDir);
    Src := TFileStream.Create(aSrcFile, fmOpenRead or fmShareDenyNone);
    try
      Dst := TFileStream.Create(aDstFile, fmCreate);
      try
        if Src.Size > 0 then
          Dst.CopyFrom(Src, Src.Size);
        Result := True;
      finally
        Dst.Free;
      end;
    finally
      Src.Free;
    end;
  except
    Result := False;
  end;
end;

// Recursively copies regular non-symlink files from aSrcDir into aDstDir.
procedure CopyDirRegularFiles(const aSrcDir, aDstDir: string; var aCopiedCount: Integer);
var
  SR: TSearchRec;
  SrcPath, DstPath: string;
begin
  if (aSrcDir = '') or (not DirectoryExists(aSrcDir)) then Exit;
  ForceDirectories(ExcludeTrailingPathDelimiter(aDstDir));
  if FindFirst(IncludeTrailingPathDelimiter(aSrcDir) + '*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      // Never follow symbolic links during backup or restore
      if (SR.Attr and faSymLink) <> 0 then Continue;
      SrcPath := IncludeTrailingPathDelimiter(aSrcDir) + SR.Name;
      DstPath := IncludeTrailingPathDelimiter(aDstDir) + SR.Name;
      if (SR.Attr and faDirectory) <> 0 then
        CopyDirRegularFiles(SrcPath, DstPath, aCopiedCount)
      else if CopyBinaryFileSafe(SrcPath, DstPath) then
        Inc(aCopiedCount);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

// Recursively adds every regular file under aBaseDir into a TZipper with '/' separators.
procedure AddDirectoryToZip(aZip: TZipper; const aBaseDir, aRelPrefix: string; var aAddedCount: Integer);
var
  SR: TSearchRec;
  DiskPath, ArchiveRel: string;
begin
  if FindFirst(IncludeTrailingPathDelimiter(aBaseDir) + '*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      if (SR.Attr and faSymLink) <> 0 then Continue;
      DiskPath := IncludeTrailingPathDelimiter(aBaseDir) + SR.Name;
      if aRelPrefix <> '' then
        ArchiveRel := aRelPrefix + '/' + SR.Name
      else
        ArchiveRel := SR.Name;
      if (SR.Attr and faDirectory) <> 0 then
        AddDirectoryToZip(aZip, DiskPath, ArchiveRel, aAddedCount)
      else
      begin
        aZip.Entries.AddFileEntry(DiskPath, ArchiveRel);
        Inc(aAddedCount);
      end;
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

// Rejects archive paths attempting Zip-Slip / Tar-Slip directory traversal or absolute writes.
function IsSafeArchiveEntryPath(const aRawEntry: string): Boolean;
var
  S, Seg: string;
  P: Integer;
begin
  Result := False;
  S := Trim(aRawEntry);
  if S = '' then Exit;
  S := StringReplace(S, '\', '/', [rfReplaceAll]);
  if (S[1] = '/') or (Pos(':', S) > 0) then Exit;
  while (Length(S) >= 2) and (S[1] = '.') and (S[2] = '/') do
    Delete(S, 1, 2);
  if (S = '') or (S = '.') then Exit(True);
  while S <> '' do
  begin
    P := Pos('/', S);
    if P > 0 then
    begin
      Seg := Copy(S, 1, P - 1);
      Delete(S, 1, P);
    end
    else
    begin
      Seg := S;
      S := '';
    end;
    if Seg = '..' then Exit(False);
  end;
  Result := True;
end;

function RunTarCaptureStdOut(const aTarBin: string; const aParams: array of string; out aStdOut: string): Integer;
var
  Proc: TProcess;
  Mem: TMemoryStream;
  Buf: array[0..4095] of Byte;
  I, ReadBytes: Integer;
begin
  Result := -1;
  aStdOut := '';
  Proc := TProcess.Create(nil);
  Mem := TMemoryStream.Create;
  try
    try
      Proc.Executable := aTarBin;
      for I := Low(aParams) to High(aParams) do
        Proc.Parameters.Add(aParams[I]);
      SanitizeAppImageChildEnvironment(Proc);
      Proc.Options := [poUsePipes, poNoConsole];
      Proc.Execute;
      while Proc.Running or (Proc.Output.NumBytesAvailable > 0) do
      begin
        if Proc.Output.NumBytesAvailable > 0 then
        begin
          ReadBytes := Proc.Output.Read(Buf[0], SizeOf(Buf));
          if ReadBytes > 0 then Mem.WriteBuffer(Buf[0], ReadBytes);
        end
        else
          Sleep(10);
      end;
      while Proc.Output.NumBytesAvailable > 0 do
      begin
        ReadBytes := Proc.Output.Read(Buf[0], SizeOf(Buf));
        if ReadBytes > 0 then Mem.WriteBuffer(Buf[0], ReadBytes);
      end;
      if Mem.Size > 0 then
      begin
        SetLength(aStdOut, Mem.Size);
        Mem.Position := 0;
        Mem.ReadBuffer(aStdOut[1], Mem.Size);
      end;
      Result := Proc.ExitStatus;
    except
      Result := -1;
    end;
  finally
    Mem.Free;
    Proc.Free;
  end;
end;

function RunTarCommand(const aTarBin: string; const aParams: array of string): Integer;
var
  Proc: TProcess;
  I: Integer;
begin
  Result := -1;
  Proc := TProcess.Create(nil);
  try
    try
      Proc.Executable := aTarBin;
      for I := Low(aParams) to High(aParams) do
        Proc.Parameters.Add(aParams[I]);
      SanitizeAppImageChildEnvironment(Proc);
      Proc.Options := [poWaitOnExit, poNoConsole];
      Proc.Execute;
      Result := Proc.ExitStatus;
    except
      Result := -1;
    end;
  finally
    Proc.Free;
  end;
end;

// Packages any referenced external wallpaper, tile cover, or icon into assets/backup_ext/
// so restored backups remain 100% self-contained even on a different machine.
procedure BundleExternalAssetRef(
  var aRefPath: string;
  const aStagingDir: string;
  var aExtIdx: Integer;
  var aAddedAssets: Integer
);
var
  Clean, Resolved, Ext, BaseName, SafeName, TargetRel, TargetDisk, NormStagingAsset: string;
  I: Integer;
begin
  Clean := Trim(aRefPath);
  if (Clean = '') or (Pos('builtin:', LowerCase(Clean)) = 1) then Exit;

  // Already bundled under staging assets/? Keep relative path as-is.
  NormStagingAsset := StringReplace(Clean, '\', '/', [rfReplaceAll]);
  if Pos('assets/', LowerCase(NormStagingAsset)) = 1 then
  begin
    TargetDisk := IncludeTrailingPathDelimiter(aStagingDir) +
      StringReplace(NormStagingAsset, '/', PathDelim, [rfReplaceAll]);
    if FileExists(TargetDisk) then Exit;
  end;

  Resolved := ResolveAssetPath(Clean);
  if (Resolved = '') or (not FileExists(Resolved)) then Exit;
  Ext := LowerCase(ExtractFileExt(Resolved));
  if not IsBackupImageExt(Ext) then Exit;

  BaseName := ChangeFileExt(ExtractFileName(Resolved), '');
  SafeName := '';
  for I := 1 to Length(BaseName) do
    if BaseName[I] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-'] then
      SafeName := SafeName + BaseName[I]
    else if BaseName[I] = ' ' then
      SafeName := SafeName + '_';
  if SafeName = '' then SafeName := 'img';
  if Length(SafeName) > 40 then SetLength(SafeName, 40);

  Inc(aExtIdx);
  TargetRel := 'assets/backup_ext/' + SafeName + '_' + IntToStr(aExtIdx) + Ext;
  TargetDisk := IncludeTrailingPathDelimiter(aStagingDir) +
    StringReplace(TargetRel, '/', PathDelim, [rfReplaceAll]);
  if CopyBinaryFileSafe(Resolved, TargetDisk) then
  begin
    aRefPath := TargetRel;
    Inc(aAddedAssets);
  end;
end;

procedure BundleItemAssetsRecursive(
  aItem: TLauncherItem;
  const aStagingDir: string;
  var aExtIdx: Integer;
  var aAddedAssets: Integer
);
var
  I: Integer;
begin
  if not Assigned(aItem) then Exit;
  BundleExternalAssetRef(aItem.CoverPath, aStagingDir, aExtIdx, aAddedAssets);
  BundleExternalAssetRef(aItem.IconPath, aStagingDir, aExtIdx, aAddedAssets);
  for I := 0 to High(aItem.Children) do
    BundleItemAssetsRecursive(aItem.Children[I], aStagingDir, aExtIdx, aAddedAssets);
end;

function CreateFullBackupArchive(
  aConfig: TLauncherConfig;
  const aDestFile: string;
  out aFilesCount: Integer;
  out aErrMsg: string
): Boolean;
var
  UserDir, StagingDir, StagedCfgFile, DestDir, TarBin, LowDest: string;
  StagedCfg: TLauncherConfig;
  ManifestSL: TStringList;
  Zip: TZipper;
  I, J, AssetCount, ExtIdx, ZipCount: Integer;
begin
  Result := False;
  aFilesCount := 0;
  aErrMsg := '';
  if not Assigned(aConfig) then
  begin
    aErrMsg := 'Configuration not loaded.';
    Exit;
  end;
  if Trim(aDestFile) = '' then
  begin
    aErrMsg := 'Empty destination path.';
    Exit;
  end;

  UserDir := IncludeTrailingPathDelimiter(GetUserDataDir);
  StagingDir := UserDir + 'tmp_backup_' + IntToStr(GetTickCount64);
  StagedCfgFile := IncludeTrailingPathDelimiter(StagingDir) + 'launcher_config.json';
  AssetCount := 0;
  ExtIdx := 0;
  StagedCfg := nil;
  ManifestSL := nil;

  try
    try
      ForceDirectories(StagingDir);

      // 1. Copy user assets directory (wallpapers, covers, custom icons, PWA icons)
      if DirectoryExists(UserDir + 'assets') then
        CopyDirRegularFiles(UserDir + 'assets', IncludeTrailingPathDelimiter(StagingDir) + 'assets', AssetCount);

      // 2. Clone live config into staging and bundle any external referenced images
      if not aConfig.SaveToFile(StagedCfgFile) then
      begin
        aErrMsg := 'Failed to stage launcher_config.json.';
        Exit;
      end;
      StagedCfg := TLauncherConfig.Create;
      if not StagedCfg.LoadFromFile(StagedCfgFile) then
      begin
        aErrMsg := 'Failed to verify staged configuration.';
        Exit;
      end;

      BundleExternalAssetRef(StagedCfg.Settings.WallpaperPath, StagingDir, ExtIdx, AssetCount);
      for I := 0 to High(StagedCfg.Tabs) do
        if Assigned(StagedCfg.Tabs[I]) then
          for J := 0 to High(StagedCfg.Tabs[I].Items) do
            BundleItemAssetsRecursive(StagedCfg.Tabs[I].Items[J], StagingDir, ExtIdx, AssetCount);

      if not StagedCfg.SaveToFile(StagedCfgFile) then
      begin
        aErrMsg := 'Failed to write finalized staged configuration.';
        Exit;
      end;
      // Remove SaveToFile .bak/.tmp artifacts inside staging so the archive is clean
      if FileExists(StagedCfgFile + '.bak') then DeleteFile(StagedCfgFile + '.bak');
      if FileExists(StagedCfgFile + '.tmp') then DeleteFile(StagedCfgFile + '.tmp');

      // 3. Write backup metadata manifest
      ManifestSL := TStringList.Create;
      ManifestSL.Add('{');
      ManifestSL.Add('  "appName": "PlayOnTV",');
      ManifestSL.Add('  "formatVersion": 1,');
      ManifestSL.Add('  "createdAt": "' + FormatDateTime('yyyy-mm-dd"T"hh:nn:ss', Now) + '",');
      {$IFDEF WINDOWS}
      ManifestSL.Add('  "platform": "windows",');
      {$ELSE}
      ManifestSL.Add('  "platform": "linux",');
      {$ENDIF}
      ManifestSL.Add('  "tabsCount": ' + IntToStr(Length(StagedCfg.Tabs)) + ',');
      ManifestSL.Add('  "assetFiles": ' + IntToStr(AssetCount));
      ManifestSL.Add('}');
      ManifestSL.SaveToFile(IncludeTrailingPathDelimiter(StagingDir) + 'backup_manifest.json');

      // 4. Pack staging directory into ZIP (Windows default) or TAR.GZ (Linux default)
      DestDir := ExcludeTrailingPathDelimiter(ExtractFileDir(aDestFile));
      if DestDir <> '' then ForceDirectories(DestDir);
      if FileExists(aDestFile) then DeleteFile(aDestFile);

      LowDest := LowerCase(Trim(aDestFile));
      if ExtractFileExt(LowDest) = '.zip' then
      begin
        ZipCount := 0;
        Zip := TZipper.Create;
        try
          Zip.FileName := aDestFile;
          AddDirectoryToZip(Zip, StagingDir, '', ZipCount);
          Zip.ZipAllFiles;
          aFilesCount := ZipCount;
        finally
          Zip.Free;
        end;
        Result := FileExists(aDestFile);
        if not Result then aErrMsg := 'ZIP archive was not created.';
      end
      else
      begin
        TarBin := FindDefaultExecutablePath('tar');
        if TarBin = '' then
        begin
          aErrMsg := 'tar utility not found on system PATH.';
          Exit;
        end;
        if RunTarCommand(TarBin, ['-czf', aDestFile, '-C', StagingDir, '.']) <> 0 then
        begin
          aErrMsg := 'tar compression command failed.';
          Exit;
        end;
        aFilesCount := AssetCount + 2;
        Result := FileExists(aDestFile);
        if not Result then aErrMsg := 'TAR.GZ archive was not created.';
      end;
    except
      on E: Exception do
      begin
        aErrMsg := E.Message;
        Result := False;
      end;
    end;
  finally
    ManifestSL.Free;
    StagedCfg.Free;
    if DirectoryExists(StagingDir) then
      DeleteDirectory(StagingDir, False);
  end;
end;

function FindStagedConfigFile(const aStagingDir: string; out aPayloadRoot, aCfgFile: string): Boolean;
var
  SR: TSearchRec;
  SubDir, Cand: string;
begin
  Result := False;
  aPayloadRoot := '';
  aCfgFile := '';

  Cand := IncludeTrailingPathDelimiter(aStagingDir) + 'launcher_config.json';
  if FileExists(Cand) then
  begin
    aPayloadRoot := IncludeTrailingPathDelimiter(aStagingDir);
    aCfgFile := Cand;
    Exit(True);
  end;

  // Fallback: handle archives containing a single top-level folder
  if FindFirst(IncludeTrailingPathDelimiter(aStagingDir) + '*', faDirectory, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      if (SR.Attr and faDirectory) = 0 then Continue;
      if (SR.Attr and faSymLink) <> 0 then Continue;
      SubDir := IncludeTrailingPathDelimiter(aStagingDir) + SR.Name;
      Cand := IncludeTrailingPathDelimiter(SubDir) + 'launcher_config.json';
      if FileExists(Cand) then
      begin
        aPayloadRoot := IncludeTrailingPathDelimiter(SubDir);
        aCfgFile := Cand;
        Exit(True);
      end;
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

function RestoreFullBackupArchive(
  const aArchiveFile: string;
  aTargetConfig: TLauncherConfig;
  const aConfigFile: string;
  out aAssetsRestored: Integer;
  out aErrMsg: string
): Boolean;
var
  UserDir, StagingDir, PayloadRoot, StagedCfgFile, LowArchive, TarBin, ListOut: string;
  Unzip: TUnZipper;
  LinesSL: TStringList;
  TestCfg: TLauncherConfig;
  I: Integer;
begin
  Result := False;
  aAssetsRestored := 0;
  aErrMsg := '';
  if not Assigned(aTargetConfig) then
  begin
    aErrMsg := 'Target configuration not initialized.';
    Exit;
  end;
  if (Trim(aArchiveFile) = '') or (not FileExists(aArchiveFile)) then
  begin
    aErrMsg := 'Backup archive file not found.';
    Exit;
  end;

  UserDir := IncludeTrailingPathDelimiter(GetUserDataDir);
  StagingDir := UserDir + 'tmp_restore_' + IntToStr(GetTickCount64);
  TestCfg := nil;
  LinesSL := nil;

  try
    try
      ForceDirectories(StagingDir);
      LowArchive := LowerCase(Trim(aArchiveFile));

      // 1. Validate archive paths (Zip-Slip / Tar-Slip defense) and extract into staging
      if ExtractFileExt(LowArchive) = '.zip' then
      begin
        Unzip := TUnZipper.Create;
        try
          Unzip.FileName := aArchiveFile;
          Unzip.Examine;
          if Unzip.Entries.Count = 0 then
          begin
            aErrMsg := 'ZIP archive is empty.';
            Exit;
          end;
          for I := 0 to Unzip.Entries.Count - 1 do
            if not IsSafeArchiveEntryPath(Unzip.Entries[I].ArchiveFileName) then
            begin
              aErrMsg := 'Unsafe path detected inside ZIP archive.';
              Exit;
            end;
          Unzip.OutputPath := StagingDir;
          Unzip.UnZipAllFiles;
        finally
          Unzip.Free;
        end;
      end
      else
      begin
        TarBin := FindDefaultExecutablePath('tar');
        if TarBin = '' then
        begin
          aErrMsg := 'tar utility not found to extract archive.';
          Exit;
        end;
        if RunTarCaptureStdOut(TarBin, ['-tzf', aArchiveFile], ListOut) <> 0 then
        begin
          aErrMsg := 'Archive is invalid or unreadable.';
          Exit;
        end;
        LinesSL := TStringList.Create;
        LinesSL.Text := ListOut;
        if LinesSL.Count = 0 then
        begin
          aErrMsg := 'TAR.GZ archive is empty.';
          Exit;
        end;
        for I := 0 to LinesSL.Count - 1 do
          if (Trim(LinesSL[I]) <> '') and (not IsSafeArchiveEntryPath(LinesSL[I])) then
          begin
            aErrMsg := 'Unsafe path detected inside TAR.GZ archive.';
            Exit;
          end;
        if RunTarCommand(TarBin, ['-xzf', aArchiveFile, '-C', StagingDir]) <> 0 then
        begin
          aErrMsg := 'Failed to extract TAR.GZ archive.';
          Exit;
        end;
      end;

      // 2. Locate and validate launcher_config.json before touching live data
      if not FindStagedConfigFile(StagingDir, PayloadRoot, StagedCfgFile) then
      begin
        aErrMsg := 'Archive does not contain launcher_config.json.';
        Exit;
      end;

      TestCfg := TLauncherConfig.Create;
      if not TestCfg.LoadFromFile(StagedCfgFile) then
      begin
        aErrMsg := 'launcher_config.json inside archive is invalid or corrupted.';
        Exit;
      end;

      // 3. Preserve current live configuration as a safety copy before restoring
      if FileExists(aConfigFile) then
        CopyBinaryFileSafe(aConfigFile, aConfigFile + '.pre_restore.bak');

      // 4. Restore asset files (wallpapers, covers, custom icons, PWA icons)
      if DirectoryExists(PayloadRoot + 'assets') then
        CopyDirRegularFiles(PayloadRoot + 'assets', UserDir + 'assets', aAssetsRestored);

      // 5. Load validated config into live instance and persist atomically
      if not aTargetConfig.LoadFromFile(StagedCfgFile) then
      begin
        aErrMsg := 'Failed to apply restored configuration.';
        Exit;
      end;
      if not aTargetConfig.SaveToFile(aConfigFile) then
      begin
        aErrMsg := 'Failed to save restored configuration to disk.';
        Exit;
      end;

      // Best-effort sync of OS autostart preference from the restored settings
      SetAutostartEnabled(aTargetConfig.Settings.StartOnBoot);
      Result := True;
    except
      on E: Exception do
      begin
        aErrMsg := E.Message;
        Result := False;
      end;
    end;
  finally
    LinesSL.Free;
    TestCfg.Free;
    if DirectoryExists(StagingDir) then
      DeleteDirectory(StagingDir, False);
  end;
end;

const
  UI_SFX_SAMPLE_RATE = 48000;

type
  TPcmS16Buffer = array of SmallInt;

{$IFDEF WINDOWS}
const
  WIN_SND_ASYNC = $00000001;
  WIN_SND_NODEFAULT = $00000002;
  WIN_SND_FILENAME = $00020000;

function WinPlaySoundW(pszSound: PWideChar; hmod: HMODULE; fdwSound: DWORD): BOOL; stdcall; external 'winmm.dll' name 'PlaySoundW';
{$ELSE}
type
  TPaSampleSpec = record
    format: LongInt;    // PA_SAMPLE_S16LE = 3
    rate: LongWord;     // 48000
    channels: Byte;     // 2 (stereo)
    pad0, pad1, pad2: Byte;
  end;
  PPaSampleSpec = ^TPaSampleSpec;

  TPaBufferAttr = record
    maxlength: LongWord;
    tlength: LongWord;
    prebuf: LongWord;
    minreq: LongWord;
    fragsize: LongWord;
  end;
  PPaBufferAttr = ^TPaBufferAttr;

  TPaSimpleNew = function(
    server, name: PChar;
    dir: LongInt;
    dev, stream_name: PChar;
    ss: PPaSampleSpec;
    map: Pointer;
    attr: PPaBufferAttr;
    error: PLongInt
  ): Pointer; cdecl;
  TPaSimpleWrite = function(s: Pointer; data: Pointer; bytes: PtrUInt; error: PLongInt): LongInt; cdecl;
  TPaSimpleDrain = function(s: Pointer; error: PLongInt): LongInt; cdecl;
  TPaSimpleFree = procedure(s: Pointer); cdecl;

  TLinuxUiAudioThread = class(TThread)
  private
    FCS: TRTLCriticalSection;
    FHasPending: Boolean;
    FPendingKind: TUISoundKind;
    FReleaseReq: Boolean;
    FPaLib: TLibHandle;
    FPaProbed: Boolean;
    FPaFailed: Boolean;
    FPaNew: TPaSimpleNew;
    FPaWrite: TPaSimpleWrite;
    FPaDrain: TPaSimpleDrain;
    FPaFree: TPaSimpleFree;
    FPaStream: Pointer;
    FPaLastUseTick: QWord;
    FCliMode: Integer; // -1 = not probed, 0 = unavailable, 1..6 = active CLI backend
    FCliExe: string;
    FLoggedBackend: Boolean;
    FPcmCache: array[TUISoundKind] of TPcmS16Buffer;
    FPcmReady: array[TUISoundKind] of Boolean;
    procedure ClosePaStream(ADoDrain: Boolean);
    function EnsurePaLib: Boolean;
    function PlayViaPulseSimple(AKind: TUISoundKind): Boolean;
    function FindLinuxAudioBin(const ABinName: string): string;
    function TryRunCliBackend(AMode: Integer; const AExePath, AWavPath: string): Boolean;
    function PlayViaCliFallback(AKind: TUISoundKind): Boolean;
  protected
    procedure Execute; override;
  public
    constructor CreateWorker;
    destructor Destroy; override;
    procedure EnqueueSound(AKind: TUISoundKind);
    procedure RequestReleaseStream;
  end;
{$ENDIF}

var
  GLastUiSoundTick: QWord = 0;
  GUiSoundPaths: array[TUISoundKind] of string;
  {$IFNDEF WINDOWS}
  GUnixAudioThread: TLinuxUiAudioThread = nil;
  {$ENDIF}

// Synthesizes a crisp 48kHz 16-bit Stereo console-style PCM buffer (native rate for PipeWire/PulseAudio/ALSA/HDMI).
function BuildUiSoundPcm(AKind: TUISoundKind; ALeadSilenceMs, ATrailSilenceMs: Integer): TPcmS16Buffer;
var
  DurationMs, LeadFrames, ToneFrames, TrailFrames, TotalFrames, I, OutIdx: Integer;
  T, DurSec, Env, Phase, Freq, Freq2, SampleVal, Amp: Double;
  S16: SmallInt;
begin
  case AKind of
    uskNav:    begin DurationMs := 56;  Amp := 0.42; end;
    uskTab:    begin DurationMs := 76;  Amp := 0.44; end;
    uskSelect: begin DurationMs := 120; Amp := 0.46; end;
    uskBack:   begin DurationMs := 82;  Amp := 0.42; end;
    uskError:  begin DurationMs := 150; Amp := 0.48; end;
    else       begin DurationMs := 56;  Amp := 0.42; end;
  end;

  LeadFrames := (UI_SFX_SAMPLE_RATE * ALeadSilenceMs) div 1000;
  if LeadFrames < 0 then LeadFrames := 0;
  ToneFrames := (UI_SFX_SAMPLE_RATE * DurationMs) div 1000;
  if ToneFrames < 128 then ToneFrames := 128;
  TrailFrames := (UI_SFX_SAMPLE_RATE * ATrailSilenceMs) div 1000;
  if TrailFrames < 0 then TrailFrames := 0;

  TotalFrames := LeadFrames + ToneFrames + TrailFrames;
  SetLength(Result, TotalFrames * 2);
  DurSec := ToneFrames / UI_SFX_SAMPLE_RATE;

  Phase := 0.0;
  for I := 0 to ToneFrames - 1 do
  begin
    T := I / UI_SFX_SAMPLE_RATE;
    // Smooth 3ms attack + exponential decay + 5ms fade-out tail (zero DC pops)
    if T < 0.003 then
      Env := T / 0.003
    else
      Env := Exp(-5.8 * ((T - 0.003) / DurSec));
    if T > DurSec - 0.005 then
      Env := Env * ((DurSec - T) / 0.005);
    if Env < 0.0 then Env := 0.0;

    case AKind of
      uskNav:
        begin
          Freq := 580.0 + 180.0 * (T / DurSec);
          Phase := Phase + (2.0 * Pi * Freq) / UI_SFX_SAMPLE_RATE;
          SampleVal := Sin(Phase) * 0.84 + Sin(Phase * 2.0) * 0.16;
        end;
      uskTab:
        begin
          Freq := 460.0 + 380.0 * (T / DurSec);
          Phase := Phase + (2.0 * Pi * Freq) / UI_SFX_SAMPLE_RATE;
          SampleVal := Sin(Phase) * 0.80 + Sin(Phase * 1.5) * 0.20;
        end;
      uskSelect:
        begin
          Freq := 587.33; // D5
          Freq2 := 880.0; // A5 fifth shimmer
          SampleVal := Sin(2.0 * Pi * Freq * T) * 0.65 + Sin(2.0 * Pi * Freq2 * T) * 0.35;
        end;
      uskBack:
        begin
          Freq := 540.0 - 210.0 * (T / DurSec);
          Phase := Phase + (2.0 * Pi * Freq) / UI_SFX_SAMPLE_RATE;
          SampleVal := Sin(Phase);
        end;
      uskError:
        begin
          if T < DurSec * 0.45 then Freq := 220.0 else Freq := 165.0;
          Phase := Phase + (2.0 * Pi * Freq) / UI_SFX_SAMPLE_RATE;
          SampleVal := Sin(Phase) * 0.75 + Sin(Phase * 2.0) * 0.25;
        end;
      else
        SampleVal := 0.0;
    end;

    SampleVal := SampleVal * Env * Amp * 32767.0;
    if SampleVal > 32767.0 then SampleVal := 32767.0
    else if SampleVal < -32767.0 then SampleVal := -32767.0;
    S16 := SmallInt(Round(SampleVal));
    OutIdx := (LeadFrames + I) * 2;
    Result[OutIdx] := NtoLE(S16);
    Result[OutIdx + 1] := NtoLE(S16);
  end;
end;

// Writes a cached 48kHz 16-bit Stereo PCM WAV file into TempDir on first use.
function EnsureUiSoundWavFile(AKind: TUISoundKind): string;
var
  TagName, OutPath: string;
  Pcm: TPcmS16Buffer;
  DataBytes: LongWord;
  FS: TFileStream;

  procedure WriteU16(V: Word);
  var
    LE: Word;
  begin
    LE := NtoLE(V);
    FS.WriteBuffer(LE, SizeOf(LE));
  end;

  procedure WriteU32(V: LongWord);
  var
    LE: LongWord;
  begin
    LE := NtoLE(V);
    FS.WriteBuffer(LE, SizeOf(LE));
  end;

  procedure WriteStr4(const S: string);
  begin
    if Length(S) = 4 then
      FS.WriteBuffer(S[1], 4);
  end;

begin
  if (GUiSoundPaths[AKind] <> '') and FileExists(GUiSoundPaths[AKind]) then
    Exit(GUiSoundPaths[AKind]);

  case AKind of
    uskNav:    TagName := 'nav';
    uskTab:    TagName := 'tab';
    uskSelect: TagName := 'select';
    uskBack:   TagName := 'back';
    uskError:  TagName := 'error';
    else       TagName := 'nav';
  end;

  OutPath := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'playontv_sfx_v2_' + TagName + '.wav';
  if FileExists(OutPath) then
  begin
    GUiSoundPaths[AKind] := OutPath;
    Exit(OutPath);
  end;

  Result := '';
  // Include 18ms lead-in + 35ms tail silence so HDMI / PipeWire / ALSA sinks never clip the chime
  Pcm := BuildUiSoundPcm(AKind, 18, 35);
  if Length(Pcm) = 0 then Exit;
  DataBytes := LongWord(Length(Pcm) * SizeOf(SmallInt));

  try
    FS := TFileStream.Create(OutPath, fmCreate or fmShareDenyWrite);
    try
      // Standard 44-byte 48kHz 16-bit Stereo PCM WAV header
      WriteStr4('RIFF');
      WriteU32(36 + DataBytes);
      WriteStr4('WAVE');
      WriteStr4('fmt ');
      WriteU32(16);
      WriteU16(1); // PCM
      WriteU16(2); // Stereo
      WriteU32(UI_SFX_SAMPLE_RATE);
      WriteU32(UI_SFX_SAMPLE_RATE * 4);
      WriteU16(4);
      WriteU16(16);
      WriteStr4('data');
      WriteU32(DataBytes);
      FS.WriteBuffer(Pcm[0], DataBytes);
    finally
      FS.Free;
    end;
    GUiSoundPaths[AKind] := OutPath;
    Result := OutPath;
  except
    Result := '';
  end;
end;

{$IFNDEF WINDOWS}
{ TLinuxUiAudioThread }

constructor TLinuxUiAudioThread.CreateWorker;
var
  K: TUISoundKind;
begin
  inherited Create(True);
  FreeOnTerminate := False;
  InitCriticalSection(FCS);
  FHasPending := False;
  FPendingKind := uskNav;
  FReleaseReq := False;
  FPaLib := NilHandle;
  FPaProbed := False;
  FPaFailed := False;
  FPaNew := nil;
  FPaWrite := nil;
  FPaDrain := nil;
  FPaFree := nil;
  FPaStream := nil;
  FPaLastUseTick := 0;
  FCliMode := -1;
  FCliExe := '';
  FLoggedBackend := False;
  for K := Low(TUISoundKind) to High(TUISoundKind) do
  begin
    SetLength(FPcmCache[K], 0);
    FPcmReady[K] := False;
  end;
  Start;
end;

destructor TLinuxUiAudioThread.Destroy;
begin
  DoneCriticalSection(FCS);
  inherited Destroy;
end;

procedure TLinuxUiAudioThread.EnqueueSound(AKind: TUISoundKind);
begin
  EnterCriticalSection(FCS);
  try
    FPendingKind := AKind;
    FHasPending := True;
    FReleaseReq := False;
  finally
    LeaveCriticalSection(FCS);
  end;
end;

procedure TLinuxUiAudioThread.RequestReleaseStream;
begin
  EnterCriticalSection(FCS);
  try
    FReleaseReq := True;
  finally
    LeaveCriticalSection(FCS);
  end;
end;

procedure TLinuxUiAudioThread.ClosePaStream(ADoDrain: Boolean);
var
  ErrCode: LongInt;
begin
  if FPaStream = nil then Exit;
  ErrCode := 0;
  try
    if ADoDrain and Assigned(FPaDrain) then
      FPaDrain(FPaStream, @ErrCode);
    if Assigned(FPaFree) then
      FPaFree(FPaStream);
  except
  end;
  FPaStream := nil;
end;

function TLinuxUiAudioThread.EnsurePaLib: Boolean;
begin
  if FPaProbed then
    Exit((FPaLib <> NilHandle) and Assigned(FPaNew) and Assigned(FPaWrite) and Assigned(FPaFree));
  FPaProbed := True;
  FPaLib := LoadLibrary('libpulse-simple.so.0');
  if FPaLib = NilHandle then
    FPaLib := LoadLibrary('libpulse-simple.so');
  if FPaLib = NilHandle then Exit(False);

  Pointer(FPaNew) := GetProcedureAddress(FPaLib, 'pa_simple_new');
  Pointer(FPaWrite) := GetProcedureAddress(FPaLib, 'pa_simple_write');
  Pointer(FPaDrain) := GetProcedureAddress(FPaLib, 'pa_simple_drain');
  Pointer(FPaFree) := GetProcedureAddress(FPaLib, 'pa_simple_free');
  Result := Assigned(FPaNew) and Assigned(FPaWrite) and Assigned(FPaFree);
  if not Result then
  begin
    UnloadLibrary(FPaLib);
    FPaLib := NilHandle;
  end;
end;

function TLinuxUiAudioThread.PlayViaPulseSimple(AKind: TUISoundKind): Boolean;
var
  Spec: TPaSampleSpec;
  BufAttr: TPaBufferAttr;
  ErrCode: LongInt;
begin
  Result := False;
  if FPaFailed then Exit;
  if not EnsurePaLib then
  begin
    FPaFailed := True;
    Exit;
  end;

  if not FPcmReady[AKind] then
  begin
    FPcmCache[AKind] := BuildUiSoundPcm(AKind, 10, 40);
    FPcmReady[AKind] := True;
  end;
  if Length(FPcmCache[AKind]) = 0 then Exit;

  ErrCode := 0;
  if FPaStream = nil then
  begin
    FillChar(Spec, SizeOf(Spec), 0);
    Spec.format := 3; // PA_SAMPLE_S16LE
    Spec.rate := UI_SFX_SAMPLE_RATE;
    Spec.channels := 2;

    // Low-latency stream attributes so short UI chimes play immediately (<10ms prebuf)
    BufAttr.maxlength := LongWord($FFFFFFFF);
    BufAttr.tlength := LongWord((UI_SFX_SAMPLE_RATE * 4) div 25);  // ~40ms target buffer
    BufAttr.prebuf := LongWord((UI_SFX_SAMPLE_RATE * 4) div 100);  // ~10ms prebuf trigger
    BufAttr.minreq := LongWord($FFFFFFFF);
    BufAttr.fragsize := LongWord($FFFFFFFF);

    FPaStream := FPaNew(nil, 'PlayOnTV', 1, nil, 'UI Sounds', @Spec, nil, @BufAttr, @ErrCode);
    if FPaStream = nil then
    begin
      FPaFailed := True;
      LogDiag('INFO', 'libpulse-simple connection failed (err=' + IntToStr(ErrCode) + '), falling back to CLI audio player');
      Exit;
    end;
    if not FLoggedBackend then
    begin
      FLoggedBackend := True;
      LogDiag('INFO', 'Linux UI audio active via libpulse-simple.so.0 (48kHz stereo)');
    end;
  end;

  if FPaWrite(FPaStream, @FPcmCache[AKind][0], PtrUInt(Length(FPcmCache[AKind]) * SizeOf(SmallInt)), @ErrCode) = 0 then
  begin
    FPaLastUseTick := GetTickCount64;
    Result := True;
  end
  else
  begin
    ClosePaStream(False);
    FPaFailed := True;
    LogDiag('WARN', 'libpulse-simple write failed (err=' + IntToStr(ErrCode) + '), switching to CLI audio fallback');
  end;
end;

function TLinuxUiAudioThread.FindLinuxAudioBin(const ABinName: string): string;
const
  STD_DIRS: array[0..2] of string = ('/usr/bin/', '/bin/', '/usr/local/bin/');
var
  I: Integer;
begin
  Result := FindDefaultExecutablePath(ABinName);
  if (Result <> '') and FileExists(Result) then Exit;
  for I := 0 to High(STD_DIRS) do
    if FileExists(STD_DIRS[I] + ABinName) then
      Exit(STD_DIRS[I] + ABinName);
  Result := '';
end;

function TLinuxUiAudioThread.TryRunCliBackend(AMode: Integer; const AExePath, AWavPath: string): Boolean;
var
  Proc: TProcess;
begin
  Result := False;
  if (AExePath = '') or (not FileExists(AExePath)) then Exit;
  Proc := TProcess.Create(nil);
  try
    try
      Proc.Executable := AExePath;
      case AMode of
        1, 2: // pw-play, paplay
          Proc.Parameters.Add(AWavPath);
        3: // aplay -q -D default
          begin
            Proc.Parameters.Add('-q');
            Proc.Parameters.Add('-D');
            Proc.Parameters.Add('default');
            Proc.Parameters.Add(AWavPath);
          end;
        4: // aplay -q
          begin
            Proc.Parameters.Add('-q');
            Proc.Parameters.Add(AWavPath);
          end;
        5: // ffplay
          begin
            Proc.Parameters.Add('-nodisp');
            Proc.Parameters.Add('-autoexit');
            Proc.Parameters.Add('-loglevel');
            Proc.Parameters.Add('quiet');
            Proc.Parameters.Add(AWavPath);
          end;
        6: // sox play
          begin
            Proc.Parameters.Add('-q');
            Proc.Parameters.Add(AWavPath);
          end;
        else
          Exit;
      end;
      Proc.Options := [poNoConsole, poWaitOnExit];
      SanitizeAppImageChildEnvironment(Proc);
      Proc.Execute;
      Result := (Proc.ExitStatus = 0);
    except
      Result := False;
    end;
  finally
    Proc.Free;
  end;
end;

function TLinuxUiAudioThread.PlayViaCliFallback(AKind: TUISoundKind): Boolean;
const
  MODE_BINS: array[1..6] of string = ('pw-play', 'paplay', 'aplay', 'aplay', 'ffplay', 'play');
var
  WavFile, CandExe: string;
  M: Integer;
begin
  Result := False;
  if FCliMode = 0 then Exit;

  WavFile := EnsureUiSoundWavFile(AKind);
  if (WavFile = '') or (not FileExists(WavFile)) then Exit;

  if (FCliMode >= 1) and (FCliMode <= 6) then
  begin
    if TryRunCliBackend(FCliMode, FCliExe, WavFile) then
      Exit(True);
    // Cached player stopped working; re-probe once
    FCliMode := -1;
    FCliExe := '';
  end;

  for M := 1 to 6 do
  begin
    if Terminated then Exit;
    CandExe := FindLinuxAudioBin(MODE_BINS[M]);
    if CandExe = '' then Continue;
    if TryRunCliBackend(M, CandExe, WavFile) then
    begin
      FCliMode := M;
      FCliExe := CandExe;
      if not FLoggedBackend then
      begin
        FLoggedBackend := True;
        LogDiag('INFO', 'Linux UI audio active via CLI player: ' + CandExe + ' (mode ' + IntToStr(M) + ')');
      end;
      Exit(True);
    end;
  end;

  FCliMode := 0;
  if not FLoggedBackend then
  begin
    FLoggedBackend := True;
    LogDiag('WARN', 'No working Linux UI audio backend found (tried libpulse-simple, pw-play, paplay, aplay, ffplay, play)');
  end;
end;

procedure TLinuxUiAudioThread.Execute;
var
  DoPlay, DoRelease: Boolean;
  KindToPlay: TUISoundKind;
begin
  while not Terminated do
  begin
    DoPlay := False;
    DoRelease := False;
    KindToPlay := uskNav;

    EnterCriticalSection(FCS);
    try
      if FHasPending then
      begin
        DoPlay := True;
        KindToPlay := FPendingKind;
        FHasPending := False;
      end;
      if FReleaseReq then
      begin
        DoRelease := True;
        FReleaseReq := False;
      end;
    finally
      LeaveCriticalSection(FCS);
    end;

    if DoPlay then
    begin
      if not PlayViaPulseSimple(KindToPlay) then
        PlayViaCliFallback(KindToPlay);
    end
    else
    begin
      if DoRelease or ((FPaStream <> nil) and (GetTickCount64 - FPaLastUseTick >= 4000)) then
        ClosePaStream(True);
      Sleep(15);
    end;
  end;

  ClosePaStream(False);
  if FPaLib <> NilHandle then
  begin
    UnloadLibrary(FPaLib);
    FPaLib := NilHandle;
  end;
end;
{$ENDIF}

procedure PlayUiSound(AKind: TUISoundKind; AEnabled: Boolean = True);
var
  NowTick: QWord;
  {$IFDEF WINDOWS}
  WavFile: string;
  WavW: WideString;
  {$ENDIF}
begin
  if not AEnabled then Exit;

  NowTick := GetTickCount64;
  if (AKind = uskNav) and (NowTick - GLastUiSoundTick < 42) then Exit;
  GLastUiSoundTick := NowTick;

  {$IFDEF WINDOWS}
  WavFile := EnsureUiSoundWavFile(AKind);
  if (WavFile = '') or (not FileExists(WavFile)) then Exit;
  try
    WavW := UTF8Decode(WavFile);
    WinPlaySoundW(PWideChar(WavW), 0, WIN_SND_FILENAME or WIN_SND_ASYNC or WIN_SND_NODEFAULT);
  except
  end;
  {$ELSE}
  try
    if GUnixAudioThread = nil then
      GUnixAudioThread := TLinuxUiAudioThread.CreateWorker;
    GUnixAudioThread.EnqueueSound(AKind);
  except
  end;
  {$ENDIF}
end;

finalization
  SetScreenSaverInhibit(False);
  {$IFNDEF WINDOWS}
  if Assigned(GUnixAudioThread) then
  begin
    GUnixAudioThread.Terminate;
    GUnixAudioThread.WaitFor;
    FreeAndNil(GUnixAudioThread);
  end;
  if GX11InhibitLib <> NilHandle then
  begin
    UnloadLibrary(GX11InhibitLib);
    GX11InhibitLib := NilHandle;
  end;
  if GDBusLib <> NilHandle then
  begin
    UnloadLibrary(GDBusLib);
    GDBusLib := NilHandle;
  end;
  {$ENDIF}

end.