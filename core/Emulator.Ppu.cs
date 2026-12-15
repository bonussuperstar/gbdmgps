// core/Emulator.Ppu.cs - GbCgbV9Dev
// PPU per scanline (DMG + SGB + CGB color), HDMA a HBlank i visors Dev VRAM/Tilemap
// Codi creat per Gemini
using System;

namespace GbCgbV9Dev
{
    public partial class Emulator
    {
        // Commutadors de capes PPU (Dev)
        public volatile bool LayerBg = true;
        public volatile bool LayerWin = true;
        public volatile bool LayerObj = true;

        private byte lcdc, stat, scy, scx, ly, lyc, bgp, obp0, obp1, wy, wx;
        private int ppuCycles, ppuMode, winLine, lcdOffFrames;
        private bool prevStatIrq, vblankReached;

        private readonly byte[] bgColorIdx = new byte[160];
        private readonly bool[] bgPriority = new bool[160];
        private readonly bool[] spriteDrawn = new bool[160];
        private readonly int[] lineSprites = new int[10];

        private readonly int[] backBuffer = new int[160 * 144];
        private readonly int[] frontBuffer = new int[160 * 144];
        private readonly int[] prevFrontBuffer = new int[160 * 144];

        // Tons 2-bit post-paleta per a captures VRAM de Super Game Boy (CHR/PCT/PAL/ATTR_TRN)
        private readonly byte[] backLcdShade = new byte[160 * 144];
        private readonly byte[] frontLcdShade = new byte[160 * 144];

        private void ClearAllBuffers()
        {
            int c0 = cgbMode ? unchecked((int)0xFFFFFFFF) : palette[0];
            for (int i = 0; i < backBuffer.Length; i++) backBuffer[i] = c0;
            Array.Clear(backLcdShade, 0, backLcdShade.Length);

            lock (frameLock)
            {
                for (int i = 0; i < frontBuffer.Length; i++)
                    frontBuffer[i] = prevFrontBuffer[i] = c0;
                Array.Clear(frontLcdShade, 0, frontLcdShade.Length);
            }
        }

        private void CommitFrame()
        {
            lock (frameLock)
            {
                Buffer.BlockCopy(frontBuffer, 0, prevFrontBuffer, 0, frontBuffer.Length * 4);
                Buffer.BlockCopy(backBuffer, 0, frontBuffer, 0, backBuffer.Length * 4);
                Buffer.BlockCopy(backLcdShade, 0, frontLcdShade, 0, frontLcdShade.Length);
            }
        }

        public void CopyDisplayBuffer(int[] dst, bool blend)
        {
            lock (frameLock)
            {
                if (sgbMode && sgbMaskMode != 0)
                {
                    if (sgbMaskMode == 1)
                    {
                        Buffer.BlockCopy(sgbFrozenFrame, 0, dst, 0, dst.Length * 4);
                    }
                    else
                    {
                        int fill = (sgbMaskMode == 2)
                            ? unchecked((int)0xFF000000)
                            : ((sgbHasCustomPal && UseSgbPalettes) ? sgbPalArgb[0] : palette[0]);
                        for (int i = 0; i < dst.Length; i++) dst[i] = fill;
                    }
                    return;
                }

                if (!blend)
                {
                    Buffer.BlockCopy(frontBuffer, 0, dst, 0, dst.Length * 4);
                }
                else
                {
                    for (int i = 0; i < dst.Length; i++)
                    {
                        int a = frontBuffer[i], b = prevFrontBuffer[i];
                        dst[i] = unchecked((int)0xFF000000) | ((((a ^ b) & 0x00FEFEFE) >> 1) + (a & b & 0x00FFFFFF));
                    }
                }
            }
        }

        private void UpdateStatIrq()
        {
            if ((lcdc & 0x80) == 0) { prevStatIrq = false; return; }
            bool irq =
                ((stat & 0x40) != 0 && ly == lyc) ||
                ((stat & 0x20) != 0 && ppuMode == 2) ||
                ((stat & 0x10) != 0 && ppuMode == 1) ||
                ((stat & 0x08) != 0 && ppuMode == 0);
            if (irq && !prevStatIrq) ifReg |= 0x02;
            prevStatIrq = irq;
        }

        private void UpdatePpu(int cycles)
        {
            if ((lcdc & 0x80) == 0) return;

            ppuCycles += cycles;
            if (ly < 144)
            {
                if (ppuCycles < 80)
                {
                    if (ppuMode != 2) { ppuMode = 2; UpdateStatIrq(); }
                }
                else if (ppuCycles < 252)
                {
                    if (ppuMode != 3) { ppuMode = 3; UpdateStatIrq(); }
                }
                else if (ppuCycles < 456)
                {
                    if (ppuMode != 0)
                    {
                        ppuMode = 0;
                        RenderScanline();
                        StepHdmaHBlank(); // CGB: transfereix 16 bytes a VRAM per cada HBlank
                        UpdateStatIrq();
                    }
                }
                else
                {
                    ppuCycles -= 456;
                    ly++;
                    if (ly == 144)
                    {
                        ppuMode = 1;
                        ifReg |= 0x01;
                        CommitFrame();
                        OnSgbVBlank();
                        vblankReached = true;
                        UpdateStatIrq();
                    }
                    else
                    {
                        ppuMode = 2;
                        UpdateStatIrq();
                    }
                }
            }
            else if (ppuCycles >= 456)
            {
                ppuCycles -= 456;
                ly++;
                if (ly >= 154) { ly = 0; winLine = 0; ppuMode = 2; }
                UpdateStatIrq();
            }
        }

        private void RenderScanline()
        {
            if (cgbMode) RenderScanlineCgb();
            else RenderScanlineDmg();
        }

        private void RenderScanlineDmg()
        {
            int rowOffset = ly * 160;
            bool bgEnable = (lcdc & 0x01) != 0;
            bool unsignedData = (lcdc & 0x10) != 0;

            if (bgEnable && LayerBg)
            {
                int mapBase = ((lcdc & 0x08) != 0) ? 0x1C00 : 0x1800;
                int y = (ly + scy) & 0xFF;
                int tileRow = (y >> 3) * 32;
                int fineY = y & 7;

                for (int px = 0; px < 160; px++)
                {
                    int x = (px + scx) & 0xFF;
                    byte tileId = vram[mapBase + tileRow + (x >> 3)];
                    int tileAddr = unsignedData ? (tileId * 16) : (0x1000 + ((sbyte)tileId) * 16);
                    int bit = 7 - (x & 7);
                    int colIdx = (((vram[tileAddr + fineY * 2 + 1] >> bit) & 1) << 1) | ((vram[tileAddr + fineY * 2] >> bit) & 1);
                    int shade = (bgp >> (colIdx * 2)) & 3;
                    bgColorIdx[px] = (byte)colIdx;
                    backLcdShade[rowOffset + px] = (byte)shade;
                    backBuffer[rowOffset + px] = GetDmgOrSgbColor(px, ly, shade);
                }
            }
            else
            {
                for (int px = 0; px < 160; px++)
                {
                    bgColorIdx[px] = 0;
                    backLcdShade[rowOffset + px] = 0;
                    backBuffer[rowOffset + px] = GetDmgOrSgbColor(px, ly, 0);
                }
            }

            if (bgEnable && (lcdc & 0x20) != 0 && ly >= wy && wx <= 166)
            {
                if (LayerWin)
                {
                    int winXStart = wx - 7;
                    int mapBase = ((lcdc & 0x40) != 0) ? 0x1C00 : 0x1800;
                    int tileRow = (winLine >> 3) * 32;
                    int fineY = winLine & 7;

                    for (int px = Math.Max(0, winXStart); px < 160; px++)
                    {
                        int x = px - winXStart;
                        byte tileId = vram[mapBase + tileRow + (x >> 3)];
                        int tileAddr = unsignedData ? (tileId * 16) : (0x1000 + ((sbyte)tileId) * 16);
                        int bit = 7 - (x & 7);
                        int colIdx = (((vram[tileAddr + fineY * 2 + 1] >> bit) & 1) << 1) | ((vram[tileAddr + fineY * 2] >> bit) & 1);
                        int shade = (bgp >> (colIdx * 2)) & 3;
                        bgColorIdx[px] = (byte)colIdx;
                        backLcdShade[rowOffset + px] = (byte)shade;
                        backBuffer[rowOffset + px] = GetDmgOrSgbColor(px, ly, shade);
                    }
                }
                winLine++;
            }

            if ((lcdc & 0x02) != 0 && LayerObj)
            {
                int spriteH = ((lcdc & 0x04) != 0) ? 16 : 8;
                int count = 0;
                for (int i = 0; i < 40 && count < 10; i++)
                {
                    int sy = oam[i * 4] - 16;
                    if (ly >= sy && ly < sy + spriteH) lineSprites[count++] = i;
                }

                // DMG ordena prioritat d'sprites per coordenada X (menor X te prioritat)
                for (int i = 1; i < count; i++)
                {
                    int key = lineSprites[i], keyX = oam[key * 4 + 1], j = i - 1;
                    while (j >= 0 && oam[lineSprites[j] * 4 + 1] > keyX) { lineSprites[j + 1] = lineSprites[j]; j--; }
                    lineSprites[j + 1] = key;
                }

                Array.Clear(spriteDrawn, 0, 160);

                for (int s = 0; s < count; s++)
                {
                    int idx = lineSprites[s] * 4, sy = oam[idx] - 16, sx = oam[idx + 1] - 8;
                    byte tile = oam[idx + 2], attr = oam[idx + 3];
                    if (spriteH == 16) tile &= 0xFE;
                    int row = ((attr & 0x40) != 0) ? ((spriteH - 1) - (ly - sy)) : (ly - sy);
                    byte lo = vram[tile * 16 + row * 2], hi = vram[tile * 16 + row * 2 + 1];
                    byte pal = ((attr & 0x10) != 0) ? obp1 : obp0;
                    bool xFlip = (attr & 0x20) != 0, behindBg = (attr & 0x80) != 0;

                    for (int x = 0; x < 8; x++)
                    {
                        int px = sx + x;
                        if (px < 0 || px >= 160 || spriteDrawn[px]) continue;
                        int bit = xFlip ? x : (7 - x);
                        int colIdx = (((hi >> bit) & 1) << 1) | ((lo >> bit) & 1);
                        if (colIdx == 0) continue;
                        spriteDrawn[px] = true;
                        if (!behindBg || bgColorIdx[px] == 0)
                        {
                            int shade = (pal >> (colIdx * 2)) & 3;
                            backLcdShade[rowOffset + px] = (byte)shade;
                            backBuffer[rowOffset + px] = GetDmgOrSgbColor(px, ly, shade);
                        }
                    }
                }
            }
        }

        private void RenderScanlineCgb()
        {
            int rowOffset = ly * 160;
            bool masterPriority = (lcdc & 0x01) != 0; // En CGB no apaga BG/Win, nomes controla prioritat
            bool unsignedData = (lcdc & 0x10) != 0;

            if (LayerBg)
            {
                int mapBase = ((lcdc & 0x08) != 0) ? 0x1C00 : 0x1800;
                int y = (ly + scy) & 0xFF;
                int tileRow = (y >> 3) * 32;
                int fineY = y & 7;

                for (int px = 0; px < 160; px++)
                {
                    int x = (px + scx) & 0xFF;
                    int mapOff = mapBase + tileRow + (x >> 3);
                    byte tileId = vram[mapOff];
                    byte attr = vram[0x2000 + mapOff];

                    int palIdx = attr & 7;
                    int tBank = ((attr & 0x08) != 0) ? 0x2000 : 0;
                    bool xFlip = (attr & 0x20) != 0;
                    bool yFlip = (attr & 0x40) != 0;
                    bool prio = (attr & 0x80) != 0;

                    int fy = yFlip ? (7 - fineY) : fineY;
                    int tileAddr = tBank + (unsignedData ? (tileId * 16) : (0x1000 + ((sbyte)tileId) * 16));
                    int bit = xFlip ? (x & 7) : (7 - (x & 7));
                    int colIdx = (((vram[tileAddr + fy * 2 + 1] >> bit) & 1) << 1) | ((vram[tileAddr + fy * 2] >> bit) & 1);

                    bgColorIdx[px] = (byte)colIdx;
                    bgPriority[px] = prio;
                    backBuffer[rowOffset + px] = bgPalArgb[palIdx * 4 + colIdx];
                }
            }
            else
            {
                int c0 = bgPalArgb[0];
                for (int px = 0; px < 160; px++) { bgColorIdx[px] = 0; bgPriority[px] = false; backBuffer[rowOffset + px] = c0; }
            }

            if ((lcdc & 0x20) != 0 && ly >= wy && wx <= 166)
            {
                if (LayerWin)
                {
                    int winXStart = wx - 7;
                    int mapBase = ((lcdc & 0x40) != 0) ? 0x1C00 : 0x1800;
                    int tileRow = (winLine >> 3) * 32;
                    int fineY = winLine & 7;

                    for (int px = Math.Max(0, winXStart); px < 160; px++)
                    {
                        int x = px - winXStart;
                        int mapOff = mapBase + tileRow + (x >> 3);
                        byte tileId = vram[mapOff];
                        byte attr = vram[0x2000 + mapOff];

                        int palIdx = attr & 7;
                        int tBank = ((attr & 0x08) != 0) ? 0x2000 : 0;
                        bool xFlip = (attr & 0x20) != 0;
                        bool yFlip = (attr & 0x40) != 0;
                        bool prio = (attr & 0x80) != 0;

                        int fy = yFlip ? (7 - fineY) : fineY;
                        int tileAddr = tBank + (unsignedData ? (tileId * 16) : (0x1000 + ((sbyte)tileId) * 16));
                        int bit = xFlip ? (x & 7) : (7 - (x & 7));
                        int colIdx = (((vram[tileAddr + fy * 2 + 1] >> bit) & 1) << 1) | ((vram[tileAddr + fy * 2] >> bit) & 1);

                        bgColorIdx[px] = (byte)colIdx;
                        bgPriority[px] = prio;
                        backBuffer[rowOffset + px] = bgPalArgb[palIdx * 4 + colIdx];
                    }
                }
                winLine++;
            }

            if ((lcdc & 0x02) != 0 && LayerObj)
            {
                int spriteH = ((lcdc & 0x04) != 0) ? 16 : 8;
                int count = 0;

                // En CGB la prioritat d'sprites depen nomes de l'index OAM (sense ordenar per X)
                for (int i = 0; i < 40 && count < 10; i++)
                {
                    int sy = oam[i * 4] - 16;
                    if (ly >= sy && ly < sy + spriteH) lineSprites[count++] = i;
                }

                Array.Clear(spriteDrawn, 0, 160);

                for (int s = 0; s < count; s++)
                {
                    int idx = lineSprites[s] * 4, sy = oam[idx] - 16, sx = oam[idx + 1] - 8;
                    byte tile = oam[idx + 2], attr = oam[idx + 3];
                    if (spriteH == 16) tile &= 0xFE;

                    int palIdx = attr & 7;
                    int tBank = ((attr & 0x08) != 0) ? 0x2000 : 0;
                    bool xFlip = (attr & 0x20) != 0;
                    bool yFlip = (attr & 0x40) != 0;
                    bool behindBg = (attr & 0x80) != 0;

                    int row = yFlip ? ((spriteH - 1) - (ly - sy)) : (ly - sy);
                    int tileAddr = tBank + tile * 16 + row * 2;
                    byte lo = vram[tileAddr], hi = vram[tileAddr + 1];

                    for (int x = 0; x < 8; x++)
                    {
                        int px = sx + x;
                        if (px < 0 || px >= 160 || spriteDrawn[px]) continue;
                        int bit = xFlip ? x : (7 - x);
                        int colIdx = (((hi >> bit) & 1) << 1) | ((lo >> bit) & 1);
                        if (colIdx == 0) continue;

                        spriteDrawn[px] = true;
                        if (!masterPriority || bgColorIdx[px] == 0 || (!bgPriority[px] && !behindBg))
                        {
                            backBuffer[rowOffset + px] = objPalArgb[palIdx * 4 + colIdx];
                        }
                    }
                }
            }
        }

        // ================= VISORS DEV DE VRAM I TILEMAP (DMG + CGB) =================

        public PpuSnapshot GetPpuSnapshot()
        {
            lock (emuLock)
            {
                return new PpuSnapshot
                {
                    Lcdc = lcdc, Stat = stat, Scx = scx, Scy = scy,
                    Ly = ly, Lyc = lyc, Wy = wy, Wx = wx,
                    Bgp = bgp, Obp0 = obp0, Obp1 = obp1,
                    CgbMode = cgbMode, VramBank = vramBank, HdmaActive = hdmaActive
                };
            }
        }

        public void RenderVramTiles(int[] dst128x192, bool applyBgp)
        {
            RenderVramTiles(dst128x192, applyBgp, 0, -1);
        }

        // bank: 0 o 1 (CGB). cgbPalIdx: -1 = paleta neutra/BGP, 0..7 = BG CRAM 0..7
        public void RenderVramTiles(int[] dst128x192, bool applyBgp, int bank, int cgbPalIdx)
        {
            lock (emuLock)
            {
                int vBase = (cgbMode && (bank & 1) == 1) ? 0x2000 : 0;
                bool useCgbPal = cgbMode && cgbPalIdx >= 0 && cgbPalIdx < 8;
                byte pMap = applyBgp ? bgp : (byte)0xE4;

                for (int t = 0; t < 384; t++)
                {
                    int tx = (t & 15) * 8, ty = (t >> 4) * 8;
                    int baseAddr = vBase + t * 16;

                    for (int row = 0; row < 8; row++)
                    {
                        byte lo = vram[baseAddr + row * 2];
                        byte hi = vram[baseAddr + row * 2 + 1];
                        int dstRow = (ty + row) * 128 + tx;
                        for (int col = 0; col < 8; col++)
                        {
                            int bit = 7 - col;
                            int ci = (((hi >> bit) & 1) << 1) | ((lo >> bit) & 1);
                            dst128x192[dstRow + col] = useCgbPal
                                ? bgPalArgb[cgbPalIdx * 4 + ci]
                                : palette[(pMap >> (ci * 2)) & 3];
                        }
                    }
                }
            }
        }

        public void RenderTilemap(int[] dst256x256, int mapMode, int addrMode, out byte oScx, out byte oScy, out ushort oMapBase)
        {
            lock (emuLock)
            {
                bool use9C00 = (mapMode == 2) || (mapMode == 0 && (lcdc & 0x08) != 0);
                bool unsignedData = (addrMode == 1) || (addrMode == 0 && (lcdc & 0x10) != 0);
                int mapBase = use9C00 ? 0x1C00 : 0x1800;
                oMapBase = (ushort)(0x8000 + mapBase);
                oScx = scx;
                oScy = scy;

                for (int ty = 0; ty < 32; ty++)
                {
                    int mapRow = mapBase + ty * 32;
                    for (int tx = 0; tx < 32; tx++)
                    {
                        int mapOff = mapRow + tx;
                        byte tileId = vram[mapOff];
                        int pxBaseX = tx * 8, pxBaseY = ty * 8;

                        if (cgbMode)
                        {
                            byte attr = vram[0x2000 + mapOff];
                            int palIdx = attr & 7;
                            int tBank = ((attr & 0x08) != 0) ? 0x2000 : 0;
                            bool xFlip = (attr & 0x20) != 0;
                            bool yFlip = (attr & 0x40) != 0;
                            int tileAddr = tBank + (unsignedData ? (tileId * 16) : (0x1000 + ((sbyte)tileId) * 16));

                            for (int row = 0; row < 8; row++)
                            {
                                int fy = yFlip ? (7 - row) : row;
                                byte lo = vram[tileAddr + fy * 2];
                                byte hi = vram[tileAddr + fy * 2 + 1];
                                int dstRow = (pxBaseY + row) * 256 + pxBaseX;
                                for (int col = 0; col < 8; col++)
                                {
                                    int bit = xFlip ? col : (7 - col);
                                    int ci = (((hi >> bit) & 1) << 1) | ((lo >> bit) & 1);
                                    dst256x256[dstRow + col] = bgPalArgb[palIdx * 4 + ci];
                                }
                            }
                        }
                        else
                        {
                            int tileAddr = unsignedData ? (tileId * 16) : (0x1000 + ((sbyte)tileId) * 16);
                            for (int row = 0; row < 8; row++)
                            {
                                byte lo = vram[tileAddr + row * 2];
                                byte hi = vram[tileAddr + row * 2 + 1];
                                int dstRow = (pxBaseY + row) * 256 + pxBaseX;
                                for (int col = 0; col < 8; col++)
                                {
                                    int bit = 7 - col;
                                    int ci = (((hi >> bit) & 1) << 1) | ((lo >> bit) & 1);
                                    dst256x256[dstRow + col] = palette[(bgp >> (ci * 2)) & 3];
                                }
                            }
                        }
                    }
                }
            }
        }

        public string GetTilemapHoverInfo(int tx, int ty, int mapMode, int addrMode)
        {
            if (tx < 0 || tx >= 32 || ty < 0 || ty >= 32) return "";
            lock (emuLock)
            {
                bool use9C00 = (mapMode == 2) || (mapMode == 0 && (lcdc & 0x08) != 0);
                bool unsignedData = (addrMode == 1) || (addrMode == 0 && (lcdc & 0x10) != 0);
                int mapOff = (use9C00 ? 0x1C00 : 0x1800) + ty * 32 + tx;
                byte tileId = vram[mapOff];
                int tileAddr = 0x8000 + (unsignedData ? (tileId * 16) : (0x1000 + ((sbyte)tileId) * 16));

                if (cgbMode)
                {
                    byte attr = vram[0x2000 + mapOff];
                    return string.Format(
                        "Tilemap ({0:D2},{1:D2}) Map=${2:X4} Tile=${3:X2} VRAM=${4:X4} [B{5} Pal{6} {7}{8}{9}]",
                        tx, ty, 0x8000 + mapOff, tileId, tileAddr,
                        (attr & 0x08) != 0 ? 1 : 0, attr & 7,
                        (attr & 0x80) != 0 ? "P" : "-",
                        (attr & 0x40) != 0 ? "Y" : "-",
                        (attr & 0x20) != 0 ? "X" : "-");
                }
                return string.Format("Tilemap ({0:D2},{1:D2})  MapAddr=${2:X4}  TileID=${3:X2}  VRAM=${4:X4}",
                    tx, ty, 0x8000 + mapOff, tileId, tileAddr);
            }
        }
    }
}