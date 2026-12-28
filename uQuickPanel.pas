{ ============================================================================
  uQuickPanel.pas
  Collapsible right-side 10-foot Quick Menu drawer for PlayOnTV.
  - Opens embedded inside PlayOnTV (docked flush right) when in the launcher.
  - Opens as a topmost right-edge overlay over active PWAs (never over native
    games) so users can switch audio outputs, adjust volume/mute, inspect
    system telemetry, open the Virtual Keyboard, or close the PWA cleanly.
  - Fully navigable via Gamepad, TV Remote (CEC/IR), Keyboard, and Mouse.
  ============================================================================ }
unit uQuickPanel;

{$mode objfpc}{$H+}

interface

uses
  {$IFDEF WINDOWS}
  Windows, ActiveX,
  {$ENDIF}
  Classes, SysUtils, Types, Math, Forms, Controls, Graphics, ExtCtrls, LCLType,
  uTypes, uI18n, uInputManager, uSystemPower, uUiAudio, uDialogCommon,
  uMainHelpers, uAudioControl, uWebCompanion;

type
  TQuickPanelResult = (qprDismiss, qprCloseActiveApp, qprOpenVirtualKeyboard, qprOpenCompanionQR);

  TQuickPictureState = record
    Enabled: Boolean;
    Brightness: Integer; // -50..+50 (default 0)
    Contrast: Integer;   // -50..+50 (default 0)
    ColorTemp: Integer;  // 3500..9500 K (default 6500 = neutral)
  end;
  PQuickPictureState = ^TQuickPictureState;

  TQuickPictureChangeEvent = procedure(const AState: TQuickPictureState) of object;

function ShowQuickPanel(
  AOwner: TComponent;
  AExternalMode: Boolean;
  const AActiveAppTitle: string;
  AClockFormat24h: Boolean;
  const AAccentColorHex: string;
  AGamepadConnected: Boolean;
  ATargetMonitorIndex: Integer = -1;
  AUiSoundsEnabled: Boolean = True;
  APictureState: PQuickPictureState = nil;
  AOnPictureChange: TQuickPictureChangeEvent = nil;
  ASharedInput: TInputManager = nil
): TQuickPanelResult;

implementation

const
  QP_VK_OEM_PLUS  = $BB;
  QP_VK_OEM_MINUS = $BD;
  QP_VK_VOL_MUTE  = $AD;
  QP_VK_VOL_DOWN  = $AE;
  QP_VK_VOL_UP    = $AF;

{$IFDEF WINDOWS}
const
  QP_CLSID_TaskbarList: TGUID = '{56FDF344-FD6D-11d0-958A-006097C9A090}';
  QP_IID_ITaskbarList2: TGUID = '{602D4995-B13A-429b-A66E-1935E44F4317}';

type
  IQpTaskbarList = interface(IUnknown)
    ['{56FDF342-FD6D-11d0-958A-006097C9A090}']
    function HrInit: HResult; stdcall;
    function AddTab(hwnd: HWND): HResult; stdcall;
    function DeleteTab(hwnd: HWND): HResult; stdcall;
    function ActivateTab(hwnd: HWND): HResult; stdcall;
    function SetActiveAlt(hwnd: HWND): HResult; stdcall;
  end;

  IQpTaskbarList2 = interface(IQpTaskbarList)
    ['{602D4995-B13A-429b-A66E-1935E44F4317}']
    function MarkFullscreenWindow(hwnd: HWND; fFullscreen: BOOL): HResult; stdcall;
  end;

procedure SetWinTaskbarFullscreen(aHandle: HWND; aFullscreen: Boolean);
var
  TB2: IQpTaskbarList2;
  HR: HResult;
begin
  if aHandle = 0 then Exit;
  try
    TB2 := nil;
    HR := CoCreateInstance(QP_CLSID_TaskbarList, nil, CLSCTX_INPROC_SERVER, QP_IID_ITaskbarList2, TB2);
    if HR = CO_E_NOTINITIALIZED then
    begin
      CoInitialize(nil);
      HR := CoCreateInstance(QP_CLSID_TaskbarList, nil, CLSCTX_INPROC_SERVER, QP_IID_ITaskbarList2, TB2);
    end;
    if Succeeded(HR) and Assigned(TB2) then
    begin
      if Succeeded(TB2.HrInit) then
        TB2.MarkFullscreenWindow(aHandle, BOOL(aFullscreen));
    end;
  except
  end;
end;
{$ENDIF}

type
  TQuickRowKind = (
    qrkCloseApp,
    qrkVirtualKeyboard,
    qrkCompanionQR,
    qrkVolume,
    qrkMute,
    qrkPicBrightness,
    qrkPicContrast,
    qrkPicColorTemp,
    qrkPicReset,
    qrkAudioDevice,
    qrkRefreshAudio
  );

  TQuickDragTarget = (qdtNone, qdtVolume, qdtBrightness, qdtContrast, qdtColorTemp);

  TQuickRow = record
    Kind: TQuickRowKind;
    DeviceIndex: Integer;
    Rect: TRect;
  end;

  TQuickPanelForm = class(TForm)
  private
    FPaintBox: TPaintBox;
    FInput: TInputManager;
    FOwnsInput: Boolean;
    FSharedAttached: Boolean;
    FPrevSharedOnNav: TOnNavActionEvent;
    FAnimTimer: TTimer;
    FRefreshTimer: TTimer;
    FFocusTimer: TTimer;
    FFocusAttempts: Integer;

    FExternalMode: Boolean;
    FUsingLayerShell: Boolean;
    FActiveAppTitle: string;
    FHasActiveApp: Boolean;
    FClockFormat24h: Boolean;
    FAccentColor: TColor;
    FGamepadConnected: Boolean;
    FTargetMonitorIndex: Integer;
    FUiSoundsEnabled: Boolean;
    FTargetBounds: TRect;

    FAudioStatus: TAudioStatus;
    FAudioDevices: TAudioOutputArray;
    FSysInfo: TQuickSystemInfo;

    FPictureStatePtr: PQuickPictureState;
    FPictureState: TQuickPictureState;
    FOnPictureChange: TQuickPictureChangeEvent;

    FRows: array of TQuickRow;
    FFocusIdx: Integer;
    FScrollOffsetY: Integer;
    FMaxScrollY: Integer;
    FListViewportRect: TRect;
    FCloseBtnRect: TRect;
    FVolTrackRect: TRect;
    FVolMinusRect: TRect;
    FVolPlusRect: TRect;
    FBrightTrackRect: TRect;
    FBrightMinusRect: TRect;
    FBrightPlusRect: TRect;
    FContrastTrackRect: TRect;
    FContrastMinusRect: TRect;
    FContrastPlusRect: TRect;
    FTempTrackRect: TRect;
    FTempMinusRect: TRect;
    FTempPlusRect: TRect;
    FDragTarget: TQuickDragTarget;

    FSlideStartTick: QWord;
    FSlideOffsetPx: Integer;
    FStatusMsg: string;
    FStatusExpireTick: QWord;
    FPanelResult: TQuickPanelResult;
    FClosing: Boolean;

    function GetUiScale: Double;
    function Sc(aVal: Integer): Integer;
    procedure SetFontPx(aCanvas: TCanvas; aPx1080: Integer; aBold: Boolean = False);
    function TruncateText(aCanvas: TCanvas; const aText: string; aMaxW: Integer): string;
    function GetDeviceTypeTag(const aDevType: string): string;
    function GetDeviceTypeColor(const aDevType: string): TColor;
    function FormatSignedVal(aVal: Integer): string;
    function FormatColorTempLabel(aKelvin: Integer): string;
    function GetColorTempAccent(aKelvin: Integer): TColor;

    procedure ShowStatusBanner(const aMsg: string; aDurationMs: Integer = 2400);
    procedure RefreshAudioAndSystem(aRefreshAudio: Boolean);
    procedure RebuildRows;
    procedure EnsureFocusedRowVisible;
    procedure AdjustVolumeBy(aDelta: Integer);
    procedure SetVolumeDirect(aPct: Integer);
    procedure ToggleMuteAction;
    procedure NotifyPictureChanged(aPlaySound: Boolean = True);
    procedure SetBrightnessDirect(aVal: Integer; aPlaySound: Boolean = True);
    procedure SetContrastDirect(aVal: Integer; aPlaySound: Boolean = True);
    procedure SetColorTempDirect(aKelvin: Integer; aPlaySound: Boolean = True);
    procedure ResetPictureDefaults;
    procedure SelectAudioDevice(aDevIdx: Integer);
    procedure ActivateFocusedRow;
    procedure DetachSharedInput;
    procedure CloseWithResult(aRes: TQuickPanelResult);

    procedure OnShowPanel(Sender: TObject);
    procedure OnResizePanel(Sender: TObject);
    procedure OnAnimTick(Sender: TObject);
    procedure OnRefreshTick(Sender: TObject);
    procedure OnFocusTick(Sender: TObject);
    procedure OnNavAction(Sender: TObject; aAction: TNavAction);
    procedure OnKeyDownPanel(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure OnMouseWheelPanel(Sender: TObject; Shift: TShiftState; WheelDelta: Integer; MousePos: TPoint; var Handled: Boolean);
    procedure OnPaintPanel(Sender: TObject);
    procedure OnMouseDownPanel(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure OnMouseMovePanel(Sender: TObject; Shift: TShiftState; X, Y: Integer);
    procedure OnMouseUpPanel(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
  protected
    procedure CreateParams(var Params: TCreateParams); override;
  public
    constructor CreatePanel(
      AOwner: TComponent;
      AExternalMode: Boolean;
      const AActiveAppTitle: string;
      AClockFormat24h: Boolean;
      const AAccentColorHex: string;
      AGamepadConnected: Boolean;
      ATargetMonitorIndex: Integer;
      AUiSoundsEnabled: Boolean = True;
      APictureState: PQuickPictureState = nil;
      AOnPictureChange: TQuickPictureChangeEvent = nil;
      ASharedInput: TInputManager = nil
    );
    destructor Destroy; override;
    property PanelResult: TQuickPanelResult read FPanelResult;
  end;

procedure TQuickPanelForm.CreateParams(var Params: TCreateParams);
begin
  inherited CreateParams(Params);
  {$IFDEF WINDOWS}
  if FExternalMode then
    Params.ExStyle := (Params.ExStyle or WS_EX_TOPMOST or WS_EX_TOOLWINDOW) and (not WS_EX_APPWINDOW);
  {$ENDIF}
end;

function TQuickPanelForm.GetUiScale: Double;
var
  RefH: Integer;
begin
  RefH := 0;
  if Assigned(FPaintBox) then RefH := FPaintBox.Height;
  if RefH <= 0 then RefH := ClientHeight;
  if RefH <= 0 then RefH := FTargetBounds.Bottom - FTargetBounds.Top;
  if RefH < 360 then RefH := 1080;
  Result := RefH / 1080.0;
  if Result < 0.65 then Result := 0.65
  else if Result > 2.50 then Result := 2.50;
end;

function TQuickPanelForm.Sc(aVal: Integer): Integer;
begin
  Result := Round(aVal * GetUiScale);
end;

procedure TQuickPanelForm.SetFontPx(aCanvas: TCanvas; aPx1080: Integer; aBold: Boolean = False);
begin
  aCanvas.Font.Name := 'Outfit';
  // Negative Font.Height sets exact device-pixel glyph height, immune to Windows
  // 125%/150%/200%/300% DPI double-scaling when Application.Scaled is active.
  aCanvas.Font.Height := -Max(10, Sc(aPx1080));
  if aBold then
    aCanvas.Font.Style := [fsBold]
  else
    aCanvas.Font.Style := [];
end;

function TQuickPanelForm.TruncateText(aCanvas: TCanvas; const aText: string; aMaxW: Integer): string;
var
  S: string;
begin
  S := aText;
  if (aMaxW <= 20) or (aCanvas.TextWidth(S) <= aMaxW) then Exit(S);
  while (Length(S) > 3) and (aCanvas.TextWidth(S + '...') > aMaxW) do
    Delete(S, Length(S), 1);
  Result := S + '...';
end;

function TQuickPanelForm.GetDeviceTypeTag(const aDevType: string): string;
begin
  if aDevType = 'hdmi' then Result := 'HDMI'
  else if aDevType = 'bluetooth' then Result := 'BT'
  else if aDevType = 'headphones' then Result := 'HP'
  else if aDevType = 'usb' then Result := 'USB'
  else Result := 'SPK';
end;

function TQuickPanelForm.GetDeviceTypeColor(const aDevType: string): TColor;
begin
  if aDevType = 'hdmi' then Result := RGBToColor(56, 189, 248)
  else if aDevType = 'bluetooth' then Result := RGBToColor(96, 165, 250)
  else if aDevType = 'headphones' then Result := RGBToColor(192, 132, 252)
  else if aDevType = 'usb' then Result := RGBToColor(251, 191, 36)
  else Result := RGBToColor(52, 211, 153);
end;

function TQuickPanelForm.FormatSignedVal(aVal: Integer): string;
begin
  if aVal > 0 then Result := '+' + IntToStr(aVal)
  else Result := IntToStr(aVal);
end;

function TQuickPanelForm.FormatColorTempLabel(aKelvin: Integer): string;
var
  Lbl: string;
begin
  if aKelvin <= 5750 then
    Lbl := I18n.T('quickPanel.tempWarm')
  else if aKelvin >= 7250 then
    Lbl := I18n.T('quickPanel.tempCool')
  else
    Lbl := I18n.T('quickPanel.tempNeutral');
  Result := Lbl + ' · ' + IntToStr(aKelvin) + 'K';
end;

function TQuickPanelForm.GetColorTempAccent(aKelvin: Integer): TColor;
begin
  if aKelvin <= 5750 then
    Result := RGBToColor(251, 191, 36)
  else if aKelvin >= 7250 then
    Result := RGBToColor(96, 165, 250)
  else
    Result := FAccentColor;
end;

constructor TQuickPanelForm.CreatePanel(
  AOwner: TComponent;
  AExternalMode: Boolean;
  const AActiveAppTitle: string;
  AClockFormat24h: Boolean;
  const AAccentColorHex: string;
  AGamepadConnected: Boolean;
  ATargetMonitorIndex: Integer;
  AUiSoundsEnabled: Boolean = True;
  APictureState: PQuickPictureState = nil;
  AOnPictureChange: TQuickPictureChangeEvent = nil;
  ASharedInput: TInputManager = nil
);
var
  Mon: TMonitor;
  MonRect: TRect;
  MonW, MonH, DrawerW: Integer;
  ScaleEst: Double;
begin
  inherited CreateNew(AOwner);
  // Disable LCL HiDPI form auto-rescaling: this custom-painted drawer computes
  // exact physical monitor geometry and pixel-height typography directly so
  // Windows 150%/200%/300% TV scaling never blows the panel off-screen.
  Scaled := False;
  AutoSize := False;

  FExternalMode := AExternalMode;
  FUsingLayerShell := False;
  FActiveAppTitle := Trim(AActiveAppTitle);
  FHasActiveApp := FExternalMode and (FActiveAppTitle <> '');
  FClockFormat24h := AClockFormat24h;
  FAccentColor := HexToColorDef(AAccentColorHex, RGBToColor(56, 189, 248));
  FGamepadConnected := AGamepadConnected;
  FTargetMonitorIndex := ATargetMonitorIndex;
  FUiSoundsEnabled := AUiSoundsEnabled;
  FPanelResult := qprDismiss;
  FClosing := False;
  FFocusIdx := 0;
  FScrollOffsetY := 0;
  FMaxScrollY := 0;
  FDragTarget := qdtNone;
  FStatusMsg := '';
  FStatusExpireTick := 0;

  FPictureStatePtr := APictureState;
  FOnPictureChange := AOnPictureChange;
  FillChar(FPictureState, SizeOf(FPictureState), 0);
  FPictureState.ColorTemp := 6500;
  if Assigned(APictureState) then
    FPictureState := APictureState^;

  // Determine target monitor geometry
  Mon := nil;
  if (FTargetMonitorIndex >= 0) and (FTargetMonitorIndex < Screen.MonitorCount) then
    Mon := Screen.Monitors[FTargetMonitorIndex]
  else if (AOwner is TCustomForm) and Assigned(TCustomForm(AOwner).Monitor) then
    Mon := TCustomForm(AOwner).Monitor
  else if Assigned(Screen.PrimaryMonitor) then
    Mon := Screen.PrimaryMonitor
  else if Screen.MonitorCount > 0 then
    Mon := Screen.Monitors[0];

  if Assigned(Mon) then
    MonRect := Mon.BoundsRect
  else
    MonRect := Rect(0, 0, Screen.Width, Screen.Height);

  if (not FExternalMode) and (AOwner is TForm) and
     (TForm(AOwner).ClientWidth >= 640) and (TForm(AOwner).ClientHeight >= 360) then
  begin
    MonW := TForm(AOwner).ClientWidth;
    MonH := TForm(AOwner).ClientHeight;
  end
  else
  begin
    MonW := MonRect.Right - MonRect.Left;
    MonH := MonRect.Bottom - MonRect.Top;
  end;

  ScaleEst := MonH / 1080.0;
  if ScaleEst < 0.65 then ScaleEst := 0.65
  else if ScaleEst > 2.50 then ScaleEst := 2.50;

  DrawerW := Round(460 * ScaleEst);
  if DrawerW > Round(MonW * 0.42) then DrawerW := Round(MonW * 0.42);
  if DrawerW < 340 then DrawerW := Min(340, Max(280, MonW - 24));

  FTargetBounds := Rect(MonRect.Right - DrawerW, MonRect.Top, MonRect.Right, MonRect.Bottom);

  BorderStyle := bsNone;
  Color := RGBToColor(16, 18, 24);
  KeyPreview := True;
  DoubleBuffered := True;

  if FExternalMode then
  begin
    if not Application.Icon.Empty then Icon.Assign(Application.Icon);
    Caption := 'PlayOnTV-QuickPanel';
    FormStyle := fsStayOnTop;
    PopupMode := pmExplicit;
    PopupParent := nil;
    Position := poDesigned;
    SetBounds(FTargetBounds.Left, FTargetBounds.Top, DrawerW, MonH);
  end
  else
  begin
    ConfigureModalOverlayForm(Self, AOwner);
    Caption := I18n.T('quickPanel.title');
    Width := DrawerW;
    Height := MonH;
  end;

  FSlideOffsetPx := DrawerW;

  FPaintBox := TPaintBox.Create(Self);
  FPaintBox.Parent := Self;
  FPaintBox.Align := alClient;
  FPaintBox.OnPaint := @OnPaintPanel;
  FPaintBox.OnMouseDown := @OnMouseDownPanel;
  FPaintBox.OnMouseMove := @OnMouseMovePanel;
  FPaintBox.OnMouseUp := @OnMouseUpPanel;

  FAnimTimer := TTimer.Create(Self);
  FAnimTimer.Enabled := False;
  FAnimTimer.Interval := 16;
  FAnimTimer.OnTimer := @OnAnimTick;

  FRefreshTimer := TTimer.Create(Self);
  FRefreshTimer.Enabled := False;
  FRefreshTimer.Interval := 600;
  FRefreshTimer.OnTimer := @OnRefreshTick;

  FFocusAttempts := 0;
  FFocusTimer := TTimer.Create(Self);
  FFocusTimer.Enabled := False;
  FFocusTimer.Interval := 120;
  FFocusTimer.OnTimer := @OnFocusTick;

  OnShow := @OnShowPanel;
  OnResize := @OnResizePanel;
  OnKeyDown := @OnKeyDownPanel;
  OnMouseWheel := @OnMouseWheelPanel;

  FSharedAttached := False;
  FPrevSharedOnNav := nil;
  if Assigned(ASharedInput) then
  begin
    FInput := ASharedInput;
    FOwnsInput := False;
  end
  else
  begin
    FInput := TInputManager.Create(Self);
    FOwnsInput := True;
    FInput.OnNavAction := @OnNavAction;
    if FExternalMode then
      FInput.SetInternalPlayerActive(True);
    FInput.PausePolling(True);
  end;

  RefreshAudioAndSystem(True);
  RebuildRows;
end;

procedure TQuickPanelForm.DetachSharedInput;
begin
  if (not FOwnsInput) and FSharedAttached and Assigned(FInput) then
  begin
    FSharedAttached := False;
    FInput.OnNavAction := FPrevSharedOnNav;
    FInput.SetInternalPlayerActive(False);
  end;
end;

destructor TQuickPanelForm.Destroy;
begin
  {$IFDEF WINDOWS}
  if FExternalMode and HandleAllocated then
    SetWinTaskbarFullscreen(Handle, False);
  {$ENDIF}
  if Assigned(FAnimTimer) then FAnimTimer.Enabled := False;
  if Assigned(FRefreshTimer) then FRefreshTimer.Enabled := False;
  if Assigned(FFocusTimer) then FFocusTimer.Enabled := False;
  if FOwnsInput then
    FreeAndNil(FInput)
  else
    DetachSharedInput;
  inherited Destroy;
end;

procedure TQuickPanelForm.ShowStatusBanner(const aMsg: string; aDurationMs: Integer = 2400);
begin
  FStatusMsg := aMsg;
  FStatusExpireTick := GetTickCount64 + QWord(aDurationMs);
  if Assigned(FPaintBox) then FPaintBox.Invalidate;
end;

procedure TQuickPanelForm.RefreshAudioAndSystem(aRefreshAudio: Boolean);
var
  PadConn: Boolean;
begin
  if aRefreshAudio then
    QueryAudioState(FAudioStatus, FAudioDevices);
  PadConn := FGamepadConnected;
  if Assigned(FInput) and FInput.GamepadConnected then
    PadConn := True;
  FSysInfo := QueryQuickSystemInfo(FClockFormat24h, PadConn, FActiveAppTitle);
end;

procedure TQuickPanelForm.RebuildRows;
var
  I, Cnt: Integer;

  procedure AddRow(aKind: TQuickRowKind; aDevIdx: Integer = -1);
  begin
    SetLength(FRows, Cnt + 1);
    FRows[Cnt].Kind := aKind;
    FRows[Cnt].DeviceIndex := aDevIdx;
    FRows[Cnt].Rect := Rect(0, 0, 0, 0);
    Inc(Cnt);
  end;

begin
  Cnt := 0;
  SetLength(FRows, 0);

  if FHasActiveApp then
  begin
    AddRow(qrkCloseApp);
    if not FPictureState.Enabled then
      AddRow(qrkVirtualKeyboard);
  end;

  if WebCompanion.IsRunning then
    AddRow(qrkCompanionQR);

  AddRow(qrkVolume);
  AddRow(qrkMute);

  if FPictureState.Enabled then
  begin
    AddRow(qrkPicBrightness);
    AddRow(qrkPicContrast);
    AddRow(qrkPicColorTemp);
    AddRow(qrkPicReset);
  end;

  for I := 0 to High(FAudioDevices) do
    AddRow(qrkAudioDevice, I);

  AddRow(qrkRefreshAudio);

  if FFocusIdx < 0 then FFocusIdx := 0;
  if (Cnt > 0) and (FFocusIdx >= Cnt) then FFocusIdx := Cnt - 1;
end;

procedure TQuickPanelForm.EnsureFocusedRowVisible;
var
  RowR: TRect;
  ViewH: Integer;
begin
  if (FFocusIdx < 0) or (FFocusIdx > High(FRows)) then Exit;
  RowR := FRows[FFocusIdx].Rect;
  if RowR.Bottom <= RowR.Top then Exit;
  ViewH := FListViewportRect.Bottom - FListViewportRect.Top;
  if ViewH <= 40 then Exit;

  if RowR.Top < FListViewportRect.Top + Sc(8) then
    FScrollOffsetY := Max(0, FScrollOffsetY - ((FListViewportRect.Top + Sc(8)) - RowR.Top))
  else if RowR.Bottom > FListViewportRect.Bottom - Sc(8) then
    FScrollOffsetY := Min(FMaxScrollY, FScrollOffsetY + (RowR.Bottom - (FListViewportRect.Bottom - Sc(8))));
end;

procedure TQuickPanelForm.AdjustVolumeBy(aDelta: Integer);
var
  NewVol: Integer;
begin
  NewVol := FAudioStatus.VolumePercent + aDelta;
  if NewVol < 0 then NewVol := 0
  else if NewVol > 100 then NewVol := 100;
  SetVolumeDirect(NewVol);
end;

procedure TQuickPanelForm.SetVolumeDirect(aPct: Integer);
begin
  if aPct < 0 then aPct := 0
  else if aPct > 100 then aPct := 100;
  if SetMasterVolumePercent(aPct, FAudioStatus.Backend) then
  begin
    FAudioStatus.VolumePercent := aPct;
    if (aPct > 0) and FAudioStatus.Muted then
    begin
      if ToggleMasterMute(FAudioStatus.Backend) then
        FAudioStatus.Muted := False;
    end;
    if not FAudioStatus.Muted then
      PlayUiSound(uskNav, FUiSoundsEnabled);
  end
  else
    ShowStatusBanner(I18n.T('quickPanel.audioUnavailable'));
  FPaintBox.Invalidate;
end;

procedure TQuickPanelForm.ToggleMuteAction;
begin
  if ToggleMasterMute(FAudioStatus.Backend) then
  begin
    FAudioStatus.Muted := not FAudioStatus.Muted;
    if not FAudioStatus.Muted then
      PlayUiSound(uskSelect, FUiSoundsEnabled);
    if FAudioStatus.Muted then
      ShowStatusBanner(I18n.T('quickPanel.mutedStatus'))
    else
      ShowStatusBanner(I18n.T('quickPanel.unmutedStatus'));
  end
  else
    ShowStatusBanner(I18n.T('quickPanel.audioUnavailable'));
  FPaintBox.Invalidate;
end;

procedure TQuickPanelForm.NotifyPictureChanged(aPlaySound: Boolean = True);
begin
  if Assigned(FPictureStatePtr) then
    FPictureStatePtr^ := FPictureState;
  if Assigned(FOnPictureChange) then
    FOnPictureChange(FPictureState);
  if aPlaySound then
    PlayUiSound(uskNav, FUiSoundsEnabled);
  FPaintBox.Invalidate;
end;

procedure TQuickPanelForm.SetBrightnessDirect(aVal: Integer; aPlaySound: Boolean = True);
begin
  if aVal < -50 then aVal := -50
  else if aVal > 50 then aVal := 50;
  if FPictureState.Brightness = aVal then Exit;
  FPictureState.Brightness := aVal;
  NotifyPictureChanged(aPlaySound);
end;

procedure TQuickPanelForm.SetContrastDirect(aVal: Integer; aPlaySound: Boolean = True);
begin
  if aVal < -50 then aVal := -50
  else if aVal > 50 then aVal := 50;
  if FPictureState.Contrast = aVal then Exit;
  FPictureState.Contrast := aVal;
  NotifyPictureChanged(aPlaySound);
end;

procedure TQuickPanelForm.SetColorTempDirect(aKelvin: Integer; aPlaySound: Boolean = True);
begin
  // Snap to nearest 250K step within 3500..9500K
  aKelvin := Round(aKelvin / 250.0) * 250;
  if aKelvin < 3500 then aKelvin := 3500
  else if aKelvin > 9500 then aKelvin := 9500;
  if FPictureState.ColorTemp = aKelvin then Exit;
  FPictureState.ColorTemp := aKelvin;
  NotifyPictureChanged(aPlaySound);
end;

procedure TQuickPanelForm.ResetPictureDefaults;
begin
  FPictureState.Brightness := 0;
  FPictureState.Contrast := 0;
  FPictureState.ColorTemp := 6500;
  if Assigned(FPictureStatePtr) then
    FPictureStatePtr^ := FPictureState;
  if Assigned(FOnPictureChange) then
    FOnPictureChange(FPictureState);
  PlayUiSound(uskSelect, FUiSoundsEnabled);
  ShowStatusBanner(I18n.T('quickPanel.pictureResetDone'));
  FPaintBox.Invalidate;
end;

procedure TQuickPanelForm.SelectAudioDevice(aDevIdx: Integer);
var
  TargetDev: TAudioOutputDevice;
  I: Integer;
begin
  if (aDevIdx < 0) or (aDevIdx > High(FAudioDevices)) then Exit;
  TargetDev := FAudioDevices[aDevIdx];
  if SetDefaultAudioOutput(TargetDev.Id, TargetDev.Backend) then
  begin
    for I := 0 to High(FAudioDevices) do
      FAudioDevices[I].IsDefault := (I = aDevIdx);
    FAudioStatus.DefaultDeviceId := TargetDev.Id;
    FAudioStatus.DefaultDeviceName := TargetDev.Name;
    // Re-read volume & mute of the newly active sink
    QueryAudioState(FAudioStatus, FAudioDevices);
    RebuildRows;
    if not FAudioStatus.Muted then
      PlayUiSound(uskSelect, FUiSoundsEnabled);
    ShowStatusBanner(I18n.Fmt('quickPanel.outputSwitched', ['name', TargetDev.Name]));
  end
  else
    ShowStatusBanner(I18n.T('quickPanel.outputSwitchFailed'));
  FPaintBox.Invalidate;
end;

procedure TQuickPanelForm.ActivateFocusedRow;
var
  Row: TQuickRow;
begin
  if (FFocusIdx < 0) or (FFocusIdx > High(FRows)) then Exit;
  Row := FRows[FFocusIdx];
  case Row.Kind of
    qrkCloseApp:
      begin
        PlayUiSound(uskBack, FUiSoundsEnabled);
        CloseWithResult(qprCloseActiveApp);
      end;
    qrkVirtualKeyboard:
      begin
        PlayUiSound(uskSelect, FUiSoundsEnabled);
        CloseWithResult(qprOpenVirtualKeyboard);
      end;
    qrkCompanionQR:
      begin
        PlayUiSound(uskSelect, FUiSoundsEnabled);
        CloseWithResult(qprOpenCompanionQR);
      end;
    qrkVolume, qrkMute:
      ToggleMuteAction;
    qrkPicBrightness:
      begin
        SetBrightnessDirect(0, False);
        PlayUiSound(uskSelect, FUiSoundsEnabled);
        ShowStatusBanner(I18n.T('quickPanel.brightnessLabel') + ': 0');
      end;
    qrkPicContrast:
      begin
        SetContrastDirect(0, False);
        PlayUiSound(uskSelect, FUiSoundsEnabled);
        ShowStatusBanner(I18n.T('quickPanel.contrastLabel') + ': 0');
      end;
    qrkPicColorTemp:
      begin
        SetColorTempDirect(6500, False);
        PlayUiSound(uskSelect, FUiSoundsEnabled);
        ShowStatusBanner(I18n.T('quickPanel.colorTempLabel') + ': ' + FormatColorTempLabel(6500));
      end;
    qrkPicReset:
      ResetPictureDefaults;
    qrkAudioDevice:
      SelectAudioDevice(Row.DeviceIndex);
    qrkRefreshAudio:
      begin
        RefreshAudioAndSystem(True);
        RebuildRows;
        PlayUiSound(uskSelect, FUiSoundsEnabled);
        ShowStatusBanner(I18n.T('quickPanel.audioRefreshed'));
        FPaintBox.Invalidate;
      end;
  end;
end;

procedure TQuickPanelForm.CloseWithResult(aRes: TQuickPanelResult);
begin
  if FClosing then Exit;
  FClosing := True;
  FPanelResult := aRes;
  {$IFDEF WINDOWS}
  if FExternalMode and HandleAllocated then
    SetWinTaskbarFullscreen(Handle, False);
  {$ENDIF}
  if Assigned(FAnimTimer) then FAnimTimer.Enabled := False;
  if Assigned(FRefreshTimer) then FRefreshTimer.Enabled := False;
  if Assigned(FFocusTimer) then FFocusTimer.Enabled := False;
  if FOwnsInput then
  begin
    if Assigned(FInput) then FInput.PausePolling(True);
  end
  else
    DetachSharedInput;
  if aRes = qprDismiss then
    ModalResult := mrCancel
  else
    ModalResult := mrOk;
  if Visible then
    Hide;
end;

procedure TQuickPanelForm.OnShowPanel(Sender: TObject);
var
  TargetW, TargetH: Integer;
  LayerShellOn: Boolean;
begin
  LayerShellOn := FUsingLayerShell or IsFormUsingLayerShell(Self);
  if FExternalMode and (not LayerShellOn) then
  begin
    TargetW := FTargetBounds.Right - FTargetBounds.Left;
    TargetH := FTargetBounds.Bottom - FTargetBounds.Top;
    if (TargetW >= 280) and (TargetH >= 320) then
    begin
      SetBounds(FTargetBounds.Left, FTargetBounds.Top, TargetW, TargetH);
      {$IFDEF WINDOWS}
      if HandleAllocated then
      begin
        SetWinTaskbarFullscreen(Handle, True);
        SetWindowPos(Handle, HWND_TOPMOST, FTargetBounds.Left, FTargetBounds.Top, TargetW, TargetH,
          SWP_FRAMECHANGED or SWP_SHOWWINDOW);
      end;
      {$ENDIF}
    end;
  end;

  FSlideStartTick := GetTickCount64;
  FSlideOffsetPx := Max(ClientWidth, Width);
  FAnimTimer.Enabled := True;
  FRefreshTimer.Enabled := True;

  if FExternalMode then
  begin
    if not LayerShellOn then
    begin
      BringToFront;
      if HandleAllocated then
        ForceOverlayWindowToForeground(PtrUInt(Handle), True, Caption)
      else
        ForceOverlayWindowToForeground(0, True, Caption);
      {$IFDEF WINDOWS}
      if HandleAllocated then
        SetWinTaskbarFullscreen(Handle, True);
      {$ENDIF}
      FFocusAttempts := 5;
      FFocusTimer.Enabled := True;
    end;
    if CanFocus then SetFocus;
  end
  else
    ActivateModalOverlayForm(Self);

  if FOwnsInput then
  begin
    if Assigned(FInput) then FInput.PausePolling(False);
  end
  else if Assigned(FInput) and (not FSharedAttached) then
  begin
    // Reuse MainForm's live TInputManager (zero cec-client restart / zero /dev/cec0 contention!)
    FPrevSharedOnNav := FInput.OnNavAction;
    FInput.OnNavAction := @OnNavAction;
    FInput.SetInternalPlayerActive(True);
    FInput.PausePolling(False);
    FSharedAttached := True;
  end;
  FPaintBox.Invalidate;
end;

procedure TQuickPanelForm.OnResizePanel(Sender: TObject);
begin
  if Sender = nil then ;
  // Adapt cleanly once Wayland zwlr_layer_surface_v1.configure assigns real monitor height
  if FSlideOffsetPx > ClientWidth then
    FSlideOffsetPx := ClientWidth;
  if Assigned(FPaintBox) then
    FPaintBox.Invalidate;
end;

procedure TQuickPanelForm.OnAnimTick(Sender: TObject);
var
  Elapsed: QWord;
  T, Ease: Double;
begin
  Elapsed := GetTickCount64 - FSlideStartTick;
  if Elapsed >= 150 then
  begin
    FSlideOffsetPx := 0;
    FAnimTimer.Enabled := False;
  end
  else
  begin
    T := Elapsed / 150.0;
    Ease := 1.0 - Power(1.0 - T, 3);
    FSlideOffsetPx := Round(ClientWidth * (1.0 - Ease));
  end;
  FPaintBox.Invalidate;
end;

procedure TQuickPanelForm.OnRefreshTick(Sender: TObject);
var
  PrevDevCnt: Integer;
begin
  if FClosing then Exit;
  if Assigned(FRefreshTimer) and (FRefreshTimer.Interval < 2000) then
    FRefreshTimer.Interval := 2000;
  PrevDevCnt := Length(FAudioDevices);
  RefreshAudioAndSystem(True);
  if Length(FAudioDevices) <> PrevDevCnt then
    RebuildRows;
  if (FStatusMsg <> '') and (GetTickCount64 >= FStatusExpireTick) then
    FStatusMsg := '';
  FPaintBox.Invalidate;
end;

procedure TQuickPanelForm.OnFocusTick(Sender: TObject);
var
  HasFocus: Boolean;
  TargetW, TargetH: Integer;
begin
  if (not FExternalMode) or (not Visible) or (FFocusAttempts <= 0) then
  begin
    FFocusTimer.Enabled := False;
    FFocusAttempts := 0;
    Exit;
  end;
  TargetW := FTargetBounds.Right - FTargetBounds.Left;
  TargetH := FTargetBounds.Bottom - FTargetBounds.Top;
  if (TargetW >= 280) and (TargetH >= 320) and
     ((Left <> FTargetBounds.Left) or (Top <> FTargetBounds.Top) or (Width <> TargetW) or (Height <> TargetH)) then
  begin
    SetBounds(FTargetBounds.Left, FTargetBounds.Top, TargetW, TargetH);
    {$IFDEF WINDOWS}
    if HandleAllocated then
      SetWindowPos(Handle, HWND_TOPMOST, FTargetBounds.Left, FTargetBounds.Top, TargetW, TargetH,
        SWP_FRAMECHANGED or SWP_SHOWWINDOW);
    {$ENDIF}
    FPaintBox.Invalidate;
  end;
  {$IFDEF WINDOWS}
  if HandleAllocated then
    SetWinTaskbarFullscreen(Handle, True);
  HasFocus := HandleAllocated and IsWindowHandleForeground(PtrUInt(Handle));
  {$ELSE}
  HasFocus := Active;
  {$ENDIF}
  if HasFocus then
  begin
    FFocusTimer.Enabled := False;
    FFocusAttempts := 0;
    Exit;
  end;
  Dec(FFocusAttempts);
  BringToFront;
  if HandleAllocated then
    ForceOverlayWindowToForeground(PtrUInt(Handle), True, Caption)
  else
    ForceOverlayWindowToForeground(0, True, Caption);
  {$IFDEF WINDOWS}
  if HandleAllocated then
    SetWinTaskbarFullscreen(Handle, True);
  {$ENDIF}
  if CanFocus then SetFocus;
end;

procedure TQuickPanelForm.OnNavAction(Sender: TObject; aAction: TNavAction);
begin
  if FClosing then Exit;
  case aAction of
    naUp:
      if Length(FRows) > 0 then
      begin
        FFocusIdx := (FFocusIdx + Length(FRows) - 1) mod Length(FRows);
        PlayUiSound(uskNav, FUiSoundsEnabled);
        FPaintBox.Invalidate;
        EnsureFocusedRowVisible;
        FPaintBox.Invalidate;
      end;
    naDown:
      if Length(FRows) > 0 then
      begin
        FFocusIdx := (FFocusIdx + 1) mod Length(FRows);
        PlayUiSound(uskNav, FUiSoundsEnabled);
        FPaintBox.Invalidate;
        EnsureFocusedRowVisible;
        FPaintBox.Invalidate;
      end;
    naLeft:
      if (FFocusIdx >= 0) and (FFocusIdx <= High(FRows)) then
      begin
        case FRows[FFocusIdx].Kind of
          qrkVolume:        AdjustVolumeBy(-5);
          qrkPicBrightness: SetBrightnessDirect(FPictureState.Brightness - 5);
          qrkPicContrast:   SetContrastDirect(FPictureState.Contrast - 5);
          qrkPicColorTemp:  SetColorTempDirect(FPictureState.ColorTemp - 250);
        end;
      end;
    naRight:
      if (FFocusIdx >= 0) and (FFocusIdx <= High(FRows)) then
      begin
        case FRows[FFocusIdx].Kind of
          qrkVolume:        AdjustVolumeBy(5);
          qrkPicBrightness: SetBrightnessDirect(FPictureState.Brightness + 5);
          qrkPicContrast:   SetContrastDirect(FPictureState.Contrast + 5);
          qrkPicColorTemp:  SetColorTempDirect(FPictureState.ColorTemp + 250);
        end;
      end;
    naPrevTab:
      AdjustVolumeBy(-5);
    naNextTab:
      AdjustVolumeBy(5);
    naConfirm:
      ActivateFocusedRow;
    naBack, naQuickPanel, naResizeTile:
      begin
        PlayUiSound(uskBack, FUiSoundsEnabled);
        CloseWithResult(qprDismiss);
      end;
    naOptions:
      begin
        RefreshAudioAndSystem(True);
        RebuildRows;
        PlayUiSound(uskSelect, FUiSoundsEnabled);
        ShowStatusBanner(I18n.T('quickPanel.audioRefreshed'));
        FPaintBox.Invalidate;
      end;
  end;
end;

procedure TQuickPanelForm.OnKeyDownPanel(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if FClosing then Exit;
  if Shift = [] then ;
  case Key of
    VK_UP:    begin OnNavAction(Self, naUp); Key := 0; end;
    VK_DOWN:  begin OnNavAction(Self, naDown); Key := 0; end;
    VK_LEFT:  begin OnNavAction(Self, naLeft); Key := 0; end;
    VK_RIGHT: begin OnNavAction(Self, naRight); Key := 0; end;
    VK_RETURN, VK_SELECT, VK_MEDIA_PLAY_PAUSE:
      begin OnNavAction(Self, naConfirm); Key := 0; end;
    VK_ESCAPE, VK_BACK, VK_BROWSER_BACK, VK_F9, Ord('O'):
      begin OnNavAction(Self, naBack); Key := 0; end;
    VK_PRIOR:
      begin OnNavAction(Self, naPrevTab); Key := 0; end;
    VK_NEXT:
      begin OnNavAction(Self, naNextTab); Key := 0; end;
    Ord('M'), QP_VK_VOL_MUTE:
      begin ToggleMuteAction; Key := 0; end;
    VK_ADD, QP_VK_OEM_PLUS, QP_VK_VOL_UP:
      begin AdjustVolumeBy(5); Key := 0; end;
    VK_SUBTRACT, QP_VK_OEM_MINUS, QP_VK_VOL_DOWN:
      begin AdjustVolumeBy(-5); Key := 0; end;
    Ord('R'), VK_F5:
      begin OnNavAction(Self, naOptions); Key := 0; end;
  end;
end;

procedure TQuickPanelForm.OnMouseWheelPanel(Sender: TObject; Shift: TShiftState; WheelDelta: Integer; MousePos: TPoint; var Handled: Boolean);
begin
  if Shift = [] then ;
  if PtInRect(FVolTrackRect, MousePos) then
  begin
    if WheelDelta > 0 then AdjustVolumeBy(5) else AdjustVolumeBy(-5);
    Handled := True;
    Exit;
  end;
  if FPictureState.Enabled then
  begin
    if PtInRect(FBrightTrackRect, MousePos) then
    begin
      if WheelDelta > 0 then SetBrightnessDirect(FPictureState.Brightness + 5)
      else SetBrightnessDirect(FPictureState.Brightness - 5);
      Handled := True;
      Exit;
    end;
    if PtInRect(FContrastTrackRect, MousePos) then
    begin
      if WheelDelta > 0 then SetContrastDirect(FPictureState.Contrast + 5)
      else SetContrastDirect(FPictureState.Contrast - 5);
      Handled := True;
      Exit;
    end;
    if PtInRect(FTempTrackRect, MousePos) then
    begin
      if WheelDelta > 0 then SetColorTempDirect(FPictureState.ColorTemp + 250)
      else SetColorTempDirect(FPictureState.ColorTemp - 250);
      Handled := True;
      Exit;
    end;
  end;
  if FMaxScrollY > 0 then
  begin
    if WheelDelta > 0 then
      FScrollOffsetY := Max(0, FScrollOffsetY - Sc(48))
    else
      FScrollOffsetY := Min(FMaxScrollY, FScrollOffsetY + Sc(48));
    FPaintBox.Invalidate;
  end;
  Handled := True;
end;

procedure TQuickPanelForm.OnPaintPanel(Sender: TObject);
var
  C: TCanvas;
  W, H, Ox, PadX, InnerW, CurY, FooterH, HeaderH, ViewTop, ViewBot: Integer;
  RowH, I, DevIdx, FillW, BadgeW, PillH, ColW, ClockX: Integer;
  R, TrackR, SysR: TRect;
  IsFoc, IsDef: Boolean;
  Txt, SubTxt, TagTxt, NetTxt, CpuTxt, RamTxt, GpuTxt, PadTxt, VerTxt, HintTxt: string;
  TagCol, BgCol, BorderCol, TextCol: TColor;
  ContentStartY: Integer;
begin
  C := FPaintBox.Canvas;
  W := FPaintBox.Width;
  H := FPaintBox.Height;
  if (W <= 20) or (H <= 40) then Exit;

  Ox := FSlideOffsetPx;
  PadX := Sc(22);
  InnerW := W - PadX * 2;

  // Base dark glass drawer backdrop
  C.Brush.Style := bsSolid;
  C.Brush.Color := RGBToColor(15, 17, 23);
  C.FillRect(0, 0, W, H);

  // Subtle left accent hairline separating drawer from main content / PWA
  C.Pen.Style := psSolid;
  C.Pen.Width := 2;
  C.Pen.Color := BlendRgbColor(FAccentColor, RGBToColor(38, 42, 54), 0.35);
  C.MoveTo(Ox, 0);
  C.LineTo(Ox, H);

  // Layout geometry (Header and Footer paint cleanly over scrolled rows)
  HeaderH := Sc(92);
  if FHasActiveApp then HeaderH := Sc(114);
  FooterH := Sc(198);
  ViewTop := HeaderH + Sc(10);
  ViewBot := H - FooterH - Sc(8);
  FListViewportRect := Rect(Ox + PadX, ViewTop, Ox + W - PadX, ViewBot);

  // --- SCROLLABLE CONTROLS REGION ---
  ContentStartY := ViewTop - FScrollOffsetY;
  CurY := ContentStartY;
  FVolTrackRect := Rect(0, 0, 0, 0);
  FVolMinusRect := Rect(0, 0, 0, 0);
  FVolPlusRect := Rect(0, 0, 0, 0);
  FBrightTrackRect := Rect(0, 0, 0, 0);
  FBrightMinusRect := Rect(0, 0, 0, 0);
  FBrightPlusRect := Rect(0, 0, 0, 0);
  FContrastTrackRect := Rect(0, 0, 0, 0);
  FContrastMinusRect := Rect(0, 0, 0, 0);
  FContrastPlusRect := Rect(0, 0, 0, 0);
  FTempTrackRect := Rect(0, 0, 0, 0);
  FTempMinusRect := Rect(0, 0, 0, 0);
  FTempPlusRect := Rect(0, 0, 0, 0);

  for I := 0 to High(FRows) do
  begin
    IsFoc := (I = FFocusIdx);
    case FRows[I].Kind of
      qrkCloseApp:
        begin
          RowH := Sc(58);
          R := Rect(Ox + PadX, CurY, Ox + W - PadX, CurY + RowH);
          FRows[I].Rect := R;
          if (R.Bottom >= ViewTop) and (R.Top <= ViewBot) then
          begin
            C.Brush.Style := bsSolid;
            if IsFoc then
            begin
              C.Brush.Color := RGBToColor(185, 28, 28);
              C.Pen.Color := RGBToColor(254, 202, 202);
              C.Pen.Width := 2;
            end
            else
            begin
              C.Brush.Color := RGBToColor(72, 24, 28);
              C.Pen.Color := RGBToColor(153, 27, 27);
              C.Pen.Width := 1;
            end;
            C.RoundRect(R, Sc(12), Sc(12));
            C.Brush.Style := bsClear;
            SetFontPx(C, 17, True);
            C.Font.Color := clWhite;
            Txt := TruncateText(C, I18n.Fmt('quickPanel.closeAppBtn', ['title', FActiveAppTitle]), InnerW - Sc(28));
            C.TextOut(R.Left + Sc(16), R.Top + (RowH - C.TextHeight(Txt)) div 2, Txt);
          end;
          CurY := CurY + RowH + Sc(10);
        end;

      qrkVirtualKeyboard:
        begin
          RowH := Sc(48);
          R := Rect(Ox + PadX, CurY, Ox + W - PadX, CurY + RowH);
          FRows[I].Rect := R;
          if (R.Bottom >= ViewTop) and (R.Top <= ViewBot) then
          begin
            C.Brush.Style := bsSolid;
            if IsFoc then
            begin
              C.Brush.Color := BlendRgbColor(FAccentColor, RGBToColor(28, 32, 42), 0.25);
              C.Pen.Color := FAccentColor;
              C.Pen.Width := 2;
            end
            else
            begin
              C.Brush.Color := RGBToColor(26, 30, 40);
              C.Pen.Color := RGBToColor(54, 60, 76);
              C.Pen.Width := 1;
            end;
            C.RoundRect(R, Sc(12), Sc(12));
            C.Brush.Style := bsClear;
            SetFontPx(C, 16, True);
            C.Font.Color := clWhite;
            Txt := TruncateText(C, I18n.T('quickPanel.virtualKeyboardBtn'), InnerW - Sc(28));
            C.TextOut(R.Left + Sc(16), R.Top + (RowH - C.TextHeight(Txt)) div 2, Txt);
          end;
          CurY := CurY + RowH + Sc(12);
        end;

      qrkCompanionQR:
        begin
          RowH := Sc(48);
          R := Rect(Ox + PadX, CurY, Ox + W - PadX, CurY + RowH);
          FRows[I].Rect := R;
          if (R.Bottom >= ViewTop) and (R.Top <= ViewBot) then
          begin
            C.Brush.Style := bsSolid;
            if IsFoc then
            begin
              C.Brush.Color := BlendRgbColor(FAccentColor, RGBToColor(22, 34, 48), 0.28);
              C.Pen.Color := FAccentColor;
              C.Pen.Width := 2;
            end
            else
            begin
              C.Brush.Color := RGBToColor(22, 28, 40);
              C.Pen.Color := RGBToColor(48, 66, 92);
              C.Pen.Width := 1;
            end;
            C.RoundRect(R, Sc(12), Sc(12));
            C.Brush.Style := bsClear;
            SetFontPx(C, 15, True);
            C.Font.Color := RGBToColor(125, 211, 252);
            Txt := TruncateText(C,
              I18n.T('quickPanel.companionQrBtn'),
              InnerW - Sc(28));
            C.TextOut(R.Left + Sc(16), R.Top + (RowH - C.TextHeight(Txt)) div 2, Txt);
          end;
          CurY := CurY + RowH + Sc(16);
        end;

      qrkVolume:
        begin
          // Section label: AUDIO & VOLUME
          if (CurY + Sc(24) >= ViewTop) and (CurY <= ViewBot) then
          begin
            C.Brush.Style := bsClear;
            SetFontPx(C, 13, True);
            C.Font.Color := RGBToColor(148, 163, 184);
            C.TextOut(Ox + PadX, CurY, UpperCase(I18n.T('quickPanel.sectionAudio')));
          end;
          CurY := CurY + Sc(24);

          RowH := Sc(84);
          R := Rect(Ox + PadX, CurY, Ox + W - PadX, CurY + RowH);
          FRows[I].Rect := R;
          if (R.Bottom >= ViewTop) and (R.Top <= ViewBot) then
          begin
            C.Brush.Style := bsSolid;
            if IsFoc then
            begin
              C.Brush.Color := RGBToColor(30, 35, 48);
              C.Pen.Color := FAccentColor;
              C.Pen.Width := 2;
            end
            else
            begin
              C.Brush.Color := RGBToColor(24, 27, 36);
              C.Pen.Color := RGBToColor(46, 52, 66);
              C.Pen.Width := 1;
            end;
            C.RoundRect(R, Sc(12), Sc(12));

            C.Brush.Style := bsClear;
            SetFontPx(C, 16, True);
            C.Font.Color := clWhite;
            C.TextOut(R.Left + Sc(16), R.Top + Sc(12), I18n.T('quickPanel.volumeLabel'));

            if FAudioStatus.Muted then
            begin
              Txt := I18n.T('quickPanel.mutedBadge');
              C.Font.Color := RGBToColor(248, 113, 113);
            end
            else
            begin
              Txt := IntToStr(FAudioStatus.VolumePercent) + '%';
              C.Font.Color := FAccentColor;
            end;
            C.TextOut(R.Right - Sc(16) - C.TextWidth(Txt), R.Top + Sc(12), Txt);

            // [-] button, Slider track, [+] button
            FVolMinusRect := Rect(R.Left + Sc(14), R.Top + Sc(44), R.Left + Sc(48), R.Top + Sc(72));
            FVolPlusRect := Rect(R.Right - Sc(48), R.Top + Sc(44), R.Right - Sc(14), R.Top + Sc(72));
            TrackR := Rect(FVolMinusRect.Right + Sc(10), R.Top + Sc(52), FVolPlusRect.Left - Sc(10), R.Top + Sc(64));
            FVolTrackRect := Rect(TrackR.Left, R.Top + Sc(42), TrackR.Right, R.Top + Sc(74));

            C.Brush.Style := bsSolid;
            C.Brush.Color := RGBToColor(40, 46, 60);
            C.Pen.Color := RGBToColor(70, 78, 96);
            C.Pen.Width := 1;
            C.RoundRect(FVolMinusRect, Sc(7), Sc(7));
            C.RoundRect(FVolPlusRect, Sc(7), Sc(7));

            C.Brush.Style := bsClear;
            SetFontPx(C, 17, True);
            C.Font.Color := clWhite;
            C.TextOut(FVolMinusRect.Left + (Sc(34) - C.TextWidth('-')) div 2, FVolMinusRect.Top + (Sc(28) - C.TextHeight('-')) div 2, '-');
            C.TextOut(FVolPlusRect.Left + (Sc(34) - C.TextWidth('+')) div 2, FVolPlusRect.Top + (Sc(28) - C.TextHeight('+')) div 2, '+');

            // Track background
            C.Brush.Style := bsSolid;
            C.Brush.Color := RGBToColor(44, 50, 64);
            C.Pen.Style := psClear;
            C.RoundRect(TrackR, Sc(6), Sc(6));

            // Track fill
            FillW := Round((TrackR.Right - TrackR.Left) * (FAudioStatus.VolumePercent / 100.0));
            if FillW > 0 then
            begin
              if FAudioStatus.Muted then
                C.Brush.Color := RGBToColor(148, 163, 184)
              else
                C.Brush.Color := FAccentColor;
              C.RoundRect(Rect(TrackR.Left, TrackR.Top, TrackR.Left + Max(Sc(10), FillW), TrackR.Bottom), Sc(6), Sc(6));
            end;
            C.Pen.Style := psSolid;
          end;
          CurY := CurY + RowH + Sc(10);
        end;

      qrkMute:
        begin
          RowH := Sc(48);
          R := Rect(Ox + PadX, CurY, Ox + W - PadX, CurY + RowH);
          FRows[I].Rect := R;
          if (R.Bottom >= ViewTop) and (R.Top <= ViewBot) then
          begin
            C.Brush.Style := bsSolid;
            if FAudioStatus.Muted then
            begin
              BgCol := RGBToColor(68, 30, 34);
              BorderCol := RGBToColor(248, 113, 113);
            end
            else
            begin
              BgCol := RGBToColor(24, 27, 36);
              BorderCol := RGBToColor(46, 52, 66);
            end;
            if IsFoc then
            begin
              BgCol := BlendRgbColor(FAccentColor, BgCol, 0.22);
              BorderCol := FAccentColor;
              C.Pen.Width := 2;
            end
            else
              C.Pen.Width := 1;
            C.Brush.Color := BgCol;
            C.Pen.Color := BorderCol;
            C.RoundRect(R, Sc(12), Sc(12));

            C.Brush.Style := bsClear;
            SetFontPx(C, 16, True);
            C.Font.Color := clWhite;
            if FAudioStatus.Muted then
              Txt := I18n.T('quickPanel.unmuteBtn')
            else
              Txt := I18n.T('quickPanel.muteBtn');
            C.TextOut(R.Left + Sc(16), R.Top + (RowH - C.TextHeight(Txt)) div 2, Txt);

            // State indicator right side
            SetFontPx(C, 13, True);
            if FAudioStatus.Muted then
            begin
              SubTxt := I18n.T('quickPanel.mutedBadge');
              C.Font.Color := RGBToColor(252, 165, 165);
            end
            else
            begin
              SubTxt := I18n.T('quickPanel.activeBadge');
              C.Font.Color := RGBToColor(74, 222, 128);
            end;
            C.TextOut(R.Right - Sc(16) - C.TextWidth(SubTxt), R.Top + (RowH - C.TextHeight(SubTxt)) div 2, SubTxt);
          end;
          CurY := CurY + RowH + Sc(16);

          // Section header for Audio Outputs right after Mute row (only when Picture section is hidden)
          if not FPictureState.Enabled then
          begin
            if (CurY + Sc(24) >= ViewTop) and (CurY <= ViewBot) then
            begin
              C.Brush.Style := bsClear;
              SetFontPx(C, 13, True);
              C.Font.Color := RGBToColor(148, 163, 184);
              C.TextOut(Ox + PadX, CurY, UpperCase(I18n.T('quickPanel.sectionOutputs')));
            end;
            CurY := CurY + Sc(24);
          end;
        end;

      qrkPicBrightness, qrkPicContrast, qrkPicColorTemp:
        begin
          // Section label: PICTURE (before Brightness)
          if FRows[I].Kind = qrkPicBrightness then
          begin
            if (CurY + Sc(24) >= ViewTop) and (CurY <= ViewBot) then
            begin
              C.Brush.Style := bsClear;
              SetFontPx(C, 13, True);
              C.Font.Color := RGBToColor(148, 163, 184);
              C.TextOut(Ox + PadX, CurY, UpperCase(I18n.T('quickPanel.sectionPicture')));
            end;
            CurY := CurY + Sc(24);
          end;

          RowH := Sc(78);
          R := Rect(Ox + PadX, CurY, Ox + W - PadX, CurY + RowH);
          FRows[I].Rect := R;
          if (R.Bottom >= ViewTop) and (R.Top <= ViewBot) then
          begin
            C.Brush.Style := bsSolid;
            if IsFoc then
            begin
              C.Brush.Color := RGBToColor(30, 35, 48);
              C.Pen.Color := FAccentColor;
              C.Pen.Width := 2;
            end
            else
            begin
              C.Brush.Color := RGBToColor(24, 27, 36);
              C.Pen.Color := RGBToColor(46, 52, 66);
              C.Pen.Width := 1;
            end;
            C.RoundRect(R, Sc(12), Sc(12));

            C.Brush.Style := bsClear;
            SetFontPx(C, 15, True);
            C.Font.Color := clWhite;
            if FRows[I].Kind = qrkPicBrightness then
            begin
              C.TextOut(R.Left + Sc(16), R.Top + Sc(10), I18n.T('quickPanel.brightnessLabel'));
              Txt := FormatSignedVal(FPictureState.Brightness);
              if FPictureState.Brightness = 0 then C.Font.Color := RGBToColor(148, 163, 184)
              else C.Font.Color := FAccentColor;
            end
            else if FRows[I].Kind = qrkPicContrast then
            begin
              C.TextOut(R.Left + Sc(16), R.Top + Sc(10), I18n.T('quickPanel.contrastLabel'));
              Txt := FormatSignedVal(FPictureState.Contrast);
              if FPictureState.Contrast = 0 then C.Font.Color := RGBToColor(148, 163, 184)
              else C.Font.Color := FAccentColor;
            end
            else
            begin
              C.TextOut(R.Left + Sc(16), R.Top + Sc(10), I18n.T('quickPanel.colorTempLabel'));
              Txt := FormatColorTempLabel(FPictureState.ColorTemp);
              C.Font.Color := GetColorTempAccent(FPictureState.ColorTemp);
            end;
            C.TextOut(R.Right - Sc(16) - C.TextWidth(Txt), R.Top + Sc(10), Txt);

            // [-] button, Slider track, [+] button
            if FRows[I].Kind = qrkPicBrightness then
            begin
              FBrightMinusRect := Rect(R.Left + Sc(14), R.Top + Sc(40), R.Left + Sc(46), R.Top + Sc(66));
              FBrightPlusRect := Rect(R.Right - Sc(46), R.Top + Sc(40), R.Right - Sc(14), R.Top + Sc(66));
              TrackR := Rect(FBrightMinusRect.Right + Sc(10), R.Top + Sc(48), FBrightPlusRect.Left - Sc(10), R.Top + Sc(58));
              FBrightTrackRect := Rect(TrackR.Left, R.Top + Sc(38), TrackR.Right, R.Top + Sc(68));
            end
            else if FRows[I].Kind = qrkPicContrast then
            begin
              FContrastMinusRect := Rect(R.Left + Sc(14), R.Top + Sc(40), R.Left + Sc(46), R.Top + Sc(66));
              FContrastPlusRect := Rect(R.Right - Sc(46), R.Top + Sc(40), R.Right - Sc(14), R.Top + Sc(66));
              TrackR := Rect(FContrastMinusRect.Right + Sc(10), R.Top + Sc(48), FContrastPlusRect.Left - Sc(10), R.Top + Sc(58));
              FContrastTrackRect := Rect(TrackR.Left, R.Top + Sc(38), TrackR.Right, R.Top + Sc(68));
            end
            else
            begin
              FTempMinusRect := Rect(R.Left + Sc(14), R.Top + Sc(40), R.Left + Sc(46), R.Top + Sc(66));
              FTempPlusRect := Rect(R.Right - Sc(46), R.Top + Sc(40), R.Right - Sc(14), R.Top + Sc(66));
              TrackR := Rect(FTempMinusRect.Right + Sc(10), R.Top + Sc(48), FTempPlusRect.Left - Sc(10), R.Top + Sc(58));
              FTempTrackRect := Rect(TrackR.Left, R.Top + Sc(38), TrackR.Right, R.Top + Sc(68));
            end;

            C.Brush.Style := bsSolid;
            C.Brush.Color := RGBToColor(40, 46, 60);
            C.Pen.Color := RGBToColor(70, 78, 96);
            C.Pen.Width := 1;
            C.RoundRect(Rect(R.Left + Sc(14), R.Top + Sc(40), R.Left + Sc(46), R.Top + Sc(66)), Sc(7), Sc(7));
            C.RoundRect(Rect(R.Right - Sc(46), R.Top + Sc(40), R.Right - Sc(14), R.Top + Sc(66)), Sc(7), Sc(7));

            C.Brush.Style := bsClear;
            SetFontPx(C, 16, True);
            C.Font.Color := clWhite;
            C.TextOut(R.Left + Sc(14) + (Sc(32) - C.TextWidth('-')) div 2, R.Top + Sc(40) + (Sc(26) - C.TextHeight('-')) div 2, '-');
            C.TextOut(R.Right - Sc(46) + (Sc(32) - C.TextWidth('+')) div 2, R.Top + Sc(40) + (Sc(26) - C.TextHeight('+')) div 2, '+');

            if FRows[I].Kind = qrkPicColorTemp then
            begin
              // Warm -> Neutral -> Cool 3-band reference track
              C.Brush.Style := bsSolid;
              C.Pen.Style := psClear;
              FillW := (TrackR.Right - TrackR.Left) div 3;
              C.Brush.Color := RGBToColor(180, 118, 34);
              C.RoundRect(Rect(TrackR.Left, TrackR.Top, TrackR.Left + FillW + Sc(4), TrackR.Bottom), Sc(5), Sc(5));
              C.Brush.Color := RGBToColor(130, 142, 160);
              C.FillRect(Rect(TrackR.Left + FillW, TrackR.Top, TrackR.Right - FillW, TrackR.Bottom));
              C.Brush.Color := RGBToColor(48, 128, 210);
              C.RoundRect(Rect(TrackR.Right - FillW - Sc(4), TrackR.Top, TrackR.Right, TrackR.Bottom), Sc(5), Sc(5));
              // Center neutral tick (6500K)
              BadgeW := (TrackR.Left + TrackR.Right) div 2;
              C.Pen.Style := psSolid;
              C.Pen.Color := RGBToColor(226, 232, 240);
              C.Pen.Width := 1;
              C.MoveTo(BadgeW, TrackR.Top - Sc(3));
              C.LineTo(BadgeW, TrackR.Bottom + Sc(3));
              // Thumb knob
              PillH := TrackR.Left + Round((TrackR.Right - TrackR.Left) * ((FPictureState.ColorTemp - 3500) / 6000.0));
              C.Brush.Color := clWhite;
              C.Pen.Color := GetColorTempAccent(FPictureState.ColorTemp);
              C.Pen.Width := 2;
              C.Ellipse(PillH - Sc(8), TrackR.Top - Sc(4), PillH + Sc(8), TrackR.Bottom + Sc(4));
            end
            else
            begin
              // Track background
              C.Brush.Style := bsSolid;
              C.Brush.Color := RGBToColor(44, 50, 64);
              C.Pen.Style := psClear;
              C.RoundRect(TrackR, Sc(5), Sc(5));
              // Center zero tick
              BadgeW := (TrackR.Left + TrackR.Right) div 2;
              if FRows[I].Kind = qrkPicBrightness then
                FillW := Round(((TrackR.Right - TrackR.Left) / 2.0) * (FPictureState.Brightness / 50.0))
              else
                FillW := Round(((TrackR.Right - TrackR.Left) / 2.0) * (FPictureState.Contrast / 50.0));
              if FillW > 0 then
              begin
                C.Brush.Color := FAccentColor;
                C.RoundRect(Rect(BadgeW, TrackR.Top, Min(TrackR.Right, BadgeW + FillW), TrackR.Bottom), Sc(5), Sc(5));
              end
              else if FillW < 0 then
              begin
                C.Brush.Color := FAccentColor;
                C.RoundRect(Rect(Max(TrackR.Left, BadgeW + FillW), TrackR.Top, BadgeW, TrackR.Bottom), Sc(5), Sc(5));
              end;
              C.Pen.Style := psSolid;
              C.Pen.Color := RGBToColor(203, 213, 225);
              C.Pen.Width := 1;
              C.MoveTo(BadgeW, TrackR.Top - Sc(3));
              C.LineTo(BadgeW, TrackR.Bottom + Sc(3));
              // Thumb knob
              PillH := BadgeW + FillW;
              C.Brush.Color := clWhite;
              C.Pen.Color := FAccentColor;
              C.Pen.Width := 2;
              C.Ellipse(PillH - Sc(7), TrackR.Top - Sc(3), PillH + Sc(7), TrackR.Bottom + Sc(3));
            end;
          end;
          CurY := CurY + RowH + Sc(8);
        end;

      qrkPicReset:
        begin
          RowH := Sc(42);
          R := Rect(Ox + PadX, CurY, Ox + W - PadX, CurY + RowH);
          FRows[I].Rect := R;
          if (R.Bottom >= ViewTop) and (R.Top <= ViewBot) then
          begin
            C.Brush.Style := bsSolid;
            if IsFoc then
            begin
              C.Brush.Color := RGBToColor(34, 40, 54);
              C.Pen.Color := FAccentColor;
              C.Pen.Width := 2;
            end
            else
            begin
              C.Brush.Color := RGBToColor(20, 23, 31);
              C.Pen.Color := RGBToColor(50, 56, 70);
              C.Pen.Width := 1;
            end;
            C.RoundRect(R, Sc(10), Sc(10));
            C.Brush.Style := bsClear;
            SetFontPx(C, 14, True);
            C.Font.Color := RGBToColor(186, 198, 214);
            Txt := TruncateText(C, I18n.T('quickPanel.resetPictureBtn'), InnerW - Sc(24));
            C.TextOut(R.Left + (InnerW - C.TextWidth(Txt)) div 2, R.Top + (RowH - C.TextHeight(Txt)) div 2, Txt);
          end;
          CurY := CurY + RowH + Sc(16);

          // Section header for Audio Outputs right after Picture section
          if (CurY + Sc(24) >= ViewTop) and (CurY <= ViewBot) then
          begin
            C.Brush.Style := bsClear;
            SetFontPx(C, 13, True);
            C.Font.Color := RGBToColor(148, 163, 184);
            C.TextOut(Ox + PadX, CurY, UpperCase(I18n.T('quickPanel.sectionOutputs')));
          end;
          CurY := CurY + Sc(24);
        end;

      qrkAudioDevice:
        begin
          DevIdx := FRows[I].DeviceIndex;
          RowH := Sc(52);
          R := Rect(Ox + PadX, CurY, Ox + W - PadX, CurY + RowH);
          FRows[I].Rect := R;
          if (DevIdx >= 0) and (DevIdx <= High(FAudioDevices)) and (R.Bottom >= ViewTop) and (R.Top <= ViewBot) then
          begin
            IsDef := FAudioDevices[DevIdx].IsDefault;
            C.Brush.Style := bsSolid;
            if IsFoc then
            begin
              C.Brush.Color := BlendRgbColor(FAccentColor, RGBToColor(28, 32, 44), 0.24);
              C.Pen.Color := FAccentColor;
              C.Pen.Width := 2;
            end
            else if IsDef then
            begin
              C.Brush.Color := BlendRgbColor(FAccentColor, RGBToColor(22, 26, 36), 0.14);
              C.Pen.Color := BlendRgbColor(FAccentColor, RGBToColor(64, 70, 86), 0.55);
              C.Pen.Width := 1;
            end
            else
            begin
              C.Brush.Color := RGBToColor(24, 27, 36);
              C.Pen.Color := RGBToColor(46, 52, 66);
              C.Pen.Width := 1;
            end;
            C.RoundRect(R, Sc(11), Sc(11));

            // Device type tag pill (HDMI / BT / HP / USB / SPK)
            TagTxt := GetDeviceTypeTag(FAudioDevices[DevIdx].DeviceType);
            TagCol := GetDeviceTypeColor(FAudioDevices[DevIdx].DeviceType);
            SetFontPx(C, 12, True);
            BadgeW := Sc(46);
            PillH := Sc(24);
            C.Brush.Color := BlendRgbColor(TagCol, RGBToColor(18, 22, 30), 0.25);
            C.Pen.Color := TagCol;
            C.Pen.Width := 1;
            C.RoundRect(R.Left + Sc(12), R.Top + (RowH - PillH) div 2, R.Left + Sc(12) + BadgeW, R.Top + (RowH + PillH) div 2, Sc(6), Sc(6));
            C.Brush.Style := bsClear;
            C.Font.Color := TagCol;
            C.TextOut(
              R.Left + Sc(12) + (BadgeW - C.TextWidth(TagTxt)) div 2,
              R.Top + (RowH - C.TextHeight(TagTxt)) div 2,
              TagTxt
            );

            // Friendly name
            SetFontPx(C, 15, IsDef or IsFoc);
            if IsDef then TextCol := clWhite else TextCol := RGBToColor(220, 224, 232);
            C.Font.Color := TextCol;
            Txt := TruncateText(C, FAudioDevices[DevIdx].Name, InnerW - BadgeW - Sc(64));
            C.TextOut(R.Left + Sc(12) + BadgeW + Sc(12), R.Top + (RowH - C.TextHeight(Txt)) div 2, Txt);

            // Active output dot
            if IsDef then
            begin
              C.Brush.Style := bsSolid;
              C.Brush.Color := FAccentColor;
              C.Pen.Color := clWhite;
              C.Pen.Width := 1;
              C.Ellipse(R.Right - Sc(26), R.Top + (RowH - Sc(12)) div 2, R.Right - Sc(14), R.Top + (RowH + Sc(12)) div 2);
            end;
          end;
          CurY := CurY + RowH + Sc(8);
        end;

      qrkRefreshAudio:
        begin
          RowH := Sc(44);
          R := Rect(Ox + PadX, CurY, Ox + W - PadX, CurY + RowH);
          FRows[I].Rect := R;
          if (R.Bottom >= ViewTop) and (R.Top <= ViewBot) then
          begin
            C.Brush.Style := bsSolid;
            if IsFoc then
            begin
              C.Brush.Color := RGBToColor(34, 40, 54);
              C.Pen.Color := FAccentColor;
              C.Pen.Width := 2;
            end
            else
            begin
              C.Brush.Color := RGBToColor(20, 23, 31);
              C.Pen.Color := RGBToColor(50, 56, 70);
              C.Pen.Width := 1;
            end;
            C.RoundRect(R, Sc(10), Sc(10));
            C.Brush.Style := bsClear;
            SetFontPx(C, 15, True);
            C.Font.Color := RGBToColor(186, 198, 214);
            Txt := TruncateText(C, I18n.T('quickPanel.refreshOutputsBtn'), InnerW - Sc(24));
            C.TextOut(R.Left + (InnerW - C.TextWidth(Txt)) div 2, R.Top + (RowH - C.TextHeight(Txt)) div 2, Txt);
          end;
          CurY := CurY + RowH + Sc(10);
        end;
    end;
  end;

  FMaxScrollY := Max(0, (CurY - ContentStartY) - (ViewBot - ViewTop));
  if FScrollOffsetY > FMaxScrollY then FScrollOffsetY := FMaxScrollY;

  // Mask out any scrolled overflow cleanly behind header & footer
  C.Brush.Style := bsSolid;
  C.Brush.Color := RGBToColor(15, 17, 23);
  C.FillRect(Ox + 2, 0, W, ViewTop);
  C.FillRect(Ox + 2, ViewBot, W, H);

  // --- HEADER (drawn above scrolled content) ---
  C.Brush.Style := bsSolid;
  C.Brush.Color := RGBToColor(20, 23, 31);
  C.FillRect(Ox + 2, 0, W, HeaderH);

  FCloseBtnRect := Rect(Ox + W - PadX - Sc(38), Sc(22), Ox + W - PadX, Sc(60));
  C.Brush.Color := RGBToColor(34, 38, 48);
  C.Pen.Color := RGBToColor(68, 74, 90);
  C.Pen.Width := 1;
  C.RoundRect(FCloseBtnRect, Sc(10), Sc(10));
  SetFontPx(C, 17, True);
  C.Font.Color := RGBToColor(228, 228, 231);
  C.Brush.Style := bsClear;
  C.TextOut(
    FCloseBtnRect.Left + ((FCloseBtnRect.Right - FCloseBtnRect.Left) - C.TextWidth('X')) div 2,
    FCloseBtnRect.Top + ((FCloseBtnRect.Bottom - FCloseBtnRect.Top) - C.TextHeight('X')) div 2,
    'X'
  );

  SetFontPx(C, 22, True);
  C.Font.Color := clWhite;
  ClockX := FCloseBtnRect.Left - Sc(14) - C.TextWidth(FSysInfo.ClockText);
  C.TextOut(ClockX, Sc(26), FSysInfo.ClockText);

  SetFontPx(C, 24, True);
  C.Font.Color := clWhite;
  Txt := TruncateText(C, I18n.T('quickPanel.title'), Max(Sc(80), ClockX - (Ox + PadX) - Sc(12)));
  C.TextOut(Ox + PadX, Sc(24), Txt);

  SetFontPx(C, 15, False);
  if FHasActiveApp then
  begin
    C.Font.Color := FAccentColor;
    SubTxt := I18n.Fmt('quickPanel.activeAppBadge', ['title', FActiveAppTitle]);
    C.TextOut(Ox + PadX, Sc(64), TruncateText(C, SubTxt, InnerW));
  end
  else
  begin
    C.Font.Color := RGBToColor(161, 161, 170);
    C.TextOut(Ox + PadX, Sc(58), FSysInfo.DateText);
  end;

  C.Pen.Color := RGBToColor(42, 46, 58);
  C.Pen.Width := 1;
  C.MoveTo(Ox + 2, HeaderH);
  C.LineTo(W, HeaderH);

  // Inline transient status toast inside drawer (above system info card)
  if (FStatusMsg <> '') and (GetTickCount64 < FStatusExpireTick) then
  begin
    C.Brush.Style := bsSolid;
    C.Brush.Color := BlendRgbColor(FAccentColor, RGBToColor(22, 26, 36), 0.25);
    C.Pen.Color := FAccentColor;
    C.Pen.Width := 1;
    C.RoundRect(Ox + PadX, ViewBot - Sc(36), Ox + W - PadX, ViewBot - Sc(4), Sc(8), Sc(8));
    C.Brush.Style := bsClear;
    SetFontPx(C, 14, True);
    C.Font.Color := clWhite;
    Txt := TruncateText(C, FStatusMsg, InnerW - Sc(20));
    C.TextOut(Ox + PadX + (InnerW - C.TextWidth(Txt)) div 2, ViewBot - Sc(36) + (Sc(32) - C.TextHeight(Txt)) div 2, Txt);
  end;

  // --- PINNED SYSTEM INFO FOOTER CARD ---
  C.Pen.Color := RGBToColor(42, 46, 58);
  C.Pen.Width := 1;
  C.MoveTo(Ox + 2, H - FooterH);
  C.LineTo(W, H - FooterH);

  SysR := Rect(Ox + PadX, H - FooterH + Sc(12), Ox + W - PadX, H - Sc(40));
  C.Brush.Style := bsSolid;
  C.Brush.Color := RGBToColor(22, 25, 34);
  C.Pen.Color := RGBToColor(44, 50, 64);
  C.Pen.Width := 1;
  C.RoundRect(SysR, Sc(12), Sc(12));

  C.Brush.Style := bsClear;
  SetFontPx(C, 12, True);
  C.Font.Color := RGBToColor(148, 163, 184);
  C.TextOut(SysR.Left + Sc(14), SysR.Top + Sc(10), UpperCase(I18n.T('quickPanel.sectionSystem')));

  SetFontPx(C, 12, False);
  C.Font.Color := RGBToColor(113, 113, 122);
  VerTxt := 'PlayOnTV v' + FSysInfo.AppVersion;
  C.TextOut(SysR.Right - Sc(14) - C.TextWidth(VerTxt), SysR.Top + Sc(10), VerTxt);

  ColW := (SysR.Right - SysR.Left - Sc(28)) div 2;

  // Row 1 Left: Network
  SetFontPx(C, 14, True);
  C.Brush.Style := bsSolid;
  if FSysInfo.NetworkConnected then C.Brush.Color := RGBToColor(74, 222, 128)
  else C.Brush.Color := RGBToColor(248, 113, 113);
  C.Pen.Style := psClear;
  C.Ellipse(SysR.Left + Sc(14), SysR.Top + Sc(41), SysR.Left + Sc(23), SysR.Top + Sc(50));
  C.Pen.Style := psSolid;
  C.Brush.Style := bsClear;
  C.Font.Color := RGBToColor(226, 232, 240);
  if FSysInfo.NetworkConnected then
  begin
    if FSysInfo.NetworkDetail <> '' then NetTxt := FSysInfo.NetworkDetail
    else NetTxt := I18n.T('main.statusOnline');
  end
  else
    NetTxt := I18n.T('main.statusOffline');
  C.TextOut(SysR.Left + Sc(28), SysR.Top + Sc(36), TruncateText(C, NetTxt, ColW - Sc(18)));

  // Row 1 Right: Gamepad + Battery
  if FSysInfo.GamepadConnected then
  begin
    if FSysInfo.GamepadBatteryPct >= 0 then
      PadTxt := I18n.T('main.statusGamepad') + ' · ' + IntToStr(FSysInfo.GamepadBatteryPct) + '%'
    else
      PadTxt := I18n.T('main.statusGamepad');
    C.Font.Color := FAccentColor;
  end
  else
  begin
    PadTxt := I18n.T('quickPanel.noGamepad');
    C.Font.Color := RGBToColor(148, 163, 184);
  end;
  C.TextOut(SysR.Left + Sc(14) + ColW + Sc(6), SysR.Top + Sc(36), TruncateText(C, PadTxt, ColW - Sc(6)));

  // Row 2 Left: CPU Load & Temp
  if FSysInfo.CpuLoadPercent >= 0 then
  begin
    CpuTxt := 'CPU ' + IntToStr(FSysInfo.CpuLoadPercent) + '%';
    if FSysInfo.CpuTempC >= 0 then
      CpuTxt := CpuTxt + ' · ' + IntToStr(FSysInfo.CpuTempC) + '°C';
  end
  else if FSysInfo.CpuTempC >= 0 then
    CpuTxt := 'CPU ' + IntToStr(FSysInfo.CpuTempC) + '°C'
  else
    CpuTxt := 'CPU —';
  SetFontPx(C, 14, False);
  if FSysInfo.CpuTempC >= 90 then C.Font.Color := RGBToColor(248, 113, 113)
  else if FSysInfo.CpuTempC >= 80 then C.Font.Color := RGBToColor(251, 191, 36)
  else C.Font.Color := RGBToColor(203, 213, 225);
  C.TextOut(SysR.Left + Sc(14), SysR.Top + Sc(68), TruncateText(C, CpuTxt, ColW - Sc(4)));

  // Row 2 Right: RAM
  if (FSysInfo.MemoryTotalMB > 0) and (FSysInfo.MemoryUsedMB >= 0) then
    RamTxt := Format('RAM %.1f / %.1f GB', [FSysInfo.MemoryUsedMB / 1024.0, FSysInfo.MemoryTotalMB / 1024.0])
  else
    RamTxt := 'RAM —';
  C.Font.Color := RGBToColor(203, 213, 225);
  C.TextOut(SysR.Left + Sc(14) + ColW + Sc(6), SysR.Top + Sc(68), TruncateText(C, RamTxt, ColW - Sc(6)));

  // Row 3: GPU Load & Temp (full width)
  if FSysInfo.GpuLoadPercent >= 0 then
  begin
    GpuTxt := 'GPU ' + IntToStr(FSysInfo.GpuLoadPercent) + '%';
    if FSysInfo.GpuTempC >= 0 then
      GpuTxt := GpuTxt + ' · ' + IntToStr(FSysInfo.GpuTempC) + '°C';
  end
  else if FSysInfo.GpuTempC >= 0 then
    GpuTxt := 'GPU ' + IntToStr(FSysInfo.GpuTempC) + '°C'
  else
    GpuTxt := 'GPU —';
  SetFontPx(C, 14, False);
  if FSysInfo.GpuTempC >= 90 then C.Font.Color := RGBToColor(248, 113, 113)
  else if FSysInfo.GpuTempC >= 80 then C.Font.Color := RGBToColor(251, 191, 36)
  else if (FSysInfo.GpuLoadPercent < 0) and (FSysInfo.GpuTempC < 0) then C.Font.Color := RGBToColor(148, 163, 184)
  else C.Font.Color := RGBToColor(203, 213, 225);
  C.TextOut(SysR.Left + Sc(14), SysR.Top + Sc(100), TruncateText(C, GpuTxt, SysR.Right - SysR.Left - Sc(28)));

  // Bottom shortcut hint
  SetFontPx(C, 12, False);
  C.Font.Color := RGBToColor(148, 163, 184);
  HintTxt := TruncateText(C, I18n.T('quickPanel.footerHint'), InnerW);
  C.TextOut(Ox + PadX, H - Sc(28), HintTxt);
end;

procedure TQuickPanelForm.OnMouseDownPanel(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
var
  I, Pct: Integer;
begin
  if Shift = [] then ;
  if Button <> mbLeft then Exit;
  if FClosing then Exit;

  if PtInRect(FCloseBtnRect, Point(X, Y)) then
  begin
    PlayUiSound(uskBack, FUiSoundsEnabled);
    CloseWithResult(qprDismiss);
    Exit;
  end;

  if not PtInRect(FListViewportRect, Point(X, Y)) then
    Exit;

  if PtInRect(FVolMinusRect, Point(X, Y)) then
  begin
    AdjustVolumeBy(-5);
    Exit;
  end;

  if PtInRect(FVolPlusRect, Point(X, Y)) then
  begin
    AdjustVolumeBy(5);
    Exit;
  end;

  if (FVolTrackRect.Right > FVolTrackRect.Left) and PtInRect(FVolTrackRect, Point(X, Y)) then
  begin
    FDragTarget := qdtVolume;
    Pct := Round(((X - FVolTrackRect.Left) * 100.0) / Max(1, FVolTrackRect.Right - FVolTrackRect.Left));
    SetVolumeDirect(Pct);
    Exit;
  end;

  if FPictureState.Enabled then
  begin
    if PtInRect(FBrightMinusRect, Point(X, Y)) then
    begin
      SetBrightnessDirect(FPictureState.Brightness - 5);
      Exit;
    end;
    if PtInRect(FBrightPlusRect, Point(X, Y)) then
    begin
      SetBrightnessDirect(FPictureState.Brightness + 5);
      Exit;
    end;
    if (FBrightTrackRect.Right > FBrightTrackRect.Left) and PtInRect(FBrightTrackRect, Point(X, Y)) then
    begin
      FDragTarget := qdtBrightness;
      Pct := Round((((X - FBrightTrackRect.Left) / Max(1, FBrightTrackRect.Right - FBrightTrackRect.Left)) * 100.0) - 50.0);
      SetBrightnessDirect(Pct);
      Exit;
    end;

    if PtInRect(FContrastMinusRect, Point(X, Y)) then
    begin
      SetContrastDirect(FPictureState.Contrast - 5);
      Exit;
    end;
    if PtInRect(FContrastPlusRect, Point(X, Y)) then
    begin
      SetContrastDirect(FPictureState.Contrast + 5);
      Exit;
    end;
    if (FContrastTrackRect.Right > FContrastTrackRect.Left) and PtInRect(FContrastTrackRect, Point(X, Y)) then
    begin
      FDragTarget := qdtContrast;
      Pct := Round((((X - FContrastTrackRect.Left) / Max(1, FContrastTrackRect.Right - FContrastTrackRect.Left)) * 100.0) - 50.0);
      SetContrastDirect(Pct);
      Exit;
    end;

    if PtInRect(FTempMinusRect, Point(X, Y)) then
    begin
      SetColorTempDirect(FPictureState.ColorTemp - 250);
      Exit;
    end;
    if PtInRect(FTempPlusRect, Point(X, Y)) then
    begin
      SetColorTempDirect(FPictureState.ColorTemp + 250);
      Exit;
    end;
    if (FTempTrackRect.Right > FTempTrackRect.Left) and PtInRect(FTempTrackRect, Point(X, Y)) then
    begin
      FDragTarget := qdtColorTemp;
      Pct := 3500 + Round(((X - FTempTrackRect.Left) / Max(1, FTempTrackRect.Right - FTempTrackRect.Left)) * 6000.0);
      SetColorTempDirect(Pct);
      Exit;
    end;
  end;

  for I := 0 to High(FRows) do
  begin
    if (FRows[I].Rect.Bottom > FRows[I].Rect.Top) and PtInRect(FRows[I].Rect, Point(X, Y)) then
    begin
      FFocusIdx := I;
      FPaintBox.Invalidate;
      if not (FRows[I].Kind in [qrkVolume, qrkPicBrightness, qrkPicContrast, qrkPicColorTemp]) then
        ActivateFocusedRow;
      Exit;
    end;
  end;
end;

procedure TQuickPanelForm.OnMouseMovePanel(Sender: TObject; Shift: TShiftState; X, Y: Integer);
var
  Pct: Integer;
begin
  if Shift = [] then ;
  if Y < -9999 then ;
  case FDragTarget of
    qdtVolume:
      begin
        if FVolTrackRect.Right <= FVolTrackRect.Left then Exit;
        Pct := Round(((X - FVolTrackRect.Left) * 100.0) / Max(1, FVolTrackRect.Right - FVolTrackRect.Left));
        if Pct < 0 then Pct := 0 else if Pct > 100 then Pct := 100;
        if Abs(Pct - FAudioStatus.VolumePercent) >= 2 then
          SetVolumeDirect(Pct);
      end;
    qdtBrightness:
      begin
        if FBrightTrackRect.Right <= FBrightTrackRect.Left then Exit;
        Pct := Round((((X - FBrightTrackRect.Left) / Max(1, FBrightTrackRect.Right - FBrightTrackRect.Left)) * 100.0) - 50.0);
        if Abs(Pct - FPictureState.Brightness) >= 2 then
          SetBrightnessDirect(Pct, False);
      end;
    qdtContrast:
      begin
        if FContrastTrackRect.Right <= FContrastTrackRect.Left then Exit;
        Pct := Round((((X - FContrastTrackRect.Left) / Max(1, FContrastTrackRect.Right - FContrastTrackRect.Left)) * 100.0) - 50.0);
        if Abs(Pct - FPictureState.Contrast) >= 2 then
          SetContrastDirect(Pct, False);
      end;
    qdtColorTemp:
      begin
        if FTempTrackRect.Right <= FTempTrackRect.Left then Exit;
        Pct := 3500 + Round(((X - FTempTrackRect.Left) / Max(1, FTempTrackRect.Right - FTempTrackRect.Left)) * 6000.0);
        SetColorTempDirect(Pct, False);
      end;
  end;
end;

procedure TQuickPanelForm.OnMouseUpPanel(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  if (Button = mbLeft) or (Shift = []) or (X < 0) or (Y < 0) then ;
  FDragTarget := qdtNone;
end;

function ShowQuickPanel(
  AOwner: TComponent;
  AExternalMode: Boolean;
  const AActiveAppTitle: string;
  AClockFormat24h: Boolean;
  const AAccentColorHex: string;
  AGamepadConnected: Boolean;
  ATargetMonitorIndex: Integer = -1;
  AUiSoundsEnabled: Boolean = True;
  APictureState: PQuickPictureState = nil;
  AOnPictureChange: TQuickPictureChangeEvent = nil;
  ASharedInput: TInputManager = nil
): TQuickPanelResult;
var
  Panel: TQuickPanelForm;
begin
  Result := qprDismiss;
  Panel := TQuickPanelForm.CreatePanel(
    AOwner,
    AExternalMode,
    AActiveAppTitle,
    AClockFormat24h,
    AAccentColorHex,
    AGamepadConnected,
    ATargetMonitorIndex,
    AUiSoundsEnabled,
    APictureState,
    AOnPictureChange,
    ASharedInput
  );
  try
    if AExternalMode then
      ShowExternalOverlayModal(Panel, wlaRightFullHeight, Panel.Width, 0, Panel.FTargetMonitorIndex)
    else
      ShowModalOverOwner(AOwner, Panel, True);
    Result := Panel.PanelResult;
  finally
    Panel.Free;
  end;
end;

end.
