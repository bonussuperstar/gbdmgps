// core/Emulator.Cgb.cs - GbCgbV9Dev
// Subsistema Game Boy Color: VBK, SVBK, KEY1, GDMA/HDMA, CRAM RGB555 i MBC3 RTC
// Codi creat per Gemini
using System;

namespace GbCgbV9Dev
{
    public partial class Emulator
    {
        // Estat de maquinari CGB
        private bool cgbMode = false;
        private bool cartSupportsCgb = false;
        private bool cartCgbOnly = false;
        private bool doubleSpeed = false;
        private bool speedSwitchArmed = false;

        private int vramBank = 0; // VBK (0..1)
        private int wramBank = 1; // SVBK (0..7; 0 es mapeja al banc 1)

        // Controlador VRAM DMA (GDMA / HDMA)
        private ushort hdmaSrc = 0;
        private ushort hdmaDst = 0;
        private int hdmaRemain = 0xFF;
        private bool hdmaActive = false;

        // CRAM: 8 paletes BG + 8 paletes OBJ (4 colors x 2 bytes RGB555)
        private readonly byte[] bgPalRam = new byte[64];
        private readonly byte[] objPalRam = new byte[64];
        private readonly int[] bgPalArgb = new int[32];
        private readonly int[] objPalArgb = new int[32];
        private byte bcps = 0;
        private byte ocps = 0;

        // Opcions configurables des de la UI
        public volatile bool CgbColorCorrection = true;
        public volatile bool PreferDmgForHybrid = false;

        // MBC3 Real-Time Clock (RTC)
        private byte rtcS, rtcM, rtcH, rtcDl, rtcDh;
        private byte rtcLatchS, rtcLatchM, rtcLatchH, rtcLatchDl, rtcLatchDh;
        private byte rtcLastLatchWrite = 0xFF;
        private long rtcBaseUnixSec = 0;

        public bool IsCgbMode { get { return cgbMode; } }
        public bool IsDoubleSpeed { get { return doubleSpeed; } }
        public bool CartSupportsCgb { get { return cartSupportsCgb; } }

        private void ResetCgbHardware()
        {
            doubleSpeed = false;
            speedSwitchArmed = false;
            vramBank = 0;
            wramBank = 1;

            hdmaSrc = 0;
            hdmaDst = 0;
            hdmaRemain = 0xFF;
            hdmaActive = false;

            bcps = 0;
            ocps = 0;

            // En CGB, la Boot ROM deixa BG CRAM en blanc (0xFF) i OBJ CRAM indeterminat/zero
            for (int i = 0; i < 64; i++)
            {
                bgPalRam[i] = 0xFF;
                objPalRam[i] = 0x00;
            }
            RebuildCgbPaletteCaches();

            // Inicialitza RTC a l'hora actual
            rtcS = 0; rtcM = 0; rtcH = 0; rtcDl = 0; rtcDh = 0;
            rtcLastLatchWrite = 0xFF;
            rtcBaseUnixSec = GetUnixSeconds();
            LatchRtc();
        }

        private static long GetUnixSeconds()
        {
            return (long)(DateTime.UtcNow - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds;
        }

        private int EffectiveWramBank()
        {
            if (!cgbMode) return 1;
            int b = wramBank & 7;
            return (b == 0) ? 1 : b;
        }

        // ================= CONVERSIO RGB555 -> ARGB32 =================

        public void SetCgbColorCorrection(bool enabled)
        {
            lock (emuLock)
            {
                CgbColorCorrection = enabled;
                RebuildCgbPaletteCaches();
            }
        }

        private void RebuildCgbPaletteCaches()
        {
            for (int i = 0; i < 32; i++)
            {
                ushort bgC = (ushort)(bgPalRam[i * 2] | (bgPalRam[i * 2 + 1] << 8));
                ushort obC = (ushort)(objPalRam[i * 2] | (objPalRam[i * 2 + 1] << 8));
                bgPalArgb[i] = Rgb555ToArgb(bgC, CgbColorCorrection);
                objPalArgb[i] = Rgb555ToArgb(obC, CgbColorCorrection);
            }
        }

        private static int Rgb555ToArgb(ushort c, bool colorCorrect)
        {
            int r5 = c & 0x1F;
            int g5 = (c >> 5) & 0x1F;
            int b5 = (c >> 10) & 0x1F;

            int r, g, b;
            if (!colorCorrect)
            {
                r = (r5 << 3) | (r5 >> 2);
                g = (g5 << 3) | (g5 >> 2);
                b = (b5 << 3) | (b5 >> 2);
            }
            else
            {
                // Matriu de correccio per aproximar la pantalla TFT reflectiva de la GBC
                r = (r5 * 26 + g5 * 4 + b5 * 2) * 255 / 992;
                g = (g5 * 24 + b5 * 8) * 255 / 992;
                b = (r5 * 6 + g5 * 4 + b5 * 22) * 255 / 992;
                if (r > 255) r = 255;
                if (g > 255) g = 255;
                if (b > 255) b = 255;
            }
            return unchecked((int)0xFF000000) | (r << 16) | (g << 8) | b;
        }

        public void CopyCgbPalettes(int[] dstBg32, int[] dstObj32)
        {
            lock (emuLock)
            {
                if (dstBg32 != null && dstBg32.Length >= 32) Buffer.BlockCopy(bgPalArgb, 0, dstBg32, 0, 32 * 4);
                if (dstObj32 != null && dstObj32.Length >= 32) Buffer.BlockCopy(objPalArgb, 0, dstObj32, 0, 32 * 4);
            }
        }

        // ================= REGISTRES I/O DE GAME BOY COLOR =================

        private bool TryReadCgbIO(ushort addr, out byte val)
        {
            val = 0xFF;
            if (!cgbMode) return false;

            switch (addr)
            {
                case 0xFF4D: // KEY1
                    val = (byte)((doubleSpeed ? 0x80 : 0x00) | 0x7E | (speedSwitchArmed ? 1 : 0));
                    return true;
                case 0xFF4F: // VBK
                    val = (byte)(0xFE | (vramBank & 1));
                    return true;
                case 0xFF51: val = (byte)(hdmaSrc >> 8); return true;
                case 0xFF52: val = (byte)(hdmaSrc & 0xF0); return true;
                case 0xFF53: val = (byte)((hdmaDst >> 8) & 0x1F); return true;
                case 0xFF54: val = (byte)(hdmaDst & 0xF0); return true;
                case 0xFF55: // HDMA5
                    if (hdmaActive) val = (byte)(hdmaRemain & 0x7F);
                    else val = (hdmaRemain == 0xFF) ? (byte)0xFF : (byte)(0x80 | (hdmaRemain & 0x7F));
                    return true;
                case 0xFF68: // BCPS
                    val = (byte)(bcps | 0x40);
                    return true;
                case 0xFF69: // BCPD
                    val = bgPalRam[bcps & 0x3F];
                    return true;
                case 0xFF6A: // OCPS
                    val = (byte)(ocps | 0x40);
                    return true;
                case 0xFF6B: // OCPD
                    val = objPalRam[ocps & 0x3F];
                    return true;
                case 0xFF70: // SVBK
                    val = (byte)(0xF8 | (wramBank & 7));
                    return true;
                default:
                    return false;
            }
        }

        private bool TryWriteCgbIO(ushort addr, byte val)
        {
            if (!cgbMode) return false;

            switch (addr)
            {
                case 0xFF4D: // KEY1
                    speedSwitchArmed = (val & 1) != 0;
                    return true;
                case 0xFF4F: // VBK
                    vramBank = val & 1;
                    return true;
                case 0xFF51:
                    hdmaSrc = (ushort)((val << 8) | (hdmaSrc & 0x00F0));
                    return true;
                case 0xFF52:
                    hdmaSrc = (ushort)((hdmaSrc & 0xFF00) | (val & 0xF0));
                    return true;
                case 0xFF53:
                    hdmaDst = (ushort)(((val & 0x1F) << 8) | (hdmaDst & 0x00F0));
                    return true;
                case 0xFF54:
                    hdmaDst = (ushort)((hdmaDst & 0x1F00) | (val & 0xF0));
                    return true;
                case 0xFF55: // HDMA5 (Inici GDMA / HDMA o cancel·lacio)
                    StartOrCancelHdma(val);
                    return true;
                case 0xFF68: // BCPS
                    bcps = (byte)(val & 0xBF);
                    return true;
                case 0xFF69: // BCPD
                {
                    int idx = bcps & 0x3F;
                    bgPalRam[idx] = val;
                    int ci = idx >> 1;
                    ushort c15 = (ushort)(bgPalRam[ci * 2] | (bgPalRam[ci * 2 + 1] << 8));
                    bgPalArgb[ci] = Rgb555ToArgb(c15, CgbColorCorrection);
                    if ((bcps & 0x80) != 0) bcps = (byte)((bcps & 0x80) | ((idx + 1) & 0x3F));
                    return true;
                }
                case 0xFF6A: // OCPS
                    ocps = (byte)(val & 0xBF);
                    return true;
                case 0xFF6B: // OCPD
                {
                    int idx = ocps & 0x3F;
                    objPalRam[idx] = val;
                    int ci = idx >> 1;
                    ushort c15 = (ushort)(objPalRam[ci * 2] | (objPalRam[ci * 2 + 1] << 8));
                    objPalArgb[ci] = Rgb555ToArgb(c15, CgbColorCorrection);
                    if ((ocps & 0x80) != 0) ocps = (byte)((ocps & 0x80) | ((idx + 1) & 0x3F));
                    return true;
                }
                case 0xFF70: // SVBK
                    wramBank = val & 7;
                    return true;
                default:
                    return false;
            }
        }

        // ================= DOBLE VELOCITAT & GDMA / HDMA =================

        private void PerformSpeedSwitchIfArmed()
        {
            if (cgbMode && speedSwitchArmed)
            {
                doubleSpeed = !doubleSpeed;
                speedSwitchArmed = false;
                divCounter = 0;
            }
        }

        private void StartOrCancelHdma(byte val)
        {
            bool isHdma = (val & 0x80) != 0;
            int blocks = val & 0x7F;

            if (hdmaActive && !isHdma)
            {
                // Cancel·lar HDMA en curs
                hdmaActive = false;
                return;
            }

            if (!isHdma)
            {
                // GDMA: copia immediata de (blocks + 1) * 16 bytes
                int count = (blocks + 1) * 16;
                int vBase = vramBank * 0x2000;
                for (int i = 0; i < count; i++)
                {
                    byte b = ReadByte(hdmaSrc);
                    vram[vBase + (hdmaDst & 0x1FFF)] = b;
                    hdmaSrc++;
                    hdmaDst = (ushort)((hdmaDst + 1) & 0x1FFF);
                }
                hdmaActive = false;
                hdmaRemain = 0xFF;
            }
            else
            {
                // HDMA: 16 bytes per cada HBlank (Mode 0) en linies visibles
                hdmaRemain = blocks;
                hdmaActive = true;
            }
        }

        private void StepHdmaHBlank()
        {
            if (!cgbMode || !hdmaActive || ly >= 144) return;

            int vBase = vramBank * 0x2000;
            for (int i = 0; i < 16; i++)
            {
                byte b = ReadByte(hdmaSrc);
                vram[vBase + (hdmaDst & 0x1FFF)] = b;
                hdmaSrc++;
                hdmaDst = (ushort)((hdmaDst + 1) & 0x1FFF);
            }

            if (hdmaRemain == 0)
            {
                hdmaActive = false;
                hdmaRemain = 0xFF;
            }
            else
            {
                hdmaRemain--;
            }
        }

        // ================= MBC3 REAL-TIME CLOCK (RTC) =================

        private void UpdateRtcCounters()
        {
            if ((rtcDh & 0x40) != 0) return; // Bit 6 = Halt
            long now = GetUnixSeconds();
            long diff = now - rtcBaseUnixSec;
            if (diff <= 0) return;

            rtcBaseUnixSec = now;
            long totalSec = rtcS + (long)rtcM * 60 + (long)rtcH * 3600 + (((rtcDh & 1) << 8) | rtcDl) * 86400L + diff;

            rtcS = (byte)(totalSec % 60); totalSec /= 60;
            rtcM = (byte)(totalSec % 60); totalSec /= 60;
            rtcH = (byte)(totalSec % 24); totalSec /= 24;

            long days = totalSec;
            if (days > 511)
            {
                rtcDh |= 0x80; // Day Counter Carry
                days &= 511;
            }
            rtcDl = (byte)(days & 0xFF);
            rtcDh = (byte)((rtcDh & 0xFE) | (int)((days >> 8) & 1));
        }

        private void LatchRtc()
        {
            UpdateRtcCounters();
            rtcLatchS = rtcS;
            rtcLatchM = rtcM;
            rtcLatchH = rtcH;
            rtcLatchDl = rtcDl;
            rtcLatchDh = rtcDh;
        }

        private byte ReadMbc3RtcReg(int reg)
        {
            switch (reg)
            {
                case 0x08: return rtcLatchS;
                case 0x09: return rtcLatchM;
                case 0x0A: return rtcLatchH;
                case 0x0B: return rtcLatchDl;
                case 0x0C: return rtcLatchDh;
                default: return 0xFF;
            }
        }

        private void WriteMbc3RtcReg(int reg, byte val)
        {
            UpdateRtcCounters();
            rtcBaseUnixSec = GetUnixSeconds();
            switch (reg)
            {
                case 0x08: rtcS = (byte)(val & 0x3F); break;
                case 0x09: rtcM = (byte)(val & 0x3F); break;
                case 0x0A: rtcH = (byte)(val & 0x1F); break;
                case 0x0B: rtcDl = val; break;
                case 0x0C: rtcDh = (byte)(val & 0xC1); break;
            }
        }
    }
}