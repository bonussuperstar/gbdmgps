// core/Emulator.Cgb.cs - GbCgbV9Dev
// Subsistema Game Boy Color: VBK, SVBK, KEY1, GDMA/HDMA, CRAM RGB555 i MBC3 RTC (.sav 48B)
// Codi creat per Gemini
using System;
using System.IO;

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

        // Cert per a cartutxos MBC3 amb rellotge (0x0F: RTC+BAT, 0x10: RTC+RAM+BAT)
        public bool HasRtc
        {
            get
            {
                return romLoaded && mbcType == 3 && rom != null && rom.Length > 0x0147 &&
                       (rom[0x0147] == 0x0F || rom[0x0147] == 0x10);
            }
        }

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

            for (int i = 0; i < 64; i++)
            {
                bgPalRam[i] = 0xFF;
                objPalRam[i] = 0x00;
            }
            RebuildCgbPaletteCaches();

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
                RebuildSgbColorCaches();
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
                case 0xFF4D:
                    val = (byte)((doubleSpeed ? 0x80 : 0x00) | 0x7E | (speedSwitchArmed ? 1 : 0));
                    return true;
                case 0xFF4F:
                    val = (byte)(0xFE | (vramBank & 1));
                    return true;
                case 0xFF51: val = (byte)(hdmaSrc >> 8); return true;
                case 0xFF52: val = (byte)(hdmaSrc & 0xF0); return true;
                case 0xFF53: val = (byte)((hdmaDst >> 8) & 0x1F); return true;
                case 0xFF54: val = (byte)(hdmaDst & 0xF0); return true;
                case 0xFF55:
                    if (hdmaActive) val = (byte)(hdmaRemain & 0x7F);
                    else val = (hdmaRemain == 0xFF) ? (byte)0xFF : (byte)(0x80 | (hdmaRemain & 0x7F));
                    return true;
                case 0xFF68: val = (byte)(bcps | 0x40); return true;
                case 0xFF69: val = bgPalRam[bcps & 0x3F]; return true;
                case 0xFF6A: val = (byte)(ocps | 0x40); return true;
                case 0xFF6B: val = objPalRam[ocps & 0x3F]; return true;
                case 0xFF70: val = (byte)(0xF8 | (wramBank & 7)); return true;
                default: return false;
            }
        }

        private bool TryWriteCgbIO(ushort addr, byte val)
        {
            if (!cgbMode) return false;

            switch (addr)
            {
                case 0xFF4D:
                    speedSwitchArmed = (val & 1) != 0;
                    return true;
                case 0xFF4F:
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
                case 0xFF55:
                    StartOrCancelHdma(val);
                    return true;
                case 0xFF68:
                    bcps = (byte)(val & 0xBF);
                    return true;
                case 0xFF69:
                {
                    int idx = bcps & 0x3F;
                    bgPalRam[idx] = val;
                    int ci = idx >> 1;
                    ushort c15 = (ushort)(bgPalRam[ci * 2] | (bgPalRam[ci * 2 + 1] << 8));
                    bgPalArgb[ci] = Rgb555ToArgb(c15, CgbColorCorrection);
                    if ((bcps & 0x80) != 0) bcps = (byte)((bcps & 0x80) | ((idx + 1) & 0x3F));
                    return true;
                }
                case 0xFF6A:
                    ocps = (byte)(val & 0xBF);
                    return true;
                case 0xFF6B:
                {
                    int idx = ocps & 0x3F;
                    objPalRam[idx] = val;
                    int ci = idx >> 1;
                    ushort c15 = (ushort)(objPalRam[ci * 2] | (objPalRam[ci * 2 + 1] << 8));
                    objPalArgb[ci] = Rgb555ToArgb(c15, CgbColorCorrection);
                    if ((ocps & 0x80) != 0) ocps = (byte)((ocps & 0x80) | ((idx + 1) & 0x3F));
                    return true;
                }
                case 0xFF70:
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

            if (hdmaActive && !isHdma) { hdmaActive = false; return; }

            if (!isHdma)
            {
                int count = (blocks + 1) * 16;
                int vBase = vramBank * 0x2000;
                for (int i = 0; i < count; i++)
                {
                    vram[vBase + (hdmaDst & 0x1FFF)] = ReadByte(hdmaSrc);
                    hdmaSrc++;
                    hdmaDst = (ushort)((hdmaDst + 1) & 0x1FFF);
                }
                hdmaActive = false;
                hdmaRemain = 0xFF;
            }
            else
            {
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
                vram[vBase + (hdmaDst & 0x1FFF)] = ReadByte(hdmaSrc);
                hdmaSrc++;
                hdmaDst = (ushort)((hdmaDst + 1) & 0x1FFF);
            }

            if (hdmaRemain == 0) { hdmaActive = false; hdmaRemain = 0xFF; }
            else hdmaRemain--;
        }

        // ================= MBC3 REAL-TIME CLOCK (RTC) I PERSISTENCIA .SAV =================

        private void UpdateRtcCounters()
        {
            if ((rtcDh & 0x40) != 0) return; // Bit 6 = Halt
            long now = GetUnixSeconds();
            long diff = now - rtcBaseUnixSec;
            if (diff < 0) { rtcBaseUnixSec = now; return; }
            if (diff == 0) return;

            rtcBaseUnixSec = now;
            long curDays = ((rtcDh & 1) << 8) | rtcDl;
            long totalSec = rtcS + (long)rtcM * 60L + (long)rtcH * 3600L + curDays * 86400L + diff;

            rtcS = (byte)(totalSec % 60L); totalSec /= 60L;
            rtcM = (byte)(totalSec % 60L); totalSec /= 60L;
            rtcH = (byte)(totalSec % 24L); totalSec /= 24L;

            long days = totalSec;
            if (days > 511L)
            {
                rtcDh |= 0x80; // Day Counter Carry
                days &= 511L;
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
            if (hasBattery)
            {
                ramDirty = true;
                lastRamWriteTick = Environment.TickCount;
            }
        }

        // Exporta SRAM + peu estandard de 48 bytes RTC (compatible VBA/BGB/SameBoy/mGBA)
        public byte[] GetBatterySaveBytes(bool onlyIfDirty, int idleMs)
        {
            lock (emuLock)
            {
                bool useRtc = HasRtc;
                int sramLen = (hasBattery && ramBanks > 0) ? eram.Length : 0;
                if (sramLen == 0 && !useRtc) return null;

                if (onlyIfDirty)
                {
                    if (!ramDirty) return null;
                    if (unchecked(Environment.TickCount - lastRamWriteTick) < idleMs) return null;
                }

                ramDirty = false;
                if (!useRtc)
                {
                    byte[] copy = new byte[sramLen];
                    Buffer.BlockCopy(eram, 0, copy, 0, sramLen);
                    return copy;
                }

                UpdateRtcCounters();
                long ts = (rtcBaseUnixSec > 0) ? rtcBaseUnixSec : GetUnixSeconds();
                byte[] output = new byte[sramLen + 48];
                if (sramLen > 0) Buffer.BlockCopy(eram, 0, output, 0, sramLen);

                using (MemoryStream ms = new MemoryStream(output, sramLen, 48, true))
                using (BinaryWriter w = new BinaryWriter(ms))
                {
                    w.Write((uint)rtcS);
                    w.Write((uint)rtcM);
                    w.Write((uint)rtcH);
                    w.Write((uint)rtcDl);
                    w.Write((uint)rtcDh);
                    w.Write((uint)rtcLatchS);
                    w.Write((uint)rtcLatchM);
                    w.Write((uint)rtcLatchH);
                    w.Write((uint)rtcLatchDl);
                    w.Write((uint)rtcLatchDh);
                    w.Write(ts);
                }
                return output;
            }
        }

        // Carrega SRAM i, si existeix el peu de 48 bytes (o 44 bytes legacy), restaura i avanca l'RTC
        public bool LoadBatterySaveBytes(byte[] saveData)
        {
            lock (emuLock)
            {
                if (saveData == null || saveData.Length == 0) return false;

                int sramLen = (ramBanks > 0 && eram != null) ? eram.Length : 0;
                int copyLen = Math.Min(saveData.Length, sramLen);
                if (copyLen > 0) Buffer.BlockCopy(saveData, 0, eram, 0, copyLen);
                ramDirty = false;

                if (!HasRtc) return false;

                int extra = saveData.Length - sramLen;
                if (extra != 48 && extra != 44) return false;

                using (MemoryStream ms = new MemoryStream(saveData, sramLen, extra, false))
                using (BinaryReader r = new BinaryReader(ms))
                {
                    rtcS       = (byte)(r.ReadUInt32() & 0x3F);
                    rtcM       = (byte)(r.ReadUInt32() & 0x3F);
                    rtcH       = (byte)(r.ReadUInt32() & 0x1F);
                    rtcDl      = (byte)(r.ReadUInt32() & 0xFF);
                    rtcDh      = (byte)(r.ReadUInt32() & 0xC1);
                    rtcLatchS  = (byte)(r.ReadUInt32() & 0x3F);
                    rtcLatchM  = (byte)(r.ReadUInt32() & 0x3F);
                    rtcLatchH  = (byte)(r.ReadUInt32() & 0x1F);
                    rtcLatchDl = (byte)(r.ReadUInt32() & 0xFF);
                    rtcLatchDh = (byte)(r.ReadUInt32() & 0xC1);

                    long savedTs = (extra == 48) ? r.ReadInt64() : (long)r.ReadUInt32();
                    long now = GetUnixSeconds();
                    rtcBaseUnixSec = (savedTs > 0 && savedTs <= now) ? savedTs : now;
                }

                UpdateRtcCounters();
                return true;
            }
        }
    }
}