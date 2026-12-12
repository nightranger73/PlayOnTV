{ ============================================================================
  uConfigDialog.pas
  10-foot TV modal dialogs navigable via keyboard, mouse, gamepad, and HDMI-CEC:
    - TVirtualKeyboard10FootForm (on-screen QWERTY keyboard)
    - TAppPicker10FootForm (installed app selector with cached icon bitmaps)
    - TCoverStudio10FootForm (online & gallery cover art picker)
    - TItemEditor10FootForm (3-tab Native App / Web App PWA / Folder editor)
    - TSettings10FootForm (tabs, display, wallpaper, language, autostart)
  All modal forms own and free their cached preview bitmaps on destruction.
  ============================================================================ }
unit uConfigDialog;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, Dialogs, ExtCtrls, LCLType, Clipbrd,
  uTypes, uInputManager, uAppDiscovery, uI18n, uSystemPower;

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
  Config: TLauncherConfig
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

{$IFDEF WINDOWS}
function WinSetForegroundWindow(hWnd: THandle): LongBool; stdcall; external 'user32.dll' name 'SetForegroundWindow';
function WinGetLogicalDrives: LongWord; stdcall; external 'kernel32.dll' name 'GetLogicalDrives';
{$ENDIF}

// Configures a 10-foot modal overlay so it stays cleanly above fullscreen PlayOnTV
// and chains WM_TRANSIENT_FOR / PopupParent on both Linux (X11/Wayland Qt5) and Windows.
procedure ConfigureModalOverlayForm(aForm: TForm; aOwner: TComponent);
begin
  aForm.BorderStyle := bsNone;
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

procedure ActivateModalOverlayForm(aForm: TForm);
begin
  if not Assigned(aForm) then Exit;
  aForm.BringToFront;
  {$IFDEF WINDOWS}
  if aForm.HandleAllocated then WinSetForegroundWindow(aForm.Handle);
  {$ENDIF}
  if aForm.CanFocus then aForm.SetFocus;
end;

// Temporarily lowers a StayOnTop parent to fsNormal while a child modal is open so only
// the topmost active dialog holds fsStayOnTop, preventing Z-order inversion on Linux/Windows.
function ShowModalOverOwner(aOwner: TComponent; aChild: TForm): TModalResult;
var
  OwnerForm: TForm;
  PrevStyle: TFormStyle;
begin
  OwnerForm := nil;
  PrevStyle := fsNormal;
  if aOwner is TForm then
  begin
    OwnerForm := TForm(aOwner);
    PrevStyle := OwnerForm.FormStyle;
    if PrevStyle <> fsNormal then
      OwnerForm.FormStyle := fsNormal;
  end;
  try
    Result := aChild.ShowModal;
  finally
    if Assigned(OwnerForm) then
    begin
      if PrevStyle <> fsNormal then
        OwnerForm.FormStyle := PrevStyle;
      ActivateModalOverlayForm(OwnerForm);
    end;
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

  TCoverThumbPathArray = array of string;
  TCoverBoolArray = array of Boolean;

  // Background worker for Cover Studio online search and progressive thumbnail downloads.
  // Never touches LCL GUI objects; communicates via critical-section-guarded buffers.
  TCoverSearchThread = class(TThread)
  private
    FQuery: string;
    FSourceFilter: string;
    FCancelFlag: Boolean;
    FResultsReady: Boolean;
    FAllDone: Boolean;
    FResults: TCoverSearchCandidateArray;
    FThumbFiles: TCoverThumbPathArray;
    FThumbDone: TCoverBoolArray;
    FCS: TRTLCriticalSection;
  protected
    procedure Execute; override;
  public
    constructor CreateSearch(const AQuery, ASourceFilter: string);
    destructor Destroy; override;
    procedure RequestCancel;
    procedure ReadSnapshot(out AResultsReady, AAllDone: Boolean;
      out AResults: TCoverSearchCandidateArray;
      out AThumbFiles: TCoverThumbPathArray;
      out AThumbDone: TCoverBoolArray);
  end;

  // Background worker for downloading a selected full-resolution cover into user assets.
  TCoverDownloadThread = class(TThread)
  private
    FImageUrl: string;
    FThumbUrl: string;
    FItemHint: string;
    FRecSize: string;
    FCancelFlag: Boolean;
    FDoneFlag: Boolean;
    FSavedPath: string;
    FCS: TRTLCriticalSection;
  protected
    procedure Execute; override;
  public
    constructor CreateDownload(const AImageUrl, AThumbUrl, AItemHint, ARecSize: string);
    destructor Destroy; override;
    procedure RequestCancel;
    procedure ReadResult(out ADone, AWasCancelled: Boolean; out ASavedPath, ARecSize: string);
  end;

  TCoverBrowser10FootForm = class(TForm)
  private
    FPaintBox: TPaintBox;
    FInput: TInputManager;
    FAsyncTimer: TTimer;
    FSearchThread: TCoverSearchThread;
    FDownloadThread: TCoverDownloadThread;
    FQuery: string;
    FItemHint: string;
    FSourceIdx: Integer; // 0: logo ("<name> logo"), 1: banner ("<name> banner"), 2: icon ("<name> icon"), 3: gallery
    FFocusZone: Integer; // 0: top bar (search + tabs), 1: preview grid, 2: bottom buttons
    FTopFocusIdx: Integer; // 0: search box, 1: Logo, 2: Banner, 3: Icon, 4: Gallery
    FBottomFocusIdx: Integer; // 0: Local, 1: Remove, 2: Cancel, 3: Apply
    FHoverZone: Integer; // -1: none, 0: top bar, 1: grid, 2: bottom bar
    FHoverIdx: Integer;
    FResults: TCoverSearchCandidateArray;
    FThumbs: array of TBitmap;
    FThumbTried: array of Boolean;
    FThumbReadyPaths: TCoverThumbPathArray;
    FResultsApplied: Boolean;
    FIsSearching: Boolean;
    FIsDownloading: Boolean;
    FLoadAnimStep: Integer;
    FSelPos: Integer;
    FScrollRow: Integer;
    FStatusMsg: string;
    FResultCoverPath: string;
    FResultTileSize: string;
    FClearRequested: Boolean;
    FAutoSearched: Boolean;
    function GetSourceFilterKey: string;
    procedure ClearThumbCache;
    procedure CancelSearchWorker;
    procedure CancelDownloadWorker;
    procedure CancelAllWorkers;
    procedure OnAsyncPollTimer(Sender: TObject);
    procedure EnsureSelRowVisible;
    function GetThumbForIdx(aIdx: Integer): TBitmap;
    procedure RunOnlineSearch;
    procedure OpenSearchKeyboard;
    procedure BrowseLocalCover;
    procedure DownloadSelectedCover;
    procedure HandleNav(Sender: TObject; aAction: TNavAction);
    procedure OnShowCover(Sender: TObject);
    procedure OnPaintCover(Sender: TObject);
    procedure OnMouseCover(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure OnMouseMoveCover(Sender: TObject; Shift: TShiftState; X, Y: Integer);
    procedure OnMouseWheelCover(Sender: TObject; Shift: TShiftState; WheelDelta: Integer;
      MousePos: TPoint; var Handled: Boolean);
    procedure OnKeyDownCover(Sender: TObject; var Key: Word; Shift: TShiftState);
  public
    constructor CreateCoverBrowser(AOwner: TComponent; const aInitialQuery, aItemHint: string);
    destructor Destroy; override;
    property ResultCoverPath: string read FResultCoverPath;
    property ResultTileSize: string read FResultTileSize;
    property ClearRequested: Boolean read FClearRequested;
  end;

  TItemEditor10FootForm = class(TForm)
  private
    FPaintBox: TPaintBox;
    FInput: TInputManager;
    FIsNew: Boolean;
    FTabIndex: Integer; // 0: Application, 1: URL/PWA, 2: Submenu
    FFocusRow: Integer; // -1: Tab Bar, 0..N: Fields, 99: Bottom Action Bar
    FBottomBtnIdx: Integer; // 0: Save, 1: Cancel, 2: Delete
    FAppListIdx: Integer;
    FDiscovered: TDiscoveredAppArray;
    FBrowsers: TDiscoveredBrowserArray;
    FBrowserIdx: Integer;
    FFolderIconIdx: Integer;
    FAppTitle, FAppCmd, FAppArgs, FAppIcon: string;
    FAppPolicyIdx: Integer;
    FUrlTitle, FPwaURL, FUrlIcon: string;
    FPwaIsolatedProfile: Boolean;
    FUrlPolicyIdx: Integer;
    FSubTitle: string;
    FTileSize: string;
    FCoverPath: string;
    FStatusMsg: string;
    FDeleteReq: Boolean;
    function GetLastFieldRow: Integer;
    procedure OnFormShow(Sender: TObject);
    procedure HandleNav(Sender: TObject; aAction: TNavAction);
    procedure CycleEditorTileSize(Delta: Integer);
    procedure OpenCoverBrowserPicker;
    procedure ActivateFocusedRow;
    procedure OpenAppBrowserPicker;
    procedure RunVirtualKeyboard(const aPrompt: string; var aTargetStr: string);
    procedure BrowseLocalIcon(var aTargetStr: string);
    procedure TryFetchPWAIcon;
    procedure OnPaintEditor(Sender: TObject);
    procedure OnMouseEditor(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure OnKeyDownEditor(Sender: TObject; var Key: Word; Shift: TShiftState);
  public
    constructor Create10Foot(AOwner: TComponent; aIsNew: Boolean);
    destructor Destroy; override;
  end;

  TSettings10FootForm = class(TForm)
  private
    FPaintBox: TPaintBox;
    FInput: TInputManager;
    FConfig: TLauncherConfig;
    FBrowsers: TDiscoveredBrowserArray;
    FBrowserIdx: Integer;
    FChanged: Boolean;
    FStartOnBoot: Boolean;
    FFocusIdx: Integer; // 0..11 settings rows, 12: category list, 13: category action buttons, 14: Apply & Close
    FSettingsScroll: Integer;
    FSelectedTabRow: Integer;
    FCatBtnIdx: Integer; // 0: + New, 1: Move Up, 2: Move Down, 3: Delete
    FBackups: TBackupFileList;
    FBackupSelIdx: Integer; // 0..High(FBackups): saved archive, Length(FBackups): Browse archive...
    procedure RefreshBackupsList;
    procedure SyncBrowserIndex;
    procedure CycleLanguage(Delta: Integer);
    procedure CycleAccentColor(Delta: Integer);
    procedure CycleTileScale(Delta: Integer);
    procedure CycleDefaultBrowser(Delta: Integer);
    procedure CycleTargetMonitor(Delta: Integer);
    procedure ToggleHeaderStatus;
    procedure ToggleAutostart;
    procedure TogglePreventScreenSleep;
    procedure ToggleUiSounds;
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
    constructor Create10Foot(AOwner: TComponent; aConfig: TLauncherConfig);
    destructor Destroy; override;
    property Changed: Boolean read FChanged;
  end;

  // 10-foot gamepad/remote/keyboard/mouse confirmation & message overlay.
  // Replaces desktop MessageDlg so dialogs never fall behind fullscreen PlayOnTV on Linux or Windows.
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

  TFbPlaceItem = record
    LabelText: string;
    Path: string;
    Tag: string;
  end;

  TFbEntryItem = record
    Name: string;
    FullPath: string;
    IsDir: Boolean;
    IsParent: Boolean;
    FileSize: Int64;
  end;

  // 10-foot gamepad/remote/keyboard/mouse File & Folder Browser overlay.
  // Replaces desktop TOpenDialog / TSaveDialog so couch users never need a mouse or virtual
  // keyboard to pick backups, folders, covers, wallpapers, or icons, with guaranteed Z-order.
  TFileBrowser10FootForm = class(TForm)
  private
    FPaintBox: TPaintBox;
    FInput: TInputManager;
    FTitle: string;
    FFolderMode: Boolean;
    FAutoFileName: string;
    FAllowedExts: TStringList;
    FCurrentDir: string;
    FSelectedPath: string;
    FPlaces: array of TFbPlaceItem;
    FPlaceIdx: Integer;
    FPlaceScroll: Integer;
    FEntries: array of TFbEntryItem;
    FEntryIdx: Integer;
    FEntryScroll: Integer;
    FFocusZone: Integer;     // 0: Quick Places, 1: Folder/File List, 2: Bottom Buttons
    FBottomBtnIdx: Integer;  // 0: Save Here / Open Selected, 1: Cancel
    FBtnRects: array[0..1] of TRect;
    function NormalizeBrowserDir(const ADir: string): string;
    function MatchesAllowedExt(const AFileName: string): Boolean;
    function FormatFileSizeShort(ASize: Int64): string;
    function TruncateMiddlePath(C: TCanvas; const APath: string; MaxW: Integer): string;
    function TruncateEndText(C: TCanvas; const AText: string; MaxW: Integer): string;
    procedure AddPlaceIfValid(const ALabel, APath, ATag: string);
    procedure BuildQuickPlaces;
    procedure SyncPlaceHighlight;
    procedure LoadDirectory(const ADir: string);
    procedure NavigateUp;
    procedure EnsurePlaceVisible;
    procedure EnsureEntryVisible;
    procedure ActivateEntry(AIdx: Integer);
    procedure ConfirmPrimaryAction;
    procedure OnShowBrowser(Sender: TObject);
    procedure HandleNavBrowser(Sender: TObject; aAction: TNavAction);
    procedure OnKeyDownBrowser(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure OnMouseDownBrowser(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure OnMouseWheelBrowser(Sender: TObject; Shift: TShiftState; WheelDelta: Integer;
      MousePos: TPoint; var Handled: Boolean);
    procedure OnPaintBrowser(Sender: TObject);
  public
    constructor CreateBrowser(AOwner: TComponent; const ATitle, AInitialDir, AExtensions,
      AAutoFileName: string; AFolderMode: Boolean);
    destructor Destroy; override;
    property SelectedPath: string read FSelectedPath;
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

{ TFileBrowser10FootForm }

const
  FB_VIS_PLACES = 9;
  FB_VIS_ENTRIES = 9;

function GetDefaultPicturesDir: string;
var
  HomeDir, PicDir: string;
begin
  HomeDir := IncludeTrailingPathDelimiter(GetUserDir);
  PicDir := HomeDir + 'Pictures';
  if DirectoryExists(PicDir) then Exit(PicDir);
  PicDir := HomeDir + 'Immagini';
  if DirectoryExists(PicDir) then Exit(PicDir);
  PicDir := HomeDir + 'Bilder';
  if DirectoryExists(PicDir) then Exit(PicDir);
  PicDir := HomeDir + 'Images';
  if DirectoryExists(PicDir) then Exit(PicDir);
  Result := ExcludeTrailingPathDelimiter(HomeDir);
end;

constructor TFileBrowser10FootForm.CreateBrowser(AOwner: TComponent; const ATitle, AInitialDir,
  AExtensions, AAutoFileName: string; AFolderMode: Boolean);
var
  Parts: TStringList;
  I: Integer;
  ExtTok, StartDir: string;
begin
  inherited CreateNew(AOwner);
  FTitle := ATitle;
  FFolderMode := AFolderMode;
  FAutoFileName := Trim(AAutoFileName);
  FSelectedPath := '';
  FPlaceIdx := 0;
  FPlaceScroll := 0;
  FEntryIdx := 0;
  FEntryScroll := 0;
  FBtnRects[0] := Rect(0, 0, 0, 0);
  FBtnRects[1] := Rect(0, 0, 0, 0);

  FAllowedExts := TStringList.Create;
  if Trim(AExtensions) <> '' then
  begin
    Parts := TStringList.Create;
    try
      Parts.StrictDelimiter := True;
      Parts.Delimiter := ';';
      Parts.DelimitedText := LowerCase(AExtensions);
      for I := 0 to Parts.Count - 1 do
      begin
        ExtTok := Trim(Parts[I]);
        if ExtTok <> '' then
        begin
          if Copy(ExtTok, 1, 1) <> '.' then ExtTok := '.' + ExtTok;
          FAllowedExts.Add(ExtTok);
        end;
      end;
    finally
      Parts.Free;
    end;
  end;

  ConfigureModalOverlayForm(Self, AOwner);
  Caption := ATitle;
  Width := 1080;
  Height := 720;
  Color := $121216;
  KeyPreview := True;
  DoubleBuffered := True;

  FPaintBox := TPaintBox.Create(Self);
  FPaintBox.Parent := Self;
  FPaintBox.Align := alClient;
  FPaintBox.OnPaint := @OnPaintBrowser;
  FPaintBox.OnMouseDown := @OnMouseDownBrowser;

  OnShow := @OnShowBrowser;
  OnKeyDown := @OnKeyDownBrowser;
  OnMouseWheel := @OnMouseWheelBrowser;

  FInput := TInputManager.Create(Self);
  FInput.OnNavAction := @HandleNavBrowser;
  FInput.PausePolling(True);

  BuildQuickPlaces;

  StartDir := Trim(AInitialDir);
  if (StartDir = '') or (not DirectoryExists(StartDir)) then
  begin
    if DirectoryExists(GetBackupDirectory) then
      StartDir := GetBackupDirectory
    else
      StartDir := GetUserDir;
  end;
  LoadDirectory(StartDir);

  // In Folder Mode, start with focus directly on "Save Here" for 1-press couch export
  if FFolderMode then
  begin
    FFocusZone := 2;
    FBottomBtnIdx := 0;
  end
  else
  begin
    if Length(FEntries) > 0 then
      FFocusZone := 1
    else
      FFocusZone := 0;
    FBottomBtnIdx := 0;
  end;
end;

destructor TFileBrowser10FootForm.Destroy;
begin
  FInput.Free;
  FAllowedExts.Free;
  inherited Destroy;
end;

function TFileBrowser10FootForm.NormalizeBrowserDir(const ADir: string): string;
var
  S: string;
begin
  S := Trim(ADir);
  if S = '' then Exit('');
  S := ExpandFileName(S);
  {$IFDEF WINDOWS}
  if (Length(S) = 2) and (S[2] = ':') then
    S := S + '\'
  else if (Length(S) > 3) then
    S := ExcludeTrailingPathDelimiter(S);
  {$ELSE}
  if S <> '/' then
    S := ExcludeTrailingPathDelimiter(S);
  {$ENDIF}
  Result := S;
end;

function TFileBrowser10FootForm.MatchesAllowedExt(const AFileName: string): Boolean;
var
  I: Integer;
  LowName, Ext: string;
begin
  if FAllowedExts.Count = 0 then Exit(True);
  LowName := LowerCase(AFileName);
  for I := 0 to FAllowedExts.Count - 1 do
  begin
    Ext := FAllowedExts[I];
    if (Length(LowName) >= Length(Ext)) and
       (Copy(LowName, Length(LowName) - Length(Ext) + 1, Length(Ext)) = Ext) then
      Exit(True);
  end;
  Result := False;
end;

function TFileBrowser10FootForm.FormatFileSizeShort(ASize: Int64): string;
begin
  if ASize < 0 then Exit('');
  if ASize < 1024 then
    Result := IntToStr(ASize) + ' B'
  else if ASize < 1024 * 1024 then
    Result := Format('%.1f KB', [ASize / 1024.0])
  else if ASize < Int64(1024) * 1024 * 1024 then
    Result := Format('%.1f MB', [ASize / (1024.0 * 1024.0)])
  else
    Result := Format('%.2f GB', [ASize / (1024.0 * 1024.0 * 1024.0)]);
end;

function TFileBrowser10FootForm.TruncateMiddlePath(C: TCanvas; const APath: string; MaxW: Integer): string;
var
  KeepLen: Integer;
begin
  Result := APath;
  if C.TextWidth(Result) <= MaxW then Exit;
  KeepLen := Length(APath) - 4;
  while (KeepLen > 10) and (C.TextWidth('...' + Copy(APath, Length(APath) - KeepLen + 1, KeepLen)) > MaxW) do
    Dec(KeepLen, 2);
  if KeepLen < 10 then KeepLen := 10;
  Result := '...' + Copy(APath, Length(APath) - KeepLen + 1, KeepLen);
end;

function TFileBrowser10FootForm.TruncateEndText(C: TCanvas; const AText: string; MaxW: Integer): string;
var
  N: Integer;
begin
  Result := AText;
  if C.TextWidth(Result) <= MaxW then Exit;
  N := Length(AText);
  while (N > 4) and (C.TextWidth(Copy(AText, 1, N) + '...') > MaxW) do
    Dec(N);
  Result := Copy(AText, 1, N) + '...';
end;

procedure TFileBrowser10FootForm.AddPlaceIfValid(const ALabel, APath, ATag: string);
var
  NormPath: string;
  I, N: Integer;
begin
  NormPath := NormalizeBrowserDir(APath);
  if (NormPath = '') or (not DirectoryExists(NormPath)) then Exit;
  for I := 0 to High(FPlaces) do
    if SameText(FPlaces[I].Path, NormPath) then Exit;
  N := Length(FPlaces);
  SetLength(FPlaces, N + 1);
  FPlaces[N].LabelText := ALabel;
  FPlaces[N].Path := NormPath;
  FPlaces[N].Tag := ATag;
end;

procedure TFileBrowser10FootForm.BuildQuickPlaces;
var
  HomeDir: string;
  {$IFDEF WINDOWS}
  DriveMask: LongWord;
  DriveIdx: Integer;
  DriveRoot: string;
  {$ELSE}
  UserName: string;
  ScanRoots: array[0..3] of string;
  RIdx: Integer;
  SR: TSearchRec;
  MountPath: string;
  {$ENDIF}
begin
  SetLength(FPlaces, 0);
  AddPlaceIfValid(I18n.T('settings.fbBackups'), GetBackupDirectory, 'BKP');

  HomeDir := IncludeTrailingPathDelimiter(GetUserDir);
  AddPlaceIfValid(I18n.T('settings.fbHome'), HomeDir, 'HOME');
  AddPlaceIfValid('Desktop', HomeDir + 'Desktop', 'DIR');
  AddPlaceIfValid('Downloads', HomeDir + 'Downloads', 'DIR');
  AddPlaceIfValid('Documents', HomeDir + 'Documents', 'DIR');
  AddPlaceIfValid('Pictures', HomeDir + 'Pictures', 'DIR');

  {$IFDEF WINDOWS}
  DriveMask := WinGetLogicalDrives;
  for DriveIdx := 0 to 25 do
  begin
    if (DriveMask and (LongWord(1) shl DriveIdx)) <> 0 then
    begin
      DriveRoot := Chr(Ord('A') + DriveIdx) + ':\';
      if DirectoryExists(DriveRoot) then
        AddPlaceIfValid(Chr(Ord('A') + DriveIdx) + ':', DriveRoot, 'DRV');
    end;
  end;
  {$ELSE}
  UserName := Trim(GetEnvironmentVariable('USER'));
  if UserName <> '' then
  begin
    ScanRoots[0] := '/run/media/' + UserName;
    ScanRoots[1] := '/media/' + UserName;
  end
  else
  begin
    ScanRoots[0] := '';
    ScanRoots[1] := '';
  end;
  ScanRoots[2] := '/media';
  ScanRoots[3] := '/mnt';

  for RIdx := 0 to High(ScanRoots) do
  begin
    if (ScanRoots[RIdx] <> '') and DirectoryExists(ScanRoots[RIdx]) then
    begin
      if FindFirst(IncludeTrailingPathDelimiter(ScanRoots[RIdx]) + '*', faAnyFile or faDirectory, SR) = 0 then
      begin
        try
          repeat
            if (SR.Name = '.') or (SR.Name = '..') or (Copy(SR.Name, 1, 1) = '.') then Continue;
            if (RIdx = 2) and (UserName <> '') and SameText(SR.Name, UserName) then Continue;
            MountPath := IncludeTrailingPathDelimiter(ScanRoots[RIdx]) + SR.Name;
            if ((SR.Attr and faDirectory) <> 0) or DirectoryExists(MountPath) then
              AddPlaceIfValid(SR.Name, MountPath, 'USB');
          until FindNext(SR) <> 0;
        finally
          FindClose(SR);
        end;
      end;
    end;
  end;
  AddPlaceIfValid(I18n.T('settings.fbRoot'), '/', 'SYS');
  {$ENDIF}
end;

procedure TFileBrowser10FootForm.SyncPlaceHighlight;
var
  I: Integer;
begin
  for I := 0 to High(FPlaces) do
  begin
    if SameText(FPlaces[I].Path, FCurrentDir) then
    begin
      FPlaceIdx := I;
      EnsurePlaceVisible;
      Exit;
    end;
  end;
end;

procedure TFileBrowser10FootForm.LoadDirectory(const ADir: string);
var
  NormDir, ParentDir, FullItem: string;
  HasParentDir, EntryIsDir: Boolean;
  SR: TSearchRec;
  Dirs, Files: array of TFbEntryItem;
  I, J, N, Total: Integer;
  Tmp: TFbEntryItem;
begin
  NormDir := NormalizeBrowserDir(ADir);
  if (NormDir = '') or (not DirectoryExists(NormDir)) then Exit;
  FCurrentDir := NormDir;

  SetLength(Dirs, 0);
  SetLength(Files, 0);

  if FindFirst(IncludeTrailingPathDelimiter(FCurrentDir) + '*', faAnyFile or faDirectory, SR) = 0 then
  begin
    try
      repeat
        if (SR.Name = '.') or (SR.Name = '..') then Continue;
        // Skip hidden dotfiles/dotdirs to keep 10-foot navigation uncluttered
        if Copy(SR.Name, 1, 1) = '.' then Continue;
        FullItem := IncludeTrailingPathDelimiter(FCurrentDir) + SR.Name;
        EntryIsDir := ((SR.Attr and faDirectory) <> 0) or DirectoryExists(FullItem);
        if EntryIsDir then
        begin
          N := Length(Dirs);
          SetLength(Dirs, N + 1);
          Dirs[N].Name := SR.Name;
          Dirs[N].FullPath := NormalizeBrowserDir(FullItem);
          Dirs[N].IsDir := True;
          Dirs[N].IsParent := False;
          Dirs[N].FileSize := 0;
        end
        else if (not FFolderMode) and MatchesAllowedExt(SR.Name) then
        begin
          N := Length(Files);
          SetLength(Files, N + 1);
          Files[N].Name := SR.Name;
          Files[N].FullPath := FullItem;
          Files[N].IsDir := False;
          Files[N].IsParent := False;
          Files[N].FileSize := SR.Size;
        end;
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  end;

  // Insertion sort folders and files alphabetically (case-insensitive)
  for I := 1 to High(Dirs) do
  begin
    Tmp := Dirs[I];
    J := I - 1;
    while (J >= 0) and (LowerCase(Dirs[J].Name) > LowerCase(Tmp.Name)) do
    begin
      Dirs[J + 1] := Dirs[J];
      Dec(J);
    end;
    Dirs[J + 1] := Tmp;
  end;

  for I := 1 to High(Files) do
  begin
    Tmp := Files[I];
    J := I - 1;
    while (J >= 0) and (LowerCase(Files[J].Name) > LowerCase(Tmp.Name)) do
    begin
      Files[J + 1] := Files[J];
      Dec(J);
    end;
    Files[J + 1] := Tmp;
  end;

  ParentDir := ExtractFileDir(ExcludeTrailingPathDelimiter(FCurrentDir));
  {$IFDEF WINDOWS}
  if (Length(ParentDir) = 2) and (ParentDir[2] = ':') then
    ParentDir := ParentDir + '\';
  {$ELSE}
  if ParentDir = '' then
    ParentDir := '/';
  {$ENDIF}
  HasParentDir := (ParentDir <> '') and (not SameText(ParentDir, FCurrentDir)) and DirectoryExists(ParentDir);

  Total := Length(Dirs) + Length(Files);
  if HasParentDir then Inc(Total);
  SetLength(FEntries, Total);

  N := 0;
  if HasParentDir then
  begin
    FEntries[N].Name := I18n.T('settings.fbParent');
    FEntries[N].FullPath := NormalizeBrowserDir(ParentDir);
    FEntries[N].IsDir := True;
    FEntries[N].IsParent := True;
    FEntries[N].FileSize := 0;
    Inc(N);
  end;
  for I := 0 to High(Dirs) do
  begin
    FEntries[N] := Dirs[I];
    Inc(N);
  end;
  for I := 0 to High(Files) do
  begin
    FEntries[N] := Files[I];
    Inc(N);
  end;

  // Highlight first actual item (skipping [..] when content exists)
  if HasParentDir and (Length(FEntries) > 1) then
    FEntryIdx := 1
  else
    FEntryIdx := 0;
  FEntryScroll := 0;
  EnsureEntryVisible;
  SyncPlaceHighlight;
  if Assigned(FPaintBox) then FPaintBox.Invalidate;
end;

procedure TFileBrowser10FootForm.NavigateUp;
begin
  if (Length(FEntries) > 0) and FEntries[0].IsParent then
    LoadDirectory(FEntries[0].FullPath);
end;

procedure TFileBrowser10FootForm.EnsurePlaceVisible;
begin
  if Length(FPlaces) = 0 then
  begin
    FPlaceIdx := 0;
    FPlaceScroll := 0;
    Exit;
  end;
  if FPlaceIdx < 0 then FPlaceIdx := 0;
  if FPlaceIdx > High(FPlaces) then FPlaceIdx := High(FPlaces);
  if FPlaceIdx < FPlaceScroll then FPlaceScroll := FPlaceIdx;
  if FPlaceIdx >= FPlaceScroll + FB_VIS_PLACES then
    FPlaceScroll := FPlaceIdx - FB_VIS_PLACES + 1;
  if FPlaceScroll < 0 then FPlaceScroll := 0;
end;

procedure TFileBrowser10FootForm.EnsureEntryVisible;
begin
  if Length(FEntries) = 0 then
  begin
    FEntryIdx := 0;
    FEntryScroll := 0;
    Exit;
  end;
  if FEntryIdx < 0 then FEntryIdx := 0;
  if FEntryIdx > High(FEntries) then FEntryIdx := High(FEntries);
  if FEntryIdx < FEntryScroll then FEntryScroll := FEntryIdx;
  if FEntryIdx >= FEntryScroll + FB_VIS_ENTRIES then
    FEntryScroll := FEntryIdx - FB_VIS_ENTRIES + 1;
  if FEntryScroll < 0 then FEntryScroll := 0;
end;

procedure TFileBrowser10FootForm.ActivateEntry(AIdx: Integer);
begin
  if (AIdx < 0) or (AIdx > High(FEntries)) then Exit;
  if FEntries[AIdx].IsDir then
    LoadDirectory(FEntries[AIdx].FullPath)
  else
  begin
    FSelectedPath := FEntries[AIdx].FullPath;
    ModalResult := mrOk;
  end;
end;

procedure TFileBrowser10FootForm.ConfirmPrimaryAction;
begin
  if FFolderMode then
  begin
    FSelectedPath := FCurrentDir;
    ModalResult := mrOk;
  end
  else
  begin
    if (FEntryIdx >= 0) and (FEntryIdx <= High(FEntries)) then
      ActivateEntry(FEntryIdx);
  end;
end;

procedure TFileBrowser10FootForm.OnShowBrowser(Sender: TObject);
begin
  ActivateModalOverlayForm(Self);
  FInput.PausePolling(False);
end;

procedure TFileBrowser10FootForm.HandleNavBrowser(Sender: TObject; aAction: TNavAction);
begin
  case aAction of
    naPrevTab:
      begin
        FFocusZone := 0;
        FPaintBox.Invalidate;
      end;
    naNextTab:
      begin
        if Length(FEntries) > 0 then FFocusZone := 1 else FFocusZone := 2;
        FPaintBox.Invalidate;
      end;
    naUp:
      case FFocusZone of
        0:
          if FPlaceIdx > 0 then
          begin
            Dec(FPlaceIdx);
            EnsurePlaceVisible;
            FPaintBox.Invalidate;
          end;
        1:
          if FEntryIdx > 0 then
          begin
            Dec(FEntryIdx);
            EnsureEntryVisible;
            FPaintBox.Invalidate;
          end;
        2:
          begin
            if Length(FEntries) > 0 then
              FFocusZone := 1
            else
              FFocusZone := 0;
            FPaintBox.Invalidate;
          end;
      end;
    naDown:
      case FFocusZone of
        0:
          if FPlaceIdx < High(FPlaces) then
          begin
            Inc(FPlaceIdx);
            EnsurePlaceVisible;
            FPaintBox.Invalidate;
          end
          else
          begin
            FFocusZone := 2;
            FBottomBtnIdx := 0;
            FPaintBox.Invalidate;
          end;
        1:
          if FEntryIdx < High(FEntries) then
          begin
            Inc(FEntryIdx);
            EnsureEntryVisible;
            FPaintBox.Invalidate;
          end
          else
          begin
            FFocusZone := 2;
            FBottomBtnIdx := 0;
            FPaintBox.Invalidate;
          end;
      end;
    naLeft:
      case FFocusZone of
        1:
          begin
            FFocusZone := 0;
            FPaintBox.Invalidate;
          end;
        2:
          if FBottomBtnIdx > 0 then
          begin
            Dec(FBottomBtnIdx);
            FPaintBox.Invalidate;
          end
          else
          begin
            FFocusZone := 0;
            FPaintBox.Invalidate;
          end;
      end;
    naRight:
      case FFocusZone of
        0:
          begin
            if Length(FEntries) > 0 then
              FFocusZone := 1
            else
            begin
              FFocusZone := 2;
              FBottomBtnIdx := 0;
            end;
            FPaintBox.Invalidate;
          end;
        1:
          begin
            FFocusZone := 2;
            FBottomBtnIdx := 0;
            FPaintBox.Invalidate;
          end;
        2:
          if FBottomBtnIdx < 1 then
          begin
            Inc(FBottomBtnIdx);
            FPaintBox.Invalidate;
          end;
      end;
    naConfirm:
      case FFocusZone of
        0:
          if (FPlaceIdx >= 0) and (FPlaceIdx <= High(FPlaces)) then
          begin
            LoadDirectory(FPlaces[FPlaceIdx].Path);
            if FFolderMode then
            begin
              FFocusZone := 2;
              FBottomBtnIdx := 0;
            end
            else if Length(FEntries) > 0 then
              FFocusZone := 1;
            FPaintBox.Invalidate;
          end;
        1:
          ActivateEntry(FEntryIdx);
        2:
          if FBottomBtnIdx = 0 then
            ConfirmPrimaryAction
          else
            ModalResult := mrCancel;
      end;
    naBack:
      ModalResult := mrCancel;
  end;
end;

procedure TFileBrowser10FootForm.OnKeyDownBrowser(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_BACK then
  begin
    Key := 0;
    NavigateUp;
    Exit;
  end;
  if Key = VK_TAB then
  begin
    Key := 0;
    FFocusZone := (FFocusZone + 1) mod 3;
    FPaintBox.Invalidate;
    Exit;
  end;
  if (Key = VK_PRIOR) and (FFocusZone = 1) then
  begin
    Key := 0;
    Dec(FEntryIdx, FB_VIS_ENTRIES);
    EnsureEntryVisible;
    FPaintBox.Invalidate;
    Exit;
  end;
  if (Key = VK_NEXT) and (FFocusZone = 1) then
  begin
    Key := 0;
    Inc(FEntryIdx, FB_VIS_ENTRIES);
    EnsureEntryVisible;
    FPaintBox.Invalidate;
    Exit;
  end;
  FInput.HandleFormKeyDown(Key, Shift);
end;

procedure TFileBrowser10FootForm.OnMouseDownBrowser(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
var
  Slot, Idx: Integer;
begin
  if Button <> mbLeft then Exit;

  if PtInRect(FBtnRects[0], Point(X, Y)) then
  begin
    FFocusZone := 2;
    FBottomBtnIdx := 0;
    ConfirmPrimaryAction;
    Exit;
  end;
  if PtInRect(FBtnRects[1], Point(X, Y)) then
  begin
    ModalResult := mrCancel;
    Exit;
  end;

  // Quick Places sidebar click
  if (X >= 36) and (X <= 284) and (Y >= 130) and (Y < 130 + FB_VIS_PLACES * 51) then
  begin
    Slot := (Y - 130) div 51;
    Idx := FPlaceScroll + Slot;
    if (Idx >= 0) and (Idx <= High(FPlaces)) then
    begin
      FFocusZone := 0;
      FPlaceIdx := Idx;
      LoadDirectory(FPlaces[Idx].Path);
      Exit;
    end;
  end;

  // Right panel folder/file list click
  if (X >= 308) and (X <= Width - 36) and (Y >= 108) and (Y < 108 + FB_VIS_ENTRIES * 54) then
  begin
    Slot := (Y - 108) div 54;
    Idx := FEntryScroll + Slot;
    if (Idx >= 0) and (Idx <= High(FEntries)) then
    begin
      FFocusZone := 1;
      FEntryIdx := Idx;
      ActivateEntry(Idx);
      Exit;
    end;
  end;
end;

procedure TFileBrowser10FootForm.OnMouseWheelBrowser(Sender: TObject; Shift: TShiftState;
  WheelDelta: Integer; MousePos: TPoint; var Handled: Boolean);
begin
  Handled := True;
  if MousePos.X < 296 then
  begin
    if WheelDelta > 0 then
    begin
      if FPlaceIdx > 0 then Dec(FPlaceIdx);
    end
    else
    begin
      if FPlaceIdx < High(FPlaces) then Inc(FPlaceIdx);
    end;
    EnsurePlaceVisible;
    FPaintBox.Invalidate;
  end
  else
  begin
    if WheelDelta > 0 then
    begin
      if FEntryIdx > 0 then Dec(FEntryIdx);
    end
    else
    begin
      if FEntryIdx < High(FEntries) then Inc(FEntryIdx);
    end;
    EnsureEntryVisible;
    FPaintBox.Invalidate;
  end;
end;

procedure TFileBrowser10FootForm.OnPaintBrowser(Sender: TObject);
var
  C: TCanvas;
  AccentCol, BadgeBg, BadgeFg: TColor;
  I, Slot, Idx, MaxVis: Integer;
  R, BadgeR: TRect;
  PathTxt, ItemTxt, SizeTxt, BadgeTxt, LeftInfo, PrimaryLbl, CancelLbl, HintTxt: string;
  IsSel, HasNonParent: Boolean;
begin
  C := FPaintBox.Canvas;
  AccentCol := RGBToColor(56, 189, 248);

  // Outer modal frame
  C.Brush.Style := bsSolid;
  C.Brush.Color := $121216;
  C.FillRect(0, 0, Width, Height);
  C.Pen.Color := $52525B;
  C.Pen.Width := 2;
  C.RoundRect(2, 2, Width - 2, Height - 2, 16, 16);
  C.Pen.Width := 1;

  // Title
  C.Brush.Style := bsClear;
  C.Font.Name := 'Segoe UI';
  C.Font.Size := 18;
  C.Font.Style := [fsBold];
  C.Font.Color := clWhite;
  C.TextOut(32, 14, FTitle);

  // Current directory breadcrumb bar
  R := Rect(32, 50, Width - 32, 84);
  C.Brush.Style := bsSolid;
  C.Brush.Color := $1A1A20;
  C.Pen.Color := $2F2F37;
  C.RoundRect(R, 8, 8);
  C.Brush.Style := bsClear;
  C.Font.Size := 11;
  C.Font.Style := [fsBold];
  C.Font.Color := AccentCol;
  PathTxt := TruncateMiddlePath(C, FCurrentDir, (R.Right - R.Left) - 24);
  C.TextOut(R.Left + 12, R.Top + 7, PathTxt);

  // Left panel: Quick Places
  R := Rect(32, 96, 288, 608);
  C.Brush.Style := bsSolid;
  C.Brush.Color := $17171C;
  if FFocusZone = 0 then
  begin
    C.Pen.Color := AccentCol;
    C.Pen.Width := 2;
  end
  else
  begin
    C.Pen.Color := $2F2F37;
    C.Pen.Width := 1;
  end;
  C.RoundRect(R, 12, 12);
  C.Pen.Width := 1;

  C.Brush.Style := bsClear;
  C.Font.Size := 10;
  C.Font.Style := [fsBold];
  if FFocusZone = 0 then C.Font.Color := AccentCol else C.Font.Color := $A1A1AA;
  C.TextOut(46, 105, I18n.T('settings.fbPlaces'));

  MaxVis := FB_VIS_PLACES;
  for Slot := 0 to MaxVis - 1 do
  begin
    Idx := FPlaceScroll + Slot;
    if Idx > High(FPlaces) then Break;
    R := Rect(40, 130 + Slot * 51, 280, 130 + Slot * 51 + 44);
    IsSel := (Idx = FPlaceIdx);

    C.Brush.Style := bsSolid;
    if (FFocusZone = 0) and IsSel then
    begin
      C.Brush.Color := AccentCol;
      C.Pen.Color := clWhite;
      C.Pen.Width := 2;
    end
    else if IsSel then
    begin
      C.Brush.Color := $232834;
      C.Pen.Color := AccentCol;
      C.Pen.Width := 1;
    end
    else
    begin
      C.Brush.Color := $1F1F26;
      C.Pen.Color := $2D2D35;
      C.Pen.Width := 1;
    end;
    C.RoundRect(R, 9, 9);
    C.Pen.Width := 1;

    // Place tag badge
    BadgeR := Rect(R.Left + 8, R.Top + 10, R.Left + 52, R.Top + 34);
    C.Brush.Style := bsSolid;
    if (FFocusZone = 0) and IsSel then
    begin
      C.Brush.Color := $121216;
      BadgeFg := clWhite;
    end
    else if FPlaces[Idx].Tag = 'USB' then
    begin
      C.Brush.Color := RGBToColor(22, 101, 52);
      BadgeFg := RGBToColor(134, 239, 172);
    end
    else if FPlaces[Idx].Tag = 'BKP' then
    begin
      C.Brush.Color := RGBToColor(120, 53, 15);
      BadgeFg := RGBToColor(253, 224, 71);
    end
    else
    begin
      C.Brush.Color := $2A2A35;
      BadgeFg := $D4D4D8;
    end;
    C.Pen.Color := C.Brush.Color;
    C.RoundRect(BadgeR, 5, 5);
    C.Brush.Style := bsClear;
    C.Font.Size := 8;
    C.Font.Style := [fsBold];
    C.Font.Color := BadgeFg;
    C.TextOut(BadgeR.Left + (44 - C.TextWidth(FPlaces[Idx].Tag)) div 2, BadgeR.Top + 5, FPlaces[Idx].Tag);

    // Place label
    C.Font.Size := 11;
    C.Font.Style := [fsBold];
    if (FFocusZone = 0) and IsSel then C.Font.Color := clBlack else C.Font.Color := clWhite;
    ItemTxt := TruncateEndText(C, FPlaces[Idx].LabelText, (R.Right - R.Left) - 68);
    C.TextOut(R.Left + 60, R.Top + 12, ItemTxt);
  end;

  if FPlaceScroll > 0 then
  begin
    C.Brush.Style := bsClear;
    C.Font.Size := 11;
    C.Font.Style := [fsBold];
    C.Font.Color := AccentCol;
    C.TextOut(268, 103, '^');
  end;
  if FPlaceScroll + FB_VIS_PLACES < Length(FPlaces) then
  begin
    C.Brush.Style := bsClear;
    C.Font.Size := 11;
    C.Font.Style := [fsBold];
    C.Font.Color := AccentCol;
    C.TextOut(268, 588, 'v');
  end;

  // Right panel: Directory & File List
  R := Rect(304, 96, Width - 32, 608);
  C.Brush.Style := bsSolid;
  C.Brush.Color := $17171C;
  if FFocusZone = 1 then
  begin
    C.Pen.Color := AccentCol;
    C.Pen.Width := 2;
  end
  else
  begin
    C.Pen.Color := $2F2F37;
    C.Pen.Width := 1;
  end;
  C.RoundRect(R, 12, 12);
  C.Pen.Width := 1;

  HasNonParent := False;
  for I := 0 to High(FEntries) do
    if not FEntries[I].IsParent then
    begin
      HasNonParent := True;
      Break;
    end;

  for Slot := 0 to FB_VIS_ENTRIES - 1 do
  begin
    Idx := FEntryScroll + Slot;
    if Idx > High(FEntries) then Break;
    R := Rect(314, 108 + Slot * 54, Width - 46, 108 + Slot * 54 + 46);
    IsSel := (Idx = FEntryIdx);

    C.Brush.Style := bsSolid;
    if (FFocusZone = 1) and IsSel then
    begin
      C.Brush.Color := AccentCol;
      C.Pen.Color := clWhite;
      C.Pen.Width := 2;
    end
    else if IsSel then
    begin
      C.Brush.Color := $232834;
      C.Pen.Color := $52525B;
      C.Pen.Width := 1;
    end
    else
    begin
      C.Brush.Color := $1F1F26;
      C.Pen.Color := $2B2B33;
      C.Pen.Width := 1;
    end;
    C.RoundRect(R, 9, 9);
    C.Pen.Width := 1;

    // Entry type badge
    if FEntries[Idx].IsParent then
    begin
      BadgeTxt := '..';
      BadgeBg := $3F3F46;
      BadgeFg := clWhite;
    end
    else if FEntries[Idx].IsDir then
    begin
      BadgeTxt := 'DIR';
      BadgeBg := RGBToColor(12, 74, 110);
      BadgeFg := RGBToColor(125, 211, 252);
    end
    else
    begin
      BadgeTxt := 'FILE';
      BadgeBg := RGBToColor(20, 83, 45);
      BadgeFg := RGBToColor(134, 239, 172);
    end;

    BadgeR := Rect(R.Left + 10, R.Top + 11, R.Left + 62, R.Top + 35);
    C.Brush.Style := bsSolid;
    if (FFocusZone = 1) and IsSel then
    begin
      C.Brush.Color := $121216;
      BadgeFg := clWhite;
    end
    else
      C.Brush.Color := BadgeBg;
    C.Pen.Color := C.Brush.Color;
    C.RoundRect(BadgeR, 6, 6);
    C.Brush.Style := bsClear;
    C.Font.Size := 8;
    C.Font.Style := [fsBold];
    C.Font.Color := BadgeFg;
    C.TextOut(BadgeR.Left + (52 - C.TextWidth(BadgeTxt)) div 2, BadgeR.Top + 5, BadgeTxt);

    // Optional file size right-aligned
    SizeTxt := '';
    if not FEntries[Idx].IsDir then
      SizeTxt := FormatFileSizeShort(FEntries[Idx].FileSize);

    if SizeTxt <> '' then
    begin
      C.Font.Size := 10;
      C.Font.Style := [fsBold];
      if (FFocusZone = 1) and IsSel then C.Font.Color := $18181B else C.Font.Color := $A1A1AA;
      C.TextOut(R.Right - 14 - C.TextWidth(SizeTxt), R.Top + 14, SizeTxt);
    end;

    // Entry name
    C.Font.Size := 12;
    if FEntries[Idx].IsDir then C.Font.Style := [fsBold] else C.Font.Style := [];
    if (FFocusZone = 1) and IsSel then C.Font.Color := clBlack else C.Font.Color := clWhite;
    ItemTxt := TruncateEndText(C, FEntries[Idx].Name, (R.Right - R.Left) - 180);
    C.TextOut(R.Left + 74, R.Top + 12, ItemTxt);
  end;

  // Helpful empty-folder note when no subfolders / matching files exist
  if not HasNonParent then
  begin
    C.Brush.Style := bsClear;
    C.Font.Size := 12;
    C.Font.Style := [];
    C.Font.Color := $A1A1AA;
    if FFolderMode then
      ItemTxt := I18n.T('settings.fbEmptyFolders')
    else
      ItemTxt := I18n.T('settings.fbEmptyFiles');
    C.TextOut(304 + ((Width - 336) - C.TextWidth(ItemTxt)) div 2, 330, ItemTxt);
  end;

  if FEntryScroll > 0 then
  begin
    C.Brush.Style := bsClear;
    C.Font.Size := 11;
    C.Font.Style := [fsBold];
    C.Font.Color := AccentCol;
    C.TextOut(Width - 44, 98, '^');
  end;
  if FEntryScroll + FB_VIS_ENTRIES < Length(FEntries) then
  begin
    C.Brush.Style := bsClear;
    C.Font.Size := 11;
    C.Font.Style := [fsBold];
    C.Font.Color := AccentCol;
    C.TextOut(Width - 44, 588, 'v');
  end;

  // Bottom bar left info (auto output filename in Folder Mode, or highlighted item in File Mode)
  C.Brush.Style := bsClear;
  C.Font.Size := 11;
  C.Font.Style := [fsBold];
  if FFolderMode and (FAutoFileName <> '') then
  begin
    C.Font.Color := RGBToColor(74, 222, 128);
    LeftInfo := I18n.Fmt('settings.fbAutoFile', ['name', FAutoFileName]);
  end
  else if (not FFolderMode) and (FEntryIdx >= 0) and (FEntryIdx <= High(FEntries)) and (not FEntries[FEntryIdx].IsDir) then
  begin
    C.Font.Color := RGBToColor(74, 222, 128);
    LeftInfo := FEntries[FEntryIdx].Name;
  end
  else
  begin
    C.Font.Color := $A1A1AA;
    LeftInfo := '';
  end;
  if LeftInfo <> '' then
  begin
    LeftInfo := TruncateEndText(C, LeftInfo, Width - 524);
    C.TextOut(34, 639, LeftInfo);
  end;

  // Bottom buttons (0: Primary Save Here / Open Selected, 1: Cancel)
  FBtnRects[0] := Rect(Width - 472, 622, Width - 252, 674);
  FBtnRects[1] := Rect(Width - 236, 622, Width - 32, 674);

  if FFolderMode then
    PrimaryLbl := I18n.T('settings.fbSaveHere')
  else
    PrimaryLbl := I18n.T('settings.fbOpenFile');
  CancelLbl := I18n.T('settings.fbCancel');

  // Primary button
  C.Brush.Style := bsSolid;
  if (FFocusZone = 2) and (FBottomBtnIdx = 0) then
  begin
    C.Brush.Color := AccentCol;
    C.Pen.Color := clWhite;
    C.Pen.Width := 2;
    C.Font.Color := clBlack;
  end
  else
  begin
    if FFolderMode then
      C.Brush.Color := RGBToColor(22, 101, 52)
    else
      C.Brush.Color := $27272A;
    C.Pen.Color := $52525B;
    C.Pen.Width := 1;
    C.Font.Color := clWhite;
  end;
  C.RoundRect(FBtnRects[0], 12, 12);
  C.Brush.Style := bsClear;
  C.Font.Size := 13;
  C.Font.Style := [fsBold];
  C.TextOut(FBtnRects[0].Left + ((FBtnRects[0].Right - FBtnRects[0].Left) - C.TextWidth(PrimaryLbl)) div 2,
    FBtnRects[0].Top + 14, PrimaryLbl);

  // Cancel button
  C.Brush.Style := bsSolid;
  if (FFocusZone = 2) and (FBottomBtnIdx = 1) then
  begin
    C.Brush.Color := RGBToColor(225, 29, 72);
    C.Pen.Color := clWhite;
    C.Pen.Width := 2;
    C.Font.Color := clWhite;
  end
  else
  begin
    C.Brush.Color := $27272A;
    C.Pen.Color := $52525B;
    C.Pen.Width := 1;
    C.Font.Color := $D4D4D8;
  end;
  C.RoundRect(FBtnRects[1], 12, 12);
  C.Pen.Width := 1;
  C.Brush.Style := bsClear;
  C.Font.Size := 13;
  C.Font.Style := [fsBold];
  C.TextOut(FBtnRects[1].Left + ((FBtnRects[1].Right - FBtnRects[1].Left) - C.TextWidth(CancelLbl)) div 2,
    FBtnRects[1].Top + 14, CancelLbl);

  // Footer navigation hint
  C.Brush.Style := bsClear;
  C.Font.Size := 10;
  C.Font.Style := [];
  C.Font.Color := $A1A1AA;
  if FFolderMode then
    HintTxt := I18n.T('settings.fbHintFolder')
  else
    HintTxt := I18n.T('settings.fbHintFile');
  C.TextOut((Width - C.TextWidth(HintTxt)) div 2, 688, HintTxt);
end;

function ShowFilePicker10FootDialog(
  AOwner: TComponent;
  const ATitle, AInitialDir, AExtensions: string;
  out SelectedFile: string
): Boolean;
var
  F: TFileBrowser10FootForm;
begin
  Result := False;
  SelectedFile := '';
  F := TFileBrowser10FootForm.CreateBrowser(AOwner, ATitle, AInitialDir, AExtensions, '', False);
  try
    if ShowModalOverOwner(AOwner, F) = mrOk then
    begin
      SelectedFile := F.SelectedPath;
      Result := (SelectedFile <> '') and FileExists(SelectedFile);
    end;
  finally
    F.Free;
  end;
end;

function ShowFolderPicker10FootDialog(
  AOwner: TComponent;
  const ATitle, AInitialDir, AAutoFileName: string;
  out SelectedDir: string
): Boolean;
var
  F: TFileBrowser10FootForm;
begin
  Result := False;
  SelectedDir := '';
  F := TFileBrowser10FootForm.CreateBrowser(AOwner, ATitle, AInitialDir, '', AAutoFileName, True);
  try
    if ShowModalOverOwner(AOwner, F) = mrOk then
    begin
      SelectedDir := F.SelectedPath;
      Result := (SelectedDir <> '') and DirectoryExists(SelectedDir);
    end;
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
    Caption := 'PlayOnTV-OSK';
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
  BringToFront;
  if FExternalMode then
  begin
    if HandleAllocated then
      ForceOverlayWindowToForeground(PtrUInt(Handle), True, Caption)
    else
      ForceOverlayWindowToForeground(0, True, Caption);
    FFocusAttempts := 5;
    FFocusTimer.Enabled := True;
  end;
  if CanFocus then SetFocus;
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
  Top := (Screen.Height - Height) div 2;
  FPaintBox.Invalidate;
end;

procedure TVirtualKeyboardForm.ExitPhysicalTypingMode;
begin
  if not FPhysicalTypingMode then Exit;
  FPhysicalTypingMode := False;
  Height := 530;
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
    if Key = VK_RETURN then
    begin
      FSendEnterAfter := FExternalMode;
      ModalResult := mrOk;
      Key := 0;
    end
    else if Key in [VK_UP, VK_DOWN, VK_LEFT, VK_RIGHT] then
      Key := 0;
    Exit;
  end;
  // Arrow keys & Enter navigate the on-screen keyboard so remotes and D-pads keep working
  if Key in [VK_UP, VK_DOWN, VK_LEFT, VK_RIGHT, VK_RETURN] then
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
    Result := KB.ShowModal = mrOk;
    if Result then
    begin
      TextValue := KB.ResultText;
      SendEnterAfter := KB.SendEnterAfter;
    end;
  finally
    KB.Free;
  end;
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
  BringToFront;
  {$IFDEF WINDOWS}
  if HandleAllocated then WinSetForegroundWindow(Handle);
  {$ENDIF}
  if CanFocus then SetFocus;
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
    BringToFront;
    {$IFDEF WINDOWS}
    if HandleAllocated then WinSetForegroundWindow(Handle);
    {$ENDIF}
    if CanFocus then SetFocus;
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
begin
  if Key = VK_BACK then
  begin
    if Length(FFilterText) > 0 then
    begin
      Delete(FFilterText, Length(FFilterText), 1);
      RebuildFilter;
      FPaintBox.Invalidate;
    end;
    Key := 0;
    Exit;
  end;
  FInput.HandleFormKeyDown(Key, Shift);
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

{ TCoverSearchThread }

constructor TCoverSearchThread.CreateSearch(const AQuery, ASourceFilter: string);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  InitCriticalSection(FCS);
  FQuery := AQuery;
  FSourceFilter := ASourceFilter;
  FCancelFlag := False;
  FResultsReady := False;
  FAllDone := False;
  SetLength(FResults, 0);
  SetLength(FThumbFiles, 0);
  SetLength(FThumbDone, 0);
  Start;
end;

destructor TCoverSearchThread.Destroy;
begin
  DoneCriticalSection(FCS);
  inherited Destroy;
end;

procedure TCoverSearchThread.RequestCancel;
begin
  FCancelFlag := True;
  Terminate;
end;

procedure TCoverSearchThread.Execute;
var
  LocalRes: TCoverSearchCandidateArray;
  I: Integer;
  PreviewUrl, SrcFile: string;
begin
  try
    LocalRes := SearchOnlineCovers(FQuery, FSourceFilter, @FCancelFlag);
    EnterCriticalSection(FCS);
    try
      FResults := LocalRes;
      SetLength(FThumbFiles, Length(LocalRes));
      SetLength(FThumbDone, Length(LocalRes));
      for I := 0 to High(LocalRes) do
      begin
        FThumbFiles[I] := LocalRes[I].LocalPath;
        FThumbDone[I] := (LocalRes[I].LocalPath <> '');
      end;
      FResultsReady := True;
    finally
      LeaveCriticalSection(FCS);
    end;

    // Progressively download preview thumbnails off the UI thread
    for I := 0 to High(LocalRes) do
    begin
      if FCancelFlag or Terminated then Break;
      if LocalRes[I].LocalPath <> '' then Continue;
      PreviewUrl := Trim(LocalRes[I].ThumbUrl);
      if PreviewUrl = '' then PreviewUrl := Trim(LocalRes[I].ImageUrl);
      SrcFile := '';
      if PreviewUrl <> '' then
        SrcFile := DownloadCoverPreviewToTemp(PreviewUrl, @FCancelFlag);
      if (SrcFile = '') and (not FCancelFlag) and (not Terminated) and
         (LocalRes[I].ImageUrl <> '') and (LocalRes[I].ImageUrl <> PreviewUrl) then
        SrcFile := DownloadCoverPreviewToTemp(LocalRes[I].ImageUrl, @FCancelFlag);

      EnterCriticalSection(FCS);
      try
        if I <= High(FThumbFiles) then
        begin
          FThumbFiles[I] := SrcFile;
          FThumbDone[I] := True;
        end;
      finally
        LeaveCriticalSection(FCS);
      end;
    end;
  except
    on E: Exception do
      LogDiag('WARN', 'Cover search worker exception: ' + E.Message);
  end;

  EnterCriticalSection(FCS);
  try
    FResultsReady := True;
    FAllDone := True;
  finally
    LeaveCriticalSection(FCS);
  end;
end;

procedure TCoverSearchThread.ReadSnapshot(out AResultsReady, AAllDone: Boolean;
  out AResults: TCoverSearchCandidateArray;
  out AThumbFiles: TCoverThumbPathArray;
  out AThumbDone: TCoverBoolArray);
var
  I: Integer;
begin
  EnterCriticalSection(FCS);
  try
    AResultsReady := FResultsReady;
    AAllDone := FAllDone;
    SetLength(AResults, Length(FResults));
    for I := 0 to High(FResults) do
      AResults[I] := FResults[I];
    SetLength(AThumbFiles, Length(FThumbFiles));
    for I := 0 to High(FThumbFiles) do
      AThumbFiles[I] := FThumbFiles[I];
    SetLength(AThumbDone, Length(FThumbDone));
    for I := 0 to High(FThumbDone) do
      AThumbDone[I] := FThumbDone[I];
  finally
    LeaveCriticalSection(FCS);
  end;
end;

{ TCoverDownloadThread }

constructor TCoverDownloadThread.CreateDownload(const AImageUrl, AThumbUrl, AItemHint, ARecSize: string);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  InitCriticalSection(FCS);
  FImageUrl := AImageUrl;
  FThumbUrl := AThumbUrl;
  FItemHint := AItemHint;
  FRecSize := ARecSize;
  FCancelFlag := False;
  FDoneFlag := False;
  FSavedPath := '';
  Start;
end;

destructor TCoverDownloadThread.Destroy;
begin
  DoneCriticalSection(FCS);
  inherited Destroy;
end;

procedure TCoverDownloadThread.RequestCancel;
begin
  FCancelFlag := True;
  Terminate;
end;

procedure TCoverDownloadThread.Execute;
var
  SavedPath, FallbackUrl: string;
begin
  SavedPath := '';
  try
    if (not FCancelFlag) and (not Terminated) then
      SavedPath := DownloadCoverImageToAssets(FImageUrl, FItemHint, @FCancelFlag);
    if (SavedPath = '') and (not FCancelFlag) and (not Terminated) and (FThumbUrl <> '') then
    begin
      FallbackUrl := FThumbUrl;
      if (Pos('mm.bing.net/th', LowerCase(FallbackUrl)) > 0) and (Pos('&w=', FallbackUrl) = 0) then
        FallbackUrl := FallbackUrl + '&w=800&h=800';
      SavedPath := DownloadCoverImageToAssets(FallbackUrl, FItemHint, @FCancelFlag);
    end;
  except
    on E: Exception do
    begin
      LogDiag('WARN', 'Cover download worker exception: ' + E.Message);
      SavedPath := '';
    end;
  end;

  EnterCriticalSection(FCS);
  try
    FSavedPath := SavedPath;
    FDoneFlag := True;
  finally
    LeaveCriticalSection(FCS);
  end;
end;

procedure TCoverDownloadThread.ReadResult(out ADone, AWasCancelled: Boolean; out ASavedPath, ARecSize: string);
begin
  EnterCriticalSection(FCS);
  try
    ADone := FDoneFlag;
    AWasCancelled := FCancelFlag;
    ASavedPath := FSavedPath;
    ARecSize := FRecSize;
  finally
    LeaveCriticalSection(FCS);
  end;
end;

{ TCoverBrowser10FootForm }

const
  CB_COLS = 3;
  CB_VIS_ROWS = 2;
  CB_GRID_LEFT = 36;
  CB_GRID_TOP = 152;
  CB_CARD_W = 356;
  CB_CARD_H = 220;
  CB_GAP_X = 20;
  CB_GAP_Y = 18;

constructor TCoverBrowser10FootForm.CreateCoverBrowser(AOwner: TComponent; const aInitialQuery, aItemHint: string);
begin
  inherited CreateNew(AOwner);
  if not Application.Icon.Empty then Icon.Assign(Application.Icon);
  FQuery := Trim(aInitialQuery);
  FItemHint := Trim(aItemHint);
  if FItemHint = '' then FItemHint := 'tile_cover';
  // Start on Logo ("<name> logo") when tile name is provided, else local Gallery
  if Length(FQuery) >= 2 then
    FSourceIdx := 0
  else
    FSourceIdx := 3;
  FFocusZone := 1;
  FTopFocusIdx := FSourceIdx + 1;
  FBottomFocusIdx := 3;
  FHoverZone := -1;
  FHoverIdx := -1;
  FSearchThread := nil;
  FDownloadThread := nil;
  SetLength(FResults, 0);
  SetLength(FThumbs, 0);
  SetLength(FThumbTried, 0);
  SetLength(FThumbReadyPaths, 0);
  FResultsApplied := False;
  FIsSearching := False;
  FIsDownloading := False;
  FLoadAnimStep := 0;
  FSelPos := 0;
  FScrollRow := 0;
  FResultCoverPath := '';
  FResultTileSize := '';
  FClearRequested := False;
  FAutoSearched := False;
  FStatusMsg := I18n.T('coverBrowser.searchingCancelHint');

  ConfigureModalOverlayForm(Self, AOwner);
  Width := 1180;
  Height := 740;
  Color := $121216;
  KeyPreview := True;
  DoubleBuffered := True;

  FPaintBox := TPaintBox.Create(Self);
  FPaintBox.Parent := Self;
  FPaintBox.Align := alClient;
  FPaintBox.OnPaint := @OnPaintCover;
  FPaintBox.OnMouseDown := @OnMouseCover;
  FPaintBox.OnMouseMove := @OnMouseMoveCover;

  FAsyncTimer := TTimer.Create(Self);
  FAsyncTimer.Interval := 120;
  FAsyncTimer.Enabled := False;
  FAsyncTimer.OnTimer := @OnAsyncPollTimer;

  OnKeyDown := @OnKeyDownCover;
  OnMouseWheel := @OnMouseWheelCover;
  OnShow := @OnShowCover;

  FInput := TInputManager.Create(Self);
  FInput.OnNavAction := @HandleNav;
  FInput.PausePolling(True);
end;

destructor TCoverBrowser10FootForm.Destroy;
begin
  if Assigned(FAsyncTimer) then FAsyncTimer.Enabled := False;
  CancelAllWorkers;
  ClearThumbCache;
  FInput.Free;
  inherited Destroy;
end;

procedure TCoverBrowser10FootForm.ClearThumbCache;
var
  I: Integer;
begin
  for I := 0 to High(FThumbs) do
    FreeAndNil(FThumbs[I]);
  SetLength(FThumbs, 0);
  SetLength(FThumbTried, 0);
  SetLength(FThumbReadyPaths, 0);
end;

procedure TCoverBrowser10FootForm.CancelSearchWorker;
begin
  if Assigned(FSearchThread) then
  begin
    FSearchThread.RequestCancel;
    FSearchThread.WaitFor;
    FreeAndNil(FSearchThread);
  end;
  FIsSearching := False;
  if not FIsDownloading then
    FAsyncTimer.Enabled := False;
end;

procedure TCoverBrowser10FootForm.CancelDownloadWorker;
begin
  if Assigned(FDownloadThread) then
  begin
    FDownloadThread.RequestCancel;
    FDownloadThread.WaitFor;
    FreeAndNil(FDownloadThread);
  end;
  FIsDownloading := False;
  if not FIsSearching then
    FAsyncTimer.Enabled := False;
end;

procedure TCoverBrowser10FootForm.CancelAllWorkers;
begin
  CancelDownloadWorker;
  CancelSearchWorker;
end;

procedure TCoverBrowser10FootForm.OnAsyncPollTimer(Sender: TObject);
var
  ResReady, AllDone, NeedPaint: Boolean;
  SnapRes: TCoverSearchCandidateArray;
  SnapPaths: TCoverThumbPathArray;
  SnapDone: TCoverBoolArray;
  DlDone, DlCancelled: Boolean;
  SavedPath, RecSz: string;
  I: Integer;
begin
  NeedPaint := False;
  FLoadAnimStep := (FLoadAnimStep + 1) mod 4;

  // 1. Poll active full-resolution cover download worker
  if Assigned(FDownloadThread) then
  begin
    NeedPaint := True;
    FDownloadThread.ReadResult(DlDone, DlCancelled, SavedPath, RecSz);
    if DlDone then
    begin
      FDownloadThread.WaitFor;
      FreeAndNil(FDownloadThread);
      FIsDownloading := False;
      if not FIsSearching then FAsyncTimer.Enabled := False;

      if DlCancelled then
      begin
        FStatusMsg := I18n.T('coverBrowser.cancelled');
        FPaintBox.Invalidate;
        Exit;
      end;

      if SavedPath <> '' then
      begin
        FResultCoverPath := SavedPath;
        FResultTileSize := RecSz;
        FClearRequested := False;
        ModalResult := mrOk;
        Exit;
      end
      else
      begin
        LogDiag('WARN', 'Cover Studio full cover download failed for query "' + FQuery + '"');
        FStatusMsg := I18n.T('coverBrowser.downloadFailed');
        FPaintBox.Invalidate;
        Exit;
      end;
    end;
  end;

  // 2. Poll active online search & progressive thumbnail worker
  if Assigned(FSearchThread) then
  begin
    FSearchThread.ReadSnapshot(ResReady, AllDone, SnapRes, SnapPaths, SnapDone);

    if ResReady and (not FResultsApplied) then
    begin
      FResultsApplied := True;
      ClearThumbCache;
      FResults := SnapRes;
      SetLength(FThumbs, Length(FResults));
      SetLength(FThumbTried, Length(FResults));
      SetLength(FThumbReadyPaths, Length(FResults));
      for I := 0 to High(FResults) do
      begin
        FThumbs[I] := nil;
        FThumbTried[I] := False;
        FThumbReadyPaths[I] := '';
      end;
      FSelPos := 0;
      FScrollRow := 0;

      if Length(FResults) = 0 then
      begin
        FStatusMsg := I18n.Fmt('coverBrowser.noResults', ['query', Trim(FQuery)]);
        if FFocusZone = 1 then
        begin
          FFocusZone := 0;
          FTopFocusIdx := FSourceIdx + 1;
        end;
      end
      else
      begin
        if AllDone then
          FStatusMsg := I18n.Fmt('coverBrowser.resultsCount', ['count', IntToStr(Length(FResults))])
        else
          FStatusMsg := I18n.Fmt('coverBrowser.loadingThumbs', ['count', IntToStr(Length(FResults))]);
        FFocusZone := 1;
      end;
      NeedPaint := True;
    end;

    // Pick up newly finished thumbnails downloaded on background thread
    if FResultsApplied and (Length(SnapPaths) = Length(FThumbReadyPaths)) then
    begin
      for I := 0 to High(SnapPaths) do
      begin
        if (I <= High(SnapDone)) and SnapDone[I] and (not FThumbTried[I]) then
        begin
          FThumbReadyPaths[I] := SnapPaths[I];
          NeedPaint := True;
        end;
      end;
    end;

    if AllDone then
    begin
      FSearchThread.WaitFor;
      FreeAndNil(FSearchThread);
      FIsSearching := False;
      if not FIsDownloading then FAsyncTimer.Enabled := False;
      if (not FIsDownloading) and (Length(FResults) > 0) then
        FStatusMsg := I18n.Fmt('coverBrowser.resultsCount', ['count', IntToStr(Length(FResults))]);
      NeedPaint := True;
    end
    else if not FResultsApplied then
      NeedPaint := True;
  end;

  if NeedPaint then
    FPaintBox.Invalidate;
end;

procedure TCoverBrowser10FootForm.EnsureSelRowVisible;
var
  SelRow: Integer;
begin
  if Length(FResults) = 0 then
  begin
    FSelPos := 0;
    FScrollRow := 0;
    Exit;
  end;
  if FSelPos < 0 then FSelPos := 0;
  if FSelPos > High(FResults) then FSelPos := High(FResults);
  SelRow := FSelPos div CB_COLS;
  if SelRow < FScrollRow then
    FScrollRow := SelRow
  else if SelRow >= FScrollRow + CB_VIS_ROWS then
    FScrollRow := SelRow - CB_VIS_ROWS + 1;
  if FScrollRow < 0 then FScrollRow := 0;
end;

// Non-blocking UI-thread bitmap decode: only loads already-downloaded local files!
function TCoverBrowser10FootForm.GetThumbForIdx(aIdx: Integer): TBitmap;
var
  SrcFile: string;
begin
  Result := nil;
  if (aIdx < 0) or (aIdx > High(FResults)) or (aIdx > High(FThumbs)) then Exit;
  if FThumbTried[aIdx] then Exit(FThumbs[aIdx]);

  if FResults[aIdx].LocalPath <> '' then
    SrcFile := FResults[aIdx].LocalPath
  else if aIdx <= High(FThumbReadyPaths) then
    SrcFile := FThumbReadyPaths[aIdx]
  else
    SrcFile := '';

  // Thumbnail still downloading in background worker -> return nil for now without blocking UI
  if (SrcFile = '') and FIsSearching then Exit(nil);

  FThumbTried[aIdx] := True;
  if SrcFile <> '' then
    FThumbs[aIdx] := LoadCoverToBitmap(SrcFile, CB_CARD_W, CB_CARD_H, 14, True);
  Result := FThumbs[aIdx];
end;

function TCoverBrowser10FootForm.GetSourceFilterKey: string;
begin
  case FSourceIdx of
    0: Result := 'logo';
    1: Result := 'banner';
    2: Result := 'icon';
    else Result := 'gallery';
  end;
end;

procedure TCoverBrowser10FootForm.RunOnlineSearch;
var
  QueryToUse: string;
  I: Integer;
begin
  CancelAllWorkers;
  ClearThumbCache;
  SetLength(FResults, 0);
  FSelPos := 0;
  FScrollRow := 0;
  FResultsApplied := False;

  if FSourceIdx = 3 then
  begin
    // Local Artistic Gallery is instant on disk
    FResults := DiscoverGalleryCovers(Trim(FQuery));
    if (Length(FResults) = 0) and (Trim(FQuery) <> '') then
      FResults := DiscoverGalleryCovers('');
    SetLength(FThumbs, Length(FResults));
    SetLength(FThumbTried, Length(FResults));
    SetLength(FThumbReadyPaths, Length(FResults));
    for I := 0 to High(FResults) do
    begin
      FThumbs[I] := nil;
      FThumbTried[I] := False;
      FThumbReadyPaths[I] := FResults[I].LocalPath;
    end;
    FResultsApplied := True;
    if Length(FResults) = 0 then
    begin
      FStatusMsg := I18n.Fmt('coverBrowser.noResults', ['query', Trim(FQuery)]);
      if FFocusZone = 1 then
      begin
        FFocusZone := 0;
        FTopFocusIdx := FSourceIdx + 1;
      end;
    end
    else
      FStatusMsg := I18n.Fmt('coverBrowser.resultsCount', ['count', IntToStr(Length(FResults))]);
    FPaintBox.Invalidate;
    Exit;
  end;

  QueryToUse := Trim(FQuery);
  if Length(QueryToUse) < 2 then
  begin
    FStatusMsg := I18n.T('coverBrowser.searchEmptyHint');
    FFocusZone := 0;
    FTopFocusIdx := 0;
    FPaintBox.Invalidate;
    Exit;
  end;

  // Launch non-blocking background search & progressive thumbnail worker
  FIsSearching := True;
  FLoadAnimStep := 0;
  FStatusMsg := I18n.T('coverBrowser.searchingCancelHint');
  FSearchThread := TCoverSearchThread.CreateSearch(QueryToUse, GetSourceFilterKey);
  FAsyncTimer.Enabled := True;
  FPaintBox.Invalidate;
end;

procedure TCoverBrowser10FootForm.OpenSearchKeyboard;
begin
  CancelDownloadWorker;
  FInput.PausePolling(True);
  try
    if ShowVirtualKeyboardDialog(Self, I18n.T('coverBrowser.searchPrompt'), FQuery) then
    begin
      FQuery := Trim(FQuery);
      RunOnlineSearch;
      if Length(FResults) > 0 then FFocusZone := 1;
    end;
  finally
    ActivateModalOverlayForm(Self);
    FInput.PausePolling(False);
    FPaintBox.Invalidate;
  end;
end;

procedure TCoverBrowser10FootForm.BrowseLocalCover;
var
  PickedFile: string;
begin
  CancelAllWorkers;
  FInput.PausePolling(True);
  try
    if ShowFilePicker10FootDialog(
         Self,
         I18n.T('settings.fbTitleCover'),
         GetDefaultPicturesDir,
         '.jpg;.jpeg;.png;.bmp;.webp',
         PickedFile
       ) then
    begin
      FResultCoverPath := CopyFileToUserAssets(PickedFile, 'covers');
      FResultTileSize := '';
      FClearRequested := False;
      ModalResult := mrOk;
      Exit;
    end;
  finally
    if ModalResult = mrNone then
    begin
      ActivateModalOverlayForm(Self);
      FInput.PausePolling(False);
      FPaintBox.Invalidate;
    end;
  end;
end;

procedure TCoverBrowser10FootForm.DownloadSelectedCover;
begin
  if FIsDownloading then Exit;
  if (FSelPos < 0) or (FSelPos > High(FResults)) then Exit;

  // Instant apply for bundled artistic gallery / local saved covers
  if FResults[FSelPos].LocalPath <> '' then
  begin
    CancelAllWorkers;
    FResultCoverPath := FResults[FSelPos].LocalPath;
    FResultTileSize := FResults[FSelPos].RecommendedSize;
    FClearRequested := False;
    ModalResult := mrOk;
    Exit;
  end;

  // Download full-resolution image asynchronously so UI & gamepad stay responsive
  FIsDownloading := True;
  FLoadAnimStep := 0;
  FStatusMsg := I18n.T('coverBrowser.downloadingCancelHint');
  FDownloadThread := TCoverDownloadThread.CreateDownload(
    FResults[FSelPos].ImageUrl,
    FResults[FSelPos].ThumbUrl,
    FItemHint,
    FResults[FSelPos].RecommendedSize
  );
  FAsyncTimer.Enabled := True;
  FPaintBox.Invalidate;
end;

procedure TCoverBrowser10FootForm.OnShowCover(Sender: TObject);
begin
  ActivateModalOverlayForm(Self);
  FInput.PausePolling(False);
  if not FAutoSearched then
  begin
    FAutoSearched := True;
    RunOnlineSearch;
  end;
end;

procedure TCoverBrowser10FootForm.HandleNav(Sender: TObject; aAction: TNavAction);
begin
  // While downloading a selected cover, Esc/B cancels the download cleanly without closing the dialog
  if FIsDownloading then
  begin
    if aAction = naBack then
    begin
      CancelDownloadWorker;
      FStatusMsg := I18n.T('coverBrowser.cancelled');
      FPaintBox.Invalidate;
    end;
    Exit;
  end;

  // Global shortcuts available from every focus zone
  case aAction of
    naPrevTab:
      begin
        FSourceIdx := (FSourceIdx + 3) mod 4;
        FTopFocusIdx := FSourceIdx + 1;
        RunOnlineSearch;
        Exit;
      end;
    naNextTab:
      begin
        FSourceIdx := (FSourceIdx + 1) mod 4;
        FTopFocusIdx := FSourceIdx + 1;
        RunOnlineSearch;
        Exit;
      end;
    naOptions:
      begin
        OpenSearchKeyboard;
        Exit;
      end;
    naDelete:
      begin
        CancelAllWorkers;
        FClearRequested := True;
        FResultCoverPath := '';
        ModalResult := mrOk;
        Exit;
      end;
    naBack:
      begin
        if FIsSearching and (not FResultsApplied) then
        begin
          CancelSearchWorker;
          FStatusMsg := I18n.T('coverBrowser.cancelled');
          FPaintBox.Invalidate;
        end
        else
        begin
          CancelAllWorkers;
          ModalResult := mrCancel;
        end;
        Exit;
      end;
  end;

  // Zone 0: Top Bar ([0: Search Box] [1: Logo] [2: Banner] [3: Icon] [4: Gallery])
  if FFocusZone = 0 then
  begin
    case aAction of
      naLeft:
        FTopFocusIdx := (FTopFocusIdx + 4) mod 5;
      naRight:
        FTopFocusIdx := (FTopFocusIdx + 1) mod 5;
      naDown:
        if Length(FResults) > 0 then
          FFocusZone := 1
        else
          FFocusZone := 2;
      naConfirm:
        begin
          if FTopFocusIdx = 0 then
            OpenSearchKeyboard
          else
          begin
            if FSourceIdx <> (FTopFocusIdx - 1) then
            begin
              FSourceIdx := FTopFocusIdx - 1;
              RunOnlineSearch;
              Exit;
            end
            else if Length(FResults) > 0 then
              FFocusZone := 1;
          end;
        end;
    end;
    FPaintBox.Invalidate;
    Exit;
  end;

  // Zone 2: Bottom Action Buttons ([0: Local] [1: Remove] [2: Cancel] [3: Apply])
  if FFocusZone = 2 then
  begin
    case aAction of
      naLeft:
        FBottomFocusIdx := (FBottomFocusIdx + 3) mod 4;
      naRight:
        FBottomFocusIdx := (FBottomFocusIdx + 1) mod 4;
      naUp:
        if Length(FResults) > 0 then
          FFocusZone := 1
        else
        begin
          FFocusZone := 0;
          FTopFocusIdx := FSourceIdx + 1;
        end;
      naConfirm:
        case FBottomFocusIdx of
          0: begin BrowseLocalCover; Exit; end;
          1: begin FClearRequested := True; FResultCoverPath := ''; ModalResult := mrOk; Exit; end;
          2: begin ModalResult := mrCancel; Exit; end;
          3: begin if Length(FResults) > 0 then DownloadSelectedCover; Exit; end;
        end;
    end;
    FPaintBox.Invalidate;
    Exit;
  end;

  // Zone 1: 3x2 Visual Preview Grid
  case aAction of
    naLeft:
      if Length(FResults) > 0 then
      begin
        if FSelPos > 0 then Dec(FSelPos)
        else FSelPos := High(FResults);
        EnsureSelRowVisible;
      end;
    naRight:
      if Length(FResults) > 0 then
      begin
        if FSelPos < High(FResults) then Inc(FSelPos)
        else FSelPos := 0;
        EnsureSelRowVisible;
      end;
    naUp:
      if (Length(FResults) > 0) and (FSelPos >= CB_COLS) then
      begin
        Dec(FSelPos, CB_COLS);
        EnsureSelRowVisible;
      end
      else
      begin
        // Move focus up into Image Type Tabs (accessible via D-Pad & Arrow keys)
        FFocusZone := 0;
        FTopFocusIdx := FSourceIdx + 1;
      end;
    naDown:
      if (Length(FResults) > 0) and (FSelPos + CB_COLS <= High(FResults)) then
      begin
        Inc(FSelPos, CB_COLS);
        EnsureSelRowVisible;
      end
      else
      begin
        FFocusZone := 2;
        FBottomFocusIdx := 3;
      end;
    naConfirm:
      begin
        if Length(FResults) > 0 then DownloadSelectedCover
        else OpenSearchKeyboard;
        Exit;
      end;
  end;
  FPaintBox.Invalidate;
end;

procedure TCoverBrowser10FootForm.OnKeyDownCover(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  FInput.HandleFormKeyDown(Key, Shift);
end;

procedure TCoverBrowser10FootForm.OnMouseWheelCover(Sender: TObject; Shift: TShiftState;
  WheelDelta: Integer; MousePos: TPoint; var Handled: Boolean);
var
  TotalRows: Integer;
begin
  if Length(FResults) = 0 then Exit;
  TotalRows := (Length(FResults) + CB_COLS - 1) div CB_COLS;
  if WheelDelta > 0 then
  begin
    if FScrollRow > 0 then Dec(FScrollRow);
  end
  else
  begin
    if FScrollRow + CB_VIS_ROWS < TotalRows then Inc(FScrollRow);
  end;
  FPaintBox.Invalidate;
  Handled := True;
end;

procedure TCoverBrowser10FootForm.OnMouseMoveCover(Sender: TObject; Shift: TShiftState; X, Y: Integer);
var
  NewZone, NewIdx, I, Col, VisRow, Idx, CardX, CardY: Integer;
  R: TRect;
begin
  NewZone := -1;
  NewIdx := -1;

  if PtInRect(Rect(36, 66, 650, 112), Point(X, Y)) then
  begin
    NewZone := 0;
    NewIdx := 0;
  end
  else
  begin
    for I := 0 to 3 do
    begin
      R := Rect(666 + I * 122, 66, 666 + I * 122 + 112, 112);
      if PtInRect(R, Point(X, Y)) then
      begin
        NewZone := 0;
        NewIdx := I + 1;
        Break;
      end;
    end;
  end;

  if (NewZone = -1) and (Y >= Height - 74) then
  begin
    if PtInRect(Rect(36, Height - 68, 256, Height - 18), Point(X, Y)) then begin NewZone := 2; NewIdx := 0; end
    else if PtInRect(Rect(272, Height - 68, 476, Height - 18), Point(X, Y)) then begin NewZone := 2; NewIdx := 1; end
    else if PtInRect(Rect(Width - 446, Height - 68, Width - 266, Height - 18), Point(X, Y)) then begin NewZone := 2; NewIdx := 2; end
    else if PtInRect(Rect(Width - 250, Height - 68, Width - 36, Height - 18), Point(X, Y)) then begin NewZone := 2; NewIdx := 3; end;
  end;

  if (NewZone = -1) and (Length(FResults) > 0) then
  begin
    for VisRow := 0 to CB_VIS_ROWS - 1 do
    begin
      for Col := 0 to CB_COLS - 1 do
      begin
        Idx := (FScrollRow + VisRow) * CB_COLS + Col;
        if (Idx < 0) or (Idx > High(FResults)) then Continue;
        CardX := CB_GRID_LEFT + Col * (CB_CARD_W + CB_GAP_X);
        CardY := CB_GRID_TOP + VisRow * (CB_CARD_H + CB_GAP_Y);
        if PtInRect(Rect(CardX, CardY, CardX + CB_CARD_W, CardY + CB_CARD_H), Point(X, Y)) then
        begin
          NewZone := 1;
          NewIdx := Idx;
          Break;
        end;
      end;
      if NewZone <> -1 then Break;
    end;
  end;

  if NewZone <> -1 then
    FPaintBox.Cursor := crHandPoint
  else
    FPaintBox.Cursor := crDefault;

  if (NewZone <> FHoverZone) or (NewIdx <> FHoverIdx) then
  begin
    FHoverZone := NewZone;
    FHoverIdx := NewIdx;
    FPaintBox.Invalidate;
  end;
end;

procedure TCoverBrowser10FootForm.OnMouseCover(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
var
  I, Col, VisRow, Idx, CardX, CardY: Integer;
  R: TRect;
begin
  if FIsDownloading then
  begin
    if PtInRect(Rect(Width - 446, Height - 68, Width - 266, Height - 18), Point(X, Y)) then
    begin
      CancelDownloadWorker;
      FStatusMsg := I18n.T('coverBrowser.cancelled');
      FPaintBox.Invalidate;
    end;
    Exit;
  end;

  // Search bar click
  if PtInRect(Rect(36, 66, 650, 112), Point(X, Y)) then
  begin
    FFocusZone := 0;
    FTopFocusIdx := 0;
    OpenSearchKeyboard;
    Exit;
  end;

  // Image type tabs: Logo | Banner | Icon | Gallery
  for I := 0 to 3 do
  begin
    R := Rect(666 + I * 122, 66, 666 + I * 122 + 112, 112);
    if PtInRect(R, Point(X, Y)) then
    begin
      FSourceIdx := I;
      FFocusZone := 0;
      FTopFocusIdx := I + 1;
      RunOnlineSearch;
      if Length(FResults) > 0 then FFocusZone := 1;
      FPaintBox.Invalidate;
      Exit;
    end;
  end;

  // Bottom bar buttons
  if Y >= Height - 74 then
  begin
    if PtInRect(Rect(36, Height - 68, 256, Height - 18), Point(X, Y)) then
    begin FFocusZone := 2; FBottomFocusIdx := 0; BrowseLocalCover; Exit; end;
    if PtInRect(Rect(272, Height - 68, 476, Height - 18), Point(X, Y)) then
    begin FFocusZone := 2; FBottomFocusIdx := 1; FClearRequested := True; FResultCoverPath := ''; ModalResult := mrOk; Exit; end;
    if PtInRect(Rect(Width - 446, Height - 68, Width - 266, Height - 18), Point(X, Y)) then
    begin FFocusZone := 2; FBottomFocusIdx := 2; ModalResult := mrCancel; Exit; end;
    if PtInRect(Rect(Width - 250, Height - 68, Width - 36, Height - 18), Point(X, Y)) then
    begin FFocusZone := 2; FBottomFocusIdx := 3; DownloadSelectedCover; Exit; end;
  end;

  // 3x2 Visual Preview Grid hit-test
  if Length(FResults) > 0 then
  begin
    for VisRow := 0 to CB_VIS_ROWS - 1 do
      for Col := 0 to CB_COLS - 1 do
      begin
        Idx := (FScrollRow + VisRow) * CB_COLS + Col;
        if (Idx < 0) or (Idx > High(FResults)) then Continue;
        CardX := CB_GRID_LEFT + Col * (CB_CARD_W + CB_GAP_X);
        CardY := CB_GRID_TOP + VisRow * (CB_CARD_H + CB_GAP_Y);
        R := Rect(CardX, CardY, CardX + CB_CARD_W, CardY + CB_CARD_H);
        if PtInRect(R, Point(X, Y)) then
        begin
          FFocusZone := 1;
          if FSelPos = Idx then
            DownloadSelectedCover
          else
          begin
            FSelPos := Idx;
            FPaintBox.Invalidate;
          end;
          Exit;
        end;
      end;
  end;
end;

procedure TCoverBrowser10FootForm.OnPaintCover(Sender: TObject);
var
  C: TCanvas;
  FocusCol: TColor;
  SrcLabels: array[0..3] of string;
  I, Col, VisRow, Idx, CardX, CardY, TotalRows: Integer;
  R: TRect;
  Thumb: TBitmap;
  QueryDisp, SuffixBadge, HintStr, BtnLbl, TitleStr, SubText, PageStr: string;
  IsFocusedTab, IsHoverTab, IsFocusedBtn: Boolean;
begin
  C := FPaintBox.Canvas;
  FocusCol := RGBToColor(56, 189, 248);

  SrcLabels[0] := I18n.T('coverBrowser.sourceLogo');
  SrcLabels[1] := I18n.T('coverBrowser.sourceBanner');
  SrcLabels[2] := I18n.T('coverBrowser.sourceIcon');
  SrcLabels[3] := I18n.T('coverBrowser.sourceGallery');

  C.Brush.Style := bsSolid;
  C.Brush.Color := $121216;
  C.FillRect(0, 0, Width, Height);
  C.Pen.Color := $3F3F46;
  C.Pen.Width := 2;
  C.Brush.Style := bsClear;
  C.RoundRect(1, 1, Width - 1, Height - 1, 20, 20);

  // Header
  C.Font.Name := 'Outfit';
  C.Font.Size := 21;
  C.Font.Style := [fsBold];
  C.Font.Color := clWhite;
  C.TextOut(36, 16, I18n.T('coverBrowser.title'));

  C.Font.Size := 11;
  C.Font.Style := [];
  C.Font.Color := $A1A1AA;
  HintStr := I18n.T('coverBrowser.headerHint');
  C.TextOut(Width - 36 - C.TextWidth(HintStr), 24, HintStr);

  // Search box (focusable via D-Pad/Arrows as TopFocusIdx = 0)
  C.Brush.Style := bsSolid;
  C.Brush.Color := $1B1B22;
  if (FFocusZone = 0) and (FTopFocusIdx = 0) then
  begin
    C.Pen.Color := clWhite;
    C.Pen.Width := 3;
  end
  else if (FHoverZone = 0) and (FHoverIdx = 0) then
  begin
    C.Pen.Color := FocusCol;
    C.Pen.Width := 2;
  end
  else
  begin
    C.Pen.Color := $3F3F46;
    C.Pen.Width := 2;
  end;
  C.RoundRect(36, 66, 650, 112, 12, 12);
  C.Pen.Width := 2;
  C.Brush.Style := bsClear;
  C.Font.Size := 14;
  C.Font.Style := [fsBold];
  if FQuery = '' then
  begin
    C.Font.Color := $71717A;
    QueryDisp := I18n.T('coverBrowser.searchPrompt');
  end
  else
  begin
    C.Font.Color := clWhite;
    QueryDisp := FQuery;
  end;
  C.TextOut(52, 78, QueryDisp);

  // Show active search suffix ("+ logo" / "+ banner" / "+ icon") and [M] hint inside search box
  if FSourceIdx = 0 then SuffixBadge := '+ logo   [M]'
  else if FSourceIdx = 1 then SuffixBadge := '+ banner   [M]'
  else if FSourceIdx = 2 then SuffixBadge := '+ icon   [M]'
  else SuffixBadge := '[M]';
  C.Font.Size := 12;
  C.Font.Style := [fsBold];
  C.Font.Color := FocusCol;
  C.TextOut(650 - 16 - C.TextWidth(SuffixBadge), 81, SuffixBadge);

  // 4 Image Type Tabs: Logo | Banner | Icon | Gallery (accessible via Gamepad D-Pad/LB/RB, Arrows/Q/E, and Mouse)
  for I := 0 to 3 do
  begin
    R := Rect(666 + I * 122, 66, 666 + I * 122 + 112, 112);
    IsFocusedTab := (FFocusZone = 0) and (FTopFocusIdx = I + 1);
    IsHoverTab := (FHoverZone = 0) and (FHoverIdx = I + 1);
    C.Brush.Style := bsSolid;
    if I = FSourceIdx then
    begin
      C.Brush.Color := FocusCol;
      C.Font.Color := clBlack;
    end
    else if IsFocusedTab or IsHoverTab then
    begin
      C.Brush.Color := $272732;
      C.Font.Color := clWhite;
    end
    else
    begin
      C.Brush.Color := $1E1E26;
      C.Font.Color := $D4D4D8;
    end;

    if IsFocusedTab then
    begin
      C.Pen.Color := clWhite;
      C.Pen.Width := 4;
    end
    else if I = FSourceIdx then
    begin
      C.Pen.Color := FocusCol;
      C.Pen.Width := 2;
    end
    else if IsHoverTab then
    begin
      C.Pen.Color := FocusCol;
      C.Pen.Width := 2;
    end
    else
    begin
      C.Pen.Color := $3F3F46;
      C.Pen.Width := 2;
    end;
    C.RoundRect(R, 12, 12);
    C.Pen.Width := 2;

    C.Brush.Style := bsClear;
    C.Font.Size := 12;
    C.Font.Style := [fsBold];
    C.TextOut(R.Left + (112 - C.TextWidth(SrcLabels[I])) div 2, R.Top + 13, SrcLabels[I]);
  end;

  // Status + page strip
  C.Brush.Style := bsClear;
  C.Font.Size := 12;
  C.Font.Style := [];
  C.Font.Color := $A1A1AA;
  C.TextOut(40, 124, FStatusMsg);

  TotalRows := (Length(FResults) + CB_COLS - 1) div CB_COLS;
  if TotalRows > CB_VIS_ROWS then
  begin
    PageStr := IntToStr(FScrollRow + 1) + ' / ' + IntToStr(TotalRows - CB_VIS_ROWS + 1);
    if FScrollRow > 0 then PageStr := '^  ' + PageStr;
    if FScrollRow + CB_VIS_ROWS < TotalRows then PageStr := PageStr + '  v';
    C.Font.Color := FocusCol;
    C.Font.Style := [fsBold];
    C.TextOut(Width - 40 - C.TextWidth(PageStr), 124, PageStr);
  end;

  // 3x2 Visual Cover Thumbnail Grid
  if Length(FResults) > 0 then
  begin
    for VisRow := 0 to CB_VIS_ROWS - 1 do
      for Col := 0 to CB_COLS - 1 do
      begin
        Idx := (FScrollRow + VisRow) * CB_COLS + Col;
        if (Idx < 0) or (Idx > High(FResults)) then Continue;

        CardX := CB_GRID_LEFT + Col * (CB_CARD_W + CB_GAP_X);
        CardY := CB_GRID_TOP + VisRow * (CB_CARD_H + CB_GAP_Y);
        R := Rect(CardX, CardY, CardX + CB_CARD_W, CardY + CB_CARD_H);

        // Card background
        C.Brush.Style := bsSolid;
        C.Brush.Color := $1B1B22;
        C.Pen.Style := psClear;
        C.RoundRect(R, 14, 14);
        C.Pen.Style := psSolid;

        // Render actual visual cover preview thumbnail (or subtle loading pulse while fetching)
        Thumb := GetThumbForIdx(Idx);
        if Assigned(Thumb) then
          C.Draw(R.Left, R.Top, Thumb)
        else if FIsSearching then
        begin
          C.Brush.Style := bsClear;
          C.Font.Size := 12;
          C.Font.Style := [fsBold];
          C.Font.Color := FocusCol;
          SubText := Copy('....', 1, FLoadAnimStep + 1);
          C.TextOut(R.Left + (CB_CARD_W - C.TextWidth(SubText)) div 2, R.Top + (CB_CARD_H div 2) - 24, SubText);
        end;

        // Bottom title & source text over scrim
        C.Brush.Style := bsClear;
        C.Font.Size := 14;
        C.Font.Style := [fsBold];
        TitleStr := FResults[Idx].Title;
        while (Length(TitleStr) > 3) and (C.TextWidth(TitleStr) > CB_CARD_W - 28) do
        begin
          Delete(TitleStr, Length(TitleStr), 1);
          if C.TextWidth(TitleStr + '...') <= CB_CARD_W - 28 then
          begin
            TitleStr := TitleStr + '...';
            Break;
          end;
        end;
        C.Font.Color := clBlack;
        C.TextOut(R.Left + 15, R.Bottom - 47, TitleStr);
        C.Font.Color := clWhite;
        C.TextOut(R.Left + 14, R.Bottom - 48, TitleStr);

        SubText := FResults[Idx].Source;
        if FResults[Idx].AspectLabel <> '' then
          SubText := SubText + '  ·  ' + FResults[Idx].AspectLabel;
        C.Font.Size := 11;
        C.Font.Style := [];
        C.Font.Color := clBlack;
        C.TextOut(R.Left + 15, R.Bottom - 23, SubText);
        C.Font.Color := $D4D4D8;
        C.TextOut(R.Left + 14, R.Bottom - 24, SubText);

        // Focus ring or hover/resting border
        C.Brush.Style := bsClear;
        if (FFocusZone = 1) and (Idx = FSelPos) then
        begin
          C.Pen.Color := FocusCol;
          C.Pen.Width := 4;
        end
        else if (FHoverZone = 1) and (FHoverIdx = Idx) then
        begin
          C.Pen.Color := $D4D4D8;
          C.Pen.Width := 3;
        end
        else if Idx = FSelPos then
        begin
          C.Pen.Color := FocusCol;
          C.Pen.Width := 2;
        end
        else
        begin
          C.Pen.Color := $3F3F46;
          C.Pen.Width := 2;
        end;
        C.RoundRect(R, 14, 14);
        C.Pen.Width := 2;
      end;
  end
  else if FIsSearching then
  begin
    // Animated loading indicator while background search worker queries online sources
    C.Brush.Style := bsClear;
    C.Font.Size := 16;
    C.Font.Style := [fsBold];
    C.Font.Color := FocusCol;
    SubText := FStatusMsg;
    C.TextOut((Width - C.TextWidth(SubText)) div 2, CB_GRID_TOP + 180, SubText);
    for I := 0 to 3 do
    begin
      R := Rect((Width div 2) - 52 + I * 30, CB_GRID_TOP + 224, (Width div 2) - 38 + I * 30, CB_GRID_TOP + 238);
      C.Brush.Style := bsSolid;
      if I = FLoadAnimStep then C.Brush.Color := FocusCol else C.Brush.Color := $3F3F46;
      C.Pen.Style := psClear;
      C.Ellipse(R);
      C.Pen.Style := psSolid;
    end;
  end;

  // Animated download modal strip when downloading a full-resolution cover
  if FIsDownloading then
  begin
    R := Rect(Width div 2 - 280, CB_GRID_TOP + 150, Width div 2 + 280, CB_GRID_TOP + 270);
    C.Brush.Style := bsSolid;
    C.Brush.Color := $18181F;
    C.Pen.Color := FocusCol;
    C.Pen.Width := 2;
    C.RoundRect(R, 16, 16);
    C.Brush.Style := bsClear;
    C.Font.Size := 15;
    C.Font.Style := [fsBold];
    C.Font.Color := clWhite;
    SubText := FStatusMsg;
    C.TextOut(R.Left + ((R.Right - R.Left) - C.TextWidth(SubText)) div 2, R.Top + 30, SubText);
    for I := 0 to 3 do
    begin
      C.Brush.Style := bsSolid;
      if I = FLoadAnimStep then C.Brush.Color := FocusCol else C.Brush.Color := $3F3F46;
      C.Pen.Style := psClear;
      C.Ellipse(Rect((Width div 2) - 52 + I * 30, R.Top + 78, (Width div 2) - 38 + I * 30, R.Top + 92));
      C.Pen.Style := psSolid;
    end;
  end;

  // Bottom bar buttons: [Local Image...] [Remove Cover] ... [Cancel] [Apply Cover]
  C.Font.Size := 14;
  C.Font.Style := [fsBold];

  // Button 0: Local Image
  IsFocusedBtn := ((FFocusZone = 2) and (FBottomFocusIdx = 0)) or ((FHoverZone = 2) and (FHoverIdx = 0));
  C.Brush.Style := bsSolid;
  C.Brush.Color := $232834;
  if IsFocusedBtn then begin C.Pen.Color := clWhite; C.Pen.Width := 3; end
  else begin C.Pen.Color := FocusCol; C.Pen.Width := 2; end;
  C.RoundRect(36, Height - 68, 256, Height - 18, 12, 12);
  C.Brush.Style := bsClear;
  C.Font.Color := clWhite;
  BtnLbl := I18n.T('coverBrowser.btnLocalFile');
  C.TextOut(36 + (220 - C.TextWidth(BtnLbl)) div 2, Height - 53, BtnLbl);

  // Button 1: Remove Cover
  IsFocusedBtn := ((FFocusZone = 2) and (FBottomFocusIdx = 1)) or ((FHoverZone = 2) and (FHoverIdx = 1));
  C.Brush.Style := bsSolid;
  C.Brush.Color := RGBToColor(127, 29, 29);
  if IsFocusedBtn then begin C.Pen.Color := clWhite; C.Pen.Width := 3; end
  else begin C.Pen.Color := RGBToColor(225, 29, 72); C.Pen.Width := 2; end;
  C.RoundRect(272, Height - 68, 476, Height - 18, 12, 12);
  C.Brush.Style := bsClear;
  C.Font.Color := clWhite;
  BtnLbl := I18n.T('coverBrowser.btnClearCover');
  C.TextOut(272 + (204 - C.TextWidth(BtnLbl)) div 2, Height - 53, BtnLbl);

  // Button 2: Cancel
  IsFocusedBtn := ((FFocusZone = 2) and (FBottomFocusIdx = 2)) or ((FHoverZone = 2) and (FHoverIdx = 2));
  C.Brush.Style := bsSolid;
  C.Brush.Color := $27272A;
  if IsFocusedBtn then begin C.Pen.Color := clWhite; C.Pen.Width := 3; end
  else begin C.Pen.Color := $52525B; C.Pen.Width := 2; end;
  C.RoundRect(Width - 446, Height - 68, Width - 266, Height - 18, 12, 12);
  C.Brush.Style := bsClear;
  C.Font.Color := clWhite;
  BtnLbl := I18n.T('coverBrowser.btnCancel');
  C.TextOut(Width - 446 + (180 - C.TextWidth(BtnLbl)) div 2, Height - 53, BtnLbl);

  // Button 3: Apply Cover
  IsFocusedBtn := ((FFocusZone = 2) and (FBottomFocusIdx = 3)) or ((FHoverZone = 2) and (FHoverIdx = 3));
  C.Brush.Style := bsSolid;
  if Length(FResults) > 0 then
  begin
    C.Brush.Color := clWhite;
    C.Font.Color := clBlack;
  end
  else
  begin
    C.Brush.Color := $27272A;
    C.Font.Color := $71717A;
  end;
  if IsFocusedBtn then begin C.Pen.Color := FocusCol; C.Pen.Width := 4; end
  else if Length(FResults) > 0 then begin C.Pen.Color := clWhite; C.Pen.Width := 2; end
  else begin C.Pen.Color := $3F3F46; C.Pen.Width := 2; end;
  C.RoundRect(Width - 250, Height - 68, Width - 36, Height - 18, 12, 12);
  C.Pen.Width := 2;
  C.Brush.Style := bsClear;
  BtnLbl := I18n.T('coverBrowser.btnDownload');
  C.TextOut(Width - 250 + (214 - C.TextWidth(BtnLbl)) div 2, Height - 53, BtnLbl);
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
  FPwaURL := 'https://';
  FTileSize := '1x1';
  FCoverPath := '';
  FDeleteReq := False;
  FStatusMsg := '';

  FDiscovered := DiscoverInstalledApps;
  FBrowsers := DiscoverInstalledBrowsers;
  for I := 0 to High(FBrowsers) do
    if FBrowsers[I].IsDefault then FBrowserIdx := I;

  ConfigureModalOverlayForm(Self, AOwner);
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
  BringToFront;
  {$IFDEF WINDOWS}
  if HandleAllocated then WinSetForegroundWindow(Handle);
  {$ENDIF}
  if CanFocus then SetFocus;
  FInput.PausePolling(False);
end;

function TItemEditor10FootForm.GetLastFieldRow: Integer;
begin
  case FTabIndex of
    0: Result := 7;
    1: Result := 8;
    else Result := 3;
  end;
end;

procedure TItemEditor10FootForm.CycleEditorTileSize(Delta: Integer);
begin
  FTileSize := CycleTileSize(FTileSize, Delta);
  FPaintBox.Invalidate;
end;

procedure TItemEditor10FootForm.OpenCoverBrowserPicker;
var
  CoverForm: TCoverBrowser10FootForm;
  InitQuery: string;
begin
  case FTabIndex of
    0: InitQuery := FAppTitle;
    1: InitQuery := FUrlTitle;
    else InitQuery := FSubTitle;
  end;

  FInput.PausePolling(True);
  CoverForm := TCoverBrowser10FootForm.CreateCoverBrowser(Self, InitQuery, InitQuery);
  try
    if ShowModalOverOwner(Self, CoverForm) = mrOk then
    begin
      if CoverForm.ClearRequested then
        FCoverPath := ''
      else if CoverForm.ResultCoverPath <> '' then
      begin
        FCoverPath := CoverForm.ResultCoverPath;
        if (CoverForm.ResultTileSize <> '') and (NormalizeTileSize(FTileSize) = '1x1') then
          FTileSize := NormalizeTileSize(CoverForm.ResultTileSize);
      end;
    end;
  finally
    CoverForm.Free;
    BringToFront;
    {$IFDEF WINDOWS}
    if HandleAllocated then WinSetForegroundWindow(Handle);
    {$ENDIF}
    if CanFocus then SetFocus;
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
    BringToFront;
    {$IFDEF WINDOWS}
    if HandleAllocated then WinSetForegroundWindow(Handle);
    {$ENDIF}
    if CanFocus then SetFocus;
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
    BringToFront;
    {$IFDEF WINDOWS}
    if HandleAllocated then WinSetForegroundWindow(Handle);
    {$ENDIF}
    if CanFocus then SetFocus;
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
    case FBottomBtnIdx of
      0: ModalResult := mrOk;
      1: ModalResult := mrCancel;
      2: if not FIsNew then begin FDeleteReq := True; ModalResult := mrOk; end;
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
      5: FUrlPolicyIdx := (FUrlPolicyIdx + 1) mod 2;
      6: CycleEditorTileSize(1);
      7: OpenCoverBrowserPicker;
      8: BrowseLocalIcon(FUrlIcon);
    end;
  end
  else
  begin
    case FFocusRow of
      0: RunVirtualKeyboard(I18n.T('editor.promptSubmenuName'), FSubTitle);
      1: CycleEditorTileSize(1);
      2: OpenCoverBrowserPicker;
      3: FFolderIconIdx := (FFolderIconIdx + 1) mod Length(FolderCategoryDefs);
    end;
  end;
  FPaintBox.Invalidate;
end;

procedure TItemEditor10FootForm.HandleNav(Sender: TObject; aAction: TNavAction);
var
  LastRow, MaxBottomBtn: Integer;
begin
  LastRow := GetLastFieldRow;
  if FIsNew then MaxBottomBtn := 1 else MaxBottomBtn := 2;

  case aAction of
    naPrevTab:
      begin
        FTabIndex := (FTabIndex + 2) mod 3;
        FFocusRow := 0;
      end;
    naNextTab:
      begin
        FTabIndex := (FTabIndex + 1) mod 3;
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
          FTabIndex := (FTabIndex + 2) mod 3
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
          FUrlPolicyIdx := (FUrlPolicyIdx + 1) mod 2
        else if (FTabIndex = 1) and (FFocusRow = 6) then
          CycleEditorTileSize(-1)
        else if (FTabIndex = 2) and (FFocusRow = 1) then
          CycleEditorTileSize(-1)
        else if (FTabIndex = 2) and (FFocusRow = 3) and (FFolderIconIdx > 0) then
          Dec(FFolderIconIdx);
      end;
    naRight:
      begin
        if FFocusRow = -1 then
          FTabIndex := (FTabIndex + 1) mod 3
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
          FUrlPolicyIdx := (FUrlPolicyIdx + 1) mod 2
        else if (FTabIndex = 1) and (FFocusRow = 6) then
          CycleEditorTileSize(1)
        else if (FTabIndex = 2) and (FFocusRow = 1) then
          CycleEditorTileSize(1)
        else if (FTabIndex = 2) and (FFocusRow = 3) and (FFolderIconIdx < High(FolderCategoryDefs)) then
          Inc(FFolderIconIdx);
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
  FIELD_TOP = 136;
  FIELD_STEP = 57;
  FIELD_H = 52;
var
  I, Col, Row, HitRow: Integer;
  R: TRect;
begin
  if (Y >= 72) and (Y <= 120) then
  begin
    for I := 0 to 2 do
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
    if (not FIsNew) and PtInRect(Rect(36, Height - 68, 230, Height - 18), Point(X, Y)) then
    begin FDeleteReq := True; ModalResult := mrOk; Exit; end;
  end;

  if (FTabIndex = 0) or (FTabIndex = 1) then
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
  FIELD_TOP = 136;
  FIELD_STEP = 57;
  FIELD_H = 52;
var
  C: TCanvas;
  FocusCol: TColor;
  I, Col, Row: Integer;
  R: TRect;
  TabLabels: array[0..2] of string;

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
    C.Font.Size := 11;
    C.Font.Style := [fsBold];
    C.Font.Color := $A1A1AA;
    C.TextOut(54, aTopY + 5, aLbl);
    C.Font.Size := 13;
    C.Font.Color := clWhite;
    C.TextOut(54, aTopY + 24, aVal);
    C.Font.Size := 12;
    C.Font.Style := [];
    C.Font.Color := FocusCol;
    C.TextOut(Width - 54 - C.TextWidth(aActionHint), aTopY + 17, aActionHint);
  end;

var
  BName, ProfileText, PolicyText, AppSummary, NavHintStr, FolderLbl, BtnLbl, CoverDisp: string;
begin
  C := FPaintBox.Canvas;
  FocusCol := RGBToColor(56, 189, 248);

  TabLabels[0] := I18n.T('editor.tabApp');
  TabLabels[1] := I18n.T('editor.tabPwa');
  TabLabels[2] := I18n.T('editor.tabSubmenu');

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

  // 3 Tab Headers
  for I := 0 to 2 do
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
    if FUrlPolicyIdx = 1 then PolicyText := I18n.T('editor.pwaPolicySuspend')
    else PolicyText := I18n.T('editor.pwaPolicyDefault');
    DrawFieldRow(5, FIELD_TOP + 5 * FIELD_STEP, I18n.T('editor.fieldPwaPolicy'), PolicyText, I18n.T('editor.actionSwitchMode'));
    DrawFieldRow(6, FIELD_TOP + 6 * FIELD_STEP, I18n.T('editor.fieldTileSize'), NormalizeTileSize(FTileSize), I18n.T('editor.actionCycleSize'));
    DrawFieldRow(7, FIELD_TOP + 7 * FIELD_STEP, I18n.T('editor.fieldCover'), CoverDisp, I18n.T('editor.actionBrowseCover'));
    DrawFieldRow(8, FIELD_TOP + 8 * FIELD_STEP, I18n.T('editor.fieldCustomIcon'), FUrlIcon, I18n.T('editor.actionBrowseFile'));
  end
  else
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
  end;

  // Bottom buttons (FFocusRow = 99, FBottomBtnIdx = 0 Save | 1 Cancel | 2 Delete)
  if not FIsNew then
  begin
    C.Brush.Style := bsSolid;
    if (FFocusRow = 99) and (FBottomBtnIdx = 2) then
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
  SETTINGS_ROW_COUNT = 12;
  SETTINGS_VIS_ROWS = 5;
  SETTINGS_MAX_VIS_TABS = 4;

constructor TSettings10FootForm.Create10Foot(AOwner: TComponent; aConfig: TLauncherConfig);
begin
  inherited CreateNew(AOwner);
  FConfig := aConfig;
  FChanged := False;
  FStartOnBoot := IsAutostartEnabled;
  FConfig.Settings.StartOnBoot := FStartOnBoot;
  FFocusIdx := 0;
  FSettingsScroll := 0;
  FSelectedTabRow := 0;
  FCatBtnIdx := 0;
  FBackupSelIdx := 0;

  FBrowsers := DiscoverInstalledBrowsers;
  SyncBrowserIndex;
  RefreshBackupsList;

  ConfigureModalOverlayForm(Self, AOwner);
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

procedure TSettings10FootForm.OnShowSettings(Sender: TObject);
begin
  BringToFront;
  {$IFDEF WINDOWS}
  if HandleAllocated then WinSetForegroundWindow(Handle);
  {$ENDIF}
  if CanFocus then SetFocus;
  FInput.PausePolling(False);
end;

procedure TSettings10FootForm.EnsureSettingsRowVisible;
begin
  if (FFocusIdx >= 0) and (FFocusIdx < SETTINGS_ROW_COUNT) then
  begin
    if FFocusIdx < FSettingsScroll then
      FSettingsScroll := FFocusIdx
    else if FFocusIdx >= FSettingsScroll + SETTINGS_VIS_ROWS then
      FSettingsScroll := FFocusIdx - SETTINGS_VIS_ROWS + 1;
  end;
  if FSettingsScroll < 0 then FSettingsScroll := 0;
  if FSettingsScroll > SETTINGS_ROW_COUNT - SETTINGS_VIS_ROWS then
    FSettingsScroll := SETTINGS_ROW_COUNT - SETTINGS_VIS_ROWS;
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

procedure TSettings10FootForm.TogglePreventScreenSleep;
begin
  FConfig.Settings.PreventScreenSleep := not FConfig.Settings.PreventScreenSleep;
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
begin
  case FFocusIdx of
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
    4: CycleDefaultBrowser(1);
    5: CycleTargetMonitor(1);
    6: ToggleHeaderStatus;
    7: ToggleAutostart;
    8: TogglePreventScreenSleep;
    9: ToggleUiSounds;
    10: RunFullBackup;
    11: RunQuickRestore;
    12: FFocusIdx := 13;
    13:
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
              BringToFront;
              {$IFDEF WINDOWS}
              if HandleAllocated then WinSetForegroundWindow(Handle);
              {$ENDIF}
              if CanFocus then SetFocus;
              FInput.PausePolling(False);
            end;
          end;
        1:
          if (FSelectedTabRow > 0) and (FSelectedTabRow <= High(FConfig.Tabs)) then
          begin
            FConfig.MoveTab(FSelectedTabRow, FSelectedTabRow - 1);
            Dec(FSelectedTabRow);
            FChanged := True;
          end;
        2:
          if (FSelectedTabRow >= 0) and (FSelectedTabRow < High(FConfig.Tabs)) then
          begin
            FConfig.MoveTab(FSelectedTabRow, FSelectedTabRow + 1);
            Inc(FSelectedTabRow);
            FChanged := True;
          end;
        3:
          if (Length(FConfig.Tabs) > 1) and (FSelectedTabRow >= 0) and (FSelectedTabRow <= High(FConfig.Tabs)) then
          begin
            FConfig.RemoveTab(FSelectedTabRow);
            if FSelectedTabRow > High(FConfig.Tabs) then FSelectedTabRow := High(FConfig.Tabs);
            FChanged := True;
          end;
      end;
    14:
      ModalResult := mrOk;
  end;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.HandleNav(Sender: TObject; aAction: TNavAction);
begin
  case aAction of
    naUp:
      begin
        if FFocusIdx > 0 then Dec(FFocusIdx);
        EnsureSettingsRowVisible;
      end;
    naDown:
      begin
        if FFocusIdx < 14 then Inc(FFocusIdx);
        EnsureSettingsRowVisible;
      end;
    naLeft:
      case FFocusIdx of
        1: CycleLanguage(-1);
        2: CycleAccentColor(-1);
        3: CycleTileScale(-1);
        4: CycleDefaultBrowser(-1);
        5: CycleTargetMonitor(-1);
        6: ToggleHeaderStatus;
        7: ToggleAutostart;
        8: TogglePreventScreenSleep;
        9: ToggleUiSounds;
        11: CycleRestoreChoice(-1);
        12: if FSelectedTabRow > 0 then Dec(FSelectedTabRow);
        13: if FCatBtnIdx > 0 then Dec(FCatBtnIdx);
      end;
    naRight:
      case FFocusIdx of
        1: CycleLanguage(1);
        2: CycleAccentColor(1);
        3: CycleTileScale(1);
        4: CycleDefaultBrowser(1);
        5: CycleTargetMonitor(1);
        6: ToggleHeaderStatus;
        7: ToggleAutostart;
        8: TogglePreventScreenSleep;
        9: ToggleUiSounds;
        11: CycleRestoreChoice(1);
        12: if FSelectedTabRow < High(FConfig.Tabs) then Inc(FSelectedTabRow);
        13: if FCatBtnIdx < 3 then Inc(FCatBtnIdx);
      end;
    naConfirm: ActivateChoice;
    naBack: ModalResult := mrOk;
  end;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.OnKeyDownSettings(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  FInput.HandleFormKeyDown(Key, Shift);
end;

procedure TSettings10FootForm.OnMouseWheelSettings(Sender: TObject; Shift: TShiftState;
  WheelDelta: Integer; MousePos: TPoint; var Handled: Boolean);
begin
  if (MousePos.Y >= 64) and (MousePos.Y <= 350) then
  begin
    if WheelDelta < 0 then
    begin
      if FSettingsScroll < SETTINGS_ROW_COUNT - SETTINGS_VIS_ROWS then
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

procedure TSettings10FootForm.OnMouseSettings(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
var
  I, StartIdx, SlotIdx, BtnW, BtnIdx: Integer;
begin
  // Scrollable settings rows (Y = 64..350, 5 slots * 58px)
  if (Y >= 64) and (Y <= 350) and (X >= 36) and (X <= Width - 36) then
  begin
    SlotIdx := (Y - 64) div 58;
    if (SlotIdx >= 0) and (SlotIdx < SETTINGS_VIS_ROWS) then
    begin
      I := FSettingsScroll + SlotIdx;
      if (I >= 0) and (I < SETTINGS_ROW_COUNT) then
      begin
        FFocusIdx := I;
        ActivateChoice;
        Exit;
      end;
    end;
  end;

  // Categories list (Y = 388..548, 4 slots * 40px)
  if (Y >= 388) and (Y <= 548) and (X >= 36) and (X <= Width - 36) then
  begin
    StartIdx := 0;
    if FSelectedTabRow >= SETTINGS_MAX_VIS_TABS then
      StartIdx := FSelectedTabRow - SETTINGS_MAX_VIS_TABS + 1;
    SlotIdx := (Y - 388) div 40;
    I := StartIdx + SlotIdx;
    if (I >= 0) and (I <= High(FConfig.Tabs)) then
    begin
      FSelectedTabRow := I;
      FFocusIdx := 12;
    end;
    FPaintBox.Invalidate;
    Exit;
  end;

  // Category action buttons bar (Y = 558..606, 4 buttons)
  if (Y >= 558) and (Y <= 606) and (X >= 36) and (X <= Width - 36) then
  begin
    BtnW := (Width - 72 - 36) div 4;
    BtnIdx := (X - 36) div (BtnW + 12);
    if BtnIdx < 0 then BtnIdx := 0;
    if BtnIdx > 3 then BtnIdx := 3;
    FFocusIdx := 13;
    FCatBtnIdx := BtnIdx;
    ActivateChoice;
    Exit;
  end;

  // Apply & Close button
  if Y >= Height - 74 then
  begin
    FFocusIdx := 14;
    ActivateChoice;
  end;
  FPaintBox.Invalidate;
end;

procedure TSettings10FootForm.OnPaintSettings(Sender: TObject);
var
  C: TCanvas;
  FocusCol, StateCol, SwatchCol: TColor;
  I, RowIdx, StartIdx, EndIdx, SlotIdx, Cnt, BtnW, BX, MonIdx: Integer;
  R, SwR: TRect;
  LabelTxt, ValTxt, HintTxt, CountStr, BtnLbl, ScaleCode: string;
  CatBtnLabels: array[0..3] of string;
  AccentNameIdx: Integer;
begin
  C := FPaintBox.Canvas;
  FocusCol := HexToColorDef(FConfig.Settings.AccentColorHex, RGBToColor(56, 189, 248));

  C.Brush.Style := bsSolid;
  C.Brush.Color := $121216;
  C.FillRect(0, 0, Width, Height);
  C.Pen.Color := $3F3F46;
  C.Pen.Width := 1;
  C.RoundRect(1, 1, Width - 1, Height - 1, 20, 20);

  C.Brush.Style := bsClear;
  C.Font.Name := 'Outfit';
  C.Font.Size := 20;
  C.Font.Style := [fsBold];
  C.Font.Color := clWhite;
  C.TextOut(36, 18, I18n.T('settings.title'));

  // Scrollable Settings Viewport (5 visible rows out of 11)
  for SlotIdx := 0 to SETTINGS_VIS_ROWS - 1 do
  begin
    RowIdx := FSettingsScroll + SlotIdx;
    if RowIdx >= SETTINGS_ROW_COUNT then Break;

    R := Rect(36, 64 + SlotIdx * 58, Width - 36, 64 + SlotIdx * 58 + 52);
    C.Brush.Style := bsSolid;
    if FFocusIdx = RowIdx then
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

    case RowIdx of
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
    end;

    C.Brush.Style := bsClear;
    C.Font.Size := 10;
    C.Font.Style := [];
    C.Font.Color := $A1A1AA;
    C.TextOut(54, R.Top + 6, LabelTxt);

    C.Font.Size := 13;
    C.Font.Style := [fsBold];
    if RowIdx = 2 then
    begin
      SwatchCol := HexToColorDef(FConfig.Settings.AccentColorHex, FocusCol);
      SwR := Rect(54, R.Top + 26, 74, R.Top + 44);
      C.Brush.Style := bsSolid;
      C.Brush.Color := SwatchCol;
      C.Pen.Color := clWhite;
      C.RoundRect(SwR, 5, 5);
      C.Brush.Style := bsClear;
      C.Font.Color := clWhite;
      C.TextOut(84, R.Top + 24, ValTxt);
    end
    else
    begin
      C.Font.Color := StateCol;
      C.TextOut(54, R.Top + 24, ValTxt);
    end;

    C.Font.Size := 11;
    C.Font.Style := [fsBold];
    C.Font.Color := FocusCol;
    C.TextOut(Width - 54 - C.TextWidth(HintTxt), R.Top + 17, HintTxt);
  end;

  // Scroll indicators for settings viewport
  C.Brush.Style := bsClear;
  C.Font.Size := 13;
  C.Font.Style := [fsBold];
  if FSettingsScroll > 0 then
  begin
    C.Font.Color := FocusCol;
    C.TextOut(Width - 24, 68, '^');
  end;
  if FSettingsScroll + SETTINGS_VIS_ROWS < SETTINGS_ROW_COUNT then
  begin
    C.Font.Color := FocusCol;
    C.TextOut(Width - 24, 330, 'v');
  end;

  // Scrollable Categories list (up to 4 visible rows)
  C.Font.Size := 13;
  C.Font.Style := [fsBold];
  if FFocusIdx = 12 then C.Font.Color := FocusCol else C.Font.Color := $D4D4D8;
  C.TextOut(36, 362, I18n.T('settings.categoriesLabel'));

  StartIdx := 0;
  if FSelectedTabRow >= SETTINGS_MAX_VIS_TABS then
    StartIdx := FSelectedTabRow - SETTINGS_MAX_VIS_TABS + 1;
  EndIdx := StartIdx + SETTINGS_MAX_VIS_TABS - 1;
  if EndIdx > High(FConfig.Tabs) then EndIdx := High(FConfig.Tabs);

  for I := StartIdx to EndIdx do
  begin
    SlotIdx := I - StartIdx;
    R := Rect(36, 388 + SlotIdx * 40, Width - 36, 388 + SlotIdx * 40 + 34);
    C.Brush.Style := bsSolid;
    if I = FSelectedTabRow then
    begin
      C.Brush.Color := $232834;
      C.Pen.Color := FocusCol;
      if FFocusIdx = 12 then C.Pen.Width := 2 else C.Pen.Width := 1;
    end
    else
    begin
      C.Brush.Color := $1A1A20;
      C.Pen.Color := $2F2F37;
      C.Pen.Width := 1;
    end;
    C.RoundRect(R, 9, 9);
    C.Pen.Width := 1;
    C.Brush.Style := bsClear;
    C.Font.Size := 13;
    C.Font.Style := [fsBold];
    C.Font.Color := clWhite;
    Cnt := Length(FConfig.Tabs[I].Items);
    if Cnt = 1 then
      CountStr := I18n.Fmt('settings.itemsSingular', ['count', IntToStr(Cnt)])
    else
      CountStr := I18n.Fmt('settings.itemsPlural', ['count', IntToStr(Cnt)]);
    C.TextOut(54, R.Top + 6, IntToStr(I + 1) + '.  ' + FConfig.Tabs[I].LabelText + '   (' + CountStr + ')');
  end;

  // Row 13: 4 Category action buttons (+ New | Move Up | Move Down | Delete)
  CatBtnLabels[0] := I18n.T('settings.btnNewCategory');
  CatBtnLabels[1] := I18n.T('settings.btnMoveUp');
  CatBtnLabels[2] := I18n.T('settings.btnMoveDown');
  CatBtnLabels[3] := I18n.T('settings.btnDeleteCategory');
  BtnW := (Width - 72 - 36) div 4;

  for I := 0 to 3 do
  begin
    BX := 36 + I * (BtnW + 12);
    R := Rect(BX, 558, BX + BtnW, 606);
    C.Brush.Style := bsSolid;
    if (FFocusIdx = 13) and (FCatBtnIdx = I) then
    begin
      if I = 3 then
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
      if I = 3 then C.Font.Color := $FCA5A5 else C.Font.Color := clWhite;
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

  // Row 14: Apply & Close
  C.Brush.Style := bsSolid;
  if FFocusIdx = 14 then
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

{ Public Entry Points }

function ShowItemEditorDialog(
  AOwner: TComponent;
  var Item: TLauncherItem;
  IsNew: Boolean;
  out DeleteRequested: Boolean
): Boolean;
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
            for I := 0 to High(F.FBrowsers) do
              if LowerCase(F.FBrowsers[I].Executable) = LowerCase(Item.PwaBrowser) then
                F.FBrowserIdx := I;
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
            Item.PwaURL := Trim(F.FPwaURL);
            if (F.FBrowserIdx >= 0) and (F.FBrowserIdx <= High(F.FBrowsers)) then
              Item.PwaBrowser := F.FBrowsers[F.FBrowserIdx].Executable
            else
              Item.PwaBrowser := 'chromium';
            Item.PwaIsolatedProfile := F.FPwaIsolatedProfile;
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

function ShowSettingsAndTabsDialog(
  AOwner: TComponent;
  Config: TLauncherConfig
): Boolean;
var
  F: TSettings10FootForm;
begin
  F := TSettings10FootForm.Create10Foot(AOwner, Config);
  try
    ShowModalOverOwner(AOwner, F);
    Result := F.Changed;
  finally
    F.Free;
  end;
end;

end.