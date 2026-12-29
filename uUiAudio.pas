{ ============================================================================
  uUiAudio.pas
  Cross-platform synthesized 10-foot UI audio feedback engine
  (WinMM PlaySoundW on Windows; PulseAudio Simple / CLI audio thread on Linux).
  ============================================================================ }
unit uUiAudio;

{$mode objfpc}{$H+}

interface

type
  TUISoundKind = (uskNav, uskSelect, uskBack, uskTab, uskError);

procedure PlayUiSound(AKind: TUISoundKind; AEnabled: Boolean = True);

implementation

uses
  {$IFDEF WINDOWS}
  Windows,
  {$ELSE}
  Unix, BaseUnix, dynlibs,
  {$ENDIF}
  Classes, SysUtils, Process, FileUtil, Math,
  uTypes;

const
  UI_SFX_SAMPLE_RATE = 48000;

type
  TPcmS16Buffer = array of SmallInt;

{$IFDEF WINDOWS}
const
  WIN_SND_ASYNC = $00000001;
  WIN_SND_NODEFAULT = $00000002;
  WIN_SND_FILENAME = $00020000;

function WinPlaySoundW(pszSound: PWideChar; hmod: HMODULE; fdwSound: DWORD): BOOL; stdcall; external 'winmm.dll' name 'PlaySoundW';
{$ELSE}
type
  TPaSampleSpec = record
    format: LongInt;    // PA_SAMPLE_S16LE = 3
    rate: LongWord;     // 48000
    channels: Byte;     // 2 (stereo)
    pad0, pad1, pad2: Byte;
  end;
  PPaSampleSpec = ^TPaSampleSpec;

  TPaBufferAttr = record
    maxlength: LongWord;
    tlength: LongWord;
    prebuf: LongWord;
    minreq: LongWord;
    fragsize: LongWord;
  end;
  PPaBufferAttr = ^TPaBufferAttr;

  TPaSimpleNew = function(
    server, name: PChar;
    dir: LongInt;
    dev, stream_name: PChar;
    ss: PPaSampleSpec;
    map: Pointer;
    attr: PPaBufferAttr;
    error: PLongInt
  ): Pointer; cdecl;
  TPaSimpleWrite = function(s: Pointer; data: Pointer; bytes: PtrUInt; error: PLongInt): LongInt; cdecl;
  TPaSimpleDrain = function(s: Pointer; error: PLongInt): LongInt; cdecl;
  TPaSimpleFree = procedure(s: Pointer); cdecl;

  TLinuxUiAudioThread = class(TThread)
  private
    FCS: TRTLCriticalSection;
    FEvent: PRTLEvent;
    FHasPending: Boolean;
    FPendingKind: TUISoundKind;
    FReleaseReq: Boolean;
    FPaLib: TLibHandle;
    FPaProbed: Boolean;
    FPaRetryAfterTick: QWord;
    FPaNew: TPaSimpleNew;
    FPaWrite: TPaSimpleWrite;
    FPaDrain: TPaSimpleDrain;
    FPaFree: TPaSimpleFree;
    FPaStream: Pointer;
    FPaLastUseTick: QWord;
    FCliMode: Integer; // -1 = not probed, 0 = unavailable, 1..6 = active CLI backend
    FCliRetryAfterTick: QWord;
    FCliExe: string;
    FLoggedBackend: Boolean;
    FPcmCache: array[TUISoundKind] of TPcmS16Buffer;
    FPcmReady: array[TUISoundKind] of Boolean;
    procedure ClosePaStream(ADoDrain: Boolean);
    function EnsurePaLib: Boolean;
    function PlayViaPulseSimple(AKind: TUISoundKind): Boolean;
    function FindLinuxAudioBin(const ABinName: string): string;
    function TryRunCliBackend(AMode: Integer; const AExePath, AWavPath: string): Boolean;
    function PlayViaCliFallback(AKind: TUISoundKind): Boolean;
  protected
    procedure Execute; override;
  public
    constructor CreateWorker;
    destructor Destroy; override;
    procedure EnqueueSound(AKind: TUISoundKind);
    procedure RequestReleaseStream;
    procedure WakeWorker;
  end;
{$ENDIF}

var
  GLastUiSoundTick: QWord = 0;
  GUiSoundPaths: array[TUISoundKind] of string;
  {$IFNDEF WINDOWS}
  GUnixAudioThread: TLinuxUiAudioThread = nil;
  {$ENDIF}

// Synthesizes a crisp 48kHz 16-bit Stereo console-style PCM buffer (native rate for PipeWire/PulseAudio/ALSA/HDMI).
function BuildUiSoundPcm(AKind: TUISoundKind; ALeadSilenceMs, ATrailSilenceMs: Integer): TPcmS16Buffer;
var
  DurationMs, LeadFrames, ToneFrames, TrailFrames, TotalFrames, I, OutIdx: Integer;
  T, DurSec, Env, Phase, Freq, Freq2, SampleVal, Amp: Double;
  S16: SmallInt;
begin
  case AKind of
    uskNav:    begin DurationMs := 56;  Amp := 0.42; end;
    uskTab:    begin DurationMs := 76;  Amp := 0.44; end;
    uskSelect: begin DurationMs := 120; Amp := 0.46; end;
    uskBack:   begin DurationMs := 82;  Amp := 0.42; end;
    uskError:  begin DurationMs := 150; Amp := 0.48; end;
    else       begin DurationMs := 56;  Amp := 0.42; end;
  end;

  LeadFrames := (UI_SFX_SAMPLE_RATE * ALeadSilenceMs) div 1000;
  if LeadFrames < 0 then LeadFrames := 0;
  ToneFrames := (UI_SFX_SAMPLE_RATE * DurationMs) div 1000;
  if ToneFrames < 128 then ToneFrames := 128;
  TrailFrames := (UI_SFX_SAMPLE_RATE * ATrailSilenceMs) div 1000;
  if TrailFrames < 0 then TrailFrames := 0;

  TotalFrames := LeadFrames + ToneFrames + TrailFrames;
  SetLength(Result, TotalFrames * 2);
  DurSec := ToneFrames / UI_SFX_SAMPLE_RATE;

  Phase := 0.0;
  for I := 0 to ToneFrames - 1 do
  begin
    T := I / UI_SFX_SAMPLE_RATE;
    // Smooth 3ms attack + exponential decay + 5ms fade-out tail (zero DC pops)
    if T < 0.003 then
      Env := T / 0.003
    else
      Env := Exp(-5.8 * ((T - 0.003) / DurSec));
    if T > DurSec - 0.005 then
      Env := Env * ((DurSec - T) / 0.005);
    if Env < 0.0 then Env := 0.0;

    case AKind of
      uskNav:
        begin
          Freq := 580.0 + 180.0 * (T / DurSec);
          Phase := Phase + (2.0 * Pi * Freq) / UI_SFX_SAMPLE_RATE;
          SampleVal := Sin(Phase) * 0.84 + Sin(Phase * 2.0) * 0.16;
        end;
      uskTab:
        begin
          Freq := 460.0 + 380.0 * (T / DurSec);
          Phase := Phase + (2.0 * Pi * Freq) / UI_SFX_SAMPLE_RATE;
          SampleVal := Sin(Phase) * 0.80 + Sin(Phase * 1.5) * 0.20;
        end;
      uskSelect:
        begin
          Freq := 587.33; // D5
          Freq2 := 880.0; // A5 fifth shimmer
          SampleVal := Sin(2.0 * Pi * Freq * T) * 0.65 + Sin(2.0 * Pi * Freq2 * T) * 0.35;
        end;
      uskBack:
        begin
          Freq := 540.0 - 210.0 * (T / DurSec);
          Phase := Phase + (2.0 * Pi * Freq) / UI_SFX_SAMPLE_RATE;
          SampleVal := Sin(Phase);
        end;
      uskError:
        begin
          if T < DurSec * 0.45 then Freq := 220.0 else Freq := 165.0;
          Phase := Phase + (2.0 * Pi * Freq) / UI_SFX_SAMPLE_RATE;
          SampleVal := Sin(Phase) * 0.75 + Sin(Phase * 2.0) * 0.25;
        end;
      else
        SampleVal := 0.0;
    end;

    SampleVal := SampleVal * Env * Amp * 32767.0;
    if SampleVal > 32767.0 then SampleVal := 32767.0
    else if SampleVal < -32767.0 then SampleVal := -32767.0;
    S16 := SmallInt(Round(SampleVal));
    OutIdx := (LeadFrames + I) * 2;
    Result[OutIdx] := NtoLE(S16);
    Result[OutIdx + 1] := NtoLE(S16);
  end;
end;

// Writes a cached 48kHz 16-bit Stereo PCM WAV file into TempDir on first use.
function EnsureUiSoundWavFile(AKind: TUISoundKind): string;
var
  TagName, OutPath: string;
  Pcm: TPcmS16Buffer;
  DataBytes: LongWord;
  FS: TFileStream;

  procedure WriteU16(V: Word);
  var
    LE: Word;
  begin
    LE := NtoLE(V);
    FS.WriteBuffer(LE, SizeOf(LE));
  end;

  procedure WriteU32(V: LongWord);
  var
    LE: LongWord;
  begin
    LE := NtoLE(V);
    FS.WriteBuffer(LE, SizeOf(LE));
  end;

  procedure WriteStr4(const S: string);
  begin
    if Length(S) = 4 then
      FS.WriteBuffer(S[1], 4);
  end;

begin
  if (GUiSoundPaths[AKind] <> '') and FileExists(GUiSoundPaths[AKind]) then
    Exit(GUiSoundPaths[AKind]);

  case AKind of
    uskNav:    TagName := 'nav';
    uskTab:    TagName := 'tab';
    uskSelect: TagName := 'select';
    uskBack:   TagName := 'back';
    uskError:  TagName := 'error';
    else       TagName := 'nav';
  end;

  OutPath := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'telebento_sfx_v2_' + TagName + '.wav';
  if FileExists(OutPath) then
  begin
    GUiSoundPaths[AKind] := OutPath;
    Exit(OutPath);
  end;

  Result := '';
  // Include 18ms lead-in + 35ms tail silence so HDMI / PipeWire / ALSA sinks never clip the chime
  Pcm := BuildUiSoundPcm(AKind, 18, 35);
  if Length(Pcm) = 0 then Exit;
  DataBytes := LongWord(Length(Pcm) * SizeOf(SmallInt));

  try
    FS := TFileStream.Create(OutPath, fmCreate or fmShareDenyWrite);
    try
      // Standard 44-byte 48kHz 16-bit Stereo PCM WAV header
      WriteStr4('RIFF');
      WriteU32(36 + DataBytes);
      WriteStr4('WAVE');
      WriteStr4('fmt ');
      WriteU32(16);
      WriteU16(1); // PCM
      WriteU16(2); // Stereo
      WriteU32(UI_SFX_SAMPLE_RATE);
      WriteU32(UI_SFX_SAMPLE_RATE * 4);
      WriteU16(4);
      WriteU16(16);
      WriteStr4('data');
      WriteU32(DataBytes);
      FS.WriteBuffer(Pcm[0], DataBytes);
    finally
      FS.Free;
    end;
    GUiSoundPaths[AKind] := OutPath;
    Result := OutPath;
  except
    Result := '';
  end;
end;

{$IFNDEF WINDOWS}
{ TLinuxUiAudioThread }

constructor TLinuxUiAudioThread.CreateWorker;
var
  K: TUISoundKind;
begin
  inherited Create(True);
  FreeOnTerminate := False;
  InitCriticalSection(FCS);
  FEvent := RTLEventCreate;
  FHasPending := False;
  FPendingKind := uskNav;
  FReleaseReq := False;
  FPaLib := NilHandle;
  FPaProbed := False;
  FPaRetryAfterTick := 0;
  FPaNew := nil;
  FPaWrite := nil;
  FPaDrain := nil;
  FPaFree := nil;
  FPaStream := nil;
  FPaLastUseTick := 0;
  FCliMode := -1;
  FCliRetryAfterTick := 0;
  FCliExe := '';
  FLoggedBackend := False;
  for K := Low(TUISoundKind) to High(TUISoundKind) do
  begin
    SetLength(FPcmCache[K], 0);
    FPcmReady[K] := False;
  end;
  Start;
end;

destructor TLinuxUiAudioThread.Destroy;
begin
  if FEvent <> nil then
  begin
    RTLEventDestroy(FEvent);
    FEvent := nil;
  end;
  DoneCriticalSection(FCS);
  inherited Destroy;
end;

procedure TLinuxUiAudioThread.WakeWorker;
begin
  if FEvent <> nil then
    RTLEventSetEvent(FEvent);
end;

procedure TLinuxUiAudioThread.EnqueueSound(AKind: TUISoundKind);
begin
  EnterCriticalSection(FCS);
  try
    FPendingKind := AKind;
    FHasPending := True;
    FReleaseReq := False;
  finally
    LeaveCriticalSection(FCS);
  end;
  WakeWorker;
end;

procedure TLinuxUiAudioThread.RequestReleaseStream;
begin
  EnterCriticalSection(FCS);
  try
    FReleaseReq := True;
  finally
    LeaveCriticalSection(FCS);
  end;
  WakeWorker;
end;

procedure TLinuxUiAudioThread.ClosePaStream(ADoDrain: Boolean);
var
  ErrCode: LongInt;
begin
  if FPaStream = nil then Exit;
  ErrCode := 0;
  try
    if ADoDrain and Assigned(FPaDrain) then
      FPaDrain(FPaStream, @ErrCode);
    if Assigned(FPaFree) then
      FPaFree(FPaStream);
  except
  end;
  FPaStream := nil;
end;

function TLinuxUiAudioThread.EnsurePaLib: Boolean;
begin
  if FPaProbed then
    Exit((FPaLib <> NilHandle) and Assigned(FPaNew) and Assigned(FPaWrite) and Assigned(FPaFree));
  FPaProbed := True;
  FPaLib := LoadLibrary('libpulse-simple.so.0');
  if FPaLib = NilHandle then
    FPaLib := LoadLibrary('libpulse-simple.so');
  if FPaLib = NilHandle then Exit(False);

  Pointer(FPaNew) := GetProcedureAddress(FPaLib, 'pa_simple_new');
  Pointer(FPaWrite) := GetProcedureAddress(FPaLib, 'pa_simple_write');
  Pointer(FPaDrain) := GetProcedureAddress(FPaLib, 'pa_simple_drain');
  Pointer(FPaFree) := GetProcedureAddress(FPaLib, 'pa_simple_free');
  Result := Assigned(FPaNew) and Assigned(FPaWrite) and Assigned(FPaFree);
  if not Result then
  begin
    UnloadLibrary(FPaLib);
    FPaLib := NilHandle;
  end;
end;

function TLinuxUiAudioThread.PlayViaPulseSimple(AKind: TUISoundKind): Boolean;
var
  Spec: TPaSampleSpec;
  BufAttr: TPaBufferAttr;
  ErrCode: LongInt;
begin
  Result := False;
  if (FPaRetryAfterTick > 0) and (GetTickCount64 < FPaRetryAfterTick) then Exit;
  if not EnsurePaLib then
  begin
    FPaRetryAfterTick := GetTickCount64 + 60000;
    Exit;
  end;

  if not FPcmReady[AKind] then
  begin
    FPcmCache[AKind] := BuildUiSoundPcm(AKind, 10, 40);
    FPcmReady[AKind] := True;
  end;
  if Length(FPcmCache[AKind]) = 0 then Exit;

  ErrCode := 0;
  if FPaStream = nil then
  begin
    FillChar(Spec, SizeOf(Spec), 0);
    Spec.format := 3; // PA_SAMPLE_S16LE
    Spec.rate := UI_SFX_SAMPLE_RATE;
    Spec.channels := 2;

    // Low-latency stream attributes so short UI chimes play immediately (<10ms prebuf)
    BufAttr.maxlength := LongWord($FFFFFFFF);
    BufAttr.tlength := LongWord((UI_SFX_SAMPLE_RATE * 4) div 25);  // ~40ms target buffer
    BufAttr.prebuf := LongWord((UI_SFX_SAMPLE_RATE * 4) div 100);  // ~10ms prebuf trigger
    BufAttr.minreq := LongWord($FFFFFFFF);
    BufAttr.fragsize := LongWord($FFFFFFFF);

    FPaStream := FPaNew(nil, 'TeleBento', 1, nil, 'UI Sounds', @Spec, nil, @BufAttr, @ErrCode);
    if FPaStream = nil then
    begin
      FPaRetryAfterTick := GetTickCount64 + 10000;
      LogDiag('INFO', 'libpulse-simple connection failed (err=' + IntToStr(ErrCode) + '), falling back to CLI audio player');
      Exit;
    end;
    if not FLoggedBackend then
    begin
      FLoggedBackend := True;
      LogDiag('INFO', 'Linux UI audio active via libpulse-simple.so.0 (48kHz stereo)');
    end;
  end;

  if FPaWrite(FPaStream, @FPcmCache[AKind][0], PtrUInt(Length(FPcmCache[AKind]) * SizeOf(SmallInt)), @ErrCode) = 0 then
  begin
    FPaRetryAfterTick := 0;
    FPaLastUseTick := GetTickCount64;
    Result := True;
  end
  else
  begin
    ClosePaStream(False);
    FPaRetryAfterTick := GetTickCount64 + 10000;
    LogDiag('WARN', 'libpulse-simple write failed (err=' + IntToStr(ErrCode) + '), switching to CLI audio fallback');
  end;
end;

function TLinuxUiAudioThread.FindLinuxAudioBin(const ABinName: string): string;
const
  STD_DIRS: array[0..2] of string = ('/usr/bin/', '/bin/', '/usr/local/bin/');
var
  I: Integer;
begin
  Result := FindDefaultExecutablePath(ABinName);
  if (Result <> '') and FileExists(Result) then Exit;
  for I := 0 to High(STD_DIRS) do
    if FileExists(STD_DIRS[I] + ABinName) then
      Exit(STD_DIRS[I] + ABinName);
  Result := '';
end;

function TLinuxUiAudioThread.TryRunCliBackend(AMode: Integer; const AExePath, AWavPath: string): Boolean;
var
  Proc: TProcess;
  WaitMs: Integer;
begin
  Result := False;
  if (AExePath = '') or (not FileExists(AExePath)) then Exit;
  Proc := TProcess.Create(nil);
  try
    try
      Proc.Executable := AExePath;
      case AMode of
        1, 2: // pw-play, paplay
          Proc.Parameters.Add(AWavPath);
        3: // aplay -q -D default
          begin
            Proc.Parameters.Add('-q');
            Proc.Parameters.Add('-D');
            Proc.Parameters.Add('default');
            Proc.Parameters.Add(AWavPath);
          end;
        4: // aplay -q
          begin
            Proc.Parameters.Add('-q');
            Proc.Parameters.Add(AWavPath);
          end;
        5: // ffplay
          begin
            Proc.Parameters.Add('-nodisp');
            Proc.Parameters.Add('-autoexit');
            Proc.Parameters.Add('-loglevel');
            Proc.Parameters.Add('quiet');
            Proc.Parameters.Add(AWavPath);
          end;
        6: // sox play
          begin
            Proc.Parameters.Add('-q');
            Proc.Parameters.Add(AWavPath);
          end;
        else
          Exit;
      end;
      Proc.Options := [poNoConsole];
      SanitizeAppImageChildEnvironment(Proc);
      Proc.Execute;
      WaitMs := 0;
      while Proc.Running and (not Terminated) and (WaitMs < 2000) do
      begin
        Sleep(15);
        Inc(WaitMs, 15);
      end;
      if Proc.Running then
      begin
        try
          Proc.Terminate(0);
        except
        end;
        Exit(False);
      end;
      Result := (Proc.ExitStatus = 0);
    except
      Result := False;
    end;
  finally
    Proc.Free;
  end;
end;

function TLinuxUiAudioThread.PlayViaCliFallback(AKind: TUISoundKind): Boolean;
const
  MODE_BINS: array[1..6] of string = ('pw-play', 'paplay', 'aplay', 'aplay', 'ffplay', 'play');
var
  WavFile, CandExe: string;
  M: Integer;
begin
  Result := False;
  if FCliMode = 0 then
  begin
    if GetTickCount64 < FCliRetryAfterTick then Exit;
    FCliMode := -1;
  end;

  WavFile := EnsureUiSoundWavFile(AKind);
  if (WavFile = '') or (not FileExists(WavFile)) then Exit;

  if (FCliMode >= 1) and (FCliMode <= 6) then
  begin
    if TryRunCliBackend(FCliMode, FCliExe, WavFile) then
      Exit(True);
    // Cached player stopped working; re-probe once
    FCliMode := -1;
    FCliExe := '';
  end;

  for M := 1 to 6 do
  begin
    if Terminated then Exit;
    CandExe := FindLinuxAudioBin(MODE_BINS[M]);
    if CandExe = '' then Continue;
    if TryRunCliBackend(M, CandExe, WavFile) then
    begin
      FCliMode := M;
      FCliExe := CandExe;
      if not FLoggedBackend then
      begin
        FLoggedBackend := True;
        LogDiag('INFO', 'Linux UI audio active via CLI player: ' + CandExe + ' (mode ' + IntToStr(M) + ')');
      end;
      Exit(True);
    end;
  end;

  FCliMode := 0;
  FCliRetryAfterTick := GetTickCount64 + 10000;
  if not FLoggedBackend then
  begin
    FLoggedBackend := True;
    LogDiag('WARN', 'No working Linux UI audio backend found (tried libpulse-simple, pw-play, paplay, aplay, ffplay, play)');
  end;
end;

procedure TLinuxUiAudioThread.Execute;
var
  DoPlay, DoRelease: Boolean;
  KindToPlay: TUISoundKind;
begin
  while not Terminated do
  begin
    DoPlay := False;
    DoRelease := False;
    KindToPlay := uskNav;

    EnterCriticalSection(FCS);
    try
      if FHasPending then
      begin
        DoPlay := True;
        KindToPlay := FPendingKind;
        FHasPending := False;
      end;
      if FReleaseReq then
      begin
        DoRelease := True;
        FReleaseReq := False;
      end;
    finally
      LeaveCriticalSection(FCS);
    end;

    if DoPlay then
    begin
      if not PlayViaPulseSimple(KindToPlay) then
        PlayViaCliFallback(KindToPlay);
    end
    else
    begin
      if DoRelease or ((FPaStream <> nil) and (GetTickCount64 - FPaLastUseTick >= 4000)) then
        ClosePaStream(True);
      if FEvent <> nil then
        RTLEventWaitFor(FEvent, 250)
      else
        Sleep(15);
    end;
  end;

  ClosePaStream(False);
  if FPaLib <> NilHandle then
  begin
    UnloadLibrary(FPaLib);
    FPaLib := NilHandle;
  end;
end;
{$ENDIF}

procedure PlayUiSound(AKind: TUISoundKind; AEnabled: Boolean = True);
var
  NowTick: QWord;
  {$IFDEF WINDOWS}
  WavFile: string;
  WavW: WideString;
  {$ENDIF}
begin
  if not AEnabled then Exit;

  NowTick := GetTickCount64;
  if (AKind = uskNav) and (NowTick - GLastUiSoundTick < 42) then Exit;
  GLastUiSoundTick := NowTick;

  {$IFDEF WINDOWS}
  WavFile := EnsureUiSoundWavFile(AKind);
  if (WavFile = '') or (not FileExists(WavFile)) then Exit;
  try
    WavW := UTF8Decode(WavFile);
    WinPlaySoundW(PWideChar(WavW), 0, WIN_SND_FILENAME or WIN_SND_ASYNC or WIN_SND_NODEFAULT);
  except
  end;
  {$ELSE}
  try
    if GUnixAudioThread = nil then
      GUnixAudioThread := TLinuxUiAudioThread.CreateWorker;
    GUnixAudioThread.EnqueueSound(AKind);
  except
  end;
  {$ENDIF}
end;

finalization
  {$IFNDEF WINDOWS}
  if Assigned(GUnixAudioThread) then
  begin
    GUnixAudioThread.Terminate;
    GUnixAudioThread.WakeWorker;
    GUnixAudioThread.WaitFor;
    FreeAndNil(GUnixAudioThread);
  end;
  {$ENDIF}

end.
