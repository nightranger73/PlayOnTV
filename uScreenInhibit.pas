{ ============================================================================
  uScreenInhibit.pas
  Cross-platform screensaver, display dimming, DPMS, and system idle sleep
  inhibitor (Win32 SetThreadExecutionState + Linux X11 / D-Bus / systemd).
  ============================================================================ }
unit uScreenInhibit;

{$mode objfpc}{$H+}

interface

procedure SetScreenSaverInhibit(aEnable: Boolean);
procedure PulseScreenSaverKeepAlive;

implementation

uses
  {$IFDEF WINDOWS}
  Windows,
  {$ELSE}
  Unix, BaseUnix, dynlibs,
  {$ENDIF}
  Classes, SysUtils, Process, FileUtil,
  uTypes;

{$IFDEF WINDOWS}
const
  WIN_ES_CONTINUOUS = DWORD($80000000);
  WIN_ES_SYSTEM_REQUIRED = DWORD($00000001);
  WIN_ES_DISPLAY_REQUIRED = DWORD($00000002);

function WinSetThreadExecutionState(esFlags: DWORD): DWORD; stdcall;
  external 'kernel32.dll' name 'SetThreadExecutionState';

var
  GScreenInhibitActive: Boolean = False;

// Prevents Windows screensaver and display/system idle sleep while TeleBento is active.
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
  GDBusProbeFailedTick: QWord = 0;
  GDBusLegacySSMissing: Boolean = False;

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
    AppName := PChar('TeleBento');
    ReasonStr := PChar('TeleBento media session active');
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
    AppId := PChar('TeleBento');
    TopXid := 0;
    ReasonStr := PChar('TeleBento media session active');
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

  if (GDBusProbeFailedTick > 0) and (GetTickCount64 - GDBusProbeFailedTick < 300000) then
    Exit;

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
      GDBusProbeFailedTick := GetTickCount64;
      Exit;
    end;
  finally
    GDBusErrorFree(@ErrBuf[0]);
  end;

  // Never allow libdbus to terminate TeleBento if the desktop session bus disconnects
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

  GDBusLegacySSMissing := not GDBusHasCookieSS;
  // If no desktop inhibitor service answered (e.g. minimal X11 WM), release unused bus socket and back off 5 min
  if (not GDBusHasCookieSS) and (not GDBusHasCookieGnome) and (not GDBusHasCookiePM) then
  begin
    GDBusProbeFailedTick := GetTickCount64;
    StopDBusScreenInhibitors;
  end
  else
    GDBusProbeFailedTick := 0;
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
    GInhibitProc.Parameters.Add('--who=TeleBento');
    GInhibitProc.Parameters.Add('--why=TeleBento active');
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
var
  WaitCnt: Integer;
begin
  StopDBusScreenInhibitors;
  if Assigned(GInhibitProc) then
  begin
    try
      if GInhibitProc.Running then
      begin
        GInhibitProc.Terminate(0);
        WaitCnt := 0;
        while GInhibitProc.Running and (WaitCnt < 30) do
        begin
          Sleep(10);
          Inc(WaitCnt);
        end;
        if GInhibitProc.Running and (GInhibitProc.ProcessID > 0) then
        begin
          FpKill(GInhibitProc.ProcessID, SIGKILL);
          WaitCnt := 0;
          while GInhibitProc.Running and (WaitCnt < 10) do
          begin
            Sleep(10);
            Inc(WaitCnt);
          end;
        end;
      end;
    except
    end;
    FreeAndNil(GInhibitProc);
  end;
  if Assigned(GKeepAliveProc) then
  begin
    try
      if GKeepAliveProc.Running then
      begin
        GKeepAliveProc.Terminate(0);
        WaitCnt := 0;
        while GKeepAliveProc.Running and (WaitCnt < 20) do
        begin
          Sleep(10);
          Inc(WaitCnt);
        end;
      end;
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
  //    and org.freedesktop.ScreenSaver was not already confirmed absent on this desktop
  if Assigned(GKeepAliveProc) and (not GKeepAliveProc.Running) then
    FreeAndNil(GKeepAliveProc);
  if (GDBusConn = nil) and (not GDBusLegacySSMissing) and (GKeepAliveProc = nil) then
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

finalization
  SetScreenSaverInhibit(False);
  {$IFNDEF WINDOWS}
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
