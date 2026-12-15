// core/Emulator.SaveState.cs - GbCgbV9Dev
// Save States binaris GBST v3 (DMG + CGB + RTC) retrocompatibles amb v1 i v2
// Codi creat per Gemini
using System;
using System.IO;

namespace GbCgbV9Dev
{
    public partial class Emulator
    {
        public byte[] SaveState()
        {
            lock (emuLock)
            {
                if (!romLoaded) throw new InvalidOperationException("No hi ha cap ROM carregada.");

                using (MemoryStream ms = new MemoryStream())
                using (BinaryWriter w = new BinaryWriter(ms))
                {
                    // Capcalera GBST versio 3
                    w.Write((byte)'G'); w.Write((byte)'B'); w.Write((byte)'S'); w.Write((byte)'T');
                    w.Write((int)3);
                    w.Write(romHash);

                    // Bloc v1: CPU, primers 8 KB VRAM/WRAM, ERAM, OAM, HRAM, IO, MBC, Timers, PPU, APU
                    w.Write(A); w.Write(F); w.Write(B); w.Write(C); w.Write(D); w.Write(E); w.Write(H); w.Write(L);
                    w.Write(SP); w.Write(PC); w.Write(ime); w.Write(eiPending); w.Write(halted);

                    w.Write(vram, 0, 0x2000);
                    w.Write(eram.Length);
                    w.Write(eram);
                    w.Write(wram, 0, 0x2000);
                    w.Write(oam);
                    w.Write(hram);
                    w.Write(io);
                    w.Write(ie); w.Write(ifReg);

                    w.Write(ramEnabled); w.Write(romBank); w.Write(ramBank); w.Write(mbcMode);
                    w.Write(divCounter); w.Write(timaCounter); w.Write(tima); w.Write(tma); w.Write(tac); w.Write(joySelect);
                    w.Write(lcdc); w.Write(stat); w.Write(scy); w.Write(scx); w.Write(ly); w.Write(lyc);
                    w.Write(bgp); w.Write(obp0); w.Write(obp1); w.Write(wy); w.Write(wx);
                    w.Write(ppuCycles); w.Write(ppuMode); w.Write(winLine); w.Write(prevStatIrq); w.Write(lcdOffFrames);

                    lock (frameLock)
                    {
                        for (int i = 0; i < frontBuffer.Length; i++) w.Write(frontBuffer[i]);
                    }
                    Audio.SaveState(w);

                    // Bloc v2: Port Serie
                    w.Write(serialSb); w.Write(serialSc); w.Write(serialTransferring); w.Write(serialCycles);

                    // Bloc v3: Bancs esteses CGB (VRAM Banc 1 + WRAM Bancs 2..7), HDMA, CRAM i MBC3 RTC
                    w.Write(vram, 0x2000, 0x2000);
                    w.Write(wram, 0x2000, 0x6000);

                    w.Write(cgbMode); w.Write(doubleSpeed); w.Write(speedSwitchArmed);
                    w.Write(vramBank); w.Write(wramBank);
                    w.Write(hdmaSrc); w.Write(hdmaDst); w.Write(hdmaRemain); w.Write(hdmaActive);
                    w.Write(bgPalRam); w.Write(objPalRam); w.Write(bcps); w.Write(ocps);

                    w.Write(rtcS); w.Write(rtcM); w.Write(rtcH); w.Write(rtcDl); w.Write(rtcDh);
                    w.Write(rtcLatchS); w.Write(rtcLatchM); w.Write(rtcLatchH); w.Write(rtcLatchDl); w.Write(rtcLatchDh);
                    w.Write(rtcLastLatchWrite); w.Write(rtcBaseUnixSec);

                    w.Flush();
                    return ms.ToArray();
                }
            }
        }

        public void LoadState(byte[] data)
        {
            if (data == null || data.Length < 12)
                throw new InvalidDataException("Fitxer de Save State no valid.");

            lock (emuLock)
            {
                if (!romLoaded) throw new InvalidOperationException("No hi ha cap ROM carregada.");

                using (MemoryStream ms = new MemoryStream(data))
                using (BinaryReader r = new BinaryReader(ms))
                {
                    if (r.ReadByte() != 'G' || r.ReadByte() != 'B' || r.ReadByte() != 'S' || r.ReadByte() != 'T')
                        throw new InvalidDataException("Capcalera de Save State desconeguda.");

                    int ver = r.ReadInt32();
                    if (ver < 1 || ver > 3)
                        throw new InvalidDataException("Versio de Save State no compatible.");

                    if (r.ReadUInt32() != romHash)
                        throw new InvalidOperationException("Aquest Save State pertany a una altra ROM.");

                    A = r.ReadByte(); F = r.ReadByte(); B = r.ReadByte(); C = r.ReadByte();
                    D = r.ReadByte(); E = r.ReadByte(); H = r.ReadByte(); L = r.ReadByte();
                    SP = r.ReadUInt16(); PC = r.ReadUInt16();
                    ime = r.ReadBoolean(); eiPending = r.ReadBoolean(); halted = r.ReadBoolean();

                    Array.Clear(vram, 0, vram.Length);
                    Buffer.BlockCopy(r.ReadBytes(0x2000), 0, vram, 0, 0x2000);

                    int eramLen = r.ReadInt32();
                    byte[] savedEram = r.ReadBytes(eramLen);
                    Array.Clear(eram, 0, eram.Length);
                    Buffer.BlockCopy(savedEram, 0, eram, 0, Math.Min(savedEram.Length, eram.Length));

                    Array.Clear(wram, 0, wram.Length);
                    Buffer.BlockCopy(r.ReadBytes(0x2000), 0, wram, 0, 0x2000);

                    Buffer.BlockCopy(r.ReadBytes(oam.Length), 0, oam, 0, oam.Length);
                    Buffer.BlockCopy(r.ReadBytes(hram.Length), 0, hram, 0, hram.Length);
                    Buffer.BlockCopy(r.ReadBytes(io.Length), 0, io, 0, io.Length);
                    ie = r.ReadByte(); ifReg = r.ReadByte();

                    ramEnabled = r.ReadBoolean(); romBank = r.ReadInt32(); ramBank = r.ReadInt32(); mbcMode = r.ReadInt32();
                    divCounter = r.ReadInt32(); timaCounter = r.ReadInt32();
                    tima = r.ReadByte(); tma = r.ReadByte(); tac = r.ReadByte(); joySelect = r.ReadByte();
                    lcdc = r.ReadByte(); stat = r.ReadByte(); scy = r.ReadByte(); scx = r.ReadByte();
                    ly = r.ReadByte(); lyc = r.ReadByte();
                    bgp = r.ReadByte(); obp0 = r.ReadByte(); obp1 = r.ReadByte(); wy = r.ReadByte(); wx = r.ReadByte();
                    ppuCycles = r.ReadInt32(); ppuMode = r.ReadInt32(); winLine = r.ReadInt32();
                    prevStatIrq = r.ReadBoolean(); lcdOffFrames = r.ReadInt32();

                    lock (frameLock)
                    {
                        for (int i = 0; i < frontBuffer.Length; i++)
                        {
                            int px = r.ReadInt32();
                            frontBuffer[i] = prevFrontBuffer[i] = backBuffer[i] = px;
                        }
                    }

                    Audio.LoadState(r);

                    if (ver >= 2 && ms.Position + 7 <= ms.Length)
                    {
                        serialSb = r.ReadByte(); serialSc = r.ReadByte();
                        serialTransferring = r.ReadBoolean(); serialCycles = r.ReadInt32();
                    }
                    else
                    {
                        serialSb = 0; serialSc = 0; serialTransferring = false; serialCycles = 0;
                    }

                    if (ver >= 3 && ms.Position + 0x8000 <= ms.Length)
                    {
                        Buffer.BlockCopy(r.ReadBytes(0x2000), 0, vram, 0x2000, 0x2000);
                        Buffer.BlockCopy(r.ReadBytes(0x6000), 0, wram, 0x2000, 0x6000);

                        cgbMode = r.ReadBoolean(); doubleSpeed = r.ReadBoolean(); speedSwitchArmed = r.ReadBoolean();
                        vramBank = r.ReadInt32(); wramBank = r.ReadInt32();
                        hdmaSrc = r.ReadUInt16(); hdmaDst = r.ReadUInt16(); hdmaRemain = r.ReadInt32(); hdmaActive = r.ReadBoolean();

                        Buffer.BlockCopy(r.ReadBytes(64), 0, bgPalRam, 0, 64);
                        Buffer.BlockCopy(r.ReadBytes(64), 0, objPalRam, 0, 64);
                        bcps = r.ReadByte(); ocps = r.ReadByte();

                        rtcS = r.ReadByte(); rtcM = r.ReadByte(); rtcH = r.ReadByte(); rtcDl = r.ReadByte(); rtcDh = r.ReadByte();
                        rtcLatchS = r.ReadByte(); rtcLatchM = r.ReadByte(); rtcLatchH = r.ReadByte(); rtcLatchDl = r.ReadByte(); rtcLatchDh = r.ReadByte();
                        rtcLastLatchWrite = r.ReadByte(); rtcBaseUnixSec = r.ReadInt64();
                        RebuildCgbPaletteCaches();
                    }
                    else
                    {
                        cgbMode = false;
                        ResetCgbHardware();
                    }

                    BreakTriggered = false;
                    LastBreakReason = "";
                    tempBreakpoint = -1;
                    if (hasBattery) { ramDirty = true; lastRamWriteTick = Environment.TickCount; }
                }
            }
        }
    }
}