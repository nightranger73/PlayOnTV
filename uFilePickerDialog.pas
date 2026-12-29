{ ============================================================================
  uFilePickerDialog.pas
  10-foot gamepad/remote/keyboard/mouse File & Folder Browser dialog
  (TFileBrowser10FootForm) with Quick Places, drive detection, and guaranteed
  modal Z-order over fullscreen TeleBento.
  ============================================================================ }
unit uFilePickerDialog;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, Dialogs, ExtCtrls, LCLType,
  uTypes, uInputManager, uI18n, uBackupManager, uUiAudio, uDialogCommon;

function GetDefaultPicturesDir: string;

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
function WinGetLogicalDrives: LongWord; stdcall; external 'kernel32.dll' name 'GetLogicalDrives';
{$ENDIF}

type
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

end.
