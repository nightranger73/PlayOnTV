{ ============================================================================
  uConfigDialog.pas
  10-foot Item Editor (TItemEditor10FootForm) and Installed App Picker
  (TAppBrowser10FootForm), plus backward-compatible dialog facade wrappers
  delegating to uDialogCommon, uFilePickerDialog, uCoverBrowserDialog,
  uSettingsDialog, and uUpdateDialog.
  ============================================================================ }
unit uConfigDialog;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Process, Forms, Controls, Graphics, Dialogs, ExtCtrls, LCLType,
  uTypes, uInputManager, uAppDiscovery, uI18n, uSystemPower, uUiAudio,
  uDialogCommon, uFilePickerDialog, uCoverBrowserDialog, uSettingsDialog, uUpdateDialog, uIptvManager;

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

function ShowItemEditorDialog(
  AOwner: TComponent;
  var Item: TLauncherItem;
  IsNew: Boolean;
  out DeleteRequested: Boolean
): Boolean;

function ShowSettingsAndTabsDialog(
  AOwner: TComponent;
  Config: TLauncherConfig;
  const AInitialUpdateInfo: TUpdateCheckInfo;
  out ExitAppRequested: Boolean
): Boolean;

function ShowUpdate10FootDialog(
  AOwner: TComponent;
  aConfig: TLauncherConfig;
  const AInitialInfo: TUpdateCheckInfo;
  AAutoCheckIfEmpty: Boolean;
  out RequestAppExit: Boolean
): Boolean;

function ShowMessage10FootDialog(
  AOwner: TComponent;
  const ATitle, AMessage: string;
  ADlgType: TMsgDlgType = mtInformation;
  AIsConfirm: Boolean = False
): Boolean;

function ShowFilePicker10FootDialog(
  AOwner: TComponent;
  const ATitle, AInitialDir, AExtensions: string;
  out SelectedFile: string
): Boolean;

function ShowFolderPicker10FootDialog(
  AOwner: TComponent;
  const ATitle, AInitialDir, AAutoFileName: string;
  out SelectedDir: string
): Boolean;

implementation

type
  TAppBrowser10FootForm = class(TForm)
  private
    FPaintBox: TPaintBox;
    FInput: TInputManager;
    FAllApps: TDiscoveredAppArray;
    FIcons: array of TBitmap;
    FIconTried: array of Boolean;
    FFilteredIdx: array of Integer;
    FFilterText: string;
    FSelPos: Integer;
    FChosenAppIdx: Integer;
    procedure RebuildFilter;
    function GetIconBitmapForAllIdx(aAllIdx: Integer): TBitmap;
    procedure OpenSearchKeyboard;
    procedure HandleNav(Sender: TObject; aAction: TNavAction);
    procedure OnShowBrowser(Sender: TObject);
    procedure OnPaintBrowser(Sender: TObject);
    procedure OnMouseBrowser(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure OnMouseWheelBrowser(Sender: TObject; Shift: TShiftState; WheelDelta: Integer;
      MousePos: TPoint; var Handled: Boolean);
    procedure OnKeyDownBrowser(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure OnUTF8KeyBrowser(Sender: TObject; var UTF8Key: TUTF8Char);
  public
    constructor CreateBrowser(AOwner: TComponent; const aApps: TDiscoveredAppArray);
    destructor Destroy; override;
    property ChosenAppIndex: Integer read FChosenAppIdx;
  end;

  TItemEditor10FootForm = class(TForm)
  private
    FPaintBox: TPaintBox;
    FInput: TInputManager;
    FIsNew: Boolean;
    FTabIndex: Integer; // 0: Application, 1: URL/PWA, 2: Submenu, 3: Live TV
    FFocusRow: Integer; // -1: Tab Bar, 0..N: Fields, 99: Bottom Action Bar
    FBottomBtnIdx: Integer; // 0: Save, 1: Cancel, 2: Delete
    FAppListIdx: Integer;
    FDiscovered: TDiscoveredAppArray;
    FBrowsers: TDiscoveredBrowserArray;
    FBrowserIdx: Integer;
    FFolderIconIdx: Integer;
    FAppTitle, FAppCmd, FAppArgs, FAppIcon: string;
    FAppPolicyIdx: Integer;
    FUrlTitle, FPwaURL, FUrlIcon, FPwaUserAgent, FPwaControlProfile: string;
    FPwaIsolatedProfile: Boolean;
    FUrlPolicyIdx: Integer;
    FSubTitle: string;
    FLiveTvTitle: string;
    FLiveTvProvider: string; // '' = default from Settings, or 'freetv'/'iptvorg'/'both'/'custom'
    FLiveTvCountry: string;  // ''/'default' = use global Settings country, or specific country code
    FLiveTvCustomUrl: string;// optional per-tile custom .m3u/.m3u8 file or URL
    FLiveTvIcon: string;
    FTileSize: string;
    FCoverPath: string;
    FStatusMsg: string;
    FDeleteReq: Boolean;
    function GetLastFieldRow: Integer;
    procedure OnFormShow(Sender: TObject);
    procedure HandleNav(Sender: TObject; aAction: TNavAction);
    procedure CycleEditorTileSize(Delta: Integer);
    procedure CyclePwaUserAgent(Delta: Integer);
    procedure CyclePwaControlProfile(Delta: Integer);
    procedure CycleLiveTvProvider(Delta: Integer);
    procedure CycleLiveTvCountry(Delta: Integer);
    procedure BrowseLiveTvCustomFile;
    procedure OpenCoverBrowserPicker;
    procedure ActivateFocusedRow;
    procedure OpenAppBrowserPicker;
    procedure RunVirtualKeyboard(const aPrompt: string; var aTargetStr: string);
    procedure BrowseLocalIcon(var aTargetStr: string);
    procedure TryFetchPWAIcon;
    procedure OpenBrowserForAddons;
    procedure OnPaintEditor(Sender: TObject);
    procedure OnMouseEditor(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure OnKeyDownEditor(Sender: TObject; var Key: Word; Shift: TShiftState);
  public
    constructor Create10Foot(AOwner: TComponent; aIsNew: Boolean);
    destructor Destroy; override;
  end;

{ TAppBrowser10FootForm }

constructor TAppBrowser10FootForm.CreateBrowser(AOwner: TComponent; const aApps: TDiscoveredAppArray);
begin
  inherited CreateNew(AOwner);
  FAllApps := aApps;
  SetLength(FIcons, Length(FAllApps));
  SetLength(FIconTried, Length(FAllApps));
  FFilterText := '';
  FSelPos := 0;
  FChosenAppIdx := -1;
  RebuildFilter;

  ConfigureModalOverlayForm(Self, AOwner);
  Caption := I18n.T('appBrowser.title');
  Width := 1180;
  Height := 740;
  Color := $121216;
  KeyPreview := True;
  DoubleBuffered := True;

  FPaintBox := TPaintBox.Create(Self);
  FPaintBox.Parent := Self;
  FPaintBox.Align := alClient;
  FPaintBox.OnPaint := @OnPaintBrowser;
  FPaintBox.OnMouseDown := @OnMouseBrowser;

  OnShow := @OnShowBrowser;
  OnKeyDown := @OnKeyDownBrowser;
  OnUTF8KeyPress := @OnUTF8KeyBrowser;
  OnMouseWheel := @OnMouseWheelBrowser;

  FInput := TInputManager.Create(Self);
  FInput.OnNavAction := @HandleNav;
  FInput.PausePolling(True);
end;

destructor TAppBrowser10FootForm.Destroy;
var
  I: Integer;
begin
  FInput.Free;
  for I := 0 to High(FIcons) do
    FreeAndNil(FIcons[I]);
  inherited Destroy;
end;

procedure TAppBrowser10FootForm.OnShowBrowser(Sender: TObject);
begin
  ActivateModalOverlayForm(Self);
  FInput.PausePolling(False);
end;

procedure TAppBrowser10FootForm.RebuildFilter;
var
  I, Cnt: Integer;
  Q: string;
begin
  Q := LowerCase(Trim(FFilterText));
  SetLength(FFilteredIdx, Length(FAllApps));
  Cnt := 0;
  for I := 0 to High(FAllApps) do
  begin
    if (Q = '') or
       (Pos(Q, LowerCase(FAllApps[I].Name)) > 0) or
       (Pos(Q, LowerCase(FAllApps[I].Command)) > 0) then
    begin
      FFilteredIdx[Cnt] := I;
      Inc(Cnt);
    end;
  end;
  SetLength(FFilteredIdx, Cnt);
  if FSelPos >= Cnt then
    FSelPos := Cnt - 1;
  if FSelPos < 0 then
    FSelPos := 0;
end;

function TAppBrowser10FootForm.GetIconBitmapForAllIdx(aAllIdx: Integer): TBitmap;
begin
  if (aAllIdx < 0) or (aAllIdx > High(FAllApps)) then Exit(nil);
  if not FIconTried[aAllIdx] then
  begin
    FIconTried[aAllIdx] := True;
    FIcons[aAllIdx] := LoadAppIconToBitmap(FAllApps[aAllIdx].IconPath, 52);
  end;
  Result := FIcons[aAllIdx];
end;

procedure TAppBrowser10FootForm.OpenSearchKeyboard;
begin
  FInput.PausePolling(True);
  try
    if ShowVirtualKeyboardDialog(Self, I18n.T('appBrowser.searchPrompt'), FFilterText) then
      RebuildFilter;
  finally
    ActivateModalOverlayForm(Self);
    FInput.PausePolling(False);
    FPaintBox.Invalidate;
  end;
end;

procedure TAppBrowser10FootForm.HandleNav(Sender: TObject; aAction: TNavAction);
const
  GridCols = 3;
  PerPage = 12;
var
  Total: Integer;
begin
  Total := Length(FFilteredIdx);
  case aAction of
    naLeft:
      if FSelPos > 0 then Dec(FSelPos);
    naRight:
      if FSelPos < Total - 1 then Inc(FSelPos);
    naUp:
      if FSelPos - GridCols >= 0 then Dec(FSelPos, GridCols)
      else FSelPos := 0;
    naDown:
      if FSelPos + GridCols < Total then Inc(FSelPos, GridCols)
      else if Total > 0 then FSelPos := Total - 1;
    naPrevTab:
      begin
        Dec(FSelPos, PerPage);
        if FSelPos < 0 then FSelPos := 0;
      end;
    naNextTab:
      if Total > 0 then
      begin
        Inc(FSelPos, PerPage);
        if FSelPos >= Total then FSelPos := Total - 1;
      end;
    naOptions, naNewCategory:
      OpenSearchKeyboard;
    naConfirm:
      if (FSelPos >= 0) and (FSelPos < Total) then
      begin
        FChosenAppIdx := FFilteredIdx[FSelPos];
        ModalResult := mrOk;
      end;
    naBack:
      ModalResult := mrCancel;
  end;
  FPaintBox.Invalidate;
end;

procedure TAppBrowser10FootForm.OnKeyDownBrowser(Sender: TObject; var Key: Word; Shift: TShiftState);
var
  DelIdx: Integer;
begin
  if (Key = VK_BACK) and (Length(FFilterText) > 0) then
  begin
    DelIdx := Length(FFilterText);
    while (DelIdx > 1) and ((Ord(FFilterText[DelIdx]) and $C0) = $80) do
      Dec(DelIdx);
    Delete(FFilterText, DelIdx, Length(FFilterText) - DelIdx + 1);
    RebuildFilter;
    FPaintBox.Invalidate;
    Key := 0;
    Exit;
  end;
  case Key of
    VK_UP, VK_DOWN, VK_LEFT, VK_RIGHT, VK_RETURN, VK_ESCAPE,
    VK_PRIOR, VK_NEXT, VK_TAB, VK_HOME, VK_END,
    VK_F1, VK_F2, VK_F3, VK_F4, VK_F5, VK_F6, VK_F7, VK_F8, VK_F9,
    VK_SELECT, VK_BROWSER_BACK:
      FInput.HandleFormKeyDown(Key, Shift);
  end;
end;

procedure TAppBrowser10FootForm.OnUTF8KeyBrowser(Sender: TObject; var UTF8Key: TUTF8Char);
begin
  if (Length(UTF8Key) >= 1) and (Ord(UTF8Key[1]) >= 32) then
  begin
    FFilterText := FFilterText + UTF8Key;
    RebuildFilter;
    FPaintBox.Invalidate;
  end;
end;

procedure TAppBrowser10FootForm.OnMouseWheelBrowser(Sender: TObject; Shift: TShiftState;
  WheelDelta: Integer; MousePos: TPoint; var Handled: Boolean);
begin
  Handled := True;
  if WheelDelta < 0 then HandleNav(Self, naNextTab)
  else if WheelDelta > 0 then HandleNav(Self, naPrevTab);
end;

procedure TAppBrowser10FootForm.OnMouseBrowser(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
const
  GridCols = 3;
  PerPage = 12;
  CardW = 356;
  CardH = 114;
  Gap = 20;
var
  PageStart, I, Col, Row, ClickedPos: Integer;
  R: TRect;
begin
  if Button <> mbLeft then Exit;
  if (Y >= 72) and (Y <= 122) then
  begin
    if PtInRect(Rect(Width - 224, 72, Width - 36, 122), Point(X, Y)) then
    begin
      FFilterText := '';
      RebuildFilter;
      FPaintBox.Invalidate;
      Exit;
    end;
    OpenSearchKeyboard;
    Exit;
  end;

  if Y >= Height - 68 then
  begin
    if PtInRect(Rect(36, Height - 64, 212, Height - 18), Point(X, Y)) then
    begin HandleNav(Self, naPrevTab); Exit; end;
    if PtInRect(Rect(226, Height - 64, 402, Height - 18), Point(X, Y)) then
    begin HandleNav(Self, naNextTab); Exit; end;
    if PtInRect(Rect(Width - 440, Height - 64, Width - 256, Height - 18), Point(X, Y)) then
    begin ModalResult := mrCancel; Exit; end;
    if PtInRect(Rect(Width - 240, Height - 64, Width - 36, Height - 18), Point(X, Y)) then
    begin HandleNav(Self, naConfirm); Exit; end;
    Exit;
  end;

  PageStart := (FSelPos div PerPage) * PerPage;
  for I := 0 to PerPage - 1 do
  begin
    ClickedPos := PageStart + I;
    if ClickedPos >= Length(FFilteredIdx) then Break;
    Col := I mod GridCols;
    Row := I div GridCols;
    R := Rect(
      36 + Col * (CardW + Gap),
      138 + Row * (CardH + 14),
      36 + Col * (CardW + Gap) + CardW,
      138 + Row * (CardH + 14) + CardH
    );
    if PtInRect(R, Point(X, Y)) then
    begin
      FSelPos := ClickedPos;
      FChosenAppIdx := FFilteredIdx[ClickedPos];
      ModalResult := mrOk;
      Exit;
    end;
  end;
end;

procedure TAppBrowser10FootForm.OnPaintBrowser(Sender: TObject);
const
  GridCols = 3;
  PerPage = 12;
  CardW = 356;
  CardH = 114;
  Gap = 20;
var
  C: TCanvas;
  FocusCol: TColor;
  PageIdx, PageCount, PageStart, I, PosIdx, AllIdx, Col, Row: Integer;
  R, IconR: TRect;
  App: TDiscoveredApp;
  Bmp: TBitmap;
  DisplayName, CmdShort, PageInfo, FilterDisp, HintStr, ClearLbl: string;
  PrevLbl, NextLbl, CancelLbl, SelectLbl: string;
begin
  C := FPaintBox.Canvas;
  FocusCol := RGBToColor(56, 189, 248);

  C.Brush.Style := bsSolid;
  C.Brush.Color := $121216;
  C.FillRect(0, 0, Width, Height);
  C.Pen.Color := $3F3F46;
  C.Pen.Width := 2;
  C.Brush.Style := bsClear;
  C.RoundRect(1, 1, Width - 1, Height - 1, 20, 20);

  C.Font.Name := 'Outfit';
  C.Font.Size := 22;
  C.Font.Style := [fsBold];
  C.Font.Color := clWhite;
  C.TextOut(36, 18, I18n.T('appBrowser.title'));

  C.Font.Size := 13;
  C.Font.Style := [];
  C.Font.Color := $A1A1AA;
  HintStr := I18n.T('appBrowser.headerHint');
  C.TextOut(Width - 36 - C.TextWidth(HintStr), 26, HintStr);

  // Search bar
  C.Brush.Style := bsSolid;
  C.Brush.Color := $1B1B22;
  C.Pen.Color := FocusCol;
  C.RoundRect(36, 72, Width - 238, 122, 12, 12);
  C.Brush.Style := bsClear;
  C.Font.Size := 14;
  C.Font.Style := [fsBold];
  if Trim(FFilterText) = '' then
  begin
    C.Font.Color := $A1A1AA;
    FilterDisp := I18n.Fmt('appBrowser.searchEmptyHint', ['count', IntToStr(Length(FAllApps))]);
  end
  else
  begin
    C.Font.Color := clWhite;
    FilterDisp := I18n.Fmt('appBrowser.filterSummary', ['query', FFilterText, 'count', IntToStr(Length(FFilteredIdx))]);
  end;
  C.TextOut(54, 85, FilterDisp);

  C.Brush.Style := bsSolid;
  C.Brush.Color := $27272A;
  C.Pen.Color := $52525B;
  C.RoundRect(Width - 224, 72, Width - 36, 122, 12, 12);
  C.Brush.Style := bsClear;
  C.Font.Size := 14;
  C.Font.Color := clWhite;
  ClearLbl := I18n.T('appBrowser.clearFilter');
  C.TextOut(Width - 224 + (188 - C.TextWidth(ClearLbl)) div 2, 85, ClearLbl);

  // Vertical 3x4 Grid
  if Length(FFilteredIdx) = 0 then
  begin
    C.Font.Size := 16;
    C.Font.Color := $A1A1AA;
    C.TextOut(36, 220, I18n.Fmt('appBrowser.noMatch', ['query', FFilterText]));
  end
  else
  begin
    PageIdx := FSelPos div PerPage;
    PageCount := (Length(FFilteredIdx) + PerPage - 1) div PerPage;
    PageStart := PageIdx * PerPage;

    for I := 0 to PerPage - 1 do
    begin
      PosIdx := PageStart + I;
      if PosIdx >= Length(FFilteredIdx) then Break;
      AllIdx := FFilteredIdx[PosIdx];
      App := FAllApps[AllIdx];
      Col := I mod GridCols;
      Row := I div GridCols;
      R := Rect(
        36 + Col * (CardW + Gap),
        138 + Row * (CardH + 14),
        36 + Col * (CardW + Gap) + CardW,
        138 + Row * (CardH + 14) + CardH
      );

      C.Brush.Style := bsSolid;
      if PosIdx = FSelPos then
      begin
        C.Brush.Color := $263042;
        C.Pen.Color := FocusCol;
        C.Pen.Width := 3;
      end
      else
      begin
        C.Brush.Color := $181820;
        C.Pen.Color := $32323C;
        C.Pen.Width := 1;
      end;
      C.RoundRect(R, 14, 14);

      IconR := Rect(R.Left + 16, R.Top + 31, R.Left + 68, R.Top + 83);
      Bmp := GetIconBitmapForAllIdx(AllIdx);
      if Assigned(Bmp) then
        C.Draw(IconR.Left, IconR.Top, Bmp)
      else
      begin
        C.Brush.Color := FocusCol;
        C.Pen.Style := psClear;
        C.RoundRect(IconR, 12, 12);
        C.Pen.Style := psSolid;
        C.Brush.Style := bsClear;
        C.Font.Size := 20;
        C.Font.Style := [fsBold];
        C.Font.Color := clBlack;
        DisplayName := UpperCase(Copy(App.Name, 1, 1));
        C.TextOut(
          IconR.Left + (52 - C.TextWidth(DisplayName)) div 2,
          IconR.Top + (52 - C.TextHeight(DisplayName)) div 2,
          DisplayName
        );
      end;

      C.Brush.Style := bsClear;
      C.Font.Size := 15;
      C.Font.Style := [fsBold];
      C.Font.Color := clWhite;
      DisplayName := App.Name;
      while (Length(DisplayName) > 3) and (C.TextWidth(DisplayName) > CardW - 102) do
        Delete(DisplayName, Length(DisplayName), 1);
      if DisplayName <> App.Name then DisplayName := DisplayName + '...';
      C.TextOut(R.Left + 82, R.Top + 18, DisplayName);

      C.Font.Size := 13;
      C.Font.Style := [];
      C.Font.Color := $A1A1AA;
      CmdShort := ExtractFileName(App.Command);
      if CmdShort = '' then CmdShort := App.Command;
      while (Length(CmdShort) > 3) and (C.TextWidth(CmdShort) > CardW - 102) do
        Delete(CmdShort, Length(CmdShort), 1);
      C.TextOut(R.Left + 82, R.Top + 50, CmdShort);

      C.Font.Color := FocusCol;
      C.TextOut(R.Left + 82, R.Top + 78, Copy(App.Category, 1, 22));
    end;

    PageInfo := I18n.Fmt('appBrowser.pageInfo', [
      'page', IntToStr(PageIdx + 1),
      'total', IntToStr(PageCount),
      'current', IntToStr(FSelPos + 1),
      'count', IntToStr(Length(FFilteredIdx))
    ]);
    C.Font.Size := 14;
    C.Font.Style := [fsBold];
    C.Font.Color := clWhite;
    C.TextOut(418, Height - 50, PageInfo);
  end;

  C.Brush.Style := bsSolid;
  C.Brush.Color := $27272A;
  C.Pen.Color := $52525B;
  C.Pen.Width := 2;
  C.RoundRect(36, Height - 64, 212, Height - 18, 12, 12);
  C.RoundRect(226, Height - 64, 402, Height - 18, 12, 12);
  C.RoundRect(Width - 440, Height - 64, Width - 256, Height - 18, 12, 12);

  C.Brush.Style := bsClear;
  C.Font.Size := 14;
  C.Font.Color := clWhite;
  PrevLbl := I18n.T('appBrowser.prevPage');
  NextLbl := I18n.T('appBrowser.nextPage');
  CancelLbl := I18n.T('appBrowser.cancelBtn');
  SelectLbl := I18n.T('appBrowser.selectBtn');
  C.TextOut(36 + (176 - C.TextWidth(PrevLbl)) div 2, Height - 51, PrevLbl);
  C.TextOut(226 + (176 - C.TextWidth(NextLbl)) div 2, Height - 51, NextLbl);
  C.TextOut(Width - 440 + (184 - C.TextWidth(CancelLbl)) div 2, Height - 51, CancelLbl);

  C.Brush.Style := bsSolid;
  C.Brush.Color := FocusCol;
  C.Pen.Color := clWhite;
  C.RoundRect(Width - 240, Height - 64, Width - 36, Height - 18, 12, 12);
  C.Brush.Style := bsClear;
  C.Font.Size := 14;
  C.Font.Style := [fsBold];
  C.Font.Color := clBlack;
  C.TextOut(Width - 240 + (204 - C.TextWidth(SelectLbl)) div 2, Height - 51, SelectLbl);
end;

{ TItemEditor10FootForm }

constructor TItemEditor10FootForm.Create10Foot(AOwner: TComponent; aIsNew: Boolean);
var
  I: Integer;
begin
  inherited CreateNew(AOwner);
  if not Application.Icon.Empty then Icon.Assign(Application.Icon);
  FIsNew := aIsNew;
  FTabIndex := 0;
  FFocusRow := 0;
  FBottomBtnIdx := 0;
  FAppListIdx := 0;
  FBrowserIdx := 0;
  FFolderIconIdx := 0;
  FAppPolicyIdx := 0;
  FUrlPolicyIdx := 0;
  FPwaIsolatedProfile := True;
  FPwaUserAgent := '';
  FPwaControlProfile := 'auto';
  FPwaURL := 'https://';
  FLiveTvTitle := I18n.T('iptv.title');
  FLiveTvProvider := '';
  FLiveTvCountry := 'default';
  FLiveTvCustomUrl := '';
  FLiveTvIcon := 'builtin:livetv';
  FTileSize := '1x1';
  FCoverPath := '';
  FDeleteReq := False;
  FStatusMsg := '';

  FDiscovered := DiscoverInstalledApps;
  FBrowsers := DiscoverInstalledBrowsers;
  for I := 0 to High(FBrowsers) do
    if FBrowsers[I].IsDefault then FBrowserIdx := I;

  ConfigureModalOverlayForm(Self, AOwner);
  if aIsNew then Caption := I18n.T('editor.newTitle')
  else Caption := I18n.T('editor.editTitle');
  Width := 1180;
  Height := 740;
  Color := $121216;
  KeyPreview := True;
  DoubleBuffered := True;

  FPaintBox := TPaintBox.Create(Self);
  FPaintBox.Parent := Self;
  FPaintBox.Align := alClient;
  FPaintBox.OnPaint := @OnPaintEditor;
  FPaintBox.OnMouseDown := @OnMouseEditor;

  OnKeyDown := @OnKeyDownEditor;
  OnShow := @OnFormShow;

  FInput := TInputManager.Create(Self);
  FInput.OnNavAction := @HandleNav;
  FInput.PausePolling(True);
end;

destructor TItemEditor10FootForm.Destroy;
begin
  FInput.Free;
  inherited Destroy;
end;

procedure TItemEditor10FootForm.OnFormShow(Sender: TObject);
begin
  ActivateModalOverlayForm(Self);
  FInput.PausePolling(False);
end;

function TItemEditor10FootForm.GetLastFieldRow: Integer;
begin
  case FTabIndex of
    0: Result := 7;
    1: Result := 10;
    2: Result := 3;
    else Result := 5; // Live TV: Name, Provider, Country/CustomM3U, Tile Size, Cover, Icon
  end;
end;

procedure TItemEditor10FootForm.CycleEditorTileSize(Delta: Integer);
begin
  FTileSize := CycleTileSize(FTileSize, Delta);
  FPaintBox.Invalidate;
end;

procedure TItemEditor10FootForm.CyclePwaUserAgent(Delta: Integer);
const
  PRESETS: array[0..4] of string = ('', 'smarttv', 'chromeos', 'androidtv', '__custom__');
var
  Cur, LowCur: string;
  Idx, I: Integer;
begin
  Cur := SanitizePwaUserAgent(FPwaUserAgent);
  LowCur := LowerCase(Cur);
  Idx := 4; // treat any custom literal UA string as the custom slot
  for I := 0 to High(PRESETS) do
    if LowCur = PRESETS[I] then
    begin
      Idx := I;
      Break;
    end;
  Idx := (Idx + Delta + Length(PRESETS)) mod Length(PRESETS);
  FPwaUserAgent := PRESETS[Idx];
  FPaintBox.Invalidate;
end;

procedure TItemEditor10FootForm.CyclePwaControlProfile(Delta: Integer);
const
  PROFILES: array[0..7] of string = (
    'auto', 'netflix', 'youtube', 'prime', 'disney', 'twitch', 'plex', 'generic'
  );
var
  Cur: string;
  Idx, I: Integer;
begin
  Cur := NormalizePwaControlProfile(FPwaControlProfile);
  Idx := 0;
  for I := 0 to High(PROFILES) do
    if Cur = PROFILES[I] then
    begin
      Idx := I;
      Break;
    end;
  Idx := (Idx + Delta + Length(PROFILES)) mod Length(PROFILES);
  FPwaControlProfile := PROFILES[Idx];
  FPaintBox.Invalidate;
end;

procedure TItemEditor10FootForm.CycleLiveTvProvider(Delta: Integer);
begin
  FLiveTvProvider := CycleIptvProviderCode(FLiveTvProvider, Delta, True, True);
  FPaintBox.Invalidate;
end;

procedure TItemEditor10FootForm.CycleLiveTvCountry(Delta: Integer);
var
  Cur: string;
begin
  Cur := LowerCase(Trim(FLiveTvCountry));
  if (Cur = '') or (Cur = 'default') then Cur := 'auto';
  Cur := CycleIptvCountryCode(Cur, Delta, True);
  if Cur = 'auto' then FLiveTvCountry := 'default'
  else FLiveTvCountry := Cur;
  FPaintBox.Invalidate;
end;

procedure TItemEditor10FootForm.BrowseLiveTvCustomFile;
var
  PickedFile, InitDir: string;
begin
  FInput.PausePolling(True);
  try
    if (FLiveTvCustomUrl <> '') and FileExists(FLiveTvCustomUrl) then
      InitDir := ExcludeTrailingPathDelimiter(ExtractFileDir(FLiveTvCustomUrl))
    else
      InitDir := ExcludeTrailingPathDelimiter(GetUserDir);
    if ShowFilePicker10FootDialog(
         Self,
         I18n.T('settings.iptvCustomFileTitle'),
         InitDir,
         '.m3u;.m3u8;.txt',
         PickedFile
       ) then
      FLiveTvCustomUrl := PickedFile;
  finally
    ActivateModalOverlayForm(Self);
    FInput.PausePolling(False);
    FPaintBox.Invalidate;
  end;
end;

procedure TItemEditor10FootForm.OpenCoverBrowserPicker;
var
  InitQuery, PickedPath, RecTileSize: string;
  ClearReq: Boolean;
begin
  case FTabIndex of
    0: InitQuery := FAppTitle;
    1: InitQuery := FUrlTitle;
    2: InitQuery := FSubTitle;
    else InitQuery := FLiveTvTitle;
  end;

  FInput.PausePolling(True);
  try
    if ShowCoverBrowser10FootDialog(Self, InitQuery, InitQuery, PickedPath, RecTileSize, ClearReq) then
    begin
      if ClearReq then
        FCoverPath := ''
      else if PickedPath <> '' then
      begin
        FCoverPath := PickedPath;
        if (RecTileSize <> '') and (NormalizeTileSize(FTileSize) = '1x1') then
          FTileSize := NormalizeTileSize(RecTileSize);
      end;
    end;
  finally
    ActivateModalOverlayForm(Self);
    FInput.PausePolling(False);
    FPaintBox.Invalidate;
  end;
end;

procedure TItemEditor10FootForm.RunVirtualKeyboard(const aPrompt: string; var aTargetStr: string);
begin
  FInput.PausePolling(True);
  try
    ShowVirtualKeyboardDialog(Self, aPrompt, aTargetStr);
  finally
    ActivateModalOverlayForm(Self);
    FInput.PausePolling(False);
    FPaintBox.Invalidate;
  end;
end;

procedure TItemEditor10FootForm.OpenAppBrowserPicker;
var
  BrowserForm: TAppBrowser10FootForm;
  Chosen: Integer;
{$IFDEF WINDOWS}
  LowIcon, IconExt: string;
{$ENDIF}
begin
  FInput.PausePolling(True);
  BrowserForm := TAppBrowser10FootForm.CreateBrowser(Self, FDiscovered);
  try
    if ShowModalOverOwner(Self, BrowserForm) = mrOk then
    begin
      Chosen := BrowserForm.ChosenAppIndex;
      if (Chosen >= 0) and (Chosen <= High(FDiscovered)) then
      begin
        FAppListIdx := Chosen;
        FAppTitle := FDiscovered[Chosen].Name;
        FAppCmd := FDiscovered[Chosen].Command;
        FAppArgs := FDiscovered[Chosen].Args;
        FAppIcon := FDiscovered[Chosen].IconPath;
        {$IFDEF WINDOWS}
        // Copy Store/Xbox/Game Pass package logos into user assets so package auto-updates never break the tile icon
        if (FAppIcon <> '') and FileExists(FAppIcon) then
        begin
          LowIcon := LowerCase(FAppIcon);
          IconExt := LowerCase(ExtractFileExt(FAppIcon));
          if ((Pos('windowsapps', LowIcon) > 0) or (Pos('xboxgames', LowIcon) > 0) or
              (Pos('shell:appsfolder\', LowerCase(FAppArgs)) = 1)) and
             ((IconExt = '.png') or (IconExt = '.jpg') or (IconExt = '.jpeg') or (IconExt = '.ico')) then
            FAppIcon := CopyFileToUserAssets(FAppIcon, 'custom_icons');
        end;
        {$ENDIF}
      end;
    end;
  finally
    BrowserForm.Free;
    ActivateModalOverlayForm(Self);
    FInput.PausePolling(False);
    FPaintBox.Invalidate;
  end;
end;

procedure TItemEditor10FootForm.BrowseLocalIcon(var aTargetStr: string);
var
  PickedFile, Ext: string;
begin
  FInput.PausePolling(True);
  try
    if ShowFilePicker10FootDialog(
         Self,
         I18n.T('settings.fbTitleIcon'),
         GetDefaultPicturesDir,
         '.png;.svg;.xpm;.ico;.jpg;.jpeg;.bmp;.webp',
         PickedFile
       ) then
    begin
      Ext := LowerCase(ExtractFileExt(PickedFile));
      if (Ext = '.png') or (Ext = '.svg') or (Ext = '.xpm') or (Ext = '.ico') or
         (Ext = '.jpg') or (Ext = '.jpeg') or (Ext = '.bmp') or (Ext = '.webp') then
        aTargetStr := CopyFileToUserAssets(PickedFile, 'custom_icons')
      else
        aTargetStr := PickedFile;
    end;
  finally
    ActivateModalOverlayForm(Self);
    FInput.PausePolling(False);
    FPaintBox.Invalidate;
  end;
end;

procedure TItemEditor10FootForm.TryFetchPWAIcon;
var
  CacheDir, FetchedPath: string;
begin
  FStatusMsg := I18n.T('editor.pwaFetching');
  FPaintBox.Invalidate;
  Application.ProcessMessages;

  FPwaURL := NormalizePwaUrl(FPwaURL);
  CacheDir := GetUserDataDir + 'assets' + PathDelim + 'pwa_icons';
  FetchedPath := FetchPWAIconForUrl(FPwaURL, CacheDir);
  if FetchedPath <> '' then
  begin
    FUrlIcon := 'assets/pwa_icons/' + ExtractFileName(FetchedPath);
    FStatusMsg := I18n.Fmt('editor.pwaFetchOk', ['file', ExtractFileName(FetchedPath)]);
  end
  else
    FStatusMsg := I18n.T('editor.pwaFetchFail');
  FPaintBox.Invalidate;
end;

procedure TItemEditor10FootForm.OpenBrowserForAddons;
var
  BrowserExe, ErrMsg: string;
  Proc: TProcess;
  StartTick: QWord;
  OwnerForm: TForm;
  OldStyle: TFormStyle;
  OldOwnerState: TWindowState;
begin
  BrowserExe := '';
  if (FBrowserIdx >= 0) and (FBrowserIdx <= High(FBrowsers)) then
    BrowserExe := FBrowsers[FBrowserIdx].Executable;

  FInput.PausePolling(True);
  OwnerForm := nil;
  if Owner is TForm then OwnerForm := TForm(Owner);
  OldStyle := FormStyle;
  OldOwnerState := wsNormal;
  if Assigned(OwnerForm) then OldOwnerState := OwnerForm.WindowState;

  Proc := LaunchPwaBrowserProfileManager(
    BrowserExe,
    'chromium',
    FPwaUserAgent,
    FPwaIsolatedProfile,
    ErrMsg
  );
  if Proc = nil then
  begin
    try
      ShowMessage10FootDialog(
        Self,
        I18n.T('editor.btnBrowserAddons'),
        ErrMsg,
        mtError, False
      );
    finally
      ActivateModalOverlayForm(Self);
      FInput.PausePolling(False);
      FPaintBox.Invalidate;
    end;
    Exit;
  end;

  StartTick := GetTickCount64;
  try
    // Lower the modal editor and launcher WITHOUT calling Hide (which would cancel ShowModal!)
    FormStyle := fsNormal;
    {$IFDEF WINDOWS}
    if HandleAllocated then
    begin
      YieldLauncherWindowToBackground(PtrUInt(Handle));
      MinimizeLauncherWindowNoActivate(PtrUInt(Handle));
    end;
    if Assigned(OwnerForm) and OwnerForm.HandleAllocated then
    begin
      YieldLauncherWindowToBackground(PtrUInt(OwnerForm.Handle));
      MinimizeLauncherWindowNoActivate(PtrUInt(OwnerForm.Handle));
    end;
    {$ELSE}
    SendToBack;
    if Assigned(OwnerForm) then
    begin
      if IsWaylandSession then
        OwnerForm.SendToBack
      else
        OwnerForm.WindowState := wsMinimized;
    end;
    {$ENDIF}
    Application.ProcessMessages;

    while Proc.Running and (not Application.Terminated) do
    begin
      Sleep(80);
      Application.ProcessMessages;
    end;
  finally
    FreeAndNil(Proc);
    FormStyle := OldStyle;
    if Assigned(OwnerForm) then
    begin
      {$IFDEF WINDOWS}
      if OwnerForm.WindowState <> OldOwnerState then
        OwnerForm.WindowState := OldOwnerState;
      if OwnerForm.HandleAllocated then
        RestoreLauncherWindowToForeground(PtrUInt(OwnerForm.Handle),
          OwnerForm.Left, OwnerForm.Top, OwnerForm.Width, OwnerForm.Height);
      {$ELSE}
      if (not IsWaylandSession) and (OwnerForm.WindowState <> OldOwnerState) then
        OwnerForm.WindowState := OldOwnerState;
      OwnerForm.BringToFront;
      {$ENDIF}
    end;
    {$IFDEF WINDOWS}
    if WindowState = wsMinimized then WindowState := wsNormal;
    {$ENDIF}
    BringToFront;
    ActivateModalOverlayForm(Self);
    if (GetTickCount64 - StartTick < 1500) and (not FPwaIsolatedProfile) then
      ShowMessage10FootDialog(
        Self,
        I18n.T('editor.btnBrowserAddons'),
        I18n.T('editor.browserAddonsSharedHint'),
        mtInformation, False
      );
    ActivateModalOverlayForm(Self);
    FInput.PausePolling(False);
    FPaintBox.Invalidate;
  end;
end;

procedure TItemEditor10FootForm.ActivateFocusedRow;
begin
  if FFocusRow = -1 then
  begin
    FFocusRow := 0;
    FPaintBox.Invalidate;
    Exit;
  end;

  if FFocusRow = 99 then
  begin
    if FTabIndex = 1 then
    begin
      case FBottomBtnIdx of
        0: ModalResult := mrOk;
        1: ModalResult := mrCancel;
        2: OpenBrowserForAddons;
        3: if not FIsNew then begin FDeleteReq := True; ModalResult := mrOk; end;
      end;
    end
    else
    begin
      case FBottomBtnIdx of
        0: ModalResult := mrOk;
        1: ModalResult := mrCancel;
        2: if not FIsNew then begin FDeleteReq := True; ModalResult := mrOk; end;
      end;
    end;
    Exit;
  end;

  if FTabIndex = 0 then
  begin
    case FFocusRow of
      0: OpenAppBrowserPicker;
      1: RunVirtualKeyboard(I18n.T('editor.promptAppName'), FAppTitle);
      2: RunVirtualKeyboard(I18n.T('editor.promptCommand'), FAppCmd);
      3: RunVirtualKeyboard(I18n.T('editor.promptArgs'), FAppArgs);
      4: CycleEditorTileSize(1);
      5: OpenCoverBrowserPicker;
      6: BrowseLocalIcon(FAppIcon);
      7: FAppPolicyIdx := (FAppPolicyIdx + 1) mod 2;
    end;
  end
  else if FTabIndex = 1 then
  begin
    case FFocusRow of
      0: begin RunVirtualKeyboard(I18n.T('editor.promptPwaUrl'), FPwaURL); TryFetchPWAIcon; end;
      1: TryFetchPWAIcon;
      2: RunVirtualKeyboard(I18n.T('editor.promptPwaName'), FUrlTitle);
      3: if Length(FBrowsers) > 0 then FBrowserIdx := (FBrowserIdx + 1) mod Length(FBrowsers);
      4: FPwaIsolatedProfile := not FPwaIsolatedProfile;
      5:
        begin
          if (FPwaUserAgent = '__custom__') or
             ((Trim(FPwaUserAgent) <> '') and (LowerCase(Trim(FPwaUserAgent)) <> 'smarttv') and
              (LowerCase(Trim(FPwaUserAgent)) <> 'chromeos') and (LowerCase(Trim(FPwaUserAgent)) <> 'androidtv')) then
          begin
            if FPwaUserAgent = '__custom__' then FPwaUserAgent := '';
            RunVirtualKeyboard(I18n.T('editor.promptPwaUserAgent'), FPwaUserAgent);
            FPwaUserAgent := SanitizePwaUserAgent(FPwaUserAgent);
          end
          else
            CyclePwaUserAgent(1);
        end;
      6: CyclePwaControlProfile(1);
      7: FUrlPolicyIdx := (FUrlPolicyIdx + 1) mod 2;
      8: CycleEditorTileSize(1);
      9: OpenCoverBrowserPicker;
      10: BrowseLocalIcon(FUrlIcon);
    end;
  end
  else if FTabIndex = 2 then
  begin
    case FFocusRow of
      0: RunVirtualKeyboard(I18n.T('editor.promptSubmenuName'), FSubTitle);
      1: CycleEditorTileSize(1);
      2: OpenCoverBrowserPicker;
      3: FFolderIconIdx := (FFolderIconIdx + 1) mod Length(FolderCategoryDefs);
    end;
  end
  else
  begin
    case FFocusRow of
      0: RunVirtualKeyboard(I18n.T('editor.promptLiveTvName'), FLiveTvTitle);
      1: CycleLiveTvProvider(1);
      2:
        if FLiveTvProvider = 'custom' then
          BrowseLiveTvCustomFile
        else
          CycleLiveTvCountry(1);
      3: CycleEditorTileSize(1);
      4: OpenCoverBrowserPicker;
      5: BrowseLocalIcon(FLiveTvIcon);
    end;
  end;
  FPaintBox.Invalidate;
end;

procedure TItemEditor10FootForm.HandleNav(Sender: TObject; aAction: TNavAction);
var
  LastRow, MaxBottomBtn: Integer;
begin
  LastRow := GetLastFieldRow;
  if FTabIndex = 1 then
  begin
    if FIsNew then MaxBottomBtn := 2 else MaxBottomBtn := 3;
  end
  else
  begin
    if FIsNew then MaxBottomBtn := 1 else MaxBottomBtn := 2;
  end;

  case aAction of
    naPrevTab:
      begin
        FTabIndex := (FTabIndex + 3) mod 4;
        FFocusRow := 0;
      end;
    naNextTab:
      begin
        FTabIndex := (FTabIndex + 1) mod 4;
        FFocusRow := 0;
      end;
    naUp:
      begin
        if FFocusRow = 99 then
          FFocusRow := LastRow
        else if FFocusRow > -1 then
          Dec(FFocusRow);
      end;
    naDown:
      begin
        if FFocusRow = -1 then
          FFocusRow := 0
        else if FFocusRow < LastRow then
          Inc(FFocusRow)
        else if FFocusRow = LastRow then
        begin
          FFocusRow := 99;
          FBottomBtnIdx := 0;
        end;
      end;
    naLeft:
      begin
        if FFocusRow = -1 then
          FTabIndex := (FTabIndex + 3) mod 4
        else if FFocusRow = 99 then
        begin
          if FBottomBtnIdx < MaxBottomBtn then Inc(FBottomBtnIdx)
          else FBottomBtnIdx := 0;
        end
        else if (FTabIndex = 0) and (FFocusRow = 4) then
          CycleEditorTileSize(-1)
        else if (FTabIndex = 0) and (FFocusRow = 7) then
          FAppPolicyIdx := (FAppPolicyIdx + 1) mod 2
        else if (FTabIndex = 1) and (FFocusRow = 3) and (FBrowserIdx > 0) then
          Dec(FBrowserIdx)
        else if (FTabIndex = 1) and (FFocusRow = 4) then
          FPwaIsolatedProfile := not FPwaIsolatedProfile
        else if (FTabIndex = 1) and (FFocusRow = 5) then
          CyclePwaUserAgent(-1)
        else if (FTabIndex = 1) and (FFocusRow = 6) then
          CyclePwaControlProfile(-1)
        else if (FTabIndex = 1) and (FFocusRow = 7) then
          FUrlPolicyIdx := (FUrlPolicyIdx + 1) mod 2
        else if (FTabIndex = 1) and (FFocusRow = 8) then
          CycleEditorTileSize(-1)
        else if (FTabIndex = 2) and (FFocusRow = 1) then
          CycleEditorTileSize(-1)
        else if (FTabIndex = 2) and (FFocusRow = 3) and (FFolderIconIdx > 0) then
          Dec(FFolderIconIdx)
        else if (FTabIndex = 3) and (FFocusRow = 1) then
          CycleLiveTvProvider(-1)
        else if (FTabIndex = 3) and (FFocusRow = 2) then
        begin
          if FLiveTvProvider = 'custom' then
            RunVirtualKeyboard(I18n.T('settings.iptvCustomUrlPrompt'), FLiveTvCustomUrl)
          else
            CycleLiveTvCountry(-1);
        end
        else if (FTabIndex = 3) and (FFocusRow = 3) then
          CycleEditorTileSize(-1);
      end;
    naRight:
      begin
        if FFocusRow = -1 then
          FTabIndex := (FTabIndex + 1) mod 4
        else if FFocusRow = 99 then
        begin
          if FBottomBtnIdx > 0 then Dec(FBottomBtnIdx)
          else FBottomBtnIdx := MaxBottomBtn;
        end
        else if (FTabIndex = 0) and (FFocusRow = 4) then
          CycleEditorTileSize(1)
        else if (FTabIndex = 0) and (FFocusRow = 7) then
          FAppPolicyIdx := (FAppPolicyIdx + 1) mod 2
        else if (FTabIndex = 1) and (FFocusRow = 3) and (FBrowserIdx < High(FBrowsers)) then
          Inc(FBrowserIdx)
        else if (FTabIndex = 1) and (FFocusRow = 4) then
          FPwaIsolatedProfile := not FPwaIsolatedProfile
        else if (FTabIndex = 1) and (FFocusRow = 5) then
          CyclePwaUserAgent(1)
        else if (FTabIndex = 1) and (FFocusRow = 6) then
          CyclePwaControlProfile(1)
        else if (FTabIndex = 1) and (FFocusRow = 7) then
          FUrlPolicyIdx := (FUrlPolicyIdx + 1) mod 2
        else if (FTabIndex = 1) and (FFocusRow = 8) then
          CycleEditorTileSize(1)
        else if (FTabIndex = 2) and (FFocusRow = 1) then
          CycleEditorTileSize(1)
        else if (FTabIndex = 2) and (FFocusRow = 3) and (FFolderIconIdx < High(FolderCategoryDefs)) then
          Inc(FFolderIconIdx)
        else if (FTabIndex = 3) and (FFocusRow = 1) then
          CycleLiveTvProvider(1)
        else if (FTabIndex = 3) and (FFocusRow = 2) then
        begin
          if FLiveTvProvider = 'custom' then
            RunVirtualKeyboard(I18n.T('settings.iptvCustomUrlPrompt'), FLiveTvCustomUrl)
          else
            CycleLiveTvCountry(1);
        end
        else if (FTabIndex = 3) and (FFocusRow = 3) then
          CycleEditorTileSize(1);
      end;
    naResizeTile:
      CycleEditorTileSize(1);
    naConfirm:
      ActivateFocusedRow;
    naBack:
      ModalResult := mrCancel;
  end;
  FPaintBox.Invalidate;
end;

procedure TItemEditor10FootForm.OnKeyDownEditor(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  FInput.HandleFormKeyDown(Key, Shift);
end;

procedure TItemEditor10FootForm.OnMouseEditor(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
const
  FIELD_TOP = 128;
  FIELD_STEP = 48;
  FIELD_H = 43;
var
  I, Col, Row, HitRow: Integer;
  R: TRect;
begin
  if Button <> mbLeft then Exit;
  if (Y >= 72) and (Y <= 120) then
  begin
    for I := 0 to 3 do
    begin
      R := Rect(36 + I * 215, 72, 36 + I * 215 + 200, 120);
      if PtInRect(R, Point(X, Y)) then
      begin
        FTabIndex := I;
        FFocusRow := 0;
        FPaintBox.Invalidate;
        Exit;
      end;
    end;
  end;

  if Y >= Height - 74 then
  begin
    if PtInRect(Rect(Width - 240, Height - 68, Width - 36, Height - 18), Point(X, Y)) then
    begin ModalResult := mrOk; Exit; end;
    if PtInRect(Rect(Width - 436, Height - 68, Width - 256, Height - 18), Point(X, Y)) then
    begin ModalResult := mrCancel; Exit; end;
    if (FTabIndex = 1) and PtInRect(Rect(246, Height - 68, Width - 452, Height - 18), Point(X, Y)) then
    begin OpenBrowserForAddons; Exit; end;
    if (not FIsNew) and PtInRect(Rect(36, Height - 68, 230, Height - 18), Point(X, Y)) then
    begin FDeleteReq := True; ModalResult := mrOk; Exit; end;
  end;

  if (FTabIndex = 0) or (FTabIndex = 1) or (FTabIndex = 3) then
  begin
    if Y >= FIELD_TOP then
    begin
      HitRow := (Y - FIELD_TOP) div FIELD_STEP;
      if (HitRow >= 0) and (HitRow <= GetLastFieldRow) and
         ((Y - FIELD_TOP) mod FIELD_STEP <= FIELD_H) then
      begin
        FFocusRow := HitRow;
        ActivateFocusedRow;
      end;
    end;
  end
  else
  begin
    if (Y >= FIELD_TOP) and (Y < FIELD_TOP + 3 * FIELD_STEP) then
    begin
      HitRow := (Y - FIELD_TOP) div FIELD_STEP;
      if (HitRow >= 0) and (HitRow <= 2) and ((Y - FIELD_TOP) mod FIELD_STEP <= FIELD_H) then
      begin
        FFocusRow := HitRow;
        ActivateFocusedRow;
      end;
    end
    else if (Y >= 344) and (Y <= 560) then
    begin
      Col := (X - 36) div 185;
      Row := (Y - 344) div 106;
      I := Row * 6 + Col;
      if (Col >= 0) and (Col < 6) and (I >= 0) and (I < Length(FolderCategoryDefs)) then
      begin
        FFocusRow := 3;
        FFolderIconIdx := I;
        FPaintBox.Invalidate;
      end;
    end;
  end;
end;

procedure TItemEditor10FootForm.OnPaintEditor(Sender: TObject);
const
  FIELD_TOP = 128;
  FIELD_STEP = 48;
  FIELD_H = 43;
var
  C: TCanvas;
  FocusCol: TColor;
  I, Col, Row: Integer;
  R: TRect;
  TabLabels: array[0..3] of string;

  procedure DrawFieldRow(aRowIdx: Integer; aTopY: Integer; const aLbl, aVal, aActionHint: string);
  var
    RowR: TRect;
  begin
    RowR := Rect(36, aTopY, Width - 36, aTopY + FIELD_H);
    C.Brush.Style := bsSolid;
    if FFocusRow = aRowIdx then
    begin
      C.Brush.Color := $232834;
      C.Pen.Color := FocusCol;
    end
    else
    begin
      C.Brush.Color := $1B1B22;
      C.Pen.Color := $3F3F46;
    end;
    C.Pen.Width := 2;
    C.RoundRect(RowR, 12, 12);
    C.Brush.Style := bsClear;
    C.Font.Size := 10;
    C.Font.Style := [fsBold];
    C.Font.Color := $A1A1AA;
    C.TextOut(54, aTopY + 3, aLbl);
    C.Font.Size := 12;
    C.Font.Color := clWhite;
    C.TextOut(54, aTopY + 19, aVal);
    C.Font.Size := 11;
    C.Font.Style := [];
    C.Font.Color := FocusCol;
    C.TextOut(Width - 54 - C.TextWidth(aActionHint), aTopY + 13, aActionHint);
  end;

var
  BName, ProfileText, PolicyText, AppSummary, NavHintStr, FolderLbl, BtnLbl, CoverDisp, LiveCountryDisp: string;
begin
  C := FPaintBox.Canvas;
  FocusCol := RGBToColor(56, 189, 248);

  TabLabels[0] := I18n.T('editor.tabApp');
  TabLabels[1] := I18n.T('editor.tabPwa');
  TabLabels[2] := I18n.T('editor.tabSubmenu');
  TabLabels[3] := I18n.T('editor.tabLiveTv');

  if Trim(FCoverPath) = '' then
    CoverDisp := I18n.T('editor.coverNone')
  else
    CoverDisp := ExtractFileName(FCoverPath);

  C.Brush.Style := bsSolid;
  C.Brush.Color := $121216;
  C.FillRect(0, 0, Width, Height);
  C.Pen.Color := $3F3F46;
  C.Pen.Width := 2;
  C.Brush.Style := bsClear;
  C.RoundRect(1, 1, Width - 1, Height - 1, 20, 20);

  C.Font.Name := 'Outfit';
  C.Font.Size := 22;
  C.Font.Style := [fsBold];
  C.Font.Color := clWhite;
  if FIsNew then C.TextOut(36, 18, I18n.T('editor.newTitle'))
  else C.TextOut(36, 18, I18n.T('editor.editTitle'));

  C.Font.Size := 13;
  C.Font.Style := [];
  C.Font.Color := $A1A1AA;
  NavHintStr := I18n.T('editor.navHint');
  C.TextOut(Width - 36 - C.TextWidth(NavHintStr), 26, NavHintStr);

  // 4 Tab Headers
  for I := 0 to 3 do
  begin
    R := Rect(36 + I * 215, 72, 36 + I * 215 + 200, 120);
    C.Brush.Style := bsSolid;
    if I = FTabIndex then
    begin
      C.Brush.Color := FocusCol;
      if FFocusRow = -1 then C.Pen.Width := 4 else C.Pen.Width := 2;
      C.Pen.Color := clWhite;
      C.Font.Color := clBlack;
    end
    else
    begin
      C.Brush.Color := $1E1E26;
      C.Pen.Width := 2;
      if FFocusRow = -1 then C.Pen.Color := $71717A else C.Pen.Color := $3F3F46;
      C.Font.Color := $D4D4D8;
    end;
    C.RoundRect(R, 12, 12);
    C.Pen.Width := 2;
    C.Brush.Style := bsClear;
    C.Font.Size := 15;
    C.Font.Style := [fsBold];
    C.TextOut(R.Left + (200 - C.TextWidth(TabLabels[I])) div 2, R.Top + 11, TabLabels[I]);
  end;

  if FTabIndex = 0 then
  begin
    if Length(FDiscovered) = 0 then
      AppSummary := I18n.T('editor.noAppsFound')
    else
      AppSummary := I18n.Fmt('editor.appsDetected', ['count', IntToStr(Length(FDiscovered))]);

    DrawFieldRow(0, FIELD_TOP + 0 * FIELD_STEP, I18n.T('editor.fieldSystemApp'), AppSummary, I18n.T('editor.actionBrowseApps'));
    DrawFieldRow(1, FIELD_TOP + 1 * FIELD_STEP, I18n.T('editor.fieldAppName'), FAppTitle, I18n.T('editor.actionKeyboard'));
    DrawFieldRow(2, FIELD_TOP + 2 * FIELD_STEP, I18n.T('editor.fieldExecutable'), FAppCmd, I18n.T('editor.actionKeyboard'));
    DrawFieldRow(3, FIELD_TOP + 3 * FIELD_STEP, I18n.T('editor.fieldArgs'), FAppArgs, I18n.T('editor.actionKeyboard'));
    DrawFieldRow(4, FIELD_TOP + 4 * FIELD_STEP, I18n.T('editor.fieldTileSize'), NormalizeTileSize(FTileSize), I18n.T('editor.actionCycleSize'));
    DrawFieldRow(5, FIELD_TOP + 5 * FIELD_STEP, I18n.T('editor.fieldCover'), CoverDisp, I18n.T('editor.actionBrowseCover'));
    DrawFieldRow(6, FIELD_TOP + 6 * FIELD_STEP, I18n.T('editor.fieldIcon'), FAppIcon, I18n.T('editor.actionBrowseFile'));

    if FAppPolicyIdx = 1 then PolicyText := I18n.T('editor.policyPwaMouse')
    else PolicyText := I18n.T('editor.policySuspend');
    DrawFieldRow(7, FIELD_TOP + 7 * FIELD_STEP, I18n.T('editor.fieldPolicy'), PolicyText, I18n.T('editor.actionSwitchMode'));
  end
  else if FTabIndex = 1 then
  begin
    DrawFieldRow(0, FIELD_TOP + 0 * FIELD_STEP, I18n.T('editor.fieldPwaUrl'), FPwaURL, I18n.T('editor.actionKeyboard'));
    DrawFieldRow(1, FIELD_TOP + 1 * FIELD_STEP, I18n.T('editor.fieldPwaIcon'), FStatusMsg, I18n.T('editor.actionFetchIcon'));
    DrawFieldRow(2, FIELD_TOP + 2 * FIELD_STEP, I18n.T('editor.fieldPwaName'), FUrlTitle, I18n.T('editor.actionKeyboard'));
    if Length(FBrowsers) > 0 then
      BName := FBrowsers[FBrowserIdx].Name + '  (' + ExtractFileName(FBrowsers[FBrowserIdx].Executable) + ')'
    else
      BName := I18n.T('editor.noBrowser');
    DrawFieldRow(3, FIELD_TOP + 3 * FIELD_STEP, I18n.T('editor.fieldBrowser'), BName, I18n.T('editor.actionSwitch'));
    if FPwaIsolatedProfile then ProfileText := I18n.T('editor.pwaProfileIsolated')
    else ProfileText := I18n.T('editor.pwaProfileShared');
    DrawFieldRow(4, FIELD_TOP + 4 * FIELD_STEP, I18n.T('editor.fieldPwaProfile'), ProfileText, I18n.T('editor.actionSwitchMode'));
    DrawFieldRow(5, FIELD_TOP + 5 * FIELD_STEP, I18n.T('editor.fieldPwaUserAgent'),
      GetPwaUserAgentDisplayLabel(FPwaUserAgent), I18n.T('editor.actionPwaUserAgent'));
    DrawFieldRow(6, FIELD_TOP + 6 * FIELD_STEP, I18n.T('editor.fieldPwaCtrlProfile'),
      GetPwaControlProfileDisplayLabel(FPwaControlProfile), I18n.T('editor.actionSwitchMode'));
    if FUrlPolicyIdx = 1 then PolicyText := I18n.T('editor.pwaPolicySuspend')
    else PolicyText := I18n.T('editor.pwaPolicyDefault');
    DrawFieldRow(7, FIELD_TOP + 7 * FIELD_STEP, I18n.T('editor.fieldPwaPolicy'), PolicyText, I18n.T('editor.actionSwitchMode'));
    DrawFieldRow(8, FIELD_TOP + 8 * FIELD_STEP, I18n.T('editor.fieldTileSize'), NormalizeTileSize(FTileSize), I18n.T('editor.actionCycleSize'));
    DrawFieldRow(9, FIELD_TOP + 9 * FIELD_STEP, I18n.T('editor.fieldCover'), CoverDisp, I18n.T('editor.actionBrowseCover'));
    DrawFieldRow(10, FIELD_TOP + 10 * FIELD_STEP, I18n.T('editor.fieldCustomIcon'), FUrlIcon, I18n.T('editor.actionBrowseFile'));
  end
  else if FTabIndex = 2 then
  begin
    DrawFieldRow(0, FIELD_TOP + 0 * FIELD_STEP, I18n.T('editor.fieldSubmenuName'), FSubTitle, I18n.T('editor.actionKeyboard'));
    DrawFieldRow(1, FIELD_TOP + 1 * FIELD_STEP, I18n.T('editor.fieldTileSize'), NormalizeTileSize(FTileSize), I18n.T('editor.actionCycleSize'));
    DrawFieldRow(2, FIELD_TOP + 2 * FIELD_STEP, I18n.T('editor.fieldCover'), CoverDisp, I18n.T('editor.actionBrowseCover'));
    C.Font.Size := 13;
    C.Font.Style := [fsBold];
    C.Font.Color := $D4D4D8;
    C.TextOut(36, 316, I18n.T('editor.chooseFolderIcon'));
    for I := 0 to High(FolderCategoryDefs) do
    begin
      Col := I mod 6;
      Row := I div 6;
      R := Rect(36 + Col * 185, 344 + Row * 106, 36 + Col * 185 + 172, 344 + Row * 106 + 96);
      C.Brush.Style := bsSolid;
      if I = FFolderIconIdx then C.Brush.Color := $232B38 else C.Brush.Color := $1B1B22;
      if (FFocusRow = 3) and (I = FFolderIconIdx) then C.Pen.Color := FocusCol
      else if I = FFolderIconIdx then C.Pen.Color := clWhite
      else C.Pen.Color := $3F3F46;
      C.RoundRect(R, 14, 14);

      C.Brush.Color := HexToColorDef(FolderCategoryDefs[I].ColorHex, FocusCol);
      C.Pen.Style := psClear;
      C.RoundRect(R.Left + 62, R.Top + 12, R.Left + 110, R.Top + 52, 10, 10);
      C.Pen.Style := psSolid;

      C.Brush.Style := bsClear;
      C.Font.Size := 12;
      C.Font.Color := clWhite;
      FolderLbl := GetFolderCategoryLabel(I);
      C.TextOut(
        R.Left + (172 - C.TextWidth(FolderLbl)) div 2,
        R.Top + 62,
        FolderLbl
      );
    end;
  end
  else
  begin
    DrawFieldRow(0, FIELD_TOP + 0 * FIELD_STEP, I18n.T('editor.fieldLiveTvName'), FLiveTvTitle, I18n.T('editor.actionKeyboard'));
    DrawFieldRow(1, FIELD_TOP + 1 * FIELD_STEP, I18n.T('editor.fieldLiveTvProvider'),
      GetIptvProviderLabel(FLiveTvProvider), I18n.T('settings.languageSwitchHint'));
    if FLiveTvProvider = 'custom' then
    begin
      if Trim(FLiveTvCustomUrl) = '' then
        LiveCountryDisp := I18n.T('editor.liveTvCustomDefault')
      else if FileExists(FLiveTvCustomUrl) then
        LiveCountryDisp := ExtractFileName(FLiveTvCustomUrl)
      else
        LiveCountryDisp := FLiveTvCustomUrl;
      DrawFieldRow(2, FIELD_TOP + 2 * FIELD_STEP, I18n.T('editor.fieldLiveTvCustomSource'),
        LiveCountryDisp, I18n.T('settings.iptvCustomPlaylistHint'));
    end
    else
    begin
      if (Trim(FLiveTvCountry) = '') or (LowerCase(Trim(FLiveTvCountry)) = 'default') then
        LiveCountryDisp := I18n.T('editor.liveTvCountryDefault')
      else
        LiveCountryDisp := GetIptvCountryLabel(FLiveTvCountry);
      DrawFieldRow(2, FIELD_TOP + 2 * FIELD_STEP, I18n.T('editor.fieldLiveTvCountry'),
        LiveCountryDisp, I18n.T('settings.languageSwitchHint'));
    end;
    DrawFieldRow(3, FIELD_TOP + 3 * FIELD_STEP, I18n.T('editor.fieldTileSize'), NormalizeTileSize(FTileSize), I18n.T('editor.actionCycleSize'));
    DrawFieldRow(4, FIELD_TOP + 4 * FIELD_STEP, I18n.T('editor.fieldCover'), CoverDisp, I18n.T('editor.actionBrowseCover'));
    DrawFieldRow(5, FIELD_TOP + 5 * FIELD_STEP, I18n.T('editor.fieldCustomIcon'), FLiveTvIcon, I18n.T('editor.actionBrowseFile'));
  end;

  // Bottom buttons (FFocusRow = 99: Tab 1 -> 0 Save | 1 Cancel | 2 Browser Add-ons | 3 Delete; other tabs -> 0 Save | 1 Cancel | 2 Delete)
  if not FIsNew then
  begin
    C.Brush.Style := bsSolid;
    if (FFocusRow = 99) and (((FTabIndex = 1) and (FBottomBtnIdx = 3)) or ((FTabIndex <> 1) and (FBottomBtnIdx = 2))) then
    begin
      C.Brush.Color := RGBToColor(225, 29, 72);
      C.Pen.Color := clWhite;
      C.Pen.Width := 3;
    end
    else
    begin
      C.Brush.Color := RGBToColor(159, 18, 57);
      C.Pen.Color := RGBToColor(225, 29, 72);
      C.Pen.Width := 2;
    end;
    C.RoundRect(36, Height - 68, 230, Height - 18, 12, 12);
    C.Brush.Style := bsClear;
    C.Font.Size := 15;
    C.Font.Color := clWhite;
    BtnLbl := I18n.T('editor.btnDelete');
    C.TextOut(36 + (194 - C.TextWidth(BtnLbl)) div 2, Height - 54, BtnLbl);
  end;

  if FTabIndex = 1 then
  begin
    C.Brush.Style := bsSolid;
    if (FFocusRow = 99) and (FBottomBtnIdx = 2) then
    begin
      C.Brush.Color := $232B38;
      C.Pen.Color := FocusCol;
      C.Pen.Width := 3;
    end
    else
    begin
      C.Brush.Color := $1B2230;
      C.Pen.Color := $3F4E66;
      C.Pen.Width := 2;
    end;
    C.RoundRect(246, Height - 68, Width - 452, Height - 18, 12, 12);
    C.Brush.Style := bsClear;
    C.Font.Size := 13;
    C.Font.Style := [fsBold];
    C.Font.Color := FocusCol;
    BtnLbl := I18n.T('editor.btnBrowserAddons');
    C.TextOut(246 + ((Width - 452 - 246) - C.TextWidth(BtnLbl)) div 2, Height - 52, BtnLbl);
  end;

  C.Brush.Style := bsSolid;
  if (FFocusRow = 99) and (FBottomBtnIdx = 1) then
  begin
    C.Brush.Color := $3F3F46;
    C.Pen.Color := FocusCol;
    C.Pen.Width := 3;
  end
  else
  begin
    C.Brush.Color := $27272A;
    C.Pen.Color := $52525B;
    C.Pen.Width := 2;
  end;
  C.RoundRect(Width - 436, Height - 68, Width - 256, Height - 18, 12, 12);
  C.Brush.Style := bsClear;
  C.Font.Size := 15;
  C.Font.Color := clWhite;
  BtnLbl := I18n.T('editor.btnCancel');
  C.TextOut(Width - 436 + (180 - C.TextWidth(BtnLbl)) div 2, Height - 54, BtnLbl);

  C.Brush.Style := bsSolid;
  if (FFocusRow = 99) and (FBottomBtnIdx = 0) then
  begin
    C.Brush.Color := FocusCol;
    C.Pen.Color := clWhite;
    C.Pen.Width := 3;
    C.Font.Color := clBlack;
  end
  else
  begin
    C.Brush.Color := clWhite;
    C.Pen.Color := clWhite;
    C.Pen.Width := 2;
    C.Font.Color := clBlack;
  end;
  C.RoundRect(Width - 240, Height - 68, Width - 36, Height - 18, 12, 12);
  C.Pen.Width := 2;
  C.Brush.Style := bsClear;
  C.Font.Size := 15;
  C.Font.Style := [fsBold];
  BtnLbl := I18n.T('editor.btnSave');
  C.TextOut(Width - 240 + (204 - C.TextWidth(BtnLbl)) div 2, Height - 54, BtnLbl);
end;

{ Public Entry Points & Modular Dialog Facade }

function ShowItemEditorDialog(
  AOwner: TComponent;
  var Item: TLauncherItem;
  IsNew: Boolean;
  out DeleteRequested: Boolean
): Boolean;
  function MatchesSavedBrowser(const CandidateExe, SavedBrowser: string): Boolean;
  var
    LowCand, LowSaved, CandBase, SavedBase: string;
  begin
    LowCand := LowerCase(Trim(CandidateExe));
    LowSaved := LowerCase(Trim(SavedBrowser));
    if (LowCand = '') or (LowSaved = '') then Exit(False);
    if LowCand = LowSaved then Exit(True);
    CandBase := ChangeFileExt(ExtractFileName(LowCand), '');
    SavedBase := ChangeFileExt(ExtractFileName(LowSaved), '');
    if (CandBase <> '') and (CandBase = SavedBase) then Exit(True);
    if (SavedBase = 'chromium') and (Pos('chromium', LowCand) > 0) then Exit(True);
    if (SavedBase = 'chrome') and (Pos('chrome', LowCand) > 0) then Exit(True);
    if (SavedBase = 'firefox') and (Pos('firefox', LowCand) > 0) then Exit(True);
    if (SavedBase = 'brave') and (Pos('brave', LowCand) > 0) then Exit(True);
    if ((SavedBase = 'edge') or (SavedBase = 'msedge')) and (Pos('edge', LowCand) > 0) then Exit(True);
    Result := False;
  end;

var
  F: TItemEditor10FootForm;
  I: Integer;
begin
  Result := False;
  DeleteRequested := False;
  F := TItemEditor10FootForm.Create10Foot(AOwner, IsNew);
  try
    if Assigned(Item) and (not IsNew) then
    begin
      F.FTileSize := NormalizeTileSize(Item.TileSize);
      F.FCoverPath := Item.CoverPath;
      case Item.Kind of
        likPWA:
          begin
            F.FTabIndex := 1;
            F.FUrlTitle := Item.Title;
            F.FPwaURL := Item.PwaURL;
            F.FUrlIcon := Item.IconPath;
            F.FPwaIsolatedProfile := Item.PwaIsolatedProfile;
            F.FPwaUserAgent := Item.PwaUserAgent;
            F.FPwaControlProfile := NormalizePwaControlProfile(Item.PwaControlProfile);
            for I := 0 to High(F.FBrowsers) do
              if MatchesSavedBrowser(F.FBrowsers[I].Executable, Item.PwaBrowser) then
              begin
                F.FBrowserIdx := I;
                Break;
              end;
            if Item.InputPolicy = ipSuspendInput then F.FUrlPolicyIdx := 1 else F.FUrlPolicyIdx := 0;
          end;
        likSubmenu:
          begin
            F.FTabIndex := 2;
            F.FSubTitle := Item.Title;
            for I := 0 to High(FolderCategoryDefs) do
              if FolderCategoryDefs[I].IconKey = Item.IconPath then
                F.FFolderIconIdx := I;
          end;
        likLiveTV:
          begin
            F.FTabIndex := 3;
            F.FLiveTvTitle := Item.Title;
            F.FLiveTvProvider := LowerCase(Trim(Item.Args));
            if (F.FLiveTvProvider <> 'freetv') and (F.FLiveTvProvider <> 'iptvorg') and
               (F.FLiveTvProvider <> 'both') and (F.FLiveTvProvider <> 'custom') then
              F.FLiveTvProvider := '';
            if Trim(Item.Command) <> '' then F.FLiveTvCountry := LowerCase(Trim(Item.Command))
            else F.FLiveTvCountry := 'default';
            F.FLiveTvCustomUrl := Trim(Item.PwaURL);
            if Trim(Item.IconPath) <> '' then F.FLiveTvIcon := Item.IconPath
            else F.FLiveTvIcon := 'builtin:livetv';
          end;
        else
          begin
            F.FTabIndex := 0;
            F.FAppTitle := Item.Title;
            F.FAppCmd := Item.Command;
            F.FAppArgs := Item.Args;
            F.FAppIcon := Item.IconPath;
            if Item.InputPolicy = ipPWA then F.FAppPolicyIdx := 1
            else F.FAppPolicyIdx := 0;
          end;
      end;
    end;

    if ShowModalOverOwner(AOwner, F) = mrOk then
    begin
      if F.FDeleteReq then
      begin
        DeleteRequested := True;
        Exit(True);
      end;

      if not Assigned(Item) then
      begin
        Item := TLauncherItem.Create;
        Item.ID := 'item_' + IntToStr(GetTickCount64);
      end;

      Item.TileSize := NormalizeTileSize(F.FTileSize);
      Item.CoverPath := Trim(F.FCoverPath);

      case F.FTabIndex of
        1:
          begin
            Item.Kind := likPWA;
            Item.Title := Trim(F.FUrlTitle);
            if Item.Title = '' then Item.Title := I18n.T('main.defaultWebAppTitle');
            Item.PwaURL := NormalizePwaUrl(F.FPwaURL);
            if (F.FBrowserIdx >= 0) and (F.FBrowserIdx <= High(F.FBrowsers)) then
              Item.PwaBrowser := F.FBrowsers[F.FBrowserIdx].Executable
            else if Trim(Item.PwaBrowser) = '' then
              Item.PwaBrowser := 'chromium';
            Item.PwaIsolatedProfile := F.FPwaIsolatedProfile;
            if F.FPwaUserAgent = '__custom__' then
              Item.PwaUserAgent := ''
            else
              Item.PwaUserAgent := SanitizePwaUserAgent(F.FPwaUserAgent);
            Item.PwaControlProfile := NormalizePwaControlProfile(F.FPwaControlProfile);
            Item.Command := Item.PwaBrowser;
            Item.Args := '';
            Item.Subtitle := Item.PwaURL;
            Item.IconPath := Trim(F.FUrlIcon);
            if F.FUrlPolicyIdx = 1 then
              Item.InputPolicy := ipSuspendInput
            else
              Item.InputPolicy := ipPWA;
          end;
        2:
          begin
            Item.Kind := likSubmenu;
            Item.Title := Trim(F.FSubTitle);
            if Item.Title = '' then Item.Title := I18n.T('main.defaultSubmenuTitle');
            Item.Command := '';
            Item.Args := '';
            Item.PwaURL := '';
            Item.Subtitle := I18n.T('main.defaultSubmenuTitle');
            if (F.FFolderIconIdx >= 0) and (F.FFolderIconIdx <= High(FolderCategoryDefs)) then
            begin
              Item.IconPath := FolderCategoryDefs[F.FFolderIconIdx].IconKey;
              Item.AccentColorHex := FolderCategoryDefs[F.FFolderIconIdx].ColorHex;
            end
            else
            begin
              Item.IconPath := FolderCategoryDefs[0].IconKey;
              Item.AccentColorHex := FolderCategoryDefs[0].ColorHex;
            end;
            Item.InputPolicy := ipSuspendInput;
          end;
        3:
          begin
            Item.Kind := likLiveTV;
            Item.Title := Trim(F.FLiveTvTitle);
            if Item.Title = '' then Item.Title := I18n.T('iptv.title');
            Item.Args := LowerCase(Trim(F.FLiveTvProvider));
            if (Trim(F.FLiveTvCountry) = '') or (LowerCase(Trim(F.FLiveTvCountry)) = 'default') then
              Item.Command := ''
            else
              Item.Command := LowerCase(Trim(F.FLiveTvCountry));
            if Item.Args = 'custom' then
            begin
              Item.PwaURL := Trim(F.FLiveTvCustomUrl);
              if Item.PwaURL <> '' then
                Item.Subtitle := GetIptvProviderLabel('custom') + '  ·  ' + ExtractFileName(Item.PwaURL)
              else
                Item.Subtitle := GetIptvProviderLabel('custom');
            end
            else
            begin
              Item.PwaURL := '';
              if Item.Command <> '' then
                Item.Subtitle := GetIptvProviderLabel(Item.Args, True) + '  ·  ' + GetIptvCountryLabel(Item.Command)
              else if Item.Args <> '' then
                Item.Subtitle := GetIptvProviderLabel(Item.Args)
              else
                Item.Subtitle := I18n.T('iptv.title');
            end;
            if Trim(F.FLiveTvIcon) <> '' then Item.IconPath := Trim(F.FLiveTvIcon)
            else Item.IconPath := 'builtin:livetv';
            Item.AccentColorHex := '#38bdf8';
            Item.InputPolicy := ipSuspendInput;
          end;
        else
          begin
            Item.Kind := likNative;
            Item.Title := Trim(F.FAppTitle);
            if Item.Title = '' then Item.Title := I18n.T('main.defaultAppTitle');
            Item.Command := Trim(F.FAppCmd);
            Item.Args := Trim(F.FAppArgs);
            Item.PwaURL := '';
            Item.Subtitle := Item.Command;
            Item.IconPath := Trim(F.FAppIcon);
            if F.FAppPolicyIdx = 1 then
              Item.InputPolicy := ipPWA
            else
              Item.InputPolicy := ipSuspendInput;
          end;
      end;

      Item.InvalidateCachedIcon;
      Result := True;
    end;
  finally
    F.Free;
  end;
end;

function ShowVirtualKeyboardDialog(
  AOwner: TComponent;
  const TitleText: string;
  var TextValue: string
): Boolean;
begin
  Result := uDialogCommon.ShowVirtualKeyboardDialog(AOwner, TitleText, TextValue);
end;

function ShowExternalBrowserKeyboardDialog(
  AOwner: TComponent;
  var TextValue: string;
  out SendEnterAfter: Boolean
): Boolean;
begin
  Result := uDialogCommon.ShowExternalBrowserKeyboardDialog(AOwner, TextValue, SendEnterAfter);
end;

function ShowSettingsAndTabsDialog(
  AOwner: TComponent;
  Config: TLauncherConfig;
  const AInitialUpdateInfo: TUpdateCheckInfo;
  out ExitAppRequested: Boolean
): Boolean;
begin
  Result := uSettingsDialog.ShowSettingsAndTabsDialog(AOwner, Config, AInitialUpdateInfo, ExitAppRequested);
end;

function ShowUpdate10FootDialog(
  AOwner: TComponent;
  aConfig: TLauncherConfig;
  const AInitialInfo: TUpdateCheckInfo;
  AAutoCheckIfEmpty: Boolean;
  out RequestAppExit: Boolean
): Boolean;
begin
  Result := uUpdateDialog.ShowUpdate10FootDialog(AOwner, aConfig, AInitialInfo, AAutoCheckIfEmpty, RequestAppExit);
end;

function ShowMessage10FootDialog(
  AOwner: TComponent;
  const ATitle, AMessage: string;
  ADlgType: TMsgDlgType = mtInformation;
  AIsConfirm: Boolean = False
): Boolean;
begin
  Result := uDialogCommon.ShowMessage10FootDialog(AOwner, ATitle, AMessage, ADlgType, AIsConfirm);
end;

function ShowFilePicker10FootDialog(
  AOwner: TComponent;
  const ATitle, AInitialDir, AExtensions: string;
  out SelectedFile: string
): Boolean;
begin
  Result := uFilePickerDialog.ShowFilePicker10FootDialog(AOwner, ATitle, AInitialDir, AExtensions, SelectedFile);
end;

function ShowFolderPicker10FootDialog(
  AOwner: TComponent;
  const ATitle, AInitialDir, AAutoFileName: string;
  out SelectedDir: string
): Boolean;
begin
  Result := uFilePickerDialog.ShowFolderPicker10FootDialog(AOwner, ATitle, AInitialDir, AAutoFileName, SelectedDir);
end;

end.
