{ ============================================================================
  uUpdateDialog.pas
  10-foot GitHub Releases software update checker and Windows installer
  download/launch dialog (TUpdate10FootForm).
  ============================================================================ }
unit uUpdateDialog;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, Dialogs, ExtCtrls, LCLType,
  uTypes, uInputManager, uAppDiscovery, uI18n, uSystemPower, uUiAudio, uDialogCommon;

function ShowUpdate10FootDialog(
  AOwner: TComponent;
  aConfig: TLauncherConfig;
  const AInitialInfo: TUpdateCheckInfo;
  AAutoCheckIfEmpty: Boolean;
  out RequestAppExit: Boolean
): Boolean;

implementation

type
  TUpdate10FootForm = class(TForm)
  private
    FPaintBox: TPaintBox;
    FInput: TInputManager;
    FConfig: TLauncherConfig;
    FInfo: TUpdateCheckInfo;
    FCheckThread: TUpdateCheckThread;
    FDownloadThread: TUpdateDownloadThread;
    FPollTimer: TTimer;
    FAnimPhase: Integer;
    FStatusMsg: string;
    FIsError: Boolean;
    FConfigChanged: Boolean;
    FRequestAppExit: Boolean;
    FBtnIdx: Integer;
    FBtnCount: Integer;
    FBtnRects: array[0..2] of TRect;
    function CanAutoInstallWindows: Boolean;
    procedure UpdateButtonCount;
    procedure StartCheck;
    procedure StartDownload;
    procedure CancelWorkers;
    function BuildWrappedNotes(C: TCanvas; MaxW: Integer): TStringList;
    procedure OnShowUpdate(Sender: TObject);
    procedure OnPollTimer(Sender: TObject);
    procedure ActivateSelectedButton;
    procedure HandleNavUpdate(Sender: TObject; aAction: TNavAction);
    procedure OnPaintUpdate(Sender: TObject);
    procedure OnMouseUpdate(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure OnKeyDownUpdate(Sender: TObject; var Key: Word; Shift: TShiftState);
  public
    constructor CreateUpdate(AOwner: TComponent; aConfig: TLauncherConfig;
      const AInitialInfo: TUpdateCheckInfo; AAutoCheckIfEmpty: Boolean);
    destructor Destroy; override;
    property ConfigChanged: Boolean read FConfigChanged;
    property RequestAppExit: Boolean read FRequestAppExit;
  end;

{ TUpdate10FootForm }

constructor TUpdate10FootForm.CreateUpdate(AOwner: TComponent; aConfig: TLauncherConfig;
  const AInitialInfo: TUpdateCheckInfo; AAutoCheckIfEmpty: Boolean);
begin
  inherited CreateNew(AOwner);
  FConfig := aConfig;
  FInfo := AInitialInfo;
  if FInfo.CurrentVersion = '' then
    FInfo.CurrentVersion := NormalizeVersionStr(APP_VERSION);
  FCheckThread := nil;
  FDownloadThread := nil;
  FAnimPhase := 0;
  FStatusMsg := '';
  FIsError := False;
  FConfigChanged := False;
  FRequestAppExit := False;
  FBtnIdx := 0;
  FBtnCount := 1;

  ConfigureModalOverlayForm(Self, AOwner);
  Caption := I18n.T('update.dialogTitle');
  Width := 780;
  Height := 520;
  Color := $121216;
  KeyPreview := True;
  DoubleBuffered := True;

  FPaintBox := TPaintBox.Create(Self);
  FPaintBox.Parent := Self;
  FPaintBox.Align := alClient;
  FPaintBox.OnPaint := @OnPaintUpdate;
  FPaintBox.OnMouseDown := @OnMouseUpdate;
  OnShow := @OnShowUpdate;
  OnKeyDown := @OnKeyDownUpdate;

  FInput := TInputManager.Create(Self);
  FInput.OnNavAction := @HandleNavUpdate;
  FInput.PausePolling(True);

  FPollTimer := TTimer.Create(Self);
  FPollTimer.Interval := 120;
  FPollTimer.OnTimer := @OnPollTimer;
  FPollTimer.Enabled := False;

  UpdateButtonCount;
  if AAutoCheckIfEmpty and (not FInfo.Success) then
    StartCheck;
end;

destructor TUpdate10FootForm.Destroy;
begin
  if Assigned(FPollTimer) then FPollTimer.Enabled := False;
  CancelWorkers;
  FInput.Free;
  inherited Destroy;
end;

function TUpdate10FootForm.CanAutoInstallWindows: Boolean;
begin
  {$IFDEF WINDOWS}
  Result := FInfo.Success and FInfo.UpdateAvailable and (Trim(FInfo.WindowsInstallerUrl) <> '');
  {$ELSE}
  Result := False;
  {$ENDIF}
end;

procedure TUpdate10FootForm.UpdateButtonCount;
begin
  if Assigned(FCheckThread) or Assigned(FDownloadThread) then
    FBtnCount := 1
  else if not FInfo.Success then
    FBtnCount := 2 // Retry, Close
  else if not FInfo.UpdateAvailable then
    FBtnCount := 1 // Close
  else if CanAutoInstallWindows then
    FBtnCount := 3 // Download & Install, Skip Version, Later
  else
    FBtnCount := 2; // Skip Version, Close
  if FBtnIdx >= FBtnCount then FBtnIdx := 0;
end;

procedure TUpdate10FootForm.CancelWorkers;
begin
  if Assigned(FCheckThread) then
  begin
    FCheckThread.RequestCancel;
    FreeAndNil(FCheckThread);
  end;
  if Assigned(FDownloadThread) then
  begin
    FDownloadThread.RequestCancel;
    FreeAndNil(FDownloadThread);
  end;
  if Assigned(FPollTimer) then
    FPollTimer.Enabled := False;
end;

procedure TUpdate10FootForm.StartCheck;
begin
  CancelWorkers;
  FIsError := False;
  FStatusMsg := I18n.T('update.checking');
  FCheckThread := TUpdateCheckThread.CreateCheck;
  FPollTimer.Enabled := True;
  UpdateButtonCount;
  FPaintBox.Invalidate;
end;

procedure TUpdate10FootForm.StartDownload;
begin
  if not CanAutoInstallWindows then Exit;
  CancelWorkers;
  FIsError := False;
  FStatusMsg := I18n.Fmt('update.downloading', ['file', FInfo.WindowsInstallerName]);
  FDownloadThread := TUpdateDownloadThread.CreateDownload(
    FInfo.WindowsInstallerUrl,
    FInfo.WindowsInstallerName
  );
  FPollTimer.Enabled := True;
  UpdateButtonCount;
  FPaintBox.Invalidate;
end;

procedure TUpdate10FootForm.OnShowUpdate(Sender: TObject);
begin
  ActivateModalOverlayForm(Self);
  FInput.PausePolling(False);
end;

procedure TUpdate10FootForm.OnPollTimer(Sender: TObject);
var
  Done, Ok, WasCancelled: Boolean;
  ResInfo: TUpdateCheckInfo;
  SavedPath, ErrMsg: string;
begin
  Inc(FAnimPhase);
  if Assigned(FCheckThread) then
  begin
    FCheckThread.ReadResult(Done, ResInfo);
    if Done then
    begin
      FreeAndNil(FCheckThread);
      FPollTimer.Enabled := False;
      FInfo := ResInfo;
      if FInfo.Success then
      begin
        FIsError := False;
        FStatusMsg := '';
      end
      else
      begin
        FIsError := True;
        FStatusMsg := FInfo.ErrorMessage;
      end;
      FBtnIdx := 0;
      UpdateButtonCount;
    end;
    FPaintBox.Invalidate;
    Exit;
  end;

  if Assigned(FDownloadThread) then
  begin
    FDownloadThread.ReadStatus(Done, Ok, WasCancelled, SavedPath, ErrMsg);
    if Done then
    begin
      FreeAndNil(FDownloadThread);
      FPollTimer.Enabled := False;
      if Ok and (not WasCancelled) then
      begin
        if LaunchWindowsUpdateInstaller(SavedPath, ErrMsg) then
        begin
          FRequestAppExit := True;
          ModalResult := mrOk;
          Exit;
        end
        else
        begin
          FIsError := True;
          FStatusMsg := ErrMsg;
        end;
      end
      else if WasCancelled then
      begin
        FIsError := False;
        FStatusMsg := I18n.T('update.downloadCancelled');
      end
      else
      begin
        FIsError := True;
        FStatusMsg := ErrMsg;
      end;
      UpdateButtonCount;
    end;
    FPaintBox.Invalidate;
  end;
end;

function TUpdate10FootForm.BuildWrappedNotes(C: TCanvas; MaxW: Integer): TStringList;
var
  RawLines: TStringList;
  I, J: Integer;
  Para, WordStr, CurLine, TestLine: string;
  Words: TStringList;
begin
  Result := TStringList.Create;
  RawLines := TStringList.Create;
  Words := TStringList.Create;
  try
    RawLines.Text := Trim(FInfo.ReleaseNotes);
    if RawLines.Count = 0 then
    begin
      Result.Add(I18n.T('update.noNotes'));
      Exit;
    end;
    for I := 0 to RawLines.Count - 1 do
    begin
      if Result.Count >= 8 then Break;
      Para := Trim(RawLines[I]);
      // Strip common Markdown heading prefixes cleanly for 10-foot display
      while (Length(Para) > 0) and (Para[1] = '#') do
        Delete(Para, 1, 1);
      Para := Trim(Para);
      if Para = '' then Continue;
      Words.Delimiter := ' ';
      Words.StrictDelimiter := True;
      Words.DelimitedText := Para;
      CurLine := '';
      for J := 0 to Words.Count - 1 do
      begin
        WordStr := Words[J];
        if WordStr = '' then Continue;
        if CurLine = '' then TestLine := WordStr else TestLine := CurLine + ' ' + WordStr;
        if (C.TextWidth(TestLine) > MaxW) and (CurLine <> '') then
        begin
          Result.Add(CurLine);
          if Result.Count >= 8 then Break;
          CurLine := WordStr;
        end
        else
          CurLine := TestLine;
      end;
      if (CurLine <> '') and (Result.Count < 8) then
        Result.Add(CurLine);
    end;
  finally
    Words.Free;
    RawLines.Free;
  end;
end;

procedure TUpdate10FootForm.ActivateSelectedButton;
begin
  if Assigned(FCheckThread) or Assigned(FDownloadThread) then
  begin
    CancelWorkers;
    FStatusMsg := I18n.T('update.downloadCancelled');
    FIsError := False;
    UpdateButtonCount;
    FPaintBox.Invalidate;
    Exit;
  end;

  if not FInfo.Success then
  begin
    if FBtnIdx = 0 then
      StartCheck
    else
      ModalResult := mrCancel;
    Exit;
  end;

  if not FInfo.UpdateAvailable then
  begin
    ModalResult := mrOk;
    Exit;
  end;

  if CanAutoInstallWindows then
  begin
    case FBtnIdx of
      0: StartDownload;
      1:
        begin
          if Assigned(FConfig) then
            FConfig.Settings.SkippedUpdateVersion := FInfo.LatestVersion;
          FConfigChanged := True;
          ModalResult := mrOk;
        end;
      else
        ModalResult := mrCancel;
    end;
  end
  else
  begin
    if FBtnIdx = 0 then
    begin
      if Assigned(FConfig) then
        FConfig.Settings.SkippedUpdateVersion := FInfo.LatestVersion;
      FConfigChanged := True;
      ModalResult := mrOk;
    end
    else
      ModalResult := mrCancel;
  end;
end;

procedure TUpdate10FootForm.HandleNavUpdate(Sender: TObject; aAction: TNavAction);
begin
  case aAction of
    naLeft, naUp:
      if FBtnCount > 1 then
        FBtnIdx := (FBtnIdx + FBtnCount - 1) mod FBtnCount;
    naRight, naDown:
      if FBtnCount > 1 then
        FBtnIdx := (FBtnIdx + 1) mod FBtnCount;
    naConfirm:
      ActivateSelectedButton;
    naBack:
      begin
        if Assigned(FDownloadThread) or Assigned(FCheckThread) then
        begin
          CancelWorkers;
          FStatusMsg := I18n.T('update.downloadCancelled');
          FIsError := False;
          UpdateButtonCount;
        end
        else
          ModalResult := mrCancel;
      end;
  end;
  FPaintBox.Invalidate;
end;

procedure TUpdate10FootForm.OnKeyDownUpdate(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  FInput.HandleFormKeyDown(Key, Shift);
end;

procedure TUpdate10FootForm.OnMouseUpdate(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
var
  I: Integer;
begin
  if Button <> mbLeft then Exit;
  for I := 0 to FBtnCount - 1 do
  begin
    if PtInRect(FBtnRects[I], Point(X, Y)) then
    begin
      FBtnIdx := I;
      ActivateSelectedButton;
      Exit;
    end;
  end;
end;

procedure TUpdate10FootForm.OnPaintUpdate(Sender: TObject);
var
  C: TCanvas;
  FocusCol, AccentCol: TColor;
  BoxR, BarR: TRect;
  I, BtnW, BX, YPos, DotsCount, ProgX, ProgW: Integer;
  Lbls: array[0..2] of string;
  Dots, VerLine, HintLine: string;
  NotesLines: TStringList;
begin
  C := FPaintBox.Canvas;
  if Assigned(FConfig) then
    FocusCol := HexToColorDef(FConfig.Settings.AccentColorHex, RGBToColor(56, 189, 248))
  else
    FocusCol := RGBToColor(56, 189, 248);

  C.Brush.Style := bsSolid;
  C.Brush.Color := $121216;
  C.FillRect(0, 0, Width, Height);
  C.Pen.Color := $3F3F46;
  C.Pen.Width := 2;
  C.RoundRect(1, 1, Width - 1, Height - 1, 20, 20);
  C.Pen.Width := 1;

  // Header
  C.Brush.Style := bsClear;
  C.Font.Name := 'Outfit';
  C.Font.Size := 20;
  C.Font.Style := [fsBold];
  C.Font.Color := clWhite;
  C.TextOut(36, 24, I18n.T('update.dialogTitle'));

  // Version summary pill
  if Assigned(FCheckThread) then
  begin
    DotsCount := (FAnimPhase div 3) mod 4;
    Dots := StringOfChar('.', DotsCount);
    C.Font.Size := 14;
    C.Font.Style := [fsBold];
    C.Font.Color := FocusCol;
    C.TextOut(36, 86, I18n.T('update.checking') + Dots);

    BarR := Rect(36, 130, Width - 36, 144);
    C.Brush.Style := bsSolid;
    C.Brush.Color := $27272A;
    C.Pen.Color := $3F3F46;
    C.RoundRect(BarR, 7, 7);
    ProgW := 160;
    ProgX := BarR.Left + ((FAnimPhase * 14) mod (BarR.Right - BarR.Left - ProgW));
    C.Brush.Color := FocusCol;
    C.Pen.Color := FocusCol;
    C.RoundRect(ProgX, BarR.Top, ProgX + ProgW, BarR.Bottom, 7, 7);
  end
  else if Assigned(FDownloadThread) then
  begin
    DotsCount := (FAnimPhase div 3) mod 4;
    Dots := StringOfChar('.', DotsCount);
    C.Font.Size := 14;
    C.Font.Style := [fsBold];
    C.Font.Color := RGBToColor(74, 222, 128);
    C.TextOut(36, 86, FStatusMsg + Dots);

    C.Font.Size := 12;
    C.Font.Style := [];
    C.Font.Color := $A1A1AA;
    C.TextOut(36, 118, I18n.T('update.downloadingHint'));

    BarR := Rect(36, 156, Width - 36, 174);
    C.Brush.Style := bsSolid;
    C.Brush.Color := $27272A;
    C.Pen.Color := $3F3F46;
    C.RoundRect(BarR, 9, 9);
    ProgW := 180;
    ProgX := BarR.Left + ((FAnimPhase * 16) mod (BarR.Right - BarR.Left - ProgW));
    C.Brush.Color := RGBToColor(74, 222, 128);
    C.Pen.Color := RGBToColor(74, 222, 128);
    C.RoundRect(ProgX, BarR.Top, ProgX + ProgW, BarR.Bottom, 9, 9);
  end
  else if not FInfo.Success then
  begin
    C.Font.Size := 14;
    C.Font.Style := [fsBold];
    C.Font.Color := RGBToColor(248, 113, 113);
    C.TextOut(36, 86, I18n.T('update.checkFailed'));
    C.Font.Size := 12;
    C.Font.Style := [];
    C.Font.Color := $D4D4D8;
    if FStatusMsg <> '' then
      C.TextOut(36, 122, FStatusMsg)
    else
      C.TextOut(36, 122, FInfo.ErrorMessage);
  end
  else if not FInfo.UpdateAvailable then
  begin
    C.Font.Size := 16;
    C.Font.Style := [fsBold];
    C.Font.Color := RGBToColor(74, 222, 128);
    C.TextOut(36, 92, I18n.Fmt('update.upToDate', ['ver', FInfo.CurrentVersion]));
    C.Font.Size := 12;
    C.Font.Style := [];
    C.Font.Color := $A1A1AA;
    C.TextOut(36, 134, I18n.Fmt('update.latestOnGitHub', ['ver', FInfo.LatestVersion]));
  end
  else
  begin
    // New version available!
    AccentCol := RGBToColor(74, 222, 128);
    C.Font.Size := 15;
    C.Font.Style := [fsBold];
    C.Font.Color := AccentCol;
    VerLine := I18n.Fmt('update.versionCompare', [
      'cur', FInfo.CurrentVersion,
      'latest', FInfo.LatestVersion
    ]);
    C.TextOut(36, 72, VerLine);

    // Release notes box
    BoxR := Rect(36, 114, Width - 36, 356);
    C.Brush.Style := bsSolid;
    C.Brush.Color := $18181D;
    C.Pen.Color := $2F2F37;
    C.RoundRect(BoxR, 12, 12);

    C.Brush.Style := bsClear;
    C.Font.Size := 11;
    C.Font.Style := [fsBold];
    C.Font.Color := $A1A1AA;
    C.TextOut(BoxR.Left + 18, BoxR.Top + 12, FInfo.ReleaseName);

    C.Font.Size := 11;
    C.Font.Style := [];
    C.Font.Color := $E4E4E7;
    NotesLines := BuildWrappedNotes(C, (BoxR.Right - BoxR.Left) - 36);
    try
      YPos := BoxR.Top + 40;
      for I := 0 to NotesLines.Count - 1 do
      begin
        if YPos + 22 > BoxR.Bottom - 10 then Break;
        C.TextOut(BoxR.Left + 18, YPos, NotesLines[I]);
        Inc(YPos, 24);
      end;
    finally
      NotesLines.Free;
    end;

    // Platform note / error line below release notes
    C.Font.Size := 11;
    C.Font.Style := [fsBold];
    if FIsError and (FStatusMsg <> '') then
    begin
      C.Font.Color := RGBToColor(248, 113, 113);
      C.TextOut(36, 372, FStatusMsg);
    end
    else if CanAutoInstallWindows then
    begin
      C.Font.Color := $A1A1AA;
      C.TextOut(36, 372, I18n.T('update.windowsAutoHint'));
    end
    else
    begin
      C.Font.Color := RGBToColor(251, 191, 36);
      HintLine := I18n.T('update.linuxHint');
      C.TextOut(36, 368, HintLine);
      C.Font.Size := 10;
      C.Font.Style := [];
      C.Font.Color := FocusCol;
      C.TextOut(36, 392, FInfo.ReleasePageUrl);
    end;
  end;

  // Bottom action buttons
  UpdateButtonCount;
  if Assigned(FCheckThread) or Assigned(FDownloadThread) then
    Lbls[0] := I18n.T('update.btnCancel')
  else if not FInfo.Success then
  begin
    Lbls[0] := I18n.T('update.btnRetry');
    Lbls[1] := I18n.T('update.btnClose');
  end
  else if not FInfo.UpdateAvailable then
    Lbls[0] := I18n.T('update.btnClose')
  else if CanAutoInstallWindows then
  begin
    Lbls[0] := I18n.T('update.btnDownloadInstall');
    Lbls[1] := I18n.T('update.btnSkipVersion');
    Lbls[2] := I18n.T('update.btnLater');
  end
  else
  begin
    Lbls[0] := I18n.T('update.btnSkipVersion');
    Lbls[1] := I18n.T('update.btnClose');
  end;

  BtnW := (Width - 72 - (FBtnCount - 1) * 14) div FBtnCount;
  for I := 0 to FBtnCount - 1 do
  begin
    BX := 36 + I * (BtnW + 14);
    FBtnRects[I] := Rect(BX, Height - 78, BX + BtnW, Height - 26);
    C.Brush.Style := bsSolid;
    if I = FBtnIdx then
    begin
      if CanAutoInstallWindows and (I = 0) and (not Assigned(FDownloadThread)) and (not Assigned(FCheckThread)) then
        C.Brush.Color := RGBToColor(74, 222, 128)
      else
        C.Brush.Color := FocusCol;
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
    C.RoundRect(FBtnRects[I], 12, 12);
    C.Pen.Width := 1;
    C.Brush.Style := bsClear;
    C.Font.Size := 13;
    C.Font.Style := [fsBold];
    C.TextOut(
      FBtnRects[I].Left + (BtnW - C.TextWidth(Lbls[I])) div 2,
      FBtnRects[I].Top + 14,
      Lbls[I]
    );
  end;
end;

function ShowUpdate10FootDialog(
  AOwner: TComponent;
  aConfig: TLauncherConfig;
  const AInitialInfo: TUpdateCheckInfo;
  AAutoCheckIfEmpty: Boolean;
  out RequestAppExit: Boolean
): Boolean;
var
  F: TUpdate10FootForm;
begin
  Result := False;
  RequestAppExit := False;
  F := TUpdate10FootForm.CreateUpdate(AOwner, aConfig, AInitialInfo, AAutoCheckIfEmpty);
  try
    ShowModalOverOwner(AOwner, F);
    Result := F.ConfigChanged;
    RequestAppExit := F.RequestAppExit;
  finally
    F.Free;
  end;
end;

end.
