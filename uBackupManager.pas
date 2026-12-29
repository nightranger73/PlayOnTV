{ ============================================================================
  uBackupManager.pas
  Full configuration & assets backup and cross-format restore engine
  (ZIP on Windows, TAR.GZ on Linux, with path-traversal protection).
  ============================================================================ }
unit uBackupManager;

{$mode objfpc}{$H+}

interface

uses
  uTypes;

type
  TBackupFileList = array of string;

function GetBackupDirectory: string;
function GetDefaultBackupArchiveName: string;
function ListAvailableBackups: TBackupFileList;
function CreateFullBackupArchive(
  aConfig: TLauncherConfig;
  const aDestFile: string;
  out aFilesCount: Integer;
  out aErrMsg: string
): Boolean;
function RestoreFullBackupArchive(
  const aArchiveFile: string;
  aTargetConfig: TLauncherConfig;
  const aConfigFile: string;
  out aAssetsRestored: Integer;
  out aErrMsg: string
): Boolean;

implementation

uses
  {$IFDEF UNIX}
  Unix, BaseUnix,
  {$ENDIF}
  Classes, SysUtils, Process, FileUtil, Zipper,
  uSystemPower;

{ ============================================================================
  Full Backup & Quick Restore (ZIP on Windows, TAR.GZ on Linux; cross-format restore)
  ============================================================================ }

function GetBackupDirectory: string;
begin
  Result := IncludeTrailingPathDelimiter(GetUserDataDir) + 'backups' + PathDelim;
  ForceDirectories(ExcludeTrailingPathDelimiter(Result));
end;

function GetDefaultBackupArchiveName: string;
begin
  {$IFDEF WINDOWS}
  Result := 'TeleBento-backup-' + FormatDateTime('yyyymmdd-hhnnss', Now) + '.zip';
  {$ELSE}
  Result := 'TeleBento-backup-' + FormatDateTime('yyyymmdd-hhnnss', Now) + '.tar.gz';
  {$ENDIF}
end;

function IsSupportedBackupArchiveName(const aFileName: string): Boolean;
var
  LowName: string;
begin
  LowName := LowerCase(Trim(aFileName));
  Result := (ExtractFileExt(LowName) = '.zip') or
            (ExtractFileExt(LowName) = '.tgz') or
            ((Length(LowName) > 7) and (Copy(LowName, Length(LowName) - 6, 7) = '.tar.gz'));
end;

// Lists backup archives in <UserDataDir>/backups sorted newest-first.
function ListAvailableBackups: TBackupFileList;
type
  TBackupEntry = record
    FullPath: string;
    ModTime: LongInt;
  end;
var
  Dir: string;
  SR: TSearchRec;
  Entries: array of TBackupEntry;
  Tmp: TBackupEntry;
  I, J, N: Integer;
begin
  SetLength(Result, 0);
  SetLength(Entries, 0);
  Dir := GetBackupDirectory;
  if not DirectoryExists(ExcludeTrailingPathDelimiter(Dir)) then Exit;

  if FindFirst(Dir + '*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      if (SR.Attr and faDirectory) <> 0 then Continue;
      if not IsSupportedBackupArchiveName(SR.Name) then Continue;
      N := Length(Entries);
      SetLength(Entries, N + 1);
      Entries[N].FullPath := Dir + SR.Name;
      Entries[N].ModTime := SR.Time;
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;

  // Sort newest-first (by mtime descending, then filename descending)
  for I := 0 to High(Entries) - 1 do
    for J := I + 1 to High(Entries) do
      if (Entries[J].ModTime > Entries[I].ModTime) or
         ((Entries[J].ModTime = Entries[I].ModTime) and (CompareText(Entries[J].FullPath, Entries[I].FullPath) > 0)) then
      begin
        Tmp := Entries[I];
        Entries[I] := Entries[J];
        Entries[J] := Tmp;
      end;

  SetLength(Result, Length(Entries));
  for I := 0 to High(Entries) do
    Result[I] := Entries[I].FullPath;
end;

function IsBackupImageExt(const aExt: string): Boolean;
var
  E: string;
begin
  E := LowerCase(Trim(aExt));
  Result := (E = '.png') or (E = '.jpg') or (E = '.jpeg') or (E = '.webp') or
            (E = '.bmp') or (E = '.ico') or (E = '.svg') or (E = '.xpm') or (E = '.gif');
end;

function CopyBinaryFileSafe(const aSrcFile, aDstFile: string): Boolean;
var
  Src, Dst: TFileStream;
  DstDir: string;
begin
  Result := False;
  if not FileExists(aSrcFile) then Exit;
  try
    DstDir := ExcludeTrailingPathDelimiter(ExtractFileDir(aDstFile));
    if DstDir <> '' then ForceDirectories(DstDir);
    Src := TFileStream.Create(aSrcFile, fmOpenRead or fmShareDenyNone);
    try
      Dst := TFileStream.Create(aDstFile, fmCreate);
      try
        if Src.Size > 0 then
          Dst.CopyFrom(Src, Src.Size);
        Result := True;
      finally
        Dst.Free;
      end;
    finally
      Src.Free;
    end;
  except
    Result := False;
  end;
end;

// Recursively copies regular non-symlink files from aSrcDir into aDstDir.
procedure CopyDirRegularFiles(const aSrcDir, aDstDir: string; var aCopiedCount: Integer);
var
  SR: TSearchRec;
  SrcPath, DstPath: string;
begin
  if (aSrcDir = '') or (not DirectoryExists(aSrcDir)) then Exit;
  ForceDirectories(ExcludeTrailingPathDelimiter(aDstDir));
  if FindFirst(IncludeTrailingPathDelimiter(aSrcDir) + '*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      // Never follow symbolic links during backup or restore
      if (SR.Attr and faSymLink) <> 0 then Continue;
      SrcPath := IncludeTrailingPathDelimiter(aSrcDir) + SR.Name;
      DstPath := IncludeTrailingPathDelimiter(aDstDir) + SR.Name;
      if (SR.Attr and faDirectory) <> 0 then
        CopyDirRegularFiles(SrcPath, DstPath, aCopiedCount)
      else if CopyBinaryFileSafe(SrcPath, DstPath) then
        Inc(aCopiedCount);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

// Recursively adds every regular file under aBaseDir into a TZipper with '/' separators.
procedure AddDirectoryToZip(aZip: TZipper; const aBaseDir, aRelPrefix: string; var aAddedCount: Integer);
var
  SR: TSearchRec;
  DiskPath, ArchiveRel: string;
begin
  if FindFirst(IncludeTrailingPathDelimiter(aBaseDir) + '*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      if (SR.Attr and faSymLink) <> 0 then Continue;
      DiskPath := IncludeTrailingPathDelimiter(aBaseDir) + SR.Name;
      if aRelPrefix <> '' then
        ArchiveRel := aRelPrefix + '/' + SR.Name
      else
        ArchiveRel := SR.Name;
      if (SR.Attr and faDirectory) <> 0 then
        AddDirectoryToZip(aZip, DiskPath, ArchiveRel, aAddedCount)
      else
      begin
        aZip.Entries.AddFileEntry(DiskPath, ArchiveRel);
        Inc(aAddedCount);
      end;
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

// Rejects archive paths attempting Zip-Slip / Tar-Slip directory traversal or absolute writes.
function IsSafeArchiveEntryPath(const aRawEntry: string): Boolean;
var
  S, Seg: string;
  P: Integer;
begin
  Result := False;
  S := Trim(aRawEntry);
  if S = '' then Exit;
  S := StringReplace(S, '\', '/', [rfReplaceAll]);
  if (S[1] = '/') or (Pos(':', S) > 0) then Exit;
  while (Length(S) >= 2) and (S[1] = '.') and (S[2] = '/') do
    Delete(S, 1, 2);
  if (S = '') or (S = '.') then Exit(True);
  while S <> '' do
  begin
    P := Pos('/', S);
    if P > 0 then
    begin
      Seg := Copy(S, 1, P - 1);
      Delete(S, 1, P);
    end
    else
    begin
      Seg := S;
      S := '';
    end;
    if Seg = '..' then Exit(False);
  end;
  Result := True;
end;

function RunTarCaptureStdOut(const aTarBin: string; const aParams: array of string; out aStdOut: string): Integer;
var
  Proc: TProcess;
  Mem: TMemoryStream;
  Buf: array[0..4095] of Byte;
  I, ReadBytes: Integer;
begin
  Result := -1;
  aStdOut := '';
  Proc := TProcess.Create(nil);
  Mem := TMemoryStream.Create;
  try
    try
      Proc.Executable := aTarBin;
      for I := Low(aParams) to High(aParams) do
        Proc.Parameters.Add(aParams[I]);
      SanitizeAppImageChildEnvironment(Proc);
      Proc.Options := [poUsePipes, poNoConsole];
      Proc.Execute;
      while Proc.Running or (Proc.Output.NumBytesAvailable > 0) do
      begin
        if Proc.Output.NumBytesAvailable > 0 then
        begin
          ReadBytes := Proc.Output.Read(Buf[0], SizeOf(Buf));
          if ReadBytes > 0 then Mem.WriteBuffer(Buf[0], ReadBytes);
        end
        else
          Sleep(10);
      end;
      while Proc.Output.NumBytesAvailable > 0 do
      begin
        ReadBytes := Proc.Output.Read(Buf[0], SizeOf(Buf));
        if ReadBytes > 0 then Mem.WriteBuffer(Buf[0], ReadBytes);
      end;
      if Mem.Size > 0 then
      begin
        SetLength(aStdOut, Mem.Size);
        Mem.Position := 0;
        Mem.ReadBuffer(aStdOut[1], Mem.Size);
      end;
      Result := Proc.ExitStatus;
    except
      Result := -1;
    end;
  finally
    Mem.Free;
    Proc.Free;
  end;
end;

function IsGnuTarBinary(const aTarBin: string): Boolean;
var
  VerOut: string;
begin
  Result := (RunTarCaptureStdOut(aTarBin, ['--version'], VerOut) = 0) and
            (Pos('gnu tar', LowerCase(VerOut)) > 0);
end;

function RunTarCommand(const aTarBin: string; const aParams: array of string): Integer;
var
  Proc: TProcess;
  I: Integer;
begin
  Result := -1;
  Proc := TProcess.Create(nil);
  try
    try
      Proc.Executable := aTarBin;
      for I := Low(aParams) to High(aParams) do
        Proc.Parameters.Add(aParams[I]);
      SanitizeAppImageChildEnvironment(Proc);
      Proc.Options := [poWaitOnExit, poNoConsole];
      Proc.Execute;
      Result := Proc.ExitStatus;
    except
      Result := -1;
    end;
  finally
    Proc.Free;
  end;
end;

// Packages any referenced external wallpaper, tile cover, or icon into assets/backup_ext/
// so restored backups remain 100% self-contained even on a different machine.
procedure BundleExternalAssetRef(
  var aRefPath: string;
  const aStagingDir: string;
  var aExtIdx: Integer;
  var aAddedAssets: Integer
);
var
  Clean, Resolved, Ext, BaseName, SafeName, TargetRel, TargetDisk, NormStagingAsset: string;
  I: Integer;
begin
  Clean := Trim(aRefPath);
  if (Clean = '') or (Pos('builtin:', LowerCase(Clean)) = 1) then Exit;

  // Already bundled under staging assets/? Keep relative path as-is.
  NormStagingAsset := StringReplace(Clean, '\', '/', [rfReplaceAll]);
  if Pos('assets/', LowerCase(NormStagingAsset)) = 1 then
  begin
    TargetDisk := IncludeTrailingPathDelimiter(aStagingDir) +
      StringReplace(NormStagingAsset, '/', PathDelim, [rfReplaceAll]);
    if FileExists(TargetDisk) then Exit;
  end;

  Resolved := ResolveAssetPath(Clean);
  if (Resolved = '') or (not FileExists(Resolved)) then Exit;
  Ext := LowerCase(ExtractFileExt(Resolved));
  if not IsBackupImageExt(Ext) then Exit;

  BaseName := ChangeFileExt(ExtractFileName(Resolved), '');
  SafeName := '';
  for I := 1 to Length(BaseName) do
    if BaseName[I] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-'] then
      SafeName := SafeName + BaseName[I]
    else if BaseName[I] = ' ' then
      SafeName := SafeName + '_';
  if SafeName = '' then SafeName := 'img';
  if Length(SafeName) > 40 then SetLength(SafeName, 40);

  Inc(aExtIdx);
  TargetRel := 'assets/backup_ext/' + SafeName + '_' + IntToStr(aExtIdx) + Ext;
  TargetDisk := IncludeTrailingPathDelimiter(aStagingDir) +
    StringReplace(TargetRel, '/', PathDelim, [rfReplaceAll]);
  if CopyBinaryFileSafe(Resolved, TargetDisk) then
  begin
    aRefPath := TargetRel;
    Inc(aAddedAssets);
  end;
end;

procedure BundleItemAssetsRecursive(
  aItem: TLauncherItem;
  const aStagingDir: string;
  var aExtIdx: Integer;
  var aAddedAssets: Integer
);
var
  I: Integer;
begin
  if not Assigned(aItem) then Exit;
  BundleExternalAssetRef(aItem.CoverPath, aStagingDir, aExtIdx, aAddedAssets);
  BundleExternalAssetRef(aItem.IconPath, aStagingDir, aExtIdx, aAddedAssets);
  for I := 0 to High(aItem.Children) do
    BundleItemAssetsRecursive(aItem.Children[I], aStagingDir, aExtIdx, aAddedAssets);
end;

function CreateFullBackupArchive(
  aConfig: TLauncherConfig;
  const aDestFile: string;
  out aFilesCount: Integer;
  out aErrMsg: string
): Boolean;
var
  UserDir, StagingDir, StagedCfgFile, DestDir, TarBin, LowDest: string;
  StagedCfg: TLauncherConfig;
  ManifestSL: TStringList;
  Zip: TZipper;
  I, J, AssetCount, ExtIdx, ZipCount: Integer;
begin
  Result := False;
  aFilesCount := 0;
  aErrMsg := '';
  if not Assigned(aConfig) then
  begin
    aErrMsg := 'Configuration not loaded.';
    Exit;
  end;
  if Trim(aDestFile) = '' then
  begin
    aErrMsg := 'Empty destination path.';
    Exit;
  end;

  UserDir := IncludeTrailingPathDelimiter(GetUserDataDir);
  StagingDir := UserDir + 'tmp_backup_' + IntToStr(GetTickCount64);
  StagedCfgFile := IncludeTrailingPathDelimiter(StagingDir) + 'launcher_config.json';
  AssetCount := 0;
  ExtIdx := 0;
  StagedCfg := nil;
  ManifestSL := nil;

  try
    try
      ForceDirectories(StagingDir);

      // 1. Copy user assets directory (wallpapers, covers, custom icons, PWA icons)
      if DirectoryExists(UserDir + 'assets') then
        CopyDirRegularFiles(UserDir + 'assets', IncludeTrailingPathDelimiter(StagingDir) + 'assets', AssetCount);

      // 2. Clone live config into staging and bundle any external referenced images
      if not aConfig.SaveToFile(StagedCfgFile) then
      begin
        aErrMsg := 'Failed to stage launcher_config.json.';
        Exit;
      end;
      StagedCfg := TLauncherConfig.Create;
      if not StagedCfg.LoadFromFile(StagedCfgFile) then
      begin
        aErrMsg := 'Failed to verify staged configuration.';
        Exit;
      end;

      BundleExternalAssetRef(StagedCfg.Settings.WallpaperPath, StagingDir, ExtIdx, AssetCount);
      for I := 0 to High(StagedCfg.Tabs) do
        if Assigned(StagedCfg.Tabs[I]) then
          for J := 0 to High(StagedCfg.Tabs[I].Items) do
            BundleItemAssetsRecursive(StagedCfg.Tabs[I].Items[J], StagingDir, ExtIdx, AssetCount);

      // Never export the plaintext Web Companion password into portable backup archives
      StagedCfg.Settings.WebCompanionPassword := '';

      if not StagedCfg.SaveToFile(StagedCfgFile) then
      begin
        aErrMsg := 'Failed to write finalized staged configuration.';
        Exit;
      end;
      // Remove SaveToFile .bak/.tmp artifacts inside staging so the archive is clean
      if FileExists(StagedCfgFile + '.bak') then DeleteFile(StagedCfgFile + '.bak');
      if FileExists(StagedCfgFile + '.tmp') then DeleteFile(StagedCfgFile + '.tmp');

      // 3. Write backup metadata manifest
      ManifestSL := TStringList.Create;
      ManifestSL.Add('{');
      ManifestSL.Add('  "appName": "TeleBento",');
      ManifestSL.Add('  "formatVersion": 1,');
      ManifestSL.Add('  "createdAt": "' + FormatDateTime('yyyy-mm-dd"T"hh:nn:ss', Now) + '",');
      {$IFDEF WINDOWS}
      ManifestSL.Add('  "platform": "windows",');
      {$ELSE}
      ManifestSL.Add('  "platform": "linux",');
      {$ENDIF}
      ManifestSL.Add('  "tabsCount": ' + IntToStr(Length(StagedCfg.Tabs)) + ',');
      ManifestSL.Add('  "assetFiles": ' + IntToStr(AssetCount));
      ManifestSL.Add('}');
      ManifestSL.SaveToFile(IncludeTrailingPathDelimiter(StagingDir) + 'backup_manifest.json');

      // 4. Pack staging directory atomically via .tmp into ZIP (Windows) or TAR.GZ (Linux)
      DestDir := ExcludeTrailingPathDelimiter(ExtractFileDir(aDestFile));
      if DestDir <> '' then ForceDirectories(DestDir);
      if FileExists(aDestFile + '.tmp') then DeleteFile(aDestFile + '.tmp');

      LowDest := LowerCase(Trim(aDestFile));
      if ExtractFileExt(LowDest) = '.zip' then
      begin
        ZipCount := 0;
        Zip := TZipper.Create;
        try
          Zip.FileName := aDestFile + '.tmp';
          AddDirectoryToZip(Zip, StagingDir, '', ZipCount);
          Zip.ZipAllFiles;
          aFilesCount := ZipCount;
        finally
          Zip.Free;
        end;
        if not FileExists(aDestFile + '.tmp') then
        begin
          aErrMsg := 'ZIP archive was not created.';
          Exit;
        end;
        if FileExists(aDestFile) then DeleteFile(aDestFile);
        Result := RenameFile(aDestFile + '.tmp', aDestFile);
        if not Result then
        begin
          if FileExists(aDestFile + '.tmp') then DeleteFile(aDestFile + '.tmp');
          aErrMsg := 'Failed to finalize ZIP archive.';
        end;
      end
      else
      begin
        TarBin := FindDefaultExecutablePath('tar');
        if TarBin = '' then
        begin
          aErrMsg := 'tar utility not found on system PATH.';
          Exit;
        end;
        if IsGnuTarBinary(TarBin) then
        begin
          if RunTarCommand(TarBin, ['--force-local', '-czf', aDestFile + '.tmp', '-C', StagingDir, '.']) <> 0 then
          begin
            if FileExists(aDestFile + '.tmp') then DeleteFile(aDestFile + '.tmp');
            aErrMsg := 'tar compression command failed.';
            Exit;
          end;
        end
        else if RunTarCommand(TarBin, ['-czf', aDestFile + '.tmp', '-C', StagingDir, '.']) <> 0 then
        begin
          if FileExists(aDestFile + '.tmp') then DeleteFile(aDestFile + '.tmp');
          aErrMsg := 'tar compression command failed.';
          Exit;
        end;
        if not FileExists(aDestFile + '.tmp') then
        begin
          aErrMsg := 'TAR.GZ archive was not created.';
          Exit;
        end;
        if FileExists(aDestFile) then DeleteFile(aDestFile);
        Result := RenameFile(aDestFile + '.tmp', aDestFile);
        if Result then
          aFilesCount := AssetCount + 2
        else
        begin
          if FileExists(aDestFile + '.tmp') then DeleteFile(aDestFile + '.tmp');
          aErrMsg := 'Failed to finalize TAR.GZ archive.';
        end;
      end;
    except
      on E: Exception do
      begin
        aErrMsg := E.Message;
        Result := False;
      end;
    end;
  finally
    ManifestSL.Free;
    StagedCfg.Free;
    if DirectoryExists(StagingDir) then
      DeleteDirectory(StagingDir, False);
  end;
end;

function FindStagedConfigFile(const aStagingDir: string; out aPayloadRoot, aCfgFile: string): Boolean;
var
  SR: TSearchRec;
  SubDir, Cand: string;
begin
  Result := False;
  aPayloadRoot := '';
  aCfgFile := '';

  Cand := IncludeTrailingPathDelimiter(aStagingDir) + 'launcher_config.json';
  if FileExists(Cand) then
  begin
    aPayloadRoot := IncludeTrailingPathDelimiter(aStagingDir);
    aCfgFile := Cand;
    Exit(True);
  end;

  // Fallback: handle archives containing a single top-level folder
  if FindFirst(IncludeTrailingPathDelimiter(aStagingDir) + '*', faDirectory, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      if (SR.Attr and faDirectory) = 0 then Continue;
      if (SR.Attr and faSymLink) <> 0 then Continue;
      SubDir := IncludeTrailingPathDelimiter(aStagingDir) + SR.Name;
      Cand := IncludeTrailingPathDelimiter(SubDir) + 'launcher_config.json';
      if FileExists(Cand) then
      begin
        aPayloadRoot := IncludeTrailingPathDelimiter(SubDir);
        aCfgFile := Cand;
        Exit(True);
      end;
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

function RestoreFullBackupArchive(
  const aArchiveFile: string;
  aTargetConfig: TLauncherConfig;
  const aConfigFile: string;
  out aAssetsRestored: Integer;
  out aErrMsg: string
): Boolean;
var
  UserDir, StagingDir, PayloadRoot, StagedCfgFile, LowArchive, TarBin, ListOut: string;
  Unzip: TUnZipper;
  LinesSL: TStringList;
  TestCfg: TLauncherConfig;
  I: Integer;
begin
  Result := False;
  aAssetsRestored := 0;
  aErrMsg := '';
  if not Assigned(aTargetConfig) then
  begin
    aErrMsg := 'Target configuration not initialized.';
    Exit;
  end;
  if (Trim(aArchiveFile) = '') or (not FileExists(aArchiveFile)) then
  begin
    aErrMsg := 'Backup archive file not found.';
    Exit;
  end;

  UserDir := IncludeTrailingPathDelimiter(GetUserDataDir);
  StagingDir := UserDir + 'tmp_restore_' + IntToStr(GetTickCount64);
  TestCfg := nil;
  LinesSL := nil;

  try
    try
      ForceDirectories(StagingDir);
      LowArchive := LowerCase(Trim(aArchiveFile));

      // 1. Validate archive paths (Zip-Slip / Tar-Slip defense) and extract into staging
      if ExtractFileExt(LowArchive) = '.zip' then
      begin
        Unzip := TUnZipper.Create;
        try
          Unzip.FileName := aArchiveFile;
          Unzip.Examine;
          if Unzip.Entries.Count = 0 then
          begin
            aErrMsg := 'ZIP archive is empty.';
            Exit;
          end;
          for I := 0 to Unzip.Entries.Count - 1 do
            if not IsSafeArchiveEntryPath(Unzip.Entries[I].ArchiveFileName) then
            begin
              aErrMsg := 'Unsafe path detected inside ZIP archive.';
              Exit;
            end;
          Unzip.OutputPath := StagingDir;
          Unzip.UnZipAllFiles;
        finally
          Unzip.Free;
        end;
      end
      else
      begin
        TarBin := FindDefaultExecutablePath('tar');
        if TarBin = '' then
        begin
          aErrMsg := 'tar utility not found to extract archive.';
          Exit;
        end;
        // First inspect verbose listing (-tvzf) to block symlinks, hardlinks, devices, and FIFOs
        if IsGnuTarBinary(TarBin) then
        begin
          if RunTarCaptureStdOut(TarBin, ['--force-local', '-tvzf', aArchiveFile], ListOut) <> 0 then
          begin
            aErrMsg := 'Archive is invalid or unreadable.';
            Exit;
          end;
        end
        else if RunTarCaptureStdOut(TarBin, ['-tvzf', aArchiveFile], ListOut) <> 0 then
        begin
          aErrMsg := 'Archive is invalid or unreadable.';
          Exit;
        end;
        LinesSL := TStringList.Create;
        LinesSL.Text := ListOut;
        if LinesSL.Count = 0 then
        begin
          aErrMsg := 'TAR.GZ archive is empty.';
          Exit;
        end;
        for I := 0 to LinesSL.Count - 1 do
        begin
          if Trim(LinesSL[I]) = '' then Continue;
          if not (LinesSL[I][1] in ['-', 'd']) then
          begin
            aErrMsg := 'Unsafe entry type (symlink/device) detected inside TAR.GZ archive.';
            Exit;
          end;
        end;

        // Second inspect raw entry paths (-tzf) against Tar-Slip / absolute traversal
        if IsGnuTarBinary(TarBin) then
        begin
          if RunTarCaptureStdOut(TarBin, ['--force-local', '-tzf', aArchiveFile], ListOut) <> 0 then
          begin
            aErrMsg := 'Archive is invalid or unreadable.';
            Exit;
          end;
        end
        else if RunTarCaptureStdOut(TarBin, ['-tzf', aArchiveFile], ListOut) <> 0 then
        begin
          aErrMsg := 'Archive is invalid or unreadable.';
          Exit;
        end;
        LinesSL.Text := ListOut;
        for I := 0 to LinesSL.Count - 1 do
          if (Trim(LinesSL[I]) <> '') and (not IsSafeArchiveEntryPath(LinesSL[I])) then
          begin
            aErrMsg := 'Unsafe path detected inside TAR.GZ archive.';
            Exit;
          end;

        if IsGnuTarBinary(TarBin) then
        begin
          if RunTarCommand(TarBin, ['--force-local', '--no-same-owner', '--no-same-permissions', '-xzf', aArchiveFile, '-C', StagingDir]) <> 0 then
          begin
            aErrMsg := 'Failed to extract TAR.GZ archive.';
            Exit;
          end;
        end
        else if RunTarCommand(TarBin, ['--no-same-owner', '--no-same-permissions', '-xzf', aArchiveFile, '-C', StagingDir]) <> 0 then
        begin
          aErrMsg := 'Failed to extract TAR.GZ archive.';
          Exit;
        end;
      end;

      // 2. Locate and validate launcher_config.json before touching live data
      if not FindStagedConfigFile(StagingDir, PayloadRoot, StagedCfgFile) then
      begin
        aErrMsg := 'Archive does not contain launcher_config.json.';
        Exit;
      end;

      TestCfg := TLauncherConfig.Create;
      if not TestCfg.LoadFromFile(StagedCfgFile) then
      begin
        aErrMsg := 'launcher_config.json inside archive is invalid or corrupted.';
        Exit;
      end;

      // 3. Preserve current live configuration as a safety copy before restoring
      if FileExists(aConfigFile) then
        CopyBinaryFileSafe(aConfigFile, aConfigFile + '.pre_restore.bak');

      // 4. Restore asset files (wallpapers, covers, custom icons, PWA icons)
      if DirectoryExists(PayloadRoot + 'assets') then
        CopyDirRegularFiles(PayloadRoot + 'assets', UserDir + 'assets', aAssetsRestored);

      // 5. Load validated config into live instance and persist atomically
      if not aTargetConfig.LoadFromFile(StagedCfgFile) then
      begin
        aErrMsg := 'Failed to apply restored configuration.';
        Exit;
      end;
      if not aTargetConfig.SaveToFile(aConfigFile) then
      begin
        aErrMsg := 'Failed to save restored configuration to disk.';
        Exit;
      end;

      // Best-effort sync of OS autostart preference from the restored settings
      SetAutostartEnabled(aTargetConfig.Settings.StartOnBoot);
      Result := True;
    except
      on E: Exception do
      begin
        aErrMsg := E.Message;
        Result := False;
      end;
    end;
  finally
    LinesSL.Free;
    TestCfg.Free;
    if DirectoryExists(StagingDir) then
      DeleteDirectory(StagingDir, False);
  end;
end;

end.
