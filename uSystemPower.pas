{ ============================================================================
  uSystemPower.pas
  Process launching (native apps, UWP shell apps, isolated PWAs), graceful
  process termination (WM_CLOSE/SIGTERM before force-kill so browser cookies
  flush to disk), external window lifecycle tracking, virtual keyboard text
  injection, OS autostart registration, single-instance guard, and system power.
  ============================================================================ }
unit uSystemPower;

{$mode objfpc}{$H+}

interface

uses
  {$IFDEF WINDOWS}
  Windows, Registry, ActiveX,
  {$ENDIF}
  {$IFDEF UNIX}
  Unix, BaseUnix, dynlibs,
  {$ENDIF}
  Classes, SysUtils, Process, FileUtil, Clipbrd,
  uTypes, uScreenInhibit;

type
  TPowerAction = (paCloseApp, paSleep, paReboot, paShutdown);
  TPtrUIntArray = array of PtrUInt;
  TDisplayOutputInfo = record
    Id: string;
    LabelText: string;
    IsInternal: Boolean;
    IsConnected: Boolean;
    IsPoweredOn: Boolean;
  end;
  TDisplayOutputArray = array of TDisplayOutputInfo;

function AcquireSingleInstanceLock: Boolean;
procedure ReleaseSingleInstanceLock;
function EnumerateDisplayOutputs: TDisplayOutputArray;
function IsDisplayOutputPoweredOn(const aOutputId: string; out aMatched: Boolean): Boolean;

function NormalizePwaUrl(const RawUrl: string): string;
function FindMpvExecutablePath: string;
function LaunchItemAndWaitGuard(
  Item: TLauncherItem;
  const DefaultBrowser: string
): TProcess;
function LaunchPwaBrowserProfileManager(
  const PreferredBrowser, DefaultBrowser, PwaUserAgent: string;
  IsolatedProfile: Boolean;
  out ErrMsg: string
): TProcess;

procedure TerminateExternalProcessTree(
  Proc: TProcess;
  const RawCommandLine: string
);

function IsWaylandSession: Boolean;
function IsGeckoBrowserCmd(const Browser: string): Boolean;
{$IFNDEF WINDOWS}
function IsX11OurProcessForeground: Boolean;
{$ENDIF}
function IsExternalProcessAlive(Pid: Integer): Boolean;
function IsCommandExecutableRunning(const RawCommandLine: string): Boolean;
procedure YieldLauncherWindowToBackground(aWinHandle: PtrUInt);
procedure MinimizeLauncherWindowNoActivate(aWinHandle: PtrUInt);
procedure BringExternalWindowToForeground(aWnd: PtrUInt);
procedure MarkWindowFullscreenAboveTaskbar(aWnd: PtrUInt; aFullscreen: Boolean);
function IsWindowsTaskbarForeground: Boolean;
procedure RestoreLauncherWindowToForeground(aWinHandle: PtrUInt; aLeft, aTop, aWidth, aHeight: Integer);
procedure ForceOverlayWindowToForeground(aWinHandle: PtrUInt; aKeepTopMost: Boolean = True; const aWindowTitle: string = '');
procedure RaiseModalOverlayOverOwner(aOwnerHandle, aChildHandle: PtrUInt; const aChildTitle: string = '');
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
function CloseActiveWaylandForeignToplevel: Boolean;
function SendCloseShortcutFallback(APreferBrowserTabClose: Boolean): Boolean;
function CaptureExternalForegroundWindow: string;
procedure RestoreExternalForegroundWindow(const WinRef: string);
function SendTextToExternalWindow(const WinRef, TextToSend: string; SendEnter: Boolean;
  AllowClipboardFallback: Boolean = True): Boolean;
function WasLaunchedViaAutostart: Boolean;
function IsAutostartEnabled: Boolean;
function SetAutostartEnabled(aEnable: Boolean): Boolean;
function IsGamescopeInstalled: Boolean;
function IsWaylandSessionRegistered: Boolean;
function SetWaylandSessionEnabled(aEnable: Boolean; out aErrMsg: string): Boolean;
function IsNetworkConnected: Boolean;
function ExecuteSystemPower(aAction: TPowerAction): Boolean;

implementation

function WasLaunchedViaAutostart: Boolean;
var
  I: Integer;
  Arg: string;
begin
  Result := False;
  for I := 1 to ParamCount do
  begin
    Arg := LowerCase(Trim(ParamStr(I)));
    if (Arg = '--autostart') or (Arg = '-autostart') or (Arg = '/autostart') then
      Exit(True);
  end;
end;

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

function NormalizePwaUrl(const RawUrl: string): string;
var
  S, LowS, Safe, HostPart, AfterColon: string;
  I, ColonPos, SlashPos, SchemeLen: Integer;
  Ch: Char;
  IsHostPort: Boolean;
begin
  Result := '';
  S := Trim(RawUrl);
  if S = '' then Exit;

  // Reject any control characters (CR/LF/NUL/TAB/etc.)
  Safe := '';
  for I := 1 to Length(S) do
  begin
    Ch := S[I];
    if (Ord(Ch) < 32) or (Ord(Ch) = 127) then
    begin
      if (Ch = #13) or (Ch = #10) then Continue;
      Exit('');
    end;
    Safe := Safe + Ch;
  end;
  S := Trim(Safe);
  if S = '' then Exit;

  LowS := LowerCase(S);
  if Pos('://', LowS) > 0 then
  begin
    if (Pos('http://', LowS) <> 1) and (Pos('https://', LowS) <> 1) then
      Exit('');
  end
  else
  begin
    // Reject dangerous non-HTTP schemes like javascript:, data:, file:, about:, vbscript:
    ColonPos := Pos(':', LowS);
    SlashPos := Pos('/', LowS);
    if (ColonPos > 0) and ((SlashPos = 0) or (ColonPos < SlashPos)) then
    begin
      AfterColon := Copy(LowS, ColonPos + 1, Length(LowS));
      if Pos('/', AfterColon) > 0 then
        AfterColon := Copy(AfterColon, 1, Pos('/', AfterColon) - 1);
      IsHostPort := (AfterColon <> '');
      for I := 1 to Length(AfterColon) do
        if not (AfterColon[I] in ['0'..'9']) then
        begin
          IsHostPort := False;
          Break;
        end;
      if not IsHostPort then
        Exit('');
    end;
    S := 'https://' + S;
    LowS := LowerCase(S);
  end;

  if Pos('https://', LowS) = 1 then SchemeLen := 8
  else if Pos('http://', LowS) = 1 then SchemeLen := 7
  else Exit('');

  HostPart := Copy(S, SchemeLen + 1, Length(S));
  SlashPos := Pos('/', HostPart);
  if SlashPos > 0 then
    HostPart := Copy(HostPart, 1, SlashPos - 1);
  if (Trim(HostPart) = '') or (Pos(' ', HostPart) > 0) or
     (Pos('"', HostPart) > 0) or (Pos('''', HostPart) > 0) then
    Exit('');

  // Percent-encode quotes, whitespace, and shell/CLI metacharacters to prevent
  // browser CLI argument injection (especially via CreateProcessW on Windows).
  Safe := '';
  for I := 1 to Length(S) do
  begin
    case S[I] of
      ' ': Safe := Safe + '%20';
      '"': Safe := Safe + '%22';
      '''': Safe := Safe + '%27';
      '<': Safe := Safe + '%3C';
      '>': Safe := Safe + '%3E';
      '`': Safe := Safe + '%60';
      else Safe := Safe + S[I];
    end;
  end;
  Result := Safe;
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
            (Pos('zen', LowB) > 0) or
            (Pos('mullvad', LowB) > 0) or
            (Pos('icecat', LowB) > 0);
end;

function IsChromiumBrowserCmd(const Browser: string): Boolean;
var
  LowB: string;
begin
  LowB := LowerCase(Browser);
  Result := (Pos('chrom', LowB) > 0) or
            (Pos('brave', LowB) > 0) or
            (Pos('edge', LowB) > 0) or
            (Pos('vivaldi', LowB) > 0) or
            (Pos('opera', LowB) > 0) or
            (Pos('thorium', LowB) > 0) or
            (Pos('iridium', LowB) > 0) or
            (Pos('helium', LowB) > 0) or
            (Pos('cromite', LowB) > 0);
end;

function IsSnapBrowserCmd(const BrowserExe, RawPref: string): Boolean;
{$IFNDEF WINDOWS}
var
  FS: TFileStream;
  Buf: AnsiString;
  N: Integer;
{$ENDIF}
begin
  Result := (Pos('/snap/', LowerCase(BrowserExe)) > 0) or
            (Pos('/snap/', LowerCase(RawPref)) > 0) or
            (Pos('snap run', LowerCase(RawPref)) > 0) or
            (Pos('snapd', LowerCase(RawPref)) > 0);
  {$IFNDEF WINDOWS}
  // Ubuntu/Mint ship /usr/bin/firefox and /usr/bin/chromium as tiny shell wrappers that exec /snap/bin/...
  if (not Result) and (BrowserExe <> '') and FileExists(BrowserExe) then
  begin
    try
      FS := TFileStream.Create(BrowserExe, fmOpenRead or fmShareDenyNone);
      try
        if (FS.Size > 4) and (FS.Size <= 8192) then
        begin
          SetLength(Buf, FS.Size);
          N := FS.Read(Buf[1], FS.Size);
          if N > 0 then
          begin
            SetLength(Buf, N);
            if (Copy(Buf, 1, 2) = '#!') and
               ((Pos('/snap/', LowerCase(string(Buf))) > 0) or
                (Pos('snap run', LowerCase(string(Buf))) > 0) or
                (Pos('snap/bin', LowerCase(string(Buf))) > 0)) then
              Result := True;
          end;
        end;
      finally
        FS.Free;
      end;
    except
    end;
  end;
  {$ENDIF}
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

{$IFNDEF WINDOWS}
function RunHostCommandCapture(const aExe: string; const aParams: array of string; out aOut: string; aTimeoutMs: Integer = 2000): Boolean;
var
  Proc: TProcess;
  Buf: array[0..1023] of Char;
  Avail: DWord;
  BytesRead, K: Integer;
  Chunk: string;
  StartTick: QWord;
begin
  Result := False;
  aOut := '';
  if Trim(aExe) = '' then Exit;
  Proc := TProcess.Create(nil);
  try
    try
      Proc.Executable := aExe;
      for K := 0 to High(aParams) do
        Proc.Parameters.Add(aParams[K]);
      SanitizeAppImageChildEnvironment(Proc);
      Proc.Options := [poUsePipes, poStderrToOutPut, poNoConsole];
      Proc.Execute;
      StartTick := GetTickCount64;
      while Proc.Running do
      begin
        Avail := Proc.Output.NumBytesAvailable;
        while Avail > 0 do
        begin
          if Avail > SizeOf(Buf) then Avail := SizeOf(Buf);
          BytesRead := Proc.Output.Read(Buf[0], Avail);
          if BytesRead <= 0 then Break;
          SetString(Chunk, PChar(@Buf[0]), BytesRead);
          if Length(aOut) < 262144 then
            aOut := aOut + Chunk;
          Avail := Proc.Output.NumBytesAvailable;
        end;
        if (aTimeoutMs > 0) and (GetTickCount64 - StartTick >= QWord(aTimeoutMs)) then
        begin
          try
            Proc.Terminate(0);
          except
          end;
          Exit(False);
        end;
        Sleep(10);
      end;
      // Drain remaining buffered stdout after exit
      Avail := Proc.Output.NumBytesAvailable;
      while Avail > 0 do
      begin
        if Avail > SizeOf(Buf) then Avail := SizeOf(Buf);
        BytesRead := Proc.Output.Read(Buf[0], Avail);
        if BytesRead <= 0 then Break;
        SetString(Chunk, PChar(@Buf[0]), BytesRead);
        if Length(aOut) < 262144 then
          aOut := aOut + Chunk;
        Avail := Proc.Output.NumBytesAvailable;
      end;
      Result := (Proc.ExitStatus = 0);
    except
      Result := False;
    end;
  finally
    Proc.Free;
  end;
end;
{$ENDIF}

function IsCommandExecutableRunning(const RawCommandLine: string): Boolean;
{$IFDEF WINDOWS}
const
  TH32CS_SNAPPROCESS = $00000002;
var
  ExeToken, ExeName, TargetLow, CurLow: string;
  Snap: THandle;
  PE: TWinProcessEntry32W;
begin
  Result := False;
  ExeToken := SplitCmdLineTokens(RawCommandLine, nil);
  if ExeToken = '' then Exit;
  ExeName := ExtractFileName(ExeToken);
  if ExeName = '' then Exit;
  if LowerCase(ExtractFileExt(ExeName)) = '' then
    ExeName := ExeName + '.exe';
  TargetLow := LowerCase(ExeName);

  Snap := WinCreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (Snap = 0) or (Snap = INVALID_HANDLE_VALUE) then Exit;
  try
    FillChar(PE, SizeOf(PE), 0);
    PE.dwSize := SizeOf(PE);
    if WinProcess32FirstW(Snap, PE) then
    begin
      repeat
        CurLow := LowerCase(ExtractFileName(UTF8Encode(WideString(PWideChar(@PE.szExeFile[0])))));
        if CurLow = TargetLow then
        begin
          Result := True;
          Break;
        end;
      until not WinProcess32NextW(Snap, PE);
    end;
  finally
    CloseHandle(Snap);
  end;
end;
{$ELSE}
var
  ExeToken, ExeName, LowExe, TargetApp, OutStr, FlatpakExe, PgrepExe: string;
  Tokens, LinesSL: TStringList;
  I: Integer;
  Proc: TProcess;
begin
  Result := False;
  Tokens := TStringList.Create;
  try
    ExeToken := SplitCmdLineTokens(RawCommandLine, Tokens);
    if ExeToken = '' then Exit;
    ExeName := ExtractFileName(ExeToken);
    if ExeName = '' then Exit;
    LowExe := LowerCase(ExeName);

    // Handle Flatpak launchers by querying active Flatpak app IDs
    if LowExe = 'flatpak' then
    begin
      TargetApp := '';
      for I := 1 to Tokens.Count - 1 do
      begin
        if LowerCase(Tokens[I]) = 'run' then Continue;
        if (Tokens[I] <> '') and (Tokens[I][1] = '-') then Continue;
        if Pos('.', Tokens[I]) > 0 then
        begin
          TargetApp := LowerCase(Trim(Tokens[I]));
          Break;
        end;
      end;
      if TargetApp <> '' then
      begin
        FlatpakExe := FindDefaultExecutablePath('flatpak');
        if (FlatpakExe <> '') and RunHostCommandCapture(FlatpakExe, ['ps', '--columns=application'], OutStr, 1500) then
        begin
          LinesSL := TStringList.Create;
          try
            LinesSL.Text := OutStr;
            for I := 0 to LinesSL.Count - 1 do
              if LowerCase(Trim(LinesSL[I])) = TargetApp then
                Exit(True);
          finally
            LinesSL.Free;
          end;
        end;
      end;
      Exit(False);
    end;

    // Handle Snap launchers (snap run <app>)
    TargetApp := ChangeFileExt(ExeName, '');
    if LowExe = 'snap' then
    begin
      for I := 1 to Tokens.Count - 1 do
      begin
        if LowerCase(Tokens[I]) = 'run' then Continue;
        if (Tokens[I] <> '') and (Tokens[I][1] = '-') then Continue;
        TargetApp := ExtractFileName(Tokens[I]);
        Break;
      end;
    end;
    if TargetApp = '' then Exit(False);

    PgrepExe := FindDefaultExecutablePath('pgrep');
    if PgrepExe = '' then PgrepExe := 'pgrep';
    Proc := TProcess.Create(nil);
    try
      try
        Proc.Executable := PgrepExe;
        Proc.Parameters.Add('-x');
        Proc.Parameters.Add('-i');
        Proc.Parameters.Add(TargetApp);
        SanitizeAppImageChildEnvironment(Proc);
        Proc.Options := [poWaitOnExit, poNoConsole];
        Proc.Execute;
        Result := (Proc.ExitStatus = 0);
      except
        Result := False;
      end;
    finally
      Proc.Free;
    end;
  finally
    Tokens.Free;
  end;
end;
{$ENDIF}

procedure YieldLauncherWindowToBackground(aWinHandle: PtrUInt);
begin
  {$IFDEF WINDOWS}
  if aWinHandle = 0 then ;
  WinAllowSetForegroundWindow(WIN_ASFW_ANY);
  {$ELSE}
  if aWinHandle = 0 then ;
  {$ENDIF}
end;

{$IFNDEF WINDOWS}
const
  X11_CLIENT_MESSAGE = 33;
  X11_REVERT_TO_PARENT = 2;
  X11_SUBSTRUCTURE_REDIRECT_MASK = PtrInt($00100000);
  X11_SUBSTRUCTURE_NOTIFY_MASK   = PtrInt($00080000);

{$PUSH}{$PACKRECORDS C}
type
  TX11ClientMessageEvent = record
    EvType: LongInt;
    Serial: PtrUInt;
    SendEvent: LongInt;
    Display: Pointer;
    Window: PtrUInt;
    MessageType: PtrUInt;
    Format: LongInt;
    DataL: array[0..4] of PtrInt;
    Pad: array[0..15] of PtrInt;
  end;
{$POP}

type
  PX11UInt = ^PtrUInt;
  TX11UIntArray = array[0..65535] of PtrUInt;
  PX11UIntArray = ^TX11UIntArray;

  TX11OpenDisplayFn = function(DisplayName: PChar): Pointer; cdecl;
  TX11CloseDisplayFn = function(Display: Pointer): LongInt; cdecl;
  TX11DefaultRootWindowFn = function(Display: Pointer): PtrUInt; cdecl;
  TX11InternAtomFn = function(Display: Pointer; AtomName: PChar; OnlyIfExists: LongInt): PtrUInt; cdecl;
  TX11GetWindowPropertyFn = function(
    Display: Pointer; W, Prop: PtrUInt;
    LongOffset, LongLength: PtrInt; Del: LongInt; ReqType: PtrUInt;
    out ActualType: PtrUInt; out ActualFormat: LongInt;
    out NItems, BytesAfter: PtrUInt; out PropData: PByte
  ): LongInt; cdecl;
  TX11FreeFn = function(Data: Pointer): LongInt; cdecl;
  TX11SendEventFn = function(Display: Pointer; W: PtrUInt; Propagate: LongInt; EventMask: PtrInt; EventSend: Pointer): LongInt; cdecl;
  TX11RaiseWindowFn = function(Display: Pointer; W: PtrUInt): LongInt; cdecl;
  TX11SetInputFocusFn = function(Display: Pointer; Focus: PtrUInt; RevertTo: LongInt; Time: PtrUInt): LongInt; cdecl;
  TX11FlushFn = function(Display: Pointer): LongInt; cdecl;
  TX11SetTransientForHintFn = function(Display: Pointer; W, PropWindow: PtrUInt): LongInt; cdecl;

var
  GX11FocusLib: TLibHandle = NilHandle;
  GX11FocusLoadTried: Boolean = False;
  GX11FocusReady: Boolean = False;
  GX11FocusOpenDisplay: TX11OpenDisplayFn = nil;
  GX11FocusCloseDisplay: TX11CloseDisplayFn = nil;
  GX11FocusDefaultRootWindow: TX11DefaultRootWindowFn = nil;
  GX11FocusInternAtom: TX11InternAtomFn = nil;
  GX11FocusGetWindowProperty: TX11GetWindowPropertyFn = nil;
  GX11FocusFree: TX11FreeFn = nil;
  GX11FocusSendEvent: TX11SendEventFn = nil;
  GX11FocusRaiseWindow: TX11RaiseWindowFn = nil;
  GX11FocusSetInputFocus: TX11SetInputFocusFn = nil;
  GX11FocusFlush: TX11FlushFn = nil;
  GX11FocusSetTransientForHint: TX11SetTransientForHintFn = nil;

function EnsureX11FocusLoaded: Boolean;
begin
  if GX11FocusLoadTried then Exit(GX11FocusReady);
  GX11FocusLoadTried := True;
  GX11FocusLib := LoadLibrary('libX11.so.6');
  if GX11FocusLib = NilHandle then
    GX11FocusLib := LoadLibrary('libX11.so');
  if GX11FocusLib = NilHandle then Exit(False);

  Pointer(GX11FocusOpenDisplay) := GetProcedureAddress(GX11FocusLib, 'XOpenDisplay');
  Pointer(GX11FocusCloseDisplay) := GetProcedureAddress(GX11FocusLib, 'XCloseDisplay');
  Pointer(GX11FocusDefaultRootWindow) := GetProcedureAddress(GX11FocusLib, 'XDefaultRootWindow');
  Pointer(GX11FocusInternAtom) := GetProcedureAddress(GX11FocusLib, 'XInternAtom');
  Pointer(GX11FocusGetWindowProperty) := GetProcedureAddress(GX11FocusLib, 'XGetWindowProperty');
  Pointer(GX11FocusFree) := GetProcedureAddress(GX11FocusLib, 'XFree');
  Pointer(GX11FocusSendEvent) := GetProcedureAddress(GX11FocusLib, 'XSendEvent');
  Pointer(GX11FocusRaiseWindow) := GetProcedureAddress(GX11FocusLib, 'XRaiseWindow');
  Pointer(GX11FocusSetInputFocus) := GetProcedureAddress(GX11FocusLib, 'XSetInputFocus');
  Pointer(GX11FocusFlush) := GetProcedureAddress(GX11FocusLib, 'XFlush');
  Pointer(GX11FocusSetTransientForHint) := GetProcedureAddress(GX11FocusLib, 'XSetTransientForHint');

  GX11FocusReady :=
    Assigned(GX11FocusOpenDisplay) and Assigned(GX11FocusCloseDisplay) and
    Assigned(GX11FocusDefaultRootWindow) and Assigned(GX11FocusInternAtom) and
    Assigned(GX11FocusGetWindowProperty) and Assigned(GX11FocusFree) and
    Assigned(GX11FocusSendEvent) and Assigned(GX11FocusRaiseWindow) and
    Assigned(GX11FocusFlush);
  Result := GX11FocusReady;
end;

function X11ReadWindowPid(Dpy: Pointer; Win, AtomPid: PtrUInt): PtrUInt;
var
  ActualType, NItems, BytesAfter: PtrUInt;
  ActualFormat: LongInt;
  PropData: PByte;
begin
  Result := 0;
  if (Dpy = nil) or (Win = 0) or (AtomPid = 0) then Exit;
  PropData := nil;
  ActualType := 0;
  ActualFormat := 0;
  NItems := 0;
  BytesAfter := 0;
  if GX11FocusGetWindowProperty(Dpy, Win, AtomPid, 0, 1, 0, 0,
       ActualType, ActualFormat, NItems, BytesAfter, PropData) = 0 then
  begin
    try
      if (PropData <> nil) and (NItems >= 1) and (ActualFormat = 32) then
        Result := PX11UInt(PropData)^;
    finally
      if PropData <> nil then GX11FocusFree(PropData);
    end;
  end;
end;

function X11FindOurProcessWindow(Dpy: Pointer): PtrUInt;
var
  Root, AtomClientList, AtomPid, MyPid: PtrUInt;
  ActualType, NItems, BytesAfter: PtrUInt;
  I, MaxItems: Integer;
  ActualFormat: LongInt;
  PropData: PByte;
  WinList: PX11UIntArray;
begin
  Result := 0;
  if Dpy = nil then Exit;
  MyPid := PtrUInt(GetProcessID);
  Root := GX11FocusDefaultRootWindow(Dpy);
  AtomClientList := GX11FocusInternAtom(Dpy, '_NET_CLIENT_LIST', 1);
  AtomPid := GX11FocusInternAtom(Dpy, '_NET_WM_PID', 1);
  if (Root = 0) or (AtomClientList = 0) or (AtomPid = 0) then Exit;

  PropData := nil;
  ActualType := 0;
  ActualFormat := 0;
  NItems := 0;
  BytesAfter := 0;
  if GX11FocusGetWindowProperty(Dpy, Root, AtomClientList, 0, 4096, 0, 0,
       ActualType, ActualFormat, NItems, BytesAfter, PropData) = 0 then
  begin
    try
      if (PropData <> nil) and (NItems > 0) and (ActualFormat = 32) then
      begin
        WinList := PX11UIntArray(PropData);
        if NItems > 65536 then MaxItems := 65536 else MaxItems := Integer(NItems);
        for I := 0 to MaxItems - 1 do
        begin
          if X11ReadWindowPid(Dpy, WinList^[I], AtomPid) = MyPid then
          begin
            Result := WinList^[I];
            Break;
          end;
        end;
      end;
    finally
      if PropData <> nil then GX11FocusFree(PropData);
    end;
  end;
end;

function IsX11OurProcessForeground: Boolean;
var
  Dpy: Pointer;
  Root, AtomActive, AtomPid, ActiveWin, ActualType, NItems, BytesAfter: PtrUInt;
  ActualFormat: LongInt;
  PropData: PByte;
begin
  Result := False;
  if Trim(GetEnvironmentVariable('DISPLAY')) = '' then Exit;
  if not EnsureX11FocusLoaded then Exit;
  Dpy := GX11FocusOpenDisplay(nil);
  if Dpy = nil then Exit;
  try
    try
      Root := GX11FocusDefaultRootWindow(Dpy);
      AtomActive := GX11FocusInternAtom(Dpy, '_NET_ACTIVE_WINDOW', 1);
      AtomPid := GX11FocusInternAtom(Dpy, '_NET_WM_PID', 1);
      if (Root = 0) or (AtomActive = 0) or (AtomPid = 0) then Exit;

      PropData := nil;
      ActualType := 0;
      ActualFormat := 0;
      NItems := 0;
      BytesAfter := 0;
      if GX11FocusGetWindowProperty(Dpy, Root, AtomActive, 0, 1, 0, 0,
           ActualType, ActualFormat, NItems, BytesAfter, PropData) = 0 then
      begin
        try
          if (PropData <> nil) and (NItems >= 1) and (ActualFormat = 32) then
          begin
            ActiveWin := PX11UInt(PropData)^;
            if ActiveWin <> 0 then
              Result := (X11ReadWindowPid(Dpy, ActiveWin, AtomPid) = PtrUInt(GetProcessID));
          end;
        finally
          if PropData <> nil then GX11FocusFree(PropData);
        end;
      end;
    except
      Result := False;
    end;
  finally
    GX11FocusCloseDisplay(Dpy);
  end;
end;

function ActivateX11OurProcessWindow: Boolean;
var
  Dpy: Pointer;
  Root, MyWin, AtomActive: PtrUInt;
  Ev: TX11ClientMessageEvent;
begin
  Result := False;
  if Trim(GetEnvironmentVariable('DISPLAY')) = '' then Exit;
  if not EnsureX11FocusLoaded then Exit;
  Dpy := GX11FocusOpenDisplay(nil);
  if Dpy = nil then Exit;
  try
    try
      Root := GX11FocusDefaultRootWindow(Dpy);
      MyWin := X11FindOurProcessWindow(Dpy);
      AtomActive := GX11FocusInternAtom(Dpy, '_NET_ACTIVE_WINDOW', 0);
      if (Root <> 0) and (MyWin <> 0) and (AtomActive <> 0) then
      begin
        FillChar(Ev, SizeOf(Ev), 0);
        Ev.EvType := X11_CLIENT_MESSAGE;
        Ev.SendEvent := 1;
        Ev.Display := Dpy;
        Ev.Window := MyWin;
        Ev.MessageType := AtomActive;
        Ev.Format := 32;
        // Source indication = 2 (pager/active request) so EWMH WMs honor activation during startup
        Ev.DataL[0] := 2;
        Ev.DataL[1] := 0;
        Ev.DataL[2] := 0;
        GX11FocusSendEvent(Dpy, Root, 0,
          X11_SUBSTRUCTURE_REDIRECT_MASK or X11_SUBSTRUCTURE_NOTIFY_MASK, @Ev);
        GX11FocusRaiseWindow(Dpy, MyWin);
        if Assigned(GX11FocusSetInputFocus) then
          GX11FocusSetInputFocus(Dpy, MyWin, X11_REVERT_TO_PARENT, 0);
        GX11FocusFlush(Dpy);
        Result := True;
      end;
    except
      Result := False;
    end;
  finally
    GX11FocusCloseDisplay(Dpy);
  end;
end;
{$ENDIF}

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

  // Fallback 2: Unlock Windows foreground lock with a zero-effect Alt tap (TeleBento has no menu bar)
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

  // Drop TOPMOST only AFTER focus is acquired so TeleBento covers taskbar without blocking future apps
  SetWindowPos(TargetWnd, HWND_NOTOPMOST, aLeft, aTop, aWidth, aHeight, SWP_SHOWWINDOW);
end;
{$ELSE}
var
  XdoExe, WmctrlExe, OutStr, PidStr, LineStr, WidHex: string;
  SL, Tokens: TStringList;
  I: Integer;
begin
  if (aWinHandle = 0) and (aLeft = 0) and (aTop = 0) and (aWidth = 0) and (aHeight = 0) then ;
  // 1. Native X11 EWMH _NET_ACTIVE_WINDOW + XRaiseWindow (zero subprocesses, works without xdotool/wmctrl)
  if Trim(GetEnvironmentVariable('DISPLAY')) <> '' then
  begin
    if ActivateX11OurProcessWindow and IsX11OurProcessForeground then
      Exit;
  end;
  if IsWaylandSession then Exit;
  // 2. Fallback to xdotool / wmctrl if installed on X11
  PidStr := IntToStr(Int64(GetProcessID));
  XdoExe := FindDefaultExecutablePath('xdotool');
  if XdoExe <> '' then
  begin
    RunHostCommandCapture(XdoExe, ['search', '--pid', PidStr, 'windowactivate'], OutStr, 1500);
    Exit;
  end;
  WmctrlExe := FindDefaultExecutablePath('wmctrl');
  if WmctrlExe <> '' then
  begin
    if RunHostCommandCapture(WmctrlExe, ['-lp'], OutStr, 1500) then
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
            RunHostCommandCapture(WmctrlExe, ['-i', '-a', WidHex], OutStr, 1500);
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
      if RunHostCommandCapture(XdoExe, ['search', '--onlyvisible', '--name', Trim(aWindowTitle)], OutStr, 1500) then
        TargetWid := LastNonEmptyLine(OutStr);
    end;
    if TargetWid = '' then
    begin
      if RunHostCommandCapture(XdoExe, ['search', '--onlyvisible', '--pid', PidStr], OutStr, 1500) then
        TargetWid := LastNonEmptyLine(OutStr);
    end;
    if TargetWid <> '' then
    begin
      RunHostCommandCapture(XdoExe, ['windowraise', TargetWid, 'windowactivate', TargetWid, 'windowfocus', TargetWid], OutStr, 1500);
      Exit;
    end;
  end;

  WmctrlExe := FindDefaultExecutablePath('wmctrl');
  if WmctrlExe <> '' then
  begin
    if RunHostCommandCapture(WmctrlExe, ['-lp'], OutStr, 1500) then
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
        RunHostCommandCapture(WmctrlExe, ['-i', '-a', TargetWid], OutStr, 1500);
    end;
  end;
end;
{$ENDIF}


{$IFNDEF WINDOWS}
function X11ReadWindowTitle(Dpy: Pointer; Win, AtomNetWmName, AtomWmName: PtrUInt): string;
var
  ActualType, NItems, BytesAfter: PtrUInt;
  ActualFormat: LongInt;
  PropData: PByte;
  TmpStr: AnsiString;
begin
  Result := '';
  if (Dpy = nil) or (Win = 0) then Exit;
  if AtomNetWmName <> 0 then
  begin
    PropData := nil;
    ActualType := 0; ActualFormat := 0; NItems := 0; BytesAfter := 0;
    if GX11FocusGetWindowProperty(Dpy, Win, AtomNetWmName, 0, 256, 0, 0,
         ActualType, ActualFormat, NItems, BytesAfter, PropData) = 0 then
    begin
      try
        if (PropData <> nil) and (NItems > 0) and (ActualFormat = 8) then
        begin
          SetString(TmpStr, PAnsiChar(PropData), Integer(NItems));
          Result := Trim(string(TmpStr));
        end;
      finally
        if PropData <> nil then GX11FocusFree(PropData);
      end;
    end;
  end;
  if (Result = '') and (AtomWmName <> 0) then
  begin
    PropData := nil;
    ActualType := 0; ActualFormat := 0; NItems := 0; BytesAfter := 0;
    if GX11FocusGetWindowProperty(Dpy, Win, AtomWmName, 0, 256, 0, 0,
         ActualType, ActualFormat, NItems, BytesAfter, PropData) = 0 then
    begin
      try
        if (PropData <> nil) and (NItems > 0) and (ActualFormat = 8) then
        begin
          SetString(TmpStr, PAnsiChar(PropData), Integer(NItems));
          Result := Trim(string(TmpStr));
        end;
      finally
        if PropData <> nil then GX11FocusFree(PropData);
      end;
    end;
  end;
end;

function X11WindowHasAtomProp(Dpy: Pointer; Win, PropAtom, TargetAtom: PtrUInt): Boolean;
var
  ActualType, NItems, BytesAfter: PtrUInt;
  ActualFormat, I, MaxItems: LongInt;
  PropData: PByte;
  Atoms: PX11UIntArray;
begin
  Result := False;
  if (Dpy = nil) or (Win = 0) or (PropAtom = 0) or (TargetAtom = 0) then Exit;
  PropData := nil;
  ActualType := 0; ActualFormat := 0; NItems := 0; BytesAfter := 0;
  if GX11FocusGetWindowProperty(Dpy, Win, PropAtom, 0, 64, 0, 0,
       ActualType, ActualFormat, NItems, BytesAfter, PropData) = 0 then
  begin
    try
      if (PropData <> nil) and (NItems > 0) and (ActualFormat = 32) then
      begin
        Atoms := PX11UIntArray(PropData);
        if NItems > 64 then MaxItems := 64 else MaxItems := LongInt(NItems);
        for I := 0 to MaxItems - 1 do
          if Atoms^[I] = TargetAtom then Exit(True);
      end;
    finally
      if PropData <> nil then GX11FocusFree(PropData);
    end;
  end;
end;

procedure X11SendNetWmStateAdd(Dpy: Pointer; Root, Win, AtomNetWmState, StateAtom1, StateAtom2: PtrUInt);
var
  Ev: TX11ClientMessageEvent;
begin
  if (Dpy = nil) or (Root = 0) or (Win = 0) or (AtomNetWmState = 0) then Exit;
  FillChar(Ev, SizeOf(Ev), 0);
  Ev.EvType := X11_CLIENT_MESSAGE;
  Ev.SendEvent := 1;
  Ev.Display := Dpy;
  Ev.Window := Win;
  Ev.MessageType := AtomNetWmState;
  Ev.Format := 32;
  Ev.DataL[0] := 1; // _NET_WM_STATE_ADD
  Ev.DataL[1] := PtrInt(StateAtom1);
  Ev.DataL[2] := PtrInt(StateAtom2);
  Ev.DataL[3] := 2; // source indication: pager/active request
  Ev.DataL[4] := 0;
  GX11FocusSendEvent(Dpy, Root, 0,
    X11_SUBSTRUCTURE_REDIRECT_MASK or X11_SUBSTRUCTURE_NOTIFY_MASK, @Ev);
end;
{$ENDIF}

procedure RaiseModalOverlayOverOwner(aOwnerHandle, aChildHandle: PtrUInt; const aChildTitle: string = '');
{$IFDEF WINDOWS}
var
  OwnerWnd, ChildWnd: Windows.HWND;
begin
  if aChildTitle = '' then ;
  if aOwnerHandle <> 0 then
  begin
    OwnerWnd := Windows.HWND(aOwnerHandle);
    if IsWindow(OwnerWnd) then
      SetWindowPos(OwnerWnd, HWND_NOTOPMOST, 0, 0, 0, 0,
        SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE);
  end;
  if aChildHandle <> 0 then
  begin
    ChildWnd := Windows.HWND(aChildHandle);
    if IsWindow(ChildWnd) then
    begin
      SetWindowPos(ChildWnd, HWND_TOPMOST, 0, 0, 0, 0,
        SWP_NOMOVE or SWP_NOSIZE or SWP_SHOWWINDOW);
      BringWindowToTop(ChildWnd);
      SetForegroundWindow(ChildWnd);
      Windows.SetActiveWindow(ChildWnd);
      Windows.SetFocus(ChildWnd);
    end;
  end;
end;
{$ELSE}
var
  Dpy: Pointer;
  Root, AtomClientList, AtomPid, AtomState, AtomFullScreen, AtomAbove, AtomModal,
  AtomActive, AtomNetWmName, AtomWmName, MyPid, OwnerWin, FallbackOwner, ChildWin, CandWin: PtrUInt;
  ActualType, NItems, BytesAfter: PtrUInt;
  ActualFormat, I, MaxItems: LongInt;
  PropData: PByte;
  WinList: PX11UIntArray;
  CandTitle, WantTitle: string;
  IsFs: Boolean;
  Ev: TX11ClientMessageEvent;
begin
  if (aOwnerHandle = 0) and (aChildHandle = 0) then ;
  WantTitle := LowerCase(Trim(aChildTitle));
  if (Trim(GetEnvironmentVariable('DISPLAY')) <> '') and EnsureX11FocusLoaded then
  begin
    Dpy := GX11FocusOpenDisplay(nil);
    if Dpy <> nil then
    begin
      try
        try
          MyPid := PtrUInt(GetProcessID);
          Root := GX11FocusDefaultRootWindow(Dpy);
          AtomClientList := GX11FocusInternAtom(Dpy, '_NET_CLIENT_LIST', 1);
          AtomPid := GX11FocusInternAtom(Dpy, '_NET_WM_PID', 1);
          AtomState := GX11FocusInternAtom(Dpy, '_NET_WM_STATE', 0);
          AtomFullScreen := GX11FocusInternAtom(Dpy, '_NET_WM_STATE_FULLSCREEN', 0);
          AtomAbove := GX11FocusInternAtom(Dpy, '_NET_WM_STATE_ABOVE', 0);
          AtomModal := GX11FocusInternAtom(Dpy, '_NET_WM_STATE_MODAL', 0);
          AtomActive := GX11FocusInternAtom(Dpy, '_NET_ACTIVE_WINDOW', 0);
          AtomNetWmName := GX11FocusInternAtom(Dpy, '_NET_WM_NAME', 1);
          AtomWmName := GX11FocusInternAtom(Dpy, 'WM_NAME', 1);
          OwnerWin := 0;
          FallbackOwner := 0;
          ChildWin := 0;
          if (Root <> 0) and (AtomClientList <> 0) and (AtomPid <> 0) then
          begin
            PropData := nil;
            ActualType := 0; ActualFormat := 0; NItems := 0; BytesAfter := 0;
            if GX11FocusGetWindowProperty(Dpy, Root, AtomClientList, 0, 4096, 0, 0,
                 ActualType, ActualFormat, NItems, BytesAfter, PropData) = 0 then
            begin
              try
                if (PropData <> nil) and (NItems > 0) and (ActualFormat = 32) then
                begin
                  WinList := PX11UIntArray(PropData);
                  if NItems > 65536 then MaxItems := 65536 else MaxItems := LongInt(NItems);
                  for I := 0 to MaxItems - 1 do
                  begin
                    CandWin := WinList^[I];
                    if X11ReadWindowPid(Dpy, CandWin, AtomPid) <> MyPid then Continue;
                    CandTitle := LowerCase(X11ReadWindowTitle(Dpy, CandWin, AtomNetWmName, AtomWmName));
                    IsFs := X11WindowHasAtomProp(Dpy, CandWin, AtomState, AtomFullScreen);
                    if IsFs or (CandTitle = 'telebento') then
                    begin
                      if OwnerWin = 0 then OwnerWin := CandWin;
                    end
                    else
                    begin
                      if FallbackOwner = 0 then FallbackOwner := CandWin;
                      if (WantTitle <> '') and (Pos(WantTitle, CandTitle) > 0) then
                        ChildWin := CandWin
                      else if (ChildWin = 0) or (WantTitle = '') then
                        ChildWin := CandWin;
                    end;
                  end;
                end;
              finally
                if PropData <> nil then GX11FocusFree(PropData);
              end;
            end;
          end;
          if (OwnerWin = 0) and (FallbackOwner <> 0) and (FallbackOwner <> ChildWin) then
            OwnerWin := FallbackOwner;
          if (ChildWin <> 0) and (ChildWin <> OwnerWin) then
          begin
            if (OwnerWin <> 0) and Assigned(GX11FocusSetTransientForHint) then
              GX11FocusSetTransientForHint(Dpy, ChildWin, OwnerWin);
            X11SendNetWmStateAdd(Dpy, Root, ChildWin, AtomState, AtomAbove, AtomModal);
            if AtomActive <> 0 then
            begin
              FillChar(Ev, SizeOf(Ev), 0);
              Ev.EvType := X11_CLIENT_MESSAGE;
              Ev.SendEvent := 1;
              Ev.Display := Dpy;
              Ev.Window := ChildWin;
              Ev.MessageType := AtomActive;
              Ev.Format := 32;
              Ev.DataL[0] := 2;
              Ev.DataL[1] := 0;
              Ev.DataL[2] := 0;
              GX11FocusSendEvent(Dpy, Root, 0,
                X11_SUBSTRUCTURE_REDIRECT_MASK or X11_SUBSTRUCTURE_NOTIFY_MASK, @Ev);
            end;
            GX11FocusRaiseWindow(Dpy, ChildWin);
            if Assigned(GX11FocusSetInputFocus) then
              GX11FocusSetInputFocus(Dpy, ChildWin, X11_REVERT_TO_PARENT, 0);
            GX11FocusFlush(Dpy);
            Exit;
          end;
        except
        end;
      finally
        GX11FocusCloseDisplay(Dpy);
      end;
    end;
  end;
  if (not IsWaylandSession) and (Trim(aChildTitle) <> '') then
    ForceOverlayWindowToForeground(0, True, aChildTitle);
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

function BuildPwaBrowserProfileDir(const BrowserExe: string; const ProfileSuffix: string = ''): string;
var
  Tag, BaseName, CleanSuffix: string;
  I: Integer;
begin
  BaseName := LowerCase(ChangeFileExt(ExtractFileName(BrowserExe), ''));
  Tag := '';
  for I := 1 to Length(BaseName) do
    if BaseName[I] in ['a'..'z', '0'..'9', '_', '-'] then
      Tag := Tag + BaseName[I];
  if Tag = '' then Tag := 'browser';
  CleanSuffix := '';
  for I := 1 to Length(ProfileSuffix) do
    if ProfileSuffix[I] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-'] then
      CleanSuffix := CleanSuffix + LowerCase(ProfileSuffix[I]);
  if CleanSuffix <> '' then
    Tag := Tag + '_' + CleanSuffix;
  Result := GetUserDataDir + 'pwa_profiles' + PathDelim + Tag;
  ForceDirectories(Result);
end;

function FindMpvExecutablePath: string;
var
  AppDir, Candidate: string;
  {$IFDEF WINDOWS}
  LocalApp, UserProf: string;
  {$ENDIF}
begin
  AppDir := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)));
  {$IFDEF WINDOWS}
  Candidate := AppDir + 'mpv\mpv.exe';
  if FileExists(Candidate) then Exit(Candidate);
  Candidate := AppDir + 'mpv.exe';
  if FileExists(Candidate) then Exit(Candidate);

  Result := FindDefaultExecutablePath('mpv.exe');
  if Result <> '' then Exit;

  if FileExists('C:\Program Files\mpv\mpv.exe') then Exit('C:\Program Files\mpv\mpv.exe');
  if FileExists('C:\ProgramData\chocolatey\bin\mpv.exe') then Exit('C:\ProgramData\chocolatey\bin\mpv.exe');
  LocalApp := Trim(SysUtils.GetEnvironmentVariable('LOCALAPPDATA'));
  if (LocalApp <> '') and FileExists(IncludeTrailingPathDelimiter(LocalApp) + 'Programs\mpv\mpv.exe') then
    Exit(IncludeTrailingPathDelimiter(LocalApp) + 'Programs\mpv\mpv.exe');
  UserProf := Trim(SysUtils.GetEnvironmentVariable('USERPROFILE'));
  if (UserProf <> '') and FileExists(IncludeTrailingPathDelimiter(UserProf) + 'scoop\shims\mpv.exe') then
    Exit(IncludeTrailingPathDelimiter(UserProf) + 'scoop\shims\mpv.exe');
  {$ELSE}
  Candidate := AppDir + 'mpv';
  if FileExists(Candidate) then Exit(Candidate);
  Result := FindDefaultExecutablePath('mpv');
  if (Result = '') and FileExists('/usr/bin/mpv') then Result := '/usr/bin/mpv';
  if (Result = '') and FileExists('/usr/local/bin/mpv') then Result := '/usr/local/bin/mpv';
  {$ENDIF}
end;

procedure WriteGeckoUserAgentPref(const ProfileDir, UserAgent: string);
var
  UserJsPath, EscapedUA: string;
  SL: TStringList;
  I: Integer;
begin
  if (ProfileDir = '') or (UserAgent = '') then Exit;
  UserJsPath := IncludeTrailingPathDelimiter(ProfileDir) + 'user.js';
  EscapedUA := StringReplace(UserAgent, '\', '\\', [rfReplaceAll]);
  EscapedUA := StringReplace(EscapedUA, '"', '\"', [rfReplaceAll]);
  SL := TStringList.Create;
  try
    if FileExists(UserJsPath) then
    begin
      try
        SL.LoadFromFile(UserJsPath);
      except
        SL.Clear;
      end;
      for I := SL.Count - 1 downto 0 do
        if Pos('general.useragent.override', SL[I]) > 0 then
          SL.Delete(I);
    end;
    SL.Add('user_pref("general.useragent.override", "' + EscapedUA + '");');
    try
      SL.SaveToFile(UserJsPath);
    except
    end;
  finally
    SL.Free;
  end;
end;

function ResolvePwaBrowserCmd(
  const Preferred, Fallback: string;
  OutParams: TStrings
): string;

  function ShouldSkipStaleBrowserParam(const Tok: string): Boolean;
  var
    LowT: string;
  begin
    LowT := LowerCase(Trim(Tok));
    Result := (LowT = '--file-forwarding') or (LowT = '@@u') or (LowT = '@@') or
              (LowT = '%u') or (LowT = '%f') or (LowT = '--new-window') or
              (LowT = '--private-window') or (LowT = '--incognito');
  end;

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
            if not ShouldSkipStaleBrowserParam(TmpParams[I]) then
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
            if not ShouldSkipStaleBrowserParam(TmpParams[I]) then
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
  BrowserExe, WorkDir, ProfileDir, LaunchUrl, BrowserHint, ParamDump: string;
  ResolvedUA, UaProfileTag: string;
  IsFlatpak, IsSnap, IsSandboxed, IsShellAppsFolder: Boolean;
  PIdx: Integer;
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
      LaunchUrl := NormalizePwaUrl(Item.PwaURL);
      if LaunchUrl = '' then
        raise Exception.Create('Empty PWA URL');
      LaunchUrl := ApplySmartTvUrlTransform(LaunchUrl, Item.PwaUserAgent);
      ResolvedUA := ResolvePwaUserAgent(Item.PwaUserAgent);
      UaProfileTag := GetPwaUserAgentProfileTag(Item.PwaUserAgent);

      BrowserExe := ResolvePwaBrowserCmd(Item.PwaBrowser, DefaultBrowser, Result.Parameters);
      Result.Executable := BrowserExe;
      IsFlatpak := (Pos('flatpak', LowerCase(BrowserExe)) > 0) or
                   (Pos('flatpak', LowerCase(Item.PwaBrowser)) > 0) or
                   ((Trim(Item.PwaBrowser) = '') and (Pos('flatpak', LowerCase(DefaultBrowser)) > 0));
      IsSnap := IsSnapBrowserCmd(BrowserExe, Item.PwaBrowser);
      IsSandboxed := IsFlatpak or IsSnap;
      BrowserHint := BrowserExe + ' ' + Result.Parameters.Text;

      if IsGeckoBrowserCmd(BrowserHint) then
      begin
        if (not IsSandboxed) and Item.PwaIsolatedProfile then
        begin
          ProfileDir := BuildPwaBrowserProfileDir(Result.Executable, UaProfileTag);
          if ResolvedUA <> '' then
            WriteGeckoUserAgentPref(ProfileDir, ResolvedUA);
          Result.Parameters.Add('--no-remote');
          Result.Parameters.Add('--profile');
          Result.Parameters.Add(ProfileDir);
        end
        else
          Result.Parameters.Add('--new-window');
        Result.Parameters.Add('--kiosk');
        Result.Parameters.Add(LaunchUrl);
      end
      else if IsChromiumBrowserCmd(BrowserHint) then
      begin
        if (not IsSandboxed) and Item.PwaIsolatedProfile then
        begin
          ProfileDir := BuildPwaBrowserProfileDir(Result.Executable, UaProfileTag);
          Result.Parameters.Add('--user-data-dir=' + ProfileDir);
          Result.Parameters.Add('--profile-directory=Default');
          Result.Parameters.Add('--no-first-run');
          Result.Parameters.Add('--no-default-browser-check');
        end;
        if ResolvedUA <> '' then
          Result.Parameters.Add('--user-agent=' + ResolvedUA);
        Result.Parameters.Add('--app=' + LaunchUrl);
        Result.Parameters.Add('--start-fullscreen');
      end
      else
      begin
        // Other GUI browsers (e.g. Epiphany, Falkon, Konqueror): pass URL cleanly without Chromium-only flags
        Result.Parameters.Add(LaunchUrl);
      end;

      ParamDump := '';
      for PIdx := 0 to Result.Parameters.Count - 1 do
      begin
        if PIdx > 0 then ParamDump := ParamDump + ' ';
        ParamDump := ParamDump + Result.Parameters[PIdx];
      end;
      LogDiag('INFO', 'PWA launch cmd: ' + Result.Executable + ' ' + ParamDump);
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

function LaunchPwaBrowserProfileManager(
  const PreferredBrowser, DefaultBrowser, PwaUserAgent: string;
  IsolatedProfile: Boolean;
  out ErrMsg: string
): TProcess;
var
  BrowserExe, WorkDir, ProfileDir, BrowserHint, UaProfileTag, ParamDump: string;
  IsFlatpak, IsSnap, IsSandboxed: Boolean;
  PIdx: Integer;
begin
  Result := nil;
  ErrMsg := '';

  {$IFDEF WINDOWS}
  WinAllowSetForegroundWindow(WIN_ASFW_ANY);
  {$ENDIF}

  Result := TProcess.Create(nil);
  try
    BrowserExe := ResolvePwaBrowserCmd(PreferredBrowser, DefaultBrowser, Result.Parameters);
    Result.Executable := BrowserExe;
    if Trim(Result.Executable) = '' then
    begin
      ErrMsg := 'Browser executable not found';
      FreeAndNil(Result);
      Exit;
    end;

    IsFlatpak := (Pos('flatpak', LowerCase(BrowserExe)) > 0) or
                 (Pos('flatpak', LowerCase(PreferredBrowser)) > 0) or
                 ((Trim(PreferredBrowser) = '') and (Pos('flatpak', LowerCase(DefaultBrowser)) > 0));
    IsSnap := IsSnapBrowserCmd(BrowserExe, PreferredBrowser);
    IsSandboxed := IsFlatpak or IsSnap;
    BrowserHint := BrowserExe + ' ' + Result.Parameters.Text;
    UaProfileTag := GetPwaUserAgentProfileTag(PwaUserAgent);

    // Launch in normal windowed mode (no --app, no --kiosk, no --start-fullscreen, no Smart TV UA)
    // so the user can browse extensions stores, install add-ons, and manage logins cleanly.
    if IsGeckoBrowserCmd(BrowserHint) then
    begin
      if (not IsSandboxed) and IsolatedProfile then
      begin
        ProfileDir := BuildPwaBrowserProfileDir(Result.Executable, UaProfileTag);
        Result.Parameters.Add('--no-remote');
        Result.Parameters.Add('--profile');
        Result.Parameters.Add(ProfileDir);
      end
      else
        Result.Parameters.Add('--new-window');
      Result.Parameters.Add('about:addons');
    end
    else if IsChromiumBrowserCmd(BrowserHint) then
    begin
      if (not IsSandboxed) and IsolatedProfile then
      begin
        ProfileDir := BuildPwaBrowserProfileDir(Result.Executable, UaProfileTag);
        Result.Parameters.Add('--user-data-dir=' + ProfileDir);
        Result.Parameters.Add('--profile-directory=Default');
        Result.Parameters.Add('--no-first-run');
        Result.Parameters.Add('--no-default-browser-check');
      end;
      Result.Parameters.Add('--new-window');
      Result.Parameters.Add('chrome://extensions');
    end;

    WorkDir := ExtractFileDir(Result.Executable);
    if (WorkDir <> '') and DirectoryExists(WorkDir) then
      Result.CurrentDirectory := WorkDir;

    SanitizeAppImageChildEnvironment(Result);

    ParamDump := '';
    for PIdx := 0 to Result.Parameters.Count - 1 do
    begin
      if PIdx > 0 then ParamDump := ParamDump + ' ';
      ParamDump := ParamDump + Result.Parameters[PIdx];
    end;
    LogDiag('INFO', 'PWA profile add-on manager cmd: ' + Result.Executable + ' ' + ParamDump);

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
      ErrMsg := E.Message;
      LogDiag('ERROR', 'LaunchPwaBrowserProfileManager failed: ' + E.Message);
      FreeAndNil(Result);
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
              SanitizeAppImageChildEnvironment(KillProc);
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
        SanitizeAppImageChildEnvironment(KillProc);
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
          SanitizeAppImageChildEnvironment(KillProc);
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

{$IFDEF WINDOWS}
const
  SP_CLSID_TaskbarList: TGUID = '{56FDF344-FD6D-11d0-958A-006097C9A090}';
  SP_IID_ITaskbarList2: TGUID = '{602D4995-B13A-429b-A66E-1935E44F4317}';

type
  ISpTaskbarList = interface(IUnknown)
    ['{56FDF342-FD6D-11d0-958A-006097C9A090}']
    function HrInit: HResult; stdcall;
    function AddTab(hwnd: HWND): HResult; stdcall;
    function DeleteTab(hwnd: HWND): HResult; stdcall;
    function ActivateTab(hwnd: HWND): HResult; stdcall;
    function SetActiveAlt(hwnd: HWND): HResult; stdcall;
  end;

  ISpTaskbarList2 = interface(ISpTaskbarList)
    ['{602D4995-B13A-429b-A66E-1935E44F4317}']
    function MarkFullscreenWindow(hwnd: HWND; fFullscreen: BOOL): HResult; stdcall;
  end;
{$ENDIF}

procedure MarkWindowFullscreenAboveTaskbar(aWnd: PtrUInt; aFullscreen: Boolean);
{$IFDEF WINDOWS}
var
  TargetWnd: Windows.HWND;
  TB2: ISpTaskbarList2;
  HR: HResult;
begin
  if aWnd = 0 then Exit;
  TargetWnd := Windows.HWND(aWnd);
  if not IsWindow(TargetWnd) then Exit;
  try
    TB2 := nil;
    HR := CoCreateInstance(SP_CLSID_TaskbarList, nil, CLSCTX_INPROC_SERVER, SP_IID_ITaskbarList2, TB2);
    if HR = CO_E_NOTINITIALIZED then
    begin
      CoInitialize(nil);
      HR := CoCreateInstance(SP_CLSID_TaskbarList, nil, CLSCTX_INPROC_SERVER, SP_IID_ITaskbarList2, TB2);
    end;
    if Succeeded(HR) and Assigned(TB2) then
    begin
      if Succeeded(TB2.HrInit) then
        TB2.MarkFullscreenWindow(TargetWnd, BOOL(aFullscreen));
    end;
  except
  end;
end;
{$ELSE}
begin
  if (aWnd = 0) or aFullscreen then ;
end;
{$ENDIF}

function IsWindowsTaskbarForeground: Boolean;
{$IFDEF WINDOWS}
var
  FgWnd: Windows.HWND;
  ClsBuf: array[0..127] of AnsiChar;
  ClsLen: Integer;
  ClsName: string;
begin
  Result := False;
  FgWnd := GetForegroundWindow;
  if FgWnd = 0 then Exit(True);
  FillChar(ClsBuf, SizeOf(ClsBuf), 0);
  ClsLen := GetClassNameA(FgWnd, @ClsBuf[0], SizeOf(ClsBuf) - 1);
  if ClsLen <= 0 then Exit;
  SetString(ClsName, PAnsiChar(@ClsBuf[0]), ClsLen);
  Result :=
    SameText(ClsName, 'Shell_TrayWnd') or
    SameText(ClsName, 'Shell_SecondaryTrayWnd') or
    SameText(ClsName, 'Progman') or
    SameText(ClsName, 'WorkerW');
end;
{$ELSE}
begin
  Result := False;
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
  Result := IsX11OurProcessForeground;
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
    if RunHostCommandCapture(XdoExe, ['getactivewindow'], OutStr, 1500) then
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
        SanitizeAppImageChildEnvironment(Proc);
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


function SendTextToExternalWindow(const WinRef, TextToSend: string; SendEnter: Boolean;
  AllowClipboardFallback: Boolean = True): Boolean;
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
  if (not Result) and AllowClipboardFallback and (TextToSend <> '') then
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
        SanitizeAppImageChildEnvironment(Proc);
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

  // Only fall back to system clipboard if all key injectors failed and caller allows it
  // (never leak masked passwords into the clipboard).
  if (not Result) and AllowClipboardFallback and (TextToSend <> '') then
  try
    Clipboard.AsText := TextToSend;
  except
  end;
end;
{$ENDIF}

{$IFNDEF WINDOWS}
type
  PWlMessage = ^TWlMessage;
  TWlMessage = record
    Name: PAnsiChar;
    Signature: PAnsiChar;
    Types: PPointer;
  end;

  PWlInterface = ^TWlInterface;
  TWlInterface = record
    Name: PAnsiChar;
    Version: LongInt;
    MethodCount: LongInt;
    Methods: PWlMessage;
    EventCount: LongInt;
    Events: PWlMessage;
  end;

  PWlArray = ^TWlArray;
  TWlArray = record
    Size: SizeUInt;
    Alloc: SizeUInt;
    Data: Pointer;
  end;

  TWlDisplayConnect = function(AName: PAnsiChar): Pointer; cdecl;
  TWlDisplayDisconnect = procedure(ADisp: Pointer); cdecl;
  TWlDisplayRoundtrip = function(ADisp: Pointer): LongInt; cdecl;
  TWlProxyMarshalFlags = function(AProxy: Pointer; AOpcode: LongWord; AInterface: Pointer; AVersion: LongWord; AFlags: LongWord): Pointer; cdecl varargs;
  TWlProxyAddListener = function(AProxy: Pointer; AImpl: Pointer; AData: Pointer): LongInt; cdecl;
  TWlProxyDestroy = procedure(AProxy: Pointer); cdecl;

  TWlRegistryGlobalProc = procedure(AData, ARegistry: Pointer; AName: LongWord; AInterface: PAnsiChar; AVersion: LongWord); cdecl;
  TWlRegistryGlobalRemoveProc = procedure(AData, ARegistry: Pointer; AName: LongWord); cdecl;
  TWlRegistryListener = record
    Global: TWlRegistryGlobalProc;
    GlobalRemove: TWlRegistryGlobalRemoveProc;
  end;

  TWlMgrToplevelProc = procedure(AData, AMgr, AHandle: Pointer); cdecl;
  TWlMgrFinishedProc = procedure(AData, AMgr: Pointer); cdecl;
  TWlMgrListener = record
    Toplevel: TWlMgrToplevelProc;
    Finished: TWlMgrFinishedProc;
  end;

  TWlHndStrProc = procedure(AData, AHandle: Pointer; AStr: PAnsiChar); cdecl;
  TWlHndObjProc = procedure(AData, AHandle, AObj: Pointer); cdecl;
  TWlHndStateProc = procedure(AData, AHandle: Pointer; AState: PWlArray); cdecl;
  TWlHndVoidProc = procedure(AData, AHandle: Pointer); cdecl;
  TWlHandleListener = record
    Title: TWlHndStrProc;
    AppId: TWlHndStrProc;
    OutputEnter: TWlHndObjProc;
    OutputLeave: TWlHndObjProc;
    State: TWlHndStateProc;
    Done: TWlHndVoidProc;
    Closed: TWlHndVoidProc;
    Parent: TWlHndObjProc;
  end;

  PToplevelEntry = ^TToplevelEntry;
  TToplevelEntry = record
    Handle: Pointer;
    AppId: string;
    Title: string;
    Activated: Boolean;
    Closed: Boolean;
  end;

  PForeignState = ^TForeignState;
  TForeignState = record
    FoundMgr: Boolean;
    MgrName: LongWord;
    MgrVer: LongWord;
    FnAddListener: TWlProxyAddListener;
    HandleListenerPtr: Pointer;
    Count: Integer;
    Entries: array[0..127] of TToplevelEntry;
  end;

procedure ForeignOnRegGlobal(AData, ARegistry: Pointer; AName: LongWord; AInterface: PAnsiChar; AVersion: LongWord); cdecl;
var
  St: PForeignState;
begin
  if ARegistry = nil then ;
  St := PForeignState(AData);
  if (St <> nil) and (AInterface <> nil) and
     (StrComp(AInterface, 'zwlr_foreign_toplevel_manager_v1') = 0) then
  begin
    St^.FoundMgr := True;
    St^.MgrName := AName;
    if AVersion > 3 then St^.MgrVer := 3 else St^.MgrVer := AVersion;
  end;
end;

procedure ForeignOnRegGlobalRemove(AData, ARegistry: Pointer; AName: LongWord); cdecl;
begin
  if (AData = nil) or (ARegistry = nil) or (AName = 0) then ;
end;

procedure ForeignOnHndTitle(AData, AHandle: Pointer; AStr: PAnsiChar); cdecl;
begin
  if AHandle = nil then ;
  if (AData <> nil) and (AStr <> nil) then
    PToplevelEntry(AData)^.Title := string(AStr);
end;

procedure ForeignOnHndAppId(AData, AHandle: Pointer; AStr: PAnsiChar); cdecl;
begin
  if AHandle = nil then ;
  if (AData <> nil) and (AStr <> nil) then
    PToplevelEntry(AData)^.AppId := string(AStr);
end;

procedure ForeignOnHndObjNoop(AData, AHandle, AObj: Pointer); cdecl;
begin
  if (AData = nil) or (AHandle = nil) or (AObj = nil) then ;
end;

procedure ForeignOnHndState(AData, AHandle: Pointer; AState: PWlArray); cdecl;
var
  Ent: PToplevelEntry;
  Cnt, K: SizeUInt;
  Vals: PLongWord;
begin
  if AHandle = nil then ;
  Ent := PToplevelEntry(AData);
  if (Ent = nil) or (AState = nil) then Exit;
  Ent^.Activated := False;
  if (AState^.Data = nil) or (AState^.Size < SizeOf(LongWord)) then Exit;
  Cnt := AState^.Size div SizeOf(LongWord);
  Vals := PLongWord(AState^.Data);
  for K := 0 to Cnt - 1 do
    if Vals[K] = 2 {ZWLR_FOREIGN_TOPLEVEL_HANDLE_V1_STATE_ACTIVATED} then
    begin
      Ent^.Activated := True;
      Break;
    end;
end;

procedure ForeignOnHndDone(AData, AHandle: Pointer); cdecl;
begin
  if (AData = nil) or (AHandle = nil) then ;
end;

procedure ForeignOnHndClosed(AData, AHandle: Pointer); cdecl;
begin
  if AHandle = nil then ;
  if AData <> nil then
    PToplevelEntry(AData)^.Closed := True;
end;

procedure ForeignOnMgrToplevel(AData, AMgr, AHandle: Pointer); cdecl;
var
  St: PForeignState;
  Idx: Integer;
begin
  if AMgr = nil then ;
  St := PForeignState(AData);
  if (St = nil) or (AHandle = nil) or (St^.Count >= Length(St^.Entries)) then Exit;
  Idx := St^.Count;
  Inc(St^.Count);
  St^.Entries[Idx].Handle := AHandle;
  St^.Entries[Idx].AppId := '';
  St^.Entries[Idx].Title := '';
  St^.Entries[Idx].Activated := False;
  St^.Entries[Idx].Closed := False;
  if Assigned(St^.FnAddListener) and (St^.HandleListenerPtr <> nil) then
    St^.FnAddListener(AHandle, St^.HandleListenerPtr, @St^.Entries[Idx]);
end;

procedure ForeignOnMgrFinished(AData, AMgr: Pointer); cdecl;
begin
  if (AData = nil) or (AMgr = nil) then ;
end;
{$ENDIF}

function CloseActiveWaylandForeignToplevel: Boolean;
{$IFDEF WINDOWS}
begin
  Result := False;
end;
{$ELSE}
var
  WlLib: TLibHandle;
  FnConnect: TWlDisplayConnect;
  FnDisconnect: TWlDisplayDisconnect;
  FnRoundtrip: TWlDisplayRoundtrip;
  FnMarshalFlags: TWlProxyMarshalFlags;
  FnAddListener: TWlProxyAddListener;
  FnProxyDestroy: TWlProxyDestroy;
  RegIface, Disp, Reg, Mgr: Pointer;
  NullTypes: array[0..4] of Pointer;
  HandleNewTypes: array[0..0] of Pointer;
  HandleParentTypes: array[0..0] of Pointer;
  MgrMethods: array[0..0] of TWlMessage;
  MgrEvents: array[0..1] of TWlMessage;
  HndMethods: array[0..9] of TWlMessage;
  HndEvents: array[0..7] of TWlMessage;
  MgrIface, HndIface: TWlInterface;
  RegListener: TWlRegistryListener;
  MgrListener: TWlMgrListener;
  HndListener: TWlHandleListener;
  St: TForeignState;
  I, TargetIdx: Integer;
  LowApp, LowTitle: string;
begin
  Result := False;
  if not IsWaylandSession then Exit;

  WlLib := LoadLibrary('libwayland-client.so.0');
  if WlLib = NilHandle then Exit;
  try
    Pointer(FnConnect) := GetProcedureAddress(WlLib, 'wl_display_connect');
    Pointer(FnDisconnect) := GetProcedureAddress(WlLib, 'wl_display_disconnect');
    Pointer(FnRoundtrip) := GetProcedureAddress(WlLib, 'wl_display_roundtrip');
    Pointer(FnMarshalFlags) := GetProcedureAddress(WlLib, 'wl_proxy_marshal_flags');
    Pointer(FnAddListener) := GetProcedureAddress(WlLib, 'wl_proxy_add_listener');
    Pointer(FnProxyDestroy) := GetProcedureAddress(WlLib, 'wl_proxy_destroy');
    RegIface := GetProcedureAddress(WlLib, 'wl_registry_interface');
    if not (Assigned(FnConnect) and Assigned(FnDisconnect) and Assigned(FnRoundtrip) and
            Assigned(FnMarshalFlags) and Assigned(FnAddListener) and Assigned(FnProxyDestroy) and
            (RegIface <> nil)) then
      Exit;

    FillChar(NullTypes, SizeOf(NullTypes), 0);
    HandleNewTypes[0] := @HndIface;
    HandleParentTypes[0] := @HndIface;

    // zwlr_foreign_toplevel_handle_v1 interface (requests 0..9, events 0..7)
    HndMethods[0].Name := 'set_maximized';    HndMethods[0].Signature := '';      HndMethods[0].Types := @NullTypes[0];
    HndMethods[1].Name := 'unset_maximized';  HndMethods[1].Signature := '';      HndMethods[1].Types := @NullTypes[0];
    HndMethods[2].Name := 'set_minimized';    HndMethods[2].Signature := '';      HndMethods[2].Types := @NullTypes[0];
    HndMethods[3].Name := 'unset_minimized';  HndMethods[3].Signature := '';      HndMethods[3].Types := @NullTypes[0];
    HndMethods[4].Name := 'activate';         HndMethods[4].Signature := 'o';     HndMethods[4].Types := @NullTypes[0];
    HndMethods[5].Name := 'close';            HndMethods[5].Signature := '';      HndMethods[5].Types := @NullTypes[0];
    HndMethods[6].Name := 'set_rectangle';    HndMethods[6].Signature := 'oiiii'; HndMethods[6].Types := @NullTypes[0];
    HndMethods[7].Name := 'destroy';          HndMethods[7].Signature := '';      HndMethods[7].Types := @NullTypes[0];
    HndMethods[8].Name := 'set_fullscreen';   HndMethods[8].Signature := '2?o';   HndMethods[8].Types := @NullTypes[0];
    HndMethods[9].Name := 'unset_fullscreen'; HndMethods[9].Signature := '2';     HndMethods[9].Types := @NullTypes[0];

    HndEvents[0].Name := 'title';        HndEvents[0].Signature := 's';   HndEvents[0].Types := @NullTypes[0];
    HndEvents[1].Name := 'app_id';       HndEvents[1].Signature := 's';   HndEvents[1].Types := @NullTypes[0];
    HndEvents[2].Name := 'output_enter'; HndEvents[2].Signature := 'o';   HndEvents[2].Types := @NullTypes[0];
    HndEvents[3].Name := 'output_leave'; HndEvents[3].Signature := 'o';   HndEvents[3].Types := @NullTypes[0];
    HndEvents[4].Name := 'state';        HndEvents[4].Signature := 'a';   HndEvents[4].Types := @NullTypes[0];
    HndEvents[5].Name := 'done';         HndEvents[5].Signature := '';    HndEvents[5].Types := @NullTypes[0];
    HndEvents[6].Name := 'closed';       HndEvents[6].Signature := '';    HndEvents[6].Types := @NullTypes[0];
    HndEvents[7].Name := 'parent';       HndEvents[7].Signature := '3?o'; HndEvents[7].Types := @HandleParentTypes[0];

    HndIface.Name := 'zwlr_foreign_toplevel_handle_v1';
    HndIface.Version := 3;
    HndIface.MethodCount := Length(HndMethods);
    HndIface.Methods := @HndMethods[0];
    HndIface.EventCount := Length(HndEvents);
    HndIface.Events := @HndEvents[0];

    // zwlr_foreign_toplevel_manager_v1 interface (request 0, events 0..1)
    MgrMethods[0].Name := 'stop';     MgrMethods[0].Signature := '';  MgrMethods[0].Types := @NullTypes[0];
    MgrEvents[0].Name := 'toplevel';  MgrEvents[0].Signature := 'n';  MgrEvents[0].Types := @HandleNewTypes[0];
    MgrEvents[1].Name := 'finished';  MgrEvents[1].Signature := '';   MgrEvents[1].Types := @NullTypes[0];

    MgrIface.Name := 'zwlr_foreign_toplevel_manager_v1';
    MgrIface.Version := 3;
    MgrIface.MethodCount := Length(MgrMethods);
    MgrIface.Methods := @MgrMethods[0];
    MgrIface.EventCount := Length(MgrEvents);
    MgrIface.Events := @MgrEvents[0];

    HndListener.Title := @ForeignOnHndTitle;
    HndListener.AppId := @ForeignOnHndAppId;
    HndListener.OutputEnter := @ForeignOnHndObjNoop;
    HndListener.OutputLeave := @ForeignOnHndObjNoop;
    HndListener.State := @ForeignOnHndState;
    HndListener.Done := @ForeignOnHndDone;
    HndListener.Closed := @ForeignOnHndClosed;
    HndListener.Parent := @ForeignOnHndObjNoop;

    FillChar(St, SizeOf(St), 0);
    St.FnAddListener := FnAddListener;
    St.HandleListenerPtr := @HndListener;

    Disp := FnConnect(nil);
    if Disp = nil then Exit;
    try
      Reg := FnMarshalFlags(Disp, 1 {WL_DISPLAY_GET_REGISTRY}, RegIface, 1, 0, nil);
      if Reg = nil then Exit;
      try
        RegListener.Global := @ForeignOnRegGlobal;
        RegListener.GlobalRemove := @ForeignOnRegGlobalRemove;
        if FnAddListener(Reg, @RegListener, @St) <> 0 then Exit;
        FnRoundtrip(Disp);
        if (not St.FoundMgr) or (St.MgrVer = 0) then Exit;

        Mgr := FnMarshalFlags(Reg, 0 {WL_REGISTRY_BIND}, @MgrIface, St.MgrVer, 0,
          St.MgrName, MgrIface.Name, St.MgrVer, nil);
        if Mgr = nil then Exit;
        try
          MgrListener.Toplevel := @ForeignOnMgrToplevel;
          MgrListener.Finished := @ForeignOnMgrFinished;
          if FnAddListener(Mgr, @MgrListener, @St) <> 0 then Exit;
          // Roundtrip 1 receives toplevel handles; Roundtrip 2 receives title/app_id/state/done
          FnRoundtrip(Disp);
          FnRoundtrip(Disp);

          TargetIdx := -1;
          for I := 0 to St.Count - 1 do
          begin
            if St.Entries[I].Closed or (not St.Entries[I].Activated) then Continue;
            LowApp := LowerCase(Trim(St.Entries[I].AppId));
            LowTitle := LowerCase(Trim(St.Entries[I].Title));
            if (Pos('telebento', LowApp) > 0) or (Pos('telebento', LowTitle) > 0) then Continue;
            TargetIdx := I;
            Break;
          end;

          if TargetIdx >= 0 then
          begin
            // Opcode 5 = zwlr_foreign_toplevel_handle_v1.close
            FnMarshalFlags(St.Entries[TargetIdx].Handle, 5, nil, St.MgrVer, 0);
            FnRoundtrip(Disp);
            LogDiag('INFO', 'Closed active Wayland toplevel via zwlr_foreign_toplevel_manager_v1: ' +
              St.Entries[TargetIdx].AppId + ' (' + St.Entries[TargetIdx].Title + ')');
            Result := True;
          end;

          // Cleanly destroy all toplevel handles and stop manager before disconnecting
          for I := 0 to St.Count - 1 do
            if St.Entries[I].Handle <> nil then
              FnMarshalFlags(St.Entries[I].Handle, 7 {destroy}, nil, St.MgrVer, 1 {WL_MARSHAL_FLAG_DESTROY});
          FnMarshalFlags(Mgr, 0 {stop}, nil, St.MgrVer, 0);
          FnRoundtrip(Disp);
        finally
          FnProxyDestroy(Mgr);
        end;
      finally
        FnProxyDestroy(Reg);
      end;
    finally
      FnDisconnect(Disp);
    end;
  finally
    UnloadLibrary(WlLib);
  end;
end;
{$ENDIF}

function SendCloseShortcutFallback(APreferBrowserTabClose: Boolean): Boolean;
{$IFDEF WINDOWS}
begin
  if APreferBrowserTabClose then ;
  Result := False;
end;
{$ELSE}
  function RunShortcutTool(const BinName: string; const Args: array of string): Boolean;
  var
    BinPath: string;
    Proc: TProcess;
    I: Integer;
  begin
    Result := False;
    BinPath := FindDefaultExecutablePath(BinName);
    if BinPath = '' then Exit;
    Proc := TProcess.Create(nil);
    try
      try
        Proc.Executable := BinPath;
        for I := Low(Args) to High(Args) do
          Proc.Parameters.Add(Args[I]);
        SanitizeAppImageChildEnvironment(Proc);
        Proc.Options := [poWaitOnExit, poNoConsole];
        Proc.Execute;
        Result := (Proc.ExitStatus = 0);
      except
        Result := False;
      end;
    finally
      Proc.Free;
    end;
  end;
begin
  Result := False;
  if IsWaylandSession then
  begin
    if APreferBrowserTabClose then
    begin
      if RunShortcutTool('wtype', ['-M', 'ctrl', '-k', 'w', '-m', 'ctrl']) then Exit(True);
      if RunShortcutTool('ydotool', ['key', '29:1', '17:1', '17:0', '29:0']) then Exit(True);
      if RunShortcutTool('xdotool', ['key', '--clearmodifiers', 'ctrl+w']) then Exit(True);
    end
    else
    begin
      if RunShortcutTool('wtype', ['-M', 'alt', '-k', 'F4', '-m', 'alt']) then Exit(True);
      if RunShortcutTool('ydotool', ['key', '56:1', '62:1', '62:0', '56:0']) then Exit(True);
      if RunShortcutTool('xdotool', ['key', '--clearmodifiers', 'alt+F4']) then Exit(True);
    end;
    // Compositor-native active-window close fallbacks when /dev/uinput & key injectors are unavailable
    if (Trim(SysUtils.GetEnvironmentVariable('NIRI_SOCKET')) <> '') and
       RunShortcutTool('niri', ['msg', 'action', 'close-window']) then Exit(True);
    if (Trim(SysUtils.GetEnvironmentVariable('HYPRLAND_INSTANCE_SIGNATURE')) <> '') and
       RunShortcutTool('hyprctl', ['dispatch', 'killactive']) then Exit(True);
    if (Trim(SysUtils.GetEnvironmentVariable('SWAYSOCK')) <> '') and
       RunShortcutTool('swaymsg', ['kill']) then Exit(True);
    if (Pos('kde', LowerCase(SysUtils.GetEnvironmentVariable('XDG_CURRENT_DESKTOP'))) > 0) and
       RunShortcutTool('kdotool', ['getactivewindow', 'windowclose']) then Exit(True);
  end
  else
  begin
    if APreferBrowserTabClose then
    begin
      if RunShortcutTool('xdotool', ['key', '--clearmodifiers', 'ctrl+w']) then Exit(True);
      if RunShortcutTool('ydotool', ['key', '29:1', '17:1', '17:0', '29:0']) then Exit(True);
    end
    else
    begin
      if RunShortcutTool('xdotool', ['key', '--clearmodifiers', 'alt+F4']) then Exit(True);
      if RunShortcutTool('ydotool', ['key', '56:1', '62:1', '62:0', '56:0']) then Exit(True);
    end;
    if RunShortcutTool('wmctrl', ['-c', ':ACTIVE:']) then Exit(True);
  end;
end;
{$ENDIF}

{$IFDEF WINDOWS}
const
  WIN_RUN_KEY = 'Software\Microsoft\Windows\CurrentVersion\Run';
  WIN_RUN_VALUE = 'TeleBento';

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
          Reg.WriteString(WIN_RUN_VALUE, '"' + ParamStr(0) + '" --autostart')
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
  LINUX_SYS_AUTOSTART_FILE = '/etc/xdg/autostart/telebento.desktop';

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
  Result := IncludeTrailingPathDelimiter(CfgHome) + 'autostart/telebento.desktop';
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
  if FileExists('/usr/bin/telebento') and (Pos('/usr/', ExePath) = 1) then
    Exit('telebento');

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
        SL.Add('Name=TeleBento');
        SL.Add('Comment=10-foot TV launcher with remote, gamepad, and PWA support');
        SL.Add('Exec=' + GetLinuxAutostartExecLine + ' --autostart');
        SL.Add('Icon=telebento');
        SL.Add('Terminal=false');
        SL.Add('Hidden=false');
        SL.Add('X-GNOME-Autostart-enabled=true');
        SL.Add('X-GNOME-Autostart-Delay=2');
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
          SL.Add('Name=TeleBento');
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

function IsGamescopeInstalled: Boolean;
begin
  {$IFDEF WINDOWS}
  Result := False;
  {$ELSE}
  Result := (FindDefaultExecutablePath('gamescope') <> '') or FileExists('/usr/bin/gamescope');
  {$ENDIF}
end;

function IsWaylandSessionRegistered: Boolean;
begin
  {$IFDEF WINDOWS}
  Result := False;
  {$ELSE}
  Result := FileExists('/usr/share/wayland-sessions/telebento.desktop');
  {$ENDIF}
end;

function SetWaylandSessionEnabled(aEnable: Boolean; out aErrMsg: string): Boolean;
{$IFDEF WINDOWS}
begin
  if aEnable then ;
  aErrMsg := 'Wayland sessions are only supported on Linux.';
  Result := False;
end;
{$ELSE}
const
  WAYLAND_SESSION_DST = '/usr/share/wayland-sessions/telebento.desktop';
var
  TmpFile, ExecLine, PkexecBin, InstallBin, RmBin: string;
  SL: TStringList;
  Proc: TProcess;
begin
  Result := False;
  aErrMsg := '';

  if aEnable then
  begin
    if not IsGamescopeInstalled then
    begin
      aErrMsg := 'gamescope is not installed';
      Exit(False);
    end;

    if FileExists('/usr/bin/telebento-session') then
      ExecLine := '/usr/bin/telebento-session'
    else
      ExecLine := 'gamescope -f -- ' + GetLinuxAutostartExecLine + ' --htpc-session';

    TmpFile := GetTempDir(False) + 'telebento-wayland-session-' + IntToStr(FpGetPid) + '.desktop';
    SL := TStringList.Create;
    try
      SL.Add('[Desktop Entry]');
      SL.Add('Name=TeleBento (HTPC Session)');
      SL.Add('Comment=Fullscreen 10-foot TV launcher Wayland session powered by gamescope');
      SL.Add('Exec=' + ExecLine);
      SL.Add('TryExec=gamescope');
      SL.Add('Type=Application');
      SL.Add('DesktopNames=gamescope;TeleBento');
      try
        SL.SaveToFile(TmpFile);
      except
        on E: Exception do
        begin
          aErrMsg := E.Message;
          Exit(False);
        end;
      end;
    finally
      SL.Free;
    end;

    try
      InstallBin := FindDefaultExecutablePath('install');
      if InstallBin = '' then InstallBin := '/usr/bin/install';
      Proc := TProcess.Create(nil);
      try
        if FpGetEUid = 0 then
        begin
          Proc.Executable := InstallBin;
          Proc.Parameters.Add('-m');
          Proc.Parameters.Add('0644');
          Proc.Parameters.Add('-D');
          Proc.Parameters.Add(TmpFile);
          Proc.Parameters.Add(WAYLAND_SESSION_DST);
        end
        else
        begin
          PkexecBin := FindDefaultExecutablePath('pkexec');
          if PkexecBin = '' then
          begin
            aErrMsg := 'pkexec not found (copy /usr/share/telebento/telebento-wayland-session.desktop to /usr/share/wayland-sessions/telebento.desktop as root)';
            Exit(False);
          end;
          Proc.Executable := PkexecBin;
          Proc.Parameters.Add(InstallBin);
          Proc.Parameters.Add('-m');
          Proc.Parameters.Add('0644');
          Proc.Parameters.Add('-D');
          Proc.Parameters.Add(TmpFile);
          Proc.Parameters.Add(WAYLAND_SESSION_DST);
        end;
        Proc.Options := [poWaitOnExit];
        try
          Proc.Execute;
          Result := (Proc.ExitStatus = 0) and FileExists(WAYLAND_SESSION_DST);
          if not Result then
            aErrMsg := 'Authorization cancelled or install failed (exit ' + IntToStr(Proc.ExitStatus) + ')';
        except
          on E: Exception do
            aErrMsg := E.Message;
        end;
      finally
        Proc.Free;
      end;
    finally
      if FileExists(TmpFile) then DeleteFile(TmpFile);
    end;
  end
  else
  begin
    if not FileExists(WAYLAND_SESSION_DST) then Exit(True);
    if FpGetEUid = 0 then
    begin
      Result := DeleteFile(WAYLAND_SESSION_DST);
      if not Result then aErrMsg := 'Failed to remove ' + WAYLAND_SESSION_DST;
      Exit;
    end;

    PkexecBin := FindDefaultExecutablePath('pkexec');
    if PkexecBin = '' then
    begin
      aErrMsg := 'pkexec not found (remove /usr/share/wayland-sessions/telebento.desktop as root)';
      Exit(False);
    end;
    RmBin := FindDefaultExecutablePath('rm');
    if RmBin = '' then RmBin := '/bin/rm';
    Proc := TProcess.Create(nil);
    try
      Proc.Executable := PkexecBin;
      Proc.Parameters.Add(RmBin);
      Proc.Parameters.Add('-f');
      Proc.Parameters.Add(WAYLAND_SESSION_DST);
      Proc.Options := [poWaitOnExit];
      try
        Proc.Execute;
        Result := (Proc.ExitStatus = 0) and (not FileExists(WAYLAND_SESSION_DST));
        if not Result then
          aErrMsg := 'Authorization cancelled or remove failed (exit ' + IntToStr(Proc.ExitStatus) + ')';
      except
        on E: Exception do
          aErrMsg := E.Message;
      end;
    finally
      Proc.Free;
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

{$IFDEF WINDOWS}
const
  WIN_QDC_ALL_PATHS = 1;
  WIN_DISPLAYCONFIG_PATH_ACTIVE = 1;
  WIN_DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME = 2;
  WIN_ERROR_INSUFFICIENT_BUFFER = 122;

{$PUSH}
{$PACKRECORDS C}
type
  TWinLuid = record
    LowPart: DWORD;
    HighPart: LongInt;
  end;
  TWinDisplayConfigRational = record
    Numerator: DWORD;
    Denominator: DWORD;
  end;
  TWinDisplayConfigPathSourceInfo = record
    adapterId: TWinLuid;
    id: DWORD;
    modeInfoIdx: DWORD;
    statusFlags: DWORD;
  end;
  TWinDisplayConfigPathTargetInfo = record
    adapterId: TWinLuid;
    id: DWORD;
    modeInfoIdx: DWORD;
    outputTechnology: DWORD;
    rotation: DWORD;
    scaling: DWORD;
    refreshRate: TWinDisplayConfigRational;
    scanLineOrdering: DWORD;
    targetAvailable: BOOL;
    statusFlags: DWORD;
  end;
  TWinDisplayConfigPathInfo = record
    sourceInfo: TWinDisplayConfigPathSourceInfo;
    targetInfo: TWinDisplayConfigPathTargetInfo;
    flags: DWORD;
  end;
  TWinDisplayConfigModeInfo = record
    infoType: DWORD;
    id: DWORD;
    adapterId: TWinLuid;
    payload: array[0..47] of Byte;
  end;
  TWinDisplayConfigDeviceInfoHeader = record
    infoType: DWORD;
    size: DWORD;
    adapterId: TWinLuid;
    id: DWORD;
  end;
  TWinDisplayConfigTargetDeviceName = record
    header: TWinDisplayConfigDeviceInfoHeader;
    flags: DWORD;
    outputTechnology: DWORD;
    edidManufactureId: Word;
    edidProductCodeId: Word;
    connectorInstance: DWORD;
    monitorFriendlyDeviceName: array[0..63] of WideChar;
    monitorDevicePath: array[0..127] of WideChar;
  end;
{$POP}

type
  TGetDisplayConfigBufferSizesFn = function(flags: DWORD; var numPathArrayElements, numModeInfoArrayElements: DWORD): LongInt; stdcall;
  TQueryDisplayConfigFn = function(flags: DWORD; var numPathArrayElements: DWORD; pathArray: Pointer; var numModeInfoArrayElements: DWORD; modeInfoArray: Pointer; currentTopologyId: Pointer): LongInt; stdcall;
  TDisplayConfigGetDeviceInfoFn = function(requestPacket: Pointer): LongInt; stdcall;

function WinOutputTechToTag(aTech: DWORD; out aIsInternal: Boolean): string;
begin
  aIsInternal := (aTech = $80000000) or (aTech = 6) or (aTech = 11) or (aTech = 13);
  if aIsInternal then Exit('INTERNAL');
  case aTech of
    5:  Result := 'HDMI';
    10: Result := 'DP';
    4:  Result := 'DVI';
    0:  Result := 'VGA';
    15: Result := 'WIRELESS';
    else Result := 'DISPLAY';
  end;
end;

function EnumerateDisplayOutputs: TDisplayOutputArray;
var
  User32: THandle;
  GetSizesFn: TGetDisplayConfigBufferSizesFn;
  QueryFn: TQueryDisplayConfigFn;
  GetInfoFn: TDisplayConfigGetDeviceInfoFn;
  NumPaths, NumModes: DWORD;
  Paths: array of TWinDisplayConfigPathInfo;
  Modes: array of TWinDisplayConfigModeInfo;
  Res: LongInt;
  I, J, FoundIdx, Retry: Integer;
  DevName: TWinDisplayConfigTargetDeviceName;
  TechTag, Friendly, StableId, NiceLabel: string;
  IsInt, IsAct, IsAvail: Boolean;
  SeenAdapLow, SeenTargetId: array of DWORD;
  SeenAdapHigh: array of LongInt;
  SeenActive, SeenAvail: array of Boolean;
  SeenTech: array of DWORD;
  SeenCount: Integer;
begin
  SetLength(Result, 0);
  User32 := GetModuleHandle('user32.dll');
  if User32 = 0 then Exit;
  Pointer(GetSizesFn) := GetProcAddress(User32, 'GetDisplayConfigBufferSizes');
  Pointer(QueryFn) := GetProcAddress(User32, 'QueryDisplayConfig');
  Pointer(GetInfoFn) := GetProcAddress(User32, 'DisplayConfigGetDeviceInfo');
  if (not Assigned(GetSizesFn)) or (not Assigned(QueryFn)) or (not Assigned(GetInfoFn)) then Exit;

  NumPaths := 0;
  NumModes := 0;
  Res := -1;
  for Retry := 0 to 2 do
  begin
    if GetSizesFn(WIN_QDC_ALL_PATHS, NumPaths, NumModes) <> 0 then Exit;
    if NumPaths = 0 then Exit;
    SetLength(Paths, NumPaths);
    if NumModes > 0 then SetLength(Modes, NumModes) else SetLength(Modes, 1);
    Res := QueryFn(WIN_QDC_ALL_PATHS, NumPaths, @Paths[0], NumModes, @Modes[0], nil);
    if Res = 0 then Break;
    if Res <> WIN_ERROR_INSUFFICIENT_BUFFER then Exit;
  end;
  if Res <> 0 then Exit;

  SeenCount := 0;
  SetLength(SeenAdapLow, 0);
  SetLength(SeenAdapHigh, 0);
  SetLength(SeenTargetId, 0);
  SetLength(SeenActive, 0);
  SetLength(SeenAvail, 0);
  SetLength(SeenTech, 0);

  for I := 0 to Integer(NumPaths) - 1 do
  begin
    FoundIdx := -1;
    for J := 0 to SeenCount - 1 do
    begin
      if (SeenAdapLow[J] = Paths[I].targetInfo.adapterId.LowPart) and
         (SeenAdapHigh[J] = Paths[I].targetInfo.adapterId.HighPart) and
         (SeenTargetId[J] = Paths[I].targetInfo.id) then
      begin
        FoundIdx := J;
        Break;
      end;
    end;
    IsAct := (Paths[I].flags and WIN_DISPLAYCONFIG_PATH_ACTIVE) <> 0;
    IsAvail := Paths[I].targetInfo.targetAvailable;
    if FoundIdx < 0 then
    begin
      FoundIdx := SeenCount;
      Inc(SeenCount);
      SetLength(SeenAdapLow, SeenCount);
      SetLength(SeenAdapHigh, SeenCount);
      SetLength(SeenTargetId, SeenCount);
      SetLength(SeenActive, SeenCount);
      SetLength(SeenAvail, SeenCount);
      SetLength(SeenTech, SeenCount);
      SeenAdapLow[FoundIdx] := Paths[I].targetInfo.adapterId.LowPart;
      SeenAdapHigh[FoundIdx] := Paths[I].targetInfo.adapterId.HighPart;
      SeenTargetId[FoundIdx] := Paths[I].targetInfo.id;
      SeenActive[FoundIdx] := IsAct;
      SeenAvail[FoundIdx] := IsAvail;
      SeenTech[FoundIdx] := Paths[I].targetInfo.outputTechnology;
    end
    else
    begin
      if IsAct then SeenActive[FoundIdx] := True;
      if IsAvail then SeenAvail[FoundIdx] := True;
    end;
  end;

  for I := 0 to SeenCount - 1 do
  begin
    FillChar(DevName, SizeOf(DevName), 0);
    DevName.header.infoType := WIN_DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME;
    DevName.header.size := SizeOf(DevName);
    DevName.header.adapterId.LowPart := SeenAdapLow[I];
    DevName.header.adapterId.HighPart := SeenAdapHigh[I];
    DevName.header.id := SeenTargetId[I];
    Friendly := '';
    if GetInfoFn(@DevName) = 0 then
    begin
      Friendly := Trim(UTF8Encode(WideString(PWideChar(@DevName.monitorFriendlyDeviceName[0]))));
      if DevName.outputTechnology <> 0 then
        SeenTech[I] := DevName.outputTechnology;
    end;
    if (not SeenActive[I]) and (not SeenAvail[I]) and (Friendly = '') then Continue;

    TechTag := WinOutputTechToTag(SeenTech[I], IsInt);
    if Friendly <> '' then
    begin
      StableId := TechTag + ':' + Friendly;
      NiceLabel := TechTag + ' - ' + Friendly;
    end
    else if IsInt then
    begin
      StableId := 'INTERNAL:Built-in';
      NiceLabel := 'INTERNAL - Built-in Display';
    end
    else
    begin
      StableId := TechTag + '#' + IntToStr(DevName.connectorInstance);
      NiceLabel := TechTag + ' #' + IntToStr(DevName.connectorInstance + 1);
    end;

    FoundIdx := -1;
    for J := 0 to High(Result) do
      if LowerCase(Result[J].Id) = LowerCase(StableId) then
      begin
        FoundIdx := J;
        Break;
      end;
    if FoundIdx >= 0 then
    begin
      if SeenAvail[I] or SeenActive[I] then Result[FoundIdx].IsConnected := True;
      if SeenActive[I] and SeenAvail[I] then Result[FoundIdx].IsPoweredOn := True;
      Continue;
    end;

    J := Length(Result);
    SetLength(Result, J + 1);
    Result[J].Id := StableId;
    Result[J].LabelText := NiceLabel;
    Result[J].IsInternal := IsInt;
    Result[J].IsConnected := SeenAvail[I] or SeenActive[I];
    Result[J].IsPoweredOn := SeenActive[I] and SeenAvail[I];
  end;
end;
{$ELSE}
function ReadSysfsLineSmall(const aPath: string): string;
var
  SL: TStringList;
begin
  Result := '';
  if not FileExists(aPath) then Exit;
  SL := TStringList.Create;
  try
    try
      SL.LoadFromFile(aPath);
      if SL.Count > 0 then Result := Trim(SL[0]);
    except
      Result := '';
    end;
  finally
    SL.Free;
  end;
end;

function ReadEdidMonitorName(const aEdidPath: string): string;
var
  FS: TFileStream;
  Buf: array[0..127] of Byte;
  N, Off, K: Integer;
  NameStr: string;
  B: Byte;
begin
  Result := '';
  if not FileExists(aEdidPath) then Exit;
  try
    FS := TFileStream.Create(aEdidPath, fmOpenRead or fmShareDenyNone);
    try
      FillChar(Buf, SizeOf(Buf), 0);
      N := FS.Read(Buf[0], 128);
      if N < 128 then Exit;
      // Validate standard 8-byte EDID header: 00 FF FF FF FF FF FF 00
      if (Buf[0] <> $00) or (Buf[1] <> $FF) or (Buf[2] <> $FF) or (Buf[3] <> $FF) or
         (Buf[4] <> $FF) or (Buf[5] <> $FF) or (Buf[6] <> $FF) or (Buf[7] <> $00) then Exit;
      for K := 0 to 3 do
      begin
        Off := 54 + K * 18;
        if (Buf[Off] = 0) and (Buf[Off + 1] = 0) and (Buf[Off + 2] = 0) and (Buf[Off + 3] = $FC) then
        begin
          NameStr := '';
          for N := 5 to 17 do
          begin
            B := Buf[Off + N];
            if (B = $0A) or (B = 0) then Break;
            if (B >= 32) and (B <= 126) then
              NameStr := NameStr + Chr(B);
          end;
          Result := Trim(NameStr);
          if Result <> '' then Exit;
        end;
      end;
    finally
      FS.Free;
    end;
  except
    Result := '';
  end;
end;

function EnumerateDisplayOutputs: TDisplayOutputArray;
var
  SR: TSearchRec;
  DirPath, EntryName, ConnId, LowConn, StatusStr, DpmsStr, EnStr, MonName: string;
  DashPos, J: Integer;
  IsInt, IsConn, IsOn: Boolean;
begin
  SetLength(Result, 0);
  if FindFirst('/sys/class/drm/card*-*', faAnyFile, SR) = 0 then
  try
    repeat
      EntryName := SR.Name;
      if (EntryName = '.') or (EntryName = '..') then Continue;
      DashPos := Pos('-', EntryName);
      if DashPos <= 0 then Continue;
      ConnId := Copy(EntryName, DashPos + 1, Length(EntryName));
      LowConn := LowerCase(ConnId);
      if (ConnId = '') or (Pos('writeback', LowConn) = 1) then Continue;

      DirPath := '/sys/class/drm/' + EntryName;
      StatusStr := LowerCase(ReadSysfsLineSmall(DirPath + '/status'));
      DpmsStr := LowerCase(ReadSysfsLineSmall(DirPath + '/dpms'));
      EnStr := LowerCase(ReadSysfsLineSmall(DirPath + '/enabled'));

      IsInt := (Pos('edp', LowConn) = 1) or (Pos('lvds', LowConn) = 1) or (Pos('dsi', LowConn) = 1);
      IsConn := (StatusStr = 'connected');
      IsOn := IsConn and
              ((DpmsStr = '') or (DpmsStr = 'on')) and
              ((EnStr = '') or (EnStr = 'enabled'));

      MonName := '';
      if IsConn then
        MonName := ReadEdidMonitorName(DirPath + '/edid');

      J := Length(Result);
      SetLength(Result, J + 1);
      Result[J].Id := ConnId;
      if MonName <> '' then
        Result[J].LabelText := ConnId + ' (' + MonName + ')'
      else
        Result[J].LabelText := ConnId;
      Result[J].IsInternal := IsInt;
      Result[J].IsConnected := IsConn;
      Result[J].IsPoweredOn := IsOn;
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;
{$ENDIF}

function IsDisplayOutputPoweredOn(const aOutputId: string; out aMatched: Boolean): Boolean;
var
  Outputs: TDisplayOutputArray;
  TargetLow: string;
  I: Integer;
begin
  Result := False;
  aMatched := False;
  Outputs := EnumerateDisplayOutputs;
  if Length(Outputs) = 0 then Exit;

  TargetLow := LowerCase(Trim(aOutputId));
  if TargetLow = '' then
  begin
    // Auto mode: true while ANY detected display is powered on
    aMatched := True;
    for I := 0 to High(Outputs) do
      if Outputs[I].IsPoweredOn then Exit(True);
    Exit(False);
  end;

  if TargetLow = 'cec' then
  begin
    // HDMI-CEC only mode: OS display polling does not trigger suspend
    aMatched := False;
    Exit(True);
  end;

  // Specific output requested (e.g. HDMI-A-1, eDP-1, HDMI:LG TV):
  // OS probing works (Length(Outputs) > 0), so if the target vanished (HPD dropped) it is OFF.
  aMatched := True;
  for I := 0 to High(Outputs) do
  begin
    if LowerCase(Trim(Outputs[I].Id)) = TargetLow then
      Exit(Outputs[I].IsPoweredOn);
  end;
  Result := False;
end;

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
  PowerBin, FallbackBin, Verb: string;
  WaitMs: Integer;

  function TryRunPowerVerb(const aBin, aVerb: string): Boolean;
  begin
    Result := False;
    if aBin = '' then Exit;
    Proc := TProcess.Create(nil);
    try
      try
        Proc.Executable := aBin;
        Proc.Parameters.Add(aVerb);
        SanitizeAppImageChildEnvironment(Proc);
        Proc.Options := [poNoConsole];
        Proc.Execute;
        WaitMs := 0;
        while Proc.Running and (WaitMs < 4000) do
        begin
          Sleep(25);
          Inc(WaitMs, 25);
        end;
        if not Proc.Running then
          Result := (Proc.ExitStatus = 0)
        else
          Result := True;
      except
        Result := False;
      end;
    finally
      Proc.Free;
    end;
  end;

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

  Result := TryRunPowerVerb(PowerBin, Verb);
  if (not Result) and (Pos('loginctl', LowerCase(PowerBin)) = 0) then
  begin
    FallbackBin := FindDefaultExecutablePath('loginctl');
    if FallbackBin <> '' then
      Result := TryRunPowerVerb(FallbackBin, Verb);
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
  GInstanceMutex := CreateMutexW(nil, True, PWideChar(WideString('Local\TeleBento_SingleInstance_Mutex')));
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
{$ELSE}
const
  UNIX_FD_CLOEXEC = 1;
  UNIX_LOCK_EX = 2;
  UNIX_LOCK_NB = 4;
  UNIX_LOCK_UN = 8;

var
  GInstanceLockFD: LongInt = -1;

// Acquires a non-blocking kernel flock on ~/.config/TeleBento/telebento.lock.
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
    LockPath := IncludeTrailingPathDelimiter(GetUserDataDir) + 'telebento.lock';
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

{$ENDIF}

finalization
  {$IFNDEF WINDOWS}
  if GX11FocusLib <> NilHandle then
  begin
    UnloadLibrary(GX11FocusLib);
    GX11FocusLib := NilHandle;
  end;
  {$ENDIF}

end.
