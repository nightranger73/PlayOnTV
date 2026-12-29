{ ============================================================================
  uDisplayColor.pas
  Cross-platform display-level Brightness, Contrast, and Color Temperature
  (3500K-9500K) LUT controller for per-PWA picture profiles:
    - Linux Wayland : zwlr_gamma_control_manager_v1 via dlopen(libwayland-client.so.0)
                      (Umbriel, Niri, Hyprland, Sway, River, Labwc, Wayfire).
                      Automatically restores original colors when disconnected.
    - Linux X11     : XRRSetCrtcGamma via dlopen(libXrandr.so.2 + libX11.so.6).
                      Saves and restores original CRTC gamma ramps cleanly.
    - Windows       : GetDeviceGammaRamp / SetDeviceGammaRamp (gdi32.dll).
                      Saves and restores original display gamma ramp cleanly.
  Zero hard link dependencies; cleanly reports unsupported on GNOME/KDE Wayland.
  ============================================================================ }
unit uDisplayColor;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math,
  {$IFDEF WINDOWS}
  Windows,
  {$ENDIF}
  {$IFDEF UNIX}
  BaseUnix, Unix, dynlibs,
  {$ENDIF}
  uTypes, uSystemPower;

function IsDisplayColorSupported: Boolean;
function ApplyDisplayColorProfile(
  ABrightness, AContrast, AColorTemp: Integer;
  ATargetMonitorIndex: Integer = -1
): Boolean;
procedure ResetDisplayColorProfile;
function IsDisplayColorActive: Boolean;
function LastDisplayColorConflict: Boolean;

implementation

var
  GColorActive: Boolean = False;
  GLastConflict: Boolean = False;

procedure KelvinToRgb01(AKelvin: Integer; out R, G, B: Double);
var
  T, Tmp: Double;
begin
  T := EnsureRange(AKelvin, 3500, 9500) / 100.0;
  if T <= 66.0 then
  begin
    R := 1.0;
    Tmp := 99.4708025861 * Ln(T) - 161.1195681661;
    G := EnsureRange(Tmp / 255.0, 0.0, 1.0);
    if T <= 19.0 then
      B := 0.0
    else
    begin
      Tmp := 138.5177312231 * Ln(T - 10.0) - 305.0447927307;
      B := EnsureRange(Tmp / 255.0, 0.0, 1.0);
    end;
  end
  else
  begin
    Tmp := 329.698727446 * Power(T - 60.0, -0.1332047592);
    R := EnsureRange(Tmp / 255.0, 0.0, 1.0);
    Tmp := 288.1221695283 * Power(T - 60.0, -0.0755148492);
    G := EnsureRange(Tmp / 255.0, 0.0, 1.0);
    B := 1.0;
  end;
end;

function IsNeutralProfile(ABrightness, AContrast, AColorTemp: Integer): Boolean;
begin
  Result := (ABrightness = 0) and (AContrast = 0) and (Abs(AColorTemp - 6500) < 50);
end;

procedure ComputeRgbGammaLut(
  ASize, ABrightness, AContrast, AColorTemp: Integer;
  RedBuf, GreenBuf, BlueBuf: PWord
);
var
  R65, G65, B65, R, G, B, RR, GG, BB, MaxC: Double;
  BOff, CFac, X, V, VR, VG, VB: Double;
  I: Integer;
begin
  if (ASize < 2) or (RedBuf = nil) or (GreenBuf = nil) or (BlueBuf = nil) then Exit;

  ABrightness := EnsureRange(ABrightness, -50, 50);
  AContrast := EnsureRange(AContrast, -50, 50);
  AColorTemp := EnsureRange(AColorTemp, 3500, 9500);

  KelvinToRgb01(6500, R65, G65, B65);
  KelvinToRgb01(AColorTemp, R, G, B);
  RR := 1.0 + ((R / Math.Max(0.01, R65)) - 1.0) * 0.70;
  GG := 1.0 + ((G / Math.Max(0.01, G65)) - 1.0) * 0.70;
  BB := 1.0 + ((B / Math.Max(0.01, B65)) - 1.0) * 0.70;
  MaxC := Math.Max(RR, Math.Max(GG, BB));
  if MaxC > 0.001 then
  begin
    RR := RR / MaxC;
    GG := GG / MaxC;
    BB := BB / MaxC;
  end;

  BOff := (ABrightness / 100.0) * 0.55;
  CFac := 1.0 + (AContrast / 100.0) * 1.20;

  for I := 0 to ASize - 1 do
  begin
    X := I / Double(ASize - 1);
    V := (X - 0.5) * CFac + 0.5 + BOff;
    VR := EnsureRange(V * RR, 0.0, 1.0);
    VG := EnsureRange(V * GG, 0.0, 1.0);
    VB := EnsureRange(V * BB, 0.0, 1.0);
    RedBuf[I] := Word(Round(VR * 65535.0));
    GreenBuf[I] := Word(Round(VG * 65535.0));
    BlueBuf[I] := Word(Round(VB * 65535.0));
  end;
end;

{$IFDEF WINDOWS}
type
  TWinGammaRamp = array[0..2, 0..255] of Word;

var
  GWinHasOrigRamp: Boolean = False;
  GWinOrigRamp: TWinGammaRamp;

function WinGetDeviceGammaRamp(DC: HDC; lpRamp: Pointer): BOOL; stdcall; external 'gdi32.dll' name 'GetDeviceGammaRamp';
function WinSetDeviceGammaRamp(DC: HDC; lpRamp: Pointer): BOOL; stdcall; external 'gdi32.dll' name 'SetDeviceGammaRamp';

function IsDisplayColorSupported: Boolean;
begin
  Result := True;
end;

function ApplyDisplayColorProfile(
  ABrightness, AContrast, AColorTemp: Integer;
  ATargetMonitorIndex: Integer = -1
): Boolean;
var
  DC: HDC;
  Ramp: TWinGammaRamp;
begin
  if ATargetMonitorIndex = -1 then ;
  GLastConflict := False;
  if IsNeutralProfile(ABrightness, AContrast, AColorTemp) then
  begin
    ResetDisplayColorProfile;
    Exit(True);
  end;

  Result := False;
  DC := GetDC(0);
  if DC = 0 then Exit;
  try
    if not GWinHasOrigRamp then
    begin
      FillChar(GWinOrigRamp, SizeOf(GWinOrigRamp), 0);
      GWinHasOrigRamp := WinGetDeviceGammaRamp(DC, @GWinOrigRamp);
    end;
    ComputeRgbGammaLut(256, ABrightness, AContrast, AColorTemp,
      @Ramp[0, 0], @Ramp[1, 0], @Ramp[2, 0]);
    Result := WinSetDeviceGammaRamp(DC, @Ramp);
    GColorActive := Result;
  finally
    ReleaseDC(0, DC);
  end;
end;

procedure ResetDisplayColorProfile;
var
  DC: HDC;
begin
  GLastConflict := False;
  if not GColorActive then Exit;
  DC := GetDC(0);
  if DC <> 0 then
  begin
    try
      if GWinHasOrigRamp then
        WinSetDeviceGammaRamp(DC, @GWinOrigRamp);
    finally
      ReleaseDC(0, DC);
    end;
  end;
  GColorActive := False;
  GWinHasOrigRamp := False;
end;

{$ELSE}
// ============================================================================
// Linux Wayland (zwlr_gamma_control_manager_v1) + Linux X11 (libXrandr)
// ============================================================================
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

  TWlGammaSizeProc = procedure(AData, ACtrl: Pointer; ASize: LongWord); cdecl;
  TWlGammaFailedProc = procedure(AData, ACtrl: Pointer); cdecl;
  TWlGammaCtrlListener = record
    GammaSize: TWlGammaSizeProc;
    Failed: TWlGammaFailedProc;
  end;

  PWaylandGammaOutput = ^TWaylandGammaOutput;
  TWaylandGammaOutput = record
    OutputGlobalName: LongWord;
    OutputProxy: Pointer;
    CtrlProxy: Pointer;
    GammaSize: LongWord;
    Failed: Boolean;
  end;

  PWaylandGammaState = ^TWaylandGammaState;
  TWaylandGammaState = record
    FoundMgr: Boolean;
    MgrName: LongWord;
    OutputCount: Integer;
    Outputs: array[0..15] of TWaylandGammaOutput;
  end;

  // X11 / XRandR dynamic types
  TXDisplay = Pointer;
  TXWindow = culong;
  TRRCrtc = culong;
  PRRCrtc = ^TRRCrtc;
  PXRRScreenResources = ^TXRRScreenResources;
  TXRRScreenResources = record
    Timestamp: culong;
    ConfigTimestamp: culong;
    NCrtc: cint;
    Crtcs: PRRCrtc;
    NOutput: cint;
    Outputs: Pointer;
    NMode: cint;
    Modes: Pointer;
  end;
  PXRRCrtcGamma = ^TXRRCrtcGamma;
  TXRRCrtcGamma = record
    Size: cint;
    Red: PWord;
    Green: PWord;
    Blue: PWord;
  end;

  TXOpenDisplay = function(AName: PAnsiChar): TXDisplay; cdecl;
  TXCloseDisplay = function(ADpy: TXDisplay): cint; cdecl;
  TXDefaultRootWindow = function(ADpy: TXDisplay): TXWindow; cdecl;
  TXFlush = function(ADpy: TXDisplay): cint; cdecl;
  TXRRGetScreenResources = function(ADpy: TXDisplay; AWin: TXWindow): PXRRScreenResources; cdecl;
  TXRRFreeScreenResources = procedure(ARes: PXRRScreenResources); cdecl;
  TXRRGetCrtcGammaSize = function(ADpy: TXDisplay; ACrtc: TRRCrtc): cint; cdecl;
  TXRRGetCrtcGamma = function(ADpy: TXDisplay; ACrtc: TRRCrtc): PXRRCrtcGamma; cdecl;
  TXRRAllocGamma = function(ASize: cint): PXRRCrtcGamma; cdecl;
  TXRRSetCrtcGamma = procedure(ADpy: TXDisplay; ACrtc: TRRCrtc; AGamma: PXRRCrtcGamma); cdecl;
  TXRRFreeGamma = procedure(AGamma: PXRRCrtcGamma); cdecl;

  TSavedX11CrtcGamma = record
    Crtc: TRRCrtc;
    Size: Integer;
    Red: array of Word;
    Green: array of Word;
    Blue: array of Word;
  end;

var
  GSupportProbed: Boolean = False;
  GSupportAvailable: Boolean = False;

  // Persistent Wayland gamma control session (alive while non-neutral LUT is applied)
  GWlLib: TLibHandle = NilHandle;
  GWlConnect: TWlDisplayConnect = nil;
  GWlDisconnect: TWlDisplayDisconnect = nil;
  GWlRoundtrip: TWlDisplayRoundtrip = nil;
  GWlMarshalFlags: TWlProxyMarshalFlags = nil;
  GWlAddListener: TWlProxyAddListener = nil;
  GWlProxyDestroy: TWlProxyDestroy = nil;
  GWlRegIface: Pointer = nil;
  GWlOutputIface: Pointer = nil;

  GWlDisp: Pointer = nil;
  GWlReg: Pointer = nil;
  GWlMgr: Pointer = nil;
  GWlState: TWaylandGammaState;
  GWlNullTypes: array[0..3] of Pointer;
  GWlGetCtrlTypes: array[0..1] of Pointer;
  GWlMgrMethods: array[0..1] of TWlMessage;
  GWlCtrlMethods: array[0..1] of TWlMessage;
  GWlCtrlEvents: array[0..1] of TWlMessage;
  GWlMgrIface: TWlInterface;
  GWlCtrlIface: TWlInterface;
  GWlRegListener: TWlRegistryListener;
  GWlCtrlListener: TWlGammaCtrlListener;

  // X11 XRandR saved original gammas
  GX11Lib: TLibHandle = NilHandle;
  GXRandRLib: TLibHandle = NilHandle;
  GXOpenDisplay: TXOpenDisplay = nil;
  GXCloseDisplay: TXCloseDisplay = nil;
  GXDefaultRootWindow: TXDefaultRootWindow = nil;
  GXFlush: TXFlush = nil;
  GXRRGetResCurrent: TXRRGetScreenResources = nil;
  GXRRGetRes: TXRRGetScreenResources = nil;
  GXRRFreeRes: TXRRFreeScreenResources = nil;
  GXRRGetGammaSize: TXRRGetCrtcGammaSize = nil;
  GXRRGetGamma: TXRRGetCrtcGamma = nil;
  GXRRAllocGamma: TXRRAllocGamma = nil;
  GXRRSetGamma: TXRRSetCrtcGamma = nil;
  GXRRFreeGamma: TXRRFreeGamma = nil;
  GX11SavedGammas: array of TSavedX11CrtcGamma;

procedure GammaOnRegGlobal(AData, ARegistry: Pointer; AName: LongWord; AInterface: PAnsiChar; AVersion: LongWord); cdecl;
var
  St: PWaylandGammaState;
begin
  if (ARegistry = nil) or (AVersion = 0) then ;
  St := PWaylandGammaState(AData);
  if (St = nil) or (AInterface = nil) then Exit;
  if StrComp(AInterface, 'zwlr_gamma_control_manager_v1') = 0 then
  begin
    St^.FoundMgr := True;
    St^.MgrName := AName;
  end
  else if (StrComp(AInterface, 'wl_output') = 0) and (St^.OutputCount < Length(St^.Outputs)) then
  begin
    St^.Outputs[St^.OutputCount].OutputGlobalName := AName;
    St^.Outputs[St^.OutputCount].OutputProxy := nil;
    St^.Outputs[St^.OutputCount].CtrlProxy := nil;
    St^.Outputs[St^.OutputCount].GammaSize := 0;
    St^.Outputs[St^.OutputCount].Failed := False;
    Inc(St^.OutputCount);
  end;
end;

procedure GammaOnRegRemove(AData, ARegistry: Pointer; AName: LongWord); cdecl;
begin
  if (AData = nil) or (ARegistry = nil) or (AName = 0) then ;
end;

procedure GammaOnSize(AData, ACtrl: Pointer; ASize: LongWord); cdecl;
begin
  if ACtrl = nil then ;
  if AData <> nil then
    PWaylandGammaOutput(AData)^.GammaSize := ASize;
end;

procedure GammaOnFailed(AData, ACtrl: Pointer); cdecl;
begin
  if ACtrl = nil then ;
  if AData <> nil then
    PWaylandGammaOutput(AData)^.Failed := True;
end;

function EnsureWaylandLibLoaded: Boolean;
begin
  if GWlLib <> NilHandle then
    Exit(Assigned(GWlConnect) and Assigned(GWlMarshalFlags) and (GWlRegIface <> nil) and (GWlOutputIface <> nil));
  GWlLib := LoadLibrary('libwayland-client.so.0');
  if GWlLib = NilHandle then Exit(False);

  Pointer(GWlConnect) := GetProcedureAddress(GWlLib, 'wl_display_connect');
  Pointer(GWlDisconnect) := GetProcedureAddress(GWlLib, 'wl_display_disconnect');
  Pointer(GWlRoundtrip) := GetProcedureAddress(GWlLib, 'wl_display_roundtrip');
  Pointer(GWlMarshalFlags) := GetProcedureAddress(GWlLib, 'wl_proxy_marshal_flags');
  Pointer(GWlAddListener) := GetProcedureAddress(GWlLib, 'wl_proxy_add_listener');
  Pointer(GWlProxyDestroy) := GetProcedureAddress(GWlLib, 'wl_proxy_destroy');
  GWlRegIface := GetProcedureAddress(GWlLib, 'wl_registry_interface');
  GWlOutputIface := GetProcedureAddress(GWlLib, 'wl_output_interface');

  FillChar(GWlNullTypes, SizeOf(GWlNullTypes), 0);
  GWlGetCtrlTypes[0] := @GWlCtrlIface;
  GWlGetCtrlTypes[1] := GWlOutputIface;

  GWlCtrlMethods[0].Name := 'set_gamma'; GWlCtrlMethods[0].Signature := 'h'; GWlCtrlMethods[0].Types := @GWlNullTypes[0];
  GWlCtrlMethods[1].Name := 'destroy';   GWlCtrlMethods[1].Signature := '';  GWlCtrlMethods[1].Types := @GWlNullTypes[0];
  GWlCtrlEvents[0].Name := 'gamma_size'; GWlCtrlEvents[0].Signature := 'u';  GWlCtrlEvents[0].Types := @GWlNullTypes[0];
  GWlCtrlEvents[1].Name := 'failed';     GWlCtrlEvents[1].Signature := '';   GWlCtrlEvents[1].Types := @GWlNullTypes[0];

  GWlCtrlIface.Name := 'zwlr_gamma_control_v1';
  GWlCtrlIface.Version := 1;
  GWlCtrlIface.MethodCount := Length(GWlCtrlMethods);
  GWlCtrlIface.Methods := @GWlCtrlMethods[0];
  GWlCtrlIface.EventCount := Length(GWlCtrlEvents);
  GWlCtrlIface.Events := @GWlCtrlEvents[0];

  GWlMgrMethods[0].Name := 'get_gamma_control'; GWlMgrMethods[0].Signature := 'no'; GWlMgrMethods[0].Types := @GWlGetCtrlTypes[0];
  GWlMgrMethods[1].Name := 'destroy';           GWlMgrMethods[1].Signature := '';   GWlMgrMethods[1].Types := @GWlNullTypes[0];

  GWlMgrIface.Name := 'zwlr_gamma_control_manager_v1';
  GWlMgrIface.Version := 1;
  GWlMgrIface.MethodCount := Length(GWlMgrMethods);
  GWlMgrIface.Methods := @GWlMgrMethods[0];
  GWlMgrIface.EventCount := 0;
  GWlMgrIface.Events := nil;

  GWlRegListener.Global := @GammaOnRegGlobal;
  GWlRegListener.GlobalRemove := @GammaOnRegRemove;
  GWlCtrlListener.GammaSize := @GammaOnSize;
  GWlCtrlListener.Failed := @GammaOnFailed;

  Result := Assigned(GWlConnect) and Assigned(GWlDisconnect) and Assigned(GWlRoundtrip) and
            Assigned(GWlMarshalFlags) and Assigned(GWlAddListener) and Assigned(GWlProxyDestroy) and
            (GWlRegIface <> nil) and (GWlOutputIface <> nil);
end;

function EnsureX11XRandRLoaded: Boolean;
begin
  if (GX11Lib <> NilHandle) and (GXRandRLib <> NilHandle) then
    Exit(Assigned(GXOpenDisplay) and Assigned(GXRRSetGamma));
  if Trim(SysUtils.GetEnvironmentVariable('DISPLAY')) = '' then Exit(False);

  GX11Lib := LoadLibrary('libX11.so.6');
  if GX11Lib = NilHandle then GX11Lib := LoadLibrary('libX11.so');
  GXRandRLib := LoadLibrary('libXrandr.so.2');
  if GXRandRLib = NilHandle then GXRandRLib := LoadLibrary('libXrandr.so');
  if (GX11Lib = NilHandle) or (GXRandRLib = NilHandle) then Exit(False);

  Pointer(GXOpenDisplay) := GetProcedureAddress(GX11Lib, 'XOpenDisplay');
  Pointer(GXCloseDisplay) := GetProcedureAddress(GX11Lib, 'XCloseDisplay');
  Pointer(GXDefaultRootWindow) := GetProcedureAddress(GX11Lib, 'XDefaultRootWindow');
  Pointer(GXFlush) := GetProcedureAddress(GX11Lib, 'XFlush');
  Pointer(GXRRGetResCurrent) := GetProcedureAddress(GXRandRLib, 'XRRGetScreenResourcesCurrent');
  Pointer(GXRRGetRes) := GetProcedureAddress(GXRandRLib, 'XRRGetScreenResources');
  Pointer(GXRRFreeRes) := GetProcedureAddress(GXRandRLib, 'XRRFreeScreenResources');
  Pointer(GXRRGetGammaSize) := GetProcedureAddress(GXRandRLib, 'XRRGetCrtcGammaSize');
  Pointer(GXRRGetGamma) := GetProcedureAddress(GXRandRLib, 'XRRGetCrtcGamma');
  Pointer(GXRRAllocGamma) := GetProcedureAddress(GXRandRLib, 'XRRAllocGamma');
  Pointer(GXRRSetGamma) := GetProcedureAddress(GXRandRLib, 'XRRSetCrtcGamma');
  Pointer(GXRRFreeGamma) := GetProcedureAddress(GXRandRLib, 'XRRFreeGamma');

  Result := Assigned(GXOpenDisplay) and Assigned(GXCloseDisplay) and Assigned(GXDefaultRootWindow) and
            Assigned(GXFlush) and (Assigned(GXRRGetResCurrent) or Assigned(GXRRGetRes)) and
            Assigned(GXRRFreeRes) and Assigned(GXRRGetGammaSize) and Assigned(GXRRGetGamma) and
            Assigned(GXRRAllocGamma) and Assigned(GXRRSetGamma) and Assigned(GXRRFreeGamma);
end;

procedure CloseWaylandGammaSession;
var
  I: Integer;
begin
  if GWlDisp <> nil then
  begin
    for I := 0 to GWlState.OutputCount - 1 do
    begin
      if GWlState.Outputs[I].CtrlProxy <> nil then
      begin
        GWlMarshalFlags(GWlState.Outputs[I].CtrlProxy, 1 {destroy}, nil, 1, 1 {WL_MARSHAL_FLAG_DESTROY});
        GWlState.Outputs[I].CtrlProxy := nil;
      end;
      if GWlState.Outputs[I].OutputProxy <> nil then
      begin
        GWlProxyDestroy(GWlState.Outputs[I].OutputProxy);
        GWlState.Outputs[I].OutputProxy := nil;
      end;
    end;
    if GWlMgr <> nil then
    begin
      GWlMarshalFlags(GWlMgr, 1 {destroy}, nil, 1, 1 {WL_MARSHAL_FLAG_DESTROY});
      GWlMgr := nil;
    end;
    if GWlReg <> nil then
    begin
      GWlProxyDestroy(GWlReg);
      GWlReg := nil;
    end;
    GWlRoundtrip(GWlDisp);
    GWlDisconnect(GWlDisp);
    GWlDisp := nil;
  end;
  FillChar(GWlState, SizeOf(GWlState), 0);
end;

function CreateGammaTableFd(ASize, ABrightness, AContrast, AColorTemp: Integer): cint;
var
  Dir, TmpPath: string;
  FD: cint;
  Table: array of Word;
  TotalBytes, Written, W: ssize_t;
begin
  Result := -1;
  if ASize < 2 then Exit;

  Dir := Trim(SysUtils.GetEnvironmentVariable('XDG_RUNTIME_DIR'));
  if (Dir = '') or (not DirectoryExists(Dir)) then
    Dir := GetTempDir(False);
  TmpPath := IncludeTrailingPathDelimiter(Dir) + 'telebento_gamma_' +
    IntToStr(GetProcessID) + '_' + IntToStr(GetTickCount64 mod 1000000) + '.bin';

  FD := fpOpen(TmpPath, O_RDWR or O_CREAT or O_EXCL, $180); // 0600
  if FD < 0 then Exit;
  // Unlink immediately so the file is anonymous and auto-freed by kernel on close
  fpUnlink(TmpPath);

  SetLength(Table, ASize * 3);
  ComputeRgbGammaLut(ASize, ABrightness, AContrast, AColorTemp,
    @Table[0], @Table[ASize], @Table[ASize * 2]);

  TotalBytes := ssize_t(ASize * 3 * SizeOf(Word));
  Written := 0;
  while Written < TotalBytes do
  begin
    W := fpWrite(FD, PByte(@Table[0])[Written], TotalBytes - Written);
    if W <= 0 then
    begin
      fpClose(FD);
      Exit(-1);
    end;
    Inc(Written, W);
  end;
  fpLseek(FD, 0, SEEK_SET);
  Result := FD;
end;

function OpenWaylandGammaSession(ATargetMonitorIndex: Integer): Boolean;
var
  I, ActiveCount: Integer;
begin
  Result := False;
  if GWlDisp <> nil then
  begin
    // Verify existing session still has at least one non-failed gamma control
    ActiveCount := 0;
    for I := 0 to GWlState.OutputCount - 1 do
      if (GWlState.Outputs[I].CtrlProxy <> nil) and (not GWlState.Outputs[I].Failed) and
         (GWlState.Outputs[I].GammaSize >= 2) then
        Inc(ActiveCount);
    if ActiveCount > 0 then Exit(True);
    CloseWaylandGammaSession;
  end;

  if not EnsureWaylandLibLoaded then Exit;
  FillChar(GWlState, SizeOf(GWlState), 0);

  GWlDisp := GWlConnect(nil);
  if GWlDisp = nil then Exit;

  GWlReg := GWlMarshalFlags(GWlDisp, 1 {WL_DISPLAY_GET_REGISTRY}, GWlRegIface, 1, 0, nil);
  if (GWlReg = nil) or (GWlAddListener(GWlReg, @GWlRegListener, @GWlState) <> 0) then
  begin
    CloseWaylandGammaSession;
    Exit;
  end;
  GWlRoundtrip(GWlDisp);

  if (not GWlState.FoundMgr) or (GWlState.OutputCount = 0) then
  begin
    CloseWaylandGammaSession;
    Exit;
  end;

  GWlMgr := GWlMarshalFlags(GWlReg, 0 {WL_REGISTRY_BIND}, @GWlMgrIface, 1, 0,
    GWlState.MgrName, GWlMgrIface.Name, LongWord(1), nil);
  if GWlMgr = nil then
  begin
    CloseWaylandGammaSession;
    Exit;
  end;

  for I := 0 to GWlState.OutputCount - 1 do
  begin
    if (ATargetMonitorIndex >= 0) and (ATargetMonitorIndex < GWlState.OutputCount) and
       (I <> ATargetMonitorIndex) then
      Continue;
    GWlState.Outputs[I].OutputProxy := GWlMarshalFlags(GWlReg, 0 {WL_REGISTRY_BIND},
      GWlOutputIface, 1, 0, GWlState.Outputs[I].OutputGlobalName, PAnsiChar('wl_output'), LongWord(1), nil);
    if GWlState.Outputs[I].OutputProxy <> nil then
    begin
      GWlState.Outputs[I].CtrlProxy := GWlMarshalFlags(GWlMgr, 0 {get_gamma_control},
        @GWlCtrlIface, 1, 0, nil, GWlState.Outputs[I].OutputProxy);
      if GWlState.Outputs[I].CtrlProxy <> nil then
        GWlAddListener(GWlState.Outputs[I].CtrlProxy, @GWlCtrlListener, @GWlState.Outputs[I]);
    end;
  end;

  // Receive gamma_size (or failed if another gamma client owns exclusive control)
  GWlRoundtrip(GWlDisp);

  ActiveCount := 0;
  for I := 0 to GWlState.OutputCount - 1 do
    if (GWlState.Outputs[I].CtrlProxy <> nil) and (not GWlState.Outputs[I].Failed) and
       (GWlState.Outputs[I].GammaSize >= 2) then
      Inc(ActiveCount);

  if ActiveCount = 0 then
  begin
    GLastConflict := True;
    LogDiag('WARN', 'zwlr_gamma_control_v1 failed on all outputs (another gamma client such as wlsunset/gammastep/hyprsunset may be active).');
    CloseWaylandGammaSession;
    Exit(False);
  end;

  Result := True;
end;

function ApplyWaylandDisplayColor(ABrightness, AContrast, AColorTemp, ATargetMonitorIndex: Integer): Boolean;
var
  I, AppliedCnt: Integer;
  FD: cint;
begin
  Result := False;
  if not OpenWaylandGammaSession(ATargetMonitorIndex) then Exit;

  AppliedCnt := 0;
  for I := 0 to GWlState.OutputCount - 1 do
  begin
    if (GWlState.Outputs[I].CtrlProxy = nil) or GWlState.Outputs[I].Failed or
       (GWlState.Outputs[I].GammaSize < 2) then
      Continue;
    FD := CreateGammaTableFd(Integer(GWlState.Outputs[I].GammaSize), ABrightness, AContrast, AColorTemp);
    if FD >= 0 then
    begin
      GWlMarshalFlags(GWlState.Outputs[I].CtrlProxy, 0 {set_gamma}, nil, 1, 0, FD);
      fpClose(FD);
      Inc(AppliedCnt);
    end;
  end;

  if AppliedCnt = 0 then
  begin
    CloseWaylandGammaSession;
    Exit(False);
  end;

  GWlRoundtrip(GWlDisp);
  // Re-check whether compositor rejected the ramp via failed event
  AppliedCnt := 0;
  for I := 0 to GWlState.OutputCount - 1 do
    if (GWlState.Outputs[I].CtrlProxy <> nil) and (not GWlState.Outputs[I].Failed) and
       (GWlState.Outputs[I].GammaSize >= 2) then
      Inc(AppliedCnt);

  if AppliedCnt = 0 then
  begin
    GLastConflict := True;
    CloseWaylandGammaSession;
    Exit(False);
  end;

  GColorActive := True;
  Result := True;
end;

function ApplyX11DisplayColor(ABrightness, AContrast, AColorTemp, ATargetMonitorIndex: Integer): Boolean;
var
  Dpy: TXDisplay;
  RootW: TXWindow;
  Res: PXRRScreenResources;
  I, Sz, ValidIdx, AppliedCnt: Integer;
  Crtc: TRRCrtc;
  OrigG, NewG: PXRRCrtcGamma;
begin
  Result := False;
  if not EnsureX11XRandRLoaded then Exit;

  Dpy := GXOpenDisplay(nil);
  if Dpy = nil then Exit;
  try
    RootW := GXDefaultRootWindow(Dpy);
    if Assigned(GXRRGetResCurrent) then
      Res := GXRRGetResCurrent(Dpy, RootW)
    else
      Res := GXRRGetRes(Dpy, RootW);
    if Res = nil then Exit;
    try
      // Snapshot original X11 CRTC gammas on first modification so Reset restores exact hardware state
      if Length(GX11SavedGammas) = 0 then
      begin
        for I := 0 to Res^.NCrtc - 1 do
        begin
          Crtc := Res^.Crtcs[I];
          Sz := GXRRGetGammaSize(Dpy, Crtc);
          if Sz < 2 then Continue;
          OrigG := GXRRGetGamma(Dpy, Crtc);
          if OrigG <> nil then
          begin
            try
              if (OrigG^.Size = Sz) and (OrigG^.Red <> nil) and (OrigG^.Green <> nil) and (OrigG^.Blue <> nil) then
              begin
                ValidIdx := Length(GX11SavedGammas);
                SetLength(GX11SavedGammas, ValidIdx + 1);
                GX11SavedGammas[ValidIdx].Crtc := Crtc;
                GX11SavedGammas[ValidIdx].Size := Sz;
                SetLength(GX11SavedGammas[ValidIdx].Red, Sz);
                SetLength(GX11SavedGammas[ValidIdx].Green, Sz);
                SetLength(GX11SavedGammas[ValidIdx].Blue, Sz);
                Move(OrigG^.Red^, GX11SavedGammas[ValidIdx].Red[0], Sz * SizeOf(Word));
                Move(OrigG^.Green^, GX11SavedGammas[ValidIdx].Green[0], Sz * SizeOf(Word));
                Move(OrigG^.Blue^, GX11SavedGammas[ValidIdx].Blue[0], Sz * SizeOf(Word));
              end;
            finally
              GXRRFreeGamma(OrigG);
            end;
          end;
        end;
      end;

      AppliedCnt := 0;
      for I := 0 to High(GX11SavedGammas) do
      begin
        if (ATargetMonitorIndex >= 0) and (ATargetMonitorIndex < Length(GX11SavedGammas)) and
           (I <> ATargetMonitorIndex) then
          Continue;
        Sz := GX11SavedGammas[I].Size;
        NewG := GXRRAllocGamma(Sz);
        if NewG <> nil then
        begin
          try
            ComputeRgbGammaLut(Sz, ABrightness, AContrast, AColorTemp,
              NewG^.Red, NewG^.Green, NewG^.Blue);
            GXRRSetGamma(Dpy, GX11SavedGammas[I].Crtc, NewG);
            Inc(AppliedCnt);
          finally
            GXRRFreeGamma(NewG);
          end;
        end;
      end;
      GXFlush(Dpy);
      Result := AppliedCnt > 0;
      GColorActive := Result;
    finally
      GXRRFreeRes(Res);
    end;
  finally
    GXCloseDisplay(Dpy);
  end;
end;

procedure ResetX11DisplayColor;
var
  Dpy: TXDisplay;
  I, Sz: Integer;
  G: PXRRCrtcGamma;
begin
  if Length(GX11SavedGammas) = 0 then Exit;
  if EnsureX11XRandRLoaded then
  begin
    Dpy := GXOpenDisplay(nil);
    if Dpy <> nil then
    begin
      try
        for I := 0 to High(GX11SavedGammas) do
        begin
          Sz := GX11SavedGammas[I].Size;
          if Sz < 2 then Continue;
          G := GXRRAllocGamma(Sz);
          if G <> nil then
          begin
            try
              Move(GX11SavedGammas[I].Red[0], G^.Red^, Sz * SizeOf(Word));
              Move(GX11SavedGammas[I].Green[0], G^.Green^, Sz * SizeOf(Word));
              Move(GX11SavedGammas[I].Blue[0], G^.Blue^, Sz * SizeOf(Word));
              GXRRSetGamma(Dpy, GX11SavedGammas[I].Crtc, G);
            finally
              GXRRFreeGamma(G);
            end;
          end;
        end;
        GXFlush(Dpy);
      finally
        GXCloseDisplay(Dpy);
      end;
    end;
  end;
  SetLength(GX11SavedGammas, 0);
end;

function IsDisplayColorSupported: Boolean;
var
  Disp, Reg: Pointer;
  ProbeSt: TWaylandGammaState;
  Dpy: TXDisplay;
  RootW: TXWindow;
  Res: PXRRScreenResources;
  I: Integer;
begin
  if GSupportProbed then Exit(GSupportAvailable);
  GSupportProbed := True;
  GSupportAvailable := False;

  if IsWaylandSession then
  begin
    if not EnsureWaylandLibLoaded then Exit(False);
    FillChar(ProbeSt, SizeOf(ProbeSt), 0);
    Disp := GWlConnect(nil);
    if Disp = nil then Exit(False);
    try
      Reg := GWlMarshalFlags(Disp, 1 {WL_DISPLAY_GET_REGISTRY}, GWlRegIface, 1, 0, nil);
      if Reg <> nil then
      begin
        try
          if GWlAddListener(Reg, @GWlRegListener, @ProbeSt) = 0 then
            GWlRoundtrip(Disp);
        finally
          GWlProxyDestroy(Reg);
        end;
      end;
      GSupportAvailable := ProbeSt.FoundMgr and (ProbeSt.OutputCount > 0);
    finally
      GWlDisconnect(Disp);
    end;
    Exit(GSupportAvailable);
  end;

  // Linux X11 XRandR check
  if not EnsureX11XRandRLoaded then Exit(False);
  Dpy := GXOpenDisplay(nil);
  if Dpy = nil then Exit(False);
  try
    RootW := GXDefaultRootWindow(Dpy);
    if Assigned(GXRRGetResCurrent) then
      Res := GXRRGetResCurrent(Dpy, RootW)
    else
      Res := GXRRGetRes(Dpy, RootW);
    if Res <> nil then
    begin
      try
        for I := 0 to Res^.NCrtc - 1 do
          if GXRRGetGammaSize(Dpy, Res^.Crtcs[I]) >= 2 then
          begin
            GSupportAvailable := True;
            Break;
          end;
      finally
        GXRRFreeRes(Res);
      end;
    end;
  finally
    GXCloseDisplay(Dpy);
  end;
  Result := GSupportAvailable;
end;

function ApplyDisplayColorProfile(
  ABrightness, AContrast, AColorTemp: Integer;
  ATargetMonitorIndex: Integer = -1
): Boolean;
begin
  GLastConflict := False;
  if IsNeutralProfile(ABrightness, AContrast, AColorTemp) then
  begin
    ResetDisplayColorProfile;
    Exit(True);
  end;
  if not IsDisplayColorSupported then Exit(False);

  if IsWaylandSession then
    Result := ApplyWaylandDisplayColor(ABrightness, AContrast, AColorTemp, ATargetMonitorIndex)
  else
    Result := ApplyX11DisplayColor(ABrightness, AContrast, AColorTemp, ATargetMonitorIndex);
end;

procedure ResetDisplayColorProfile;
begin
  GLastConflict := False;
  if IsWaylandSession then
    CloseWaylandGammaSession
  else
    ResetX11DisplayColor;
  GColorActive := False;
end;
{$ENDIF}

function IsDisplayColorActive: Boolean;
begin
  Result := GColorActive;
end;

function LastDisplayColorConflict: Boolean;
begin
  Result := GLastConflict;
end;

finalization
  ResetDisplayColorProfile;

end.
