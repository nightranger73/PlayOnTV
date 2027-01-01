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
  Classes, SysUtils, Types, Math, DateUtils, Forms, Controls, Graphics, Dialogs, ExtCtrls, Process,
  LCLType, IntfGraphics, GraphType, FPImage, fpjson,
  uTypes, uInputManager, uAppDiscovery, uSystemPower, uDisplayColor, uScreenInhibit, uUiAudio,
  uConfigDialog, uDialogCommon, uI18n, uMainHelpers, uAudioControl, uQuickPanel, uWebCompanion, uIptvPlayer;

type
  TAtvCardHit = record
    TabIdx: Integer;
    ItemIdx: Integer;
    IsAdd: Boolean;
    Rect: TRect;
  end;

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
    procedure FormResize(Sender: TObject);
    procedure FormPaint(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure PaintBoxUIMouseDown(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure PaintBoxUIMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Integer);
    procedure PaintBoxUIPaint(Sender: TObject);
    procedure ProcessMonitorTimerTimer(Sender: TObject);
    procedure RestoreTimerTimer(Sender: TObject);
    procedure AnimTimerTimer(Sender: TObject);
  private
    FConfig: TLauncherConfig;
    FConfigFile: string;
    FInputMgr: TInputManager;
    FWallpaper: TPicture;
    FCachedWallpaperBmp: TBitmap;
    FCachedWpW: Integer;
    FCachedWpH: Integer;
    FTileGlass1x1: TBitmap;
    FTileGlass2x1: TBitmap;
    FTileGlass1x2: TBitmap;
    FTileGlass2x2: TBitmap;
    FFavTileGlass: TBitmap;
    FTileGlassSize: Integer;
    FFavTileGlassSize: Integer;
    FTileGlassScaleKey: Integer;
    FTopBtnGlass: TBitmap;
    FOverlayGlass: TBitmap;
    FLaunchGlass: TBitmap;
    FIdleDimBmp: TBitmap;
    FIdleDimBmpAlpha: Integer;
    FLastUserActivityTick: QWord;
    FIdleDimActive: Boolean;
    FIdleDimAlpha: Double;
    FLastMouseWakePt: TPoint;
    FIdleClockDriftStep: Integer;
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
    FDesignMode: Boolean;
    FSubmenuStack: array of TLauncherItem;
    FFavRecentItems: array of TLauncherItem;
    FRunningProcess: TProcess;
    FRunningProcessPid: Integer;
    FRunningCommandLine: string;
    FRunningSharedPwa: Boolean;
    FRunningShellApp: Boolean;
    FRunningItemId: string;
    FRunningItemTitle: string;
    FRunningItemIsPWA: Boolean;
    FRunningSiteProfile: string;
    FPwaPicDirty: Boolean;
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
    FVirtKbLaunchQueued: Boolean;
    FQuickPanelOpen: Boolean;
    FQuickPanelLaunchQueued: Boolean;
    FQuickPanelAllowOverNative: Boolean;
    FKillExternalQueued: Boolean;
    FWaylandUinputWarned: Boolean;
    FCompanionQrOpen: Boolean;
    FLastOverlayClosedTick: QWord;
    FCompanionTimer: TTimer;
    FLastCompanionSnapTick: QWord;
    FShowPowerOverlay: Boolean;
    FPowerSelection: Integer;
    FShowContextMenu: Boolean;
    FContextSelection: Integer;
    FContextHasTile: Boolean;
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
    FAddCatRect, FQuickPanelRect, FSettingsRect, FExitRect, FDesignBadgeRect, FUpdateBadgeRect: TRect;

    FAtvHeroRect: TRect;
    FAtvScrollY: Integer;
    FAtvRowScrollX: array of Integer;
    FAtvCardHits: array of TAtvCardHit;
    FStartupTick: QWord;
    FLaunchedViaAutostart: Boolean;
    FStartupFocusGuardActive: Boolean;
    FStartupFocusGuardUntilTick: QWord;
    FLastStartupFocusRetryTick: QWord;
    FStartupFocusReclaimedLogged: Boolean;
    FStartupFocusTimer: TTimer;
    FUpdateCheckStarted: Boolean;
    FUpdateCheckThread: TUpdateCheckThread;
    FUpdateInfo: TUpdateCheckInfo;
    FHasUpdateNotice: Boolean;
    FDispWatchArmed: Boolean;
    FDispWatchOffSinceTick: QWord;
    FDispWatchLastCheckTick: QWord;
    FDispWatchCooldownUntilTick: QWord;
    FLastClockTick: QWord;
    FDispWatchTriggeredByCec: Boolean;
    FDispWatchLastToastSec: Integer;
    FLiveTvActive: Boolean;
    FLiveTvLaunchQueued: Boolean;
    FPendingLiveTvCountry: string;
    FPendingLiveTvProvider: string;
    FPendingLiveTvCustomUrl: string;
    FPendingSendUrl: string;
    FPendingSendMode: string;
    function GetUiScale: Double;
    function Sc(aPx: Integer): Integer;
    function ScF(aFontPt: Integer): Integer;
    procedure PlaySfx(aKind: TUISoundKind);
    procedure ResetScrollAndFocusAnim(aSnapScroll: Boolean);
    function GetTileSizeForScale(aFavFixed: Boolean): Integer;
    function GetTileSize: Integer;
    function GetTileGap: Integer;
    function GetTileIconSize: Integer;
    function GetTileCornerRadius(ABasePx: Integer = 22; AMinPx: Integer = 10): Integer;
    function HasFavRecentTab: Boolean;
    function GetTotalTabCount: Integer;
    function IsFavRecentTabIndex(AVisTabIdx: Integer): Boolean;
    function IsCurrentTabVirtual: Boolean;
    function IsFavRecentFixedTileGrid: Boolean;
    function ToRealTabIndex(AVisTabIdx: Integer): Integer;
    function GetTabDisplayLabel(AVisTabIdx: Integer): string;
    function GetTabIconId(AVisTabIdx: Integer): string;
    function GetTabItemsCount(AVisTabIdx: Integer): Integer;
    function GetTabItem(AVisTabIdx, AItemIdx: Integer): TLauncherItem;
    procedure RebuildFavRecentList;
    procedure ToggleSelectedFavorite;
    function HasSelectableGridTile: Boolean;
    procedure SyncFocusForEmptyTab;
    function GetContextMenuCount: Integer;
    function ActiveLayoutMode: string;
    function GetSideRailWidth: Integer;
    procedure SetLayoutModeAndSave(const ANewMode: string);
    procedure PaintSideRail(aCanvas: TCanvas; aW, aH: Integer; aFocusCol, aReorderCol: TColor);
    procedure PaintAndroidTvLayout(aCanvas: TCanvas; aW, aH: Integer; aFocusCol, aReorderCol: TColor);
    function GetGridStartX: Integer;
    function GetGridLeftX: Integer;
    function GetGridStartY: Integer;
    function GetTileGlassBitmap(ColSpan, RowSpan: Integer): TBitmap;
    procedure RebuildTileGlassIfNeeded;
    procedure ApplyTargetMonitorBounds;
    procedure DrawFolderCategoryIcon(aCanvas: TCanvas; const aIconR: TRect; const aIconKey: string; aAccentCol: TColor);
    procedure DrawSingleTile(aCanvas: TCanvas; const aP: TBentoPlacement; const aBaseR: TRect;
      aIsSelected: Boolean; aTileSz, aTileGp, aIconSz, aTitleFontSz, aIconTopPad, aTitleBottomOff: Integer;
      aFocusCol, aReorderCol: TColor);
    procedure HandleNavAction(Sender: TObject; aAction: TNavAction);
    procedure HandleDeviceChanged(Sender: TObject; aNewMode: TInputDeviceMode);
    procedure HandleFocusGuardChanged(Sender: TObject; aIsSuspended: Boolean);
    function GetCurrentItemsCount: Integer;
    function GetCurrentItem(aIdx: Integer): TLauncherItem;
    function GetGridColsForScale(aFavFixed: Boolean): Integer;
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
    procedure OpenUpdateDialog(AAutoCheck: Boolean);
    procedure SetDesignMode(aEnable: Boolean);
    procedure CreateNewCategoryPrompt;
    procedure LaunchSelected;
    procedure LaunchItemObject(Item: TLauncherItem; ARecordHistory: Boolean);
    procedure OpenSentUrlOnTV(const AUrl, AMode: string);
    procedure DoOpenPendingSendUrlAsync(Data: PtrInt);
    procedure CompleteDeferredMinimize(aFocusExternalWnd: PtrUInt);
    procedure RestoreLauncherToForeground;
    procedure StartupFocusTimerTimer(Sender: TObject);
    procedure CancelStartupFocusGuard;
    procedure HandleActivateSignalIfPresent;
    function IsExternalOverlayOpen: Boolean;
    procedure FinishExternalAppSession(aRestoreWindow: Boolean);
    procedure OpenExternalVirtualKeyboard;
    procedure DoOpenExtVirtKbAsync(Data: PtrInt);
    function FindLauncherItemById(const AId: string): TLauncherItem;
    procedure HandlePwaPictureChange(const AState: TQuickPictureState);
    procedure QueueOpenQuickPanel(AAllowOverNative: Boolean = False);
    procedure OpenQuickPanel(AAllowOverNative: Boolean = False);
    procedure DoOpenQuickPanelAsync(Data: PtrInt);
    procedure OpenLiveTvPlayer(const ACountryOverride: string = '';
      const AProviderOverride: string = ''; const ACustomPlaylistOverride: string = '');
    procedure DoOpenLiveTvAsync(Data: PtrInt);
    procedure OpenCompanionQR(AExternalMode: Boolean);
    procedure SyncWebCompanionState;
    procedure PushCompanionStateSnapshot;
    procedure CompanionTimerTimer(Sender: TObject);
    procedure ExecuteCompanionCmd(const Cmd: TCompanionCmd);
    function WaitForExternalFocusBeforeClose(const APrevWinRef: string; AMaxWaitMs: Integer = 450): Boolean;
    procedure DoKillExternalAppAsync(Data: PtrInt);
    procedure KillRunningExternalApp;
    function GetSleepTimerRemainingSec: Int64;
    function FormatSleepTimerValue: string;
    procedure CycleSleepTimerPreset(Delta: Integer);
    procedure CancelSleepTimer;
    procedure ResetDisplayOffWatcher(ACooldownMs: QWord);
    procedure PollDisplayOffSuspend(NowTick: QWord);
    procedure ExecutePowerChoice(aIdx: Integer);
    procedure OpenTileContextMenu;
    procedure ExecuteContextChoice(aIdx: Integer);
    procedure ShowToast(const AMsg: string; AIsError: Boolean = True; ADurationMs: QWord = 5500);
    procedure DrawToastOverlay(aCanvas: TCanvas; aW, aH: Integer);
    procedure DrawBottomHints(aCanvas: TCanvas; aW, aH: Integer);
    procedure DrawPowerOverlay(aCanvas: TCanvas; aW, aH: Integer);
    procedure DrawContextMenuOverlay(aCanvas: TCanvas; aW, aH: Integer);
    procedure DrawLaunchingOverlay(aCanvas: TCanvas; aW, aH: Integer);
    procedure NoteUserActivity;
    function WakeFromIdleDim: Boolean;
    procedure DrawIdleDimOverlay(aCanvas: TCanvas; aW, aH: Integer);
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
  if (not Visible) or (WindowState = wsMinimized) or (not Application.Active) or
     FPendingMinimize or IsEmbeddedModalActive or (Screen.ActiveForm <> Self) or
     (Assigned(FInputMgr) and (FInputMgr.ExternalAppRunning or FInputMgr.InputsSuspended)) then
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

  // 3. Launcher inactivity OLED screen dimmer (only when foreground & idle on launcher)
  if Assigned(FConfig) and (FConfig.Settings.IdleDimMinutes > 0) and
     (not FLiveTvActive) and (not IsExternalOverlayOpen) and
     (not FShowPowerOverlay) and (not FShowContextMenu) then
  begin
    if (not FIdleDimActive) and
       (NowTick - FLastUserActivityTick >= QWord(FConfig.Settings.IdleDimMinutes) * 60000) then
    begin
      FIdleDimActive := True;
      FIdleClockDriftStep := 0;
    end;
  end
  else
    FIdleDimActive := False;

  if FIdleDimActive and Assigned(FConfig) then
  begin
    if Abs(FConfig.Settings.IdleDimPercent - FIdleDimAlpha) > 0.35 then
    begin
      FIdleDimAlpha := FIdleDimAlpha + (FConfig.Settings.IdleDimPercent - FIdleDimAlpha) * (1.0 - Exp(-3.0 * Dt));
      if Abs(FConfig.Settings.IdleDimPercent - FIdleDimAlpha) <= 0.35 then
        FIdleDimAlpha := FConfig.Settings.IdleDimPercent;
      NeedRepaint := True;
    end
    else
      FIdleDimAlpha := FConfig.Settings.IdleDimPercent;
  end
  else if FIdleDimAlpha > 0.35 then
  begin
    FIdleDimAlpha := FIdleDimAlpha * Exp(-18.0 * Dt);
    if FIdleDimAlpha <= 0.35 then
      FIdleDimAlpha := 0.0;
    NeedRepaint := True;
  end
  else
    FIdleDimAlpha := 0.0;

  // 4. Gentle breathing accent glow on the focused tile (paused while fully dimmed to save power)
  if (not FIdleDimActive) and (not FFocusOnTabs) and (not FShowPowerOverlay) and (not FShowContextMenu) and
     (ActiveLayoutMode <> 'android-tv') then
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

procedure TMainForm.NoteUserActivity;
begin
  FLastUserActivityTick := GetTickCount64;
  if FIdleDimActive then
  begin
    FIdleDimActive := False;
    PaintBoxUI.Invalidate;
  end;
end;

function TMainForm.WakeFromIdleDim: Boolean;
begin
  Result := FIdleDimActive or (FIdleDimAlpha >= 8.0);
  FLastUserActivityTick := GetTickCount64;
  if FIdleDimActive or (FIdleDimAlpha > 0.0) then
  begin
    FIdleDimActive := False;
    PaintBoxUI.Invalidate;
  end;
end;

function TMainForm.ActiveLayoutMode: string;
begin
  if not Assigned(FConfig) then
  begin
    Result := 'bento';
    Exit;
  end;
  Result := NormalizeLayoutMode(FConfig.Settings.LayoutMode);
  if (Result = 'android-tv') and (Length(FSubmenuStack) > 0) then
    Result := 'bento';
end;

function TMainForm.GetSideRailWidth: Integer;
begin
  if ActiveLayoutMode <> 'side-rail' then
  begin
    Result := 0;
    Exit;
  end;
  // Constant icon-rail width reserved for the Bento grid so focusing/expanding
  // the Side Rail overlays cleanly over the left edge without shifting tiles.
  Result := Sc(86);
end;

procedure TMainForm.SetLayoutModeAndSave(const ANewMode: string);
var
  NormMode: string;
begin
  if not Assigned(FConfig) then Exit;
  NormMode := NormalizeLayoutMode(ANewMode);
  if NormalizeLayoutMode(FConfig.Settings.LayoutMode) = NormMode then Exit;
  FConfig.Settings.LayoutMode := NormMode;
  FFocusOnTabs := False;
  FReorderMode := False;
  FScrollRow := 0;
  FAtvScrollY := 0;
  SetLength(FAtvRowScrollX, 0);
  SyncFocusForEmptyTab;
  ResetScrollAndFocusAnim(True);
  RebuildTileGlassIfNeeded;
  FConfig.SaveToFile(FConfigFile);
  PlaySfx(uskTab);
  ShowToast(I18n.Fmt('main.layoutSwitchedToast', ['mode', GetLayoutModeDisplayLabel(NormMode)]), False, 2400);
  PaintBoxUI.Invalidate;
end;

function TMainForm.GetTileSizeForScale(aFavFixed: Boolean): Integer;
var
  BaseSz, Cols, TileGp, AvailW: Integer;
begin
  BaseSz := 232;
  if Assigned(FConfig) then
  begin
    if FConfig.Settings.TileScale = 'small' then BaseSz := 192
    else if FConfig.Settings.TileScale = 'large' then BaseSz := 276;
  end;
  if aFavFixed then
    BaseSz := Round(BaseSz * 1.5);
  TileGp := GetTileGap;
  AvailW := PaintBoxUI.Width - GetGridStartX * 2 - GetSideRailWidth;
  Cols := GetGridColsForScale(aFavFixed);
  if (Cols > 0) and (AvailW > 0) then
    Result := (AvailW - (Cols - 1) * TileGp) div Cols
  else
    Result := Sc(BaseSz);
  if Result < 112 then Result := 112;
end;

function TMainForm.GetTileSize: Integer;
begin
  Result := GetTileSizeForScale(IsFavRecentFixedTileGrid);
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
begin
  Result := Round(GetTileSize * 0.50);
  if Result < 56 then Result := 56;
end;

function TMainForm.GetTileCornerRadius(ABasePx: Integer = 22; AMinPx: Integer = 10): Integer;
begin
  if Assigned(FConfig) and (not FConfig.Settings.TileRoundedCorners) then
    Exit(0);
  Result := Sc(ABasePx);
  if Result < AMinPx then Result := AMinPx;
end;

function TMainForm.HasFavRecentTab: Boolean;
begin
  Result := Assigned(FConfig) and FConfig.Settings.ShowFavoritesRecentTab;
end;

function TMainForm.GetTotalTabCount: Integer;
begin
  if not Assigned(FConfig) then Exit(0);
  Result := Length(FConfig.Tabs) + Ord(HasFavRecentTab);
end;

function TMainForm.IsFavRecentTabIndex(AVisTabIdx: Integer): Boolean;
begin
  Result := HasFavRecentTab and (AVisTabIdx = 0);
end;

function TMainForm.IsCurrentTabVirtual: Boolean;
begin
  Result := (Length(FSubmenuStack) = 0) and IsFavRecentTabIndex(FActiveTabIndex);
end;

function TMainForm.IsFavRecentFixedTileGrid: Boolean;
begin
  Result := IsCurrentTabVirtual and (ActiveLayoutMode <> 'android-tv');
end;

function TMainForm.ToRealTabIndex(AVisTabIdx: Integer): Integer;
begin
  if HasFavRecentTab then
    Result := AVisTabIdx - 1
  else
    Result := AVisTabIdx;
end;

function TMainForm.GetTabDisplayLabel(AVisTabIdx: Integer): string;
var
  RealIdx: Integer;
begin
  if IsFavRecentTabIndex(AVisTabIdx) then
    Exit(I18n.T('tabs.favoritesRecent'));
  RealIdx := ToRealTabIndex(AVisTabIdx);
  if Assigned(FConfig) and (RealIdx >= 0) and (RealIdx < Length(FConfig.Tabs)) then
    Result := FConfig.Tabs[RealIdx].DisplayLabel
  else
    Result := '';
end;

function TMainForm.GetTabIconId(AVisTabIdx: Integer): string;
var
  RealIdx: Integer;
begin
  if IsFavRecentTabIndex(AVisTabIdx) then
    Exit('favorites');
  RealIdx := ToRealTabIndex(AVisTabIdx);
  if Assigned(FConfig) and (RealIdx >= 0) and (RealIdx < Length(FConfig.Tabs)) then
    Result := FConfig.Tabs[RealIdx].ResolvedIconId
  else
    Result := 'folder';
end;

function TMainForm.GetTabItemsCount(AVisTabIdx: Integer): Integer;
var
  RealIdx: Integer;
begin
  if IsFavRecentTabIndex(AVisTabIdx) then
    Exit(Length(FFavRecentItems));
  RealIdx := ToRealTabIndex(AVisTabIdx);
  if Assigned(FConfig) and (RealIdx >= 0) and (RealIdx < Length(FConfig.Tabs)) then
    Result := Length(FConfig.Tabs[RealIdx].Items)
  else
    Result := 0;
end;

function TMainForm.GetTabItem(AVisTabIdx, AItemIdx: Integer): TLauncherItem;
var
  RealIdx: Integer;
begin
  if IsFavRecentTabIndex(AVisTabIdx) then
  begin
    if (AItemIdx >= 0) and (AItemIdx <= High(FFavRecentItems)) then
      Exit(FFavRecentItems[AItemIdx])
    else
      Exit(nil);
  end;
  RealIdx := ToRealTabIndex(AVisTabIdx);
  if Assigned(FConfig) and (RealIdx >= 0) and (RealIdx < Length(FConfig.Tabs)) and
     (AItemIdx >= 0) and (AItemIdx < Length(FConfig.Tabs[RealIdx].Items)) then
    Result := FConfig.Tabs[RealIdx].Items[AItemIdx]
  else
    Result := nil;
end;

procedure TMainForm.RebuildFavRecentList;
const
  MAX_FAVORITES = 8;
  MAX_RECENT_NON_FAV = 6;
var
  Favs, Recents: array of TLauncherItem;
  I, J, FavCnt, RecCnt: Integer;
  Tmp: TLauncherItem;

  procedure CollectRecursive(Item: TLauncherItem);
  var
    CIdx, N: Integer;
  begin
    if not Assigned(Item) then Exit;
    if Item.IsFavorite then
    begin
      N := Length(Favs);
      SetLength(Favs, N + 1);
      Favs[N] := Item;
    end
    else if (Item.LastLaunchedUnix > 0) and (Item.Kind <> likSubmenu) then
    begin
      N := Length(Recents);
      SetLength(Recents, N + 1);
      Recents[N] := Item;
    end;
    for CIdx := 0 to High(Item.Children) do
      CollectRecursive(Item.Children[CIdx]);
  end;

begin
  SetLength(FFavRecentItems, 0);
  if not Assigned(FConfig) then Exit;
  SetLength(Favs, 0);
  SetLength(Recents, 0);

  for I := 0 to High(FConfig.Tabs) do
    if Assigned(FConfig.Tabs[I]) then
      for J := 0 to High(FConfig.Tabs[I].Items) do
        CollectRecursive(FConfig.Tabs[I].Items[J]);

  // Stable insertion sort: most recently launched favorites first (preserving natural order on ties)
  for I := 1 to High(Favs) do
  begin
    Tmp := Favs[I];
    J := I - 1;
    while (J >= 0) and (Favs[J].LastLaunchedUnix < Tmp.LastLaunchedUnix) do
    begin
      Favs[J + 1] := Favs[J];
      Dec(J);
    end;
    Favs[J + 1] := Tmp;
  end;

  // Sort non-favorite recent launches descending by LastLaunchedUnix
  for I := 1 to High(Recents) do
  begin
    Tmp := Recents[I];
    J := I - 1;
    while (J >= 0) and (Recents[J].LastLaunchedUnix < Tmp.LastLaunchedUnix) do
    begin
      Recents[J + 1] := Recents[J];
      Dec(J);
    end;
    Recents[J + 1] := Tmp;
  end;

  FavCnt := Length(Favs);
  if FavCnt > MAX_FAVORITES then FavCnt := MAX_FAVORITES;
  RecCnt := Length(Recents);
  if RecCnt > MAX_RECENT_NON_FAV then RecCnt := MAX_RECENT_NON_FAV;
  SetLength(FFavRecentItems, FavCnt + RecCnt);

  J := 0;
  for I := 0 to FavCnt - 1 do
  begin
    FFavRecentItems[J] := Favs[I];
    Inc(J);
  end;
  for I := 0 to RecCnt - 1 do
  begin
    FFavRecentItems[J] := Recents[I];
    Inc(J);
  end;
end;

procedure TMainForm.ToggleSelectedFavorite;
var
  Item: TLauncherItem;
  Cnt: Integer;
begin
  if (FSelectedTileIndex < 0) or (FSelectedTileIndex >= GetCurrentItemsCount) then Exit;
  Item := GetCurrentItem(FSelectedTileIndex);
  if not Assigned(Item) then Exit;
  Item.IsFavorite := not Item.IsFavorite;
  FConfig.SaveToFile(FConfigFile);
  RebuildFavRecentList;
  Cnt := GetCurrentItemsCount;
  if Cnt <= 0 then
    FSelectedTileIndex := 0
  else if FSelectedTileIndex >= Cnt then
    FSelectedTileIndex := Cnt - 1;
  EnsureSelectedRowVisible;
  if Item.IsFavorite then
    ShowToast(I18n.Fmt('main.favAddedToast', ['title', Item.Title]), False, 2400)
  else
    ShowToast(I18n.Fmt('main.favRemovedToast', ['title', Item.Title]), False, 2400);
  SyncFocusForEmptyTab;
  PaintBoxUI.Invalidate;
end;

function TMainForm.HasSelectableGridTile: Boolean;
begin
  Result := (GetCurrentItemsCount > 0) or (FDesignMode and (not IsCurrentTabVirtual));
end;

procedure TMainForm.SyncFocusForEmptyTab;
begin
  if (ActiveLayoutMode = 'android-tv') or (Length(FSubmenuStack) > 0) then Exit;
  if GetTotalTabCount <= 0 then Exit;
  if not HasSelectableGridTile then
    FFocusOnTabs := True;
end;

function TMainForm.GetContextMenuCount: Integer;
begin
  if IsCurrentTabVirtual then
  begin
    if FContextHasTile then Result := 3 else Result := 2;
  end
  else
  begin
    if FContextHasTile then Result := 7 else Result := 3;
  end;
end;

function TMainForm.GetGridStartX: Integer;
begin
  Result := Sc(64);
end;

function TMainForm.GetGridLeftX: Integer;
var
  MarginX, RailW, Cols, TileSz, TileGp, AvailW, UsedW: Integer;
begin
  MarginX := GetGridStartX;
  RailW := GetSideRailWidth;
  Cols := GetGridCols;
  TileSz := GetTileSize;
  TileGp := GetTileGap;
  AvailW := PaintBoxUI.Width - MarginX * 2 - RailW;
  UsedW := Cols * TileSz + (Cols - 1) * TileGp;
  if AvailW > UsedW then
    Result := MarginX + RailW + (AvailW - UsedW) div 2
  else
    Result := MarginX + RailW;
end;

function TMainForm.GetGridStartY: Integer;
begin
  if ActiveLayoutMode = 'side-rail' then
  begin
    if Length(FSubmenuStack) > 0 then
      Result := Sc(132)
    else
      Result := Sc(96);
  end
  else if Length(FSubmenuStack) > 0 then
    Result := Sc(184)
  else
    Result := Sc(158);
end;

function TMainForm.GetTileGlassBitmap(ColSpan, RowSpan: Integer): TBitmap;
begin
  if IsFavRecentFixedTileGrid and Assigned(FFavTileGlass) then
    Exit(FFavTileGlass);
  if (ColSpan >= 2) and (RowSpan >= 2) then Result := FTileGlass2x2
  else if ColSpan >= 2 then Result := FTileGlass2x1
  else if RowSpan >= 2 then Result := FTileGlass1x2
  else Result := FTileGlass1x1;
end;

procedure TMainForm.RebuildTileGlassIfNeeded;
var
  WantSz, WantFavSz, WantGp, DoubleSz, ScaleKey, RadTile, RadBtn, RadOvl: Integer;
  NeedBase, NeedFav: Boolean;
begin
  WantSz := GetTileSizeForScale(False);
  WantFavSz := GetTileSizeForScale(True);
  WantGp := GetTileGap;
  ScaleKey := Sc(100) * 10000 + WantGp * 10 + Ord((not Assigned(FConfig)) or FConfig.Settings.TileRoundedCorners);
  NeedBase := (FTileGlass1x1 = nil) or (FTileGlassSize <> WantSz) or (FTileGlassScaleKey <> ScaleKey);
  NeedFav := (FFavTileGlass = nil) or (FFavTileGlassSize <> WantFavSz) or (FTileGlassScaleKey <> ScaleKey);
  if NeedBase or NeedFav then
  begin
    RadTile := GetTileCornerRadius(22, 10);

    if NeedBase then
    begin
      DoubleSz := WantSz * 2 + WantGp;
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
    end;

    if NeedFav then
    begin
      FreeAndNil(FFavTileGlass);
      FFavTileGlass := CreateTranslucentRoundedBitmap(WantFavSz, WantFavSz, RadTile, RGBToColor(18, 18, 22), 62);
      FFavTileGlassSize := WantFavSz;
    end;

    FTileGlassScaleKey := ScaleKey;
    FTargetScrollY := FScrollRow * (GetTileSize + WantGp);
    FScrollOffsetY := FTargetScrollY;
  end;
end;

procedure TMainForm.ApplyTargetMonitorBounds;
var
  MonIdx: Integer;
  Mon: TMonitor;
  AlreadyOnTarget: Boolean;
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
    AlreadyOnTarget := (WindowState = wsFullScreen) and
      (Abs(Left - Mon.Left) <= 4) and (Abs(Top - Mon.Top) <= 4) and
      (Abs(Width - Mon.Width) <= 4) and (Abs(Height - Mon.Height) <= 4);
    if not AlreadyOnTarget then
    begin
      if WindowState = wsFullScreen then
        WindowState := wsNormal;
      SetBounds(Mon.Left, Mon.Top, Mon.Width, Mon.Height);
      WindowState := wsFullScreen;
      {$IFDEF WINDOWS}
      SetBounds(Mon.Left, Mon.Top, Mon.Width, Mon.Height);
      {$ELSE}
      Application.ProcessMessages;
      {$ENDIF}
    end;
    Realign;
    if Assigned(PaintBoxUI) and (ClientWidth > 0) and (ClientHeight > 0) then
    begin
      PaintBoxUI.SetBounds(0, 0, ClientWidth, ClientHeight);
      PaintBoxUI.Invalidate;
    end;
  end;
end;

procedure TMainForm.DrawFolderCategoryIcon(aCanvas: TCanvas; const aIconR: TRect; const aIconKey: string; aAccentCol: TColor);
begin
  DrawFolderCategoryIconScaled(aCanvas, aIconR, aIconKey, aAccentCol, Sc(8), Sc(14), ScF(16));
end;

procedure TMainForm.FormCreate(Sender: TObject);
begin
  BorderStyle := bsNone;
  WindowState := wsFullScreen;
  Color := clBlack;
  KeyPreview := True;
  DoubleBuffered := True;

  // Seed user data directory (%APPDATA%\TeleBento on Windows, ~/.config/TeleBento on Linux)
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
  FCachedWallpaperBmp := nil;
  FCachedWpW := 0;
  FCachedWpH := 0;
  ReloadWallpaper;

  // 62% opacity bitmaps for scalable Bento tiles (1x1, 2x1, 1x2, 2x2), header buttons, and overlays
  FTileGlass1x1 := nil;
  FTileGlass2x1 := nil;
  FTileGlass1x2 := nil;
  FTileGlass2x2 := nil;
  FFavTileGlass := nil;
  FTopBtnGlass := nil;
  FOverlayGlass := nil;
  FLaunchGlass := nil;
  FIdleDimBmp := nil;
  FIdleDimBmpAlpha := -1;
  FLastUserActivityTick := GetTickCount64;
  FIdleDimActive := False;
  FIdleDimAlpha := 0.0;
  FLastMouseWakePt := Point(-1000, -1000);
  FIdleClockDriftStep := 0;
  if Assigned(PaintBoxUI) then
    PaintBoxUI.OnMouseMove := @PaintBoxUIMouseMove;
  FTileGlassSize := 0;
  FFavTileGlassSize := 0;
  FTileGlassScaleKey := 0;
  RebuildFavRecentList;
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
  FDesignMode := False;
  SyncFocusForEmptyTab;
  FDesignBadgeRect := Rect(0, 0, 0, 0);
  FQuickPanelRect := Rect(0, 0, 0, 0);
  FRunningProcessPid := 0;
  FRunningCommandLine := '';
  FRunningSharedPwa := False;
  FRunningShellApp := False;
  FRunningItemId := '';
  FRunningItemTitle := '';
  FRunningItemIsPWA := False;
  FRunningSiteProfile := '';
  FPwaPicDirty := False;
  FVirtualKeyboardOpen := False;
  FVirtKbLaunchQueued := False;
  FQuickPanelOpen := False;
  FQuickPanelLaunchQueued := False;
  FQuickPanelAllowOverNative := False;
  FKillExternalQueued := False;
  FWaylandUinputWarned := False;
  FCompanionQrOpen := False;
  FLastOverlayClosedTick := 0;
  FLastCompanionSnapTick := 0;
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
  FShowContextMenu := False;
  FContextSelection := 0;
  FContextHasTile := False;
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
  FStartupTick := GetTickCount64;
  FLaunchedViaAutostart := WasLaunchedViaAutostart;
  FStartupFocusGuardActive := False;
  FStartupFocusGuardUntilTick := 0;
  FLastStartupFocusRetryTick := 0;
  FStartupFocusReclaimedLogged := False;
  FStartupFocusTimer := TTimer.Create(Self);
  FStartupFocusTimer.Enabled := False;
  FStartupFocusTimer.Interval := 350;
  FStartupFocusTimer.OnTimer := @StartupFocusTimerTimer;
  FUpdateCheckStarted := False;
  FUpdateCheckThread := nil;
  FUpdateInfo := Default(TUpdateCheckInfo);
  FHasUpdateNotice := False;
  FUpdateBadgeRect := Rect(0, 0, 0, 0);
  {$IFDEF WINDOWS}
  LogDiag('INFO', 'TeleBento v' + APP_VERSION + ' started (Windows) | Config: ' + FConfigFile);
  {$ELSE}
  LogDiag('INFO', 'TeleBento v' + APP_VERSION + ' started (Linux) | Config: ' + FConfigFile);
  {$ENDIF}
  CleanupOldTempCache(30);

  // Prevent OS screensaver and display sleep while TeleBento is running (when enabled)
  SetScreenSaverInhibit(FConfig.Settings.PreventScreenSleep);
  FLastClockTick := GetTickCount64;
  ResetDisplayOffWatcher(15000);

  FCompanionTimer := TTimer.Create(Self);
  FCompanionTimer.Enabled := False;
  FCompanionTimer.Interval := 35;
  FCompanionTimer.OnTimer := @CompanionTimerTimer;
  SyncWebCompanionState;

  Color := $120F0F;
  OnShow := @FormShow;
  OnActivate := @FormActivate;
  OnDeactivate := @FormDeactivate;
  OnWindowStateChange := @FormWindowStateChange;
  OnResize := @FormResize;
  OnPaint := @FormPaint;
end;

procedure TMainForm.FormShow(Sender: TObject);
var
  MonL, MonT, MonW, MonH: Integer;
  GuardMs: QWord;
begin
  ApplyTargetMonitorBounds;
  if (FLastMonW > 0) and (FLastMonH > 0) then
  begin
    MonL := FLastMonL;
    MonT := FLastMonT;
    MonW := FLastMonW;
    MonH := FLastMonH;
  end
  else
  begin
    MonL := Left;
    MonT := Top;
    MonW := Width;
    MonH := Height;
  end;
  {$IFDEF WINDOWS}
  if HandleAllocated then
    RestoreLauncherWindowToForeground(PtrUInt(Handle), MonL, MonT, MonW, MonH);
  {$ELSE}
  RestoreLauncherWindowToForeground(0, MonL, MonT, MonW, MonH);
  {$ENDIF}
  Application.BringToFront;
  BringToFront;
  if CanFocus then SetFocus;
  FInputMgr.PausePolling(False);

  // Arm timed startup focus guard (15s on OS autostart, 8s on normal launch) so late-starting
  // system/tray apps cannot steal foreground focus right after boot.
  if FLaunchedViaAutostart then
    GuardMs := 15000
  else
    GuardMs := 8000;
  FStartupFocusGuardActive := True;
  FStartupFocusGuardUntilTick := GetTickCount64 + GuardMs;
  FLastStartupFocusRetryTick := 0;
  if Assigned(FStartupFocusTimer) then
    FStartupFocusTimer.Enabled := True;
end;

procedure TMainForm.FormDeactivate(Sender: TObject);
{$IFDEF WINDOWS}
var
  FgExtWnd: PtrUInt;
{$ENDIF}
begin
  if IsExternalOverlayOpen then Exit;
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
  if (not IsExternalOverlayOpen) and
     (not FPendingMinimize) and
     FLauncherLeftForeground and
     (WindowState <> wsMinimized) and
     (not (HandleAllocated and IsLauncherWindowMinimized(PtrUInt(Handle)))) and
     (FInputMgr.ExternalAppRunning or ProcessMonitorTimer.Enabled or Assigned(FRunningProcess) or FRunningShellApp or FRunningSharedPwa) and
     (GetTickCount64 - FLaunchTick >= 1500) and
     ((FLastOverlayClosedTick = 0) or (GetTickCount64 - FLastOverlayClosedTick >= 1200)) then
  begin
    FinishExternalAppSession(True);
    Exit;
  end;
  if (Screen.ActiveForm = Self) and (not IsExternalOverlayOpen) and (not IsEmbeddedModalActive) and (not FLiveTvActive) then
  begin
    NoteUserActivity;
    FInputMgr.PausePolling(False);
  end;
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

  if Assigned(PaintBoxUI) and (ClientWidth > 0) and (ClientHeight > 0) then
  begin
    Realign;
    PaintBoxUI.SetBounds(0, 0, ClientWidth, ClientHeight);
    PaintBoxUI.Invalidate;
  end;

  if (not FPendingMinimize) and
     FLauncherLeftForeground and
     (not IsExternalOverlayOpen) and
     (FInputMgr.ExternalAppRunning or ProcessMonitorTimer.Enabled or Assigned(FRunningProcess) or FRunningShellApp or FRunningSharedPwa) and
     (GetTickCount64 - FLaunchTick >= 1500) then
  begin
    FinishExternalAppSession(True);
  end;
end;

procedure TMainForm.FormResize(Sender: TObject);
begin
  if Assigned(PaintBoxUI) then
  begin
    if (ClientWidth > 0) and (ClientHeight > 0) then
      PaintBoxUI.SetBounds(0, 0, ClientWidth, ClientHeight);
    RebuildTileGlassIfNeeded;
    PaintBoxUI.Invalidate;
  end;
end;

procedure TMainForm.FormPaint(Sender: TObject);
begin
  Canvas.Brush.Style := bsSolid;
  Canvas.Brush.Color := $120F0F;
  Canvas.FillRect(0, 0, ClientWidth, ClientHeight);
end;

procedure TMainForm.FormDestroy(Sender: TObject);
begin
  // Halt all timers and release screensaver inhibition before tearing down resources
  if Assigned(ClockTimer) then ClockTimer.Enabled := False;
  if Assigned(ProcessMonitorTimer) then ProcessMonitorTimer.Enabled := False;
  if Assigned(FRestoreTimer) then FRestoreTimer.Enabled := False;
  if Assigned(FStartupFocusTimer) then FStartupFocusTimer.Enabled := False;
  if Assigned(FAnimTimer) then FAnimTimer.Enabled := False;
  if Assigned(FCompanionTimer) then FCompanionTimer.Enabled := False;
  WebCompanion.StopServer;
  ResetDisplayColorProfile;
  SetScreenSaverInhibit(False);

  FreeAndNil(FUpdateCheckThread);
  FreeAndNil(FRunningProcess);
  FreeAndNil(FInputMgr);
  FreeAndNil(FCachedWallpaperBmp);
  FreeAndNil(FWallpaper);
  FreeAndNil(FTileGlass1x1);
  FreeAndNil(FTileGlass2x1);
  FreeAndNil(FTileGlass1x2);
  FreeAndNil(FTileGlass2x2);
  FreeAndNil(FFavTileGlass);
  FreeAndNil(FTopBtnGlass);
  FreeAndNil(FOverlayGlass);
  FreeAndNil(FLaunchGlass);
  FreeAndNil(FIdleDimBmp);
  SetLength(FSubmenuStack, 0);
  SetLength(FFavRecentItems, 0);
  FreeAndNil(FConfig);
end;

procedure TMainForm.LoadApplicationIcon;
var
  IconFile: string;
  Pic: TPicture;
begin
  // 1. Prefer compiled project MAINICON resource (from TeleBento.ico via {$R *.res})
  if Application.Icon.Empty then
  begin
    try
      Application.Icon.LoadFromResourceName(HInstance, 'MAINICON');
    except
    end;
  end;

  // 2. Fallback to bundled TeleBento.ico on disk
  if Application.Icon.Empty then
  begin
    IconFile := FindBundledResourcePath('TeleBento.ico');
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
  FreeAndNil(FCachedWallpaperBmp);
  FCachedWpW := 0;
  FCachedWpH := 0;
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

procedure TMainForm.ResetDisplayOffWatcher(ACooldownMs: QWord);
begin
  FDispWatchArmed := False;
  FDispWatchOffSinceTick := 0;
  FDispWatchLastCheckTick := 0;
  FDispWatchTriggeredByCec := False;
  FDispWatchLastToastSec := -1;
  if ACooldownMs > 0 then
    FDispWatchCooldownUntilTick := GetTickCount64 + ACooldownMs
  else
    FDispWatchCooldownUntilTick := 0;
end;

procedure TMainForm.PollDisplayOffSuspend(NowTick: QWord);
var
  OutId: string;
  DelaySec, RemSec: Integer;
  DelayMs, ElapsedMs: QWord;
  IsOn, Matched: Boolean;
begin
  if (not Assigned(FConfig)) or (not FConfig.Settings.SuspendOnDisplayOff) then
  begin
    if FDispWatchArmed or (FDispWatchOffSinceTick > 0) or FDispWatchTriggeredByCec then
      ResetDisplayOffWatcher(0);
    Exit;
  end;

  if (FDispWatchCooldownUntilTick > 0) and (NowTick < FDispWatchCooldownUntilTick) then
    Exit;

  DelaySec := FConfig.Settings.SuspendDisplayDelaySec;
  if DelaySec < 5 then DelaySec := 5;
  DelayMs := QWord(DelaySec) * 1000;

  // If HDMI-CEC TV standby triggered the countdown, do not let OS HPD state cancel it
  // (many Smart TVs keep HDMI HPD active in Quick Start standby); only CEC power-on or user input cancels.
  if FDispWatchTriggeredByCec and (FDispWatchOffSinceTick > 0) then
  begin
    ElapsedMs := NowTick - FDispWatchOffSinceTick;
    if ElapsedMs >= DelayMs then
    begin
      LogDiag('INFO', 'Auto-suspending PC after HDMI-CEC TV standby');
      FToastMsg := '';
      ResetDisplayOffWatcher(25000);
      PaintBoxUI.Invalidate;
      ExecuteSystemPower(paSleep);
      SetScreenSaverInhibit(FConfig.Settings.PreventScreenSleep);
      FLastClockTick := GetTickCount64;
      ResetDisplayOffWatcher(25000);
      Exit;
    end;
    RemSec := Integer((DelayMs - ElapsedMs + 999) div 1000);
    if RemSec < 1 then RemSec := 1;
    if RemSec <> FDispWatchLastToastSec then
    begin
      FDispWatchLastToastSec := RemSec;
      ShowToast(I18n.Fmt('main.displaySuspendToast', ['sec', IntToStr(RemSec)]), False, 1800);
      PaintBoxUI.Invalidate;
    end;
    Exit;
  end;

  OutId := Trim(FConfig.Settings.SuspendDisplayOutput);
  if LowerCase(OutId) = 'cec' then Exit;

  // Poll OS display power state every 2s when idle, every 1s during active countdown
  if (FDispWatchOffSinceTick = 0) and (FDispWatchLastCheckTick > 0) and (NowTick - FDispWatchLastCheckTick < 2000) then
    Exit;
  FDispWatchLastCheckTick := NowTick;

  IsOn := IsDisplayOutputPoweredOn(OutId, Matched);
  if IsOn then
  begin
    FDispWatchArmed := True;
    if FDispWatchOffSinceTick > 0 then
    begin
      FDispWatchOffSinceTick := 0;
      FDispWatchLastToastSec := -1;
      FToastMsg := '';
      PaintBoxUI.Invalidate;
    end;
    Exit;
  end;

  // Only suspend after observing an ON -> OFF transition so booting with a disconnected display never loops
  if not FDispWatchArmed then
    Exit;

  if FDispWatchOffSinceTick = 0 then
  begin
    FDispWatchOffSinceTick := NowTick;
    FDispWatchTriggeredByCec := False;
    FDispWatchLastToastSec := -1;
    LogDiag('INFO', 'Watched display turned off (' + OutId + ', matched=' + BoolToStr(Matched, True) + '): starting auto-suspend countdown');
  end;

  ElapsedMs := NowTick - FDispWatchOffSinceTick;
  if ElapsedMs >= DelayMs then
  begin
    LogDiag('INFO', 'Auto-suspending PC: watched display off (' + OutId + ')');
    FToastMsg := '';
    ResetDisplayOffWatcher(25000);
    PaintBoxUI.Invalidate;
    ExecuteSystemPower(paSleep);
    SetScreenSaverInhibit(FConfig.Settings.PreventScreenSleep);
    FLastClockTick := GetTickCount64;
    ResetDisplayOffWatcher(25000);
    Exit;
  end;

  RemSec := Integer((DelayMs - ElapsedMs + 999) div 1000);
  if RemSec < 1 then RemSec := 1;
  if RemSec <> FDispWatchLastToastSec then
  begin
    FDispWatchLastToastSec := RemSec;
    ShowToast(I18n.Fmt('main.displaySuspendToast', ['sec', IntToStr(RemSec)]), False, 1800);
    PaintBoxUI.Invalidate;
  end;
end;

procedure TMainForm.ClockTimerTimer(Sender: TObject);
var
  NowStr, DateStr: string;
  NowTick: QWord;
  NeedPaint, NewNet, NewPad, UpdDone: Boolean;
  RemSec: Int64;
  TimerAct: TPowerAction;
  UpdRes: TUpdateCheckInfo;
begin
  HandleActivateSignalIfPresent;
  NeedPaint := False;
  NowTick := GetTickCount64;

  // Detect OS resume from standby (tick jump > 15s on 1s timer) to disarm display-off watcher and re-inhibit sleep
  if (FLastClockTick > 0) and (NowTick > FLastClockTick) and (NowTick - FLastClockTick > 15000) then
  begin
    ResetDisplayOffWatcher(25000);
    SetScreenSaverInhibit(FConfig.Settings.PreventScreenSleep);
  end;
  FLastClockTick := NowTick;

  // Non-blocking startup GitHub Releases check (delayed 3s so launch stays instant)
  if (not FUpdateCheckStarted) and FConfig.Settings.AutoCheckUpdates and
     (NowTick - FStartupTick >= 3000) then
  begin
    FUpdateCheckStarted := True;
    if IsNetworkConnected then
      FUpdateCheckThread := TUpdateCheckThread.CreateCheck;
  end;

  if Assigned(FUpdateCheckThread) then
  begin
    FUpdateCheckThread.ReadResult(UpdDone, UpdRes);
    if UpdDone then
    begin
      FreeAndNil(FUpdateCheckThread);
      if UpdRes.Success then
      begin
        FUpdateInfo := UpdRes;
        if UpdRes.UpdateAvailable and
           (NormalizeVersionStr(FConfig.Settings.SkippedUpdateVersion) <> UpdRes.LatestVersion) then
        begin
          FHasUpdateNotice := True;
          ShowToast(I18n.Fmt('update.toastAvailable', ['ver', UpdRes.LatestVersion]), False, 6500);
          NeedPaint := True;
        end;
      end;
    end;
  end;

  // Auto-dismiss transient on-screen toast notification once expired
  if (FToastMsg <> '') and (NowTick >= FToastExpireTick) then
  begin
    FToastMsg := '';
    NeedPaint := True;
  end;

  // Periodically reset OS screensaver/DPMS idle timer & verify D-Bus lock while TeleBento is active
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

  PollDisplayOffSuspend(NowTick);

  if FConfig.Settings.ClockFormat24h then
    NowStr := FormatDateTime('hh:nn', Now)
  else
    NowStr := FormatDateTime('hh:nn am/pm', Now);
  if NowStr <> FClockText then
  begin
    FClockText := NowStr;
    if FIdleDimActive then
      FIdleClockDriftStep := (FIdleClockDriftStep + 1) mod 5;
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
  if WakeFromIdleDim then
  begin
    Key := 0;
    Exit;
  end;
  if FPendingMinimize and ((Key = VK_ESCAPE) or (Key = VK_BACK)) then
  begin
    Key := 0;
    KillRunningExternalApp;
    Exit;
  end;
  if (not FShowPowerOverlay) and (not FShowContextMenu) and (not FReorderMode) and
     FHasUpdateNotice and (Key = VK_U) and (Shift = []) then
  begin
    Key := 0;
    PlaySfx(uskSelect);
    OpenUpdateDialog(False);
    Exit;
  end;
  if (not FShowPowerOverlay) and (not FShowContextMenu) and (not FReorderMode) and
     (Key = VK_V) and (Shift = []) then
  begin
    Key := 0;
    SetLayoutModeAndSave(CycleLayoutMode(FConfig.Settings.LayoutMode, 1));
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
  else
    Result := GetTabItemsCount(FActiveTabIndex);
end;

function TMainForm.GetCurrentItem(aIdx: Integer): TLauncherItem;
begin
  if Length(FSubmenuStack) > 0 then
    Result := FSubmenuStack[High(FSubmenuStack)].Children[aIdx]
  else
    Result := GetTabItem(FActiveTabIndex, aIdx);
end;

function TMainForm.GetGridColsForScale(aFavFixed: Boolean): Integer;
var
  BaseSz, TargetSz, TileGp, AvailW: Integer;
begin
  BaseSz := 232;
  if Assigned(FConfig) then
  begin
    if FConfig.Settings.TileScale = 'small' then BaseSz := 192
    else if FConfig.Settings.TileScale = 'large' then BaseSz := 276;
  end;
  if aFavFixed then
    BaseSz := Round(BaseSz * 1.5);
  TargetSz := Sc(BaseSz);
  if TargetSz < 112 then TargetSz := 112;
  TileGp := GetTileGap;
  AvailW := PaintBoxUI.Width - GetGridStartX * 2 - GetSideRailWidth;
  if AvailW <= 0 then
  begin
    Result := 1;
    Exit;
  end;
  Result := Round((AvailW + TileGp) / (TargetSz + TileGp));
  if Result < 1 then Result := 1;
  while (Result > 1) and ((AvailW - (Result - 1) * TileGp) div Result < 112) do
    Dec(Result);
end;

function TMainForm.GetGridCols: Integer;
begin
  Result := GetGridColsForScale(IsFavRecentFixedTileGrid);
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
  Sizes: array of string;
  TotalItems, I: Integer;
  FixedFavGrid: Boolean;
begin
  TotalItems := GetCurrentItemsCount;
  SetLength(Sizes, TotalItems);
  FixedFavGrid := IsFavRecentFixedTileGrid;
  for I := 0 to TotalItems - 1 do
  begin
    if FixedFavGrid then
      Sizes[I] := '1x1'
    else
      Sizes[I] := GetCurrentItem(I).TileSize;
  end;
  Result := ComputeBentoLayoutForSizes(Sizes, Cols, FDesignMode and (not IsCurrentTabVirtual), TotalRows);
end;

function TMainForm.FindSpatialNeighbor(const Placements: TBentoPlacementArray;
  CurrentIdx: Integer; Dir: TNavAction): Integer;
begin
  Result := FindBentoSpatialNeighbor(Placements, CurrentIdx, Dir);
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
  if Length(Placements) = 0 then
  begin
    FSelectedTileIndex := 0;
    FScrollRow := 0;
    ResetScrollAndFocusAnim(True);
    Exit;
  end;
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
  if IsCurrentTabVirtual then
  begin
    ShowToast(I18n.T('main.favRecentReadOnlyToast'), False, 2400);
    Exit;
  end;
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

procedure TMainForm.OpenTileContextMenu;
begin
  if FShowPowerOverlay then Exit;
  if FReorderMode then FReorderMode := False;
  FContextHasTile := (not FFocusOnTabs) and (FSelectedTileIndex >= 0) and (FSelectedTileIndex < GetCurrentItemsCount);
  FContextSelection := 0;
  FShowContextMenu := True;
  PlaySfx(uskSelect);
  PaintBoxUI.Invalidate;
end;

procedure TMainForm.ExecuteContextChoice(aIdx: Integer);
begin
  FShowContextMenu := False;
  PaintBoxUI.Invalidate;

  if IsCurrentTabVirtual then
  begin
    if FContextHasTile then
    begin
      case aIdx of
        0: ToggleSelectedFavorite;
        1: OpenSettingsDialog;
      end;
    end
    else
    begin
      if aIdx = 0 then OpenSettingsDialog;
    end;
    Exit;
  end;

  if not FContextHasTile then
  begin
    case aIdx of
      0: SetDesignMode(not FDesignMode);
      1: OpenSettingsDialog;
    end;
    Exit;
  end;

  case aIdx of
    0: // Add / Remove Favorite
      ToggleSelectedFavorite;
    1: // Edit tile
      OpenAddOrEditDialog(True);
    2: // Reorder tile (works directly even from locked daily view)
      if (FSelectedTileIndex >= 0) and (FSelectedTileIndex < GetCurrentItemsCount) then
      begin
        FFocusOnTabs := False;
        FReorderMode := True;
        PaintBoxUI.Invalidate;
      end;
    3: // Delete tile with confirmation
      DeleteSelectedWithConfirm;
    4: // Enter / Exit Design Mode
      SetDesignMode(not FDesignMode);
    5: // Settings
      OpenSettingsDialog;
    else
      ; // Cancel
  end;
end;

procedure TMainForm.DeleteSelectedWithConfirm;
var
  Item: TLauncherItem;
  RealTab: Integer;
begin
  if IsCurrentTabVirtual then
  begin
    ShowToast(I18n.T('main.favRecentReadOnlyToast'), False, 2400);
    Exit;
  end;
  if (FSelectedTileIndex < 0) or (FSelectedTileIndex >= GetCurrentItemsCount) then Exit;
  CancelStartupFocusGuard;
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
      SetLength(FFavRecentItems, 0);
      if Length(FSubmenuStack) > 0 then
        FSubmenuStack[High(FSubmenuStack)].RemoveChild(FSelectedTileIndex)
      else
      begin
        RealTab := ToRealTabIndex(FActiveTabIndex);
        if (RealTab >= 0) and (RealTab < Length(FConfig.Tabs)) then
          FConfig.Tabs[RealTab].RemoveItem(FSelectedTileIndex);
      end;
      if FSelectedTileIndex > 0 then Dec(FSelectedTileIndex);
      RebuildFavRecentList;
      SyncFocusForEmptyTab;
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
  RealTab: Integer;
begin
  if IsCurrentTabVirtual then
  begin
    ShowToast(I18n.T('main.favRecentReadOnlyToast'), False, 2400);
    Exit;
  end;
  CancelStartupFocusGuard;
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
      SetLength(FFavRecentItems, 0);
      if DeleteReq then
      begin
        if Length(FSubmenuStack) > 0 then
          FSubmenuStack[High(FSubmenuStack)].RemoveChild(FSelectedTileIndex)
        else
        begin
          RealTab := ToRealTabIndex(FActiveTabIndex);
          if (RealTab >= 0) and (RealTab < Length(FConfig.Tabs)) then
            FConfig.Tabs[RealTab].RemoveItem(FSelectedTileIndex);
        end;
        if FSelectedTileIndex > 0 then Dec(FSelectedTileIndex);
      end
      else if IsNew and Assigned(Item) then
      begin
        if Length(FSubmenuStack) > 0 then
          FSubmenuStack[High(FSubmenuStack)].AddChild(Item)
        else
        begin
          RealTab := ToRealTabIndex(FActiveTabIndex);
          if (RealTab >= 0) and (RealTab < Length(FConfig.Tabs)) then
            FConfig.Tabs[RealTab].AddItem(Item);
        end;
      end;
      RebuildFavRecentList;
      SyncFocusForEmptyTab;
      FConfig.SaveToFile(FConfigFile);
    end;
  finally
    FInputMgr.PausePolling(False);
    if CanFocus then SetFocus;
    PaintBoxUI.Invalidate;
  end;
end;

procedure TMainForm.OpenSettingsDialog;
var
  ReqExit, PrevRounded, PrevFavTab: Boolean;
  TotTabs: Integer;
begin
  CancelStartupFocusGuard;
  ReqExit := False;
  FReorderMode := False;
  PrevRounded := FConfig.Settings.TileRoundedCorners;
  PrevFavTab := FConfig.Settings.ShowFavoritesRecentTab;
  SetLength(FFavRecentItems, 0);
  FInputMgr.PausePolling(True);
  try
    if ShowSettingsAndTabsDialog(Self, FConfig, FUpdateInfo, ReqExit) then
    begin
      // Reset submenu stack and clamp indices in case tabs/tiles were deleted or restored from backup
      SetLength(FSubmenuStack, 0);
      I18n.LoadLanguage(FConfig.Settings.Language);
      ReloadWallpaper;
      if PrevRounded <> FConfig.Settings.TileRoundedCorners then
        FConfig.InvalidateAllCachedCovers;
      RebuildFavRecentList;
      RebuildTileGlassIfNeeded;
      ApplyTargetMonitorBounds;
      if (not PrevFavTab) and FConfig.Settings.ShowFavoritesRecentTab then
        FActiveTabIndex := 0
      else if PrevFavTab and (not FConfig.Settings.ShowFavoritesRecentTab) and (FActiveTabIndex > 0) then
        Dec(FActiveTabIndex);
      TotTabs := GetTotalTabCount;
      if FActiveTabIndex >= TotTabs then
        FActiveTabIndex := TotTabs - 1;
      if FActiveTabIndex < 0 then
        FActiveTabIndex := 0;
      if FDesignMode and (not IsCurrentTabVirtual) then
      begin
        if FSelectedTileIndex > GetCurrentItemsCount then
          FSelectedTileIndex := 0;
      end
      else
      begin
        if FSelectedTileIndex >= GetCurrentItemsCount then
          FSelectedTileIndex := 0;
      end;
      FScrollRow := 0;
      FAtvScrollY := 0;
      SetLength(FAtvRowScrollX, 0);
      FFocusOnTabs := False;
      SyncFocusForEmptyTab;
      ResetScrollAndFocusAnim(True);
      FConfig.SaveToFile(FConfigFile);
      SetScreenSaverInhibit(FConfig.Settings.PreventScreenSleep);
      ResetDisplayOffWatcher(5000);
      NoteUserActivity;
      if FHasUpdateNotice and
         (NormalizeVersionStr(FConfig.Settings.SkippedUpdateVersion) = FUpdateInfo.LatestVersion) then
        FHasUpdateNotice := False;
    end
    else
      RebuildFavRecentList;
    SyncWebCompanionState;
    if ReqExit then
    begin
      FConfig.SaveToFile(FConfigFile);
      Application.Terminate;
      Exit;
    end;
  finally
    if not ReqExit then
    begin
      FInputMgr.PausePolling(False);
      Realign;
      if Assigned(PaintBoxUI) and (ClientWidth > 0) and (ClientHeight > 0) then
        PaintBoxUI.SetBounds(0, 0, ClientWidth, ClientHeight);
      if CanFocus then SetFocus;
      PaintBoxUI.Invalidate;
      ForceRepaintOwnerForm(Self);
    end;
  end;
end;

procedure TMainForm.OpenUpdateDialog(AAutoCheck: Boolean);
var
  ReqExit: Boolean;
begin
  CancelStartupFocusGuard;
  ReqExit := False;
  FReorderMode := False;
  FInputMgr.PausePolling(True);
  try
    if ShowUpdate10FootDialog(Self, FConfig, FUpdateInfo, AAutoCheck, ReqExit) then
    begin
      FConfig.SaveToFile(FConfigFile);
      if FHasUpdateNotice and
         (NormalizeVersionStr(FConfig.Settings.SkippedUpdateVersion) = FUpdateInfo.LatestVersion) then
        FHasUpdateNotice := False;
    end;
    if ReqExit then
    begin
      FConfig.SaveToFile(FConfigFile);
      Application.Terminate;
      Exit;
    end;
  finally
    if not ReqExit then
    begin
      FInputMgr.PausePolling(False);
      Realign;
      if Assigned(PaintBoxUI) and (ClientWidth > 0) and (ClientHeight > 0) then
        PaintBoxUI.SetBounds(0, 0, ClientWidth, ClientHeight);
      if CanFocus then SetFocus;
      PaintBoxUI.Invalidate;
      ForceRepaintOwnerForm(Self);
    end;
  end;
end;

procedure TMainForm.SetDesignMode(aEnable: Boolean);
var
  TotalItems: Integer;
begin
  if FDesignMode = aEnable then Exit;
  FDesignMode := aEnable;
  if not FDesignMode then
  begin
    FReorderMode := False;
    TotalItems := GetCurrentItemsCount;
    if TotalItems <= 0 then
      FSelectedTileIndex := 0
    else if FSelectedTileIndex >= TotalItems then
      FSelectedTileIndex := TotalItems - 1;
    SyncFocusForEmptyTab;
    PlaySfx(uskBack);
    ShowToast(I18n.T('main.designModeOffToast'), False, 2400);
  end
  else
  begin
    if (GetCurrentItemsCount = 0) and (not IsCurrentTabVirtual) then
    begin
      FFocusOnTabs := False;
      FSelectedTileIndex := 0;
    end;
    PlaySfx(uskSelect);
    ShowToast(I18n.T('main.designModeOnToast'), False, 2800);
  end;
  EnsureSelectedRowVisible;
  PaintBoxUI.Invalidate;
end;

procedure TMainForm.CreateNewCategoryPrompt;
var
  NewName: string;
begin
  CancelStartupFocusGuard;
  NewName := '';
  FInputMgr.PausePolling(True);
  try
    if ShowVirtualKeyboardDialog(Self, I18n.T('main.newCategoryPrompt'), NewName) then
    begin
      NewName := Trim(NewName);
      if NewName <> '' then
      begin
        FConfig.AddTab(NewName);
        FActiveTabIndex := GetTotalTabCount - 1;
        SetLength(FSubmenuStack, 0);
        FSelectedTileIndex := 0;
        FFocusOnTabs := not HasSelectableGridTile;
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
  Cols, TotalItems, TotalRows, TotalTabs, NewIdx, RealTab, TargetRealTab, MaxIdx, StepDir, CandTab: Integer;
  MovedItem: TLauncherItem;
  Placements: TBentoPlacementArray;
  LayoutModeStr: string;
  NowTick: QWord;
begin
  if aAction = naCecTvStandby then
  begin
    if Assigned(FConfig) and FConfig.Settings.SuspendOnDisplayOff then
    begin
      NowTick := GetTickCount64;
      if ((FDispWatchCooldownUntilTick = 0) or (NowTick >= FDispWatchCooldownUntilTick)) and (FDispWatchOffSinceTick = 0) then
      begin
        FDispWatchArmed := True;
        FDispWatchOffSinceTick := NowTick;
        FDispWatchTriggeredByCec := True;
        FDispWatchLastToastSec := -1;
        LogDiag('INFO', 'HDMI-CEC TV standby detected: starting auto-suspend countdown');
        PollDisplayOffSuspend(NowTick);
      end;
    end;
    Exit;
  end;

  if aAction = naCecTvPowerOn then
  begin
    if FDispWatchOffSinceTick > 0 then
    begin
      ResetDisplayOffWatcher(15000);
      ShowToast(I18n.T('main.displaySuspendCancelled'), False, 3000);
      PaintBoxUI.Invalidate;
    end
    else
      FDispWatchArmed := True;
    Exit;
  end;

  if FDispWatchOffSinceTick > 0 then
  begin
    ResetDisplayOffWatcher(30000);
    PlaySfx(uskBack);
    ShowToast(I18n.T('main.displaySuspendCancelled'), False, 3000);
    PaintBoxUI.Invalidate;
    if aAction = naBack then Exit;
  end;

  if aAction = naKillExternalApp then
  begin
    NoteUserActivity;
    KillRunningExternalApp;
    Exit;
  end;

  if aAction = naHomeButton then
  begin
    NoteUserActivity;
    if WakeFromIdleDim then Exit;
    if FLiveTvActive then
    begin
      if Assigned(FInputMgr) and Assigned(FInputMgr.OnNavAction) then
        FInputMgr.OnNavAction(Self, naKillExternalApp);
      Exit;
    end;
    if (Assigned(FRunningProcess) and FRunningProcess.Running) or FRunningSharedPwa or FRunningShellApp then
    begin
      if LowerCase(Trim(FConfig.Settings.HomeButtonAction)) = 'return' then
      begin
        // Bring TeleBento back to foreground fullscreen without terminating the running app
        ProcessMonitorTimer.Enabled := False;
        FreeAndNil(FRunningProcess);
        FRunningProcessPid := 0;
        FRunningSharedPwa := False;
        FRunningShellApp := False;
        FRunningItemId := '';
        FRunningItemTitle := '';
        FRunningItemIsPWA := False;
        FRunningSiteProfile := '';
        FInputMgr.SetExternalAppRunning(False, False);
        ResetDisplayColorProfile;
        RestoreLauncherToForeground;
        ShowToast(I18n.T('main.returnedToLauncherToast'), False, 3000);
        PushCompanionStateSnapshot;
      end
      else
        KillRunningExternalApp;
      Exit;
    end;
    // Already in TeleBento: exit overlays, design mode, or submenus and return to top of active tab
    FShowPowerOverlay := False;
    if FDesignMode then SetDesignMode(False);
    if Length(FSubmenuStack) > 0 then
      SetLength(FSubmenuStack, 0);
    FSelectedTileIndex := 0;
    FScrollRow := 0;
    ResetScrollAndFocusAnim(True);
    PlaySfx(uskBack);
    PaintBoxUI.Invalidate;
    Exit;
  end;

  if WakeFromIdleDim then
    Exit;

  if aAction = naReturnToLauncher then
  begin
    FinishExternalAppSession(True);
    Exit;
  end;

  if FPendingMinimize then
  begin
    if (aAction = naBack) and (GetTickCount64 - FLaunchTick >= 1500) then
      KillRunningExternalApp;
    Exit;
  end;

  if aAction = naVirtualKeyboard then
  begin
    if ((Assigned(FRunningProcess) and FRunningProcess.Running) or FRunningSharedPwa or FRunningShellApp) and
       (not FVirtualKeyboardOpen) and (not FVirtKbLaunchQueued) then
    begin
      FVirtKbLaunchQueued := True;
      Application.QueueAsyncCall(@DoOpenExtVirtKbAsync, 0);
    end;
    Exit;
  end;

  if aAction = naQuickPanel then
  begin
    if (not FShowPowerOverlay) and (not FShowContextMenu) then
      QueueOpenQuickPanel(FInputMgr.ActiveMode = idmRemote);
    Exit;
  end;

  if aAction = naLiveTv then
  begin
    if (not FShowPowerOverlay) and (not FShowContextMenu) then
      OpenLiveTvPlayer;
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

  if FShowContextMenu then
  begin
    NewIdx := GetContextMenuCount;
    case aAction of
      naUp, naLeft:
        begin
          FContextSelection := (FContextSelection + NewIdx - 1) mod NewIdx;
          PlaySfx(uskNav);
        end;
      naDown, naRight:
        begin
          FContextSelection := (FContextSelection + 1) mod NewIdx;
          PlaySfx(uskNav);
        end;
      naBack, naContextMenu:
        begin
          FShowContextMenu := False;
          PlaySfx(uskBack);
        end;
      naConfirm:
        begin
          PlaySfx(uskSelect);
          ExecuteContextChoice(FContextSelection);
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

  if aAction = naToggleDesignMode then
  begin
    SetDesignMode(not FDesignMode);
    Exit;
  end;

  if aAction = naContextMenu then
  begin
    OpenTileContextMenu;
    Exit;
  end;

  Cols := GetGridCols;
  TotalItems := GetCurrentItemsCount;
  TotalTabs := GetTotalTabCount;
  LayoutModeStr := ActiveLayoutMode;
  if LayoutModeStr = 'android-tv' then
    FFocusOnTabs := False;

  if FFocusOnTabs then
  begin
    if FReorderMode then
    begin
      if IsFavRecentTabIndex(FActiveTabIndex) then
      begin
        FReorderMode := False;
        PaintBoxUI.Invalidate;
        Exit;
      end;
      RealTab := ToRealTabIndex(FActiveTabIndex);
      if LayoutModeStr = 'side-rail' then
      begin
        case aAction of
          naUp, naLeft, naPrevTab:
            if RealTab > 0 then
            begin
              FConfig.MoveTab(RealTab, RealTab - 1);
              Dec(FActiveTabIndex);
              FConfig.SaveToFile(FConfigFile);
              PlaySfx(uskNav);
            end;
          naDown, naRight, naNextTab:
            if RealTab < High(FConfig.Tabs) then
            begin
              FConfig.MoveTab(RealTab, RealTab + 1);
              Inc(FActiveTabIndex);
              FConfig.SaveToFile(FConfigFile);
              PlaySfx(uskNav);
            end;
          naConfirm, naBack, naReorder:
            begin
              FReorderMode := False;
              PlaySfx(uskBack);
            end;
        end;
      end
      else
      begin
        case aAction of
          naLeft, naPrevTab:
            if RealTab > 0 then
            begin
              FConfig.MoveTab(RealTab, RealTab - 1);
              Dec(FActiveTabIndex);
              FConfig.SaveToFile(FConfigFile);
              PlaySfx(uskNav);
            end;
          naRight, naNextTab:
            if RealTab < High(FConfig.Tabs) then
            begin
              FConfig.MoveTab(RealTab, RealTab + 1);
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
      end;
      PaintBoxUI.Invalidate;
      Exit;
    end;

    if LayoutModeStr = 'side-rail' then
    begin
      case aAction of
        naUp, naPrevTab:
          if TotalTabs > 0 then
          begin
            FActiveTabIndex := (FActiveTabIndex - 1 + TotalTabs) mod TotalTabs;
            SetLength(FSubmenuStack, 0);
            FSelectedTileIndex := 0;
            FScrollRow := 0;
            ResetScrollAndFocusAnim(True);
            PlaySfx(uskTab);
          end;
        naDown, naNextTab:
          if TotalTabs > 0 then
          begin
            FActiveTabIndex := (FActiveTabIndex + 1) mod TotalTabs;
            SetLength(FSubmenuStack, 0);
            FSelectedTileIndex := 0;
            FScrollRow := 0;
            ResetScrollAndFocusAnim(True);
            PlaySfx(uskTab);
          end;
        naRight, naConfirm:
          if HasSelectableGridTile then
          begin
            FFocusOnTabs := False;
            FFocusZoom := 1.0;
            PlaySfx(uskNav);
          end;
        naBack:
          if HasSelectableGridTile then
          begin
            FFocusOnTabs := False;
            FFocusZoom := 1.0;
            PlaySfx(uskBack);
          end
          else if FDesignMode then
            SetDesignMode(False);
        naReorder:
          if FDesignMode and (Length(FConfig.Tabs) > 1) then
          begin
            if IsFavRecentTabIndex(FActiveTabIndex) then
              ShowToast(I18n.T('main.favRecentReadOnlyToast'), False, 2400)
            else
            begin
              FReorderMode := True;
              PlaySfx(uskSelect);
            end;
          end;
        naNewCategory:
          if FDesignMode then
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
    end
    else
    begin
      case aAction of
        naLeft, naPrevTab:
          if TotalTabs > 0 then
          begin
            FActiveTabIndex := (FActiveTabIndex - 1 + TotalTabs) mod TotalTabs;
            SetLength(FSubmenuStack, 0);
            FSelectedTileIndex := 0;
            FScrollRow := 0;
            ResetScrollAndFocusAnim(True);
            PlaySfx(uskTab);
          end;
        naRight, naNextTab:
          if TotalTabs > 0 then
          begin
            FActiveTabIndex := (FActiveTabIndex + 1) mod TotalTabs;
            SetLength(FSubmenuStack, 0);
            FSelectedTileIndex := 0;
            FScrollRow := 0;
            ResetScrollAndFocusAnim(True);
            PlaySfx(uskTab);
          end;
        naReorder:
          if FDesignMode and (Length(FConfig.Tabs) > 1) then
          begin
            if IsFavRecentTabIndex(FActiveTabIndex) then
              ShowToast(I18n.T('main.favRecentReadOnlyToast'), False, 2400)
            else
            begin
              FReorderMode := True;
              PlaySfx(uskSelect);
            end;
          end;
        naDown, naConfirm:
          if HasSelectableGridTile then
          begin
            FFocusOnTabs := False;
            FFocusZoom := 1.0;
            PlaySfx(uskNav);
          end;
        naBack:
          if HasSelectableGridTile then
          begin
            FFocusOnTabs := False;
            FFocusZoom := 1.0;
            PlaySfx(uskBack);
          end
          else if FDesignMode then
            SetDesignMode(False);
        naNewCategory:
          if FDesignMode then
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
    end;
    PaintBoxUI.Invalidate;
    Exit;
  end;

  if FReorderMode then
  begin
    if IsCurrentTabVirtual or (FSelectedTileIndex < 0) or (FSelectedTileIndex >= TotalItems) then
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
            begin
              RealTab := ToRealTabIndex(FActiveTabIndex);
              if (RealTab >= 0) and (RealTab < Length(FConfig.Tabs)) then
                FConfig.Tabs[RealTab].MoveItem(FSelectedTileIndex, NewIdx);
            end;
            FSelectedTileIndex := NewIdx;
            FConfig.SaveToFile(FConfigFile);
            PlaySfx(uskNav);
          end;
        end;
      naPrevTab, naNextTab:
        if (Length(FSubmenuStack) = 0) and (Length(FConfig.Tabs) > 1) then
        begin
          RealTab := ToRealTabIndex(FActiveTabIndex);
          if (RealTab >= 0) and (RealTab < Length(FConfig.Tabs)) then
          begin
            if aAction = naPrevTab then
              TargetRealTab := (RealTab - 1 + Length(FConfig.Tabs)) mod Length(FConfig.Tabs)
            else
              TargetRealTab := (RealTab + 1) mod Length(FConfig.Tabs);
            MovedItem := FConfig.Tabs[RealTab].ExtractItem(FSelectedTileIndex);
            if Assigned(MovedItem) then
            begin
              FConfig.Tabs[TargetRealTab].AddItem(MovedItem);
              FActiveTabIndex := TargetRealTab + Ord(HasFavRecentTab);
              FSelectedTileIndex := High(FConfig.Tabs[TargetRealTab].Items);
              FScrollRow := 0;
              ResetScrollAndFocusAnim(True);
              FConfig.SaveToFile(FConfigFile);
              PlaySfx(uskTab);
            end;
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
      if LayoutModeStr = 'android-tv' then
      begin
        MaxIdx := TotalItems - 1;
        if FDesignMode and (not IsCurrentTabVirtual) then MaxIdx := TotalItems;
        if MaxIdx < 0 then MaxIdx := 0;
        case aAction of
          naLeft:
            if FSelectedTileIndex > 0 then
            begin
              Dec(FSelectedTileIndex);
              PlaySfx(uskNav);
            end;
          naRight:
            if FSelectedTileIndex < MaxIdx then
            begin
              Inc(FSelectedTileIndex);
              PlaySfx(uskNav);
            end;
          naUp, naDown:
            if TotalTabs > 1 then
            begin
              if aAction = naUp then StepDir := -1 else StepDir := 1;
              CandTab := FActiveTabIndex + StepDir;
              while (CandTab >= 0) and (CandTab < TotalTabs) do
              begin
                if (FDesignMode and (not IsFavRecentTabIndex(CandTab))) or (GetTabItemsCount(CandTab) > 0) then
                  Break;
                CandTab := CandTab + StepDir;
              end;
              if (CandTab >= 0) and (CandTab < TotalTabs) and (CandTab <> FActiveTabIndex) then
              begin
                FActiveTabIndex := CandTab;
                MaxIdx := GetTabItemsCount(FActiveTabIndex) - 1;
                if FDesignMode and (not IsFavRecentTabIndex(FActiveTabIndex)) then
                  MaxIdx := GetTabItemsCount(FActiveTabIndex);
                if MaxIdx < 0 then MaxIdx := 0;
                if FSelectedTileIndex > MaxIdx then
                  FSelectedTileIndex := MaxIdx;
                PlaySfx(uskTab);
              end;
            end;
        end;
      end
      else
      begin
        Placements := ComputeBentoLayout(Cols, TotalRows);
        if (LayoutModeStr = 'side-rail') and (aAction = naLeft) and (Length(FSubmenuStack) = 0) and
           (TotalTabs > 0) and
           ((Length(Placements) = 0) or (FSelectedTileIndex < 0) or (FSelectedTileIndex > High(Placements)) or
            (Placements[FSelectedTileIndex].Col = 0)) then
        begin
          FFocusOnTabs := True;
          PlaySfx(uskNav);
        end
        else
        begin
          NewIdx := FindSpatialNeighbor(Placements, FSelectedTileIndex, aAction);
          if NewIdx = -1 then
          begin
            if (LayoutModeStr <> 'side-rail') and (Length(FSubmenuStack) = 0) and (TotalTabs > 0) then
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
      end;
    naResizeTile:
      if FDesignMode then
      begin
        CycleSelectedTileSize;
        Exit;
      end
      else
      begin
        OpenQuickPanel;
        Exit;
      end;
    naPrevTab:
      if TotalTabs > 0 then
      begin
        SetLength(FSubmenuStack, 0);
        FFocusOnTabs := False;
        FActiveTabIndex := (FActiveTabIndex - 1 + TotalTabs) mod TotalTabs;
        FSelectedTileIndex := 0;
        FScrollRow := 0;
        SyncFocusForEmptyTab;
        ResetScrollAndFocusAnim(True);
        PlaySfx(uskTab);
      end;
    naNextTab:
      if TotalTabs > 0 then
      begin
        SetLength(FSubmenuStack, 0);
        FFocusOnTabs := False;
        FActiveTabIndex := (FActiveTabIndex + 1) mod TotalTabs;
        FSelectedTileIndex := 0;
        FScrollRow := 0;
        SyncFocusForEmptyTab;
        ResetScrollAndFocusAnim(True);
        PlaySfx(uskTab);
      end;
    naConfirm:
      if FDesignMode and (not IsCurrentTabVirtual) and (FSelectedTileIndex = TotalItems) then
      begin
        PlaySfx(uskSelect);
        OpenAddOrEditDialog(False);
      end
      else if (FSelectedTileIndex >= 0) and (FSelectedTileIndex < TotalItems) then
      begin
        PlaySfx(uskSelect);
        LaunchSelected;
      end;
    naOptions:
      if FDesignMode then
      begin
        if IsCurrentTabVirtual then
          ShowToast(I18n.T('main.favRecentReadOnlyToast'), False, 2400)
        else
        begin
          PlaySfx(uskSelect);
          OpenAddOrEditDialog(FSelectedTileIndex < TotalItems);
        end;
      end;
    naReorder:
      if FDesignMode and (FSelectedTileIndex < TotalItems) then
      begin
        if IsCurrentTabVirtual then
          ShowToast(I18n.T('main.favRecentReadOnlyToast'), False, 2400)
        else
        begin
          FReorderMode := True;
          PlaySfx(uskSelect);
        end;
      end;
    naDelete:
      if FDesignMode then
      begin
        if IsCurrentTabVirtual then
          ShowToast(I18n.T('main.favRecentReadOnlyToast'), False, 2400)
        else
        begin
          PlaySfx(uskBack);
          DeleteSelectedWithConfirm;
        end;
      end;
    naNewCategory:
      if FDesignMode then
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
        SyncFocusForEmptyTab;
        ResetScrollAndFocusAnim(True);
        PlaySfx(uskBack);
      end
      else if FDesignMode then
        SetDesignMode(False);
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
begin
  if FPendingMinimize then Exit;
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

  if Item.Kind = likLiveTV then
  begin
    Item.LastLaunchedUnix := DateTimeToUnix(Now);
    RebuildFavRecentList;
    FConfig.SaveToFile(FConfigFile);
    OpenLiveTvPlayer(Item.Command, Item.Args, Item.PwaURL);
    Exit;
  end;

  LaunchItemObject(Item, True);
end;

procedure TMainForm.LaunchItemObject(Item: TLauncherItem; ARecordHistory: Boolean);
var
  SigFile, VkSigFile: string;
begin
  if Item = nil then Exit;

  SigFile := GetKillBrowserSignalFile;
  if FileExists(SigFile) then DeleteFile(SigFile);
  VkSigFile := GetVirtualKeyboardSignalFile;
  if FileExists(VkSigFile) then DeleteFile(VkSigFile);
  if FileExists(GetQuickPanelSignalFile) then DeleteFile(GetQuickPanelSignalFile);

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

  // Record launch timestamp for the Favorites & Recent tab
  if ARecordHistory then
  begin
    Item.LastLaunchedUnix := DateTimeToUnix(Now);
    RebuildFavRecentList;
    FConfig.SaveToFile(FConfigFile);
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
  FRunningItemId := Item.ID;
  FRunningItemTitle := Item.Title;
  FRunningItemIsPWA := (Item.InputPolicy = ipPWA);
  if Item.Kind = likPWA then
    FRunningSiteProfile := ResolveEffectivePwaControlProfile(Item.PwaControlProfile, Item.PwaURL)
  else
    FRunningSiteProfile := '';
  FPwaPicDirty := False;
  if (Item.Kind = likPWA) and
     ((Item.PicBrightness <> 0) or (Item.PicContrast <> 0) or (Abs(Item.PicColorTemp - 6500) >= 50)) then
    ApplyDisplayColorProfile(Item.PicBrightness, Item.PicContrast, Item.PicColorTemp, FConfig.Settings.TargetMonitorIndex);
  FPendingMinimize := True;
  FLaunchingTitle := Item.Title;
  FLaunchAnimStep := 0;
  FExternalAppEverShown := False;
  FLauncherLeftForeground := False;
  FTrackedExternalWnd := 0;
  FTrackedExternalPid := 0;
  FShellWndLostTick := 0;
  CancelStartupFocusGuard;
  FLaunchTick := GetTickCount64;
  FLastSharedCheckTick := FLaunchTick;

  PaintBoxUI.Invalidate;
  Application.ProcessMessages;

  FInputMgr.SetExternalAppRunning(True, Item.InputPolicy = ipPWA);
  if Item.Kind = likPWA then
    FInputMgr.SetActiveSiteProfile(FRunningSiteProfile)
  else
    FInputMgr.SetActiveSiteProfile('generic');
  {$IFNDEF WINDOWS}
  if IsWaylandSession and (Item.InputPolicy = ipPWA) and
     (not FWaylandUinputWarned) and (not FInputMgr.HasWaylandNativeVirtualInput) then
  begin
    FWaylandUinputWarned := True;
    LogDiag('WARN', 'Wayland session without /dev/uinput write permission: gamepad/remote emulation and keyboard injection into native Wayland PWAs will be unavailable (add user to input group or udev rule for /dev/uinput).');
    ShowToast(I18n.T('main.waylandUinputWarn'), False, 6500);
  end;
  {$ENDIF}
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

procedure TMainForm.CancelStartupFocusGuard;
begin
  FStartupFocusGuardActive := False;
  if Assigned(FStartupFocusTimer) then
    FStartupFocusTimer.Enabled := False;
  FRestoreReinforceCount := 0;
  if Assigned(FRestoreTimer) then
    FRestoreTimer.Enabled := False;
end;

procedure TMainForm.StartupFocusTimerTimer(Sender: TObject);
var
  NowTick: QWord;
  HasFocus: Boolean;
begin
  if not FStartupFocusGuardActive then
  begin
    CancelStartupFocusGuard;
    Exit;
  end;

  NowTick := GetTickCount64;
  if NowTick >= FStartupFocusGuardUntilTick then
  begin
    CancelStartupFocusGuard;
    Exit;
  end;

  // Never fight external apps launched by the user, open TeleBento dialogs, or intentional minimize
  if IsExternalOverlayOpen or FShowPowerOverlay or IsEmbeddedModalActive or
     FInputMgr.ExternalAppRunning or ProcessMonitorTimer.Enabled or
     Assigned(FRunningProcess) or FRunningShellApp or FRunningSharedPwa or
     (WindowState = wsMinimized) or
     ((Screen.ActiveForm <> nil) and (Screen.ActiveForm <> Self)) then
  begin
    CancelStartupFocusGuard;
    Exit;
  end;

  {$IFDEF WINDOWS}
  HasFocus := Active and HandleAllocated and IsLauncherWindowForeground(PtrUInt(Handle));
  {$ELSE}
  if Trim(GetEnvironmentVariable('DISPLAY')) <> '' then
    HasFocus := Active and IsLauncherWindowForeground(0)
  else
    HasFocus := Active;
  {$ENDIF}

  if (not HasFocus) and ((FLastStartupFocusRetryTick = 0) or (NowTick - FLastStartupFocusRetryTick >= 650)) then
  begin
    FLastStartupFocusRetryTick := NowTick;
    RestoreLauncherToForeground;
    FInputMgr.PausePolling(False);
    if not FStartupFocusReclaimedLogged then
    begin
      FStartupFocusReclaimedLogged := True;
      LogDiag('INFO', 'Startup focus guard reclaimed foreground focus');
    end;
  end;
end;

// Handles a secondary TeleBento launch signaling this primary instance to come to foreground.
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
    if Assigned(FInputMgr) and (not IsExternalOverlayOpen) and (not IsEmbeddedModalActive) then
      FInputMgr.PausePolling(False);
  end;
end;

procedure TMainForm.RestoreTimerTimer(Sender: TObject);
var
  NeedReinforce: Boolean;
begin
  if (FRestoreReinforceCount <= 0) or
     IsExternalOverlayOpen or
     IsEmbeddedModalActive or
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
    if not IsExternalOverlayOpen then
      FInputMgr.PausePolling(False);
  end;

  if FRestoreReinforceCount <= 0 then
    FRestoreTimer.Enabled := False;
end;

function TMainForm.IsExternalOverlayOpen: Boolean;
begin
  Result := FVirtualKeyboardOpen or FQuickPanelOpen or FCompanionQrOpen;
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
  FRunningItemId := '';
  FRunningItemTitle := '';
  FRunningItemIsPWA := False;
  FRunningSiteProfile := '';
  FPwaPicDirty := False;
  ResetDisplayColorProfile;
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
  NoteUserActivity;
  if not IsExternalOverlayOpen then
    FInputMgr.PausePolling(False);
  PaintBoxUI.Invalidate;
end;

procedure TMainForm.OpenExternalVirtualKeyboard;
var
  PrevWinRef, TypedText, VkSigFile: string;
  SendEnter, Accepted: Boolean;
begin
  if IsExternalOverlayOpen then Exit;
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
    begin
      if (not SendTextToExternalWindow(PrevWinRef, TypedText, SendEnter)) and (TypedText <> '') then
      begin
        LogDiag('WARN', 'Virtual keyboard direct text injection failed (Wayland /dev/uinput or injector unavailable); text copied to clipboard.');
        ShowToast(I18n.T('main.virtKbClipboardFallback'), False, 4500);
      end;
    end
    else
      RestoreExternalForegroundWindow(PrevWinRef);

    FVirtualKeyboardOpen := False;
    FLastOverlayClosedTick := GetTickCount64;
    FInputMgr.PausePolling(False);
    if FRunningSharedPwa or FRunningShellApp or (Assigned(FRunningProcess) and FRunningProcess.Running) then
      ProcessMonitorTimer.Enabled := True
    else
      FinishExternalAppSession(True);
  end;
end;

procedure TMainForm.DoOpenExtVirtKbAsync(Data: PtrInt);
begin
  if Data = 0 then ;
  FVirtKbLaunchQueued := False;
  if FVirtualKeyboardOpen or FQuickPanelOpen then Exit;
  OpenExternalVirtualKeyboard;
end;

procedure TMainForm.QueueOpenQuickPanel(AAllowOverNative: Boolean = False);
begin
  if FQuickPanelOpen or FQuickPanelLaunchQueued or IsExternalOverlayOpen then Exit;
  FQuickPanelLaunchQueued := True;
  FQuickPanelAllowOverNative := AAllowOverNative;
  Application.QueueAsyncCall(@DoOpenQuickPanelAsync, 0);
end;

procedure TMainForm.DoOpenQuickPanelAsync(Data: PtrInt);
begin
  if Data = 0 then ;
  FQuickPanelLaunchQueued := False;
  if FQuickPanelOpen then Exit;
  OpenQuickPanel(FQuickPanelAllowOverNative);
end;

function TMainForm.FindLauncherItemById(const AId: string): TLauncherItem;
  function SearchArr(const Arr: array of TLauncherItem): TLauncherItem;
  var
    K: Integer;
    Sub: TLauncherItem;
  begin
    Result := nil;
    for K := 0 to High(Arr) do
    begin
      if not Assigned(Arr[K]) then Continue;
      if Arr[K].ID = AId then Exit(Arr[K]);
      if Length(Arr[K].Children) > 0 then
      begin
        Sub := SearchArr(Arr[K].Children);
        if Assigned(Sub) then Exit(Sub);
      end;
    end;
  end;
var
  I: Integer;
begin
  Result := nil;
  if (AId = '') or (not Assigned(FConfig)) then Exit;
  for I := 0 to High(FConfig.Tabs) do
  begin
    if not Assigned(FConfig.Tabs[I]) then Continue;
    Result := SearchArr(FConfig.Tabs[I].Items);
    if Assigned(Result) then Exit;
  end;
end;

procedure TMainForm.HandlePwaPictureChange(const AState: TQuickPictureState);
var
  RunIt: TLauncherItem;
begin
  RunIt := FindLauncherItemById(FRunningItemId);
  if Assigned(RunIt) then
  begin
    RunIt.PicBrightness := AState.Brightness;
    RunIt.PicContrast := AState.Contrast;
    RunIt.PicColorTemp := AState.ColorTemp;
    FPwaPicDirty := True;
  end;
  ApplyDisplayColorProfile(AState.Brightness, AState.Contrast, AState.ColorTemp,
    FConfig.Settings.TargetMonitorIndex);
end;

procedure TMainForm.OpenQuickPanel(AAllowOverNative: Boolean = False);
var
  ExtRunning, UseExternalOverlay: Boolean;
  PrevWinRef, QpSigFile, ActiveTitle: string;
  PanelRes: TQuickPanelResult;
  RunIt: TLauncherItem;
  PwaPicState: TQuickPictureState;
  PicStatePtr: PQuickPictureState;
  PicCb: TQuickPictureChangeEvent;
begin
  if IsExternalOverlayOpen then Exit;
  QpSigFile := GetQuickPanelSignalFile;
  if FileExists(QpSigFile) then DeleteFile(QpSigFile);

  ExtRunning := (Assigned(FRunningProcess) and FRunningProcess.Running) or FRunningSharedPwa or FRunningShellApp;
  // Block accidental gamepad Quick Panel over native games unless explicitly requested (Web Companion / Remote / CLI)
  if ExtRunning and (not FRunningItemIsPWA) and (not AAllowOverNative) then
    Exit;

  UseExternalOverlay := ExtRunning or (not Active) or (WindowState = wsMinimized);
  if UseExternalOverlay then
  begin
    FQuickPanelOpen := True;
    PrevWinRef := CaptureExternalForegroundWindow;
    ProcessMonitorTimer.Enabled := False;
    PicStatePtr := nil;
    PicCb := nil;
    FPwaPicDirty := False;
    FillChar(PwaPicState, SizeOf(PwaPicState), 0);
    PwaPicState.ColorTemp := 6500;
    if ExtRunning then
    begin
      ActiveTitle := Trim(FRunningItemTitle);
      if ActiveTitle = '' then ActiveTitle := I18n.T('quickPanel.activePwaFallback');
      RunIt := FindLauncherItemById(FRunningItemId);
      if Assigned(RunIt) and (RunIt.Kind = likPWA) and IsDisplayColorSupported then
      begin
        PwaPicState.Enabled := True;
        PwaPicState.Brightness := RunIt.PicBrightness;
        PwaPicState.Contrast := RunIt.PicContrast;
        PwaPicState.ColorTemp := RunIt.PicColorTemp;
        PicStatePtr := @PwaPicState;
        PicCb := @HandlePwaPictureChange;
      end;
    end
    else
      ActiveTitle := '';
    PanelRes := qprDismiss;
    try
      // Share MainForm.FInputMgr so cec-client stays alive continuously without 1-3s restarts
      PanelRes := ShowQuickPanel(
        nil,
        True,
        ActiveTitle,
        FConfig.Settings.ClockFormat24h,
        FConfig.Settings.AccentColorHex,
        FInputMgr.GamepadConnected,
        FConfig.Settings.TargetMonitorIndex,
        FConfig.Settings.UiSoundsEnabled,
        PicStatePtr,
        PicCb,
        FInputMgr
      );
    finally
      if FileExists(QpSigFile) then DeleteFile(QpSigFile);
      if FPwaPicDirty and Assigned(FConfig) then
      begin
        FPwaPicDirty := False;
        FConfig.SaveToFile(FConfigFile);
      end;
      {$IFNDEF WINDOWS}
      if IsWaylandSession then SendToBack;
      {$ENDIF}
      FQuickPanelOpen := False;
      FQuickPanelLaunchQueued := False;
      FQuickPanelAllowOverNative := False;
      FLastOverlayClosedTick := GetTickCount64;
      if ExtRunning and FRunningItemIsPWA and
         (FRunningSharedPwa or FRunningShellApp or (Assigned(FRunningProcess) and FRunningProcess.Running)) then
        FInputMgr.SetExternalAppRunning(True, True);
    end;

    if PanelRes = qprCloseActiveApp then
    begin
      if ExtRunning then
      begin
        // Wait for the compositor to return keyboard focus from the dismissed Quick Panel
        // back to the browser underneath (up to 450 ms) so Ctrl+W / Alt+F4 never hits MainForm.
        if FRunningSharedPwa or FRunningShellApp then
          WaitForExternalFocusBeforeClose(PrevWinRef, 450);
        KillRunningExternalApp;
      end;
      Exit;
    end;

    if PanelRes = qprOpenCompanionQR then
    begin
      OpenCompanionQR(True);
      if FRunningSharedPwa or FRunningShellApp or (Assigned(FRunningProcess) and FRunningProcess.Running) then
      begin
        RestoreExternalForegroundWindow(PrevWinRef);
        ProcessMonitorTimer.Enabled := True;
      end
      else if ExtRunning then
        FinishExternalAppSession(True)
      else if PrevWinRef <> '' then
        RestoreExternalForegroundWindow(PrevWinRef);
      Exit;
    end;

    if FRunningSharedPwa or FRunningShellApp or (Assigned(FRunningProcess) and FRunningProcess.Running) then
    begin
      RestoreExternalForegroundWindow(PrevWinRef);
      ProcessMonitorTimer.Enabled := True;
      if PanelRes = qprOpenVirtualKeyboard then
        OpenExternalVirtualKeyboard;
    end
    else if ExtRunning then
      FinishExternalAppSession(True)
    else if PrevWinRef <> '' then
      RestoreExternalForegroundWindow(PrevWinRef);
  end
  else
  begin
    if IsEmbeddedModalActive then Exit;
    FQuickPanelOpen := True;
    PanelRes := qprDismiss;
    try
      PanelRes := ShowQuickPanel(
        Self,
        False,
        '',
        FConfig.Settings.ClockFormat24h,
        FConfig.Settings.AccentColorHex,
        FInputMgr.GamepadConnected,
        FConfig.Settings.TargetMonitorIndex,
        FConfig.Settings.UiSoundsEnabled,
        nil,
        nil,
        FInputMgr
      );
    finally
      if FileExists(QpSigFile) then DeleteFile(QpSigFile);
      FQuickPanelOpen := False;
      FQuickPanelLaunchQueued := False;
      FQuickPanelAllowOverNative := False;
      ForceRepaintOwnerForm(Self);
    end;
    if PanelRes = qprOpenCompanionQR then
      OpenCompanionQR(False);
  end;
end;

procedure TMainForm.OpenLiveTvPlayer(const ACountryOverride: string = '';
  const AProviderOverride: string = ''; const ACustomPlaylistOverride: string = '');
begin
  if FPendingMinimize or FQuickPanelOpen or IsEmbeddedModalActive or FLiveTvActive or FLiveTvLaunchQueued then Exit;
  CancelStartupFocusGuard;
  FReorderMode := False;
  FShowContextMenu := False;
  FShowPowerOverlay := False;
  PlaySfx(uskSelect);
  FPendingLiveTvCountry := ACountryOverride;
  FPendingLiveTvProvider := AProviderOverride;
  FPendingLiveTvCustomUrl := ACustomPlaylistOverride;
  FLiveTvLaunchQueued := True;
  // Always defer outside PollHardwareTick so Gamepad & HDMI-CEC polling never hits FInPollTick re-entrancy
  Application.QueueAsyncCall(@DoOpenLiveTvAsync, 0);
end;

procedure TMainForm.DoOpenLiveTvAsync(Data: PtrInt);
var
  ErrMsg: string;
  Ok: Boolean;
begin
  FLiveTvLaunchQueued := False;
  if FPendingMinimize or FQuickPanelOpen or IsEmbeddedModalActive or FLiveTvActive then Exit;
  ErrMsg := '';
  FLiveTvActive := True;
  PushCompanionStateSnapshot;
  try
    Ok := RunIptvLiveTvPlayer(Self, FConfig, FConfigFile, FInputMgr, ErrMsg,
      FPendingLiveTvCountry, FPendingLiveTvProvider, FPendingLiveTvCustomUrl);
  finally
    FLiveTvActive := False;
    PushCompanionStateSnapshot;
  end;
  if (not Ok) and (ErrMsg <> '') then
    ShowToast(ErrMsg, True, 6000);
  if CanFocus then SetFocus;
  RestoreLauncherToForeground;
  PaintBoxUI.Invalidate;
  if FPendingSendUrl <> '' then
    Application.QueueAsyncCall(@DoOpenPendingSendUrlAsync, 0);
end;

procedure TMainForm.DoOpenPendingSendUrlAsync(Data: PtrInt);
var
  U, M: string;
begin
  if Data = 0 then ;
  U := FPendingSendUrl;
  M := FPendingSendMode;
  FPendingSendUrl := '';
  FPendingSendMode := '';
  if U <> '' then
    OpenSentUrlOnTV(U, M);
end;

procedure TMainForm.OpenSentUrlOnTV(const AUrl, AMode: string);
var
  CleanUrl, ModeStr, MpvExe, MpvArgs: string;
  UseMpv, ExtRunning: Boolean;
  TmpItem: TLauncherItem;
begin
  CleanUrl := Trim(AUrl);
  CleanUrl := StringReplace(CleanUrl, '"', '', [rfReplaceAll]);
  CleanUrl := StringReplace(CleanUrl, #13, '', [rfReplaceAll]);
  CleanUrl := StringReplace(CleanUrl, #10, '', [rfReplaceAll]);
  if CleanUrl = '' then Exit;

  ModeStr := LowerCase(Trim(AMode));
  if (ModeStr <> 'auto') and (ModeStr <> 'browser') and
     (ModeStr <> 'smarttv') and (ModeStr <> 'mpv') then
    ModeStr := 'auto';

  // If Live TV is currently running its modal loop, close it first and resume cleanly once exited
  if FLiveTvActive then
  begin
    FPendingSendUrl := CleanUrl;
    FPendingSendMode := ModeStr;
    if Assigned(FInputMgr) and Assigned(FInputMgr.OnNavAction) then
      FInputMgr.OnNavAction(Self, naKillExternalApp);
    Exit;
  end;

  // Close any already-running external app/PWA before opening the new link
  ExtRunning := (Assigned(FRunningProcess) and FRunningProcess.Running) or FRunningSharedPwa or FRunningShellApp;
  if ExtRunning then
    KillRunningExternalApp;

  UseMpv := (ModeStr = 'mpv') or ((ModeStr = 'auto') and IsDirectMediaUrl(CleanUrl));
  MpvExe := '';
  if UseMpv then
  begin
    MpvExe := FindMpvExecutablePath;
    if MpvExe = '' then
    begin
      if ModeStr = 'mpv' then
      begin
        ShowToast(I18n.T('iptv.mpvMissing'), True, 6000);
        Exit;
      end
      else
        UseMpv := False;
    end;
  end;

  TmpItem := TLauncherItem.Create;
  try
    TmpItem.ID := '';
    TmpItem.Title := DeriveTitleFromUrl(CleanUrl);
    TmpItem.InputPolicy := ipPWA;
    if UseMpv then
    begin
      TmpItem.Kind := likNative;
      TmpItem.Command := MpvExe;
      MpvArgs := '--fs --ontop --force-window=immediate --stop-screensaver=yes --keep-open=no --osc=yes --ytdl=yes';
      {$IFNDEF WINDOWS}
      if IsWaylandSession then
        MpvArgs := MpvArgs + ' --vo=gpu --gpu-api=opengl';
      {$ENDIF}
      TmpItem.Args := MpvArgs + ' "' + CleanUrl + '"';
      LogDiag('INFO', 'Send-to-TV (MPV): ' + CleanUrl);
    end
    else
    begin
      TmpItem.Kind := likPWA;
      TmpItem.PwaURL := CleanUrl;
      TmpItem.PwaBrowser := '';
      TmpItem.PwaIsolatedProfile := True;
      if ModeStr = 'smarttv' then
        TmpItem.PwaUserAgent := 'smarttv'
      else
        TmpItem.PwaUserAgent := '';
      LogDiag('INFO', 'Send-to-TV (PWA mode=' + ModeStr + '): ' + CleanUrl);
    end;
    LaunchItemObject(TmpItem, False);
    PushCompanionStateSnapshot;
  finally
    TmpItem.Free;
  end;
end;

procedure TMainForm.OpenCompanionQR(AExternalMode: Boolean);
var
  PassChanged: Boolean;
begin
  if not WebCompanion.IsRunning then Exit;
  PassChanged := False;
  FCompanionQrOpen := True;
  FInputMgr.PausePolling(True);
  try
    if AExternalMode then
      PassChanged := ShowCompanionQRDialog(nil, FConfig.Settings.AccentColorHex, True)
    else
      PassChanged := ShowCompanionQRDialog(Self, FConfig.Settings.AccentColorHex, False);
    if PassChanged and Assigned(FConfig) then
    begin
      FConfig.Settings.WebCompanionPassword := WebCompanion.Password;
      FConfig.SaveToFile(FConfigFile);
    end;
  finally
    {$IFNDEF WINDOWS}
    if AExternalMode and IsWaylandSession then SendToBack;
    {$ENDIF}
    FCompanionQrOpen := False;
    if AExternalMode then
      FLastOverlayClosedTick := GetTickCount64;
    FInputMgr.PausePolling(False);
    if not AExternalMode then
      ForceRepaintOwnerForm(Self);
  end;
end;

procedure TMainForm.SyncWebCompanionState;
begin
  if not Assigned(FConfig) then Exit;
  if FConfig.Settings.WebCompanionEnabled then
  begin
    if (not WebCompanion.IsRunning) or (WebCompanion.Port <> FConfig.Settings.WebCompanionPort) then
    begin
      if WebCompanion.StartServer(FConfig.Settings.WebCompanionPort, FConfig.Settings.WebCompanionPassword) then
      begin
        if FConfig.Settings.WebCompanionPassword <> WebCompanion.Password then
        begin
          FConfig.Settings.WebCompanionPassword := WebCompanion.Password;
          FConfig.SaveToFile(FConfigFile);
        end;
      end
      else
        ShowToast(I18n.Fmt('settings.companionStartErr', ['err', WebCompanion.LastError]), True, 5500);
    end
    else if (Trim(FConfig.Settings.WebCompanionPassword) <> '') and (WebCompanion.Password <> Trim(FConfig.Settings.WebCompanionPassword)) then
      WebCompanion.SetPassword(FConfig.Settings.WebCompanionPassword);
    if Assigned(FCompanionTimer) then
      FCompanionTimer.Enabled := WebCompanion.IsRunning;
    if WebCompanion.IsRunning then
      PushCompanionStateSnapshot;
  end
  else
  begin
    if Assigned(FCompanionTimer) then
      FCompanionTimer.Enabled := False;
    if WebCompanion.IsRunning then
      WebCompanion.StopServer;
  end;
end;

procedure TMainForm.PushCompanionStateSnapshot;
var
  Root, TabObj, ItemObj: TJSONObject;
  TabsArr, ItemsArr: TJSONArray;
  I, J: Integer;
  ExtRunning: Boolean;
  KindStr: string;
  It: TLauncherItem;
begin
  if (not WebCompanion.IsRunning) or (not Assigned(FConfig)) then Exit;
  ExtRunning := (Assigned(FRunningProcess) and FRunningProcess.Running) or FRunningSharedPwa or FRunningShellApp;

  // Volume/mute is refreshed asynchronously on the HTTP worker thread (never block UI thread here)
  Root := TJSONObject.Create;
  try
    Root.Add('ok', True);
    Root.Add('version', APP_VERSION);
    Root.Add('liveTvActive', FLiveTvActive);
    if (not FLiveTvActive) and ExtRunning and (FRunningSiteProfile <> '') then
    begin
      Root.Add('activePwaProfile', FRunningSiteProfile);
      Root.Add('activePwaProfileLabel', GetPwaControlProfileShortName(FRunningSiteProfile));
    end
    else
    begin
      Root.Add('activePwaProfile', '');
      Root.Add('activePwaProfileLabel', '');
    end;
    if FLiveTvActive then
      Root.Add('activeApp', I18n.T('iptv.title'))
    else if ExtRunning then
      Root.Add('activeApp', Trim(FRunningItemTitle))
    else
      Root.Add('activeApp', '');
    TabsArr := TJSONArray.Create;
    for I := 0 to High(FConfig.Tabs) do
    begin
      TabObj := TJSONObject.Create;
      TabObj.Add('id', FConfig.Tabs[I].ID);
      TabObj.Add('label', FConfig.Tabs[I].DisplayLabel);
      ItemsArr := TJSONArray.Create;
      for J := 0 to High(FConfig.Tabs[I].Items) do
      begin
        It := FConfig.Tabs[I].Items[J];
        if It.Kind = likPWA then KindStr := 'pwa'
        else if It.Kind = likSubmenu then KindStr := 'submenu'
        else if It.Kind = likLiveTV then KindStr := 'livetv'
        else KindStr := 'app';
        ItemObj := TJSONObject.Create;
        ItemObj.Add('id', It.ID);
        ItemObj.Add('title', It.Title);
        ItemObj.Add('subtitle', It.Subtitle);
        ItemObj.Add('kind', KindStr);
        ItemObj.Add('pwaUrl', It.PwaURL);
        ItemObj.Add('pwaIsolatedProfile', It.PwaIsolatedProfile);
        ItemObj.Add('pwaUserAgent', It.PwaUserAgent);
        ItemObj.Add('pwaControlProfile', NormalizePwaControlProfile(It.PwaControlProfile));
        ItemObj.Add('tileSize', It.TileSize);
        ItemObj.Add('accentColor', It.AccentColorHex);
        ItemsArr.Add(ItemObj);
      end;
      TabObj.Add('items', ItemsArr);
      TabsArr.Add(TabObj);
    end;
    Root.Add('tabs', TabsArr);
    WebCompanion.UpdateStateSnapshot(Root.AsJSON);
    FLastCompanionSnapTick := GetTickCount64;
  finally
    Root.Free;
  end;
end;

procedure TMainForm.CompanionTimerTimer(Sender: TObject);
var
  Cmd: TCompanionCmd;
  Processed: Integer;
begin
  if not WebCompanion.IsRunning then
  begin
    FCompanionTimer.Enabled := False;
    Exit;
  end;
  Processed := 0;
  while (Processed < 16) and WebCompanion.DequeueCommand(Cmd) do
  begin
    Inc(Processed);
    ExecuteCompanionCmd(Cmd);
  end;
  if WebCompanion.HasRecentClient(12000) and (GetTickCount64 - FLastCompanionSnapTick >= 2500) then
    PushCompanionStateSnapshot;
end;

procedure TMainForm.ExecuteCompanionCmd(const Cmd: TCompanionCmd);
  function SanitizeAccentHex(const Raw: string): string;
  var
    S: string;
    K: Integer;
  begin
    S := Trim(Raw);
    if (Length(S) = 7) and (S[1] = '#') then
    begin
      for K := 2 to 7 do
        if not (S[K] in ['0'..'9', 'a'..'f', 'A'..'F']) then
          Exit('#38bdf8');
      Exit(LowerCase(S));
    end;
    Result := '#38bdf8';
  end;
var
  ExtRunning, IsLauncherFg, SendToExternal, ModalActive, IsRight: Boolean;
  PrevWinRef, NormUrl: string;
  KeySlot, I, FoundIdx: Integer;
  ModalKey: Word;
  NavAct: TNavAction;
  It: TLauncherItem;
begin
  ExtRunning := (Assigned(FRunningProcess) and FRunningProcess.Running) or FRunningSharedPwa or FRunningShellApp;
  {$IFDEF WINDOWS}
  IsLauncherFg := (WindowState <> wsMinimized) and
                  (Active or (HandleAllocated and IsLauncherWindowForeground(PtrUInt(Handle))));
  {$ELSE}
  IsLauncherFg := (WindowState <> wsMinimized) and Active;
  {$ENDIF}
  SendToExternal := ExtRunning or (not IsLauncherFg);
  ModalActive := IsAnyModalActive;
  if (not SendToExternal) and (not ModalActive) and (not FLiveTvActive) then
  begin
    if (Cmd.Kind = ccNav) and WakeFromIdleDim then
      Exit;
    NoteUserActivity;
  end;
  case Cmd.Kind of
    ccTypeText:
      begin
        if DispatchUtf8TextToActiveModal(Cmd.TextVal, Cmd.BoolVal) then Exit;
        if ModalActive then Exit;
        if FLiveTvActive then
        begin
          PrevWinRef := CaptureExternalForegroundWindow;
          SendTextToExternalWindow(PrevWinRef, Cmd.TextVal, Cmd.BoolVal, not Cmd.BoolVal2);
          Exit;
        end;
        if SendToExternal then
          PrevWinRef := CaptureExternalForegroundWindow
        else
          PrevWinRef := '';
        // Suppress clipboard fallback when typing in Password Mode (Cmd.BoolVal2 = masked)
        SendTextToExternalWindow(PrevWinRef, Cmd.TextVal, Cmd.BoolVal, not Cmd.BoolVal2);
      end;
    ccSpecialKey:
      begin
        if ModalActive then
        begin
          if Cmd.StrVal1 = 'enter' then DispatchKeyToActiveModal(VK_RETURN)
          else if Cmd.StrVal1 = 'esc' then DispatchKeyToActiveModal(VK_ESCAPE)
          else if Cmd.StrVal1 = 'backspace' then DispatchKeyToActiveModal(VK_BACK)
          else if Cmd.StrVal1 = 'space' then
          begin
            if not DispatchUtf8TextToActiveModal(' ', False) then
              DispatchKeyToActiveModal(VK_SPACE);
          end;
          Exit;
        end;
        if FLiveTvActive then
        begin
          NavAct := naNone;
          if Cmd.StrVal1 = 'enter' then NavAct := naConfirm
          else if (Cmd.StrVal1 = 'esc') or (Cmd.StrVal1 = 'backspace') then NavAct := naBack
          else if Cmd.StrVal1 = 'space' then NavAct := naContextMenu;
          if (NavAct <> naNone) and Assigned(FInputMgr) and Assigned(FInputMgr.OnNavAction) then
            FInputMgr.OnNavAction(Self, NavAct);
          Exit;
        end;
        KeySlot := -1;
        if Cmd.StrVal1 = 'enter' then KeySlot := 4
        else if Cmd.StrVal1 = 'esc' then KeySlot := 5
        else if Cmd.StrVal1 = 'backspace' then KeySlot := 10
        else if Cmd.StrVal1 = 'space' then KeySlot := 11;
        if KeySlot >= 0 then
        begin
          FInputMgr.InjectVirtualKey(KeySlot, True);
          FInputMgr.InjectVirtualKey(KeySlot, False);
        end;
      end;
    ccNav:
      begin
        // Dedicated toggle for Quick Panel from Web Companion:
        // if already open -> close immediately; never allow stacking 2, 3, 4 panels!
        if (Cmd.StrVal1 = 'quickPanel') and (not FLiveTvActive) then
        begin
          if FQuickPanelOpen then
          begin
            ForceCloseActiveModal;
            Exit;
          end;
          if ModalActive then
          begin
            DispatchKeyToActiveModal(VK_F9);
            Exit;
          end;
          if FQuickPanelLaunchQueued then Exit;
          FQuickPanelLaunchQueued := True;
          FQuickPanelAllowOverNative := True;
          Application.QueueAsyncCall(@DoOpenQuickPanelAsync, 0);
          Exit;
        end;
        // Handle Web Companion "Close App" even if the Quick Panel is currently open:
        // dismiss the panel first, then close the underlying app once focus returns.
        if (Cmd.StrVal1 = 'killExternalApp') and (not FLiveTvActive) then
        begin
          if FQuickPanelOpen then
          begin
            ForceCloseActiveModal;
            if not FKillExternalQueued then
            begin
              FKillExternalQueued := True;
              Application.QueueAsyncCall(@DoKillExternalAppAsync, 0);
            end;
            Exit;
          end;
          if ExtRunning then
            KillRunningExternalApp
          else if SendToExternal then
          begin
            if not FInputMgr.InjectCloseActiveWindowCombo(True) then
              SendCloseShortcutFallback(True);
          end;
          Exit;
        end;
        if ModalActive then
        begin
          ModalKey := 0;
          if Cmd.StrVal1 = 'up' then ModalKey := VK_UP
          else if Cmd.StrVal1 = 'down' then ModalKey := VK_DOWN
          else if Cmd.StrVal1 = 'left' then ModalKey := VK_LEFT
          else if Cmd.StrVal1 = 'right' then ModalKey := VK_RIGHT
          else if Cmd.StrVal1 = 'confirm' then ModalKey := VK_RETURN
          else if Cmd.StrVal1 = 'back' then ModalKey := VK_ESCAPE
          else if Cmd.StrVal1 = 'prevTab' then ModalKey := VK_PRIOR
          else if Cmd.StrVal1 = 'nextTab' then ModalKey := VK_NEXT
          else if Cmd.StrVal1 = 'quickPanel' then ModalKey := VK_F9
          else if Cmd.StrVal1 = 'settings' then ModalKey := VK_F3
          else if Cmd.StrVal1 = 'powerMenu' then ModalKey := VK_F4
          else if Cmd.StrVal1 = 'contextMenu' then ModalKey := VK_F7;
          if ModalKey <> 0 then
            DispatchKeyToActiveModal(ModalKey);
          Exit;
        end;
        if FLiveTvActive then
        begin
          NavAct := naNone;
          if Cmd.StrVal1 = 'up' then NavAct := naUp
          else if Cmd.StrVal1 = 'down' then NavAct := naDown
          else if Cmd.StrVal1 = 'left' then NavAct := naLeft
          else if Cmd.StrVal1 = 'right' then NavAct := naRight
          else if Cmd.StrVal1 = 'confirm' then NavAct := naConfirm
          else if Cmd.StrVal1 = 'back' then NavAct := naBack
          else if Cmd.StrVal1 = 'prevTab' then NavAct := naPrevTab
          else if Cmd.StrVal1 = 'nextTab' then NavAct := naNextTab
          else if Cmd.StrVal1 = 'contextMenu' then NavAct := naContextMenu
          else if (Cmd.StrVal1 = 'settings') or (Cmd.StrVal1 = 'iptvGuide') then NavAct := naSettings
          else if Cmd.StrVal1 = 'quickPanel' then NavAct := naQuickPanel
          else if Cmd.StrVal1 = 'iptvList' then NavAct := naLiveTv
          else if Cmd.StrVal1 = 'iptvFilter' then NavAct := naIptvFilter
          else if Cmd.StrVal1 = 'iptvFav' then NavAct := naIptvFav
          else if Cmd.StrVal1 = 'iptvProvider' then NavAct := naReorder
          else if (Cmd.StrVal1 = 'powerMenu') or (Cmd.StrVal1 = 'killExternalApp') or (Cmd.StrVal1 = 'home') then NavAct := naKillExternalApp;
          if (NavAct <> naNone) and Assigned(FInputMgr) and Assigned(FInputMgr.OnNavAction) then
            FInputMgr.OnNavAction(Self, NavAct);
          Exit;
        end;
        if Cmd.StrVal1 = 'killExternalApp' then
        begin
          if ExtRunning then KillRunningExternalApp;
          Exit;
        end;
        if Cmd.StrVal1 = 'home' then
        begin
          HandleNavAction(Self, naHomeButton);
          Exit;
        end;
        // Inject virtual navigation keys to ANY active external app (PWAs, Kodi, VLC, games, etc.)
        // whenever an external app is tracked OR TeleBento is not the active foreground window,
        // so background TeleBento never steals Web Companion remote input from Netflix/browsers.
        if SendToExternal then
        begin
          KeySlot := -1;
          if Cmd.StrVal1 = 'up' then KeySlot := 0
          else if Cmd.StrVal1 = 'down' then KeySlot := 1
          else if Cmd.StrVal1 = 'left' then KeySlot := 2
          else if Cmd.StrVal1 = 'right' then KeySlot := 3
          else if Cmd.StrVal1 = 'confirm' then KeySlot := 4
          else if Cmd.StrVal1 = 'back' then KeySlot := 5
          else if Cmd.StrVal1 = 'prevTab' then KeySlot := 6
          else if Cmd.StrVal1 = 'nextTab' then KeySlot := 7;
          if KeySlot >= 0 then
          begin
            FInputMgr.InjectVirtualKey(KeySlot, True);
            FInputMgr.InjectVirtualKey(KeySlot, False);
          end;
          Exit;
        end;
        NavAct := naNone;
        if Cmd.StrVal1 = 'up' then NavAct := naUp
        else if Cmd.StrVal1 = 'down' then NavAct := naDown
        else if Cmd.StrVal1 = 'left' then NavAct := naLeft
        else if Cmd.StrVal1 = 'right' then NavAct := naRight
        else if Cmd.StrVal1 = 'confirm' then NavAct := naConfirm
        else if Cmd.StrVal1 = 'back' then NavAct := naBack
        else if Cmd.StrVal1 = 'prevTab' then NavAct := naPrevTab
        else if Cmd.StrVal1 = 'nextTab' then NavAct := naNextTab
        else if Cmd.StrVal1 = 'settings' then NavAct := naSettings
        else if Cmd.StrVal1 = 'powerMenu' then NavAct := naPowerMenu
        else if Cmd.StrVal1 = 'contextMenu' then NavAct := naContextMenu
        else if Cmd.StrVal1 = 'iptvGuide' then NavAct := naLiveTv;
        if NavAct <> naNone then
          HandleNavAction(Self, NavAct);
      end;
    ccMouseMove:
      FInputMgr.InjectMouseMove(Cmd.IntVal1, Cmd.IntVal2);
    ccMouseClick:
      begin
        IsRight := (Cmd.StrVal1 = 'right');
        FInputMgr.InjectMouseButton(IsRight, True);
        FInputMgr.InjectMouseButton(IsRight, False);
      end;
    ccMouseWheel:
      FInputMgr.InjectMouseWheel(Cmd.IntVal1);
    ccVolume:
      begin
        SetMasterVolumePercent(Cmd.IntVal1);
        WebCompanion.UpdateCachedAudio(Cmd.IntVal1, False, True);
      end;
    ccMuteToggle:
      begin
        ToggleMasterMute;
        WebCompanion.UpdateCachedAudio(0, False, True);
      end;
    ccPower:
      begin
        if FLiveTvActive and Assigned(FInputMgr) and Assigned(FInputMgr.OnNavAction) then
          FInputMgr.OnNavAction(Self, naKillExternalApp);
        if Cmd.StrVal1 = 'suspend' then
        begin
          ExecuteSystemPower(paSleep);
          SetScreenSaverInhibit(FConfig.Settings.PreventScreenSleep);
        end
        else if Cmd.StrVal1 = 'reboot' then
        begin
          if ExtRunning then KillRunningExternalApp;
          ExecuteSystemPower(paReboot);
        end
        else if Cmd.StrVal1 = 'shutdown' then
        begin
          if ExtRunning then KillRunningExternalApp;
          ExecuteSystemPower(paShutdown);
        end;
      end;
    ccOpenUrl:
      begin
        if ModalActive then Exit;
        OpenSentUrlOnTV(Cmd.TextVal, Cmd.StrVal1);
      end;
    ccMediaAction:
      begin
        if FLiveTvActive then Exit;
        if Cmd.StrVal1 = 'playPause' then FInputMgr.TriggerSiteMediaAction(pmaPlayPause)
        else if Cmd.StrVal1 = 'seekBack' then FInputMgr.TriggerSiteMediaAction(pmaSeekBack)
        else if Cmd.StrVal1 = 'seekForward' then FInputMgr.TriggerSiteMediaAction(pmaSeekForward)
        else if Cmd.StrVal1 = 'skipNext' then FInputMgr.TriggerSiteMediaAction(pmaSkipNext)
        else if Cmd.StrVal1 = 'subtitles' then FInputMgr.TriggerSiteMediaAction(pmaSubtitles)
        else if Cmd.StrVal1 = 'fullscreen' then FInputMgr.TriggerSiteMediaAction(pmaFullscreen)
        else if Cmd.StrVal1 = 'mute' then FInputMgr.TriggerSiteMediaAction(pmaMute);
      end;
    ccEditorTileSave:
      begin
        // Never mutate FConfig while a modal dialog (Settings/ConfigDialog) holds live pointers into it
        if ModalActive then Exit;
        if (Cmd.IntVal1 < 0) or (Cmd.IntVal1 > High(FConfig.Tabs)) then Exit;
        if Cmd.StrVal1 = '' then
        begin
          NormUrl := NormalizePwaUrl(Cmd.TextVal);
          if NormUrl = '' then Exit;
          It := TLauncherItem.Create;
          It.ID := 'pwa_' + IntToStr(GetTickCount64) + '_' + IntToStr(Length(FConfig.Tabs[Cmd.IntVal1].Items));
          It.Title := Cmd.StrVal2;
          It.Subtitle := Cmd.StrVal3;
          It.Kind := likPWA;
          It.InputPolicy := ipPWA;
          It.PwaURL := NormUrl;
          It.PwaBrowser := '';
          It.PwaIsolatedProfile := Cmd.BoolVal;
          It.PwaUserAgent := SanitizePwaUserAgent(Cmd.StrVal6);
          It.PwaControlProfile := NormalizePwaControlProfile(Cmd.StrVal7);
          It.TileSize := NormalizeTileSize(Cmd.StrVal4);
          It.AccentColorHex := SanitizeAccentHex(Cmd.StrVal5);
          FConfig.Tabs[Cmd.IntVal1].AddItem(It);
        end
        else
        begin
          FoundIdx := -1;
          for I := 0 to High(FConfig.Tabs[Cmd.IntVal1].Items) do
            if FConfig.Tabs[Cmd.IntVal1].Items[I].ID = Cmd.StrVal1 then
            begin
              FoundIdx := I;
              Break;
            end;
          if FoundIdx < 0 then Exit;
          It := FConfig.Tabs[Cmd.IntVal1].Items[FoundIdx];
          It.Title := Cmd.StrVal2;
          It.Subtitle := Cmd.StrVal3;
          It.TileSize := NormalizeTileSize(Cmd.StrVal4);
          It.AccentColorHex := SanitizeAccentHex(Cmd.StrVal5);
          if It.Kind = likPWA then
          begin
            NormUrl := NormalizePwaUrl(Cmd.TextVal);
            if NormUrl <> '' then It.PwaURL := NormUrl;
            It.PwaIsolatedProfile := Cmd.BoolVal;
            It.PwaUserAgent := SanitizePwaUserAgent(Cmd.StrVal6);
            It.PwaControlProfile := NormalizePwaControlProfile(Cmd.StrVal7);
          end;
          It.InvalidateCachedIcon;
        end;
        FConfig.SaveToFile(FConfigFile);
        PaintBoxUI.Invalidate;
        PushCompanionStateSnapshot;
      end;
    ccEditorTileDelete:
      begin
        if ModalActive then Exit;
        if (Cmd.IntVal1 < 0) or (Cmd.IntVal1 > High(FConfig.Tabs)) then Exit;
        FoundIdx := -1;
        for I := 0 to High(FConfig.Tabs[Cmd.IntVal1].Items) do
          if FConfig.Tabs[Cmd.IntVal1].Items[I].ID = Cmd.StrVal1 then
          begin
            FoundIdx := I;
            Break;
          end;
        if FoundIdx < 0 then Exit;
        // Clear submenu stack and virtual fav/recent pointers BEFORE freeing the item
        SetLength(FFavRecentItems, 0);
        if (Length(FSubmenuStack) > 0) and (Cmd.IntVal1 = ToRealTabIndex(FActiveTabIndex)) then
        begin
          SetLength(FSubmenuStack, 0);
          FScrollRow := 0;
          ResetScrollAndFocusAnim(True);
        end;
        FConfig.Tabs[Cmd.IntVal1].RemoveItem(FoundIdx);
        RebuildFavRecentList;
        if FSelectedTileIndex >= GetCurrentItemsCount then
        begin
          FSelectedTileIndex := GetCurrentItemsCount - 1;
          if FSelectedTileIndex < 0 then FSelectedTileIndex := 0;
        end;
        SyncFocusForEmptyTab;
        FConfig.SaveToFile(FConfigFile);
        PaintBoxUI.Invalidate;
        PushCompanionStateSnapshot;
      end;
    ccEditorTileMove:
      begin
        if ModalActive then Exit;
        if (Cmd.IntVal1 < 0) or (Cmd.IntVal1 > High(FConfig.Tabs)) then Exit;
        FConfig.Tabs[Cmd.IntVal1].MoveItem(Cmd.IntVal2, Cmd.IntVal3);
        FConfig.SaveToFile(FConfigFile);
        PaintBoxUI.Invalidate;
        PushCompanionStateSnapshot;
      end;
    ccEditorTabSave:
      begin
        if ModalActive then Exit;
        if Cmd.StrVal1 = 'add' then
          FConfig.AddTab(Cmd.StrVal2)
        else if (Cmd.StrVal1 = 'rename') and (Cmd.IntVal1 >= 0) and (Cmd.IntVal1 <= High(FConfig.Tabs)) then
          FConfig.Tabs[Cmd.IntVal1].LabelText := Cmd.StrVal2;
        FConfig.SaveToFile(FConfigFile);
        PaintBoxUI.Invalidate;
        PushCompanionStateSnapshot;
      end;
    ccEditorTabDelete:
      begin
        if ModalActive then Exit;
        if (Length(FConfig.Tabs) <= 1) or (Cmd.IntVal1 < 0) or (Cmd.IntVal1 > High(FConfig.Tabs)) then Exit;
        // Clear submenu stack and virtual fav/recent pointers BEFORE freeing the tab
        SetLength(FSubmenuStack, 0);
        SetLength(FFavRecentItems, 0);
        FConfig.RemoveTab(Cmd.IntVal1);
        RebuildFavRecentList;
        if FActiveTabIndex >= GetTotalTabCount then
          FActiveTabIndex := GetTotalTabCount - 1;
        if FActiveTabIndex < 0 then FActiveTabIndex := 0;
        FSelectedTileIndex := 0;
        FScrollRow := 0;
        FAtvScrollY := 0;
        SetLength(FAtvRowScrollX, 0);
        FFocusOnTabs := False;
        SyncFocusForEmptyTab;
        ResetScrollAndFocusAnim(True);
        FConfig.SaveToFile(FConfigFile);
        PaintBoxUI.Invalidate;
        PushCompanionStateSnapshot;
      end;
    ccEditorTabMove:
      begin
        if ModalActive then Exit;
        if (Cmd.IntVal1 < 0) or (Cmd.IntVal1 > High(FConfig.Tabs)) or
           (Cmd.IntVal2 < 0) or (Cmd.IntVal2 > High(FConfig.Tabs)) or
           (Cmd.IntVal1 = Cmd.IntVal2) then Exit;
        FConfig.MoveTab(Cmd.IntVal1, Cmd.IntVal2);
        FoundIdx := ToRealTabIndex(FActiveTabIndex);
        if FoundIdx >= 0 then
        begin
          if FoundIdx = Cmd.IntVal1 then
            FoundIdx := Cmd.IntVal2
          else if (Cmd.IntVal1 < FoundIdx) and (Cmd.IntVal2 >= FoundIdx) then
            Dec(FoundIdx)
          else if (Cmd.IntVal1 > FoundIdx) and (Cmd.IntVal2 <= FoundIdx) then
            Inc(FoundIdx);
          FActiveTabIndex := FoundIdx + Ord(HasFavRecentTab);
        end;
        FConfig.SaveToFile(FConfigFile);
        PaintBoxUI.Invalidate;
        PushCompanionStateSnapshot;
      end;
    ccUploadImage:
      begin
        if ModalActive then Exit;
        if Cmd.StrVal1 = 'wallpaper' then
        begin
          FConfig.Settings.WallpaperPath := Cmd.StrVal2;
          ReloadWallpaper;
          FConfig.SaveToFile(FConfigFile);
          PaintBoxUI.Invalidate;
          PushCompanionStateSnapshot;
        end
        else if (Cmd.StrVal1 = 'cover') and (Cmd.IntVal1 >= 0) and (Cmd.IntVal1 <= High(FConfig.Tabs)) then
        begin
          FoundIdx := -1;
          for I := 0 to High(FConfig.Tabs[Cmd.IntVal1].Items) do
            if FConfig.Tabs[Cmd.IntVal1].Items[I].ID = Cmd.StrVal3 then
            begin
              FoundIdx := I;
              Break;
            end;
          if FoundIdx < 0 then Exit;
          FConfig.Tabs[Cmd.IntVal1].Items[FoundIdx].CoverPath := Cmd.StrVal2;
          FConfig.Tabs[Cmd.IntVal1].Items[FoundIdx].InvalidateCachedIcon;
          FConfig.SaveToFile(FConfigFile);
          PaintBoxUI.Invalidate;
          PushCompanionStateSnapshot;
        end;
      end;
  end;
end;

function TMainForm.WaitForExternalFocusBeforeClose(const APrevWinRef: string; AMaxWaitMs: Integer = 450): Boolean;
var
  DeadlineTick: QWord;
begin
  if APrevWinRef <> '' then
    RestoreExternalForegroundWindow(APrevWinRef);
  {$IFNDEF WINDOWS}
  if IsWaylandSession then SendToBack;
  {$ENDIF}
  DeadlineTick := GetTickCount64 + QWord(AMaxWaitMs);
  Application.ProcessMessages;
  while Active and (WindowState <> wsMinimized) and (GetTickCount64 < DeadlineTick) do
  begin
    Sleep(25);
    Application.ProcessMessages;
  end;
  Result := (not Active) or (WindowState = wsMinimized);
  if Result then
  begin
    Sleep(60);
    Application.ProcessMessages;
    Result := (not Active) or (WindowState = wsMinimized);
  end;
end;

procedure TMainForm.DoKillExternalAppAsync(Data: PtrInt);
var
  ExtRunning: Boolean;
begin
  if Data = 0 then ;
  FKillExternalQueued := False;
  if FLiveTvActive then Exit;
  WaitForExternalFocusBeforeClose('', 450);
  ExtRunning := (Assigned(FRunningProcess) and FRunningProcess.Running) or FRunningSharedPwa or FRunningShellApp;
  if ExtRunning then
    KillRunningExternalApp
  else if (not Active) or (WindowState = wsMinimized) then
  begin
    {$IFNDEF WINDOWS}
    if IsWaylandSession and CloseActiveWaylandForeignToplevel then Exit;
    {$ENDIF}
    if not FInputMgr.InjectCloseActiveWindowCombo(True) then
      SendCloseShortcutFallback(True);
  end;
end;

procedure TMainForm.KillRunningExternalApp;
var
  SigFile, VkSigFile: string;
  {$IFNDEF WINDOWS}
  ClosedShared, UseTabClose, ShortcutSent: Boolean;
  {$ENDIF}
begin
  SigFile := GetKillBrowserSignalFile;
  if FileExists(SigFile) then DeleteFile(SigFile);
  VkSigFile := GetVirtualKeyboardSignalFile;
  if FileExists(VkSigFile) then DeleteFile(VkSigFile);
  if FileExists(GetQuickPanelSignalFile) then DeleteFile(GetQuickPanelSignalFile);

  ProcessMonitorTimer.Enabled := False;
  if FRunningShellApp or FRunningSharedPwa then
  begin
    {$IFDEF WINDOWS}
    if (FTrackedExternalWnd = 0) and HandleAllocated then
      FTrackedExternalWnd := FindNewExternalWindowHandle(PtrUInt(Handle), FPreLaunchWnds);
    if (FTrackedExternalWnd = 0) and HandleAllocated then
      FTrackedExternalWnd := CaptureActiveExternalWindowHandle(PtrUInt(Handle));
    if FTrackedExternalWnd <> 0 then
      CloseExternalWindowHandle(FTrackedExternalWnd)
    else if Assigned(FRunningProcess) and FRunningProcess.Running then
      TerminateExternalProcessTree(FRunningProcess, FRunningCommandLine)
    else if (not Active) or (WindowState = wsMinimized) then
      FInputMgr.InjectCloseActiveWindowCombo(FRunningSharedPwa and (not IsGeckoBrowserCmd(FRunningCommandLine)));
    {$ELSE}
    ClosedShared := False;
    // 1. If the launched browser/app process itself is still alive, terminate it gracefully
    //    (meaning TeleBento spawned this instance rather than handing off to an existing browser).
    if Assigned(FRunningProcess) and FRunningProcess.Running then
    begin
      TerminateExternalProcessTree(FRunningProcess, FRunningCommandLine);
      ClosedShared := True;
    end;
    // 2. On Wayland compositors exposing zwlr_foreign_toplevel_manager_v1 (Umbriel, Niri,
    //    Sway, Hyprland, wlroots), send a native compositor close directly to the active
    //    non-TeleBento window (works for Chromium, Firefox --kiosk, and native apps without
    //    needing /dev/uinput, Ctrl+W, or Alt+F4!).
    if (not ClosedShared) and IsWaylandSession then
      ClosedShared := CloseActiveWaylandForeignToplevel;
    // 3. Fallback on compositors without foreign-toplevel (GNOME/KDE Wayland, X11):
    //    close ONLY the focused external window via Ctrl+W (Chromium --app) or Alt+F4
    //    (Firefox --kiosk / non-PWA). Never inject if TeleBento itself holds focus!
    if not ClosedShared then
    begin
      if (not Active) or (WindowState = wsMinimized) then
      begin
        UseTabClose := FRunningSharedPwa and (not IsGeckoBrowserCmd(FRunningCommandLine));
        ShortcutSent := FInputMgr.InjectCloseActiveWindowCombo(UseTabClose);
        if not ShortcutSent then
          ShortcutSent := SendCloseShortcutFallback(UseTabClose);
        if not ShortcutSent then
          LogDiag('WARN', 'Unable to close shared PWA window automatically on Wayland (no zwlr_foreign_toplevel, /dev/uinput, or compositor close tool available). Enable Isolated Profile on this tile for reliable closing.');
      end
      else
        LogDiag('WARN', 'Skipped close shortcut injection because TeleBento has foreground focus (preventing self-close).');
    end;
    {$ENDIF}
  end
  else
  begin
    // Raise TeleBento fullscreen BEFORE terminating isolated/native apps so the desktop never flashes
    RestoreLauncherToForeground;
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

  if FileExists(GetQuickPanelSignalFile) then
  begin
    OpenQuickPanel(True);
    Exit;
  end;

  NowTick := GetTickCount64;

  // Keep TeleBento fullscreen covering the desktop until the newly launched app actually appears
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

  // Record once TeleBento has left the foreground (especially important on Wayland where we use SendToBack)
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

  // If the user manually brought TeleBento back to the foreground (e.g. via Taskbar / Alt+Tab),
  // immediately restore fullscreen layout and re-enable gamepad/remote control.
  if (not IsExternalOverlayOpen) and
     (not FPendingMinimize) and
     FLauncherLeftForeground and
     (NowTick - FLaunchTick >= 2000) and
     ((FLastOverlayClosedTick = 0) or (NowTick - FLastOverlayClosedTick >= 1200)) and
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

procedure TMainForm.PaintBoxUIMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Integer);
begin
  if Shift = [] then ;
  if (Abs(X - FLastMouseWakePt.X) >= 8) or (Abs(Y - FLastMouseWakePt.Y) >= 8) then
  begin
    FLastMouseWakePt := Point(X, Y);
    NoteUserActivity;
  end;
end;

procedure TMainForm.PaintBoxUIMouseDown(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
var
  W, H, I, Cols, TotalRows, StartX, StartY, TileSz, TileGp, TileW, TileH, ScrollPx, TileTop, RailHitRight: Integer;
  OvlHalfW, OvlHalfH, OvlPad, OvlTopOff, OvlRowStep, OvlRowH: Integer;
  R, BoxR: TRect;
  Placements: TBentoPlacementArray;
  P: TBentoPlacement;
  LayoutModeStr: string;
begin
  if (Button <> mbLeft) and (Button <> mbRight) then Exit;
  if WakeFromIdleDim then Exit;
  W := PaintBoxUI.Width;
  H := PaintBoxUI.Height;

  if FPendingMinimize then
  begin
    if (Button = mbLeft) and (GetTickCount64 - FLaunchTick >= 1500) then
      KillRunningExternalApp;
    Exit;
  end;

  if FShowPowerOverlay then
  begin
    if Button <> mbLeft then Exit;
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

  if FShowContextMenu then
  begin
    if Button <> mbLeft then Exit;
    TotalRows := GetContextMenuCount;
    OvlHalfW := Sc(260);
    OvlPad := Sc(28);
    OvlTopOff := Sc(76);
    OvlRowStep := Sc(54);
    OvlRowH := Sc(46);
    OvlHalfH := (OvlTopOff + TotalRows * OvlRowStep + Sc(18)) div 2;
    BoxR := Rect(W div 2 - OvlHalfW, H div 2 - OvlHalfH, W div 2 + OvlHalfW, H div 2 + OvlHalfH);
    for I := 0 to TotalRows - 1 do
    begin
      R := Rect(BoxR.Left + OvlPad, BoxR.Top + OvlTopOff + I * OvlRowStep, BoxR.Right - OvlPad, BoxR.Top + OvlTopOff + I * OvlRowStep + OvlRowH);
      if PtInRect(R, Point(X, Y)) then
      begin
        FContextSelection := I;
        PlaySfx(uskSelect);
        ExecuteContextChoice(I);
        PaintBoxUI.Invalidate;
        Exit;
      end;
    end;
    if not PtInRect(BoxR, Point(X, Y)) then
    begin
      FShowContextMenu := False;
      PlaySfx(uskBack);
      PaintBoxUI.Invalidate;
    end;
    Exit;
  end;

  if FReorderMode then
  begin
    if Button <> mbLeft then Exit;
    FReorderMode := False;
    PlaySfx(uskBack);
    PaintBoxUI.Invalidate;
    Exit;
  end;

  LayoutModeStr := ActiveLayoutMode;

  // Header Row 1 hit-testing (badges, 3-mode layout switcher pill, Settings, Exit)
  if Y <= Sc(82) then
  begin
    if Button <> mbLeft then Exit;
    if FHasUpdateNotice and PtInRect(FUpdateBadgeRect, Point(X, Y)) then
    begin
      PlaySfx(uskSelect);
      OpenUpdateDialog(False);
      Exit;
    end;
    if FDesignMode and PtInRect(FDesignBadgeRect, Point(X, Y)) then
    begin
      SetDesignMode(False);
      Exit;
    end;
    if PtInRect(FQuickPanelRect, Point(X, Y)) then
    begin
      PlaySfx(uskSelect);
      OpenQuickPanel;
      Exit;
    end;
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
    Exit;
  end;

  // Side Rail mode: left icon rail (auto-expands with labels when focused)
  if LayoutModeStr = 'side-rail' then
  begin
    if FFocusOnTabs then
      RailHitRight := Sc(18) + Sc(252)
    else
      RailHitRight := GetSideRailWidth;
    if X <= RailHitRight then
    begin
      if Button <> mbLeft then Exit;
      for I := 0 to High(FTabRects) do
      begin
        if (FTabRects[I].Right > FTabRects[I].Left) and PtInRect(FTabRects[I], Point(X, Y)) then
        begin
          FActiveTabIndex := I;
          SetLength(FSubmenuStack, 0);
          FFocusOnTabs := False;
          FSelectedTileIndex := 0;
          FScrollRow := 0;
          SyncFocusForEmptyTab;
          ResetScrollAndFocusAnim(True);
          PlaySfx(uskTab);
          PaintBoxUI.Invalidate;
          Exit;
        end;
      end;
      if FDesignMode and (FAddCatRect.Right > FAddCatRect.Left) and PtInRect(FAddCatRect, Point(X, Y)) then
      begin
        PlaySfx(uskSelect);
        CreateNewCategoryPrompt;
        Exit;
      end;
      Exit;
    end;
  end
  else if LayoutModeStr = 'android-tv' then
  begin
    if (FAtvHeroRect.Right > FAtvHeroRect.Left) and PtInRect(FAtvHeroRect, Point(X, Y)) then
    begin
      if Button = mbRight then
      begin
        if (FSelectedTileIndex >= 0) and (FSelectedTileIndex < GetCurrentItemsCount) then
          OpenTileContextMenu;
      end
      else if FDesignMode and (not IsCurrentTabVirtual) and (FSelectedTileIndex = GetCurrentItemsCount) then
      begin
        PlaySfx(uskSelect);
        OpenAddOrEditDialog(False);
      end
      else if (FSelectedTileIndex >= 0) and (FSelectedTileIndex < GetCurrentItemsCount) then
      begin
        PlaySfx(uskSelect);
        LaunchSelected;
      end;
      PaintBoxUI.Invalidate;
      Exit;
    end;

    for I := 0 to High(FAtvCardHits) do
    begin
      if PtInRect(FAtvCardHits[I].Rect, Point(X, Y)) then
      begin
        FActiveTabIndex := FAtvCardHits[I].TabIdx;
        FSelectedTileIndex := FAtvCardHits[I].ItemIdx;
        FFocusOnTabs := False;
        if Button = mbRight then
        begin
          if not FAtvCardHits[I].IsAdd then
            OpenTileContextMenu
          else if FDesignMode then
          begin
            PlaySfx(uskSelect);
            OpenAddOrEditDialog(False);
          end;
        end
        else if FAtvCardHits[I].IsAdd then
        begin
          if FDesignMode then
          begin
            PlaySfx(uskSelect);
            OpenAddOrEditDialog(False);
          end;
        end
        else
        begin
          PlaySfx(uskSelect);
          LaunchSelected;
        end;
        PaintBoxUI.Invalidate;
        Exit;
      end;
    end;
    Exit;
  end
  else if Y <= Sc(144) then
  begin
    if Button <> mbLeft then Exit;
    for I := 0 to High(FTabRects) do
    begin
      if (FTabRects[I].Right > FTabRects[I].Left) and PtInRect(FTabRects[I], Point(X, Y)) then
      begin
        FActiveTabIndex := I;
        SetLength(FSubmenuStack, 0);
        FFocusOnTabs := False;
        FSelectedTileIndex := 0;
        FScrollRow := 0;
        ResetScrollAndFocusAnim(True);
        PlaySfx(uskTab);
        PaintBoxUI.Invalidate;
        Exit;
      end;
    end;

    if FDesignMode and PtInRect(FAddCatRect, Point(X, Y)) then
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
  StartX := GetGridLeftX;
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
      if Button = mbRight then
      begin
        if not P.IsAddTile then
          OpenTileContextMenu
        else if FDesignMode then
        begin
          PlaySfx(uskSelect);
          OpenAddOrEditDialog(False);
        end;
      end
      else if P.IsAddTile then
      begin
        if FDesignMode then
        begin
          PlaySfx(uskSelect);
          OpenAddOrEditDialog(False);
        end;
      end
      else
      begin
        PlaySfx(uskSelect);
        LaunchSelected;
      end;
      PaintBoxUI.Invalidate;
      Exit;
    end;
  end;
end;

procedure TMainForm.DrawSingleTile(aCanvas: TCanvas; const aP: TBentoPlacement; const aBaseR: TRect;
  aIsSelected: Boolean; aTileSz, aTileGp, aIconSz, aTitleFontSz, aIconTopPad, aTitleBottomOff: Integer;
  aFocusCol, aReorderCol: TColor);
var
  R, GlowR, IconR, FavR, StarR: TRect;
  TileW, TileH, BaseW, BaseH, GrowPx, RadTile, RadIcon, FavSz, FavRad, IconX, IconY, EffIconSz, TextX, BorderW, Pad18: Integer;
  Item: TLauncherItem;
  HasCover, IsZoomed: Boolean;
  DisplayTitle, SubStr, GlyphStr: string;
  GlowBaseCol: TColor;
  Pulse: Double;
  GlassBmp: TBitmap;
begin
  BaseW := aBaseR.Right - aBaseR.Left;
  BaseH := aBaseR.Bottom - aBaseR.Top;
  RadTile := GetTileCornerRadius(22, 10);
  if RadTile = 0 then
    RadIcon := 0
  else
  begin
    RadIcon := Sc(20);
    if RadIcon < 8 then RadIcon := 8;
  end;
  Pad18 := Sc(18);

  if aIsSelected and (FFocusZoom > 1.001) then
  begin
    // Constant pixel lift across 1x1, 2x1, 1x2, and 2x2 tiles so larger tiles never overflow the header bar
    GrowPx := Round(Sc(6) * ((FFocusZoom - 1.0) / 0.06));
    if GrowPx > Sc(6) then GrowPx := Sc(6);
    R := Rect(aBaseR.Left - GrowPx, aBaseR.Top - GrowPx, aBaseR.Right + GrowPx, aBaseR.Bottom + GrowPx);
    IsZoomed := GrowPx > 0;
  end
  else
  begin
    R := aBaseR;
    IsZoomed := False;
  end;

  TileW := R.Right - R.Left;
  TileH := R.Bottom - R.Top;

  // Subtle, refined outer glow behind the selected tile
  if aIsSelected then
  begin
    if FReorderMode then GlowBaseCol := aReorderCol else GlowBaseCol := aFocusCol;
    Pulse := 0.5 + 0.5 * Sin(FGlowPhase);
    aCanvas.Brush.Style := bsClear;

    GlowR := Rect(R.Left - Sc(3), R.Top - Sc(3), R.Right + Sc(3), R.Bottom + Sc(3));
    aCanvas.Pen.Color := BlendRgbColor(GlowBaseCol, RGBToColor(14, 14, 20), 0.16 + 0.08 * Pulse);
    aCanvas.Pen.Width := Sc(2);
    if aCanvas.Pen.Width < 1 then aCanvas.Pen.Width := 1;
    if RadTile > 0 then
      aCanvas.RoundRect(GlowR, RadTile + Sc(3), RadTile + Sc(3))
    else
      aCanvas.Rectangle(GlowR);

    GlowR := Rect(R.Left - Sc(1), R.Top - Sc(1), R.Right + Sc(1), R.Bottom + Sc(1));
    aCanvas.Pen.Color := BlendRgbColor(GlowBaseCol, RGBToColor(24, 24, 32), 0.42 + 0.10 * Pulse);
    aCanvas.Pen.Width := 1;
    if RadTile > 0 then
      aCanvas.RoundRect(GlowR, RadTile + Sc(1), RadTile + Sc(1))
    else
      aCanvas.Rectangle(GlowR);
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
    if RadIcon > 0 then
      aCanvas.RoundRect(IconR, RadIcon, RadIcon)
    else
      aCanvas.Rectangle(IconR);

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
      BorderW := Sc(2);
      if BorderW < 2 then BorderW := 2;
      aCanvas.Pen.Width := BorderW;
    end
    else
    begin
      aCanvas.Pen.Color := $52525B;
      aCanvas.Pen.Width := 1;
    end;
    if RadTile > 0 then
      aCanvas.RoundRect(R, RadTile, RadTile)
    else
      aCanvas.Rectangle(R);
    Exit;
  end;

  Item := GetCurrentItem(aP.Index);
  if not Assigned(Item) then Exit;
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

    if (Item.IconPath = 'builtin:livetv') or ((Item.Kind = likLiveTV) and (Trim(Item.IconPath) = '')) then
    begin
      aCanvas.Brush.Style := bsSolid;
      aCanvas.Brush.Color := HexToColorDef(Item.AccentColorHex, aFocusCol);
      aCanvas.Pen.Style := psClear;
      if RadIcon > 0 then aCanvas.RoundRect(IconR, RadIcon, RadIcon) else aCanvas.Rectangle(IconR);
      aCanvas.Pen.Style := psSolid;
      DrawCategoryIconVector(aCanvas, Rect(IconR.Left + Sc(14), IconR.Top + Sc(14), IconR.Right - Sc(14), IconR.Bottom - Sc(14)),
        'streaming', clWhite, Max(2, Sc(3)));
    end
    else if (Item.IconPath <> '') and (Pos('builtin:', Item.IconPath) = 1) then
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
        if RadIcon > 0 then
          aCanvas.RoundRect(IconR, RadIcon, RadIcon)
        else
          aCanvas.Rectangle(IconR);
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

  // Discreet golden star badge on top-right of pinned Favorite tiles
  if Item.IsFavorite then
  begin
    FavSz := Sc(28);
    if FavSz < 20 then FavSz := 20;
    FavR := Rect(R.Right - FavSz - Sc(10), R.Top + Sc(10), R.Right - Sc(10), R.Top + Sc(10) + FavSz);
    if RadTile > 0 then FavRad := Sc(8) else FavRad := 0;
    aCanvas.Brush.Style := bsSolid;
    aCanvas.Brush.Color := RGBToColor(14, 16, 24);
    aCanvas.Pen.Color := RGBToColor(250, 204, 21);
    aCanvas.Pen.Width := 1;
    if FavRad > 0 then
      aCanvas.RoundRect(FavR, FavRad, FavRad)
    else
      aCanvas.Rectangle(FavR);
    StarR := Rect(FavR.Left + Sc(5), FavR.Top + Sc(5), FavR.Right - Sc(5), FavR.Bottom - Sc(5));
    DrawCategoryIconVector(aCanvas, StarR, 'favorites', RGBToColor(250, 204, 21), 2);
  end;

  // Tile title (and subtitle on wide/large/fixed-1.5x cover tiles)
  if (aP.ColSpan >= 2) and (aP.RowSpan >= 2) then
    aCanvas.Font.Size := aTitleFontSz + Round(4 * GetUiScale)
  else if IsFavRecentFixedTileGrid then
    aCanvas.Font.Size := aTitleFontSz + Round(2 * GetUiScale)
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
    if ((aP.ColSpan >= 2) or (aP.RowSpan >= 2) or IsFavRecentFixedTileGrid) and (Trim(Item.Subtitle) <> '') then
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

  // Tile border (slim accent focus ring / amber reorder ring / subtle resting border)
  aCanvas.Brush.Style := bsClear;
  if aIsSelected then
  begin
    if FReorderMode then
      aCanvas.Pen.Color := aReorderCol
    else
      aCanvas.Pen.Color := aFocusCol;
    BorderW := Sc(2);
    if BorderW < 2 then BorderW := 2;
    aCanvas.Pen.Width := BorderW;
  end
  else
  begin
    aCanvas.Pen.Color := $52525B;
    aCanvas.Pen.Width := 1;
  end;
  if RadTile > 0 then
    aCanvas.RoundRect(R, RadTile, RadTile)
  else
    aCanvas.Rectangle(R);
end;

procedure TMainForm.PaintSideRail(aCanvas: TCanvas; aW, aH: Integer; aFocusCol, aReorderCol: TColor);
var
  RailW, PanelW, PanelL, PanelT, PanelR, PanelB, RadPanel, RadRow: Integer;
  IsExpanded: Boolean;
  I, TabCount, RowH, RowGap, StartY, AvailH, VisRows, FirstIdx, LastIdx, CurY: Integer;
  PanelRect, RowR, IconR: TRect;
  LabelStr, CountStr: string;
  IconSz, IconStroke: Integer;
  IsActive: Boolean;
  IconCol, TextCol: TColor;
begin
  RailW := GetSideRailWidth;
  if RailW <= 0 then Exit;
  // Auto-expand to show category labels only when the user enters the Side Rail;
  // when unfocused, stay icon-only with the active category clearly highlighted.
  IsExpanded := FFocusOnTabs;

  PanelL := Sc(18);
  PanelT := Sc(86);
  if IsExpanded then
    PanelW := Sc(252)
  else
    PanelW := RailW - Sc(16);
  PanelR := PanelL + PanelW;
  PanelB := aH - Sc(62);
  PanelRect := Rect(PanelL, PanelT, PanelR, PanelB);
  RadPanel := Sc(18);
  if RadPanel < 10 then RadPanel := 10;
  RadRow := Sc(12);
  if RadRow < 6 then RadRow := 6;

  // Draw stronger dark glass backdrop when expanded over the left edge of the Bento grid
  aCanvas.StretchDraw(PanelRect, FOverlayGlass);
  if IsExpanded then
    aCanvas.StretchDraw(PanelRect, FOverlayGlass);
  aCanvas.Brush.Style := bsClear;
  if IsExpanded then
  begin
    aCanvas.Pen.Color := aFocusCol;
    aCanvas.Pen.Width := Sc(2);
    if aCanvas.Pen.Width < 2 then aCanvas.Pen.Width := 2;
  end
  else
  begin
    aCanvas.Pen.Color := $3F3F46;
    aCanvas.Pen.Width := 1;
  end;
  aCanvas.RoundRect(PanelRect, RadPanel, RadPanel);
  aCanvas.Pen.Width := 1;

  TabCount := GetTotalTabCount;
  SetLength(FTabRects, TabCount);
  for I := 0 to TabCount - 1 do
    FTabRects[I] := Rect(0, 0, 0, 0);

  RowH := Sc(54);
  RowGap := Sc(8);
  StartY := PanelT + Sc(14);
  AvailH := (PanelB - Sc(14)) - StartY;
  if IsExpanded and FDesignMode then AvailH := AvailH - (RowH + RowGap);
  if AvailH < RowH then AvailH := RowH;

  VisRows := (AvailH + RowGap) div (RowH + RowGap);
  if VisRows < 1 then VisRows := 1;

  FirstIdx := 0;
  LastIdx := TabCount - 1;
  if TabCount > VisRows then
  begin
    FirstIdx := FActiveTabIndex - (VisRows div 2);
    if FirstIdx < 0 then FirstIdx := 0;
    if FirstIdx + VisRows > TabCount then FirstIdx := TabCount - VisRows;
    LastIdx := FirstIdx + VisRows - 1;
  end;

  IconSz := Sc(22);
  if IconSz < 16 then IconSz := 16;
  IconStroke := Sc(2);
  if IconStroke < 2 then IconStroke := 2;

  CurY := StartY;
  for I := FirstIdx to LastIdx do
  begin
    RowR := Rect(PanelL + Sc(8), CurY, PanelR - Sc(8), CurY + RowH);
    FTabRects[I] := RowR;
    IsActive := (I = FActiveTabIndex);

    if IsActive then
    begin
      aCanvas.Brush.Style := bsSolid;
      aCanvas.Brush.Color := BlendRgbColor(aFocusCol, RGBToColor(20, 20, 26), 0.28);
      aCanvas.Pen.Style := psClear;
      aCanvas.RoundRect(RowR, RadRow, RadRow);
      aCanvas.Pen.Style := psSolid;

      // Crisp left vertical accent indicator for active category
      aCanvas.Brush.Color := aFocusCol;
      aCanvas.Pen.Style := psClear;
      aCanvas.RoundRect(RowR.Left + Sc(3), RowR.Top + Sc(10), RowR.Left + Sc(8), RowR.Bottom - Sc(10), 2, 2);
      aCanvas.Pen.Style := psSolid;

      // Highlighted outline (strongest when focused, subtle accent ring when collapsed)
      aCanvas.Brush.Style := bsClear;
      if IsExpanded and FReorderMode then
        aCanvas.Pen.Color := aReorderCol
      else
        aCanvas.Pen.Color := aFocusCol;
      aCanvas.Pen.Width := Sc(2);
      if aCanvas.Pen.Width < 2 then aCanvas.Pen.Width := 2;
      aCanvas.RoundRect(RowR, RadRow, RadRow);
      aCanvas.Pen.Width := 1;

      IconCol := aFocusCol;
      TextCol := clWhite;
    end
    else
    begin
      if IsFavRecentTabIndex(I) then
        IconCol := RGBToColor(250, 204, 21)
      else
        IconCol := $A1A1AA;
      TextCol := $D4D4D8;
    end;

    if not IsExpanded then
    begin
      // Collapsed state: category icons ONLY
      IconR := Rect(
        RowR.Left + ((RowR.Right - RowR.Left) - IconSz) div 2,
        RowR.Top + (RowH - IconSz) div 2,
        RowR.Left + ((RowR.Right - RowR.Left) + IconSz) div 2,
        RowR.Top + (RowH + IconSz) div 2
      );
      DrawCategoryIconVector(aCanvas, IconR, GetTabIconId(I), IconCol, IconStroke);
    end
    else
    begin
      // Expanded state: category icon + label + item count
      IconR := Rect(
        RowR.Left + Sc(16),
        RowR.Top + (RowH - IconSz) div 2,
        RowR.Left + Sc(16) + IconSz,
        RowR.Top + (RowH + IconSz) div 2
      );
      DrawCategoryIconVector(aCanvas, IconR, GetTabIconId(I), IconCol, IconStroke);

      aCanvas.Font.Name := 'Outfit';
      aCanvas.Font.Size := ScF(13);
      aCanvas.Font.Style := [fsBold];
      CountStr := IntToStr(GetTabItemsCount(I));
      LabelStr := GetTabDisplayLabel(I);
      while (Length(LabelStr) > 3) and
            (aCanvas.TextWidth(LabelStr + '...') > (RowR.Right - IconR.Right - Sc(44))) do
        Delete(LabelStr, Length(LabelStr), 1);
      if LabelStr <> GetTabDisplayLabel(I) then
        LabelStr := LabelStr + '...';

      DrawOutlinedText(
        aCanvas,
        IconR.Right + Sc(12),
        RowR.Top + (RowH - aCanvas.TextHeight(LabelStr)) div 2,
        LabelStr,
        TextCol
      );

      aCanvas.Font.Size := ScF(10);
      aCanvas.Font.Style := [fsBold];
      DrawOutlinedText(
        aCanvas,
        RowR.Right - Sc(14) - aCanvas.TextWidth(CountStr),
        RowR.Top + (RowH - aCanvas.TextHeight(CountStr)) div 2,
        CountStr,
        $A1A1AA
      );
    end;

    CurY := CurY + RowH + RowGap;
  end;

  if IsExpanded and FDesignMode then
  begin
    FAddCatRect := Rect(PanelL + Sc(8), CurY, PanelR - Sc(8), CurY + Sc(44));
    if FAddCatRect.Bottom > PanelB - Sc(12) then
      FAddCatRect := Rect(PanelL + Sc(8), PanelB - Sc(56), PanelR - Sc(8), PanelB - Sc(12));
    aCanvas.StretchDraw(FAddCatRect, FTopBtnGlass);
    aCanvas.Brush.Style := bsClear;
    aCanvas.Pen.Color := $52525B;
    aCanvas.Pen.Width := 1;
    aCanvas.RoundRect(FAddCatRect, RadRow, RadRow);
    aCanvas.Font.Name := 'Outfit';
    aCanvas.Font.Size := ScF(12);
    aCanvas.Font.Style := [fsBold];
    LabelStr := I18n.T('main.addCategory');
    DrawOutlinedText(
      aCanvas,
      FAddCatRect.Left + ((FAddCatRect.Right - FAddCatRect.Left) - aCanvas.TextWidth(LabelStr)) div 2,
      FAddCatRect.Top + ((FAddCatRect.Bottom - FAddCatRect.Top) - aCanvas.TextHeight(LabelStr)) div 2,
      LabelStr,
      clWhite
    );
  end;
end;

procedure TMainForm.PaintAndroidTvLayout(aCanvas: TCanvas; aW, aH: Integer; aFocusCol, aReorderCol: TColor);
var
  MarginX, HeroTop, HeroBot, HeroH, RadHero, RadCard, RadIcon, FavSz, FavRad: Integer;
  RailsTop, RailsBot, RowH, RowHeaderH, CardW, CardH, CardGap: Integer;
  I, J, K, TotalTabs, TabItemCnt, VisRowCount, ActiveVisRow, TargetY, MaxScrollY: Integer;
  RowY, CardsY, CardX, RowCount, HitCount, EffIconSz, IconStroke: Integer;
  HeroItem, CardItem: TLauncherItem;
  HeroR, HeroArtR, BadgeR, BadgeIconR, CtaR, CardR, IconR, HeaderIconR, FavR, StarR: TRect;
  VisTabs: array of Integer;
  BadgeStr, HeroTitle, HeroSub, CtaStr, RowLabel, CardTitle, GlyphStr: string;
  IsActiveRow, IsFocusedCard, HasCover: Boolean;
  CardBorderCol: TColor;
begin
  SetLength(FAtvCardHits, 0);
  MarginX := GetGridStartX;
  RadHero := Sc(22);
  if RadHero < 10 then RadHero := 10;
  RadCard := GetTileCornerRadius(16, 8);
  if RadCard = 0 then
    RadIcon := 0
  else
  begin
    RadIcon := Sc(14);
    if RadIcon < 6 then RadIcon := 6;
  end;
  IconStroke := Sc(2);
  if IconStroke < 2 then IconStroke := 2;

  CardW := Sc(248);
  CardH := Sc(138);
  CardGap := Sc(18);

  TotalTabs := GetTotalTabCount;
  if TotalTabs = 0 then Exit;
  if (FActiveTabIndex < 0) or (FActiveTabIndex >= TotalTabs) then
    FActiveTabIndex := 0;

  HeroItem := nil;
  if (FSelectedTileIndex >= 0) and (FSelectedTileIndex < GetTabItemsCount(FActiveTabIndex)) then
    HeroItem := GetTabItem(FActiveTabIndex, FSelectedTileIndex);

  HeroTop := Sc(86);
  HeroH := Sc(212);
  HeroBot := HeroTop + HeroH;
  HeroR := Rect(MarginX, HeroTop, aW - MarginX, HeroBot);
  FAtvHeroRect := HeroR;

  aCanvas.StretchDraw(HeroR, FOverlayGlass);
  aCanvas.Brush.Style := bsClear;
  aCanvas.Pen.Color := BlendRgbColor(aFocusCol, $52525B, 0.45);
  aCanvas.Pen.Width := Sc(2);
  if aCanvas.Pen.Width < 1 then aCanvas.Pen.Width := 1;
  aCanvas.RoundRect(HeroR, RadHero, RadHero);
  aCanvas.Pen.Width := 1;

  HeroArtR := Rect(HeroR.Right - Sc(340), HeroR.Top + Sc(16), HeroR.Right - Sc(16), HeroR.Bottom - Sc(16));
  if HeroArtR.Left > HeroR.Left + Sc(360) then
  begin
    if Assigned(HeroItem) and (Trim(HeroItem.CoverPath) <> '') then
    begin
      if (not HeroItem.CoverLoadTried) or (HeroItem.CachedCoverPath <> HeroItem.CoverPath) or
         (HeroItem.CachedCoverW <> CardW) or (HeroItem.CachedCoverH <> CardH) then
      begin
        FreeAndNil(HeroItem.CachedCoverBitmap);
        HeroItem.CachedCoverPath := HeroItem.CoverPath;
        HeroItem.CachedCoverW := CardW;
        HeroItem.CachedCoverH := CardH;
        HeroItem.CoverLoadTried := True;
        HeroItem.CachedCoverBitmap := LoadCoverToBitmap(HeroItem.CoverPath, CardW, CardH, RadCard, True);
      end;
      if Assigned(HeroItem.CachedCoverBitmap) then
        aCanvas.StretchDraw(HeroArtR, HeroItem.CachedCoverBitmap);
    end
    else if Assigned(HeroItem) then
    begin
      aCanvas.StretchDraw(HeroArtR, FTileGlass2x1);
      EffIconSz := Sc(84);
      IconR := Rect(
        HeroArtR.Left + ((HeroArtR.Right - HeroArtR.Left) - EffIconSz) div 2,
        HeroArtR.Top + ((HeroArtR.Bottom - HeroArtR.Top) - EffIconSz) div 2,
        HeroArtR.Left + ((HeroArtR.Right - HeroArtR.Left) + EffIconSz) div 2,
        HeroArtR.Top + ((HeroArtR.Bottom - HeroArtR.Top) + EffIconSz) div 2
      );
      if (HeroItem.IconPath = 'builtin:livetv') or ((HeroItem.Kind = likLiveTV) and (Trim(HeroItem.IconPath) = '')) then
      begin
        aCanvas.Brush.Style := bsSolid;
        aCanvas.Brush.Color := HexToColorDef(HeroItem.AccentColorHex, aFocusCol);
        aCanvas.Pen.Style := psClear;
        if RadIcon > 0 then aCanvas.RoundRect(IconR, RadIcon, RadIcon) else aCanvas.Rectangle(IconR);
        aCanvas.Pen.Style := psSolid;
        DrawCategoryIconVector(aCanvas, Rect(IconR.Left + Sc(12), IconR.Top + Sc(12), IconR.Right - Sc(12), IconR.Bottom - Sc(12)),
          'streaming', clWhite, Max(2, Sc(3)));
      end
      else if (HeroItem.IconPath <> '') and (Pos('builtin:', HeroItem.IconPath) = 1) then
        DrawFolderCategoryIcon(aCanvas, IconR, HeroItem.IconPath, HexToColorDef(HeroItem.AccentColorHex, aFocusCol))
      else
      begin
        if (HeroItem.IconPath <> '') and
           ((not HeroItem.IconLoadTried) or (HeroItem.CachedIconPath <> HeroItem.IconPath) or (HeroItem.CachedIconSize <> Sc(60))) then
        begin
          FreeAndNil(HeroItem.CachedBitmap);
          HeroItem.CachedIconPath := HeroItem.IconPath;
          HeroItem.CachedIconSize := Sc(60);
          HeroItem.IconLoadTried := True;
          HeroItem.CachedBitmap := LoadAppIconToBitmap(HeroItem.IconPath, Sc(60));
        end;
        if Assigned(HeroItem.CachedBitmap) then
          aCanvas.StretchDraw(IconR, HeroItem.CachedBitmap)
        else if HeroItem.Kind = likSubmenu then
          DrawFolderCategoryIcon(aCanvas, IconR, 'builtin:folder', HexToColorDef(HeroItem.AccentColorHex, aFocusCol))
        else
        begin
          aCanvas.Brush.Style := bsSolid;
          aCanvas.Brush.Color := HexToColorDef(HeroItem.AccentColorHex, aFocusCol);
          aCanvas.Pen.Style := psClear;
          if RadIcon > 0 then
            aCanvas.RoundRect(IconR, RadIcon, RadIcon)
          else
            aCanvas.Rectangle(IconR);
          aCanvas.Pen.Style := psSolid;
          aCanvas.Font.Size := ScF(28);
          aCanvas.Font.Style := [fsBold];
          if Length(HeroItem.Title) > 0 then GlyphStr := UpperCase(Copy(HeroItem.Title, 1, 1)) else GlyphStr := 'A';
          DrawOutlinedText(aCanvas, IconR.Left + (EffIconSz - aCanvas.TextWidth(GlyphStr)) div 2,
            IconR.Top + (EffIconSz - aCanvas.TextHeight(GlyphStr)) div 2, GlyphStr, clWhite);
        end;
      end;
      aCanvas.Brush.Style := bsClear;
      aCanvas.Pen.Color := $3F3F46;
      aCanvas.Pen.Width := 1;
      if RadCard > 0 then
        aCanvas.RoundRect(HeroArtR, RadCard, RadCard)
      else
        aCanvas.Rectangle(HeroArtR);
    end;
  end;

  aCanvas.Font.Name := 'Outfit';
  aCanvas.Font.Size := ScF(11);
  aCanvas.Font.Style := [fsBold];
  BadgeStr := UpperCase(GetTabDisplayLabel(FActiveTabIndex));
  BadgeR := Rect(HeroR.Left + Sc(28), HeroR.Top + Sc(22), HeroR.Left + Sc(64) + aCanvas.TextWidth(BadgeStr) + Sc(16), HeroR.Top + Sc(52));
  aCanvas.Brush.Style := bsSolid;
  aCanvas.Brush.Color := BlendRgbColor(aFocusCol, RGBToColor(16, 16, 22), 0.22);
  aCanvas.Pen.Color := aFocusCol;
  aCanvas.Pen.Width := 1;
  aCanvas.RoundRect(BadgeR, Sc(8), Sc(8));
  BadgeIconR := Rect(BadgeR.Left + Sc(10), BadgeR.Top + Sc(6), BadgeR.Left + Sc(28), BadgeR.Top + Sc(24));
  DrawCategoryIconVector(aCanvas, BadgeIconR, GetTabIconId(FActiveTabIndex), aFocusCol, IconStroke);
  DrawOutlinedText(aCanvas, BadgeIconR.Right + Sc(8),
    BadgeR.Top + ((BadgeR.Bottom - BadgeR.Top) - aCanvas.TextHeight(BadgeStr)) div 2, BadgeStr, clWhite);

  if Assigned(HeroItem) then
  begin
    HeroTitle := HeroItem.Title;
    HeroSub := Trim(HeroItem.Subtitle);
    if HeroSub = '' then
    begin
      if HeroItem.Kind = likSubmenu then
        HeroSub := I18n.Fmt('layout.heroFolderSubtitle', ['count', IntToStr(Length(HeroItem.Children))])
      else if HeroItem.Kind = likPwa then
        HeroSub := HeroItem.PwaURL
      else
        HeroSub := GetTabDisplayLabel(FActiveTabIndex);
    end;
    if HeroItem.Kind = likSubmenu then
      CtaStr := I18n.T('layout.heroOpenFolder')
    else
      CtaStr := I18n.T('layout.heroLaunch');
  end
  else
  begin
    HeroTitle := GetTabDisplayLabel(FActiveTabIndex);
    if IsFavRecentTabIndex(FActiveTabIndex) then
      HeroSub := I18n.T('main.favRecentEmptyHint')
    else
      HeroSub := I18n.T('main.emptyCategoryHint');
    CtaStr := I18n.T('main.addApp');
  end;

  aCanvas.Font.Name := 'Outfit';
  aCanvas.Font.Size := ScF(26);
  aCanvas.Font.Style := [fsBold];
  DrawOutlinedText(aCanvas, HeroR.Left + Sc(28), HeroR.Top + Sc(64), HeroTitle, clWhite);

  aCanvas.Font.Name := 'Segoe UI';
  aCanvas.Font.Size := ScF(13);
  aCanvas.Font.Style := [];
  while (Length(HeroSub) > 4) and (aCanvas.TextWidth(HeroSub + '...') > (HeroArtR.Left - HeroR.Left - Sc(54))) do
    Delete(HeroSub, Length(HeroSub), 1);
  DrawOutlinedText(aCanvas, HeroR.Left + Sc(28), HeroR.Top + Sc(114), HeroSub, $D4D4D8);

  if Assigned(HeroItem) or (not IsFavRecentTabIndex(FActiveTabIndex)) then
  begin
    aCanvas.Font.Name := 'Outfit';
    aCanvas.Font.Size := ScF(12);
    aCanvas.Font.Style := [fsBold];
    CtaR := Rect(HeroR.Left + Sc(28), HeroR.Bottom - Sc(56), HeroR.Left + Sc(28) + aCanvas.TextWidth(CtaStr) + Sc(34), HeroR.Bottom - Sc(20));
    aCanvas.Brush.Style := bsSolid;
    aCanvas.Brush.Color := aFocusCol;
    aCanvas.Pen.Style := psClear;
    aCanvas.RoundRect(CtaR, Sc(10), Sc(10));
    aCanvas.Pen.Style := psSolid;
    DrawOutlinedText(aCanvas, CtaR.Left + ((CtaR.Right - CtaR.Left) - aCanvas.TextWidth(CtaStr)) div 2,
      CtaR.Top + ((CtaR.Bottom - CtaR.Top) - aCanvas.TextHeight(CtaStr)) div 2, CtaStr, clWhite);
  end;

  RailsTop := HeroBot + Sc(22);
  RailsBot := aH - Sc(56);
  RowHeaderH := Sc(34);
  RowH := RowHeaderH + CardH + Sc(22);

  SetLength(VisTabs, 0);
  for I := 0 to TotalTabs - 1 do
  begin
    if (FDesignMode and (not IsFavRecentTabIndex(I))) or (GetTabItemsCount(I) > 0) or (I = FActiveTabIndex) then
    begin
      VisRowCount := Length(VisTabs);
      SetLength(VisTabs, VisRowCount + 1);
      VisTabs[VisRowCount] := I;
    end;
  end;
  if Length(VisTabs) = 0 then Exit;

  if Length(FAtvRowScrollX) <> TotalTabs then
  begin
    SetLength(FAtvRowScrollX, TotalTabs);
    for I := 0 to High(FAtvRowScrollX) do FAtvRowScrollX[I] := 0;
  end;

  ActiveVisRow := 0;
  for I := 0 to High(VisTabs) do
    if VisTabs[I] = FActiveTabIndex then
    begin
      ActiveVisRow := I;
      Break;
    end;

  TargetY := ActiveVisRow * RowH;
  if TargetY < FAtvScrollY then
    FAtvScrollY := TargetY
  else if TargetY + RowH > FAtvScrollY + (RailsBot - RailsTop) then
    FAtvScrollY := TargetY + RowH - (RailsBot - RailsTop);
  MaxScrollY := Length(VisTabs) * RowH - (RailsBot - RailsTop);
  if MaxScrollY < 0 then MaxScrollY := 0;
  if FAtvScrollY > MaxScrollY then FAtvScrollY := MaxScrollY;
  if FAtvScrollY < 0 then FAtvScrollY := 0;

  aCanvas.ClipRect := Rect(0, RailsTop - Sc(6), aW, RailsBot);
  aCanvas.Clipping := True;

  for K := 0 to High(VisTabs) do
  begin
    I := VisTabs[K];
    TabItemCnt := GetTabItemsCount(I);
    RowY := RailsTop + K * RowH - FAtvScrollY;
    if (RowY + RowH < RailsTop - Sc(10)) or (RowY > RailsBot + Sc(10)) then
      Continue;

    IsActiveRow := (I = FActiveTabIndex);

    HeaderIconR := Rect(MarginX, RowY + Sc(4), MarginX + Sc(20), RowY + Sc(24));
    if IsActiveRow then
      DrawCategoryIconVector(aCanvas, HeaderIconR, GetTabIconId(I), aFocusCol, IconStroke)
    else if IsFavRecentTabIndex(I) then
      DrawCategoryIconVector(aCanvas, HeaderIconR, GetTabIconId(I), RGBToColor(250, 204, 21), IconStroke)
    else
      DrawCategoryIconVector(aCanvas, HeaderIconR, GetTabIconId(I), $A1A1AA, IconStroke);

    aCanvas.Font.Name := 'Outfit';
    aCanvas.Font.Size := ScF(15);
    aCanvas.Font.Style := [fsBold];
    RowLabel := GetTabDisplayLabel(I) + '  (' + IntToStr(TabItemCnt) + ')';
    if IsActiveRow then
      DrawOutlinedText(aCanvas, HeaderIconR.Right + Sc(10), RowY + Sc(1), RowLabel, clWhite)
    else
      DrawOutlinedText(aCanvas, HeaderIconR.Right + Sc(10), RowY + Sc(1), RowLabel, $D4D4D8);

    RowCount := TabItemCnt;
    if FDesignMode and (not IsFavRecentTabIndex(I)) then Inc(RowCount);

    if IsActiveRow and (RowCount > 0) then
    begin
      if FSelectedTileIndex < 0 then FSelectedTileIndex := 0;
      if FSelectedTileIndex >= RowCount then FSelectedTileIndex := RowCount - 1;
      CardX := FSelectedTileIndex * (CardW + CardGap);
      if CardX < FAtvRowScrollX[I] then
        FAtvRowScrollX[I] := CardX
      else if CardX + CardW > FAtvRowScrollX[I] + (aW - MarginX * 2) then
        FAtvRowScrollX[I] := CardX + CardW - (aW - MarginX * 2);
      if FAtvRowScrollX[I] < 0 then FAtvRowScrollX[I] := 0;
    end;

    CardsY := RowY + RowHeaderH;
    for J := 0 to RowCount - 1 do
    begin
      CardX := MarginX + J * (CardW + CardGap) - FAtvRowScrollX[I];
      if (CardX + CardW < MarginX - Sc(24)) or (CardX > aW - MarginX + Sc(24)) then
        Continue;

      CardR := Rect(CardX, CardsY, CardX + CardW, CardsY + CardH);
      IsFocusedCard := IsActiveRow and (J = FSelectedTileIndex);
      if IsFocusedCard then
        CardR := Rect(CardR.Left - Sc(3), CardR.Top - Sc(3), CardR.Right + Sc(3), CardR.Bottom + Sc(3));

      HitCount := Length(FAtvCardHits);
      SetLength(FAtvCardHits, HitCount + 1);
      FAtvCardHits[HitCount].TabIdx := I;
      FAtvCardHits[HitCount].ItemIdx := J;
      FAtvCardHits[HitCount].IsAdd := (J >= TabItemCnt);
      FAtvCardHits[HitCount].Rect := CardR;

      if J >= TabItemCnt then
      begin
        aCanvas.StretchDraw(CardR, FTileGlass2x1);
        aCanvas.Font.Name := 'Outfit';
        aCanvas.Font.Size := ScF(24);
        aCanvas.Font.Style := [fsBold];
        DrawOutlinedText(aCanvas, CardR.Left + ((CardR.Right - CardR.Left) - aCanvas.TextWidth('+')) div 2,
          CardR.Top + Sc(28), '+', clWhite);
        aCanvas.Font.Size := ScF(12);
        CardTitle := I18n.T('main.addApp');
        DrawOutlinedText(aCanvas, CardR.Left + ((CardR.Right - CardR.Left) - aCanvas.TextWidth(CardTitle)) div 2,
          CardR.Bottom - Sc(34), CardTitle, $D4D4D8);
      end
      else
      begin
        CardItem := GetTabItem(I, J);
        if not Assigned(CardItem) then Continue;
        HasCover := False;
        if Trim(CardItem.CoverPath) <> '' then
        begin
          if (not CardItem.CoverLoadTried) or (CardItem.CachedCoverPath <> CardItem.CoverPath) or
             (CardItem.CachedCoverW <> CardW) or (CardItem.CachedCoverH <> CardH) then
          begin
            FreeAndNil(CardItem.CachedCoverBitmap);
            CardItem.CachedCoverPath := CardItem.CoverPath;
            CardItem.CachedCoverW := CardW;
            CardItem.CachedCoverH := CardH;
            CardItem.CoverLoadTried := True;
            CardItem.CachedCoverBitmap := LoadCoverToBitmap(CardItem.CoverPath, CardW, CardH, RadCard, True);
          end;
          HasCover := Assigned(CardItem.CachedCoverBitmap);
        end;

        if HasCover then
          aCanvas.StretchDraw(CardR, CardItem.CachedCoverBitmap)
        else
        begin
          aCanvas.StretchDraw(CardR, FTileGlass2x1);
          EffIconSz := Sc(60);
          IconR := Rect(
            CardR.Left + ((CardR.Right - CardR.Left) - EffIconSz) div 2,
            CardR.Top + Sc(18),
            CardR.Left + ((CardR.Right - CardR.Left) + EffIconSz) div 2,
            CardR.Top + Sc(18) + EffIconSz
          );
          if (CardItem.IconPath = 'builtin:livetv') or ((CardItem.Kind = likLiveTV) and (Trim(CardItem.IconPath) = '')) then
          begin
            aCanvas.Brush.Style := bsSolid;
            aCanvas.Brush.Color := HexToColorDef(CardItem.AccentColorHex, aFocusCol);
            aCanvas.Pen.Style := psClear;
            if RadIcon > 0 then aCanvas.RoundRect(IconR, RadIcon, RadIcon) else aCanvas.Rectangle(IconR);
            aCanvas.Pen.Style := psSolid;
            DrawCategoryIconVector(aCanvas, Rect(IconR.Left + Sc(10), IconR.Top + Sc(10), IconR.Right - Sc(10), IconR.Bottom - Sc(10)),
              'streaming', clWhite, Max(2, Sc(2)));
          end
          else if (CardItem.IconPath <> '') and (Pos('builtin:', CardItem.IconPath) = 1) then
            DrawFolderCategoryIcon(aCanvas, IconR, CardItem.IconPath, HexToColorDef(CardItem.AccentColorHex, aFocusCol))
          else
          begin
            if (CardItem.IconPath <> '') and
               ((not CardItem.IconLoadTried) or (CardItem.CachedIconPath <> CardItem.IconPath) or (CardItem.CachedIconSize <> EffIconSz)) then
            begin
              FreeAndNil(CardItem.CachedBitmap);
              CardItem.CachedIconPath := CardItem.IconPath;
              CardItem.CachedIconSize := EffIconSz;
              CardItem.IconLoadTried := True;
              CardItem.CachedBitmap := LoadAppIconToBitmap(CardItem.IconPath, EffIconSz);
            end;
            if Assigned(CardItem.CachedBitmap) then
              aCanvas.Draw(IconR.Left, IconR.Top, CardItem.CachedBitmap)
            else if CardItem.Kind = likSubmenu then
              DrawFolderCategoryIcon(aCanvas, IconR, 'builtin:folder', HexToColorDef(CardItem.AccentColorHex, aFocusCol))
            else
            begin
              aCanvas.Brush.Style := bsSolid;
              aCanvas.Brush.Color := HexToColorDef(CardItem.AccentColorHex, aFocusCol);
              aCanvas.Pen.Style := psClear;
              if RadIcon > 0 then
                aCanvas.RoundRect(IconR, RadIcon, RadIcon)
              else
                aCanvas.Rectangle(IconR);
              aCanvas.Pen.Style := psSolid;
              aCanvas.Font.Size := ScF(22);
              aCanvas.Font.Style := [fsBold];
              if Length(CardItem.Title) > 0 then GlyphStr := UpperCase(Copy(CardItem.Title, 1, 1)) else GlyphStr := 'A';
              DrawOutlinedText(aCanvas, IconR.Left + (EffIconSz - aCanvas.TextWidth(GlyphStr)) div 2,
                IconR.Top + (EffIconSz - aCanvas.TextHeight(GlyphStr)) div 2, GlyphStr, clWhite);
            end;
          end;
        end;

        if CardItem.IsFavorite then
        begin
          FavSz := Sc(24);
          if FavSz < 18 then FavSz := 18;
          FavR := Rect(CardR.Right - FavSz - Sc(8), CardR.Top + Sc(8), CardR.Right - Sc(8), CardR.Top + Sc(8) + FavSz);
          if RadCard > 0 then FavRad := Sc(6) else FavRad := 0;
          aCanvas.Brush.Style := bsSolid;
          aCanvas.Brush.Color := RGBToColor(14, 16, 24);
          aCanvas.Pen.Color := RGBToColor(250, 204, 21);
          aCanvas.Pen.Width := 1;
          if FavRad > 0 then
            aCanvas.RoundRect(FavR, FavRad, FavRad)
          else
            aCanvas.Rectangle(FavR);
          StarR := Rect(FavR.Left + Sc(4), FavR.Top + Sc(4), FavR.Right - Sc(4), FavR.Bottom - Sc(4));
          DrawCategoryIconVector(aCanvas, StarR, 'favorites', RGBToColor(250, 204, 21), 2);
        end;

        aCanvas.Font.Name := 'Outfit';
        aCanvas.Font.Size := ScF(13);
        aCanvas.Font.Style := [fsBold];
        CardTitle := CardItem.Title;
        while (Length(CardTitle) > 3) and (aCanvas.TextWidth(CardTitle + '...') > (CardR.Right - CardR.Left - Sc(24))) do
          Delete(CardTitle, Length(CardTitle), 1);
        if CardTitle <> CardItem.Title then CardTitle := CardTitle + '...';
        DrawOutlinedText(aCanvas, CardR.Left + Sc(12), CardR.Bottom - Sc(30), CardTitle, clWhite);
      end;

      aCanvas.Brush.Style := bsClear;
      if IsFocusedCard then
      begin
        if FReorderMode then CardBorderCol := aReorderCol else CardBorderCol := aFocusCol;
        aCanvas.Pen.Color := CardBorderCol;
        aCanvas.Pen.Width := Sc(3);
        if aCanvas.Pen.Width < 2 then aCanvas.Pen.Width := 2;
      end
      else
      begin
        aCanvas.Pen.Color := $52525B;
        aCanvas.Pen.Width := 1;
      end;
      if RadCard > 0 then
        aCanvas.RoundRect(CardR, RadCard, RadCard)
      else
        aCanvas.Rectangle(CardR);
      aCanvas.Pen.Width := 1;
    end;
  end;

  aCanvas.Clipping := False;
  aCanvas.ClipRect := Rect(0, 0, aW, aH);
end;

procedure TMainForm.PaintBoxUIPaint(Sender: TObject);
var
  C: TCanvas;
  W, H, I, Cols, VisRows, TotalRows, StartX, StartY, MarginX, ScrollPx, TileTop: Integer;
  TileSz, TileGp, IconSz, TileW, TileH, TitleFontSz, IconTopPad, TitleBottomOff: Integer;
  CurX, TabW, ClockW, ClockX, ClockY, DateW, ExitW, SetW, QuickW, AddCatW, DesignW, UpdW, BadgeStartX, TitleEndX, StatusX, NetTxtW, PadTxtW, TimerTxtW: Integer;
  AvailTabsW, UsedTabsW, FirstVisTab, LastVisTab, TabCount, SelDrawIdx: Integer;
  RadBtn, RadTab, BtnTop, BtnBot, TabTop, TabBot, TabTxtY: Integer;
  TabWidths: array of Integer;
  R, SelBaseR: TRect;
  Placements: TBentoPlacementArray;
  P: TBentoPlacement;
  IsSelected: Boolean;
  HeaderHint, AddCatStr, QuickStr, SettingsStr, ExitStr, DesignStr, UpdStr, EmptyHintStr, NetStr, PadStr, TimerStr: string;
  LayoutModeStr: string;
  TabIconSz, TabIconStroke: Integer;
  TabIconR: TRect;
  FocusCol, ReorderCol, TabIconCol: TColor;
  TimerRemSec, TimerRemMin: Int64;
begin
  if not Assigned(FConfig) then Exit;
  RebuildTileGlassIfNeeded;
  C := PaintBoxUI.Canvas;
  W := PaintBoxUI.Width;
  H := PaintBoxUI.Height;
  if (W <= 0) or (H <= 0) or (FTileGlass1x1 = nil) then Exit;

  FQuickPanelRect := Rect(0, 0, 0, 0);
  FSettingsRect := Rect(0, 0, 0, 0);
  FAddCatRect := Rect(0, 0, 0, 0);
  FDesignBadgeRect := Rect(0, 0, 0, 0);
  FUpdateBadgeRect := Rect(0, 0, 0, 0);
  FAtvHeroRect := Rect(0, 0, 0, 0);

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
  begin
    if (FCachedWallpaperBmp = nil) or (FCachedWpW <> W) or (FCachedWpH <> H) then
    begin
      if FCachedWallpaperBmp = nil then
        FCachedWallpaperBmp := TBitmap.Create;
      FCachedWallpaperBmp.PixelFormat := pf32bit;
      FCachedWallpaperBmp.SetSize(W, H);
      FCachedWallpaperBmp.Canvas.StretchDraw(Rect(0, 0, W, H), FWallpaper.Graphic);
      FCachedWpW := W;
      FCachedWpH := H;
    end;
    C.Draw(0, 0, FCachedWallpaperBmp);
  end;

  // 2. Top Header Row 1: App Title (+ Design / Update badges) on left, Status / Settings / Exit / Clock on right
  C.Font.Name := 'Outfit';
  C.Font.Size := ScF(24);
  C.Font.Style := [fsBold];
  DrawOutlinedText(C, MarginX, Sc(28), 'TeleBento', clWhite);
  TitleEndX := MarginX + C.TextWidth('TeleBento');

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

  BadgeStartX := TitleEndX + Sc(18);
  if FDesignMode then
  begin
    DesignStr := I18n.T('main.designBadge');
    DesignW := C.TextWidth(DesignStr) + Sc(24);
    if DesignW < Sc(112) then DesignW := Sc(112);
    FDesignBadgeRect := Rect(BadgeStartX, Sc(32), BadgeStartX + DesignW, Sc(64));
    C.Brush.Style := bsSolid;
    C.Brush.Color := RGBToColor(56, 36, 10);
    C.Pen.Color := ReorderCol;
    C.Pen.Width := Sc(2);
    if C.Pen.Width < 2 then C.Pen.Width := 2;
    C.RoundRect(FDesignBadgeRect, RadBtn, RadBtn);
    C.Pen.Width := 1;
    DrawOutlinedText(C, FDesignBadgeRect.Left + (DesignW - C.TextWidth(DesignStr)) div 2,
      FDesignBadgeRect.Top + ((FDesignBadgeRect.Bottom - FDesignBadgeRect.Top) - C.TextHeight(DesignStr)) div 2,
      DesignStr, RGBToColor(253, 224, 71));
    BadgeStartX := FDesignBadgeRect.Right + Sc(12);
  end;

  if FHasUpdateNotice and (FUpdateInfo.LatestVersion <> '') then
  begin
    UpdStr := I18n.Fmt('update.headerBadge', ['ver', FUpdateInfo.LatestVersion]);
    UpdW := C.TextWidth(UpdStr) + Sc(24);
    if UpdW < Sc(116) then UpdW := Sc(116);
    FUpdateBadgeRect := Rect(BadgeStartX, Sc(32), BadgeStartX + UpdW, Sc(64));
    C.Brush.Style := bsSolid;
    C.Brush.Color := RGBToColor(12, 46, 30);
    C.Pen.Color := RGBToColor(74, 222, 128);
    C.Pen.Width := Sc(2);
    if C.Pen.Width < 2 then C.Pen.Width := 2;
    C.RoundRect(FUpdateBadgeRect, RadBtn, RadBtn);
    C.Pen.Width := 1;
    DrawOutlinedText(C, FUpdateBadgeRect.Left + (UpdW - C.TextWidth(UpdStr)) div 2,
      FUpdateBadgeRect.Top + ((FUpdateBadgeRect.Bottom - FUpdateBadgeRect.Top) - C.TextHeight(UpdStr)) div 2,
      UpdStr, RGBToColor(134, 239, 172));
    BadgeStartX := FUpdateBadgeRect.Right + Sc(12);
  end;

  ExitStr := I18n.T('main.exitBtn');
  ExitW := C.TextWidth(ExitStr) + Sc(28);
  if ExitW < Sc(96) then ExitW := Sc(96);
  FExitRect := Rect(ClockX - Sc(18) - ExitW, BtnTop, ClockX - Sc(18), BtnBot);

  C.Brush.Style := bsClear;
  C.Pen.Color := $52525B;
  C.Pen.Width := 1;

  SettingsStr := I18n.T('main.settingsBtn');
  SetW := C.TextWidth(SettingsStr) + Sc(28);
  if SetW < Sc(132) then SetW := Sc(132);
  FSettingsRect := Rect(FExitRect.Left - Sc(12) - SetW, BtnTop, FExitRect.Left - Sc(12), BtnBot);

  C.StretchDraw(FSettingsRect, FTopBtnGlass);
  C.RoundRect(FSettingsRect, RadBtn, RadBtn);
  DrawOutlinedText(C, FSettingsRect.Left + (SetW - C.TextWidth(SettingsStr)) div 2,
    BtnTop + ((BtnBot - BtnTop) - C.TextHeight(SettingsStr)) div 2, SettingsStr, clWhite);

  QuickStr := I18n.T('main.quickPanelBtn');
  QuickW := C.TextWidth(QuickStr) + Sc(28);
  if QuickW < Sc(118) then QuickW := Sc(118);
  FQuickPanelRect := Rect(FSettingsRect.Left - Sc(12) - QuickW, BtnTop, FSettingsRect.Left - Sc(12), BtnBot);

  C.StretchDraw(FQuickPanelRect, FTopBtnGlass);
  C.RoundRect(FQuickPanelRect, RadBtn, RadBtn);
  DrawOutlinedText(C, FQuickPanelRect.Left + (QuickW - C.TextWidth(QuickStr)) div 2,
    BtnTop + ((BtnBot - BtnTop) - C.TextHeight(QuickStr)) div 2, QuickStr, clWhite);

  StatusX := FQuickPanelRect.Left - Sc(18);

  C.StretchDraw(FExitRect, FTopBtnGlass);
  C.RoundRect(FExitRect, RadBtn, RadBtn);
  DrawOutlinedText(C, FExitRect.Left + (ExitW - C.TextWidth(ExitStr)) div 2,
    BtnTop + ((BtnBot - BtnTop) - C.TextHeight(ExitStr)) div 2, ExitStr, clWhite);

  // Discreet optional status indicators (Network + Connected Gamepad) to the left of Settings/Exit
  if FConfig.Settings.ShowHeaderStatus and (StatusX > Sc(340)) then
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

    if FInputMgr.GamepadConnected and (StatusX > Sc(300)) then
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
  if FSleepTimerActive and (StatusX > Sc(280)) then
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

  LayoutModeStr := ActiveLayoutMode;

  // 3. Layout-specific navigation & app presentation
  if LayoutModeStr = 'android-tv' then
  begin
    PaintAndroidTvLayout(C, W, H, FocusCol, ReorderCol);
  end
  else
  begin
    if LayoutModeStr = 'side-rail' then
    begin
      if Length(FSubmenuStack) > 0 then
      begin
        C.Font.Size := ScF(14);
        C.Font.Style := [fsBold];
        HeaderHint := GetTabDisplayLabel(FActiveTabIndex) + '  /  ' +
          FSubmenuStack[High(FSubmenuStack)].Title + '   ' + I18n.T('main.goBackHint');
        DrawOutlinedText(C, MarginX + GetSideRailWidth, Sc(96), HeaderHint, clWhite);
      end;
    end
    else
    begin
      // Bento mode: Dedicated Header Row 2 with Category Tabs + vector category icons
      AddCatW := 0;
      AddCatStr := '';
      if FDesignMode then
      begin
        C.Font.Size := ScF(13);
        C.Font.Style := [fsBold];
        AddCatStr := I18n.T('main.addCategory');
        AddCatW := C.TextWidth(AddCatStr) + Sc(28);
        if AddCatW < Sc(128) then AddCatW := Sc(128);
      end;

      TabIconSz := Sc(18);
      if TabIconSz < 14 then TabIconSz := 14;
      TabIconStroke := Sc(2);
      if TabIconStroke < 2 then TabIconStroke := 2;

      C.Font.Size := ScF(17);
      C.Font.Style := [fsBold];
      TabCount := GetTotalTabCount;
      SetLength(FTabRects, TabCount);
      SetLength(TabWidths, TabCount);
      for I := 0 to TabCount - 1 do
      begin
        FTabRects[I] := Rect(0, 0, 0, 0);
        TabW := C.TextWidth(GetTabDisplayLabel(I)) + TabIconSz + Sc(42);
        if TabW < Sc(124) then TabW := Sc(124);
        TabWidths[I] := TabW;
      end;

      if FDesignMode then
        AvailTabsW := W - MarginX * 2 - AddCatW - Sc(24)
      else
        AvailTabsW := W - MarginX * 2 - Sc(12);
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
            C.Pen.Width := 1;
          end
          else
          begin
            C.Brush.Style := bsSolid;
            C.Brush.Color := FocusCol;
            C.Pen.Style := psClear;
            C.RoundRect(R.Left + Sc(10), R.Bottom - Sc(4), R.Right - Sc(10), R.Bottom, 2, 2);
            C.Pen.Style := psSolid;
          end;
          TabIconCol := FocusCol;
        end
        else if IsFavRecentTabIndex(I) then
          TabIconCol := RGBToColor(250, 204, 21)
        else
          TabIconCol := $A1A1AA;

        TabIconR := Rect(
          R.Left + Sc(14),
          R.Top + ((R.Bottom - R.Top) - TabIconSz) div 2,
          R.Left + Sc(14) + TabIconSz,
          R.Top + ((R.Bottom - R.Top) + TabIconSz) div 2
        );
        DrawCategoryIconVector(C, TabIconR, GetTabIconId(I), TabIconCol, TabIconStroke);
        if I = FActiveTabIndex then
          DrawOutlinedText(C, TabIconR.Right + Sc(9), TabTxtY, GetTabDisplayLabel(I), clWhite)
        else
          DrawOutlinedText(C, TabIconR.Right + Sc(9), TabTxtY, GetTabDisplayLabel(I), $D4D4D8);
        CurX := CurX + TabW + Sc(10);
      end;

      if LastVisTab < TabCount - 1 then
      begin
        DrawOutlinedText(C, CurX, TabTxtY, '>', $A1A1AA);
        CurX := CurX + Sc(22);
      end;

      if FDesignMode then
      begin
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
      end;

      if Length(FSubmenuStack) > 0 then
      begin
        C.Font.Size := ScF(14);
        C.Font.Style := [fsBold];
        HeaderHint := GetTabDisplayLabel(FActiveTabIndex) + '  /  ' +
          FSubmenuStack[High(FSubmenuStack)].Title + '   ' + I18n.T('main.goBackHint');
        DrawOutlinedText(C, MarginX, Sc(148), HeaderHint, clWhite);
      end;
    end;

    // 4. Resizable 10-foot Bento tile grid (used by both Bento and Side Rail modes)
    Cols := GetGridCols;
    VisRows := GetGridVisibleRows;
    StartX := GetGridLeftX;
    StartY := GetGridStartY;
    ScrollPx := Round(FScrollOffsetY);
    Placements := ComputeBentoLayout(Cols, TotalRows);

    if Length(Placements) = 0 then
    begin
      C.Font.Name := 'Segoe UI';
      C.Font.Size := ScF(15);
      C.Font.Style := [fsBold];
      if IsCurrentTabVirtual then
        EmptyHintStr := I18n.T('main.favRecentEmptyHint')
      else
        EmptyHintStr := I18n.T('main.emptyCategoryHint');
      DrawOutlinedText(C, StartX + ((W - StartX - MarginX) - C.TextWidth(EmptyHintStr)) div 2,
        StartY + (H - StartY - Sc(100)) div 2, EmptyHintStr, $D4D4D8);
    end
    else
    begin
      C.ClipRect := Rect(GetSideRailWidth, StartY - Sc(16), W, H - Sc(54));
      C.Clipping := True;

      SelDrawIdx := -1;
      SelBaseR := Rect(0, 0, 0, 0);

      for I := 0 to High(Placements) do
      begin
        P := Placements[I];
        TileW := P.ColSpan * TileSz + (P.ColSpan - 1) * TileGp;
        TileH := P.RowSpan * TileSz + (P.RowSpan - 1) * TileGp;
        TileTop := StartY + P.Row * (TileSz + TileGp) - ScrollPx;

        if (TileTop + TileH < StartY - Sc(16)) or (TileTop > H - Sc(54)) then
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

      if SelDrawIdx >= 0 then
        DrawSingleTile(C, Placements[SelDrawIdx], SelBaseR, True, TileSz, TileGp, IconSz, TitleFontSz, IconTopPad, TitleBottomOff, FocusCol, ReorderCol);

      C.Clipping := False;
      C.ClipRect := Rect(0, 0, W, H);
    end;

    C.Font.Size := ScF(16);
    C.Font.Style := [fsBold];
    if FScrollRow > 0 then
      DrawOutlinedText(C, W - Sc(40), StartY + Sc(6), '^', FocusCol);
    if FScrollRow + VisRows < TotalRows then
      DrawOutlinedText(C, W - Sc(40), StartY + VisRows * (TileSz + TileGp) - TileGp - Sc(28), 'v', FocusCol);

    // Paint Side Rail AFTER the Bento tile grid so focusing/expanding it cleanly
    // overlays the left edge of the grid with labels without shifting any tiles.
    if LayoutModeStr = 'side-rail' then
      PaintSideRail(C, W, H, FocusCol, ReorderCol);
  end;

  DrawBottomHints(C, W, H);
  if FShowPowerOverlay then DrawPowerOverlay(C, W, H);
  if FShowContextMenu then DrawContextMenuOverlay(C, W, H);
  if FPendingMinimize and (FLaunchingTitle <> '') then DrawLaunchingOverlay(C, W, H);
  if (FToastMsg <> '') and (GetTickCount64 < FToastExpireTick) then DrawToastOverlay(C, W, H);
  if IsEmbeddedModalActive and Assigned(FOverlayGlass) then
    C.StretchDraw(Rect(-Sc(24), -Sc(24), W + Sc(24), H + Sc(24)), FOverlayGlass);
  if (not IsEmbeddedModalActive) and (FIdleDimAlpha >= 0.5) then
    DrawIdleDimOverlay(C, W, H);
end;

procedure TMainForm.DrawIdleDimOverlay(aCanvas: TCanvas; aW, aH: Integer);
const
  // 5 gentle OLED burn-in-safe anchor positions (fraction of screen W, H)
  DRIFT_X: array[0..4] of Double = (0.78, 0.22, 0.74, 0.26, 0.50);
  DRIFT_Y: array[0..4] of Double = (0.76, 0.76, 0.26, 0.28, 0.52);
var
  AlphaInt, TargetPct, ClockX, ClockY, ClockW, DateW: Integer;
  ClockCol, DateCol: TColor;
begin
  AlphaInt := Round(FIdleDimAlpha);
  if AlphaInt < 1 then Exit;
  if AlphaInt > 96 then AlphaInt := 96;

  if (FIdleDimBmp = nil) or (FIdleDimBmpAlpha <> AlphaInt) then
  begin
    FreeAndNil(FIdleDimBmp);
    FIdleDimBmp := CreateTranslucentRoundedBitmap(16, 16, 0, clBlack, AlphaInt);
    FIdleDimBmpAlpha := AlphaInt;
  end;

  if Assigned(FIdleDimBmp) then
    aCanvas.StretchDraw(Rect(0, 0, aW, aH), FIdleDimBmp);

  // Subtle low-luminance floating clock once mostly dimmed (drifts every minute for OLED safety)
  if Assigned(FConfig) then
    TargetPct := FConfig.Settings.IdleDimPercent
  else
    TargetPct := 80;
  if (FIdleDimAlpha >= TargetPct * 0.70) and (FClockText <> '') then
  begin
    ClockCol := RGBToColor(115, 125, 145);
    DateCol := RGBToColor(78, 86, 102);
    aCanvas.Brush.Style := bsClear;
    aCanvas.Font.Name := 'Segoe UI';
    aCanvas.Font.Size := ScF(44);
    aCanvas.Font.Style := [fsBold];
    ClockW := aCanvas.TextWidth(FClockText);
    ClockX := Round(aW * DRIFT_X[FIdleClockDriftStep mod 5]) - (ClockW div 2);
    ClockY := Round(aH * DRIFT_Y[FIdleClockDriftStep mod 5]) - Sc(36);
    if ClockX < Sc(48) then ClockX := Sc(48);
    if ClockX + ClockW > aW - Sc(48) then ClockX := aW - Sc(48) - ClockW;
    if ClockY < Sc(48) then ClockY := Sc(48);
    if ClockY > aH - Sc(120) then ClockY := aH - Sc(120);
    aCanvas.Font.Color := ClockCol;
    aCanvas.TextOut(ClockX, ClockY, FClockText);

    if FDateText <> '' then
    begin
      aCanvas.Font.Size := ScF(15);
      aCanvas.Font.Style := [];
      DateW := aCanvas.TextWidth(FDateText);
      aCanvas.Font.Color := DateCol;
      aCanvas.TextOut(ClockX + (ClockW - DateW) div 2, ClockY + Sc(72), FDateText);
    end;
  end;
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

  if FDesignMode then
  begin
    case FInputMgr.ActiveMode of
      idmKeyboard:
        HintLine := I18n.T('main.hintKeyboard') + '  |  ' + I18n.T('layout.switchHint');
      idmGamepad:
        HintLine := I18n.T('main.hintGamepad');
      idmRemote:
        HintLine := I18n.T('main.hintRemote');
    end;
    DrawOutlinedText(aCanvas, MarginX, HintY, HintLine, RGBToColor(251, 191, 36));
  end
  else
  begin
    case FInputMgr.ActiveMode of
      idmKeyboard:
        HintLine := I18n.T('main.hintKeyboardView') + '  |  ' + I18n.T('layout.switchHint');
      idmGamepad:
        HintLine := I18n.T('main.hintGamepadView');
      idmRemote:
        HintLine := I18n.T('main.hintRemoteView');
    end;
    DrawOutlinedText(aCanvas, MarginX, HintY, HintLine, clWhite);
  end;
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

procedure TMainForm.DrawContextMenuOverlay(aCanvas: TCanvas; aW, aH: Integer);
var
  Labels: array[0..6] of string;
  BoxR, RowR: TRect;
  I, ItemCount, OvlHalfW, OvlHalfH, OvlPad, OvlTopOff, OvlRowStep, OvlRowH, RadOvl, RadRow, MaxTitleW: Integer;
  TitleStr, DesignLabel, FavLabel: string;
  FocusCol, TextCol: TColor;
  SelItem: TLauncherItem;
  IsFavIdx, IsDelIdx, IsDesignIdx: Boolean;
begin
  if FDesignMode then
    DesignLabel := I18n.T('main.ctxExitDesign')
  else
    DesignLabel := I18n.T('main.ctxEnterDesign');

  SelItem := nil;
  if FContextHasTile and (FSelectedTileIndex >= 0) and (FSelectedTileIndex < GetCurrentItemsCount) then
    SelItem := GetCurrentItem(FSelectedTileIndex);

  if Assigned(SelItem) then
  begin
    TitleStr := SelItem.Title;
    if SelItem.IsFavorite then
      FavLabel := I18n.T('main.ctxRemoveFavorite')
    else
      FavLabel := I18n.T('main.ctxAddFavorite');

    if IsCurrentTabVirtual then
    begin
      ItemCount := 3;
      Labels[0] := FavLabel;
      Labels[1] := I18n.T('main.ctxSettings');
      Labels[2] := I18n.T('main.ctxCancel');
    end
    else
    begin
      ItemCount := 7;
      Labels[0] := FavLabel;
      Labels[1] := I18n.T('main.ctxEdit');
      Labels[2] := I18n.T('main.ctxReorder');
      Labels[3] := I18n.T('main.ctxDelete');
      Labels[4] := DesignLabel;
      Labels[5] := I18n.T('main.ctxSettings');
      Labels[6] := I18n.T('main.ctxCancel');
    end;
  end
  else
  begin
    TitleStr := I18n.T('main.ctxTitleFallback');
    if IsCurrentTabVirtual then
    begin
      ItemCount := 2;
      Labels[0] := I18n.T('main.ctxSettings');
      Labels[1] := I18n.T('main.ctxCancel');
    end
    else
    begin
      ItemCount := 3;
      Labels[0] := DesignLabel;
      Labels[1] := I18n.T('main.ctxSettings');
      Labels[2] := I18n.T('main.ctxCancel');
    end;
  end;

  OvlHalfW := Sc(260);
  OvlPad := Sc(28);
  OvlTopOff := Sc(76);
  OvlRowStep := Sc(54);
  OvlRowH := Sc(46);
  OvlHalfH := (OvlTopOff + ItemCount * OvlRowStep + Sc(18)) div 2;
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
  MaxTitleW := (BoxR.Right - BoxR.Left) - OvlPad * 2;
  if aCanvas.TextWidth(TitleStr) > MaxTitleW then
  begin
    while (Length(TitleStr) > 3) and (aCanvas.TextWidth(TitleStr + '...') > MaxTitleW) do
      Delete(TitleStr, Length(TitleStr), 1);
    TitleStr := TitleStr + '...';
  end;
  DrawOutlinedText(aCanvas, BoxR.Left + OvlPad, BoxR.Top + Sc(22), TitleStr, clWhite);

  aCanvas.Font.Size := ScF(14);
  aCanvas.Font.Style := [fsBold];
  for I := 0 to ItemCount - 1 do
  begin
    IsFavIdx := Assigned(SelItem) and (I = 0);
    IsDelIdx := Assigned(SelItem) and (not IsCurrentTabVirtual) and (I = 3);
    IsDesignIdx := ((Assigned(SelItem) and (not IsCurrentTabVirtual) and (I = 4)) or
                   ((not Assigned(SelItem)) and (not IsCurrentTabVirtual) and (I = 0)));

    RowR := Rect(BoxR.Left + OvlPad, BoxR.Top + OvlTopOff + I * OvlRowStep, BoxR.Right - OvlPad, BoxR.Top + OvlTopOff + I * OvlRowStep + OvlRowH);
    aCanvas.Brush.Style := bsSolid;
    if I = FContextSelection then
    begin
      aCanvas.Brush.Color := $27272A;
      if IsFavIdx then
        aCanvas.Pen.Color := RGBToColor(250, 204, 21)
      else if IsDelIdx then
        aCanvas.Pen.Color := RGBToColor(244, 63, 94)
      else if IsDesignIdx then
        aCanvas.Pen.Color := RGBToColor(245, 158, 11)
      else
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

    if IsFavIdx then
      TextCol := RGBToColor(253, 224, 71)
    else if IsDelIdx then
      TextCol := RGBToColor(251, 113, 133)
    else if IsDesignIdx then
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
