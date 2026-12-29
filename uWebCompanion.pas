unit uWebCompanion;
{
  LAN Companion Web server for TeleBento (Zero external dependencies - FPC fcl-web fphttpserver).
  Provides:
  - Opt-in LAN HTTP server on a dedicated background TThread (OFF by default).
  - Persistent password authentication -> permanent derived auth key + long-lived HttpOnly cookie (never expires).
  - Per-IP brute-force rate limiting (5 failures / 60s -> HTTP 429) and constant-time comparisons.
  - Thread-safe command queue drained on the LCL main thread (type text, remote nav, touchpad mouse,
    master volume/mute, power actions, Quick Editor for categories/PWA tiles, and magic-byte validated
    wallpaper/cover image uploads).
  - Pure-Pascal ISO/IEC 18004 QR Code encoder (Versions 1..4, EC Level L) & 10-foot QR/Password overlay.
}

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, ExtCtrls, LCLType, SyncObjs,
  fphttpserver, HTTPDefs, fpjson, jsonparser,
  uTypes, uI18n, uInputManager, uDialogCommon, uSystemPower, uUiAudio, uAudioControl;

type
  TQRBoolGrid = array of array of Boolean;

  TQRMatrix = record
    Size: Integer;
    Modules: TQRBoolGrid;
  end;

  TCompanionCmdKind = (
    ccNone,
    ccTypeText,
    ccSpecialKey,
    ccNav,
    ccMouseMove,
    ccMouseClick,
    ccMouseWheel,
    ccVolume,
    ccMuteToggle,
    ccPower,
    ccOpenUrl,
    ccEditorTileSave,
    ccEditorTileDelete,
    ccEditorTileMove,
    ccEditorTabSave,
    ccEditorTabDelete,
    ccEditorTabMove,
    ccUploadImage
  );

  TCompanionCmd = record
    Kind: TCompanionCmdKind;
    TextVal: string;
    StrVal1: string;
    StrVal2: string;
    StrVal3: string;
    StrVal4: string;
    StrVal5: string;
    StrVal6: string;
    IntVal1: Integer;
    IntVal2: Integer;
    IntVal3: Integer;
    BoolVal: Boolean;
    BoolVal2: Boolean;
  end;

  TCompanionFailBucket = record
    ClientIP: string;
    FailCount: Integer;
    WindowStartTick: QWord;
  end;

  TWebCompanionServer = class;

  TCompanionHttpThread = class(TThread)
  private
    FOwner: TWebCompanionServer;
    FPort: Integer;
    FStateLock: TCriticalSection;
    FReadyEvent: TEvent;
    FBoundOk: Boolean;
    FStartFailed: Boolean;
    FStartError: string;
    procedure HandleRequest(Sender: TObject; var ARequest: TFPHTTPConnectionRequest;
      var AResponse: TFPHTTPConnectionResponse);
    procedure HandleAcceptIdle(Sender: TObject);
    procedure SignalReady(ASuccess: Boolean; const AErr: string = '');
  protected
    procedure Execute; override;
  public
    constructor Create(AOwner: TWebCompanionServer; APort: Integer);
    destructor Destroy; override;
    procedure RequestShutdown;
    function WaitReady(ATimeoutMs: Cardinal; out ABoundOk, AFailed: Boolean; out AErr: string): Boolean;
  end;

  TWebCompanionServer = class
  private
    FLock: TCriticalSection;
    FThread: TCompanionHttpThread;
    FRunning: Boolean;
    FPort: Integer;
    FLanIP: string;
    FLocalIPs: array of string;
    FLastLanRefreshTick: QWord;
    FPassword: string;
    FSessionHashes: array of string;
    FLastError: string;
    FStateCoreJson: string;
    FCachedVol: Integer;
    FCachedMuted: Boolean;
    FLastAudioQueryTick: QWord;
    FLastClientTick: QWord;
    FEmbeddedHtmlCache: string;
    FQueue: array of TCompanionCmd;
    FFailBuckets: array of TCompanionFailBucket;
    function GetIsRunning: Boolean;
    function GetPassword: string;
    function GetLanIP: string;
    function GenerateRandomPassword: string;
    function GenerateRandomHex(ByteCount: Integer): string;
    function ConstantTimeEquals(const A, B: string): Boolean;
    function GetSessionsFilePath: string;
    procedure LoadPersistedSessionsLocked;
    procedure SavePersistedSessionsLocked;
    function IssueSessionToken: string;
    procedure RevokeSessionToken(const AToken: string);
    procedure TouchClientActivity;
    function ReadRequestHeader(ARequest: TFPHTTPConnectionRequest; const AName: string): string;
    function ReadRequestCookie(ARequest: TFPHTTPConnectionRequest; const ACookieName: string): string;
    function ExtractBearerToken(ARequest: TFPHTTPConnectionRequest): string;
    function IsHostAndOriginAllowed(ARequest: TFPHTTPConnectionRequest; const APath: string): Boolean;
    function IsRateLimited(const ClientIP: string): Boolean;
    procedure RecordAuthFailure(const ClientIP: string);
    procedure ClearAuthFailures(const ClientIP: string);
    function ValidateAuth(ARequest: TFPHTTPConnectionRequest;
      const BodyAuth: string; out PresentedToken: string): Boolean;
    procedure EnqueueCommand(const Cmd: TCompanionCmd);
    function GetEmbeddedCompanionHtml: string;
    function LoadCompanionHtml: string;
    function BuildStateResponseJson: string;
    function SaveUploadedImage(const TargetKind, RawB64: string; out RelPath, ErrMsg: string): Boolean;
    procedure DispatchHttpRequest(ARequest: TFPHTTPConnectionRequest;
      AResponse: TFPHTTPConnectionResponse);
  public
    constructor Create;
    destructor Destroy; override;
    function StartServer(APort: Integer; const APassword: string = ''): Boolean;
    procedure StopServer;
    function RestartServer(APort: Integer; const APassword: string = ''): Boolean;
    procedure SetPassword(const APassword: string);
    procedure RefreshLanIP;
    procedure UpdateStateSnapshot(const AJson: string);
    procedure UpdateCachedAudio(AVolPct: Integer; AMuted: Boolean; AInvalidate: Boolean = False);
    function HasRecentClient(AWindowMs: QWord = 12000): Boolean;
    function DequeueCommand(out Cmd: TCompanionCmd): Boolean;
    function ServerURL: string;
    property IsRunning: Boolean read GetIsRunning;
    property Port: Integer read FPort;
    property LanIP: string read GetLanIP;
    property Password: string read GetPassword;
    property LastError: string read FLastError;
  end;

function WebCompanion: TWebCompanionServer;
function DetectLocalLanIP: string;
function BuildQRCodeMatrix(const AText: string; out Matrix: TQRMatrix): Boolean;
procedure DrawQRCodeOnCanvas(ACanvas: TCanvas; const TargetRect: TRect; const Matrix: TQRMatrix);
function ShowCompanionQRDialog(AOwner: TComponent; const AAccentHex: string;
  AExternalMode: Boolean = False): Boolean;

implementation

uses
  {$IFDEF UNIX}
  BaseUnix, Process, FileUtil,
  {$ENDIF}
  Math, StrUtils, Base64, Sockets, ssockets;

const
  COMPANION_MAX_FAILS = 5;
  COMPANION_RATE_WINDOW_MS = QWord(60) * 1000;
  COMPANION_MAX_JSON_BYTES = 65536;
  COMPANION_MAX_UPLOAD_B64_BYTES = 9000000;
  COMPANION_MAX_UPLOAD_RAW_BYTES = 6 * 1024 * 1024;
  COMPANION_MAX_QUEUE = 128;
  COMPANION_MAX_SESSIONS = 64;
  COMPANION_MAX_CONCURRENT_CONNS = 24;
  COMPANION_MAX_HEADER_LINE = 8192;
  COMPANION_MAX_HEADER_COUNT = 64;
  COMPANION_MAX_HEADER_BYTES = 32768;

  // ISO/IEC 18004 Table C.1 format strings for EC Level L (01), Masks 0..7 (XORed with $5412)
  QR_FORMAT_L: array[0..7] of Word = (
    $77C4, $72F3, $7DAA, $789D, $662F, $6318, $6C41, $6976
  );

  FALLBACK_COMPANION_HTML =
    '<!DOCTYPE html><html><head><meta charset="UTF-8">' +
    '<meta name="viewport" content="width=device-width,initial-scale=1">' +
    '<title>TeleBento Companion</title>' +
    '<style>body{background:#0b0d14;color:#f4f4f8;font-family:sans-serif;padding:24px;text-align:center;}</style>' +
    '</head><body><h2>TeleBento Companion</h2>' +
    '<p>Companion HTML asset (assets/companion/index.html) was not found.</p></body></html>';

  // Built-in UTF-8 Base64 copy of assets/companion/index.html used automatically if external file is missing.
  EMBEDDED_COMPANION_B64: array[0..939] of string = (
    'PCFET0NUWVBFIGh0bWw+CjwhLS0gVEVMRUJFTlRPLUNPTVBBTklPTi1QUk9UTzo3IC0tPgo8aHRt',
    'bCBsYW5nPSJlbiI+CjxoZWFkPgo8bWV0YSBjaGFyc2V0PSJVVEYtOCI+CjxtZXRhIG5hbWU9InZp',
    'ZXdwb3J0IiBjb250ZW50PSJ3aWR0aD1kZXZpY2Utd2lkdGgsaW5pdGlhbC1zY2FsZT0xLG1heGlt',
    'dW0tc2NhbGU9MSx1c2VyLXNjYWxhYmxlPW5vLHZpZXdwb3J0LWZpdD1jb3ZlciI+CjxtZXRhIG5h',
    'bWU9InRoZW1lLWNvbG9yIiBjb250ZW50PSIjMGIwZDE0Ij4KPG1ldGEgbmFtZT0ibW9iaWxlLXdl',
    'Yi1hcHAtY2FwYWJsZSIgY29udGVudD0ieWVzIj4KPG1ldGEgbmFtZT0iYXBwbGUtbW9iaWxlLXdl',
    'Yi1hcHAtY2FwYWJsZSIgY29udGVudD0ieWVzIj4KPG1ldGEgbmFtZT0iYXBwbGUtbW9iaWxlLXdl',
    'Yi1hcHAtc3RhdHVzLWJhci1zdHlsZSIgY29udGVudD0iYmxhY2stdHJhbnNsdWNlbnQiPgo8bWV0',
    'YSBuYW1lPSJhcHBsZS1tb2JpbGUtd2ViLWFwcC10aXRsZSIgY29udGVudD0iVGVsZUJlbnRvIj4K',
    'PGxpbmsgcmVsPSJpY29uIiB0eXBlPSJpbWFnZS9wbmciIHNpemVzPSIyNTZ4MjU2IiBocmVmPSIv',
    'aWNvbi5wbmciPgo8bGluayByZWw9Imljb24iIHR5cGU9ImltYWdlL3N2Zyt4bWwiIGhyZWY9Ii9p',
    'Y29uLnN2ZyI+CjxsaW5rIHJlbD0ic2hvcnRjdXQgaWNvbiIgaHJlZj0iL2Zhdmljb24uaWNvIj4K',
    'PGxpbmsgcmVsPSJhcHBsZS10b3VjaC1pY29uIiBzaXplcz0iMjU2eDI1NiIgaHJlZj0iL2FwcGxl',
    'LXRvdWNoLWljb24ucG5nIj4KPGxpbmsgcmVsPSJtYW5pZmVzdCIgaHJlZj0iL21hbmlmZXN0Lmpz',
    'b24iPgo8dGl0bGU+VGVsZUJlbnRvIENvbXBhbmlvbjwvdGl0bGU+CjxzdHlsZT4KOnJvb3R7CiAg',
    'LS1iZzojMGIwZDE0Oy0tYmcyOiMxNDE4MjQ7LS1iZzM6IzFkMjIzMzstLWJvcmRlcjpyZ2JhKDI1',
    'NSwyNTUsMjU1LC4xKTsKICAtLXR4dDojZjRmNGY4Oy0tbXV0ZWQ6Izk0YTNiODstLWFjYzojMzhi',
    'ZGY4Oy0tYWNjMjojMDI4NGM3OwogIC0tb2s6IzIyYzU1ZTstLXdhcm46I2Y1OWUwYjstLWVycjoj',
    'ZWY0NDQ0Oy0tcjoxNHB4Owp9Cip7Ym94LXNpemluZzpib3JkZXItYm94Oy13ZWJraXQtdGFwLWhp',
    'Z2hsaWdodC1jb2xvcjp0cmFuc3BhcmVudDt9Cmh0bWwsYm9keXttYXJnaW46MDtwYWRkaW5nOjA7',
    'YmFja2dyb3VuZDp2YXIoLS1iZyk7Y29sb3I6dmFyKC0tdHh0KTtmb250LWZhbWlseTotYXBwbGUt',
    'c3lzdGVtLEJsaW5rTWFjU3lzdGVtRm9udCwiU2Vnb2UgVUkiLFJvYm90byxzYW5zLXNlcmlmO21p',
    'bi1oZWlnaHQ6MTAwJTtvdmVyc2Nyb2xsLWJlaGF2aW9yOm5vbmU7fQpidXR0b24saW5wdXQsdGV4',
    'dGFyZWEsc2VsZWN0e2ZvbnQ6aW5oZXJpdDtjb2xvcjppbmhlcml0O30KYnV0dG9ue2N1cnNvcjpw',
    'b2ludGVyO2JvcmRlcjoxcHggc29saWQgdmFyKC0tYm9yZGVyKTtiYWNrZ3JvdW5kOnZhcigtLWJn',
    'Myk7Ym9yZGVyLXJhZGl1czoxMnB4O3BhZGRpbmc6MTJweCAxNHB4O2ZvbnQtd2VpZ2h0OjYwMDt0',
    'cmFuc2l0aW9uOnRyYW5zZm9ybSAuMDhzLGJhY2tncm91bmQgLjE1cyxib3JkZXItY29sb3IgLjE1',
    'czt9CmJ1dHRvbjphY3RpdmV7dHJhbnNmb3JtOnNjYWxlKC45Nyk7fQpidXR0b24ucHJpbWFyeXti',
    'YWNrZ3JvdW5kOnZhcigtLWFjYyk7Y29sb3I6IzA2MTMxZjtib3JkZXItY29sb3I6dHJhbnNwYXJl',
    'bnQ7fQpidXR0b24uZGFuZ2Vye2JhY2tncm91bmQ6cmdiYSgyMzksNjgsNjgsLjE2KTtjb2xvcjoj',
    'ZmNhNWE1O2JvcmRlci1jb2xvcjpyZ2JhKDIzOSw2OCw2OCwuMzgpO30KYnV0dG9uLm9re2JhY2tn',
    'cm91bmQ6cmdiYSgzNCwxOTcsOTQsLjE4KTtjb2xvcjojODZlZmFjO2JvcmRlci1jb2xvcjpyZ2Jh',
    'KDM0LDE5Nyw5NCwuNCk7fQpidXR0b24uZ2hvc3R7YmFja2dyb3VuZDp0cmFuc3BhcmVudDtib3Jk',
    'ZXItY29sb3I6dmFyKC0tYm9yZGVyKTtjb2xvcjp2YXIoLS1tdXRlZCk7fQpidXR0b24uc217cGFk',
    'ZGluZzo4cHggMTBweDtmb250LXNpemU6MTNweDtib3JkZXItcmFkaXVzOjEwcHg7fQpidXR0b246',
    'ZGlzYWJsZWR7b3BhY2l0eTouNDU7Y3Vyc29yOm5vdC1hbGxvd2VkO30KaW5wdXQsdGV4dGFyZWEs',
    'c2VsZWN0e3dpZHRoOjEwMCU7YmFja2dyb3VuZDojMGYxMjFjO2JvcmRlcjoxcHggc29saWQgdmFy',
    'KC0tYm9yZGVyKTtib3JkZXItcmFkaXVzOjEycHg7cGFkZGluZzoxMnB4IDE0cHg7b3V0bGluZTpu',
    'b25lO2ZvbnQtc2l6ZToxNXB4O30KaW5wdXQ6Zm9jdXMsdGV4dGFyZWE6Zm9jdXMsc2VsZWN0OmZv',
    'Y3Vze2JvcmRlci1jb2xvcjp2YXIoLS1hY2MpO30KLmhpZGRlbntkaXNwbGF5Om5vbmUhaW1wb3J0',
    'YW50O30KLndyYXB7bWF4LXdpZHRoOjY4MHB4O21hcmdpbjowIGF1dG87cGFkZGluZzoxNHB4IDE0',
    'cHggOTJweDt9CmhlYWRlcntkaXNwbGF5OmZsZXg7YWxpZ24taXRlbXM6Y2VudGVyO2p1c3RpZnkt',
    'Y29udGVudDpzcGFjZS1iZXR3ZWVuO2dhcDoxMHB4O3BhZGRpbmc6MTJweCAxNnB4O2JhY2tncm91',
    'bmQ6cmdiYSgyMCwyNCwzNiwuOTIpO2JvcmRlci1ib3R0b206MXB4IHNvbGlkIHZhcigtLWJvcmRl',
    'cik7cG9zaXRpb246c3RpY2t5O3RvcDowO3otaW5kZXg6MjA7YmFja2Ryb3AtZmlsdGVyOmJsdXIo',
    'MTBweCk7fQouYnJhbmR7ZGlzcGxheTpmbGV4O2FsaWduLWl0ZW1zOmNlbnRlcjtnYXA6MTBweDt9',
    'Ci5kb3R7d2lkdGg6MTBweDtoZWlnaHQ6MTBweDtib3JkZXItcmFkaXVzOjUwJTtiYWNrZ3JvdW5k',
    'OnZhcigtLW9rKTtib3gtc2hhZG93OjAgMCAxMHB4IHZhcigtLW9rKTt9Ci5kb3Qub2Zme2JhY2tn',
    'cm91bmQ6dmFyKC0tZXJyKTtib3gtc2hhZG93Om5vbmU7fQouYnJhbmQgaDF7bWFyZ2luOjA7Zm9u',
    'dC1zaXplOjE2cHg7bGV0dGVyLXNwYWNpbmc6LjJweDt9Ci5icmFuZCBzbWFsbHtkaXNwbGF5OmJs',
    'b2NrO2ZvbnQtc2l6ZToxMXB4O2NvbG9yOnZhcigtLW11dGVkKTt9Ci5jYXJke2JhY2tncm91bmQ6',
    'dmFyKC0tYmcyKTtib3JkZXI6MXB4IHNvbGlkIHZhcigtLWJvcmRlcik7Ym9yZGVyLXJhZGl1czp2',
    'YXIoLS1yKTtwYWRkaW5nOjE2cHg7bWFyZ2luLWJvdHRvbToxNHB4O30KLmNhcmQgaDJ7bWFyZ2lu',
    'OjAgMCAxMHB4O2ZvbnQtc2l6ZToxNXB4O2NvbG9yOnZhcigtLWFjYyk7bGV0dGVyLXNwYWNpbmc6',
    'LjNweDt0ZXh0LXRyYW5zZm9ybTp1cHBlcmNhc2U7fQoucm93e2Rpc3BsYXk6ZmxleDtnYXA6OHB4',
    'O2FsaWduLWl0ZW1zOmNlbnRlcjt9Ci5yb3cud3JhcC1ye2ZsZXgtd3JhcDp3cmFwO30KLmdyb3d7',
    'ZmxleDoxO30KLm11dGVke2NvbG9yOnZhcigtLW11dGVkKTtmb250LXNpemU6MTNweDt9Ci5hdXRo',
    'LWJveHttYXgtd2lkdGg6MzgwcHg7bWFyZ2luOjEwdmggYXV0byAwO3RleHQtYWxpZ246Y2VudGVy',
    'O30KLnBhc3Mtcm93e2Rpc3BsYXk6ZmxleDtnYXA6OHB4O2FsaWduLWl0ZW1zOmNlbnRlcjttYXJn',
    'aW46MTRweCAwO30KLnBhc3MtaW5wdXR7Zm9udC1zaXplOjE4cHg7bGV0dGVyLXNwYWNpbmc6MXB4',
    'O3BhZGRpbmc6MTNweCAxNHB4O2ZvbnQtd2VpZ2h0OjYwMDt9Ci5uYXZ7cG9zaXRpb246Zml4ZWQ7',
    'bGVmdDowO3JpZ2h0OjA7Ym90dG9tOjA7YmFja2dyb3VuZDpyZ2JhKDE1LDE4LDI4LC45Nik7Ym9y',
    'ZGVyLXRvcDoxcHggc29saWQgdmFyKC0tYm9yZGVyKTtkaXNwbGF5OmZsZXg7ei1pbmRleDozMDtw',
    'YWRkaW5nLWJvdHRvbTplbnYoc2FmZS1hcmVhLWluc2V0LWJvdHRvbSk7fQoubmF2IGJ1dHRvbntm',
    'bGV4OjE7Ym9yZGVyOm5vbmU7Ym9yZGVyLXJhZGl1czowO2JhY2tncm91bmQ6dHJhbnNwYXJlbnQ7',
    'Y29sb3I6dmFyKC0tbXV0ZWQpO3BhZGRpbmc6MTJweCA2cHg7Zm9udC1zaXplOjEycHg7ZGlzcGxh',
    'eTpmbGV4O2ZsZXgtZGlyZWN0aW9uOmNvbHVtbjthbGlnbi1pdGVtczpjZW50ZXI7Z2FwOjRweDt9',
    'Ci5uYXYgYnV0dG9uLmFjdGl2ZXtjb2xvcjp2YXIoLS1hY2MpO2JhY2tncm91bmQ6cmdiYSg1Niwx',
    'ODksMjQ4LC4xKTt9Ci5uYXYgc3Bhbi5pY297Zm9udC1zaXplOjE5cHg7bGluZS1oZWlnaHQ6MTt9',
    'Ci50b3VjaHBhZHtoZWlnaHQ6MjAwcHg7YmFja2dyb3VuZDpsaW5lYXItZ3JhZGllbnQoMTQ1ZGVn',
    'LCMxMTE2MjYsIzE3MWQzMSk7Ym9yZGVyOjFweCBzb2xpZCByZ2JhKDU2LDE4OSwyNDgsLjI4KTti',
    'b3JkZXItcmFkaXVzOjE2cHg7cG9zaXRpb246cmVsYXRpdmU7dG91Y2gtYWN0aW9uOm5vbmU7dXNl',
    'ci1zZWxlY3Q6bm9uZTtkaXNwbGF5OmZsZXg7YWxpZ24taXRlbXM6Y2VudGVyO2p1c3RpZnktY29u',
    'dGVudDpjZW50ZXI7Y29sb3I6cmdiYSgxNDgsMTYzLDE4NCwuNTUpO2ZvbnQtc2l6ZToxM3B4O2Zv',
    'bnQtd2VpZ2h0OjYwMDttYXJnaW4tYm90dG9tOjEwcHg7fQouZHBhZHtkaXNwbGF5OmdyaWQ7Z3Jp',
    'ZC10ZW1wbGF0ZS1jb2x1bW5zOnJlcGVhdCgzLDFmcik7Z2FwOjhweDttYXgtd2lkdGg6MjcwcHg7',
    'bWFyZ2luOjAgYXV0byAxMnB4O30KLmRwYWQgYnV0dG9ue2hlaWdodDo1NnB4O2ZvbnQtc2l6ZToy',
    'MHB4O2Rpc3BsYXk6ZmxleDthbGlnbi1pdGVtczpjZW50ZXI7anVzdGlmeS1jb250ZW50OmNlbnRl',
    'cjt9Ci5kcGFkIGJ1dHRvbi5zbXtmb250LXNpemU6MTNweDtwYWRkaW5nOjZweDtiYWNrZ3JvdW5k',
    'OnJnYmEoMjU1LDI1NSwyNTUsLjA0NSk7Ym9yZGVyLWNvbG9yOnJnYmEoMjU1LDI1NSwyNTUsLjEy',
    'KTtjb2xvcjojY2JkNWUxO30KLmRwYWQgLm9rYnRue2JhY2tncm91bmQ6dmFyKC0tYWNjKTtjb2xv',
    'cjojMDYxMzFmO2ZvbnQtc2l6ZToxNnB4O2ZvbnQtd2VpZ2h0OjgwMDt9Ci5ncmlkMntkaXNwbGF5',
    'OmdyaWQ7Z3JpZC10ZW1wbGF0ZS1jb2x1bW5zOjFmciAxZnI7Z2FwOjhweDt9Ci5ncmlkM3tkaXNw',
    'bGF5OmdyaWQ7Z3JpZC10ZW1wbGF0ZS1jb2x1bW5zOnJlcGVhdCgzLDFmcik7Z2FwOjhweDt9Ci5n',
    'cmlkNHtkaXNwbGF5OmdyaWQ7Z3JpZC10ZW1wbGF0ZS1jb2x1bW5zOnJlcGVhdCg0LDFmcik7Z2Fw',
    'OjhweDt9Ci5jaGlwYmFye2Rpc3BsYXk6ZmxleDtnYXA6OHB4O292ZXJmbG93LXg6YXV0bztwYWRk',
    'aW5nLWJvdHRvbTo2cHg7bWFyZ2luLWJvdHRvbToxMHB4O30KLmNoaXB7d2hpdGUtc3BhY2U6bm93',
    'cmFwO3BhZGRpbmc6OHB4IDE0cHg7Ym9yZGVyLXJhZGl1czo5OTlweDtmb250LXNpemU6MTNweDti',
    'YWNrZ3JvdW5kOnZhcigtLWJnMyk7fQouY2hpcC5hY3RpdmV7YmFja2dyb3VuZDp2YXIoLS1hY2Mp',
    'O2NvbG9yOiMwNjEzMWY7Ym9yZGVyLWNvbG9yOnRyYW5zcGFyZW50O30KLnRpbGUtaXRlbXtkaXNw',
    'bGF5OmZsZXg7YWxpZ24taXRlbXM6Y2VudGVyO2dhcDoxMHB4O3BhZGRpbmc6MTFweDtib3JkZXIt',
    'cmFkaXVzOjEycHg7YmFja2dyb3VuZDojMGYxMzIwO2JvcmRlcjoxcHggc29saWQgdmFyKC0tYm9y',
    'ZGVyKTttYXJnaW4tYm90dG9tOjhweDt9Ci50aWxlLXN3YXRjaHt3aWR0aDoxMHB4O2hlaWdodDo0',
    'MnB4O2JvcmRlci1yYWRpdXM6NnB4O2ZsZXgtc2hyaW5rOjA7fQoudGlsZS1tZXRhe2ZsZXg6MTtt',
    'aW4td2lkdGg6MDt9Ci50aWxlLXRpdGxle2ZvbnQtd2VpZ2h0OjcwMDtmb250LXNpemU6MTRweDt3',
    'aGl0ZS1zcGFjZTpub3dyYXA7b3ZlcmZsb3c6aGlkZGVuO3RleHQtb3ZlcmZsb3c6ZWxsaXBzaXM7',
    'fQoudGlsZS1zdWJ7Zm9udC1zaXplOjEycHg7Y29sb3I6dmFyKC0tbXV0ZWQpO3doaXRlLXNwYWNl',
    'Om5vd3JhcDtvdmVyZmxvdzpoaWRkZW47dGV4dC1vdmVyZmxvdzplbGxpcHNpczt9Ci5iYWRnZXtk',
    'aXNwbGF5OmlubGluZS1ibG9jaztwYWRkaW5nOjJweCA3cHg7Ym9yZGVyLXJhZGl1czo2cHg7Zm9u',
    'dC1zaXplOjEwcHg7Zm9udC13ZWlnaHQ6NzAwO3RleHQtdHJhbnNmb3JtOnVwcGVyY2FzZTtiYWNr',
    'Z3JvdW5kOnJnYmEoNTYsMTg5LDI0OCwuMTYpO2NvbG9yOnZhcigtLWFjYyk7bWFyZ2luLWxlZnQ6',
    'NnB4O30KLnN3YXRjaGVze2Rpc3BsYXk6ZmxleDtnYXA6OHB4O2ZsZXgtd3JhcDp3cmFwO21hcmdp',
    'bjo4cHggMDt9Ci5zd3t3aWR0aDozMHB4O2hlaWdodDozMHB4O2JvcmRlci1yYWRpdXM6NTAlO2Jv',
    'cmRlcjoycHggc29saWQgdHJhbnNwYXJlbnQ7cGFkZGluZzowO30KLnN3LnNlbHtib3JkZXItY29s',
    'b3I6I2ZmZjt0cmFuc2Zvcm06c2NhbGUoMS4xMik7fQouZmllbGR7bWFyZ2luLWJvdHRvbToxMHB4',
    'O30KLmZpZWxkIGxhYmVse2Rpc3BsYXk6YmxvY2s7Zm9udC1zaXplOjEycHg7Y29sb3I6dmFyKC0t',
    'bXV0ZWQpO21hcmdpbi1ib3R0b206NHB4O2ZvbnQtd2VpZ2h0OjYwMDt9Ci50b2FzdHtwb3NpdGlv',
    'bjpmaXhlZDt0b3A6NjhweDtsZWZ0OjUwJTt0cmFuc2Zvcm06dHJhbnNsYXRlWCgtNTAlKTtiYWNr',
    'Z3JvdW5kOiMxZTI5M2I7Y29sb3I6I2ZmZjtib3JkZXI6MXB4IHNvbGlkIHZhcigtLWFjYyk7cGFk',
    'ZGluZzoxMHB4IDE4cHg7Ym9yZGVyLXJhZGl1czo5OTlweDtmb250LXNpemU6MTNweDtmb250LXdl',
    'aWdodDo2MDA7ei1pbmRleDo1MDtib3gtc2hhZG93OjAgOHB4IDI0cHggcmdiYSgwLDAsMCwuNDUp',
    'O29wYWNpdHk6MDtwb2ludGVyLWV2ZW50czpub25lO3RyYW5zaXRpb246b3BhY2l0eSAuMnM7fQou',
    'dG9hc3Quc2hvd3tvcGFjaXR5OjE7fQoudm9sLXJhbmdle2FjY2VudC1jb2xvcjp2YXIoLS1hY2Mp',
    'O3BhZGRpbmc6MDtoZWlnaHQ6MzZweDt9Ci5jb25maXJtLWJhcntiYWNrZ3JvdW5kOnJnYmEoMjM5',
    'LDY4LDY4LC4xMik7Ym9yZGVyOjFweCBzb2xpZCByZ2JhKDIzOSw2OCw2OCwuNCk7Ym9yZGVyLXJh',
    'ZGl1czoxMnB4O3BhZGRpbmc6MTBweCAxMnB4O21hcmdpbi10b3A6MTBweDtkaXNwbGF5OmZsZXg7',
    'YWxpZ24taXRlbXM6Y2VudGVyO2p1c3RpZnktY29udGVudDpzcGFjZS1iZXR3ZWVuO2dhcDo4cHg7',
    'Zm9udC1zaXplOjEzcHg7fQo8L3N0eWxlPgo8L2hlYWQ+Cjxib2R5Pgo8aGVhZGVyIGlkPSJ0b3BC',
    'YXIiIGNsYXNzPSJoaWRkZW4iPgogIDxkaXYgY2xhc3M9ImJyYW5kIj4KICAgIDxkaXYgaWQ9InN0',
    'YXR1c0RvdCIgY2xhc3M9ImRvdCI+PC9kaXY+CiAgICA8ZGl2PgogICAgICA8aDE+VGVsZUJlbnRv',
    'IENvbXBhbmlvbjwvaDE+CiAgICAgIDxzbWFsbCBpZD0ic3RhdHVzU3ViIj5MQU4gQ29ubmVjdGVk',
    'PC9zbWFsbD4KICAgIDwvZGl2PgogIDwvZGl2PgogIDxidXR0b24gaWQ9ImJ0bkxvZ291dCIgY2xh',
    'c3M9Imdob3N0IHNtIj5Mb2dvdXQ8L2J1dHRvbj4KPC9oZWFkZXI+Cgo8ZGl2IGlkPSJ0b2FzdCIg',
    'Y2xhc3M9InRvYXN0Ij48L2Rpdj4KCjxzZWN0aW9uIGlkPSJsb2dpblZpZXciIGNsYXNzPSJ3cmFw',
    'Ij4KICA8ZGl2IGNsYXNzPSJjYXJkIGF1dGgtYm94Ij4KICAgIDxoMSBzdHlsZT0ibWFyZ2luOjAg',
    'MCA2cHg7Zm9udC1zaXplOjIycHg7Ij5UZWxlQmVudG8gQ29tcGFuaW9uPC9oMT4KICAgIDxwIGNs',
    'YXNzPSJtdXRlZCIgaWQ9ImxibFBhc3NIZWxwIj5FbnRlciB0aGUgQ29tcGFuaW9uIHBhc3N3b3Jk',
    'IHNob3duIG9uIHlvdXIgVFYgc2NyZWVuLjwvcD4KICAgIDxkaXYgY2xhc3M9InBhc3Mtcm93Ij4K',
    'ICAgICAgPGlucHV0IGlkPSJwYXNzSW5wdXQiIGNsYXNzPSJwYXNzLWlucHV0IGdyb3ciIHR5cGU9',
    'InBhc3N3b3JkIiBhdXRvY29tcGxldGU9ImN1cnJlbnQtcGFzc3dvcmQiIHBsYWNlaG9sZGVyPSJQ',
    'YXNzd29yZCI+CiAgICAgIDxidXR0b24gaWQ9ImJ0blNob3dQYXNzIiB0eXBlPSJidXR0b24iIGNs',
    'YXNzPSJnaG9zdCBzbSI+U2hvdzwvYnV0dG9uPgogICAgPC9kaXY+CiAgICA8YnV0dG9uIGlkPSJi',
    'dG5Mb2dpbiIgY2xhc3M9InByaW1hcnkiIHN0eWxlPSJ3aWR0aDoxMDAlOyI+Q29ubmVjdDwvYnV0',
    'dG9uPgogICAgPHAgaWQ9ImxvZ2luRXJyIiBjbGFzcz0ibXV0ZWQiIHN0eWxlPSJjb2xvcjojZmNh',
    'NWE1O21hcmdpbi10b3A6MTBweDsiPjwvcD4KICA8L2Rpdj4KPC9zZWN0aW9uPgoKPG1haW4gaWQ9',
    'ImFwcFZpZXciIGNsYXNzPSJ3cmFwIGhpZGRlbiI+CiAgPCEtLSBUQUIgMTogU0VORC1UTy1UViAm',
    'IEtFWUJPQVJEIC0tPgogIDxzZWN0aW9uIGlkPSJ0YWJLYiI+CiAgICA8ZGl2IGNsYXNzPSJjYXJk',
    'Ij4KICAgICAgPGgyIGlkPSJoU2VuZFVybCI+U2VuZCBVUkwgdG8gVFY8L2gyPgogICAgICA8cCBj',
    'bGFzcz0ibXV0ZWQiIGlkPSJsYmxTZW5kVXJsSGVscCIgc3R5bGU9Im1hcmdpbi10b3A6MDsiPlBh',
    'c3RlIGFueSB3ZWJzaXRlLCBZb3VUdWJlIGxpbmssIG9yIGRpcmVjdCB2aWRlbyBzdHJlYW0gKC5t',
    'M3U4IC8gLm1wNCkgdG8gb3BlbiBpdCBmdWxsc2NyZWVuIG9uIHRoZSBUVi48L3A+CiAgICAgIDxk',
    'aXYgY2xhc3M9ImZpZWxkIj4KICAgICAgICA8aW5wdXQgaWQ9InNlbmRVcmxJbnB1dCIgdHlwZT0i',
    'dXJsIiBhdXRvY29tcGxldGU9Im9mZiIgYXV0b2NvcnJlY3Q9Im9mZiIgYXV0b2NhcGl0YWxpemU9',
    'Im9mZiIgc3BlbGxjaGVjaz0iZmFsc2UiIHBsYWNlaG9sZGVyPSJodHRwczovL3lvdXR1YmUuY29t',
    'Ly4uLiBvciAubTN1OCAvIC5tcDQiPgogICAgICA8L2Rpdj4KICAgICAgPGRpdiBjbGFzcz0iZmll',
    'bGQiPgogICAgICAgIDxzZWxlY3QgaWQ9InNlbmRVcmxNb2RlIj4KICAgICAgICAgIDxvcHRpb24g',
    'dmFsdWU9ImF1dG8iIGlkPSJvcHRNb2RlQXV0byI+QXV0byAoQnJvd3NlciAvIE1QViBmb3Igdmlk',
    'ZW8gc3RyZWFtcyk8L29wdGlvbj4KICAgICAgICAgIDxvcHRpb24gdmFsdWU9InNtYXJ0dHYiIGlk',
    'PSJvcHRNb2RlU21hcnRUdiI+U21hcnQgVFYgMTAtZm9vdCAoWW91VHViZSBUVik8L29wdGlvbj4K',
    'ICAgICAgICAgIDxvcHRpb24gdmFsdWU9ImJyb3dzZXIiIGlkPSJvcHRNb2RlQnJvd3NlciI+QnJv',
    'd3NlciAoUFdBIEZ1bGxzY3JlZW4pPC9vcHRpb24+CiAgICAgICAgICA8b3B0aW9uIHZhbHVlPSJt',
    'cHYiIGlkPSJvcHRNb2RlTXB2Ij5NUFYgUGxheWVyIChEaXJlY3QgLyB5dC1kbHApPC9vcHRpb24+',
    'CiAgICAgICAgPC9zZWxlY3Q+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGNsYXNzPSJyb3ciPgog',
    'ICAgICAgIDxidXR0b24gaWQ9ImJ0bk9wZW5VcmxUdiIgY2xhc3M9InByaW1hcnkgZ3JvdyI+T3Bl',
    'biBvbiBUVjwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blNhdmVVcmxUaWxlIiBjbGFz',
    'cz0ib2siPisgVGlsZTwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkNsZWFyVXJsIiBj',
    'bGFzcz0iZ2hvc3Qgc20iIHRpdGxlPSJDbGVhciI+4pyVPC9idXR0b24+CiAgICAgIDwvZGl2Pgog',
    'ICAgPC9kaXY+CgogICAgPGRpdiBjbGFzcz0iY2FyZCI+CiAgICAgIDxoMiBpZD0iaEtiVGl0bGUi',
    'PktleWJvYXJkICZhbXA7IFBhc3RlPC9oMj4KICAgICAgPHAgY2xhc3M9Im11dGVkIiBpZD0ibGJs',
    'S2JIZWxwIiBzdHlsZT0ibWFyZ2luLXRvcDowOyI+VHlwZSBvciBwYXN0ZSBwYXNzd29yZHMsIGVt',
    'YWlscywgb3IgbG9uZyBVUkxzIGZyb20geW91ciBwaG9uZSBkaXJlY3RseSBpbnRvIHRoZSBhY3Rp',
    'dmUgVFYgYXBwLjwvcD4KICAgICAgPGRpdiBjbGFzcz0iZmllbGQiPgogICAgICAgIDx0ZXh0YXJl',
    'YSBpZD0ia2JUZXh0IiByb3dzPSIzIiBhdXRvY29tcGxldGU9Im9mZiIgYXV0b2NvcnJlY3Q9Im9m',
    'ZiIgYXV0b2NhcGl0YWxpemU9Im9mZiIgc3BlbGxjaGVjaz0iZmFsc2UiIHBsYWNlaG9sZGVyPSJU',
    'eXBlIG9yIHBhc3RlIHRleHQgaGVyZS4uLiI+PC90ZXh0YXJlYT4KICAgICAgICA8aW5wdXQgaWQ9',
    'ImtiUGFzcyIgdHlwZT0icGFzc3dvcmQiIGNsYXNzPSJoaWRkZW4iIGF1dG9jb21wbGV0ZT0ib2Zm',
    'IiBwbGFjZWhvbGRlcj0iUGFzdGUgcGFzc3dvcmQgaGVyZS4uLiI+CiAgICAgIDwvZGl2PgogICAg',
    'ICA8ZGl2IGNsYXNzPSJyb3ciIHN0eWxlPSJtYXJnaW4tYm90dG9tOjEwcHg7Ij4KICAgICAgICA8',
    'YnV0dG9uIGlkPSJidG5TZW5kVGV4dCIgY2xhc3M9InByaW1hcnkgZ3JvdyI+U2VuZCB0byBUVjwv',
    'YnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blNlbmRFbnRlciIgY2xhc3M9Im9rIGdyb3ci',
    'PlNlbmQgKyBFbnRlcjwvYnV0dG9uPgogICAgICA8L2Rpdj4KICAgICAgPGRpdiBjbGFzcz0icm93',
    'IHdyYXAtciI+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuVG9nZ2xlTWFzayIgY2xhc3M9InNtIGdo',
    'b3N0Ij5QYXNzd29yZCBNb2RlPC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuQ2xlYXJU',
    'ZXh0IiBjbGFzcz0ic20gZ2hvc3QiPkNsZWFyPC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgPC9k',
    'aXY+CiAgICA8ZGl2IGNsYXNzPSJjYXJkIj4KICAgICAgPGgyIGlkPSJoUXVpY2tLZXlzIj5RdWlj',
    'ayBLZXlzPC9oMj4KICAgICAgPGRpdiBjbGFzcz0iZ3JpZDQiPgogICAgICAgIDxidXR0b24gY2xh',
    'c3M9InNtIiBkYXRhLWtleT0iZW50ZXIiPkVudGVyPC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBj',
    'bGFzcz0ic20iIGRhdGEta2V5PSJiYWNrc3BhY2UiPkJhY2tzcDwvYnV0dG9uPgogICAgICAgIDxi',
    'dXR0b24gY2xhc3M9InNtIiBkYXRhLWtleT0iZXNjIj5Fc2M8L2J1dHRvbj4KICAgICAgICA8YnV0',
    'dG9uIGNsYXNzPSJzbSIgZGF0YS1rZXk9InNwYWNlIj5TcGFjZTwvYnV0dG9uPgogICAgICA8L2Rp',
    'dj4KICAgIDwvZGl2PgogIDwvc2VjdGlvbj4KCiAgPCEtLSBUQUIgMjogUkVNT1RFICYgVE9VQ0hQ',
    'QUQgLS0+CiAgPHNlY3Rpb24gaWQ9InRhYlJlbW90ZSIgY2xhc3M9ImhpZGRlbiI+CiAgICA8ZGl2',
    'IGNsYXNzPSJjYXJkIj4KICAgICAgPGgyIGlkPSJoVG91Y2hwYWQiPlRvdWNocGFkPC9oMj4KICAg',
    'ICAgPGRpdiBpZD0idG91Y2hwYWQiIGNsYXNzPSJ0b3VjaHBhZCI+RHJhZyB0byBtb3ZlIGN1cnNv',
    'ciDCtyBUYXAgdG8gY2xpY2s8L2Rpdj4KICAgICAgPGRpdiBjbGFzcz0iZ3JpZDQiPgogICAgICAg',
    'IDxidXR0b24gaWQ9ImJ0bkxDbGljayIgY2xhc3M9InNtIj5MZWZ0IENsaWNrPC9idXR0b24+CiAg',
    'ICAgICAgPGJ1dHRvbiBpZD0iYnRuUkNsaWNrIiBjbGFzcz0ic20iPlJpZ2h0IENsaWNrPC9idXR0',
    'b24+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuU2Nyb2xsVXAiIGNsYXNzPSJzbSI+U2Nyb2xsIOKW',
    'sjwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blNjcm9sbERuIiBjbGFzcz0ic20iPlNj',
    'cm9sbCDilrw8L2J1dHRvbj4KICAgICAgPC9kaXY+CiAgICA8L2Rpdj4KCiAgICA8ZGl2IGNsYXNz',
    'PSJjYXJkIj4KICAgICAgPGgyIGlkPSJoRHBhZCI+VFYgUmVtb3RlPC9oMj4KICAgICAgPGRpdiBj',
    'bGFzcz0iZHBhZCI+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuRHBhZEluZm8iIGNsYXNzPSJzbSIg',
    'ZGF0YS1uYXY9ImNvbnRleHRNZW51Ij5JbmZvPC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBkYXRh',
    'LW5hdj0idXAiPuKWsjwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkRwYWRHdWlkZSIg',
    'Y2xhc3M9InNtIiBkYXRhLW5hdj0iaXB0dkd1aWRlIj5HdWlkZTwvYnV0dG9uPgogICAgICAgIDxi',
    'dXR0b24gZGF0YS1uYXY9ImxlZnQiPuKXhDwvYnV0dG9uPgogICAgICAgIDxidXR0b24gY2xhc3M9',
    'Im9rYnRuIiBkYXRhLW5hdj0iY29uZmlybSI+T0s8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGRh',
    'dGEtbmF2PSJyaWdodCI+4pa6PC9idXR0b24+CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuRHBhZEJh',
    'Y2siIGNsYXNzPSJzbSIgZGF0YS1uYXY9ImJhY2siPkJhY2s8L2J1dHRvbj4KICAgICAgICA8YnV0',
    'dG9uIGRhdGEtbmF2PSJkb3duIj7ilrw8L2J1dHRvbj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5E',
    'cGFkTWVudSIgY2xhc3M9InNtIiBkYXRhLW5hdj0icXVpY2tQYW5lbCI+TWVudTwvYnV0dG9uPgog',
    'ICAgICA8L2Rpdj4KICAgICAgPGRpdiBjbGFzcz0iZ3JpZDMiPgogICAgICAgIDxidXR0b24gY2xh',
    'c3M9InNtIiBkYXRhLW5hdj0icHJldlRhYiI+4peEIFRhYjwvYnV0dG9uPgogICAgICAgIDxidXR0',
    'b24gY2xhc3M9InNtIiBkYXRhLW5hdj0ibmV4dFRhYiI+VGFiIOKWujwvYnV0dG9uPgogICAgICAg',
    'IDxidXR0b24gaWQ9ImJ0bkNsb3NlQXBwIiBjbGFzcz0ic20gZGFuZ2VyIiBkYXRhLW5hdj0ia2ls',
    'bEV4dGVybmFsQXBwIj5DbG9zZSBBcHA8L2J1dHRvbj4KICAgICAgPC9kaXY+CiAgICAgIDxkaXYg',
    'Y2xhc3M9ImdyaWQyIiBzdHlsZT0ibWFyZ2luLXRvcDo4cHg7Ij4KICAgICAgICA8YnV0dG9uIGlk',
    'PSJidG5OYXZTZXR0aW5ncyIgY2xhc3M9InNtIiBkYXRhLW5hdj0ic2V0dGluZ3MiPuKamSBTZXR0',
    'aW5nczwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bk5hdlBvd2VyIiBjbGFzcz0ic20i',
    'IGRhdGEtbmF2PSJwb3dlck1lbnUiPuKPuyBQb3dlciBNZW51PC9idXR0b24+CiAgICAgIDwvZGl2',
    'PgogICAgICA8ZGl2IGlkPSJsaXZlVHZCYXIiIGNsYXNzPSJoaWRkZW4iIHN0eWxlPSJtYXJnaW4t',
    'dG9wOjEwcHg7cGFkZGluZy10b3A6MTBweDtib3JkZXItdG9wOjFweCBzb2xpZCB2YXIoLS1ib3Jk',
    'ZXIpOyI+CiAgICAgICAgPGRpdiBjbGFzcz0ibXV0ZWQiIHN0eWxlPSJmb250LXNpemU6MTFweDtm',
    'b250LXdlaWdodDo3MDA7bGV0dGVyLXNwYWNpbmc6LjA2ZW07dGV4dC10cmFuc2Zvcm06dXBwZXJj',
    'YXNlO21hcmdpbi1ib3R0b206NnB4O2NvbG9yOnZhcigtLWFjYyk7Ij5MaXZlIFRWPC9kaXY+CiAg',
    'ICAgICAgPGRpdiBjbGFzcz0iZ3JpZDQiPgogICAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20gcHJp',
    'bWFyeSIgZGF0YS1uYXY9ImlwdHZMaXN0Ij5MaXN0PC9idXR0b24+CiAgICAgICAgICA8YnV0dG9u',
    'IGNsYXNzPSJzbSIgZGF0YS1uYXY9ImlwdHZGaWx0ZXIiPkZpbHRlcjwvYnV0dG9uPgogICAgICAg',
    'ICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEtbmF2PSJpcHR2RmF2Ij7imIUgRmF2PC9idXR0b24+',
    'CiAgICAgICAgICA8YnV0dG9uIGNsYXNzPSJzbSIgZGF0YS1uYXY9ImlwdHZQcm92aWRlciI+UHJv',
    'dmlkZXI8L2J1dHRvbj4KICAgICAgICA8L2Rpdj4KICAgICAgPC9kaXY+CiAgICA8L2Rpdj4KCiAg',
    'ICA8ZGl2IGNsYXNzPSJjYXJkIj4KICAgICAgPGgyIGlkPSJoVm9sdW1lIj5BdWRpbyBWb2x1bWU8',
    'L2gyPgogICAgICA8ZGl2IGNsYXNzPSJyb3ciPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bk11dGUi',
    'IGNsYXNzPSJzbSI+TXV0ZTwvYnV0dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blZvbERuIiBj',
    'bGFzcz0ic20iPuKIkjwvYnV0dG9uPgogICAgICAgIDxpbnB1dCBpZD0idm9sU2xpZGVyIiBjbGFz',
    'cz0idm9sLXJhbmdlIGdyb3ciIHR5cGU9InJhbmdlIiBtaW49IjAiIG1heD0iMTAwIiB2YWx1ZT0i',
    'NTAiPgogICAgICAgIDxidXR0b24gaWQ9ImJ0blZvbFVwIiBjbGFzcz0ic20iPis8L2J1dHRvbj4K',
    'ICAgICAgICA8c3BhbiBpZD0idm9sTGJsIiBzdHlsZT0ibWluLXdpZHRoOjQwcHg7dGV4dC1hbGln',
    'bjpyaWdodDtmb250LXdlaWdodDo3MDA7Zm9udC1zaXplOjEzcHg7Ij41MCU8L3NwYW4+CiAgICAg',
    'IDwvZGl2PgogICAgPC9kaXY+CgogICAgPGRpdiBjbGFzcz0iY2FyZCI+CiAgICAgIDxoMiBpZD0i',
    'aFBvd2VyIj5TeXN0ZW0gUG93ZXI8L2gyPgogICAgICA8ZGl2IGNsYXNzPSJncmlkMyI+CiAgICAg',
    'ICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEtcG93ZXI9InN1c3BlbmQiPlNsZWVwPC9idXR0b24+',
    'CiAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20iIGRhdGEtcG93ZXI9InJlYm9vdCI+UmVib290PC9i',
    'dXR0b24+CiAgICAgICAgPGJ1dHRvbiBjbGFzcz0ic20gZGFuZ2VyIiBkYXRhLXBvd2VyPSJzaHV0',
    'ZG93biI+UG93ZXIgT2ZmPC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGlkPSJwb3dl',
    'ckNvbmZpcm0iIGNsYXNzPSJjb25maXJtLWJhciBoaWRkZW4iPgogICAgICAgIDxzcGFuIGlkPSJw',
    'b3dlckNvbmZpcm1UeHQiPkNvbmZpcm0gYWN0aW9uPzwvc3Bhbj4KICAgICAgICA8ZGl2IGNsYXNz',
    'PSJyb3ciPgogICAgICAgICAgPGJ1dHRvbiBpZD0iYnRuUG93ZXJZZXMiIGNsYXNzPSJzbSBkYW5n',
    'ZXIiPkNvbmZpcm08L2J1dHRvbj4KICAgICAgICAgIDxidXR0b24gaWQ9ImJ0blBvd2VyTm8iIGNs',
    'YXNzPSJzbSBnaG9zdCI+Q2FuY2VsPC9idXR0b24+CiAgICAgICAgPC9kaXY+CiAgICAgIDwvZGl2',
    'PgogICAgPC9kaXY+CiAgPC9zZWN0aW9uPgoKICA8IS0tIFRBQiAzOiBRVUlDSyBFRElUT1IgLS0+',
    'CiAgPHNlY3Rpb24gaWQ9InRhYkVkaXRvciIgY2xhc3M9ImhpZGRlbiI+CiAgICA8ZGl2IGNsYXNz',
    'PSJjYXJkIj4KICAgICAgPGRpdiBjbGFzcz0icm93IiBzdHlsZT0ianVzdGlmeS1jb250ZW50OnNw',
    'YWNlLWJldHdlZW47bWFyZ2luLWJvdHRvbTo4cHg7Ij4KICAgICAgICA8aDIgaWQ9ImhDYXRzIiBz',
    'dHlsZT0ibWFyZ2luOjA7Ij5DYXRlZ29yaWVzPC9oMj4KICAgICAgICA8YnV0dG9uIGlkPSJidG5B',
    'ZGRDYXQiIGNsYXNzPSJzbSBwcmltYXJ5Ij4rIENhdGVnb3J5PC9idXR0b24+CiAgICAgIDwvZGl2',
    'PgogICAgICA8ZGl2IGlkPSJjYXRCYXIiIGNsYXNzPSJjaGlwYmFyIj48L2Rpdj4KICAgICAgPGRp',
    'diBjbGFzcz0icm93IHdyYXAtciIgc3R5bGU9Im1hcmdpbi1ib3R0b206NnB4OyI+CiAgICAgICAg',
    'PGJ1dHRvbiBpZD0iYnRuQ2F0TGVmdCIgY2xhc3M9InNtIj7il4QgTW92ZTwvYnV0dG9uPgogICAg',
    'ICAgIDxidXR0b24gaWQ9ImJ0bkNhdFJpZ2h0IiBjbGFzcz0ic20iPk1vdmUg4pa6PC9idXR0b24+',
    'CiAgICAgICAgPGJ1dHRvbiBpZD0iYnRuQ2F0UmVuYW1lIiBjbGFzcz0ic20iPlJlbmFtZTwvYnV0',
    'dG9uPgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkNhdERlbCIgY2xhc3M9InNtIGRhbmdlciI+RGVs',
    'ZXRlPC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGlkPSJjYXRGb3JtIiBjbGFzcz0i',
    'aGlkZGVuIiBzdHlsZT0ibWFyZ2luLXRvcDoxMHB4OyI+CiAgICAgICAgPGRpdiBjbGFzcz0icm93',
    'Ij4KICAgICAgICAgIDxpbnB1dCBpZD0iY2F0TmFtZUlucHV0IiBwbGFjZWhvbGRlcj0iQ2F0ZWdv',
    'cnkgbmFtZSI+CiAgICAgICAgICA8YnV0dG9uIGlkPSJidG5DYXRTYXZlIiBjbGFzcz0ic20gcHJp',
    'bWFyeSI+U2F2ZTwvYnV0dG9uPgogICAgICAgICAgPGJ1dHRvbiBpZD0iYnRuQ2F0Q2FuY2VsIiBj',
    'bGFzcz0ic20gZ2hvc3QiPkNhbmNlbDwvYnV0dG9uPgogICAgICAgIDwvZGl2PgogICAgICA8L2Rp',
    'dj4KICAgIDwvZGl2PgoKICAgIDxkaXYgY2xhc3M9ImNhcmQiPgogICAgICA8ZGl2IGNsYXNzPSJy',
    'b3ciIHN0eWxlPSJqdXN0aWZ5LWNvbnRlbnQ6c3BhY2UtYmV0d2VlbjttYXJnaW4tYm90dG9tOjEw',
    'cHg7Ij4KICAgICAgICA8aDIgaWQ9ImhUaWxlcyIgc3R5bGU9Im1hcmdpbjowOyI+VGlsZXM8L2gy',
    'PgogICAgICAgIDxidXR0b24gaWQ9ImJ0bkFkZFRpbGUiIGNsYXNzPSJzbSBwcmltYXJ5Ij4rIFBX',
    'QSBUaWxlPC9idXR0b24+CiAgICAgIDwvZGl2PgogICAgICA8ZGl2IGlkPSJ0aWxlRm9ybSIgY2xh',
    'c3M9ImhpZGRlbiIgc3R5bGU9ImJvcmRlcjoxcHggc29saWQgdmFyKC0tYWNjKTtib3JkZXItcmFk',
    'aXVzOjEycHg7cGFkZGluZzoxMnB4O21hcmdpbi1ib3R0b206MTJweDtiYWNrZ3JvdW5kOiMwZTEy',
    'MjA7Ij4KICAgICAgICA8ZGl2IGNsYXNzPSJmaWVsZCI+PGxhYmVsIGlkPSJsYmxUaXRsZSI+VGl0',
    'bGU8L2xhYmVsPjxpbnB1dCBpZD0iZlRpdGxlIiBtYXhsZW5ndGg9IjgwIiBwbGFjZWhvbGRlcj0i',
    'ZS5nLiBZb3VUdWJlIj48L2Rpdj4KICAgICAgICA8ZGl2IGNsYXNzPSJmaWVsZCI+PGxhYmVsIGlk',
    'PSJsYmxTdWIiPlN1YnRpdGxlPC9sYWJlbD48aW5wdXQgaWQ9ImZTdWIiIG1heGxlbmd0aD0iMTAw',
    'IiBwbGFjZWhvbGRlcj0iZS5nLiBWaWRlbyAmIExpdmUiPjwvZGl2PgogICAgICAgIDxkaXYgY2xh',
    'c3M9ImZpZWxkIiBpZD0idXJsRmllbGQiPjxsYWJlbCBpZD0ibGJsVXJsIj5XZWIgLyBQV0EgVVJM',
    'IChodHRwOi8vIG9yIGh0dHBzOi8vKTwvbGFiZWw+PGlucHV0IGlkPSJmVXJsIiBtYXhsZW5ndGg9',
    'IjUxMiIgcGxhY2Vob2xkZXI9Imh0dHBzOi8vLi4uIj48L2Rpdj4KICAgICAgICA8ZGl2IGNsYXNz',
    'PSJncmlkMiI+CiAgICAgICAgICA8ZGl2IGNsYXNzPSJmaWVsZCI+CiAgICAgICAgICAgIDxsYWJl',
    'bCBpZD0ibGJsU2l6ZSI+VGlsZSBTaXplPC9sYWJlbD4KICAgICAgICAgICAgPHNlbGVjdCBpZD0i',
    'ZlNpemUiPgogICAgICAgICAgICAgIDxvcHRpb24gdmFsdWU9IjF4MSI+MXgxPC9vcHRpb24+CiAg',
    'ICAgICAgICAgICAgPG9wdGlvbiB2YWx1ZT0iMngxIj4yeDEgV2lkZTwvb3B0aW9uPgogICAgICAg',
    'ICAgICAgIDxvcHRpb24gdmFsdWU9IjF4MiI+MXgyIFRhbGw8L29wdGlvbj4KICAgICAgICAgICAg',
    'ICA8b3B0aW9uIHZhbHVlPSIyeDIiPjJ4MiBIZXJvPC9vcHRpb24+CiAgICAgICAgICAgIDwvc2Vs',
    'ZWN0PgogICAgICAgICAgPC9kaXY+CiAgICAgICAgICA8ZGl2IGNsYXNzPSJmaWVsZCIgaWQ9Imlz',
    'b0ZpZWxkIj4KICAgICAgICAgICAgPGxhYmVsIGlkPSJsYmxJc28iPklzb2xhdGVkIFByb2ZpbGU8',
    'L2xhYmVsPgogICAgICAgICAgICA8c2VsZWN0IGlkPSJmSXNvIj4KICAgICAgICAgICAgICA8b3B0',
    'aW9uIHZhbHVlPSIxIj5ZZXMgKERlZGljYXRlZCk8L29wdGlvbj4KICAgICAgICAgICAgICA8b3B0',
    'aW9uIHZhbHVlPSIwIj5ObyAoU2hhcmVkKTwvb3B0aW9uPgogICAgICAgICAgICA8L3NlbGVjdD4K',
    'ICAgICAgICAgIDwvZGl2PgogICAgICAgIDwvZGl2PgogICAgICAgIDxkaXYgY2xhc3M9ImZpZWxk',
    'IiBpZD0idWFGaWVsZCI+CiAgICAgICAgICA8bGFiZWwgaWQ9ImxibFVhIj5Vc2VyLUFnZW50PC9s',
    'YWJlbD4KICAgICAgICAgIDxzZWxlY3QgaWQ9ImZVYVByZXNldCI+CiAgICAgICAgICAgIDxvcHRp',
    'b24gdmFsdWU9IiI+RGVmYXVsdCAoQnJvd3Nlcik8L29wdGlvbj4KICAgICAgICAgICAgPG9wdGlv',
    'biB2YWx1ZT0ic21hcnR0diI+U21hcnQgVFYgKDEwLWZvb3QgLyBZb3VUdWJlIFRWKTwvb3B0aW9u',
    'PgogICAgICAgICAgICA8b3B0aW9uIHZhbHVlPSJjaHJvbWVvcyI+Q2hyb21lT1MgRGVza3RvcDwv',
    'b3B0aW9uPgogICAgICAgICAgICA8b3B0aW9uIHZhbHVlPSJhbmRyb2lkdHYiPkFuZHJvaWQgVFY8',
    'L29wdGlvbj4KICAgICAgICAgICAgPG9wdGlvbiB2YWx1ZT0iX19jdXN0b21fXyI+Q3VzdG9tLi4u',
    'PC9vcHRpb24+CiAgICAgICAgICA8L3NlbGVjdD4KICAgICAgICAgIDxpbnB1dCBpZD0iZlVhQ3Vz',
    'dG9tIiBjbGFzcz0iaGlkZGVuIiBtYXhsZW5ndGg9IjI1NiIgc3R5bGU9Im1hcmdpbi10b3A6OHB4',
    'OyIgcGxhY2Vob2xkZXI9Ik1vemlsbGEvNS4wIC4uLiI+CiAgICAgICAgPC9kaXY+CiAgICAgICAg',
    'PGRpdiBjbGFzcz0iZmllbGQiPgogICAgICAgICAgPGxhYmVsIGlkPSJsYmxBY2NlbnQiPkFjY2Vu',
    'dCBDb2xvcjwvbGFiZWw+CiAgICAgICAgICA8ZGl2IGlkPSJhY2NlbnRTd2F0Y2hlcyIgY2xhc3M9',
    'InN3YXRjaGVzIj48L2Rpdj4KICAgICAgICA8L2Rpdj4KICAgICAgICA8ZGl2IGNsYXNzPSJyb3ci',
    'PgogICAgICAgICAgPGJ1dHRvbiBpZD0iYnRuVGlsZVNhdmUiIGNsYXNzPSJwcmltYXJ5IGdyb3ci',
    'PlNhdmUgVGlsZTwvYnV0dG9uPgogICAgICAgICAgPGJ1dHRvbiBpZD0iYnRuVGlsZUNhbmNlbCIg',
    'Y2xhc3M9Imdob3N0Ij5DYW5jZWw8L2J1dHRvbj4KICAgICAgICA8L2Rpdj4KICAgICAgPC9kaXY+',
    'CiAgICAgIDxkaXYgaWQ9InRpbGVMaXN0Ij48L2Rpdj4KICAgIDwvZGl2PgoKICAgIDxkaXYgY2xh',
    'c3M9ImNhcmQiPgogICAgICA8aDIgaWQ9ImhXYWxscGFwZXIiPldhbGxwYXBlciBmcm9tIFBob25l',
    'PC9oMj4KICAgICAgPHAgY2xhc3M9Im11dGVkIiBzdHlsZT0ibWFyZ2luLXRvcDowOyIgaWQ9Imxi',
    'bFdhbGxIZWxwIj5QaWNrIGEgcGhvdG8gZnJvbSB5b3VyIHBob25lIGdhbGxlcnkgdG8gc2V0IGl0',
    'IGltbWVkaWF0ZWx5IGFzIHRoZSBUZWxlQmVudG8gYmFja2dyb3VuZC48L3A+CiAgICAgIDxpbnB1',
    'dCBpZD0id2FsbEZpbGUiIHR5cGU9ImZpbGUiIGFjY2VwdD0iaW1hZ2UvcG5nLGltYWdlL2pwZWcs',
    'aW1hZ2Uvd2VicCxpbWFnZS9ibXAiIGNsYXNzPSJoaWRkZW4iPgogICAgICA8aW5wdXQgaWQ9ImNv',
    'dmVyRmlsZSIgdHlwZT0iZmlsZSIgYWNjZXB0PSJpbWFnZS9wbmcsaW1hZ2UvanBlZyxpbWFnZS93',
    'ZWJwLGltYWdlL2JtcCIgY2xhc3M9ImhpZGRlbiI+CiAgICAgIDxidXR0b24gaWQ9ImJ0blBpY2tX',
    'YWxsIiBjbGFzcz0icHJpbWFyeSIgc3R5bGU9IndpZHRoOjEwMCU7Ij5DaG9vc2UgV2FsbHBhcGVy',
    'IFBob3RvPC9idXR0b24+CiAgICA8L2Rpdj4KICA8L3NlY3Rpb24+CjwvbWFpbj4KCjxuYXYgaWQ9',
    'ImJvdHRvbU5hdiIgY2xhc3M9Im5hdiBoaWRkZW4iPgogIDxidXR0b24gZGF0YS10YWI9ImtiIiBj',
    'bGFzcz0iYWN0aXZlIj48c3BhbiBjbGFzcz0iaWNvIj7ijKg8L3NwYW4+PHNwYW4gaWQ9Im5hdkti',
    'Ij5LZXlib2FyZDwvc3Bhbj48L2J1dHRvbj4KICA8YnV0dG9uIGRhdGEtdGFiPSJyZW1vdGUiPjxz',
    'cGFuIGNsYXNzPSJpY28iPvCfjq48L3NwYW4+PHNwYW4gaWQ9Im5hdlJlbW90ZSI+UmVtb3RlPC9z',
    'cGFuPjwvYnV0dG9uPgogIDxidXR0b24gZGF0YS10YWI9ImVkaXRvciI+PHNwYW4gY2xhc3M9Imlj',
    'byI+4pyOPC9zcGFuPjxzcGFuIGlkPSJuYXZFZGl0b3IiPkVkaXRvcjwvc3Bhbj48L2J1dHRvbj4K',
    'PC9uYXY+Cgo8c2NyaXB0PgooZnVuY3Rpb24oKXsKICAndXNlIHN0cmljdCc7CiAgdmFyIEkxOE4g',
    'PSB7CiAgICBlbjogewogICAgICBwYXNzSGVscDonRW50ZXIgdGhlIENvbXBhbmlvbiBwYXNzd29y',
    'ZCBzaG93biBvbiB5b3VyIFRWIHNjcmVlbi4nLHBhc3NQaDonUGFzc3dvcmQnLHNob3c6J1Nob3cn',
    'LGhpZGU6J0hpZGUnLGNvbm5lY3Q6J0Nvbm5lY3QnLGxvZ291dDonTG9nb3V0JywKICAgICAga2I6',
    'J0tleWJvYXJkJyxyZW1vdGU6J1JlbW90ZScsZWRpdG9yOidFZGl0b3InLGtiVGl0bGU6J0tleWJv',
    'YXJkICYgUGFzdGUnLAogICAgICBrYkhlbHA6J1R5cGUgb3IgcGFzdGUgcGFzc3dvcmRzLCBlbWFp',
    'bHMsIG9yIGxvbmcgVVJMcyBmcm9tIHlvdXIgcGhvbmUgZGlyZWN0bHkgaW50byB0aGUgYWN0aXZl',
    'IFRWIGFwcC4nLAogICAgICBzZW5kOidTZW5kIHRvIFRWJyxzZW5kRW50ZXI6J1NlbmQgKyBFbnRl',
    'cicscGFzc01vZGU6J1Bhc3N3b3JkIE1vZGUnLHBsYWluTW9kZTonVGV4dCBNb2RlJyxjbGVhcjon',
    'Q2xlYXInLAogICAgICB0b3VjaEhpbnQ6J0RyYWcgdG8gbW92ZSBjdXJzb3IgwrcgVGFwIHRvIGNs',
    'aWNrJyxzZW50OidTZW50IHRvIFRWJyxzYXZlZDonU2F2ZWQnLHVwbG9hZGVkOidJbWFnZSB1cGxv',
    'YWRlZCB0byBUVicsCiAgICAgIHdyb25nUGFzczonSW52YWxpZCBwYXNzd29yZC4gQ2hlY2sgdGhl',
    'IHBhc3N3b3JkIG9uIHlvdXIgVFYuJyx0b29NYW55OidUb28gbWFueSBhdHRlbXB0cy4gV2FpdCA2',
    'MCBzZWNvbmRzLicsCiAgICAgIGNvbmZpcm1Qb3dlcjonRXhlY3V0ZSBzeXN0ZW0gcG93ZXIgYWN0',
    'aW9uPycsY29uZmlybURlbDonRGVsZXRlIGl0ZW0/JywKICAgICAgcGlja1dhbGw6J0Nob29zZSBX',
    'YWxscGFwZXIgUGhvdG8nLGFkZFB3YTonKyBQV0EgVGlsZScsYWRkQ2F0OicrIENhdGVnb3J5JywK',
    'ICAgICAgY2xvc2VBcHA6J0Nsb3NlIEFwcCcsbmF2U2V0dGluZ3M6J+KamSBTZXR0aW5ncycsbmF2',
    'UG93ZXI6J+KPuyBQb3dlciBNZW51JywKICAgICAgZHBhZEluZm86J0luZm8nLGRwYWRHdWlkZTon',
    'R3VpZGUnLGRwYWRCYWNrOidCYWNrJyxkcGFkTWVudTonTWVudScsCiAgICAgIHNlbmRVcmxUaXRs',
    'ZTonU2VuZCBVUkwgdG8gVFYnLHNlbmRVcmxIZWxwOidQYXN0ZSBhbnkgd2Vic2l0ZSwgWW91VHVi',
    'ZSBsaW5rLCBvciBkaXJlY3QgdmlkZW8gc3RyZWFtICgubTN1OCAvIC5tcDQpIHRvIG9wZW4gaXQg',
    'ZnVsbHNjcmVlbiBvbiB0aGUgVFYuJywKICAgICAgb3Blbk9uVHY6J09wZW4gb24gVFYnLHNhdmVB',
    'c1RpbGU6JysgVGlsZScsdXJsT3BlbmVkOidPcGVuaW5nIG9uIFRWLi4uJyxpbnZhbGlkVXJsOidF',
    'bnRlciBhIHZhbGlkIGh0dHAocyk6Ly8gb3IgcnRzcDovLyBVUkwnLAogICAgICBtb2RlQXV0bzon',
    'QXV0byAoQnJvd3NlciAvIE1QViBmb3IgdmlkZW8gc3RyZWFtcyknLG1vZGVTbWFydFR2OidTbWFy',
    'dCBUViAxMC1mb290IChZb3VUdWJlIFRWKScsbW9kZUJyb3dzZXI6J0Jyb3dzZXIgKFBXQSBGdWxs',
    'c2NyZWVuKScsbW9kZU1wdjonTVBWIFBsYXllciAoRGlyZWN0IC8geXQtZGxwKScKICAgIH0sCiAg',
    'ICBpdDogewogICAgICBwYXNzSGVscDonSW5zZXJpc2NpIGxhIHBhc3N3b3JkIENvbXBhbmlvbiBt',
    'b3N0cmF0YSBzdWxsbyBzY2hlcm1vIGRlbGxhIFRWLicscGFzc1BoOidQYXNzd29yZCcsc2hvdzon',
    'TW9zdHJhJyxoaWRlOidOYXNjb25kaScsY29ubmVjdDonQ29ubmV0dGknLGxvZ291dDonRXNjaScs',
    'CiAgICAgIGtiOidUYXN0aWVyYScscmVtb3RlOidUZWxlY29tYW5kbycsZWRpdG9yOidFZGl0b3In',
    'LGtiVGl0bGU6J1Rhc3RpZXJhICYgSW5jb2xsYScsCiAgICAgIGtiSGVscDonU2NyaXZpIG8gaW5j',
    'b2xsYSBwYXNzd29yZCwgZW1haWwgbyBVUkwgbHVuZ2hpIGRhbCB0ZWxlZm9ubyBkaXJldHRhbWVu',
    'dGUgbmVsbGEgUFdBIG8gYXBwIGF0dGl2YSBzdWxsYSBUVi4nLAogICAgICBzZW5kOidJbnZpYSBh',
    'bCBUVicsc2VuZEVudGVyOidJbnZpYSArIEludmlvJyxwYXNzTW9kZTonTW9kYWxpdMOgIFBhc3N3',
    'b3JkJyxwbGFpbk1vZGU6J01vZGFsaXTDoCBUZXN0bycsY2xlYXI6J1B1bGlzY2knLAogICAgICB0',
    'b3VjaEhpbnQ6J1RyYXNjaW5hIHBlciBtdW92ZXJlIGlsIGN1cnNvcmUgwrcgVG9jY2EgcGVyIGNs',
    'aWNjYXJlJyxzZW50OidJbnZpYXRvIGFsIFRWJyxzYXZlZDonU2FsdmF0bycsdXBsb2FkZWQ6J0lt',
    'bWFnaW5lIGNhcmljYXRhIHN1bCBUVicsCiAgICAgIHdyb25nUGFzczonUGFzc3dvcmQgbm9uIHZh',
    'bGlkYS4gQ29udHJvbGxhIGxhIHBhc3N3b3JkIHN1bGxvIHNjaGVybW8gVFYuJyx0b29NYW55OidU',
    'cm9wcGkgdGVudGF0aXZpLiBBdHRlbmRpIDYwIHNlY29uZGkuJywKICAgICAgY29uZmlybVBvd2Vy',
    'OidDb25mZXJtaSBhemlvbmUgZGkgYWxpbWVudGF6aW9uZT8nLGNvbmZpcm1EZWw6J0VsaW1pbmFy',
    'ZSBlbGVtZW50bz8nLAogICAgICBwaWNrV2FsbDonU2NlZ2xpIFNmb25kbyBkYWxsYSBHYWxsZXJp',
    'YScsYWRkUHdhOicrIFRpbGUgUFdBJyxhZGRDYXQ6JysgQ2F0ZWdvcmlhJywKICAgICAgY2xvc2VB',
    'cHA6J0NoaXVkaSBBcHAnLG5hdlNldHRpbmdzOifimpkgSW1wb3N0YXppb25pJyxuYXZQb3dlcjon',
    '4o+7IE1lbnUgUG93ZXInLAogICAgICBkcGFkSW5mbzonSW5mbycsZHBhZEd1aWRlOidHdWlkYScs',
    'ZHBhZEJhY2s6J0JhY2snLGRwYWRNZW51OidNZW51JywKICAgICAgc2VuZFVybFRpdGxlOidJbnZp',
    'YSBMaW5rIGFsbGEgVFYnLHNlbmRVcmxIZWxwOidJbmNvbGxhIHVuIHNpdG8gd2ViLCB1biBsaW5r',
    'IFlvdVR1YmUgbyB1bm8gc3RyZWFtIHZpZGVvICgubTN1OCAvIC5tcDQpIHBlciBhcHJpcmxvIGEg',
    'c2NoZXJtbyBpbnRlcm8gc3VsbGEgVFYuJywKICAgICAgb3Blbk9uVHY6J0Fwcmkgc3VsbGEgVFYn',
    'LHNhdmVBc1RpbGU6JysgVGlsZScsdXJsT3BlbmVkOidBcGVydHVyYSBzdWxsYSBUVi4uLicsaW52',
    'YWxpZFVybDonSW5zZXJpc2NpIHVuIFVSTCB2YWxpZG8gKGh0dHAocyk6Ly8gbyBydHNwOi8vKScs',
    'CiAgICAgIG1vZGVBdXRvOidBdXRvIChCcm93c2VyIC8gTVBWIHBlciBzdHJlYW0gdmlkZW8pJyxt',
    'b2RlU21hcnRUdjonU21hcnQgVFYgMTAtZm9vdCAoWW91VHViZSBUViknLG1vZGVCcm93c2VyOidC',
    'cm93c2VyIChQV0EgU2NoZXJtbyBJbnRlcm8pJyxtb2RlTXB2OidQbGF5ZXIgTVBWIChEaXJldHRv',
    'IC8geXQtZGxwKScKICAgIH0sCiAgICBmcjogewogICAgICBwYXNzSGVscDonRW50cmV6IGxlIG1v',
    'dCBkZSBwYXNzZSBDb21wYWdub24gYWZmaWNow6kgc3VyIGxhIFRWLicscGFzc1BoOidNb3QgZGUg',
    'cGFzc2UnLHNob3c6J0FmZmljaGVyJyxoaWRlOidNYXNxdWVyJyxjb25uZWN0OidDb25uZXhpb24n',
    'LGxvZ291dDonRMOpY29ubmV4aW9uJywKICAgICAga2I6J0NsYXZpZXInLHJlbW90ZTonVMOpbMOp',
    'Y29tbWFuZGUnLGVkaXRvcjonw4lkaXRldXInLGtiVGl0bGU6J0NsYXZpZXIgJiBDb2xsZXInLAog',
    'ICAgICBrYkhlbHA6J1NhaXNpc3NleiBvdSBjb2xsZXogbW90cyBkZSBwYXNzZSwgZS1tYWlscyBv',
    'dSBVUkwgbG9uZ3VlcyBkaXJlY3RlbWVudCB2ZXJzIGxhIFRWLicsCiAgICAgIHNlbmQ6J0Vudm95',
    'ZXInLHNlbmRFbnRlcjonRW52b3llciArIEVudHLDqWUnLHBhc3NNb2RlOidNb2RlIE1vdCBkZSBw',
    'YXNzZScscGxhaW5Nb2RlOidNb2RlIFRleHRlJyxjbGVhcjonRWZmYWNlcicsCiAgICAgIHRvdWNo',
    'SGludDonR2xpc3NlciBwb3VyIGTDqXBsYWNlciDCtyBUb3VjaGVyIHBvdXIgY2xpcXVlcicsc2Vu',
    'dDonRW52b3nDqSDDoCBsYSBUVicsc2F2ZWQ6J0VucmVnaXN0csOpJyx1cGxvYWRlZDonSW1hZ2Ug',
    'ZW52b3nDqWUnLAogICAgICB3cm9uZ1Bhc3M6J01vdCBkZSBwYXNzZSBpbnZhbGlkZS4nLHRvb01h',
    'bnk6J1Ryb3AgZGUgdGVudGF0aXZlcy4gUGF0aWVudGV6IDYwcy4nLAogICAgICBjb25maXJtUG93',
    'ZXI6J0NvbmZpcm1lciBhY3Rpb24gYWxpbWVudGF0aW9uID8nLGNvbmZpcm1EZWw6J1N1cHByaW1l',
    'ciA/JywKICAgICAgcGlja1dhbGw6J0Nob2lzaXIgdW4gZm9uZCcsYWRkUHdhOicrIFR1aWxlIFBX',
    'QScsYWRkQ2F0OicrIENhdMOpZ29yaWUnLAogICAgICBjbG9zZUFwcDonRmVybWVyIEFwcCcsbmF2',
    'U2V0dGluZ3M6J+KamSBQYXJhbcOodHJlcycsbmF2UG93ZXI6J+KPuyBNZW51IEFsaW0uJywKICAg',
    'ICAgZHBhZEluZm86J0luZm8nLGRwYWRHdWlkZTonR3VpZGUnLGRwYWRCYWNrOidSZXRvdXInLGRw',
    'YWRNZW51OidNZW51JywKICAgICAgc2VuZFVybFRpdGxlOidFbnZveWVyIHVuIGxpZW4gw6AgbGEg',
    'VFYnLHNlbmRVcmxIZWxwOidDb2xsZXogdW4gc2l0ZSB3ZWIsIHVuIGxpZW4gWW91VHViZSBvdSB1',
    'biBmbHV4IHZpZMOpbyAoLm0zdTggLyAubXA0KSBwb3VyIGxcJ291dnJpciBlbiBwbGVpbiDDqWNy',
    'YW4gc3VyIGxhIFRWLicsCiAgICAgIG9wZW5PblR2OidPdXZyaXIgc3VyIGxhIFRWJyxzYXZlQXNU',
    'aWxlOicrIFR1aWxlJyx1cmxPcGVuZWQ6J091dmVydHVyZSBzdXIgbGEgVFYuLi4nLGludmFsaWRV',
    'cmw6J0VudHJleiB1bmUgVVJMIHZhbGlkZSAoaHR0cChzKTovLyBvdSBydHNwOi8vKScsCiAgICAg',
    'IG1vZGVBdXRvOidBdXRvIChOYXZpZ2F0ZXVyIC8gTVBWIHBvdXIgZmx1eCB2aWTDqW8pJyxtb2Rl',
    'U21hcnRUdjonU21hcnQgVFYgMTAtZm9vdCAoWW91VHViZSBUViknLG1vZGVCcm93c2VyOidOYXZp',
    'Z2F0ZXVyIChQV0EgUGxlaW4gw6ljcmFuKScsbW9kZU1wdjonTGVjdGV1ciBNUFYgKERpcmVjdCAv',
    'IHl0LWRscCknCiAgICB9LAogICAgZGU6IHsKICAgICAgcGFzc0hlbHA6J0dlYmVuIFNpZSBkYXMg',
    'YXVmIGRlbSBUVi1CaWxkc2NoaXJtIGFuZ2V6ZWlndGUgQ29tcGFuaW9uLVBhc3N3b3J0IGVpbi4n',
    'LHBhc3NQaDonUGFzc3dvcnQnLHNob3c6J1plaWdlbicsaGlkZTonVmVyYmVyZ2VuJyxjb25uZWN0',
    'OidWZXJiaW5kZW4nLGxvZ291dDonQWJtZWxkZW4nLAogICAgICBrYjonVGFzdGF0dXInLHJlbW90',
    'ZTonRmVybmJlZGllbnVuZycsZWRpdG9yOidFZGl0b3InLGtiVGl0bGU6J1Rhc3RhdHVyICYgRWlu',
    'ZsO8Z2VuJywKICAgICAga2JIZWxwOidQYXNzd8O2cnRlciwgRS1NYWlscyBvZGVyIGxhbmdlIFVS',
    'THMgdm9tIFNtYXJ0cGhvbmUgZGlyZWt0IGFuIGRpZSBha3RpdmUgVFYtQXBwIHNlbmRlbi4nLAog',
    'ICAgICBzZW5kOidBbiBUViBzZW5kZW4nLHNlbmRFbnRlcjonU2VuZGVuICsgRW50ZXInLHBhc3NN',
    'b2RlOidQYXNzd29ydG1vZHVzJyxwbGFpbk1vZGU6J1RleHRtb2R1cycsY2xlYXI6J0xlZXJlbics',
    'CiAgICAgIHRvdWNoSGludDonWmllaGVuIGbDvHIgTWF1c3plaWdlciDCtyBUaXBwZW4gZsO8ciBL',
    'bGljaycsc2VudDonQW4gVFYgZ2VzZW5kZXQnLHNhdmVkOidHZXNwZWljaGVydCcsdXBsb2FkZWQ6',
    'J0JpbGQgaG9jaGdlbGFkZW4nLAogICAgICB3cm9uZ1Bhc3M6J1VuZ8O8bHRpZ2VzIFBhc3N3b3J0',
    'LicsdG9vTWFueTonWnUgdmllbGUgVmVyc3VjaGUuIDYwcyB3YXJ0ZW4uJywKICAgICAgY29uZmly',
    'bVBvd2VyOidFbmVyZ2llYWt0aW9uIGJlc3TDpHRpZ2VuPycsY29uZmlybURlbDonTMO2c2NoZW4/',
    'JywKICAgICAgcGlja1dhbGw6J0hpbnRlcmdydW5kIHfDpGhsZW4nLGFkZFB3YTonKyBQV0EtS2Fj',
    'aGVsJyxhZGRDYXQ6JysgS2F0ZWdvcmllJywKICAgICAgY2xvc2VBcHA6J0FwcCBzY2hsaWXDn2Vu',
    'JyxuYXZTZXR0aW5nczon4pqZIEVpbnN0ZWxsdW5nZW4nLG5hdlBvd2VyOifij7sgUG93ZXItTWVu',
    'w7wnLAogICAgICBkcGFkSW5mbzonSW5mbycsZHBhZEd1aWRlOidHdWlkZScsZHBhZEJhY2s6J1p1',
    'csO8Y2snLGRwYWRNZW51OidNZW7DvCcsCiAgICAgIHNlbmRVcmxUaXRsZTonVVJMIGFuIFRWIHNl',
    'bmRlbicsc2VuZFVybEhlbHA6J1dlYnNpdGUsIFlvdVR1YmUtTGluayBvZGVyIFZpZGVvc3RyZWFt',
    'ICgubTN1OCAvIC5tcDQpIGVpbmbDvGdlbiwgdW0gaWhuIGltIFZvbGxiaWxkIGF1ZiBkZW0gVFYg',
    'enUgw7ZmZm5lbi4nLAogICAgICBvcGVuT25UdjonQXVmIFRWIMO2ZmZuZW4nLHNhdmVBc1RpbGU6',
    'JysgS2FjaGVsJyx1cmxPcGVuZWQ6J1dpcmQgYXVmIFRWIGdlw7ZmZm5ldC4uLicsaW52YWxpZFVy',
    'bDonR8O8bHRpZ2UgaHR0cChzKTovLy0gb2RlciBydHNwOi8vLVVSTCBlaW5nZWJlbicsCiAgICAg',
    'IG1vZGVBdXRvOidBdXRvIChCcm93c2VyIC8gTVBWIGbDvHIgVmlkZW9zdHJlYW1zKScsbW9kZVNt',
    'YXJ0VHY6J1NtYXJ0IFRWIDEwLWZvb3QgKFlvdVR1YmUgVFYpJyxtb2RlQnJvd3NlcjonQnJvd3Nl',
    'ciAoUFdBIFZvbGxiaWxkKScsbW9kZU1wdjonTVBWLVBsYXllciAoRGlyZWt0IC8geXQtZGxwKScK',
    'ICAgIH0sCiAgICBlczogewogICAgICBwYXNzSGVscDonSW50cm9kdWNlIGxhIGNvbnRyYXNlw7Fh',
    'IENvbXBhbmlvbiBtb3N0cmFkYSBlbiBsYSBUVi4nLHBhc3NQaDonQ29udHJhc2XDsWEnLHNob3c6',
    'J1ZlcicsaGlkZTonT2N1bHRhcicsY29ubmVjdDonQ29uZWN0YXInLGxvZ291dDonU2FsaXInLAog',
    'ICAgICBrYjonVGVjbGFkbycscmVtb3RlOidNYW5kbycsZWRpdG9yOidFZGl0b3InLGtiVGl0bGU6',
    'J1RlY2xhZG8geSBQZWdhcicsCiAgICAgIGtiSGVscDonRXNjcmliZSBvIHBlZ2EgY29udHJhc2XD',
    'sWFzLCBjb3JyZW9zIG8gVVJMcyBsYXJnYXMgZGlyZWN0YW1lbnRlIGVuIGxhIGFwcCBhY3RpdmEg',
    'ZGUgbGEgVFYuJywKICAgICAgc2VuZDonRW52aWFyIGEgVFYnLHNlbmRFbnRlcjonRW52aWFyICsg',
    'RW50ZXInLHBhc3NNb2RlOidNb2RvIENvbnRyYXNlw7FhJyxwbGFpbk1vZGU6J01vZG8gVGV4dG8n',
    'LGNsZWFyOidCb3JyYXInLAogICAgICB0b3VjaEhpbnQ6J0FycmFzdHJhIHBhcmEgbW92ZXIgwrcg',
    'VG9jYSBwYXJhIGNsaWMnLHNlbnQ6J0VudmlhZG8gYSBsYSBUVicsc2F2ZWQ6J0d1YXJkYWRvJyx1',
    'cGxvYWRlZDonSW1hZ2VuIHN1YmlkYScsCiAgICAgIHdyb25nUGFzczonQ29udHJhc2XDsWEgaW5j',
    'b3JyZWN0YS4nLHRvb01hbnk6J0RlbWFzaWFkb3MgaW50ZW50b3MuIEVzcGVyYSA2MHMuJywKICAg',
    'ICAgY29uZmlybVBvd2VyOifCv0NvbmZpcm1hciBhY2Npw7NuIGRlIGVuZXJnw61hPycsY29uZmly',
    'bURlbDonwr9FbGltaW5hcj8nLAogICAgICBwaWNrV2FsbDonRWxlZ2lyIGZvbmRvJyxhZGRQd2E6',
    'JysgVGlsZSBQV0EnLGFkZENhdDonKyBDYXRlZ29yw61hJywKICAgICAgY2xvc2VBcHA6J0NlcnJh',
    'ciBBcHAnLG5hdlNldHRpbmdzOifimpkgQWp1c3RlcycsbmF2UG93ZXI6J+KPuyBNZW7DuiBFbmVy',
    'Z8OtYScsCiAgICAgIGRwYWRJbmZvOidJbmZvJyxkcGFkR3VpZGU6J0d1w61hJyxkcGFkQmFjazon',
    'QXRyw6FzJyxkcGFkTWVudTonTWVuw7onLAogICAgICBzZW5kVXJsVGl0bGU6J0VudmlhciBVUkwg',
    'YSBsYSBUVicsc2VuZFVybEhlbHA6J1BlZ2EgdW5hIHdlYiwgZW5sYWNlIGRlIFlvdVR1YmUgbyBz',
    'dHJlYW0gZGUgdsOtZGVvICgubTN1OCAvIC5tcDQpIHBhcmEgYWJyaXJsbyBhIHBhbnRhbGxhIGNv',
    'bXBsZXRhIGVuIGxhIFRWLicsCiAgICAgIG9wZW5PblR2OidBYnJpciBlbiBUVicsc2F2ZUFzVGls',
    'ZTonKyBUaWxlJyx1cmxPcGVuZWQ6J0FicmllbmRvIGVuIGxhIFRWLi4uJyxpbnZhbGlkVXJsOidJ',
    'bnRyb2R1Y2UgdW5hIFVSTCB2w6FsaWRhIChodHRwKHMpOi8vIG8gcnRzcDovLyknLAogICAgICBt',
    'b2RlQXV0bzonQXV0byAoTmF2ZWdhZG9yIC8gTVBWIHBhcmEgdsOtZGVvKScsbW9kZVNtYXJ0VHY6',
    'J1NtYXJ0IFRWIDEwLWZvb3QgKFlvdVR1YmUgVFYpJyxtb2RlQnJvd3NlcjonTmF2ZWdhZG9yIChQ',
    'V0EgUGFudGFsbGEgY29tcGxldGEpJyxtb2RlTXB2OidSZXByb2R1Y3RvciBNUFYgKERpcmVjdG8g',
    'LyB5dC1kbHApJwogICAgfSwKICAgIHB0OiB7CiAgICAgIHBhc3NIZWxwOidJbnRyb2R1emEgYSBw',
    'YWxhdnJhLXBhc3NlIENvbXBhbmlvbiBleGliaWRhIG5hIFRWLicscGFzc1BoOidQYWxhdnJhLXBh',
    'c3NlJyxzaG93OidNb3N0cmFyJyxoaWRlOidPY3VsdGFyJyxjb25uZWN0OidMaWdhcicsbG9nb3V0',
    'OidTYWlyJywKICAgICAga2I6J1RlY2xhZG8nLHJlbW90ZTonQ29tYW5kbycsZWRpdG9yOidFZGl0',
    'b3InLGtiVGl0bGU6J1RlY2xhZG8gZSBDb2xhcicsCiAgICAgIGtiSGVscDonRXNjcmV2YSBvdSBj',
    'b2xlIHBhbGF2cmFzLXBhc3NlLCBlbWFpbHMgb3UgVVJMcyBsb25nb3MgZGlyZXRhbWVudGUgbmEg',
    'YXBwIGF0aXZhIGRhIFRWLicsCiAgICAgIHNlbmQ6J0VudmlhciDDoCBUVicsc2VuZEVudGVyOidF',
    'bnZpYXIgKyBFbnRlcicscGFzc01vZGU6J01vZG8gUGFsYXZyYS1wYXNzZScscGxhaW5Nb2RlOidN',
    'b2RvIFRleHRvJyxjbGVhcjonTGltcGFyJywKICAgICAgdG91Y2hIaW50OidBcnJhc3RlIHBhcmEg',
    'bW92ZXIgwrcgVG9xdWUgcGFyYSBjbGljYXInLHNlbnQ6J0VudmlhZG8gw6AgVFYnLHNhdmVkOidH',
    'dWFyZGFkbycsdXBsb2FkZWQ6J0ltYWdlbSBjYXJyZWdhZGEnLAogICAgICB3cm9uZ1Bhc3M6J1Bh',
    'bGF2cmEtcGFzc2UgaW52w6FsaWRhLicsdG9vTWFueTonRGVtYXNpYWRhcyB0ZW50YXRpdmFzLiBB',
    'Z3VhcmRlIDYwcy4nLAogICAgICBjb25maXJtUG93ZXI6J0NvbmZpcm1hciBhw6fDo28gZGUgZW5l',
    'cmdpYT8nLGNvbmZpcm1EZWw6J0VsaW1pbmFyPycsCiAgICAgIHBpY2tXYWxsOidFc2NvbGhlciBm',
    'dW5kbycsYWRkUHdhOicrIEJsb2NvIFBXQScsYWRkQ2F0OicrIENhdGVnb3JpYScsCiAgICAgIGNs',
    'b3NlQXBwOidGZWNoYXIgQXBwJyxuYXZTZXR0aW5nczon4pqZIERlZmluacOnw7VlcycsbmF2UG93',
    'ZXI6J+KPuyBNZW51IEVuZXJnaWEnLAogICAgICBkcGFkSW5mbzonSW5mbycsZHBhZEd1aWRlOidH',
    'dWlhJyxkcGFkQmFjazonVm9sdGFyJyxkcGFkTWVudTonTWVudScsCiAgICAgIHNlbmRVcmxUaXRs',
    'ZTonRW52aWFyIFVSTCBwYXJhIGEgVFYnLHNlbmRVcmxIZWxwOidDb2xlIHVtIHNpdGUsIGxpbmsg',
    'ZG8gWW91VHViZSBvdSBzdHJlYW0gZGUgdsOtZGVvICgubTN1OCAvIC5tcDQpIHBhcmEgYWJyaXIg',
    'ZW0gZWNyw6MgaW50ZWlybyBuYSBUVi4nLAogICAgICBvcGVuT25UdjonQWJyaXIgbmEgVFYnLHNh',
    'dmVBc1RpbGU6JysgQmxvY28nLHVybE9wZW5lZDonQSBhYnJpciBuYSBUVi4uLicsaW52YWxpZFVy',
    'bDonSW50cm9kdXphIHVtIFVSTCB2w6FsaWRvIChodHRwKHMpOi8vIG91IHJ0c3A6Ly8pJywKICAg',
    'ICAgbW9kZUF1dG86J0F1dG8gKE5hdmVnYWRvciAvIE1QViBwYXJhIHN0cmVhbXMpJyxtb2RlU21h',
    'cnRUdjonU21hcnQgVFYgMTAtZm9vdCAoWW91VHViZSBUViknLG1vZGVCcm93c2VyOidOYXZlZ2Fk',
    'b3IgKFBXQSBFY3LDoyBpbnRlaXJvKScsbW9kZU1wdjonTGVpdG9yIE1QViAoRGlyZXRvIC8geXQt',
    'ZGxwKScKICAgIH0KICB9OwogIHZhciBsYW5nQ29kZSA9IChuYXZpZ2F0b3IubGFuZ3VhZ2UgfHwg',
    'J2VuJykuc2xpY2UoMCwyKS50b0xvd2VyQ2FzZSgpOwogIHZhciBUID0gSTE4TltsYW5nQ29kZV0g',
    'fHwgSTE4Ti5lbjsKICB2YXIgQUNDRU5UUyA9IFsnIzM4YmRmOCcsJyM2MGE1ZmEnLCcjYTc4YmZh',
    'JywnI2Y0NzJiNicsJyNmYjcxODUnLCcjZjU5ZTBiJywnIzIyYzU1ZScsJyMxNGI4YTYnLCcjZTUw',
    'OTE0JywnIzk0YTNiOCddOwoKICB2YXIgc3RhdGUgPSB7IHRhYnM6IFtdLCBhY3RpdmVUYWJJbmRl',
    'eDogMCwgdm9sdW1lOiA1MCwgbXV0ZWQ6IGZhbHNlLCBhY3RpdmVBcHA6ICcnIH07CiAgdmFyIHNl',
    'bFRhYiA9IDA7CiAgdmFyIHBhc3NNb2RlID0gZmFsc2U7CiAgdmFyIGxvZ2luUGFzc1Zpc2libGUg',
    'PSBmYWxzZTsKICB2YXIgcGVuZGluZ1Bvd2VyID0gJyc7CiAgdmFyIGVkaXRpbmdUaWxlSWQgPSAn',
    'JzsKICB2YXIgZWRpdGluZ1RpbGVLaW5kID0gJ3B3YSc7CiAgdmFyIGNob3NlbkFjY2VudCA9ICcj',
    'MzhiZGY4JzsKICB2YXIgY2F0Rm9ybU1vZGUgPSAnJzsKICB2YXIgY292ZXJVcGxvYWRUYXJnZXQg',
    'PSBudWxsOwogIHZhciB0b2FzdFRpbWVyID0gbnVsbDsKICB2YXIgc3RhdGVQb2xsVGltZXIgPSBu',
    'dWxsOwogIHZhciBsb2dpbkluRmxpZ2h0ID0gZmFsc2U7CgogIGZ1bmN0aW9uICQoaWQpeyByZXR1',
    'cm4gZG9jdW1lbnQuZ2V0RWxlbWVudEJ5SWQoaWQpOyB9CiAgZnVuY3Rpb24gc2hvd1RvYXN0KG1z',
    'Zyl7CiAgICB2YXIgZWwgPSAkKCd0b2FzdCcpOwogICAgZWwudGV4dENvbnRlbnQgPSBtc2c7CiAg',
    'ICBlbC5jbGFzc0xpc3QuYWRkKCdzaG93Jyk7CiAgICBjbGVhclRpbWVvdXQodG9hc3RUaW1lcik7',
    'CiAgICB0b2FzdFRpbWVyID0gc2V0VGltZW91dChmdW5jdGlvbigpeyBlbC5jbGFzc0xpc3QucmVt',
    'b3ZlKCdzaG93Jyk7IH0sIDIwMDApOwogIH0KICBmdW5jdGlvbiBhcHBseUxvY2FsZSgpewogICAg',
    'JCgnbGJsUGFzc0hlbHAnKS50ZXh0Q29udGVudCA9IFQucGFzc0hlbHA7CiAgICAkKCdwYXNzSW5w',
    'dXQnKS5wbGFjZWhvbGRlciA9IFQucGFzc1BoOwogICAgJCgnYnRuU2hvd1Bhc3MnKS50ZXh0Q29u',
    'dGVudCA9IGxvZ2luUGFzc1Zpc2libGUgPyBULmhpZGUgOiBULnNob3c7CiAgICAkKCdidG5Mb2dp',
    'bicpLnRleHRDb250ZW50ID0gVC5jb25uZWN0OwogICAgJCgnYnRuTG9nb3V0JykudGV4dENvbnRl',
    'bnQgPSBULmxvZ291dDsKICAgICQoJ25hdktiJykudGV4dENvbnRlbnQgPSBULmtiOwogICAgJCgn',
    'bmF2UmVtb3RlJykudGV4dENvbnRlbnQgPSBULnJlbW90ZTsKICAgICQoJ25hdkVkaXRvcicpLnRl',
    'eHRDb250ZW50ID0gVC5lZGl0b3I7CiAgICAkKCdoS2JUaXRsZScpLnRleHRDb250ZW50ID0gVC5r',
    'YlRpdGxlOwogICAgJCgnbGJsS2JIZWxwJykudGV4dENvbnRlbnQgPSBULmtiSGVscDsKICAgICQo',
    'J2J0blNlbmRUZXh0JykudGV4dENvbnRlbnQgPSBULnNlbmQ7CiAgICAkKCdidG5TZW5kRW50ZXIn',
    'KS50ZXh0Q29udGVudCA9IFQuc2VuZEVudGVyOwogICAgJCgnYnRuVG9nZ2xlTWFzaycpLnRleHRD',
    'b250ZW50ID0gVC5wYXNzTW9kZTsKICAgICQoJ2J0bkNsZWFyVGV4dCcpLnRleHRDb250ZW50ID0g',
    'VC5jbGVhcjsKICAgICQoJ3RvdWNocGFkJykudGV4dENvbnRlbnQgPSBULnRvdWNoSGludDsKICAg',
    'ICQoJ2J0blBpY2tXYWxsJykudGV4dENvbnRlbnQgPSBULnBpY2tXYWxsOwogICAgJCgnYnRuQWRk',
    'VGlsZScpLnRleHRDb250ZW50ID0gVC5hZGRQd2E7CiAgICAkKCdidG5BZGRDYXQnKS50ZXh0Q29u',
    'dGVudCA9IFQuYWRkQ2F0OwogICAgJCgnYnRuQ2xvc2VBcHAnKS50ZXh0Q29udGVudCA9IFQuY2xv',
    'c2VBcHA7CiAgICAkKCdidG5OYXZTZXR0aW5ncycpLnRleHRDb250ZW50ID0gVC5uYXZTZXR0aW5n',
    'czsKICAgICQoJ2J0bk5hdlBvd2VyJykudGV4dENvbnRlbnQgPSBULm5hdlBvd2VyOwogICAgJCgn',
    'YnRuRHBhZEluZm8nKS50ZXh0Q29udGVudCA9IFQuZHBhZEluZm87CiAgICAkKCdidG5EcGFkR3Vp',
    'ZGUnKS50ZXh0Q29udGVudCA9IFQuZHBhZEd1aWRlOwogICAgJCgnYnRuRHBhZEJhY2snKS50ZXh0',
    'Q29udGVudCA9IFQuZHBhZEJhY2s7CiAgICAkKCdidG5EcGFkTWVudScpLnRleHRDb250ZW50ID0g',
    'VC5kcGFkTWVudTsKICAgICQoJ2hTZW5kVXJsJykudGV4dENvbnRlbnQgPSBULnNlbmRVcmxUaXRs',
    'ZTsKICAgICQoJ2xibFNlbmRVcmxIZWxwJykudGV4dENvbnRlbnQgPSBULnNlbmRVcmxIZWxwOwog',
    'ICAgJCgnYnRuT3BlblVybFR2JykudGV4dENvbnRlbnQgPSBULm9wZW5PblR2OwogICAgJCgnYnRu',
    'U2F2ZVVybFRpbGUnKS50ZXh0Q29udGVudCA9IFQuc2F2ZUFzVGlsZTsKICAgICQoJ29wdE1vZGVB',
    'dXRvJykudGV4dENvbnRlbnQgPSBULm1vZGVBdXRvOwogICAgJCgnb3B0TW9kZVNtYXJ0VHYnKS50',
    'ZXh0Q29udGVudCA9IFQubW9kZVNtYXJ0VHY7CiAgICAkKCdvcHRNb2RlQnJvd3NlcicpLnRleHRD',
    'b250ZW50ID0gVC5tb2RlQnJvd3NlcjsKICAgICQoJ29wdE1vZGVNcHYnKS50ZXh0Q29udGVudCA9',
    'IFQubW9kZU1wdjsKICB9CgogIGZ1bmN0aW9uIGFwaShwYXRoLCBib2R5KXsKICAgIHZhciBvcHRz',
    'ID0gewogICAgICBtZXRob2Q6IGJvZHkgPT09IHVuZGVmaW5lZCA/ICdHRVQnIDogJ1BPU1QnLAog',
    'ICAgICBjcmVkZW50aWFsczogJ3NhbWUtb3JpZ2luJywKICAgICAgaGVhZGVyczoge30KICAgIH07',
    'CiAgICBpZiAoYm9keSAhPT0gdW5kZWZpbmVkKSB7CiAgICAgIG9wdHMuaGVhZGVyc1snQ29udGVu',
    'dC1UeXBlJ10gPSAnYXBwbGljYXRpb24vanNvbic7CiAgICAgIG9wdHMuYm9keSA9IEpTT04uc3Ry',
    'aW5naWZ5KGJvZHkpOwogICAgfQogICAgcmV0dXJuIGZldGNoKHBhdGgsIG9wdHMpLnRoZW4oZnVu',
    'Y3Rpb24ocmVzKXsKICAgICAgcmV0dXJuIHJlcy5qc29uKCkuY2F0Y2goZnVuY3Rpb24oKXsgcmV0',
    'dXJuIHt9OyB9KS50aGVuKGZ1bmN0aW9uKGRhdGEpewogICAgICAgIGRhdGEuX3N0YXR1cyA9IHJl',
    'cy5zdGF0dXM7CiAgICAgICAgaWYgKHJlcy5zdGF0dXMgPT09IDQwMSAmJiBwYXRoICE9PSAnL2Fw',
    'aS9hdXRoJykgewogICAgICAgICAgc2hvd0xvZ2luKFQud3JvbmdQYXNzKTsKICAgICAgICAgIHRo',
    'cm93IG5ldyBFcnJvcignQVVUSCcpOwogICAgICAgIH0KICAgICAgICByZXR1cm4gZGF0YTsKICAg',
    'ICAgfSk7CiAgICB9KTsKICB9CgogIGZ1bmN0aW9uIHNob3dMb2dpbihlcnJNc2cpewogICAgY2xl',
    'YXJJbnRlcnZhbChzdGF0ZVBvbGxUaW1lcik7CiAgICAkKCd0b3BCYXInKS5jbGFzc0xpc3QuYWRk',
    'KCdoaWRkZW4nKTsKICAgICQoJ2FwcFZpZXcnKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsKICAg',
    'ICQoJ2JvdHRvbU5hdicpLmNsYXNzTGlzdC5hZGQoJ2hpZGRlbicpOwogICAgJCgnbG9naW5WaWV3',
    'JykuY2xhc3NMaXN0LnJlbW92ZSgnaGlkZGVuJyk7CiAgICAkKCdwYXNzSW5wdXQnKS52YWx1ZSA9',
    'ICcnOwogICAgJCgnbG9naW5FcnInKS50ZXh0Q29udGVudCA9ICh0eXBlb2YgZXJyTXNnID09PSAn',
    'c3RyaW5nJykgPyBlcnJNc2cgOiAnJzsKICAgIHNldFRpbWVvdXQoZnVuY3Rpb24oKXsgJCgncGFz',
    'c0lucHV0JykuZm9jdXMoKTsgfSwgNjApOwogIH0KCiAgZnVuY3Rpb24gc2hvd0FwcCgpewogICAg',
    'JCgnbG9naW5WaWV3JykuY2xhc3NMaXN0LmFkZCgnaGlkZGVuJyk7CiAgICAkKCd0b3BCYXInKS5j',
    'bGFzc0xpc3QucmVtb3ZlKCdoaWRkZW4nKTsKICAgICQoJ2FwcFZpZXcnKS5jbGFzc0xpc3QucmVt',
    'b3ZlKCdoaWRkZW4nKTsKICAgICQoJ2JvdHRvbU5hdicpLmNsYXNzTGlzdC5yZW1vdmUoJ2hpZGRl',
    'bicpOwogICAgcmVmcmVzaFN0YXRlKCk7CiAgICBjbGVhckludGVydmFsKHN0YXRlUG9sbFRpbWVy',
    'KTsKICAgIHN0YXRlUG9sbFRpbWVyID0gc2V0SW50ZXJ2YWwocmVmcmVzaFN0YXRlLCA0MDAwKTsK',
    'ICB9CgogIGZ1bmN0aW9uIHJlZnJlc2hTdGF0ZSgpewogICAgcmV0dXJuIGFwaSgnL2FwaS9zdGF0',
    'ZScsIHt9KS50aGVuKGZ1bmN0aW9uKGRhdGEpewogICAgICBpZiAoIWRhdGEgfHwgIWRhdGEub2sp',
    'IHJldHVybjsKICAgICAgc3RhdGUgPSBkYXRhOwogICAgICAkKCdzdGF0dXNEb3QnKS5jbGFzc0xp',
    'c3QucmVtb3ZlKCdvZmYnKTsKICAgICAgJCgnc3RhdHVzU3ViJykudGV4dENvbnRlbnQgPSBkYXRh',
    'LmFjdGl2ZUFwcCA/ICgnQWN0aXZlOiAnICsgZGF0YS5hY3RpdmVBcHApIDogKCdUZWxlQmVudG8g',
    'dicgKyAoZGF0YS52ZXJzaW9uIHx8ICcnKSk7CiAgICAgIGlmICgkKCdsaXZlVHZCYXInKSkgJCgn',
    'bGl2ZVR2QmFyJykuY2xhc3NMaXN0LnRvZ2dsZSgnaGlkZGVuJywgIWRhdGEubGl2ZVR2QWN0aXZl',
    'KTsKICAgICAgaWYgKHR5cGVvZiBkYXRhLnZvbHVtZSA9PT0gJ251bWJlcicpIHsKICAgICAgICAk',
    'KCd2b2xTbGlkZXInKS52YWx1ZSA9IFN0cmluZyhkYXRhLnZvbHVtZSk7CiAgICAgICAgJCgndm9s',
    'TGJsJykudGV4dENvbnRlbnQgPSBkYXRhLnZvbHVtZSArICclJzsKICAgICAgfQogICAgICAkKCdi',
    'dG5NdXRlJykudGV4dENvbnRlbnQgPSBkYXRhLm11dGVkID8gJ1VubXV0ZScgOiAnTXV0ZSc7CiAg',
    'ICAgIGlmIChzZWxUYWIgPj0gKHN0YXRlLnRhYnMgfHwgW10pLmxlbmd0aCkgc2VsVGFiID0gMDsK',
    'ICAgICAgcmVuZGVyRWRpdG9yKCk7CiAgICB9KS5jYXRjaChmdW5jdGlvbigpewogICAgICAkKCdz',
    'dGF0dXNEb3QnKS5jbGFzc0xpc3QuYWRkKCdvZmYnKTsKICAgIH0pOwogIH0KCiAgZnVuY3Rpb24g',
    'ZG9Mb2dpbigpewogICAgaWYgKGxvZ2luSW5GbGlnaHQpIHJldHVybjsKICAgIHZhciBwd2QgPSAo',
    'JCgncGFzc0lucHV0JykudmFsdWUgfHwgJycpLnRyaW0oKTsKICAgICQoJ2xvZ2luRXJyJykudGV4',
    'dENvbnRlbnQgPSAnJzsKICAgIGlmICghcHdkKSB7ICQoJ2xvZ2luRXJyJykudGV4dENvbnRlbnQg',
    'PSBULndyb25nUGFzczsgcmV0dXJuOyB9CiAgICBsb2dpbkluRmxpZ2h0ID0gdHJ1ZTsKICAgICQo',
    'J2J0bkxvZ2luJykuZGlzYWJsZWQgPSB0cnVlOwogICAgYXBpKCcvYXBpL2F1dGgnLCB7IHBhc3N3',
    'b3JkOiBwd2QgfSkudGhlbihmdW5jdGlvbihyZXMpewogICAgICBsb2dpbkluRmxpZ2h0ID0gZmFs',
    'c2U7CiAgICAgICQoJ2J0bkxvZ2luJykuZGlzYWJsZWQgPSBmYWxzZTsKICAgICAgaWYgKHJlcyAm',
    'JiByZXMub2spIHsKICAgICAgICBzaG93QXBwKCk7CiAgICAgIH0gZWxzZSBpZiAocmVzICYmIHJl',
    'cy5fc3RhdHVzID09PSA0MjkpIHsKICAgICAgICAkKCdsb2dpbkVycicpLnRleHRDb250ZW50ID0g',
    'VC50b29NYW55OwogICAgICB9IGVsc2UgewogICAgICAgICQoJ2xvZ2luRXJyJykudGV4dENvbnRl',
    'bnQgPSBULndyb25nUGFzczsKICAgICAgICAkKCdwYXNzSW5wdXQnKS5mb2N1cygpOwogICAgICAg',
    'ICQoJ3Bhc3NJbnB1dCcpLnNlbGVjdCgpOwogICAgICB9CiAgICB9KS5jYXRjaChmdW5jdGlvbigp',
    'ewogICAgICBsb2dpbkluRmxpZ2h0ID0gZmFsc2U7CiAgICAgICQoJ2J0bkxvZ2luJykuZGlzYWJs',
    'ZWQgPSBmYWxzZTsKICAgICAgJCgnbG9naW5FcnInKS50ZXh0Q29udGVudCA9IFQud3JvbmdQYXNz',
    'OwogICAgfSk7CiAgfQoKICAvLyBUYWIgc3dpdGNoZXIKICB2YXIgbmF2QnRucyA9IGRvY3VtZW50',
    'LnF1ZXJ5U2VsZWN0b3JBbGwoJyNib3R0b21OYXYgYnV0dG9uJyk7CiAgZnVuY3Rpb24gc3dpdGNo',
    'VGFiKHRhcmdldCl7CiAgICBuYXZCdG5zLmZvckVhY2goZnVuY3Rpb24oYil7IGIuY2xhc3NMaXN0',
    'LnRvZ2dsZSgnYWN0aXZlJywgYi5nZXRBdHRyaWJ1dGUoJ2RhdGEtdGFiJykgPT09IHRhcmdldCk7',
    'IH0pOwogICAgJCgndGFiS2InKS5jbGFzc0xpc3QudG9nZ2xlKCdoaWRkZW4nLCB0YXJnZXQgIT09',
    'ICdrYicpOwogICAgJCgndGFiUmVtb3RlJykuY2xhc3NMaXN0LnRvZ2dsZSgnaGlkZGVuJywgdGFy',
    'Z2V0ICE9PSAncmVtb3RlJyk7CiAgICAkKCd0YWJFZGl0b3InKS5jbGFzc0xpc3QudG9nZ2xlKCdo',
    'aWRkZW4nLCB0YXJnZXQgIT09ICdlZGl0b3InKTsKICAgIGlmICh0YXJnZXQgPT09ICdlZGl0b3In',
    'KSByZWZyZXNoU3RhdGUoKTsKICB9CiAgbmF2QnRucy5mb3JFYWNoKGZ1bmN0aW9uKGJ0bil7CiAg',
    'ICBidG4uYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyBzd2l0Y2hUYWIoYnRu',
    'LmdldEF0dHJpYnV0ZSgnZGF0YS10YWInKSk7IH0pOwogIH0pOwoKICAvLyBTZW5kIFVSTCB0byBU',
    'VgogIGZ1bmN0aW9uIG5vcm1hbGl6ZUlucHV0VXJsKHJhdyl7CiAgICB2YXIgdSA9IChyYXcgfHwg',
    'JycpLnRyaW0oKTsKICAgIGlmICghdSkgcmV0dXJuICcnOwogICAgaWYgKCEvXihodHRwcz98cnRz',
    'cHxydG1wcz8pOlwvXC8vaS50ZXN0KHUpKSB1ID0gJ2h0dHBzOi8vJyArIHU7CiAgICByZXR1cm4g',
    'dTsKICB9CiAgZnVuY3Rpb24gZGVyaXZlVGl0bGVGcm9tVXJsKHVybCl7CiAgICB0cnkgewogICAg',
    'ICB2YXIgaCA9IG5ldyBVUkwodXJsKS5ob3N0bmFtZS5yZXBsYWNlKC9eKHd3d3xtKVwuL2ksICcn',
    'KTsKICAgICAgaWYgKGggPT09ICd5b3V0dWJlLmNvbScgfHwgaCA9PT0gJ3lvdXR1LmJlJykgcmV0',
    'dXJuICdZb3VUdWJlJzsKICAgICAgaWYgKGggPT09ICduZXRmbGl4LmNvbScpIHJldHVybiAnTmV0',
    'ZmxpeCc7CiAgICAgIGlmIChoID09PSAndHdpdGNoLnR2JykgcmV0dXJuICdUd2l0Y2gnOwogICAg',
    'ICBpZiAoaCA9PT0gJ3ByaW1ldmlkZW8uY29tJykgcmV0dXJuICdQcmltZSBWaWRlbyc7CiAgICAg',
    'IGlmIChoID09PSAnZGlzbmV5cGx1cy5jb20nKSByZXR1cm4gJ0Rpc25leSsnOwogICAgICBpZiAo',
    'aCA9PT0gJ3JhaXBsYXkuaXQnKSByZXR1cm4gJ1JhaVBsYXknOwogICAgICBpZiAoaCA9PT0gJ29w',
    'ZW4uc3BvdGlmeS5jb20nKSByZXR1cm4gJ1Nwb3RpZnknOwogICAgICBpZiAoaCA9PT0gJ2FwcC5w',
    'bGV4LnR2JykgcmV0dXJuICdQbGV4JzsKICAgICAgcmV0dXJuIGggPyAoaC5jaGFyQXQoMCkudG9V',
    'cHBlckNhc2UoKSArIGguc2xpY2UoMSkpIDogJ1dlYiBMaW5rJzsKICAgIH0gY2F0Y2ggKGUpIHsg',
    'cmV0dXJuICdXZWIgTGluayc7IH0KICB9CiAgZnVuY3Rpb24gc2VuZFVybFRvVHYoKXsKICAgIHZh',
    'ciB1ID0gbm9ybWFsaXplSW5wdXRVcmwoJCgnc2VuZFVybElucHV0JykudmFsdWUpOwogICAgaWYg',
    'KCF1IHx8ICEvXihodHRwcz98cnRzcHxydG1wcz8pOlwvXC9bXlxzXSskL2kudGVzdCh1KSkgewog',
    'ICAgICBzaG93VG9hc3QoVC5pbnZhbGlkVXJsKTsKICAgICAgcmV0dXJuOwogICAgfQogICAgdmFy',
    'IG1vZGUgPSAkKCdzZW5kVXJsTW9kZScpLnZhbHVlIHx8ICdhdXRvJzsKICAgIGFwaSgnL2FwaS9z',
    'ZW5kLXVybCcsIHsgdXJsOiB1LCBtb2RlOiBtb2RlIH0pLnRoZW4oZnVuY3Rpb24ocil7CiAgICAg',
    'IGlmIChyICYmIHIub2spIHsKICAgICAgICBzaG93VG9hc3QoVC51cmxPcGVuZWQpOwogICAgICAg',
    'IHNldFRpbWVvdXQocmVmcmVzaFN0YXRlLCA1MDApOwogICAgICB9IGVsc2UgaWYgKHIgJiYgci5l',
    'cnJvcikgewogICAgICAgIHNob3dUb2FzdChyLmVycm9yKTsKICAgICAgfQogICAgfSk7CiAgfQog',
    'ICQoJ2J0bk9wZW5VcmxUdicpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgc2VuZFVybFRvVHYp',
    'OwogICQoJ3NlbmRVcmxJbnB1dCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2tleWRvd24nLCBmdW5jdGlv',
    'bihlKXsgaWYgKGUua2V5ID09PSAnRW50ZXInKSBzZW5kVXJsVG9UdigpOyB9KTsKICAkKCdidG5D',
    'bGVhclVybCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgJCgnc2VuZFVy',
    'bElucHV0JykudmFsdWUgPSAnJzsgJCgnc2VuZFVybElucHV0JykuZm9jdXMoKTsgfSk7CiAgJCgn',
    'YnRuU2F2ZVVybFRpbGUnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAg',
    'ICB2YXIgdSA9IG5vcm1hbGl6ZUlucHV0VXJsKCQoJ3NlbmRVcmxJbnB1dCcpLnZhbHVlKTsKICAg',
    'IGlmICghdSB8fCAhL15odHRwcz86XC9cL1teXHNdKyQvaS50ZXN0KHUpKSB7CiAgICAgIHNob3dU',
    'b2FzdChULmludmFsaWRVcmwpOwogICAgICByZXR1cm47CiAgICB9CiAgICB2YXIgbW9kZSA9ICQo',
    'J3NlbmRVcmxNb2RlJykudmFsdWUgfHwgJ2F1dG8nOwogICAgc3dpdGNoVGFiKCdlZGl0b3InKTsK',
    'ICAgIG9wZW5UaWxlRm9ybSh7CiAgICAgIGlkOiAnJywKICAgICAga2luZDogJ3B3YScsCiAgICAg',
    'IHRpdGxlOiBkZXJpdmVUaXRsZUZyb21VcmwodSksCiAgICAgIHN1YnRpdGxlOiB1LAogICAgICBw',
    'd2FVcmw6IHUsCiAgICAgIHRpbGVTaXplOiAnMXgxJywKICAgICAgcHdhSXNvbGF0ZWRQcm9maWxl',
    'OiB0cnVlLAogICAgICBwd2FVc2VyQWdlbnQ6IG1vZGUgPT09ICdzbWFydHR2JyA/ICdzbWFydHR2',
    'JyA6ICcnLAogICAgICBhY2NlbnRDb2xvcjogJyMzOGJkZjgnCiAgICB9KTsKICB9KTsKCiAgLy8g',
    'QXV0aCBldmVudHMKICAkKCdidG5Mb2dpbicpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZG9M',
    'b2dpbik7CiAgJCgnYnRuU2hvd1Bhc3MnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0',
    'aW9uKCl7CiAgICBsb2dpblBhc3NWaXNpYmxlID0gIWxvZ2luUGFzc1Zpc2libGU7CiAgICAkKCdw',
    'YXNzSW5wdXQnKS50eXBlID0gbG9naW5QYXNzVmlzaWJsZSA/ICd0ZXh0JyA6ICdwYXNzd29yZCc7',
    'CiAgICAkKCdidG5TaG93UGFzcycpLnRleHRDb250ZW50ID0gbG9naW5QYXNzVmlzaWJsZSA/IFQu',
    'aGlkZSA6IFQuc2hvdzsKICB9KTsKICAkKCdwYXNzSW5wdXQnKS5hZGRFdmVudExpc3RlbmVyKCdr',
    'ZXlkb3duJywgZnVuY3Rpb24oZSl7IGlmIChlLmtleSA9PT0gJ0VudGVyJykgZG9Mb2dpbigpOyB9',
    'KTsKICAkKCdidG5Mb2dvdXQnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7',
    'CiAgICBhcGkoJy9hcGkvbG9nb3V0Jywge30pLmZpbmFsbHkoZnVuY3Rpb24oKXsgc2hvd0xvZ2lu',
    'KCcnKTsgfSk7CiAgfSk7CgogIC8vIEtleWJvYXJkICYgUGFzdGUKICBmdW5jdGlvbiBzZW5kVHlw',
    'ZWRUZXh0KHNlbmRFbnRlcil7CiAgICB2YXIgZWwgPSBwYXNzTW9kZSA/ICQoJ2tiUGFzcycpIDog',
    'JCgna2JUZXh0Jyk7CiAgICB2YXIgdHh0ID0gZWwudmFsdWU7CiAgICBpZiAoIXR4dCAmJiAhc2Vu',
    'ZEVudGVyKSByZXR1cm47CiAgICBhcGkoJy9hcGkvdHlwZScsIHsgdGV4dDogdHh0LCBzZW5kRW50',
    'ZXI6ICEhc2VuZEVudGVyLCBtYXNrZWQ6ICEhcGFzc01vZGUgfSkudGhlbihmdW5jdGlvbihyKXsK',
    'ICAgICAgaWYgKHIgJiYgci5vaykgewogICAgICAgIGVsLnZhbHVlID0gJyc7CiAgICAgICAgc2hv',
    'd1RvYXN0KFQuc2VudCk7CiAgICAgIH0KICAgIH0pOwogIH0KICAkKCdidG5TZW5kVGV4dCcpLmFk',
    'ZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgc2VuZFR5cGVkVGV4dChmYWxzZSk7',
    'IH0pOwogICQoJ2J0blNlbmRFbnRlcicpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rp',
    'b24oKXsgc2VuZFR5cGVkVGV4dCh0cnVlKTsgfSk7CiAgJCgnYnRuQ2xlYXJUZXh0JykuYWRkRXZl',
    'bnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyAkKCdrYlRleHQnKS52YWx1ZSA9ICcnOyAk',
    'KCdrYlBhc3MnKS52YWx1ZSA9ICcnOyB9KTsKICAkKCdidG5Ub2dnbGVNYXNrJykuYWRkRXZlbnRM',
    'aXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgcGFzc01vZGUgPSAhcGFzc01vZGU7CiAg',
    'ICAkKCdrYlRleHQnKS5jbGFzc0xpc3QudG9nZ2xlKCdoaWRkZW4nLCBwYXNzTW9kZSk7CiAgICAk',
    'KCdrYlBhc3MnKS5jbGFzc0xpc3QudG9nZ2xlKCdoaWRkZW4nLCAhcGFzc01vZGUpOwogICAgJCgn',
    'YnRuVG9nZ2xlTWFzaycpLnRleHRDb250ZW50ID0gcGFzc01vZGUgPyBULnBsYWluTW9kZSA6IFQu',
    'cGFzc01vZGU7CiAgICAocGFzc01vZGUgPyAkKCdrYlBhc3MnKSA6ICQoJ2tiVGV4dCcpKS5mb2N1',
    'cygpOwogIH0pOwogIGRvY3VtZW50LnF1ZXJ5U2VsZWN0b3JBbGwoJ1tkYXRhLWtleV0nKS5mb3JF',
    'YWNoKGZ1bmN0aW9uKGJ0bil7CiAgICBidG4uYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5j',
    'dGlvbigpewogICAgICBhcGkoJy9hcGkvdHlwZScsIHsgc3BlY2lhbEtleTogYnRuLmdldEF0dHJp',
    'YnV0ZSgnZGF0YS1rZXknKSB9KTsKICAgIH0pOwogIH0pOwoKICAvLyBSZW1vdGUgJiBUb3VjaHBh',
    'ZAogIGRvY3VtZW50LnF1ZXJ5U2VsZWN0b3JBbGwoJ1tkYXRhLW5hdl0nKS5mb3JFYWNoKGZ1bmN0',
    'aW9uKGJ0bil7CiAgICBidG4uYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewog',
    'ICAgICBhcGkoJy9hcGkvbmF2JywgeyBhY3Rpb246IGJ0bi5nZXRBdHRyaWJ1dGUoJ2RhdGEtbmF2',
    'JykgfSkudGhlbihmdW5jdGlvbigpewogICAgICAgIHNldFRpbWVvdXQocmVmcmVzaFN0YXRlLCAz',
    'MDApOwogICAgICB9KTsKICAgIH0pOwogIH0pOwoKICB2YXIgcGFkID0gJCgndG91Y2hwYWQnKTsK',
    'ICB2YXIgdEFjdGl2ZSA9IGZhbHNlLCB0TGFzdFggPSAwLCB0TGFzdFkgPSAwLCB0U3RhcnRYID0g',
    'MCwgdFN0YXJ0WSA9IDAsIHRTdGFydFRpbWUgPSAwLCB0TWF4VG91Y2hlcyA9IDA7CiAgdmFyIGFj',
    'Y1ggPSAwLCBhY2NZID0gMCwgbW92ZVRpbWVyID0gbnVsbDsKICBmdW5jdGlvbiBmbHVzaE1vdXNl',
    'TW92ZSgpewogICAgbW92ZVRpbWVyID0gbnVsbDsKICAgIHZhciBkeCA9IE1hdGgucm91bmQoYWNj',
    'WCksIGR5ID0gTWF0aC5yb3VuZChhY2NZKTsKICAgIGFjY1ggLT0gZHg7IGFjY1kgLT0gZHk7CiAg',
    'ICBpZiAoZHggIT09IDAgfHwgZHkgIT09IDApIHsKICAgICAgYXBpKCcvYXBpL21vdXNlJywgeyBh',
    'Y3Rpb246ICdtb3ZlJywgZHg6IGR4LCBkeTogZHkgfSk7CiAgICB9CiAgfQogIHBhZC5hZGRFdmVu',
    'dExpc3RlbmVyKCd0b3VjaHN0YXJ0JywgZnVuY3Rpb24oZSl7CiAgICBlLnByZXZlbnREZWZhdWx0',
    'KCk7CiAgICB0QWN0aXZlID0gdHJ1ZTsKICAgIHRNYXhUb3VjaGVzID0gTWF0aC5tYXgodE1heFRv',
    'dWNoZXMsIGUudG91Y2hlcy5sZW5ndGgpOwogICAgdmFyIHAgPSBlLnRvdWNoZXNbMF07CiAgICB0',
    'TGFzdFggPSB0U3RhcnRYID0gcC5jbGllbnRYOwogICAgdExhc3RZID0gdFN0YXJ0WSA9IHAuY2xp',
    'ZW50WTsKICAgIHRTdGFydFRpbWUgPSBEYXRlLm5vdygpOwogIH0sIHsgcGFzc2l2ZTogZmFsc2Ug',
    'fSk7CiAgcGFkLmFkZEV2ZW50TGlzdGVuZXIoJ3RvdWNobW92ZScsIGZ1bmN0aW9uKGUpewogICAg',
    'ZS5wcmV2ZW50RGVmYXVsdCgpOwogICAgaWYgKCF0QWN0aXZlIHx8IGUudG91Y2hlcy5sZW5ndGgg',
    'PT09IDApIHJldHVybjsKICAgIHZhciBwID0gZS50b3VjaGVzWzBdOwogICAgYWNjWCArPSAocC5j',
    'bGllbnRYIC0gdExhc3RYKSAqIDEuNzU7CiAgICBhY2NZICs9IChwLmNsaWVudFkgLSB0TGFzdFkp',
    'ICogMS43NTsKICAgIHRMYXN0WCA9IHAuY2xpZW50WDsgdExhc3RZID0gcC5jbGllbnRZOwogICAg',
    'aWYgKCFtb3ZlVGltZXIpIG1vdmVUaW1lciA9IHNldFRpbWVvdXQoZmx1c2hNb3VzZU1vdmUsIDMy',
    'KTsKICB9LCB7IHBhc3NpdmU6IGZhbHNlIH0pOwogIHBhZC5hZGRFdmVudExpc3RlbmVyKCd0b3Vj',
    'aGVuZCcsIGZ1bmN0aW9uKGUpewogICAgZS5wcmV2ZW50RGVmYXVsdCgpOwogICAgaWYgKGUudG91',
    'Y2hlcy5sZW5ndGggPiAwKSByZXR1cm47CiAgICB0QWN0aXZlID0gZmFsc2U7CiAgICB2YXIgZHQg',
    'PSBEYXRlLm5vdygpIC0gdFN0YXJ0VGltZTsKICAgIHZhciBkaXN0ID0gTWF0aC5oeXBvdCh0TGFz',
    'dFggLSB0U3RhcnRYLCB0TGFzdFkgLSB0U3RhcnRZKTsKICAgIGlmIChkdCA8IDI0MCAmJiBkaXN0',
    'IDwgMTApIHsKICAgICAgYXBpKCcvYXBpL21vdXNlJywgeyBhY3Rpb246ICdjbGljaycsIGJ1dHRv',
    'bjogdE1heFRvdWNoZXMgPj0gMiA/ICdyaWdodCcgOiAnbGVmdCcgfSk7CiAgICB9CiAgICB0TWF4',
    'VG91Y2hlcyA9IDA7CiAgfSwgeyBwYXNzaXZlOiBmYWxzZSB9KTsKICAvLyBEZXNrdG9wIHBvaW50',
    'ZXIgZmFsbGJhY2sgZm9yIHRvdWNocGFkCiAgdmFyIG1Eb3duID0gZmFsc2U7CiAgcGFkLmFkZEV2',
    'ZW50TGlzdGVuZXIoJ21vdXNlZG93bicsIGZ1bmN0aW9uKGUpeyBtRG93biA9IHRydWU7IHRMYXN0',
    'WCA9IHRTdGFydFggPSBlLmNsaWVudFg7IHRMYXN0WSA9IHRTdGFydFkgPSBlLmNsaWVudFk7IHRT',
    'dGFydFRpbWUgPSBEYXRlLm5vdygpOyB9KTsKICB3aW5kb3cuYWRkRXZlbnRMaXN0ZW5lcignbW91',
    'c2Vtb3ZlJywgZnVuY3Rpb24oZSl7CiAgICBpZiAoIW1Eb3duKSByZXR1cm47CiAgICBhY2NYICs9',
    'IChlLmNsaWVudFggLSB0TGFzdFgpICogMS41OwogICAgYWNjWSArPSAoZS5jbGllbnRZIC0gdExh',
    'c3RZKSAqIDEuNTsKICAgIHRMYXN0WCA9IGUuY2xpZW50WDsgdExhc3RZID0gZS5jbGllbnRZOwog',
    'ICAgaWYgKCFtb3ZlVGltZXIpIG1vdmVUaW1lciA9IHNldFRpbWVvdXQoZmx1c2hNb3VzZU1vdmUs',
    'IDMyKTsKICB9KTsKICB3aW5kb3cuYWRkRXZlbnRMaXN0ZW5lcignbW91c2V1cCcsIGZ1bmN0aW9u',
    'KCl7CiAgICBpZiAoIW1Eb3duKSByZXR1cm47CiAgICBtRG93biA9IGZhbHNlOwogICAgaWYgKERh',
    'dGUubm93KCkgLSB0U3RhcnRUaW1lIDwgMjIwICYmIE1hdGguaHlwb3QodExhc3RYIC0gdFN0YXJ0',
    'WCwgdExhc3RZIC0gdFN0YXJ0WSkgPCA4KSB7CiAgICAgIGFwaSgnL2FwaS9tb3VzZScsIHsgYWN0',
    'aW9uOiAnY2xpY2snLCBidXR0b246ICdsZWZ0JyB9KTsKICAgIH0KICB9KTsKICAkKCdidG5MQ2xp',
    'Y2snKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7IGFwaSgnL2FwaS9tb3Vz',
    'ZScsIHsgYWN0aW9uOiAnY2xpY2snLCBidXR0b246ICdsZWZ0JyB9KTsgfSk7CiAgJCgnYnRuUkNs',
    'aWNrJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyBhcGkoJy9hcGkvbW91',
    'c2UnLCB7IGFjdGlvbjogJ2NsaWNrJywgYnV0dG9uOiAncmlnaHQnIH0pOyB9KTsKICAkKCdidG5T',
    'Y3JvbGxVcCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgYXBpKCcvYXBp',
    'L21vdXNlJywgeyBhY3Rpb246ICd3aGVlbCcsIGRlbHRhOiAzIH0pOyB9KTsKICAkKCdidG5TY3Jv',
    'bGxEbicpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgYXBpKCcvYXBpL21v',
    'dXNlJywgeyBhY3Rpb246ICd3aGVlbCcsIGRlbHRhOiAtMyB9KTsgfSk7CgogIC8vIFZvbHVtZQog',
    'IHZhciB2b2xEZWJvdW5jZSA9IG51bGw7CiAgJCgndm9sU2xpZGVyJykuYWRkRXZlbnRMaXN0ZW5l',
    'cignaW5wdXQnLCBmdW5jdGlvbigpewogICAgdmFyIHYgPSBwYXJzZUludCh0aGlzLnZhbHVlLCAx',
    'MCkgfHwgMDsKICAgICQoJ3ZvbExibCcpLnRleHRDb250ZW50ID0gdiArICclJzsKICAgIGNsZWFy',
    'VGltZW91dCh2b2xEZWJvdW5jZSk7CiAgICB2b2xEZWJvdW5jZSA9IHNldFRpbWVvdXQoZnVuY3Rp',
    'b24oKXsgYXBpKCcvYXBpL3ZvbHVtZScsIHsgcGVyY2VudDogdiB9KTsgfSwgOTApOwogIH0pOwog',
    'ICQoJ2J0blZvbERuJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAg',
    'dmFyIHYgPSBNYXRoLm1heCgwLCAocGFyc2VJbnQoJCgndm9sU2xpZGVyJykudmFsdWUsIDEwKSB8',
    'fCAwKSAtIDUpOwogICAgJCgndm9sU2xpZGVyJykudmFsdWUgPSBTdHJpbmcodik7ICQoJ3ZvbExi',
    'bCcpLnRleHRDb250ZW50ID0gdiArICclJzsKICAgIGFwaSgnL2FwaS92b2x1bWUnLCB7IHBlcmNl',
    'bnQ6IHYgfSk7CiAgfSk7CiAgJCgnYnRuVm9sVXAnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycs',
    'IGZ1bmN0aW9uKCl7CiAgICB2YXIgdiA9IE1hdGgubWluKDEwMCwgKHBhcnNlSW50KCQoJ3ZvbFNs',
    'aWRlcicpLnZhbHVlLCAxMCkgfHwgMCkgKyA1KTsKICAgICQoJ3ZvbFNsaWRlcicpLnZhbHVlID0g',
    'U3RyaW5nKHYpOyAkKCd2b2xMYmwnKS50ZXh0Q29udGVudCA9IHYgKyAnJSc7CiAgICBhcGkoJy9h',
    'cGkvdm9sdW1lJywgeyBwZXJjZW50OiB2IH0pOwogIH0pOwogICQoJ2J0bk11dGUnKS5hZGRFdmVu',
    'dExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICBhcGkoJy9hcGkvdm9sdW1lJywgeyB0',
    'b2dnbGVNdXRlOiB0cnVlIH0pLnRoZW4oZnVuY3Rpb24oKXsgc2V0VGltZW91dChyZWZyZXNoU3Rh',
    'dGUsIDI1MCk7IH0pOwogIH0pOwoKICAvLyBQb3dlciAoMi1zdGVwIGNvbmZpcm1hdGlvbikKICBk',
    'b2N1bWVudC5xdWVyeVNlbGVjdG9yQWxsKCdbZGF0YS1wb3dlcl0nKS5mb3JFYWNoKGZ1bmN0aW9u',
    'KGJ0bil7CiAgICBidG4uYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAg',
    'ICBwZW5kaW5nUG93ZXIgPSBidG4uZ2V0QXR0cmlidXRlKCdkYXRhLXBvd2VyJyk7CiAgICAgICQo',
    'J3Bvd2VyQ29uZmlybVR4dCcpLnRleHRDb250ZW50ID0gVC5jb25maXJtUG93ZXIgKyAnICgnICsg',
    'YnRuLnRleHRDb250ZW50ICsgJyknOwogICAgICAkKCdwb3dlckNvbmZpcm0nKS5jbGFzc0xpc3Qu',
    'cmVtb3ZlKCdoaWRkZW4nKTsKICAgIH0pOwogIH0pOwogICQoJ2J0blBvd2VyTm8nKS5hZGRFdmVu',
    'dExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7IHBlbmRpbmdQb3dlciA9ICcnOyAkKCdwb3dl',
    'ckNvbmZpcm0nKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsgfSk7CiAgJCgnYnRuUG93ZXJZZXMn',
    'KS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7CiAgICBpZiAoIXBlbmRpbmdQ',
    'b3dlcikgcmV0dXJuOwogICAgdmFyIGFjdCA9IHBlbmRpbmdQb3dlcjsKICAgIHBlbmRpbmdQb3dl',
    'ciA9ICcnOwogICAgJCgncG93ZXJDb25maXJtJykuY2xhc3NMaXN0LmFkZCgnaGlkZGVuJyk7CiAg',
    'ICBhcGkoJy9hcGkvcG93ZXInLCB7IGFjdGlvbjogYWN0IH0pLnRoZW4oZnVuY3Rpb24oKXsgc2hv',
    'd1RvYXN0KFQuc2VudCk7IH0pOwogIH0pOwoKICAvLyBRdWljayBFZGl0b3IKICBmdW5jdGlvbiBi',
    'dWlsZFN3YXRjaGVzKCl7CiAgICB2YXIgYm94ID0gJCgnYWNjZW50U3dhdGNoZXMnKTsKICAgIGJv',
    'eC50ZXh0Q29udGVudCA9ICcnOwogICAgQUNDRU5UUy5mb3JFYWNoKGZ1bmN0aW9uKGhleCl7CiAg',
    'ICAgIHZhciBiID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnYnV0dG9uJyk7CiAgICAgIGIudHlw',
    'ZSA9ICdidXR0b24nOwogICAgICBiLmNsYXNzTmFtZSA9ICdzdycgKyAoaGV4LnRvTG93ZXJDYXNl',
    'KCkgPT09IGNob3NlbkFjY2VudC50b0xvd2VyQ2FzZSgpID8gJyBzZWwnIDogJycpOwogICAgICBi',
    'LnN0eWxlLmJhY2tncm91bmQgPSBoZXg7CiAgICAgIGIuc2V0QXR0cmlidXRlKCdhcmlhLWxhYmVs',
    'JywgaGV4KTsKICAgICAgYi5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1bmN0aW9uKCl7IGNo',
    'b3NlbkFjY2VudCA9IGhleDsgYnVpbGRTd2F0Y2hlcygpOyB9KTsKICAgICAgYm94LmFwcGVuZENo',
    'aWxkKGIpOwogICAgfSk7CiAgfQoKICBmdW5jdGlvbiByZW5kZXJFZGl0b3IoKXsKICAgIHZhciB0',
    'YWJzID0gc3RhdGUudGFicyB8fCBbXTsKICAgIHZhciBiYXIgPSAkKCdjYXRCYXInKTsKICAgIGJh',
    'ci50ZXh0Q29udGVudCA9ICcnOwogICAgdGFicy5mb3JFYWNoKGZ1bmN0aW9uKHRhYiwgaWR4KXsK',
    'ICAgICAgdmFyIGIgPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdidXR0b24nKTsKICAgICAgYi5j',
    'bGFzc05hbWUgPSAnY2hpcCcgKyAoaWR4ID09PSBzZWxUYWIgPyAnIGFjdGl2ZScgOiAnJyk7CiAg',
    'ICAgIGIudGV4dENvbnRlbnQgPSB0YWIubGFiZWwgfHwgKCdUYWIgJyArIChpZHggKyAxKSk7CiAg',
    'ICAgIGIuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpeyBzZWxUYWIgPSBpZHg7',
    'IHJlbmRlckVkaXRvcigpOyB9KTsKICAgICAgYmFyLmFwcGVuZENoaWxkKGIpOwogICAgfSk7CiAg',
    'ICAkKCdidG5DYXREZWwnKS5kaXNhYmxlZCA9IHRhYnMubGVuZ3RoIDw9IDE7CiAgICAkKCdidG5D',
    'YXRMZWZ0JykuZGlzYWJsZWQgPSBzZWxUYWIgPD0gMDsKICAgICQoJ2J0bkNhdFJpZ2h0JykuZGlz',
    'YWJsZWQgPSBzZWxUYWIgPj0gdGFicy5sZW5ndGggLSAxOwoKICAgIHZhciBsaXN0ID0gJCgndGls',
    'ZUxpc3QnKTsKICAgIGxpc3QudGV4dENvbnRlbnQgPSAnJzsKICAgIHZhciBjdXJUYWIgPSB0YWJz',
    'W3NlbFRhYl07CiAgICBpZiAoIWN1clRhYikgcmV0dXJuOwogICAgdmFyIGl0ZW1zID0gY3VyVGFi',
    'Lml0ZW1zIHx8IFtdOwogICAgaWYgKGl0ZW1zLmxlbmd0aCA9PT0gMCkgewogICAgICB2YXIgZW1w',
    'dHkgPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdwJyk7CiAgICAgIGVtcHR5LmNsYXNzTmFtZSA9',
    'ICdtdXRlZCc7CiAgICAgIGVtcHR5LnRleHRDb250ZW50ID0gJ05vIHRpbGVzIGluIHRoaXMgY2F0',
    'ZWdvcnkgeWV0Lic7CiAgICAgIGxpc3QuYXBwZW5kQ2hpbGQoZW1wdHkpOwogICAgICByZXR1cm47',
    'CiAgICB9CiAgICBpdGVtcy5mb3JFYWNoKGZ1bmN0aW9uKGl0LCBpZHgpewogICAgICB2YXIgcm93',
    'ID0gZG9jdW1lbnQuY3JlYXRlRWxlbWVudCgnZGl2Jyk7CiAgICAgIHJvdy5jbGFzc05hbWUgPSAn',
    'dGlsZS1pdGVtJzsKCiAgICAgIHZhciBzdyA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ2Rpdicp',
    'OwogICAgICBzdy5jbGFzc05hbWUgPSAndGlsZS1zd2F0Y2gnOwogICAgICBzdy5zdHlsZS5iYWNr',
    'Z3JvdW5kID0gaXQuYWNjZW50Q29sb3IgfHwgJyMzOGJkZjgnOwogICAgICByb3cuYXBwZW5kQ2hp',
    'bGQoc3cpOwoKICAgICAgdmFyIG1ldGEgPSBkb2N1bWVudC5jcmVhdGVFbGVtZW50KCdkaXYnKTsK',
    'ICAgICAgbWV0YS5jbGFzc05hbWUgPSAndGlsZS1tZXRhJzsKICAgICAgdmFyIHRpdGxlRWwgPSBk',
    'b2N1bWVudC5jcmVhdGVFbGVtZW50KCdkaXYnKTsKICAgICAgdGl0bGVFbC5jbGFzc05hbWUgPSAn',
    'dGlsZS10aXRsZSc7CiAgICAgIHRpdGxlRWwudGV4dENvbnRlbnQgPSBpdC50aXRsZSB8fCAnQXBw',
    'JzsKICAgICAgdmFyIGJkZyA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ3NwYW4nKTsKICAgICAg',
    'YmRnLmNsYXNzTmFtZSA9ICdiYWRnZSc7CiAgICAgIGJkZy50ZXh0Q29udGVudCA9IChpdC5raW5k',
    'IHx8ICdhcHAnKSArICcgwrcgJyArIChpdC50aWxlU2l6ZSB8fCAnMXgxJyk7CiAgICAgIHRpdGxl',
    'RWwuYXBwZW5kQ2hpbGQoYmRnKTsKICAgICAgbWV0YS5hcHBlbmRDaGlsZCh0aXRsZUVsKTsKCiAg',
    'ICAgIHZhciBzdWJFbCA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQoJ2RpdicpOwogICAgICBzdWJF',
    'bC5jbGFzc05hbWUgPSAndGlsZS1zdWInOwogICAgICBzdWJFbC50ZXh0Q29udGVudCA9IGl0LnB3',
    'YVVybCB8fCBpdC5zdWJ0aXRsZSB8fCAnJzsKICAgICAgbWV0YS5hcHBlbmRDaGlsZChzdWJFbCk7',
    'CiAgICAgIHJvdy5hcHBlbmRDaGlsZChtZXRhKTsKCiAgICAgIHZhciBhY3Rpb25zID0gZG9jdW1l',
    'bnQuY3JlYXRlRWxlbWVudCgnZGl2Jyk7CiAgICAgIGFjdGlvbnMuY2xhc3NOYW1lID0gJ3Jvdyc7',
    'CiAgICAgIGFjdGlvbnMuc3R5bGUuZ2FwID0gJzRweCc7CgogICAgICB2YXIgdXBCdG4gPSBkb2N1',
    'bWVudC5jcmVhdGVFbGVtZW50KCdidXR0b24nKTsKICAgICAgdXBCdG4uY2xhc3NOYW1lID0gJ3Nt',
    'JzsKICAgICAgdXBCdG4udGV4dENvbnRlbnQgPSAn4payJzsKICAgICAgdXBCdG4uZGlzYWJsZWQg',
    'PSBpZHggPT09IDA7CiAgICAgIHVwQnRuLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rp',
    'b24oKXsKICAgICAgICBhcGkoJy9hcGkvZWRpdG9yL3RpbGUtbW92ZScsIHsgdGFiSW5kZXg6IHNl',
    'bFRhYiwgZnJvbUluZGV4OiBpZHgsIHRvSW5kZXg6IGlkeCAtIDEgfSkudGhlbihmdW5jdGlvbigp',
    'eyBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwgMjIwKTsgfSk7CiAgICAgIH0pOwogICAgICBhY3Rp',
    'b25zLmFwcGVuZENoaWxkKHVwQnRuKTsKCiAgICAgIHZhciBkbkJ0biA9IGRvY3VtZW50LmNyZWF0',
    'ZUVsZW1lbnQoJ2J1dHRvbicpOwogICAgICBkbkJ0bi5jbGFzc05hbWUgPSAnc20nOwogICAgICBk',
    'bkJ0bi50ZXh0Q29udGVudCA9ICfilrwnOwogICAgICBkbkJ0bi5kaXNhYmxlZCA9IGlkeCA9PT0g',
    'aXRlbXMubGVuZ3RoIC0gMTsKICAgICAgZG5CdG4uYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBm',
    'dW5jdGlvbigpewogICAgICAgIGFwaSgnL2FwaS9lZGl0b3IvdGlsZS1tb3ZlJywgeyB0YWJJbmRl',
    'eDogc2VsVGFiLCBmcm9tSW5kZXg6IGlkeCwgdG9JbmRleDogaWR4ICsgMSB9KS50aGVuKGZ1bmN0',
    'aW9uKCl7IHNldFRpbWVvdXQocmVmcmVzaFN0YXRlLCAyMjApOyB9KTsKICAgICAgfSk7CiAgICAg',
    'IGFjdGlvbnMuYXBwZW5kQ2hpbGQoZG5CdG4pOwoKICAgICAgdmFyIGNvdkJ0biA9IGRvY3VtZW50',
    'LmNyZWF0ZUVsZW1lbnQoJ2J1dHRvbicpOwogICAgICBjb3ZCdG4uY2xhc3NOYW1lID0gJ3NtJzsK',
    'ICAgICAgY292QnRuLnRleHRDb250ZW50ID0gJ/CflrwnOwogICAgICBjb3ZCdG4uYWRkRXZlbnRM',
    'aXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgICAgIGNvdmVyVXBsb2FkVGFyZ2V0ID0g',
    'eyB0YWJJbmRleDogc2VsVGFiLCBpdGVtSWQ6IGl0LmlkIH07CiAgICAgICAgJCgnY292ZXJGaWxl',
    'JykudmFsdWUgPSAnJzsKICAgICAgICAkKCdjb3ZlckZpbGUnKS5jbGljaygpOwogICAgICB9KTsK',
    'ICAgICAgYWN0aW9ucy5hcHBlbmRDaGlsZChjb3ZCdG4pOwoKICAgICAgdmFyIGVkQnRuID0gZG9j',
    'dW1lbnQuY3JlYXRlRWxlbWVudCgnYnV0dG9uJyk7CiAgICAgIGVkQnRuLmNsYXNzTmFtZSA9ICdz',
    'bSc7CiAgICAgIGVkQnRuLnRleHRDb250ZW50ID0gJ+Kcjic7CiAgICAgIGVkQnRuLmFkZEV2ZW50',
    'TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgb3BlblRpbGVGb3JtKGl0KTsgfSk7CiAgICAg',
    'IGFjdGlvbnMuYXBwZW5kQ2hpbGQoZWRCdG4pOwoKICAgICAgdmFyIGRlbEJ0biA9IGRvY3VtZW50',
    'LmNyZWF0ZUVsZW1lbnQoJ2J1dHRvbicpOwogICAgICBkZWxCdG4uY2xhc3NOYW1lID0gJ3NtIGRh',
    'bmdlcic7CiAgICAgIGRlbEJ0bi50ZXh0Q29udGVudCA9ICfinJUnOwogICAgICBkZWxCdG4uYWRk',
    'RXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewogICAgICAgIGlmIChkZWxCdG4uZ2V0',
    'QXR0cmlidXRlKCdkYXRhLWFybScpICE9PSAnMScpIHsKICAgICAgICAgIGRlbEJ0bi5zZXRBdHRy',
    'aWJ1dGUoJ2RhdGEtYXJtJywgJzEnKTsKICAgICAgICAgIGRlbEJ0bi50ZXh0Q29udGVudCA9ICc/',
    'JzsKICAgICAgICAgIHNldFRpbWVvdXQoZnVuY3Rpb24oKXsgZGVsQnRuLnJlbW92ZUF0dHJpYnV0',
    'ZSgnZGF0YS1hcm0nKTsgZGVsQnRuLnRleHRDb250ZW50ID0gJ+KclSc7IH0sIDMwMDApOwogICAg',
    'ICAgICAgcmV0dXJuOwogICAgICAgIH0KICAgICAgICBhcGkoJy9hcGkvZWRpdG9yL3RpbGUtZGVs',
    'ZXRlJywgeyB0YWJJbmRleDogc2VsVGFiLCBpdGVtSWQ6IGl0LmlkIH0pLnRoZW4oZnVuY3Rpb24o',
    'KXsKICAgICAgICAgIHNob3dUb2FzdChULnNhdmVkKTsKICAgICAgICAgIHNldFRpbWVvdXQocmVm',
    'cmVzaFN0YXRlLCAyNDApOwogICAgICAgIH0pOwogICAgICB9KTsKICAgICAgYWN0aW9ucy5hcHBl',
    'bmRDaGlsZChkZWxCdG4pOwoKICAgICAgcm93LmFwcGVuZENoaWxkKGFjdGlvbnMpOwogICAgICBs',
    'aXN0LmFwcGVuZENoaWxkKHJvdyk7CiAgICB9KTsKICB9CgogIGZ1bmN0aW9uIHN5bmNVYUZpZWxk',
    'VmlzaWJpbGl0eSgpewogICAgJCgnZlVhQ3VzdG9tJykuY2xhc3NMaXN0LnRvZ2dsZSgnaGlkZGVu',
    'JywgJCgnZlVhUHJlc2V0JykudmFsdWUgIT09ICdfX2N1c3RvbV9fJyk7CiAgfQogICQoJ2ZVYVBy',
    'ZXNldCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NoYW5nZScsIHN5bmNVYUZpZWxkVmlzaWJpbGl0eSk7',
    'CgogIGZ1bmN0aW9uIG9wZW5UaWxlRm9ybShpdGVtKXsKICAgIGVkaXRpbmdUaWxlSWQgPSBpdGVt',
    'ID8gKGl0ZW0uaWQgfHwgJycpIDogJyc7CiAgICBlZGl0aW5nVGlsZUtpbmQgPSBpdGVtID8gKGl0',
    'ZW0ua2luZCB8fCAncHdhJykgOiAncHdhJzsKICAgICQoJ2ZUaXRsZScpLnZhbHVlID0gaXRlbSA/',
    'IChpdGVtLnRpdGxlIHx8ICcnKSA6ICcnOwogICAgJCgnZlN1YicpLnZhbHVlID0gaXRlbSA/IChp',
    'dGVtLnN1YnRpdGxlIHx8ICcnKSA6ICcnOwogICAgJCgnZlVybCcpLnZhbHVlID0gaXRlbSA/IChp',
    'dGVtLnB3YVVybCB8fCAnJykgOiAnaHR0cHM6Ly8nOwogICAgJCgnZlNpemUnKS52YWx1ZSA9IGl0',
    'ZW0gPyAoaXRlbS50aWxlU2l6ZSB8fCAnMXgxJykgOiAnMXgxJzsKICAgICQoJ2ZJc28nKS52YWx1',
    'ZSA9IChpdGVtICYmIGl0ZW0ucHdhSXNvbGF0ZWRQcm9maWxlID09PSBmYWxzZSkgPyAnMCcgOiAn',
    'MSc7CiAgICB2YXIgdWEgPSAoaXRlbSAmJiBpdGVtLnB3YVVzZXJBZ2VudCkgPyBTdHJpbmcoaXRl',
    'bS5wd2FVc2VyQWdlbnQpLnRyaW0oKSA6ICcnOwogICAgaWYgKCF1YSB8fCB1YSA9PT0gJ3NtYXJ0',
    'dHYnIHx8IHVhID09PSAnY2hyb21lb3MnIHx8IHVhID09PSAnYW5kcm9pZHR2JykgewogICAgICAk',
    'KCdmVWFQcmVzZXQnKS52YWx1ZSA9IHVhOwogICAgICAkKCdmVWFDdXN0b20nKS52YWx1ZSA9ICcn',
    'OwogICAgfSBlbHNlIHsKICAgICAgJCgnZlVhUHJlc2V0JykudmFsdWUgPSAnX19jdXN0b21fXyc7',
    'CiAgICAgICQoJ2ZVYUN1c3RvbScpLnZhbHVlID0gdWE7CiAgICB9CiAgICBzeW5jVWFGaWVsZFZp',
    'c2liaWxpdHkoKTsKICAgIGNob3NlbkFjY2VudCA9IChpdGVtICYmIGl0ZW0uYWNjZW50Q29sb3Ip',
    'ID8gaXRlbS5hY2NlbnRDb2xvciA6ICcjMzhiZGY4JzsKICAgIHZhciBpc1B3YSA9IGVkaXRpbmdU',
    'aWxlS2luZCA9PT0gJ3B3YSc7CiAgICAkKCd1cmxGaWVsZCcpLmNsYXNzTGlzdC50b2dnbGUoJ2hp',
    'ZGRlbicsICFpc1B3YSk7CiAgICAkKCdpc29GaWVsZCcpLmNsYXNzTGlzdC50b2dnbGUoJ2hpZGRl',
    'bicsICFpc1B3YSk7CiAgICAkKCd1YUZpZWxkJykuY2xhc3NMaXN0LnRvZ2dsZSgnaGlkZGVuJywg',
    'IWlzUHdhKTsKICAgIGJ1aWxkU3dhdGNoZXMoKTsKICAgICQoJ3RpbGVGb3JtJykuY2xhc3NMaXN0',
    'LnJlbW92ZSgnaGlkZGVuJyk7CiAgICAkKCdmVGl0bGUnKS5mb2N1cygpOwogIH0KCiAgJCgnYnRu',
    'QWRkVGlsZScpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsgb3BlblRpbGVG',
    'b3JtKG51bGwpOyB9KTsKICAkKCdidG5UaWxlQ2FuY2VsJykuYWRkRXZlbnRMaXN0ZW5lcignY2xp',
    'Y2snLCBmdW5jdGlvbigpeyAkKCd0aWxlRm9ybScpLmNsYXNzTGlzdC5hZGQoJ2hpZGRlbicpOyB9',
    'KTsKICAkKCdidG5UaWxlU2F2ZScpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24o',
    'KXsKICAgIHZhciB0aXRsZSA9ICgkKCdmVGl0bGUnKS52YWx1ZSB8fCAnJykudHJpbSgpOwogICAg',
    'aWYgKCF0aXRsZSkgcmV0dXJuOwogICAgdmFyIHVhVmFsID0gJCgnZlVhUHJlc2V0JykudmFsdWUg',
    'PT09ICdfX2N1c3RvbV9fJyA/ICgkKCdmVWFDdXN0b20nKS52YWx1ZSB8fCAnJykudHJpbSgpIDog',
    'JCgnZlVhUHJlc2V0JykudmFsdWU7CiAgICB2YXIgcGF5bG9hZCA9IHsKICAgICAgdGFiSW5kZXg6',
    'IHNlbFRhYiwKICAgICAgaXRlbUlkOiBlZGl0aW5nVGlsZUlkLAogICAgICB0aXRsZTogdGl0bGUs',
    'CiAgICAgIHN1YnRpdGxlOiAoJCgnZlN1YicpLnZhbHVlIHx8ICcnKS50cmltKCksCiAgICAgIHRp',
    'bGVTaXplOiAkKCdmU2l6ZScpLnZhbHVlLAogICAgICBhY2NlbnRDb2xvcjogY2hvc2VuQWNjZW50',
    'LAogICAgICBwd2FVcmw6IGVkaXRpbmdUaWxlS2luZCA9PT0gJ3B3YScgPyAoJCgnZlVybCcpLnZh',
    'bHVlIHx8ICcnKS50cmltKCkgOiAnJywKICAgICAgcHdhSXNvbGF0ZWRQcm9maWxlOiAkKCdmSXNv',
    'JykudmFsdWUgPT09ICcxJywKICAgICAgcHdhVXNlckFnZW50OiBlZGl0aW5nVGlsZUtpbmQgPT09',
    'ICdwd2EnID8gdWFWYWwgOiAnJwogICAgfTsKICAgIGFwaSgnL2FwaS9lZGl0b3IvdGlsZScsIHBh',
    'eWxvYWQpLnRoZW4oZnVuY3Rpb24ocil7CiAgICAgIGlmIChyICYmIHIub2spIHsKICAgICAgICAk',
    'KCd0aWxlRm9ybScpLmNsYXNzTGlzdC5hZGQoJ2hpZGRlbicpOwogICAgICAgIHNob3dUb2FzdChU',
    'LnNhdmVkKTsKICAgICAgICBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwgMjYwKTsKICAgICAgfSBl',
    'bHNlIGlmIChyICYmIHIuZXJyb3IpIHsKICAgICAgICBzaG93VG9hc3Qoci5lcnJvcik7CiAgICAg',
    'IH0KICAgIH0pOwogIH0pOwoKICAvLyBDYXRlZ29yeSBlZGl0b3IgYWN0aW9ucwogICQoJ2J0bkFk',
    'ZENhdCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgIGNhdEZvcm1N',
    'b2RlID0gJ2FkZCc7CiAgICAkKCdjYXROYW1lSW5wdXQnKS52YWx1ZSA9ICcnOwogICAgJCgnY2F0',
    'Rm9ybScpLmNsYXNzTGlzdC5yZW1vdmUoJ2hpZGRlbicpOwogICAgJCgnY2F0TmFtZUlucHV0Jyku',
    'Zm9jdXMoKTsKICB9KTsKICAkKCdidG5DYXRSZW5hbWUnKS5hZGRFdmVudExpc3RlbmVyKCdjbGlj',
    'aycsIGZ1bmN0aW9uKCl7CiAgICB2YXIgY3VyID0gKHN0YXRlLnRhYnMgfHwgW10pW3NlbFRhYl07',
    'CiAgICBpZiAoIWN1cikgcmV0dXJuOwogICAgY2F0Rm9ybU1vZGUgPSAncmVuYW1lJzsKICAgICQo',
    'J2NhdE5hbWVJbnB1dCcpLnZhbHVlID0gY3VyLmxhYmVsIHx8ICcnOwogICAgJCgnY2F0Rm9ybScp',
    'LmNsYXNzTGlzdC5yZW1vdmUoJ2hpZGRlbicpOwogICAgJCgnY2F0TmFtZUlucHV0JykuZm9jdXMo',
    'KTsKICB9KTsKICAkKCdidG5DYXRDYW5jZWwnKS5hZGRFdmVudExpc3RlbmVyKCdjbGljaycsIGZ1',
    'bmN0aW9uKCl7ICQoJ2NhdEZvcm0nKS5jbGFzc0xpc3QuYWRkKCdoaWRkZW4nKTsgfSk7CiAgJCgn',
    'YnRuQ2F0U2F2ZScpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsKICAgIHZh',
    'ciBuYW1lID0gKCQoJ2NhdE5hbWVJbnB1dCcpLnZhbHVlIHx8ICcnKS50cmltKCk7CiAgICBpZiAo',
    'IW5hbWUpIHJldHVybjsKICAgIGFwaSgnL2FwaS9lZGl0b3IvdGFiJywgeyBtb2RlOiBjYXRGb3Jt',
    'TW9kZSwgdGFiSW5kZXg6IHNlbFRhYiwgbGFiZWw6IG5hbWUgfSkudGhlbihmdW5jdGlvbihyKXsK',
    'ICAgICAgaWYgKHIgJiYgci5vaykgewogICAgICAgICQoJ2NhdEZvcm0nKS5jbGFzc0xpc3QuYWRk',
    'KCdoaWRkZW4nKTsKICAgICAgICBzaG93VG9hc3QoVC5zYXZlZCk7CiAgICAgICAgaWYgKGNhdEZv',
    'cm1Nb2RlID09PSAnYWRkJykgc2VsVGFiID0gKHN0YXRlLnRhYnMgfHwgW10pLmxlbmd0aDsKICAg',
    'ICAgICBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwgMjYwKTsKICAgICAgfQogICAgfSk7CiAgfSk7',
    'CiAgJCgnYnRuQ2F0TGVmdCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNrJywgZnVuY3Rpb24oKXsK',
    'ICAgIGlmIChzZWxUYWIgPD0gMCkgcmV0dXJuOwogICAgYXBpKCcvYXBpL2VkaXRvci90YWItbW92',
    'ZScsIHsgZnJvbUluZGV4OiBzZWxUYWIsIHRvSW5kZXg6IHNlbFRhYiAtIDEgfSkudGhlbihmdW5j',
    'dGlvbigpewogICAgICBzZWxUYWIgLT0gMTsgc2V0VGltZW91dChyZWZyZXNoU3RhdGUsIDI0MCk7',
    'CiAgICB9KTsKICB9KTsKICAkKCdidG5DYXRSaWdodCcpLmFkZEV2ZW50TGlzdGVuZXIoJ2NsaWNr',
    'JywgZnVuY3Rpb24oKXsKICAgIGlmIChzZWxUYWIgPj0gKHN0YXRlLnRhYnMgfHwgW10pLmxlbmd0',
    'aCAtIDEpIHJldHVybjsKICAgIGFwaSgnL2FwaS9lZGl0b3IvdGFiLW1vdmUnLCB7IGZyb21JbmRl',
    'eDogc2VsVGFiLCB0b0luZGV4OiBzZWxUYWIgKyAxIH0pLnRoZW4oZnVuY3Rpb24oKXsKICAgICAg',
    'c2VsVGFiICs9IDE7IHNldFRpbWVvdXQocmVmcmVzaFN0YXRlLCAyNDApOwogICAgfSk7CiAgfSk7',
    'CiAgJCgnYnRuQ2F0RGVsJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlvbigpewog',
    'ICAgaWYgKChzdGF0ZS50YWJzIHx8IFtdKS5sZW5ndGggPD0gMSkgcmV0dXJuOwogICAgaWYgKCQo',
    'J2J0bkNhdERlbCcpLmdldEF0dHJpYnV0ZSgnZGF0YS1hcm0nKSAhPT0gJzEnKSB7CiAgICAgICQo',
    'J2J0bkNhdERlbCcpLnNldEF0dHJpYnV0ZSgnZGF0YS1hcm0nLCAnMScpOwogICAgICAkKCdidG5D',
    'YXREZWwnKS50ZXh0Q29udGVudCA9IFQuY29uZmlybURlbDsKICAgICAgc2V0VGltZW91dChmdW5j',
    'dGlvbigpeyAkKCdidG5DYXREZWwnKS5yZW1vdmVBdHRyaWJ1dGUoJ2RhdGEtYXJtJyk7ICQoJ2J0',
    'bkNhdERlbCcpLnRleHRDb250ZW50ID0gJ0RlbGV0ZSc7IH0sIDMwMDApOwogICAgICByZXR1cm47',
    'CiAgICB9CiAgICAkKCdidG5DYXREZWwnKS5yZW1vdmVBdHRyaWJ1dGUoJ2RhdGEtYXJtJyk7CiAg',
    'ICAkKCdidG5DYXREZWwnKS50ZXh0Q29udGVudCA9ICdEZWxldGUnOwogICAgYXBpKCcvYXBpL2Vk',
    'aXRvci90YWItZGVsZXRlJywgeyB0YWJJbmRleDogc2VsVGFiIH0pLnRoZW4oZnVuY3Rpb24oKXsK',
    'ICAgICAgaWYgKHNlbFRhYiA+IDApIHNlbFRhYiAtPSAxOwogICAgICBzaG93VG9hc3QoVC5zYXZl',
    'ZCk7CiAgICAgIHNldFRpbWVvdXQocmVmcmVzaFN0YXRlLCAyNjApOwogICAgfSk7CiAgfSk7Cgog',
    'IC8vIEltYWdlIHVwbG9hZCBoZWxwZXIgKHJlc2l6ZXMgbGFyZ2UgY2FtZXJhIHBob3RvcyBjbGll',
    'bnQtc2lkZSBpbnRvIGNyaXNwIEpQRUcvUE5HIDwgMk1CKQogIGZ1bmN0aW9uIHVwbG9hZEltYWdl',
    'RmlsZShmaWxlLCB0YXJnZXQsIGV4dHJhKXsKICAgIGlmICghZmlsZSkgcmV0dXJuOwogICAgdmFy',
    'IHJlYWRlciA9IG5ldyBGaWxlUmVhZGVyKCk7CiAgICByZWFkZXIub25sb2FkID0gZnVuY3Rpb24o',
    'KXsKICAgICAgdmFyIGltZyA9IG5ldyBJbWFnZSgpOwogICAgICBpbWcub25sb2FkID0gZnVuY3Rp',
    'b24oKXsKICAgICAgICB2YXIgbWF4RGltID0gdGFyZ2V0ID09PSAnd2FsbHBhcGVyJyA/IDE5MjAg',
    'OiAxMDI0OwogICAgICAgIHZhciB3ID0gaW1nLm5hdHVyYWxXaWR0aCB8fCBpbWcud2lkdGgsIGgg',
    'PSBpbWcubmF0dXJhbEhlaWdodCB8fCBpbWcuaGVpZ2h0OwogICAgICAgIGlmICh3ID4gbWF4RGlt',
    'IHx8IGggPiBtYXhEaW0pIHsKICAgICAgICAgIHZhciByYXRpbyA9IE1hdGgubWluKG1heERpbSAv',
    'IHcsIG1heERpbSAvIGgpOwogICAgICAgICAgdyA9IE1hdGgubWF4KDEsIE1hdGgucm91bmQodyAq',
    'IHJhdGlvKSk7CiAgICAgICAgICBoID0gTWF0aC5tYXgoMSwgTWF0aC5yb3VuZChoICogcmF0aW8p',
    'KTsKICAgICAgICB9CiAgICAgICAgdmFyIGNhbnZhcyA9IGRvY3VtZW50LmNyZWF0ZUVsZW1lbnQo',
    'J2NhbnZhcycpOwogICAgICAgIGNhbnZhcy53aWR0aCA9IHc7IGNhbnZhcy5oZWlnaHQgPSBoOwog',
    'ICAgICAgIHZhciBjdHggPSBjYW52YXMuZ2V0Q29udGV4dCgnMmQnKTsKICAgICAgICBjdHguZHJh',
    'd0ltYWdlKGltZywgMCwgMCwgdywgaCk7CiAgICAgICAgdmFyIGlzUG5nID0gZmlsZS50eXBlID09',
    'PSAnaW1hZ2UvcG5nJyAmJiB0YXJnZXQgPT09ICdjb3Zlcic7CiAgICAgICAgdmFyIGRhdGFVcmwg',
    'PSBpc1BuZyA/IGNhbnZhcy50b0RhdGFVUkwoJ2ltYWdlL3BuZycpIDogY2FudmFzLnRvRGF0YVVS',
    'TCgnaW1hZ2UvanBlZycsIDAuODgpOwogICAgICAgIHZhciBjb21tYSA9IGRhdGFVcmwuaW5kZXhP',
    'ZignLCcpOwogICAgICAgIHZhciBiNjQgPSBjb21tYSA+PSAwID8gZGF0YVVybC5zbGljZShjb21t',
    'YSArIDEpIDogZGF0YVVybDsKICAgICAgICB2YXIgcGF5bG9hZCA9IE9iamVjdC5hc3NpZ24oeyB0',
    'YXJnZXQ6IHRhcmdldCwgZGF0YUJhc2U2NDogYjY0IH0sIGV4dHJhIHx8IHt9KTsKICAgICAgICBh',
    'cGkoJy9hcGkvdXBsb2FkJywgcGF5bG9hZCkudGhlbihmdW5jdGlvbihyKXsKICAgICAgICAgIGlm',
    'IChyICYmIHIub2spIHsKICAgICAgICAgICAgc2hvd1RvYXN0KFQudXBsb2FkZWQpOwogICAgICAg',
    'ICAgICBzZXRUaW1lb3V0KHJlZnJlc2hTdGF0ZSwgMzUwKTsKICAgICAgICAgIH0gZWxzZSBpZiAo',
    'ciAmJiByLmVycm9yKSB7CiAgICAgICAgICAgIHNob3dUb2FzdChyLmVycm9yKTsKICAgICAgICAg',
    'IH0KICAgICAgICB9KS5jYXRjaChmdW5jdGlvbigpe30pOwogICAgICB9OwogICAgICBpbWcuc3Jj',
    'ID0gcmVhZGVyLnJlc3VsdDsKICAgIH07CiAgICByZWFkZXIucmVhZEFzRGF0YVVSTChmaWxlKTsK',
    'ICB9CgogICQoJ2J0blBpY2tXYWxsJykuYWRkRXZlbnRMaXN0ZW5lcignY2xpY2snLCBmdW5jdGlv',
    'bigpeyAkKCd3YWxsRmlsZScpLnZhbHVlID0gJyc7ICQoJ3dhbGxGaWxlJykuY2xpY2soKTsgfSk7',
    'CiAgJCgnd2FsbEZpbGUnKS5hZGRFdmVudExpc3RlbmVyKCdjaGFuZ2UnLCBmdW5jdGlvbigpewog',
    'ICAgaWYgKHRoaXMuZmlsZXMgJiYgdGhpcy5maWxlc1swXSkgdXBsb2FkSW1hZ2VGaWxlKHRoaXMu',
    'ZmlsZXNbMF0sICd3YWxscGFwZXInLCB7fSk7CiAgfSk7CiAgJCgnY292ZXJGaWxlJykuYWRkRXZl',
    'bnRMaXN0ZW5lcignY2hhbmdlJywgZnVuY3Rpb24oKXsKICAgIGlmICh0aGlzLmZpbGVzICYmIHRo',
    'aXMuZmlsZXNbMF0gJiYgY292ZXJVcGxvYWRUYXJnZXQpIHsKICAgICAgdXBsb2FkSW1hZ2VGaWxl',
    'KHRoaXMuZmlsZXNbMF0sICdjb3ZlcicsIGNvdmVyVXBsb2FkVGFyZ2V0KTsKICAgIH0KICB9KTsK',
    'CiAgLy8gQm9vdAogIGFwcGx5TG9jYWxlKCk7CiAgYXBpKCcvYXBpL2luZm8nKS50aGVuKGZ1bmN0',
    'aW9uKGluZm8pewogICAgaWYgKGluZm8gJiYgaW5mby5hdXRoZW50aWNhdGVkKSB7CiAgICAgIHNo',
    'b3dBcHAoKTsKICAgIH0gZWxzZSB7CiAgICAgIHNob3dMb2dpbignJyk7CiAgICB9CiAgfSkuY2F0',
    'Y2goZnVuY3Rpb24oKXsgc2hvd0xvZ2luKCcnKTsgfSk7Cn0pKCk7Cjwvc2NyaXB0Pgo8L2JvZHk+',
    'CjwvaHRtbD4K'
  );

var
  GWebCompanion: TWebCompanionServer = nil;

{$IFDEF WINDOWS}
const
  WIN_BCRYPT_USE_SYSTEM_PREFERRED_RNG = $00000002;

function WinBCryptGenRandom(hAlgorithm: Pointer; pbBuffer: PByte; cbBuffer: LongWord;
  dwFlags: LongWord): LongInt; stdcall; external 'bcrypt.dll' name 'BCryptGenRandom';
{$ENDIF}

procedure FillSecureRandomBytes(Buf: PByte; Count: Integer);
var
  I: Integer;
  Ok: Boolean;
  Seed: QWord;
{$IFNDEF WINDOWS}
  FS: TFileStream;
{$ENDIF}
begin
  if (Buf = nil) or (Count <= 0) then Exit;
  Ok := False;
  {$IFDEF WINDOWS}
  try
    Ok := WinBCryptGenRandom(nil, Buf, LongWord(Count), WIN_BCRYPT_USE_SYSTEM_PREFERRED_RNG) = 0;
  except
    Ok := False;
  end;
  {$ELSE}
  try
    if FileExists('/dev/urandom') then
    begin
      FS := TFileStream.Create('/dev/urandom', fmOpenRead or fmShareDenyNone);
      try
        Ok := FS.Read(Buf^, Count) = Count;
      finally
        FS.Free;
      end;
    end;
  except
    Ok := False;
  end;
  {$ENDIF}
  if not Ok then
  begin
    Randomize;
    Seed := GetTickCount64 xor QWord(PtrUInt(Buf));
    for I := 0 to Count - 1 do
    begin
      Seed := (Seed * QWord(6364136223846793005)) + QWord(1442695040888963407);
      PByteArray(Buf)^[I] := Byte((Seed shr 33) xor QWord(Random(256)));
    end;
  end;
end;

function IsPrivateLanIPv4(const AIp: string): Boolean;
var
  Dot1, Dot2, B1, B2: Integer;
  S: string;
begin
  Result := False;
  S := Trim(AIp);
  Dot1 := Pos('.', S);
  if Dot1 <= 1 then Exit;
  B1 := StrToIntDef(Copy(S, 1, Dot1 - 1), -1);
  Delete(S, 1, Dot1);
  Dot2 := Pos('.', S);
  if Dot2 <= 1 then Exit;
  B2 := StrToIntDef(Copy(S, 1, Dot2 - 1), -1);
  Result :=
    (B1 = 10) or
    ((B1 = 192) and (B2 = 168)) or
    ((B1 = 172) and (B2 >= 16) and (B2 <= 31));
end;

procedure CollectLocalIPv4List(out AList: TStringArray);
const
  // Probe private RFC1918 LAN targets before public internet so VPN tunnels don't hijack the LAN IP
  PROBE_HOSTS: array[0..4] of string = (
    '192.168.1.1', '192.168.0.1', '10.0.0.1', '172.16.0.1', '8.8.8.8'
  );
var
  Sock: LongInt;
  RemoteAddr, LocalAddr: TInetSockAddr;
  AddrLen: TSockLen;
  Cand: string;
  I: Integer;

  procedure AddUniqueIP(const AIp: string);
  var
    K: Integer;
    Clean: string;
  begin
    Clean := Trim(AIp);
    if (Clean = '') or (Clean = '0.0.0.0') or (Clean = '127.0.0.1') then Exit;
    for K := 0 to High(AList) do
      if AList[K] = Clean then Exit;
    SetLength(AList, Length(AList) + 1);
    AList[High(AList)] := Clean;
  end;

{$IFDEF UNIX}
  procedure ScanLinuxPhysicalInterfaces;
  var
    IpBin, OutStr, Line, Iface, Addr, IpOnly: string;
    Proc: TProcess;
    Mem: TMemoryStream;
    Buf: array[0..2047] of Byte;
    SL, Parts: TStringList;
    N, J, SlashPos: Integer;
    StartTick: QWord;
    PublicFallback: TStringArray;
  begin
    IpBin := FindDefaultExecutablePath('ip');
    if IpBin = '' then Exit;
    SetLength(PublicFallback, 0);
    Proc := TProcess.Create(nil);
    Mem := TMemoryStream.Create;
    SL := TStringList.Create;
    Parts := TStringList.Create;
    try
      try
        Proc.Executable := IpBin;
        Proc.Parameters.Add('-o');
        Proc.Parameters.Add('-4');
        Proc.Parameters.Add('addr');
        Proc.Parameters.Add('show');
        Proc.Parameters.Add('up');
        Proc.Parameters.Add('scope');
        Proc.Parameters.Add('global');
        SanitizeAppImageChildEnvironment(Proc);
        Proc.Options := [poUsePipes, poNoConsole];
        Proc.Execute;
        StartTick := GetTickCount64;
        while Proc.Running do
        begin
          while Proc.Output.NumBytesAvailable > 0 do
          begin
            N := Proc.Output.Read(Buf, SizeOf(Buf));
            if N > 0 then Mem.WriteBuffer(Buf, N) else Break;
          end;
          if GetTickCount64 - StartTick > 900 then
          begin
            Proc.Terminate(1);
            Exit;
          end;
          Sleep(5);
        end;
        while Proc.Output.NumBytesAvailable > 0 do
        begin
          N := Proc.Output.Read(Buf, SizeOf(Buf));
          if N > 0 then Mem.WriteBuffer(Buf, N) else Break;
        end;
        if (Proc.ExitStatus <> 0) or (Mem.Size <= 0) then Exit;
        SetLength(OutStr, Mem.Size);
        Mem.Position := 0;
        Mem.ReadBuffer(OutStr[1], Mem.Size);
        SL.Text := OutStr;
        Parts.Delimiter := ' ';
        Parts.StrictDelimiter := False;
        for J := 0 to SL.Count - 1 do
        begin
          Line := Trim(SL[J]);
          if Line = '' then Continue;
          Parts.DelimitedText := Line;
          if Parts.Count < 4 then Continue;
          Iface := LowerCase(Parts[1]);
          // Skip virtual, container, bridge, and VPN tunnel interfaces
          if (Iface = 'lo') or
             (Pos('docker', Iface) = 1) or (Pos('br-', Iface) = 1) or
             (Pos('virbr', Iface) = 1) or (Pos('veth', Iface) = 1) or
             (Pos('tun', Iface) = 1) or (Pos('tap', Iface) = 1) or
             (Pos('wg', Iface) = 1) or (Pos('tailscale', Iface) = 1) or
             (Pos('zt', Iface) = 1) or (Pos('cni', Iface) = 1) or
             (Pos('flannel', Iface) = 1) or (Pos('podman', Iface) = 1) or
             (Pos('utun', Iface) = 1) or (Pos('ppp', Iface) = 1) then
            Continue;
          Addr := Parts[3];
          SlashPos := Pos('/', Addr);
          if SlashPos > 1 then IpOnly := Copy(Addr, 1, SlashPos - 1) else IpOnly := Addr;
          if IsPrivateLanIPv4(IpOnly) then
            AddUniqueIP(IpOnly)
          else
          begin
            SetLength(PublicFallback, Length(PublicFallback) + 1);
            PublicFallback[High(PublicFallback)] := IpOnly;
          end;
        end;
        for J := 0 to High(PublicFallback) do
          AddUniqueIP(PublicFallback[J]);
      except
        // Fall back to UDP socket probes below
      end;
    finally
      Parts.Free;
      SL.Free;
      Mem.Free;
      Proc.Free;
    end;
  end;
{$ENDIF}

begin
  SetLength(AList, 0);
  {$IFDEF UNIX}
  ScanLinuxPhysicalInterfaces;
  {$ENDIF}
  for I := 0 to High(PROBE_HOSTS) do
  begin
    Sock := fpSocket(AF_INET, SOCK_DGRAM, 0);
    if Sock < 0 then Continue;
    try
      FillChar(RemoteAddr, SizeOf(RemoteAddr), 0);
      RemoteAddr.sin_family := AF_INET;
      RemoteAddr.sin_port := htons(53);
      RemoteAddr.sin_addr := StrToNetAddr(PROBE_HOSTS[I]);
      if fpConnect(Sock, PSockAddr(@RemoteAddr), SizeOf(RemoteAddr)) = 0 then
      begin
        FillChar(LocalAddr, SizeOf(LocalAddr), 0);
        AddrLen := SizeOf(LocalAddr);
        if fpGetSockName(Sock, PSockAddr(@LocalAddr), @AddrLen) = 0 then
        begin
          Cand := Trim(NetAddrToStr(LocalAddr.sin_addr));
          AddUniqueIP(Cand);
        end;
      end;
    finally
      CloseSocket(Sock);
    end;
  end;
end;

function DetectLocalLanIP: string;
var
  IPs: TStringArray;
  I: Integer;
begin
  Result := '127.0.0.1';
  CollectLocalIPv4List(IPs);
  for I := 0 to High(IPs) do
    if IsPrivateLanIPv4(IPs[I]) then
      Exit(IPs[I]);
  if Length(IPs) > 0 then
    Result := IPs[0];
end;

procedure WakeListeningSocket(APort: Integer);
var
  Sock: LongInt;
  Addr: TInetSockAddr;
begin
  if (APort < 1024) or (APort > 65535) then Exit;
  Sock := fpSocket(AF_INET, SOCK_STREAM, 0);
  if Sock < 0 then Exit;
  try
    FillChar(Addr, SizeOf(Addr), 0);
    Addr.sin_family := AF_INET;
    Addr.sin_port := htons(Word(APort));
    Addr.sin_addr := StrToNetAddr('127.0.0.1');
    fpConnect(Sock, PSockAddr(@Addr), SizeOf(Addr));
  finally
    CloseSocket(Sock);
  end;
end;

// ============================================================================
// Pure-Pascal ISO/IEC 18004 QR Code Generator (Versions 1..4, EC Level L, Byte Mode)
// ============================================================================

function QrGfMul(A, B: Byte): Byte;
var
  Res, AA, BB: Byte;
  I: Integer;
begin
  Res := 0;
  AA := A;
  BB := B;
  for I := 0 to 7 do
  begin
    if (BB and 1) <> 0 then
      Res := Res xor AA;
    if (AA and $80) <> 0 then
      AA := Byte((AA shl 1) xor $1D)
    else
      AA := Byte(AA shl 1);
    BB := BB shr 1;
  end;
  Result := Res;
end;

procedure QrComputeReedSolomon(const Data: array of Byte; EcCount: Integer;
  out EcBytes: array of Byte);
var
  Gen: array of Byte;
  I, J: Integer;
  Root, Factor: Byte;
begin
  SetLength(Gen, EcCount + 1);
  FillChar(Gen[0], Length(Gen), 0);
  Gen[0] := 1;
  Root := 1;
  for I := 0 to EcCount - 1 do
  begin
    for J := I + 1 downto 1 do
      Gen[J] := Gen[J] xor QrGfMul(Gen[J - 1], Root);
    Root := QrGfMul(Root, 2);
  end;

  FillChar(EcBytes[0], EcCount, 0);
  for I := 0 to High(Data) do
  begin
    Factor := Data[I] xor EcBytes[0];
    for J := 0 to EcCount - 2 do
      EcBytes[J] := EcBytes[J + 1] xor QrGfMul(Gen[J + 1], Factor);
    EcBytes[EcCount - 1] := QrGfMul(Gen[EcCount], Factor);
  end;
end;

function QrMaskBit(MaskIdx, Row, Col: Integer): Boolean;
begin
  case MaskIdx of
    0: Result := ((Row + Col) mod 2) = 0;
    1: Result := (Row mod 2) = 0;
    2: Result := (Col mod 3) = 0;
    3: Result := ((Row + Col) mod 3) = 0;
    4: Result := (((Row div 2) + (Col div 3)) mod 2) = 0;
    5: Result := (((Row * Col) mod 2) + ((Row * Col) mod 3)) = 0;
    6: Result := ((((Row * Col) mod 2) + ((Row * Col) mod 3)) mod 2) = 0;
    else Result := ((((Row + Col) mod 2) + ((Row * Col) mod 3)) mod 2) = 0;
  end;
end;

function BuildQRCodeMatrix(const AText: string; out Matrix: TQRMatrix): Boolean;
const
  // Versions 1..4 EC Level L (single block each)
  VER_SIZE: array[1..4] of Integer = (21, 25, 29, 33);
  VER_DATA_CW: array[1..4] of Integer = (19, 34, 55, 80);
  VER_EC_CW: array[1..4] of Integer = (7, 10, 15, 20);
  VER_ALIGN: array[1..4] of Integer = (0, 18, 22, 26);
var
  Ver, Sz, DataCw, EcCw, AlignPos, PayloadLen: Integer;
  Bits: array of Byte;
  BitCount, TotalDataBits, I, J, R, C, BitIdx, Col, StepDir, BestMask, BestPen, MaskIdx, Pen: Integer;
  DataBytes, EcBytes, AllBytes: array of Byte;
  BaseMod, IsFunc, CandMod: TQRBoolGrid;
  FmtBits: Word;

  procedure PushBits(Val, Count: Integer);
  var
    K: Integer;
  begin
    for K := Count - 1 downto 0 do
    begin
      if BitCount >= Length(Bits) then
        SetLength(Bits, Length(Bits) + 64);
      Bits[BitCount] := Byte((Val shr K) and 1);
      Inc(BitCount);
    end;
  end;

  procedure PlaceFinder(TopR, LeftC: Integer);
  var
    DR, DC, RR, CC: Integer;
    Dark: Boolean;
  begin
    for DR := -1 to 7 do
      for DC := -1 to 7 do
      begin
        RR := TopR + DR;
        CC := LeftC + DC;
        if (RR < 0) or (RR >= Sz) or (CC < 0) or (CC >= Sz) then Continue;
        IsFunc[RR, CC] := True;
        if (DR = -1) or (DR = 7) or (DC = -1) or (DC = 7) then
          Dark := False
        else if (DR = 0) or (DR = 6) or (DC = 0) or (DC = 6) then
          Dark := True
        else if (DR >= 2) and (DR <= 4) and (DC >= 2) and (DC <= 4) then
          Dark := True
        else
          Dark := False;
        BaseMod[RR, CC] := Dark;
      end;
  end;

  procedure PlaceAlignment(CenterR, CenterC: Integer);
  var
    DR, DC: Integer;
  begin
    for DR := -2 to 2 do
      for DC := -2 to 2 do
      begin
        IsFunc[CenterR + DR, CenterC + DC] := True;
        BaseMod[CenterR + DR, CenterC + DC] :=
          (Abs(DR) = 2) or (Abs(DC) = 2) or ((DR = 0) and (DC = 0));
      end;
  end;

  procedure WriteFormatBits(var Grid: TQRBoolGrid; Fmt: Word);
  var
    BitPos: Integer;
    V: Boolean;
  begin
    for BitPos := 0 to 14 do
    begin
      V := ((Fmt shr (14 - BitPos)) and 1) <> 0;
      // Top-left copy
      if BitPos <= 5 then
        Grid[8, BitPos] := V
      else if BitPos = 6 then
        Grid[8, 7] := V
      else if BitPos = 7 then
        Grid[8, 8] := V
      else if BitPos = 8 then
        Grid[7, 8] := V
      else
        Grid[14 - BitPos, 8] := V;

      // Split bottom-left & top-right copy
      if BitPos <= 6 then
        Grid[Sz - 1 - BitPos, 8] := V
      else
        Grid[8, Sz - 15 + BitPos] := V;
    end;
  end;

  function EvalPenalty(const Grid: TQRBoolGrid): Integer;
  var
    RR, CC, RunLen, DarkCnt, RatioDiff: Integer;
    Prev: Boolean;
  begin
    Result := 0;
    // Rule 1: horizontal runs >= 5
    for RR := 0 to Sz - 1 do
    begin
      Prev := Grid[RR, 0];
      RunLen := 1;
      for CC := 1 to Sz - 1 do
      begin
        if Grid[RR, CC] = Prev then
          Inc(RunLen)
        else
        begin
          if RunLen >= 5 then Inc(Result, 3 + (RunLen - 5));
          Prev := Grid[RR, CC];
          RunLen := 1;
        end;
      end;
      if RunLen >= 5 then Inc(Result, 3 + (RunLen - 5));
    end;
    // Rule 1: vertical runs >= 5
    for CC := 0 to Sz - 1 do
    begin
      Prev := Grid[0, CC];
      RunLen := 1;
      for RR := 1 to Sz - 1 do
      begin
        if Grid[RR, CC] = Prev then
          Inc(RunLen)
        else
        begin
          if RunLen >= 5 then Inc(Result, 3 + (RunLen - 5));
          Prev := Grid[RR, CC];
          RunLen := 1;
        end;
      end;
      if RunLen >= 5 then Inc(Result, 3 + (RunLen - 5));
    end;
    // Rule 2: 2x2 uniform blocks
    for RR := 0 to Sz - 2 do
      for CC := 0 to Sz - 2 do
        if (Grid[RR, CC] = Grid[RR, CC + 1]) and
           (Grid[RR, CC] = Grid[RR + 1, CC]) and
           (Grid[RR, CC] = Grid[RR + 1, CC + 1]) then
          Inc(Result, 3);
    // Rule 4: dark/light balance
    DarkCnt := 0;
    for RR := 0 to Sz - 1 do
      for CC := 0 to Sz - 1 do
        if Grid[RR, CC] then Inc(DarkCnt);
    RatioDiff := Abs((DarkCnt * 20 div (Sz * Sz)) - 10);
    Inc(Result, RatioDiff * 10);
  end;

begin
  Result := False;
  Matrix.Size := 0;
  SetLength(Matrix.Modules, 0, 0);

  PayloadLen := Length(AText);
  if (PayloadLen <= 0) or (PayloadLen > 78) then Exit;

  if PayloadLen <= 17 then Ver := 1
  else if PayloadLen <= 32 then Ver := 2
  else if PayloadLen <= 53 then Ver := 3
  else Ver := 4;

  Sz := VER_SIZE[Ver];
  DataCw := VER_DATA_CW[Ver];
  EcCw := VER_EC_CW[Ver];
  AlignPos := VER_ALIGN[Ver];

  // 1. Encode Byte Mode bitstream
  BitCount := 0;
  SetLength(Bits, DataCw * 8 + 16);
  PushBits($4, 4); // Mode: Byte (0100)
  PushBits(PayloadLen, 8);
  for I := 1 to PayloadLen do
    PushBits(Ord(AText[I]), 8);

  TotalDataBits := DataCw * 8;
  // Terminator (up to 4 zero bits)
  I := Min(4, TotalDataBits - BitCount);
  if I > 0 then PushBits(0, I);
  // Pad to byte boundary
  while (BitCount mod 8) <> 0 do
    PushBits(0, 1);

  SetLength(DataBytes, DataCw);
  for I := 0 to (BitCount div 8) - 1 do
  begin
    DataBytes[I] := 0;
    for J := 0 to 7 do
      DataBytes[I] := Byte((DataBytes[I] shl 1) or Bits[I * 8 + J]);
  end;
  // Pad codewords alternating $EC, $11
  I := BitCount div 8;
  J := 0;
  while I < DataCw do
  begin
    if (J mod 2) = 0 then DataBytes[I] := $EC
    else DataBytes[I] := $11;
    Inc(I);
    Inc(J);
  end;

  // 2. Reed-Solomon ECC
  SetLength(EcBytes, EcCw);
  QrComputeReedSolomon(DataBytes, EcCw, EcBytes);

  SetLength(AllBytes, DataCw + EcCw);
  for I := 0 to DataCw - 1 do AllBytes[I] := DataBytes[I];
  for I := 0 to EcCw - 1 do AllBytes[DataCw + I] := EcBytes[I];

  // 3. Function patterns
  SetLength(BaseMod, Sz, Sz);
  SetLength(IsFunc, Sz, Sz);
  for R := 0 to Sz - 1 do
    for C := 0 to Sz - 1 do
    begin
      BaseMod[R, C] := False;
      IsFunc[R, C] := False;
    end;

  PlaceFinder(0, 0);
  PlaceFinder(0, Sz - 7);
  PlaceFinder(Sz - 7, 0);

  if AlignPos > 0 then
    PlaceAlignment(AlignPos, AlignPos);

  // Timing patterns
  for I := 8 to Sz - 9 do
  begin
    IsFunc[6, I] := True;
    BaseMod[6, I] := (I mod 2) = 0;
    IsFunc[I, 6] := True;
    BaseMod[I, 6] := (I mod 2) = 0;
  end;

  // Dark module
  IsFunc[4 * Ver + 9, 8] := True;
  BaseMod[4 * Ver + 9, 8] := True;

  // Reserve format info strips
  for I := 0 to 8 do
  begin
    IsFunc[8, I] := True;
    IsFunc[I, 8] := True;
  end;
  for I := Sz - 8 to Sz - 1 do
  begin
    IsFunc[8, I] := True;
    IsFunc[I, 8] := True;
  end;

  // 4. Zigzag data placement
  BitIdx := 0;
  Col := Sz - 1;
  StepDir := -1; // start going upward
  while Col > 0 do
  begin
    if Col = 6 then Dec(Col);
    if StepDir < 0 then R := Sz - 1 else R := 0;
    while (R >= 0) and (R < Sz) do
    begin
      for J := 0 to 1 do
      begin
        C := Col - J;
        if not IsFunc[R, C] then
        begin
          if BitIdx < Length(AllBytes) * 8 then
            BaseMod[R, C] := ((AllBytes[BitIdx div 8] shr (7 - (BitIdx mod 8))) and 1) <> 0
          else
            BaseMod[R, C] := False;
          Inc(BitIdx);
        end;
      end;
      Inc(R, StepDir);
    end;
    StepDir := -StepDir;
    Dec(Col, 2);
  end;

  // 5. Evaluate masks 0..7 and select lowest penalty
  SetLength(CandMod, Sz, Sz);
  SetLength(Matrix.Modules, Sz, Sz);
  Matrix.Size := Sz;
  BestMask := 0;
  BestPen := MaxInt;

  for MaskIdx := 0 to 7 do
  begin
    for R := 0 to Sz - 1 do
      for C := 0 to Sz - 1 do
      begin
        if IsFunc[R, C] then
          CandMod[R, C] := BaseMod[R, C]
        else
          CandMod[R, C] := BaseMod[R, C] xor QrMaskBit(MaskIdx, R, C);
      end;
    FmtBits := QR_FORMAT_L[MaskIdx];
    WriteFormatBits(CandMod, FmtBits);
    Pen := EvalPenalty(CandMod);
    if Pen < BestPen then
    begin
      BestPen := Pen;
      BestMask := MaskIdx;
      for R := 0 to Sz - 1 do
        for C := 0 to Sz - 1 do
          Matrix.Modules[R, C] := CandMod[R, C];
    end;
  end;

  Result := (BestMask >= 0) and (Matrix.Size = Sz);
end;

procedure DrawQRCodeOnCanvas(ACanvas: TCanvas; const TargetRect: TRect; const Matrix: TQRMatrix);
var
  AvailW, AvailH, TotalModules, CellPx, DrawSize, OffX, OffY, R, C, X1, Y1: Integer;
begin
  if (ACanvas = nil) or (Matrix.Size <= 0) then Exit;
  AvailW := TargetRect.Right - TargetRect.Left;
  AvailH := TargetRect.Bottom - TargetRect.Top;
  if (AvailW <= 20) or (AvailH <= 20) then Exit;

  // Pure white background with >= 4-module quiet zone on all sides
  ACanvas.Brush.Style := bsSolid;
  ACanvas.Brush.Color := clWhite;
  ACanvas.Pen.Style := psClear;
  ACanvas.FillRect(TargetRect);

  TotalModules := Matrix.Size + 8; // 4 quiet modules on each side
  CellPx := Min(AvailW, AvailH) div TotalModules;
  if CellPx < 2 then CellPx := 2;
  DrawSize := Matrix.Size * CellPx;
  OffX := TargetRect.Left + (AvailW - DrawSize) div 2;
  OffY := TargetRect.Top + (AvailH - DrawSize) div 2;

  ACanvas.Brush.Color := clBlack;
  for R := 0 to Matrix.Size - 1 do
    for C := 0 to Matrix.Size - 1 do
      if Matrix.Modules[R, C] then
      begin
        X1 := OffX + C * CellPx;
        Y1 := OffY + R * CellPx;
        ACanvas.FillRect(Rect(X1, Y1, X1 + CellPx, Y1 + CellPx));
      end;
end;

// ============================================================================
// Bounded HTTP Request/Response/Connection & Server (prevents pre-auth OOM,
// FPC ReadRequestContent buffer overflow, header flooding & thread exhaustion)
// ============================================================================

type
  TCompanionHTTPRequest = class(TFPHTTPConnectionRequest)
  public
    procedure LoadRawContent(var AContent: string);
    procedure FinalizeVars;
  end;

  TCompanionHTTPResponse = class(TFPHTTPConnectionResponse)
  private
    FConnSocket: TSocketStream;
  protected
    procedure DoSendHeaders(Headers: TStrings); override;
    procedure DoSendContent; override;
  public
    constructor CreateForSocket(ARequest: TFPHTTPConnectionRequest; ASocket: TSocketStream);
  end;

  TCompanionHttpServer = class;

  TCompanionHTTPConnection = class(TFPHTTPConnection)
  private
    procedure SendQuickError(AStatus: Integer; const AJsonBody: string);
  public
    procedure HandleRequest; override;
  end;

  TCompanionHttpServer = class(TFPHttpServer)
  private
    FOwnerThread: TCompanionHttpThread;
    procedure HandleAllowConnect(Sender: TObject; ASocket: LongInt; var Allow: Boolean);
  protected
    function CreateConnection(Data: TSocketStream): TFPHTTPConnection; override;
  public
    constructor CreateForThread(AThread: TCompanionHttpThread);
    procedure DispatchBoundedRequest(var ARequest: TFPHTTPConnectionRequest;
      var AResponse: TFPHTTPConnectionResponse);
  end;

procedure TCompanionHTTPRequest.LoadRawContent(var AContent: string);
begin
  InitContent(AContent);
end;

procedure TCompanionHTTPRequest.FinalizeVars;
begin
  InitRequestVars;
end;

constructor TCompanionHTTPResponse.CreateForSocket(ARequest: TFPHTTPConnectionRequest;
  ASocket: TSocketStream);
begin
  inherited Create(ARequest);
  FConnSocket := ASocket;
end;

procedure TCompanionHTTPResponse.DoSendHeaders(Headers: TStrings);
var
  S: string;
  I: Integer;
begin
  if not Assigned(FConnSocket) then Exit;
  S := Format('HTTP/1.1 %3d %s'#13#10, [Code, GetStatusCode(Code)]);
  for I := 0 to Headers.Count - 1 do
    S := S + Headers[I] + #13#10;
  FConnSocket.WriteBuffer(S[1], Length(S));
end;

procedure TCompanionHTTPResponse.DoSendContent;
begin
  if not Assigned(FConnSocket) then Exit;
  if Assigned(ContentStream) then
    FConnSocket.CopyFrom(ContentStream, 0)
  else
    Contents.SaveToStream(FConnSocket);
end;

procedure TCompanionHTTPConnection.SendQuickError(AStatus: Integer; const AJsonBody: string);
var
  Raw: string;
begin
  if not Assigned(Socket) then Exit;
  Raw := Format('HTTP/1.1 %3d %s'#13#10, [AStatus, GetStatusCode(AStatus)]) +
         'Content-Type: application/json; charset=utf-8'#13#10 +
         'Content-Length: ' + IntToStr(Length(AJsonBody)) + #13#10 +
         'Connection: close'#13#10 +
         'Cache-Control: no-store'#13#10 +
         #13#10 +
         AJsonBody;
  try
    Socket.WriteBuffer(Raw[1], Length(Raw));
  except
    // Ignore client disconnect while reporting error
  end;
end;

procedure TCompanionHTTPConnection.HandleRequest;
var
  Buf, StartLine, Line, PathOnly, HdrName, HdrVal, BodyStr: string;
  HeaderCount, TotalHeaderBytes, MaxAllowed, CL, Take, Rem, Got, P, QPos: Integer;
  Req: TCompanionHTTPRequest;
  Resp: TCompanionHTTPResponse;
  ReqBase: TFPHTTPConnectionRequest;
  RespBase: TFPHTTPConnectionResponse;
  LineTooLong: Boolean;

  function ReadBoundedLine(out OutLine: string; out Exceeded: Boolean): Boolean;
  var
    Chunk: array[0..4095] of AnsiChar;
    R, CrLfPos, LfPos: Integer;
    Part: string;
  begin
    OutLine := '';
    Exceeded := False;
    Result := False;
    while True do
    begin
      CrLfPos := Pos(#13#10, Buf);
      if CrLfPos > 0 then
      begin
        if CrLfPos - 1 > COMPANION_MAX_HEADER_LINE then
        begin
          Exceeded := True;
          Exit(False);
        end;
        OutLine := Copy(Buf, 1, CrLfPos - 1);
        Delete(Buf, 1, CrLfPos + 1);
        Exit(True);
      end;
      LfPos := Pos(#10, Buf);
      if LfPos > 0 then
      begin
        if LfPos - 1 > COMPANION_MAX_HEADER_LINE then
        begin
          Exceeded := True;
          Exit(False);
        end;
        OutLine := Copy(Buf, 1, LfPos - 1);
        if (Length(OutLine) > 0) and (OutLine[Length(OutLine)] = #13) then
          SetLength(OutLine, Length(OutLine) - 1);
        Delete(Buf, 1, LfPos);
        Exit(True);
      end;
      if Length(Buf) > COMPANION_MAX_HEADER_LINE then
      begin
        Exceeded := True;
        Exit(False);
      end;
      R := Socket.Read(Chunk[0], SizeOf(Chunk));
      if R <= 0 then
      begin
        if Buf <> '' then
        begin
          OutLine := Buf;
          Buf := '';
          Exit(True);
        end;
        Exit(False);
      end;
      SetString(Part, PAnsiChar(@Chunk[0]), R);
      Buf := Buf + Part;
    end;
  end;

  function ParseStartLineIntoReq(AReq: TCompanionHTTPRequest; const ALine: string): Boolean;
  var
    S, Tok, U, Pth: string;
    Sp, Qp: Integer;
  begin
    Result := False;
    S := Trim(ALine);
    if S = '' then Exit;
    Sp := Pos(' ', S);
    if Sp <= 1 then Exit;
    AReq.Method := Copy(S, 1, Sp - 1);
    Delete(S, 1, Sp);
    S := TrimLeft(S);
    Sp := Pos(' ', S);
    if Sp > 1 then
    begin
      U := Copy(S, 1, Sp - 1);
      Delete(S, 1, Sp);
      Tok := Trim(S);
    end
    else
    begin
      U := S;
      Tok := '';
    end;
    if U = '' then Exit;
    AReq.URL := U;
    Pth := U;
    Qp := Pos('?', Pth);
    if Qp > 0 then
      Pth := Copy(Pth, 1, Qp - 1);
    if (Length(Pth) > 1) and (Pth[1] <> '/') then
      Pth := '/' + Pth
    else if Pth = '/' then
      Pth := '';
    AReq.PathInfo := Pth;
    if Tok <> '' then
    begin
      if Pos('HTTP/', Tok) <> 1 then Exit;
      Delete(Tok, 1, 5);
      AReq.ProtocolVersion := Trim(Tok);
    end;
    Result := True;
  end;

begin
  try
    SetupSocket;
    Buf := '';
    if not ReadBoundedLine(StartLine, LineTooLong) then
    begin
      if LineTooLong then
        SendQuickError(414, '{"ok":false,"error":"URI too long"}');
      Exit;
    end;
    if Trim(StartLine) = '' then Exit;

    Req := TCompanionHTTPRequest.Create;
    try
      if not ParseStartLineIntoReq(Req, StartLine) then
      begin
        SendQuickError(400, '{"ok":false,"error":"Malformed request line"}');
        Exit;
      end;

      HeaderCount := 0;
      TotalHeaderBytes := Length(StartLine);
      while True do
      begin
        if not ReadBoundedLine(Line, LineTooLong) then
        begin
          if LineTooLong then
            SendQuickError(431, '{"ok":false,"error":"Header too large"}');
          Exit;
        end;
        if Line = '' then Break;
        Inc(HeaderCount);
        Inc(TotalHeaderBytes, Length(Line) + 2);
        if (HeaderCount > COMPANION_MAX_HEADER_COUNT) or (TotalHeaderBytes > COMPANION_MAX_HEADER_BYTES) then
        begin
          SendQuickError(431, '{"ok":false,"error":"Request headers too large"}');
          Exit;
        end;
        P := Pos(':', Line);
        if P > 1 then
        begin
          HdrName := Trim(Copy(Line, 1, P - 1));
          HdrVal := Trim(Copy(Line, P + 1, Length(Line)));
          if HdrName <> '' then
          begin
            Req.SetFieldByName(HdrName, HdrVal);
            // Also keep custom headers accessible across FPC 3.2.2/3.2.4
            if SameText(HdrName, 'Origin') or
               SameText(HdrName, 'Authorization') or
               SameText(HdrName, 'Cookie') or
               SameText(HdrName, 'Host') or
               SameText(HdrName, 'Sec-Fetch-Site') or
               (Pos('x-', LowerCase(HdrName)) = 1) then
              Req.SetCustomHeader(HdrName, HdrVal);
          end;
        end;
      end;

      if Socket.RemoteAddress.sa_family = AF_INET then
        Req.RemoteAddress := NetAddrToStr(Socket.RemoteAddress.sin_addr)
      else
        Req.RemoteAddress := '';
      if Assigned(Server) and (Server is TCompanionHttpServer) then
        Req.ServerPort := TCompanionHttpServer(Server).Port;

      // Enforce strict Content-Length cap BEFORE allocating any body memory
      PathOnly := Trim(Req.URI);
      QPos := Pos('?', PathOnly);
      if QPos > 0 then
        PathOnly := Copy(PathOnly, 1, QPos - 1);
      if PathOnly = '/api/upload' then
        MaxAllowed := COMPANION_MAX_UPLOAD_B64_BYTES + 4096
      else
        MaxAllowed := COMPANION_MAX_JSON_BYTES;

      CL := Req.ContentLength;
      if (CL < 0) or (CL > MaxAllowed) then
      begin
        SendQuickError(413, '{"ok":false,"error":"Payload too large"}');
        Exit;
      end;

      BodyStr := '';
      if CL > 0 then
      begin
        SetLength(BodyStr, CL);
        // Clamp buffered copy to CL to avoid FPC ReadRequestContent heap overflow
        Take := Min(Length(Buf), CL);
        if Take > 0 then
          Move(Buf[1], BodyStr[1], Take);
        Rem := CL - Take;
        P := Take + 1;
        while Rem > 0 do
        begin
          Got := Socket.Read(BodyStr[P], Rem);
          if Got <= 0 then
          begin
            SendQuickError(400, '{"ok":false,"error":"Incomplete request body"}');
            Exit;
          end;
          Inc(P, Got);
          Dec(Rem, Got);
        end;
      end;
      Req.LoadRawContent(BodyStr);
      Req.FinalizeVars;

      Resp := TCompanionHTTPResponse.CreateForSocket(Req, Socket);
      try
        ReqBase := Req;
        RespBase := Resp;
        if Assigned(Server) and (Server is TCompanionHttpServer) then
          TCompanionHttpServer(Server).DispatchBoundedRequest(ReqBase, RespBase);
        if Assigned(Resp) and (not Resp.ContentSent) then
          Resp.SendContent;
      finally
        FreeAndNil(Resp);
      end;
    finally
      FreeAndNil(Req);
    end;
  except
    on E: Exception do
      HandleRequestError(E);
  end;
end;

constructor TCompanionHttpServer.CreateForThread(AThread: TCompanionHttpThread);
begin
  inherited Create(nil);
  FOwnerThread := AThread;
  OnAllowConnect := @HandleAllowConnect;
end;

procedure TCompanionHttpServer.HandleAllowConnect(Sender: TObject; ASocket: LongInt;
  var Allow: Boolean);
begin
  if ASocket < 0 then ;
  if Assigned(FOwnerThread) and FOwnerThread.Terminated then
  begin
    Allow := False;
    Active := False;
    Exit;
  end;
  if Assigned(FOwnerThread) then
    FOwnerThread.SignalReady(True);
  // Cap concurrent active connections to prevent thread-exhaustion DoS
  if ConnectionCount >= COMPANION_MAX_CONCURRENT_CONNS then
    Allow := False;
end;

function TCompanionHttpServer.CreateConnection(Data: TSocketStream): TFPHTTPConnection;
begin
  // Prevent speculative/stalled mobile sockets from hanging worker threads on Linux/Windows
  if Assigned(Data) then
    Data.IOTimeout := 4000;
  Result := TCompanionHTTPConnection.Create(Self, Data);
end;

procedure TCompanionHttpServer.DispatchBoundedRequest(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
begin
  if Active and ((not Assigned(FOwnerThread)) or (not FOwnerThread.Terminated)) then
    HandleRequest(ARequest, AResponse);
end;

// ============================================================================
// TCompanionHttpThread
// ============================================================================

constructor TCompanionHttpThread.Create(AOwner: TWebCompanionServer; APort: Integer);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FOwner := AOwner;
  FPort := APort;
  FStateLock := TCriticalSection.Create;
  FReadyEvent := TEvent.Create(nil, True, False, '');
  FBoundOk := False;
  FStartFailed := False;
  FStartError := '';
end;

destructor TCompanionHttpThread.Destroy;
begin
  FreeAndNil(FReadyEvent);
  FreeAndNil(FStateLock);
  inherited Destroy;
end;

procedure TCompanionHttpThread.SignalReady(ASuccess: Boolean; const AErr: string = '');
begin
  FStateLock.Enter;
  try
    if FBoundOk or FStartFailed then Exit;
    if ASuccess then
      FBoundOk := True
    else
    begin
      FStartFailed := True;
      FStartError := AErr;
    end;
  finally
    FStateLock.Leave;
  end;
  if Assigned(FReadyEvent) then
    FReadyEvent.SetEvent;
end;

function TCompanionHttpThread.WaitReady(ATimeoutMs: Cardinal; out ABoundOk, AFailed: Boolean;
  out AErr: string): Boolean;
begin
  if Assigned(FReadyEvent) then
    FReadyEvent.WaitFor(ATimeoutMs);
  FStateLock.Enter;
  try
    ABoundOk := FBoundOk;
    AFailed := FStartFailed;
    AErr := FStartError;
    Result := FBoundOk or FStartFailed;
  finally
    FStateLock.Leave;
  end;
end;

procedure TCompanionHttpThread.HandleRequest(Sender: TObject;
  var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
begin
  if Assigned(FOwner) then
  begin
    try
      FOwner.DispatchHttpRequest(ARequest, AResponse);
    except
      on E: Exception do
      begin
        LogDiag('ERROR', 'Web Companion request error: ' + E.Message);
        AResponse.Code := 500;
        AResponse.ContentType := 'application/json; charset=utf-8';
        AResponse.Content := '{"ok":false,"error":"Internal error"}';
      end;
    end;
  end;
end;

procedure TCompanionHttpThread.HandleAcceptIdle(Sender: TObject);
begin
  // Reaching OnAcceptIdle proves Bind() + Listen() succeeded
  SignalReady(True);
  if Terminated and (Sender is TCompanionHttpServer) then
    TCompanionHttpServer(Sender).Active := False;
end;

procedure TCompanionHttpThread.RequestShutdown;
begin
  // Never mutate FServer.Active across threads (avoids UAF race with FreeServerSocket).
  // Terminate + WakeListeningSocket makes the worker thread stop FServer cleanly itself.
  Terminate;
  WakeListeningSocket(FPort);
end;

procedure TCompanionHttpThread.Execute;
var
  Srv: TCompanionHttpServer;
begin
  Srv := nil;
  try
    try
      Srv := TCompanionHttpServer.CreateForThread(Self);
      Srv.Port := Word(FPort);
      // Threaded=True prevents mobile browser speculative/parallel TCP sockets from blocking the accept loop.
      // LookupHostNames=False prevents slow reverse-DNS PTR timeouts on Linux LANs.
      Srv.Threaded := True;
      Srv.LookupHostNames := False;
      Srv.AcceptIdleTimeout := 80;
      Srv.QueueSize := 32;
      Srv.OnAcceptIdle := @HandleAcceptIdle;
      Srv.OnRequest := @HandleRequest;
      if not Terminated then
        Srv.Active := True;
    except
      on E: Exception do
      begin
        if not Terminated then
        begin
          SignalReady(False, E.Message);
          LogDiag('ERROR', 'Web Companion HTTP server error on port ' + IntToStr(FPort) + ': ' + E.Message);
        end;
      end;
    end;
  finally
    FreeAndNil(Srv);
    // Ensure main thread WaitReady never stalls if thread exits unexpectedly
    if not FBoundOk then
      SignalReady(False, 'HTTP server stopped before binding');
  end;
end;

// ============================================================================
// Pure-Pascal SHA-256 (FIPS 180-4) for deterministic permanent AuthKey derivation
// ============================================================================

{$PUSH}
{$Q-}
{$R-}
function ComputeSha256Hex(const AInput: string): string;
const
  K: array[0..63] of LongWord = (
    $428a2f98, $71374491, $b5c0fbcf, $e9b5dba5, $3956c25b, $59f111f1, $923f82a4, $ab1c5ed5,
    $d807aa98, $12835b01, $243185be, $550c7dc3, $72be5d74, $80deb1fe, $9bdc06a7, $c19bf174,
    $e49b69c1, $efbe4786, $0fc19dc6, $240ca1cc, $2de92c6f, $4a7484aa, $5cb0a9dc, $76f988da,
    $983e5152, $a831c66d, $b00327c8, $bf597fc7, $c6e00bf3, $d5a79147, $06ca6351, $14292967,
    $27b70a85, $2e1b2138, $4d2c6dfc, $53380d13, $650a7354, $766a0abb, $81c2c92e, $92722c85,
    $a2bfe8a1, $a81a664b, $c24b8b70, $c76c51a3, $d192e819, $d6990624, $f40e3585, $106aa070,
    $19a4c116, $1e376c08, $2748774c, $34b0bcb5, $391c0cb3, $4ed8aa4a, $5b9cca4f, $682e6ff3,
    $748f82ee, $78a5636f, $84c87814, $8cc70208, $90befffa, $a4506ceb, $bef9a3f7, $c67178f2
  );
var
  MsgLen, TotalLen, BlockOff, I: Integer;
  BitLen: QWord;
  Buf: array of Byte;
  H: array[0..7] of LongWord;
  W: array[0..63] of LongWord;
  A, B, C, D, E, F, G, Hv, S0, S1, Ch, Maj, Temp1, Temp2: LongWord;

  function RotR32(X: LongWord; N: Byte): LongWord; inline;
  begin
    Result := (X shr N) or (X shl (32 - N));
  end;

begin
  MsgLen := Length(AInput);
  BitLen := QWord(MsgLen) * 8;
  TotalLen := MsgLen + 1 + 8;
  if (TotalLen mod 64) <> 0 then
    TotalLen := TotalLen + (64 - (TotalLen mod 64));

  SetLength(Buf, TotalLen);
  FillChar(Buf[0], TotalLen, 0);
  if MsgLen > 0 then
    Move(AInput[1], Buf[0], MsgLen);
  Buf[MsgLen] := $80;
  for I := 0 to 7 do
    Buf[TotalLen - 1 - I] := Byte((BitLen shr (I * 8)) and $FF);

  H[0] := $6a09e667;
  H[1] := $bb67ae85;
  H[2] := $3c6ef372;
  H[3] := $a54ff53a;
  H[4] := $510e527f;
  H[5] := $9b05688c;
  H[6] := $1f83d9ab;
  H[7] := $5be0cd19;

  BlockOff := 0;
  while BlockOff < TotalLen do
  begin
    for I := 0 to 15 do
      W[I] := (LongWord(Buf[BlockOff + I * 4]) shl 24) or
              (LongWord(Buf[BlockOff + I * 4 + 1]) shl 16) or
              (LongWord(Buf[BlockOff + I * 4 + 2]) shl 8) or
              LongWord(Buf[BlockOff + I * 4 + 3]);
    for I := 16 to 63 do
    begin
      S0 := RotR32(W[I - 15], 7) xor RotR32(W[I - 15], 18) xor (W[I - 15] shr 3);
      S1 := RotR32(W[I - 2], 17) xor RotR32(W[I - 2], 19) xor (W[I - 2] shr 10);
      W[I] := W[I - 16] + S0 + W[I - 7] + S1;
    end;

    A := H[0]; B := H[1]; C := H[2]; D := H[3];
    E := H[4]; F := H[5]; G := H[6]; Hv := H[7];

    for I := 0 to 63 do
    begin
      S1 := RotR32(E, 6) xor RotR32(E, 11) xor RotR32(E, 25);
      Ch := (E and F) xor ((not E) and G);
      Temp1 := Hv + S1 + Ch + K[I] + W[I];
      S0 := RotR32(A, 2) xor RotR32(A, 13) xor RotR32(A, 22);
      Maj := (A and B) xor (A and C) xor (B and C);
      Temp2 := S0 + Maj;

      Hv := G;
      G := F;
      F := E;
      E := D + Temp1;
      D := C;
      C := B;
      B := A;
      A := Temp1 + Temp2;
    end;

    H[0] := H[0] + A;
    H[1] := H[1] + B;
    H[2] := H[2] + C;
    H[3] := H[3] + D;
    H[4] := H[4] + E;
    H[5] := H[5] + F;
    H[6] := H[6] + G;
    H[7] := H[7] + Hv;
    Inc(BlockOff, 64);
  end;

  Result := '';
  for I := 0 to 7 do
    Result := Result + LowerCase(IntToHex(H[I], 8));
end;
{$POP}

function ComputePasswordKey(const APass: string): string;
begin
  Result := ComputeSha256Hex('TeleBento-Companion-v3:' + APass);
end;

// ============================================================================
// TWebCompanionServer
// ============================================================================

constructor TWebCompanionServer.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FThread := nil;
  FRunning := False;
  FPort := 8765;
  FLanIP := '127.0.0.1';
  SetLength(FLocalIPs, 0);
  FLastLanRefreshTick := 0;
  FPassword := '';
  SetLength(FSessionHashes, 0);
  FLastError := '';
  FStateCoreJson := '{"ok":true,"tabs":[],"activeTabIndex":0,"activeApp":""';
  FCachedVol := 50;
  FCachedMuted := False;
  FLastAudioQueryTick := 0;
  FLastClientTick := 0;
  FEmbeddedHtmlCache := '';
  SetLength(FQueue, 0);
  SetLength(FFailBuckets, 0);
end;

destructor TWebCompanionServer.Destroy;
begin
  StopServer;
  FLock.Free;
  inherited Destroy;
end;

function TWebCompanionServer.GetIsRunning: Boolean;
begin
  FLock.Enter;
  try
    Result := FRunning and Assigned(FThread) and (not FThread.Finished);
    if FRunning and (not Result) then
      FRunning := False;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.GetPassword: string;
begin
  FLock.Enter;
  try
    Result := FPassword;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.GetLanIP: string;
begin
  FLock.Enter;
  try
    Result := FLanIP;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.GetSessionsFilePath: string;
begin
  Result := IncludeTrailingPathDelimiter(GetUserDataDir) + 'companion_sessions.dat';
end;

procedure TWebCompanionServer.LoadPersistedSessionsLocked;
var
  Path, ExpectedHdr, Line: string;
  SL: TStringList;
  I: Integer;
begin
  SetLength(FSessionHashes, 0);
  if FPassword = '' then Exit;
  Path := GetSessionsFilePath;
  if not FileExists(Path) then Exit;
  ExpectedHdr := 'pw:' + ComputePasswordKey(FPassword);
  SL := TStringList.Create;
  try
    try
      SL.LoadFromFile(Path);
      if (SL.Count = 0) or (not ConstantTimeEquals(Trim(SL[0]), ExpectedHdr)) then
        Exit;
      for I := 1 to SL.Count - 1 do
      begin
        Line := LowerCase(Trim(SL[I]));
        if (Length(Line) = 64) and (Length(FSessionHashes) < COMPANION_MAX_SESSIONS) then
        begin
          SetLength(FSessionHashes, Length(FSessionHashes) + 1);
          FSessionHashes[High(FSessionHashes)] := Line;
        end;
      end;
    except
      SetLength(FSessionHashes, 0);
    end;
  finally
    SL.Free;
  end;
end;

procedure TWebCompanionServer.SavePersistedSessionsLocked;
var
  Path, TmpPath: string;
  SL: TStringList;
  I: Integer;
begin
  if FPassword = '' then Exit;
  Path := GetSessionsFilePath;
  TmpPath := Path + '.tmp';
  SL := TStringList.Create;
  try
    try
      ForceDirectories(ExcludeTrailingPathDelimiter(ExtractFileDir(Path)));
      SL.Add('pw:' + ComputePasswordKey(FPassword));
      for I := 0 to High(FSessionHashes) do
        if Length(FSessionHashes[I]) = 64 then
          SL.Add(FSessionHashes[I]);
      SL.SaveToFile(TmpPath);
      {$IFDEF UNIX}
      fpChmod(TmpPath, &600);
      {$ENDIF}
      if FileExists(Path) then SysUtils.DeleteFile(Path);
      if RenameFile(TmpPath, Path) then
      begin
        {$IFDEF UNIX}
        fpChmod(Path, &600);
        {$ENDIF}
      end;
    except
      if FileExists(TmpPath) then SysUtils.DeleteFile(TmpPath);
    end;
  finally
    SL.Free;
  end;
end;

function TWebCompanionServer.IssueSessionToken: string;
var
  TokHash: string;
  I: Integer;
begin
  Result := GenerateRandomHex(32);
  TokHash := ComputeSha256Hex(Result);
  FLock.Enter;
  try
    if Length(FSessionHashes) >= COMPANION_MAX_SESSIONS then
    begin
      for I := 0 to High(FSessionHashes) - 1 do
        FSessionHashes[I] := FSessionHashes[I + 1];
      FSessionHashes[High(FSessionHashes)] := TokHash;
    end
    else
    begin
      SetLength(FSessionHashes, Length(FSessionHashes) + 1);
      FSessionHashes[High(FSessionHashes)] := TokHash;
    end;
    SavePersistedSessionsLocked;
  finally
    FLock.Leave;
  end;
end;

procedure TWebCompanionServer.RevokeSessionToken(const AToken: string);
var
  TokHash: string;
  I, J: Integer;
  Found: Boolean;
begin
  if Trim(AToken) = '' then Exit;
  TokHash := ComputeSha256Hex(Trim(AToken));
  FLock.Enter;
  try
    Found := False;
    for I := High(FSessionHashes) downto 0 do
    begin
      if ConstantTimeEquals(FSessionHashes[I], TokHash) then
      begin
        for J := I to High(FSessionHashes) - 1 do
          FSessionHashes[J] := FSessionHashes[J + 1];
        SetLength(FSessionHashes, Length(FSessionHashes) - 1);
        Found := True;
      end;
    end;
    if Found then
      SavePersistedSessionsLocked;
  finally
    FLock.Leave;
  end;
end;

procedure TWebCompanionServer.TouchClientActivity;
begin
  FLock.Enter;
  try
    FLastClientTick := GetTickCount64;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.HasRecentClient(AWindowMs: QWord = 12000): Boolean;
var
  LastTick, NowTick: QWord;
begin
  NowTick := GetTickCount64;
  FLock.Enter;
  try
    LastTick := FLastClientTick;
  finally
    FLock.Leave;
  end;
  Result := (LastTick <> 0) and (NowTick >= LastTick) and ((NowTick - LastTick) <= AWindowMs);
end;

procedure TWebCompanionServer.UpdateCachedAudio(AVolPct: Integer; AMuted: Boolean;
  AInvalidate: Boolean = False);
begin
  FLock.Enter;
  try
    if AInvalidate then
      FLastAudioQueryTick := 0
    else
    begin
      FCachedVol := EnsureRange(AVolPct, 0, 100);
      FCachedMuted := AMuted;
      FLastAudioQueryTick := GetTickCount64;
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TWebCompanionServer.RefreshLanIP;
var
  IPs: TStringArray;
  BestIP: string;
  I: Integer;
begin
  CollectLocalIPv4List(IPs);
  BestIP := '127.0.0.1';
  for I := 0 to High(IPs) do
    if IsPrivateLanIPv4(IPs[I]) then
    begin
      BestIP := IPs[I];
      Break;
    end;
  if (BestIP = '127.0.0.1') and (Length(IPs) > 0) then
    BestIP := IPs[0];

  FLock.Enter;
  try
    FLanIP := BestIP;
    SetLength(FLocalIPs, Length(IPs));
    for I := 0 to High(IPs) do
      FLocalIPs[I] := IPs[I];
    FLastLanRefreshTick := GetTickCount64;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.GenerateRandomPassword: string;
const
  // 32 unambiguous uppercase letters & digits (no 0/O/1/I confusion on a living-room TV)
  ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
var
  B: array[0..5] of Byte;
  I: Integer;
begin
  FillSecureRandomBytes(@B[0], 6);
  Result := '';
  for I := 0 to 5 do
    Result := Result + ALPHABET[(B[I] and 31) + 1];
end;

function TWebCompanionServer.GenerateRandomHex(ByteCount: Integer): string;
var
  Buf: array of Byte;
  I: Integer;
begin
  Result := '';
  if ByteCount <= 0 then Exit;
  SetLength(Buf, ByteCount);
  FillSecureRandomBytes(@Buf[0], ByteCount);
  for I := 0 to ByteCount - 1 do
    Result := Result + LowerCase(IntToHex(Buf[I], 2));
end;

function TWebCompanionServer.ConstantTimeEquals(const A, B: string): Boolean;
var
  MaxLen, I: Integer;
  Diff: Byte;
  CA, CB: Byte;
begin
  Diff := 0;
  if Length(A) <> Length(B) then
    Diff := 1;
  MaxLen := Max(Length(A), Length(B));
  for I := 1 to MaxLen do
  begin
    if I <= Length(A) then CA := Ord(A[I]) else CA := 0;
    if I <= Length(B) then CB := Ord(B[I]) else CB := 0;
    Diff := Diff or (CA xor CB);
  end;
  Result := (Diff = 0) and (Length(A) > 0);
end;

function TWebCompanionServer.ReadRequestHeader(ARequest: TFPHTTPConnectionRequest;
  const AName: string): string;
var
  I, SepPos: Integer;
  Line, KeyStr: string;
begin
  Result := '';
  if (ARequest = nil) or (AName = '') then Exit;
  Result := Trim(ARequest.GetCustomHeader(AName));
  if Result <> '' then Exit;
  if Assigned(ARequest.CustomHeaders) then
  begin
    for I := 0 to ARequest.CustomHeaders.Count - 1 do
    begin
      Line := ARequest.CustomHeaders[I];
      SepPos := Pos(':', Line);
      if SepPos <= 0 then
        SepPos := Pos('=', Line);
      if SepPos > 1 then
      begin
        KeyStr := Trim(Copy(Line, 1, SepPos - 1));
        if SameText(KeyStr, AName) then
          Exit(Trim(Copy(Line, SepPos + 1, Length(Line))));
      end;
    end;
  end;
end;

function TWebCompanionServer.ReadRequestCookie(ARequest: TFPHTTPConnectionRequest;
  const ACookieName: string): string;
var
  Raw, Pair, KeyStr, ValStr: string;
  SemiPos, EqPos: Integer;
begin
  Result := '';
  if (ARequest = nil) or (ACookieName = '') then Exit;
  if Assigned(ARequest.CookieFields) then
  begin
    Result := Trim(ARequest.CookieFields.Values[ACookieName]);
    if Result <> '' then Exit;
  end;
  Raw := Trim(ARequest.Cookie);
  if Raw = '' then
    Raw := ReadRequestHeader(ARequest, 'Cookie');
  while Raw <> '' do
  begin
    SemiPos := Pos(';', Raw);
    if SemiPos > 0 then
    begin
      Pair := Trim(Copy(Raw, 1, SemiPos - 1));
      Delete(Raw, 1, SemiPos);
      Raw := Trim(Raw);
    end
    else
    begin
      Pair := Trim(Raw);
      Raw := '';
    end;
    EqPos := Pos('=', Pair);
    if EqPos > 1 then
    begin
      KeyStr := Trim(Copy(Pair, 1, EqPos - 1));
      ValStr := Trim(Copy(Pair, EqPos + 1, Length(Pair)));
      if SameText(KeyStr, ACookieName) then
        Exit(ValStr);
    end;
  end;
end;

function TWebCompanionServer.ExtractBearerToken(ARequest: TFPHTTPConnectionRequest): string;
var
  AuthHdr: string;
begin
  Result := '';
  if ARequest = nil then Exit;
  AuthHdr := Trim(ARequest.Authorization);
  if AuthHdr = '' then
    AuthHdr := ReadRequestHeader(ARequest, 'Authorization');
  if (Length(AuthHdr) > 7) and SameText(Copy(AuthHdr, 1, 7), 'Bearer ') then
    Result := Trim(Copy(AuthHdr, 8, Length(AuthHdr)));
end;

function TWebCompanionServer.IsHostAndOriginAllowed(ARequest: TFPHTTPConnectionRequest;
  const APath: string): Boolean;
var
  HostHdr, OriginHdr, StripOrigin, SecFetchSite, PortSuffix, CurLanIP: string;
  SlashPos, I, CurPort: Integer;
  HostOk: Boolean;
  LocalIPsCopy: TStringArray;

  function MatchesAllowedHost(const Candidate: string): Boolean;
  var
    K: Integer;
  begin
    Result :=
      (Candidate = '127.0.0.1' + PortSuffix) or
      (Candidate = 'localhost' + PortSuffix) or
      (Candidate = LowerCase(CurLanIP) + PortSuffix);
    if Result then Exit;
    for K := 0 to High(LocalIPsCopy) do
      if Candidate = LowerCase(LocalIPsCopy[K]) + PortSuffix then
        Exit(True);
  end;

begin
  Result := False;
  if ARequest = nil then Exit;

  // Reject cross-site fetch metadata on API endpoints
  if Pos('/api/', APath) = 1 then
  begin
    SecFetchSite := LowerCase(Trim(ReadRequestHeader(ARequest, 'Sec-Fetch-Site')));
    if SecFetchSite = 'cross-site' then
      Exit(False);
  end;

  HostHdr := LowerCase(Trim(ARequest.Host));
  if HostHdr = '' then
    HostHdr := LowerCase(Trim(ReadRequestHeader(ARequest, 'Host')));
  if HostHdr = '' then
    Exit(False);

  FLock.Enter;
  try
    CurPort := FPort;
    CurLanIP := FLanIP;
    SetLength(LocalIPsCopy, Length(FLocalIPs));
    for I := 0 to High(FLocalIPs) do
      LocalIPsCopy[I] := FLocalIPs[I];
  finally
    FLock.Leave;
  end;
  PortSuffix := ':' + IntToStr(CurPort);

  HostOk := MatchesAllowedHost(HostHdr);
  // If DHCP/Wi-Fi came up after boot, refresh local IPs once before rejecting an IPv4 Host header
  if not HostOk then
  begin
    RefreshLanIP;
    FLock.Enter;
    try
      CurLanIP := FLanIP;
      SetLength(LocalIPsCopy, Length(FLocalIPs));
      for I := 0 to High(FLocalIPs) do
        LocalIPsCopy[I] := FLocalIPs[I];
    finally
      FLock.Leave;
    end;
    HostOk := MatchesAllowedHost(HostHdr);
  end;

  // Blocks DNS rebinding attacks (e.g. Host: evil.com:8765)
  if not HostOk then
    Exit(False);

  OriginHdr := ReadRequestHeader(ARequest, 'Origin');
  if OriginHdr = '' then
    Exit(True);

  StripOrigin := LowerCase(OriginHdr);
  if Pos('http://', StripOrigin) = 1 then
    Delete(StripOrigin, 1, 7)
  else if Pos('https://', StripOrigin) = 1 then
    Delete(StripOrigin, 1, 8)
  else
    Exit(False);

  SlashPos := Pos('/', StripOrigin);
  if SlashPos > 0 then
    StripOrigin := Copy(StripOrigin, 1, SlashPos - 1);

  Result := (StripOrigin = HostHdr);
end;

function TWebCompanionServer.IsRateLimited(const ClientIP: string): Boolean;
var
  I: Integer;
  NowTick: QWord;
begin
  Result := False;
  NowTick := GetTickCount64;
  FLock.Enter;
  try
    for I := 0 to High(FFailBuckets) do
    begin
      if FFailBuckets[I].ClientIP = ClientIP then
      begin
        if (NowTick - FFailBuckets[I].WindowStartTick) >= COMPANION_RATE_WINDOW_MS then
        begin
          FFailBuckets[I].FailCount := 0;
          FFailBuckets[I].WindowStartTick := NowTick;
          Exit(False);
        end;
        Exit(FFailBuckets[I].FailCount >= COMPANION_MAX_FAILS);
      end;
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TWebCompanionServer.RecordAuthFailure(const ClientIP: string);
var
  I, OldestIdx: Integer;
  NowTick, OldestTick: QWord;
begin
  NowTick := GetTickCount64;
  FLock.Enter;
  try
    for I := 0 to High(FFailBuckets) do
    begin
      if FFailBuckets[I].ClientIP = ClientIP then
      begin
        if (NowTick - FFailBuckets[I].WindowStartTick) >= COMPANION_RATE_WINDOW_MS then
        begin
          FFailBuckets[I].FailCount := 1;
          FFailBuckets[I].WindowStartTick := NowTick;
        end
        else
          Inc(FFailBuckets[I].FailCount);
        Exit;
      end;
    end;
    if Length(FFailBuckets) < 32 then
    begin
      SetLength(FFailBuckets, Length(FFailBuckets) + 1);
      FFailBuckets[High(FFailBuckets)].ClientIP := ClientIP;
      FFailBuckets[High(FFailBuckets)].FailCount := 1;
      FFailBuckets[High(FFailBuckets)].WindowStartTick := NowTick;
    end
    else
    begin
      OldestIdx := 0;
      OldestTick := FFailBuckets[0].WindowStartTick;
      for I := 1 to High(FFailBuckets) do
        if FFailBuckets[I].WindowStartTick < OldestTick then
        begin
          OldestTick := FFailBuckets[I].WindowStartTick;
          OldestIdx := I;
        end;
      FFailBuckets[OldestIdx].ClientIP := ClientIP;
      FFailBuckets[OldestIdx].FailCount := 1;
      FFailBuckets[OldestIdx].WindowStartTick := NowTick;
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TWebCompanionServer.ClearAuthFailures(const ClientIP: string);
var
  I: Integer;
begin
  FLock.Enter;
  try
    for I := 0 to High(FFailBuckets) do
      if FFailBuckets[I].ClientIP = ClientIP then
      begin
        FFailBuckets[I].FailCount := 0;
        Exit;
      end;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.ValidateAuth(ARequest: TFPHTTPConnectionRequest;
  const BodyAuth: string; out PresentedToken: string): Boolean;
var
  Cand: string;
  Matched: Boolean;

  function CheckTokenHash(const ATok: string): Boolean;
  var
    K: Integer;
    H: string;
  begin
    Result := False;
    if Length(ATok) < 32 then Exit;
    H := ComputeSha256Hex(ATok);
    FLock.Enter;
    try
      // Scan all entries without early-exit to avoid timing side channels
      Matched := False;
      for K := 0 to High(FSessionHashes) do
        if ConstantTimeEquals(FSessionHashes[K], H) then
          Matched := True;
      Result := Matched;
    finally
      FLock.Leave;
    end;
  end;

begin
  Result := False;
  PresentedToken := '';

  // Never accept cleartext passwords here — passwords are only verified via rate-limited POST /api/auth.
  // Primary: HttpOnly SameSite=Strict cookie; fallback: Bearer / X-Companion-Auth / _auth session token.
  Cand := ReadRequestCookie(ARequest, 'telebento_auth');
  if Cand <> '' then
  begin
    PresentedToken := Cand;
    if CheckTokenHash(Cand) then Exit(True);
  end;

  Cand := ExtractBearerToken(ARequest);
  if Cand <> '' then
  begin
    PresentedToken := Cand;
    if CheckTokenHash(Cand) then Exit(True);
  end;

  Cand := ReadRequestHeader(ARequest, 'X-Companion-Auth');
  if Cand <> '' then
  begin
    PresentedToken := Cand;
    if CheckTokenHash(Cand) then Exit(True);
  end;

  if BodyAuth <> '' then
  begin
    PresentedToken := BodyAuth;
    if CheckTokenHash(BodyAuth) then Exit(True);
  end;
end;

procedure TWebCompanionServer.EnqueueCommand(const Cmd: TCompanionCmd);
begin
  FLock.Enter;
  try
    if Length(FQueue) >= COMPANION_MAX_QUEUE then Exit;
    SetLength(FQueue, Length(FQueue) + 1);
    FQueue[High(FQueue)] := Cmd;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.DequeueCommand(out Cmd: TCompanionCmd): Boolean;
var
  I: Integer;
begin
  Result := False;
  Cmd := Default(TCompanionCmd);
  FLock.Enter;
  try
    if Length(FQueue) = 0 then Exit;
    Cmd := FQueue[0];
    for I := 0 to High(FQueue) - 1 do
      FQueue[I] := FQueue[I + 1];
    SetLength(FQueue, Length(FQueue) - 1);
    Result := True;
  finally
    FLock.Leave;
  end;
end;

procedure TWebCompanionServer.UpdateStateSnapshot(const AJson: string);
var
  Trimmed: string;
begin
  Trimmed := Trim(AJson);
  if Length(Trimmed) < 2 then Exit;
  if Trimmed[Length(Trimmed)] = '}' then
    Delete(Trimmed, Length(Trimmed), 1);
  FLock.Enter;
  try
    FStateCoreJson := Trimmed;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.BuildStateResponseJson: string;
var
  CoreJson: string;
  NeedAudio: Boolean;
  Vol: Integer;
  Muted: Boolean;
  NowTick: QWord;
begin
  NowTick := GetTickCount64;
  FLock.Enter;
  try
    CoreJson := FStateCoreJson;
    Vol := FCachedVol;
    Muted := FCachedMuted;
    NeedAudio := (FLastAudioQueryTick = 0) or ((NowTick - FLastAudioQueryTick) >= 1500);
  finally
    FLock.Leave;
  end;

  // Refresh master volume/mute on the HTTP worker thread so the LCL main UI thread never blocks
  if NeedAudio then
  begin
    if QueryMasterVolumeFast(Vol, Muted) then
    begin
      FLock.Enter;
      try
        FCachedVol := Vol;
        FCachedMuted := Muted;
        FLastAudioQueryTick := GetTickCount64;
      finally
        FLock.Leave;
      end;
    end
    else
    begin
      FLock.Enter;
      try
        FLastAudioQueryTick := GetTickCount64;
      finally
        FLock.Leave;
      end;
    end;
  end;

  Result := CoreJson + ',"volume":' + IntToStr(Vol) +
    ',"muted":' + LowerCase(BoolToStr(Muted, True)) + '}';
end;

function TWebCompanionServer.GetEmbeddedCompanionHtml: string;
var
  I, TotalLen, PosIdx, ChunkLen: Integer;
  B64: string;
begin
  FLock.Enter;
  try
    if FEmbeddedHtmlCache <> '' then
      Exit(FEmbeddedHtmlCache);
  finally
    FLock.Leave;
  end;

  TotalLen := 0;
  for I := 0 to High(EMBEDDED_COMPANION_B64) do
    Inc(TotalLen, Length(EMBEDDED_COMPANION_B64[I]));
  SetLength(B64, TotalLen);
  PosIdx := 1;
  for I := 0 to High(EMBEDDED_COMPANION_B64) do
  begin
    ChunkLen := Length(EMBEDDED_COMPANION_B64[I]);
    if ChunkLen > 0 then
    begin
      Move(EMBEDDED_COMPANION_B64[I][1], B64[PosIdx], ChunkLen);
      Inc(PosIdx, ChunkLen);
    end;
  end;

  try
    Result := DecodeStringBase64(B64, False);
  except
    Result := FALLBACK_COMPANION_HTML;
  end;
  if Result = '' then
    Result := FALLBACK_COMPANION_HTML;

  FLock.Enter;
  try
    FEmbeddedHtmlCache := Result;
  finally
    FLock.Leave;
  end;
end;

function TWebCompanionServer.LoadCompanionHtml: string;
var
  HtmlPath: string;
  FS: TFileStream;
begin
  Result := '';
  HtmlPath := ResolveAssetPath('assets/companion/index.html');
  if (HtmlPath <> '') and FileExists(HtmlPath) then
  begin
    try
      FS := TFileStream.Create(HtmlPath, fmOpenRead or fmShareDenyNone);
      try
        if (FS.Size > 0) and (FS.Size <= 512 * 1024) then
        begin
          SetLength(Result, LongInt(FS.Size));
          FS.ReadBuffer(Result[1], LongInt(FS.Size));
          // Ignore outdated on-disk index.html files from older builds so client/server auth stays in sync
          if Pos('TELEBENTO-COMPANION-PROTO:7', Result) = 0 then
            Result := '';
        end;
      finally
        FS.Free;
      end;
    except
      Result := '';
    end;
  end;
  if Result = '' then
    Result := GetEmbeddedCompanionHtml;
end;

function TWebCompanionServer.SaveUploadedImage(const TargetKind, RawB64: string;
  out RelPath, ErrMsg: string): Boolean;
var
  Decoded: string;
  SubDir, Ext, FullDir, SafeName, FullPath: string;
  FS: TFileStream;
begin
  Result := False;
  RelPath := '';
  ErrMsg := 'Invalid upload';

  if (Length(RawB64) < 16) or (Length(RawB64) > COMPANION_MAX_UPLOAD_B64_BYTES) then
  begin
    ErrMsg := 'Image exceeds size limit (max 6 MB)';
    Exit;
  end;

  try
    Decoded := DecodeStringBase64(RawB64, False);
  except
    ErrMsg := 'Invalid base64 payload';
    Exit;
  end;

  if (Length(Decoded) < 12) or (Length(Decoded) > COMPANION_MAX_UPLOAD_RAW_BYTES) then
  begin
    ErrMsg := 'Decoded image exceeds size limit';
    Exit;
  end;

  // Strict magic-byte signature validation (PNG, JPEG, BMP, WEBP only; blocks SVG/HTML/scripts)
  Ext := '';
  if (Ord(Decoded[1]) = $89) and (Ord(Decoded[2]) = $50) and
     (Ord(Decoded[3]) = $4E) and (Ord(Decoded[4]) = $47) and
     (Ord(Decoded[5]) = $0D) and (Ord(Decoded[6]) = $0A) and
     (Ord(Decoded[7]) = $1A) and (Ord(Decoded[8]) = $0A) then
    Ext := '.png'
  else if (Ord(Decoded[1]) = $FF) and (Ord(Decoded[2]) = $D8) and (Ord(Decoded[3]) = $FF) then
    Ext := '.jpg'
  else if (Ord(Decoded[1]) = $42) and (Ord(Decoded[2]) = $4D) then
    Ext := '.bmp'
  else if (Copy(Decoded, 1, 4) = 'RIFF') and (Copy(Decoded, 9, 4) = 'WEBP') then
    Ext := '.webp';

  if Ext = '' then
  begin
    ErrMsg := 'Unsupported image format (PNG, JPEG, WEBP, BMP only)';
    Exit;
  end;

  if LowerCase(Trim(TargetKind)) = 'wallpaper' then
    SubDir := 'wallpapers'
  else
    SubDir := 'covers';

  FullDir := GetUserDataDir + 'assets' + PathDelim + SubDir + PathDelim;
  ForceDirectories(ExcludeTrailingPathDelimiter(FullDir));

  // Server-generated safe filename (never incorporates client-supplied paths)
  SafeName := 'companion_' + IntToStr(GetTickCount64) + '_' + GenerateRandomHex(4) + Ext;
  FullPath := FullDir + SafeName;
  try
    FS := TFileStream.Create(FullPath, fmCreate);
    try
      FS.WriteBuffer(Decoded[1], Length(Decoded));
    finally
      FS.Free;
    end;
    RelPath := 'assets/' + SubDir + '/' + SafeName;
    ErrMsg := '';
    Result := True;
  except
    on E: Exception do
    begin
      ErrMsg := 'Failed to save image';
      LogDiag('ERROR', 'Companion image save failed: ' + E.Message);
    end;
  end;
end;

procedure TWebCompanionServer.DispatchHttpRequest(ARequest: TFPHTTPConnectionRequest;
  AResponse: TFPHTTPConnectionResponse);
var
  Method, Path, ClientIP, BodyStr, PassTry, CurPass, NewTok, PresTok, RelImg, ErrMsg, Txt, NormUrl: string;
  BodyAuth: string;
  Parsed: TJSONData;
  Obj: TJSONObject;
  Cmd: TCompanionCmd;
  QPos, I: Integer;
  MaxBody: Integer;

  procedure SendJson(StatusCode: Integer; const JsonText: string);
  begin
    AResponse.Code := StatusCode;
    AResponse.ContentType := 'application/json; charset=utf-8';
    AResponse.Content := JsonText;
  end;

  procedure SetAuthCookieHeader(const AToken: string; AExpireNow: Boolean);
  begin
    if AExpireNow then
      AResponse.SetCustomHeader('Set-Cookie',
        'telebento_auth=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict')
    else
      AResponse.SetCustomHeader('Set-Cookie',
        'telebento_auth=' + AToken + '; Path=/; Max-Age=315360000; HttpOnly; SameSite=Strict');
  end;

  function ServeBinaryAsset(const AFilePath, AMimeType: string): Boolean;
  var
    MS: TMemoryStream;
  begin
    Result := False;
    if (AFilePath = '') or (not FileExists(AFilePath)) then Exit;
    MS := TMemoryStream.Create;
    try
      MS.LoadFromFile(AFilePath);
      if MS.Size <= 0 then
      begin
        MS.Free;
        Exit;
      end;
      MS.Position := 0;
      AResponse.SetCustomHeader('Cache-Control', 'public, max-age=86400');
      AResponse.Code := 200;
      AResponse.ContentType := AMimeType;
      AResponse.ContentLength := MS.Size;
      AResponse.ContentStream := MS;
      AResponse.FreeContentStream := True;
      Result := True;
    except
      MS.Free;
      Result := False;
    end;
  end;

  function ParseBodyObject(out OutObj: TJSONObject): Boolean;
  begin
    Result := False;
    OutObj := nil;
    if Trim(BodyStr) = '' then Exit;
    try
      Parsed := GetJSON(BodyStr);
      if Parsed is TJSONObject then
      begin
        OutObj := TJSONObject(Parsed);
        Result := True;
      end
      else
        Parsed.Free;
    except
      Result := False;
    end;
  end;

begin
  AResponse.SetCustomHeader('Connection', 'close');
  AResponse.SetCustomHeader('Cache-Control', 'no-store');
  AResponse.SetCustomHeader('X-Content-Type-Options', 'nosniff');
  AResponse.SetCustomHeader('X-Frame-Options', 'DENY');
  AResponse.SetCustomHeader('Referrer-Policy', 'no-referrer');

  Method := UpperCase(Trim(ARequest.Method));
  Path := Trim(ARequest.URI);
  QPos := Pos('?', Path);
  if QPos > 0 then
    Path := Copy(Path, 1, QPos - 1);
  if Path = '' then Path := '/';

  ClientIP := Trim(ARequest.RemoteAddress);
  if ClientIP = '' then ClientIP := 'unknown';

  // Strictly validate Host & Origin headers (blocks DNS rebinding and cross-site LAN attacks)
  if not IsHostAndOriginAllowed(ARequest, Path) then
  begin
    SendJson(403, '{"ok":false,"error":"Origin not allowed"}');
    Exit;
  end;

  // Serve TeleBento app icons & PWA Web App Manifest for browser bookmarks and smartphone Home Screen shortcuts
  if Method = 'GET' then
  begin
    if (Path = '/icon.png') or (Path = '/apple-touch-icon.png') or (Path = '/apple-touch-icon-precomposed.png') then
    begin
      if not ServeBinaryAsset(ResolveAssetPath('assets/app_icon.png'), 'image/png') then
      begin
        AResponse.Code := 404;
        AResponse.Content := '';
      end;
      Exit;
    end;
    if Path = '/icon.svg' then
    begin
      if not ServeBinaryAsset(ResolveAssetPath('assets/app_icon.svg'), 'image/svg+xml') then
      begin
        AResponse.Code := 404;
        AResponse.Content := '';
      end;
      Exit;
    end;
    if Path = '/favicon.ico' then
    begin
      if not ServeBinaryAsset(FindBundledResourcePath('TeleBento.ico'), 'image/x-icon') then
        if not ServeBinaryAsset(ResolveAssetPath('assets/app_icon.png'), 'image/png') then
        begin
          AResponse.Code := 204;
          AResponse.Content := '';
        end;
      Exit;
    end;
    if Path = '/manifest.json' then
    begin
      AResponse.SetCustomHeader('Cache-Control', 'public, max-age=86400');
      AResponse.Code := 200;
      AResponse.ContentType := 'application/manifest+json; charset=utf-8';
      AResponse.Content :=
        '{"name":"TeleBento Companion","short_name":"TeleBento","start_url":"/","display":"standalone",' +
        '"background_color":"#0b0d14","theme_color":"#0b0d14","icons":[' +
        '{"src":"/icon.png","sizes":"256x256","type":"image/png","purpose":"any maskable"},' +
        '{"src":"/icon.svg","sizes":"any","type":"image/svg+xml"}]}';
      Exit;
    end;
  end;

  // Serve single-file responsive Companion Web App on GET / or /index.html
  if (Method = 'GET') and ((Path = '/') or (Path = '/index.html')) then
  begin
    AResponse.SetCustomHeader('Content-Security-Policy',
      'default-src ''self''; script-src ''unsafe-inline''; style-src ''unsafe-inline''; ' +
      'img-src ''self'' data: blob:; connect-src ''self''; frame-ancestors ''none''; base-uri ''none''; form-action ''none''');
    AResponse.Code := 200;
    AResponse.ContentType := 'text/html; charset=utf-8';
    AResponse.Content := LoadCompanionHtml;
    Exit;
  end;

  // Secondary payload size cap (primary check already ran before body allocation)
  if Path = '/api/upload' then
    MaxBody := COMPANION_MAX_UPLOAD_B64_BYTES + 4096
  else
    MaxBody := COMPANION_MAX_JSON_BYTES;

  BodyStr := ARequest.Content;
  if Length(BodyStr) > MaxBody then
  begin
    SendJson(413, '{"ok":false,"error":"Payload too large"}');
    Exit;
  end;

  // GET /api/info — recognizes trusted devices via HttpOnly SameSite=Strict session cookie
  // without ever exposing the session token to JavaScript
  if (Method = 'GET') and (Path = '/api/info') then
  begin
    if IsRateLimited(ClientIP) then
    begin
      SendJson(429, '{"ok":false,"error":"Too many attempts"}');
      Exit;
    end;
    if ValidateAuth(ARequest, '', PresTok) then
    begin
      TouchClientActivity;
      SendJson(200, '{"ok":true,"authenticated":true,"version":"' + APP_VERSION + '"}');
    end
    else
    begin
      if PresTok <> '' then
        SetAuthCookieHeader('', True);
      SendJson(200, '{"ok":true,"authenticated":false,"version":"' + APP_VERSION + '"}');
    end;
    Exit;
  end;

  // POST /api/auth — the ONLY endpoint that verifies the Companion password (strictly rate-limited)
  if (Method = 'POST') and (Path = '/api/auth') then
  begin
    if IsRateLimited(ClientIP) then
    begin
      SendJson(429, '{"ok":false,"error":"Too many attempts"}');
      Exit;
    end;
    if not ParseBodyObject(Obj) then
    begin
      SendJson(400, '{"ok":false,"error":"Invalid JSON"}');
      Exit;
    end;
    try
      try
        PassTry := Trim(Obj.Get('password', ''));
      except
        SendJson(400, '{"ok":false,"error":"Invalid password format"}');
        Exit;
      end;
    finally
      Obj.Free;
    end;
    FLock.Enter;
    try
      CurPass := FPassword;
    finally
      FLock.Leave;
    end;
    if (PassTry <> '') and ConstantTimeEquals(PassTry, CurPass) then
    begin
      ClearAuthFailures(ClientIP);
      NewTok := IssueSessionToken;
      SetAuthCookieHeader(NewTok, False);
      TouchClientActivity;
      SendJson(200, '{"ok":true}');
    end
    else
    begin
      RecordAuthFailure(ClientIP);
      SendJson(401, '{"ok":false,"error":"Invalid password"}');
    end;
    Exit;
  end;

  // Enforce rate limiting on all protected API endpoints as well
  if IsRateLimited(ClientIP) then
  begin
    SendJson(429, '{"ok":false,"error":"Too many attempts"}');
    Exit;
  end;

  // Parse JSON body up front for POST endpoints
  Obj := nil;
  BodyAuth := '';
  if (Method = 'POST') and (Trim(BodyStr) <> '') then
  begin
    if ParseBodyObject(Obj) then
    begin
      try
        BodyAuth := Trim(Obj.Get('_auth', ''));
      except
        BodyAuth := '';
      end;
    end;
  end;

  try
    // All remaining /api/* endpoints strictly require a valid issued session token (never cleartext password)
    if not ValidateAuth(ARequest, BodyAuth, PresTok) then
    begin
      RecordAuthFailure(ClientIP);
      SendJson(401, '{"ok":false,"error":"Unauthorized"}');
      Exit;
    end;

    TouchClientActivity;

    // POST /api/logout — revokes this device's session token server-side and clears its cookie
    if (Method = 'POST') and (Path = '/api/logout') then
    begin
      RevokeSessionToken(PresTok);
      SetAuthCookieHeader('', True);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // GET or POST /api/state — merges fresh volume/mute on this HTTP worker thread
    if ((Method = 'GET') or (Method = 'POST')) and (Path = '/api/state') then
    begin
      SendJson(200, BuildStateResponseJson);
      Exit;
    end;

    if Method <> 'POST' then
    begin
      SendJson(405, '{"ok":false,"error":"Method not allowed"}');
      Exit;
    end;

    if Obj = nil then
    begin
      SendJson(400, '{"ok":false,"error":"Invalid JSON"}');
      Exit;
    end;

    try
      Cmd := Default(TCompanionCmd);

    // POST /api/type
    if Path = '/api/type' then
    begin
      if Trim(Obj.Get('specialKey', '')) <> '' then
      begin
        Cmd.Kind := ccSpecialKey;
        Cmd.StrVal1 := LowerCase(Trim(Obj.Get('specialKey', '')));
        EnqueueCommand(Cmd);
        SendJson(200, '{"ok":true}');
        Exit;
      end;
      Txt := Obj.Get('text', '');
      if Length(Txt) > 2048 then
        Txt := Copy(Txt, 1, 2048);
      // Strip embedded NUL bytes
      for I := Length(Txt) downto 1 do
        if Txt[I] = #0 then Delete(Txt, I, 1);
      Cmd.Kind := ccTypeText;
      Cmd.TextVal := Txt;
      Cmd.BoolVal := Obj.Get('sendEnter', False);
      Cmd.BoolVal2 := Obj.Get('masked', False);
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/nav
    if Path = '/api/nav' then
    begin
      Cmd.Kind := ccNav;
      Cmd.StrVal1 := Trim(Obj.Get('action', ''));
      if Cmd.StrVal1 = '' then
      begin
        SendJson(400, '{"ok":false,"error":"Missing action"}');
        Exit;
      end;
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/mouse
    if Path = '/api/mouse' then
    begin
      Txt := LowerCase(Trim(Obj.Get('action', '')));
      if Txt = 'move' then
      begin
        Cmd.Kind := ccMouseMove;
        Cmd.IntVal1 := EnsureRange(Obj.Get('dx', 0), -400, 400);
        Cmd.IntVal2 := EnsureRange(Obj.Get('dy', 0), -400, 400);
        EnqueueCommand(Cmd);
        SendJson(200, '{"ok":true}');
        Exit;
      end
      else if Txt = 'click' then
      begin
        Cmd.Kind := ccMouseClick;
        Cmd.StrVal1 := LowerCase(Trim(Obj.Get('button', 'left')));
        EnqueueCommand(Cmd);
        SendJson(200, '{"ok":true}');
        Exit;
      end
      else if Txt = 'wheel' then
      begin
        Cmd.Kind := ccMouseWheel;
        Cmd.IntVal1 := EnsureRange(Obj.Get('delta', 0), -20, 20);
        EnqueueCommand(Cmd);
        SendJson(200, '{"ok":true}');
        Exit;
      end;
      SendJson(400, '{"ok":false,"error":"Invalid mouse action"}');
      Exit;
    end;

    // POST /api/volume
    if Path = '/api/volume' then
    begin
      if Obj.Get('toggleMute', False) then
      begin
        Cmd.Kind := ccMuteToggle;
        EnqueueCommand(Cmd);
        SendJson(200, '{"ok":true}');
        Exit;
      end;
      Cmd.Kind := ccVolume;
      Cmd.IntVal1 := EnsureRange(Obj.Get('percent', 50), 0, 100);
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/power
    if Path = '/api/power' then
    begin
      Txt := LowerCase(Trim(Obj.Get('action', '')));
      if (Txt <> 'suspend') and (Txt <> 'reboot') and (Txt <> 'shutdown') then
      begin
        SendJson(400, '{"ok":false,"error":"Invalid power action"}');
        Exit;
      end;
      Cmd.Kind := ccPower;
      Cmd.StrVal1 := Txt;
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/send-url
    if Path = '/api/send-url' then
    begin
      Txt := Trim(Copy(Obj.Get('url', ''), 1, 2048));
      for I := Length(Txt) downto 1 do
        if Ord(Txt[I]) < 32 then Delete(Txt, I, 1);
      if (Pos('http://', LowerCase(Txt)) <> 1) and
         (Pos('https://', LowerCase(Txt)) <> 1) and
         (Pos('rtsp://', LowerCase(Txt)) <> 1) and
         (Pos('rtmp://', LowerCase(Txt)) <> 1) and
         (Pos('rtmps://', LowerCase(Txt)) <> 1) then
      begin
        SendJson(400, '{"ok":false,"error":"URL must start with http://, https://, rtsp:// or rtmp://"}');
        Exit;
      end;
      if (Pos('http://', LowerCase(Txt)) = 1) or (Pos('https://', LowerCase(Txt)) = 1) then
      begin
        NormUrl := NormalizePwaUrl(Txt);
        if NormUrl = '' then
        begin
          SendJson(400, '{"ok":false,"error":"Invalid URL"}');
          Exit;
        end;
        Txt := NormUrl;
      end;
      Cmd.Kind := ccOpenUrl;
      Cmd.TextVal := Txt;
      Cmd.StrVal1 := LowerCase(Trim(Obj.Get('mode', 'auto')));
      if (Cmd.StrVal1 <> 'auto') and (Cmd.StrVal1 <> 'browser') and
         (Cmd.StrVal1 <> 'smarttv') and (Cmd.StrVal1 <> 'mpv') then
        Cmd.StrVal1 := 'auto';
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/editor/tile
    if Path = '/api/editor/tile' then
    begin
      Cmd.Kind := ccEditorTileSave;
      Cmd.IntVal1 := Obj.Get('tabIndex', 0);
      Cmd.StrVal1 := Trim(Obj.Get('itemId', ''));
      Cmd.StrVal2 := Trim(Copy(Obj.Get('title', ''), 1, 80));
      Cmd.StrVal3 := Trim(Copy(Obj.Get('subtitle', ''), 1, 120));
      Cmd.StrVal4 := NormalizeTileSize(Obj.Get('tileSize', '1x1'));
      Cmd.StrVal5 := Trim(Copy(Obj.Get('accentColor', '#38bdf8'), 1, 16));
      Cmd.StrVal6 := SanitizePwaUserAgent(Obj.Get('pwaUserAgent', ''));
      Cmd.TextVal := Trim(Copy(Obj.Get('pwaUrl', ''), 1, 512));
      Cmd.BoolVal := Obj.Get('pwaIsolatedProfile', True);
      if Cmd.StrVal2 = '' then
      begin
        SendJson(400, '{"ok":false,"error":"Title required"}');
        Exit;
      end;
      // Validate and sanitize URL strictly when creating a new PWA tile or supplying a URL
      if (Cmd.StrVal1 = '') or (Cmd.TextVal <> '') then
      begin
        if (Pos('http://', LowerCase(Cmd.TextVal)) <> 1) and
           (Pos('https://', LowerCase(Cmd.TextVal)) <> 1) then
        begin
          SendJson(400, '{"ok":false,"error":"URL must start with http:// or https://"}');
          Exit;
        end;
        NormUrl := NormalizePwaUrl(Cmd.TextVal);
        if NormUrl = '' then
        begin
          SendJson(400, '{"ok":false,"error":"Invalid PWA URL"}');
          Exit;
        end;
        Cmd.TextVal := NormUrl;
      end;
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/editor/tile-delete
    if Path = '/api/editor/tile-delete' then
    begin
      Cmd.Kind := ccEditorTileDelete;
      Cmd.IntVal1 := Obj.Get('tabIndex', 0);
      Cmd.StrVal1 := Trim(Obj.Get('itemId', ''));
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/editor/tile-move
    if Path = '/api/editor/tile-move' then
    begin
      Cmd.Kind := ccEditorTileMove;
      Cmd.IntVal1 := Obj.Get('tabIndex', 0);
      Cmd.IntVal2 := Obj.Get('fromIndex', 0);
      Cmd.IntVal3 := Obj.Get('toIndex', 0);
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/editor/tab
    if Path = '/api/editor/tab' then
    begin
      Cmd.Kind := ccEditorTabSave;
      Cmd.StrVal1 := LowerCase(Trim(Obj.Get('mode', 'add')));
      Cmd.IntVal1 := Obj.Get('tabIndex', 0);
      Cmd.StrVal2 := Trim(Copy(Obj.Get('label', ''), 1, 60));
      if Cmd.StrVal2 = '' then
      begin
        SendJson(400, '{"ok":false,"error":"Label required"}');
        Exit;
      end;
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/editor/tab-delete
    if Path = '/api/editor/tab-delete' then
    begin
      Cmd.Kind := ccEditorTabDelete;
      Cmd.IntVal1 := Obj.Get('tabIndex', 0);
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/editor/tab-move
    if Path = '/api/editor/tab-move' then
    begin
      Cmd.Kind := ccEditorTabMove;
      Cmd.IntVal1 := Obj.Get('fromIndex', 0);
      Cmd.IntVal2 := Obj.Get('toIndex', 0);
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true}');
      Exit;
    end;

    // POST /api/upload
    if Path = '/api/upload' then
    begin
      Txt := LowerCase(Trim(Obj.Get('target', 'cover')));
      if (Txt <> 'wallpaper') and (Txt <> 'cover') then
      begin
        SendJson(400, '{"ok":false,"error":"Invalid upload target"}');
        Exit;
      end;
      if not SaveUploadedImage(Txt, Obj.Get('dataBase64', ''), RelImg, ErrMsg) then
      begin
        SendJson(400, '{"ok":false,"error":"' + StringReplace(ErrMsg, '"', '', [rfReplaceAll]) + '"}');
        Exit;
      end;
      Cmd.Kind := ccUploadImage;
      Cmd.StrVal1 := Txt;
      Cmd.StrVal2 := RelImg;
      Cmd.IntVal1 := Obj.Get('tabIndex', 0);
      Cmd.StrVal3 := Trim(Obj.Get('itemId', ''));
      EnqueueCommand(Cmd);
      SendJson(200, '{"ok":true,"path":"' + RelImg + '"}');
      Exit;
    end;

    SendJson(404, '{"ok":false,"error":"Not found"}');
    except
      SendJson(400, '{"ok":false,"error":"Invalid request parameters"}');
    end;
  finally
    Obj.Free;
  end;
end;

function TWebCompanionServer.StartServer(APort: Integer; const APassword: string = ''): Boolean;
var
  CleanPass, StartErr: string;
  BoundOk, StartFail: Boolean;
begin
  Result := False;
  if (APort < 1024) or (APort > 65535) then
    APort := 8765;

  CleanPass := Trim(APassword);
  if CleanPass <> '' then
    SetPassword(CleanPass)
  else if GetPassword = '' then
    SetPassword('');

  if GetIsRunning and (FPort = APort) then
  begin
    if GetLanIP = '127.0.0.1' then
      RefreshLanIP;
    Exit(True);
  end;

  StopServer;

  FLastError := '';
  FLock.Enter;
  try
    FPort := APort;
  finally
    FLock.Leave;
  end;
  RefreshLanIP;

  FThread := TCompanionHttpThread.Create(Self, APort);
  FThread.Start;

  // Deterministic startup synchronization via TEvent (no fixed 120ms sleep race)
  BoundOk := False;
  StartFail := False;
  StartErr := '';
  FThread.WaitReady(1500, BoundOk, StartFail, StartErr);

  if StartFail or (not BoundOk) or FThread.Finished then
  begin
    FLastError := StartErr;
    if FLastError = '' then
      FLastError := 'Could not bind TCP port ' + IntToStr(APort);
    FThread.RequestShutdown;
    FThread.WaitFor;
    FreeAndNil(FThread);
    FLock.Enter;
    try
      FRunning := False;
    finally
      FLock.Leave;
    end;
    Exit(False);
  end;

  FLock.Enter;
  try
    FRunning := True;
  finally
    FLock.Leave;
  end;
  LogDiag('INFO', 'Web Companion listening on ' + ServerURL);
  Result := True;
end;

procedure TWebCompanionServer.StopServer;
var
  WasRunning: Boolean;
begin
  if Assigned(FThread) then
  begin
    try
      FThread.RequestShutdown;
      FThread.WaitFor;
    except
      // Ignore shutdown race
    end;
    FreeAndNil(FThread);
  end;
  FLock.Enter;
  try
    WasRunning := FRunning;
    FRunning := False;
    SetLength(FQueue, 0);
  finally
    FLock.Leave;
  end;
  if WasRunning then
    LogDiag('INFO', 'Web Companion server stopped');
end;

function TWebCompanionServer.RestartServer(APort: Integer; const APassword: string = ''): Boolean;
begin
  StopServer;
  Result := StartServer(APort, APassword);
end;

procedure TWebCompanionServer.SetPassword(const APassword: string);
var
  CleanPass: string;
  WasEmpty, Changed: Boolean;
begin
  CleanPass := Trim(APassword);
  if CleanPass = '' then
    CleanPass := GenerateRandomPassword;
  FLock.Enter;
  try
    WasEmpty := (FPassword = '');
    Changed := (FPassword <> CleanPass);
    FPassword := CleanPass;
    if WasEmpty then
      LoadPersistedSessionsLocked
    else if Changed then
    begin
      // Password changed: immediately revoke all existing paired sessions
      SetLength(FSessionHashes, 0);
      SavePersistedSessionsLocked;
    end;
    SetLength(FFailBuckets, 0);
  finally
    FLock.Leave;
  end;
  if Changed then
    LogDiag('INFO', 'Web Companion password updated');
end;

function TWebCompanionServer.ServerURL: string;
var
  CurIP: string;
  CurPort: Integer;
  NeedRefresh: Boolean;
  NowTick: QWord;
begin
  NowTick := GetTickCount64;
  FLock.Enter;
  try
    CurIP := FLanIP;
    CurPort := FPort;
    NeedRefresh := (CurIP = '127.0.0.1') and
      ((FLastLanRefreshTick = 0) or ((NowTick - FLastLanRefreshTick) >= 3000));
  finally
    FLock.Leave;
  end;
  if NeedRefresh then
  begin
    RefreshLanIP;
    CurIP := GetLanIP;
  end;
  Result := 'http://' + CurIP + ':' + IntToStr(CurPort);
end;

function WebCompanion: TWebCompanionServer;
begin
  if GWebCompanion = nil then
    GWebCompanion := TWebCompanionServer.Create;
  Result := GWebCompanion;
end;

// ============================================================================
// 10-Foot QR Code & Password Overlay Dialog
// ============================================================================

type
  TCompanionQRDialog = class(TForm)
  private
    FAccentColor: TColor;
    FExternalMode: Boolean;
    FQRMatrix: TQRMatrix;
    FHasQR: Boolean;
    FPasswordChanged: Boolean;
    FFocusedBtn: Integer; // 0 = Change Password, 1 = Close
    FBtnChangePassRect: TRect;
    FBtnCloseRect: TRect;
    FInput: TInputManager;
    procedure RebuildQR;
    procedure EditPassword;
    procedure HandleNav(Sender: TObject; aAction: TNavAction);
    procedure OnShowDlg(Sender: TObject);
    procedure OnKeyDownDlg(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure OnMouseDownDlg(Sender: TObject; Button: TMouseButton; Shift: TShiftState;
      X, Y: Integer);
    procedure OnPaintDlg(Sender: TObject);
  public
    constructor CreateDialog(AOwner: TComponent; const AAccentHex: string; AExternalMode: Boolean);
    destructor Destroy; override;
    property PasswordChanged: Boolean read FPasswordChanged;
  end;

constructor TCompanionQRDialog.CreateDialog(AOwner: TComponent; const AAccentHex: string;
  AExternalMode: Boolean);
begin
  inherited CreateNew(AOwner);
  FAccentColor := HexToColorDef(AAccentHex, RGBToColor(56, 189, 248));
  FExternalMode := AExternalMode;
  FPasswordChanged := False;
  FFocusedBtn := 1; // Default focus on Close for easy single-click exit

  DoubleBuffered := True;
  Color := RGBToColor(11, 14, 22);
  KeyPreview := True;
  Caption := 'TeleBento Companion';
  Width := 860;
  Height := 490;
  ConfigureModalOverlayForm(Self, AOwner);
  if FExternalMode then
  begin
    PopupMode := pmAuto;
    PopupParent := nil;
    Position := poScreenCenter;
  end;

  RebuildQR;

  OnShow := @OnShowDlg;
  OnPaint := @OnPaintDlg;
  OnKeyDown := @OnKeyDownDlg;
  OnMouseDown := @OnMouseDownDlg;

  FInput := TInputManager.Create(Self);
  FInput.OnNavAction := @HandleNav;
  if FExternalMode then
    FInput.SetInternalPlayerActive(True);
end;

destructor TCompanionQRDialog.Destroy;
begin
  FreeAndNil(FInput);
  inherited Destroy;
end;

procedure TCompanionQRDialog.OnShowDlg(Sender: TObject);
begin
  ActivateModalOverlayForm(Self);
  if FExternalMode then
    ForceOverlayWindowToForeground(PtrUInt(Handle), True, Caption);
end;

procedure TCompanionQRDialog.RebuildQR;
begin
  WebCompanion.RefreshLanIP;
  FHasQR := BuildQRCodeMatrix(WebCompanion.ServerURL, FQRMatrix);
end;

procedure TCompanionQRDialog.EditPassword;
var
  NewPass, TitleStr: string;
begin
  NewPass := WebCompanion.Password;
  TitleStr := I18n.T('companion.changePassword');
  if (TitleStr = '') or (TitleStr = 'companion.changePassword') then
    TitleStr := 'Change Password';
  if Assigned(FInput) then FInput.PausePolling(True);
  try
    if ShowVirtualKeyboardDialog(Self, TitleStr, NewPass) then
    begin
      NewPass := Trim(NewPass);
      if NewPass <> '' then
      begin
        WebCompanion.SetPassword(NewPass);
        FPasswordChanged := True;
        PlayUiSound(uskSelect);
      end;
    end;
  finally
    ActivateModalOverlayForm(Self);
    if Assigned(FInput) then FInput.PausePolling(False);
    Invalidate;
  end;
end;

procedure TCompanionQRDialog.HandleNav(Sender: TObject; aAction: TNavAction);
begin
  case aAction of
    naLeft, naUp:
      begin
        FFocusedBtn := 0;
        PlayUiSound(uskNav);
        Invalidate;
      end;
    naRight, naDown:
      begin
        FFocusedBtn := 1;
        PlayUiSound(uskNav);
        Invalidate;
      end;
    naConfirm:
      begin
        if FFocusedBtn = 0 then
          EditPassword
        else
        begin
          PlayUiSound(uskBack);
          ModalResult := mrOk;
        end;
      end;
    naBack, naQuickPanel:
      begin
        PlayUiSound(uskBack);
        ModalResult := mrCancel;
      end;
  end;
end;

procedure TCompanionQRDialog.OnKeyDownDlg(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_TAB then
  begin
    FFocusedBtn := 1 - FFocusedBtn;
    PlayUiSound(uskNav);
    Invalidate;
    Key := 0;
    Exit;
  end;
  if Assigned(FInput) then
    FInput.HandleFormKeyDown(Key, Shift);
end;

procedure TCompanionQRDialog.OnMouseDownDlg(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
var
  P: TPoint;
begin
  if Button <> mbLeft then Exit;
  P := Point(X, Y);
  if PtInRect(FBtnChangePassRect, P) then
  begin
    FFocusedBtn := 0;
    EditPassword;
  end
  else if PtInRect(FBtnCloseRect, P) then
  begin
    FFocusedBtn := 1;
    PlayUiSound(uskBack);
    ModalResult := mrOk;
  end;
end;

procedure TCompanionQRDialog.OnPaintDlg(Sender: TObject);
var
  C: TCanvas;
  QrBox, RightRect, PassBox: TRect;
  UrlStr, PassStr, NoteStr, TitleStr, SubStr, ChangePassLbl, CloseLbl, PassLbl: string;
  BtnY, BtnW, BtnH, PassFontSz: Integer;

  procedure DrawBtn(const aRect: TRect; const aText: string; aIsFocused, aIsPrimary: Boolean);
  var
    TW, TH: Integer;
  begin
    C.Brush.Style := bsSolid;
    if aIsFocused then
      C.Brush.Color := FAccentColor
    else if aIsPrimary then
      C.Brush.Color := RGBToColor(32, 42, 62)
    else
      C.Brush.Color := RGBToColor(24, 30, 44);
    C.Pen.Style := psSolid;
    if aIsFocused then
    begin
      C.Pen.Color := clWhite;
      C.Pen.Width := 2;
    end
    else
    begin
      C.Pen.Color := RGBToColor(64, 78, 104);
      C.Pen.Width := 1;
    end;
    C.RoundRect(aRect.Left, aRect.Top, aRect.Right, aRect.Bottom, 12, 12);

    C.Font.Name := 'Sans';
    C.Font.Size := 13;
    C.Font.Style := [fsBold];
    if aIsFocused then
      C.Font.Color := RGBToColor(10, 15, 24)
    else
      C.Font.Color := RGBToColor(240, 244, 250);
    C.Brush.Style := bsClear;
    TW := C.TextWidth(aText);
    TH := C.TextHeight(aText);
    C.TextOut(aRect.Left + (aRect.Right - aRect.Left - TW) div 2,
      aRect.Top + (aRect.Bottom - aRect.Top - TH) div 2, aText);
  end;

begin
  C := Canvas;
  // Dark card background + subtle accent border
  C.Brush.Style := bsSolid;
  C.Brush.Color := RGBToColor(14, 18, 28);
  C.Pen.Style := psSolid;
  C.Pen.Color := FAccentColor;
  C.Pen.Width := 2;
  C.RoundRect(2, 2, ClientWidth - 2, ClientHeight - 2, 18, 18);

  TitleStr := I18n.T('companion.qrTitle');
  if (TitleStr = '') or (TitleStr = 'companion.qrTitle') then
    TitleStr := 'LAN Companion Web';
  SubStr := I18n.T('companion.qrSubtitle');
  if (SubStr = '') or (SubStr = 'companion.qrSubtitle') then
    SubStr := 'Scan from your smartphone or open on a PC on the same Wi-Fi network';

  C.Brush.Style := bsClear;
  C.Font.Name := 'Sans';
  C.Font.Size := 20;
  C.Font.Style := [fsBold];
  C.Font.Color := clWhite;
  C.TextOut(32, 24, TitleStr);

  C.Font.Size := 11;
  C.Font.Style := [];
  C.Font.Color := RGBToColor(168, 182, 206);
  C.TextOut(32, 60, SubStr);

  // Left: crisp white QR Code box
  QrBox := Rect(32, 98, 360, 426);
  if FHasQR then
    DrawQRCodeOnCanvas(C, QrBox, FQRMatrix)
  else
  begin
    C.Brush.Style := bsSolid;
    C.Brush.Color := RGBToColor(26, 32, 46);
    C.FillRect(QrBox);
  end;

  // Right: URL, Password card, permanent-trust note, action buttons
  RightRect := Rect(392, 98, ClientWidth - 32, ClientHeight - 32);

  C.Brush.Style := bsClear;
  C.Font.Size := 11;
  C.Font.Style := [fsBold];
  C.Font.Color := RGBToColor(148, 163, 184);
  C.TextOut(RightRect.Left, RightRect.Top + 4, I18n.T('companion.addressLabel'));

  UrlStr := WebCompanion.ServerURL;
  C.Brush.Style := bsSolid;
  C.Brush.Color := RGBToColor(22, 28, 42);
  C.Pen.Style := psSolid;
  C.Pen.Color := RGBToColor(52, 64, 88);
  C.Pen.Width := 1;
  C.RoundRect(RightRect.Left, RightRect.Top + 28, RightRect.Right, RightRect.Top + 76, 10, 10);

  C.Brush.Style := bsClear;
  C.Font.Size := 15;
  C.Font.Style := [fsBold];
  C.Font.Color := RGBToColor(240, 246, 255);
  C.TextOut(RightRect.Left + 14, RightRect.Top + 40, UrlStr);

  // Persistent Password card
  PassLbl := I18n.T('companion.passwordLabel');
  if (PassLbl = '') or (PassLbl = 'companion.passwordLabel') then PassLbl := 'PASSWORD';
  C.Font.Size := 11;
  C.Font.Style := [fsBold];
  C.Font.Color := RGBToColor(148, 163, 184);
  C.TextOut(RightRect.Left, RightRect.Top + 96, PassLbl);

  PassBox := Rect(RightRect.Left, RightRect.Top + 120, RightRect.Right, RightRect.Top + 224);
  C.Brush.Style := bsSolid;
  C.Brush.Color := RGBToColor(20, 26, 40);
  C.Pen.Style := psSolid;
  C.Pen.Color := FAccentColor;
  C.Pen.Width := 2;
  C.RoundRect(PassBox.Left, PassBox.Top, PassBox.Right, PassBox.Bottom, 14, 14);

  PassStr := WebCompanion.Password;
  if Length(PassStr) <= 8 then PassFontSz := 30
  else if Length(PassStr) <= 14 then PassFontSz := 22
  else PassFontSz := 16;

  C.Brush.Style := bsClear;
  C.Font.Size := PassFontSz;
  C.Font.Style := [fsBold];
  C.Font.Color := FAccentColor;
  C.TextOut(
    PassBox.Left + (PassBox.Right - PassBox.Left - C.TextWidth(PassStr)) div 2,
    PassBox.Top + (PassBox.Bottom - PassBox.Top - C.TextHeight(PassStr)) div 2,
    PassStr
  );

  // Permanent-trust info line
  NoteStr := I18n.T('companion.trustedNote');
  if (NoteStr = '') or (NoteStr = 'companion.trustedNote') then
    NoteStr := 'Devices with this password stay trusted permanently';
  C.Font.Size := 11;
  C.Font.Style := [];
  C.Font.Color := RGBToColor(148, 163, 184);
  C.TextOut(RightRect.Left, RightRect.Top + 240, NoteStr);

  // Action buttons
  BtnW := ((RightRect.Right - RightRect.Left) - 16) div 2;
  BtnH := 52;
  BtnY := RightRect.Bottom - BtnH;
  FBtnChangePassRect := Rect(RightRect.Left, BtnY, RightRect.Left + BtnW, BtnY + BtnH);
  FBtnCloseRect := Rect(RightRect.Left + BtnW + 16, BtnY, RightRect.Right, BtnY + BtnH);

  ChangePassLbl := I18n.T('companion.changePassword');
  if (ChangePassLbl = '') or (ChangePassLbl = 'companion.changePassword') then
    ChangePassLbl := 'Change Password';
  CloseLbl := I18n.T('update.btnClose');
  if (CloseLbl = '') or (CloseLbl = 'update.btnClose') then CloseLbl := 'Close';

  DrawBtn(FBtnChangePassRect, ChangePassLbl, FFocusedBtn = 0, True);
  DrawBtn(FBtnCloseRect, CloseLbl, FFocusedBtn = 1, False);
end;

function ShowCompanionQRDialog(AOwner: TComponent; const AAccentHex: string;
  AExternalMode: Boolean): Boolean;
var
  Dlg: TCompanionQRDialog;
begin
  Result := False;
  if not WebCompanion.IsRunning then Exit;
  Dlg := TCompanionQRDialog.CreateDialog(AOwner, AAccentHex, AExternalMode);
  try
    if AExternalMode then
      ShowExternalOverlayModal(Dlg, wlaCenter, Dlg.Width, Dlg.Height)
    else
      ShowModalOverOwner(AOwner, Dlg);
    Result := Dlg.PasswordChanged;
  finally
    Dlg.Free;
  end;
end;

finalization
  FreeAndNil(GWebCompanion);

end.
