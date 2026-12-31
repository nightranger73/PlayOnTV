{ ============================================================================
  uSettingsDialog.pas
  10-foot 3-tab Settings & Categories dialog (TSettings10FootForm):
    - Tab 0: Appearance & Tiles (layout mode, side rail style, wallpaper, accent, tile scale, monitor, header, language)
    - Tab 1: System & Updates (browser, autostart, sleep inhibit, audio, backup/restore, updates)
    - Tab 2: Categories (add, change icon, reorder, delete main dashboard tabs)
  ============================================================================ }
unit uSettingsDialog;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, Dialogs, ExtCtrls, LCLType,
  uTypes, uMainHelpers, uInputManager, uAppDiscovery, uI18n, uSystemPower, uBackupManager, uUiAudio,
  uDialogCommon, uFilePickerDialog, uUpdateDialog, uWebCompanion, uIptvManager;

function ShowSettingsAndTabsDialog(
  AOwner: TComponent;
  Config: TLauncherConfig;
  const AInitialUpdateInfo: TUpdateCheckInfo;
  out ExitAppRequested: Boolean
): Boolean;

implementation

type
  TSettings10FootForm = class(TForm)
  private
    FPaintBox: TPaintBox;
    FInput: TInputManager;
    FConfig: TLauncherConfig;
    FBrowsers: TDiscoveredBrowserArray;
    FBrowserIdx: Integer;
    FChanged: Boolean;
    FStartOnBoot: Boolean;
    FWaylandSessionReg: Boolean;
    FActiveTab: Integer; // 0: Appearance & Tiles, 1: System & Updates, 2: Categories
    FFocusIdx: Integer; // 0: Top tab bar; Tab 0/1: 1..RowCount rows, RowCount+1 Apply; Tab 2: 1 list, 2 buttons, 3 Apply
    FSettingsScroll: Integer;
    FSelectedTabRow: Integer;
    FCatBtnIdx: Integer; // 0: + New, 1: Icon, 2: Move Up, 3: Move Down, 4: Delete
    FBackups: TBackupFileList;
    FBackupSelIdx: Integer; // 0..High(FBackups): saved archive, Length(FBackups): Browse archive...
    FUpdateInfo: TUpdateCheckInfo;
    FExitAppRequested: Boolean;
    FDisplayOutputs: TDisplayOutputArray;
    function GetTabRowCount(ATab: Integer): Integer;
    function GetRowIdForSlot(ATab, ASlot: Integer): Integer;
    function GetApplyFocusIdx: Integer;
    procedure SwitchSettingsTab(ANewTab: Integer; AKeepTabBarFocus: Boolean);
    procedure RefreshBackupsList;
    procedure SyncBrowserIndex;
    procedure CycleLayoutModeSetting(Delta: Integer);
    procedure CycleSelectedTabIcon(Delta: Integer);
    procedure CycleLanguage(Delta: Integer);
    procedure CycleAccentColor(Delta: Integer);
    procedure CycleTileScale(Delta: Integer);
    procedure ToggleTileRoundedCorners;
    procedure ToggleShowFavRecentTab;
    procedure CycleDefaultBrowser(Delta: Integer);
    procedure CycleTargetMonitor(Delta: Integer);
    procedure ToggleHeaderStatus;
    procedure ToggleAutostart;
    procedure ToggleHomeButtonAction;
    procedure ToggleWaylandSession;
    procedure TogglePreventScreenSleep;
    procedure CycleIdleDimMinutes(Delta: Integer);
    procedure CycleIdleDimPercent(Delta: Integer);
    procedure ToggleSuspendOnDisplayOff;
    procedure CycleSuspendDisplayOutput(Delta: Integer);
    procedure CycleSuspendDisplayDelay(Delta: Integer);
    procedure ToggleUiSounds;
    procedure ToggleWebCompanion;
    procedure CycleWebCompanionPort(Delta: Integer);
    procedure OpenWebCompanionQR;
    procedure CycleIptvCountry(Delta: Integer);
    procedure CycleIptvProvider(Delta: Integer);
    procedure ToggleIptvIncludeFast;
    procedure BrowseIptvCustomPlaylistFile;
    procedure EditIptvCustomPlaylistUrl;
    procedure EditIptvCustomEpgUrl;
    procedure BrowseIptvCustomEpgFile;
    procedure ToggleAutoCheckUpdates;
    procedure RunCheckUpdates;
    procedure CycleRestoreChoice(Delta: Integer);
    procedure RunFullBackup;
    procedure RunQuickRestore;
    procedure EnsureSettingsRowVisible;
    procedure OnShowSettings(Sender: TObject);
    procedure HandleNav(Sender: TObject; aAction: TNavAction);
    procedure ActivateChoice;
    procedure OnPaintSettings(Sender: TObject);
    procedure OnMouseSettings(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure OnMouseWheelSettings(Sender: TObject; Shift: TShiftState; WheelDelta: Integer;
      MousePos: TPoint; var Handled: Boolean);
    procedure OnKeyDownSettings(Sender: TObject; var Key: Word; Shift: TShiftState);
  public
    constructor Create10Foot(AOwner: TComponent; aConfig: TLauncherConfig;
      const AInitialUpdateInfo: TUpdateCheckInfo);
    destructor Destroy; override;
    property Changed: Boolean read FChanged;
    property ExitAppRequested: Boolean read FExitAppRequested;
  end;

{ TSettings10FootForm }

const
  SETTINGS_ACCENT_COUNT = 9;
  SETTINGS_ACCENT_HEX: array[0..SETTINGS_ACCENT_COUNT - 1] of string = (
    '#38bdf8', '#22c55e', '#f59e0b', '#f43f5e',
    '#a855f7', '#ec4899', '#14b8a6', '#ef4444', '#ffffff'
  );
  SETTINGS_ACCENT_NAMES: array[0..SETTINGS_ACCENT_COUNT - 1] of string = (
    'Sky Blue', 'Emerald', 'Amber Gold', 'Rose',
    'Violet', 'Pink', 'Teal', 'Crimson', 'White'
  );
  SETTINGS_TAB_COUNT = 3;
  SETTINGS_IDX_TABS = 0;
  SETTINGS_CAT_IDX_LIST = 1;
  SETTINGS_CAT_IDX_BTNS = 2;
  SETTINGS_CAT_IDX_APPLY = 3;
  SETTINGS_VIS_ROWS = 7;
  SETTINGS_MAX_VIS_TABS = 8;

  // Row IDs per section tab (maps cleanly to each setting handler)
  SETTINGS_TAB0_COUNT = 9;
  SETTINGS_TAB0_ROWS: array[0..SETTINGS_TAB0_COUNT - 1] of Integer = (
    14, // Launcher Layout Mode (Bento / Android TV / Side Rail)
    0,  // Wallpaper
    2,  // Accent Color
    3,  // Tile Grid Size
    20, // Tile Corners Style (Rounded / Square)
    21, // Favorites & Recent Virtual Category Tab
    5,  // Target TV Monitor
    6,  // Header Status Indicators
    1   // Interface Language
  );
  {$IFDEF WINDOWS}
  SETTINGS_TAB1_COUNT = 21;
  SETTINGS_TAB1_ROWS: array[0..SETTINGS_TAB1_COUNT - 1] of Integer = (
    4,  // Default PWA Browser
    29, // Home Button Behavior (Close active app / Return to launcher)
    7,  // Start at System Boot
    8,  // Prevent Screen Sleep
    27, // Dim Screen When Inactive (Off / 1..15 min)
    28, // Inactivity Dim Level (50% / 65% / 80% / 90%)
    15, // Suspend PC on Display Off
    16, // Watched Display Output
    17, // Display-Off Suspend Delay
    9,  // UI Navigation Sounds
    18, // Enable Web Companion (LAN)
    19, // Web Companion QR & Port
    23, // Live TV Provider (Free-TV / iptv-org / Combined / Custom M3U)
    22, // Live TV Country
    24, // Include FAST Channels (Pluto TV, Samsung TV Plus, Rakuten TV)
    25, // Custom M3U/M3U8 Playlist (File or URL)
    26, // Custom XMLTV EPG (optional)
    10, // Full Backup
    11, // Quick Restore
    12, // Auto-Check Updates at Startup
    13  // Check GitHub Releases Now
  );
  {$ELSE}
  SETTINGS_TAB1_COUNT = 22;
  SETTINGS_TAB1_ROWS: array[0..SETTINGS_TAB1_COUNT - 1] of Integer = (
    4,  // Default PWA Browser
    29, // Home Button Behavior (Close active app / Return to launcher)
    7,  // Start at System Boot
    30, // Wayland HTPC Session (Gamescope, disabled by default)
    8,  // Prevent Screen Sleep
    27, // Dim Screen When Inactive (Off / 1..15 min)
    28, // Inactivity Dim Level (50% / 65% / 80% / 90%)
    15, // Suspend PC on Display Off
    16, // Watched Display Output
    17, // Display-Off Suspend Delay
    9,  // UI Navigation Sounds
    18, // Enable Web Companion (LAN)
    19, // Web Companion QR & Port
    23, // Live TV Provider (Free-TV / iptv-org / Combined / Custom M3U)
    22, // Live TV Country
    24, // Include FAST Channels (Pluto TV, Samsung TV Plus, Rakuten TV)
    25, // Custom M3U/M3U8 Playlist (File or URL)
    26, // Custom XMLTV EPG (optional)
    10, // Full Backup
    11, // Quick Restore
    12, // Auto-Check Updates at Startup
    13  // Check GitHub Releases Now
  );
  {$ENDIF}

constructor TSettings10FootForm.Create10Foot(AOwner: TComponent; aConfig: TLauncherConfig;
  const AInitialUpdateInfo: TUpdateCheckInfo);
begin
  inherited CreateNew(AOwner);
  FConfig := aConfig;
  FUpdateInfo := AInitialUpdateInfo;
  FExitAppRequested := False;
  FChanged := False;
  FStartOnBoot := IsAutostartEnabled;
  FConfig.Settings.StartOnBoot := FStartOnBoot;
  FWaylandSessionReg := IsWaylandSessionRegistered;
  FActiveTab := 0;
  FFocusIdx := SETTINGS_IDX_TABS;
  FSettingsScroll := 0;
  FSelectedTabRow := 0;
  FCatBtnIdx := 0;
  FBackupSelIdx := 0;

  FBrowsers := DiscoverInstalledBrowsers;
  SyncBrowserIndex;
  RefreshBackupsList;
  FDisplayOutputs := EnumerateDisplayOutputs;

  ConfigureModalOverlayForm(Self, AOwner);
  Caption := I18n.T('settings.title');
  Width := 960;
  Height := 700;
  Color := $121216;
  KeyPreview := True;
  DoubleBuffered := True;

  FPaintBox := TPaintBox.Create(Self);
  FPaintBox.Parent := Self;
  FPaintBox.Align := alClient;
  FPaintBox.OnPaint := @OnPaintSettings;
  FPaintBox.OnMouseDown := @OnMouseSettings;
  OnShow := @OnShowSettings;
  OnKeyDown := @OnKeyDownSettings;
  OnMouseWheel := @OnMouseWheelSettings;

  FInput := TInputManager.Create(Self);
  FInput.OnNavAction := @HandleNav;
  FInput.PausePolling(True);
end;

destructor TSettings10FootForm.Destroy;
begin
  FInput.Free;
  inherited Destroy;
end;

function TSettings10FootForm.GetTabRowCount(ATab: Integer): Integer;
begin
  case ATab of
    0: Result := SETTINGS_TAB0_COUNT;
    1: Result := SETTINGS_TAB1_COUNT;
  else
    Result := 0;
  end;
end;

function TSettings10FootForm.GetRowIdForSlot(ATab, ASlot: Integer): Integer;
begin
  Result := -1;
  case ATab of
    0: if (ASlot >= 0) and (ASlot < SETTINGS_TAB0_COUNT) then Result := SETTINGS_TAB0_ROWS[ASlot];
    1: if (ASlot >= 0) and (ASlot < SETTINGS_TAB1_COUNT) then Result := SETTINGS_TAB1_ROWS[ASlot];
  end;
end;

function TSettings10FootForm.GetApplyFocusIdx: Integer;
begin
  if FActiveTab = 2 then
    Result := SETTINGS_CAT_IDX_APPLY
  else
    Result := GetTabRowCount(FActiveTab) + 1;
end;

procedure TSettings10FootForm.SwitchSettingsTab(ANewTab: Integer; AKeepTabBarFocus: Boolean);
begin
  FActiveTab := ((ANewTab mod SETTINGS_TAB_COUNT) + SETTINGS_TAB_COUNT) mod SETTINGS_TAB_COUNT;
  FSettingsScroll := 0;
  if AKeepTabBarFocus then
    FFocusIdx := SETTINGS_IDX_TABS
  else
    FFocusIdx := 1;
  if (FActiveTab = 2) and (Length(FConfig.Tabs) > 0) then
  begin
    if FSelectedTabRow < 0 then FSelectedTabRow := 0;
    if FSelectedTabRow > High(FConfig.Tabs) then FSelectedTabRow := High(FConfig.Tabs);
  end;
  EnsureSettingsRowVisible;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.OnShowSettings(Sender: TObject);
begin
  ActivateModalOverlayForm(Self);
  FInput.PausePolling(False);
end;

procedure TSettings10FootForm.EnsureSettingsRowVisible;
var
  RowCnt, MaxScroll, RowSlot: Integer;
begin
  RowCnt := GetTabRowCount(FActiveTab);
  if RowCnt <= 0 then
  begin
    FSettingsScroll := 0;
    Exit;
  end;
  if (FFocusIdx >= 1) and (FFocusIdx <= RowCnt) then
  begin
    RowSlot := FFocusIdx - 1;
    if RowSlot < FSettingsScroll then
      FSettingsScroll := RowSlot
    else if RowSlot >= FSettingsScroll + SETTINGS_VIS_ROWS then
      FSettingsScroll := RowSlot - SETTINGS_VIS_ROWS + 1;
  end;
  MaxScroll := RowCnt - SETTINGS_VIS_ROWS;
  if MaxScroll < 0 then MaxScroll := 0;
  if FSettingsScroll < 0 then FSettingsScroll := 0;
  if FSettingsScroll > MaxScroll then FSettingsScroll := MaxScroll;
end;

procedure TSettings10FootForm.SyncBrowserIndex;
var
  I: Integer;
  CurBr: string;
begin
  FBrowserIdx := 0;
  CurBr := LowerCase(Trim(FConfig.Settings.DefaultPwaBrowser));
  for I := 0 to High(FBrowsers) do
    if (LowerCase(FBrowsers[I].Executable) = CurBr) or
       (LowerCase(ExtractFileName(FBrowsers[I].Executable)) = CurBr) or
       (Pos(CurBr, LowerCase(FBrowsers[I].Executable)) > 0) then
    begin
      FBrowserIdx := I;
      Break;
    end;
end;

procedure TSettings10FootForm.RefreshBackupsList;
begin
  FBackups := ListAvailableBackups;
  if FBackupSelIdx > Length(FBackups) then
    FBackupSelIdx := 0;
end;

procedure TSettings10FootForm.CycleLayoutModeSetting(Delta: Integer);
begin
  FConfig.Settings.LayoutMode := CycleLayoutMode(FConfig.Settings.LayoutMode, Delta);
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.CycleSelectedTabIcon(Delta: Integer);
begin
  if (FSelectedTabRow < 0) or (FSelectedTabRow > High(FConfig.Tabs)) then Exit;
  FConfig.Tabs[FSelectedTabRow].IconId := CycleCategoryIconId(FConfig.Tabs[FSelectedTabRow].ResolvedIconId, Delta);
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.CycleLanguage(Delta: Integer);
var
  CurIdx, N, I: Integer;
begin
  N := Length(SUPPORTED_LANG_CODES);
  CurIdx := 0;
  for I := 0 to N - 1 do
    if LowerCase(Trim(FConfig.Settings.Language)) = SUPPORTED_LANG_CODES[I] then
    begin
      CurIdx := I;
      Break;
    end;
  CurIdx := (CurIdx + Delta + N) mod N;
  FConfig.Settings.Language := SUPPORTED_LANG_CODES[CurIdx];
  I18n.LoadLanguage(FConfig.Settings.Language);
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.CycleAccentColor(Delta: Integer);
var
  CurIdx, I: Integer;
begin
  CurIdx := 0;
  for I := 0 to SETTINGS_ACCENT_COUNT - 1 do
    if LowerCase(Trim(FConfig.Settings.AccentColorHex)) = SETTINGS_ACCENT_HEX[I] then
    begin
      CurIdx := I;
      Break;
    end;
  CurIdx := (CurIdx + Delta + SETTINGS_ACCENT_COUNT) mod SETTINGS_ACCENT_COUNT;
  FConfig.Settings.AccentColorHex := SETTINGS_ACCENT_HEX[CurIdx];
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.CycleTileScale(Delta: Integer);
const
  Scales: array[0..2] of string = ('small', 'medium', 'large');
var
  CurIdx, I: Integer;
begin
  CurIdx := 1;
  for I := 0 to 2 do
    if LowerCase(Trim(FConfig.Settings.TileScale)) = Scales[I] then
    begin
      CurIdx := I;
      Break;
    end;
  CurIdx := (CurIdx + Delta + 3) mod 3;
  FConfig.Settings.TileScale := Scales[CurIdx];
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.ToggleTileRoundedCorners;
begin
  FConfig.Settings.TileRoundedCorners := not FConfig.Settings.TileRoundedCorners;
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.ToggleShowFavRecentTab;
begin
  FConfig.Settings.ShowFavoritesRecentTab := not FConfig.Settings.ShowFavoritesRecentTab;
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.CycleDefaultBrowser(Delta: Integer);
var
  N: Integer;
begin
  N := Length(FBrowsers);
  if N <= 0 then Exit;
  FBrowserIdx := (FBrowserIdx + Delta + N) mod N;
  FConfig.Settings.DefaultPwaBrowser := FBrowsers[FBrowserIdx].Executable;
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.CycleTargetMonitor(Delta: Integer);
var
  MonCount, CurChoice, TotalChoices: Integer;
begin
  MonCount := Screen.MonitorCount;
  if MonCount < 1 then MonCount := 1;
  TotalChoices := MonCount + 1; // 0 => Auto (-1), 1..MonCount => Monitor 0..MonCount-1
  CurChoice := FConfig.Settings.TargetMonitorIndex + 1;
  if (CurChoice < 0) or (CurChoice >= TotalChoices) then CurChoice := 0;
  CurChoice := (CurChoice + Delta + TotalChoices) mod TotalChoices;
  FConfig.Settings.TargetMonitorIndex := CurChoice - 1;
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.ToggleHeaderStatus;
begin
  FConfig.Settings.ShowHeaderStatus := not FConfig.Settings.ShowHeaderStatus;
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.ToggleAutostart;
var
  WantEnable: Boolean;
begin
  WantEnable := not FStartOnBoot;
  if SetAutostartEnabled(WantEnable) then
  begin
    FStartOnBoot := IsAutostartEnabled;
    FConfig.Settings.StartOnBoot := FStartOnBoot;
    FChanged := True;
  end;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.ToggleHomeButtonAction;
begin
  if LowerCase(Trim(FConfig.Settings.HomeButtonAction)) = 'return' then
    FConfig.Settings.HomeButtonAction := 'close'
  else
    FConfig.Settings.HomeButtonAction := 'return';
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.ToggleWaylandSession;
var
  WantEnable: Boolean;
  ErrMsg: string;
begin
  WantEnable := not FWaylandSessionReg;
  if WantEnable and (not IsGamescopeInstalled) then
  begin
    FInput.PausePolling(True);
    try
      ShowMessage10FootDialog(
        Self,
        I18n.T('settings.waylandSessionErrorTitle'),
        I18n.T('settings.waylandSessionMissingGamescope'),
        mtWarning, False
      );
    finally
      ActivateModalOverlayForm(Self);
      FInput.PausePolling(False);
      FPaintBox.Invalidate;
    end;
    Exit;
  end;

  FInput.PausePolling(True);
  try
    if SetWaylandSessionEnabled(WantEnable, ErrMsg) then
    begin
      FWaylandSessionReg := IsWaylandSessionRegistered;
      if FWaylandSessionReg then
        ShowMessage10FootDialog(
          Self,
          I18n.T('settings.waylandSessionEnabledTitle'),
          I18n.T('settings.waylandSessionEnabledMsg'),
          mtInformation, False
        )
      else
        ShowMessage10FootDialog(
          Self,
          I18n.T('settings.waylandSessionEnabledTitle'),
          I18n.T('settings.waylandSessionDisabledMsg'),
          mtInformation, False
        );
    end
    else
    begin
      FWaylandSessionReg := IsWaylandSessionRegistered;
      ShowMessage10FootDialog(
        Self,
        I18n.T('settings.waylandSessionErrorTitle'),
        I18n.Fmt('settings.waylandSessionErrorMsg', ['err', ErrMsg]),
        mtError, False
      );
    end;
  finally
    ActivateModalOverlayForm(Self);
    FInput.PausePolling(False);
    FPaintBox.Invalidate;
  end;
end;

procedure TSettings10FootForm.TogglePreventScreenSleep;
begin
  FConfig.Settings.PreventScreenSleep := not FConfig.Settings.PreventScreenSleep;
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.CycleIdleDimMinutes(Delta: Integer);
const
  Presets: array[0..6] of Integer = (0, 1, 2, 3, 5, 10, 15);
var
  CurIdx, I: Integer;
begin
  CurIdx := 4;
  for I := Low(Presets) to High(Presets) do
    if FConfig.Settings.IdleDimMinutes = Presets[I] then
    begin
      CurIdx := I;
      Break;
    end;
  CurIdx := (CurIdx + Delta + Length(Presets)) mod Length(Presets);
  FConfig.Settings.IdleDimMinutes := Presets[CurIdx];
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.CycleIdleDimPercent(Delta: Integer);
const
  Levels: array[0..3] of Integer = (50, 65, 80, 90);
var
  CurIdx, I: Integer;
begin
  CurIdx := 2;
  for I := Low(Levels) to High(Levels) do
    if FConfig.Settings.IdleDimPercent = Levels[I] then
    begin
      CurIdx := I;
      Break;
    end;
  CurIdx := (CurIdx + Delta + Length(Levels)) mod Length(Levels);
  FConfig.Settings.IdleDimPercent := Levels[CurIdx];
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.ToggleSuspendOnDisplayOff;
begin
  FConfig.Settings.SuspendOnDisplayOff := not FConfig.Settings.SuspendOnDisplayOff;
  if FConfig.Settings.SuspendOnDisplayOff then
    FDisplayOutputs := EnumerateDisplayOutputs;
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.CycleSuspendDisplayOutput(Delta: Integer);
var
  Choices: array of string;
  CurId, CandId: string;
  I, J, N, CurIdx: Integer;
  Exists: Boolean;
begin
  FDisplayOutputs := EnumerateDisplayOutputs;
  SetLength(Choices, 1);
  Choices[0] := ''; // Auto (Primary / Active Display)

  for I := 0 to High(FDisplayOutputs) do
  begin
    CandId := Trim(FDisplayOutputs[I].Id);
    if CandId = '' then Continue;
    Exists := False;
    for J := 0 to High(Choices) do
      if SameText(Choices[J], CandId) then
      begin
        Exists := True;
        Break;
      end;
    if not Exists then
    begin
      N := Length(Choices);
      SetLength(Choices, N + 1);
      Choices[N] := CandId;
    end;
  end;

  // Always offer HDMI-CEC-only trigger option (useful for Smart TVs with Quick Start)
  N := Length(Choices);
  SetLength(Choices, N + 1);
  Choices[N] := 'cec';

  // Preserve a previously saved output ID even if currently disconnected
  CurId := Trim(FConfig.Settings.SuspendDisplayOutput);
  CurIdx := 0;
  Exists := False;
  for I := 0 to High(Choices) do
    if SameText(Choices[I], CurId) then
    begin
      CurIdx := I;
      Exists := True;
      Break;
    end;
  if (CurId <> '') and (not Exists) then
  begin
    N := Length(Choices);
    SetLength(Choices, N + 1);
    Choices[N] := CurId;
    CurIdx := N;
  end;

  N := Length(Choices);
  if N <= 0 then Exit;
  CurIdx := (CurIdx + Delta + N) mod N;
  FConfig.Settings.SuspendDisplayOutput := Choices[CurIdx];
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.CycleSuspendDisplayDelay(Delta: Integer);
const
  Delays: array[0..3] of Integer = (5, 10, 15, 30);
var
  CurIdx, I: Integer;
begin
  CurIdx := 1;
  for I := 0 to 3 do
    if FConfig.Settings.SuspendDisplayDelaySec = Delays[I] then
    begin
      CurIdx := I;
      Break;
    end;
  CurIdx := (CurIdx + Delta + 4) mod 4;
  FConfig.Settings.SuspendDisplayDelaySec := Delays[CurIdx];
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.ToggleUiSounds;
begin
  FConfig.Settings.UiSoundsEnabled := not FConfig.Settings.UiSoundsEnabled;
  if FConfig.Settings.UiSoundsEnabled then
    PlayUiSound(uskSelect, True);
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.ToggleWebCompanion;
begin
  if FConfig.Settings.WebCompanionEnabled then
  begin
    FConfig.Settings.WebCompanionEnabled := False;
    WebCompanion.StopServer;
  end
  else
  begin
    if WebCompanion.StartServer(FConfig.Settings.WebCompanionPort, FConfig.Settings.WebCompanionPassword) then
    begin
      FConfig.Settings.WebCompanionEnabled := True;
      FConfig.Settings.WebCompanionPassword := WebCompanion.Password;
    end
    else
    begin
      FConfig.Settings.WebCompanionEnabled := False;
      FInput.PausePolling(True);
      try
        ShowMessage10FootDialog(Self, I18n.T('settings.companionEnabledLabel'),
          I18n.Fmt('settings.companionStartErr', ['err', WebCompanion.LastError]), mtError, False);
      finally
        ActivateModalOverlayForm(Self);
        FInput.PausePolling(False);
      end;
    end;
  end;
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.CycleWebCompanionPort(Delta: Integer);
const
  Ports: array[0..3] of Integer = (8765, 8766, 8080, 9090);
var
  CurIdx, I: Integer;
begin
  CurIdx := 0;
  for I := 0 to 3 do
    if FConfig.Settings.WebCompanionPort = Ports[I] then
    begin
      CurIdx := I;
      Break;
    end;
  CurIdx := (CurIdx + Delta + 4) mod 4;
  FConfig.Settings.WebCompanionPort := Ports[CurIdx];
  if FConfig.Settings.WebCompanionEnabled then
  begin
    if WebCompanion.RestartServer(FConfig.Settings.WebCompanionPort, FConfig.Settings.WebCompanionPassword) then
      FConfig.Settings.WebCompanionPassword := WebCompanion.Password
    else
      FConfig.Settings.WebCompanionEnabled := False;
  end;
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.OpenWebCompanionQR;
begin
  if not WebCompanion.IsRunning then
  begin
    if WebCompanion.StartServer(FConfig.Settings.WebCompanionPort, FConfig.Settings.WebCompanionPassword) then
    begin
      FConfig.Settings.WebCompanionEnabled := True;
      FConfig.Settings.WebCompanionPassword := WebCompanion.Password;
      FChanged := True;
    end
    else
    begin
      FInput.PausePolling(True);
      try
        ShowMessage10FootDialog(Self, I18n.T('settings.companionEnabledLabel'),
          I18n.Fmt('settings.companionStartErr', ['err', WebCompanion.LastError]), mtError, False);
      finally
        ActivateModalOverlayForm(Self);
        FInput.PausePolling(False);
      end;
      Exit;
    end;
  end;
  FInput.PausePolling(True);
  try
    if ShowCompanionQRDialog(Self, FConfig.Settings.AccentColorHex, False) then
    begin
      FConfig.Settings.WebCompanionPassword := WebCompanion.Password;
      FChanged := True;
    end;
  finally
    ActivateModalOverlayForm(Self);
    FInput.PausePolling(False);
  end;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.ToggleAutoCheckUpdates;
begin
  FConfig.Settings.AutoCheckUpdates := not FConfig.Settings.AutoCheckUpdates;
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.CycleIptvCountry(Delta: Integer);
begin
  FConfig.Settings.IptvCountry := CycleIptvCountryCode(FConfig.Settings.IptvCountry, Delta, True);
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.CycleIptvProvider(Delta: Integer);
begin
  FConfig.Settings.IptvProvider := CycleIptvProviderCode(FConfig.Settings.IptvProvider, Delta, False, True);
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.ToggleIptvIncludeFast;
begin
  FConfig.Settings.IptvIncludeFast := not FConfig.Settings.IptvIncludeFast;
  FChanged := True;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.BrowseIptvCustomPlaylistFile;
var
  PickedFile, InitDir: string;
begin
  FInput.PausePolling(True);
  try
    if (FConfig.Settings.IptvCustomPlaylist <> '') and FileExists(FConfig.Settings.IptvCustomPlaylist) then
      InitDir := ExcludeTrailingPathDelimiter(ExtractFileDir(FConfig.Settings.IptvCustomPlaylist))
    else
      InitDir := ExcludeTrailingPathDelimiter(GetUserDir);
    if ShowFilePicker10FootDialog(
         Self,
         I18n.T('settings.iptvCustomFileTitle'),
         InitDir,
         '.m3u;.m3u8;.txt',
         PickedFile
       ) then
    begin
      FConfig.Settings.IptvCustomPlaylist := PickedFile;
      FChanged := True;
    end;
  finally
    ActivateModalOverlayForm(Self);
    FInput.PausePolling(False);
    FPaintBox.Invalidate;
  end;
end;

procedure TSettings10FootForm.EditIptvCustomPlaylistUrl;
var
  TmpVal: string;
begin
  FInput.PausePolling(True);
  try
    TmpVal := FConfig.Settings.IptvCustomPlaylist;
    if ShowVirtualKeyboardDialog(Self, I18n.T('settings.iptvCustomUrlPrompt'), TmpVal) then
    begin
      FConfig.Settings.IptvCustomPlaylist := Trim(TmpVal);
      FChanged := True;
    end;
  finally
    ActivateModalOverlayForm(Self);
    FInput.PausePolling(False);
    FPaintBox.Invalidate;
  end;
end;

procedure TSettings10FootForm.EditIptvCustomEpgUrl;
var
  TmpVal: string;
begin
  FInput.PausePolling(True);
  try
    TmpVal := FConfig.Settings.IptvCustomEpgUrl;
    if ShowVirtualKeyboardDialog(Self, I18n.T('settings.iptvCustomEpgPrompt'), TmpVal) then
    begin
      FConfig.Settings.IptvCustomEpgUrl := Trim(TmpVal);
      FChanged := True;
    end;
  finally
    ActivateModalOverlayForm(Self);
    FInput.PausePolling(False);
    FPaintBox.Invalidate;
  end;
end;

procedure TSettings10FootForm.BrowseIptvCustomEpgFile;
var
  PickedFile, InitDir: string;
begin
  FInput.PausePolling(True);
  try
    if (FConfig.Settings.IptvCustomEpgUrl <> '') and FileExists(FConfig.Settings.IptvCustomEpgUrl) then
      InitDir := ExcludeTrailingPathDelimiter(ExtractFileDir(FConfig.Settings.IptvCustomEpgUrl))
    else
      InitDir := ExcludeTrailingPathDelimiter(GetUserDir);
    if ShowFilePicker10FootDialog(
         Self,
         I18n.T('settings.iptvCustomEpgFileTitle'),
         InitDir,
         '.xml;.gz',
         PickedFile
       ) then
    begin
      FConfig.Settings.IptvCustomEpgUrl := PickedFile;
      FChanged := True;
    end;
  finally
    ActivateModalOverlayForm(Self);
    FInput.PausePolling(False);
    FPaintBox.Invalidate;
  end;
end;

procedure TSettings10FootForm.RunCheckUpdates;
var
  ReqExit: Boolean;
begin
  ReqExit := False;
  FInput.PausePolling(True);
  try
    if ShowUpdate10FootDialog(Self, FConfig, FUpdateInfo, True, ReqExit) then
      FChanged := True;
    if ReqExit then
    begin
      FExitAppRequested := True;
      ModalResult := mrOk;
      Exit;
    end;
  finally
    if not FExitAppRequested then
    begin
      ActivateModalOverlayForm(Self);
      FInput.PausePolling(False);
      FPaintBox.Invalidate;
    end;
  end;
end;

procedure TSettings10FootForm.CycleRestoreChoice(Delta: Integer);
var
  TotalChoices: Integer;
begin
  // Choices: 0..Length(FBackups)-1 = saved backups, last slot = Browse archive...
  TotalChoices := Length(FBackups) + 1;
  if TotalChoices <= 1 then
  begin
    FBackupSelIdx := 0;
    Exit;
  end;
  FBackupSelIdx := (FBackupSelIdx + Delta + TotalChoices) mod TotalChoices;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.RunFullBackup;
var
  AutoName, ChosenDir, DestPath, ErrMsg: string;
  FilesCnt: Integer;
begin
  FInput.PausePolling(True);
  try
    AutoName := GetDefaultBackupArchiveName;
    if ShowFolderPicker10FootDialog(
         Self,
         I18n.T('settings.backupDialogTitle'),
         ExcludeTrailingPathDelimiter(GetBackupDirectory),
         AutoName,
         ChosenDir
       ) then
    begin
      DestPath := IncludeTrailingPathDelimiter(ChosenDir) + AutoName;
      if CreateFullBackupArchive(FConfig, DestPath, FilesCnt, ErrMsg) then
      begin
        LogDiag('INFO', 'Full backup created (' + IntToStr(FilesCnt) + ' files): ' + DestPath);
        RefreshBackupsList;
        FBackupSelIdx := 0;
        ShowMessage10FootDialog(
          Self,
          I18n.T('settings.backupSuccessTitle'),
          I18n.Fmt('settings.backupSuccessMsg', ['files', IntToStr(FilesCnt), 'path', DestPath]),
          mtInformation, False
        );
      end
      else
      begin
        LogDiag('ERROR', 'Full backup failed (' + DestPath + '): ' + ErrMsg);
        ShowMessage10FootDialog(
          Self,
          I18n.T('settings.backupErrorTitle'),
          I18n.Fmt('settings.backupErrorMsg', ['err', ErrMsg]),
          mtError, False
        );
      end;
    end;
  finally
    ActivateModalOverlayForm(Self);
    FInput.PausePolling(False);
    FPaintBox.Invalidate;
  end;
end;

procedure TSettings10FootForm.RunQuickRestore;
var
  ArchivePath, CfgFile, ErrMsg: string;
  AssetsCnt: Integer;
begin
  ArchivePath := '';
  FInput.PausePolling(True);
  try
    if (FBackupSelIdx >= 0) and (FBackupSelIdx < Length(FBackups)) then
      ArchivePath := FBackups[FBackupSelIdx]
    else
    begin
      if not ShowFilePicker10FootDialog(
               Self,
               I18n.T('settings.restoreDialogTitle'),
               ExcludeTrailingPathDelimiter(GetBackupDirectory),
               '.zip;.tar.gz;.tgz',
               ArchivePath
             ) then
        Exit;
    end;

    if (ArchivePath = '') or (not FileExists(ArchivePath)) then Exit;

    if not ShowMessage10FootDialog(
         Self,
         I18n.T('settings.restoreConfirmTitle'),
         I18n.Fmt('settings.restoreConfirmMsg', ['name', ExtractFileName(ArchivePath)]),
         mtConfirmation, True
       ) then Exit;

    CfgFile := IncludeTrailingPathDelimiter(GetUserDataDir) + 'launcher_config.json';
    if RestoreFullBackupArchive(ArchivePath, FConfig, CfgFile, AssetsCnt, ErrMsg) then
    begin
      LogDiag('INFO', 'Backup restored from "' + ArchivePath + '" (' +
        IntToStr(Length(FConfig.Tabs)) + ' categories, ' + IntToStr(AssetsCnt) + ' assets)');
      FChanged := True;
      I18n.LoadLanguage(FConfig.Settings.Language);
      FStartOnBoot := IsAutostartEnabled;
      FSelectedTabRow := 0;
      SyncBrowserIndex;
      RefreshBackupsList;
      ShowMessage10FootDialog(
        Self,
        I18n.T('settings.restoreSuccessTitle'),
        I18n.Fmt('settings.restoreSuccessMsg', [
          'tabs', IntToStr(Length(FConfig.Tabs)),
          'assets', IntToStr(AssetsCnt)
        ]),
        mtInformation, False
      );
      ModalResult := mrOk;
    end
    else
    begin
      LogDiag('ERROR', 'Backup restore failed ("' + ArchivePath + '"): ' + ErrMsg);
      ShowMessage10FootDialog(
        Self,
        I18n.T('settings.restoreErrorTitle'),
        I18n.Fmt('settings.restoreErrorMsg', ['err', ErrMsg]),
        mtError, False
      );
    end;
  finally
    ActivateModalOverlayForm(Self);
    FInput.PausePolling(False);
    FPaintBox.Invalidate;
  end;
end;

procedure TSettings10FootForm.ActivateChoice;
var
  PickedFile, NewName: string;
  RowId: Integer;
begin
  if FFocusIdx = SETTINGS_IDX_TABS then
  begin
    FFocusIdx := 1;
    EnsureSettingsRowVisible;
    FPaintBox.Invalidate;
    Exit;
  end;

  if FFocusIdx = GetApplyFocusIdx then
  begin
    ModalResult := mrOk;
    Exit;
  end;

  if FActiveTab = 2 then
  begin
    case FFocusIdx of
      SETTINGS_CAT_IDX_LIST:
        FFocusIdx := SETTINGS_CAT_IDX_BTNS;
      SETTINGS_CAT_IDX_BTNS:
        case FCatBtnIdx of
          0:
            begin
              NewName := '';
              FInput.PausePolling(True);
              try
                if ShowVirtualKeyboardDialog(Self, I18n.T('settings.promptNewCategory'), NewName) then
                begin
                  if Trim(NewName) <> '' then
                  begin
                    FConfig.AddTab(Trim(NewName));
                    FSelectedTabRow := High(FConfig.Tabs);
                    FChanged := True;
                  end;
                end;
              finally
                ActivateModalOverlayForm(Self);
                FInput.PausePolling(False);
              end;
            end;
          1:
            CycleSelectedTabIcon(1);
          2:
            if (FSelectedTabRow > 0) and (FSelectedTabRow <= High(FConfig.Tabs)) then
            begin
              FConfig.MoveTab(FSelectedTabRow, FSelectedTabRow - 1);
              Dec(FSelectedTabRow);
              FChanged := True;
            end;
          3:
            if (FSelectedTabRow >= 0) and (FSelectedTabRow < High(FConfig.Tabs)) then
            begin
              FConfig.MoveTab(FSelectedTabRow, FSelectedTabRow + 1);
              Inc(FSelectedTabRow);
              FChanged := True;
            end;
          4:
            if (Length(FConfig.Tabs) > 1) and (FSelectedTabRow >= 0) and (FSelectedTabRow <= High(FConfig.Tabs)) then
            begin
              FConfig.RemoveTab(FSelectedTabRow);
              if FSelectedTabRow > High(FConfig.Tabs) then FSelectedTabRow := High(FConfig.Tabs);
              FChanged := True;
            end;
        end;
    end;
    FPaintBox.Invalidate;
    Exit;
  end;

  RowId := GetRowIdForSlot(FActiveTab, FFocusIdx - 1);
  case RowId of
    0:
      begin
        FInput.PausePolling(True);
        try
          if ShowFilePicker10FootDialog(
               Self,
               I18n.T('settings.fbTitleWallpaper'),
               GetDefaultPicturesDir,
               '.jpg;.jpeg;.png;.bmp;.webp',
               PickedFile
             ) then
          begin
            FConfig.Settings.WallpaperPath := CopyFileToUserAssets(PickedFile, 'wallpapers');
            FChanged := True;
          end;
        finally
          ActivateModalOverlayForm(Self);
          FInput.PausePolling(False);
        end;
      end;
    1: CycleLanguage(1);
    2: CycleAccentColor(1);
    3: CycleTileScale(1);
    20: ToggleTileRoundedCorners;
    21: ToggleShowFavRecentTab;
    4: CycleDefaultBrowser(1);
    5: CycleTargetMonitor(1);
    6: ToggleHeaderStatus;
    7: ToggleAutostart;
    29: ToggleHomeButtonAction;
    30: ToggleWaylandSession;
    8: TogglePreventScreenSleep;
    27: CycleIdleDimMinutes(1);
    28: CycleIdleDimPercent(1);
    15: ToggleSuspendOnDisplayOff;
    16: CycleSuspendDisplayOutput(1);
    17: CycleSuspendDisplayDelay(1);
    9: ToggleUiSounds;
    18: ToggleWebCompanion;
    19: OpenWebCompanionQR;
    22: CycleIptvCountry(1);
    23: CycleIptvProvider(1);
    24: ToggleIptvIncludeFast;
    25: BrowseIptvCustomPlaylistFile;
    26: EditIptvCustomEpgUrl;
    10: RunFullBackup;
    11: RunQuickRestore;
    12: ToggleAutoCheckUpdates;
    13: RunCheckUpdates;
    14: CycleLayoutModeSetting(1);
  end;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.HandleNav(Sender: TObject; aAction: TNavAction);
var
  RowId, MaxFocus: Integer;
begin
  MaxFocus := GetApplyFocusIdx;
  case aAction of
    naPrevTab:
      begin
        SwitchSettingsTab(FActiveTab - 1, FFocusIdx = SETTINGS_IDX_TABS);
        Exit;
      end;
    naNextTab:
      begin
        SwitchSettingsTab(FActiveTab + 1, FFocusIdx = SETTINGS_IDX_TABS);
        Exit;
      end;
    naUp:
      begin
        if (FActiveTab = 2) and (FFocusIdx = SETTINGS_CAT_IDX_LIST) and (FSelectedTabRow > 0) then
          Dec(FSelectedTabRow)
        else if FFocusIdx > SETTINGS_IDX_TABS then
        begin
          Dec(FFocusIdx);
          if (FActiveTab = 2) and (FFocusIdx = SETTINGS_CAT_IDX_LIST) and (Length(FConfig.Tabs) > 0) then
          begin
            if (FSelectedTabRow < 0) or (FSelectedTabRow > High(FConfig.Tabs)) then
              FSelectedTabRow := High(FConfig.Tabs);
          end;
        end;
        EnsureSettingsRowVisible;
      end;
    naDown:
      begin
        if (FActiveTab = 2) and (FFocusIdx = SETTINGS_CAT_IDX_LIST) and (FSelectedTabRow < High(FConfig.Tabs)) then
          Inc(FSelectedTabRow)
        else if FFocusIdx < MaxFocus then
        begin
          Inc(FFocusIdx);
          if (FActiveTab = 2) and (FFocusIdx = SETTINGS_CAT_IDX_LIST) and (Length(FConfig.Tabs) > 0) then
            FSelectedTabRow := 0;
        end;
        EnsureSettingsRowVisible;
      end;
    naLeft:
      begin
        if FFocusIdx = SETTINGS_IDX_TABS then
        begin
          SwitchSettingsTab(FActiveTab - 1, True);
          Exit;
        end
        else if FActiveTab = 2 then
        begin
          case FFocusIdx of
            SETTINGS_CAT_IDX_LIST: CycleSelectedTabIcon(-1);
            SETTINGS_CAT_IDX_BTNS: if FCatBtnIdx > 0 then Dec(FCatBtnIdx);
          end;
        end
        else
        begin
          RowId := GetRowIdForSlot(FActiveTab, FFocusIdx - 1);
          case RowId of
            1: CycleLanguage(-1);
            2: CycleAccentColor(-1);
            3: CycleTileScale(-1);
            20: ToggleTileRoundedCorners;
            21: ToggleShowFavRecentTab;
            4: CycleDefaultBrowser(-1);
            5: CycleTargetMonitor(-1);
            6: ToggleHeaderStatus;
            7: ToggleAutostart;
            29: ToggleHomeButtonAction;
            30: ToggleWaylandSession;
            8: TogglePreventScreenSleep;
            27: CycleIdleDimMinutes(-1);
            28: CycleIdleDimPercent(-1);
            15: ToggleSuspendOnDisplayOff;
            16: CycleSuspendDisplayOutput(-1);
            17: CycleSuspendDisplayDelay(-1);
            9: ToggleUiSounds;
            18: ToggleWebCompanion;
            19: CycleWebCompanionPort(-1);
            22: CycleIptvCountry(-1);
            23: CycleIptvProvider(-1);
            24: ToggleIptvIncludeFast;
            25: EditIptvCustomPlaylistUrl;
            26: BrowseIptvCustomEpgFile;
            11: CycleRestoreChoice(-1);
            12: ToggleAutoCheckUpdates;
            14: CycleLayoutModeSetting(-1);
          end;
        end;
      end;
    naRight:
      begin
        if FFocusIdx = SETTINGS_IDX_TABS then
        begin
          SwitchSettingsTab(FActiveTab + 1, True);
          Exit;
        end
        else if FActiveTab = 2 then
        begin
          case FFocusIdx of
            SETTINGS_CAT_IDX_LIST: CycleSelectedTabIcon(1);
            SETTINGS_CAT_IDX_BTNS: if FCatBtnIdx < 4 then Inc(FCatBtnIdx);
          end;
        end
        else
        begin
          RowId := GetRowIdForSlot(FActiveTab, FFocusIdx - 1);
          case RowId of
            1: CycleLanguage(1);
            2: CycleAccentColor(1);
            3: CycleTileScale(1);
            20: ToggleTileRoundedCorners;
            21: ToggleShowFavRecentTab;
            4: CycleDefaultBrowser(1);
            5: CycleTargetMonitor(1);
            6: ToggleHeaderStatus;
            7: ToggleAutostart;
            29: ToggleHomeButtonAction;
            30: ToggleWaylandSession;
            8: TogglePreventScreenSleep;
            27: CycleIdleDimMinutes(1);
            28: CycleIdleDimPercent(1);
            15: ToggleSuspendOnDisplayOff;
            16: CycleSuspendDisplayOutput(1);
            17: CycleSuspendDisplayDelay(1);
            9: ToggleUiSounds;
            18: ToggleWebCompanion;
            19: CycleWebCompanionPort(1);
            22: CycleIptvCountry(1);
            23: CycleIptvProvider(1);
            24: ToggleIptvIncludeFast;
            25: EditIptvCustomPlaylistUrl;
            26: BrowseIptvCustomEpgFile;
            11: CycleRestoreChoice(1);
            12: ToggleAutoCheckUpdates;
            14: CycleLayoutModeSetting(1);
          end;
        end;
      end;
    naConfirm: ActivateChoice;
    naBack: ModalResult := mrOk;
  end;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.OnKeyDownSettings(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_SPACE then
  begin
    Key := 0;
    HandleNav(Self, naConfirm);
    Exit;
  end;
  if Key = VK_HOME then
  begin
    Key := 0;
    FFocusIdx := SETTINGS_IDX_TABS;
    EnsureSettingsRowVisible;
    FPaintBox.Invalidate;
    Exit;
  end;
  if Key = VK_END then
  begin
    Key := 0;
    FFocusIdx := GetApplyFocusIdx;
    EnsureSettingsRowVisible;
    FPaintBox.Invalidate;
    Exit;
  end;
  FInput.HandleFormKeyDown(Key, Shift);
end;

procedure TSettings10FootForm.OnMouseWheelSettings(Sender: TObject; Shift: TShiftState;
  WheelDelta: Integer; MousePos: TPoint; var Handled: Boolean);
var
  RowCnt: Integer;
begin
  if FActiveTab = 2 then
  begin
    if (MousePos.Y >= 152) and (MousePos.Y <= 528) and (Length(FConfig.Tabs) > 0) then
    begin
      if (WheelDelta < 0) and (FSelectedTabRow < High(FConfig.Tabs)) then
        Inc(FSelectedTabRow)
      else if (WheelDelta > 0) and (FSelectedTabRow > 0) then
        Dec(FSelectedTabRow);
      FFocusIdx := SETTINGS_CAT_IDX_LIST;
      Handled := True;
      FPaintBox.Invalidate;
    end;
  end
  else
  begin
    RowCnt := GetTabRowCount(FActiveTab);
    if (RowCnt > SETTINGS_VIS_ROWS) and (MousePos.Y >= 116) and (MousePos.Y <= 580) then
    begin
      if WheelDelta < 0 then
      begin
        if FSettingsScroll < RowCnt - SETTINGS_VIS_ROWS then
          Inc(FSettingsScroll);
      end
      else if WheelDelta > 0 then
      begin
        if FSettingsScroll > 0 then
          Dec(FSettingsScroll);
      end;
      Handled := True;
      FPaintBox.Invalidate;
    end;
  end;
end;

procedure TSettings10FootForm.OnMouseSettings(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
var
  I, StartIdx, SlotIdx, BtnW, BtnIdx, TabW, TabIdx, RowCnt: Integer;
begin
  if Button <> mbLeft then Exit;
  // Top navigable section tab bar (Y = 60..104, 3 tabs)
  if (Y >= 60) and (Y <= 104) and (X >= 36) and (X <= Width - 36) then
  begin
    TabW := (Width - 72 - 24) div SETTINGS_TAB_COUNT;
    TabIdx := (X - 36) div (TabW + 12);
    if TabIdx < 0 then TabIdx := 0;
    if TabIdx >= SETTINGS_TAB_COUNT then TabIdx := SETTINGS_TAB_COUNT - 1;
    SwitchSettingsTab(TabIdx, True);
    Exit;
  end;

  if FActiveTab = 2 then
  begin
    // Categories list (Y = 156..524, 8 slots * 46px)
    if (Y >= 156) and (Y <= 524) and (X >= 36) and (X <= Width - 36) then
    begin
      StartIdx := 0;
      if FSelectedTabRow >= SETTINGS_MAX_VIS_TABS then
        StartIdx := FSelectedTabRow - SETTINGS_MAX_VIS_TABS + 1;
      SlotIdx := (Y - 156) div 46;
      I := StartIdx + SlotIdx;
      if (I >= 0) and (I <= High(FConfig.Tabs)) then
      begin
        FSelectedTabRow := I;
        FFocusIdx := SETTINGS_CAT_IDX_LIST;
        // Clicking the right-hand icon badge cycles the category icon immediately
        if X >= Width - 280 then
          CycleSelectedTabIcon(1);
      end;
      FPaintBox.Invalidate;
      Exit;
    end;

    // Category action buttons bar (Y = 540..588, 5 buttons: + New | Icon | Move Up | Move Down | Delete)
    if (Y >= 540) and (Y <= 588) and (X >= 36) and (X <= Width - 36) then
    begin
      BtnW := (Width - 72 - 48) div 5;
      BtnIdx := (X - 36) div (BtnW + 12);
      if BtnIdx < 0 then BtnIdx := 0;
      if BtnIdx > 4 then BtnIdx := 4;
      FFocusIdx := SETTINGS_CAT_IDX_BTNS;
      FCatBtnIdx := BtnIdx;
      ActivateChoice;
      Exit;
    end;
  end
  else
  begin
    // Settings rows for Tab 0 (Appearance & Tiles) or Tab 1 (System & Updates)
    RowCnt := GetTabRowCount(FActiveTab);
    if (Y >= 120) and (Y <= 576) and (X >= 36) and (X <= Width - 36) then
    begin
      SlotIdx := (Y - 120) div 64;
      if (SlotIdx >= 0) and (SlotIdx < SETTINGS_VIS_ROWS) then
      begin
        I := FSettingsScroll + SlotIdx;
        if (I >= 0) and (I < RowCnt) then
        begin
          FFocusIdx := I + 1;
          ActivateChoice;
          Exit;
        end;
      end;
    end;
  end;

  // Apply & Close button
  if (Y >= Height - 74) and (X >= Width - 280) then
  begin
    FFocusIdx := GetApplyFocusIdx;
    ActivateChoice;
  end;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.OnPaintSettings(Sender: TObject);
var
  C: TCanvas;
  FocusCol, StateCol, SwatchCol, IconCol: TColor;
  I, RowSlot, RowId, RowCnt, StartIdx, EndIdx, SlotIdx, Cnt, BtnW, TabW, BX, MonIdx, IconIdx: Integer;
  R, SwR, IconR: TRect;
  LabelTxt, ValTxt, HintTxt, CountStr, BtnLbl, ScaleCode, IconIdStr, IconBadgeTxt: string;
  TabLabels: array[0..SETTINGS_TAB_COUNT - 1] of string;
  CatBtnLabels: array[0..4] of string;
  AccentNameIdx: Integer;
  OutIdStr: string;
  FoundOut: Boolean;
begin
  C := FPaintBox.Canvas;
  FocusCol := HexToColorDef(FConfig.Settings.AccentColorHex, RGBToColor(56, 189, 248));

  C.Brush.Style := bsSolid;
  C.Brush.Color := $121216;
  C.FillRect(0, 0, Width, Height);
  C.Pen.Color := $3F3F46;
  C.Pen.Width := 1;
  C.RoundRect(1, 1, Width - 1, Height - 1, 20, 20);

  // Header title + current compiled version
  C.Brush.Style := bsClear;
  C.Font.Name := 'Outfit';
  C.Font.Size := 20;
  C.Font.Style := [fsBold];
  C.Font.Color := clWhite;
  C.TextOut(36, 16, I18n.T('settings.title'));

  C.Font.Size := 11;
  C.Font.Style := [fsBold];
  C.Font.Color := $A1A1AA;
  BtnLbl := 'v' + NormalizeVersionStr(APP_VERSION);
  C.TextOut(Width - 36 - C.TextWidth(BtnLbl), 24, BtnLbl);

  // Top navigable section tab bar (Appearance & Tiles | System & Updates | Categories)
  TabLabels[0] := I18n.T('settings.tabAppearance');
  TabLabels[1] := I18n.T('settings.tabSystem');
  TabLabels[2] := I18n.T('settings.tabCategories');
  TabW := (Width - 72 - 24) div SETTINGS_TAB_COUNT;

  for I := 0 to SETTINGS_TAB_COUNT - 1 do
  begin
    BX := 36 + I * (TabW + 12);
    R := Rect(BX, 60, BX + TabW, 104);
    C.Brush.Style := bsSolid;
    if I = FActiveTab then
    begin
      if FFocusIdx = SETTINGS_IDX_TABS then
      begin
        C.Brush.Color := FocusCol;
        C.Pen.Color := clWhite;
        C.Pen.Width := 2;
        C.Font.Color := clBlack;
      end
      else
      begin
        C.Brush.Color := $232834;
        C.Pen.Color := FocusCol;
        C.Pen.Width := 2;
        C.Font.Color := clWhite;
      end;
    end
    else
    begin
      C.Brush.Color := $1A1A22;
      C.Pen.Color := $3F3F46;
      C.Pen.Width := 1;
      C.Font.Color := $A1A1AA;
    end;
    C.RoundRect(R, 12, 12);
    C.Pen.Width := 1;
    C.Brush.Style := bsClear;
    C.Font.Size := 13;
    C.Font.Style := [fsBold];
    BtnLbl := TabLabels[I];
    C.TextOut(R.Left + (TabW - C.TextWidth(BtnLbl)) div 2, R.Top + 12, BtnLbl);
  end;

  if FActiveTab = 2 then
  begin
    // Tab 2: Dedicated Categories Management + Icon Picker
    C.Brush.Style := bsClear;
    C.Font.Size := 13;
    C.Font.Style := [fsBold];
    if FFocusIdx = SETTINGS_CAT_IDX_LIST then C.Font.Color := FocusCol else C.Font.Color := $D4D4D8;
    C.TextOut(36, 124, I18n.T('settings.categoriesLabel'));

    StartIdx := 0;
    if FSelectedTabRow >= SETTINGS_MAX_VIS_TABS then
      StartIdx := FSelectedTabRow - SETTINGS_MAX_VIS_TABS + 1;
    EndIdx := StartIdx + SETTINGS_MAX_VIS_TABS - 1;
    if EndIdx > High(FConfig.Tabs) then EndIdx := High(FConfig.Tabs);

    for I := StartIdx to EndIdx do
    begin
      SlotIdx := I - StartIdx;
      R := Rect(36, 156 + SlotIdx * 46, Width - 36, 156 + SlotIdx * 46 + 40);
      C.Brush.Style := bsSolid;
      if I = FSelectedTabRow then
      begin
        C.Brush.Color := $232834;
        C.Pen.Color := FocusCol;
        if FFocusIdx = SETTINGS_CAT_IDX_LIST then C.Pen.Width := 2 else C.Pen.Width := 1;
      end
      else
      begin
        C.Brush.Color := $1A1A20;
        C.Pen.Color := $2F2F37;
        C.Pen.Width := 1;
      end;
      C.RoundRect(R, 10, 10);
      C.Pen.Width := 1;

      IconIdStr := FConfig.Tabs[I].ResolvedIconId;
      IconIdx := GetCategoryIconIndex(IconIdStr);
      IconCol := HexToColorDef(CATEGORY_ICON_PRESETS[IconIdx].ColorHex, FocusCol);
      IconR := Rect(50, R.Top + 10, 70, R.Top + 30);
      DrawCategoryIconVector(C, IconR, IconIdStr, IconCol, 2);

      C.Brush.Style := bsClear;
      C.Font.Size := 13;
      C.Font.Style := [fsBold];
      C.Font.Color := clWhite;
      Cnt := Length(FConfig.Tabs[I].Items);
      if Cnt = 1 then
        CountStr := I18n.Fmt('settings.itemsSingular', ['count', IntToStr(Cnt)])
      else
        CountStr := I18n.Fmt('settings.itemsPlural', ['count', IntToStr(Cnt)]);
      C.TextOut(82, R.Top + 9, IntToStr(I + 1) + '.  ' + FConfig.Tabs[I].DisplayLabel + '   (' + CountStr + ')');

      // Right-aligned icon name badge (Left/Right or click to cycle 18 curated icons)
      IconBadgeTxt := '< ' + GetCategoryIconLabel(IconIdStr) + ' >';
      C.Font.Size := 11;
      C.Font.Style := [fsBold];
      if I = FSelectedTabRow then C.Font.Color := FocusCol else C.Font.Color := $A1A1AA;
      C.TextOut(R.Right - 18 - C.TextWidth(IconBadgeTxt), R.Top + 11, IconBadgeTxt);
    end;

    // Scroll indicators for categories when > 8 categories exist
    C.Brush.Style := bsClear;
    C.Font.Size := 13;
    C.Font.Style := [fsBold];
    if StartIdx > 0 then
    begin
      C.Font.Color := FocusCol;
      C.TextOut(Width - 24, 160, '^');
    end;
    if EndIdx < High(FConfig.Tabs) then
    begin
      C.Font.Color := FocusCol;
      C.TextOut(Width - 24, 500, 'v');
    end;

    // Category action buttons (+ New | Icon | Move Up | Move Down | Delete)
    CatBtnLabels[0] := I18n.T('settings.btnNewCategory');
    CatBtnLabels[1] := I18n.T('settings.btnCycleIcon');
    if (CatBtnLabels[1] = '') or (CatBtnLabels[1] = 'settings.btnCycleIcon') then CatBtnLabels[1] := 'Icon';
    CatBtnLabels[2] := I18n.T('settings.btnMoveUp');
    CatBtnLabels[3] := I18n.T('settings.btnMoveDown');
    CatBtnLabels[4] := I18n.T('settings.btnDeleteCategory');
    BtnW := (Width - 72 - 48) div 5;

    for I := 0 to 4 do
    begin
      BX := 36 + I * (BtnW + 12);
      R := Rect(BX, 540, BX + BtnW, 588);
      C.Brush.Style := bsSolid;
      if (FFocusIdx = SETTINGS_CAT_IDX_BTNS) and (FCatBtnIdx = I) then
      begin
        if I = 4 then
        begin
          C.Brush.Color := RGBToColor(225, 29, 72);
          C.Font.Color := clWhite;
        end
        else
        begin
          C.Brush.Color := FocusCol;
          C.Font.Color := clBlack;
        end;
        C.Pen.Color := clWhite;
        C.Pen.Width := 2;
      end
      else
      begin
        C.Brush.Color := $27272A;
        if I = 4 then C.Font.Color := $FCA5A5 else C.Font.Color := clWhite;
        C.Pen.Color := $52525B;
        C.Pen.Width := 1;
      end;
      C.RoundRect(R, 11, 11);
      C.Pen.Width := 1;
      C.Brush.Style := bsClear;
      C.Font.Size := 13;
      C.Font.Style := [fsBold];
      BtnLbl := CatBtnLabels[I];
      C.TextOut(R.Left + (BtnW - C.TextWidth(BtnLbl)) div 2, R.Top + 13, BtnLbl);
    end;
  end
  else
  begin
    // Tab 0 (Appearance & Tiles) or Tab 1 (System & Updates)
    RowCnt := GetTabRowCount(FActiveTab);
    for SlotIdx := 0 to SETTINGS_VIS_ROWS - 1 do
    begin
      RowSlot := FSettingsScroll + SlotIdx;
      if RowSlot >= RowCnt then Break;
      RowId := GetRowIdForSlot(FActiveTab, RowSlot);

      R := Rect(36, 120 + SlotIdx * 64, Width - 36, 120 + SlotIdx * 64 + 56);
      C.Brush.Style := bsSolid;
      if FFocusIdx = RowSlot + 1 then
      begin
        C.Brush.Color := $232834;
        C.Pen.Color := FocusCol;
        C.Pen.Width := 2;
      end
      else
      begin
        C.Brush.Color := $1B1B22;
        C.Pen.Color := $3F3F46;
        C.Pen.Width := 1;
      end;
      C.RoundRect(R, 12, 12);
      C.Pen.Width := 1;

      LabelTxt := '';
      ValTxt := '';
      HintTxt := I18n.T('settings.languageSwitchHint');
      StateCol := clWhite;

      case RowId of
        14:
          begin
            LabelTxt := I18n.T('settings.layoutModeLabel');
            if (LabelTxt = '') or (LabelTxt = 'settings.layoutModeLabel') then LabelTxt := 'Launcher Layout Style:';
            ValTxt := GetLayoutModeDisplayLabel(FConfig.Settings.LayoutMode);
            StateCol := FocusCol;
          end;
        0:
          begin
            LabelTxt := I18n.T('settings.wallpaperLabel');
            ValTxt := FConfig.Settings.WallpaperPath;
            HintTxt := I18n.T('settings.browseImage');
          end;
        1:
          begin
            LabelTxt := I18n.T('settings.languageLabel');
            if (LowerCase(Trim(FConfig.Settings.Language)) = '') or (LowerCase(Trim(FConfig.Settings.Language)) = 'auto') then
              ValTxt := I18n.Fmt('settings.languageActiveAuto', ['lang', I18n.T('languages.' + I18n.ActiveLanguage)])
            else
              ValTxt := I18n.T('languages.' + I18n.ActiveLanguage);
          end;
        2:
          begin
            LabelTxt := I18n.T('settings.accentColorLabel');
            AccentNameIdx := -1;
            for I := 0 to SETTINGS_ACCENT_COUNT - 1 do
              if LowerCase(Trim(FConfig.Settings.AccentColorHex)) = SETTINGS_ACCENT_HEX[I] then
                AccentNameIdx := I;
            if AccentNameIdx >= 0 then
              ValTxt := SETTINGS_ACCENT_NAMES[AccentNameIdx] + '  (' + UpperCase(FConfig.Settings.AccentColorHex) + ')'
            else
              ValTxt := UpperCase(FConfig.Settings.AccentColorHex);
          end;
        3:
          begin
            LabelTxt := I18n.T('settings.tileScaleLabel');
            ScaleCode := LowerCase(Trim(FConfig.Settings.TileScale));
            if ScaleCode = 'small' then ValTxt := I18n.T('settings.tileScaleSmall')
            else if ScaleCode = 'large' then ValTxt := I18n.T('settings.tileScaleLarge')
            else ValTxt := I18n.T('settings.tileScaleMedium');
          end;
        20:
          begin
            LabelTxt := I18n.T('settings.tileCornersLabel');
            if FConfig.Settings.TileRoundedCorners then
              ValTxt := I18n.T('settings.tileCornersRounded')
            else
              ValTxt := I18n.T('settings.tileCornersSquare');
            StateCol := FocusCol;
          end;
        21:
          begin
            LabelTxt := I18n.T('settings.showFavRecentTabLabel');
            HintTxt := I18n.T('settings.autostartToggleHint');
            if FConfig.Settings.ShowFavoritesRecentTab then
            begin
              ValTxt := '[X]  ' + I18n.T('settings.autostartEnabled');
              StateCol := RGBToColor(74, 222, 128);
            end
            else
            begin
              ValTxt := '[ ]  ' + I18n.T('settings.autostartDisabled');
              StateCol := $D4D4D8;
            end;
          end;
        4:
          begin
            LabelTxt := I18n.T('settings.defaultBrowserLabel');
            if (Length(FBrowsers) > 0) and (FBrowserIdx >= 0) and (FBrowserIdx <= High(FBrowsers)) then
              ValTxt := FBrowsers[FBrowserIdx].Name
            else
              ValTxt := FConfig.Settings.DefaultPwaBrowser;
          end;
        5:
          begin
            LabelTxt := I18n.T('settings.monitorLabel');
            MonIdx := FConfig.Settings.TargetMonitorIndex;
            if (MonIdx < 0) or (MonIdx >= Screen.MonitorCount) then
              ValTxt := I18n.T('settings.monitorAuto')
            else
              ValTxt := I18n.Fmt('settings.monitorItem', [
                'idx', IntToStr(MonIdx + 1),
                'w', IntToStr(Screen.Monitors[MonIdx].Width),
                'h', IntToStr(Screen.Monitors[MonIdx].Height)
              ]);
          end;
        6:
          begin
            LabelTxt := I18n.T('settings.headerStatusLabel');
            HintTxt := I18n.T('settings.autostartToggleHint');
            if FConfig.Settings.ShowHeaderStatus then
            begin
              ValTxt := '[X]  ' + I18n.T('settings.autostartEnabled');
              StateCol := RGBToColor(74, 222, 128);
            end
            else
            begin
              ValTxt := '[ ]  ' + I18n.T('settings.autostartDisabled');
              StateCol := $D4D4D8;
            end;
          end;
        7:
          begin
            LabelTxt := I18n.T('settings.autostartLabel');
            HintTxt := I18n.T('settings.autostartToggleHint');
            if FStartOnBoot then
            begin
              ValTxt := '[X]  ' + I18n.T('settings.autostartEnabled');
              StateCol := RGBToColor(74, 222, 128);
            end
            else
            begin
              ValTxt := '[ ]  ' + I18n.T('settings.autostartDisabled');
              StateCol := $D4D4D8;
            end;
          end;
        29:
          begin
            LabelTxt := I18n.T('settings.homeButtonLabel');
            HintTxt := I18n.T('settings.autostartToggleHint');
            if LowerCase(Trim(FConfig.Settings.HomeButtonAction)) = 'return' then
            begin
              ValTxt := I18n.T('settings.homeButtonReturn');
              StateCol := FocusCol;
            end
            else
            begin
              ValTxt := I18n.T('settings.homeButtonClose');
              StateCol := clWhite;
            end;
          end;
        30:
          begin
            LabelTxt := I18n.T('settings.waylandSessionLabel');
            HintTxt := I18n.T('settings.waylandSessionHint');
            if FWaylandSessionReg then
            begin
              ValTxt := '[X]  ' + I18n.T('settings.autostartEnabled');
              StateCol := RGBToColor(74, 222, 128);
            end
            else if not IsGamescopeInstalled then
            begin
              ValTxt := '[ ]  ' + I18n.T('settings.autostartDisabled') + ' (gamescope)';
              StateCol := $71717A;
            end
            else
            begin
              ValTxt := '[ ]  ' + I18n.T('settings.autostartDisabled');
              StateCol := $D4D4D8;
            end;
          end;
        8:
          begin
            LabelTxt := I18n.T('settings.preventSleepLabel');
            HintTxt := I18n.T('settings.autostartToggleHint');
            if FConfig.Settings.PreventScreenSleep then
            begin
              ValTxt := '[X]  ' + I18n.T('settings.autostartEnabled');
              StateCol := RGBToColor(74, 222, 128);
            end
            else
            begin
              ValTxt := '[ ]  ' + I18n.T('settings.autostartDisabled');
              StateCol := $D4D4D8;
            end;
          end;
        27:
          begin
            LabelTxt := I18n.T('settings.idleDimLabel');
            if FConfig.Settings.IdleDimMinutes <= 0 then
            begin
              ValTxt := I18n.T('settings.idleDimOff');
              StateCol := $D4D4D8;
            end
            else
            begin
              ValTxt := I18n.Fmt('settings.idleDimVal', ['min', IntToStr(FConfig.Settings.IdleDimMinutes)]);
              StateCol := RGBToColor(74, 222, 128);
            end;
          end;
        28:
          begin
            LabelTxt := I18n.T('settings.idleDimLevelLabel');
            ValTxt := IntToStr(FConfig.Settings.IdleDimPercent) + '%';
            if FConfig.Settings.IdleDimMinutes <= 0 then
              StateCol := $71717A
            else
              StateCol := clWhite;
          end;
        15:
          begin
            LabelTxt := I18n.T('settings.suspendDisplayOffLabel');
            HintTxt := I18n.T('settings.autostartToggleHint');
            if FConfig.Settings.SuspendOnDisplayOff then
            begin
              ValTxt := '[X]  ' + I18n.T('settings.autostartEnabled');
              StateCol := RGBToColor(74, 222, 128);
            end
            else
            begin
              ValTxt := '[ ]  ' + I18n.T('settings.autostartDisabled');
              StateCol := $D4D4D8;
            end;
          end;
        16:
          begin
            LabelTxt := I18n.T('settings.suspendDisplayOutputLabel');
            OutIdStr := Trim(FConfig.Settings.SuspendDisplayOutput);
            if OutIdStr = '' then
              ValTxt := I18n.T('settings.suspendDisplayAuto')
            else if SameText(OutIdStr, 'cec') then
              ValTxt := I18n.T('settings.suspendDisplayCecOnly')
            else
            begin
              FoundOut := False;
              for I := 0 to High(FDisplayOutputs) do
                if SameText(FDisplayOutputs[I].Id, OutIdStr) then
                begin
                  if FDisplayOutputs[I].IsPoweredOn then
                    ValTxt := FDisplayOutputs[I].LabelText + '  [ON]'
                  else
                    ValTxt := FDisplayOutputs[I].LabelText + '  [OFF]';
                  FoundOut := True;
                  Break;
                end;
              if not FoundOut then
                ValTxt := OutIdStr + '  [OFF]';
            end;
            if not FConfig.Settings.SuspendOnDisplayOff then
              StateCol := $71717A
            else
              StateCol := clWhite;
          end;
        17:
          begin
            LabelTxt := I18n.T('settings.suspendDisplayDelayLabel');
            ValTxt := I18n.Fmt('settings.suspendDisplayDelayVal', ['sec', IntToStr(FConfig.Settings.SuspendDisplayDelaySec)]);
            if not FConfig.Settings.SuspendOnDisplayOff then
              StateCol := $71717A
            else
              StateCol := clWhite;
          end;
        9:
          begin
            LabelTxt := I18n.T('settings.uiSoundsLabel');
            HintTxt := I18n.T('settings.autostartToggleHint');
            if FConfig.Settings.UiSoundsEnabled then
            begin
              ValTxt := '[X]  ' + I18n.T('settings.autostartEnabled');
              StateCol := RGBToColor(74, 222, 128);
            end
            else
            begin
              ValTxt := '[ ]  ' + I18n.T('settings.autostartDisabled');
              StateCol := $D4D4D8;
            end;
          end;
        18:
          begin
            LabelTxt := I18n.T('settings.companionEnabledLabel');
            HintTxt := I18n.T('settings.autostartToggleHint');
            if FConfig.Settings.WebCompanionEnabled and WebCompanion.IsRunning then
            begin
              ValTxt := '[X]  ' + WebCompanion.ServerURL;
              StateCol := RGBToColor(52, 211, 153);
            end
            else
            begin
              ValTxt := '[ ]  ' + I18n.T('settings.autostartDisabled');
              StateCol := $A1A1AA;
            end;
          end;
        19:
          begin
            LabelTxt := I18n.T('settings.companionQrLabel');
            HintTxt := I18n.T('settings.companionQrHint');
            if FConfig.Settings.WebCompanionEnabled and WebCompanion.IsRunning then
            begin
              ValTxt := I18n.Fmt('settings.companionQrVal', ['port', IntToStr(FConfig.Settings.WebCompanionPort)]);
              StateCol := RGBToColor(56, 189, 248);
            end
            else
            begin
              ValTxt := I18n.Fmt('settings.companionPortOnlyVal', ['port', IntToStr(FConfig.Settings.WebCompanionPort)]);
              StateCol := $71717A;
            end;
          end;
        22:
          begin
            LabelTxt := I18n.T('settings.iptvCountryLabel');
            ValTxt := GetIptvCountryLabel(FConfig.Settings.IptvCountry);
            StateCol := FocusCol;
          end;
        23:
          begin
            LabelTxt := I18n.T('settings.iptvProviderLabel');
            ValTxt := GetIptvProviderLabel(FConfig.Settings.IptvProvider);
            StateCol := FocusCol;
          end;
        24:
          begin
            LabelTxt := I18n.T('settings.iptvIncludeFastLabel');
            HintTxt := I18n.T('settings.autostartToggleHint');
            if FConfig.Settings.IptvIncludeFast then
            begin
              ValTxt := '[X]  ' + I18n.T('settings.autostartEnabled');
              StateCol := RGBToColor(74, 222, 128);
            end
            else
            begin
              ValTxt := '[ ]  ' + I18n.T('settings.autostartDisabled');
              StateCol := $D4D4D8;
            end;
          end;
        25:
          begin
            LabelTxt := I18n.T('settings.iptvCustomPlaylistLabel');
            HintTxt := I18n.T('settings.iptvCustomPlaylistHint');
            if Trim(FConfig.Settings.IptvCustomPlaylist) = '' then
            begin
              ValTxt := I18n.T('settings.iptvCustomNone');
              StateCol := $A1A1AA;
            end
            else
            begin
              if FileExists(FConfig.Settings.IptvCustomPlaylist) then
                ValTxt := ExtractFileName(FConfig.Settings.IptvCustomPlaylist)
              else
                ValTxt := FConfig.Settings.IptvCustomPlaylist;
              if Length(ValTxt) > 54 then ValTxt := Copy(ValTxt, 1, 51) + '...';
              StateCol := RGBToColor(56, 189, 248);
            end;
          end;
        26:
          begin
            LabelTxt := I18n.T('settings.iptvCustomEpgLabel');
            HintTxt := I18n.T('settings.iptvCustomEpgHint');
            if Trim(FConfig.Settings.IptvCustomEpgUrl) = '' then
            begin
              ValTxt := I18n.T('settings.iptvCustomEpgAuto');
              StateCol := $A1A1AA;
            end
            else
            begin
              if FileExists(FConfig.Settings.IptvCustomEpgUrl) then
                ValTxt := ExtractFileName(FConfig.Settings.IptvCustomEpgUrl)
              else
                ValTxt := FConfig.Settings.IptvCustomEpgUrl;
              if Length(ValTxt) > 54 then ValTxt := Copy(ValTxt, 1, 51) + '...';
              StateCol := RGBToColor(56, 189, 248);
            end;
          end;
        10:
          begin
            LabelTxt := I18n.T('settings.backupLabel');
            {$IFDEF WINDOWS}
            ValTxt := I18n.Fmt('settings.backupValue', ['fmt', 'ZIP', 'count', IntToStr(Length(FBackups))]);
            {$ELSE}
            ValTxt := I18n.Fmt('settings.backupValue', ['fmt', 'TAR.GZ', 'count', IntToStr(Length(FBackups))]);
            {$ENDIF}
            HintTxt := I18n.T('settings.backupHint');
            StateCol := RGBToColor(56, 189, 248);
          end;
        11:
          begin
            LabelTxt := I18n.T('settings.restoreLabel');
            HintTxt := I18n.T('settings.restoreHint');
            if (FBackupSelIdx >= 0) and (FBackupSelIdx < Length(FBackups)) then
            begin
              if FBackupSelIdx = 0 then
                ValTxt := I18n.Fmt('settings.restoreLatestTag', ['name', ExtractFileName(FBackups[0])])
              else
                ValTxt := ExtractFileName(FBackups[FBackupSelIdx]);
              StateCol := RGBToColor(251, 191, 36);
            end
            else
            begin
              ValTxt := I18n.T('settings.restoreBrowse');
              StateCol := clWhite;
            end;
          end;
        12:
          begin
            LabelTxt := I18n.T('settings.autoUpdatesLabel');
            HintTxt := I18n.T('settings.autostartToggleHint');
            if FConfig.Settings.AutoCheckUpdates then
            begin
              ValTxt := '[X]  ' + I18n.T('settings.autostartEnabled');
              StateCol := RGBToColor(74, 222, 128);
            end
            else
            begin
              ValTxt := '[ ]  ' + I18n.T('settings.autostartDisabled');
              StateCol := $D4D4D8;
            end;
          end;
        13:
          begin
            LabelTxt := I18n.T('settings.checkUpdatesLabel');
            HintTxt := I18n.T('settings.checkUpdatesHint');
            if FUpdateInfo.Success and FUpdateInfo.UpdateAvailable then
            begin
              ValTxt := I18n.Fmt('settings.updateAvailableVal', ['ver', FUpdateInfo.LatestVersion]);
              StateCol := RGBToColor(74, 222, 128);
            end
            else
            begin
              ValTxt := I18n.Fmt('settings.currentVersionVal', ['ver', NormalizeVersionStr(APP_VERSION)]);
              StateCol := RGBToColor(56, 189, 248);
            end;
          end;
      end;

      C.Brush.Style := bsClear;
      C.Font.Size := 10;
      C.Font.Style := [];
      C.Font.Color := $A1A1AA;
      C.TextOut(54, R.Top + 7, LabelTxt);

      C.Font.Size := 13;
      C.Font.Style := [fsBold];
      if RowId = 2 then
      begin
        SwatchCol := HexToColorDef(FConfig.Settings.AccentColorHex, FocusCol);
        SwR := Rect(54, R.Top + 28, 74, R.Top + 46);
        C.Brush.Style := bsSolid;
        C.Brush.Color := SwatchCol;
        C.Pen.Color := clWhite;
        C.RoundRect(SwR, 5, 5);
        C.Brush.Style := bsClear;
        C.Font.Color := clWhite;
        C.TextOut(84, R.Top + 26, ValTxt);
      end
      else
      begin
        C.Font.Color := StateCol;
        C.TextOut(54, R.Top + 26, ValTxt);
      end;

      C.Font.Size := 11;
      C.Font.Style := [fsBold];
      C.Font.Color := FocusCol;
      C.TextOut(Width - 54 - C.TextWidth(HintTxt), R.Top + 19, HintTxt);
    end;

    // Scroll indicators for settings viewport when rows exceed SETTINGS_VIS_ROWS
    C.Brush.Style := bsClear;
    C.Font.Size := 13;
    C.Font.Style := [fsBold];
    if FSettingsScroll > 0 then
    begin
      C.Font.Color := FocusCol;
      C.TextOut(Width - 24, 124, '^');
    end;
    if FSettingsScroll + SETTINGS_VIS_ROWS < RowCnt then
    begin
      C.Font.Color := FocusCol;
      C.TextOut(Width - 24, 542, 'v');
    end;
  end;

  // Footer navigation hint + Apply & Close button
  C.Brush.Style := bsClear;
  C.Font.Size := 10;
  C.Font.Style := [];
  C.Font.Color := $A1A1AA;
  C.TextOut(36, Height - 56, I18n.T('settings.tabNavHint'));

  C.Brush.Style := bsSolid;
  if FFocusIdx = GetApplyFocusIdx then
  begin
    C.Brush.Color := FocusCol;
    C.Pen.Color := clWhite;
    C.Pen.Width := 2;
    C.Font.Color := clBlack;
  end
  else
  begin
    C.Brush.Color := clWhite;
    C.Pen.Color := clWhite;
    C.Pen.Width := 1;
    C.Font.Color := clBlack;
  end;
  C.RoundRect(Width - 280, Height - 74, Width - 36, Height - 24, 12, 12);
  C.Pen.Width := 1;
  C.Brush.Style := bsClear;
  C.Font.Size := 14;
  C.Font.Style := [fsBold];
  BtnLbl := I18n.T('settings.btnApplyClose');
  C.TextOut(Width - 280 + (244 - C.TextWidth(BtnLbl)) div 2, Height - 60, BtnLbl);
end;

function ShowSettingsAndTabsDialog(
  AOwner: TComponent;
  Config: TLauncherConfig;
  const AInitialUpdateInfo: TUpdateCheckInfo;
  out ExitAppRequested: Boolean
): Boolean;
var
  F: TSettings10FootForm;
begin
  ExitAppRequested := False;
  F := TSettings10FootForm.Create10Foot(AOwner, Config, AInitialUpdateInfo);
  try
    ShowModalOverOwner(AOwner, F);
    Result := F.Changed;
    ExitAppRequested := F.ExitAppRequested;
  finally
    F.Free;
  end;
end;

end.
