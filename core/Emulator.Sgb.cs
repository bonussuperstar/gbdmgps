// core/Emulator.Sgb.cs - GbCgbV9Dev
// Subsistema Super Game Boy: protocol P1 (0xFF00), marcs 256x224, MASK_EN, paletes i diagnostic
// Codi creat per Gemini
using System;
using System.Collections.Generic;
using System.Text;

namespace GbCgbV9Dev
{
    public partial class Emulator
    {
        // Opcions configurables des de la UI
        public volatile bool ShowSgbBorder = true;
        public volatile bool UseSgbPalettes = true;

        private bool cartSupportsSgb = false;
        private bool sgbMode = false;
        private bool sgbHasBorder = false;
        private bool sgbHasCustomPal = false;

        // Recepcio de paquets via 0xFF00 (P14=0 -> bit 0, P15=0 -> bit 1, 0x00 -> RESET)
        private byte sgbPrevP1 = 0x30;
        private bool sgbTransferActive = false;
        private int sgbBitIdx = 0;
        private readonly byte[] sgbPkt = new byte[16];
        private readonly byte[] sgbCmdBuf = new byte[112]; // Fins a 7 paquets x 16 bytes
        private int sgbCurPkt = 0;
        private int sgbTotalPkts = 0;

        // Comptadors i registre de diagnostic
        private int sgbResetCount = 0;
        private int sgbPktCount = 0;
        private int sgbCmdCount = 0;
        private int sgbVramTrnCount = 0;
        private readonly List<string> sgbDiagLog = new List<string>();

        // Transferencia VRAM diferida fins al seguent VBlank complet
        private int sgbPendingTrnCmd = 0;
        private byte sgbPendingTrnArg = 0;
        private int sgbPendingTrnFrames = 0;

        // MLT_REQ (deteccio SGB i multijugador)
        private int sgbPlayerCount = 1;
        private int sgbCurPlayer = 0;

        // MASK_EN (0=normal, 1=congelat, 2=negre, 3=color 0)
        private int sgbMaskMode = 0;
        private readonly int[] sgbFrozenFrame = new int[160 * 144];

        // Dades del marc SGB (256x224: 256 tiles 4bpp + mapa 32x28 + 4 paletes de 16 colors)
        private readonly byte[] sgbBorderTiles = new byte[8192];
        private readonly byte[] sgbBorderMap = new byte[1792];
        private readonly byte[] sgbBorderPalRam = new byte[128];
        private readonly int[] sgbBorderPalArgb = new int[64];
        private readonly int[] sgbBorderArgb = new int[256 * 224];

        // Paletes de joc SGB (4 paletes x 4 colors) + 512 paletes PAL_TRN + 45 ATFs
        private readonly ushort[] sgbPalRgb555 = new ushort[16];
        private readonly int[] sgbPalArgb = new int[16];
        private readonly byte[] sgbPalData = new byte[4096];
        private readonly byte[] sgbAtfData = new byte[4050];
        private readonly byte[] sgbAttrMap = new byte[20 * 18];

        public bool IsSgbMode { get { return sgbMode; } }
        public bool HasSgbBorder { get { return sgbMode && sgbHasBorder; } }
        public bool IsSgbBorderVisible { get { return sgbMode && sgbHasBorder && ShowSgbBorder; } }

        private void ResetSgbHardware()
        {
            sgbMode = (!cgbMode && cartSupportsSgb);
            sgbHasBorder = false;
            sgbHasCustomPal = false;

            sgbPrevP1 = 0x30;
            sgbTransferActive = false;
            sgbBitIdx = 0;
            sgbCurPkt = 0;
            sgbTotalPkts = 0;

            sgbResetCount = 0;
            sgbPktCount = 0;
            sgbCmdCount = 0;
            sgbVramTrnCount = 0;
            sgbDiagLog.Clear();

            sgbPendingTrnCmd = 0;
            sgbPendingTrnArg = 0;
            sgbPendingTrnFrames = 0;

            sgbPlayerCount = 1;
            sgbCurPlayer = 0;
            sgbMaskMode = 0;

            Array.Clear(sgbPkt, 0, sgbPkt.Length);
            Array.Clear(sgbCmdBuf, 0, sgbCmdBuf.Length);
            Array.Clear(sgbFrozenFrame, 0, sgbFrozenFrame.Length);
            Array.Clear(sgbBorderTiles, 0, sgbBorderTiles.Length);
            Array.Clear(sgbBorderMap, 0, sgbBorderMap.Length);
            Array.Clear(sgbBorderPalRam, 0, sgbBorderPalRam.Length);
            Array.Clear(sgbBorderPalArgb, 0, sgbBorderPalArgb.Length);
            lock (frameLock) { Array.Clear(sgbBorderArgb, 0, sgbBorderArgb.Length); }
            Array.Clear(sgbPalRgb555, 0, sgbPalRgb555.Length);
            Array.Clear(sgbPalData, 0, sgbPalData.Length);
            Array.Clear(sgbAtfData, 0, sgbAtfData.Length);
            Array.Clear(sgbAttrMap, 0, sgbAttrMap.Length);

            for (int p = 0; p < 4; p++)
                for (int c = 0; c < 4; c++)
                    sgbPalArgb[p * 4 + c] = palette[c];
        }

        private void RebuildSgbColorCaches()
        {
            if (sgbHasCustomPal)
            {
                for (int i = 0; i < 16; i++)
                    sgbPalArgb[i] = Rgb555ToArgb(sgbPalRgb555[i], CgbColorCorrection);
            }
            if (sgbHasBorder)
            {
                RebuildSgbBorder();
            }
        }

        private int GetDmgOrSgbColor(int px, int py, int shade)
        {
            if (sgbMode && UseSgbPalettes && sgbHasCustomPal)
            {
                int palId = sgbAttrMap[(py >> 3) * 20 + (px >> 3)] & 3;
                return sgbPalArgb[palId * 4 + (shade & 3)];
            }
            return palette[shade & 3];
        }

        // ================= PROTOCOL DE PAQUETS VIA 0xFF00 =================

        private byte ReadSgbJoypadId()
        {
            if (sgbPlayerCount <= 1) return 0xFF;
            return (byte)(0xF0 | ((0x0F - sgbCurPlayer) & 0x0F));
        }

        private void WriteSgbJoypad(byte val)
        {
            byte sel = (byte)(val & 0x30);
            if (sel == sgbPrevP1) return;
            byte prev = sgbPrevP1;
            sgbPrevP1 = sel;

            if (sel == 0x00)
            {
                // Pols RESET (P14=LOW, P15=LOW): inicia un paquet de 16 bytes
                sgbResetCount++;
                sgbTransferActive = true;
                sgbBitIdx = 0;
                Array.Clear(sgbPkt, 0, 16);
                return;
            }

            if (sgbTransferActive)
            {
                if (sel == 0x30) return; // Separador IDLE entre polsos

                int bitVal = (sel == 0x10) ? 1 : 0; // 0x10 -> P15=LOW (1), 0x20 -> P14=LOW (0)
                if (sgbBitIdx < 128)
                {
                    if (bitVal != 0) sgbPkt[sgbBitIdx >> 3] |= (byte)(1 << (sgbBitIdx & 7));
                    sgbBitIdx++;
                }
                else
                {
                    // Bit 129: Stop bit -> tanca el paquet actual
                    sgbTransferActive = false;
                    sgbPktCount++;

                    if (sgbCurPkt == 0)
                    {
                        sgbTotalPkts = sgbPkt[0] & 7;
                        if (sgbTotalPkts == 0) sgbTotalPkts = 1;
                    }

                    if (sgbCurPkt < 7)
                        Buffer.BlockCopy(sgbPkt, 0, sgbCmdBuf, sgbCurPkt * 16, 16);

                    sgbCurPkt++;
                    if (sgbCurPkt >= sgbTotalPkts)
                    {
                        ExecuteSgbCommand();
                        sgbCurPkt = 0;
                        sgbTotalPkts = 0;
                    }
                }
                return;
            }

            // Flanc ascendent de P15 (0 -> 1, tant 0x10->0x20 com 0x10->0x30) rota l'ID de jugador
            if (sgbPlayerCount > 1 && (prev & 0x20) == 0 && (sel & 0x20) != 0)
            {
                sgbCurPlayer = (sgbCurPlayer + 1) % sgbPlayerCount;
            }
        }

        // ================= TRANSFERENCIES VRAM DIFERIDES A VBLANK =================

        private void QueueSgbVramTransfer(int cmd, byte arg)
        {
            if (sgbPendingTrnCmd != 0) CompleteSgbVramTransfer();
            sgbPendingTrnCmd = cmd;
            sgbPendingTrnArg = arg;
            sgbPendingTrnFrames = ((lcdc & 0x80) == 0 || ly == 0 || ly >= 144) ? 1 : 2;
        }

        private void OnSgbVBlank()
        {
            if (!sgbMode || sgbPendingTrnCmd == 0) return;
            if (--sgbPendingTrnFrames <= 0)
            {
                CompleteSgbVramTransfer();
            }
        }

        private void CompleteSgbVramTransfer()
        {
            int cmd = sgbPendingTrnCmd;
            byte arg = sgbPendingTrnArg;
            sgbPendingTrnCmd = 0;
            sgbPendingTrnArg = 0;
            sgbPendingTrnFrames = 0;

            byte[] data = CaptureSgbVramTransfer();
            sgbVramTrnCount++;
            int nz = 0;
            for (int i = 0; i < data.Length; i++) if (data[i] != 0) nz++;
            AppendSgbLog(string.Format("  -> VRAM_TRN cmd=${0:X2} arg=${1:X2} nonZero={2}/4096 (LY={3})", cmd, arg, nz, ly));

            switch (cmd)
            {
                case 0x0B: // PAL_TRN
                    Buffer.BlockCopy(data, 0, sgbPalData, 0, 4096);
                    break;
                case 0x13: // CHR_TRN (tiles del marc)
                    if ((arg & 2) == 0)
                    {
                        int dstOff = ((arg & 1) != 0) ? 4096 : 0;
                        Buffer.BlockCopy(data, 0, sgbBorderTiles, dstOff, 4096);
                        if (sgbHasBorder) RebuildSgbBorder();
                    }
                    break;
                case 0x14: // PCT_TRN (tilemap 32x28 + 4 paletes del marc)
                    Buffer.BlockCopy(data, 0, sgbBorderMap, 0, 1792);
                    Buffer.BlockCopy(data, 0x800, sgbBorderPalRam, 0, 128);
                    sgbHasBorder = true;
                    RebuildSgbBorder();
                    break;
                case 0x15: // ATTR_TRN (45 ATFs)
                    Buffer.BlockCopy(data, 0, sgbAtfData, 0, 4050);
                    break;
            }
        }

        // Captura 4096 bytes (256 tiles 8x8 en 2bpp) de la pantalla GB actual (post-BGP)
        private byte[] CaptureSgbVramTransfer()
        {
            byte[] buf = new byte[4096];
            byte[] snap = new byte[160 * 144];
            lock (frameLock) { Buffer.BlockCopy(frontLcdShade, 0, snap, 0, snap.Length); }

            for (int tile = 0; tile < 256; tile++)
            {
                int tx = (tile % 20) * 8;
                int ty = (tile / 20) * 8;
                int dst = tile * 16;

                for (int row = 0; row < 8; row++)
                {
                    int y = ty + row;
                    if (y >= 144) break;
                    byte lo = 0, hi = 0;
                    int rowOff = y * 160 + tx;

                    for (int col = 0; col < 8; col++)
                    {
                        byte shade = snap[rowOff + col];
                        int bit = 7 - col;
                        if ((shade & 1) != 0) lo |= (byte)(1 << bit);
                        if ((shade & 2) != 0) hi |= (byte)(1 << bit);
                    }
                    buf[dst + row * 2] = lo;
                    buf[dst + row * 2 + 1] = hi;
                }
            }
            return buf;
        }

        private void ExecuteSgbCommand()
        {
            int cmd = (sgbCmdBuf[0] >> 3) & 0x1F;
            sgbCmdCount++;
            LogSgbCmd(cmd);

            switch (cmd)
            {
                case 0x00: ApplySgbPalPair(0, 1); break; // PAL01
                case 0x01: ApplySgbPalPair(2, 3); break; // PAL23
                case 0x02: ApplySgbPalPair(0, 3); break; // PAL03
                case 0x03: ApplySgbPalPair(1, 2); break; // PAL12
                case 0x04: ApplySgbAttrBlk(); break;     // ATTR_BLK
                case 0x05: ApplySgbAttrLin(); break;     // ATTR_LIN
                case 0x06: ApplySgbAttrDiv(); break;     // ATTR_DIV
                case 0x07: ApplySgbAttrChr(); break;     // ATTR_CHR
                case 0x0A: ApplySgbPalSet(); break;      // PAL_SET
                case 0x0B:                               // PAL_TRN
                case 0x13:                               // CHR_TRN
                case 0x14:                               // PCT_TRN
                case 0x15:                               // ATTR_TRN
                    QueueSgbVramTransfer(cmd, sgbCmdBuf[1]);
                    break;
                case 0x11:                               // MLT_REQ
                {
                    int req = sgbCmdBuf[1] & 3;
                    sgbPlayerCount = (req == 3) ? 4 : ((req == 1) ? 2 : 1);
                    sgbCurPlayer = 0;
                    break;
                }
                case 0x16:                               // ATTR_SET
                {
                    ApplySgbAtf(sgbCmdBuf[1] & 0x3F);
                    if ((sgbCmdBuf[1] & 0x40) != 0) sgbMaskMode = 0;
                    break;
                }
                case 0x17:                               // MASK_EN
                {
                    int nextMask = sgbCmdBuf[1] & 3;
                    if (nextMask == 1 && sgbMaskMode != 1)
                    {
                        lock (frameLock) { Buffer.BlockCopy(frontBuffer, 0, sgbFrozenFrame, 0, sgbFrozenFrame.Length * 4); }
                    }
                    sgbMaskMode = nextMask;
                    break;
                }
            }
        }

        // ================= PALETES I ATRIBUTS DE JOC SGB =================

        private void ApplySgbPalPair(int palA, int palB)
        {
            ushort c0 = (ushort)(sgbCmdBuf[1] | (sgbCmdBuf[2] << 8));
            for (int p = 0; p < 4; p++) sgbPalRgb555[p * 4] = c0;

            for (int i = 0; i < 3; i++)
            {
                sgbPalRgb555[palA * 4 + 1 + i] = (ushort)(sgbCmdBuf[3 + i * 2] | (sgbCmdBuf[4 + i * 2] << 8));
                sgbPalRgb555[palB * 4 + 1 + i] = (ushort)(sgbCmdBuf[9 + i * 2] | (sgbCmdBuf[10 + i * 2] << 8));
            }
            sgbHasCustomPal = true;
            for (int i = 0; i < 16; i++) sgbPalArgb[i] = Rgb555ToArgb(sgbPalRgb555[i], CgbColorCorrection);
        }

        private void ApplySgbPalSet()
        {
            for (int p = 0; p < 4; p++)
            {
                int idx = (sgbCmdBuf[1 + p * 2] | (sgbCmdBuf[2 + p * 2] << 8)) & 0x1FF;
                int off = idx * 8;
                for (int c = 0; c < 4; c++)
                {
                    ushort col = (ushort)(sgbPalData[off + c * 2] | (sgbPalData[off + c * 2 + 1] << 8));
                    sgbPalRgb555[p * 4 + c] = col;
                }
            }
            ushort sharedC0 = sgbPalRgb555[0];
            sgbPalRgb555[4] = sharedC0; sgbPalRgb555[8] = sharedC0; sgbPalRgb555[12] = sharedC0;
            sgbHasCustomPal = true;
            for (int i = 0; i < 16; i++) sgbPalArgb[i] = Rgb555ToArgb(sgbPalRgb555[i], CgbColorCorrection);

            byte flags = sgbCmdBuf[9];
            if ((flags & 0x80) != 0) ApplySgbAtf(flags & 0x3F);
            if ((flags & 0x40) != 0) sgbMaskMode = 0;
        }

        private void ApplySgbAtf(int atfIdx)
        {
            if (atfIdx < 0 || atfIdx >= 45) return;
            int off = atfIdx * 90;
            for (int i = 0; i < 90; i++)
            {
                byte b = sgbAtfData[off + i];
                int dst = i * 4;
                sgbAttrMap[dst]     = (byte)((b >> 6) & 3);
                sgbAttrMap[dst + 1] = (byte)((b >> 4) & 3);
                sgbAttrMap[dst + 2] = (byte)((b >> 2) & 3);
                sgbAttrMap[dst + 3] = (byte)(b & 3);
            }
        }

        private void ApplySgbAttrBlk()
        {
            int count = sgbCmdBuf[1] & 0x1F;
            for (int i = 0; i < count; i++)
            {
                int off = 2 + i * 6;
                if (off + 5 >= sgbCmdBuf.Length) break;
                byte ctrl = sgbCmdBuf[off];
                byte pals = sgbCmdBuf[off + 1];
                int x1 = sgbCmdBuf[off + 2] & 0x1F, y1 = sgbCmdBuf[off + 3] & 0x1F;
                int x2 = sgbCmdBuf[off + 4] & 0x1F, y2 = sgbCmdBuf[off + 5] & 0x1F;

                bool chgIn = (ctrl & 1) != 0, chgLine = (ctrl & 2) != 0, chgOut = (ctrl & 4) != 0;
                byte pIn = (byte)(pals & 3), pLine = (byte)((pals >> 2) & 3), pOut = (byte)((pals >> 4) & 3);
                if (!chgLine && chgIn && !chgOut) { chgLine = true; pLine = pIn; }
                else if (!chgLine && !chgIn && chgOut) { chgLine = true; pLine = pOut; }

                for (int y = 0; y < 18; y++)
                {
                    for (int x = 0; x < 20; x++)
                    {
                        bool inside = (x > x1 && x < x2 && y > y1 && y < y2);
                        bool border = (x >= x1 && x <= x2 && y >= y1 && y <= y2 && !inside);
                        if (inside && chgIn) sgbAttrMap[y * 20 + x] = pIn;
                        else if (border && chgLine) sgbAttrMap[y * 20 + x] = pLine;
                        else if (!inside && !border && chgOut) sgbAttrMap[y * 20 + x] = pOut;
                    }
                }
            }
        }

        private void ApplySgbAttrLin()
        {
            int count = sgbCmdBuf[1];
            for (int i = 0; i < count && (2 + i) < sgbCmdBuf.Length; i++)
            {
                byte d = sgbCmdBuf[2 + i];
                int line = d & 0x1F;
                byte pal = (byte)((d >> 5) & 3);
                bool horiz = (d & 0x80) != 0;
                if (horiz && line < 18) { for (int x = 0; x < 20; x++) sgbAttrMap[line * 20 + x] = pal; }
                else if (!horiz && line < 20) { for (int y = 0; y < 18; y++) sgbAttrMap[y * 20 + line] = pal; }
            }
        }

        private void ApplySgbAttrDiv()
        {
            byte d = sgbCmdBuf[1];
            int coord = sgbCmdBuf[2] & 0x1F;
            byte pAfter = (byte)(d & 3), pBefore = (byte)((d >> 2) & 3), pLine = (byte)((d >> 4) & 3);
            bool horiz = (d & 0x40) != 0;

            for (int y = 0; y < 18; y++)
            {
                for (int x = 0; x < 20; x++)
                {
                    int v = horiz ? y : x;
                    sgbAttrMap[y * 20 + x] = (v < coord) ? pBefore : ((v > coord) ? pAfter : pLine);
                }
            }
        }

        private void ApplySgbAttrChr()
        {
            int x = sgbCmdBuf[1] & 0x1F, y = sgbCmdBuf[2] & 0x1F;
            int count = sgbCmdBuf[3] | (sgbCmdBuf[4] << 8);
            bool vertical = (sgbCmdBuf[5] & 1) != 0;

            for (int i = 0; i < count; i++)
            {
                int byteIdx = 6 + (i >> 2);
                if (byteIdx >= sgbCmdBuf.Length) break;
                int shift = 6 - ((i & 3) * 2);
                byte pal = (byte)((sgbCmdBuf[byteIdx] >> shift) & 3);
                if (x < 20 && y < 18) sgbAttrMap[y * 20 + x] = pal;

                if (vertical) { y++; if (y >= 18) { y = 0; x++; } }
                else { x++; if (x >= 20) { x = 0; y++; } }
                if (x >= 20 || y >= 18) break;
            }
        }

        // ================= RENDERITZAT DEL MARC 256x224 =================

        private void RebuildSgbBorder()
        {
            for (int i = 0; i < 64; i++)
            {
                ushort c15 = (ushort)(sgbBorderPalRam[i * 2] | (sgbBorderPalRam[i * 2 + 1] << 8));
                sgbBorderPalArgb[i] = Rgb555ToArgb(c15, CgbColorCorrection);
            }

            int[] tmp = new int[256 * 224];
            int backdrop = sgbBorderPalArgb[0];
            for (int ty = 0; ty < 28; ty++)
            {
                for (int tx = 0; tx < 32; tx++)
                {
                    int mapOff = (ty * 32 + tx) * 2;
                    ushort entry = (ushort)(sgbBorderMap[mapOff] | (sgbBorderMap[mapOff + 1] << 8));
                    int tileIdx = entry & 0xFF;
                    int palIdx = (entry >> 10) & 3;
                    bool xFlip = (entry & 0x4000) != 0;
                    bool yFlip = (entry & 0x8000) != 0;

                    int tOff = tileIdx * 32;
                    for (int r = 0; r < 8; r++)
                    {
                        int sr = yFlip ? (7 - r) : r;
                        byte bp0 = sgbBorderTiles[tOff + sr * 2];
                        byte bp1 = sgbBorderTiles[tOff + sr * 2 + 1];
                        byte bp2 = sgbBorderTiles[tOff + 16 + sr * 2];
                        byte bp3 = sgbBorderTiles[tOff + 16 + sr * 2 + 1];

                        int py = ty * 8 + r;
                        int dstRow = py * 256 + tx * 8;
                        bool inGbY = (py >= 40 && py < 184);

                        for (int c = 0; c < 8; c++)
                        {
                            int bit = xFlip ? c : (7 - c);
                            int ci = ((bp0 >> bit) & 1) |
                                     (((bp1 >> bit) & 1) << 1) |
                                     (((bp2 >> bit) & 1) << 2) |
                                     (((bp3 >> bit) & 1) << 3);
                            int px = tx * 8 + c;
                            bool inGb = inGbY && (px >= 48 && px < 208);

                            if (ci == 0)
                                tmp[dstRow + c] = inGb ? 0 : backdrop;
                            else
                                tmp[dstRow + c] = sgbBorderPalArgb[palIdx * 16 + ci];
                        }
                    }
                }
            }

            lock (frameLock)
            {
                Buffer.BlockCopy(tmp, 0, sgbBorderArgb, 0, tmp.Length * 4);
            }
        }

        public void CopySgbDisplayBuffer(int[] dst256x224, bool blend)
        {
            lock (frameLock)
            {
                Buffer.BlockCopy(sgbBorderArgb, 0, dst256x224, 0, 256 * 224 * 4);

                int maskFill = (sgbMaskMode == 2)
                    ? unchecked((int)0xFF000000)
                    : ((sgbHasCustomPal && UseSgbPalettes) ? sgbPalArgb[0] : palette[0]);

                for (int y = 0; y < 144; y++)
                {
                    int srcRow = y * 160;
                    int dstRow = (y + 40) * 256 + 48;

                    for (int x = 0; x < 160; x++)
                    {
                        if (dst256x224[dstRow + x] != 0) continue;

                        int pxColor;
                        if (sgbMaskMode == 1)
                        {
                            pxColor = sgbFrozenFrame[srcRow + x];
                        }
                        else if (sgbMaskMode == 2 || sgbMaskMode == 3)
                        {
                            pxColor = maskFill;
                        }
                        else if (!blend)
                        {
                            pxColor = frontBuffer[srcRow + x];
                        }
                        else
                        {
                            int a = frontBuffer[srcRow + x], b = prevFrontBuffer[srcRow + x];
                            pxColor = unchecked((int)0xFF000000) | ((((a ^ b) & 0x00FEFEFE) >> 1) + (a & b & 0x00FFFFFF));
                        }
                        dst256x224[dstRow + x] = pxColor;
                    }
                }
            }
        }

        // ================= DIAGNOSTIC DE PAQUETS SGB =================

        private static string GetSgbCmdName(int cmd)
        {
            switch (cmd)
            {
                case 0x00: return "PAL01";    case 0x01: return "PAL23";
                case 0x02: return "PAL03";    case 0x03: return "PAL12";
                case 0x04: return "ATTR_BLK"; case 0x05: return "ATTR_LIN";
                case 0x06: return "ATTR_DIV"; case 0x07: return "ATTR_CHR";
                case 0x08: return "SOUND";    case 0x09: return "SOU_TRN";
                case 0x0A: return "PAL_SET";  case 0x0B: return "PAL_TRN";
                case 0x0E: return "DATA_SND"; case 0x0F: return "DATA_TRN";
                case 0x11: return "MLT_REQ";  case 0x12: return "JUMP";
                case 0x13: return "CHR_TRN";  case 0x14: return "PCT_TRN";
                case 0x15: return "ATTR_TRN"; case 0x16: return "ATTR_SET";
                case 0x17: return "MASK_EN";  case 0x19: return "PAL_PRI";
                default: return string.Format("CMD_{0:X2}", cmd);
            }
        }

        private void AppendSgbLog(string line)
        {
            if (sgbDiagLog.Count >= 40) sgbDiagLog.RemoveAt(0);
            sgbDiagLog.Add(line);
        }

        private void LogSgbCmd(int cmd)
        {
            AppendSgbLog(string.Format("#{0:D2} {1,-8} (len={2}) b1=${3:X2} b2=${4:X2} b3=${5:X2} b4=${6:X2}",
                sgbCmdCount, GetSgbCmdName(cmd), sgbTotalPkts, sgbCmdBuf[1], sgbCmdBuf[2], sgbCmdBuf[3], sgbCmdBuf[4]));
        }

        public string GetSgbDiagnosticText()
        {
            lock (emuLock)
            {
                StringBuilder sb = new StringBuilder();
                sb.AppendFormat("ROM: {0} | 0x0146=${1:X2} | 0x0143=${2:X2} | 0x014B=${3:X2}\r\n",
                    RomTitle, rom.Length > 0x0146 ? rom[0x0146] : 0,
                    rom.Length > 0x0143 ? rom[0x0143] : 0, rom.Length > 0x014B ? rom[0x014B] : 0);
                sb.AppendFormat("Modes: cgbMode={0} | sgbMode={1} | ShowSgbBorder={2}\r\n", cgbMode, sgbMode, ShowSgbBorder);
                sb.AppendFormat("Estat: HasBorder={0} | Visible={1} | Mask={2} | Players={3} (Cur={4})\r\n",
                    sgbHasBorder, IsSgbBorderVisible, sgbMaskMode, sgbPlayerCount, sgbCurPlayer);
                sb.AppendFormat("Comptadors: Resets={0} | Paquets={1} | Comandes={2} | VRAM_TRN={3}\r\n\r\n",
                    sgbResetCount, sgbPktCount, sgbCmdCount, sgbVramTrnCount);
                sb.AppendLine("--- Ultimes comandes SGB ---");
                if (sgbDiagLog.Count == 0) sb.AppendLine("(Cap comanda SGB rebuda)");
                else for (int i = 0; i < sgbDiagLog.Count; i++) sb.AppendLine(sgbDiagLog[i]);
                return sb.ToString();
            }
        }
    }
}