{ ============================================================================
  uAudioControl.pas
  Cross-platform OS audio output switcher, master volume & mute control, and
  lightweight HTPC system telemetry (Network/IP, CPU load/temp, RAM, Gamepad
  battery) for PlayOnTV's collapsible right-side Quick Menu panel.

  Backends:
  - Linux: pactl (PipeWire-Pulse & PulseAudio, including live stream migration
    via move-sink-input so active PWAs switch outputs immediately), wpctl
    (WirePlumber fallback), and amixer (ALSA volume/mute fallback).
  - Windows: Native CoreAudio COM (IMMDeviceEnumerator, IAudioEndpointVolume,
    IPolicyConfig) via direct ole32.dll imports for instant (<1 ms) switching.
  ============================================================================ }
unit uAudioControl;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Process, FileUtil, Math,
  {$IFDEF WINDOWS}
  Windows,
  {$ENDIF}
  {$IFDEF UNIX}
  BaseUnix,
  {$ENDIF}
  uTypes, uSystemPower;

type
  TAudioOutputDevice = record
    Id: string;
    Name: string;
    DeviceType: string; // 'hdmi' | 'bluetooth' | 'headphones' | 'usb' | 'speaker'
    IsDefault: Boolean;
    Backend: string;    // 'pactl' | 'wpctl' | 'coreaudio' | 'amixer'
  end;
  TAudioOutputArray = array of TAudioOutputDevice;

  TAudioStatus = record
    VolumePercent: Integer; // 0..100
    Muted: Boolean;
    DefaultDeviceId: string;
    DefaultDeviceName: string;
    Backend: string;
    Available: Boolean;
  end;

  TQuickSystemInfo = record
    ClockText: string;
    DateText: string;
    NetworkConnected: Boolean;
    NetworkDetail: string;
    CpuLoadPercent: Integer;     // -1 if unavailable
    CpuTempC: Integer;           // -1 if unavailable
    MemoryUsedMB: Integer;       // -1 if unavailable
    MemoryTotalMB: Integer;      // -1 if unavailable
    GamepadConnected: Boolean;
    GamepadBatteryPct: Integer;  // -1 if unavailable
    ActiveAppTitle: string;
    AppVersion: string;
  end;

function QueryAudioState(out aStatus: TAudioStatus; out aDevices: TAudioOutputArray): Boolean;
function SetMasterVolumePercent(aPercent: Integer; const aBackendHint: string = ''): Boolean;
function ToggleMasterMute(const aBackendHint: string = ''): Boolean;
function SetDefaultAudioOutput(const aDeviceId, aBackendHint: string): Boolean;
function QueryQuickSystemInfo(
  aClock24h: Boolean;
  aGamepadConnected: Boolean;
  const aActiveAppTitle: string
): TQuickSystemInfo;

implementation

var
  GPrevCpuIdle: QWord = 0;
  GPrevCpuTotal: QWord = 0;
  GHasPrevCpuSample: Boolean = False;

function ClampInt(aVal, aMin, aMax: Integer): Integer;
begin
  if aVal < aMin then Result := aMin
  else if aVal > aMax then Result := aMax
  else Result := aVal;
end;

function ClassifyAudioDeviceType(const aId, aName: string): string;
var
  S: string;
begin
  S := LowerCase(aId + ' ' + aName);
  if (Pos('bluez', S) > 0) or (Pos('bluetooth', S) > 0) or (Pos('a2dp', S) > 0) or
     (Pos('airpod', S) > 0) or (Pos('buds', S) > 0) then
    Exit('bluetooth');
  if (Pos('hdmi', S) > 0) or (Pos('displayport', S) > 0) or (Pos('dp-', S) > 0) or
     (Pos('digital stereo (hdmi', S) > 0) or (Pos('tv', S) > 0) or (Pos('nvidia', S) > 0) then
    Exit('hdmi');
  if (Pos('headphone', S) > 0) or (Pos('headset', S) > 0) or (Pos('earphone', S) > 0) or
     (Pos('cuffie', S) > 0) or (Pos('casque', S) > 0) then
    Exit('headphones');
  if (Pos('usb', S) > 0) or (Pos('dac', S) > 0) or (Pos('scarlett', S) > 0) or
     (Pos('focusrite', S) > 0) or (Pos('behringer', S) > 0) then
    Exit('usb');
  Result := 'speaker';
end;

function IsSafeAudioId(const aId: string): Boolean;
var
  I: Integer;
  Ch: Char;
begin
  Result := False;
  if (Trim(aId) = '') or (Length(aId) > 256) then Exit;
  for I := 1 to Length(aId) do
  begin
    Ch := aId[I];
    if (Ord(Ch) < 32) or (Ord(Ch) = 127) then Exit;
  end;
  Result := True;
end;

function IsAllDigits(const S: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if S = '' then Exit;
  for I := 1 to Length(S) do
    if not (S[I] in ['0'..'9']) then Exit;
  Result := True;
end;

{$IFNDEF WINDOWS}
// Runs an external Linux CLI tool safely (discrete argv parameters, sanitized AppImage
// environment, and forced LC_ALL=C so tool output is always locale-independent).
function RunLinuxCmdCapture(
  const aExeName: string;
  const aArgs: array of string;
  out aStdOut: string;
  aTimeoutMs: Integer = 2200
): Boolean;
var
  ExePath, Entry, Key: string;
  Proc: TProcess;
  Buf: array[0..4095] of Byte;
  Mem: TMemoryStream;
  N, I, EqPos: Integer;
  StartTick: QWord;
  HasEnv: Boolean;
begin
  Result := False;
  aStdOut := '';
  ExePath := FindDefaultExecutablePath(aExeName);
  if ExePath = '' then Exit;

  Proc := TProcess.Create(nil);
  Mem := TMemoryStream.Create;
  try
    Proc.Executable := ExePath;
    for I := Low(aArgs) to High(aArgs) do
      Proc.Parameters.Add(aArgs[I]);
    Proc.Options := [poUsePipes, poNoConsole, poStderrToOutPut];

    SanitizeAppImageChildEnvironment(Proc);
    HasEnv := Proc.Environment.Count > 0;
    if not HasEnv then
    begin
      for I := 1 to GetEnvironmentVariableCount do
        Proc.Environment.Add(GetEnvironmentString(I));
    end;

    // Strip locale overrides and force C locale so pactl/wpctl/amixer parse reliably everywhere
    for I := Proc.Environment.Count - 1 downto 0 do
    begin
      Entry := Proc.Environment[I];
      EqPos := Pos('=', Entry);
      if EqPos > 1 then
      begin
        Key := Copy(Entry, 1, EqPos - 1);
        if (Key = 'LC_ALL') or (Key = 'LANG') or (Key = 'LANGUAGE') or (Key = 'LC_MESSAGES') then
          Proc.Environment.Delete(I);
      end;
    end;
    Proc.Environment.Add('LC_ALL=C');

    try
      Proc.Execute;
      StartTick := GetTickCount64;
      while Proc.Running do
      begin
        while Proc.Output.NumBytesAvailable > 0 do
        begin
          N := Proc.Output.Read(Buf, SizeOf(Buf));
          if N > 0 then Mem.WriteBuffer(Buf, N) else Break;
        end;
        if (GetTickCount64 - StartTick) > QWord(aTimeoutMs) then
        begin
          Proc.Terminate(1);
          Exit(False);
        end;
        Sleep(8);
      end;
      while Proc.Output.NumBytesAvailable > 0 do
      begin
        N := Proc.Output.Read(Buf, SizeOf(Buf));
        if N > 0 then Mem.WriteBuffer(Buf, N) else Break;
      end;
      if Mem.Size > 0 then
      begin
        SetLength(aStdOut, Mem.Size);
        Mem.Position := 0;
        Mem.ReadBuffer(aStdOut[1], Mem.Size);
      end;
      Result := (Proc.ExitStatus = 0);
    except
      Result := False;
    end;
  finally
    Mem.Free;
    Proc.Free;
  end;
end;

function ParseFirstPercentToken(const aLine: string; out aPct: Integer): Boolean;
var
  PctPos, StartIdx: Integer;
  NumStr: string;
begin
  Result := False;
  aPct := 0;
  PctPos := Pos('%', aLine);
  if PctPos <= 1 then Exit;
  StartIdx := PctPos - 1;
  while (StartIdx >= 1) and (aLine[StartIdx] in ['0'..'9']) do
    Dec(StartIdx);
  NumStr := Copy(aLine, StartIdx + 1, PctPos - StartIdx - 1);
  if NumStr = '' then Exit;
  aPct := ClampInt(StrToIntDef(NumStr, 0), 0, 100);
  Result := True;
end;

function QueryLinuxPactlState(out aStatus: TAudioStatus; out aDevices: TAudioOutputArray): Boolean;
var
  OutDefault, OutList, Line, Trimmed, DefaultSink: string;
  SL: TStringList;
  I, CurIdx, PctVal, ColonPos: Integer;
  CurName, CurDesc, CurPort: string;
  CurVol: Integer;
  CurMuted, InSink: Boolean;

  procedure FlushCurrentSink;
  var
    Friendly: string;
    Idx: Integer;
  begin
    if (not InSink) or (CurName = '') then Exit;
    Friendly := Trim(CurDesc);
    if Friendly = '' then Friendly := CurName;
    Idx := Length(aDevices);
    SetLength(aDevices, Idx + 1);
    aDevices[Idx].Id := CurName;
    aDevices[Idx].Name := Friendly;
    aDevices[Idx].DeviceType := ClassifyAudioDeviceType(CurName + ' ' + CurPort, Friendly);
    aDevices[Idx].IsDefault := (DefaultSink <> '') and (CurName = DefaultSink);
    aDevices[Idx].Backend := 'pactl';
    if aDevices[Idx].IsDefault or (Length(aDevices) = 1) then
    begin
      aStatus.VolumePercent := CurVol;
      aStatus.Muted := CurMuted;
      aStatus.DefaultDeviceId := CurName;
      aStatus.DefaultDeviceName := Friendly;
    end;
  end;

begin
  Result := False;
  SetLength(aDevices, 0);
  if FindDefaultExecutablePath('pactl') = '' then Exit;

  DefaultSink := '';
  if RunLinuxCmdCapture('pactl', ['get-default-sink'], OutDefault, 1500) then
    DefaultSink := Trim(OutDefault);

  if not RunLinuxCmdCapture('pactl', ['list', 'sinks'], OutList, 2200) then
    Exit;

  SL := TStringList.Create;
  try
    SL.Text := OutList;
    InSink := False;
    CurName := '';
    CurDesc := '';
    CurPort := '';
    CurVol := 50;
    CurMuted := False;

    for I := 0 to SL.Count - 1 do
    begin
      Line := SL[I];
      Trimmed := Trim(Line);
      if Pos('Sink #', Trimmed) = 1 then
      begin
        FlushCurrentSink;
        InSink := True;
        CurName := '';
        CurDesc := '';
        CurPort := '';
        CurVol := 50;
        CurMuted := False;
        Continue;
      end;
      if not InSink then Continue;

      if Pos('Name:', Trimmed) = 1 then
        CurName := Trim(Copy(Trimmed, 6, Length(Trimmed)))
      else if Pos('Description:', Trimmed) = 1 then
        CurDesc := Trim(Copy(Trimmed, 13, Length(Trimmed)))
      else if Pos('Active Port:', Trimmed) = 1 then
        CurPort := Trim(Copy(Trimmed, 13, Length(Trimmed)))
      else if Pos('Mute:', Trimmed) = 1 then
        CurMuted := LowerCase(Trim(Copy(Trimmed, 6, Length(Trimmed)))) = 'yes'
      else if Pos('Volume:', Trimmed) = 1 then
      begin
        if ParseFirstPercentToken(Trimmed, PctVal) then
          CurVol := PctVal;
      end;
    end;
    FlushCurrentSink;
  finally
    SL.Free;
  end;

  if Length(aDevices) = 0 then Exit;

  // Ensure exactly one default is marked even if get-default-sink was unavailable
  CurIdx := -1;
  for I := 0 to High(aDevices) do
    if aDevices[I].IsDefault then
    begin
      CurIdx := I;
      Break;
    end;
  if CurIdx < 0 then
  begin
    aDevices[0].IsDefault := True;
    aStatus.DefaultDeviceId := aDevices[0].Id;
    aStatus.DefaultDeviceName := aDevices[0].Name;
  end;

  // Suppress unused variable warning
  ColonPos := Length(aDevices);
  if ColonPos < 0 then Exit;

  aStatus.Backend := 'pactl';
  aStatus.Available := True;
  Result := True;
end;

function QueryLinuxWpctlState(out aStatus: TAudioStatus; out aDevices: TAudioOutputArray): Boolean;
var
  OutStatus, OutVol, Line, Clean, IdPart, NamePart, VolStr: string;
  SL: TStringList;
  I, DotPos, BrkPos, Idx: Integer;
  InAudio, InSinks, IsDef: Boolean;
  FmtDot: TFormatSettings;
  VolFloat: Double;
begin
  Result := False;
  SetLength(aDevices, 0);
  if FindDefaultExecutablePath('wpctl') = '' then Exit;
  if not RunLinuxCmdCapture('wpctl', ['status'], OutStatus, 2200) then Exit;

  SL := TStringList.Create;
  try
    SL.Text := OutStatus;
    InAudio := False;
    InSinks := False;

    for I := 0 to SL.Count - 1 do
    begin
      Line := SL[I];
      Clean := Trim(Line);
      if Clean = 'Audio' then
      begin
        InAudio := True;
        InSinks := False;
        Continue;
      end;
      if (Clean = 'Video') or (Clean = 'Settings') then
      begin
        InAudio := False;
        InSinks := False;
        Continue;
      end;
      if not InAudio then Continue;

      if Pos('Sinks:', Clean) > 0 then
      begin
        InSinks := True;
        Continue;
      end;
      if InSinks and ((Pos('Sources:', Clean) > 0) or (Pos('Streams:', Clean) > 0) or
         (Pos('Filters:', Clean) > 0) or (Pos('Endpoints:', Clean) > 0)) then
      begin
        InSinks := False;
        Continue;
      end;
      if not InSinks then Continue;

      // Strip leading tree drawing characters (ASCII or UTF-8 box drawing bytes)
      IsDef := Pos('*', Line) > 0;
      DotPos := Pos('.', Line);
      if DotPos <= 1 then Continue;

      // Walk backwards from '.' to extract numeric WirePlumber node ID
      Idx := DotPos - 1;
      while (Idx >= 1) and (Line[Idx] in ['0'..'9']) do
        Dec(Idx);
      IdPart := Copy(Line, Idx + 1, DotPos - Idx - 1);
      if not IsAllDigits(IdPart) then Continue;

      NamePart := Trim(Copy(Line, DotPos + 1, Length(Line)));
      BrkPos := Pos('[vol:', NamePart);
      if BrkPos > 0 then
        NamePart := Trim(Copy(NamePart, 1, BrkPos - 1));
      if NamePart = '' then NamePart := 'Audio Output #' + IdPart;

      Idx := Length(aDevices);
      SetLength(aDevices, Idx + 1);
      aDevices[Idx].Id := IdPart;
      aDevices[Idx].Name := NamePart;
      aDevices[Idx].DeviceType := ClassifyAudioDeviceType(IdPart, NamePart);
      aDevices[Idx].IsDefault := IsDef;
      aDevices[Idx].Backend := 'wpctl';
      if IsDef then
      begin
        aStatus.DefaultDeviceId := IdPart;
        aStatus.DefaultDeviceName := NamePart;
      end;
    end;
  finally
    SL.Free;
  end;

  if Length(aDevices) = 0 then Exit;

  if RunLinuxCmdCapture('wpctl', ['get-volume', '@DEFAULT_AUDIO_SINK@'], OutVol, 1500) then
  begin
    aStatus.Muted := Pos('MUTED', UpperCase(OutVol)) > 0;
    VolStr := Trim(OutVol);
    if Pos('Volume:', VolStr) = 1 then
      VolStr := Trim(Copy(VolStr, 8, Length(VolStr)));
    BrkPos := Pos(' ', VolStr);
    if BrkPos > 0 then
      VolStr := Trim(Copy(VolStr, 1, BrkPos - 1));
    FmtDot := DefaultFormatSettings;
    FmtDot.DecimalSeparator := '.';
    VolFloat := StrToFloatDef(VolStr, 0.5, FmtDot);
    aStatus.VolumePercent := ClampInt(Round(VolFloat * 100.0), 0, 100);
  end
  else
  begin
    aStatus.VolumePercent := 50;
    aStatus.Muted := False;
  end;

  aStatus.Backend := 'wpctl';
  aStatus.Available := True;
  Result := True;
end;

function QueryLinuxAmixerState(out aStatus: TAudioStatus; out aDevices: TAudioOutputArray): Boolean;
var
  OutStr: string;
  PctVal: Integer;
begin
  Result := False;
  SetLength(aDevices, 0);
  if FindDefaultExecutablePath('amixer') = '' then Exit;
  if not RunLinuxCmdCapture('amixer', ['get', 'Master'], OutStr, 1500) then Exit;
  if not ParseFirstPercentToken(OutStr, PctVal) then Exit;

  aStatus.VolumePercent := PctVal;
  aStatus.Muted := Pos('[off]', LowerCase(OutStr)) > 0;
  aStatus.DefaultDeviceId := 'Master';
  aStatus.DefaultDeviceName := 'ALSA Master';
  aStatus.Backend := 'amixer';
  aStatus.Available := True;

  SetLength(aDevices, 1);
  aDevices[0].Id := 'Master';
  aDevices[0].Name := 'ALSA Master';
  aDevices[0].DeviceType := 'speaker';
  aDevices[0].IsDefault := True;
  aDevices[0].Backend := 'amixer';
  Result := True;
end;

procedure MoveActivePactlStreamsToSink(const aSinkId: string);
var
  OutInputs, Line, StreamId: string;
  SL: TStringList;
  I, TabPos: Integer;
  DummyOut: string;
begin
  if not RunLinuxCmdCapture('pactl', ['list', 'short', 'sink-inputs'], OutInputs, 1200) then Exit;
  SL := TStringList.Create;
  try
    SL.Text := OutInputs;
    for I := 0 to SL.Count - 1 do
    begin
      Line := Trim(SL[I]);
      if Line = '' then Continue;
      TabPos := Pos(#9, Line);
      if TabPos <= 1 then TabPos := Pos(' ', Line);
      if TabPos > 1 then
        StreamId := Trim(Copy(Line, 1, TabPos - 1))
      else
        StreamId := Line;
      if IsAllDigits(StreamId) then
        RunLinuxCmdCapture('pactl', ['move-sink-input', StreamId, aSinkId], DummyOut, 1000);
    end;
  finally
    SL.Free;
  end;
end;

function QueryLinuxCpuLoadPercent: Integer;
var
  SL: TStringList;
  Parts: TStringList;
  Line, Tok: string;
  I: Integer;
  IdleNow, TotalNow, DiffIdle, DiffTotal, ValQ: QWord;
  LoadAvg: Double;
  FmtDot: TFormatSettings;
begin
  Result := -1;
  if not FileExists('/proc/stat') then Exit;
  SL := TStringList.Create;
  Parts := TStringList.Create;
  try
    try
      SL.LoadFromFile('/proc/stat');
      if SL.Count = 0 then Exit;
      Line := Trim(SL[0]);
      if Pos('cpu ', Line) <> 1 then Exit;
      Parts.Delimiter := ' ';
      Parts.StrictDelimiter := False;
      Parts.DelimitedText := Line;
      IdleNow := 0;
      TotalNow := 0;
      for I := 1 to Parts.Count - 1 do
      begin
        Tok := Trim(Parts[I]);
        if Tok = '' then Continue;
        ValQ := StrToQWordDef(Tok, 0);
        TotalNow := TotalNow + ValQ;
        if (I = 4) or (I = 5) then
          IdleNow := IdleNow + ValQ;
      end;

      if GHasPrevCpuSample and (TotalNow > GPrevCpuTotal) then
      begin
        DiffTotal := TotalNow - GPrevCpuTotal;
        if IdleNow >= GPrevCpuIdle then
          DiffIdle := IdleNow - GPrevCpuIdle
        else
          DiffIdle := 0;
        if DiffTotal > 0 then
          Result := ClampInt(Round(((DiffTotal - DiffIdle) * 100.0) / DiffTotal), 0, 100);
      end
      else if FileExists('/proc/loadavg') then
      begin
        SL.LoadFromFile('/proc/loadavg');
        if SL.Count > 0 then
        begin
          Parts.DelimitedText := Trim(SL[0]);
          if Parts.Count > 0 then
          begin
            FmtDot := DefaultFormatSettings;
            FmtDot.DecimalSeparator := '.';
            LoadAvg := StrToFloatDef(Parts[0], 0.0, FmtDot);
            Result := ClampInt(Round((LoadAvg * 100.0) / Max(1, Integer(System.CPUCount))), 0, 100);
          end;
        end;
      end;
      GPrevCpuIdle := IdleNow;
      GPrevCpuTotal := TotalNow;
      GHasPrevCpuSample := True;
    except
      Result := -1;
    end;
  finally
    Parts.Free;
    SL.Free;
  end;
end;

function QueryLinuxCpuTempC: Integer;
var
  SR: TSearchRec;
  ZoneDir, TypeStr, TempStr: string;
  SL: TStringList;
  RawVal, TempC, FallbackTemp: Integer;
begin
  Result := -1;
  FallbackTemp := -1;
  if not DirectoryExists('/sys/class/thermal') then Exit;
  SL := TStringList.Create;
  try
    if FindFirst('/sys/class/thermal/thermal_zone*', faDirectory, SR) = 0 then
    try
      repeat
        if (SR.Name = '.') or (SR.Name = '..') then Continue;
        ZoneDir := '/sys/class/thermal/' + SR.Name + '/';
        if not FileExists(ZoneDir + 'temp') then Continue;
        try
          SL.LoadFromFile(ZoneDir + 'temp');
          if SL.Count = 0 then Continue;
          TempStr := Trim(SL[0]);
          RawVal := StrToIntDef(TempStr, 0);
          if RawVal > 1000 then TempC := RawVal div 1000
          else TempC := RawVal;
          if (TempC < 10) or (TempC > 115) then Continue;

          TypeStr := '';
          if FileExists(ZoneDir + 'type') then
          begin
            SL.LoadFromFile(ZoneDir + 'type');
            if SL.Count > 0 then TypeStr := LowerCase(Trim(SL[0]));
          end;
          if (Pos('x86_pkg', TypeStr) > 0) or (Pos('cpu', TypeStr) > 0) or
             (Pos('core', TypeStr) > 0) or (Pos('k10temp', TypeStr) > 0) or
             (Pos('soc', TypeStr) > 0) or (Pos('tctl', TypeStr) > 0) then
            Exit(TempC);
          if FallbackTemp < 0 then
            FallbackTemp := TempC;
        except
          // Ignore unreadable thermal zone
        end;
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  finally
    SL.Free;
  end;
  Result := FallbackTemp;
end;

procedure QueryLinuxMemoryMB(out aUsedMB, aTotalMB: Integer);
var
  SL: TStringList;
  I: Integer;
  Line: string;
  TotalKB, AvailKB, FreeKB: Int64;

  function ExtractKB(const S: string): Int64;
  var
    P: Integer;
    NumStr: string;
  begin
    Result := 0;
    P := Pos(':', S);
    if P <= 0 then Exit;
    NumStr := '';
    Inc(P);
    while (P <= Length(S)) and (not (S[P] in ['0'..'9'])) do Inc(P);
    while (P <= Length(S)) and (S[P] in ['0'..'9']) do
    begin
      NumStr := NumStr + S[P];
      Inc(P);
    end;
    Result := StrToInt64Def(NumStr, 0);
  end;

begin
  aUsedMB := -1;
  aTotalMB := -1;
  if not FileExists('/proc/meminfo') then Exit;
  TotalKB := 0;
  AvailKB := -1;
  FreeKB := 0;
  SL := TStringList.Create;
  try
    try
      SL.LoadFromFile('/proc/meminfo');
      for I := 0 to SL.Count - 1 do
      begin
        Line := SL[I];
        if Pos('MemTotal:', Line) = 1 then TotalKB := ExtractKB(Line)
        else if Pos('MemAvailable:', Line) = 1 then AvailKB := ExtractKB(Line)
        else if Pos('MemFree:', Line) = 1 then FreeKB := ExtractKB(Line);
      end;
      if TotalKB > 0 then
      begin
        if AvailKB < 0 then AvailKB := FreeKB;
        aTotalMB := TotalKB div 1024;
        aUsedMB := ClampInt((TotalKB - AvailKB) div 1024, 0, aTotalMB);
      end;
    except
      aUsedMB := -1;
      aTotalMB := -1;
    end;
  finally
    SL.Free;
  end;
end;

function QueryLinuxGamepadBatteryPct: Integer;
var
  SR: TSearchRec;
  DevDir, LowName, ScopeStr: string;
  SL: TStringList;
  Cap: Integer;
  IsPadSupply: Boolean;
begin
  Result := -1;
  if not DirectoryExists('/sys/class/power_supply') then Exit;
  SL := TStringList.Create;
  try
    if FindFirst('/sys/class/power_supply/*', faDirectory, SR) = 0 then
    try
      repeat
        if (SR.Name = '.') or (SR.Name = '..') then Continue;
        LowName := LowerCase(SR.Name);
        DevDir := '/sys/class/power_supply/' + SR.Name + '/';
        if not FileExists(DevDir + 'capacity') then Continue;

        IsPadSupply :=
          (Pos('sony', LowName) > 0) or (Pos('dualshock', LowName) > 0) or
          (Pos('dualsense', LowName) > 0) or (Pos('ps-controller', LowName) > 0) or
          (Pos('xbox', LowName) > 0) or (Pos('xpad', LowName) > 0) or
          (Pos('nintendo', LowName) > 0) or (Pos('procon', LowName) > 0) or
          (Pos('gamepad', LowName) > 0) or (Pos('joystick', LowName) > 0) or
          (Pos('hid-', LowName) > 0);

        if (not IsPadSupply) and FileExists(DevDir + 'scope') then
        begin
          try
            SL.LoadFromFile(DevDir + 'scope');
            if SL.Count > 0 then
            begin
              ScopeStr := LowerCase(Trim(SL[0]));
              IsPadSupply := (ScopeStr = 'device');
            end;
          except
            IsPadSupply := False;
          end;
        end;

        if IsPadSupply then
        begin
          try
            SL.LoadFromFile(DevDir + 'capacity');
            if SL.Count > 0 then
            begin
              Cap := StrToIntDef(Trim(SL[0]), -1);
              if (Cap >= 0) and (Cap <= 100) then
                Exit(Cap);
            end;
          except
            // Ignore unreadable supply
          end;
        end;
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  finally
    SL.Free;
  end;
end;

function QueryLinuxNetworkDetail: string;
var
  OutStr, Line, Iface, Addr, SlashPart: string;
  SL, Parts: TStringList;
  I, SlashPos: Integer;
begin
  Result := '';
  if not RunLinuxCmdCapture('ip', ['-o', '-4', 'addr', 'show', 'up', 'scope', 'global'], OutStr, 1000) then
    Exit;
  SL := TStringList.Create;
  Parts := TStringList.Create;
  try
    SL.Text := OutStr;
    Parts.Delimiter := ' ';
    Parts.StrictDelimiter := False;
    for I := 0 to SL.Count - 1 do
    begin
      Line := Trim(SL[I]);
      if Line = '' then Continue;
      Parts.DelimitedText := Line;
      if Parts.Count < 4 then Continue;
      Iface := LowerCase(Parts[1]);
      if (Pos('docker', Iface) = 1) or (Pos('br-', Iface) = 1) or
         (Pos('virbr', Iface) = 1) or (Pos('veth', Iface) = 1) then
        Continue;
      Addr := Parts[3];
      SlashPos := Pos('/', Addr);
      if SlashPos > 1 then
        SlashPart := Copy(Addr, 1, SlashPos - 1)
      else
        SlashPart := Addr;
      if (Pos('wl', Iface) = 1) or (Pos('wifi', Iface) > 0) then
        Exit('Wi-Fi · ' + SlashPart)
      else
        Exit('LAN · ' + SlashPart);
    end;
  finally
    Parts.Free;
    SL.Free;
  end;
end;
{$ELSE}
const
  COINIT_APARTMENTTHREADED = $2;
  CLSCTX_ALL_WIN = $17;
  E_DATAFLOW_RENDER = 0;
  E_ROLE_CONSOLE = 0;
  E_ROLE_MULTIMEDIA = 1;
  E_ROLE_COMMUNICATIONS = 2;
  DEVICE_STATE_ACTIVE_WIN = $00000001;
  STGM_READ_WIN = $00000000;
  VT_LPWSTR_WIN = 31;

  CLSID_MMDeviceEnumerator_Win: TGUID = '{BCDE0395-E52F-467C-8E3D-C4579291692E}';
  IID_IMMDeviceEnumerator_Win: TGUID  = '{A95664D2-9614-4F35-A746-DE8DB63617E6}';
  IID_IAudioEndpointVolume_Win: TGUID = '{5CDF2C82-841E-4546-9722-0CF74078229A}';
  CLSID_PolicyConfig_Win: TGUID       = '{870AF99C-171D-4F9E-AF0D-E63DF40C2BC9}';
  IID_IPolicyConfig_Win: TGUID        = '{F8679F50-850A-41CF-9C72-430F290290C8}';
  FMTID_Device_FriendlyName: TGUID    = '{A45C254E-DF1C-4EFD-8020-67D146A850E0}';

type
  TWinPropertyKey = packed record
    fmtid: TGUID;
    pid: DWORD;
  end;

  TWinPropVariant = packed record
    vt: Word;
    wReserved1: Word;
    wReserved2: Word;
    wReserved3: Word;
    pwszVal: PWideChar;
    pad: QWord;
  end;

  IWinPropertyStore = interface(IUnknown)
    ['{886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99}']
    function GetCount(out cProps: DWORD): HResult; stdcall;
    function GetAt(iProp: DWORD; out pkey: TWinPropertyKey): HResult; stdcall;
    function GetValue(const key: TWinPropertyKey; out pv: TWinPropVariant): HResult; stdcall;
  end;

  IWinMMDevice = interface(IUnknown)
    ['{D666063F-1587-4E43-81F1-B948E807363F}']
    function Activate(const iid: TGUID; dwClsCtx: DWORD; pActivationParams: Pointer; out ppInterface: Pointer): HResult; stdcall;
    function OpenPropertyStore(stgmAccess: DWORD; out ppProperties: IWinPropertyStore): HResult; stdcall;
    function GetId(out ppstrId: PWideChar): HResult; stdcall;
    function GetState(out pdwState: DWORD): HResult; stdcall;
  end;

  IWinMMDeviceCollection = interface(IUnknown)
    ['{0BD7A1BE-7A1A-44DB-8397-CC5392387B5E}']
    function GetCount(out pcDevices: UINT): HResult; stdcall;
    function Item(nDevice: UINT; out ppDevice: IWinMMDevice): HResult; stdcall;
  end;

  IWinMMDeviceEnumerator = interface(IUnknown)
    ['{A95664D2-9614-4F35-A746-DE8DB63617E6}']
    function EnumAudioEndpoints(dataFlow: LongWord; dwStateMask: DWORD; out ppDevices: IWinMMDeviceCollection): HResult; stdcall;
    function GetDefaultAudioEndpoint(dataFlow: LongWord; role: LongWord; out ppEndpoint: IWinMMDevice): HResult; stdcall;
    function GetDevice(pwstrId: PWideChar; out ppDevice: IWinMMDevice): HResult; stdcall;
  end;

  IWinAudioEndpointVolume = interface(IUnknown)
    ['{5CDF2C82-841E-4546-9722-0CF74078229A}']
    function RegisterControlChangeNotify(pNotify: Pointer): HResult; stdcall;
    function UnregisterControlChangeNotify(pNotify: Pointer): HResult; stdcall;
    function GetChannelCount(out pnChannelCount: UINT): HResult; stdcall;
    function SetMasterVolumeLevel(fLevelDB: Single; pguidEventContext: PGUID): HResult; stdcall;
    function SetMasterVolumeLevelScalar(fLevel: Single; pguidEventContext: PGUID): HResult; stdcall;
    function GetMasterVolumeLevel(out pfLevelDB: Single): HResult; stdcall;
    function GetMasterVolumeLevelScalar(out pfLevel: Single): HResult; stdcall;
    function SetChannelVolumeLevel(nChannel: UINT; fLevelDB: Single; pguidEventContext: PGUID): HResult; stdcall;
    function SetChannelVolumeLevelScalar(nChannel: UINT; fLevel: Single; pguidEventContext: PGUID): HResult; stdcall;
    function GetChannelVolumeLevel(nChannel: UINT; out pfLevelDB: Single): HResult; stdcall;
    function GetChannelVolumeLevelScalar(nChannel: UINT; out pfLevel: Single): HResult; stdcall;
    function SetMute(bMute: LongBool; pguidEventContext: PGUID): HResult; stdcall;
    function GetMute(out pbMute: LongBool): HResult; stdcall;
  end;

  IWinPolicyConfig = interface(IUnknown)
    ['{F8679F50-850A-41CF-9C72-430F290290C8}']
    function GetMixFormat(wszDeviceId: PWideChar; out ppFormat: Pointer): HResult; stdcall;
    function GetDeviceFormat(wszDeviceId: PWideChar; bDefault: LongInt; out ppFormat: Pointer): HResult; stdcall;
    function ResetDeviceFormat(wszDeviceId: PWideChar): HResult; stdcall;
    function SetDeviceFormat(wszDeviceId: PWideChar; pEndpointFormat, pMixFormat: Pointer): HResult; stdcall;
    function GetProcessingPeriod(wszDeviceId: PWideChar; bDefault: LongInt; pmftDefault, pmftMin: Pointer): HResult; stdcall;
    function SetProcessingPeriod(wszDeviceId: PWideChar; pmftPeriod: Pointer): HResult; stdcall;
    function GetShareMode(wszDeviceId: PWideChar; pMode: Pointer): HResult; stdcall;
    function SetShareMode(wszDeviceId: PWideChar; pMode: Pointer): HResult; stdcall;
    function GetPropertyValue(wszDeviceId: PWideChar; const key: TWinPropertyKey; out pv: TWinPropVariant): HResult; stdcall;
    function SetPropertyValue(wszDeviceId: PWideChar; const key: TWinPropertyKey; const pv: TWinPropVariant): HResult; stdcall;
    function SetDefaultEndpoint(wszDeviceId: PWideChar; role: LongWord): HResult; stdcall;
  end;

  TWinMemoryStatusEx = record
    dwLength: DWORD;
    dwMemoryLoad: DWORD;
    ullTotalPhys: QWord;
    ullAvailPhys: QWord;
    ullTotalPageFile: QWord;
    ullAvailPageFile: QWord;
    ullTotalVirtual: QWord;
    ullAvailVirtual: QWord;
    ullAvailExtendedVirtual: QWord;
  end;

  TXInputBatteryInfo = packed record
    BatteryType: Byte;
    BatteryLevel: Byte;
  end;
  TXInputGetBatteryInfoFn = function(dwUserIndex: DWORD; devType: Byte; out pBatteryInfo: TXInputBatteryInfo): DWORD; stdcall;

function WinCoInitializeEx(pvReserved: Pointer; dwCoInit: DWORD): HResult; stdcall; external 'ole32.dll' name 'CoInitializeEx';
procedure WinCoUninitialize; stdcall; external 'ole32.dll' name 'CoUninitialize';
function WinCoCreateInstance(const rclsid: TGUID; pUnkOuter: IUnknown; dwClsContext: DWORD; const riid: TGUID; out pv): HResult; stdcall; external 'ole32.dll' name 'CoCreateInstance';
procedure WinCoTaskMemFree(pv: Pointer); stdcall; external 'ole32.dll' name 'CoTaskMemFree';
function WinPropVariantClear(var pvar: TWinPropVariant): HResult; stdcall; external 'ole32.dll' name 'PropVariantClear';
function WinGlobalMemoryStatusEx(var lpBuffer: TWinMemoryStatusEx): LongBool; stdcall; external 'kernel32.dll' name 'GlobalMemoryStatusEx';
function WinGetSystemTimes(out lpIdleTime, lpKernelTime, lpUserTime: TFileTime): LongBool; stdcall; external 'kernel32.dll' name 'GetSystemTimes';

var
  GXInputBattLib: HMODULE = 0;
  GXInputBattFn: TXInputGetBatteryInfoFn = nil;
  GXInputBattTried: Boolean = False;

function GetWinDeviceFriendlyName(aDev: IWinMMDevice): string;
var
  Store: IWinPropertyStore;
  PKey: TWinPropertyKey;
  PV: TWinPropVariant;
begin
  Result := '';
  if not Assigned(aDev) then Exit;
  Store := nil;
  if Succeeded(aDev.OpenPropertyStore(STGM_READ_WIN, Store)) and Assigned(Store) then
  begin
    PKey.fmtid := FMTID_Device_FriendlyName;
    PKey.pid := 14;
    FillChar(PV, SizeOf(PV), 0);
    if Succeeded(Store.GetValue(PKey, PV)) then
    begin
      try
        if (PV.vt = VT_LPWSTR_WIN) and (PV.pwszVal <> nil) then
          Result := Trim(UTF8Encode(WideString(PV.pwszVal)));
      finally
        WinPropVariantClear(PV);
      end;
    end;
  end;
end;

function QueryWinCoreAudioState(out aStatus: TAudioStatus; out aDevices: TAudioOutputArray): Boolean;
var
  InitHr: HResult;
  ShouldUninit: Boolean;
  EnumObj: IWinMMDeviceEnumerator;
  DefDev, DevItem: IWinMMDevice;
  ColObj: IWinMMDeviceCollection;
  EpVolPtr: Pointer;
  EpVol: IWinAudioEndpointVolume;
  Cnt, I: UINT;
  RawId: PWideChar;
  DefId, DevId, Friendly: string;
  VolScalar: Single;
  IsMuted: LongBool;
  Idx: Integer;
begin
  Result := False;
  SetLength(aDevices, 0);
  InitHr := WinCoInitializeEx(nil, COINIT_APARTMENTTHREADED);
  ShouldUninit := (InitHr = S_OK) or (InitHr = S_FALSE);
  try
    try
      EnumObj := nil;
      if not Succeeded(WinCoCreateInstance(CLSID_MMDeviceEnumerator_Win, nil, CLSCTX_ALL_WIN, IID_IMMDeviceEnumerator_Win, EnumObj)) then
        Exit;
      if not Assigned(EnumObj) then Exit;

      DefId := '';
      DefDev := nil;
      if Succeeded(EnumObj.GetDefaultAudioEndpoint(E_DATAFLOW_RENDER, E_ROLE_CONSOLE, DefDev)) and Assigned(DefDev) then
      begin
        RawId := nil;
        if Succeeded(DefDev.GetId(RawId)) and (RawId <> nil) then
        begin
          DefId := UTF8Encode(WideString(RawId));
          WinCoTaskMemFree(RawId);
        end;
        EpVol := nil;
        EpVolPtr := nil;
        if Succeeded(DefDev.Activate(IID_IAudioEndpointVolume_Win, CLSCTX_ALL_WIN, nil, EpVolPtr)) and (EpVolPtr <> nil) then
        begin
          Pointer(EpVol) := EpVolPtr;
          VolScalar := 0.5;
          if Succeeded(EpVol.GetMasterVolumeLevelScalar(VolScalar)) then
            aStatus.VolumePercent := ClampInt(Round(VolScalar * 100.0), 0, 100);
          IsMuted := False;
          if Succeeded(EpVol.GetMute(IsMuted)) then
            aStatus.Muted := IsMuted;
          aStatus.Available := True;
          EpVol := nil;
        end;
        aStatus.DefaultDeviceId := DefId;
        aStatus.DefaultDeviceName := GetWinDeviceFriendlyName(DefDev);
      end;

      ColObj := nil;
      if Succeeded(EnumObj.EnumAudioEndpoints(E_DATAFLOW_RENDER, DEVICE_STATE_ACTIVE_WIN, ColObj)) and Assigned(ColObj) then
      begin
        Cnt := 0;
        if Succeeded(ColObj.GetCount(Cnt)) and (Cnt > 0) then
        begin
          for I := 0 to Cnt - 1 do
          begin
            DevItem := nil;
            if not Succeeded(ColObj.Item(I, DevItem)) or (not Assigned(DevItem)) then Continue;
            RawId := nil;
            DevId := '';
            if Succeeded(DevItem.GetId(RawId)) and (RawId <> nil) then
            begin
              DevId := UTF8Encode(WideString(RawId));
              WinCoTaskMemFree(RawId);
            end;
            if DevId = '' then Continue;
            Friendly := GetWinDeviceFriendlyName(DevItem);
            if Friendly = '' then Friendly := 'Audio Device #' + IntToStr(I + 1);

            Idx := Length(aDevices);
            SetLength(aDevices, Idx + 1);
            aDevices[Idx].Id := DevId;
            aDevices[Idx].Name := Friendly;
            aDevices[Idx].DeviceType := ClassifyAudioDeviceType(DevId, Friendly);
            aDevices[Idx].IsDefault := (DefId <> '') and (DevId = DefId);
            aDevices[Idx].Backend := 'coreaudio';
          end;
        end;
      end;

      aStatus.Backend := 'coreaudio';
      Result := aStatus.Available or (Length(aDevices) > 0);
      if Result then aStatus.Available := True;
    except
      Result := False;
    end;
  finally
    EnumObj := nil;
    DefDev := nil;
    DevItem := nil;
    ColObj := nil;
    if ShouldUninit then WinCoUninitialize;
  end;
end;

function WinSetCoreAudioVolume(aPercent: Integer): Boolean;
var
  InitHr: HResult;
  ShouldUninit: Boolean;
  EnumObj: IWinMMDeviceEnumerator;
  DefDev: IWinMMDevice;
  EpVolPtr: Pointer;
  EpVol: IWinAudioEndpointVolume;
begin
  Result := False;
  InitHr := WinCoInitializeEx(nil, COINIT_APARTMENTTHREADED);
  ShouldUninit := (InitHr = S_OK) or (InitHr = S_FALSE);
  try
    try
      EnumObj := nil;
      if not Succeeded(WinCoCreateInstance(CLSID_MMDeviceEnumerator_Win, nil, CLSCTX_ALL_WIN, IID_IMMDeviceEnumerator_Win, EnumObj)) then Exit;
      DefDev := nil;
      if not Succeeded(EnumObj.GetDefaultAudioEndpoint(E_DATAFLOW_RENDER, E_ROLE_CONSOLE, DefDev)) or (not Assigned(DefDev)) then Exit;
      EpVol := nil;
      EpVolPtr := nil;
      if Succeeded(DefDev.Activate(IID_IAudioEndpointVolume_Win, CLSCTX_ALL_WIN, nil, EpVolPtr)) and (EpVolPtr <> nil) then
      begin
        Pointer(EpVol) := EpVolPtr;
        Result := Succeeded(EpVol.SetMasterVolumeLevelScalar(ClampInt(aPercent, 0, 100) / 100.0, nil));
        EpVol := nil;
      end;
    except
      Result := False;
    end;
  finally
    DefDev := nil;
    EnumObj := nil;
    if ShouldUninit then WinCoUninitialize;
  end;
end;

function WinToggleCoreAudioMute: Boolean;
var
  InitHr: HResult;
  ShouldUninit: Boolean;
  EnumObj: IWinMMDeviceEnumerator;
  DefDev: IWinMMDevice;
  EpVolPtr: Pointer;
  EpVol: IWinAudioEndpointVolume;
  CurMute: LongBool;
begin
  Result := False;
  InitHr := WinCoInitializeEx(nil, COINIT_APARTMENTTHREADED);
  ShouldUninit := (InitHr = S_OK) or (InitHr = S_FALSE);
  try
    try
      EnumObj := nil;
      if not Succeeded(WinCoCreateInstance(CLSID_MMDeviceEnumerator_Win, nil, CLSCTX_ALL_WIN, IID_IMMDeviceEnumerator_Win, EnumObj)) then Exit;
      DefDev := nil;
      if not Succeeded(EnumObj.GetDefaultAudioEndpoint(E_DATAFLOW_RENDER, E_ROLE_CONSOLE, DefDev)) or (not Assigned(DefDev)) then Exit;
      EpVol := nil;
      EpVolPtr := nil;
      if Succeeded(DefDev.Activate(IID_IAudioEndpointVolume_Win, CLSCTX_ALL_WIN, nil, EpVolPtr)) and (EpVolPtr <> nil) then
      begin
        Pointer(EpVol) := EpVolPtr;
        CurMute := False;
        if Succeeded(EpVol.GetMute(CurMute)) then
          Result := Succeeded(EpVol.SetMute(not CurMute, nil));
        EpVol := nil;
      end;
    except
      Result := False;
    end;
  finally
    DefDev := nil;
    EnumObj := nil;
    if ShouldUninit then WinCoUninitialize;
  end;
end;

function WinSetDefaultAudioEndpoint(const aDeviceId: string): Boolean;
var
  InitHr: HResult;
  ShouldUninit: Boolean;
  PolicyObj: IWinPolicyConfig;
  WId: WideString;
begin
  Result := False;
  if not IsSafeAudioId(aDeviceId) then Exit;
  InitHr := WinCoInitializeEx(nil, COINIT_APARTMENTTHREADED);
  ShouldUninit := (InitHr = S_OK) or (InitHr = S_FALSE);
  try
    try
      PolicyObj := nil;
      if not Succeeded(WinCoCreateInstance(CLSID_PolicyConfig_Win, nil, CLSCTX_ALL_WIN, IID_IPolicyConfig_Win, PolicyObj)) then Exit;
      if not Assigned(PolicyObj) then Exit;
      WId := UTF8Decode(aDeviceId);
      Result := Succeeded(PolicyObj.SetDefaultEndpoint(PWideChar(WId), E_ROLE_CONSOLE));
      PolicyObj.SetDefaultEndpoint(PWideChar(WId), E_ROLE_MULTIMEDIA);
      PolicyObj.SetDefaultEndpoint(PWideChar(WId), E_ROLE_COMMUNICATIONS);
    except
      Result := False;
    end;
  finally
    PolicyObj := nil;
    if ShouldUninit then WinCoUninitialize;
  end;
end;

function FileTimeToQWord(const FT: TFileTime): QWord;
begin
  Result := (QWord(FT.dwHighDateTime) shl 32) or QWord(FT.dwLowDateTime);
end;

function QueryWinCpuLoadPercent: Integer;
var
  FTIdle, FTKernel, FTUser: TFileTime;
  IdleNow, TotalNow, DiffIdle, DiffTotal: QWord;
begin
  Result := -1;
  if not WinGetSystemTimes(FTIdle, FTKernel, FTUser) then Exit;
  IdleNow := FileTimeToQWord(FTIdle);
  TotalNow := FileTimeToQWord(FTKernel) + FileTimeToQWord(FTUser);
  if GHasPrevCpuSample and (TotalNow > GPrevCpuTotal) then
  begin
    DiffTotal := TotalNow - GPrevCpuTotal;
    if IdleNow >= GPrevCpuIdle then DiffIdle := IdleNow - GPrevCpuIdle else DiffIdle := 0;
    if DiffTotal > 0 then
      Result := ClampInt(Round(((DiffTotal - DiffIdle) * 100.0) / DiffTotal), 0, 100);
  end;
  GPrevCpuIdle := IdleNow;
  GPrevCpuTotal := TotalNow;
  GHasPrevCpuSample := True;
end;

procedure QueryWinMemoryMB(out aUsedMB, aTotalMB: Integer);
var
  MS: TWinMemoryStatusEx;
begin
  aUsedMB := -1;
  aTotalMB := -1;
  FillChar(MS, SizeOf(MS), 0);
  MS.dwLength := SizeOf(MS);
  if WinGlobalMemoryStatusEx(MS) and (MS.ullTotalPhys > 0) then
  begin
    aTotalMB := Integer(MS.ullTotalPhys div (1024 * 1024));
    aUsedMB := ClampInt(Integer((MS.ullTotalPhys - MS.ullAvailPhys) div (1024 * 1024)), 0, aTotalMB);
  end;
end;

function QueryWinGamepadBatteryPct: Integer;
var
  I: DWORD;
  BI: TXInputBatteryInfo;
begin
  Result := -1;
  if not GXInputBattTried then
  begin
    GXInputBattTried := True;
    GXInputBattLib := LoadLibrary('xinput1_4.dll');
    if GXInputBattLib = 0 then
      GXInputBattLib := LoadLibrary('xinput1_3.dll');
    if GXInputBattLib <> 0 then
      Pointer(GXInputBattFn) := GetProcAddress(GXInputBattLib, 'XInputGetBatteryInformation');
  end;
  if not Assigned(GXInputBattFn) then Exit;
  for I := 0 to 3 do
  begin
    FillChar(BI, SizeOf(BI), 0);
    if (GXInputBattFn(I, 0, BI) = 0) and (BI.BatteryType >= 2) then
    begin
      case BI.BatteryLevel of
        0: Exit(10);
        1: Exit(35);
        2: Exit(70);
        3: Exit(100);
      end;
    end;
  end;
end;
{$ENDIF}

function QueryAudioState(out aStatus: TAudioStatus; out aDevices: TAudioOutputArray): Boolean;
begin
  aStatus := Default(TAudioStatus);
  aStatus.VolumePercent := 50;
  SetLength(aDevices, 0);
  {$IFDEF WINDOWS}
  Result := QueryWinCoreAudioState(aStatus, aDevices);
  {$ELSE}
  Result := QueryLinuxPactlState(aStatus, aDevices);
  if not Result then
    Result := QueryLinuxWpctlState(aStatus, aDevices);
  if not Result then
    Result := QueryLinuxAmixerState(aStatus, aDevices);
  {$ENDIF}
end;

function SetMasterVolumePercent(aPercent: Integer; const aBackendHint: string = ''): Boolean;
var
  Pct: Integer;
  {$IFNDEF WINDOWS}
  DummyOut: string;
  FmtDot: TFormatSettings;
  {$ENDIF}
begin
  Pct := ClampInt(aPercent, 0, 100);
  {$IFDEF WINDOWS}
  if aBackendHint = '' then ;
  Result := WinSetCoreAudioVolume(Pct);
  {$ELSE}
  if (aBackendHint = 'pactl') or ((aBackendHint = '') and (FindDefaultExecutablePath('pactl') <> '')) then
    Exit(RunLinuxCmdCapture('pactl', ['set-sink-volume', '@DEFAULT_SINK@', IntToStr(Pct) + '%'], DummyOut, 1200));
  if (aBackendHint = 'wpctl') or ((aBackendHint = '') and (FindDefaultExecutablePath('wpctl') <> '')) then
  begin
    FmtDot := DefaultFormatSettings;
    FmtDot.DecimalSeparator := '.';
    Exit(RunLinuxCmdCapture('wpctl', ['set-volume', '@DEFAULT_AUDIO_SINK@', FormatFloat('0.00', Pct / 100.0, FmtDot)], DummyOut, 1200));
  end;
  if FindDefaultExecutablePath('amixer') <> '' then
    Exit(RunLinuxCmdCapture('amixer', ['set', 'Master', IntToStr(Pct) + '%'], DummyOut, 1200));
  Result := False;
  {$ENDIF}
end;

function ToggleMasterMute(const aBackendHint: string = ''): Boolean;
{$IFNDEF WINDOWS}
var
  DummyOut: string;
{$ENDIF}
begin
  {$IFDEF WINDOWS}
  if aBackendHint = '' then ;
  Result := WinToggleCoreAudioMute;
  {$ELSE}
  if (aBackendHint = 'pactl') or ((aBackendHint = '') and (FindDefaultExecutablePath('pactl') <> '')) then
    Exit(RunLinuxCmdCapture('pactl', ['set-sink-mute', '@DEFAULT_SINK@', 'toggle'], DummyOut, 1200));
  if (aBackendHint = 'wpctl') or ((aBackendHint = '') and (FindDefaultExecutablePath('wpctl') <> '')) then
    Exit(RunLinuxCmdCapture('wpctl', ['set-mute', '@DEFAULT_AUDIO_SINK@', 'toggle'], DummyOut, 1200));
  if FindDefaultExecutablePath('amixer') <> '' then
    Exit(RunLinuxCmdCapture('amixer', ['set', 'Master', 'toggle'], DummyOut, 1200));
  Result := False;
  {$ENDIF}
end;

function SetDefaultAudioOutput(const aDeviceId, aBackendHint: string): Boolean;
{$IFNDEF WINDOWS}
var
  DummyOut: string;
{$ENDIF}
begin
  Result := False;
  if not IsSafeAudioId(aDeviceId) then Exit;
  {$IFDEF WINDOWS}
  if aBackendHint = '' then ;
  Result := WinSetDefaultAudioEndpoint(aDeviceId);
  {$ELSE}
  if (aBackendHint = 'pactl') or ((aBackendHint = '') and (FindDefaultExecutablePath('pactl') <> '')) then
  begin
    Result := RunLinuxCmdCapture('pactl', ['set-default-sink', aDeviceId], DummyOut, 1500);
    if Result then
    begin
      MoveActivePactlStreamsToSink(aDeviceId);
      LogDiag('INFO', 'Switched audio output via pactl -> ' + aDeviceId);
    end;
    Exit;
  end;
  if ((aBackendHint = 'wpctl') or (aBackendHint = '')) and IsAllDigits(aDeviceId) and
     (FindDefaultExecutablePath('wpctl') <> '') then
  begin
    Result := RunLinuxCmdCapture('wpctl', ['set-default', aDeviceId], DummyOut, 1500);
    if Result then
      LogDiag('INFO', 'Switched audio output via wpctl -> ' + aDeviceId);
    Exit;
  end;
  {$ENDIF}
end;

function QueryQuickSystemInfo(
  aClock24h: Boolean;
  aGamepadConnected: Boolean;
  const aActiveAppTitle: string
): TQuickSystemInfo;
begin
  Result := Default(TQuickSystemInfo);
  if aClock24h then
    Result.ClockText := FormatDateTime('hh:nn', Now)
  else
    Result.ClockText := FormatDateTime('h:nn am/pm', Now);
  Result.DateText := FormatDateTime('ddd dd mmm', Now);
  Result.NetworkConnected := IsNetworkConnected;
  Result.CpuLoadPercent := -1;
  Result.CpuTempC := -1;
  Result.MemoryUsedMB := -1;
  Result.MemoryTotalMB := -1;
  Result.GamepadConnected := aGamepadConnected;
  Result.GamepadBatteryPct := -1;
  Result.ActiveAppTitle := Trim(aActiveAppTitle);
  Result.AppVersion := APP_VERSION;

  {$IFDEF WINDOWS}
  Result.CpuLoadPercent := QueryWinCpuLoadPercent;
  QueryWinMemoryMB(Result.MemoryUsedMB, Result.MemoryTotalMB);
  if aGamepadConnected then
    Result.GamepadBatteryPct := QueryWinGamepadBatteryPct;
  {$ELSE}
  Result.CpuLoadPercent := QueryLinuxCpuLoadPercent;
  Result.CpuTempC := QueryLinuxCpuTempC;
  QueryLinuxMemoryMB(Result.MemoryUsedMB, Result.MemoryTotalMB);
  if aGamepadConnected then
    Result.GamepadBatteryPct := QueryLinuxGamepadBatteryPct;
  if Result.NetworkConnected then
    Result.NetworkDetail := QueryLinuxNetworkDetail;
  {$ENDIF}
end;

{$IFDEF WINDOWS}
finalization
  if GXInputBattLib <> 0 then
  begin
    FreeLibrary(GXInputBattLib);
    GXInputBattLib := 0;
  end;
{$ENDIF}

end.
