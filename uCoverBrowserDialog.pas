{ ============================================================================
  uCoverBrowserDialog.pas
  10-foot Cover Studio dialog (TCoverBrowser10FootForm) with asynchronous
  online Logo/Banner/Icon search, progressive thumbnail worker threads,
  curated gallery, and local image import.
  ============================================================================ }
unit uCoverBrowserDialog;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, Dialogs, ExtCtrls, LCLType,
  uTypes, uInputManager, uAppDiscovery, uI18n, uUiAudio, uDialogCommon, uFilePickerDialog;

function ShowCoverBrowser10FootDialog(
  AOwner: TComponent;
  const AInitialQuery, AItemHint: string;
  out ASelectedCoverPath, ARecommendedTileSize: string;
  out AClearRequested: Boolean
): Boolean;

implementation

type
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
  Caption := I18n.T('coverBrowser.title');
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
  if Button <> mbLeft then Exit;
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

function ShowCoverBrowser10FootDialog(
  AOwner: TComponent;
  const AInitialQuery, AItemHint: string;
  out ASelectedCoverPath, ARecommendedTileSize: string;
  out AClearRequested: Boolean
): Boolean;
var
  CoverForm: TCoverBrowser10FootForm;
begin
  Result := False;
  ASelectedCoverPath := '';
  ARecommendedTileSize := '';
  AClearRequested := False;
  CoverForm := TCoverBrowser10FootForm.CreateCoverBrowser(AOwner, AInitialQuery, AItemHint);
  try
    if ShowModalOverOwner(AOwner, CoverForm) = mrOk then
    begin
      ASelectedCoverPath := CoverForm.ResultCoverPath;
      ARecommendedTileSize := CoverForm.ResultTileSize;
      AClearRequested := CoverForm.ClearRequested;
      Result := True;
    end;
  finally
    CoverForm.Free;
  end;
end;

end.
