{ ============================================================================
  uMainForm.pas
  Main fullscreen 10-foot TV launcher window.
  Renders the resizable Bento tile grid (1x1, 2x1, 1x2, 2x2) with translucent
  glass backing, full-bleed cover art, 2D spatial focus navigation, external
  process/window monitoring, and power overlay.
  ============================================================================ }
unit uMainForm;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, Dialogs, ExtCtrls, Process,
  LCLType, IntfGraphics, GraphType, FPImage,
  uTypes, uInputManager, uAppDiscovery, uSystemPower, uConfigDialog, uI18n;

type
  TBentoPlacement = record
    Index: Integer;
    Col: Integer;
    Row: Integer;
    ColSpan: Integer;
    RowSpan: Integer;
    IsAddTile: Boolean;
  end;
  TBentoPlacementArray = array of TBentoPlacement;

  TMainForm = class(TForm)
    PaintBoxUI: TPaintBox;
    ProcessMonitorTimer: TTimer;
    ClockTimer: TTimer;
    procedure ClockTimerTimer(Sender: TObject);
    procedure FormCreate(Sender: TObject);
    procedure FormShow(Sender: TObject);
    procedure FormActivate(Sender: TObject);
    procedure FormDeactivate(Sender: TObject);
    procedure FormWindowStateChange(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure PaintBoxUIMouseDown(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure PaintBoxUIPaint(Sender: TObject);
    procedure ProcessMonitorTimerTimer(Sender: TObject);
    procedure RestoreTimerTimer(Sender: TObject);
    procedure AnimTimerTimer(Sender: TObject);
  private
    FConfig: TLauncherConfig;
    FConfigFile: string;
    FInputMgr: TInputManager;
    FWallpaper: TPicture;
    FTileGlass1x1: TBitmap;
    FTileGlass2x1: TBitmap;
    FTileGlass1x2: TBitmap;
    FTileGlass2x2: TBitmap;
    FTileGlassSize: Integer;
    FTileGlassScaleKey: Integer;
    FTopBtnGlass: TBitmap;
    FOverlayGlass: TBitmap;
    FLaunchGlass: TBitmap;
    FActiveTabIndex: Integer;
    FSelectedTileIndex: Integer;
    FScrollRow: Integer;
    FScrollOffsetY: Double;
    FTargetScrollY: Double;
    FFocusZoom: Double;
    FLastFocusedTileIdx: Integer;
    FGlowPhase: Double;
    FLastAnimTick: QWord;
    FLastGlowRepaintTick: QWord;
    FAnimTimer: TTimer;
    FFocusOnTabs: Boolean;
    FReorderMode: Boolean;
    FSubmenuStack: array of TLauncherItem;
    FRunningProcess: TProcess;
    FRunningProcessPid: Integer;
    FRunningCommandLine: string;
    FRunningSharedPwa: Boolean;
    FRunningShellApp: Boolean;
    FPendingMinimize: Boolean;
    FLaunchingTitle: string;
    FLaunchAnimStep: Integer;
    FExternalAppEverShown: Boolean;
    FLauncherLeftForeground: Boolean;
    FPreLaunchWnds: TPtrUIntArray;
    FTrackedExternalWnd: PtrUInt;
    FTrackedExternalPid: Integer;
    FShellWndLostTick: QWord;
    FLaunchTick: QWord;
    FLastSharedCheckTick: QWord;
    FLastMonL, FLastMonT, FLastMonW, FLastMonH: Integer;
    FRestoreTimer: TTimer;
    FRestoreReinforceCount: Integer;
    FVirtualKeyboardOpen: Boolean;
    FShowPowerOverlay: Boolean;
    FPowerSelection: Integer;
    FToastMsg: string;
    FToastIsError: Boolean;
    FToastExpireTick: QWord;
    FClockText: string;
    FDateText: string;
    FNetConnected: Boolean;
    FLastNetCheckTick: QWord;
    FLastGamepadConnected: Boolean;
    FLastKeepAliveTick: QWord;
    FSleepTimerActive: Boolean;
    FSleepTimerPresetIdx: Integer;
    FSleepTimerEndTick: QWord;
    FSleepTimerAction: TPowerAction;
    FLastTimerDispSec: Int64;
    FTabRects: array of TRect;
    FAddCatRect, FSettingsRect, FExitRect: TRect;
    function GetUiScale: Double;
    function Sc(aPx: Integer): Integer;
    function ScF(aFontPt: Integer): Integer;
    function BlendRgbColor(aColA, aColB: TColor; aWeightA: Double): TColor;
    procedure PlaySfx(aKind: TUISoundKind);
    procedure ResetScrollAndFocusAnim(aSnapScroll: Boolean);
    function CreateTranslucentRoundedBitmap(aW, aH, aRadius: Integer; aCol: TColor; aAlphaPct: Integer): TBitmap;
    function GetTileSize: Integer;
    function GetTileGap: Integer;
    function GetTileIconSize: Integer;
    function GetGridStartX: Integer;
    function GetGridStartY: Integer;
    function GetTileGlassBitmap(ColSpan, RowSpan: Integer): TBitmap;
    procedure RebuildTileGlassIfNeeded;
    procedure ApplyTargetMonitorBounds;
    procedure DrawOutlinedText(aCanvas: TCanvas; aX, aY: Integer; const aText: string; aTextColor: TColor = clWhite);
    procedure DrawFolderCategoryIcon(aCanvas: TCanvas; const aIconR: TRect; const aIconKey: string; aAccentCol: TColor);
    procedure DrawSingleTile(aCanvas: TCanvas; const aP: TBentoPlacement; const aBaseR: TRect;
      aIsSelected: Boolean; aTileSz, aTileGp, aIconSz, aTitleFontSz, aIconTopPad, aTitleBottomOff: Integer;
      aFocusCol, aReorderCol: TColor);
    procedure HandleNavAction(Sender: TObject; aAction: TNavAction);
    procedure HandleDeviceChanged(Sender: TObject; aNewMode: TInputDeviceMode);
    procedure HandleFocusGuardChanged(Sender: TObject; aIsSuspended: Boolean);
    function GetCurrentItemsCount: Integer;
    function GetCurrentItem(aIdx: Integer): TLauncherItem;
    function GetGridCols: Integer;
    function GetGridVisibleRows: Integer;
    function ComputeBentoLayout(Cols: Integer; out TotalRows: Integer): TBentoPlacementArray;
    function FindSpatialNeighbor(const Placements: TBentoPlacementArray; CurrentIdx: Integer; Dir: TNavAction): Integer;
    procedure EnsureSelectedRowVisible;
    procedure CycleSelectedTileSize;
    procedure LoadApplicationIcon;
    procedure ReloadWallpaper;
    procedure OpenAddOrEditDialog(aEditSelected: Boolean);
    procedure DeleteSelectedWithConfirm;
    procedure OpenSettingsDialog;
    procedure CreateNewCategoryPrompt;
    procedure LaunchSelected;
    procedure CompleteDeferredMinimize(aFocusExternalWnd: PtrUInt);
    procedure RestoreLauncherToForeground;
    procedure HandleActivateSignalIfPresent;
    procedure FinishExternalAppSession(aRestoreWindow: Boolean);
    procedure OpenExternalVirtualKeyboard;
    procedure KillRunningExternalApp;
    function GetSleepTimerRemainingSec: Int64;
    function FormatSleepTimerValue: string;
    procedure CycleSleepTimerPreset(Delta: Integer);
    procedure CancelSleepTimer;
    procedure ExecutePowerChoice(aIdx: Integer);
    procedure ShowToast(const AMsg: string; AIsError: Boolean = True; ADurationMs: QWord = 5500);
    procedure DrawToastOverlay(aCanvas: TCanvas; aW, aH: Integer);
    procedure DrawBottomHints(aCanvas: TCanvas; aW, aH: Integer);
    procedure DrawPowerOverlay(aCanvas: TCanvas; aW, aH: Integer);
    procedure DrawLaunchingOverlay(aCanvas: TCanvas; aW, aH: Integer);
  end;

var
  MainForm: TMainForm;

implementation

{$R *.lfm}

// Responsive 10-foot UI scale factor normalized to 1080p (0.67x at 720p, 1.0x at 1080p, 2.0x at 4K).
function TMainForm.GetUiScale: Double;
var
  RefH: Integer;
begin
  RefH := 0;
  if Assigned(PaintBoxUI) then RefH := PaintBoxUI.Height;
  if RefH <= 0 then RefH := ClientHeight;
  if RefH <= 0 then RefH := 1080;
  Result := RefH / 1080.0;
  if Result < 0.65 then Result := 0.65
  else if Result > 2.50 then Result := 2.50;
end;

function TMainForm.Sc(aPx: Integer): Integer;
begin
  Result := Round(aPx * GetUiScale);
end;

function TMainForm.ScF(aFontPt: Integer): Integer;
begin
  Result := Round(aFontPt * GetUiScale);
  if Result < 8 then Result := 8;
end;

function TMainForm.BlendRgbColor(aColA, aColB: TColor; aWeightA: Double): TColor;
var
  R1, G1, B1, R2, G2, B2: Byte;
  W1, W2: Double;
  RR, GG, BB: Integer;
begin
  W1 := aWeightA;
  if W1 < 0.0 then W1 := 0.0
  else if W1 > 1.0 then W1 := 1.0;
  W2 := 1.0 - W1;
  RedGreenBlue(ColorToRGB(aColA), R1, G1, B1);
  RedGreenBlue(ColorToRGB(aColB), R2, G2, B2);
  RR := Round(R1 * W1 + R2 * W2);
  GG := Round(G1 * W1 + G2 * W2);
  BB := Round(B1 * W1 + B2 * W2);
  if RR < 0 then RR := 0 else if RR > 255 then RR := 255;
  if GG < 0 then GG := 0 else if GG > 255 then GG := 255;
  if BB < 0 then BB := 0 else if BB > 255 then BB := 255;
  Result := RGBToColor(Byte(RR), Byte(GG), Byte(BB));
end;

procedure TMainForm.PlaySfx(aKind: TUISoundKind);
begin
  if Assigned(FConfig) and FConfig.Settings.UiSoundsEnabled then
    PlayUiSound(aKind, True);
end;

procedure TMainForm.ResetScrollAndFocusAnim(aSnapScroll: Boolean);
var
  RowStep: Integer;
begin
  RowStep := GetTileSize + GetTileGap;
  FTargetScrollY := FScrollRow * RowStep;
  if aSnapScroll then
  begin
    FScrollOffsetY := FTargetScrollY;
    FFocusZoom := 1.0;
    FLastFocusedTileIdx := FSelectedTileIndex;
  end
  else if FSelectedTileIndex <> FLastFocusedTileIdx then
  begin
    FFocusZoom := 1.0;
    FLastFocusedTileIdx := FSelectedTileIndex;
  end;
  FLastAnimTick := GetTickCount64;
  if Assigned(FAnimTimer) and (not FAnimTimer.Enabled) then
    FAnimTimer.Enabled := True;
end;

procedure TMainForm.AnimTimerTimer(Sender: TObject);
const
  TARGET_FOCUS_ZOOM = 1.06;
var
  NowTick: QWord;
  Dt, ScrollAlpha, ZoomAlpha, TargetZoom: Double;
  IsMoving, NeedRepaint: Boolean;
begin
  if (not Visible) or (WindowState = wsMinimized) or
     FPendingMinimize or (Screen.ActiveForm <> Self) or
     (Assigned(FInputMgr) and FInputMgr.ExternalAppRunning) then
  begin
    FLastAnimTick := GetTickCount64;
    Exit;
  end;

  NowTick := GetTickCount64;
  if (FLastAnimTick = 0) or (NowTick <= FLastAnimTick) then
    Dt := 0.016
  else
  begin
    Dt := (NowTick - FLastAnimTick) / 1000.0;
    if Dt > 0.08 then Dt := 0.08;
  end;
  FLastAnimTick := NowTick;

  IsMoving := False;
  NeedRepaint := False;

  // 1. Smooth vertical scroll interpolation (exponential ease-out)
  if Abs(FTargetScrollY - FScrollOffsetY) > 0.45 then
  begin
    ScrollAlpha := 1.0 - Exp(-14.0 * Dt);
    FScrollOffsetY := FScrollOffsetY + (FTargetScrollY - FScrollOffsetY) * ScrollAlpha;
    if Abs(FTargetScrollY - FScrollOffsetY) <= 0.45 then
      FScrollOffsetY := FTargetScrollY;
    IsMoving := True;
    NeedRepaint := True;
  end
  else
    FScrollOffsetY := FTargetScrollY;

  // 2. Smooth console-style tile focus zoom easing
  if FFocusOnTabs or FShowPowerOverlay then
    TargetZoom := 1.0
  else
    TargetZoom := TARGET_FOCUS_ZOOM;

  if Abs(TargetZoom - FFocusZoom) > 0.0015 then
  begin
    ZoomAlpha := 1.0 - Exp(-16.0 * Dt);
    FFocusZoom := FFocusZoom + (TargetZoom - FFocusZoom) * ZoomAlpha;
    if Abs(TargetZoom - FFocusZoom) <= 0.0015 then
      FFocusZoom := TargetZoom;
    IsMoving := True;
    NeedRepaint := True;
  end
  else
    FFocusZoom := TargetZoom;

  // 3. Gentle breathing accent glow on the focused tile (throttled ~22fps when idle to keep CPU low)
  if (not FFocusOnTabs) and (not FShowPowerOverlay) then
  begin
    FGlowPhase := FGlowPhase + Dt * 2.4;
    if FGlowPhase > 2.0 * Pi then
      FGlowPhase := FGlowPhase - 2.0 * Pi;
    if IsMoving or (NowTick - FLastGlowRepaintTick >= 45) then
    begin
      FLastGlowRepaintTick := NowTick;
      NeedRepaint := True;
    end;
  end;

  if NeedRepaint then
    PaintBoxUI.Invalidate;
end;

function TMainForm.GetTileSize: Integer;
var
  BaseSz: Integer;
begin
  BaseSz := 232;
  if Assigned(FConfig) then
  begin
    if FConfig.Settings.TileScale = 'small' then BaseSz := 192
    else if FConfig.Settings.TileScale = 'large' then BaseSz := 276;
  end;
  Result := Sc(BaseSz);
  if Result < 112 then Result := 112;
end;

function TMainForm.GetTileGap: Integer;
var
  BaseGp: Integer;
begin
  BaseGp := 28;
  if Assigned(FConfig) then
  begin
    if FConfig.Settings.TileScale = 'small' then BaseGp := 22
    else if FConfig.Settings.TileScale = 'large' then BaseGp := 32;
  end;
  Result := Sc(BaseGp);
  if Result < 12 then Result := 12;
end;

function TMainForm.GetTileIconSize: Integer;
var
  BaseIc: Integer;
begin
  BaseIc := 116;
  if Assigned(FConfig) then
  begin
    if FConfig.Settings.TileScale = 'small' then BaseIc := 96
    else if FConfig.Settings.TileScale = 'large' then BaseIc := 140;
  end;
  Result := Sc(BaseIc);
  if Result < 56 then Result := 56;
end;

function TMainForm.GetGridStartX: Integer;
begin
  Result := Sc(64);
end;

function TMainForm.GetGridStartY: Integer;
begin
  if Length(FSubmenuStack) > 0 then
    Result := Sc(184)
  else
    Result := Sc(158);
end;

function TMainForm.GetTileGlassBitmap(ColSpan, RowSpan: Integer): TBitmap;
begin
  if (ColSpan >= 2) and (RowSpan >= 2) then Result := FTileGlass2x2
  else if ColSpan >= 2 then Result := FTileGlass2x1
  else if RowSpan >= 2 then Result := FTileGlass1x2
  else Result := FTileGlass1x1;
end;

procedure TMainForm.RebuildTileGlassIfNeeded;
var
  WantSz, WantGp, DoubleSz, ScaleKey, RadTile, RadBtn, RadOvl: Integer;
begin
  WantSz := GetTileSize;
  WantGp := GetTileGap;
  ScaleKey := Sc(100);
  DoubleSz := WantSz * 2 + WantGp;
  if (FTileGlass1x1 = nil) or (FTileGlassSize <> WantSz) or (FTileGlassScaleKey <> ScaleKey) then
  begin
    RadTile := Sc(22);
    if RadTile < 10 then RadTile := 10;
    RadBtn := Sc(10);
    if RadBtn < 6 then RadBtn := 6;
    RadOvl := Sc(20);
    if RadOvl < 12 then RadOvl := 12;

    FreeAndNil(FTileGlass1x1);
    FreeAndNil(FTileGlass2x1);
    FreeAndNil(FTileGlass1x2);
    FreeAndNil(FTileGlass2x2);
    FreeAndNil(FTopBtnGlass);
    FreeAndNil(FOverlayGlass);
    FreeAndNil(FLaunchGlass);

    FTileGlass1x1 := CreateTranslucentRoundedBitmap(WantSz, WantSz, RadTile, RGBToColor(18, 18, 22), 62);
    FTileGlass2x1 := CreateTranslucentRoundedBitmap(DoubleSz, WantSz, RadTile, RGBToColor(18, 18, 22), 62);
    FTileGlass1x2 := CreateTranslucentRoundedBitmap(WantSz, DoubleSz, RadTile, RGBToColor(18, 18, 22), 62);
    FTileGlass2x2 := CreateTranslucentRoundedBitmap(DoubleSz, DoubleSz, RadTile, RGBToColor(18, 18, 22), 62);
    FTopBtnGlass := CreateTranslucentRoundedBitmap(Sc(128), Sc(40), RadBtn, RGBToColor(24, 24, 30), 60);
    FOverlayGlass := CreateTranslucentRoundedBitmap(Sc(560), Sc(500), RadOvl, RGBToColor(16, 16, 20), 86);
    FLaunchGlass := CreateTranslucentRoundedBitmap(Sc(560), Sc(176), RadOvl, RGBToColor(16, 16, 22), 88);

    FTileGlassSize := WantSz;
    FTileGlassScaleKey := ScaleKey;
    FTargetScrollY := FScrollRow * (WantSz + WantGp);
    FScrollOffsetY := FTargetScrollY;
  end;
end;

procedure TMainForm.ApplyTargetMonitorBounds;
var
  MonIdx: Integer;
  Mon: TMonitor;
begin
  if not Assigned(FConfig) then Exit;
  MonIdx := FConfig.Settings.TargetMonitorIndex;
  if (MonIdx >= 0) and (MonIdx < Screen.MonitorCount) then
  begin
    Mon := Screen.Monitors[MonIdx];
    FLastMonL := Mon.Left;
    FLastMonT := Mon.Top;
    FLastMonW := Mon.Width;
    FLastMonH := Mon.Height;
    if WindowState = wsFullScreen then
      WindowState := wsNormal;
    SetBounds(Mon.Left, Mon.Top, Mon.Width, Mon.Height);
    WindowState := wsFullScreen;
    SetBounds(Mon.Left, Mon.Top, Mon.Width, Mon.Height);
  end;
end;

// Generates an alpha-blended rounded rectangle bitmap for translucent UI cards.
// Caller owns the returned TBitmap (returns nil if dimensions are invalid).
function TMainForm.CreateTranslucentRoundedBitmap(aW, aH, aRadius: Integer; aCol: TColor; aAlphaPct: Integer): TBitmap;
var
  Img: TLazIntfImage;
  Desc: TRawImageDescription;
  X, Y, DX, DY, EffRadius, EffAlpha: Integer;
  Inside: Boolean;
  FPCol, TransCol: TFPColor;
  RCol, GCol, BCol: Byte;
begin
  Result := nil;
  if (aW <= 0) or (aH <= 0) then Exit;

  EffRadius := aRadius;
  if EffRadius < 0 then EffRadius := 0;
  EffAlpha := aAlphaPct;
  if EffAlpha < 0 then EffAlpha := 0
  else if EffAlpha > 100 then EffAlpha := 100;

  Result := TBitmap.Create;
  Img := nil;
  try
    try
      Img := TLazIntfImage.Create(0, 0);
      Desc.Init_BPP32_B8G8R8A8_BIO_TTB(aW, aH);
      Img.DataDescription := Desc;
      Img.CreateData;

      RedGreenBlue(ColorToRGB(aCol), RCol, GCol, BCol);
      FPCol.Red := RCol shl 8;
      FPCol.Green := GCol shl 8;
      FPCol.Blue := BCol shl 8;
      FPCol.Alpha := Round((EffAlpha / 100) * $FFFF);
      TransCol.Red := 0;
      TransCol.Green := 0;
      TransCol.Blue := 0;
      TransCol.Alpha := 0;

      for Y := 0 to aH - 1 do
        for X := 0 to aW - 1 do
        begin
          Inside := True;
          if EffRadius > 0 then
          begin
            if (X < EffRadius) and (Y < EffRadius) then
            begin DX := EffRadius - X; DY := EffRadius - Y; Inside := DX * DX + DY * DY <= EffRadius * EffRadius; end
            else if (X >= aW - EffRadius) and (Y < EffRadius) then
            begin DX := X - (aW - 1 - EffRadius); DY := EffRadius - Y; Inside := DX * DX + DY * DY <= EffRadius * EffRadius; end
            else if (X < EffRadius) and (Y >= aH - EffRadius) then
            begin DX := EffRadius - X; DY := Y - (aH - 1 - EffRadius); Inside := DX * DX + DY * DY <= EffRadius * EffRadius; end
            else if (X >= aW - EffRadius) and (Y >= aH - EffRadius) then
            begin DX := X - (aW - 1 - EffRadius); DY := Y - (aH - 1 - EffRadius); Inside := DX * DX + DY * DY <= EffRadius * EffRadius; end;
          end;

          if Inside then Img.Colors[X, Y] := FPCol
          else Img.Colors[X, Y] := TransCol;
        end;

      Result.LoadFromIntfImage(Img);
    finally
      Img.Free;
    end;
  except
    FreeAndNil(Result);
    raise;
  end;
end;

procedure TMainForm.DrawOutlinedText(aCanvas: TCanvas; aX, aY: Integer; const aText: string; aTextColor: TColor = clWhite);
begin
  aCanvas.Brush.Style := bsClear;
  aCanvas.Font.Color := clBlack;
  aCanvas.TextOut(aX - 1, aY, aText);
  aCanvas.TextOut(aX + 1, aY, aText);
  aCanvas.TextOut(aX, aY - 1, aText);
  aCanvas.TextOut(aX, aY + 1, aText);
  aCanvas.TextOut(aX + 1, aY + 1, aText);
  aCanvas.Font.Color := aTextColor;
  aCanvas.TextOut(aX, aY, aText);
end;

procedure TMainForm.DrawFolderCategoryIcon(aCanvas: TCanvas; const aIconR: TRect; const aIconKey: string; aAccentCol: TColor);
var
  TabR, BodyR: TRect;
  TagGlyph: string;
  IconW, PadX: Integer;
begin
  IconW := aIconR.Right - aIconR.Left;
  PadX := (IconW * 9) div 100;
  if PadX < 6 then PadX := 6;
  TabR := Rect(aIconR.Left + PadX, aIconR.Top + (IconW * 12) div 100, aIconR.Left + (IconW * 45) div 100, aIconR.Top + (IconW * 30) div 100);
  BodyR := Rect(aIconR.Left + PadX, aIconR.Top + (IconW * 22) div 100, aIconR.Right - PadX, aIconR.Bottom - PadX);

  aCanvas.Brush.Style := bsSolid;
  aCanvas.Brush.Color := aAccentCol;
  aCanvas.Pen.Style := psClear;
  aCanvas.RoundRect(TabR, Sc(8), Sc(8));
  aCanvas.RoundRect(BodyR, Sc(14), Sc(14));
  aCanvas.Pen.Style := psSolid;

  TagGlyph := 'DIR';
  if Pos('movies', aIconKey) > 0 then TagGlyph := 'MOVIE'
  else if Pos('series', aIconKey) > 0 then TagGlyph := 'TV'
  else if Pos('games', aIconKey) > 0 then TagGlyph := 'GAME'
  else if Pos('retro', aIconKey) > 0 then TagGlyph := 'EMU'
  else if Pos('music', aIconKey) > 0 then TagGlyph := 'MUS'
  else if Pos('sports', aIconKey) > 0 then TagGlyph := 'SPRT'
  else if Pos('kids', aIconKey) > 0 then TagGlyph := 'KIDS'
  else if Pos('social', aIconKey) > 0 then TagGlyph := 'CHAT'
  else if Pos('news', aIconKey) > 0 then TagGlyph := 'NEWS'
  else if Pos('photos', aIconKey) > 0 then TagGlyph := 'PHOTO'
  else if Pos('tools', aIconKey) > 0 then TagGlyph := 'TOOL';

  aCanvas.Font.Size := ScF(16);
  aCanvas.Font.Style := [fsBold];
  DrawOutlinedText(
    aCanvas,
    BodyR.Left + ((BodyR.Right - BodyR.Left) - aCanvas.TextWidth(TagGlyph)) div 2,
    BodyR.Top + ((BodyR.Bottom - BodyR.Top) - aCanvas.TextHeight(TagGlyph)) div 2,
    TagGlyph,
    clWhite
  );
end;

procedure TMainForm.FormCreate(Sender: TObject);
begin
  BorderStyle := bsNone;
  WindowState := wsFullScreen;
  Color := clBlack;
  KeyPreview := True;
  DoubleBuffered := True;

  // Seed user data directory (%APPDATA%\PlayOnTV on Windows, ~/.config/PlayOnTV on Linux)
  // with bundled assets and template launcher_config.json on first run
  FConfigFile := EnsureUserDataInitialized;
  if FileExists(GetActivateSignalFile) then
    DeleteFile(GetActivateSignalFile);
  LoadApplicationIcon;

  FConfig := TLauncherConfig.Create;
  if FConfig.LoadFromFile(FConfigFile) then
    I18n.LoadLanguage(FConfig.Settings.Language)
  else
  begin
    // Preserve an unreadable config file before regenerating defaults so user data is never lost
    if FileExists(FConfigFile) then
    begin
      if FileExists(FConfigFile + '.corrupt') then
        DeleteFile(FConfigFile + '.corrupt');
      RenameFile(FConfigFile, FConfigFile + '.corrupt');
    end;
    I18n.LoadLanguage('auto');
    FConfig.EnsureDefaults;
    FConfig.SaveToFile(FConfigFile);
  end;

  FWallpaper := TPicture.Create;
  ReloadWallpaper;

  // 62% opacity bitmaps for scalable Bento tiles (1x1, 2x1, 1x2, 2x2), header buttons, and overlays
  FTileGlass1x1 := nil;
  FTileGlass2x1 := nil;
  FTileGlass1x2 := nil;
  FTileGlass2x2 := nil;
  FTopBtnGlass := nil;
  FOverlayGlass := nil;
  FLaunchGlass := nil;
  FTileGlassSize := 0;
  FTileGlassScaleKey := 0;
  RebuildTileGlassIfNeeded;

  FActiveTabIndex := 0;
  FSelectedTileIndex := 0;
  FScrollRow := 0;
  FScrollOffsetY := 0.0;
  FTargetScrollY := 0.0;
  FFocusZoom := 1.06;
  FLastFocusedTileIdx := 0;
  FGlowPhase := 0.0;
  FLastAnimTick := GetTickCount64;
  FLastGlowRepaintTick := FLastAnimTick;
  FFocusOnTabs := False;
  FReorderMode := False;
  FRunningProcessPid := 0;
  FRunningCommandLine := '';
  FRunningSharedPwa := False;
  FRunningShellApp := False;
  FPendingMinimize := False;
  FLaunchingTitle := '';
  FLaunchAnimStep := 0;
  FExternalAppEverShown := False;
  FLauncherLeftForeground := False;
  SetLength(FPreLaunchWnds, 0);
  FTrackedExternalWnd := 0;
  FTrackedExternalPid := 0;
  FShellWndLostTick := 0;
  FLaunchTick := 0;
  FLastSharedCheckTick := 0;
  FLastMonL := 0;
  FLastMonT := 0;
  FLastMonW := 0;
  FLastMonH := 0;
  FRestoreReinforceCount := 0;
  FShowPowerOverlay := False;
  FPowerSelection := 0;
  if FConfig.Settings.ClockFormat24h then
    FClockText := FormatDateTime('hh:nn', Now)
  else
    FClockText := FormatDateTime('hh:nn am/pm', Now);
  FDateText := FormatDateTime('ddd dd mmm', Now);
  FNetConnected := IsNetworkConnected;
  FLastNetCheckTick := GetTickCount64;
  FLastGamepadConnected := False;
  FLastKeepAliveTick := GetTickCount64;
  FSleepTimerActive := False;
  FSleepTimerPresetIdx := 0;
  FSleepTimerEndTick := 0;
  FSleepTimerAction := paShutdown;
  FLastTimerDispSec := -1;

  FRestoreTimer := TTimer.Create(Self);
  FRestoreTimer.Enabled := False;
  FRestoreTimer.Interval := 220;
  FRestoreTimer.OnTimer := @RestoreTimerTimer;

  FAnimTimer := TTimer.Create(Self);
  FAnimTimer.Interval := 16;
  FAnimTimer.OnTimer := @AnimTimerTimer;
  FAnimTimer.Enabled := True;

  FInputMgr := TInputManager.Create(Self);
  FInputMgr.OnNavAction := @HandleNavAction;
  FInputMgr.OnDeviceChanged := @HandleDeviceChanged;
  FInputMgr.OnFocusGuardChanged := @HandleFocusGuardChanged;
  FLastGamepadConnected := FInputMgr.GamepadConnected;

  // Log startup and purge stale temporary cache files (>30 days)
  FToastMsg := '';
  FToastIsError := False;
  FToastExpireTick := 0;
  {$IFDEF WINDOWS}
  LogDiag('INFO', 'PlayOnTV started (Windows) | Config: ' + FConfigFile);
  {$ELSE}
  LogDiag('INFO', 'PlayOnTV started (Linux) | Config: ' + FConfigFile);
  {$ENDIF}
  CleanupOldTempCache(30);

  // Prevent OS screensaver and display sleep while PlayOnTV is running (when enabled)
  SetScreenSaverInhibit(FConfig.Settings.PreventScreenSleep);

  OnShow := @FormShow;
  OnActivate := @FormActivate;
  OnDeactivate := @FormDeactivate;
  OnWindowStateChange := @FormWindowStateChange;
end;

procedure TMainForm.FormShow(Sender: TObject);
begin
  ApplyTargetMonitorBounds;
  if CanFocus then SetFocus;
  FInputMgr.PausePolling(False);
end;

procedure TMainForm.FormDeactivate(Sender: TObject);
{$IFDEF WINDOWS}
var
  FgExtWnd: PtrUInt;
{$ENDIF}
begin
  if FVirtualKeyboardOpen then Exit;
  if FInputMgr.ExternalAppRunning or ProcessMonitorTimer.Enabled or
     Assigned(FRunningProcess) or FRunningShellApp or FRunningSharedPwa then
  begin
    if FPendingMinimize then
    begin
      {$IFDEF WINDOWS}
      if HandleAllocated then
        FgExtWnd := GetActiveExternalWindowIfTrackable(PtrUInt(Handle))
      else
        FgExtWnd := 0;
      if FgExtWnd <> 0 then
      begin
        if (FTrackedExternalWnd = 0) and (not IsWindowInSnapshot(FgExtWnd, FPreLaunchWnds)) then
        begin
          FTrackedExternalWnd := FgExtWnd;
          FTrackedExternalPid := GetWindowPid(FgExtWnd);
          FExternalAppEverShown := True;
          FShellWndLostTick := 0;
        end;
        CompleteDeferredMinimize(FgExtWnd);
      end;
      {$ELSE}
      CompleteDeferredMinimize(0);
      {$ENDIF}
    end
    else
      FLauncherLeftForeground := True;
  end;
end;

procedure TMainForm.FormActivate(Sender: TObject);
begin
  if (not FVirtualKeyboardOpen) and
     (not FPendingMinimize) and
     FLauncherLeftForeground and
     (WindowState <> wsMinimized) and
     (not (HandleAllocated and IsLauncherWindowMinimized(PtrUInt(Handle)))) and
     (FInputMgr.ExternalAppRunning or ProcessMonitorTimer.Enabled or Assigned(FRunningProcess) or FRunningShellApp or FRunningSharedPwa) and
     (GetTickCount64 - FLaunchTick >= 1500) then
  begin
    FinishExternalAppSession(True);
    Exit;
  end;
  if (Screen.ActiveForm = Self) and (not FVirtualKeyboardOpen) then
    FInputMgr.PausePolling(False);
end;

procedure TMainForm.FormWindowStateChange(Sender: TObject);
begin
  if WindowState = wsMinimized then
  begin
    if FInputMgr.ExternalAppRunning or ProcessMonitorTimer.Enabled or
       Assigned(FRunningProcess) or FRunningShellApp or FRunningSharedPwa then
    begin
      FPendingMinimize := False;
      FLauncherLeftForeground := True;
    end;
    Exit;
  end;

  if (not FPendingMinimize) and
     FLauncherLeftForeground and
     (not FVirtualKeyboardOpen) and
     (FInputMgr.ExternalAppRunning or ProcessMonitorTimer.Enabled or Assigned(FRunningProcess) or FRunningShellApp or FRunningSharedPwa) and
     (GetTickCount64 - FLaunchTick >= 1500) then
  begin
    FinishExternalAppSession(True);
  end;
end;

procedure TMainForm.FormDestroy(Sender: TObject);
begin
  // Halt all timers and release screensaver inhibition before tearing down resources
  if Assigned(ClockTimer) then ClockTimer.Enabled := False;
  if Assigned(ProcessMonitorTimer) then ProcessMonitorTimer.Enabled := False;
  if Assigned(FRestoreTimer) then FRestoreTimer.Enabled := False;
  if Assigned(FAnimTimer) then FAnimTimer.Enabled := False;
  SetScreenSaverInhibit(False);

  FreeAndNil(FRunningProcess);
  FreeAndNil(FInputMgr);
  FreeAndNil(FWallpaper);
  FreeAndNil(FTileGlass1x1);
  FreeAndNil(FTileGlass2x1);
  FreeAndNil(FTileGlass1x2);
  FreeAndNil(FTileGlass2x2);
  FreeAndNil(FTopBtnGlass);
  FreeAndNil(FOverlayGlass);
  FreeAndNil(FLaunchGlass);
  FreeAndNil(FConfig);
end;

procedure TMainForm.LoadApplicationIcon;
var
  IconFile: string;
  Pic: TPicture;
begin
  // 1. Prefer compiled project MAINICON resource (from PlayOnTV.ico via {$R *.res})
  if Application.Icon.Empty then
  begin
    try
      Application.Icon.LoadFromResourceName(HInstance, 'MAINICON');
    except
    end;
  end;

  // 2. Fallback to bundled PlayOnTV.ico on disk
  if Application.Icon.Empty then
  begin
    IconFile := FindBundledResourcePath('PlayOnTV.ico');
    if (IconFile <> '') and FileExists(IconFile) then
    begin
      try
        Application.Icon.LoadFromFile(IconFile);
      except
      end;
    end;
  end;

  // 3. Fallback to bundled/user assets/app_icon.png (crisp Linux Qt5/Qt6 & portable support)
  if Application.Icon.Empty then
  begin
    IconFile := ResolveAssetPath('assets/app_icon.png');
    if (IconFile <> '') and FileExists(IconFile) then
    begin
      Pic := TPicture.Create;
      try
        try
          Pic.LoadFromFile(IconFile);
          if (Pic.Graphic <> nil) and (not Pic.Graphic.Empty) then
            Application.Icon.Assign(Pic.Graphic);
        except
        end;
      finally
        Pic.Free;
      end;
    end;
  end;

  // 4. Sync between Application.Icon and MainForm.Icon (which also has embedded LFM Icon.Data)
  if not Application.Icon.Empty then
    Self.Icon.Assign(Application.Icon)
  else if not Self.Icon.Empty then
    Application.Icon.Assign(Self.Icon);
end;

procedure TMainForm.ReloadWallpaper;
var
  RelPath, Resolved: string;
begin
  FWallpaper.Clear;
  RelPath := Trim(FConfig.Settings.WallpaperPath);
  if RelPath = '' then Exit;

  Resolved := ResolveAssetPath(RelPath);
  if Resolved <> '' then
  try
    FWallpaper.LoadFromFile(Resolved);
  except
    FWallpaper.Clear;
  end;
end;

procedure TMainForm.ClockTimerTimer(Sender: TObject);
var
  NowStr, DateStr: string;
  NowTick: QWord;
  NeedPaint, NewNet, NewPad: Boolean;
  RemSec: Int64;
  TimerAct: TPowerAction;
begin
  HandleActivateSignalIfPresent;
  NeedPaint := False;
  NowTick := GetTickCount64;

  // Auto-dismiss transient on-screen toast notification once expired
  if (FToastMsg <> '') and (NowTick >= FToastExpireTick) then
  begin
    FToastMsg := '';
    NeedPaint := True;
  end;

  // Periodically reset OS screensaver/DPMS idle timer & verify D-Bus lock while PlayOnTV is active
  if NowTick - FLastKeepAliveTick >= 25000 then
  begin
    FLastKeepAliveTick := NowTick;
    if FConfig.Settings.PreventScreenSleep then
      PulseScreenSaverKeepAlive;
  end;

  // Tick scheduled sleep / power-off timer and trigger action when countdown expires
  if FSleepTimerActive then
  begin
    RemSec := GetSleepTimerRemainingSec;
    if RemSec <= 0 then
    begin
      TimerAct := FSleepTimerAction;
      CancelSleepTimer;
      // Gracefully close any running PWA / external app before sleep or shutdown
      if Assigned(FRunningProcess) or FRunningSharedPwa or FRunningShellApp then
        KillRunningExternalApp;
      ExecuteSystemPower(TimerAct);
      if TimerAct = paSleep then
        SetScreenSaverInhibit(FConfig.Settings.PreventScreenSleep);
      PaintBoxUI.Invalidate;
      Exit;
    end;
    if (RemSec <= 60) or ((RemSec div 60) <> (FLastTimerDispSec div 60)) or FShowPowerOverlay then
      NeedPaint := True;
    FLastTimerDispSec := RemSec;
  end;

  if FConfig.Settings.ClockFormat24h then
    NowStr := FormatDateTime('hh:nn', Now)
  else
    NowStr := FormatDateTime('hh:nn am/pm', Now);
  if NowStr <> FClockText then
  begin
    FClockText := NowStr;
    NeedPaint := True;
  end;

  DateStr := FormatDateTime('ddd dd mmm', Now);
  if DateStr <> FDateText then
  begin
    FDateText := DateStr;
    NeedPaint := True;
  end;

  if FConfig.Settings.ShowHeaderStatus then
  begin
    if NowTick - FLastNetCheckTick >= 15000 then
    begin
      FLastNetCheckTick := NowTick;
      NewNet := IsNetworkConnected;
      if NewNet <> FNetConnected then
      begin
        FNetConnected := NewNet;
        NeedPaint := True;
      end;
    end;

    NewPad := FInputMgr.GamepadConnected;
    if NewPad <> FLastGamepadConnected then
    begin
      FLastGamepadConnected := NewPad;
      NeedPaint := True;
    end;
  end;

  if NeedPaint then
    PaintBoxUI.Invalidate;
end;

procedure TMainForm.FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if FPendingMinimize and ((Key = VK_ESCAPE) or (Key = VK_BACK)) then
  begin
    Key := 0;
    KillRunningExternalApp;
    Exit;
  end;
  FInputMgr.HandleFormKeyDown(Key, Shift);
end;

procedure TMainForm.HandleDeviceChanged(Sender: TObject; aNewMode: TInputDeviceMode);
begin
  PaintBoxUI.Invalidate;
end;

procedure TMainForm.HandleFocusGuardChanged(Sender: TObject; aIsSuspended: Boolean);
begin
  PaintBoxUI.Invalidate;
end;

function TMainForm.GetCurrentItemsCount: Integer;
begin
  if Length(FSubmenuStack) > 0 then
    Result := Length(FSubmenuStack[High(FSubmenuStack)].Children)
  else if (FActiveTabIndex >= 0) and (FActiveTabIndex < Length(FConfig.Tabs)) then
    Result := Length(FConfig.Tabs[FActiveTabIndex].Items)
  else
    Result := 0;
end;

function TMainForm.GetCurrentItem(aIdx: Integer): TLauncherItem;
begin
  if Length(FSubmenuStack) > 0 then
    Result := FSubmenuStack[High(FSubmenuStack)].Children[aIdx]
  else
    Result := FConfig.Tabs[FActiveTabIndex].Items[aIdx];
end;

function TMainForm.GetGridCols: Integer;
var
  TileSz, TileGp: Integer;
begin
  TileSz := GetTileSize;
  TileGp := GetTileGap;
  Result := (PaintBoxUI.Width - GetGridStartX * 2 + TileGp) div (TileSz + TileGp);
  if Result < 1 then Result := 1;
end;

function TMainForm.GetGridVisibleRows: Integer;
var
  StartY, AvailH, TileSz, TileGp: Integer;
begin
  TileSz := GetTileSize;
  TileGp := GetTileGap;
  StartY := GetGridStartY;
  AvailH := PaintBoxUI.Height - StartY - Sc(62);
  Result := (AvailH + TileGp) div (TileSz + TileGp);
  if Result < 1 then Result := 1;
end;

function TMainForm.ComputeBentoLayout(Cols: Integer; out TotalRows: Integer): TBentoPlacementArray;
var
  Occupied: array of array of Boolean;
  TotalItems, I, C, R, CS, RS, DR, DC, NeedRows, OldLen, RowIdx: Integer;
  Fits, Placed: Boolean;
  Item: TLauncherItem;

  procedure EnsureGridRows(CountNeeded: Integer);
  var
    K, J: Integer;
  begin
    if CountNeeded <= Length(Occupied) then Exit;
    OldLen := Length(Occupied);
    SetLength(Occupied, CountNeeded);
    for K := OldLen to CountNeeded - 1 do
    begin
      SetLength(Occupied[K], Cols);
      for J := 0 to Cols - 1 do
        Occupied[K][J] := False;
    end;
  end;

begin
  if Cols < 1 then Cols := 1;
  TotalItems := GetCurrentItemsCount;
  SetLength(Result, TotalItems + 1);
  SetLength(Occupied, 0);
  TotalRows := 1;

  for I := 0 to TotalItems do
  begin
    if I < TotalItems then
    begin
      Item := GetCurrentItem(I);
      GetTileSpan(Item.TileSize, CS, RS);
      if CS > Cols then CS := Cols;
    end
    else
    begin
      CS := 1;
      RS := 1;
    end;

    Placed := False;
    R := 0;
    while not Placed do
    begin
      NeedRows := R + RS;
      EnsureGridRows(NeedRows);
      for C := 0 to Cols - CS do
      begin
        Fits := True;
        for DR := 0 to RS - 1 do
        begin
          for DC := 0 to CS - 1 do
          begin
            if Occupied[R + DR][C + DC] then
            begin
              Fits := False;
              Break;
            end;
          end;
          if not Fits then Break;
        end;

        if Fits then
        begin
          for DR := 0 to RS - 1 do
            for DC := 0 to CS - 1 do
              Occupied[R + DR][C + DC] := True;

          Result[I].Index := I;
          Result[I].Col := C;
          Result[I].Row := R;
          Result[I].ColSpan := CS;
          Result[I].RowSpan := RS;
          Result[I].IsAddTile := (I = TotalItems);
          RowIdx := R + RS;
          if RowIdx > TotalRows then TotalRows := RowIdx;
          Placed := True;
          Break;
        end;
      end;
      if not Placed then Inc(R);
    end;
  end;
end;

function TMainForm.FindSpatialNeighbor(const Placements: TBentoPlacementArray;
  CurrentIdx: Integer; Dir: TNavAction): Integer;
var
  Cur, Cand: TBentoPlacement;
  I, BestIdx: Integer;
  CurCx, CurCy, CandCx, CandCy, PrimaryDist, SecondaryDist, Score, BestScore: Double;
  HasOverlap: Boolean;
begin
  Result := CurrentIdx;
  if (CurrentIdx < 0) or (CurrentIdx > High(Placements)) then Exit;
  Cur := Placements[CurrentIdx];

  if (Dir = naUp) and (Cur.Row = 0) then
    Exit(-1);

  CurCx := Cur.Col + Cur.ColSpan * 0.5;
  CurCy := Cur.Row + Cur.RowSpan * 0.5;
  BestIdx := CurrentIdx;
  BestScore := 1.0e18;

  for I := 0 to High(Placements) do
  begin
    if I = CurrentIdx then Continue;
    Cand := Placements[I];
    CandCx := Cand.Col + Cand.ColSpan * 0.5;
    CandCy := Cand.Row + Cand.RowSpan * 0.5;

    case Dir of
      naRight:
        begin
          if Cand.Col < Cur.Col + Cur.ColSpan then Continue;
          PrimaryDist := Cand.Col - (Cur.Col + Cur.ColSpan);
          SecondaryDist := Abs(CandCy - CurCy);
          HasOverlap := (Cand.Row < Cur.Row + Cur.RowSpan) and (Cand.Row + Cand.RowSpan > Cur.Row);
        end;
      naLeft:
        begin
          if Cand.Col + Cand.ColSpan > Cur.Col then Continue;
          PrimaryDist := Cur.Col - (Cand.Col + Cand.ColSpan);
          SecondaryDist := Abs(CandCy - CurCy);
          HasOverlap := (Cand.Row < Cur.Row + Cur.RowSpan) and (Cand.Row + Cand.RowSpan > Cur.Row);
        end;
      naDown:
        begin
          if Cand.Row < Cur.Row + Cur.RowSpan then Continue;
          PrimaryDist := Cand.Row - (Cur.Row + Cur.RowSpan);
          SecondaryDist := Abs(CandCx - CurCx);
          HasOverlap := (Cand.Col < Cur.Col + Cur.ColSpan) and (Cand.Col + Cand.ColSpan > Cur.Col);
        end;
      naUp:
        begin
          if Cand.Row + Cand.RowSpan > Cur.Row then Continue;
          PrimaryDist := Cur.Row - (Cand.Row + Cand.RowSpan);
          SecondaryDist := Abs(CandCx - CurCx);
          HasOverlap := (Cand.Col < Cur.Col + Cur.ColSpan) and (Cand.Col + Cand.ColSpan > Cur.Col);
        end;
      else
        Continue;
    end;

    if HasOverlap then
      Score := PrimaryDist * 10.0 + SecondaryDist * 2.0
    else
      Score := 1000.0 + PrimaryDist * 10.0 + SecondaryDist * 5.0;

    if Score < BestScore then
    begin
      BestScore := Score;
      BestIdx := I;
    end;
  end;

  Result := BestIdx;
end;

procedure TMainForm.EnsureSelectedRowVisible;
var
  Cols, VisRows, TotalRows: Integer;
  Placements: TBentoPlacementArray;
  P: TBentoPlacement;
begin
  Cols := GetGridCols;
  VisRows := GetGridVisibleRows;
  Placements := ComputeBentoLayout(Cols, TotalRows);
  if Length(Placements) = 0 then Exit;
  if FSelectedTileIndex < 0 then FSelectedTileIndex := 0;
  if FSelectedTileIndex > High(Placements) then FSelectedTileIndex := High(Placements);

  P := Placements[FSelectedTileIndex];
  if P.Row < FScrollRow then
    FScrollRow := P.Row
  else if P.Row + P.RowSpan > FScrollRow + VisRows then
    FScrollRow := P.Row + P.RowSpan - VisRows;
  if FScrollRow < 0 then FScrollRow := 0;
  ResetScrollAndFocusAnim(False);
end;

procedure TMainForm.CycleSelectedTileSize;
var
  Item: TLauncherItem;
begin
  if FFocusOnTabs or FReorderMode then Exit;
  if (FSelectedTileIndex < 0) or (FSelectedTileIndex >= GetCurrentItemsCount) then Exit;
  Item := GetCurrentItem(FSelectedTileIndex);
  Item.TileSize := CycleTileSize(Item.TileSize, 1);
  Item.InvalidateCachedIcon;
  FConfig.SaveToFile(FConfigFile);
  PlaySfx(uskSelect);
  EnsureSelectedRowVisible;
  PaintBoxUI.Invalidate;
end;

function TMainForm.GetSleepTimerRemainingSec: Int64;
var
  NowTick: QWord;
begin
  if not FSleepTimerActive then Exit(0);
  NowTick := GetTickCount64;
  if NowTick >= FSleepTimerEndTick then
    Result := 0
  else
    Result := Int64((FSleepTimerEndTick - NowTick + 999) div 1000);
end;

function TMainForm.FormatSleepTimerValue: string;
var
  RemSec, RemMin: Int64;
  ActStr: string;
begin
  if not FSleepTimerActive then
    Exit(I18n.T('main.powerTimerOff'));
  RemSec := GetSleepTimerRemainingSec;
  RemMin := (RemSec + 59) div 60;
  if RemMin < 1 then RemMin := 1;
  if FSleepTimerAction = paSleep then
    ActStr := I18n.T('main.powerTimerActSleep')
  else
    ActStr := I18n.T('main.powerTimerActOff');
  Result := I18n.Fmt('main.powerTimerPreset', ['action', ActStr, 'min', IntToStr(RemMin)]);
end;

// Cycles through scheduled power presets:
// 0 = Off, 1..4 = Power Off (30/60/90/120 min), 5..7 = Standby (30/60/90 min).
procedure TMainForm.CycleSleepTimerPreset(Delta: Integer);
const
  PRESET_COUNT = 8;
  PRESET_MINS: array[0..PRESET_COUNT - 1] of Integer = (0, 30, 60, 90, 120, 30, 60, 90);
var
  Mins: Integer;
begin
  FSleepTimerPresetIdx := (FSleepTimerPresetIdx + Delta + PRESET_COUNT) mod PRESET_COUNT;
  Mins := PRESET_MINS[FSleepTimerPresetIdx];
  if Mins <= 0 then
  begin
    CancelSleepTimer;
    Exit;
  end;
  if FSleepTimerPresetIdx >= 5 then
    FSleepTimerAction := paSleep
  else
    FSleepTimerAction := paShutdown;
  FSleepTimerEndTick := GetTickCount64 + QWord(Mins) * 60000;
  FSleepTimerActive := True;
  FLastTimerDispSec := Int64(Mins) * 60;
end;

procedure TMainForm.CancelSleepTimer;
begin
  FSleepTimerActive := False;
  FSleepTimerPresetIdx := 0;
  FSleepTimerEndTick := 0;
  FLastTimerDispSec := -1;
end;

procedure TMainForm.ExecutePowerChoice(aIdx: Integer);
begin
  case aIdx of
    0: Close;
    1:
      begin
        FShowPowerOverlay := False;
        PaintBoxUI.Invalidate;
        ExecuteSystemPower(paSleep);
        // Re-arm screensaver inhibition after waking from standby
        SetScreenSaverInhibit(FConfig.Settings.PreventScreenSleep);
      end;
    2: ExecuteSystemPower(paReboot);
    3: ExecuteSystemPower(paShutdown);
    4: CycleSleepTimerPreset(1);
    else FShowPowerOverlay := False;
  end;
end;

procedure TMainForm.DeleteSelectedWithConfirm;
var
  Item: TLauncherItem;
begin
  if (FSelectedTileIndex < 0) or (FSelectedTileIndex >= GetCurrentItemsCount) then Exit;
  Item := GetCurrentItem(FSelectedTileIndex);
  FInputMgr.PausePolling(True);
  try
    if ShowMessage10FootDialog(
         Self,
         I18n.T('main.removeTitle'),
         I18n.Fmt('main.removeConfirm', ['title', Item.Title]),
         mtConfirmation, True
       ) then
    begin
      if Length(FSubmenuStack) > 0 then
        FSubmenuStack[High(FSubmenuStack)].RemoveChild(FSelectedTileIndex)
      else
        FConfig.Tabs[FActiveTabIndex].RemoveItem(FSelectedTileIndex);
      if FSelectedTileIndex > 0 then Dec(FSelectedTileIndex);
      FConfig.SaveToFile(FConfigFile);
    end;
  finally
    FInputMgr.PausePolling(False);
    if CanFocus then SetFocus;
    PaintBoxUI.Invalidate;
  end;
end;

procedure TMainForm.OpenAddOrEditDialog(aEditSelected: Boolean);
var
  Item: TLauncherItem;
  IsNew, DeleteReq: Boolean;
begin
  IsNew := not aEditSelected;
  if aEditSelected and (FSelectedTileIndex < GetCurrentItemsCount) then
    Item := GetCurrentItem(FSelectedTileIndex)
  else
  begin
    Item := nil;
    IsNew := True;
  end;

  FInputMgr.PausePolling(True);
  try
    if ShowItemEditorDialog(Self, Item, IsNew, DeleteReq) then
    begin
      if DeleteReq then
      begin
        if Length(FSubmenuStack) > 0 then
          FSubmenuStack[High(FSubmenuStack)].RemoveChild(FSelectedTileIndex)
        else
          FConfig.Tabs[FActiveTabIndex].RemoveItem(FSelectedTileIndex);
        if FSelectedTileIndex > 0 then Dec(FSelectedTileIndex);
      end
      else if IsNew and Assigned(Item) then
      begin
        if Length(FSubmenuStack) > 0 then
          FSubmenuStack[High(FSubmenuStack)].AddChild(Item)
        else
          FConfig.Tabs[FActiveTabIndex].AddItem(Item);
      end;
      FConfig.SaveToFile(FConfigFile);
    end;
  finally
    FInputMgr.PausePolling(False);
    if CanFocus then SetFocus;
    PaintBoxUI.Invalidate;
  end;
end;

procedure TMainForm.OpenSettingsDialog;
begin
  FReorderMode := False;
  FInputMgr.PausePolling(True);
  try
    if ShowSettingsAndTabsDialog(Self, FConfig) then
    begin
      // Reset submenu stack and clamp indices in case tabs/tiles were deleted or restored from backup
      SetLength(FSubmenuStack, 0);
      I18n.LoadLanguage(FConfig.Settings.Language);
      ReloadWallpaper;
      RebuildTileGlassIfNeeded;
      ApplyTargetMonitorBounds;
      if FActiveTabIndex >= Length(FConfig.Tabs) then
        FActiveTabIndex := High(FConfig.Tabs);
      if FActiveTabIndex < 0 then
        FActiveTabIndex := 0;
      if FSelectedTileIndex > GetCurrentItemsCount then
        FSelectedTileIndex := 0;
      FScrollRow := 0;
      ResetScrollAndFocusAnim(True);
      FConfig.SaveToFile(FConfigFile);
      SetScreenSaverInhibit(FConfig.Settings.PreventScreenSleep);
    end;
  finally
    FInputMgr.PausePolling(False);
    if CanFocus then SetFocus;
    PaintBoxUI.Invalidate;
  end;
end;

procedure TMainForm.CreateNewCategoryPrompt;
var
  NewName: string;
begin
  NewName := '';
  FInputMgr.PausePolling(True);
  try
    if ShowVirtualKeyboardDialog(Self, I18n.T('main.newCategoryPrompt'), NewName) then
    begin
      NewName := Trim(NewName);
      if NewName <> '' then
      begin
        FConfig.AddTab(NewName);
        FActiveTabIndex := High(FConfig.Tabs);
        SetLength(FSubmenuStack, 0);
        FSelectedTileIndex := 0;
        FConfig.SaveToFile(FConfigFile);
      end;
    end;
  finally
    FInputMgr.PausePolling(False);
    if CanFocus then SetFocus;
    PaintBoxUI.Invalidate;
  end;
end;

procedure TMainForm.HandleNavAction(Sender: TObject; aAction: TNavAction);
var
  Cols, TotalItems, TotalRows, NewIdx, TargetTabIdx: Integer;
  MovedItem: TLauncherItem;
  Placements: TBentoPlacementArray;
begin
  if aAction = naKillExternalApp then
  begin
    KillRunningExternalApp;
    Exit;
  end;

  if aAction = naReturnToLauncher then
  begin
    FinishExternalAppSession(True);
    Exit;
  end;

  if aAction = naVirtualKeyboard then
  begin
    if (Assigned(FRunningProcess) and FRunningProcess.Running) or FRunningSharedPwa or FRunningShellApp then
      OpenExternalVirtualKeyboard;
    Exit;
  end;

  if FShowPowerOverlay then
  begin
    case aAction of
      naUp: begin FPowerSelection := (FPowerSelection + 5) mod 6; PlaySfx(uskNav); end;
      naDown: begin FPowerSelection := (FPowerSelection + 1) mod 6; PlaySfx(uskNav); end;
      naLeft:
        begin
          if FPowerSelection = 4 then
            CycleSleepTimerPreset(-1)
          else
            FPowerSelection := (FPowerSelection + 5) mod 6;
          PlaySfx(uskNav);
        end;
      naRight:
        begin
          if FPowerSelection = 4 then
            CycleSleepTimerPreset(1)
          else
            FPowerSelection := (FPowerSelection + 1) mod 6;
          PlaySfx(uskNav);
        end;
      naBack, naPowerOpt5: begin FShowPowerOverlay := False; PlaySfx(uskBack); end;
      naConfirm: begin PlaySfx(uskSelect); ExecutePowerChoice(FPowerSelection); end;
      naPowerOpt0: begin PlaySfx(uskSelect); ExecutePowerChoice(0); end;
      naPowerOpt1: begin PlaySfx(uskSelect); ExecutePowerChoice(1); end;
      naPowerOpt2: begin PlaySfx(uskSelect); ExecutePowerChoice(2); end;
      naPowerOpt3: begin PlaySfx(uskSelect); ExecutePowerChoice(3); end;
      naPowerOpt4:
        begin
          FPowerSelection := 4;
          CycleSleepTimerPreset(1);
          PlaySfx(uskNav);
        end;
    end;
    PaintBoxUI.Invalidate;
    Exit;
  end;

  // Allow Esc / B to cancel an imminent sleep or shutdown timer during its final 60 seconds
  if (aAction = naBack) and FSleepTimerActive and (GetSleepTimerRemainingSec <= 60) then
  begin
    CancelSleepTimer;
    PlaySfx(uskBack);
    PaintBoxUI.Invalidate;
    Exit;
  end;

  Cols := GetGridCols;
  TotalItems := GetCurrentItemsCount;

  if FFocusOnTabs then
  begin
    if FReorderMode then
    begin
      case aAction of
        naLeft, naPrevTab:
          if FActiveTabIndex > 0 then
          begin
            FConfig.MoveTab(FActiveTabIndex, FActiveTabIndex - 1);
            Dec(FActiveTabIndex);
            FConfig.SaveToFile(FConfigFile);
            PlaySfx(uskNav);
          end;
        naRight, naNextTab:
          if FActiveTabIndex < High(FConfig.Tabs) then
          begin
            FConfig.MoveTab(FActiveTabIndex, FActiveTabIndex + 1);
            Inc(FActiveTabIndex);
            FConfig.SaveToFile(FConfigFile);
            PlaySfx(uskNav);
          end;
        naConfirm, naBack, naReorder, naDown:
          begin
            FReorderMode := False;
            PlaySfx(uskBack);
          end;
      end;
      PaintBoxUI.Invalidate;
      Exit;
    end;

    case aAction of
      naLeft, naPrevTab:
        if Length(FConfig.Tabs) > 0 then
        begin
          FActiveTabIndex := (FActiveTabIndex - 1 + Length(FConfig.Tabs)) mod Length(FConfig.Tabs);
          SetLength(FSubmenuStack, 0);
          FSelectedTileIndex := 0;
          FScrollRow := 0;
          ResetScrollAndFocusAnim(True);
          PlaySfx(uskTab);
        end;
      naRight, naNextTab:
        if Length(FConfig.Tabs) > 0 then
        begin
          FActiveTabIndex := (FActiveTabIndex + 1) mod Length(FConfig.Tabs);
          SetLength(FSubmenuStack, 0);
          FSelectedTileIndex := 0;
          FScrollRow := 0;
          ResetScrollAndFocusAnim(True);
          PlaySfx(uskTab);
        end;
      naReorder:
        if Length(FConfig.Tabs) > 1 then
        begin
          FReorderMode := True;
          PlaySfx(uskSelect);
        end;
      naDown, naConfirm:
        begin
          FFocusOnTabs := False;
          FFocusZoom := 1.0;
          PlaySfx(uskNav);
        end;
      naBack:
        begin
          FFocusOnTabs := False;
          FFocusZoom := 1.0;
          PlaySfx(uskBack);
        end;
      naNewCategory:
        begin
          PlaySfx(uskSelect);
          CreateNewCategoryPrompt;
        end;
      naSettings:
        begin
          PlaySfx(uskSelect);
          OpenSettingsDialog;
        end;
      naPowerMenu:
        begin
          FShowPowerOverlay := True;
          FPowerSelection := 0;
          PlaySfx(uskSelect);
        end;
    end;
    PaintBoxUI.Invalidate;
    Exit;
  end;

  if FReorderMode then
  begin
    if (FSelectedTileIndex < 0) or (FSelectedTileIndex >= TotalItems) then
    begin
      FReorderMode := False;
      PaintBoxUI.Invalidate;
      Exit;
    end;

    case aAction of
      naLeft, naRight, naUp, naDown:
        begin
          NewIdx := FSelectedTileIndex;
          case aAction of
            naLeft:  if FSelectedTileIndex > 0 then NewIdx := FSelectedTileIndex - 1;
            naRight: if FSelectedTileIndex < TotalItems - 1 then NewIdx := FSelectedTileIndex + 1;
            naUp:    if FSelectedTileIndex - Cols >= 0 then NewIdx := FSelectedTileIndex - Cols else NewIdx := 0;
            naDown:  if FSelectedTileIndex + Cols < TotalItems then NewIdx := FSelectedTileIndex + Cols else NewIdx := TotalItems - 1;
          end;
          if NewIdx <> FSelectedTileIndex then
          begin
            if Length(FSubmenuStack) > 0 then
              FSubmenuStack[High(FSubmenuStack)].MoveChild(FSelectedTileIndex, NewIdx)
            else
              FConfig.Tabs[FActiveTabIndex].MoveItem(FSelectedTileIndex, NewIdx);
            FSelectedTileIndex := NewIdx;
            FConfig.SaveToFile(FConfigFile);
            PlaySfx(uskNav);
          end;
        end;
      naPrevTab, naNextTab:
        if (Length(FSubmenuStack) = 0) and (Length(FConfig.Tabs) > 1) then
        begin
          if aAction = naPrevTab then
            TargetTabIdx := (FActiveTabIndex - 1 + Length(FConfig.Tabs)) mod Length(FConfig.Tabs)
          else
            TargetTabIdx := (FActiveTabIndex + 1) mod Length(FConfig.Tabs);
          MovedItem := FConfig.Tabs[FActiveTabIndex].ExtractItem(FSelectedTileIndex);
          if Assigned(MovedItem) then
          begin
            FConfig.Tabs[TargetTabIdx].AddItem(MovedItem);
            FActiveTabIndex := TargetTabIdx;
            FSelectedTileIndex := High(FConfig.Tabs[TargetTabIdx].Items);
            FScrollRow := 0;
            ResetScrollAndFocusAnim(True);
            FConfig.SaveToFile(FConfigFile);
            PlaySfx(uskTab);
          end;
        end;
      naConfirm, naBack, naReorder:
        begin
          FReorderMode := False;
          PlaySfx(uskBack);
        end;
    end;
    EnsureSelectedRowVisible;
    PaintBoxUI.Invalidate;
    Exit;
  end;

  case aAction of
    naLeft, naRight, naUp, naDown:
      begin
        Placements := ComputeBentoLayout(Cols, TotalRows);
        NewIdx := FindSpatialNeighbor(Placements, FSelectedTileIndex, aAction);
        if NewIdx = -1 then
        begin
          if (Length(FSubmenuStack) = 0) and (Length(FConfig.Tabs) > 0) then
          begin
            FFocusOnTabs := True;
            PlaySfx(uskNav);
          end;
        end
        else if NewIdx <> FSelectedTileIndex then
        begin
          FSelectedTileIndex := NewIdx;
          PlaySfx(uskNav);
        end;
      end;
    naResizeTile:
      begin
        CycleSelectedTileSize;
        Exit;
      end;
    naPrevTab:
      if Length(FConfig.Tabs) > 0 then
      begin
        SetLength(FSubmenuStack, 0);
        FFocusOnTabs := False;
        FActiveTabIndex := (FActiveTabIndex - 1 + Length(FConfig.Tabs)) mod Length(FConfig.Tabs);
        FSelectedTileIndex := 0;
        FScrollRow := 0;
        ResetScrollAndFocusAnim(True);
        PlaySfx(uskTab);
      end;
    naNextTab:
      if Length(FConfig.Tabs) > 0 then
      begin
        SetLength(FSubmenuStack, 0);
        FFocusOnTabs := False;
        FActiveTabIndex := (FActiveTabIndex + 1) mod Length(FConfig.Tabs);
        FSelectedTileIndex := 0;
        FScrollRow := 0;
        ResetScrollAndFocusAnim(True);
        PlaySfx(uskTab);
      end;
    naConfirm:
      begin
        PlaySfx(uskSelect);
        if FSelectedTileIndex = TotalItems then
          OpenAddOrEditDialog(False)
        else
          LaunchSelected;
      end;
    naOptions:
      begin
        PlaySfx(uskSelect);
        OpenAddOrEditDialog(FSelectedTileIndex < TotalItems);
      end;
    naReorder:
      if FSelectedTileIndex < TotalItems then
      begin
        FReorderMode := True;
        PlaySfx(uskSelect);
      end;
    naDelete:
      begin
        PlaySfx(uskBack);
        DeleteSelectedWithConfirm;
      end;
    naNewCategory:
      begin
        PlaySfx(uskSelect);
        CreateNewCategoryPrompt;
      end;
    naSettings:
      begin
        PlaySfx(uskSelect);
        OpenSettingsDialog;
      end;
    naBack:
      if Length(FSubmenuStack) > 0 then
      begin
        SetLength(FSubmenuStack, Length(FSubmenuStack) - 1);
        FSelectedTileIndex := 0;
        FScrollRow := 0;
        ResetScrollAndFocusAnim(True);
        PlaySfx(uskBack);
      end;
    naPowerMenu:
      begin
        FShowPowerOverlay := True;
        FPowerSelection := 0;
        PlaySfx(uskSelect);
      end;
  end;
  EnsureSelectedRowVisible;
  PaintBoxUI.Invalidate;
end;

procedure TMainForm.LaunchSelected;
var
  Item: TLauncherItem;
  SigFile, VkSigFile: string;
begin
  if (FSelectedTileIndex < 0) or (FSelectedTileIndex >= GetCurrentItemsCount) then Exit;
  Item := GetCurrentItem(FSelectedTileIndex);

  if Item.Kind = likSubmenu then
  begin
    SetLength(FSubmenuStack, Length(FSubmenuStack) + 1);
    FSubmenuStack[High(FSubmenuStack)] := Item;
    FSelectedTileIndex := 0;
    FScrollRow := 0;
    ResetScrollAndFocusAnim(True);
    PlaySfx(uskTab);
    Exit;
  end;

  SigFile := GetKillBrowserSignalFile;
  if FileExists(SigFile) then DeleteFile(SigFile);
  VkSigFile := GetVirtualKeyboardSignalFile;
  if FileExists(VkSigFile) then DeleteFile(VkSigFile);

  FRestoreTimer.Enabled := False;
  FRestoreReinforceCount := 0;

  // Remember the TV monitor bounds BEFORE minimizing (minimized windows sit at -32000,-32000 on Win32)
  if Assigned(Monitor) then
  begin
    FLastMonL := Monitor.Left;
    FLastMonT := Monitor.Top;
    FLastMonW := Monitor.Width;
    FLastMonH := Monitor.Height;
  end
  else
  begin
    FLastMonL := 0;
    FLastMonT := 0;
    FLastMonW := Screen.Width;
    FLastMonH := Screen.Height;
  end;

  // Snapshot already-open desktop windows BEFORE launch so closing a windowed app never
  // latches onto an unrelated pre-existing window in the background.
  SetLength(FPreLaunchWnds, 0);
  {$IFDEF WINDOWS}
  if HandleAllocated then
    SnapshotVisibleTopLevelWindows(PtrUInt(Handle), FPreLaunchWnds);
  {$ENDIF}

  if (Item.Kind = likNative) and (Trim(Item.Command) = '') then
  begin
    LogDiag('ERROR', 'Launch aborted: empty command for "' + Item.Title + '"');
    ShowToast(I18n.Fmt('main.launchMissingCmdToast', ['title', Item.Title]), True, 5500);
    Exit;
  end;
  if (Item.Kind = likPWA) and (Trim(Item.PwaURL) = '') then
  begin
    LogDiag('ERROR', 'Launch aborted: empty URL for PWA "' + Item.Title + '"');
    ShowToast(I18n.Fmt('main.launchMissingCmdToast', ['title', Item.Title]), True, 5500);
    Exit;
  end;

  if Assigned(FRunningProcess) then FreeAndNil(FRunningProcess);
  FRunningProcessPid := 0;
  if Item.Kind = likPWA then
  begin
    FRunningCommandLine := Trim(Item.PwaBrowser);
    if FRunningCommandLine = '' then FRunningCommandLine := FConfig.Settings.DefaultPwaBrowser;
  end
  else
    FRunningCommandLine := Item.Command;

  FRunningSharedPwa := (Item.Kind = likPWA) and (not Item.PwaIsolatedProfile);
  FRunningShellApp := (Item.Kind = likNative) and (Pos('shell:appsfolder\', LowerCase(Trim(Item.Args))) = 1);
  FPendingMinimize := True;
  FLaunchingTitle := Item.Title;
  FLaunchAnimStep := 0;
  FExternalAppEverShown := False;
  FLauncherLeftForeground := False;
  FTrackedExternalWnd := 0;
  FTrackedExternalPid := 0;
  FShellWndLostTick := 0;
  FLaunchTick := GetTickCount64;
  FLastSharedCheckTick := FLaunchTick;

  PaintBoxUI.Invalidate;
  Application.ProcessMessages;

  FInputMgr.SetExternalAppRunning(True, Item.InputPolicy = ipPWA);
  {$IFDEF WINDOWS}
  // Allow the newly launched app to take foreground focus without flashing the desktop first.
  if HandleAllocated then
    YieldLauncherWindowToBackground(PtrUInt(Handle));
  {$ENDIF}
  try
    FRunningProcess := LaunchItemAndWaitGuard(
      Item,
      FConfig.Settings.DefaultPwaBrowser
    );
    if Assigned(FRunningProcess) then
    begin
      FRunningProcessPid := FRunningProcess.ProcessID;
      if (Item.Kind = likPWA) and (FRunningProcess.Executable <> '') then
        FRunningCommandLine := FRunningProcess.Executable;
    end;
    LogDiag('INFO', 'Launched "' + Item.Title + '" -> ' + FRunningCommandLine +
      ' (PID=' + IntToStr(FRunningProcessPid) + ')');
    ProcessMonitorTimer.Interval := 150;
    ProcessMonitorTimer.Enabled := True;
  except
    on E: Exception do
    begin
      LogDiag('ERROR', 'Failed to launch "' + Item.Title + '" (' + FRunningCommandLine + '): ' + E.Message);
      FinishExternalAppSession(True);
      ShowToast(I18n.Fmt('main.launchFailedToast', ['title', Item.Title, 'err', E.Message]), True, 6000);
    end;
  end;
end;

procedure TMainForm.CompleteDeferredMinimize(aFocusExternalWnd: PtrUInt);
begin
  if not FPendingMinimize then Exit;
  FPendingMinimize := False;
  FLaunchingTitle := '';
  FLauncherLeftForeground := True;
  ProcessMonitorTimer.Interval := 350;
  {$IFDEF WINDOWS}
  if aFocusExternalWnd <> 0 then
    BringExternalWindowToForeground(aFocusExternalWnd);
  if HandleAllocated then
    MinimizeLauncherWindowNoActivate(PtrUInt(Handle));
  if WindowState <> wsMinimized then
    WindowState := wsMinimized;
  if aFocusExternalWnd <> 0 then
    BringExternalWindowToForeground(aFocusExternalWnd);
  {$ELSE}
  if aFocusExternalWnd = 0 then ;
  if not IsWaylandSession then
  begin
    if WindowState <> wsMinimized then
      WindowState := wsMinimized;
  end
  else
    SendToBack;
  {$ENDIF}
end;

procedure TMainForm.RestoreLauncherToForeground;
var
  Mon: TMonitor;
  MonL, MonT, MonW, MonH, TargetIdx: Integer;
begin
  if WindowState = wsMinimized then
    WindowState := wsNormal;

  Mon := nil;
  TargetIdx := FConfig.Settings.TargetMonitorIndex;
  if (TargetIdx >= 0) and (TargetIdx < Screen.MonitorCount) then
    Mon := Screen.Monitors[TargetIdx];
  if (Mon = nil) and (FLastMonW > 0) and (FLastMonH > 0) then
    Mon := Screen.MonitorFromPoint(Point(FLastMonL + 16, FLastMonT + 16));
  if Mon = nil then
    Mon := Monitor;

  if Assigned(Mon) then
  begin
    MonL := Mon.Left;
    MonT := Mon.Top;
    MonW := Mon.Width;
    MonH := Mon.Height;
  end
  else if (FLastMonW > 0) and (FLastMonH > 0) then
  begin
    MonL := FLastMonL;
    MonT := FLastMonT;
    MonW := FLastMonW;
    MonH := FLastMonH;
  end
  else
  begin
    MonL := 0;
    MonT := 0;
    MonW := Screen.Width;
    MonH := Screen.Height;
  end;

  if not Visible then Show;
  if WindowState <> wsFullScreen then
    WindowState := wsFullScreen;
  SetBounds(MonL, MonT, MonW, MonH);
  {$IFDEF WINDOWS}
  if HandleAllocated then
    RestoreLauncherWindowToForeground(PtrUInt(Handle), MonL, MonT, MonW, MonH);
  {$ELSE}
  RestoreLauncherWindowToForeground(0, MonL, MonT, MonW, MonH);
  {$ENDIF}
  Application.BringToFront;
  BringToFront;
  if CanFocus then SetFocus;
  PaintBoxUI.Invalidate;
end;

// Handles a secondary PlayOnTV launch signaling this primary instance to come to foreground.
procedure TMainForm.HandleActivateSignalIfPresent;
var
  ActSigFile: string;
begin
  ActSigFile := GetActivateSignalFile;
  if not FileExists(ActSigFile) then Exit;
  DeleteFile(ActSigFile);

  if ProcessMonitorTimer.Enabled or
     (Assigned(FInputMgr) and FInputMgr.ExternalAppRunning) or
     Assigned(FRunningProcess) or FRunningShellApp or FRunningSharedPwa then
  begin
    FinishExternalAppSession(True);
  end
  else
  begin
    RestoreLauncherToForeground;
    FRestoreReinforceCount := 3;
    if Assigned(FRestoreTimer) then FRestoreTimer.Enabled := True;
    if Assigned(FInputMgr) and (not FVirtualKeyboardOpen) then
      FInputMgr.PausePolling(False);
  end;
end;

procedure TMainForm.RestoreTimerTimer(Sender: TObject);
var
  NeedReinforce: Boolean;
begin
  if (FRestoreReinforceCount <= 0) or
     FVirtualKeyboardOpen or
     FInputMgr.ExternalAppRunning or
     ProcessMonitorTimer.Enabled or
     Assigned(FRunningProcess) or
     FRunningShellApp or
     FRunningSharedPwa or
     ((Screen.ActiveForm <> nil) and (Screen.ActiveForm <> Self)) then
  begin
    FRestoreTimer.Enabled := False;
    FRestoreReinforceCount := 0;
    Exit;
  end;

  Dec(FRestoreReinforceCount);

  {$IFDEF WINDOWS}
  NeedReinforce := (WindowState = wsMinimized) or
                   (not Visible) or
                   (HandleAllocated and (IsLauncherWindowMinimized(PtrUInt(Handle)) or (not IsLauncherWindowForeground(PtrUInt(Handle)))));
  {$ELSE}
  NeedReinforce := (WindowState = wsMinimized) or (not Visible) or (not Active);
  {$ENDIF}

  if NeedReinforce then
  begin
    RestoreLauncherToForeground;
    FInputMgr.SetExternalAppRunning(False, False);
    if not FVirtualKeyboardOpen then
      FInputMgr.PausePolling(False);
  end;

  if FRestoreReinforceCount <= 0 then
    FRestoreTimer.Enabled := False;
end;

procedure TMainForm.FinishExternalAppSession(aRestoreWindow: Boolean);
begin
  ProcessMonitorTimer.Enabled := False;
  ProcessMonitorTimer.Interval := 350;
  FreeAndNil(FRunningProcess);
  FRunningProcessPid := 0;
  FRunningCommandLine := '';
  FRunningSharedPwa := False;
  FRunningShellApp := False;
  FPendingMinimize := False;
  FLaunchingTitle := '';
  FLaunchAnimStep := 0;
  FExternalAppEverShown := False;
  FLauncherLeftForeground := False;
  SetLength(FPreLaunchWnds, 0);
  FTrackedExternalWnd := 0;
  FTrackedExternalPid := 0;
  FShellWndLostTick := 0;
  // Clear ExternalAppRunning BEFORE changing WindowState so FormActivate/FormWindowStateChange
  // cannot re-enter FinishExternalAppSession recursively during restore.
  FInputMgr.SetExternalAppRunning(False, False);
  if aRestoreWindow then
  begin
    RestoreLauncherToForeground;
    FRestoreReinforceCount := 4;
    FRestoreTimer.Enabled := True;
  end
  else
  begin
    FRestoreReinforceCount := 0;
    FRestoreTimer.Enabled := False;
  end;
  // Re-sync focus guard now that the launcher window is back in the foreground.
  FInputMgr.SetExternalAppRunning(False, False);
  if not FVirtualKeyboardOpen then
    FInputMgr.PausePolling(False);
  PaintBoxUI.Invalidate;
end;

procedure TMainForm.OpenExternalVirtualKeyboard;
var
  PrevWinRef, TypedText, VkSigFile: string;
  SendEnter, Accepted: Boolean;
begin
  if FVirtualKeyboardOpen then Exit;
  if (not FRunningSharedPwa) and (not FRunningShellApp) and ((not Assigned(FRunningProcess)) or (not FRunningProcess.Running)) then Exit;
  FVirtualKeyboardOpen := True;
  VkSigFile := GetVirtualKeyboardSignalFile;
  if FileExists(VkSigFile) then DeleteFile(VkSigFile);

  PrevWinRef := CaptureExternalForegroundWindow;
  ProcessMonitorTimer.Enabled := False;
  FInputMgr.PausePolling(True);

  TypedText := '';
  SendEnter := False;
  Accepted := False;
  try
    Accepted := ShowExternalBrowserKeyboardDialog(nil, TypedText, SendEnter);
  finally
    if FileExists(VkSigFile) then DeleteFile(VkSigFile);
    {$IFNDEF WINDOWS}
    if IsWaylandSession then SendToBack;
    {$ENDIF}
    if Accepted and ((TypedText <> '') or SendEnter) then
      SendTextToExternalWindow(PrevWinRef, TypedText, SendEnter)
    else
      RestoreExternalForegroundWindow(PrevWinRef);

    FInputMgr.PausePolling(False);
    if FRunningSharedPwa or FRunningShellApp or (Assigned(FRunningProcess) and FRunningProcess.Running) then
      ProcessMonitorTimer.Enabled := True;
    FVirtualKeyboardOpen := False;
  end;
end;

procedure TMainForm.KillRunningExternalApp;
var
  SigFile, VkSigFile: string;
begin
  SigFile := GetKillBrowserSignalFile;
  if FileExists(SigFile) then DeleteFile(SigFile);
  VkSigFile := GetVirtualKeyboardSignalFile;
  if FileExists(VkSigFile) then DeleteFile(VkSigFile);

  ProcessMonitorTimer.Enabled := False;
  if FRunningShellApp or FRunningSharedPwa then
  begin
    if (FTrackedExternalWnd = 0) and HandleAllocated then
      FTrackedExternalWnd := FindNewExternalWindowHandle(PtrUInt(Handle), FPreLaunchWnds);
    if (FTrackedExternalWnd = 0) and HandleAllocated then
      FTrackedExternalWnd := CaptureActiveExternalWindowHandle(PtrUInt(Handle));
    if FTrackedExternalWnd <> 0 then
      CloseExternalWindowHandle(FTrackedExternalWnd);
  end
  else
  begin
    if FTrackedExternalWnd <> 0 then
      CloseExternalWindowHandle(FTrackedExternalWnd);
    TerminateExternalProcessTree(FRunningProcess, FRunningCommandLine);
  end;
  FinishExternalAppSession(True);
end;

procedure TMainForm.ProcessMonitorTimerTimer(Sender: TObject);
var
  SigFile, VkSigFile: string;
  NowTick: QWord;
  NextWnd: PtrUInt;
  ChildPid: Integer;
  ShouldRestore, ProcRunning: Boolean;
begin
  HandleActivateSignalIfPresent;
  if not ProcessMonitorTimer.Enabled then Exit;

  SigFile := GetKillBrowserSignalFile;
  if FileExists(SigFile) then
  begin
    KillRunningExternalApp;
    Exit;
  end;

  VkSigFile := GetVirtualKeyboardSignalFile;
  if FileExists(VkSigFile) then
  begin
    OpenExternalVirtualKeyboard;
    Exit;
  end;

  NowTick := GetTickCount64;

  // Keep PlayOnTV fullscreen covering the desktop until the newly launched app actually appears
  // or takes foreground focus, avoiding an abrupt desktop flash while games/apps load.
  if FPendingMinimize then
  begin
    {$IFDEF WINDOWS}
    NextWnd := 0;
    if FRunningProcessPid > 0 then
      NextWnd := FindProcessWindowHandle(FRunningProcessPid);
    if (NextWnd = 0) and HandleAllocated then
      NextWnd := FindNewExternalWindowHandle(PtrUInt(Handle), FPreLaunchWnds);
    if NextWnd <> 0 then
    begin
      FTrackedExternalWnd := NextWnd;
      FTrackedExternalPid := GetWindowPid(NextWnd);
      FExternalAppEverShown := True;
      FShellWndLostTick := 0;
      CompleteDeferredMinimize(NextWnd);
    end
    else if HandleAllocated and (not IsLauncherWindowForeground(PtrUInt(Handle))) then
    begin
      NextWnd := GetActiveExternalWindowIfTrackable(PtrUInt(Handle));
      if NextWnd <> 0 then
      begin
        if not IsWindowInSnapshot(NextWnd, FPreLaunchWnds) then
        begin
          FTrackedExternalWnd := NextWnd;
          FTrackedExternalPid := GetWindowPid(NextWnd);
          FExternalAppEverShown := True;
          FShellWndLostTick := 0;
        end;
        CompleteDeferredMinimize(NextWnd);
      end;
    end;
    {$ELSE}
    if not Active then
      CompleteDeferredMinimize(0);
    {$ENDIF}
    if FPendingMinimize then
    begin
      FLaunchAnimStep := (FLaunchAnimStep + 1) mod 4;
      PaintBoxUI.Invalidate;
    end;
  end;

  // Record once PlayOnTV has left the foreground (especially important on Wayland where we use SendToBack)
  if not FPendingMinimize then
  begin
    {$IFDEF WINDOWS}
    if HandleAllocated and (IsLauncherWindowMinimized(PtrUInt(Handle)) or (not IsLauncherWindowForeground(PtrUInt(Handle)))) then
      FLauncherLeftForeground := True;
    {$ELSE}
    if (WindowState = wsMinimized) or (not Active) then
      FLauncherLeftForeground := True;
    {$ENDIF}
  end;

  // If the user manually brought PlayOnTV back to the foreground (e.g. via Taskbar / Alt+Tab),
  // immediately restore fullscreen layout and re-enable gamepad/remote control.
  if (not FVirtualKeyboardOpen) and
     (not FPendingMinimize) and
     FLauncherLeftForeground and
     (NowTick - FLaunchTick >= 2000) and
     (WindowState <> wsMinimized) and
     {$IFDEF WINDOWS}
     HandleAllocated and
     (not IsLauncherWindowMinimized(PtrUInt(Handle))) and
     IsLauncherWindowForeground(PtrUInt(Handle))
     {$ELSE}
     Active
     {$ENDIF} then
  begin
    FinishExternalAppSession(True);
    Exit;
  end;

  ShouldRestore := False;
  ProcRunning := Assigned(FRunningProcess) and FRunningProcess.Running;

  {$IFDEF WINDOWS}
  // While the launched process is still running on Windows, observe its window so we know:
  // 1) whether it actually displayed a real window (not a headless bootstrapper), and
  // 2) whether a windowed app minimized/closed to system tray while keeping its process alive.
  if ProcRunning and (not FRunningShellApp) and (not FRunningSharedPwa) then
  begin
    if (FTrackedExternalWnd = 0) or (not IsExternalWindowHandleAlive(FTrackedExternalWnd)) then
    begin
      NextWnd := 0;
      if FRunningProcessPid > 0 then
        NextWnd := FindProcessWindowHandle(FRunningProcessPid);
      if (NextWnd = 0) and HandleAllocated then
        NextWnd := FindNewExternalWindowHandle(PtrUInt(Handle), FPreLaunchWnds);

      if NextWnd <> 0 then
      begin
        FTrackedExternalWnd := NextWnd;
        FTrackedExternalPid := GetWindowPid(NextWnd);
        FExternalAppEverShown := True;
        FShellWndLostTick := 0;
      end
      else if FExternalAppEverShown then
      begin
        // The windowed app's window disappeared while its process stayed alive (e.g. closed/minimized to tray)
        if FShellWndLostTick = 0 then
          FShellWndLostTick := NowTick
        else if ((FTrackedExternalWnd <> 0) and IsExternalWindowMinimized(FTrackedExternalWnd) and (NowTick - FShellWndLostTick >= 1200)) or
                ((NowTick - FLaunchTick >= 15000) and (NowTick - FShellWndLostTick >= 1800)) or
                (NowTick - FShellWndLostTick >= 6000) then
          ShouldRestore := True;
      end;
    end
    else
      FShellWndLostTick := 0;
  end;
  {$ENDIF}

  if (not ShouldRestore) and Assigned(FRunningProcess) and (not ProcRunning) then
  begin
    if FRunningShellApp then
    begin
      // Windows Store / UWP / Xbox / Game Pass apps & launcher-spawned games delegate startup
      // and the initial process exits early; track only NEW windows (not pre-launch desktop windows)
      // and any spawned child process.
      if NowTick - FLaunchTick >= 1200 then
      begin
        if (FTrackedExternalWnd <> 0) and IsExternalWindowHandleAlive(FTrackedExternalWnd) then
          FShellWndLostTick := 0
        else
        begin
          NextWnd := 0;
          if (FTrackedExternalPid > 0) and IsExternalProcessAlive(FTrackedExternalPid) then
            NextWnd := FindProcessWindowHandle(FTrackedExternalPid);
          if (NextWnd = 0) and HandleAllocated then
            NextWnd := FindNewExternalWindowHandle(PtrUInt(Handle), FPreLaunchWnds);

          if NextWnd <> 0 then
          begin
            FTrackedExternalWnd := NextWnd;
            FTrackedExternalPid := GetWindowPid(NextWnd);
            FExternalAppEverShown := True;
            FShellWndLostTick := 0;
          end
          else if not FExternalAppEverShown then
          begin
            // Still waiting for slow launcher/game/UWP window to appear (up to 35s, or while child PID is alive)
            if (FTrackedExternalPid > 0) and IsExternalProcessAlive(FTrackedExternalPid) then
              FShellWndLostTick := 0
            else if NowTick - FLaunchTick >= 35000 then
              ShouldRestore := True;
          end
          else
          begin
            // Tracked window closed: check if its process spawned a live child (e.g. game launcher -> game)
            ChildPid := 0;
            if FTrackedExternalPid > 0 then
              ChildPid := FindLiveChildProcessId(FTrackedExternalPid);
            if ChildPid > 0 then
            begin
              FTrackedExternalPid := ChildPid;
              FTrackedExternalWnd := 0;
              FExternalAppEverShown := False;
              FShellWndLostTick := 0;
            end
            else if (FTrackedExternalPid > 0) and IsExternalProcessAlive(FTrackedExternalPid) and (NowTick - FLaunchTick < 30000) then
            begin
              // Launcher/game process still alive during startup transition
              if FShellWndLostTick = 0 then
                FShellWndLostTick := NowTick
              else if NowTick - FShellWndLostTick >= 6000 then
                ShouldRestore := True;
            end
            else
            begin
              // App genuinely closed (short grace period in case a sibling window appears)
              if FShellWndLostTick = 0 then
                FShellWndLostTick := NowTick
              else if NowTick - FShellWndLostTick >= 1500 then
                ShouldRestore := True;
            end;
          end;
        end;
      end;
    end
    else if FRunningSharedPwa then
    begin
      // Shared browser profiles delegate the new window to an already-open browser process;
      // prefer tracking the newly opened PWA window (not in PreLaunchWnds), falling back to process name check.
      {$IFDEF WINDOWS}
      if FTrackedExternalWnd = 0 then
      begin
        if HandleAllocated then
          FTrackedExternalWnd := FindNewExternalWindowHandle(PtrUInt(Handle), FPreLaunchWnds);
        if FTrackedExternalWnd <> 0 then
        begin
          FExternalAppEverShown := True;
          FShellWndLostTick := 0;
        end;
      end
      else if not IsExternalWindowHandleAlive(FTrackedExternalWnd) then
      begin
        NextWnd := 0;
        if HandleAllocated then
          NextWnd := FindNewExternalWindowHandle(PtrUInt(Handle), FPreLaunchWnds);
        if NextWnd <> 0 then
        begin
          FTrackedExternalWnd := NextWnd;
          FShellWndLostTick := 0;
        end
        else
          ShouldRestore := True;
      end;
      {$ENDIF}

      if (not ShouldRestore) and (FTrackedExternalWnd = 0) and
         (NowTick - FLaunchTick >= 2000) and (NowTick - FLastSharedCheckTick >= 1500) then
      begin
        FLastSharedCheckTick := NowTick;
        if not IsCommandExecutableRunning(FRunningCommandLine) then
          ShouldRestore := True;
      end;
    end
    else
    begin
      {$IFDEF WINDOWS}
      // Check whether the exited process handed off to a NEW window or a live child process.
      NextWnd := 0;
      if HandleAllocated then
        NextWnd := FindNewExternalWindowHandle(PtrUInt(Handle), FPreLaunchWnds);
      ChildPid := 0;
      if FRunningProcessPid > 0 then
        ChildPid := FindLiveChildProcessId(FRunningProcessPid);

      if NextWnd <> 0 then
      begin
        // Handoff to a newly created window (e.g. launcher -> game, or single-instance app)
        FRunningShellApp := True;
        FTrackedExternalWnd := NextWnd;
        FTrackedExternalPid := GetWindowPid(NextWnd);
        FExternalAppEverShown := True;
        FShellWndLostTick := 0;
      end
      else if ChildPid > 0 then
      begin
        // Launcher exited after spawning a live child process (e.g. Borderlands 3 / game launcher)
        FRunningShellApp := True;
        FTrackedExternalWnd := 0;
        FTrackedExternalPid := ChildPid;
        FExternalAppEverShown := False;
        FShellWndLostTick := 0;
      end
      else if (not FExternalAppEverShown) and (NowTick - FLaunchTick < 30000) then
      begin
        // Headless bootstrapper exited quickly without ever displaying a window of its own
        // (e.g. Steam/Epic/UWP stub): wait up to 35s for a new window to appear.
        FRunningShellApp := True;
        FTrackedExternalWnd := 0;
        FTrackedExternalPid := 0;
        FShellWndLostTick := 0;
      end
      else
        // Normal windowed or fullscreen app that showed its window and exited: restore immediately!
        ShouldRestore := True;
      {$ELSE}
      ShouldRestore := True;
      {$ENDIF}
    end;
  end;

  if ShouldRestore then
    FinishExternalAppSession(True);
end;

procedure TMainForm.PaintBoxUIMouseDown(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
var
  W, H, I, Cols, TotalRows, StartX, StartY, TileSz, TileGp, TileW, TileH, ScrollPx, TileTop: Integer;
  OvlHalfW, OvlHalfH, OvlPad, OvlTopOff, OvlRowStep, OvlRowH: Integer;
  R, BoxR: TRect;
  Placements: TBentoPlacementArray;
  P: TBentoPlacement;
begin
  W := PaintBoxUI.Width;
  H := PaintBoxUI.Height;

  if FPendingMinimize then
  begin
    if GetTickCount64 - FLaunchTick >= 1500 then
      KillRunningExternalApp;
    Exit;
  end;

  if FShowPowerOverlay then
  begin
    OvlHalfW := Sc(280);
    OvlHalfH := Sc(250);
    OvlPad := Sc(32);
    OvlTopOff := Sc(88);
    OvlRowStep := Sc(64);
    OvlRowH := Sc(54);
    BoxR := Rect(W div 2 - OvlHalfW, H div 2 - OvlHalfH, W div 2 + OvlHalfW, H div 2 + OvlHalfH);
    for I := 0 to 5 do
    begin
      R := Rect(BoxR.Left + OvlPad, BoxR.Top + OvlTopOff + I * OvlRowStep, BoxR.Right - OvlPad, BoxR.Top + OvlTopOff + I * OvlRowStep + OvlRowH);
      if PtInRect(R, Point(X, Y)) then
      begin
        FPowerSelection := I;
        PlaySfx(uskSelect);
        ExecutePowerChoice(I);
        PaintBoxUI.Invalidate;
        Exit;
      end;
    end;
    Exit;
  end;

  if FReorderMode then
  begin
    FReorderMode := False;
    PlaySfx(uskBack);
    PaintBoxUI.Invalidate;
    Exit;
  end;

  if Y <= Sc(144) then
  begin
    if PtInRect(FSettingsRect, Point(X, Y)) then
    begin
      PlaySfx(uskSelect);
      OpenSettingsDialog;
      Exit;
    end;
    if PtInRect(FExitRect, Point(X, Y)) then
    begin
      FShowPowerOverlay := True;
      FPowerSelection := 0;
      PlaySfx(uskSelect);
      PaintBoxUI.Invalidate;
      Exit;
    end;

    for I := 0 to High(FTabRects) do
    begin
      if (FTabRects[I].Right > FTabRects[I].Left) and PtInRect(FTabRects[I], Point(X, Y)) then
      begin
        FActiveTabIndex := I;
        SetLength(FSubmenuStack, 0);
        FSelectedTileIndex := 0;
        FScrollRow := 0;
        ResetScrollAndFocusAnim(True);
        PlaySfx(uskTab);
        PaintBoxUI.Invalidate;
        Exit;
      end;
    end;

    if PtInRect(FAddCatRect, Point(X, Y)) then
    begin
      PlaySfx(uskSelect);
      CreateNewCategoryPrompt;
      Exit;
    end;
    Exit;
  end;

  TileSz := GetTileSize;
  TileGp := GetTileGap;
  Cols := GetGridCols;
  StartX := GetGridStartX;
  StartY := GetGridStartY;
  ScrollPx := Round(FScrollOffsetY);
  Placements := ComputeBentoLayout(Cols, TotalRows);

  for I := 0 to High(Placements) do
  begin
    P := Placements[I];
    TileW := P.ColSpan * TileSz + (P.ColSpan - 1) * TileGp;
    TileH := P.RowSpan * TileSz + (P.RowSpan - 1) * TileGp;
    TileTop := StartY + P.Row * (TileSz + TileGp) - ScrollPx;
    if (TileTop + TileH < StartY) or (TileTop > H - Sc(54)) then
      Continue;
    R := Rect(
      StartX + P.Col * (TileSz + TileGp),
      TileTop,
      StartX + P.Col * (TileSz + TileGp) + TileW,
      TileTop + TileH
    );
    if PtInRect(R, Point(X, Y)) then
    begin
      FFocusOnTabs := False;
      FSelectedTileIndex := P.Index;
      EnsureSelectedRowVisible;
      PlaySfx(uskSelect);
      if Button = mbRight then
        OpenAddOrEditDialog(not P.IsAddTile)
      else if P.IsAddTile then
        OpenAddOrEditDialog(False)
      else
        LaunchSelected;
      PaintBoxUI.Invalidate;
      Exit;
    end;
  end;
end;

procedure TMainForm.DrawSingleTile(aCanvas: TCanvas; const aP: TBentoPlacement; const aBaseR: TRect;
  aIsSelected: Boolean; aTileSz, aTileGp, aIconSz, aTitleFontSz, aIconTopPad, aTitleBottomOff: Integer;
  aFocusCol, aReorderCol: TColor);
var
  R, GlowR, IconR: TRect;
  TileW, TileH, BaseW, BaseH, GrowX, GrowY, RadTile, RadIcon, IconX, IconY, EffIconSz, TextX, BorderW, Pad18: Integer;
  Item: TLauncherItem;
  HasCover, IsZoomed: Boolean;
  DisplayTitle, SubStr, GlyphStr: string;
  GlowBaseCol: TColor;
  Pulse: Double;
  GlassBmp: TBitmap;
begin
  BaseW := aBaseR.Right - aBaseR.Left;
  BaseH := aBaseR.Bottom - aBaseR.Top;
  RadTile := Sc(22);
  if RadTile < 10 then RadTile := 10;
  RadIcon := Sc(20);
  if RadIcon < 8 then RadIcon := 8;
  Pad18 := Sc(18);

  if aIsSelected and (FFocusZoom > 1.001) then
  begin
    GrowX := Round(BaseW * (FFocusZoom - 1.0) * 0.5);
    GrowY := Round(BaseH * (FFocusZoom - 1.0) * 0.5);
    R := Rect(aBaseR.Left - GrowX, aBaseR.Top - GrowY, aBaseR.Right + GrowX, aBaseR.Bottom + GrowY);
    IsZoomed := (GrowX > 0) or (GrowY > 0);
  end
  else
  begin
    R := aBaseR;
    IsZoomed := False;
  end;

  TileW := R.Right - R.Left;
  TileH := R.Bottom - R.Top;

  // Console-style multi-ring soft outer glow behind the selected tile
  if aIsSelected then
  begin
    if FReorderMode then GlowBaseCol := aReorderCol else GlowBaseCol := aFocusCol;
    Pulse := 0.5 + 0.5 * Sin(FGlowPhase);
    aCanvas.Brush.Style := bsClear;

    GlowR := Rect(R.Left - Sc(8), R.Top - Sc(8), R.Right + Sc(8), R.Bottom + Sc(8));
    aCanvas.Pen.Color := BlendRgbColor(GlowBaseCol, RGBToColor(14, 14, 20), 0.24 + 0.12 * Pulse);
    aCanvas.Pen.Width := Sc(4);
    if aCanvas.Pen.Width < 2 then aCanvas.Pen.Width := 2;
    aCanvas.RoundRect(GlowR, RadTile + Sc(6), RadTile + Sc(6));

    GlowR := Rect(R.Left - Sc(5), R.Top - Sc(5), R.Right + Sc(5), R.Bottom + Sc(5));
    aCanvas.Pen.Color := BlendRgbColor(GlowBaseCol, RGBToColor(16, 16, 22), 0.48 + 0.16 * Pulse);
    aCanvas.Pen.Width := Sc(4);
    if aCanvas.Pen.Width < 2 then aCanvas.Pen.Width := 2;
    aCanvas.RoundRect(GlowR, RadTile + Sc(4), RadTile + Sc(4));

    GlowR := Rect(R.Left - Sc(2), R.Top - Sc(2), R.Right + Sc(2), R.Bottom + Sc(2));
    aCanvas.Pen.Color := BlendRgbColor(GlowBaseCol, clWhite, 0.72 + 0.14 * Pulse);
    aCanvas.Pen.Width := Sc(3);
    if aCanvas.Pen.Width < 2 then aCanvas.Pen.Width := 2;
    aCanvas.RoundRect(GlowR, RadTile + Sc(2), RadTile + Sc(2));
  end;

  if aP.IsAddTile then
  begin
    if IsZoomed then
      aCanvas.StretchDraw(R, FTileGlass1x1)
    else
      aCanvas.Draw(R.Left, R.Top, FTileGlass1x1);

    IconX := R.Left + (TileW - aIconSz) div 2;
    IconY := R.Top + aIconTopPad;
    IconR := Rect(IconX, IconY, IconX + aIconSz, IconY + aIconSz);
    aCanvas.Brush.Style := bsClear;
    aCanvas.Pen.Color := $52525B;
    aCanvas.Pen.Width := 1;
    aCanvas.RoundRect(IconR, RadIcon, RadIcon);

    aCanvas.Font.Size := ScF(38);
    aCanvas.Font.Style := [fsBold];
    DrawOutlinedText(
      aCanvas,
      IconR.Left + (aIconSz - aCanvas.TextWidth('+')) div 2,
      IconR.Top + (aIconSz - aCanvas.TextHeight('+')) div 2 - Sc(2),
      '+',
      clWhite
    );

    aCanvas.Font.Size := aTitleFontSz;
    aCanvas.Font.Style := [fsBold];
    DisplayTitle := I18n.T('main.addApp');
    DrawOutlinedText(aCanvas, R.Left + (TileW - aCanvas.TextWidth(DisplayTitle)) div 2, R.Bottom - aTitleBottomOff, DisplayTitle, clWhite);

    aCanvas.Brush.Style := bsClear;
    if aIsSelected then
    begin
      aCanvas.Pen.Color := aFocusCol;
      BorderW := Sc(4);
      if BorderW < 3 then BorderW := 3;
      aCanvas.Pen.Width := BorderW;
    end
    else
    begin
      aCanvas.Pen.Color := $52525B;
      BorderW := Sc(2);
      if BorderW < 2 then BorderW := 2;
      aCanvas.Pen.Width := BorderW;
    end;
    aCanvas.RoundRect(R, RadTile, RadTile);
    Exit;
  end;

  Item := GetCurrentItem(aP.Index);
  HasCover := False;

  if Trim(Item.CoverPath) <> '' then
  begin
    if (not Item.CoverLoadTried) or (Item.CachedCoverPath <> Item.CoverPath) or
       (Item.CachedCoverW <> BaseW) or (Item.CachedCoverH <> BaseH) then
    begin
      FreeAndNil(Item.CachedCoverBitmap);
      Item.CachedCoverPath := Item.CoverPath;
      Item.CachedCoverW := BaseW;
      Item.CachedCoverH := BaseH;
      Item.CoverLoadTried := True;
      Item.CachedCoverBitmap := LoadCoverToBitmap(Item.CoverPath, BaseW, BaseH, RadTile, True);
    end;
    HasCover := Assigned(Item.CachedCoverBitmap);
  end;

  if HasCover then
  begin
    if IsZoomed then
      aCanvas.StretchDraw(R, Item.CachedCoverBitmap)
    else
      aCanvas.Draw(R.Left, R.Top, Item.CachedCoverBitmap);
  end
  else
  begin
    GlassBmp := GetTileGlassBitmap(aP.ColSpan, aP.RowSpan);
    if IsZoomed then
      aCanvas.StretchDraw(R, GlassBmp)
    else
      aCanvas.Draw(R.Left, R.Top, GlassBmp);

    EffIconSz := aIconSz;
    if (aP.ColSpan >= 2) and (aP.RowSpan >= 2) then
      EffIconSz := (aIconSz * 145) div 100;
    IconX := R.Left + (TileW - EffIconSz) div 2;
    IconY := R.Top + (TileH - EffIconSz - aTitleBottomOff) div 2;
    if IconY < R.Top + Sc(16) then IconY := R.Top + Sc(16);
    IconR := Rect(IconX, IconY, IconX + EffIconSz, IconY + EffIconSz);

    if (Item.IconPath <> '') and (Pos('builtin:', Item.IconPath) = 1) then
      DrawFolderCategoryIcon(aCanvas, IconR, Item.IconPath, HexToColorDef(Item.AccentColorHex, aFocusCol))
    else
    begin
      if (Item.IconPath <> '') and
         ((not Item.IconLoadTried) or (Item.CachedIconPath <> Item.IconPath) or (Item.CachedIconSize <> EffIconSz)) then
      begin
        FreeAndNil(Item.CachedBitmap);
        Item.CachedIconPath := Item.IconPath;
        Item.CachedIconSize := EffIconSz;
        Item.IconLoadTried := True;
        Item.CachedBitmap := LoadAppIconToBitmap(Item.IconPath, EffIconSz);
      end;

      if Assigned(Item.CachedBitmap) then
        aCanvas.Draw(IconX, IconY, Item.CachedBitmap)
      else if Item.Kind = likSubmenu then
        DrawFolderCategoryIcon(aCanvas, IconR, 'builtin:folder', HexToColorDef(Item.AccentColorHex, aFocusCol))
      else
      begin
        aCanvas.Brush.Style := bsSolid;
        aCanvas.Brush.Color := HexToColorDef(Item.AccentColorHex, aFocusCol);
        aCanvas.Pen.Style := psClear;
        aCanvas.RoundRect(IconR, RadIcon, RadIcon);
        aCanvas.Pen.Style := psSolid;
        aCanvas.Font.Size := ScF(32);
        aCanvas.Font.Style := [fsBold];
        if Length(Item.Title) > 0 then GlyphStr := UpperCase(Copy(Item.Title, 1, 1))
        else GlyphStr := 'A';
        DrawOutlinedText(
          aCanvas,
          IconR.Left + (EffIconSz - aCanvas.TextWidth(GlyphStr)) div 2,
          IconR.Top + (EffIconSz - aCanvas.TextHeight(GlyphStr)) div 2,
          GlyphStr,
          clWhite
        );
      end;
    end;
  end;

  // Tile title (and subtitle on wide/large cover tiles)
  if (aP.ColSpan >= 2) and (aP.RowSpan >= 2) then
    aCanvas.Font.Size := aTitleFontSz + Round(4 * GetUiScale)
  else
    aCanvas.Font.Size := aTitleFontSz;
  aCanvas.Font.Style := [fsBold];
  DisplayTitle := Item.Title;
  if aCanvas.TextWidth(DisplayTitle) > TileW - Sc(32) then
  begin
    while (Length(DisplayTitle) > 3) and (aCanvas.TextWidth(DisplayTitle + '...') > TileW - Sc(32)) do
      Delete(DisplayTitle, Length(DisplayTitle), 1);
    DisplayTitle := DisplayTitle + '...';
  end;

  if HasCover then
  begin
    if ((aP.ColSpan >= 2) or (aP.RowSpan >= 2)) and (Trim(Item.Subtitle) <> '') then
    begin
      DrawOutlinedText(aCanvas, R.Left + Pad18, R.Bottom - aTitleBottomOff - Sc(16), DisplayTitle, clWhite);
      aCanvas.Font.Size := aTitleFontSz - Round(4 * GetUiScale);
      if aCanvas.Font.Size < 8 then aCanvas.Font.Size := 8;
      aCanvas.Font.Style := [];
      SubStr := Trim(Item.Subtitle);
      if aCanvas.TextWidth(SubStr) > TileW - Sc(36) then
      begin
        while (Length(SubStr) > 3) and (aCanvas.TextWidth(SubStr + '...') > TileW - Sc(36)) do
          Delete(SubStr, Length(SubStr), 1);
        SubStr := SubStr + '...';
      end;
      DrawOutlinedText(aCanvas, R.Left + Pad18, R.Bottom - aTitleBottomOff + Sc(14), SubStr, $D4D4D8);
    end
    else
      DrawOutlinedText(aCanvas, R.Left + Pad18, R.Bottom - aTitleBottomOff + Sc(4), DisplayTitle, clWhite);
  end
  else
  begin
    TextX := R.Left + (TileW - aCanvas.TextWidth(DisplayTitle)) div 2;
    DrawOutlinedText(aCanvas, TextX, R.Bottom - aTitleBottomOff, DisplayTitle, clWhite);
  end;

  // Tile border (accent focus ring / amber reorder ring / subtle resting border)
  aCanvas.Brush.Style := bsClear;
  if aIsSelected then
  begin
    if FReorderMode then
      aCanvas.Pen.Color := aReorderCol
    else
      aCanvas.Pen.Color := aFocusCol;
    BorderW := Sc(4);
    if BorderW < 3 then BorderW := 3;
    aCanvas.Pen.Width := BorderW;
  end
  else
  begin
    aCanvas.Pen.Color := $52525B;
    BorderW := Sc(2);
    if BorderW < 1 then BorderW := 1;
    aCanvas.Pen.Width := BorderW;
  end;
  aCanvas.RoundRect(R, RadTile, RadTile);
end;

procedure TMainForm.PaintBoxUIPaint(Sender: TObject);
var
  C: TCanvas;
  W, H, I, Cols, VisRows, TotalRows, StartX, StartY, MarginX, ScrollPx, TileTop: Integer;
  TileSz, TileGp, IconSz, TileW, TileH, TitleFontSz, IconTopPad, TitleBottomOff: Integer;
  CurX, TabW, ClockW, ClockX, ClockY, DateW, ExitW, SetW, AddCatW, StatusX, NetTxtW, PadTxtW, TimerTxtW: Integer;
  AvailTabsW, UsedTabsW, FirstVisTab, LastVisTab, TabCount, SelDrawIdx: Integer;
  RadBtn, RadTab, BtnTop, BtnBot, TabTop, TabBot, TabTxtY: Integer;
  TabWidths: array of Integer;
  R, SelBaseR: TRect;
  Placements: TBentoPlacementArray;
  P: TBentoPlacement;
  IsSelected: Boolean;
  HeaderHint, AddCatStr, SettingsStr, ExitStr, NetStr, PadStr, TimerStr: string;
  FocusCol, ReorderCol: TColor;
  TimerRemSec, TimerRemMin: Int64;
begin
  if not Assigned(FConfig) then Exit;
  RebuildTileGlassIfNeeded;
  C := PaintBoxUI.Canvas;
  W := PaintBoxUI.Width;
  H := PaintBoxUI.Height;
  if (W <= 0) or (H <= 0) or (FTileGlass1x1 = nil) then Exit;

  MarginX := GetGridStartX;
  TileSz := GetTileSize;
  TileGp := GetTileGap;
  IconSz := GetTileIconSize;
  if FConfig.Settings.TileScale = 'small' then
  begin
    TitleFontSz := ScF(14);
    IconTopPad := Sc(20);
    TitleBottomOff := Sc(40);
  end
  else if FConfig.Settings.TileScale = 'large' then
  begin
    TitleFontSz := ScF(18);
    IconTopPad := Sc(32);
    TitleBottomOff := Sc(56);
  end
  else
  begin
    TitleFontSz := ScF(16);
    IconTopPad := Sc(26);
    TitleBottomOff := Sc(48);
  end;

  FocusCol := HexToColorDef(FConfig.Settings.AccentColorHex, RGBToColor(56, 189, 248));
  ReorderCol := RGBToColor(245, 158, 11);
  RadBtn := Sc(10);
  if RadBtn < 6 then RadBtn := 6;
  RadTab := Sc(12);
  if RadTab < 6 then RadTab := 6;

  // 1. Customizable fullscreen wallpaper
  C.Brush.Style := bsSolid;
  C.Brush.Color := $120F0F;
  C.FillRect(0, 0, W, H);
  if (FWallpaper.Width > 0) and (FWallpaper.Height > 0) then
    C.StretchDraw(Rect(0, 0, W, H), FWallpaper.Graphic);

  // 2. Top Header Row 1: App Title on left, Status / Settings / Exit / Clock on right
  C.Font.Name := 'Outfit';
  C.Font.Size := ScF(24);
  C.Font.Style := [fsBold];
  DrawOutlinedText(C, MarginX, Sc(28), 'PlayOnTV', clWhite);

  ClockW := C.TextWidth(FClockText);
  ClockX := W - MarginX - ClockW;
  if FConfig.Settings.ShowHeaderStatus then ClockY := Sc(20) else ClockY := Sc(28);
  DrawOutlinedText(C, ClockX, ClockY, FClockText, clWhite);

  if FConfig.Settings.ShowHeaderStatus and (FDateText <> '') then
  begin
    C.Font.Size := ScF(10);
    C.Font.Style := [fsBold];
    DateW := C.TextWidth(FDateText);
    DrawOutlinedText(C, W - MarginX - DateW, Sc(56), FDateText, $D4D4D8);
  end;

  BtnTop := Sc(28);
  BtnBot := Sc(68);
  C.Font.Size := ScF(13);
  C.Font.Style := [fsBold];
  ExitStr := I18n.T('main.exitBtn');
  ExitW := C.TextWidth(ExitStr) + Sc(28);
  if ExitW < Sc(96) then ExitW := Sc(96);
  FExitRect := Rect(ClockX - Sc(18) - ExitW, BtnTop, ClockX - Sc(18), BtnBot);

  SettingsStr := I18n.T('main.settingsBtn');
  SetW := C.TextWidth(SettingsStr) + Sc(28);
  if SetW < Sc(132) then SetW := Sc(132);
  FSettingsRect := Rect(FExitRect.Left - Sc(12) - SetW, BtnTop, FExitRect.Left - Sc(12), BtnBot);

  C.Brush.Style := bsClear;
  C.Pen.Color := $52525B;
  C.Pen.Width := 1;

  C.StretchDraw(FSettingsRect, FTopBtnGlass);
  C.RoundRect(FSettingsRect, RadBtn, RadBtn);
  DrawOutlinedText(C, FSettingsRect.Left + (SetW - C.TextWidth(SettingsStr)) div 2,
    BtnTop + ((BtnBot - BtnTop) - C.TextHeight(SettingsStr)) div 2, SettingsStr, clWhite);

  C.StretchDraw(FExitRect, FTopBtnGlass);
  C.RoundRect(FExitRect, RadBtn, RadBtn);
  DrawOutlinedText(C, FExitRect.Left + (ExitW - C.TextWidth(ExitStr)) div 2,
    BtnTop + ((BtnBot - BtnTop) - C.TextHeight(ExitStr)) div 2, ExitStr, clWhite);

  // Discreet optional status indicators (Network + Connected Gamepad) to the left of Settings
  StatusX := FSettingsRect.Left - Sc(18);
  if FConfig.Settings.ShowHeaderStatus and (FSettingsRect.Left > Sc(320)) then
  begin
    C.Font.Size := ScF(11);
    C.Font.Style := [fsBold];
    if FNetConnected then
      NetStr := I18n.T('main.statusOnline')
    else
      NetStr := I18n.T('main.statusOffline');
    NetTxtW := C.TextWidth(NetStr);
    StatusX := StatusX - NetTxtW;
    DrawOutlinedText(C, StatusX, Sc(40), NetStr, $E4E4E7);

    // Subtle colored dot left of network text
    C.Brush.Style := bsSolid;
    if FNetConnected then C.Brush.Color := RGBToColor(74, 222, 128)
    else C.Brush.Color := RGBToColor(248, 113, 113);
    C.Pen.Color := clBlack;
    C.Pen.Width := 1;
    C.Ellipse(StatusX - Sc(15), Sc(44), StatusX - Sc(5), Sc(54));
    StatusX := StatusX - Sc(28);

    if FInputMgr.GamepadConnected and (StatusX > Sc(280)) then
    begin
      PadStr := I18n.T('main.statusGamepad');
      PadTxtW := C.TextWidth(PadStr);
      StatusX := StatusX - PadTxtW;
      DrawOutlinedText(C, StatusX, Sc(40), PadStr, FocusCol);
      C.Brush.Style := bsSolid;
      C.Brush.Color := FocusCol;
      C.Pen.Color := clBlack;
      C.RoundRect(StatusX - Sc(22), Sc(43), StatusX - Sc(6), Sc(54), Sc(4), Sc(4));
      C.Brush.Color := clBlack;
      C.Ellipse(StatusX - Sc(19), Sc(47), StatusX - Sc(16), Sc(50));
      C.Ellipse(StatusX - Sc(12), Sc(47), StatusX - Sc(9), Sc(50));
      StatusX := StatusX - Sc(34);
    end;
  end;

  // Always show active Sleep / Power-Off countdown badge in the top bar
  if FSleepTimerActive and (StatusX > Sc(260)) then
  begin
    C.Font.Size := ScF(11);
    C.Font.Style := [fsBold];
    TimerRemSec := GetSleepTimerRemainingSec;
    if TimerRemSec <= 60 then
    begin
      if FSleepTimerAction = paSleep then
        TimerStr := 'ZZZ 0:' + Format('%.2d', [TimerRemSec])
      else
        TimerStr := 'OFF 0:' + Format('%.2d', [TimerRemSec]);
    end
    else
    begin
      TimerRemMin := (TimerRemSec + 59) div 60;
      if FSleepTimerAction = paSleep then
        TimerStr := I18n.Fmt('main.statusTimerSleep', ['min', IntToStr(TimerRemMin)])
      else
        TimerStr := I18n.Fmt('main.statusTimerOff', ['min', IntToStr(TimerRemMin)]);
    end;
    TimerTxtW := C.TextWidth(TimerStr);
    StatusX := StatusX - TimerTxtW;
    DrawOutlinedText(C, StatusX, Sc(40), TimerStr, RGBToColor(251, 191, 36));
    C.Brush.Style := bsSolid;
    C.Brush.Color := RGBToColor(251, 191, 36);
    C.Pen.Color := clBlack;
    C.Pen.Width := 1;
    C.Ellipse(StatusX - Sc(15), Sc(44), StatusX - Sc(5), Sc(54));
  end;

  // 3. Dedicated Header Row 2: Full-width Category Tabs strip below the title + "+ Category" button
  C.Font.Size := ScF(13);
  C.Font.Style := [fsBold];
  AddCatStr := I18n.T('main.addCategory');
  AddCatW := C.TextWidth(AddCatStr) + Sc(28);
  if AddCatW < Sc(128) then AddCatW := Sc(128);

  C.Font.Size := ScF(17);
  C.Font.Style := [fsBold];
  TabCount := Length(FConfig.Tabs);
  SetLength(FTabRects, TabCount);
  SetLength(TabWidths, TabCount);
  for I := 0 to TabCount - 1 do
  begin
    FTabRects[I] := Rect(0, 0, 0, 0);
    TabW := C.TextWidth(FConfig.Tabs[I].LabelText) + Sc(32);
    if TabW < Sc(108) then TabW := Sc(108);
    TabWidths[I] := TabW;
  end;

  AvailTabsW := W - MarginX * 2 - AddCatW - Sc(24);
  if AvailTabsW < Sc(240) then AvailTabsW := Sc(240);

  FirstVisTab := 0;
  LastVisTab := TabCount - 1;
  if TabCount > 0 then
  begin
    UsedTabsW := 0;
    for I := 0 to TabCount - 1 do
      UsedTabsW := UsedTabsW + TabWidths[I] + Sc(10);

    if UsedTabsW > AvailTabsW then
    begin
      FirstVisTab := FActiveTabIndex;
      if FirstVisTab < 0 then FirstVisTab := 0;
      if FirstVisTab > TabCount - 1 then FirstVisTab := TabCount - 1;
      LastVisTab := FirstVisTab;
      UsedTabsW := TabWidths[FirstVisTab] + Sc(10);

      while True do
      begin
        if (LastVisTab + 1 < TabCount) and (UsedTabsW + TabWidths[LastVisTab + 1] + Sc(10) <= AvailTabsW - Sc(44)) then
        begin
          Inc(LastVisTab);
          UsedTabsW := UsedTabsW + TabWidths[LastVisTab] + Sc(10);
        end
        else if (FirstVisTab - 1 >= 0) and (UsedTabsW + TabWidths[FirstVisTab - 1] + Sc(10) <= AvailTabsW - Sc(44)) then
        begin
          Dec(FirstVisTab);
          UsedTabsW := UsedTabsW + TabWidths[FirstVisTab] + Sc(10);
        end
        else
          Break;
      end;
    end;
  end;

  TabTop := Sc(86);
  TabBot := Sc(134);
  TabTxtY := TabTop + ((TabBot - TabTop) - C.TextHeight('Ag')) div 2;
  CurX := MarginX;
  if FirstVisTab > 0 then
  begin
    DrawOutlinedText(C, CurX, TabTxtY, '<', $A1A1AA);
    CurX := CurX + Sc(22);
  end;

  for I := FirstVisTab to LastVisTab do
  begin
    TabW := TabWidths[I];
    R := Rect(CurX, TabTop, CurX + TabW, TabBot);
    FTabRects[I] := R;
    if I = FActiveTabIndex then
    begin
      if FFocusOnTabs then
      begin
        C.StretchDraw(R, FTopBtnGlass);
        C.Brush.Style := bsClear;
        if FReorderMode then
        begin
          C.Pen.Color := ReorderCol;
          C.Pen.Width := Sc(4);
          if C.Pen.Width < 3 then C.Pen.Width := 3;
        end
        else
        begin
          C.Pen.Color := FocusCol;
          C.Pen.Width := Sc(3);
          if C.Pen.Width < 2 then C.Pen.Width := 2;
        end;
        C.RoundRect(R, RadTab, RadTab);
      end
      else
      begin
        C.Brush.Style := bsSolid;
        C.Brush.Color := FocusCol;
        C.Pen.Style := psClear;
        C.RoundRect(R.Left + Sc(10), R.Bottom - Sc(4), R.Right - Sc(10), R.Bottom, 2, 2);
        C.Pen.Style := psSolid;
      end;
      DrawOutlinedText(C, R.Left + (TabW - C.TextWidth(FConfig.Tabs[I].LabelText)) div 2, TabTxtY, FConfig.Tabs[I].LabelText, clWhite);
    end
    else
      DrawOutlinedText(C, R.Left + (TabW - C.TextWidth(FConfig.Tabs[I].LabelText)) div 2, TabTxtY, FConfig.Tabs[I].LabelText, $D4D4D8);
    CurX := CurX + TabW + Sc(10);
  end;

  if LastVisTab < TabCount - 1 then
  begin
    DrawOutlinedText(C, CurX, TabTxtY, '>', $A1A1AA);
    CurX := CurX + Sc(22);
  end;

  C.Font.Size := ScF(13);
  C.Font.Style := [fsBold];
  if CurX + Sc(6) + AddCatW > W - MarginX then
    FAddCatRect := Rect(W - MarginX - AddCatW, Sc(90), W - MarginX, Sc(130))
  else
    FAddCatRect := Rect(CurX + Sc(6), Sc(90), CurX + Sc(6) + AddCatW, Sc(130));
  C.StretchDraw(FAddCatRect, FTopBtnGlass);
  C.Brush.Style := bsClear;
  C.Pen.Color := $52525B;
  C.Pen.Width := 1;
  C.RoundRect(FAddCatRect, RadBtn, RadBtn);
  DrawOutlinedText(C, FAddCatRect.Left + (AddCatW - C.TextWidth(AddCatStr)) div 2,
    FAddCatRect.Top + ((FAddCatRect.Bottom - FAddCatRect.Top) - C.TextHeight(AddCatStr)) div 2, AddCatStr, clWhite);

  if Length(FSubmenuStack) > 0 then
  begin
    C.Font.Size := ScF(14);
    C.Font.Style := [fsBold];
    HeaderHint := FConfig.Tabs[FActiveTabIndex].LabelText + '  /  ' +
      FSubmenuStack[High(FSubmenuStack)].Title + '   ' + I18n.T('main.goBackHint');
    DrawOutlinedText(C, MarginX, Sc(148), HeaderHint, clWhite);
  end;

  // 4. Resizable 10-foot Bento tile grid with smooth vertical scroll & focus zoom/glow
  Cols := GetGridCols;
  VisRows := GetGridVisibleRows;
  EnsureSelectedRowVisible;
  StartX := MarginX;
  StartY := GetGridStartY;
  ScrollPx := Round(FScrollOffsetY);
  Placements := ComputeBentoLayout(Cols, TotalRows);

  // Clip smoothly to the grid viewport (leaving headroom for zoomed/glowing focused tile)
  C.ClipRect := Rect(0, StartY - Sc(14), W, H - Sc(54));
  C.Clipping := True;

  SelDrawIdx := -1;
  SelBaseR := Rect(0, 0, 0, 0);

  // Pass 1: draw non-selected tiles
  for I := 0 to High(Placements) do
  begin
    P := Placements[I];
    TileW := P.ColSpan * TileSz + (P.ColSpan - 1) * TileGp;
    TileH := P.RowSpan * TileSz + (P.RowSpan - 1) * TileGp;
    TileTop := StartY + P.Row * (TileSz + TileGp) - ScrollPx;

    if (TileTop + TileH < StartY - Sc(14)) or (TileTop > H - Sc(54)) then
      Continue;

    R := Rect(
      StartX + P.Col * (TileSz + TileGp),
      TileTop,
      StartX + P.Col * (TileSz + TileGp) + TileW,
      TileTop + TileH
    );
    IsSelected := (not FFocusOnTabs) and (P.Index = FSelectedTileIndex);
    if IsSelected then
    begin
      SelDrawIdx := I;
      SelBaseR := R;
      Continue;
    end;

    DrawSingleTile(C, P, R, False, TileSz, TileGp, IconSz, TitleFontSz, IconTopPad, TitleBottomOff, FocusCol, ReorderCol);
  end;

  // Pass 2: draw focused tile LAST on top with smooth zoom & glowing halo
  if SelDrawIdx >= 0 then
    DrawSingleTile(C, Placements[SelDrawIdx], SelBaseR, True, TileSz, TileGp, IconSz, TitleFontSz, IconTopPad, TitleBottomOff, FocusCol, ReorderCol);

  C.Clipping := False;
  C.ClipRect := Rect(0, 0, W, H);

  // Subtle vertical scroll indicators if grid has more rows than fit on screen
  C.Font.Size := ScF(16);
  C.Font.Style := [fsBold];
  if FScrollRow > 0 then
    DrawOutlinedText(C, W - Sc(40), StartY + Sc(6), '^', FocusCol);
  if FScrollRow + VisRows < TotalRows then
    DrawOutlinedText(C, W - Sc(40), StartY + VisRows * (TileSz + TileGp) - TileGp - Sc(28), 'v', FocusCol);

  DrawBottomHints(C, W, H);
  if FShowPowerOverlay then DrawPowerOverlay(C, W, H);
  if FPendingMinimize and (FLaunchingTitle <> '') then DrawLaunchingOverlay(C, W, H);
  if (FToastMsg <> '') and (GetTickCount64 < FToastExpireTick) then DrawToastOverlay(C, W, H);
end;

procedure TMainForm.ShowToast(const AMsg: string; AIsError: Boolean = True; ADurationMs: QWord = 5500);
begin
  FToastMsg := Trim(AMsg);
  FToastIsError := AIsError;
  if FToastMsg <> '' then
  begin
    FToastExpireTick := GetTickCount64 + ADurationMs;
    if AIsError then PlaySfx(uskError);
  end
  else
    FToastExpireTick := 0;
  PaintBoxUI.Invalidate;
end;

procedure TMainForm.DrawToastOverlay(aCanvas: TCanvas; aW, aH: Integer);
var
  DispMsg: string;
  MaxBoxW, BoxW, BoxH, BoxX, BoxY, PadSide, BadgeSz: Integer;
  BoxR, BadgeR: TRect;
  BorderCol, BgCol, BadgeCol: TColor;
begin
  if FToastMsg = '' then Exit;
  aCanvas.Font.Name := 'Segoe UI';
  aCanvas.Font.Size := ScF(13);
  aCanvas.Font.Style := [fsBold];

  PadSide := Sc(92);
  BoxH := Sc(52);
  MaxBoxW := aW - Sc(140);
  if MaxBoxW < Sc(360) then MaxBoxW := Sc(360);
  DispMsg := FToastMsg;
  if aCanvas.TextWidth(DispMsg) > MaxBoxW - PadSide then
  begin
    while (Length(DispMsg) > 8) and (aCanvas.TextWidth(DispMsg + '...') > MaxBoxW - PadSide) do
      Delete(DispMsg, Length(DispMsg), 1);
    DispMsg := DispMsg + '...';
  end;

  BoxW := aCanvas.TextWidth(DispMsg) + PadSide;
  if BoxW < Sc(360) then BoxW := Sc(360);
  if BoxW > MaxBoxW then BoxW := MaxBoxW;
  BoxX := (aW - BoxW) div 2;
  BoxY := aH - Sc(118);
  BoxR := Rect(BoxX, BoxY, BoxX + BoxW, BoxY + BoxH);

  if FToastIsError then
  begin
    BgCol := RGBToColor(42, 16, 22);
    BorderCol := RGBToColor(244, 63, 94);
    BadgeCol := RGBToColor(225, 29, 72);
  end
  else
  begin
    BgCol := RGBToColor(16, 38, 32);
    BorderCol := RGBToColor(52, 211, 153);
    BadgeCol := RGBToColor(16, 185, 129);
  end;

  aCanvas.Brush.Style := bsSolid;
  aCanvas.Brush.Color := BgCol;
  aCanvas.Pen.Color := BorderCol;
  aCanvas.Pen.Width := Sc(2);
  if aCanvas.Pen.Width < 2 then aCanvas.Pen.Width := 2;
  aCanvas.RoundRect(BoxR, Sc(14), Sc(14));
  aCanvas.Pen.Width := 1;

  BadgeSz := Sc(32);
  BadgeR := Rect(BoxR.Left + Sc(14), BoxR.Top + Sc(12), BoxR.Left + Sc(14) + BadgeSz, BoxR.Bottom - Sc(12));
  aCanvas.Brush.Color := BadgeCol;
  aCanvas.Pen.Color := BadgeCol;
  aCanvas.RoundRect(BadgeR, Sc(8), Sc(8));
  aCanvas.Brush.Style := bsClear;
  aCanvas.Font.Color := clWhite;
  if FToastIsError then
    aCanvas.TextOut(BadgeR.Left + (BadgeSz - aCanvas.TextWidth('!')) div 2,
      BadgeR.Top + ((BadgeR.Bottom - BadgeR.Top) - aCanvas.TextHeight('!')) div 2, '!')
  else
    aCanvas.TextOut(BadgeR.Left + (BadgeSz - aCanvas.TextWidth('i')) div 2,
      BadgeR.Top + ((BadgeR.Bottom - BadgeR.Top) - aCanvas.TextHeight('i')) div 2, 'i');

  aCanvas.Font.Color := clWhite;
  aCanvas.TextOut(BoxR.Left + Sc(60), BoxR.Top + (BoxH - aCanvas.TextHeight(DispMsg)) div 2, DispMsg);
end;

procedure TMainForm.DrawBottomHints(aCanvas: TCanvas; aW, aH: Integer);
var
  HintLine, ActStr: string;
  RemSec: Int64;
  MarginX, HintY: Integer;
begin
  MarginX := GetGridStartX;
  HintY := aH - Sc(48);
  aCanvas.Font.Size := ScF(13);
  aCanvas.Font.Style := [fsBold];
  if FReorderMode then
  begin
    if FFocusOnTabs then
      HintLine := I18n.T('main.reorderTabBanner')
    else
      HintLine := I18n.T('main.reorderTileBanner');
    DrawOutlinedText(aCanvas, MarginX, HintY, HintLine, RGBToColor(251, 191, 36));
    Exit;
  end;

  // Highlight an imminent scheduled sleep / power-off countdown during the final 60 seconds
  if FSleepTimerActive then
  begin
    RemSec := GetSleepTimerRemainingSec;
    if RemSec <= 60 then
    begin
      if FSleepTimerAction = paSleep then
        ActStr := I18n.T('main.powerTimerActSleep')
      else
        ActStr := I18n.T('main.powerTimerActOff');
      HintLine := I18n.Fmt('main.powerTimerBanner', ['action', ActStr, 'sec', IntToStr(RemSec)]);
      DrawOutlinedText(aCanvas, MarginX, HintY, HintLine, RGBToColor(251, 191, 36));
      Exit;
    end;
  end;

  case FInputMgr.ActiveMode of
    idmKeyboard:
      HintLine := I18n.T('main.hintKeyboard');
    idmGamepad:
      HintLine := I18n.T('main.hintGamepad');
    idmRemote:
      HintLine := I18n.T('main.hintRemote');
  end;
  DrawOutlinedText(aCanvas, MarginX, HintY, HintLine, clWhite);
end;

procedure TMainForm.DrawPowerOverlay(aCanvas: TCanvas; aW, aH: Integer);
var
  Labels: array[0..5] of string;
  BoxR, RowR: TRect;
  I, OvlHalfW, OvlHalfH, OvlPad, OvlTopOff, OvlRowStep, OvlRowH, RadOvl, RadRow: Integer;
  FocusCol, TextCol: TColor;
begin
  Labels[0] := I18n.T('main.powerOpt0');
  Labels[1] := I18n.T('main.powerOpt1');
  Labels[2] := I18n.T('main.powerOpt2');
  Labels[3] := I18n.T('main.powerOpt3');
  Labels[4] := I18n.Fmt('main.powerOpt4', ['value', FormatSleepTimerValue]);
  Labels[5] := I18n.T('main.powerOpt5');

  OvlHalfW := Sc(280);
  OvlHalfH := Sc(250);
  OvlPad := Sc(32);
  OvlTopOff := Sc(88);
  OvlRowStep := Sc(64);
  OvlRowH := Sc(54);
  RadOvl := Sc(20);
  if RadOvl < 12 then RadOvl := 12;
  RadRow := Sc(12);
  if RadRow < 8 then RadRow := 8;

  FocusCol := HexToColorDef(FConfig.Settings.AccentColorHex, RGBToColor(56, 189, 248));
  BoxR := Rect(aW div 2 - OvlHalfW, aH div 2 - OvlHalfH, aW div 2 + OvlHalfW, aH div 2 + OvlHalfH);
  aCanvas.StretchDraw(BoxR, FOverlayGlass);
  aCanvas.Brush.Style := bsClear;
  aCanvas.Pen.Color := $71717A;
  aCanvas.Pen.Width := Sc(2);
  if aCanvas.Pen.Width < 2 then aCanvas.Pen.Width := 2;
  aCanvas.RoundRect(BoxR, RadOvl, RadOvl);

  aCanvas.Font.Size := ScF(20);
  aCanvas.Font.Style := [fsBold];
  DrawOutlinedText(aCanvas, BoxR.Left + OvlPad, BoxR.Top + Sc(24), I18n.T('main.powerTitle'), clWhite);

  aCanvas.Font.Size := ScF(15);
  aCanvas.Font.Style := [fsBold];
  for I := 0 to 5 do
  begin
    RowR := Rect(BoxR.Left + OvlPad, BoxR.Top + OvlTopOff + I * OvlRowStep, BoxR.Right - OvlPad, BoxR.Top + OvlTopOff + I * OvlRowStep + OvlRowH);
    aCanvas.Brush.Style := bsSolid;
    if I = FPowerSelection then
    begin
      aCanvas.Brush.Color := $27272A;
      aCanvas.Pen.Color := FocusCol;
    end
    else
    begin
      aCanvas.Brush.Color := $1E1B1B;
      aCanvas.Pen.Color := $3F3F46;
    end;
    aCanvas.Pen.Width := Sc(2);
    if aCanvas.Pen.Width < 2 then aCanvas.Pen.Width := 2;
    aCanvas.RoundRect(RowR, RadRow, RadRow);
    if (I = 4) and FSleepTimerActive then
      TextCol := RGBToColor(251, 191, 36)
    else
      TextCol := clWhite;
    DrawOutlinedText(aCanvas, RowR.Left + Sc(20), RowR.Top + (OvlRowH - aCanvas.TextHeight(Labels[I])) div 2, Labels[I], TextCol);
  end;
end;

procedure TMainForm.DrawLaunchingOverlay(aCanvas: TCanvas; aW, aH: Integer);
var
  BoxR, DotR: TRect;
  TitleTxt, HintTxt: string;
  FocusCol: TColor;
  I, DotsStartX, HalfW, HalfH, DotSz, DotGap, RadOvl: Integer;
begin
  HalfW := Sc(280);
  HalfH := Sc(88);
  DotSz := Sc(14);
  if DotSz < 8 then DotSz := 8;
  DotGap := Sc(16);
  RadOvl := Sc(20);
  if RadOvl < 12 then RadOvl := 12;

  FocusCol := HexToColorDef(FConfig.Settings.AccentColorHex, RGBToColor(56, 189, 248));
  BoxR := Rect(aW div 2 - HalfW, aH div 2 - HalfH, aW div 2 + HalfW, aH div 2 + HalfH);
  aCanvas.StretchDraw(BoxR, FLaunchGlass);
  aCanvas.Brush.Style := bsClear;
  aCanvas.Pen.Color := FocusCol;
  aCanvas.Pen.Width := Sc(2);
  if aCanvas.Pen.Width < 2 then aCanvas.Pen.Width := 2;
  aCanvas.RoundRect(BoxR, RadOvl, RadOvl);

  aCanvas.Font.Size := ScF(20);
  aCanvas.Font.Style := [fsBold];
  TitleTxt := I18n.Fmt('main.launchingTitle', ['title', FLaunchingTitle]);
  if aCanvas.TextWidth(TitleTxt) > (BoxR.Right - BoxR.Left - Sc(48)) then
  begin
    while (Length(TitleTxt) > 6) and (aCanvas.TextWidth(TitleTxt + '...') > (BoxR.Right - BoxR.Left - Sc(48))) do
      Delete(TitleTxt, Length(TitleTxt), 1);
    TitleTxt := TitleTxt + '...';
  end;
  DrawOutlinedText(
    aCanvas,
    BoxR.Left + ((BoxR.Right - BoxR.Left) - aCanvas.TextWidth(TitleTxt)) div 2,
    BoxR.Top + Sc(34),
    TitleTxt,
    clWhite
  );

  // Subtle animated 4-dot progress indicator
  DotsStartX := BoxR.Left + ((BoxR.Right - BoxR.Left) - (4 * DotSz + 3 * DotGap)) div 2;
  for I := 0 to 3 do
  begin
    DotR := Rect(DotsStartX + I * (DotSz + DotGap), BoxR.Top + Sc(88),
      DotsStartX + I * (DotSz + DotGap) + DotSz, BoxR.Top + Sc(88) + DotSz);
    aCanvas.Brush.Style := bsSolid;
    if I = FLaunchAnimStep then
      aCanvas.Brush.Color := FocusCol
    else
      aCanvas.Brush.Color := $3F3F46;
    aCanvas.Pen.Style := psClear;
    aCanvas.Ellipse(DotR);
    aCanvas.Pen.Style := psSolid;
  end;

  aCanvas.Font.Size := ScF(12);
  aCanvas.Font.Style := [fsBold];
  HintTxt := I18n.T('main.launchingHint');
  DrawOutlinedText(
    aCanvas,
    BoxR.Left + ((BoxR.Right - BoxR.Left) - aCanvas.TextWidth(HintTxt)) div 2,
    BoxR.Bottom - Sc(40),
    HintTxt,
    $D4D4D8
  );
end;

end.