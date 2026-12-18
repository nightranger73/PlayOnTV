{ ============================================================================
  uMainHelpers.pas
  Pure 10-foot dashboard rendering primitives (color blending, translucent
  glass rounded bitmaps, outlined text, vector folder & category icons) and
  the Bento tile grid layout + 2D spatial focus neighbor solver.
  ============================================================================ }
unit uMainHelpers;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Graphics, IntfGraphics, GraphType, FPImage,
  uTypes, uInputManager;

type
  TBentoPlacement = record
    Index: Integer;
    Col: Integer;
    Row: Integer;
    ColSpan: Integer;
    RowSpan: Integer;
    IsAddTile: Boolean;
  end;
  TBentoPlacementArray = array of TBentoPlacement;

function BlendRgbColor(aColA, aColB: TColor; aWeightA: Double): TColor;
function CreateTranslucentRoundedBitmap(aW, aH, aRadius: Integer; aCol: TColor; aAlphaPct: Integer): TBitmap;
procedure DrawOutlinedText(aCanvas: TCanvas; aX, aY: Integer; const aText: string; aTextColor: TColor = clWhite);
procedure DrawCategoryIconVector(
  aCanvas: TCanvas;
  const aRect: TRect;
  const aIconId: string;
  aColor: TColor;
  aStrokeW: Integer = 2
);
procedure DrawFolderCategoryIconScaled(
  aCanvas: TCanvas;
  const aIconR: TRect;
  const aIconKey: string;
  aAccentCol: TColor;
  aTabRadius, aBodyRadius, aFontPt: Integer
);
function ComputeBentoLayoutForSizes(
  const aTileSizes: array of string;
  aCols: Integer;
  aIncludeAddTile: Boolean;
  out aTotalRows: Integer
): TBentoPlacementArray;
function FindBentoSpatialNeighbor(
  const Placements: TBentoPlacementArray;
  CurrentIdx: Integer;
  Dir: TNavAction
): Integer;

implementation

function BlendRgbColor(aColA, aColB: TColor; aWeightA: Double): TColor;
var
  R1, G1, B1, R2, G2, B2: Byte;
  W1, W2: Double;
  RR, GG, BB: Integer;
begin
  W1 := aWeightA;
  if W1 < 0.0 then W1 := 0.0
  else if W1 > 1.0 then W1 := 1.0;
  W2 := 1.0 - W1;
  RedGreenBlue(ColorToRGB(aColA), R1, G1, B1);
  RedGreenBlue(ColorToRGB(aColB), R2, G2, B2);
  RR := Round(R1 * W1 + R2 * W2);
  GG := Round(G1 * W1 + G2 * W2);
  BB := Round(B1 * W1 + B2 * W2);
  if RR < 0 then RR := 0 else if RR > 255 then RR := 255;
  if GG < 0 then GG := 0 else if GG > 255 then GG := 255;
  if BB < 0 then BB := 0 else if BB > 255 then BB := 255;
  Result := RGBToColor(Byte(RR), Byte(GG), Byte(BB));
end;

// Generates an alpha-blended rounded rectangle bitmap for translucent UI cards.
// Caller owns the returned TBitmap (returns nil if dimensions are invalid).
function CreateTranslucentRoundedBitmap(aW, aH, aRadius: Integer; aCol: TColor; aAlphaPct: Integer): TBitmap;
var
  Img: TLazIntfImage;
  Desc: TRawImageDescription;
  X, Y, DX, DY, EffRadius, EffAlpha: Integer;
  Inside: Boolean;
  FPCol, TransCol: TFPColor;
  RCol, GCol, BCol: Byte;
begin
  Result := nil;
  if (aW <= 0) or (aH <= 0) then Exit;

  EffRadius := aRadius;
  if EffRadius < 0 then EffRadius := 0;
  EffAlpha := aAlphaPct;
  if EffAlpha < 0 then EffAlpha := 0
  else if EffAlpha > 100 then EffAlpha := 100;

  Result := TBitmap.Create;
  Img := nil;
  try
    try
      Img := TLazIntfImage.Create(0, 0);
      Desc.Init_BPP32_B8G8R8A8_BIO_TTB(aW, aH);
      Img.DataDescription := Desc;
      Img.CreateData;

      RedGreenBlue(ColorToRGB(aCol), RCol, GCol, BCol);
      FPCol.Red := RCol shl 8;
      FPCol.Green := GCol shl 8;
      FPCol.Blue := BCol shl 8;
      FPCol.Alpha := Round((EffAlpha / 100) * $FFFF);
      TransCol.Red := 0;
      TransCol.Green := 0;
      TransCol.Blue := 0;
      TransCol.Alpha := 0;

      for Y := 0 to aH - 1 do
        for X := 0 to aW - 1 do
        begin
          Inside := True;
          if EffRadius > 0 then
          begin
            if (X < EffRadius) and (Y < EffRadius) then
            begin DX := EffRadius - X; DY := EffRadius - Y; Inside := DX * DX + DY * DY <= EffRadius * EffRadius; end
            else if (X >= aW - EffRadius) and (Y < EffRadius) then
            begin DX := X - (aW - 1 - EffRadius); DY := EffRadius - Y; Inside := DX * DX + DY * DY <= EffRadius * EffRadius; end
            else if (X < EffRadius) and (Y >= aH - EffRadius) then
            begin DX := EffRadius - X; DY := Y - (aH - 1 - EffRadius); Inside := DX * DX + DY * DY <= EffRadius * EffRadius; end
            else if (X >= aW - EffRadius) and (Y >= aH - EffRadius) then
            begin DX := X - (aW - 1 - EffRadius); DY := Y - (aH - 1 - EffRadius); Inside := DX * DX + DY * DY <= EffRadius * EffRadius; end;
          end;

          if Inside then Img.Colors[X, Y] := FPCol
          else Img.Colors[X, Y] := TransCol;
        end;

      Result.LoadFromIntfImage(Img);
    finally
      Img.Free;
    end;
  except
    FreeAndNil(Result);
    raise;
  end;
end;

procedure DrawOutlinedText(aCanvas: TCanvas; aX, aY: Integer; const aText: string; aTextColor: TColor = clWhite);
begin
  aCanvas.Brush.Style := bsClear;
  aCanvas.Font.Color := clBlack;
  aCanvas.TextOut(aX - 1, aY, aText);
  aCanvas.TextOut(aX + 1, aY, aText);
  aCanvas.TextOut(aX, aY - 1, aText);
  aCanvas.TextOut(aX, aY + 1, aText);
  aCanvas.TextOut(aX + 1, aY + 1, aText);
  aCanvas.Font.Color := aTextColor;
  aCanvas.TextOut(aX, aY, aText);
end;

procedure DrawCategoryIconVector(aCanvas: TCanvas; const aRect: TRect; const aIconId: string;
  aColor: TColor; aStrokeW: Integer = 2);
var
  Id: string;
  L, T, W, H, Cx, Cy, R, Sw: Integer;
  OldPenCol, OldBrushCol: TColor;
  OldPenW: Integer;
  OldPenStyle: TPenStyle;
  OldBrushStyle: TBrushStyle;
  TriPts: array[0..2] of TPoint;
  StarPts: array[0..9] of TPoint;
  HousePts: array[0..2] of TPoint;

  function PX(Pct: Integer): Integer;
  begin
    Result := L + (W * Pct) div 100;
  end;

  function PY(Pct: Integer): Integer;
  begin
    Result := T + (H * Pct) div 100;
  end;

begin
  W := aRect.Right - aRect.Left;
  H := aRect.Bottom - aRect.Top;
  if (W < 6) or (H < 6) then Exit;
  L := aRect.Left;
  T := aRect.Top;
  Cx := L + W div 2;
  Cy := T + H div 2;
  Sw := aStrokeW;
  if Sw < 1 then Sw := 1;

  OldPenCol := aCanvas.Pen.Color;
  OldPenW := aCanvas.Pen.Width;
  OldPenStyle := aCanvas.Pen.Style;
  OldBrushCol := aCanvas.Brush.Color;
  OldBrushStyle := aCanvas.Brush.Style;
  try
    aCanvas.Pen.Color := aColor;
    aCanvas.Pen.Width := Sw;
    aCanvas.Pen.Style := psSolid;
    aCanvas.Brush.Style := bsClear;
    aCanvas.Brush.Color := aColor;

    Id := LowerCase(Trim(aIconId));

    if Id = 'streaming' then
    begin
      // TV screen + play triangle + stand
      aCanvas.RoundRect(PX(8), PY(14), PX(92), PY(74), 4, 4);
      aCanvas.MoveTo(PX(34), PY(88)); aCanvas.LineTo(PX(66), PY(88));
      aCanvas.MoveTo(Cx, PY(74)); aCanvas.LineTo(Cx, PY(88));
      TriPts[0] := Point(PX(42), PY(30));
      TriPts[1] := Point(PX(42), PY(58));
      TriPts[2] := Point(PX(65), PY(44));
      aCanvas.Brush.Style := bsSolid;
      aCanvas.Polygon(TriPts);
    end
    else if Id = 'games' then
    begin
      // Gamepad body + D-pad + action dots
      aCanvas.RoundRect(PX(8), PY(24), PX(92), PY(76), 10, 10);
      aCanvas.MoveTo(PX(26), PY(40)); aCanvas.LineTo(PX(26), PY(60));
      aCanvas.MoveTo(PX(16), PY(50)); aCanvas.LineTo(PX(36), PY(50));
      aCanvas.Brush.Style := bsSolid;
      aCanvas.Ellipse(PX(64), PY(38), PX(74), PY(48));
      aCanvas.Ellipse(PX(74), PY(50), PX(84), PY(60));
    end
    else if Id = 'apps' then
    begin
      // 2x2 Bento squares
      aCanvas.RoundRect(PX(12), PY(12), PX(45), PY(45), 3, 3);
      aCanvas.RoundRect(PX(55), PY(12), PX(88), PY(45), 3, 3);
      aCanvas.RoundRect(PX(12), PY(55), PX(45), PY(88), 3, 3);
      aCanvas.RoundRect(PX(55), PY(55), PX(88), PY(88), 3, 3);
    end
    else if Id = 'social' then
    begin
      // Two people / chat silhouette
      aCanvas.Ellipse(PX(24), PY(18), PX(52), PY(46));
      aCanvas.RoundRect(PX(12), PY(52), PX(64), PY(84), 8, 8);
      aCanvas.Ellipse(PX(58), PY(24), PX(80), PY(46));
      aCanvas.MoveTo(PX(68), PY(54)); aCanvas.LineTo(PX(88), PY(54));
      aCanvas.LineTo(PX(88), PY(78));
    end
    else if Id = 'movies' then
    begin
      // Film strip frame with sprocket holes
      aCanvas.RoundRect(PX(10), PY(16), PX(90), PY(84), 3, 3);
      aCanvas.MoveTo(PX(28), PY(16)); aCanvas.LineTo(PX(28), PY(84));
      aCanvas.MoveTo(PX(72), PY(16)); aCanvas.LineTo(PX(72), PY(84));
      aCanvas.MoveTo(PX(10), PY(38)); aCanvas.LineTo(PX(28), PY(38));
      aCanvas.MoveTo(PX(10), PY(62)); aCanvas.LineTo(PX(28), PY(62));
      aCanvas.MoveTo(PX(72), PY(38)); aCanvas.LineTo(PX(90), PY(38));
      aCanvas.MoveTo(PX(72), PY(62)); aCanvas.LineTo(PX(90), PY(62));
    end
    else if Id = 'series' then
    begin
      // Clapperboard
      aCanvas.RoundRect(PX(12), PY(32), PX(88), PY(86), 4, 4);
      aCanvas.MoveTo(PX(12), PY(32)); aCanvas.LineTo(PX(86), PY(16));
      aCanvas.MoveTo(PX(32), PY(28)); aCanvas.LineTo(PX(42), PY(46));
      aCanvas.MoveTo(PX(58), PY(22)); aCanvas.LineTo(PX(68), PY(40));
    end
    else if Id = 'music' then
    begin
      // Beamed eighth notes
      aCanvas.MoveTo(PX(34), PY(72)); aCanvas.LineTo(PX(34), PY(22));
      aCanvas.LineTo(PX(80), PY(14)); aCanvas.LineTo(PX(80), PY(64));
      aCanvas.Brush.Style := bsSolid;
      aCanvas.Ellipse(PX(18), PY(64), PX(38), PY(84));
      aCanvas.Ellipse(PX(64), PY(56), PX(84), PY(76));
    end
    else if Id = 'retro' then
    begin
      // Arcade joystick
      aCanvas.RoundRect(PX(14), PY(64), PX(86), PY(88), 5, 5);
      aCanvas.MoveTo(Cx, PY(64)); aCanvas.LineTo(Cx, PY(34));
      aCanvas.Brush.Style := bsSolid;
      aCanvas.Ellipse(PX(34), PY(12), PX(66), PY(42));
    end
    else if Id = 'sports' then
    begin
      // Trophy cup
      aCanvas.RoundRect(PX(26), PY(14), PX(74), PY(58), 8, 8);
      aCanvas.MoveTo(PX(26), PY(24)); aCanvas.LineTo(PX(12), PY(24)); aCanvas.LineTo(PX(12), PY(42)); aCanvas.LineTo(PX(26), PY(42));
      aCanvas.MoveTo(PX(74), PY(24)); aCanvas.LineTo(PX(88), PY(24)); aCanvas.LineTo(PX(88), PY(42)); aCanvas.LineTo(PX(74), PY(42));
      aCanvas.MoveTo(Cx, PY(58)); aCanvas.LineTo(Cx, PY(82));
      aCanvas.MoveTo(PX(30), PY(84)); aCanvas.LineTo(PX(70), PY(84));
    end
    else if Id = 'kids' then
    begin
      // Smiling face
      aCanvas.Ellipse(PX(12), PY(12), PX(88), PY(88));
      aCanvas.Brush.Style := bsSolid;
      aCanvas.Ellipse(PX(32), PY(36), PX(42), PY(46));
      aCanvas.Ellipse(PX(58), PY(36), PX(68), PY(46));
      aCanvas.Brush.Style := bsClear;
      aCanvas.MoveTo(PX(34), PY(60)); aCanvas.LineTo(Cx, PY(68)); aCanvas.LineTo(PX(66), PY(60));
    end
    else if Id = 'favorites' then
    begin
      // 5-point star
      StarPts[0] := Point(PX(50), PY(10));
      StarPts[1] := Point(PX(62), PY(36));
      StarPts[2] := Point(PX(90), PY(40));
      StarPts[3] := Point(PX(70), PY(60));
      StarPts[4] := Point(PX(75), PY(88));
      StarPts[5] := Point(PX(50), PY(74));
      StarPts[6] := Point(PX(25), PY(88));
      StarPts[7] := Point(PX(30), PY(60));
      StarPts[8] := Point(PX(10), PY(40));
      StarPts[9] := Point(PX(38), PY(36));
      aCanvas.Polygon(StarPts);
    end
    else if Id = 'cloud' then
    begin
      // Cloud outline
      aCanvas.RoundRect(PX(12), PY(44), PX(88), PY(78), 12, 12);
      aCanvas.Ellipse(PX(26), PY(22), PX(64), PY(60));
      aCanvas.Ellipse(PX(50), PY(30), PX(78), PY(62));
    end
    else if Id = 'photos' then
    begin
      // Camera body + lens
      aCanvas.RoundRect(PX(10), PY(26), PX(90), PY(82), 5, 5);
      aCanvas.MoveTo(PX(34), PY(26)); aCanvas.LineTo(PX(40), PY(14));
      aCanvas.LineTo(PX(60), PY(14)); aCanvas.LineTo(PX(66), PY(26));
      aCanvas.Ellipse(PX(34), PY(38), PX(66), PY(70));
    end
    else if Id = 'news' then
    begin
      // Newspaper sheet + lines
      aCanvas.RoundRect(PX(12), PY(14), PX(88), PY(86), 4, 4);
      aCanvas.RoundRect(PX(22), PY(24), PX(50), PY(48), 2, 2);
      aCanvas.MoveTo(PX(58), PY(28)); aCanvas.LineTo(PX(78), PY(28));
      aCanvas.MoveTo(PX(58), PY(42)); aCanvas.LineTo(PX(78), PY(42));
      aCanvas.MoveTo(PX(22), PY(62)); aCanvas.LineTo(PX(78), PY(62));
      aCanvas.MoveTo(PX(22), PY(74)); aCanvas.LineTo(PX(66), PY(74));
    end
    else if Id = 'smarthome' then
    begin
      // House roof + base
      HousePts[0] := Point(PX(12), PY(48));
      HousePts[1] := Point(Cx, PY(14));
      HousePts[2] := Point(PX(88), PY(48));
      aCanvas.Polyline(HousePts);
      aCanvas.RoundRect(PX(22), PY(46), PX(78), PY(86), 3, 3);
      aCanvas.RoundRect(PX(42), PY(60), PX(58), PY(86), 2, 2);
    end
    else if Id = 'web' then
    begin
      // Globe with meridian & equator
      aCanvas.Ellipse(PX(12), PY(12), PX(88), PY(88));
      aCanvas.Ellipse(PX(32), PY(12), PX(68), PY(88));
      aCanvas.MoveTo(PX(12), Cy); aCanvas.LineTo(PX(88), Cy);
    end
    else if Id = 'tools' then
    begin
      // Wrench / gear cross
      R := W div 5;
      if R < 3 then R := 3;
      aCanvas.MoveTo(PX(20), PY(80)); aCanvas.LineTo(PX(72), PY(28));
      aCanvas.Ellipse(PX(62) - R, PY(22) - R div 2, PX(62) + R + 4, PY(22) + R + 4);
      aCanvas.MoveTo(PX(24), PY(24)); aCanvas.LineTo(PX(76), PY(76));
    end
    else
    begin
      // Default: crisp folder outline
      aCanvas.RoundRect(PX(12), PY(28), PX(88), PY(82), 4, 4);
      aCanvas.MoveTo(PX(12), PY(32)); aCanvas.LineTo(PX(12), PY(18));
      aCanvas.LineTo(PX(44), PY(18)); aCanvas.LineTo(PX(52), PY(28));
    end;
  finally
    aCanvas.Pen.Color := OldPenCol;
    aCanvas.Pen.Width := OldPenW;
    aCanvas.Pen.Style := OldPenStyle;
    aCanvas.Brush.Color := OldBrushCol;
    aCanvas.Brush.Style := OldBrushStyle;
  end;
end;

procedure DrawFolderCategoryIconScaled(aCanvas: TCanvas; const aIconR: TRect; const aIconKey: string; aAccentCol: TColor; aTabRadius, aBodyRadius, aFontPt: Integer);
var
  TabR, BodyR: TRect;
  TagGlyph: string;
  IconW, PadX: Integer;
begin
  IconW := aIconR.Right - aIconR.Left;
  PadX := (IconW * 9) div 100;
  if PadX < 6 then PadX := 6;
  TabR := Rect(aIconR.Left + PadX, aIconR.Top + (IconW * 12) div 100, aIconR.Left + (IconW * 45) div 100, aIconR.Top + (IconW * 30) div 100);
  BodyR := Rect(aIconR.Left + PadX, aIconR.Top + (IconW * 22) div 100, aIconR.Right - PadX, aIconR.Bottom - PadX);

  aCanvas.Brush.Style := bsSolid;
  aCanvas.Brush.Color := aAccentCol;
  aCanvas.Pen.Style := psClear;
  aCanvas.RoundRect(TabR, aTabRadius, aTabRadius);
  aCanvas.RoundRect(BodyR, aBodyRadius, aBodyRadius);
  aCanvas.Pen.Style := psSolid;

  TagGlyph := 'DIR';
  if Pos('movies', aIconKey) > 0 then TagGlyph := 'MOVIE'
  else if Pos('series', aIconKey) > 0 then TagGlyph := 'TV'
  else if Pos('games', aIconKey) > 0 then TagGlyph := 'GAME'
  else if Pos('retro', aIconKey) > 0 then TagGlyph := 'EMU'
  else if Pos('music', aIconKey) > 0 then TagGlyph := 'MUS'
  else if Pos('sports', aIconKey) > 0 then TagGlyph := 'SPRT'
  else if Pos('kids', aIconKey) > 0 then TagGlyph := 'KIDS'
  else if Pos('social', aIconKey) > 0 then TagGlyph := 'CHAT'
  else if Pos('news', aIconKey) > 0 then TagGlyph := 'NEWS'
  else if Pos('photos', aIconKey) > 0 then TagGlyph := 'PHOTO'
  else if Pos('tools', aIconKey) > 0 then TagGlyph := 'TOOL';

  aCanvas.Font.Size := aFontPt;
  aCanvas.Font.Style := [fsBold];
  DrawOutlinedText(
    aCanvas,
    BodyR.Left + ((BodyR.Right - BodyR.Left) - aCanvas.TextWidth(TagGlyph)) div 2,
    BodyR.Top + ((BodyR.Bottom - BodyR.Top) - aCanvas.TextHeight(TagGlyph)) div 2,
    TagGlyph,
    clWhite
  );
end;

function ComputeBentoLayoutForSizes(
  const aTileSizes: array of string;
  aCols: Integer;
  aIncludeAddTile: Boolean;
  out aTotalRows: Integer
): TBentoPlacementArray;
var
  Occupied: array of array of Boolean;
  TotalItems, TotalCount, I, C, R, CS, RS, DR, DC, NeedRows, OldLen, RowIdx: Integer;
  Fits, Placed: Boolean;

  procedure EnsureGridRows(CountNeeded: Integer);
  var
    K, J: Integer;
  begin
    if CountNeeded <= Length(Occupied) then Exit;
    OldLen := Length(Occupied);
    SetLength(Occupied, CountNeeded);
    for K := OldLen to CountNeeded - 1 do
    begin
      SetLength(Occupied[K], aCols);
      for J := 0 to aCols - 1 do
        Occupied[K][J] := False;
    end;
  end;

begin
  if aCols < 1 then aCols := 1;
  TotalItems := Length(aTileSizes);
  if aIncludeAddTile then
    TotalCount := TotalItems + 1
  else
    TotalCount := TotalItems;

  if TotalCount <= 0 then
  begin
    SetLength(Result, 0);
    aTotalRows := 1;
    Exit;
  end;

  SetLength(Result, TotalCount);
  SetLength(Occupied, 0);
  aTotalRows := 1;

  for I := 0 to TotalCount - 1 do
  begin
    if I < TotalItems then
    begin
      GetTileSpan(aTileSizes[I], CS, RS);
      if CS > aCols then CS := aCols;
    end
    else
    begin
      CS := 1;
      RS := 1;
    end;

    Placed := False;
    R := 0;
    while not Placed do
    begin
      NeedRows := R + RS;
      EnsureGridRows(NeedRows);
      for C := 0 to aCols - CS do
      begin
        Fits := True;
        for DR := 0 to RS - 1 do
        begin
          for DC := 0 to CS - 1 do
          begin
            if Occupied[R + DR][C + DC] then
            begin
              Fits := False;
              Break;
            end;
          end;
          if not Fits then Break;
        end;

        if Fits then
        begin
          for DR := 0 to RS - 1 do
            for DC := 0 to CS - 1 do
              Occupied[R + DR][C + DC] := True;

          Result[I].Index := I;
          Result[I].Col := C;
          Result[I].Row := R;
          Result[I].ColSpan := CS;
          Result[I].RowSpan := RS;
          Result[I].IsAddTile := aIncludeAddTile and (I = TotalItems);
          RowIdx := R + RS;
          if RowIdx > aTotalRows then aTotalRows := RowIdx;
          Placed := True;
          Break;
        end;
      end;
      if not Placed then Inc(R);
    end;
  end;
end;

function FindBentoSpatialNeighbor(const Placements: TBentoPlacementArray;
  CurrentIdx: Integer; Dir: TNavAction): Integer;
var
  Cur, Cand: TBentoPlacement;
  I, BestIdx: Integer;
  CurCx, CurCy, CandCx, CandCy, PrimaryDist, SecondaryDist, Score, BestScore: Double;
  HasOverlap: Boolean;
begin
  Result := CurrentIdx;
  if Length(Placements) = 0 then
  begin
    if Dir = naUp then Exit(-1);
    Exit;
  end;
  if (CurrentIdx < 0) or (CurrentIdx > High(Placements)) then Exit;
  Cur := Placements[CurrentIdx];

  if (Dir = naUp) and (Cur.Row = 0) then
    Exit(-1);

  CurCx := Cur.Col + Cur.ColSpan * 0.5;
  CurCy := Cur.Row + Cur.RowSpan * 0.5;
  BestIdx := CurrentIdx;
  BestScore := 1.0e18;

  for I := 0 to High(Placements) do
  begin
    if I = CurrentIdx then Continue;
    Cand := Placements[I];
    CandCx := Cand.Col + Cand.ColSpan * 0.5;
    CandCy := Cand.Row + Cand.RowSpan * 0.5;

    case Dir of
      naRight:
        begin
          if Cand.Col < Cur.Col + Cur.ColSpan then Continue;
          PrimaryDist := Cand.Col - (Cur.Col + Cur.ColSpan);
          SecondaryDist := Abs(CandCy - CurCy);
          HasOverlap := (Cand.Row < Cur.Row + Cur.RowSpan) and (Cand.Row + Cand.RowSpan > Cur.Row);
        end;
      naLeft:
        begin
          if Cand.Col + Cand.ColSpan > Cur.Col then Continue;
          PrimaryDist := Cur.Col - (Cand.Col + Cand.ColSpan);
          SecondaryDist := Abs(CandCy - CurCy);
          HasOverlap := (Cand.Row < Cur.Row + Cur.RowSpan) and (Cand.Row + Cand.RowSpan > Cur.Row);
        end;
      naDown:
        begin
          if Cand.Row < Cur.Row + Cur.RowSpan then Continue;
          PrimaryDist := Cand.Row - (Cur.Row + Cur.RowSpan);
          SecondaryDist := Abs(CandCx - CurCx);
          HasOverlap := (Cand.Col < Cur.Col + Cur.ColSpan) and (Cand.Col + Cand.ColSpan > Cur.Col);
        end;
      naUp:
        begin
          if Cand.Row + Cand.RowSpan > Cur.Row then Continue;
          PrimaryDist := Cur.Row - (Cand.Row + Cand.RowSpan);
          SecondaryDist := Abs(CandCx - CurCx);
          HasOverlap := (Cand.Col < Cur.Col + Cur.ColSpan) and (Cand.Col + Cand.ColSpan > Cur.Col);
        end;
      else
        Continue;
    end;

    if HasOverlap then
      Score := PrimaryDist * 10.0 + SecondaryDist * 2.0
    else
      Score := 1000.0 + PrimaryDist * 10.0 + SecondaryDist * 5.0;

    if Score < BestScore then
    begin
      BestScore := Score;
      BestIdx := I;
    end;
  end;

  Result := BestIdx;
end;

end.
