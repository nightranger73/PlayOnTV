unit uI18n;
{
  Internationalization (i18n) manager for TeleBento.
  Loads nested JSON locale files (en, it, fr, de, es, pt-pt) flattened into dot-separated keys,
  with automatic OS language detection and built-in English defaults as a safe fallback.
}

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, fpjson, jsonparser;

const
  SUPPORTED_LANG_CODES: array[0..6] of string = ('auto', 'en', 'it', 'fr', 'de', 'es', 'pt-pt');

type
  TI18nEntry = record
    Key: string;
    Value: string;
  end;

  TI18nManager = class
  private
    FEntries: array of TI18nEntry;
    FRequestedLang: string;
    FActiveLang: string;
    procedure ClearEntries;
    procedure SetTranslation(const AKey, AValue: string);
    procedure FlattenJSONObject(const APrefix: string; Obj: TJSONObject);
    function FindLocaleFilePath(const ALangCode: string): string;
    procedure LoadJSONFileIntoMap(const AFilePath: string);
    procedure SeedEnglishDefaults;
  public
    constructor Create;
    function DetectSystemLanguage: string;
    function NormalizeLang(const ALangCode: string): string;
    procedure LoadLanguage(const APreferredLang: string);
    function T(const AKey: string): string;
    function Fmt(const AKey: string; const APairs: array of string): string;
    property RequestedLanguage: string read FRequestedLang;
    property ActiveLanguage: string read FActiveLang;
  end;

var
  I18n: TI18nManager;

implementation

{$IFDEF WINDOWS}
function WinGetUserDefaultUILanguage: Word; stdcall; external 'kernel32.dll' name 'GetUserDefaultUILanguage';
{$ENDIF}

constructor TI18nManager.Create;
begin
  inherited Create;
  FRequestedLang := 'auto';
  FActiveLang := 'en';
  LoadLanguage('auto');
end;

procedure TI18nManager.ClearEntries;
begin
  SetLength(FEntries, 0);
end;

procedure TI18nManager.SetTranslation(const AKey, AValue: string);
var
  I: Integer;
begin
  for I := 0 to High(FEntries) do
  begin
    if FEntries[I].Key = AKey then
    begin
      FEntries[I].Value := AValue;
      Exit;
    end;
  end;
  SetLength(FEntries, Length(FEntries) + 1);
  FEntries[High(FEntries)].Key := AKey;
  FEntries[High(FEntries)].Value := AValue;
end;

procedure TI18nManager.FlattenJSONObject(const APrefix: string; Obj: TJSONObject);
var
  I: Integer;
  KeyName, FullKey: string;
  ItemData: TJSONData;
begin
  if Obj = nil then Exit;
  for I := 0 to Obj.Count - 1 do
  begin
    KeyName := Obj.Names[I];
    if APrefix <> '' then
      FullKey := APrefix + '.' + KeyName
    else
      FullKey := KeyName;
    ItemData := Obj.Items[I];
    if ItemData is TJSONObject then
      FlattenJSONObject(FullKey, TJSONObject(ItemData))
    else if (ItemData <> nil) and (not (ItemData is TJSONArray)) and (not (ItemData is TJSONNull)) then
      // Guard against non-scalar JSON values whose .AsString raises EConvertError
      SetTranslation(FullKey, ItemData.AsString);
  end;
end;

function TI18nManager.FindLocaleFilePath(const ALangCode: string): string;
var
  ExeDir, FileName: string;
begin
  FileName := 'locales' + PathDelim + ALangCode + '.json';
  ExeDir := ExtractFilePath(ParamStr(0));

  if FileExists(ExeDir + FileName) then Exit(ExeDir + FileName);
  if FileExists(ExeDir + '..' + PathDelim + FileName) then
    Exit(ExeDir + '..' + PathDelim + FileName);
  if FileExists(ExeDir + '..' + PathDelim + 'share' + PathDelim + 'telebento' + PathDelim + FileName) then
    Exit(ExeDir + '..' + PathDelim + 'share' + PathDelim + 'telebento' + PathDelim + FileName);
  if FileExists('/usr/share/telebento/locales/' + ALangCode + '.json') then
    Exit('/usr/share/telebento/locales/' + ALangCode + '.json');
  {$IFDEF WINDOWS}
  if (Trim(SysUtils.GetEnvironmentVariable('APPDATA')) <> '') and
     FileExists(IncludeTrailingPathDelimiter(Trim(SysUtils.GetEnvironmentVariable('APPDATA'))) + 'TeleBento' + PathDelim + FileName) then
    Exit(IncludeTrailingPathDelimiter(Trim(SysUtils.GetEnvironmentVariable('APPDATA'))) + 'TeleBento' + PathDelim + FileName);
  {$ENDIF}
  if FileExists(IncludeTrailingPathDelimiter(GetAppConfigDir(False)) + FileName) then
    Exit(IncludeTrailingPathDelimiter(GetAppConfigDir(False)) + FileName);
  Result := '';
end;

procedure TI18nManager.LoadJSONFileIntoMap(const AFilePath: string);
var
  SL: TStringList;
  JsonText: string;
  Parsed: TJSONData;
begin
  if (AFilePath = '') or (not FileExists(AFilePath)) then Exit;
  SL := TStringList.Create;
  try
    try
      SL.LoadFromFile(AFilePath);
      JsonText := SL.Text;
      if (Length(JsonText) >= 3) and
         (Byte(JsonText[1]) = $EF) and (Byte(JsonText[2]) = $BB) and (Byte(JsonText[3]) = $BF) then
        Delete(JsonText, 1, 3);
      Parsed := GetJSON(JsonText);
      try
        if Parsed is TJSONObject then
          FlattenJSONObject('', TJSONObject(Parsed));
      finally
        Parsed.Free;
      end;
    except
      // Keep previously loaded English fallback if locale file is unreadable or malformed
    end;
  finally
    SL.Free;
  end;
end;

function TI18nManager.NormalizeLang(const ALangCode: string): string;
var
  Clean: string;
begin
  Clean := StringReplace(LowerCase(Trim(ALangCode)), '_', '-', [rfReplaceAll]);
  if (Clean = 'en') or (Clean = 'it') or (Clean = 'fr') or
     (Clean = 'de') or (Clean = 'es') or (Clean = 'pt-pt') then
    Result := Clean
  else if Clean = 'pt' then
    Result := 'pt-pt'
  else
    Result := 'en';
end;

function TI18nManager.DetectSystemLanguage: string;
{$IFDEF WINDOWS}
var
  LangID, PrimLang: Word;
begin
  Result := 'en';
  try
    LangID := WinGetUserDefaultUILanguage;
    PrimLang := LangID and $03FF;
    case PrimLang of
      $09: Result := 'en';
      $10: Result := 'it';
      $0C: Result := 'fr';
      $07: Result := 'de';
      $0A: Result := 'es';
      $16: Result := 'pt-pt';
    else
      Result := 'en';
    end;
  except
    Result := 'en';
  end;
end;
{$ELSE}
  function ExtractLangCode(const Raw: string): string;
  var
    S: string;
    P: Integer;
  begin
    Result := '';
    S := Trim(Raw);
    if S = '' then Exit;
    P := Pos('.', S);
    if P > 0 then S := Copy(S, 1, P - 1);
    P := Pos('@', S);
    if P > 0 then S := Copy(S, 1, P - 1);
    P := Pos('_', S);
    if P > 0 then S := Copy(S, 1, P - 1);
    P := Pos('-', S);
    if P > 0 then S := Copy(S, 1, P - 1);
    S := LowerCase(Trim(S));
    if (S = 'c') or (S = 'posix') then Exit;
    Result := S;
  end;

  function ExtractFirstFromColonList(const RawList: string): string;
  var
    Rest, Part, Code: string;
    P: Integer;
  begin
    Result := '';
    Rest := Trim(RawList);
    while Rest <> '' do
    begin
      P := Pos(':', Rest);
      if P > 0 then
      begin
        Part := Copy(Rest, 1, P - 1);
        Delete(Rest, 1, P);
      end
      else
      begin
        Part := Rest;
        Rest := '';
      end;
      Code := ExtractLangCode(Part);
      if Code <> '' then
        Exit(Code);
    end;
  end;
var
  Cand: string;
begin
  Result := 'en';
  Cand := ExtractLangCode(SysUtils.GetEnvironmentVariable('LC_ALL'));
  if Cand = '' then Cand := ExtractLangCode(SysUtils.GetEnvironmentVariable('LC_MESSAGES'));
  if Cand = '' then Cand := ExtractFirstFromColonList(SysUtils.GetEnvironmentVariable('LANGUAGE'));
  if Cand = '' then Cand := ExtractLangCode(SysUtils.GetEnvironmentVariable('LANG'));
  Result := NormalizeLang(Cand);
end;
{$ENDIF}

procedure TI18nManager.SeedEnglishDefaults;
begin
  SetTranslation('tabs.streaming', 'Streaming');
  SetTranslation('tabs.games', 'Games');
  SetTranslation('tabs.apps', 'Apps');
  SetTranslation('tabs.social', 'Social');
  SetTranslation('languages.auto', 'Auto (System)');
  SetTranslation('languages.en', 'English');
  SetTranslation('languages.it', 'Italiano');
  SetTranslation('languages.fr', 'Français');
  SetTranslation('languages.de', 'Deutsch');
  SetTranslation('languages.es', 'Español');
  SetTranslation('languages.pt-pt', 'Português (Portugal)');
  SetTranslation('folderCategories.folder', 'General');
  SetTranslation('folderCategories.movies', 'Movies & Cinema');
  SetTranslation('folderCategories.series', 'TV Series');
  SetTranslation('folderCategories.games', 'Games');
  SetTranslation('folderCategories.retro', 'Emulators');
  SetTranslation('folderCategories.music', 'Music');
  SetTranslation('folderCategories.sports', 'Sports');
  SetTranslation('folderCategories.kids', 'Kids');
  SetTranslation('folderCategories.social', 'Social & Chat');
  SetTranslation('folderCategories.news', 'News & Weather');
  SetTranslation('folderCategories.photos', 'Photos');
  SetTranslation('folderCategories.tools', 'Utilities');
  SetTranslation('main.addCategory', '+ Category');
  SetTranslation('main.settingsBtn', 'Settings [S]');
  SetTranslation('main.exitBtn', 'Exit [P]');
  SetTranslation('main.goBackHint', '(Esc / B: Go back)');
  SetTranslation('main.addApp', 'Add App');
  SetTranslation('main.designBadge', 'DESIGN [D]');
  SetTranslation('main.designModeOnToast', 'Design Mode enabled — press [D], [Esc] or (B) when done');
  SetTranslation('main.designModeOffToast', 'Design Mode closed — layout locked for daily use');
  SetTranslation('main.emptyCategoryHint', 'Empty category — press [D], (Hold X) or [Info] to enter Design Mode');
  SetTranslation('main.hintKeyboardView', '[Arrows] Navigate  [Enter] Launch  [Q/E] Tab  [I] Menu  [O/F9] Quick  [S] Settings  [P] Power');
  SetTranslation('main.hintGamepadView', '(D-Pad) Navigate  (A) Launch  (LB/RB) Tab  (Hold X) Menu  (Select) Settings  (Start) Power');
  SetTranslation('main.hintRemoteView', '[Arrows] Navigate  [OK] Launch  [CH-/+] Tab  [Info] Menu  [Yellow] Settings  [Power] Power');
  SetTranslation('main.hintKeyboard', '[D/Esc] Exit Design  [T] Resize  [M] Edit  [R] Reorder  [Del] Remove  [C] Category  [S] Settings');
  SetTranslation('main.hintGamepad', '(B) Exit Design  (R3) Resize  (Y) Edit  (L3) Reorder  (X) Category  (Select) Settings');
  SetTranslation('main.hintRemote', '[Back] Exit Design  [Red] Edit  [Green] Category  [Yellow] Settings');
  SetTranslation('main.ctxTitleFallback', 'Tile Menu');
  SetTranslation('main.ctxEdit', 'Edit');
  SetTranslation('main.ctxReorder', 'Reorder');
  SetTranslation('main.ctxDelete', 'Delete');
  SetTranslation('main.ctxEnterDesign', 'Enter Design Mode');
  SetTranslation('main.ctxExitDesign', 'Exit Design Mode');
  SetTranslation('main.ctxSettings', 'Settings');
  SetTranslation('main.ctxCancel', 'Cancel');
  SetTranslation('main.powerTitle', 'Power Menu');
  SetTranslation('main.powerOpt0', '[0]  Exit TeleBento');
  SetTranslation('main.powerOpt1', '[1]  Sleep / Standby');
  SetTranslation('main.powerOpt2', '[2]  Reboot System');
  SetTranslation('main.powerOpt3', '[3]  Power Off TV / PC');
  SetTranslation('main.powerOpt4', '[4]  Sleep Timer: {value}');
  SetTranslation('main.powerOpt5', '[5 / Esc]  Cancel');
  SetTranslation('main.powerTimerOff', 'Off');
  SetTranslation('main.powerTimerPreset', '{action} in {min} min');
  SetTranslation('main.powerTimerActOff', 'Power Off');
  SetTranslation('main.powerTimerActSleep', 'Standby');
  SetTranslation('main.powerTimerBanner', '{action} in {sec}s  ·  [Esc / B] Cancel');
  SetTranslation('main.statusTimerOff', 'OFF');
  SetTranslation('main.statusTimerSleep', 'ZZZ');
  SetTranslation('main.launchingTitle', 'Launching {title}...');
  SetTranslation('main.launchingHint', 'Waiting for application window  ·  [Esc / B] Cancel');
  SetTranslation('main.launchFailedToast', 'Could not launch "{title}": {err}');
  SetTranslation('main.launchMissingCmdToast', 'Command or URL is not configured for "{title}"');
  SetTranslation('main.reorderTileBanner', 'REORDER MODE: [Arrows/D-Pad] Move  ·  [Q/E or LB/RB] Move to Tab  ·  [Enter / (A) / R] Done');
  SetTranslation('main.reorderTabBanner', 'REORDER TABS: [Left/Right] Move Category  ·  [Enter / (A) / R] Done');
  SetTranslation('main.statusGamepad', 'PAD');
  SetTranslation('main.statusOnline', 'NET');
  SetTranslation('main.statusOffline', 'OFFLINE');
  SetTranslation('main.removeTitle', 'Remove Item');
  SetTranslation('main.removeConfirm', 'Remove "{title}" from the menu?');
  SetTranslation('main.newCategoryPrompt', 'New Category / Tab');
  SetTranslation('main.defaultCategoryName', 'Category');
  SetTranslation('main.defaultAppTitle', 'New App');
  SetTranslation('main.defaultWebAppTitle', 'Web App');
  SetTranslation('main.defaultSubmenuTitle', 'Submenu');
  SetTranslation('main.layoutSwitchedToast', 'Layout switched to {mode}');
  SetTranslation('main.quickPanelBtn', 'Quick [O]');
  SetTranslation('main.displaySuspendToast', 'Display turned off — suspending PC in {sec}s (press any button to cancel)');
  SetTranslation('main.displaySuspendCancelled', 'Auto-suspend cancelled');
  SetTranslation('keyboard.titlePrefix', 'Keyboard: ');
  SetTranslation('keyboard.browserPrompt', 'Browser Input (Username / Password)');
  SetTranslation('keyboard.keyDel', 'DEL');
  SetTranslation('keyboard.keyShift', 'SHIFT');
  SetTranslation('keyboard.keySpace', 'SPACE');
  SetTranslation('keyboard.keyClear', 'CLEAR');
  SetTranslation('keyboard.keyCancel', 'CANCEL');
  SetTranslation('keyboard.keyOk', 'OK');
  SetTranslation('keyboard.keyShow', 'SHOW');
  SetTranslation('keyboard.keySend', 'SEND');
  SetTranslation('keyboard.keySendEnter', 'SEND+↵');
  SetTranslation('keyboard.footerExternal', 'D-Pad/Arrows: Move   (A)/Enter: Type   (B): Backspace   (LB/RB): Symbols   (Y): Shift   (Start)/SEND: Send to Browser');
  SetTranslation('keyboard.footerStandard', 'D-Pad/Arrows: Move   (A)/Enter: Type   (B)/Esc: Backspace   (LB/RB): Symbols   (Y): Shift');
  SetTranslation('appBrowser.title', 'Installed Applications');
  SetTranslation('appBrowser.headerHint', '[Arrows/D-Pad] Move   [M / (Y)] Search   [Q/E or LB/RB] Page');
  SetTranslation('appBrowser.searchPrompt', 'Search App by Name');
  SetTranslation('appBrowser.searchEmptyHint', 'Type or press [M] / (Y) to search across {count} apps...');
  SetTranslation('appBrowser.filterSummary', 'Filter: "{query}"  ({count} results)');
  SetTranslation('appBrowser.clearFilter', 'Clear Filter');
  SetTranslation('appBrowser.noMatch', 'No applications match the filter "{query}".');
  SetTranslation('appBrowser.pageInfo', 'Page {page} / {total}   ({current} of {count})');
  SetTranslation('appBrowser.prevPage', '<- Prev Page');
  SetTranslation('appBrowser.nextPage', 'Next Page ->');
  SetTranslation('appBrowser.cancelBtn', 'Cancel [Esc]');
  SetTranslation('appBrowser.selectBtn', 'Select [Enter]');
  SetTranslation('editor.newTitle', 'Configure New Item');
  SetTranslation('editor.editTitle', 'Edit Item');
  SetTranslation('editor.navHint', '[Up/Down] Navigate   [Left/Right on Tabs] Switch Tab   [Enter/(A)] Select');
  SetTranslation('editor.tabApp', 'Application');
  SetTranslation('editor.tabPwa', 'URL / PWA');
  SetTranslation('editor.tabSubmenu', 'Submenu');
  SetTranslation('editor.noAppsFound', 'No apps found; fill in the manual fields below.');
  SetTranslation('editor.appsDetected', '{count} applications detected');
  SetTranslation('editor.fieldSystemApp', 'System App (Start Menu / .desktop)');
  SetTranslation('editor.actionBrowseApps', '[Browse Apps...]');
  SetTranslation('editor.fieldAppName', 'App Name');
  SetTranslation('editor.fieldExecutable', 'Executable / Command');
  SetTranslation('editor.fieldArgs', 'Arguments (optional)');
  SetTranslation('editor.fieldIcon', 'Icon (PNG, SVG, XPM, ICO)');
  SetTranslation('editor.fieldPolicy', 'Gamepad / Remote Policy');
  SetTranslation('editor.actionKeyboard', '[Keyboard]');
  SetTranslation('editor.actionBrowseFile', '[Browse File...]');
  SetTranslation('editor.actionSwitchMode', '[Switch Mode]');
  SetTranslation('editor.actionSwitch', '[Switch]');
  SetTranslation('editor.actionFetchIcon', '[Fetch Icon]');
  SetTranslation('editor.promptAppName', 'Application Name');
  SetTranslation('editor.promptCommand', 'Command / Executable');
  SetTranslation('editor.promptArgs', 'Launch Arguments');
  SetTranslation('editor.promptPwaUrl', 'Site / PWA URL');
  SetTranslation('editor.promptPwaName', 'Service / Web App Name');
  SetTranslation('editor.promptSubmenuName', 'Submenu / Folder Name');
  SetTranslation('editor.policySuspend', 'Suspend Launcher (Native Kodi/Steam)');
  SetTranslation('editor.policyPwaMouse', 'Built-in Gamepad Mouse & Keyboard (Stick=Mouse, D-Pad=Arrows)');
  SetTranslation('editor.pwaFetching', 'Extracting icon from website...');
  SetTranslation('editor.pwaFetchOk', 'PWA icon extracted: {file}');
  SetTranslation('editor.pwaFetchFail', 'Could not extract website icon (you can choose a local file).');
  SetTranslation('editor.fieldPwaUrl', 'Site / PWA URL (e.g. https://www.youtube.com/tv)');
  SetTranslation('editor.fieldPwaIcon', 'Website Icon');
  SetTranslation('editor.fieldPwaName', 'Service / Web App Name');
  SetTranslation('editor.fieldBrowser', 'Installed System Browser');
  SetTranslation('editor.noBrowser', 'No installed browser detected');
  SetTranslation('editor.fieldPwaProfile', 'Browser Profile Mode');
  SetTranslation('editor.pwaProfileIsolated', 'Isolated Profile (dedicated app session)');
  SetTranslation('editor.pwaProfileShared', 'Shared Default Profile (keeps VPN & addons)');
  SetTranslation('editor.fieldPwaPolicy', 'Browser Input Policy');
  SetTranslation('editor.fieldCustomIcon', 'Custom Icon Path (optional)');
  SetTranslation('editor.pwaPolicyDefault', 'Built-in Gamepad Mouse & Keyboard (Stick=Mouse, D-Pad=Arrows)');
  SetTranslation('editor.pwaPolicySuspend', 'Suspend Launcher (Direct Gamepad for Cloud Gaming)');
  SetTranslation('editor.fieldSubmenuName', 'Submenu / Folder Name');
  SetTranslation('editor.chooseFolderIcon', 'Choose Folder Icon:');
  SetTranslation('editor.fieldTileSize', 'Tile Size (Bento Grid)');
  SetTranslation('editor.fieldCover', 'Cover Artwork (Online / Local)');
  SetTranslation('editor.coverNone', 'None (icon card)');
  SetTranslation('editor.actionCycleSize', '[Left/Right: 1x1 · 2x1 · 1x2 · 2x2]');
  SetTranslation('editor.actionBrowseCover', '[Search / Local Cover...]');
  SetTranslation('editor.btnDelete', 'Delete Item');
  SetTranslation('editor.btnCancel', 'Cancel [Esc]');
  SetTranslation('editor.btnSave', 'Save');
  SetTranslation('coverBrowser.title', 'Tile Artwork — Logo, Banner, Icon & Gallery');
  SetTranslation('coverBrowser.headerHint', '[Arrows/D-Pad] Browse & Tabs   [Q/E / LB/RB] Tab   [M / (Y)] Search   [Enter] Select');
  SetTranslation('coverBrowser.searchPrompt', 'Tile name (searches "<name> logo", "banner" or "icon")');
  SetTranslation('coverBrowser.searchEmptyHint', 'Press [M] / (Y) to type a tile name, or switch to Gallery...');
  SetTranslation('coverBrowser.sourceLogo', 'Logo');
  SetTranslation('coverBrowser.sourceBanner', 'Banner');
  SetTranslation('coverBrowser.sourceIcon', 'Icon');
  SetTranslation('coverBrowser.sourceGallery', 'Gallery');
  SetTranslation('coverBrowser.searchingCancelHint', 'Searching online...  (Esc / B to cancel)');
  SetTranslation('coverBrowser.downloadingCancelHint', 'Downloading cover...  (Esc / B to cancel)');
  SetTranslation('coverBrowser.loadingThumbs', '{count} results found (loading previews...)');
  SetTranslation('coverBrowser.cancelled', 'Cancelled');
  SetTranslation('coverBrowser.downloadFailed', 'Could not download image. Check internet connection.');
  SetTranslation('coverBrowser.noResults', 'No images found for "{query}". Try another keyword or pick a local image.');
  SetTranslation('coverBrowser.resultsCount', '{count} images — Arrows / D-Pad to browse, Enter / (A) to apply');
  SetTranslation('coverBrowser.btnLocalFile', 'Local Image...');
  SetTranslation('coverBrowser.btnClearCover', 'Remove Cover');
  SetTranslation('coverBrowser.btnCancel', 'Cancel [Esc]');
  SetTranslation('coverBrowser.btnDownload', 'Apply Cover [Enter]');
  SetTranslation('settings.title', 'Settings: Appearance, Display & Categories');
  SetTranslation('settings.wallpaperLabel', 'Current Fullscreen Wallpaper:');
  SetTranslation('settings.browseImage', '[Browse Image]');
  SetTranslation('settings.languageLabel', 'Interface Language:');
  SetTranslation('settings.languageSwitchHint', '[Left/Right or Enter]');
  SetTranslation('settings.languageActiveAuto', 'Auto ({lang})');
  SetTranslation('settings.accentColorLabel', 'Accent Color:');
  SetTranslation('settings.tileScaleLabel', 'Tile Grid Size:');
  SetTranslation('settings.tileScaleSmall', 'Small (Compact)');
  SetTranslation('settings.tileScaleMedium', 'Medium (Default)');
  SetTranslation('settings.tileScaleLarge', 'Large (10-Foot TV)');
  SetTranslation('settings.defaultBrowserLabel', 'Default PWA Browser:');
  SetTranslation('settings.monitorLabel', 'TV Target Monitor:');
  SetTranslation('settings.monitorAuto', 'Auto (Current Display)');
  SetTranslation('settings.monitorItem', 'Display {idx} ({w}x{h})');
  SetTranslation('settings.headerStatusLabel', 'Header Status (Date, Gamepad & Network):');
  SetTranslation('settings.autostartLabel', 'Start automatically at system boot:');
  SetTranslation('settings.preventSleepLabel', 'Prevent screen sleep & screensaver:');
  SetTranslation('settings.suspendDisplayOffLabel', 'Suspend PC when display turns off:');
  SetTranslation('settings.suspendDisplayOutputLabel', 'Watched display output:');
  SetTranslation('settings.suspendDisplayAuto', 'Auto (TeleBento display)');
  SetTranslation('settings.suspendDisplayCecOnly', 'HDMI-CEC TV Standby only');
  SetTranslation('settings.suspendDisplayDelayLabel', 'Suspend grace delay:');
  SetTranslation('settings.suspendDisplayDelayVal', '{sec}s');
  SetTranslation('settings.uiSoundsLabel', 'UI navigation sounds:');
  SetTranslation('settings.autostartEnabled', 'Enabled');
  SetTranslation('settings.autostartDisabled', 'Disabled');
  SetTranslation('settings.autostartToggleHint', '[Enter / Left / Right]');
  SetTranslation('settings.categoriesLabel', 'Categories / Tabs (Up/Down: select, Left/Right: change icon):');
  SetTranslation('settings.itemsSingular', '{count} item');
  SetTranslation('settings.itemsPlural', '{count} items');
  SetTranslation('settings.btnNewCategory', '+ New');
  SetTranslation('settings.btnMoveUp', 'Move Up');
  SetTranslation('settings.btnMoveDown', 'Move Down');
  SetTranslation('settings.btnDeleteCategory', 'Delete');
  SetTranslation('settings.btnApplyClose', 'Apply & Close');
  SetTranslation('settings.promptNewCategory', 'New Category Name');
  SetTranslation('settings.backupLabel', 'Full Backup (Settings, Categories, Tiles & Images):');
  SetTranslation('settings.backupValue', 'Create {fmt} archive ({count} saved)');
  SetTranslation('settings.backupHint', '[Enter: Export]');
  SetTranslation('settings.backupDialogTitle', 'Save Full TeleBento Backup');
  SetTranslation('settings.backupSuccessTitle', 'Backup Completed');
  SetTranslation('settings.backupSuccessMsg', 'Full backup saved ({files} files):' + LineEnding + '{path}');
  SetTranslation('settings.backupErrorTitle', 'Backup Failed');
  SetTranslation('settings.backupErrorMsg', 'Could not create backup archive:' + LineEnding + '{err}');
  SetTranslation('settings.restoreLabel', 'Quick Restore Backup:');
  SetTranslation('settings.restoreBrowse', 'Browse backup archive...');
  SetTranslation('settings.restoreLatestTag', '[Latest] {name}');
  SetTranslation('settings.restoreHint', '[Enter: Restore / Left-Right]');
  SetTranslation('settings.restoreDialogTitle', 'Select TeleBento Backup Archive');
  SetTranslation('settings.restoreConfirmTitle', 'Restore Full Backup');
  SetTranslation('settings.restoreConfirmMsg', 'Restore settings, categories, tiles, and images from:' + LineEnding + '{name}' + LineEnding + '' + LineEnding + 'Your current configuration will be replaced (a safety copy is kept). Continue?');
  SetTranslation('settings.restoreSuccessTitle', 'Restore Completed');
  SetTranslation('settings.restoreSuccessMsg', 'Backup restored successfully ({tabs} categories, {assets} images).');
  SetTranslation('settings.restoreErrorTitle', 'Restore Failed');
  SetTranslation('settings.restoreErrorMsg', 'Could not restore backup archive:' + LineEnding + '{err}');
  SetTranslation('settings.btnOk', 'OK');
  SetTranslation('settings.btnYes', 'Yes');
  SetTranslation('settings.btnNo', 'No');
  SetTranslation('settings.fbPlaces', 'Quick Places');
  SetTranslation('settings.fbBackups', 'TeleBento Backups');
  SetTranslation('settings.fbHome', 'Home');
  SetTranslation('settings.fbRoot', 'File System (/)');
  SetTranslation('settings.fbParent', 'Parent folder');
  SetTranslation('settings.fbEmptyFiles', 'No matching files or folders here');
  SetTranslation('settings.fbEmptyFolders', 'No subfolders — press "Save Here" to export here');
  SetTranslation('settings.fbSaveHere', 'Save Here');
  SetTranslation('settings.fbOpenFile', 'Open Selected');
  SetTranslation('settings.fbCancel', 'Cancel');
  SetTranslation('settings.fbAutoFile', 'Auto filename: {name}');
  SetTranslation('settings.fbHintFile', 'Arrows/D-Pad: Browse  ·  Left/Right: Places/Files  ·  Enter/A: Open  ·  Esc/B: Cancel');
  SetTranslation('settings.fbHintFolder', 'Browse destination folder  ·  Right/Down: Save Here  ·  Enter/A: Open/Confirm  ·  Esc/B: Cancel');
  SetTranslation('settings.fbTitleWallpaper', 'Select Wallpaper Image');
  SetTranslation('settings.fbTitleCover', 'Select Local Cover Image');
  SetTranslation('settings.fbTitleIcon', 'Select Local Icon Image');
  SetTranslation('settings.autoUpdatesLabel', 'Check for updates at startup:');
  SetTranslation('settings.checkUpdatesLabel', 'Software updates (GitHub Releases):');
  SetTranslation('settings.checkUpdatesHint', '[Enter: Check Now]');
  SetTranslation('settings.currentVersionVal', 'Current version: v{ver}');
  SetTranslation('settings.updateAvailableVal', 'Update available: v{ver}!');
  SetTranslation('settings.tabAppearance', 'Appearance & Tiles');
  SetTranslation('settings.tabSystem', 'System & Updates');
  SetTranslation('settings.tabCategories', 'Categories');
  SetTranslation('settings.tabNavHint', '[Q/E · LB/RB] Section   [Arrows/D-Pad] Navigate   [Enter/(A)] Change   [Esc/(B)] Close');
  SetTranslation('settings.layoutModeLabel', 'Launcher Layout Style:');
  SetTranslation('settings.btnCycleIcon', 'Icon');
  SetTranslation('settings.companionEnabledLabel', 'Enable Web Companion (LAN):');
  SetTranslation('settings.companionQrLabel', 'Companion QR Code & Port:');
  SetTranslation('settings.companionQrHint', '[Enter: QR & Password  ·  Left/Right: Port]');
  SetTranslation('settings.companionQrVal', 'Show QR & Password  ·  Port {port}');
  SetTranslation('settings.companionPortOnlyVal', 'Port {port} (enable Companion above)');
  SetTranslation('settings.companionStartErr', 'Could not start Web Companion server: {err}');
  SetTranslation('update.headerBadge', 'Update v{ver} [U]');
  SetTranslation('update.toastAvailable', 'New TeleBento v{ver} available! Press [U] or open Settings to update.');
  SetTranslation('update.dialogTitle', 'TeleBento Software Update');
  SetTranslation('update.checking', 'Checking GitHub Releases for updates');
  SetTranslation('update.downloading', 'Downloading {file}');
  SetTranslation('update.downloadingHint', 'Please wait — installer will start automatically once verified (Esc / B to cancel)');
  SetTranslation('update.downloadCancelled', 'Update cancelled.');
  SetTranslation('update.checkFailed', 'Could not check GitHub Releases.');
  SetTranslation('update.upToDate', 'TeleBento v{ver} is up to date!');
  SetTranslation('update.latestOnGitHub', 'Latest GitHub release: v{ver}');
  SetTranslation('update.versionCompare', 'Installed: v{cur}   ->   Latest release: v{latest}');
  SetTranslation('update.noNotes', 'No release notes provided for this version.');
  SetTranslation('update.windowsAutoHint', 'Windows installer will download and update TeleBento automatically, then relaunch.');
  SetTranslation('update.linuxHint', 'Linux: update via your package manager (pacman / apt / dnf) or download from GitHub:');
  SetTranslation('update.btnCancel', 'Cancel [Esc]');
  SetTranslation('update.btnRetry', 'Retry');
  SetTranslation('update.btnClose', 'Close');
  SetTranslation('update.btnDownloadInstall', 'Download & Install');
  SetTranslation('update.btnSkipVersion', 'Skip This Version');
  SetTranslation('update.btnLater', 'Later');
  SetTranslation('layout.bento', 'Bento Grid');
  SetTranslation('layout.androidTv', 'Android TV');
  SetTranslation('layout.sideRail', 'Side Rail');
  SetTranslation('layout.switchHint', '[V] Layout');
  SetTranslation('layout.heroLaunch', 'Press Enter / OK to launch');
  SetTranslation('layout.heroOpenFolder', 'Press Enter / OK to open folder');
  SetTranslation('layout.heroFolderSubtitle', 'Folder · {count} apps inside');
  SetTranslation('categoryIcons.streaming', 'Streaming');
  SetTranslation('categoryIcons.games', 'Games');
  SetTranslation('categoryIcons.apps', 'Apps');
  SetTranslation('categoryIcons.social', 'Social');
  SetTranslation('categoryIcons.movies', 'Movies');
  SetTranslation('categoryIcons.series', 'TV Series');
  SetTranslation('categoryIcons.music', 'Music');
  SetTranslation('categoryIcons.retro', 'Retro & Emulators');
  SetTranslation('categoryIcons.sports', 'Sports');
  SetTranslation('categoryIcons.kids', 'Kids & Family');
  SetTranslation('categoryIcons.favorites', 'Favorites');
  SetTranslation('categoryIcons.cloud', 'Cloud');
  SetTranslation('categoryIcons.photos', 'Photos');
  SetTranslation('categoryIcons.news', 'News & Weather');
  SetTranslation('categoryIcons.smarthome', 'Smart Home');
  SetTranslation('categoryIcons.web', 'Web & Browser');
  SetTranslation('categoryIcons.tools', 'Utilities');
  SetTranslation('categoryIcons.folder', 'Custom');
  SetTranslation('quickPanel.title', 'Quick Menu');
  SetTranslation('quickPanel.activeAppBadge', 'Running: {title}');
  SetTranslation('quickPanel.activePwaFallback', 'Web App');
  SetTranslation('quickPanel.closeAppBtn', 'Close {title}');
  SetTranslation('quickPanel.virtualKeyboardBtn', 'Open Virtual Keyboard');
  SetTranslation('quickPanel.sectionAudio', 'Volume & Audio');
  SetTranslation('quickPanel.volumeLabel', 'Master Volume');
  SetTranslation('quickPanel.muteBtn', 'Mute Audio');
  SetTranslation('quickPanel.unmuteBtn', 'Unmute Audio');
  SetTranslation('quickPanel.mutedBadge', 'MUTED');
  SetTranslation('quickPanel.activeBadge', 'ON');
  SetTranslation('quickPanel.mutedStatus', 'Audio muted');
  SetTranslation('quickPanel.unmutedStatus', 'Audio unmuted');
  SetTranslation('quickPanel.sectionOutputs', 'Audio Output');
  SetTranslation('quickPanel.refreshOutputsBtn', 'Refresh Audio Devices');
  SetTranslation('quickPanel.audioRefreshed', 'Audio devices refreshed');
  SetTranslation('quickPanel.outputSwitched', 'Audio output: {name}');
  SetTranslation('quickPanel.outputSwitchFailed', 'Could not switch audio output');
  SetTranslation('quickPanel.audioUnavailable', 'System audio control unavailable');
  SetTranslation('quickPanel.sectionSystem', 'System Info');
  SetTranslation('quickPanel.noGamepad', 'No Gamepad');
  SetTranslation('quickPanel.footerHint', 'Up/Down: Move  ·  Left/Right: Volume  ·  OK: Select  ·  B/Esc: Close');
  SetTranslation('quickPanel.companionQrBtn', 'Companion Web QR & Password');
  SetTranslation('quickPanel.sectionPicture', 'TV Picture');
  SetTranslation('quickPanel.brightnessLabel', 'Brightness');
  SetTranslation('quickPanel.contrastLabel', 'Contrast');
  SetTranslation('quickPanel.colorTempLabel', 'Color Temp');
  SetTranslation('quickPanel.tempWarm', 'Warm');
  SetTranslation('quickPanel.tempNeutral', 'Neutral');
  SetTranslation('quickPanel.tempCool', 'Cool');
  SetTranslation('quickPanel.resetPictureBtn', 'Reset Picture Defaults');
  SetTranslation('quickPanel.pictureResetDone', 'Picture settings reset to default');
  SetTranslation('companion.qrTitle', 'LAN Companion Web');
  SetTranslation('companion.qrSubtitle', 'Scan from your smartphone or open on a PC on the same Wi-Fi network');
  SetTranslation('companion.addressLabel', 'LOCAL ADDRESS');
  SetTranslation('companion.passwordLabel', 'PASSWORD');
  SetTranslation('companion.trustedNote', 'Devices with this password stay trusted permanently');
  SetTranslation('companion.changePassword', 'Change Password');
  SetTranslation('tabs.favoritesRecent', 'Favorites & Recent');
  SetTranslation('main.ctxAddFavorite', 'Add to Favorites');
  SetTranslation('main.ctxRemoveFavorite', 'Remove from Favorites');
  SetTranslation('main.favAddedToast', 'Added "{title}" to Favorites');
  SetTranslation('main.favRemovedToast', 'Removed "{title}" from Favorites');
  SetTranslation('main.favRecentEmptyHint', 'No favorites or recent apps yet — launch an app or press [I] on any tile to pin it as a favorite');
  SetTranslation('main.favRecentReadOnlyToast', 'Favorites & Recent is an automatic read-only category');
  SetTranslation('settings.tileCornersLabel', 'Tile Corners Style:');
  SetTranslation('settings.tileCornersRounded', 'Rounded');
  SetTranslation('settings.tileCornersSquare', 'Square');
  SetTranslation('settings.showFavRecentTabLabel', 'Favorites & Recent Category Tab:');
  SetTranslation('settings.iptvCountryLabel', 'Live TV Country:');
  SetTranslation('settings.iptvProviderLabel', 'Live TV Playlist Provider:');
  SetTranslation('settings.iptvIncludeFastLabel', 'Include FAST Channels (Pluto, Samsung, Rakuten):');
  SetTranslation('settings.iptvCustomPlaylistLabel', 'Custom M3U / M3U8 Playlist:');
  SetTranslation('settings.iptvCustomPlaylistHint', '[Enter: Local File · Left/Right: URL]');
  SetTranslation('settings.iptvCustomNone', 'Not set (browse .m3u/.m3u8 or enter URL)');
  SetTranslation('settings.iptvCustomFileTitle', 'Import Custom M3U / M3U8 Playlist');
  SetTranslation('settings.iptvCustomUrlPrompt', 'Custom M3U / M3U8 Playlist URL (leave empty to clear)');
  SetTranslation('settings.iptvCustomEpgLabel', 'Custom XMLTV EPG (optional):');
  SetTranslation('settings.iptvCustomEpgHint', '[Enter: URL · Left/Right: Local File]');
  SetTranslation('settings.iptvCustomEpgAuto', 'Auto (playlist url-tvg + national EPG)');
  SetTranslation('settings.iptvCustomEpgPrompt', 'Custom XMLTV EPG URL (.xml / .xml.gz, leave empty for Auto)');
  SetTranslation('settings.iptvCustomEpgFileTitle', 'Import Custom XMLTV EPG File');
  SetTranslation('main.liveTvBtn', 'Live TV [L]');
  SetTranslation('iptv.title', 'Live TV');
  SetTranslation('iptv.guideTitle', 'TV Guide');
  SetTranslation('iptv.channelsHeader', 'Channels');
  SetTranslation('iptv.countryAuto', 'Auto ({country})');
  SetTranslation('iptv.providerFreeTv', 'Free-TV (Curated)');
  SetTranslation('iptv.providerIptvOrg', 'iptv-org');
  SetTranslation('iptv.providerBoth', 'Free-TV + iptv-org (Combined)');
  SetTranslation('iptv.providerCustom', 'Custom Playlist (M3U)');
  SetTranslation('iptv.switchingProvider', 'Switching provider: {provider}...');
  SetTranslation('iptv.fallbackUsed', 'Auto-fallback to {provider}');
  SetTranslation('iptv.filterFavorites', '★ Favorites');
  SetTranslation('iptv.filterFavShort', '★ Fav');
  SetTranslation('iptv.favAdded', 'Added to Favorites: {name}');
  SetTranslation('iptv.favRemoved', 'Removed from Favorites: {name}');
  SetTranslation('iptv.filterAll', 'All');
  SetTranslation('iptv.filterTv', 'TV');
  SetTranslation('iptv.filterPluto', 'Pluto TV');
  SetTranslation('iptv.filterSamsung', 'Samsung TV+');
  SetTranslation('iptv.filterRakuten', 'Rakuten TV');
  SetTranslation('iptv.filterSwitched', 'Filter: {filter} ({count})');
  SetTranslation('iptv.customNotConfigured', 'No custom M3U playlist configured — set one in Settings or Tile Editor');
  SetTranslation('iptv.loading', 'Loading...');
  SetTranslation('iptv.loadingCountry', 'Loading {country} channels...');
  SetTranslation('iptv.loadingEpg', 'Loading EPG TV guide...');
  SetTranslation('iptv.refreshing', 'Refreshing list & EPG...');
  SetTranslation('iptv.noChannels', 'No channels available for this source');
  SetTranslation('iptv.noEpgAvailable', 'No EPG programme information available');
  SetTranslation('iptv.liveBroadcast', 'Live Broadcast');
  SetTranslation('iptv.nowBadge', 'NOW');
  SetTranslation('iptv.nextBadge', 'NEXT');
  SetTranslation('iptv.streamError', 'STREAM ERROR');
  SetTranslation('iptv.streamErrorHint', 'Stream unavailable — [OK]: retry · [Up/Down]: next channel · [Hold X]: options');
  SetTranslation('iptv.retrying', 'Reconnecting stream...');
  SetTranslation('iptv.volumeLabel', 'VOL');
  SetTranslation('iptv.channelNotFound', 'Channel {num} not found');
  SetTranslation('iptv.infoHints', '[Up/Down] Ch · [OK] List · [Hold X / Info] Options · [G] Guide · [O/R3] Quick');
  SetTranslation('iptv.listHints', '[Up/Down] Browse · [LB/RB] Page · [OK] Watch · [Hold X / Info] Options · [B] Close');
  SetTranslation('iptv.guideHints', '[Arrows] Browse · [LB/RB] Page · [OK] Watch · [Hold X / Info] Options · [B/Esc] Close');
  SetTranslation('iptv.holdXHint', 'Hold X for Options (Favorites, Filter, Provider)');
  SetTranslation('iptv.ctxTitle', 'Live TV Options');
  SetTranslation('iptv.ctxSubtitle', 'Channel & List Options');
  SetTranslation('iptv.ctxFavAdd', 'Add to Favorites');
  SetTranslation('iptv.ctxFavRemove', 'Remove from Favorites');
  SetTranslation('iptv.ctxFilter', 'Filter');
  SetTranslation('iptv.ctxProvider', 'Provider');
  SetTranslation('iptv.ctxCountry', 'Country');
  SetTranslation('iptv.ctxRefresh', 'Refresh Channels & EPG');
  SetTranslation('iptv.ctxQuickPanel', 'Quick Menu (Audio & Picture)');
  SetTranslation('iptv.ctxHints', '[Up/Down] Move · [Left/Right / OK] Change · [B/Esc] Close');
  SetTranslation('iptv.guideNoEpgSelectHint', 'Press Enter / OK to tune this channel live');
  SetTranslation('iptv.mpvMissingErr', 'mpv player not found. Install mpv to use the built-in Live TV player.');
  SetTranslation('iptv.mpvStartErr', 'Could not launch mpv Live TV player.');
  SetTranslation('editor.tabLiveTv', 'Live TV');
  SetTranslation('editor.fieldLiveTvName', 'Live TV Tile Name');
  SetTranslation('editor.promptLiveTvName', 'Live TV Tile Name');
  SetTranslation('editor.fieldLiveTvProvider', 'Playlist Provider');
  SetTranslation('editor.fieldLiveTvDefault', 'Default (from System Settings)');
  SetTranslation('editor.fieldLiveTvCountry', 'Channel List Country');
  SetTranslation('editor.liveTvCountryDefault', 'Default (from System Settings)');
  SetTranslation('editor.fieldLiveTvCustomSource', 'Custom M3U Playlist (File or URL)');
  SetTranslation('editor.liveTvCustomDefault', 'Default (from System Settings)');
end;

procedure TI18nManager.LoadLanguage(const APreferredLang: string);
var
  Req, Target, EnPath, TargetPath: string;
begin
  Req := LowerCase(Trim(APreferredLang));
  if Req = '' then Req := 'auto';
  FRequestedLang := Req;

  if Req = 'auto' then
    Target := DetectSystemLanguage
  else
    Target := NormalizeLang(Req);

  ClearEntries;
  SeedEnglishDefaults;

  EnPath := FindLocaleFilePath('en');
  if EnPath <> '' then
    LoadJSONFileIntoMap(EnPath);

  if Target <> 'en' then
  begin
    TargetPath := FindLocaleFilePath(Target);
    if TargetPath <> '' then
      LoadJSONFileIntoMap(TargetPath);
  end;

  FActiveLang := Target;
end;

function TI18nManager.T(const AKey: string): string;
var
  I: Integer;
begin
  for I := 0 to High(FEntries) do
    if FEntries[I].Key = AKey then
      Exit(FEntries[I].Value);
  Result := AKey;
end;

function TI18nManager.Fmt(const AKey: string; const APairs: array of string): string;
var
  I: Integer;
begin
  Result := T(AKey);
  I := 0;
  while I + 1 <= High(APairs) do
  begin
    Result := StringReplace(Result, '{' + APairs[I] + '}', APairs[I + 1], [rfReplaceAll]);
    Inc(I, 2);
  end;
end;

initialization
  I18n := TI18nManager.Create;

finalization
  I18n.Free;

end.
