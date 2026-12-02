unit uMainForm;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, Dialogs, ExtCtrls, Process,
  IntfGraphics, GraphType, FPImage,
  uTypes, uInputManager, uAppDiscovery, uSystemPower, uConfigDialog, uI18n;

type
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
  private
    FConfig: TLauncherConfig;
    FConfigFile: string;
    FInputMgr: TInputManager;
    FWallpaper: TPicture;
    FTileGlass: TBitmap;
    FTopBtnGlass: TBitmap;
    FOverlayGlass: TBitmap;
    FActiveTabIndex: Integer;
    FSelectedTileIndex: Integer;
    FScrollRow: Integer;
    FFocusOnTabs: Boolean;
    FSubmenuStack: array of TLauncherItem;
    FRunningProcess: TProcess;
    FRunningProcessPid: Integer;
    FRunningCommandLine: string;
    FRunningSharedPwa: Boolean;
    FRunningShellApp: Boolean;
    FPendingMinimize: Boolean;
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
    FActiveAntiMicroXProfile: string;
    FAntiMicroXPid: Integer;
    FVirtualKeyboardOpen: Boolean;
    FShowPowerOverlay: Boolean;
    FPowerSelection: Integer;
    FClockText: string;
    FTabRects: array of TRect;
    FAddCatRect, FSettingsRect, FExitRect: TRect;
    function CreateTranslucentRoundedBitmap(aW, aH, aRadius: Integer; aCol: TColor; aAlphaPct: Integer): TBitmap;
    procedure DrawOutlinedText(aCanvas: TCanvas; aX, aY: Integer; const aText: string; aTextColor: TColor = clWhite);
    procedure DrawFolderCategoryIcon(aCanvas: TCanvas; const aIconR: TRect; const aIconKey: string; aAccentCol: TColor);
    procedure HandleNavAction(Sender: TObject; aAction: TNavAction);
    procedure HandleDeviceChanged(Sender: TObject; aNewMode: TInputDeviceMode);
    procedure HandleFocusGuardChanged(Sender: TObject; aIsSuspended: Boolean);
    function GetCurrentItemsCount: Integer;
    function GetCurrentItem(aIdx: Integer): TLauncherItem;
    function GetGridCols: Integer;
    function GetGridVisibleRows: Integer;
    procedure EnsureSelectedRowVisible;
    procedure LoadApplicationIcon;
    procedure ReloadWallpaper;
    procedure OpenAddOrEditDialog(aEditSelected: Boolean);
    procedure DeleteSelectedWithConfirm;
    procedure OpenSettingsDialog;
    procedure CreateNewCategoryPrompt;
    procedure LaunchSelected;
    procedure CompleteDeferredMinimize(aFocusExternalWnd: PtrUInt);
    procedure RestoreLauncherToForeground;
    procedure FinishExternalAppSession(aRestoreWindow: Boolean);
    procedure OpenExternalVirtualKeyboard;
    procedure KillRunningExternalApp;
    procedure ExecutePowerChoice(aIdx: Integer);
    procedure DrawBottomHints(aCanvas: TCanvas; aW, aH: Integer);
    procedure DrawPowerOverlay(aCanvas: TCanvas; aW, aH: Integer);
  end;

var
  MainForm: TMainForm;

implementation

{$R *.lfm}

const
  TILE_SIZE = 232;
  TILE_GAP = 28;
  TILE_ICON_SIZE = 116;

function TMainForm.CreateTranslucentRoundedBitmap(aW, aH, aRadius: Integer; aCol: TColor; aAlphaPct: Integer): TBitmap;
var
  Img: TLazIntfImage;
  Desc: TRawImageDescription;
  X, Y, DX, DY: Integer;
  Inside: Boolean;
  FPCol, TransCol: TFPColor;
  RCol, GCol, BCol: Byte;
begin
  Result := TBitmap.Create;
  Img := TLazIntfImage.Create(0, 0);
  try
    Desc.Init_BPP32_B8G8R8A8_BIO_TTB(aW, aH);
    Img.DataDescription := Desc;
    Img.CreateData;

    RedGreenBlue(ColorToRGB(aCol), RCol, GCol, BCol);
    FPCol.Red := RCol shl 8;
    FPCol.Green := GCol shl 8;
    FPCol.Blue := BCol shl 8;
    FPCol.Alpha := Round((aAlphaPct / 100) * $FFFF);
    TransCol.Red := 0;
    TransCol.Green := 0;
    TransCol.Blue := 0;
    TransCol.Alpha := 0;

    for Y := 0 to aH - 1 do
      for X := 0 to aW - 1 do
      begin
        Inside := True;
        if (X < aRadius) and (Y < aRadius) then
        begin DX := aRadius - X; DY := aRadius - Y; Inside := DX * DX + DY * DY <= aRadius * aRadius; end
        else if (X >= aW - aRadius) and (Y < aRadius) then
        begin DX := X - (aW - 1 - aRadius); DY := aRadius - Y; Inside := DX * DX + DY * DY <= aRadius * aRadius; end
        else if (X < aRadius) and (Y >= aH - aRadius) then
        begin DX := aRadius - X; DY := Y - (aH - 1 - aRadius); Inside := DX * DX + DY * DY <= aRadius * aRadius; end
        else if (X >= aW - aRadius) and (Y >= aH - aRadius) then
        begin DX := X - (aW - 1 - aRadius); DY := Y - (aH - 1 - aRadius); Inside := DX * DX + DY * DY <= aRadius * aRadius; end;

        if Inside then Img.Colors[X, Y] := FPCol
        else Img.Colors[X, Y] := TransCol;
      end;

    Result.LoadFromIntfImage(Img);
  finally
    Img.Free;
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
  IconW: Integer;
begin
  IconW := aIconR.Right - aIconR.Left;
  TabR := Rect(aIconR.Left + 10, aIconR.Top + 14, aIconR.Left + (IconW * 45) div 100, aIconR.Top + 34);
  BodyR := Rect(aIconR.Left + 10, aIconR.Top + 26, aIconR.Right - 10, aIconR.Bottom - 12);

  aCanvas.Brush.Style := bsSolid;
  aCanvas.Brush.Color := aAccentCol;
  aCanvas.Pen.Style := psClear;
  aCanvas.RoundRect(TabR, 8, 8);
  aCanvas.RoundRect(BodyR, 14, 14);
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

  aCanvas.Font.Size := 16;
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
  LoadApplicationIcon;

  FConfig := TLauncherConfig.Create;
  if FConfig.LoadFromFile(FConfigFile) then
    I18n.LoadLanguage(FConfig.Settings.Language)
  else
  begin
    I18n.LoadLanguage('auto');
    FConfig.EnsureDefaults;
    FConfig.SaveToFile(FConfigFile);
  end;

  FWallpaper := TPicture.Create;
  ReloadWallpaper;

  // 60% opacity bitmaps for large 232x232 square tiles (7 per row at 1920x1080) and header buttons
  FTileGlass := CreateTranslucentRoundedBitmap(TILE_SIZE, TILE_SIZE, 22, RGBToColor(18, 18, 22), 60);
  FTopBtnGlass := CreateTranslucentRoundedBitmap(128, 40, 10, RGBToColor(24, 24, 30), 60);
  FOverlayGlass := CreateTranslucentRoundedBitmap(560, 390, 20, RGBToColor(16, 16, 20), 82);

  FActiveTabIndex := 0;
  FSelectedTileIndex := 0;
  FScrollRow := 0;
  FFocusOnTabs := False;
  FRunningProcessPid := 0;
  FRunningCommandLine := '';
  FRunningSharedPwa := False;
  FRunningShellApp := False;
  FPendingMinimize := False;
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
  FAntiMicroXPid := -1;
  FShowPowerOverlay := False;
  FPowerSelection := 0;
  FClockText := FormatDateTime('hh:nn', Now);

  FRestoreTimer := TTimer.Create(Self);
  FRestoreTimer.Enabled := False;
  FRestoreTimer.Interval := 220;
  FRestoreTimer.OnTimer := @RestoreTimerTimer;

  FInputMgr := TInputManager.Create(Self);
  FInputMgr.OnNavAction := @HandleNavAction;
  FInputMgr.OnDeviceChanged := @HandleDeviceChanged;
  FInputMgr.OnFocusGuardChanged := @HandleFocusGuardChanged;

  OnShow := @FormShow;
  OnActivate := @FormActivate;
  OnDeactivate := @FormDeactivate;
  OnWindowStateChange := @FormWindowStateChange;
end;

procedure TMainForm.FormShow(Sender: TObject);
begin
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
        FgExtWnd := GetActiveExternalWindowIfTrackable(PtrUInt(Handle), FAntiMicroXPid)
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
  StopAntiMicroXIfRunning(FAntiMicroXPid);
  FreeAndNil(FRunningProcess);
  FInputMgr.Free;
  FWallpaper.Free;
  FTileGlass.Free;
  FTopBtnGlass.Free;
  FOverlayGlass.Free;
  FConfig.Free;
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
  NowStr: string;
begin
  NowStr := FormatDateTime('hh:nn', Now);
  if NowStr <> FClockText then
  begin
    FClockText := NowStr;
    PaintBoxUI.Invalidate;
  end;
end;

procedure TMainForm.FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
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
begin
  Result := (PaintBoxUI.Width - 128 + TILE_GAP) div (TILE_SIZE + TILE_GAP);
  if Result < 1 then Result := 1;
end;

function TMainForm.GetGridVisibleRows: Integer;
var
  StartY, AvailH: Integer;
begin
  if Length(FSubmenuStack) > 0 then StartY := 184 else StartY := 158;
  AvailH := PaintBoxUI.Height - StartY - 62;
  Result := (AvailH + TILE_GAP) div (TILE_SIZE + TILE_GAP);
  if Result < 1 then Result := 1;
end;

procedure TMainForm.EnsureSelectedRowVisible;
var
  Cols, VisRows, SelRow: Integer;
begin
  Cols := GetGridCols;
  VisRows := GetGridVisibleRows;
  SelRow := FSelectedTileIndex div Cols;
  if SelRow < FScrollRow then
    FScrollRow := SelRow
  else if SelRow >= FScrollRow + VisRows then
    FScrollRow := SelRow - VisRows + 1;
  if FScrollRow < 0 then FScrollRow := 0;
end;

procedure TMainForm.ExecutePowerChoice(aIdx: Integer);
begin
  case aIdx of
    0: Close;
    1: ExecuteSystemPower(paReboot);
    2: ExecuteSystemPower(paShutdown);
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
    if MessageDlg(
         I18n.T('main.removeTitle'),
         I18n.Fmt('main.removeConfirm', ['title', Item.Title]),
         mtConfirmation, [mbYes, mbNo], 0
       ) = mrYes then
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
  FInputMgr.PausePolling(True);
  try
    if ShowSettingsAndTabsDialog(Self, FConfig) then
    begin
      I18n.LoadLanguage(FConfig.Settings.Language);
      ReloadWallpaper;
      if FActiveTabIndex >= Length(FConfig.Tabs) then
        FActiveTabIndex := High(FConfig.Tabs);
      FConfig.SaveToFile(FConfigFile);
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
  Cols, TotalWithAdd: Integer;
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
      naUp, naLeft: FPowerSelection := (FPowerSelection + 3) mod 4;
      naDown, naRight: FPowerSelection := (FPowerSelection + 1) mod 4;
      naBack, naPowerOpt3: FShowPowerOverlay := False;
      naConfirm: ExecutePowerChoice(FPowerSelection);
      naPowerOpt0: ExecutePowerChoice(0);
      naPowerOpt1: ExecutePowerChoice(1);
      naPowerOpt2: ExecutePowerChoice(2);
    end;
    PaintBoxUI.Invalidate;
    Exit;
  end;

  Cols := GetGridCols;
  TotalWithAdd := GetCurrentItemsCount + 1;

  if FFocusOnTabs then
  begin
    case aAction of
      naLeft, naPrevTab:
        if Length(FConfig.Tabs) > 0 then
        begin
          FActiveTabIndex := (FActiveTabIndex - 1 + Length(FConfig.Tabs)) mod Length(FConfig.Tabs);
          SetLength(FSubmenuStack, 0);
          FSelectedTileIndex := 0;
          FScrollRow := 0;
        end;
      naRight, naNextTab:
        if Length(FConfig.Tabs) > 0 then
        begin
          FActiveTabIndex := (FActiveTabIndex + 1) mod Length(FConfig.Tabs);
          SetLength(FSubmenuStack, 0);
          FSelectedTileIndex := 0;
          FScrollRow := 0;
        end;
      naDown, naConfirm:
        FFocusOnTabs := False;
      naBack:
        FFocusOnTabs := False;
      naNewCategory:
        CreateNewCategoryPrompt;
      naSettings:
        OpenSettingsDialog;
      naPowerMenu:
        begin
          FShowPowerOverlay := True;
          FPowerSelection := 0;
        end;
    end;
    PaintBoxUI.Invalidate;
    Exit;
  end;

  case aAction of
    naLeft:  if FSelectedTileIndex > 0 then Dec(FSelectedTileIndex);
    naRight: if FSelectedTileIndex < TotalWithAdd - 1 then Inc(FSelectedTileIndex);
    naUp:
      if FSelectedTileIndex - Cols >= 0 then
        Dec(FSelectedTileIndex, Cols)
      else if (Length(FSubmenuStack) = 0) and (Length(FConfig.Tabs) > 0) then
        FFocusOnTabs := True;
    naDown:  if FSelectedTileIndex + Cols < TotalWithAdd then Inc(FSelectedTileIndex, Cols);
    naPrevTab:
      if Length(FConfig.Tabs) > 0 then
      begin
        SetLength(FSubmenuStack, 0);
        FFocusOnTabs := False;
        FActiveTabIndex := (FActiveTabIndex - 1 + Length(FConfig.Tabs)) mod Length(FConfig.Tabs);
        FSelectedTileIndex := 0;
        FScrollRow := 0;
      end;
    naNextTab:
      if Length(FConfig.Tabs) > 0 then
      begin
        SetLength(FSubmenuStack, 0);
        FFocusOnTabs := False;
        FActiveTabIndex := (FActiveTabIndex + 1) mod Length(FConfig.Tabs);
        FSelectedTileIndex := 0;
        FScrollRow := 0;
      end;
    naConfirm:
      if FSelectedTileIndex = GetCurrentItemsCount then
        OpenAddOrEditDialog(False)
      else
        LaunchSelected;
    naOptions:
      OpenAddOrEditDialog(FSelectedTileIndex < GetCurrentItemsCount);
    naDelete:
      DeleteSelectedWithConfirm;
    naNewCategory:
      CreateNewCategoryPrompt;
    naSettings:
      OpenSettingsDialog;
    naBack:
      if Length(FSubmenuStack) > 0 then
      begin
        SetLength(FSubmenuStack, Length(FSubmenuStack) - 1);
        FSelectedTileIndex := 0;
        FScrollRow := 0;
      end;
    naPowerMenu:
      begin
        FShowPowerOverlay := True;
        FPowerSelection := 0;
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
  FExternalAppEverShown := False;
  FLauncherLeftForeground := False;
  FTrackedExternalWnd := 0;
  FTrackedExternalPid := 0;
  FShellWndLostTick := 0;
  FLaunchTick := GetTickCount64;
  FLastSharedCheckTick := FLaunchTick;

  if (Item.InputPolicy = ipAntiMicroX) and (Trim(Item.AntiMicroXProfile) <> '') then
    FActiveAntiMicroXProfile := Trim(Item.AntiMicroXProfile)
  else if (Item.Kind = likPWA) or (Item.InputPolicy = ipAntiMicroX) then
    FActiveAntiMicroXProfile := 'assets/antimicrox_pwa.gamecontroller.amgp'
  else
    FActiveAntiMicroXProfile := '';

  FInputMgr.SetExternalAppRunning(True, Item.Kind = likPWA);
  {$IFDEF WINDOWS}
  // Allow the newly launched app to take foreground focus without flashing the desktop first.
  if HandleAllocated then
    YieldLauncherWindowToBackground(PtrUInt(Handle));
  {$ENDIF}
  try
    FRunningProcess := LaunchItemAndWaitGuard(
      Item,
      FConfig.Settings.DefaultPwaBrowser,
      FAntiMicroXPid
    );
    if Assigned(FRunningProcess) then
      FRunningProcessPid := FRunningProcess.ProcessID;
    ProcessMonitorTimer.Interval := 150;
    ProcessMonitorTimer.Enabled := True;
  except
    FinishExternalAppSession(True);
  end;
end;

procedure TMainForm.CompleteDeferredMinimize(aFocusExternalWnd: PtrUInt);
begin
  if not FPendingMinimize then Exit;
  FPendingMinimize := False;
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
  MonL, MonT, MonW, MonH: Integer;
begin
  if WindowState = wsMinimized then
    WindowState := wsNormal;

  Mon := nil;
  if (FLastMonW > 0) and (FLastMonH > 0) then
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
  FExternalAppEverShown := False;
  FLauncherLeftForeground := False;
  SetLength(FPreLaunchWnds, 0);
  FTrackedExternalWnd := 0;
  FTrackedExternalPid := 0;
  FShellWndLostTick := 0;
  FActiveAntiMicroXProfile := '';
  StopAntiMicroXIfRunning(FAntiMicroXPid);
  FAntiMicroXPid := -1;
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
  if FAntiMicroXPid > 0 then
  begin
    StopAntiMicroXIfRunning(FAntiMicroXPid);
    if not IsExternalProcessAlive(FAntiMicroXPid) then
      FAntiMicroXPid := -1;
  end;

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

    if (FActiveAntiMicroXProfile <> '') and (not IsExternalProcessAlive(FAntiMicroXPid)) then
      FAntiMicroXPid := LaunchAntiMicroXByProfile(FActiveAntiMicroXProfile);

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
  if FRunningShellApp then
  begin
    if (FTrackedExternalWnd = 0) and HandleAllocated then
      FTrackedExternalWnd := FindNewExternalWindowHandle(PtrUInt(Handle), FAntiMicroXPid, FPreLaunchWnds);
    if (FTrackedExternalWnd = 0) and HandleAllocated then
      FTrackedExternalWnd := CaptureActiveExternalWindowHandle(PtrUInt(Handle));
    if FTrackedExternalWnd <> 0 then
      CloseExternalWindowHandle(FTrackedExternalWnd);
    StopAntiMicroXIfRunning(FAntiMicroXPid);
  end
  else
    TerminateExternalProcessTree(FRunningProcess, FRunningCommandLine, FAntiMicroXPid);
  FAntiMicroXPid := -1;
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
      NextWnd := FindNewExternalWindowHandle(PtrUInt(Handle), FAntiMicroXPid, FPreLaunchWnds);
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
      NextWnd := GetActiveExternalWindowIfTrackable(PtrUInt(Handle), FAntiMicroXPid);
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
        NextWnd := FindNewExternalWindowHandle(PtrUInt(Handle), FAntiMicroXPid, FPreLaunchWnds);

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
            NextWnd := FindNewExternalWindowHandle(PtrUInt(Handle), FAntiMicroXPid, FPreLaunchWnds);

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
              ChildPid := FindLiveChildProcessId(FTrackedExternalPid, FAntiMicroXPid);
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
          FTrackedExternalWnd := FindNewExternalWindowHandle(PtrUInt(Handle), FAntiMicroXPid, FPreLaunchWnds);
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
          NextWnd := FindNewExternalWindowHandle(PtrUInt(Handle), FAntiMicroXPid, FPreLaunchWnds);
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
        NextWnd := FindNewExternalWindowHandle(PtrUInt(Handle), FAntiMicroXPid, FPreLaunchWnds);
      ChildPid := 0;
      if FRunningProcessPid > 0 then
        ChildPid := FindLiveChildProcessId(FRunningProcessPid, FAntiMicroXPid);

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
  W, H, I, Col, Row, VisRow, Cols, VisRows, StartX, StartY, TotalWithAdd: Integer;
  R, BoxR: TRect;
begin
  W := PaintBoxUI.Width;
  H := PaintBoxUI.Height;

  if FShowPowerOverlay then
  begin
    BoxR := Rect(W div 2 - 280, H div 2 - 195, W div 2 + 280, H div 2 + 195);
    for I := 0 to 3 do
    begin
      R := Rect(BoxR.Left + 32, BoxR.Top + 88 + I * 68, BoxR.Right - 32, BoxR.Top + 144 + I * 68);
      if PtInRect(R, Point(X, Y)) then
      begin
        ExecutePowerChoice(I);
        PaintBoxUI.Invalidate;
        Exit;
      end;
    end;
    Exit;
  end;

  if Y <= 144 then
  begin
    if PtInRect(FSettingsRect, Point(X, Y)) then
    begin
      OpenSettingsDialog;
      Exit;
    end;
    if PtInRect(FExitRect, Point(X, Y)) then
    begin
      FShowPowerOverlay := True;
      FPowerSelection := 0;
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
        PaintBoxUI.Invalidate;
        Exit;
      end;
    end;

    if PtInRect(FAddCatRect, Point(X, Y)) then
    begin
      CreateNewCategoryPrompt;
      Exit;
    end;
    Exit;
  end;

  Cols := GetGridCols;
  VisRows := GetGridVisibleRows;
  StartX := 64;
  if Length(FSubmenuStack) > 0 then StartY := 184 else StartY := 158;
  TotalWithAdd := GetCurrentItemsCount + 1;

  for I := 0 to TotalWithAdd - 1 do
  begin
    Col := I mod Cols;
    Row := I div Cols;
    VisRow := Row - FScrollRow;
    if (VisRow < 0) or (VisRow >= VisRows) then Continue;
    R := Rect(
      StartX + Col * (TILE_SIZE + TILE_GAP),
      StartY + VisRow * (TILE_SIZE + TILE_GAP),
      StartX + Col * (TILE_SIZE + TILE_GAP) + TILE_SIZE,
      StartY + VisRow * (TILE_SIZE + TILE_GAP) + TILE_SIZE
    );
    if PtInRect(R, Point(X, Y)) then
    begin
      FSelectedTileIndex := I;
      if Button = mbRight then
        OpenAddOrEditDialog(I < GetCurrentItemsCount)
      else if I = GetCurrentItemsCount then
        OpenAddOrEditDialog(False)
      else
        LaunchSelected;
      PaintBoxUI.Invalidate;
      Exit;
    end;
  end;
end;

procedure TMainForm.PaintBoxUIPaint(Sender: TObject);
var
  C: TCanvas;
  W, H, I, Col, Row, VisRow, Cols, VisRows, TotalRows, StartX, StartY, TotalItems, IconX, IconY, TextX: Integer;
  CurX, TabW, ClockW, ClockX, ExitW, SetW, AddCatW: Integer;
  AvailTabsW, UsedTabsW, FirstVisTab, LastVisTab, TabCount: Integer;
  TabWidths: array of Integer;
  R, IconR: TRect;
  Item: TLauncherItem;
  HeaderHint, DisplayTitle, GlyphStr, AddCatStr, SettingsStr, ExitStr: string;
  FocusCol: TColor;
begin
  C := PaintBoxUI.Canvas;
  W := PaintBoxUI.Width;
  H := PaintBoxUI.Height;
  FocusCol := HexToColorDef(FConfig.Settings.AccentColorHex, RGBToColor(56, 189, 248));

  // 1. Customizable fullscreen wallpaper
  C.Brush.Style := bsSolid;
  C.Brush.Color := $120F0F;
  C.FillRect(0, 0, W, H);
  if (FWallpaper.Width > 0) and (FWallpaper.Height > 0) then
    C.StretchDraw(Rect(0, 0, W, H), FWallpaper.Graphic);

  // 2. Top Header Row 1: App Title on left, Settings / Exit / Clock on right
  C.Font.Name := 'Outfit';
  C.Font.Size := 24;
  C.Font.Style := [fsBold];
  DrawOutlinedText(C, 64, 28, 'PlayOnTV', clWhite);
  ClockW := C.TextWidth(FClockText);
  ClockX := W - 64 - ClockW;
  DrawOutlinedText(C, ClockX, 28, FClockText, clWhite);

  C.Font.Size := 13;
  C.Font.Style := [fsBold];
  ExitStr := I18n.T('main.exitBtn');
  ExitW := C.TextWidth(ExitStr) + 28;
  if ExitW < 96 then ExitW := 96;
  FExitRect := Rect(ClockX - 18 - ExitW, 28, ClockX - 18, 68);

  SettingsStr := I18n.T('main.settingsBtn');
  SetW := C.TextWidth(SettingsStr) + 28;
  if SetW < 132 then SetW := 132;
  FSettingsRect := Rect(FExitRect.Left - 12 - SetW, 28, FExitRect.Left - 12, 68);

  C.Brush.Style := bsClear;
  C.Pen.Color := $52525B;
  C.Pen.Width := 1;

  C.StretchDraw(FSettingsRect, FTopBtnGlass);
  C.RoundRect(FSettingsRect, 10, 10);
  DrawOutlinedText(C, FSettingsRect.Left + (SetW - C.TextWidth(SettingsStr)) div 2, 38, SettingsStr, clWhite);

  C.StretchDraw(FExitRect, FTopBtnGlass);
  C.RoundRect(FExitRect, 10, 10);
  DrawOutlinedText(C, FExitRect.Left + (ExitW - C.TextWidth(ExitStr)) div 2, 38, ExitStr, clWhite);

  // 3. Dedicated Header Row 2: Full-width Category Tabs strip below the title + "+ Category" button
  C.Font.Size := 13;
  C.Font.Style := [fsBold];
  AddCatStr := I18n.T('main.addCategory');
  AddCatW := C.TextWidth(AddCatStr) + 28;
  if AddCatW < 128 then AddCatW := 128;

  C.Font.Size := 17;
  C.Font.Style := [fsBold];
  TabCount := Length(FConfig.Tabs);
  SetLength(FTabRects, TabCount);
  SetLength(TabWidths, TabCount);
  for I := 0 to TabCount - 1 do
  begin
    FTabRects[I] := Rect(0, 0, 0, 0);
    TabW := C.TextWidth(FConfig.Tabs[I].LabelText) + 32;
    if TabW < 108 then TabW := 108;
    TabWidths[I] := TabW;
  end;

  // Compute visible horizontal window centered on FActiveTabIndex so unlimited categories never overlap
  AvailTabsW := W - 128 - AddCatW - 24;
  if AvailTabsW < 240 then AvailTabsW := 240;

  FirstVisTab := 0;
  LastVisTab := TabCount - 1;
  if TabCount > 0 then
  begin
    UsedTabsW := 0;
    for I := 0 to TabCount - 1 do
      UsedTabsW := UsedTabsW + TabWidths[I] + 10;

    if UsedTabsW > AvailTabsW then
    begin
      FirstVisTab := FActiveTabIndex;
      if FirstVisTab < 0 then FirstVisTab := 0;
      if FirstVisTab > TabCount - 1 then FirstVisTab := TabCount - 1;
      LastVisTab := FirstVisTab;
      UsedTabsW := TabWidths[FirstVisTab] + 10;

      // Expand right then left symmetrically around active tab while fitting AvailTabsW - 44 (space for arrows)
      while True do
      begin
        if (LastVisTab + 1 < TabCount) and (UsedTabsW + TabWidths[LastVisTab + 1] + 10 <= AvailTabsW - 44) then
        begin
          Inc(LastVisTab);
          UsedTabsW := UsedTabsW + TabWidths[LastVisTab] + 10;
        end
        else if (FirstVisTab - 1 >= 0) and (UsedTabsW + TabWidths[FirstVisTab - 1] + 10 <= AvailTabsW - 44) then
        begin
          Dec(FirstVisTab);
          UsedTabsW := UsedTabsW + TabWidths[FirstVisTab] + 10;
        end
        else
          Break;
      end;
    end;
  end;

  CurX := 64;
  if FirstVisTab > 0 then
  begin
    DrawOutlinedText(C, CurX, 96, '<', $A1A1AA);
    CurX := CurX + 22;
  end;

  for I := FirstVisTab to LastVisTab do
  begin
    TabW := TabWidths[I];
    R := Rect(CurX, 86, CurX + TabW, 134);
    FTabRects[I] := R;
    if I = FActiveTabIndex then
    begin
      if FFocusOnTabs then
      begin
        C.StretchDraw(R, FTopBtnGlass);
        C.Brush.Style := bsClear;
        C.Pen.Color := FocusCol;
        C.Pen.Width := 3;
        C.RoundRect(R, 12, 12);
      end
      else
      begin
        C.Brush.Style := bsSolid;
        C.Brush.Color := FocusCol;
        C.Pen.Style := psClear;
        C.RoundRect(R.Left + 10, R.Bottom - 4, R.Right - 10, R.Bottom, 2, 2);
        C.Pen.Style := psSolid;
      end;
      DrawOutlinedText(C, R.Left + (TabW - C.TextWidth(FConfig.Tabs[I].LabelText)) div 2, 96, FConfig.Tabs[I].LabelText, clWhite);
    end
    else
      DrawOutlinedText(C, R.Left + (TabW - C.TextWidth(FConfig.Tabs[I].LabelText)) div 2, 96, FConfig.Tabs[I].LabelText, $D4D4D8);
    CurX := CurX + TabW + 10;
  end;

  if LastVisTab < TabCount - 1 then
  begin
    DrawOutlinedText(C, CurX, 96, '>', $A1A1AA);
    CurX := CurX + 22;
  end;

  C.Font.Size := 13;
  C.Font.Style := [fsBold];
  if CurX + 6 + AddCatW > W - 64 then
    FAddCatRect := Rect(W - 64 - AddCatW, 90, W - 64, 130)
  else
    FAddCatRect := Rect(CurX + 6, 90, CurX + 6 + AddCatW, 130);
  C.StretchDraw(FAddCatRect, FTopBtnGlass);
  C.Brush.Style := bsClear;
  C.Pen.Color := $52525B;
  C.Pen.Width := 1;
  C.RoundRect(FAddCatRect, 10, 10);
  DrawOutlinedText(C, FAddCatRect.Left + (AddCatW - C.TextWidth(AddCatStr)) div 2, 100, AddCatStr, clWhite);

  if Length(FSubmenuStack) > 0 then
  begin
    C.Font.Size := 14;
    C.Font.Style := [fsBold];
    HeaderHint := FConfig.Tabs[FActiveTabIndex].LabelText + '  /  ' +
      FSubmenuStack[High(FSubmenuStack)].Title + '   ' + I18n.T('main.goBackHint');
    DrawOutlinedText(C, 64, 148, HeaderHint, clWhite);
  end;

  // 4. Large 10-foot tile grid (7 per row at 1920x1080) with vertical row scrolling
  Cols := GetGridCols;
  VisRows := GetGridVisibleRows;
  EnsureSelectedRowVisible;
  StartX := 64;
  if Length(FSubmenuStack) > 0 then StartY := 184 else StartY := 158;
  TotalItems := GetCurrentItemsCount;
  TotalRows := (TotalItems + 1 + Cols - 1) div Cols;

  for I := 0 to TotalItems - 1 do
  begin
    Item := GetCurrentItem(I);
    Col := I mod Cols;
    Row := I div Cols;
    VisRow := Row - FScrollRow;
    if (VisRow < 0) or (VisRow >= VisRows) then Continue;
    R := Rect(
      StartX + Col * (TILE_SIZE + TILE_GAP),
      StartY + VisRow * (TILE_SIZE + TILE_GAP),
      StartX + Col * (TILE_SIZE + TILE_GAP) + TILE_SIZE,
      StartY + VisRow * (TILE_SIZE + TILE_GAP) + TILE_SIZE
    );

    // 60% opacity tile fill + transparent RoundRect border
    C.Draw(R.Left, R.Top, FTileGlass);
    C.Brush.Style := bsClear;
    if (not FFocusOnTabs) and (I = FSelectedTileIndex) then C.Pen.Color := FocusCol
    else C.Pen.Color := $52525B;
    C.Pen.Width := 3;
    C.RoundRect(R, 22, 22);

    IconX := R.Left + (TILE_SIZE - TILE_ICON_SIZE) div 2;
    IconY := R.Top + 26;
    IconR := Rect(IconX, IconY, IconX + TILE_ICON_SIZE, IconY + TILE_ICON_SIZE);

    if (Item.IconPath <> '') and (Pos('builtin:', Item.IconPath) = 1) then
      DrawFolderCategoryIcon(C, IconR, Item.IconPath, HexToColorDef(Item.AccentColorHex, FocusCol))
    else
    begin
      if (Item.IconPath <> '') and (not Assigned(Item.CachedBitmap)) then
        Item.CachedBitmap := LoadAppIconToBitmap(Item.IconPath, TILE_ICON_SIZE);

      if Assigned(Item.CachedBitmap) then
        C.Draw(IconX, IconY, Item.CachedBitmap)
      else if Item.Kind = likSubmenu then
        DrawFolderCategoryIcon(C, IconR, 'builtin:folder', HexToColorDef(Item.AccentColorHex, FocusCol))
      else
      begin
        C.Brush.Style := bsSolid;
        C.Brush.Color := HexToColorDef(Item.AccentColorHex, FocusCol);
        C.Pen.Style := psClear;
        C.RoundRect(IconR, 20, 20);
        C.Pen.Style := psSolid;
        C.Font.Size := 34;
        C.Font.Style := [fsBold];
        if Length(Item.Title) > 0 then GlyphStr := UpperCase(Copy(Item.Title, 1, 1))
        else GlyphStr := 'A';
        DrawOutlinedText(
          C,
          IconR.Left + (TILE_ICON_SIZE - C.TextWidth(GlyphStr)) div 2,
          IconR.Top + (TILE_ICON_SIZE - C.TextHeight(GlyphStr)) div 2,
          GlyphStr,
          clWhite
        );
      end;
    end;

    C.Font.Size := 16;
    C.Font.Style := [fsBold];
    DisplayTitle := Item.Title;
    if C.TextWidth(DisplayTitle) > TILE_SIZE - 22 then
    begin
      while (Length(DisplayTitle) > 3) and (C.TextWidth(DisplayTitle + '...') > TILE_SIZE - 22) do
        Delete(DisplayTitle, Length(DisplayTitle), 1);
      DisplayTitle := DisplayTitle + '...';
    end;
    TextX := R.Left + (TILE_SIZE - C.TextWidth(DisplayTitle)) div 2;
    DrawOutlinedText(C, TextX, R.Bottom - 48, DisplayTitle, clWhite);
  end;

  // Square "Add App" tile at 60% opacity (drawn only if its row is visible)
  Col := TotalItems mod Cols;
  Row := TotalItems div Cols;
  VisRow := Row - FScrollRow;
  if (VisRow >= 0) and (VisRow < VisRows) then
  begin
    R := Rect(
      StartX + Col * (TILE_SIZE + TILE_GAP),
      StartY + VisRow * (TILE_SIZE + TILE_GAP),
      StartX + Col * (TILE_SIZE + TILE_GAP) + TILE_SIZE,
      StartY + VisRow * (TILE_SIZE + TILE_GAP) + TILE_SIZE
    );
    C.Draw(R.Left, R.Top, FTileGlass);
    C.Brush.Style := bsClear;
    if (not FFocusOnTabs) and (TotalItems = FSelectedTileIndex) then C.Pen.Color := FocusCol
    else C.Pen.Color := $52525B;
    C.Pen.Width := 3;
    C.RoundRect(R, 22, 22);

    IconX := R.Left + (TILE_SIZE - TILE_ICON_SIZE) div 2;
    IconY := R.Top + 26;
    IconR := Rect(IconX, IconY, IconX + TILE_ICON_SIZE, IconY + TILE_ICON_SIZE);
    C.Pen.Color := $52525B;
    C.Pen.Width := 1;
    C.RoundRect(IconR, 20, 20);

    C.Font.Size := 40;
    C.Font.Style := [fsBold];
    DrawOutlinedText(
      C,
      IconR.Left + (TILE_ICON_SIZE - C.TextWidth('+')) div 2,
      IconR.Top + (TILE_ICON_SIZE - C.TextHeight('+')) div 2 - 2,
      '+',
      clWhite
    );

    C.Font.Size := 16;
    C.Font.Style := [fsBold];
    DisplayTitle := I18n.T('main.addApp');
    DrawOutlinedText(C, R.Left + (TILE_SIZE - C.TextWidth(DisplayTitle)) div 2, R.Bottom - 48, DisplayTitle, clWhite);
  end;

  // Subtle vertical scroll indicators if grid has more rows than fit on screen
  C.Font.Size := 16;
  C.Font.Style := [fsBold];
  if FScrollRow > 0 then
    DrawOutlinedText(C, W - 40, StartY + 6, '^', FocusCol);
  if FScrollRow + VisRows < TotalRows then
    DrawOutlinedText(C, W - 40, StartY + VisRows * (TILE_SIZE + TILE_GAP) - TILE_GAP - 28, 'v', FocusCol);

  DrawBottomHints(C, W, H);
  if FShowPowerOverlay then DrawPowerOverlay(C, W, H);
end;

procedure TMainForm.DrawBottomHints(aCanvas: TCanvas; aW, aH: Integer);
var
  HintLine: string;
begin
  aCanvas.Font.Size := 13;
  aCanvas.Font.Style := [fsBold];
  case FInputMgr.ActiveMode of
    idmKeyboard:
      HintLine := I18n.T('main.hintKeyboard');
    idmGamepad:
      HintLine := I18n.T('main.hintGamepad');
    idmRemote:
      HintLine := I18n.T('main.hintRemote');
  end;
  DrawOutlinedText(aCanvas, 64, aH - 48, HintLine, clWhite);
end;

procedure TMainForm.DrawPowerOverlay(aCanvas: TCanvas; aW, aH: Integer);
var
  Labels: array[0..3] of string;
  BoxR, RowR: TRect;
  I: Integer;
  FocusCol: TColor;
begin
  Labels[0] := I18n.T('main.powerOpt0');
  Labels[1] := I18n.T('main.powerOpt1');
  Labels[2] := I18n.T('main.powerOpt2');
  Labels[3] := I18n.T('main.powerOpt3');

  FocusCol := HexToColorDef(FConfig.Settings.AccentColorHex, RGBToColor(56, 189, 248));
  BoxR := Rect(aW div 2 - 280, aH div 2 - 195, aW div 2 + 280, aH div 2 + 195);
  aCanvas.Draw(BoxR.Left, BoxR.Top, FOverlayGlass);
  aCanvas.Brush.Style := bsClear;
  aCanvas.Pen.Color := $71717A;
  aCanvas.Pen.Width := 2;
  aCanvas.RoundRect(BoxR, 20, 20);

  aCanvas.Font.Size := 20;
  aCanvas.Font.Style := [fsBold];
  DrawOutlinedText(aCanvas, BoxR.Left + 32, BoxR.Top + 24, I18n.T('main.powerTitle'), clWhite);

  aCanvas.Font.Size := 15;
  aCanvas.Font.Style := [fsBold];
  for I := 0 to 3 do
  begin
    RowR := Rect(BoxR.Left + 32, BoxR.Top + 88 + I * 68, BoxR.Right - 32, BoxR.Top + 144 + I * 68);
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
    aCanvas.Pen.Width := 2;
    aCanvas.RoundRect(RowR, 12, 12);
    DrawOutlinedText(aCanvas, RowR.Left + 20, RowR.Top + 15, Labels[I], clWhite);
  end;
end;

end.