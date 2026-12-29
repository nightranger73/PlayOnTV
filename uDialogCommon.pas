{ ============================================================================
  uDialogCommon.pas
  Shared 10-foot modal overlay Z-order helpers, confirmation/message dialog
  (TMessage10FootForm), and on-screen Virtual Keyboard (TVirtualKeyboardForm).
  ============================================================================ }
unit uDialogCommon;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, Dialogs, ExtCtrls, LCLType, Clipbrd,
  uTypes, uInputManager, uI18n, uSystemPower, uUiAudio;

type
  TWaylandLayerAnchor = (wlaCenter, wlaRightFullHeight, wlaBottomCenter);

procedure ConfigureModalOverlayForm(aForm: TForm; aOwner: TComponent);
procedure ActivateModalOverlayForm(aForm: TForm);
function ApplyWaylandLayerShellOverlay(
  aForm: TForm;
  aAnchor: TWaylandLayerAnchor;
  aDesiredW: Integer = 0;
  aDesiredH: Integer = 0;
  aTargetMonitorIndex: Integer = -1
): Boolean;
function IsFormUsingLayerShell(aForm: TForm): Boolean;
function ShowExternalOverlayModal(
  aForm: TForm;
  aAnchor: TWaylandLayerAnchor;
  aDesiredW: Integer = 0;
  aDesiredH: Integer = 0;
  aTargetMonitorIndex: Integer = -1
): TModalResult;
procedure ForceCloseActiveModal;
procedure ForceRepaintOwnerForm(aOwnerForm: TForm);
function IsEmbeddedModalActive: Boolean;
procedure PushTopLevelModal(aForm: TForm);
procedure PopTopLevelModal(aForm: TForm);
function IsAnyModalActive: Boolean;
function DispatchKeyToActiveModal(aKey: Word; aShift: TShiftState = []): Boolean;
function DispatchUtf8TextToActiveModal(const aText: string; aSendEnter: Boolean): Boolean;
function ShowModalOverOwner(aOwner: TComponent; aChild: TForm; aDockRight: Boolean = False): TModalResult;

function ShowMessage10FootDialog(
  AOwner: TComponent;
  const ATitle, AMessage: string;
  ADlgType: TMsgDlgType = mtInformation;
  AIsConfirm: Boolean = False
): Boolean;

function ShowVirtualKeyboardDialog(
  AOwner: TComponent;
  const TitleText: string;
  var TextValue: string
): Boolean;

function ShowExternalBrowserKeyboardDialog(
  AOwner: TComponent;
  var TextValue: string;
  out SendEnterAfter: Boolean
): Boolean;

implementation

{$IF DEFINED(UNIX) AND DEFINED(LCLQt6)}
uses
  dynlibs, qt6, qtwidgets;
{$ENDIF}

{$IFDEF WINDOWS}
function WinSetForegroundWindow(hWnd: THandle): LongBool; stdcall; external 'user32.dll' name 'SetForegroundWindow';
{$ENDIF}

{$IF DEFINED(UNIX) AND DEFINED(LCLQt6)}
type
  PLayerQtSize = ^TLayerQtSize;
  TLayerQtSize = record
    W: LongInt;
    H: LongInt;
  end;
  TLsqtWindowGet = function(AWin: Pointer): Pointer; cdecl;
  TLsqtSetInt = procedure(ASelf: Pointer; AVal: LongInt); cdecl;
  TLsqtSetBool = procedure(ASelf: Pointer; AVal: ByteBool); cdecl;
  TLsqtSetPtr = procedure(ASelf: Pointer; APtr: Pointer); cdecl;
  TLsqtSetSize = procedure(ASelf: Pointer; ASize: PLayerQtSize); cdecl;

  TWlDisplayConnect = function(AName: PAnsiChar): Pointer; cdecl;
  TWlDisplayDisconnect = procedure(ADisp: Pointer); cdecl;
  TWlDisplayRoundtrip = function(ADisp: Pointer): LongInt; cdecl;
  TWlProxyMarshalConstructor = function(AProxy: Pointer; AOpcode: LongWord; AInterface: Pointer; AArg0: Pointer): Pointer; cdecl;
  TWlProxyAddListener = function(AProxy: Pointer; AImpl: Pointer; AData: Pointer): LongInt; cdecl;
  TWlProxyDestroy = procedure(AProxy: Pointer); cdecl;
  TWlRegistryGlobalProc = procedure(AData: Pointer; ARegistry: Pointer; AName: LongWord; AInterface: PAnsiChar; AVersion: LongWord); cdecl;
  TWlRegistryGlobalRemoveProc = procedure(AData: Pointer; ARegistry: Pointer; AName: LongWord); cdecl;
  TWlRegistryListener = record
    Global: TWlRegistryGlobalProc;
    GlobalRemove: TWlRegistryGlobalRemoveProc;
  end;

var
  GWaylandLayerProbeDone: Boolean = False;
  GWaylandHasLayerShell: Boolean = False;
  GLsqtLoaded: Boolean = False;
  GLsqtAvailable: Boolean = False;
  GLsqtLib: TLibHandle = NilHandle;
  GLsqtWindowGet: TLsqtWindowGet = nil;
  GLsqtSetLayer: TLsqtSetInt = nil;
  GLsqtSetAnchors: TLsqtSetInt = nil;
  GLsqtSetExclusiveZone: TLsqtSetInt = nil;
  GLsqtSetKeyboardInteractivity: TLsqtSetInt = nil;
  GLsqtSetActivateOnShow: TLsqtSetBool = nil;
  GLsqtSetWantsActiveScreen: TLsqtSetBool = nil;
  GLsqtSetScreen: TLsqtSetPtr = nil;
  GLsqtSetDesiredSize: TLsqtSetSize = nil;

procedure TeleBentoWlRegistryGlobal(AData: Pointer; ARegistry: Pointer; AName: LongWord; AInterface: PAnsiChar; AVersion: LongWord); cdecl;
begin
  if (ARegistry = nil) or (AName = 0) or (AVersion = 0) then ;
  if (AData <> nil) and (AInterface <> nil) and (StrComp(AInterface, 'zwlr_layer_shell_v1') = 0) then
    PBoolean(AData)^ := True;
end;

procedure TeleBentoWlRegistryGlobalRemove(AData: Pointer; ARegistry: Pointer; AName: LongWord); cdecl;
begin
  if (AData = nil) or (ARegistry = nil) or (AName = 0) then ;
end;

function CompositorSupportsLayerShell: Boolean;
var
  PlatW: WideString;
  PlatS: string;
  WlLib: TLibHandle;
  FnConnect: TWlDisplayConnect;
  FnDisconnect: TWlDisplayDisconnect;
  FnRoundtrip: TWlDisplayRoundtrip;
  FnMarshalCtor: TWlProxyMarshalConstructor;
  FnAddListener: TWlProxyAddListener;
  FnProxyDestroy: TWlProxyDestroy;
  RegIface, Disp, Reg: Pointer;
  Listener: TWlRegistryListener;
  Found: Boolean;
begin
  if GWaylandLayerProbeDone then Exit(GWaylandHasLayerShell);
  GWaylandLayerProbeDone := True;
  GWaylandHasLayerShell := False;

  if not IsWaylandSession then Exit(False);

  // If Qt6 itself is running on XWayland (QT_QPA_PLATFORM=xcb), LayerShellQt cannot bind
  PlatW := '';
  QGuiApplication_platformName(@PlatW);
  PlatS := LowerCase(Trim(UTF8Encode(PlatW)));
  if (PlatS <> '') and (Pos('wayland', PlatS) = 0) then Exit(False);

  // Query live wl_registry directly so GNOME Mutter (which lacks zwlr_layer_shell_v1 even when
  // libLayerShellQtInterface.so.6 is installed) never triggers a false positive!
  WlLib := LoadLibrary('libwayland-client.so.0');
  if WlLib = NilHandle then Exit(False);
  try
    Pointer(FnConnect) := GetProcedureAddress(WlLib, 'wl_display_connect');
    Pointer(FnDisconnect) := GetProcedureAddress(WlLib, 'wl_display_disconnect');
    Pointer(FnRoundtrip) := GetProcedureAddress(WlLib, 'wl_display_roundtrip');
    Pointer(FnMarshalCtor) := GetProcedureAddress(WlLib, 'wl_proxy_marshal_constructor');
    Pointer(FnAddListener) := GetProcedureAddress(WlLib, 'wl_proxy_add_listener');
    Pointer(FnProxyDestroy) := GetProcedureAddress(WlLib, 'wl_proxy_destroy');
    RegIface := GetProcedureAddress(WlLib, 'wl_registry_interface');

    if not (Assigned(FnConnect) and Assigned(FnDisconnect) and Assigned(FnRoundtrip) and
            Assigned(FnMarshalCtor) and Assigned(FnAddListener) and Assigned(FnProxyDestroy) and
            (RegIface <> nil)) then
      Exit(False);

    Disp := FnConnect(nil);
    if Disp = nil then Exit(False);
    try
      Found := False;
      Reg := FnMarshalCtor(Disp, 1 {WL_DISPLAY_GET_REGISTRY}, RegIface, nil);
      if Reg <> nil then
      begin
        try
          Listener.Global := @TeleBentoWlRegistryGlobal;
          Listener.GlobalRemove := @TeleBentoWlRegistryGlobalRemove;
          if FnAddListener(Reg, @Listener, @Found) = 0 then
            FnRoundtrip(Disp);
        finally
          FnProxyDestroy(Reg);
        end;
      end;
      GWaylandHasLayerShell := Found;
    finally
      FnDisconnect(Disp);
    end;
  finally
    UnloadLibrary(WlLib);
  end;
  Result := GWaylandHasLayerShell;
end;

function EnsureLayerShellQtLoaded: Boolean;
begin
  if GLsqtLoaded then Exit(GLsqtAvailable);
  GLsqtLoaded := True;
  GLsqtAvailable := False;
  if not CompositorSupportsLayerShell then Exit(False);

  // Load strictly SONAME .so.6 (Qt6 / Plasma 6 ABI) — never load unversioned .so symlink
  GLsqtLib := LoadLibrary('libLayerShellQtInterface.so.6');
  if GLsqtLib = NilHandle then Exit(False);

  Pointer(GLsqtWindowGet) := GetProcedureAddress(GLsqtLib, '_ZN12LayerShellQt6Window3getEP7QWindow');
  Pointer(GLsqtSetLayer) := GetProcedureAddress(GLsqtLib, '_ZN12LayerShellQt6Window8setLayerENS0_5LayerE');
  Pointer(GLsqtSetAnchors) := GetProcedureAddress(GLsqtLib, '_ZN12LayerShellQt6Window10setAnchorsE6QFlagsINS0_6AnchorEE');
  Pointer(GLsqtSetExclusiveZone) := GetProcedureAddress(GLsqtLib, '_ZN12LayerShellQt6Window16setExclusiveZoneEi');
  Pointer(GLsqtSetKeyboardInteractivity) := GetProcedureAddress(GLsqtLib, '_ZN12LayerShellQt6Window24setKeyboardInteractivityENS0_21KeyboardInteractivityE');
  Pointer(GLsqtSetActivateOnShow) := GetProcedureAddress(GLsqtLib, '_ZN12LayerShellQt6Window17setActivateOnShowEb');
  Pointer(GLsqtSetWantsActiveScreen) := GetProcedureAddress(GLsqtLib, '_ZN12LayerShellQt6Window26setWantsToBeOnActiveScreenEb');
  Pointer(GLsqtSetScreen) := GetProcedureAddress(GLsqtLib, '_ZN12LayerShellQt6Window9setScreenEP7QScreen');
  Pointer(GLsqtSetDesiredSize) := GetProcedureAddress(GLsqtLib, '_ZN12LayerShellQt6Window14setDesiredSizeERK5QSize');

  GLsqtAvailable :=
    Assigned(GLsqtWindowGet) and
    Assigned(GLsqtSetLayer) and
    Assigned(GLsqtSetAnchors) and
    Assigned(GLsqtSetExclusiveZone) and
    Assigned(GLsqtSetKeyboardInteractivity);
  Result := GLsqtAvailable;
end;
{$ENDIF}

function ApplyWaylandLayerShellOverlay(
  aForm: TForm;
  aAnchor: TWaylandLayerAnchor;
  aDesiredW: Integer = 0;
  aDesiredH: Integer = 0;
  aTargetMonitorIndex: Integer = -1
): Boolean;
{$IF DEFINED(UNIX) AND DEFINED(LCLQt6)}
var
  QtW: TQtWidget;
  W: QWidgetH;
  QWin: QWindowH;
  TargetScr: QScreenH;
  LayerWin: Pointer;
  AnchorBits: LongInt;
  Sz: TLayerQtSize;
begin
  Result := False;
  if (aForm = nil) or (not IsWaylandSession) then Exit;
  if not EnsureLayerShellQtLoaded then Exit;
  try
    // Must stay fsNormal so LCL-Qt6 ShowHide never calls setWindowFlags(QtWindowStaysOnTopHint),
    // which would recreate the QWindow and discard the LayerShellQt surface!
    aForm.FormStyle := fsNormal;
    aForm.PopupMode := pmNone;
    aForm.PopupParent := nil;
    aForm.HandleNeeded;
    if not aForm.HandleAllocated then Exit;
    QtW := TQtWidget(aForm.Handle);
    if (QtW = nil) or (QtW.Widget = nil) then Exit;
    W := QtW.Widget;
    QWin := QWidget_windowHandle(W);
    if QWin = nil then
    begin
      QWidget_winId(W);
      QWin := QWidget_windowHandle(W);
    end;
    if QWin = nil then Exit;

    LayerWin := GLsqtWindowGet(Pointer(QWin));
    if LayerWin = nil then Exit;

    // LayerOverlay = 3 (renders above fullscreen apps on Niri, Umbriel, Plasma KWin, Hyprland, Sway, wlroots)
    GLsqtSetLayer(LayerWin, 3);
    // ExclusiveZone = -1 -> never shifts or resizes fullscreen windows underneath
    GLsqtSetExclusiveZone(LayerWin, -1);
    // KeyboardInteractivityExclusive = 1 -> receives keyboard/remote focus while overlay is open
    GLsqtSetKeyboardInteractivity(LayerWin, 1);
    if Assigned(GLsqtSetActivateOnShow) then
      GLsqtSetActivateOnShow(LayerWin, True);

    TargetScr := nil;
    if aTargetMonitorIndex >= 0 then
      TargetScr := QGuiApplication_screenFromNumber(aTargetMonitorIndex);
    if TargetScr <> nil then
    begin
      QWindow_setScreen(QWin, TargetScr);
      if Assigned(GLsqtSetScreen) then
        GLsqtSetScreen(LayerWin, Pointer(TargetScr))
      else if Assigned(GLsqtSetWantsActiveScreen) then
        GLsqtSetWantsActiveScreen(LayerWin, False);
    end
    else if Assigned(GLsqtSetWantsActiveScreen) then
      GLsqtSetWantsActiveScreen(LayerWin, True);

    case aAnchor of
      wlaRightFullHeight:
        AnchorBits := 1 or 2 or 8; // Top | Bottom | Right
      wlaBottomCenter:
        AnchorBits := 2;           // Bottom
    else
      AnchorBits := 0;             // Center
    end;
    GLsqtSetAnchors(LayerWin, AnchorBits);

    if Assigned(GLsqtSetDesiredSize) and ((aDesiredW > 0) or (aDesiredH > 0)) then
    begin
      Sz.W := aDesiredW;
      if aAnchor = wlaRightFullHeight then
        Sz.H := 0 // Protocol requirement when anchored to both Top and Bottom: compositor fills monitor height
      else
        Sz.H := aDesiredH;
      // Pass pointer explicitly: C++ signature is setDesiredSize(const QSize&),
      // whereas FPC 'const' on an 8-byte record passes by value on x86_64 and segfaults!
      GLsqtSetDesiredSize(LayerWin, @Sz);
    end;

    Result := True;
  except
    Result := False;
  end;
end;
{$ELSE}
begin
  if (aForm = nil) or (aAnchor = wlaCenter) or (aDesiredW = 0) or (aDesiredH = 0) or (aTargetMonitorIndex = -1) then ;
  Result := False;
end;
{$ENDIF}

// Configures a 10-foot modal overlay so it stays cleanly above fullscreen TeleBento
// and chains WM_TRANSIENT_FOR / PopupParent on both Linux (X11/Wayland Qt5) and Windows.
procedure ConfigureModalOverlayForm(aForm: TForm; aOwner: TComponent);
begin
  aForm.BorderStyle := bsNone;
  if Trim(aForm.Caption) = '' then
    aForm.Caption := 'TeleBento Dialog';
  if not Application.Icon.Empty then aForm.Icon.Assign(Application.Icon);
  if aOwner is TCustomForm then
  begin
    aForm.PopupMode := pmExplicit;
    aForm.PopupParent := TCustomForm(aOwner);
    aForm.Position := poOwnerFormCenter;
  end
  else
  begin
    aForm.PopupMode := pmAuto;
    aForm.Position := poScreenCenter;
  end;
  aForm.FormStyle := fsStayOnTop;
end;

var
  GEmbeddedModalDepth: Integer = 0;

function IsEmbeddedModalActive: Boolean;
begin
  Result := GEmbeddedModalDepth > 0;
end;

procedure ActivateModalOverlayForm(aForm: TForm);
var
  OwnerH, ChildH: PtrUInt;
begin
  if not Assigned(aForm) then Exit;
  aForm.BringToFront;
  // Embedded in-window modal child (parented inside MainForm): never invoke
  // OS-level window raising or steal top-level focus from the fullscreen host.
  if Assigned(aForm.Parent) then
  begin
    aForm.Invalidate;
    Exit;
  end;
  if aForm.FormStyle in [fsStayOnTop, fsSystemStayOnTop] then
  begin
    OwnerH := 0;
    if Assigned(aForm.PopupParent) and aForm.PopupParent.HandleAllocated then
      OwnerH := PtrUInt(aForm.PopupParent.Handle)
    else if (aForm.Owner is TCustomForm) and TCustomForm(aForm.Owner).HandleAllocated then
      OwnerH := PtrUInt(TCustomForm(aForm.Owner).Handle);
    if aForm.HandleAllocated then
      ChildH := PtrUInt(aForm.Handle)
    else
      ChildH := 0;
    RaiseModalOverlayOverOwner(OwnerH, ChildH, aForm.Caption);
  end
  else
  begin
    {$IFDEF WINDOWS}
    if aForm.HandleAllocated then WinSetForegroundWindow(aForm.Handle);
    {$ENDIF}
  end;
  if aForm.CanFocus then aForm.SetFocus;
end;

type
  // Post-map Z-order guard: re-asserts overlay stacking right after ShowModal maps the window
  // and any triggering click-to-raise on MainForm settles, then disables itself automatically.
  TModalRaiseGuard = class(TObject)
  private
    FOwnerForm: TForm;
    FChildForm: TForm;
    FTimer: TTimer;
    FRemaining: Integer;
    procedure OnGuardTimer(Sender: TObject);
  public
    constructor Create(aChildForm, aOwnerForm: TForm);
    destructor Destroy; override;
  end;

constructor TModalRaiseGuard.Create(aChildForm, aOwnerForm: TForm);
begin
  inherited Create;
  FChildForm := aChildForm;
  FOwnerForm := aOwnerForm;
  FRemaining := 4;
  FTimer := TTimer.Create(nil);
  FTimer.Interval := 45;
  FTimer.OnTimer := @OnGuardTimer;
  FTimer.Enabled := True;
end;

destructor TModalRaiseGuard.Destroy;
begin
  if Assigned(FTimer) then
  begin
    FTimer.Enabled := False;
    FreeAndNil(FTimer);
  end;
  inherited Destroy;
end;

procedure TModalRaiseGuard.OnGuardTimer(Sender: TObject);
begin
  if (not Assigned(FChildForm)) or (not FChildForm.Visible) or (FRemaining <= 0) then
  begin
    if Assigned(FTimer) then FTimer.Enabled := False;
    Exit;
  end;
  // Stop immediately if a nested child dialog opened above FChildForm
  if (Screen.ActiveForm <> nil) and
     (Screen.ActiveForm <> FChildForm) and
     (Screen.ActiveForm <> FOwnerForm) then
  begin
    if Assigned(FTimer) then FTimer.Enabled := False;
    Exit;
  end;
  ActivateModalOverlayForm(FChildForm);
  Dec(FRemaining);
  if FRemaining <= 0 then
    if Assigned(FTimer) then FTimer.Enabled := False;
end;

type
  // Post-close repaint guard owned by OwnerForm: re-aligns and repaints the fullscreen
  // surface after X11/Wayland (Qt5/GTK2) finishes the async wsNormal -> wsFullScreen transition.
  TOwnerRepaintGuard = class(TComponent)
  private
    FOwnerForm: TForm;
    FTimer: TTimer;
    FRemaining: Integer;
    procedure OnRepaintTick(Sender: TObject);
  public
    constructor CreateForOwner(aOwnerForm: TForm); reintroduce;
    procedure Arm;
  end;

constructor TOwnerRepaintGuard.CreateForOwner(aOwnerForm: TForm);
begin
  inherited Create(aOwnerForm);
  Name := 'TeleBentoOwnerRepaintGuard';
  FOwnerForm := aOwnerForm;
  FRemaining := 0;
  FTimer := TTimer.Create(Self);
  FTimer.Enabled := False;
  FTimer.Interval := 75;
  FTimer.OnTimer := @OnRepaintTick;
end;

procedure TOwnerRepaintGuard.Arm;
begin
  FRemaining := 5;
  if Assigned(FTimer) then
  begin
    FTimer.Enabled := False;
    FTimer.Enabled := True;
  end;
end;

procedure TOwnerRepaintGuard.OnRepaintTick(Sender: TObject);
var
  I: Integer;
begin
  if (not Assigned(FOwnerForm)) or (not FOwnerForm.Visible) or (FRemaining <= 0) then
  begin
    if Assigned(FTimer) then FTimer.Enabled := False;
    Exit;
  end;
  FOwnerForm.Realign;
  FOwnerForm.Invalidate;
  for I := 0 to FOwnerForm.ControlCount - 1 do
    FOwnerForm.Controls[I].Invalidate;
  FOwnerForm.Repaint;
  Dec(FRemaining);
  if FRemaining <= 0 then
    if Assigned(FTimer) then FTimer.Enabled := False;
end;

procedure ForceRepaintOwnerForm(aOwnerForm: TForm);
var
  I: Integer;
  GuardComp: TComponent;
  Guard: TOwnerRepaintGuard;
begin
  if not Assigned(aOwnerForm) then Exit;
  aOwnerForm.Realign;
  aOwnerForm.Invalidate;
  for I := 0 to aOwnerForm.ControlCount - 1 do
    aOwnerForm.Controls[I].Invalidate;
  aOwnerForm.Repaint;
  GuardComp := aOwnerForm.FindComponent('TeleBentoOwnerRepaintGuard');
  if GuardComp is TOwnerRepaintGuard then
    Guard := TOwnerRepaintGuard(GuardComp)
  else
    Guard := TOwnerRepaintGuard.CreateForOwner(aOwnerForm);
  Guard.Arm;
end;

type
  // Routes keyboard, wheel, and resize events from the fullscreen MainForm directly
  // to an embedded in-window modal child form (just like the in-window Power Menu).
  TEmbeddedModalBridge = class(TObject)
  private
    FRootHost: TForm;
    FChild: TForm;
    FPrevBridge: TEmbeddedModalBridge;
    FPrevHostResize: TNotifyEvent;
    FChildKeyDown: TKeyEvent;
    FChildUtf8Key: TUTF8KeyPressEvent;
    FChildMouseWheel: TMouseWheelEvent;
    FPrevChildOnShow: TNotifyEvent;
    FOnShowFired: Boolean;
    FDockRight: Boolean;
    FInKeyDispatch: Boolean;
    FInUtf8Dispatch: Boolean;
    procedure DispatchKeyDown(var Key: Word; Shift: TShiftState);
    procedure DispatchUtf8Key(var UTF8Key: TUTF8Char);
  public
    constructor Create(
      aRootHost, aChild: TForm;
      aPrevHostResize: TNotifyEvent;
      aChildKeyDown: TKeyEvent;
      aChildUtf8Key: TUTF8KeyPressEvent;
      aChildMouseWheel: TMouseWheelEvent;
      aDockRight: Boolean = False
    );
    procedure CenterChild;
    procedure HandleAppKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure HandleHostKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure HandleChildKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure HandleHostUtf8Key(Sender: TObject; var UTF8Key: TUTF8Char);
    procedure HandleChildUtf8Key(Sender: TObject; var UTF8Key: TUTF8Char);
    procedure HandleHostMouseWheel(Sender: TObject; Shift: TShiftState; WheelDelta: Integer; MousePos: TPoint; var Handled: Boolean);
    procedure HandleHostResize(Sender: TObject);
    procedure HandleChildShow(Sender: TObject);
  end;

var
  GActiveEmbeddedBridge: TEmbeddedModalBridge = nil;
  GTopLevelModals: array of TForm;

procedure PushTopLevelModal(aForm: TForm);
var
  Len: Integer;
begin
  if not Assigned(aForm) then Exit;
  Len := Length(GTopLevelModals);
  SetLength(GTopLevelModals, Len + 1);
  GTopLevelModals[Len] := aForm;
end;

procedure PopTopLevelModal(aForm: TForm);
var
  I, J: Integer;
begin
  if not Assigned(aForm) then Exit;
  for I := High(GTopLevelModals) downto 0 do
  begin
    if GTopLevelModals[I] = aForm then
    begin
      for J := I to High(GTopLevelModals) - 1 do
        GTopLevelModals[J] := GTopLevelModals[J + 1];
      SetLength(GTopLevelModals, Length(GTopLevelModals) - 1);
      Exit;
    end;
  end;
end;

function GetActiveTopLevelModal: TForm;
var
  I: Integer;
  F: TCustomForm;
begin
  for I := High(GTopLevelModals) downto 0 do
  begin
    if Assigned(GTopLevelModals[I]) and
       (not (csDestroying in GTopLevelModals[I].ComponentState)) and
       GTopLevelModals[I].Visible then
      Exit(GTopLevelModals[I]);
  end;
  if (Screen.ActiveForm <> nil) and (Screen.ActiveForm <> Application.MainForm) and
     (not (csDestroying in Screen.ActiveForm.ComponentState)) and
     Screen.ActiveForm.Visible and (Screen.ActiveForm is TForm) then
    Exit(TForm(Screen.ActiveForm));
  for I := Screen.CustomFormCount - 1 downto 0 do
  begin
    F := Screen.CustomForms[I];
    if (F <> nil) and (F <> Application.MainForm) and (F is TForm) and
       (not (csDestroying in F.ComponentState)) and
       F.Visible and (fsModal in F.FormState) then
      Exit(TForm(F));
  end;
  Result := nil;
end;

function IsAnyModalActive: Boolean;
begin
  Result := IsEmbeddedModalActive or (GetActiveTopLevelModal <> nil);
end;

function DispatchKeyToActiveModal(aKey: Word; aShift: TShiftState = []): Boolean;
var
  K: Word;
  Target: TForm;
begin
  Result := False;
  if aKey = 0 then Exit;
  K := aKey;
  if Assigned(GActiveEmbeddedBridge) then
  begin
    GActiveEmbeddedBridge.DispatchKeyDown(K, aShift);
    Exit(True);
  end;
  Target := GetActiveTopLevelModal;
  if Assigned(Target) then
  begin
    if Assigned(Target.OnKeyDown) then
      Target.OnKeyDown(Target, K, aShift);
    Exit(True);
  end;
end;

var
  GActiveLayerShellForm: TForm = nil;

function IsFormUsingLayerShell(aForm: TForm): Boolean;
begin
  Result := Assigned(aForm) and (aForm = GActiveLayerShellForm);
end;

function ShowExternalOverlayModal(
  aForm: TForm;
  aAnchor: TWaylandLayerAnchor;
  aDesiredW: Integer = 0;
  aDesiredH: Integer = 0;
  aTargetMonitorIndex: Integer = -1
): TModalResult;
var
  UsedLayerShell: Boolean;
  PrevLayerForm: TForm;
begin
  Result := mrCancel;
  if not Assigned(aForm) then Exit;
  UsedLayerShell := ApplyWaylandLayerShellOverlay(aForm, aAnchor, aDesiredW, aDesiredH, aTargetMonitorIndex);
  PushTopLevelModal(aForm);
  PrevLayerForm := GActiveLayerShellForm;
  try
    if UsedLayerShell then
    begin
      // IMPORTANT: Never call LCL ShowModal on a LayerShellQt6 window!
      // LCL-Qt6 TQtWSCustomForm.ShowHide runs QWidget_setParent(..., ActiveWin) when fsModal is set,
      // which destroys the QWindow, drops LayerShellQt, and reparents the overlay onto MainForm!
      GActiveLayerShellForm := aForm;
      aForm.ModalResult := mrNone;
      aForm.Show;
      while (aForm.ModalResult = mrNone) and aForm.Visible and (not Application.Terminated) do
        Application.HandleMessage;
      Result := aForm.ModalResult;
      if aForm.Visible then aForm.Hide;
    end
    else
      Result := aForm.ShowModal;
  finally
    GActiveLayerShellForm := PrevLayerForm;
    PopTopLevelModal(aForm);
  end;
end;

procedure ForceCloseActiveModal;
var
  Target: TForm;
begin
  if Assigned(GActiveEmbeddedBridge) and Assigned(GActiveEmbeddedBridge.FChild) then
  begin
    DispatchKeyToActiveModal(VK_F9);
    if Assigned(GActiveEmbeddedBridge) and Assigned(GActiveEmbeddedBridge.FChild) then
    begin
      if GActiveEmbeddedBridge.FChild.ModalResult = mrNone then
        GActiveEmbeddedBridge.FChild.ModalResult := mrCancel;
      GActiveEmbeddedBridge.FChild.Hide;
    end;
    Exit;
  end;
  Target := GetActiveTopLevelModal;
  if Assigned(Target) then
  begin
    DispatchKeyToActiveModal(VK_F9);
    if not (csDestroying in Target.ComponentState) then
    begin
      if Target.ModalResult = mrNone then
        Target.ModalResult := mrCancel;
      if Target.Visible then
        Target.Hide;
    end;
  end;
end;

function DispatchUtf8TextToActiveModal(const aText: string; aSendEnter: Boolean): Boolean;
var
  I, CharLen: Integer;
  B: Byte;
  UCh: TUTF8Char;
  K: Word;
  Target: TForm;
begin
  Result := False;
  if Assigned(GActiveEmbeddedBridge) and Assigned(GActiveEmbeddedBridge.FChildUtf8Key) then
  begin
    I := 1;
    while I <= Length(aText) do
    begin
      B := Byte(aText[I]);
      if (B and $80) = 0 then CharLen := 1
      else if (B and $E0) = $C0 then CharLen := 2
      else if (B and $F0) = $E0 then CharLen := 3
      else if (B and $F8) = $F0 then CharLen := 4
      else CharLen := 1;
      if I + CharLen - 1 > Length(aText) then CharLen := Length(aText) - I + 1;
      UCh := Copy(aText, I, CharLen);
      GActiveEmbeddedBridge.DispatchUtf8Key(UCh);
      Inc(I, CharLen);
    end;
    if aSendEnter then
    begin
      K := VK_RETURN;
      GActiveEmbeddedBridge.DispatchKeyDown(K, []);
    end;
    Exit(True);
  end;
  Target := GetActiveTopLevelModal;
  if Assigned(Target) and Assigned(Target.OnUTF8KeyPress) then
  begin
    I := 1;
    while I <= Length(aText) do
    begin
      B := Byte(aText[I]);
      if (B and $80) = 0 then CharLen := 1
      else if (B and $E0) = $C0 then CharLen := 2
      else if (B and $F0) = $E0 then CharLen := 3
      else if (B and $F8) = $F0 then CharLen := 4
      else CharLen := 1;
      if I + CharLen - 1 > Length(aText) then CharLen := Length(aText) - I + 1;
      UCh := Copy(aText, I, CharLen);
      Target.OnUTF8KeyPress(Target, UCh);
      Inc(I, CharLen);
    end;
    if aSendEnter and Assigned(Target.OnKeyDown) then
    begin
      K := VK_RETURN;
      Target.OnKeyDown(Target, K, []);
    end;
    Exit(True);
  end;
end;

constructor TEmbeddedModalBridge.Create(
  aRootHost, aChild: TForm;
  aPrevHostResize: TNotifyEvent;
  aChildKeyDown: TKeyEvent;
  aChildUtf8Key: TUTF8KeyPressEvent;
  aChildMouseWheel: TMouseWheelEvent;
  aDockRight: Boolean = False
);
begin
  inherited Create;
  FRootHost := aRootHost;
  FChild := aChild;
  FPrevBridge := nil;
  FPrevHostResize := aPrevHostResize;
  FChildKeyDown := aChildKeyDown;
  FChildUtf8Key := aChildUtf8Key;
  FChildMouseWheel := aChildMouseWheel;
  FDockRight := aDockRight;
  FInKeyDispatch := False;
  FInUtf8Dispatch := False;
end;

procedure TEmbeddedModalBridge.CenterChild;
var
  HostW, HostH, ChildW, ChildH, ChildL, ChildT: Integer;
begin
  if (not Assigned(FRootHost)) or (not Assigned(FChild)) then Exit;
  HostW := FRootHost.ClientWidth;
  HostH := FRootHost.ClientHeight;
  if (HostW <= 0) or (HostH <= 0) then Exit;
  ChildW := FChild.Width;
  ChildH := FChild.Height;
  if FDockRight then
  begin
    if ChildW > HostW - 24 then ChildW := HostW - 24;
    if ChildW < 320 then ChildW := 320;
    ChildH := HostH;
    ChildL := HostW - ChildW;
    if ChildL < 0 then ChildL := 0;
    ChildT := 0;
  end
  else
  begin
    if ChildW > HostW - 24 then ChildW := HostW - 24;
    if ChildH > HostH - 24 then ChildH := HostH - 24;
    if ChildW < 320 then ChildW := 320;
    if ChildH < 220 then ChildH := 220;
    ChildL := (HostW - ChildW) div 2;
    ChildT := (HostH - ChildH) div 2;
    if ChildL < 0 then ChildL := 0;
    if ChildT < 0 then ChildT := 0;
  end;
  FChild.SetBounds(ChildL, ChildT, ChildW, ChildH);
  FChild.BringToFront;
end;

procedure TEmbeddedModalBridge.DispatchKeyDown(var Key: Word; Shift: TShiftState);
begin
  if (Key = 0) or FInKeyDispatch or (not Assigned(FChild)) then Exit;
  FInKeyDispatch := True;
  try
    if Assigned(FChildKeyDown) then
      FChildKeyDown(FChild, Key, Shift);
    if not Assigned(FChildUtf8Key) then
      Key := 0;
  finally
    FInKeyDispatch := False;
  end;
end;

procedure TEmbeddedModalBridge.HandleAppKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
var
  SrcForm: TCustomForm;
begin
  if (GActiveEmbeddedBridge <> Self) or (Key = 0) then Exit;
  if Sender is TControl then
  begin
    SrcForm := GetParentForm(TControl(Sender));
    if (SrcForm <> nil) and (SrcForm <> FRootHost) and (SrcForm <> FChild) then
      Exit;
  end;
  DispatchKeyDown(Key, Shift);
end;

procedure TEmbeddedModalBridge.HandleHostKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if GActiveEmbeddedBridge = Self then
  begin
    if not Assigned(FChildUtf8Key) then Key := 0;
    Exit;
  end;
  DispatchKeyDown(Key, Shift);
end;

procedure TEmbeddedModalBridge.HandleChildKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if GActiveEmbeddedBridge = Self then
  begin
    if not Assigned(FChildUtf8Key) then Key := 0;
    Exit;
  end;
  DispatchKeyDown(Key, Shift);
end;

procedure TEmbeddedModalBridge.DispatchUtf8Key(var UTF8Key: TUTF8Char);
begin
  if (UTF8Key = '') or FInUtf8Dispatch or (not Assigned(FChild)) then Exit;
  FInUtf8Dispatch := True;
  try
    if Assigned(FChildUtf8Key) then
      FChildUtf8Key(FChild, UTF8Key);
    UTF8Key := '';
  finally
    FInUtf8Dispatch := False;
  end;
end;

procedure TEmbeddedModalBridge.HandleHostUtf8Key(Sender: TObject; var UTF8Key: TUTF8Char);
begin
  DispatchUtf8Key(UTF8Key);
end;

procedure TEmbeddedModalBridge.HandleChildUtf8Key(Sender: TObject; var UTF8Key: TUTF8Char);
begin
  DispatchUtf8Key(UTF8Key);
end;

procedure TEmbeddedModalBridge.HandleHostMouseWheel(Sender: TObject; Shift: TShiftState; WheelDelta: Integer; MousePos: TPoint; var Handled: Boolean);
var
  LocalPos: TPoint;
begin
  if Assigned(FChild) and Assigned(FChildMouseWheel) then
  begin
    LocalPos := Point(MousePos.X - FChild.Left, MousePos.Y - FChild.Top);
    FChildMouseWheel(FChild, Shift, WheelDelta, LocalPos, Handled);
  end;
  Handled := True;
end;

procedure TEmbeddedModalBridge.HandleHostResize(Sender: TObject);
begin
  if Assigned(FPrevHostResize) then
    FPrevHostResize(Sender);
  CenterChild;
end;

procedure TEmbeddedModalBridge.HandleChildShow(Sender: TObject);
begin
  if FOnShowFired then Exit;
  FOnShowFired := True;
  if Assigned(FPrevChildOnShow) then
    FPrevChildOnShow(Sender);
end;

// Renders 10-foot modal dialogs directly INSIDE TeleBento's main window (like the Power Menu),
// keeping fullscreen intact with zero OS window Z-order inversion or Linux gray-screen glitches.
// Falls back to top-level ShowModal only if no visible host form exists (e.g. external overlays).
function ShowModalOverOwner(aOwner: TComponent; aChild: TForm; aDockRight: Boolean = False): TModalResult;
var
  OwnerForm, RootHost: TForm;
  PrevHostKeyDown, PrevChildKeyDown: TKeyEvent;
  PrevHostUtf8Key, PrevChildUtf8Key: TUTF8KeyPressEvent;
  PrevHostMouseWheel: TMouseWheelEvent;
  PrevHostResize, PrevChildOnShow: TNotifyEvent;
  PrevHostKeyPreview: Boolean;
  DisabledCtrls: array of TControl;
  I, DisCnt: Integer;
  Bridge: TEmbeddedModalBridge;
  Guard: TModalRaiseGuard;
begin
  Result := mrCancel;
  if not Assigned(aChild) then Exit;

  OwnerForm := nil;
  RootHost := nil;
  if aOwner is TForm then
  begin
    OwnerForm := TForm(aOwner);
    RootHost := OwnerForm;
    while Assigned(RootHost.Parent) and (RootHost.Parent is TForm) do
      RootHost := TForm(RootHost.Parent);
  end;

  // Embedded in-window modal path (keeps MainForm in wsFullScreen with zero OS WM flicker)
  if Assigned(RootHost) and RootHost.Visible and (RootHost.WindowState <> wsMinimized) and
     (RootHost.ClientWidth >= 320) and (RootHost.ClientHeight >= 220) then
  begin
    PrevHostKeyDown := RootHost.OnKeyDown;
    PrevHostUtf8Key := RootHost.OnUTF8KeyPress;
    PrevHostKeyPreview := RootHost.KeyPreview;
    PrevHostMouseWheel := RootHost.OnMouseWheel;
    PrevHostResize := RootHost.OnResize;
    PrevChildKeyDown := aChild.OnKeyDown;
    PrevChildUtf8Key := aChild.OnUTF8KeyPress;
    PrevChildOnShow := aChild.OnShow;

    // Disable background controls on RootHost (TPaintBox still paints the dimmed UI behind aChild)
    SetLength(DisabledCtrls, 0);
    DisCnt := 0;
    for I := 0 to RootHost.ControlCount - 1 do
    begin
      if (RootHost.Controls[I] <> aChild) and RootHost.Controls[I].Enabled then
      begin
        SetLength(DisabledCtrls, DisCnt + 1);
        DisabledCtrls[DisCnt] := RootHost.Controls[I];
        Inc(DisCnt);
        RootHost.Controls[I].Enabled := False;
      end;
    end;

    Bridge := TEmbeddedModalBridge.Create(
      RootHost, aChild, PrevHostResize, PrevChildKeyDown, PrevChildUtf8Key, aChild.OnMouseWheel, aDockRight
    );
    Bridge.FPrevBridge := GActiveEmbeddedBridge;
    GActiveEmbeddedBridge := Bridge;
    Application.AddOnKeyDownBeforeHandler(@Bridge.HandleAppKeyDown, True);
    Inc(GEmbeddedModalDepth);
    try
      RootHost.KeyPreview := True;
      RootHost.OnKeyDown := @Bridge.HandleHostKeyDown;
      RootHost.OnUTF8KeyPress := @Bridge.HandleHostUtf8Key;
      RootHost.OnMouseWheel := @Bridge.HandleHostMouseWheel;
      RootHost.OnResize := @Bridge.HandleHostResize;

      aChild.Visible := False;
      aChild.FormStyle := fsNormal;
      aChild.PopupMode := pmNone;
      aChild.PopupParent := nil;
      aChild.BorderStyle := bsNone;
      aChild.Position := poDesigned;
      aChild.ModalResult := mrNone;
      Bridge.FPrevChildOnShow := PrevChildOnShow;
      Bridge.FOnShowFired := False;
      aChild.OnKeyDown := @Bridge.HandleChildKeyDown;
      aChild.OnUTF8KeyPress := @Bridge.HandleChildUtf8Key;
      aChild.OnShow := @Bridge.HandleChildShow;

      aChild.Parent := RootHost;
      Bridge.CenterChild;
      aChild.Realign;
      aChild.Show;
      aChild.BringToFront;
      if (not Bridge.FOnShowFired) and Assigned(PrevChildOnShow) then
        Bridge.HandleChildShow(aChild);

      // Repaint RootHost so the dimmed backdrop scrim appears immediately behind aChild
      RootHost.Invalidate;
      for I := 0 to RootHost.ControlCount - 1 do
        RootHost.Controls[I].Invalidate;
      aChild.Invalidate;
      for I := 0 to aChild.ControlCount - 1 do
        aChild.Controls[I].Invalidate;

      if RootHost.CanFocus then RootHost.SetFocus;

      while (aChild.ModalResult = mrNone) and aChild.Visible and
            (not Application.Terminated) and RootHost.Visible do
      begin
        Application.HandleMessage;
      end;
      Result := aChild.ModalResult;
    finally
      Application.RemoveOnKeyDownBeforeHandler(@Bridge.HandleAppKeyDown);
      if GActiveEmbeddedBridge = Bridge then
        GActiveEmbeddedBridge := Bridge.FPrevBridge;
      if GEmbeddedModalDepth > 0 then
        Dec(GEmbeddedModalDepth);
      aChild.OnKeyDown := PrevChildKeyDown;
      aChild.OnUTF8KeyPress := PrevChildUtf8Key;
      aChild.OnShow := PrevChildOnShow;
      aChild.Visible := False;
      aChild.Parent := nil;

      RootHost.OnKeyDown := PrevHostKeyDown;
      RootHost.OnUTF8KeyPress := PrevHostUtf8Key;
      RootHost.KeyPreview := PrevHostKeyPreview;
      RootHost.OnMouseWheel := PrevHostMouseWheel;
      RootHost.OnResize := PrevHostResize;

      for I := 0 to High(DisabledCtrls) do
        if Assigned(DisabledCtrls[I]) then
          DisabledCtrls[I].Enabled := True;

      Bridge.Free;

      if Assigned(OwnerForm) and (OwnerForm <> RootHost) and Assigned(OwnerForm.Parent) then
      begin
        OwnerForm.BringToFront;
        OwnerForm.Invalidate;
        for I := 0 to OwnerForm.ControlCount - 1 do
          OwnerForm.Controls[I].Invalidate;
      end
      else
      begin
        ForceRepaintOwnerForm(RootHost);
        if RootHost.CanFocus then RootHost.SetFocus;
      end;
    end;
    Exit;
  end;

  // Fallback top-level ShowModal path (when host form is hidden/minimized or absent)
  Guard := TModalRaiseGuard.Create(aChild, OwnerForm);
  PushTopLevelModal(aChild);
  try
    Result := aChild.ShowModal;
  finally
    PopTopLevelModal(aChild);
    Guard.Free;
    if Assigned(OwnerForm) and OwnerForm.Visible then
      ActivateModalOverlayForm(OwnerForm);
  end;
end;

const
  KB_ROWS = 5;
  KB_COLS = 11;
  KB_LOWER: array[0..KB_ROWS-1, 0..KB_COLS-1] of string = (
    ('1','2','3','4','5','6','7','8','9','0','DEL'),
    ('q','w','e','r','t','y','u','i','o','p','/'),
    ('a','s','d','f','g','h','j','k','l','.','-'),
    ('SHIFT','z','x','c','v','b','n','m','_',':','@'),
    ('!@#','.com','.org','SPACE','CLEAR','CANCEL','OK','','','','')
  );
  KB_UPPER: array[0..KB_ROWS-1, 0..KB_COLS-1] of string = (
    ('1','2','3','4','5','6','7','8','9','0','DEL'),
    ('Q','W','E','R','T','Y','U','I','O','P','/'),
    ('A','S','D','F','G','H','J','K','L','.','-'),
    ('SHIFT','Z','X','C','V','B','N','M','_',':','@'),
    ('!@#','.com','.org','SPACE','CLEAR','CANCEL','OK','','','','')
  );
  KB_SYMBOLS: array[0..KB_ROWS-1, 0..KB_COLS-1] of string = (
    ('!','@','#','$','%','^','&','*','(',')','DEL'),
    ('+','=','-','_','~','\','|','[',']','{','}'),
    (';',':','''''','"','<','>','?',',','.','/','§'),
    ('ABC','€','£','°','1','2','3','4','5','6','0'),
    ('ABC','.com','.org','SPACE','CLEAR','CANCEL','OK','','','','')
  );

type
  TVirtualKeyboardForm = class(TForm)
  private
    FPaintBox: TPaintBox;
    FInput: TInputManager;
    FFocusTimer: TTimer;
    FFocusAttempts: Integer;
    FTitle: string;
    FText: string;
    FShifted: Boolean;
    FSymbolsMode: Boolean;
    FMasked: Boolean;
    FExternalMode: Boolean;
    FSendEnterAfter: Boolean;
    FPhysicalTypingMode: Boolean;
    FRow, FCol: Integer;
    function GetRawKey(R, C: Integer): string;
    function GetKeyLabel(R, C: Integer): string;
    procedure DeleteLastChar;
    procedure EnterPhysicalTypingMode;
    procedure ExitPhysicalTypingMode;
    procedure ActivateCurrentKey;
    function MaxColForRow(R: Integer): Integer;
    procedure OnShowKB(Sender: TObject);
    procedure OnFocusTimerKB(Sender: TObject);
    procedure OnPaintKB(Sender: TObject);
    procedure OnMouseKB(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure OnKeyDownKB(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure OnUTF8KeyKB(Sender: TObject; var UTF8Key: TUTF8Char);
    procedure OnNavKB(Sender: TObject; aAction: TNavAction);
  public
    constructor CreateKB(AOwner: TComponent; const ATitle, AInit: string; AExternalMode: Boolean = False);
    destructor Destroy; override;
    property ResultText: string read FText;
    property SendEnterAfter: Boolean read FSendEnterAfter;
  end;

  // 10-foot gamepad/remote/keyboard/mouse confirmation & message overlay.
  // Replaces desktop MessageDlg so dialogs never fall behind fullscreen TeleBento on Linux or Windows.
  TMessage10FootForm = class(TForm)
  private
    FPaintBox: TPaintBox;
    FInput: TInputManager;
    FTitle: string;
    FMessage: string;
    FDlgType: TMsgDlgType;
    FIsConfirm: Boolean;
    FBtnIdx: Integer; // 0: Yes/OK, 1: No
    FBtnRects: array[0..1] of TRect;
    function BuildWrappedLines(C: TCanvas; MaxW: Integer): TStringList;
    procedure OnShowMsg(Sender: TObject);
    procedure HandleNavMsg(Sender: TObject; aAction: TNavAction);
    procedure OnPaintMsg(Sender: TObject);
    procedure OnMouseMsg(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure OnKeyDownMsg(Sender: TObject; var Key: Word; Shift: TShiftState);
  public
    constructor CreateMsg(AOwner: TComponent; const ATitle, AMessage: string;
      ADlgType: TMsgDlgType; AIsConfirm: Boolean);
    destructor Destroy; override;
  end;

{ TMessage10FootForm }

constructor TMessage10FootForm.CreateMsg(AOwner: TComponent; const ATitle, AMessage: string;
  ADlgType: TMsgDlgType; AIsConfirm: Boolean);
begin
  inherited CreateNew(AOwner);
  FTitle := ATitle;
  FMessage := AMessage;
  FDlgType := ADlgType;
  FIsConfirm := AIsConfirm;
  FBtnIdx := 0;
  FBtnRects[0] := Rect(0, 0, 0, 0);
  FBtnRects[1] := Rect(0, 0, 0, 0);

  ConfigureModalOverlayForm(Self, AOwner);
  Caption := ATitle;
  Width := 780;
  Height := 380;
  Color := $121216;
  KeyPreview := True;
  DoubleBuffered := True;

  FPaintBox := TPaintBox.Create(Self);
  FPaintBox.Parent := Self;
  FPaintBox.Align := alClient;
  FPaintBox.OnPaint := @OnPaintMsg;
  FPaintBox.OnMouseDown := @OnMouseMsg;

  OnShow := @OnShowMsg;
  OnKeyDown := @OnKeyDownMsg;

  FInput := TInputManager.Create(Self);
  FInput.OnNavAction := @HandleNavMsg;
  FInput.PausePolling(True);
end;

destructor TMessage10FootForm.Destroy;
begin
  FInput.Free;
  inherited Destroy;
end;

procedure TMessage10FootForm.OnShowMsg(Sender: TObject);
begin
  ActivateModalOverlayForm(Self);
  FInput.PausePolling(False);
end;

function TMessage10FootForm.BuildWrappedLines(C: TCanvas; MaxW: Integer): TStringList;
var
  RawSL: TStringList;
  I, P, K: Integer;
  Para, WordTok, CurLine, Cand, Chunk: string;
begin
  Result := TStringList.Create;
  RawSL := TStringList.Create;
  try
    RawSL.Text := StringReplace(FMessage, #13#10, #10, [rfReplaceAll]);
    for I := 0 to RawSL.Count - 1 do
    begin
      Para := RawSL[I];
      if Trim(Para) = '' then
      begin
        Result.Add('');
        Continue;
      end;
      CurLine := '';
      while Para <> '' do
      begin
        P := Pos(' ', Para);
        if P > 0 then
        begin
          WordTok := Copy(Para, 1, P - 1);
          Delete(Para, 1, P);
        end
        else
        begin
          WordTok := Para;
          Para := '';
        end;
        if CurLine = '' then Cand := WordTok
        else Cand := CurLine + ' ' + WordTok;
        if C.TextWidth(Cand) <= MaxW then
          CurLine := Cand
        else
        begin
          if CurLine <> '' then
          begin
            Result.Add(CurLine);
            CurLine := '';
          end;
          if C.TextWidth(WordTok) <= MaxW then
            CurLine := WordTok
          else
          begin
            // Character-wrap very long tokens (such as full filesystem backup paths)
            Chunk := '';
            for K := 1 to Length(WordTok) do
            begin
              if (Chunk <> '') and (C.TextWidth(Chunk + WordTok[K]) > MaxW) then
              begin
                Result.Add(Chunk);
                Chunk := WordTok[K];
              end
              else
                Chunk := Chunk + WordTok[K];
            end;
            CurLine := Chunk;
          end;
        end;
      end;
      if CurLine <> '' then
        Result.Add(CurLine);
    end;
  finally
    RawSL.Free;
  end;
end;

procedure TMessage10FootForm.HandleNavMsg(Sender: TObject; aAction: TNavAction);
begin
  case aAction of
    naLeft, naRight, naUp, naDown:
      if FIsConfirm then
      begin
        FBtnIdx := 1 - FBtnIdx;
        FPaintBox.Invalidate;
      end;
    naConfirm:
      if (not FIsConfirm) or (FBtnIdx = 0) then
        ModalResult := mrYes
      else
        ModalResult := mrNo;
    naBack:
      if FIsConfirm then ModalResult := mrNo
      else ModalResult := mrOk;
  end;
end;

procedure TMessage10FootForm.OnKeyDownMsg(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if (Key = VK_TAB) and FIsConfirm then
  begin
    Key := 0;
    FBtnIdx := 1 - FBtnIdx;
    FPaintBox.Invalidate;
    Exit;
  end;
  FInput.HandleFormKeyDown(Key, Shift);
end;

procedure TMessage10FootForm.OnMouseMsg(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
begin
  if Button <> mbLeft then Exit;
  if PtInRect(FBtnRects[0], Point(X, Y)) then
  begin
    if FIsConfirm then ModalResult := mrYes else ModalResult := mrOk;
    Exit;
  end;
  if FIsConfirm and PtInRect(FBtnRects[1], Point(X, Y)) then
  begin
    ModalResult := mrNo;
    Exit;
  end;
end;

procedure TMessage10FootForm.OnPaintMsg(Sender: TObject);
var
  C: TCanvas;
  AccentCol, BadgeCol: TColor;
  BadgeGlyph, Lbl0, Lbl1: string;
  Lines: TStringList;
  I, LineH, TextY, MaxLines, BtnY, BtnW, BtnGap, StartX: Integer;
begin
  C := FPaintBox.Canvas;
  AccentCol := RGBToColor(56, 189, 248);
  case FDlgType of
    mtError:
      begin
        BadgeCol := RGBToColor(239, 68, 68);
        BadgeGlyph := '!';
      end;
    mtWarning:
      begin
        BadgeCol := RGBToColor(245, 158, 11);
        BadgeGlyph := '!';
      end;
    mtConfirmation:
      begin
        BadgeCol := RGBToColor(251, 191, 36);
        BadgeGlyph := '?';
      end;
    else
      begin
        BadgeCol := RGBToColor(34, 197, 94);
        BadgeGlyph := 'i';
      end;
  end;

  C.Brush.Style := bsSolid;
  C.Brush.Color := $14141A;
  C.FillRect(0, 0, Width, Height);
  C.Pen.Color := BadgeCol;
  C.Pen.Width := 2;
  C.RoundRect(2, 2, Width - 2, Height - 2, 20, 20);
  C.Pen.Width := 1;

  // Header badge + title
  C.Brush.Style := bsSolid;
  C.Brush.Color := BadgeCol;
  C.Pen.Color := BadgeCol;
  C.Ellipse(32, 26, 68, 62);
  C.Brush.Style := bsClear;
  C.Font.Name := 'Outfit';
  C.Font.Size := 16;
  C.Font.Style := [fsBold];
  C.Font.Color := clBlack;
  C.TextOut(32 + (36 - C.TextWidth(BadgeGlyph)) div 2, 26 + (36 - C.TextHeight(BadgeGlyph)) div 2, BadgeGlyph);

  C.Font.Size := 18;
  C.Font.Style := [fsBold];
  C.Font.Color := clWhite;
  C.TextOut(84, 30, FTitle);

  // Wrapped body text
  C.Font.Size := 13;
  C.Font.Style := [];
  C.Font.Color := $E4E4E7;
  LineH := 26;
  TextY := 88;
  MaxLines := (Height - 180) div LineH;
  if MaxLines < 1 then MaxLines := 1;

  Lines := BuildWrappedLines(C, Width - 72);
  try
    for I := 0 to Lines.Count - 1 do
    begin
      if I >= MaxLines then Break;
      C.TextOut(36, TextY + I * LineH, Lines[I]);
    end;
  finally
    Lines.Free;
  end;

  // Action buttons
  BtnY := Height - 76;
  BtnW := 180;
  BtnGap := 20;
  C.Font.Size := 14;
  C.Font.Style := [fsBold];

  if FIsConfirm then
  begin
    StartX := (Width - (BtnW * 2 + BtnGap)) div 2;
    FBtnRects[0] := Rect(StartX, BtnY, StartX + BtnW, BtnY + 48);
    FBtnRects[1] := Rect(StartX + BtnW + BtnGap, BtnY, StartX + BtnW * 2 + BtnGap, BtnY + 48);
    Lbl0 := I18n.T('settings.btnYes');
    Lbl1 := I18n.T('settings.btnNo');

    // Yes button
    C.Brush.Style := bsSolid;
    if FBtnIdx = 0 then
    begin
      C.Brush.Color := AccentCol;
      C.Pen.Color := clWhite;
      C.Pen.Width := 2;
      C.Font.Color := clBlack;
    end
    else
    begin
      C.Brush.Color := $27272A;
      C.Pen.Color := $52525B;
      C.Pen.Width := 1;
      C.Font.Color := clWhite;
    end;
    C.RoundRect(FBtnRects[0], 12, 12);
    C.Brush.Style := bsClear;
    C.TextOut(FBtnRects[0].Left + (BtnW - C.TextWidth(Lbl0)) div 2, BtnY + 12, Lbl0);

    // No button
    C.Brush.Style := bsSolid;
    if FBtnIdx = 1 then
    begin
      C.Brush.Color := AccentCol;
      C.Pen.Color := clWhite;
      C.Pen.Width := 2;
      C.Font.Color := clBlack;
    end
    else
    begin
      C.Brush.Color := $27272A;
      C.Pen.Color := $52525B;
      C.Pen.Width := 1;
      C.Font.Color := clWhite;
    end;
    C.RoundRect(FBtnRects[1], 12, 12);
    C.Brush.Style := bsClear;
    C.TextOut(FBtnRects[1].Left + (BtnW - C.TextWidth(Lbl1)) div 2, BtnY + 12, Lbl1);
  end
  else
  begin
    StartX := (Width - BtnW) div 2;
    FBtnRects[0] := Rect(StartX, BtnY, StartX + BtnW, BtnY + 48);
    FBtnRects[1] := Rect(0, 0, 0, 0);
    Lbl0 := I18n.T('settings.btnOk');
    C.Brush.Style := bsSolid;
    C.Brush.Color := AccentCol;
    C.Pen.Color := clWhite;
    C.Pen.Width := 2;
    C.RoundRect(FBtnRects[0], 12, 12);
    C.Brush.Style := bsClear;
    C.Font.Color := clBlack;
    C.TextOut(FBtnRects[0].Left + (BtnW - C.TextWidth(Lbl0)) div 2, BtnY + 12, Lbl0);
  end;
  C.Pen.Width := 1;
end;

function ShowMessage10FootDialog(
  AOwner: TComponent;
  const ATitle, AMessage: string;
  ADlgType: TMsgDlgType = mtInformation;
  AIsConfirm: Boolean = False
): Boolean;
var
  F: TMessage10FootForm;
  MR: TModalResult;
begin
  F := TMessage10FootForm.CreateMsg(AOwner, ATitle, AMessage, ADlgType, AIsConfirm);
  try
    MR := ShowModalOverOwner(AOwner, F);
    if AIsConfirm then
      Result := (MR = mrYes)
    else
      Result := True;
  finally
    F.Free;
  end;
end;

{ TVirtualKeyboardForm }

constructor TVirtualKeyboardForm.CreateKB(AOwner: TComponent; const ATitle, AInit: string; AExternalMode: Boolean = False);
begin
  inherited CreateNew(AOwner);
  FTitle := ATitle;
  FText := AInit;
  FShifted := False;
  FSymbolsMode := False;
  FMasked := False;
  FExternalMode := AExternalMode;
  FSendEnterAfter := False;
  FPhysicalTypingMode := False;
  FRow := 1;
  FCol := 0;

  if FExternalMode then
  begin
    BorderStyle := bsNone;
    if not Application.Icon.Empty then Icon.Assign(Application.Icon);
    Caption := 'TeleBento-OSK';
    FormStyle := fsStayOnTop;
    PopupMode := pmExplicit;
    PopupParent := nil;
    Position := poScreenCenter;
  end
  else
  begin
    ConfigureModalOverlayForm(Self, AOwner);
    Caption := ATitle;
  end;
  Width := 1020;
  Height := 530;
  Color := $141418;
  KeyPreview := True;
  DoubleBuffered := True;

  FPaintBox := TPaintBox.Create(Self);
  FPaintBox.Parent := Self;
  FPaintBox.Align := alClient;
  FPaintBox.OnPaint := @OnPaintKB;
  FPaintBox.OnMouseDown := @OnMouseKB;

  FFocusAttempts := 0;
  FFocusTimer := TTimer.Create(Self);
  FFocusTimer.Enabled := False;
  FFocusTimer.Interval := 120;
  FFocusTimer.OnTimer := @OnFocusTimerKB;

  OnShow := @OnShowKB;
  OnKeyDown := @OnKeyDownKB;
  OnUTF8KeyPress := @OnUTF8KeyKB;

  FInput := TInputManager.Create(Self);
  FInput.OnNavAction := @OnNavKB;
  if FExternalMode then
    FInput.SetInternalPlayerActive(True);
  FInput.PausePolling(True);
end;

destructor TVirtualKeyboardForm.Destroy;
begin
  if Assigned(FFocusTimer) then FFocusTimer.Enabled := False;
  FInput.Free;
  inherited Destroy;
end;

procedure TVirtualKeyboardForm.OnShowKB(Sender: TObject);
begin
  if FExternalMode then
  begin
    if not IsFormUsingLayerShell(Self) then
    begin
      BringToFront;
      if HandleAllocated then
        ForceOverlayWindowToForeground(PtrUInt(Handle), True, Caption)
      else
        ForceOverlayWindowToForeground(0, True, Caption);
      FFocusAttempts := 5;
      FFocusTimer.Enabled := True;
    end;
    if CanFocus then SetFocus;
  end
  else
    ActivateModalOverlayForm(Self);
  FInput.PausePolling(False);
end;

procedure TVirtualKeyboardForm.OnFocusTimerKB(Sender: TObject);
var
  HasFocus: Boolean;
begin
  if (not FExternalMode) or (not Visible) or (FFocusAttempts <= 0) then
  begin
    FFocusTimer.Enabled := False;
    FFocusAttempts := 0;
    Exit;
  end;

  {$IFDEF WINDOWS}
  HasFocus := HandleAllocated and IsWindowHandleForeground(PtrUInt(Handle));
  {$ELSE}
  HasFocus := Active;
  {$ENDIF}

  if HasFocus then
  begin
    FFocusTimer.Enabled := False;
    FFocusAttempts := 0;
    if CanFocus then SetFocus;
    Exit;
  end;

  Dec(FFocusAttempts);
  if HandleAllocated then
    ForceOverlayWindowToForeground(PtrUInt(Handle), True, Caption)
  else
    ForceOverlayWindowToForeground(0, True, Caption);
  BringToFront;
  if CanFocus then SetFocus;
  FInput.PausePolling(False);

  if FFocusAttempts <= 0 then
    FFocusTimer.Enabled := False;
end;

function TVirtualKeyboardForm.MaxColForRow(R: Integer): Integer;
begin
  if R = 4 then Result := 6
  else Result := KB_COLS - 1;
end;

function TVirtualKeyboardForm.GetRawKey(R, C: Integer): string;
begin
  if FSymbolsMode then
    Result := KB_SYMBOLS[R, C]
  else if FShifted then
    Result := KB_UPPER[R, C]
  else
    Result := KB_LOWER[R, C];

  if FExternalMode and (R = 4) then
  begin
    case C of
      1: Result := 'MASK_TOGGLE';
      5: Result := 'SEND';
      6: Result := 'SEND_ENTER';
    end;
  end;
end;

function TVirtualKeyboardForm.GetKeyLabel(R, C: Integer): string;
var
  Raw: string;
begin
  Raw := GetRawKey(R, C);
  if Raw = 'DEL' then Result := I18n.T('keyboard.keyDel')
  else if Raw = 'SHIFT' then Result := I18n.T('keyboard.keyShift')
  else if Raw = 'SPACE' then Result := I18n.T('keyboard.keySpace')
  else if Raw = 'CLEAR' then Result := I18n.T('keyboard.keyClear')
  else if Raw = 'CANCEL' then Result := I18n.T('keyboard.keyCancel')
  else if Raw = 'OK' then Result := I18n.T('keyboard.keyOk')
  else if Raw = 'MASK_TOGGLE' then
  begin
    if FMasked then Result := I18n.T('keyboard.keyShow') else Result := '***';
  end
  else if Raw = 'SEND' then Result := I18n.T('keyboard.keySend')
  else if Raw = 'SEND_ENTER' then Result := I18n.T('keyboard.keySendEnter')
  else Result := Raw;
end;

procedure TVirtualKeyboardForm.DeleteLastChar;
var
  Idx: Integer;
begin
  if Length(FText) = 0 then Exit;
  Idx := Length(FText);
  // Step back over UTF-8 continuation bytes (10xxxxxx) so accented characters delete cleanly
  while (Idx > 1) and ((Byte(FText[Idx]) and $C0) = $80) do
    Dec(Idx);
  Delete(FText, Idx, Length(FText) - Idx + 1);
end;

procedure TVirtualKeyboardForm.EnterPhysicalTypingMode;
begin
  if FPhysicalTypingMode then Exit;
  FPhysicalTypingMode := True;
  Height := 210;
  if Assigned(Parent) then
    Top := (Parent.ClientHeight - Height) div 2
  else
    Top := (Screen.Height - Height) div 2;
  FPaintBox.Invalidate;
end;

procedure TVirtualKeyboardForm.ExitPhysicalTypingMode;
begin
  if not FPhysicalTypingMode then Exit;
  FPhysicalTypingMode := False;
  Height := 530;
  if Assigned(Parent) then
    Top := (Parent.ClientHeight - Height) div 2
  else
    Top := (Screen.Height - Height) div 2;
  FPaintBox.Invalidate;
end;

procedure TVirtualKeyboardForm.ActivateCurrentKey;
var
  RawKey: string;
begin
  RawKey := GetRawKey(FRow, FCol);

  if RawKey = 'DEL' then
    DeleteLastChar
  else if RawKey = 'SPACE' then FText := FText + ' '
  else if RawKey = 'CLEAR' then FText := ''
  else if RawKey = 'SHIFT' then FShifted := not FShifted
  else if (RawKey = '!@#') or (RawKey = 'ABC') then FSymbolsMode := not FSymbolsMode
  else if RawKey = 'MASK_TOGGLE' then FMasked := not FMasked
  else if RawKey = 'CANCEL' then ModalResult := mrCancel
  else if (RawKey = 'OK') or (RawKey = 'SEND') then
  begin
    FSendEnterAfter := False;
    ModalResult := mrOk;
  end
  else if RawKey = 'SEND_ENTER' then
  begin
    FSendEnterAfter := True;
    ModalResult := mrOk;
  end
  else FText := FText + RawKey;

  FPaintBox.Invalidate;
end;

procedure TVirtualKeyboardForm.OnNavKB(Sender: TObject; aAction: TNavAction);
begin
  if FPhysicalTypingMode then
  begin
    // Re-show the on-screen keyboard if the user switches back to a gamepad
    if FInput.ActiveMode = idmGamepad then
    begin
      ExitPhysicalTypingMode;
      Exit;
    end;
    if aAction = naBack then
      ModalResult := mrCancel
    else if aAction = naConfirm then
    begin
      FSendEnterAfter := FExternalMode;
      ModalResult := mrOk;
    end;
    Exit;
  end;

  case aAction of
    naUp:
      begin
        if FRow > 0 then Dec(FRow);
        if FCol > MaxColForRow(FRow) then FCol := MaxColForRow(FRow);
      end;
    naDown:
      begin
        if FRow < KB_ROWS - 1 then Inc(FRow);
        if FCol > MaxColForRow(FRow) then FCol := MaxColForRow(FRow);
      end;
    naLeft:
      if FCol > 0 then Dec(FCol);
    naRight:
      if FCol < MaxColForRow(FRow) then Inc(FCol);
    naConfirm:
      ActivateCurrentKey;
    naOptions:
      FShifted := not FShifted;
    naPrevTab, naNextTab:
      FSymbolsMode := not FSymbolsMode;
    naBack:
      if Length(FText) > 0 then DeleteLastChar
      else ModalResult := mrCancel;
    naSettings:
      begin
        FSendEnterAfter := False;
        ModalResult := mrOk;
      end;
  end;
  FPaintBox.Invalidate;
end;

procedure TVirtualKeyboardForm.OnKeyDownKB(Sender: TObject; var Key: Word; Shift: TShiftState);
var
  ClipText: string;
begin
  if Key = VK_BACK then
  begin
    DeleteLastChar;
    Key := 0;
    FPaintBox.Invalidate;
    Exit;
  end;
  if Key = VK_ESCAPE then
  begin
    Key := 0;
    ModalResult := mrCancel;
    Exit;
  end;
  if (Key = Ord('V')) and (ssCtrl in Shift) then
  begin
    try
      ClipText := StringReplace(StringReplace(Clipboard.AsText, #13, '', [rfReplaceAll]), #10, '', [rfReplaceAll]);
      if ClipText <> '' then
      begin
        FText := FText + ClipText;
        EnterPhysicalTypingMode;
        FPaintBox.Invalidate;
      end;
    except
    end;
    Key := 0;
    Exit;
  end;
  if FPhysicalTypingMode then
  begin
    if (Key = VK_RETURN) or (Key = VK_SELECT) or (Key = VK_MEDIA_PLAY_PAUSE) then
    begin
      FSendEnterAfter := FExternalMode;
      ModalResult := mrOk;
      Key := 0;
    end
    else if Key = VK_BROWSER_BACK then
    begin
      ModalResult := mrCancel;
      Key := 0;
    end
    else if Key in [VK_UP, VK_DOWN, VK_LEFT, VK_RIGHT] then
      Key := 0;
    Exit;
  end;
  // Arrow keys, Enter, and TV remote keys navigate the on-screen keyboard so remotes and D-pads keep working
  if Key in [VK_UP, VK_DOWN, VK_LEFT, VK_RIGHT, VK_RETURN, VK_SELECT, VK_MEDIA_PLAY_PAUSE, VK_BROWSER_BACK, VK_PRIOR, VK_NEXT] then
    FInput.HandleFormKeyDown(Key, Shift);
end;

procedure TVirtualKeyboardForm.OnUTF8KeyKB(Sender: TObject; var UTF8Key: TUTF8Char);
begin
  if (Length(UTF8Key) >= 1) and (Ord(UTF8Key[1]) >= 32) then
  begin
    FText := FText + UTF8Key;
    // Typing any printable non-space character (letters/digits/symbols) clearly indicates
    // a physical keyboard is in use: collapse the on-screen key grid automatically.
    if (not FPhysicalTypingMode) and (Ord(UTF8Key[1]) > 32) then
      EnterPhysicalTypingMode;
    FPaintBox.Invalidate;
  end;
end;

procedure TVirtualKeyboardForm.OnMouseKB(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
var
  R, C, ColsInRow, KeyW, KeyH, StartX, StartY: Integer;
  KeyRect, OkR, SendEnterR, CancelR, MaskR, ShowKbR: TRect;
begin
  if Button <> mbLeft then Exit;
  if FPhysicalTypingMode then
  begin
    ShowKbR := Rect(28, 144, 210, 188);
    if PtInRect(ShowKbR, Point(X, Y)) then
    begin
      ExitPhysicalTypingMode;
      Exit;
    end;
    if FExternalMode then
    begin
      MaskR := Rect(222, 144, 322, 188);
      CancelR := Rect(Width - 466, 144, Width - 332, 188);
      OkR := Rect(Width - 320, 144, Width - 186, 188);
      SendEnterR := Rect(Width - 174, 144, Width - 28, 188);
      if PtInRect(MaskR, Point(X, Y)) then
      begin
        FMasked := not FMasked;
        FPaintBox.Invalidate;
      end
      else if PtInRect(CancelR, Point(X, Y)) then
        ModalResult := mrCancel
      else if PtInRect(OkR, Point(X, Y)) then
      begin
        FSendEnterAfter := False;
        ModalResult := mrOk;
      end
      else if PtInRect(SendEnterR, Point(X, Y)) then
      begin
        FSendEnterAfter := True;
        ModalResult := mrOk;
      end;
    end
    else
    begin
      CancelR := Rect(Width - 316, 144, Width - 178, 188);
      OkR := Rect(Width - 166, 144, Width - 28, 188);
      if PtInRect(CancelR, Point(X, Y)) then
        ModalResult := mrCancel
      else if PtInRect(OkR, Point(X, Y)) then
      begin
        FSendEnterAfter := False;
        ModalResult := mrOk;
      end;
    end;
    Exit;
  end;

  StartX := 28;
  StartY := 145;
  KeyH := 56;
  for R := 0 to KB_ROWS - 1 do
  begin
    ColsInRow := MaxColForRow(R) + 1;
    KeyW := (Width - 56 - (ColsInRow - 1) * 8) div ColsInRow;
    for C := 0 to ColsInRow - 1 do
    begin
      KeyRect := Rect(
        StartX + C * (KeyW + 8),
        StartY + R * (KeyH + 10),
        StartX + C * (KeyW + 8) + KeyW,
        StartY + R * (KeyH + 10) + KeyH
      );
      if PtInRect(KeyRect, Point(X, Y)) then
      begin
        FRow := R;
        FCol := C;
        ActivateCurrentKey;
        Exit;
      end;
    end;
  end;
end;

procedure TVirtualKeyboardForm.OnPaintKB(Sender: TObject);
var
  C: TCanvas;
  R, K, ColsInRow, KeyW, KeyH, StartX, StartY: Integer;
  KeyRect, BoxR, OkR, SendEnterR, CancelR, MaskR, ShowKbR: TRect;
  RawKey, KeyLbl, PreviewText, FooterText: string;

  procedure DrawCompactBtn(const aR: TRect; aFill, aBorder, aTextCol: TColor; const aLbl: string);
  begin
    C.Brush.Style := bsSolid;
    C.Brush.Color := aFill;
    C.Pen.Color := aBorder;
    C.Pen.Width := 2;
    C.RoundRect(aR, 10, 10);
    C.Brush.Style := bsClear;
    C.Font.Size := 13;
    C.Font.Style := [fsBold];
    C.Font.Color := aTextCol;
    C.TextOut(
      aR.Left + ((aR.Right - aR.Left) - C.TextWidth(aLbl)) div 2,
      aR.Top + ((aR.Bottom - aR.Top) - C.TextHeight(aLbl)) div 2,
      aLbl
    );
  end;

begin
  C := FPaintBox.Canvas;
  C.Brush.Color := $141418;
  C.FillRect(0, 0, Width, Height);
  C.Pen.Color := RGBToColor(56, 189, 248);
  C.Pen.Width := 2;
  C.Brush.Style := bsClear;
  C.RoundRect(2, 2, Width - 2, Height - 2, 20, 20);

  C.Font.Name := 'Outfit';
  C.Font.Size := 18;
  C.Font.Style := [fsBold];
  C.Font.Color := clWhite;
  C.TextOut(28, 18, I18n.T('keyboard.titlePrefix') + FTitle);

  BoxR := Rect(28, 62, Width - 28, 124);
  C.Brush.Style := bsSolid;
  C.Brush.Color := $1E1E24;
  C.Pen.Color := RGBToColor(56, 189, 248);
  C.RoundRect(BoxR, 12, 12);

  C.Brush.Style := bsClear;
  C.Font.Size := 18;
  C.Font.Color := clWhite;
  if FMasked then
    PreviewText := StringOfChar('*', Length(FText))
  else
    PreviewText := FText;
  C.TextOut(42, 76, PreviewText + '_');

  if FPhysicalTypingMode then
  begin
    ShowKbR := Rect(28, 144, 210, 188);
    DrawCompactBtn(ShowKbR, $23232B, $3F3F46, clWhite, 'OSK');

    if FExternalMode then
    begin
      MaskR := Rect(222, 144, 322, 188);
      if FMasked then
        DrawCompactBtn(MaskR, RGBToColor(37, 99, 235), RGBToColor(96, 165, 250), clWhite, I18n.T('keyboard.keyShow'))
      else
        DrawCompactBtn(MaskR, $23232B, $3F3F46, clWhite, '***');

      CancelR := Rect(Width - 466, 144, Width - 332, 188);
      OkR := Rect(Width - 320, 144, Width - 186, 188);
      SendEnterR := Rect(Width - 174, 144, Width - 28, 188);
      DrawCompactBtn(CancelR, RGBToColor(190, 18, 60), $3F3F46, clWhite, I18n.T('keyboard.keyCancel'));
      DrawCompactBtn(OkR, RGBToColor(22, 163, 74), $3F3F46, clWhite, I18n.T('keyboard.keySend'));
      DrawCompactBtn(SendEnterR, RGBToColor(22, 163, 74), clWhite, clWhite, I18n.T('keyboard.keySendEnter'));
    end
    else
    begin
      CancelR := Rect(Width - 316, 144, Width - 178, 188);
      OkR := Rect(Width - 166, 144, Width - 28, 188);
      DrawCompactBtn(CancelR, RGBToColor(190, 18, 60), $3F3F46, clWhite, I18n.T('keyboard.keyCancel'));
      DrawCompactBtn(OkR, RGBToColor(22, 163, 74), clWhite, clWhite, I18n.T('keyboard.keyOk') + ' [Enter]');
    end;
    Exit;
  end;

  StartX := 28;
  StartY := 145;
  KeyH := 56;
  for R := 0 to KB_ROWS - 1 do
  begin
    ColsInRow := MaxColForRow(R) + 1;
    KeyW := (Width - 56 - (ColsInRow - 1) * 8) div ColsInRow;
    for K := 0 to ColsInRow - 1 do
    begin
      RawKey := GetRawKey(R, K);
      KeyLbl := GetKeyLabel(R, K);

      KeyRect := Rect(
        StartX + K * (KeyW + 8),
        StartY + R * (KeyH + 10),
        StartX + K * (KeyW + 8) + KeyW,
        StartY + R * (KeyH + 10) + KeyH
      );

      C.Brush.Style := bsSolid;
      if (R = FRow) and (K = FCol) then
      begin
        C.Brush.Color := RGBToColor(56, 189, 248);
        C.Pen.Color := clWhite;
        C.Font.Color := clBlack;
      end
      else if (RawKey = 'OK') or (RawKey = 'SEND') or (RawKey = 'SEND_ENTER') then
      begin
        C.Brush.Color := RGBToColor(22, 163, 74);
        C.Pen.Color := $3F3F46;
        C.Font.Color := clWhite;
      end
      else if RawKey = 'CANCEL' then
      begin
        C.Brush.Color := RGBToColor(190, 18, 60);
        C.Pen.Color := $3F3F46;
        C.Font.Color := clWhite;
      end
      else if ((RawKey = 'SHIFT') and FShifted) or ((RawKey = 'ABC') and FSymbolsMode) or ((RawKey = 'MASK_TOGGLE') and FMasked) then
      begin
        C.Brush.Color := RGBToColor(37, 99, 235);
        C.Pen.Color := RGBToColor(96, 165, 250);
        C.Font.Color := clWhite;
      end
      else
      begin
        C.Brush.Color := $23232B;
        C.Pen.Color := $3F3F46;
        C.Font.Color := clWhite;
      end;
      C.Pen.Width := 2;
      C.RoundRect(KeyRect, 10, 10);

      C.Brush.Style := bsClear;
      if Length(KeyLbl) >= 5 then
        C.Font.Size := 13
      else
        C.Font.Size := 15;
      C.TextOut(
        KeyRect.Left + (KeyW - C.TextWidth(KeyLbl)) div 2,
        KeyRect.Top + (KeyH - C.TextHeight(KeyLbl)) div 2,
        KeyLbl
      );
    end;
  end;

  C.Font.Size := 13;
  C.Font.Style := [];
  C.Font.Color := $A1A1AA;
  if FExternalMode then
    FooterText := I18n.T('keyboard.footerExternal')
  else
    FooterText := I18n.T('keyboard.footerStandard');
  C.TextOut(28, Height - 34, FooterText);
end;

function ShowVirtualKeyboardDialog(
  AOwner: TComponent;
  const TitleText: string;
  var TextValue: string
): Boolean;
var
  KB: TVirtualKeyboardForm;
begin
  KB := TVirtualKeyboardForm.CreateKB(AOwner, TitleText, TextValue, False);
  try
    Result := ShowModalOverOwner(AOwner, KB) = mrOk;
    if Result then TextValue := KB.ResultText;
  finally
    KB.Free;
  end;
end;

function ShowExternalBrowserKeyboardDialog(
  AOwner: TComponent;
  var TextValue: string;
  out SendEnterAfter: Boolean
): Boolean;
var
  KB: TVirtualKeyboardForm;
begin
  SendEnterAfter := False;
  KB := TVirtualKeyboardForm.CreateKB(AOwner, I18n.T('keyboard.browserPrompt'), TextValue, True);
  try
    Result := ShowExternalOverlayModal(KB, wlaBottomCenter, KB.Width, KB.Height) = mrOk;
    if Result then
    begin
      TextValue := KB.ResultText;
      SendEnterAfter := KB.SendEnterAfter;
    end;
  finally
    KB.Free;
  end;
end;

end.
