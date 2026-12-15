// core/Emulator.Core.cs - GbCgbV9Dev
// Bus 64 KB (DMG + SGB + CGB), MBC0-5 + RTC, Timers, Port Serie, Joypad, ROM i RunFrame
// Codi creat per Gemini
using System;
using System.Collections.Generic;
using System.Text;

namespace GbCgbV9Dev
{
    public partial class Emulator
    {
        private readonly object emuLock = new object();
        private readonly object frameLock = new object();
        private readonly object keyLock = new object();
        private readonly object serialLock = new object();

        public readonly Apu Audio;

        private static readonly int[] TimerPeriods = { 1024, 16, 64, 256 };

        // Memoria ampliada per a CGB: 16 KB VRAM (2 bancs) i 32 KB WRAM (8 bancs)
        private byte[] rom = new byte[0x8000];
        private byte[] vram = new byte[0x4000];
        private byte[] eram = new byte[0x2000];
        private byte[] wram = new byte[0x8000];
        private byte[] oam = new byte[0xA0];
        private byte[] hram = new byte[0x7F];
        private byte[] io = new byte[0x80];
        private uint romHash = 0;
        private byte ie, ifReg;

        // Controlador de cartutx (MBC)
        private int mbcType, romBanks = 2, ramBanks = 0, romBank = 1, ramBank = 0, mbcMode = 0, lastRamWriteTick = 0;
        private bool hasBattery, ramEnabled, ramDirty = false;

        // Timers i Port Serie
        private int divCounter, timaCounter, serialCycles;
        private byte tima, tma, tac, serialSb, serialSc;
        private bool serialTransferring;
        private readonly List<byte> serialLog = new List<byte>();
        private long serialTotalBytes = 0;

        // Joypad combinat (Teclat + XInput)
        private byte joySelect = 0x30, joyDir = 0x0F, joyBtn = 0x0F;
        private byte kbDir = 0x0F, kbBtn = 0x0F, padDir = 0x0F, padBtn = 0x0F;
        private byte lastCombinedDir = 0x0F, lastCombinedBtn = 0x0F;
        private bool pendingJoyIrq = false;

        // Paleta DMG (4 tons en ARGB32)
        private int[] palette = {
            unchecked((int)0xFFE0F8D0),
            unchecked((int)0xFF88C070),
            unchecked((int)0xFF346856),
            unchecked((int)0xFF081820)
        };

        public string RomTitle { get; private set; }
        public string MbcName { get; private set; }
        public bool HasBattery { get { return hasBattery; } }
        public bool RomLoaded { get { return romLoaded; } }
        private bool romLoaded = false;

        public Emulator(WaveOutPlayer audioPlayer)
        {
            Audio = new Apu(audioPlayer);
            RomTitle = "";
            MbcName = "NONE";
            ResetCgbHardware();
            ResetSgbHardware();
            ClearAllBuffers();
        }

        private static uint ComputeHash(byte[] data)
        {
            uint h = 2166136261u;
            for (int i = 0; i < data.Length; i++) { h ^= data[i]; h *= 16777619u; }
            return h;
        }

        public void SetPalette(int rgb0, int rgb1, int rgb2, int rgb3)
        {
            lock (emuLock)
            {
                palette[0] = unchecked((int)0xFF000000) | (rgb0 & 0x00FFFFFF);
                palette[1] = unchecked((int)0xFF000000) | (rgb1 & 0x00FFFFFF);
                palette[2] = unchecked((int)0xFF000000) | (rgb2 & 0x00FFFFFF);
                palette[3] = unchecked((int)0xFF000000) | (rgb3 & 0x00FFFFFF);
                if (!romLoaded) ClearAllBuffers();
            }
        }

        // ================= PORT SERIE =================

        public long GetSerialTotalBytes()
        {
            lock (serialLock) { return serialTotalBytes; }
        }

        public string GetSerialOutput(bool hexMode, out byte oSb, out byte oSc)
        {
            oSb = serialSb;
            oSc = serialSc;
            lock (serialLock)
            {
                if (serialLog.Count == 0) return "";
                StringBuilder sb = new StringBuilder(serialLog.Count * (hexMode ? 3 : 1));
                if (hexMode)
                {
                    for (int i = 0; i < serialLog.Count; i++)
                    {
                        if (i > 0 && (i % 16) == 0) sb.Append("\r\n");
                        else if (i > 0) sb.Append(' ');
                        sb.Append(serialLog[i].ToString("X2"));
                    }
                }
                else
                {
                    for (int i = 0; i < serialLog.Count; i++)
                    {
                        byte b = serialLog[i];
                        if (b == 0x0A) sb.Append("\r\n");
                        else if (b == 0x0D) { }
                        else if (b == 0x09) sb.Append('\t');
                        else if (b >= 32 && b <= 126) sb.Append((char)b);
                        else sb.Append('.');
                    }
                }
                return sb.ToString();
            }
        }

        public void ClearSerialLog()
        {
            lock (serialLock)
            {
                serialLog.Clear();
                serialTotalBytes = 0;
            }
        }

        // ================= CARREGA DE ROM I BATERIA (.SAV) =================

        public void LoadRom(byte[] data)
        {
            if (data == null || data.Length < 0x150)
                throw new ArgumentException("ROM no valida (mida massa petita).");

            lock (emuLock)
            {
                rom = new byte[Math.Max(0x8000, data.Length)];
                Buffer.BlockCopy(data, 0, rom, 0, data.Length);
                romHash = ComputeHash(data);
                romBanks = Math.Max(2, rom.Length / 0x4000);

                // Deteccio Game Boy Color (0x0143) i Super Game Boy (0x0146)
                byte cgbFlag = rom[0x0143];
                cartCgbOnly = (cgbFlag == 0xC0);
                cartSupportsCgb = (cgbFlag == 0x80 || cgbFlag == 0xC0);
                cgbMode = cartCgbOnly || (cartSupportsCgb && !PreferDmgForHybrid);
                cartSupportsSgb = (rom[0x0146] == 0x03);

                // En cartutxos CGB el titol ocupa fins a 0x013E (11 bytes) o 0x0142
                int titleEnd = cartSupportsCgb ? 0x013E : 0x0142;
                StringBuilder sb = new StringBuilder();
                for (int i = 0x0134; i <= titleEnd; i++)
                {
                    byte b = rom[i];
                    if (b == 0) break;
                    if (b >= 32 && b <= 126) sb.Append((char)b);
                }
                RomTitle = sb.ToString().Trim();
                if (RomTitle.Length == 0) RomTitle = "Sense titol";

                byte cartType = rom[0x0147];
                hasBattery = false;
                switch (cartType)
                {
                    case 0x00: mbcType = 0; MbcName = "ROM ONLY"; break;
                    case 0x01: mbcType = 1; MbcName = "MBC1"; break;
                    case 0x02: mbcType = 1; MbcName = "MBC1+RAM"; break;
                    case 0x03: mbcType = 1; MbcName = "MBC1+RAM+BAT"; hasBattery = true; break;
                    case 0x05: mbcType = 2; MbcName = "MBC2"; break;
                    case 0x06: mbcType = 2; MbcName = "MBC2+BAT"; hasBattery = true; break;
                    case 0x0F: mbcType = 3; MbcName = "MBC3+RTC+BAT"; hasBattery = true; break;
                    case 0x10: mbcType = 3; MbcName = "MBC3+RTC+RAM+BAT"; hasBattery = true; break;
                    case 0x11: mbcType = 3; MbcName = "MBC3"; break;
                    case 0x12: mbcType = 3; MbcName = "MBC3+RAM"; break;
                    case 0x13: mbcType = 3; MbcName = "MBC3+RAM+BAT"; hasBattery = true; break;
                    case 0x19: mbcType = 5; MbcName = "MBC5"; break;
                    case 0x1A: mbcType = 5; MbcName = "MBC5+RAM"; break;
                    case 0x1B: mbcType = 5; MbcName = "MBC5+RAM+BAT"; hasBattery = true; break;
                    case 0x1C: mbcType = 5; MbcName = "MBC5+RUMBLE"; break;
                    case 0x1D: mbcType = 5; MbcName = "MBC5+RUMBLE+RAM"; break;
                    case 0x1E: mbcType = 5; MbcName = "MBC5+RUMBLE+BAT"; hasBattery = true; break;
                    default: mbcType = 1; MbcName = string.Format("0x{0:X2} (MBC1 fallback)", cartType); break;
                }

                if (mbcType == 2)
                {
                    ramBanks = 1;
                    eram = new byte[512];
                }
                else
                {
                    switch (rom[0x0149])
                    {
                        case 0x01: ramBanks = 1; break;
                        case 0x02: ramBanks = 1; break;
                        case 0x03: ramBanks = 4; break;
                        case 0x04: ramBanks = 16; break;
                        case 0x05: ramBanks = 8; break;
                        default: ramBanks = 0; break;
                    }
                    eram = new byte[Math.Max(1, ramBanks) * 0x2000];
                }

                ramDirty = false;
                romLoaded = true;
                ClearSerialLog();
                ClearDebugOnRomLoad();
                ResetInternal();
            }
        }

        public byte[] GetSaveRam()
        {
            lock (emuLock)
            {
                if (!hasBattery || ramBanks == 0) return null;
                byte[] copy = new byte[eram.Length];
                Buffer.BlockCopy(eram, 0, copy, 0, eram.Length);
                ramDirty = false;
                return copy;
            }
        }

        public byte[] ConsumeDirtySaveRam(int idleMs)
        {
            lock (emuLock)
            {
                if (!hasBattery || ramBanks == 0 || !ramDirty) return null;
                if (unchecked(Environment.TickCount - lastRamWriteTick) < idleMs) return null;
                byte[] copy = new byte[eram.Length];
                Buffer.BlockCopy(eram, 0, copy, 0, eram.Length);
                ramDirty = false;
                return copy;
            }
        }

        public void LoadSaveRam(byte[] saveData)
        {
            lock (emuLock)
            {
                if (saveData == null || eram == null) return;
                Buffer.BlockCopy(saveData, 0, eram, 0, Math.Min(saveData.Length, eram.Length));
                ramDirty = false;
            }
        }

        public void Reset()
        {
            lock (emuLock) { ResetInternal(); }
        }

        private void ResetInternal()
        {
            // Re-avalua el mode CGB/DMG per a cartutxos hibrids (0x80)
            cgbMode = cartCgbOnly || (cartSupportsCgb && !PreferDmgForHybrid);

            if (cgbMode)
            {
                // Estat post-Boot ROM oficial de Game Boy Color (A = 0x11)
                A = 0x11; F = 0x80; B = 0x00; C = 0x00;
                D = 0xFF; E = 0x56; H = 0x00; L = 0x0D;
            }
            else
            {
                // Estat post-Boot ROM oficial de Game Boy DMG / SGB (A = 0x01)
                A = 0x01; F = 0xB0; B = 0x00; C = 0x13;
                D = 0x00; E = 0xD8; H = 0x01; L = 0x4D;
            }

            SP = 0xFFFE; PC = 0x0100;
            ime = false; eiPending = false; halted = false;

            Array.Clear(vram, 0, vram.Length);
            Array.Clear(wram, 0, wram.Length);
            Array.Clear(oam, 0, oam.Length);
            Array.Clear(hram, 0, hram.Length);
            Array.Clear(io, 0, io.Length);
            ie = 0x00; ifReg = 0x01;

            ramEnabled = false; romBank = 1; ramBank = 0; mbcMode = 0;
            divCounter = 0xABCC; timaCounter = 0; tima = 0; tma = 0; tac = 0;
            serialSb = 0; serialSc = 0; serialTransferring = false; serialCycles = 0;

            joySelect = 0x30; joyDir = 0x0F; joyBtn = 0x0F;
            lock (keyLock)
            {
                kbDir = kbBtn = padDir = padBtn = lastCombinedDir = lastCombinedBtn = 0x0F;
                pendingJoyIrq = false;
            }

            lcdc = 0x91; stat = 0x00; scy = scx = ly = lyc = wy = wx = 0;
            bgp = 0xFC; obp0 = obp1 = 0xFF;
            ppuCycles = 0; ppuMode = 2; winLine = 0; prevStatIrq = false;
            vblankReached = false; lcdOffFrames = 0;

            ResetCgbHardware();
            ResetSgbHardware();
            ResetDebugState();
            Audio.Reset();
            ClearAllBuffers();
        }

        // ================= ENTRADA (TECLAT + XINPUT) =================

        public void SetKey(int btn, bool pressed)
        {
            lock (keyLock)
            {
                if (btn < 4)
                {
                    byte m = (byte)(1 << btn);
                    kbDir = pressed ? (byte)(kbDir & ~m) : (byte)(kbDir | m);
                }
                else if (btn < 8)
                {
                    byte m = (byte)(1 << (btn - 4));
                    kbBtn = pressed ? (byte)(kbBtn & ~m) : (byte)(kbBtn | m);
                }
                UpdateJoyIrqLocked();
            }
        }

        public void SetGamepadState(byte dirMask, byte btnMask)
        {
            lock (keyLock)
            {
                padDir = (byte)(dirMask & 0x0F);
                padBtn = (byte)(btnMask & 0x0F);
                UpdateJoyIrqLocked();
            }
        }

        private void UpdateJoyIrqLocked()
        {
            byte combDir = (byte)(kbDir & padDir);
            byte combBtn = (byte)(kbBtn & padBtn);
            if (((lastCombinedDir & ~combDir) != 0) || ((lastCombinedBtn & ~combBtn) != 0))
                pendingJoyIrq = true;
            lastCombinedDir = combDir;
            lastCombinedBtn = combBtn;
        }

        private void SyncInput()
        {
            lock (keyLock)
            {
                joyDir = lastCombinedDir;
                joyBtn = lastCombinedBtn;
                if (pendingJoyIrq) { ifReg |= 0x10; pendingJoyIrq = false; }
            }
        }

        // ================= BUCLE DE FOTOGRAMA (DMG 1x / CGB 2x) =================

        private int StepSubsystems(int cpuCycles, bool dropAudioIfFull)
        {
            totalCycles += cpuCycles;
            UpdateTimers(cpuCycles); // Timers corren al rellotge de CPU (2x en doble velocitat)

            // PPU, APU i port serie funcionen sempre a 4,19 MHz (meitat de cicles en mode 2x)
            int baseCycles = doubleSpeed ? (cpuCycles >> 1) : cpuCycles;
            UpdateSerial(baseCycles);
            UpdatePpu(baseCycles);
            Audio.Step(baseCycles, dropAudioIfFull);
            return baseCycles;
        }

        public void RunFrame(bool dropAudioIfFull)
        {
            lock (emuLock)
            {
                if (!romLoaded) return;
                SyncInput();
                if (hasCheats) ApplyCheatsInternal();

                vblankReached = false;
                int baseCyclesAccum = 0;
                bool debugCheck = hasBreakpoints || (tempBreakpoint >= 0);

                if ((lcdc & 0x80) == 0)
                {
                    while (baseCyclesAccum < 70224)
                    {
                        if (debugCheck && CheckPreExecBreak()) { CommitFrame(); return; }
                        int c = StepCpu();
                        baseCyclesAccum += StepSubsystems(c, dropAudioIfFull);
                        if (BreakTriggered) { CommitFrame(); return; }
                        if (vblankReached) break;
                    }
                    if ((lcdc & 0x80) == 0 && ++lcdOffFrames >= 3)
                    {
                        int c0 = cgbMode
                            ? unchecked((int)0xFFFFFFFF)
                            : ((sgbMode && UseSgbPalettes && sgbHasCustomPal) ? sgbPalArgb[0] : palette[0]);
                        for (int i = 0; i < backBuffer.Length; i++) backBuffer[i] = c0;
                        Array.Clear(backLcdShade, 0, backLcdShade.Length);
                        CommitFrame();
                    }
                }
                else
                {
                    lcdOffFrames = 0;
                    while (!vblankReached && baseCyclesAccum < 75000)
                    {
                        if (debugCheck && CheckPreExecBreak()) { CommitFrame(); return; }
                        int c = StepCpu();
                        baseCyclesAccum += StepSubsystems(c, dropAudioIfFull);
                        if (BreakTriggered) { CommitFrame(); return; }
                    }
                }
            }
        }

        // ================= BUS DE MEMORIA (64 KB AMB BANCS CGB) =================

        private byte ReadByte(ushort addr)
        {
            if (addr < 0x4000)
            {
                int bank0 = (mbcType == 1 && mbcMode == 1) ? ((ramBank << 5) % romBanks) : 0;
                int idx = bank0 * 0x4000 + addr;
                return idx < rom.Length ? rom[idx] : (byte)0xFF;
            }
            if (addr < 0x8000)
            {
                int bank = ((mbcType == 1) ? ((ramBank << 5) | romBank) : romBank) % romBanks;
                int idx = bank * 0x4000 + (addr - 0x4000);
                return idx < rom.Length ? rom[idx] : (byte)0xFF;
            }
            if (addr < 0xA000)
            {
                int vBase = cgbMode ? (vramBank * 0x2000) : 0;
                return vram[vBase + (addr - 0x8000)];
            }
            if (addr < 0xC000)
            {
                if (!ramEnabled) return 0xFF;
                if (mbcType == 3 && ramBank >= 0x08 && ramBank <= 0x0C) return ReadMbc3RtcReg(ramBank);
                if (ramBanks == 0) return 0xFF;
                if (mbcType == 2) return (byte)(0xF0 | (eram[addr & 0x01FF] & 0x0F));
                int rb = (mbcType == 1 && mbcMode == 0) ? 0 : (ramBank % ramBanks);
                return eram[rb * 0x2000 + (addr - 0xA000)];
            }
            if (addr < 0xD000) return wram[addr - 0xC000];
            if (addr < 0xE000) return wram[EffectiveWramBank() * 0x1000 + (addr - 0xD000)];
            if (addr < 0xF000) return wram[addr - 0xE000];
            if (addr < 0xFE00) return wram[EffectiveWramBank() * 0x1000 + (addr - 0xF000)];
            if (addr < 0xFEA0) return oam[addr - 0xFE00];
            if (addr < 0xFF00) return 0xFF;
            if (addr < 0xFF80) return ReadIO(addr);
            if (addr < 0xFFFF) return hram[addr - 0xFF80];
            return ie;
        }

        private void WriteByte(ushort addr, byte val)
        {
            if (hasWatchpoints && !inPoke && writeWatchpoints[addr])
            {
                BreakTriggered = true;
                LastBreakReason = string.Format("WATCH WRITE: ${0:X4} <- ${1:X2} (PC=${2:X4})", addr, val, currentOpPc);
            }

            if (addr < 0x8000) { WriteMbc(addr, val); return; }
            if (addr < 0xA000)
            {
                int vBase = cgbMode ? (vramBank * 0x2000) : 0;
                vram[vBase + (addr - 0x8000)] = val;
                return;
            }
            if (addr < 0xC000)
            {
                if (!ramEnabled) return;
                if (mbcType == 3 && ramBank >= 0x08 && ramBank <= 0x0C) { WriteMbc3RtcReg(ramBank, val); return; }
                if (ramBanks == 0) return;
                if (mbcType == 2)
                {
                    eram[addr & 0x01FF] = (byte)(val & 0x0F);
                    if (hasBattery) { ramDirty = true; lastRamWriteTick = Environment.TickCount; }
                    return;
                }
                int rb = (mbcType == 1 && mbcMode == 0) ? 0 : (ramBank % ramBanks);
                eram[rb * 0x2000 + (addr - 0xA000)] = val;
                if (hasBattery) { ramDirty = true; lastRamWriteTick = Environment.TickCount; }
                return;
            }
            if (addr < 0xD000) { wram[addr - 0xC000] = val; return; }
            if (addr < 0xE000) { wram[EffectiveWramBank() * 0x1000 + (addr - 0xD000)] = val; return; }
            if (addr < 0xF000) { wram[addr - 0xE000] = val; return; }
            if (addr < 0xFE00) { wram[EffectiveWramBank() * 0x1000 + (addr - 0xF000)] = val; return; }
            if (addr < 0xFEA0) { oam[addr - 0xFE00] = val; return; }
            if (addr < 0xFF00) return;
            if (addr < 0xFF80) { WriteIO(addr, val); return; }
            if (addr < 0xFFFF) { hram[addr - 0xFF80] = val; return; }
            ie = val;
        }

        private void WriteMbc(ushort addr, byte val)
        {
            if (mbcType == 0) return;

            if (mbcType == 1)
            {
                if (addr < 0x2000) ramEnabled = ((val & 0x0F) == 0x0A);
                else if (addr < 0x4000) { int b = val & 0x1F; romBank = (b == 0) ? 1 : b; }
                else if (addr < 0x6000) ramBank = val & 0x03;
                else mbcMode = val & 0x01;
            }
            else if (mbcType == 2 && addr < 0x4000)
            {
                if ((addr & 0x0100) == 0) ramEnabled = ((val & 0x0F) == 0x0A);
                else { int b = val & 0x0F; romBank = (b == 0) ? 1 : b; }
            }
            else if (mbcType == 3)
            {
                if (addr < 0x2000) ramEnabled = ((val & 0x0F) == 0x0A);
                else if (addr < 0x4000) { int b = val & 0x7F; romBank = (b == 0) ? 1 : b; }
                else if (addr < 0x6000) ramBank = val;
                else
                {
                    if (rtcLastLatchWrite == 0x00 && val == 0x01) LatchRtc();
                    rtcLastLatchWrite = val;
                }
            }
            else if (mbcType == 5)
            {
                if (addr < 0x2000) ramEnabled = ((val & 0x0F) == 0x0A);
                else if (addr < 0x3000) romBank = (romBank & 0x100) | val;
                else if (addr < 0x4000) romBank = (romBank & 0xFF) | ((val & 0x01) << 8);
                else if (addr < 0x6000) ramBank = val & 0x0F;
            }
        }

        private byte ReadIO(ushort addr)
        {
            if (addr >= 0xFF10 && addr <= 0xFF3F) return Audio.ReadReg(addr);

            byte cgbVal;
            if (TryReadCgbIO(addr, out cgbVal)) return cgbVal;

            switch (addr)
            {
                case 0xFF00:
                    if (sgbMode && joySelect == 0x30) return ReadSgbJoypadId();
                    SyncInput();
                    byte res = (byte)(0xC0 | joySelect | 0x0F);
                    if ((joySelect & 0x10) == 0) res &= (byte)(0xF0 | (joyDir & 0x0F));
                    if ((joySelect & 0x20) == 0) res &= (byte)(0xF0 | (joyBtn & 0x0F));
                    return res;
                case 0xFF01: return serialSb;
                case 0xFF02: return (byte)(serialSc | 0x7E);
                case 0xFF04: return (byte)(divCounter >> 8);
                case 0xFF05: return tima;
                case 0xFF06: return tma;
                case 0xFF07: return (byte)(tac | 0xF8);
                case 0xFF0F: return (byte)(ifReg | 0xE0);
                case 0xFF40: return lcdc;
                case 0xFF41:
                    return (byte)(0x80 | (stat & 0x78) | ((ly == lyc) ? 4 : 0) | ((lcdc & 0x80) != 0 ? (ppuMode & 3) : 0));
                case 0xFF42: return scy;
                case 0xFF43: return scx;
                case 0xFF44: return ly;
                case 0xFF45: return lyc;
                case 0xFF47: return bgp;
                case 0xFF48: return obp0;
                case 0xFF49: return obp1;
                case 0xFF4A: return wy;
                case 0xFF4B: return wx;
                default: return io[addr - 0xFF00];
            }
        }

        private void WriteIO(ushort addr, byte val)
        {
            if (addr >= 0xFF10 && addr <= 0xFF3F) { Audio.WriteReg(addr, val); return; }
            if (TryWriteCgbIO(addr, val)) return;

            switch (addr)
            {
                case 0xFF00:
                    if (sgbMode) WriteSgbJoypad(val);
                    joySelect = (byte)(val & 0x30);
                    break;
                case 0xFF01: serialSb = val; break;
                case 0xFF02:
                    serialSc = (byte)(val & 0x81);
                    if ((serialSc & 0x81) == 0x81)
                    {
                        lock (serialLock)
                        {
                            if (serialLog.Count >= 16384) serialLog.RemoveRange(0, 2048);
                            serialLog.Add(serialSb);
                            serialTotalBytes++;
                        }
                        serialTransferring = true;
                        serialCycles = 4096;
                    }
                    break;
                case 0xFF04: divCounter = 0; break;
                case 0xFF05: tima = val; break;
                case 0xFF06: tma = val; break;
                case 0xFF07: tac = (byte)(val & 0x07); break;
                case 0xFF0F: ifReg = (byte)(val & 0x1F); break;
                case 0xFF40:
                    bool wasOn = (lcdc & 0x80) != 0;
                    bool nowOn = (val & 0x80) != 0;
                    lcdc = val;
                    if (wasOn && !nowOn) { ly = 0; ppuCycles = 0; ppuMode = 0; winLine = 0; UpdateStatIrq(); }
                    else if (!wasOn && nowOn) { ly = 0; ppuCycles = 0; ppuMode = 2; winLine = 0; lcdOffFrames = 0; UpdateStatIrq(); }
                    break;
                case 0xFF41: stat = (byte)(val & 0x78); UpdateStatIrq(); break;
                case 0xFF42: scy = val; break;
                case 0xFF43: scx = val; break;
                case 0xFF44: break;
                case 0xFF45: lyc = val; UpdateStatIrq(); break;
                case 0xFF46:
                    ushort src = (ushort)(val << 8);
                    for (int i = 0; i < 0xA0; i++) oam[i] = ReadByte((ushort)(src + i));
                    break;
                case 0xFF47: bgp = val; break;
                case 0xFF48: obp0 = val; break;
                case 0xFF49: obp1 = val; break;
                case 0xFF4A: wy = val; break;
                case 0xFF4B: wx = val; break;
                default: io[addr - 0xFF00] = val; break;
            }
        }

        private void UpdateSerial(int cycles)
        {
            if (!serialTransferring) return;
            serialCycles -= cycles;
            if (serialCycles <= 0)
            {
                serialTransferring = false;
                serialSc &= 0x7F;
                serialSb = 0xFF;
                ifReg |= 0x08;
            }
        }

        private void UpdateTimers(int cycles)
        {
            divCounter = (divCounter + cycles) & 0xFFFF;
            if ((tac & 0x04) != 0)
            {
                int period = TimerPeriods[tac & 0x03];
                timaCounter += cycles;
                while (timaCounter >= period)
                {
                    timaCounter -= period;
                    if (tima == 0xFF) { tima = tma; ifReg |= 0x04; }
                    else tima++;
                }
            }
        }
    }
}