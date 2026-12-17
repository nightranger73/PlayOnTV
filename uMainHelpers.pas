{ ============================================================================
  uMainHelpers.pas
  Pure 10-foot dashboard rendering primitives (color blending, translucent
  glass rounded bitmaps, outlined text, vector folder icons) and the Bento
  tile grid layout + 2D spatial focus neighbor solver.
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
