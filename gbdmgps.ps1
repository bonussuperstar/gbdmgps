# ==============================================================================
# GameBoyDMG_Dev.ps1 (v8-Dev - GbDmgV8Dev) - PART 1 DE 2 (Nucli C#)
# Emulador autonom de Nintendo Game Boy (DMG-01) - Edicio Desenvolupadors (Fase 3)
# Inclou: Config JSON, VRAM/Tilemaps, Port Serie, Oscil·loscopi APU,
#         Depurador CPU SM83 (Desassemblador + .sym, Step, BP/WP O(1)),
#         Editor Hex, Inspector OAM, Cercador RAM/Cheats i Trace Logger
# Codi creat per Gemini
# ==============================================================================

param(
    [string]$RomPath = ""
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

if (-not ([System.Management.Automation.PSTypeName]'GbDmgV8Dev.Emulator').Type) {
    $refAssemblies = @(
        [System.Windows.Forms.Panel].Assembly.Location
        [System.Windows.Forms.IWin32Window].Assembly.Location
        [System.ComponentModel.Component].Assembly.Location
        [System.Drawing.Bitmap].Assembly.Location
        [System.Drawing.Color].Assembly.Location
        [System.Drawing.Rectangle].Assembly.Location
        [System.Drawing.Font].Assembly.Location
        [System.Drawing.Pen].Assembly.Location
    ) | Where-Object { $_ } | Select-Object -Unique

    $csharpCode = @'
// Nucli Game Boy DMG Dev (GbDmgV8Dev - Fase 3 completa) - Codi creat per Gemini
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

namespace GbDmgV8Dev
{
    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    public struct WAVEFORMATEX
    {
        public ushort wFormatTag, nChannels;
        public uint nSamplesPerSec, nAvgBytesPerSec;
        public ushort nBlockAlign, wBitsPerSample, cbSize;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct WAVEHDR
    {
        public IntPtr lpData;
        public uint dwBufferLength, dwBytesRecorded;
        public IntPtr dwUser;
        public uint dwFlags, dwLoops;
        public IntPtr lpNext, reserved;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct XINPUT_GAMEPAD
    {
        public ushort wButtons;
        public byte bLeftTrigger, bRightTrigger;
        public short sThumbLX, sThumbLY, sThumbRX, sThumbRY;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct XINPUT_STATE
    {
        public uint dwPacketNumber;
        public XINPUT_GAMEPAD Gamepad;
    }

    public struct PpuSnapshot
    {
        public byte Lcdc, Stat, Scx, Scy, Ly, Lyc, Wy, Wx, Bgp, Obp0, Obp1;
    }

    public struct CpuSnapshot
    {
        public byte A, F, B, C, D, E, H, L;
        public ushort SP, PC;
        public bool Ime, Halted;
        public byte Ie, IfReg, Ly, Lcdc, Stat;
        public int PpuMode, RomBank, RamBank, MbcType;
        public long TotalCycles;
    }

    public struct CheatEntry
    {
        public ushort Addr;
        public byte Value;
        public bool Enabled;
        public string Label;
    }

    public struct ApuChannelInfo
    {
        public bool Power;
        public int MasterVolL, MasterVolR;
        public byte Panning;
        public bool Ch1On; public double Ch1Hz; public int Ch1Vol, Ch1Duty;
        public bool Ch2On; public double Ch2Hz; public int Ch2Vol, Ch2Duty;
        public bool Ch3On; public double Ch3Hz; public int Ch3VolCode;
        public bool Ch4On; public int Ch4Vol; public bool Ch4Width7;
    }

    public static class NativeMethods
    {
        [DllImport("winmm.dll")] public static extern uint timeBeginPeriod(uint uPeriod);
        [DllImport("winmm.dll")] public static extern uint timeEndPeriod(uint uPeriod);
        [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
        [DllImport("dwmapi.dll")] public static extern int DwmFlush();

        [DllImport("winmm.dll")] public static extern uint waveOutGetNumDevs();
        [DllImport("winmm.dll")] public static extern int waveOutOpen(out IntPtr phwo, uint uDeviceID, ref WAVEFORMATEX pwfx, IntPtr dwCallback, IntPtr dwInstance, uint fdwOpen);
        [DllImport("winmm.dll")] public static extern int waveOutPrepareHeader(IntPtr hwo, IntPtr pwh, uint cbwh);
        [DllImport("winmm.dll")] public static extern int waveOutUnprepareHeader(IntPtr hwo, IntPtr pwh, uint cbwh);
        [DllImport("winmm.dll")] public static extern int waveOutWrite(IntPtr hwo, IntPtr pwh, uint cbwh);
        [DllImport("winmm.dll")] public static extern int waveOutReset(IntPtr hwo);
        [DllImport("winmm.dll")] public static extern int waveOutClose(IntPtr hwo);

        [DllImport("xinput1_4.dll", EntryPoint = "XInputGetState")] public static extern uint XInputGetState14(uint dwUserIndex, out XINPUT_STATE pState);
        [DllImport("xinput1_3.dll", EntryPoint = "XInputGetState")] public static extern uint XInputGetState13(uint dwUserIndex, out XINPUT_STATE pState);
        [DllImport("xinput9_1_0.dll", EntryPoint = "XInputGetState")] public static extern uint XInputGetState910(uint dwUserIndex, out XINPUT_STATE pState);
    }

    public class XInputReader
    {
        private const ushort BTN_DPAD_UP = 0x0001, BTN_DPAD_DOWN = 0x0002, BTN_DPAD_LEFT = 0x0004, BTN_DPAD_RIGHT = 0x0008;
        private const ushort BTN_START = 0x0010, BTN_BACK = 0x0020, BTN_RB = 0x0200;
        private const ushort BTN_A = 0x1000, BTN_B = 0x2000, BTN_X = 0x4000, BTN_Y = 0x8000;
        private const int STICK_DEADZONE = 8500;

        private int apiVersion = 0, activeSlot = -1, rescanCountdown = 0;
        public volatile bool SwapAB = false, Connected = false;
        public volatile int ConnectedIndex = -1;

        public XInputReader()
        {
            XINPUT_STATE dummy;
            try { NativeMethods.XInputGetState14(0, out dummy); apiVersion = 14; return; } catch { }
            try { NativeMethods.XInputGetState13(0, out dummy); apiVersion = 13; return; } catch { }
            try { NativeMethods.XInputGetState910(0, out dummy); apiVersion = 910; return; } catch { }
            apiVersion = 0;
        }

        private uint GetState(uint index, out XINPUT_STATE state)
        {
            state = new XINPUT_STATE();
            if (apiVersion == 14) return NativeMethods.XInputGetState14(index, out state);
            if (apiVersion == 13) return NativeMethods.XInputGetState13(index, out state);
            if (apiVersion == 910) return NativeMethods.XInputGetState910(index, out state);
            return 1167u;
        }

        public void Poll(out byte dirMask, out byte btnMask, out bool turbo)
        {
            dirMask = 0x0F; btnMask = 0x0F; turbo = false;
            if (apiVersion == 0) { Connected = false; ConnectedIndex = -1; return; }

            XINPUT_STATE st = new XINPUT_STATE();
            bool ok = false;

            if (activeSlot >= 0)
            {
                if (GetState((uint)activeSlot, out st) == 0u) ok = true;
                else { activeSlot = -1; rescanCountdown = 0; }
            }

            if (!ok)
            {
                if (rescanCountdown > 0) { rescanCountdown--; Connected = false; ConnectedIndex = -1; return; }
                for (uint i = 0; i < 4; i++)
                {
                    if (GetState(i, out st) == 0u) { activeSlot = (int)i; ok = true; break; }
                }
                if (!ok) { rescanCountdown = 60; Connected = false; ConnectedIndex = -1; return; }
            }

            Connected = true; ConnectedIndex = activeSlot;
            ushort b = st.Gamepad.wButtons;
            short lx = st.Gamepad.sThumbLX, ly = st.Gamepad.sThumbLY;

            if ((b & BTN_DPAD_RIGHT) != 0 || lx > STICK_DEADZONE)  dirMask &= unchecked((byte)~0x01);
            if ((b & BTN_DPAD_LEFT) != 0  || lx < -STICK_DEADZONE) dirMask &= unchecked((byte)~0x02);
            if ((b & BTN_DPAD_UP) != 0    || ly > STICK_DEADZONE)  dirMask &= unchecked((byte)~0x04);
            if ((b & BTN_DPAD_DOWN) != 0  || ly < -STICK_DEADZONE) dirMask &= unchecked((byte)~0x08);

            bool pressA = !SwapAB ? ((b & (BTN_A | BTN_Y)) != 0) : ((b & (BTN_B | BTN_Y)) != 0);
            bool pressB = !SwapAB ? ((b & (BTN_B | BTN_X)) != 0) : ((b & (BTN_A | BTN_X)) != 0);

            if (pressA)               btnMask &= unchecked((byte)~0x01);
            if (pressB)               btnMask &= unchecked((byte)~0x02);
            if ((b & BTN_BACK) != 0)  btnMask &= unchecked((byte)~0x04);
            if ((b & BTN_START) != 0) btnMask &= unchecked((byte)~0x08);

            turbo = (st.Gamepad.bRightTrigger > 80) || ((b & BTN_RB) != 0);
        }
    }

    public class WaveOutPlayer : IDisposable
    {
        private const uint WAVE_MAPPER = 0xFFFFFFFFu, CALLBACK_NULL = 0u;
        private const ushort WAVE_FORMAT_PCM = 1;
        private const int WHDR_DONE = 0x00000001;
        public const int SampleRate = 44100, BufferFrames = 512, BufferCount = 6;

        private class BufferSlot
        {
            public short[] Data;
            public GCHandle DataHandle;
            public IntPtr HeaderPtr;
            public bool Prepared, Submitted;
        }

        private readonly object audioLock = new object();
        private IntPtr hWaveOut = IntPtr.Zero;
        private BufferSlot[] slots;
        private short[] staging = new short[BufferFrames * 2];
        private int stagingPos = 0, writeCursor = 0, flagsOffset;
        private uint hdrSize;
        private bool disposed = false;

        public uint DeviceCount { get; private set; }
        public int OpenError { get; private set; }
        public int PrepareError { get; private set; }
        public int WriteError { get; private set; }
        public long BuffersSent { get; private set; }
        public volatile int RecentPeak = 0;
        public bool IsAvailable { get { return hWaveOut != IntPtr.Zero && PrepareError == 0; } }

        public WaveOutPlayer()
        {
            hdrSize = (uint)Marshal.SizeOf(typeof(WAVEHDR));
            flagsOffset = Marshal.OffsetOf(typeof(WAVEHDR), "dwFlags").ToInt32();
            DeviceCount = NativeMethods.waveOutGetNumDevs();

            WAVEFORMATEX fmt = new WAVEFORMATEX
            {
                wFormatTag = WAVE_FORMAT_PCM, nChannels = 2, nSamplesPerSec = SampleRate,
                wBitsPerSample = 16, nBlockAlign = 4, nAvgBytesPerSec = SampleRate * 4, cbSize = 0
            };

            OpenError = NativeMethods.waveOutOpen(out hWaveOut, WAVE_MAPPER, ref fmt, IntPtr.Zero, IntPtr.Zero, CALLBACK_NULL);
            if (OpenError != 0 && DeviceCount > 0)
                OpenError = NativeMethods.waveOutOpen(out hWaveOut, 0u, ref fmt, IntPtr.Zero, IntPtr.Zero, CALLBACK_NULL);
            if (OpenError != 0) { hWaveOut = IntPtr.Zero; return; }

            slots = new BufferSlot[BufferCount];
            for (int i = 0; i < BufferCount; i++)
            {
                BufferSlot s = new BufferSlot();
                s.Data = new short[BufferFrames * 2];
                s.DataHandle = GCHandle.Alloc(s.Data, GCHandleType.Pinned);
                s.HeaderPtr = Marshal.AllocHGlobal((int)hdrSize);
                WAVEHDR hdr = new WAVEHDR { lpData = s.DataHandle.AddrOfPinnedObject(), dwBufferLength = (uint)(s.Data.Length * 2) };
                Marshal.StructureToPtr(hdr, s.HeaderPtr, false);
                int prep = NativeMethods.waveOutPrepareHeader(hWaveOut, s.HeaderPtr, hdrSize);
                if (prep == 0) s.Prepared = true; else PrepareError = prep;
                slots[i] = s;
            }
        }

        private void ReclaimFinished()
        {
            if (slots == null) return;
            for (int i = 0; i < BufferCount; i++)
                if (slots[i].Submitted && (Marshal.ReadInt32(slots[i].HeaderPtr, flagsOffset) & WHDR_DONE) != 0)
                    slots[i].Submitted = false;
        }

        public int GetQueuedCount()
        {
            lock (audioLock)
            {
                if (hWaveOut == IntPtr.Zero || slots == null) return 0;
                ReclaimFinished();
                int q = 0;
                for (int i = 0; i < BufferCount; i++) if (slots[i].Submitted) q++;
                return q;
            }
        }

        public void PushSample(short left, short right, bool dropIfFull)
        {
            if (!IsAvailable || disposed) return;
            int absL = left == short.MinValue ? 32767 : Math.Abs(left);
            int absR = right == short.MinValue ? 32767 : Math.Abs(right);
            int pk = absL > absR ? absL : absR;
            if (pk > RecentPeak) RecentPeak = pk;

            lock (audioLock)
            {
                staging[stagingPos++] = left;
                staging[stagingPos++] = right;
                if (stagingPos >= staging.Length) { stagingPos = 0; SubmitStagingLocked(dropIfFull); }
            }
        }

        private void SubmitStagingLocked(bool dropIfFull)
        {
            ReclaimFinished();
            BufferSlot target = FindFreeSlot();
            if (target == null)
            {
                if (dropIfFull) return;
                for (int tries = 0; tries < 20 && target == null && !disposed; tries++)
                {
                    Monitor.Exit(audioLock); Thread.Sleep(2); Monitor.Enter(audioLock);
                    if (disposed) return;
                    ReclaimFinished(); target = FindFreeSlot();
                }
                if (target == null) return;
            }
            Buffer.BlockCopy(staging, 0, target.Data, 0, staging.Length * 2);
            int wr = NativeMethods.waveOutWrite(hWaveOut, target.HeaderPtr, hdrSize);
            if (wr == 0) { target.Submitted = true; BuffersSent++; } else WriteError = wr;
        }

        private BufferSlot FindFreeSlot()
        {
            for (int i = 0; i < BufferCount; i++)
            {
                int idx = (writeCursor + i) % BufferCount;
                if (slots[idx].Prepared && !slots[idx].Submitted) { writeCursor = (idx + 1) % BufferCount; return slots[idx]; }
            }
            return null;
        }

        public void PlayTestTone()
        {
            if (!IsAvailable || disposed) return;
            int totalSamples = (int)(SampleRate * 0.35);
            for (int i = 0; i < totalSamples; i++)
            {
                double env = i < 400 ? (i / 400.0) : (i > totalSamples - 1200 ? ((totalSamples - i) / 1200.0) : 1.0);
                short s = (short)(Math.Sin(2.0 * Math.PI * 440.0 * i / SampleRate) * 14000.0 * env);
                PushSample(s, s, false);
            }
        }

        public void FlushSilence()
        {
            lock (audioLock) { stagingPos = 0; Array.Clear(staging, 0, staging.Length); }
            RecentPeak = 0;
        }

        public void Dispose()
        {
            lock (audioLock)
            {
                if (disposed) return;
                disposed = true;
                if (hWaveOut != IntPtr.Zero)
                {
                    NativeMethods.waveOutReset(hWaveOut);
                    if (slots != null)
                    {
                        for (int i = 0; i < BufferCount; i++)
                        {
                            BufferSlot s = slots[i];
                            if (s != null)
                            {
                                if (s.Prepared) { NativeMethods.waveOutUnprepareHeader(hWaveOut, s.HeaderPtr, hdrSize); s.Prepared = false; }
                                if (s.HeaderPtr != IntPtr.Zero) { Marshal.FreeHGlobal(s.HeaderPtr); s.HeaderPtr = IntPtr.Zero; }
                                if (s.DataHandle.IsAllocated) s.DataHandle.Free();
                            }
                        }
                    }
                    NativeMethods.waveOutClose(hWaveOut);
                    hWaveOut = IntPtr.Zero;
                }
            }
        }
    }

    public class Apu
    {
        public const double BaseCyclesPerSample = 4194304.0 / WaveOutPlayer.SampleRate;
        public const int ScopeSamples = 256;

        private static readonly byte[,] DutyTable = { {0,0,0,0,0,0,0,1}, {1,0,0,0,0,0,0,1}, {1,0,0,0,0,1,1,1}, {0,1,1,1,1,1,1,0} };
        private static readonly int[] NoiseDivisors = { 8, 16, 32, 48, 64, 80, 96, 112 };
        private static readonly byte[] ReadMasks = { 0x80,0x3F,0x00,0xFF,0xBF, 0xFF,0x3F,0x00,0xFF,0xBF, 0x7F,0xFF,0x9F,0xFF,0xBF, 0xFF,0xFF,0x00,0x00,0xBF, 0x00,0x00,0x70 };

        private byte[] regs = new byte[0x20], waveRam = new byte[16];
        private bool power;
        private int fsCounter, fsStep;

        private bool ch1Enabled, ch1Dac, ch1LenEn, ch1EnvUp, ch1EnvRunning, ch1SweepNeg, ch1SweepEnabled, ch1SweepNegUsed;
        private int ch1Duty, ch1DutyPos, ch1Freq, ch1Timer, ch1Len, ch1Vol, ch1EnvInit, ch1EnvPeriod, ch1EnvTimer;
        private int ch1SweepPeriod, ch1SweepShift, ch1SweepTimer, ch1SweepShadow;

        private bool ch2Enabled, ch2Dac, ch2LenEn, ch2EnvUp, ch2EnvRunning;
        private int ch2Duty, ch2DutyPos, ch2Freq, ch2Timer, ch2Len, ch2Vol, ch2EnvInit, ch2EnvPeriod, ch2EnvTimer;

        private bool ch3Enabled, ch3Dac, ch3LenEn;
        private int ch3Freq, ch3Timer, ch3Len, ch3VolCode, ch3WavePos;
        private byte ch3SampleByte;

        private bool ch4Enabled, ch4Dac, ch4LenEn, ch4Width7, ch4EnvUp, ch4EnvRunning;
        private int ch4Timer, ch4Len, ch4Shift, ch4DivCode, ch4Vol, ch4EnvInit, ch4EnvPeriod, ch4EnvTimer;
        private ushort ch4Lfsr;

        private int masterVolL, masterVolR, mixCount;
        private byte panning;
        private double cyclesPerSample = BaseCyclesPerSample, sampleAccum;
        private float mixSumL, mixSumR, ch1Sum, ch2Sum, ch3Sum, ch4Sum, hpfCapL, hpfCapR;

        private readonly float[] scopeCh1 = new float[ScopeSamples], scopeCh2 = new float[ScopeSamples], scopeCh3 = new float[ScopeSamples], scopeCh4 = new float[ScopeSamples];
        private volatile int scopeWritePos = 0;

        public volatile bool ScopeCaptureEnabled = false, Muted = false;
        public volatile float UserVolume = 0.75f;
        public volatile bool EnableCh1 = true, EnableCh2 = true, EnableCh3 = true, EnableCh4 = true;

        private WaveOutPlayer player;
        public Apu(WaveOutPlayer player) { this.player = player; Reset(); }
        public void SetRateSkew(double skew) { cyclesPerSample = BaseCyclesPerSample * skew; }

        public void CopyScopeSnapshot(float[] dst1, float[] dst2, float[] dst3, float[] dst4, byte[] dstWave, out ApuChannelInfo info)
        {
            int pos = scopeWritePos;
            for (int i = 0; i < ScopeSamples; i++)
            {
                int idx = (pos + i) & (ScopeSamples - 1);
                dst1[i] = scopeCh1[idx]; dst2[i] = scopeCh2[idx]; dst3[i] = scopeCh3[idx]; dst4[i] = scopeCh4[idx];
            }
            Buffer.BlockCopy(waveRam, 0, dstWave, 0, 16);

            info = new ApuChannelInfo
            {
                Power = power, MasterVolL = masterVolL, MasterVolR = masterVolR, Panning = panning,
                Ch1On = power && ch1Enabled && ch1Dac && EnableCh1, Ch1Hz = (2048 - ch1Freq) > 0 ? (131072.0 / (2048 - ch1Freq)) : 0.0, Ch1Vol = ch1Vol, Ch1Duty = ch1Duty,
                Ch2On = power && ch2Enabled && ch2Dac && EnableCh2, Ch2Hz = (2048 - ch2Freq) > 0 ? (131072.0 / (2048 - ch2Freq)) : 0.0, Ch2Vol = ch2Vol, Ch2Duty = ch2Duty,
                Ch3On = power && ch3Enabled && ch3Dac && EnableCh3 && ch3VolCode != 0, Ch3Hz = (2048 - ch3Freq) > 0 ? (65536.0 / (2048 - ch3Freq)) : 0.0, Ch3VolCode = ch3VolCode,
                Ch4On = power && ch4Enabled && ch4Dac && EnableCh4, Ch4Vol = ch4Vol, Ch4Width7 = ch4Width7
            };
        }

        public void SaveState(BinaryWriter w)
        {
            w.Write(regs); w.Write(waveRam); w.Write(power); w.Write(fsCounter); w.Write(fsStep);
            w.Write(ch1Enabled); w.Write(ch1Dac); w.Write(ch1LenEn); w.Write(ch1Duty); w.Write(ch1DutyPos); w.Write(ch1Freq); w.Write(ch1Timer); w.Write(ch1Len);
            w.Write(ch1Vol); w.Write(ch1EnvInit); w.Write(ch1EnvPeriod); w.Write(ch1EnvTimer); w.Write(ch1EnvUp); w.Write(ch1EnvRunning);
            w.Write(ch1SweepPeriod); w.Write(ch1SweepShift); w.Write(ch1SweepTimer); w.Write(ch1SweepShadow); w.Write(ch1SweepNeg); w.Write(ch1SweepEnabled); w.Write(ch1SweepNegUsed);
            w.Write(ch2Enabled); w.Write(ch2Dac); w.Write(ch2LenEn); w.Write(ch2Duty); w.Write(ch2DutyPos); w.Write(ch2Freq); w.Write(ch2Timer); w.Write(ch2Len);
            w.Write(ch2Vol); w.Write(ch2EnvInit); w.Write(ch2EnvPeriod); w.Write(ch2EnvTimer); w.Write(ch2EnvUp); w.Write(ch2EnvRunning);
            w.Write(ch3Enabled); w.Write(ch3Dac); w.Write(ch3LenEn); w.Write(ch3Freq); w.Write(ch3Timer); w.Write(ch3Len); w.Write(ch3VolCode); w.Write(ch3WavePos); w.Write(ch3SampleByte);
            w.Write(ch4Enabled); w.Write(ch4Dac); w.Write(ch4LenEn); w.Write(ch4Timer); w.Write(ch4Len); w.Write(ch4Shift); w.Write(ch4DivCode);
            w.Write(ch4Width7); w.Write(ch4Lfsr); w.Write(ch4Vol); w.Write(ch4EnvInit); w.Write(ch4EnvPeriod); w.Write(ch4EnvTimer); w.Write(ch4EnvUp); w.Write(ch4EnvRunning);
            w.Write(masterVolL); w.Write(masterVolR); w.Write(panning);
        }

        public void LoadState(BinaryReader r)
        {
            Buffer.BlockCopy(r.ReadBytes(regs.Length), 0, regs, 0, regs.Length);
            Buffer.BlockCopy(r.ReadBytes(waveRam.Length), 0, waveRam, 0, waveRam.Length);
            power = r.ReadBoolean(); fsCounter = r.ReadInt32(); fsStep = r.ReadInt32();
            ch1Enabled = r.ReadBoolean(); ch1Dac = r.ReadBoolean(); ch1LenEn = r.ReadBoolean(); ch1Duty = r.ReadInt32(); ch1DutyPos = r.ReadInt32(); ch1Freq = r.ReadInt32(); ch1Timer = r.ReadInt32(); ch1Len = r.ReadInt32();
            ch1Vol = r.ReadInt32(); ch1EnvInit = r.ReadInt32(); ch1EnvPeriod = r.ReadInt32(); ch1EnvTimer = r.ReadInt32(); ch1EnvUp = r.ReadBoolean(); ch1EnvRunning = r.ReadBoolean();
            ch1SweepPeriod = r.ReadInt32(); ch1SweepShift = r.ReadInt32(); ch1SweepTimer = r.ReadInt32(); ch1SweepShadow = r.ReadInt32(); ch1SweepNeg = r.ReadBoolean(); ch1SweepEnabled = r.ReadBoolean(); ch1SweepNegUsed = r.ReadBoolean();
            ch2Enabled = r.ReadBoolean(); ch2Dac = r.ReadBoolean(); ch2LenEn = r.ReadBoolean(); ch2Duty = r.ReadInt32(); ch2DutyPos = r.ReadInt32(); ch2Freq = r.ReadInt32(); ch2Timer = r.ReadInt32(); ch2Len = r.ReadInt32();
            ch2Vol = r.ReadInt32(); ch2EnvInit = r.ReadInt32(); ch2EnvPeriod = r.ReadInt32(); ch2EnvTimer = r.ReadInt32(); ch2EnvUp = r.ReadBoolean(); ch2EnvRunning = r.ReadBoolean();
            ch3Enabled = r.ReadBoolean(); ch3Dac = r.ReadBoolean(); ch3LenEn = r.ReadBoolean(); ch3Freq = r.ReadInt32(); ch3Timer = r.ReadInt32(); ch3Len = r.ReadInt32(); ch3VolCode = r.ReadInt32(); ch3WavePos = r.ReadInt32(); ch3SampleByte = r.ReadByte();
            ch4Enabled = r.ReadBoolean(); ch4Dac = r.ReadBoolean(); ch4LenEn = r.ReadBoolean(); ch4Timer = r.ReadInt32(); ch4Len = r.ReadInt32(); ch4Shift = r.ReadInt32(); ch4DivCode = r.ReadInt32();
            ch4Width7 = r.ReadBoolean(); ch4Lfsr = r.ReadUInt16(); ch4Vol = r.ReadInt32(); ch4EnvInit = r.ReadInt32(); ch4EnvPeriod = r.ReadInt32(); ch4EnvTimer = r.ReadInt32(); ch4EnvUp = r.ReadBoolean(); ch4EnvRunning = r.ReadBoolean();
            masterVolL = r.ReadInt32(); masterVolR = r.ReadInt32(); panning = r.ReadByte();
            sampleAccum = 0.0; mixSumL = mixSumR = ch1Sum = ch2Sum = ch3Sum = ch4Sum = hpfCapL = hpfCapR = 0f; mixCount = 0;
            if (player != null) player.FlushSilence();
        }

        public string GetDiagnosticText()
        {
            return string.Format(
                "waveOut:\n  Dispositius detectats : {0}\n  OpenError             : {1}\n  PrepareError          : {2}\n  WriteError            : {3}\n  Buffers enviats       : {4}\n  Buffers en cua        : {5}\n  Pic PCM recent        : {6} / 32767\n\n" +
                "APU Game Boy:\n  NR52 (Power)          : {7}\n  NR50 (Vol L / R)      : {8} / {9}\n  NR51 (Panning)        : 0x{10:X2}\n  Canals actius         : CH1={11} CH2={12} CH3={13} CH4={14}",
                player != null ? player.DeviceCount : 0, player != null ? player.OpenError : -1, player != null ? player.PrepareError : -1,
                player != null ? player.WriteError : -1, player != null ? player.BuffersSent : 0, player != null ? player.GetQueuedCount() : 0,
                player != null ? player.RecentPeak : 0, power ? "ON" : "OFF", masterVolL, masterVolR, panning,
                ch1Enabled ? "ON" : "off", ch2Enabled ? "ON" : "off", ch3Enabled ? "ON" : "off", ch4Enabled ? "ON" : "off");
        }

        public void Reset()
        {
            Array.Clear(regs, 0, regs.Length);
            for (int i = 0; i < 16; i++) waveRam[i] = (byte)((i & 1) == 0 ? 0x00 : 0xFF);
            Array.Clear(scopeCh1, 0, ScopeSamples); Array.Clear(scopeCh2, 0, ScopeSamples);
            Array.Clear(scopeCh3, 0, ScopeSamples); Array.Clear(scopeCh4, 0, ScopeSamples);
            DisableAllChannels(); power = true; fsCounter = 0; fsStep = 0;
            WriteReg(0xFF26, 0x80);
            WriteReg(0xFF10, 0x80); WriteReg(0xFF11, 0xBF); WriteReg(0xFF12, 0xF3); WriteReg(0xFF14, 0xBF);
            WriteReg(0xFF16, 0x3F); WriteReg(0xFF17, 0x00); WriteReg(0xFF19, 0xBF);
            WriteReg(0xFF1A, 0x7F); WriteReg(0xFF1B, 0xFF); WriteReg(0xFF1C, 0x9F); WriteReg(0xFF1E, 0xBF);
            WriteReg(0xFF20, 0xFF); WriteReg(0xFF21, 0x00); WriteReg(0xFF22, 0x00); WriteReg(0xFF23, 0xBF);
            WriteReg(0xFF24, 0x77); WriteReg(0xFF25, 0xF3);
            ch1Enabled = ch2Enabled = ch3Enabled = ch4Enabled = false;
            sampleAccum = 0.0; mixSumL = mixSumR = ch1Sum = ch2Sum = ch3Sum = ch4Sum = hpfCapL = hpfCapR = 0f; mixCount = 0;
        }

        private void DisableAllChannels()
        {
            ch1Enabled = ch1Dac = ch1LenEn = ch1EnvUp = ch1EnvRunning = ch1SweepNeg = ch1SweepEnabled = ch1SweepNegUsed = false;
            ch1Duty = ch1DutyPos = ch1Freq = ch1Timer = ch1Len = ch1Vol = ch1EnvInit = ch1EnvPeriod = ch1EnvTimer = ch1SweepPeriod = ch1SweepShift = ch1SweepTimer = ch1SweepShadow = 0;
            ch2Enabled = ch2Dac = ch2LenEn = ch2EnvUp = ch2EnvRunning = false;
            ch2Duty = ch2DutyPos = ch2Freq = ch2Timer = ch2Len = ch2Vol = ch2EnvInit = ch2EnvPeriod = ch2EnvTimer = 0;
            ch3Enabled = ch3Dac = ch3LenEn = false; ch3Freq = ch3Timer = ch3Len = ch3VolCode = ch3WavePos = 0; ch3SampleByte = 0;
            ch4Enabled = ch4Dac = ch4LenEn = ch4Width7 = ch4EnvUp = ch4EnvRunning = false;
            ch4Timer = ch4Len = ch4Shift = ch4DivCode = ch4Vol = ch4EnvInit = ch4EnvPeriod = ch4EnvTimer = 0; ch4Lfsr = 0x7FFF;
            masterVolL = masterVolR = 0; panning = 0;
        }

        public byte ReadReg(ushort addr)
        {
            if (addr >= 0xFF30 && addr <= 0xFF3F) return waveRam[addr - 0xFF30];
            int idx = addr - 0xFF10;
            if (idx < 0 || idx > 0x16) return 0xFF;
            if (addr == 0xFF26)
            {
                byte st = (byte)(power ? 0x80 : 0x00);
                if (ch1Enabled) st |= 1; if (ch2Enabled) st |= 2; if (ch3Enabled) st |= 4; if (ch4Enabled) st |= 8;
                return (byte)(st | 0x70);
            }
            return (byte)(regs[idx] | ReadMasks[idx]);
        }

        public void WriteReg(ushort addr, byte val)
        {
            if (addr >= 0xFF30 && addr <= 0xFF3F) { waveRam[addr - 0xFF30] = val; return; }
            if (addr == 0xFF26)
            {
                bool nextPower = (val & 0x80) != 0;
                if (power && !nextPower) { Array.Clear(regs, 0, regs.Length); DisableAllChannels(); }
                else if (!power && nextPower) fsStep = 0;
                power = nextPower; return;
            }
            if (!power)
            {
                if (addr == 0xFF11) ch1Len = 64 - (val & 0x3F);
                else if (addr == 0xFF16) ch2Len = 64 - (val & 0x3F);
                else if (addr == 0xFF1B) ch3Len = 256 - val;
                else if (addr == 0xFF20) ch4Len = 64 - (val & 0x3F);
                return;
            }
            int idx = addr - 0xFF10;
            if (idx < 0 || idx >= regs.Length) return;
            regs[idx] = val;

            switch (addr)
            {
                case 0xFF10:
                    ch1SweepPeriod = (val >> 4) & 7;
                    bool newNeg = (val & 0x08) != 0;
                    if (ch1SweepNegUsed && ch1SweepNeg && !newNeg) ch1Enabled = false;
                    ch1SweepNeg = newNeg; ch1SweepShift = val & 7; break;
                case 0xFF11: ch1Duty = (val >> 6) & 3; ch1Len = 64 - (val & 0x3F); break;
                case 0xFF12: ch1EnvInit = (val >> 4) & 0x0F; ch1EnvUp = (val & 0x08) != 0; ch1EnvPeriod = val & 7; ch1Dac = (val & 0xF8) != 0; if (!ch1Dac) ch1Enabled = false; break;
                case 0xFF13: ch1Freq = (ch1Freq & 0x700) | val; break;
                case 0xFF14: ch1Freq = (ch1Freq & 0xFF) | ((val & 7) << 8); ch1LenEn = (val & 0x40) != 0; if ((val & 0x80) != 0) TriggerCh1(); break;
                case 0xFF16: ch2Duty = (val >> 6) & 3; ch2Len = 64 - (val & 0x3F); break;
                case 0xFF17: ch2EnvInit = (val >> 4) & 0x0F; ch2EnvUp = (val & 0x08) != 0; ch2EnvPeriod = val & 7; ch2Dac = (val & 0xF8) != 0; if (!ch2Dac) ch2Enabled = false; break;
                case 0xFF18: ch2Freq = (ch2Freq & 0x700) | val; break;
                case 0xFF19: ch2Freq = (ch2Freq & 0xFF) | ((val & 7) << 8); ch2LenEn = (val & 0x40) != 0; if ((val & 0x80) != 0) TriggerCh2(); break;
                case 0xFF1A: ch3Dac = (val & 0x80) != 0; if (!ch3Dac) ch3Enabled = false; break;
                case 0xFF1B: ch3Len = 256 - val; break;
                case 0xFF1C: ch3VolCode = (val >> 5) & 3; break;
                case 0xFF1D: ch3Freq = (ch3Freq & 0x700) | val; break;
                case 0xFF1E: ch3Freq = (ch3Freq & 0xFF) | ((val & 7) << 8); ch3LenEn = (val & 0x40) != 0; if ((val & 0x80) != 0) TriggerCh3(); break;
                case 0xFF20: ch4Len = 64 - (val & 0x3F); break;
                case 0xFF21: ch4EnvInit = (val >> 4) & 0x0F; ch4EnvUp = (val & 0x08) != 0; ch4EnvPeriod = val & 7; ch4Dac = (val & 0xF8) != 0; if (!ch4Dac) ch4Enabled = false; break;
                case 0xFF22: ch4Shift = (val >> 4) & 0x0F; ch4Width7 = (val & 0x08) != 0; ch4DivCode = val & 7; break;
                case 0xFF23: ch4LenEn = (val & 0x40) != 0; if ((val & 0x80) != 0) TriggerCh4(); break;
                case 0xFF24: masterVolL = (val >> 4) & 7; masterVolR = val & 7; break;
                case 0xFF25: panning = val; break;
            }
        }

        private void TriggerCh1()
        {
            ch1Enabled = ch1Dac; if (ch1Len == 0) ch1Len = 64;
            ch1Timer = (2048 - ch1Freq) * 4; ch1Vol = ch1EnvInit;
            ch1EnvTimer = (ch1EnvPeriod == 0) ? 8 : ch1EnvPeriod; ch1EnvRunning = true;
            ch1SweepShadow = ch1Freq; ch1SweepTimer = (ch1SweepPeriod == 0) ? 8 : ch1SweepPeriod;
            ch1SweepEnabled = (ch1SweepPeriod != 0 || ch1SweepShift != 0); ch1SweepNegUsed = false;
            if (ch1SweepShift != 0 && CalcSweepFreq() > 2047) ch1Enabled = false;
        }

        private int CalcSweepFreq()
        {
            int delta = ch1SweepShadow >> ch1SweepShift;
            if (ch1SweepNeg) { ch1SweepNegUsed = true; return ch1SweepShadow - delta; }
            return ch1SweepShadow + delta;
        }

        private void TriggerCh2()
        {
            ch2Enabled = ch2Dac; if (ch2Len == 0) ch2Len = 64;
            ch2Timer = (2048 - ch2Freq) * 4; ch2Vol = ch2EnvInit;
            ch2EnvTimer = (ch2EnvPeriod == 0) ? 8 : ch2EnvPeriod; ch2EnvRunning = true;
        }

        private void TriggerCh3()
        {
            ch3Enabled = ch3Dac; if (ch3Len == 0) ch3Len = 256;
            ch3Timer = (2048 - ch3Freq) * 2; ch3WavePos = 0; ch3SampleByte = waveRam[0];
        }

        private void TriggerCh4()
        {
            ch4Enabled = ch4Dac; if (ch4Len == 0) ch4Len = 64;
            ch4Timer = NoiseDivisors[ch4DivCode] << ch4Shift; ch4Lfsr = 0x7FFF; ch4Vol = ch4EnvInit;
            ch4EnvTimer = (ch4EnvPeriod == 0) ? 8 : ch4EnvPeriod; ch4EnvRunning = true;
        }

        private void StepFrameSequencer()
        {
            if ((fsStep & 1) == 0)
            {
                if (ch1LenEn && ch1Len > 0 && --ch1Len == 0) ch1Enabled = false;
                if (ch2LenEn && ch2Len > 0 && --ch2Len == 0) ch2Enabled = false;
                if (ch3LenEn && ch3Len > 0 && --ch3Len == 0) ch3Enabled = false;
                if (ch4LenEn && ch4Len > 0 && --ch4Len == 0) ch4Enabled = false;
            }
            if (fsStep == 2 || fsStep == 6)
            {
                if (ch1SweepTimer > 0) ch1SweepTimer--;
                if (ch1SweepTimer == 0)
                {
                    ch1SweepTimer = (ch1SweepPeriod == 0) ? 8 : ch1SweepPeriod;
                    if (ch1SweepEnabled && ch1SweepPeriod > 0)
                    {
                        int nf = CalcSweepFreq();
                        if (nf <= 2047 && ch1SweepShift > 0)
                        {
                            ch1SweepShadow = nf; ch1Freq = nf;
                            regs[3] = (byte)(nf & 0xFF); regs[4] = (byte)((regs[4] & 0xF8) | ((nf >> 8) & 7));
                            if (CalcSweepFreq() > 2047) ch1Enabled = false;
                        }
                        else if (nf > 2047) ch1Enabled = false;
                    }
                }
            }
            if (fsStep == 7)
            {
                if (ch1EnvPeriod > 0 && ch1EnvRunning && --ch1EnvTimer <= 0) { ch1EnvTimer = ch1EnvPeriod; if (ch1EnvUp && ch1Vol < 15) ch1Vol++; else if (!ch1EnvUp && ch1Vol > 0) ch1Vol--; else ch1EnvRunning = false; }
                if (ch2EnvPeriod > 0 && ch2EnvRunning && --ch2EnvTimer <= 0) { ch2EnvTimer = ch2EnvPeriod; if (ch2EnvUp && ch2Vol < 15) ch2Vol++; else if (!ch2EnvUp && ch2Vol > 0) ch2Vol--; else ch2EnvRunning = false; }
                if (ch4EnvPeriod > 0 && ch4EnvRunning && --ch4EnvTimer <= 0) { ch4EnvTimer = ch4EnvPeriod; if (ch4EnvUp && ch4Vol < 15) ch4Vol++; else if (!ch4EnvUp && ch4Vol > 0) ch4Vol--; else ch4EnvRunning = false; }
            }
            fsStep = (fsStep + 1) & 7;
        }

        public void Step(int cycles, bool dropAudioIfFull)
        {
            while (cycles > 0)
            {
                int step = (cycles >= 4) ? 4 : cycles;
                cycles -= step;
                float c1 = 0f, c2 = 0f, c3 = 0f, c4 = 0f;

                if (power)
                {
                    fsCounter += step;
                    if (fsCounter >= 8192) { fsCounter -= 8192; StepFrameSequencer(); }
                    if (ch1Enabled) { ch1Timer -= step; while (ch1Timer <= 0) { ch1Timer += (2048 - ch1Freq) * 4; ch1DutyPos = (ch1DutyPos + 1) & 7; } }
                    if (ch2Enabled) { ch2Timer -= step; while (ch2Timer <= 0) { ch2Timer += (2048 - ch2Freq) * 4; ch2DutyPos = (ch2DutyPos + 1) & 7; } }
                    if (ch3Enabled)
                    {
                        ch3Timer -= step;
                        while (ch3Timer <= 0)
                        {
                            int p = (2048 - ch3Freq) * 2; ch3Timer += (p > 0) ? p : 2;
                            ch3WavePos = (ch3WavePos + 1) & 31; ch3SampleByte = waveRam[ch3WavePos >> 1];
                        }
                    }
                    if (ch4Enabled && ch4Shift < 14)
                    {
                        ch4Timer -= step;
                        while (ch4Timer <= 0)
                        {
                            int p = NoiseDivisors[ch4DivCode] << ch4Shift; ch4Timer += (p > 0) ? p : 8;
                            int xorBit = (ch4Lfsr & 1) ^ ((ch4Lfsr >> 1) & 1);
                            ch4Lfsr = (ushort)((ch4Lfsr >> 1) | (xorBit << 14));
                            if (ch4Width7) ch4Lfsr = (ushort)((ch4Lfsr & ~(1 << 6)) | (xorBit << 6));
                        }
                    }

                    if (ch1Dac && EnableCh1) c1 = (((ch1Enabled && DutyTable[ch1Duty, ch1DutyPos] != 0) ? ch1Vol : 0) / 7.5f) - 1.0f;
                    if (ch2Dac && EnableCh2) c2 = (((ch2Enabled && DutyTable[ch2Duty, ch2DutyPos] != 0) ? ch2Vol : 0) / 7.5f) - 1.0f;
                    if (ch3Dac && EnableCh3)
                    {
                        int s = 0;
                        if (ch3Enabled && ch3VolCode != 0)
                        {
                            int nib = ((ch3WavePos & 1) == 0) ? (ch3SampleByte >> 4) : (ch3SampleByte & 0x0F);
                            s = (ch3VolCode == 1) ? nib : (ch3VolCode == 2 ? (nib >> 1) : (nib >> 2));
                        }
                        c3 = (s / 7.5f) - 1.0f;
                    }
                    if (ch4Dac && EnableCh4) c4 = (((ch4Enabled && (ch4Lfsr & 1) == 0) ? ch4Vol : 0) / 7.5f) - 1.0f;

                    float left = 0f, right = 0f;
                    if ((panning & 0x10) != 0) left += c1; if ((panning & 0x20) != 0) left += c2; if ((panning & 0x40) != 0) left += c3; if ((panning & 0x80) != 0) left += c4;
                    if ((panning & 0x01) != 0) right += c1; if ((panning & 0x02) != 0) right += c2; if ((panning & 0x04) != 0) right += c3; if ((panning & 0x08) != 0) right += c4;

                    mixSumL += left * ((masterVolL + 1) / 32.0f);
                    mixSumR += right * ((masterVolR + 1) / 32.0f);

                    if (ScopeCaptureEnabled)
                    {
                        ch1Sum += (ch1Enabled && ch1Dac && EnableCh1) ? ((DutyTable[ch1Duty, ch1DutyPos] != 0 ? 1f : -1f) * (ch1Vol / 15.0f)) : 0f;
                        ch2Sum += (ch2Enabled && ch2Dac && EnableCh2) ? ((DutyTable[ch2Duty, ch2DutyPos] != 0 ? 1f : -1f) * (ch2Vol / 15.0f)) : 0f;
                        ch3Sum += (ch3Enabled && ch3Dac && EnableCh3 && ch3VolCode != 0) ? c3 : 0f;
                        ch4Sum += (ch4Enabled && ch4Dac && EnableCh4) ? (((ch4Lfsr & 1) == 0 ? 1f : -1f) * (ch4Vol / 15.0f)) : 0f;
                    }
                }

                mixCount++; sampleAccum += step;
                if (sampleAccum >= cyclesPerSample)
                {
                    sampleAccum -= cyclesPerSample;
                    float inv = (mixCount > 0) ? (1.0f / mixCount) : 0f;
                    float inL = mixSumL * inv, inR = mixSumR * inv;

                    if (ScopeCaptureEnabled)
                    {
                        int wp = scopeWritePos;
                        scopeCh1[wp] = ch1Sum * inv; scopeCh2[wp] = ch2Sum * inv; scopeCh3[wp] = ch3Sum * inv; scopeCh4[wp] = ch4Sum * inv;
                        scopeWritePos = (wp + 1) & (ScopeSamples - 1);
                    }

                    mixSumL = mixSumR = ch1Sum = ch2Sum = ch3Sum = ch4Sum = 0f; mixCount = 0;
                    float outL = inL - hpfCapL; hpfCapL = inL - outL * 0.996f;
                    float outR = inR - hpfCapR; hpfCapR = inR - outR * 0.996f;

                    short sL = 0, sR = 0;
                    if (!Muted && player != null && player.IsAvailable)
                    {
                        float gain = UserVolume * 28000.0f;
                        int iL = (int)(outL * gain), iR = (int)(outR * gain);
                        sL = (short)(iL > 32767 ? 32767 : (iL < -32767 ? -32767 : iL));
                        sR = (short)(iR > 32767 ? 32767 : (iR < -32767 ? -32767 : iR));
                    }
                    if (player != null && player.IsAvailable) player.PushSample(sL, sR, dropAudioIfFull);
                }
            }
        }
    }

    public class Emulator
    {
        private readonly object emuLock = new object(), frameLock = new object(), keyLock = new object(), serialLock = new object();
        public readonly Apu Audio;

        // Fase 1: Capes PPU
        public volatile bool LayerBg = true, LayerWin = true, LayerObj = true;

        // Fase 2: Breakpoints i Watchpoints O(1)
        private readonly bool[] execBreakpoints = new bool[65536], writeWatchpoints = new bool[65536];
        private int bpCount = 0, wpCount = 0, tempBreakpoint = -1;
        private volatile bool hasBreakpoints = false, hasWatchpoints = false;
        private bool skipNextBreakpoint = false, inPoke = false;
        private ushort currentOpPc = 0x0100;
        private long totalCycles = 0;
        public volatile bool BreakTriggered = false;
        public volatile string LastBreakReason = "";

        // Fase 3: Simbols .sym, Cercador RAM/Cheats i Trace Logger
        private readonly Dictionary<int, string> symbolsByBankAddr = new Dictionary<int, string>();
        private readonly Dictionary<string, ushort> symbolToAddr = new Dictionary<string, ushort>(StringComparer.OrdinalIgnoreCase);
        private volatile bool hasSymbols = false;
        private List<ushort> searchAddrs = new List<ushort>();
        private readonly byte[] searchSnapshot = new byte[65536];
        private readonly List<CheatEntry> cheats = new List<CheatEntry>();
        private volatile bool hasCheats = false;
        private StreamWriter traceWriter = null;
        private volatile bool traceEnabled = false;
        public long TraceLinesWritten { get; private set; }
        public bool IsTracing { get { return traceEnabled; } }
        public int SymbolCount { get { return symbolsByBankAddr.Count; } }

        private static readonly string[] Reg8Names = { "B", "C", "D", "E", "H", "L", "(HL)", "A" };
        private static readonly string[] AluNames = { "ADD A, ", "ADC A, ", "SUB ", "SBC A, ", "AND ", "XOR ", "OR ", "CP " };
        private static readonly string[] CbRotNames = { "RLC", "RRC", "RL", "RR", "SLA", "SRA", "SWAP", "SRL" };
        private static readonly string[] CondNames = { "NZ", "Z", "NC", "C" };
        private static readonly int[] TimerPeriods = { 1024, 16, 64, 256 };

        private byte A, F, B, C, D, E, H, L;
        private ushort SP, PC;
        private bool ime, eiPending, halted;

        private byte[] rom = new byte[0x8000], vram = new byte[0x2000], eram = new byte[0x2000], wram = new byte[0x2000];
        private byte[] oam = new byte[0xA0], hram = new byte[0x7F], io = new byte[0x80];
        private uint romHash = 0;
        private byte ie, ifReg;

        private int mbcType, romBanks = 2, ramBanks = 0, romBank = 1, ramBank = 0, mbcMode = 0, lastRamWriteTick = 0;
        private bool hasBattery, ramEnabled, ramDirty = false;

        private int divCounter, timaCounter, serialCycles;
        private byte tima, tma, tac, serialSb, serialSc;
        private bool serialTransferring;
        private readonly List<byte> serialLog = new List<byte>();
        private long serialTotalBytes = 0;

        private byte joySelect = 0x30, joyDir = 0x0F, joyBtn = 0x0F, kbDir = 0x0F, kbBtn = 0x0F, padDir = 0x0F, padBtn = 0x0F;
        private byte lastCombinedDir = 0x0F, lastCombinedBtn = 0x0F;
        private bool pendingJoyIrq = false;

        private byte lcdc, stat, scy, scx, ly, lyc, bgp, obp0, obp1, wy, wx;
        private int ppuCycles, ppuMode, winLine, lcdOffFrames;
        private bool prevStatIrq, vblankReached;
        private byte[] bgColorIdx = new byte[160];
        private bool[] spriteDrawn = new bool[160];
        private int[] lineSprites = new int[10];

        private int[] backBuffer = new int[160 * 144], frontBuffer = new int[160 * 144], prevFrontBuffer = new int[160 * 144];
        private int[] palette = { unchecked((int)0xFFE0F8D0), unchecked((int)0xFF88C070), unchecked((int)0xFF346856), unchecked((int)0xFF081820) };

        public string RomTitle { get; private set; }
        public string MbcName { get; private set; }
        public bool HasBattery { get { return hasBattery; } }
        public bool RomLoaded { get; private set; }

        private bool FlagZ { get { return (F & 0x80) != 0; } set { F = value ? (byte)(F | 0x80) : (byte)(F & ~0x80); } }
        private bool FlagN { get { return (F & 0x40) != 0; } set { F = value ? (byte)(F | 0x40) : (byte)(F & ~0x40); } }
        private bool FlagH { get { return (F & 0x20) != 0; } set { F = value ? (byte)(F | 0x20) : (byte)(F & ~0x20); } }
        private bool FlagC { get { return (F & 0x10) != 0; } set { F = value ? (byte)(F | 0x10) : (byte)(F & ~0x10); } }
        private ushort BC { get { return (ushort)((B << 8) | C); } set { B = (byte)(value >> 8); C = (byte)(value & 0xFF); } }
        private ushort DE { get { return (ushort)((D << 8) | E); } set { D = (byte)(value >> 8); E = (byte)(value & 0xFF); } }
        private ushort HL { get { return (ushort)((H << 8) | L); } set { H = (byte)(value >> 8); L = (byte)(value & 0xFF); } }

        public Emulator(WaveOutPlayer audioPlayer) { Audio = new Apu(audioPlayer); RomTitle = ""; MbcName = "NONE"; ClearAllBuffers(); }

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
                if (!RomLoaded) ClearAllBuffers();
            }
        }

        // ================= FASE 3: SIMBOLS .SYM, OAM, RAM SEARCH/CHEATS I TRACE =================

        public void ClearSymbols() { lock (emuLock) { symbolsByBankAddr.Clear(); symbolToAddr.Clear(); hasSymbols = false; } }

        public int LoadSymText(string content)
        {
            lock (emuLock)
            {
                symbolsByBankAddr.Clear(); symbolToAddr.Clear();
                if (string.IsNullOrEmpty(content)) { hasSymbols = false; return 0; }
                string[] lines = content.Split(new char[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);
                for (int i = 0; i < lines.Length; i++)
                {
                    string line = lines[i];
                    int semi = line.IndexOf(';'); if (semi >= 0) line = line.Substring(0, semi);
                    line = line.Trim(); if (line.Length == 0) continue;
                    string[] parts = line.Split(new char[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
                    if (parts.Length < 2) continue;
                    string[] ba = parts[0].Split(':'); if (ba.Length != 2) continue;
                    int bank; ushort addr;
                    if (int.TryParse(ba[0], NumberStyles.HexNumber, CultureInfo.InvariantCulture, out bank) &&
                        ushort.TryParse(ba[1], NumberStyles.HexNumber, CultureInfo.InvariantCulture, out addr))
                    {
                        string sym = parts[1].Trim();
                        if (sym.Length > 0) { symbolsByBankAddr[(bank << 16) | addr] = sym; symbolToAddr[sym] = addr; }
                    }
                }
                hasSymbols = (symbolsByBankAddr.Count > 0);
                return symbolsByBankAddr.Count;
            }
        }

        public bool TryResolveAddress(string text, out ushort addr)
        {
            addr = 0;
            if (string.IsNullOrWhiteSpace(text)) return false;
            string clean = text.Trim();
            if (hasSymbols)
            {
                lock (emuLock)
                {
                    ushort symAddr;
                    if (symbolToAddr.TryGetValue(clean, out symAddr)) { addr = symAddr; return true; }
                }
            }
            if (clean.StartsWith("0x", StringComparison.OrdinalIgnoreCase)) clean = clean.Substring(2);
            else if (clean.StartsWith("$")) clean = clean.Substring(1);
            return ushort.TryParse(clean, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out addr);
        }

        private int GetEffectiveBankForAddrInternal(ushort addr)
        {
            if (addr < 0x4000) return (mbcType == 1 && mbcMode == 1) ? ((ramBank << 5) % romBanks) : 0;
            if (addr < 0x8000) return ((mbcType == 1) ? ((ramBank << 5) | romBank) : romBank) % romBanks;
            if (addr >= 0xA000 && addr < 0xC000) return (mbcType == 1 && mbcMode == 0) ? 0 : (ramBanks > 0 ? (ramBank % ramBanks) : 0);
            return 0;
        }

        private string GetSymbolAtInternal(ushort addr)
        {
            if (!hasSymbols) return null;
            int bank = GetEffectiveBankForAddrInternal(addr);
            string sym;
            if (symbolsByBankAddr.TryGetValue((bank << 16) | addr, out sym)) return sym;
            if (bank != 0 && symbolsByBankAddr.TryGetValue(addr, out sym)) return sym;
            return null;
        }

        public void RenderOamSheet(int[] dst64x80)
        {
            lock (emuLock)
            {
                int spriteH = ((lcdc & 0x04) != 0) ? 16 : 8, yPad = (spriteH == 8) ? 4 : 0;
                int bgA = unchecked((int)0xFF22262E), bgB = unchecked((int)0xFF2C313C);
                for (int y = 0; y < 80; y++)
                    for (int x = 0; x < 64; x++)
                        dst64x80[y * 64 + x] = (((x >> 1) ^ (y >> 1)) & 1) == 0 ? bgA : bgB;

                for (int i = 0; i < 40; i++)
                {
                    int ox = (i & 7) * 8, oy = (i >> 3) * 16;
                    byte tile = oam[i * 4 + 2], attr = oam[i * 4 + 3];
                    if (spriteH == 16) tile &= 0xFE;
                    byte pal = ((attr & 0x10) != 0) ? obp1 : obp0;
                    bool xFlip = (attr & 0x20) != 0, yFlip = (attr & 0x40) != 0;

                    for (int r = 0; r < spriteH; r++)
                    {
                        int srcRow = yFlip ? (spriteH - 1 - r) : r;
                        int tileAddr = tile * 16 + srcRow * 2;
                        if (tileAddr + 1 >= vram.Length) continue;
                        byte lo = vram[tileAddr], hi = vram[tileAddr + 1];
                        int dstRow = (oy + yPad + r) * 64 + ox;
                        for (int c = 0; c < 8; c++)
                        {
                            int bit = xFlip ? c : (7 - c);
                            int ci = (((hi >> bit) & 1) << 1) | ((lo >> bit) & 1);
                            if (ci != 0) dst64x80[dstRow + c] = palette[(pal >> (ci * 2)) & 3];
                        }
                    }
                }
            }
        }

        public string GetOamSpriteInfo(int idx)
        {
            if (idx < 0 || idx >= 40) return "";
            lock (emuLock)
            {
                int o = idx * 4, sy = oam[o] - 16, sx = oam[o + 1] - 8;
                byte tile = oam[o + 2], attr = oam[o + 3];
                bool vis = (sx > -8 && sx < 160 && sy > -16 && sy < 144);
                return string.Format("OAM #{0:D2} (${1:X4})  Pos=({2,3},{3,3}) {4}  Tile=${5:X2} (VRAM=${6:X4})  Pal={7}  Flags=[{8}{9}{10}]",
                    idx, 0xFE00 + o, sx, sy, vis ? "VIS" : "off", tile, 0x8000 + tile * 16,
                    (attr & 0x10) != 0 ? "OBP1" : "OBP0", (attr & 0x80) != 0 ? "BG " : "---",
                    (attr & 0x40) != 0 ? "Y" : "-", (attr & 0x20) != 0 ? "X" : "-");
            }
        }

        public string GetOamTableText()
        {
            lock (emuLock)
            {
                StringBuilder sb = new StringBuilder(40 * 52);
                int spriteH = ((lcdc & 0x04) != 0) ? 16 : 8;
                sb.AppendFormat("Mode Sprites: 8x{0} | OBJ: {1}\r\nID  Addr   X    Y   Tile Pal  Pri Y X Vis\r\n-----------------------------------------\r\n",
                    spriteH, (lcdc & 0x02) != 0 ? "ON" : "OFF");
                for (int i = 0; i < 40; i++)
                {
                    int o = i * 4, sy = oam[o] - 16, sx = oam[o + 1] - 8;
                    byte tile = oam[o + 2], attr = oam[o + 3];
                    bool vis = (sx > -8 && sx < 160 && sy > -spriteH && sy < 144);
                    sb.AppendFormat("{0:D2} ${1:X4} {2,4} {3,4}  ${4:X2}  {5} {6}  {7} {8} {9}\r\n",
                        i, 0xFE00 + o, sx, sy, tile, (attr & 0x10) != 0 ? "OBP1" : "OBP0",
                        (attr & 0x80) != 0 ? "BG" : "FG", (attr & 0x40) != 0 ? "Y" : ".", (attr & 0x20) != 0 ? "X" : ".", vis ? "ON" : "-");
                }
                return sb.ToString();
            }
        }

        private void ScanRegionInternal(ushort start, ushort end, bool filterVal, byte targetVal)
        {
            for (int a = start; a <= end; a++)
            {
                byte cur = PeekByteInternal((ushort)a);
                searchSnapshot[a] = cur;
                if (!filterVal || cur == targetVal) searchAddrs.Add((ushort)a);
            }
        }

        public int RamSearchNew(bool includeEram, bool filterVal, byte targetVal)
        {
            lock (emuLock)
            {
                searchAddrs.Clear();
                if (includeEram && ramBanks > 0) ScanRegionInternal(0xA000, (mbcType == 2) ? (ushort)0xA1FF : (ushort)0xBFFF, filterVal, targetVal);
                ScanRegionInternal(0xC000, 0xDFFF, filterVal, targetVal);
                ScanRegionInternal(0xFF80, 0xFFFE, filterVal, targetVal);
                return searchAddrs.Count;
            }
        }

        public int RamSearchFilter(int mode, byte targetVal)
        {
            lock (emuLock)
            {
                List<ushort> next = new List<ushort>(searchAddrs.Count);
                for (int i = 0; i < searchAddrs.Count; i++)
                {
                    ushort a = searchAddrs[i];
                    byte cur = PeekByteInternal(a), prev = searchSnapshot[a];
                    bool keep = (mode == 0 && cur == targetVal) || (mode == 1 && cur != prev) || (mode == 2 && cur == prev) || (mode == 3 && cur > prev) || (mode == 4 && cur < prev);
                    if (keep) { searchSnapshot[a] = cur; next.Add(a); }
                }
                searchAddrs = next;
                return searchAddrs.Count;
            }
        }

        public string[] GetRamSearchResults(int maxCount)
        {
            lock (emuLock)
            {
                int n = Math.Min(maxCount, searchAddrs.Count);
                string[] res = new string[n];
                for (int i = 0; i < n; i++)
                {
                    ushort a = searchAddrs[i];
                    byte cur = PeekByteInternal(a), prev = searchSnapshot[a];
                    string sym = GetSymbolAtInternal(a);
                    res[i] = string.Format("${0:X4} | Val: {1,3} (${1:X2}) | Abans: {2,3} (${2:X2}){3}", a, cur, prev, sym != null ? ("  [" + sym + "]") : "");
                }
                return res;
            }
        }

        public int GetRamSearchCount() { lock (emuLock) { return searchAddrs.Count; } }

        private void ApplyCheatsInternal()
        {
            if (!hasCheats) return;
            inPoke = true;
            try { for (int i = 0; i < cheats.Count; i++) if (cheats[i].Enabled) PokeByteUnlocked(cheats[i].Addr, cheats[i].Value); }
            finally { inPoke = false; }
        }

        public void AddCheat(ushort addr, byte val, string label)
        {
            lock (emuLock)
            {
                cheats.Add(new CheatEntry { Addr = addr, Value = val, Enabled = true, Label = string.IsNullOrWhiteSpace(label) ? string.Format("Cheat ${0:X4}", addr) : label.Trim() });
                hasCheats = true;
            }
        }

        public void ToggleCheat(int index) { lock (emuLock) { if (index >= 0 && index < cheats.Count) { CheatEntry c = cheats[index]; c.Enabled = !c.Enabled; cheats[index] = c; } } }
        public void RemoveCheat(int index) { lock (emuLock) { if (index >= 0 && index < cheats.Count) { cheats.RemoveAt(index); hasCheats = (cheats.Count > 0); } } }
        public void ClearCheats() { lock (emuLock) { cheats.Clear(); hasCheats = false; } }

        public string[] GetCheatsDisplay()
        {
            lock (emuLock)
            {
                string[] res = new string[cheats.Count];
                for (int i = 0; i < cheats.Count; i++)
                    res[i] = string.Format("[{0}] ${1:X4} = ${2:X2} ({2,3}) | {3}", cheats[i].Enabled ? "ON " : "off", cheats[i].Addr, cheats[i].Value, cheats[i].Label);
                return res;
            }
        }

        public string[] ExportCheatsLines()
        {
            lock (emuLock)
            {
                string[] res = new string[cheats.Count];
                for (int i = 0; i < cheats.Count; i++)
                    res[i] = string.Format("{0:X4}|{1:X2}|{2}|{3}", cheats[i].Addr, cheats[i].Value, cheats[i].Enabled ? 1 : 0, cheats[i].Label.Replace("|", "-"));
                return res;
            }
        }

        public void ImportCheatsLines(string[] lines)
        {
            lock (emuLock)
            {
                cheats.Clear();
                if (lines != null)
                {
                    for (int i = 0; i < lines.Length; i++)
                    {
                        string[] p = lines[i].Split('|');
                        ushort a; byte v;
                        if (p.Length >= 4 && ushort.TryParse(p[0], NumberStyles.HexNumber, CultureInfo.InvariantCulture, out a) &&
                            byte.TryParse(p[1], NumberStyles.HexNumber, CultureInfo.InvariantCulture, out v))
                            cheats.Add(new CheatEntry { Addr = a, Value = v, Enabled = (p[2] == "1"), Label = p[3] });
                    }
                }
                hasCheats = (cheats.Count > 0);
            }
        }

        public void StartTrace(string filePath)
        {
            lock (emuLock)
            {
                StopTraceUnlocked();
                traceWriter = new StreamWriter(filePath, false, Encoding.UTF8, 65536);
                traceWriter.WriteLine("# Game Boy DMG Trace Log (GbDmgV8Dev - Codi creat per Gemini)");
                traceWriter.WriteLine("# Bank:PC | Bytes    | Instruction               | AF   BC   DE   HL   SP   LY");
                TraceLinesWritten = 0; traceEnabled = true;
            }
        }

        public void StopTrace() { lock (emuLock) { StopTraceUnlocked(); } }

        private void StopTraceUnlocked()
        {
            traceEnabled = false;
            if (traceWriter != null) { try { traceWriter.Flush(); traceWriter.Dispose(); } catch { } traceWriter = null; }
        }

        private void WriteTraceLineInternal()
        {
            if (traceWriter == null) return;
            ushort a = PC; int bank = GetEffectiveBankForAddrInternal(a), len;
            string mnem = DisassembleOneInternal(a, out len);
            string bStr = len == 1 ? string.Format("{0:X2}      ", PeekByteInternal(a))
                        : len == 2 ? string.Format("{0:X2} {1:X2}   ", PeekByteInternal(a), PeekByteInternal((ushort)(a + 1)))
                                   : string.Format("{0:X2} {1:X2} {2:X2}", PeekByteInternal(a), PeekByteInternal((ushort)(a + 1)), PeekByteInternal((ushort)(a + 2)));
            traceWriter.WriteLine(string.Format("{0:X2}:{1:X4} | {2} | {3,-25} | {4:X2}{5:X2} {6:X2}{7:X2} {8:X2}{9:X2} {10:X2}{11:X2} {12:X4} {13:X2}",
                bank, a, bStr, mnem, A, F, B, C, D, E, H, L, SP, ly));
            TraceLinesWritten++;
        }

        // ================= FASE 2: CPU DEBUGGER, BREAKPOINTS & HEX =================

        public CpuSnapshot GetCpuSnapshot()
        {
            lock (emuLock)
            {
                return new CpuSnapshot
                {
                    A = A, F = F, B = B, C = C, D = D, E = E, H = H, L = L, SP = SP, PC = PC,
                    Ime = ime, Halted = halted, Ie = ie, IfReg = ifReg, Ly = ly, Lcdc = lcdc, Stat = stat,
                    PpuMode = ppuMode, RomBank = romBank, RamBank = ramBank, MbcType = mbcType, TotalCycles = totalCycles
                };
            }
        }

        public string GetStackPreview(int entries)
        {
            lock (emuLock)
            {
                StringBuilder sb = new StringBuilder();
                for (int i = 0; i < entries; i++)
                {
                    ushort a = (ushort)(SP + i * 2);
                    ushort val = (ushort)((PeekByteInternal((ushort)(a + 1)) << 8) | PeekByteInternal(a));
                    if (i > 0) sb.Append("\r\n");
                    sb.AppendFormat("{0}${1:X4}: ${2:X4}", i == 0 ? ">" : " ", a, val);
                }
                return sb.ToString();
            }
        }

        public void AddBreakpoint(ushort addr) { lock (emuLock) { if (!execBreakpoints[addr]) { execBreakpoints[addr] = true; bpCount++; hasBreakpoints = true; } } }
        public void RemoveBreakpoint(ushort addr) { lock (emuLock) { if (execBreakpoints[addr]) { execBreakpoints[addr] = false; bpCount--; hasBreakpoints = (bpCount > 0); } } }
        public void ClearBreakpoints() { lock (emuLock) { Array.Clear(execBreakpoints, 0, 65536); bpCount = 0; hasBreakpoints = false; tempBreakpoint = -1; } }
        public ushort[] GetBreakpoints() { lock (emuLock) { List<ushort> l = new List<ushort>(bpCount); for (int i = 0; i < 65536; i++) if (execBreakpoints[i]) l.Add((ushort)i); return l.ToArray(); } }

        public void AddWatchpoint(ushort addr) { lock (emuLock) { if (!writeWatchpoints[addr]) { writeWatchpoints[addr] = true; wpCount++; hasWatchpoints = true; } } }
        public void RemoveWatchpoint(ushort addr) { lock (emuLock) { if (writeWatchpoints[addr]) { writeWatchpoints[addr] = false; wpCount--; hasWatchpoints = (wpCount > 0); } } }
        public void ClearWatchpoints() { lock (emuLock) { Array.Clear(writeWatchpoints, 0, 65536); wpCount = 0; hasWatchpoints = false; } }
        public ushort[] GetWatchpoints() { lock (emuLock) { List<ushort> l = new List<ushort>(wpCount); for (int i = 0; i < 65536; i++) if (writeWatchpoints[i]) l.Add((ushort)i); return l.ToArray(); } }

        public void ClearBreakForResume() { lock (emuLock) { BreakTriggered = false; LastBreakReason = ""; skipNextBreakpoint = true; } }

        public void StepInstruction()
        {
            lock (emuLock)
            {
                if (!RomLoaded) return;
                SyncInput(); BreakTriggered = false; LastBreakReason = ""; tempBreakpoint = -1; skipNextBreakpoint = false;
                int c = StepCpu(); totalCycles += c; UpdateTimers(c); UpdateSerial(c); UpdatePpu(c); Audio.Step(c, true);
            }
        }

        public bool PrepareStepOver()
        {
            lock (emuLock)
            {
                if (!RomLoaded) return false;
                byte op = PeekByteInternal(PC);
                bool isCall = (op == 0xCD || op == 0xC4 || op == 0xCC || op == 0xD4 || op == 0xDC);
                bool isRst = ((op & 0xC7) == 0xC7);
                if (isCall || isRst)
                {
                    tempBreakpoint = (ushort)(PC + (isCall ? 3 : 1));
                    BreakTriggered = false; LastBreakReason = ""; skipNextBreakpoint = true; return true;
                }
                SyncInput(); BreakTriggered = false; LastBreakReason = ""; tempBreakpoint = -1; skipNextBreakpoint = false;
                int c = StepCpu(); totalCycles += c; UpdateTimers(c); UpdateSerial(c); UpdatePpu(c); Audio.Step(c, true);
                return false;
            }
        }

        public void StepScanline()
        {
            lock (emuLock)
            {
                if (!RomLoaded) return;
                SyncInput(); BreakTriggered = false; LastBreakReason = ""; tempBreakpoint = -1;
                byte startLy = ly; int guard = 0;
                while (ly == startLy && guard < 1000)
                {
                    int c = StepCpu(); totalCycles += c; UpdateTimers(c); UpdateSerial(c); UpdatePpu(c); Audio.Step(c, true); guard += c;
                }
                CommitFrame();
            }
        }

        public void StepSingleFrame()
        {
            lock (emuLock) { BreakTriggered = false; LastBreakReason = ""; tempBreakpoint = -1; skipNextBreakpoint = true; }
            RunFrame(true);
        }

        private byte PeekByteInternal(ushort addr)
        {
            if (addr < 0x4000) { int idx = ((mbcType == 1 && mbcMode == 1) ? ((ramBank << 5) % romBanks) : 0) * 0x4000 + addr; return idx < rom.Length ? rom[idx] : (byte)0xFF; }
            if (addr < 0x8000) { int idx = (((mbcType == 1) ? ((ramBank << 5) | romBank) : romBank) % romBanks) * 0x4000 + (addr - 0x4000); return idx < rom.Length ? rom[idx] : (byte)0xFF; }
            if (addr < 0xA000) return vram[addr - 0x8000];
            if (addr < 0xC000)
            {
                if (ramBanks == 0) return 0xFF;
                if (mbcType == 2) return (byte)(0xF0 | (eram[addr & 0x01FF] & 0x0F));
                if (mbcType == 3 && ramBank >= 0x08) return 0x00;
                return eram[((mbcType == 1 && mbcMode == 0) ? 0 : (ramBank % ramBanks)) * 0x2000 + (addr - 0xA000)];
            }
            if (addr < 0xE000) return wram[addr - 0xC000];
            if (addr < 0xFE00) return wram[addr - 0xE000];
            if (addr < 0xFEA0) return oam[addr - 0xFE00];
            if (addr < 0xFF00) return 0xFF;
            if (addr < 0xFF80)
            {
                if (addr == 0xFF00)
                {
                    byte res = (byte)(0xC0 | joySelect | 0x0F);
                    if ((joySelect & 0x10) == 0) res &= (byte)(0xF0 | (joyDir & 0x0F));
                    if ((joySelect & 0x20) == 0) res &= (byte)(0xF0 | (joyBtn & 0x0F));
                    return res;
                }
                return ReadIO(addr);
            }
            if (addr < 0xFFFF) return hram[addr - 0xFF80];
            return ie;
        }

        public byte PeekByte(ushort addr) { lock (emuLock) { return PeekByteInternal(addr); } }

        public bool PokeByte(ushort addr, byte val)
        {
            lock (emuLock) { inPoke = true; try { return PokeByteUnlocked(addr, val); } finally { inPoke = false; } }
        }

        private bool PokeByteUnlocked(ushort addr, byte val)
        {
            if (addr < 0x8000) return false;
            if (addr < 0xA000) { vram[addr - 0x8000] = val; return true; }
            if (addr < 0xC000)
            {
                if (ramBanks == 0) return false;
                if (mbcType == 2) { eram[addr & 0x01FF] = (byte)(val & 0x0F); return true; }
                eram[((mbcType == 1 && mbcMode == 0) ? 0 : (ramBank % ramBanks)) * 0x2000 + (addr - 0xA000)] = val;
                if (hasBattery) { ramDirty = true; lastRamWriteTick = Environment.TickCount; }
                return true;
            }
            if (addr < 0xE000) { wram[addr - 0xC000] = val; return true; }
            if (addr < 0xFE00) { wram[addr - 0xE000] = val; return true; }
            if (addr < 0xFEA0) { oam[addr - 0xFE00] = val; return true; }
            if (addr < 0xFF00) return false;
            if (addr < 0xFF80) { WriteIO(addr, val); return true; }
            if (addr < 0xFFFF) { hram[addr - 0xFF80] = val; return true; }
            ie = val; return true;
        }

        public string GetHexDump(ushort startAddr, int rows)
        {
            lock (emuLock)
            {
                StringBuilder sb = new StringBuilder(rows * 78);
                int baseAddr = startAddr & 0xFFF0;
                for (int r = 0; r < rows; r++)
                {
                    int rowAddr = baseAddr + r * 16; if (rowAddr > 0xFFFF) break;
                    if (r > 0) sb.Append("\r\n");
                    sb.AppendFormat("{0:X4}: ", rowAddr);
                    char[] ascii = new char[16];
                    for (int i = 0; i < 16; i++)
                    {
                        byte b = PeekByteInternal((ushort)(rowAddr + i));
                        sb.AppendFormat("{0:X2} ", b); if (i == 7) sb.Append(' ');
                        ascii[i] = (b >= 32 && b <= 126) ? (char)b : '.';
                    }
                    sb.Append(" |"); sb.Append(ascii); sb.Append('|');
                }
                return sb.ToString();
            }
        }

        public string DisassembleRange(ushort startAddr, int lines)
        {
            lock (emuLock)
            {
                StringBuilder sb = new StringBuilder(lines * 48);
                int addr = startAddr;
                for (int i = 0; i < lines; i++)
                {
                    if (addr > 0xFFFF) break;
                    ushort a = (ushort)addr;
                    string lbl = GetSymbolAtInternal(a);
                    if (lbl != null) { if (sb.Length > 0) sb.Append("\r\n"); sb.AppendFormat("   ; --- {0}: ---", lbl); }

                    int len;
                    string mnem = DisassembleOneInternal(a, out len);
                    string bStr = len == 1 ? string.Format("{0:X2}      ", PeekByteInternal(a))
                                : len == 2 ? string.Format("{0:X2} {1:X2}   ", PeekByteInternal(a), PeekByteInternal((ushort)(a + 1)))
                                           : string.Format("{0:X2} {1:X2} {2:X2}", PeekByteInternal(a), PeekByteInternal((ushort)(a + 1)), PeekByteInternal((ushort)(a + 2)));

                    string targetNote = "";
                    if (hasSymbols)
                    {
                        byte op = PeekByteInternal(a); ushort target = 0; bool hasTarget = false;
                        if (op == 0xC3 || op == 0xCD || op == 0xC2 || op == 0xCA || op == 0xD2 || op == 0xDA ||
                            op == 0xC4 || op == 0xCC || op == 0xD4 || op == 0xDC || op == 0xEA || op == 0xFA ||
                            op == 0x01 || op == 0x11 || op == 0x21 || op == 0x31 || op == 0x08)
                        { target = (ushort)((PeekByteInternal((ushort)(a + 2)) << 8) | PeekByteInternal((ushort)(a + 1))); hasTarget = true; }
                        else if (op == 0x18 || op == 0x20 || op == 0x28 || op == 0x30 || op == 0x38)
                        { target = (ushort)(a + 2 + (sbyte)PeekByteInternal((ushort)(a + 1))); hasTarget = true; }
                        else if (op == 0xE0 || op == 0xF0)
                        { target = (ushort)(0xFF00 + PeekByteInternal((ushort)(a + 1))); hasTarget = true; }

                        if (hasTarget) { string tSym = GetSymbolAtInternal(target); if (tSym != null) targetNote = " ; " + tSym; }
                    }

                    if (sb.Length > 0) sb.Append("\r\n");
                    sb.AppendFormat("{0}{1} {2:X4}: {3}  {4}{5}", (a == PC) ? '>' : ' ', execBreakpoints[a] ? '*' : ' ', a, bStr, mnem, targetNote);
                    addr += len;
                }
                return sb.ToString();
            }
        }

        private string DisassembleOneInternal(ushort addr, out int len)
        {
            byte op = PeekByteInternal(addr), b1 = PeekByteInternal((ushort)(addr + 1)), b2 = PeekByteInternal((ushort)(addr + 2));
            ushort w = (ushort)((b2 << 8) | b1); len = 1;
            if (op >= 0x40 && op <= 0x7F) return op == 0x76 ? "HALT" : string.Format("LD {0}, {1}", Reg8Names[(op >> 3) & 7], Reg8Names[op & 7]);
            if (op >= 0x80 && op <= 0xBF) return AluNames[(op >> 3) & 7] + Reg8Names[op & 7];

            switch (op)
            {
                case 0x00: return "NOP";
                case 0x01: len = 3; return string.Format("LD BC, ${0:X4}", w); case 0x11: len = 3; return string.Format("LD DE, ${0:X4}", w);
                case 0x21: len = 3; return string.Format("LD HL, ${0:X4}", w); case 0x31: len = 3; return string.Format("LD SP, ${0:X4}", w);
                case 0x02: return "LD (BC), A"; case 0x12: return "LD (DE), A"; case 0x22: return "LD (HL+), A"; case 0x32: return "LD (HL-), A";
                case 0x0A: return "LD A, (BC)"; case 0x1A: return "LD A, (DE)"; case 0x2A: return "LD A, (HL+)"; case 0x3A: return "LD A, (HL-)";
                case 0x03: return "INC BC"; case 0x13: return "INC DE"; case 0x23: return "INC HL"; case 0x33: return "INC SP";
                case 0x0B: return "DEC BC"; case 0x1B: return "DEC DE"; case 0x2B: return "DEC HL"; case 0x3B: return "DEC SP";
                case 0x04: case 0x0C: case 0x14: case 0x1C: case 0x24: case 0x2C: case 0x34: case 0x3C: return "INC " + Reg8Names[(op >> 3) & 7];
                case 0x05: case 0x0D: case 0x15: case 0x1D: case 0x25: case 0x2D: case 0x35: case 0x3D: return "DEC " + Reg8Names[(op >> 3) & 7];
                case 0x06: case 0x0E: case 0x16: case 0x1E: case 0x26: case 0x2E: case 0x36: case 0x3E: len = 2; return string.Format("LD {0}, ${1:X2}", Reg8Names[(op >> 3) & 7], b1);
                case 0x07: return "RLCA"; case 0x0F: return "RRCA"; case 0x17: return "RLA"; case 0x1F: return "RRA";
                case 0x08: len = 3; return string.Format("LD (${0:X4}), SP", w);
                case 0x09: return "ADD HL, BC"; case 0x19: return "ADD HL, DE"; case 0x29: return "ADD HL, HL"; case 0x39: return "ADD HL, SP";
                case 0x10: len = 2; return "STOP";
                case 0x18: len = 2; return string.Format("JR ${0:X4}", (ushort)(addr + 2 + (sbyte)b1));
                case 0x20: case 0x28: case 0x30: case 0x38: len = 2; return string.Format("JR {0}, ${1:X4}", CondNames[(op >> 3) & 3], (ushort)(addr + 2 + (sbyte)b1));
                case 0x27: return "DAA"; case 0x2F: return "CPL"; case 0x37: return "SCF"; case 0x3F: return "CCF";
                case 0xC0: case 0xC8: case 0xD0: case 0xD8: return "RET " + CondNames[(op >> 3) & 3];
                case 0xC9: return "RET"; case 0xD9: return "RETI";
                case 0xC1: return "POP BC"; case 0xD1: return "POP DE"; case 0xE1: return "POP HL"; case 0xF1: return "POP AF";
                case 0xC5: return "PUSH BC"; case 0xD5: return "PUSH DE"; case 0xE5: return "PUSH HL"; case 0xF5: return "PUSH AF";
                case 0xC2: case 0xCA: case 0xD2: case 0xDA: len = 3; return string.Format("JP {0}, ${1:X4}", CondNames[(op >> 3) & 3], w);
                case 0xC3: len = 3; return string.Format("JP ${0:X4}", w); case 0xE9: return "JP (HL)";
                case 0xC4: case 0xCC: case 0xD4: case 0xDC: len = 3; return string.Format("CALL {0}, ${1:X4}", CondNames[(op >> 3) & 3], w);
                case 0xCD: len = 3; return string.Format("CALL ${0:X4}", w);
                case 0xC6: case 0xCE: case 0xD6: case 0xDE: case 0xE6: case 0xEE: case 0xF6: case 0xFE: len = 2; return string.Format("{0}${1:X2}", AluNames[(op >> 3) & 7], b1);
                case 0xC7: case 0xCF: case 0xD7: case 0xDF: case 0xE7: case 0xEF: case 0xF7: case 0xFF: return string.Format("RST ${0:X2}", op & 0x38);
                case 0xCB:
                    len = 2; int r = b1 & 7, bit = (b1 >> 3) & 7, grp = (b1 >> 6) & 3;
                    if (grp == 0) return string.Format("{0} {1}", CbRotNames[bit], Reg8Names[r]);
                    return string.Format("{0} {1}, {2}", grp == 1 ? "BIT" : (grp == 2 ? "RES" : "SET"), bit, Reg8Names[r]);
                case 0xE0: len = 2; return string.Format("LDH ($FF{0:X2}), A", b1);
                case 0xF0: len = 2; return string.Format("LDH A, ($FF{0:X2})", b1);
                case 0xE2: return "LD ($FF00+C), A"; case 0xF2: return "LD A, ($FF00+C)";
                case 0xEA: len = 3; return string.Format("LD (${0:X4}), A", w); case 0xFA: len = 3; return string.Format("LD A, (${0:X4})", w);
                case 0xE8: len = 2; return string.Format("ADD SP, {0}", (sbyte)b1);
                case 0xF8: len = 2; return string.Format("LD HL, SP{0:+0;-0;+0}", (sbyte)b1);
                case 0xF9: return "LD SP, HL"; case 0xF3: return "DI"; case 0xFB: return "EI";
                default: return string.Format("DB ${0:X2}", op);
            }
        }

        // ================= FASE 1: VRAM / TILEMAP / SERIAL =================

        public PpuSnapshot GetPpuSnapshot()
        {
            lock (emuLock) { return new PpuSnapshot { Lcdc = lcdc, Stat = stat, Scx = scx, Scy = scy, Ly = ly, Lyc = lyc, Wy = wy, Wx = wx, Bgp = bgp, Obp0 = obp0, Obp1 = obp1 }; }
        }

        public void RenderVramTiles(int[] dst128x192, bool applyBgp)
        {
            lock (emuLock)
            {
                byte pMap = applyBgp ? bgp : (byte)0xE4;
                for (int t = 0; t < 384; t++)
                {
                    int tx = (t & 15) * 8, ty = (t >> 4) * 8, baseAddr = t * 16;
                    for (int row = 0; row < 8; row++)
                    {
                        byte lo = vram[baseAddr + row * 2], hi = vram[baseAddr + row * 2 + 1];
                        int dstRow = (ty + row) * 128 + tx;
                        for (int col = 0; col < 8; col++)
                        {
                            int bit = 7 - col, ci = (((hi >> bit) & 1) << 1) | ((lo >> bit) & 1);
                            dst128x192[dstRow + col] = palette[(pMap >> (ci * 2)) & 3];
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
                oMapBase = (ushort)(0x8000 + mapBase); oScx = scx; oScy = scy;

                for (int ty = 0; ty < 32; ty++)
                {
                    int mapRow = mapBase + ty * 32;
                    for (int tx = 0; tx < 32; tx++)
                    {
                        byte tileId = vram[mapRow + tx];
                        int tileAddr = unsignedData ? (tileId * 16) : (0x1000 + ((sbyte)tileId) * 16);
                        int pxBaseX = tx * 8, pxBaseY = ty * 8;
                        for (int row = 0; row < 8; row++)
                        {
                            byte lo = vram[tileAddr + row * 2], hi = vram[tileAddr + row * 2 + 1];
                            int dstRow = (pxBaseY + row) * 256 + pxBaseX;
                            for (int col = 0; col < 8; col++)
                            {
                                int bit = 7 - col, ci = (((hi >> bit) & 1) << 1) | ((lo >> bit) & 1);
                                dst256x256[dstRow + col] = palette[(bgp >> (ci * 2)) & 3];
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
                return string.Format("Tilemap ({0:D2},{1:D2})  MapAddr=${2:X4}  TileID=${3:X2}  VRAM=${4:X4}", tx, ty, 0x8000 + mapOff, tileId, tileAddr);
            }
        }

        public long GetSerialTotalBytes() { lock (serialLock) { return serialTotalBytes; } }

        public string GetSerialOutput(bool hexMode, out byte oSb, out byte oSc)
        {
            oSb = serialSb; oSc = serialSc;
            lock (serialLock)
            {
                if (serialLog.Count == 0) return "";
                StringBuilder sb = new StringBuilder(serialLog.Count * (hexMode ? 3 : 1));
                if (hexMode)
                {
                    for (int i = 0; i < serialLog.Count; i++)
                    {
                        if (i > 0 && (i % 16) == 0) sb.Append("\r\n"); else if (i > 0) sb.Append(' ');
                        sb.Append(serialLog[i].ToString("X2"));
                    }
                }
                else
                {
                    for (int i = 0; i < serialLog.Count; i++)
                    {
                        byte b = serialLog[i];
                        if (b == 0x0A) sb.Append("\r\n"); else if (b == 0x0D) { }
                        else if (b == 0x09) sb.Append('\t'); else if (b >= 32 && b <= 126) sb.Append((char)b); else sb.Append('.');
                    }
                }
                return sb.ToString();
            }
        }

        public void ClearSerialLog() { lock (serialLock) { serialLog.Clear(); serialTotalBytes = 0; } }

        // ================= ROM, SAVES & SAVE STATES =================

        public void LoadRom(byte[] data)
        {
            if (data == null || data.Length < 0x150) throw new ArgumentException("ROM no valida (mida massa petita).");
            lock (emuLock)
            {
                rom = new byte[Math.Max(0x8000, data.Length)];
                Buffer.BlockCopy(data, 0, rom, 0, data.Length);
                romHash = ComputeHash(data);
                romBanks = Math.Max(2, rom.Length / 0x4000);

                StringBuilder sb = new StringBuilder();
                for (int i = 0x0134; i <= 0x0142; i++) { byte b = rom[i]; if (b == 0) break; if (b >= 32 && b <= 126) sb.Append((char)b); }
                RomTitle = sb.ToString().Trim(); if (RomTitle.Length == 0) RomTitle = "Sense titol";

                byte cartType = rom[0x0147]; hasBattery = false;
                switch (cartType)
                {
                    case 0x00: mbcType = 0; MbcName = "ROM ONLY"; break;
                    case 0x01: mbcType = 1; MbcName = "MBC1"; break;
                    case 0x02: mbcType = 1; MbcName = "MBC1+RAM"; break;
                    case 0x03: mbcType = 1; MbcName = "MBC1+RAM+BAT"; hasBattery = true; break;
                    case 0x05: mbcType = 2; MbcName = "MBC2"; break;
                    case 0x06: mbcType = 2; MbcName = "MBC2+BAT"; hasBattery = true; break;
                    case 0x0F: mbcType = 3; MbcName = "MBC3+TIMER+BAT"; hasBattery = true; break;
                    case 0x10: mbcType = 3; MbcName = "MBC3+RAM+BAT"; hasBattery = true; break;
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

                if (mbcType == 2) { ramBanks = 1; eram = new byte[512]; }
                else
                {
                    switch (rom[0x0149]) { case 0x01: case 0x02: ramBanks = 1; break; case 0x03: ramBanks = 4; break; case 0x04: ramBanks = 16; break; case 0x05: ramBanks = 8; break; default: ramBanks = 0; break; }
                    eram = new byte[Math.Max(1, ramBanks) * 0x2000];
                }

                ramDirty = false; RomLoaded = true;
                ClearSerialLog();
                symbolsByBankAddr.Clear(); symbolToAddr.Clear(); hasSymbols = false;
                searchAddrs.Clear(); cheats.Clear(); hasCheats = false;
                ResetInternal();
            }
        }

        public byte[] GetSaveRam()
        {
            lock (emuLock)
            {
                if (!hasBattery || ramBanks == 0) return null;
                byte[] copy = new byte[eram.Length]; Buffer.BlockCopy(eram, 0, copy, 0, eram.Length);
                ramDirty = false; return copy;
            }
        }

        public byte[] ConsumeDirtySaveRam(int idleMs)
        {
            lock (emuLock)
            {
                if (!hasBattery || ramBanks == 0 || !ramDirty) return null;
                if (unchecked(Environment.TickCount - lastRamWriteTick) < idleMs) return null;
                byte[] copy = new byte[eram.Length]; Buffer.BlockCopy(eram, 0, copy, 0, eram.Length);
                ramDirty = false; return copy;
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

        public byte[] SaveState()
        {
            lock (emuLock)
            {
                if (!RomLoaded) throw new InvalidOperationException("No hi ha cap ROM carregada.");
                using (MemoryStream ms = new MemoryStream())
                using (BinaryWriter w = new BinaryWriter(ms))
                {
                    w.Write((byte)'G'); w.Write((byte)'B'); w.Write((byte)'S'); w.Write((byte)'T');
                    w.Write((int)2); w.Write(romHash);
                    w.Write(A); w.Write(F); w.Write(B); w.Write(C); w.Write(D); w.Write(E); w.Write(H); w.Write(L);
                    w.Write(SP); w.Write(PC); w.Write(ime); w.Write(eiPending); w.Write(halted);
                    w.Write(vram); w.Write(eram.Length); w.Write(eram); w.Write(wram); w.Write(oam); w.Write(hram); w.Write(io);
                    w.Write(ie); w.Write(ifReg);
                    w.Write(ramEnabled); w.Write(romBank); w.Write(ramBank); w.Write(mbcMode);
                    w.Write(divCounter); w.Write(timaCounter); w.Write(tima); w.Write(tma); w.Write(tac); w.Write(joySelect);
                    w.Write(lcdc); w.Write(stat); w.Write(scy); w.Write(scx); w.Write(ly); w.Write(lyc);
                    w.Write(bgp); w.Write(obp0); w.Write(obp1); w.Write(wy); w.Write(wx);
                    w.Write(ppuCycles); w.Write(ppuMode); w.Write(winLine); w.Write(prevStatIrq); w.Write(lcdOffFrames);
                    lock (frameLock) { for (int i = 0; i < frontBuffer.Length; i++) w.Write(frontBuffer[i]); }
                    Audio.SaveState(w);
                    w.Write(serialSb); w.Write(serialSc); w.Write(serialTransferring); w.Write(serialCycles);
                    w.Flush(); return ms.ToArray();
                }
            }
        }

        public void LoadState(byte[] data)
        {
            if (data == null || data.Length < 12) throw new InvalidDataException("Fitxer de Save State no valid.");
            lock (emuLock)
            {
                if (!RomLoaded) throw new InvalidOperationException("No hi ha cap ROM carregada.");
                using (MemoryStream ms = new MemoryStream(data))
                using (BinaryReader r = new BinaryReader(ms))
                {
                    if (r.ReadByte() != 'G' || r.ReadByte() != 'B' || r.ReadByte() != 'S' || r.ReadByte() != 'T')
                        throw new InvalidDataException("Capcalera de Save State desconeguda.");
                    int ver = r.ReadInt32();
                    if (ver != 1 && ver != 2) throw new InvalidDataException("Versio de Save State no compatible.");
                    if (r.ReadUInt32() != romHash) throw new InvalidOperationException("Aquest Save State pertany a una altra ROM.");

                    A = r.ReadByte(); F = r.ReadByte(); B = r.ReadByte(); C = r.ReadByte();
                    D = r.ReadByte(); E = r.ReadByte(); H = r.ReadByte(); L = r.ReadByte();
                    SP = r.ReadUInt16(); PC = r.ReadUInt16(); ime = r.ReadBoolean(); eiPending = r.ReadBoolean(); halted = r.ReadBoolean();

                    Buffer.BlockCopy(r.ReadBytes(vram.Length), 0, vram, 0, vram.Length);
                    int eramLen = r.ReadInt32(); byte[] savedEram = r.ReadBytes(eramLen);
                    Array.Clear(eram, 0, eram.Length); Buffer.BlockCopy(savedEram, 0, eram, 0, Math.Min(savedEram.Length, eram.Length));
                    Buffer.BlockCopy(r.ReadBytes(wram.Length), 0, wram, 0, wram.Length);
                    Buffer.BlockCopy(r.ReadBytes(oam.Length), 0, oam, 0, oam.Length);
                    Buffer.BlockCopy(r.ReadBytes(hram.Length), 0, hram, 0, hram.Length);
                    Buffer.BlockCopy(r.ReadBytes(io.Length), 0, io, 0, io.Length);
                    ie = r.ReadByte(); ifReg = r.ReadByte();

                    ramEnabled = r.ReadBoolean(); romBank = r.ReadInt32(); ramBank = r.ReadInt32(); mbcMode = r.ReadInt32();
                    divCounter = r.ReadInt32(); timaCounter = r.ReadInt32(); tima = r.ReadByte(); tma = r.ReadByte(); tac = r.ReadByte(); joySelect = r.ReadByte();
                    lcdc = r.ReadByte(); stat = r.ReadByte(); scy = r.ReadByte(); scx = r.ReadByte(); ly = r.ReadByte(); lyc = r.ReadByte();
                    bgp = r.ReadByte(); obp0 = r.ReadByte(); obp1 = r.ReadByte(); wy = r.ReadByte(); wx = r.ReadByte();
                    ppuCycles = r.ReadInt32(); ppuMode = r.ReadInt32(); winLine = r.ReadInt32(); prevStatIrq = r.ReadBoolean(); lcdOffFrames = r.ReadInt32();

                    lock (frameLock) { for (int i = 0; i < frontBuffer.Length; i++) { int px = r.ReadInt32(); frontBuffer[i] = prevFrontBuffer[i] = backBuffer[i] = px; } }
                    Audio.LoadState(r);

                    if (ver >= 2 && ms.Position + 7 <= ms.Length) { serialSb = r.ReadByte(); serialSc = r.ReadByte(); serialTransferring = r.ReadBoolean(); serialCycles = r.ReadInt32(); }
                    else { serialSb = 0; serialSc = 0; serialTransferring = false; serialCycles = 0; }
                    BreakTriggered = false; LastBreakReason = ""; tempBreakpoint = -1;
                    if (hasBattery) { ramDirty = true; lastRamWriteTick = Environment.TickCount; }
                }
            }
        }

        public void Reset() { lock (emuLock) { ResetInternal(); } }

        private void ResetInternal()
        {
            A = 0x01; F = 0xB0; B = 0x00; C = 0x13; D = 0x00; E = 0xD8; H = 0x01; L = 0x4D;
            SP = 0xFFFE; PC = 0x0100; ime = false; eiPending = false; halted = false;
            totalCycles = 0; BreakTriggered = false; LastBreakReason = ""; tempBreakpoint = -1; skipNextBreakpoint = false;

            Array.Clear(vram, 0, vram.Length); Array.Clear(wram, 0, wram.Length); Array.Clear(oam, 0, oam.Length);
            Array.Clear(hram, 0, hram.Length); Array.Clear(io, 0, io.Length); ie = 0x00; ifReg = 0x01;
            ramEnabled = false; romBank = 1; ramBank = 0; mbcMode = 0;
            divCounter = 0xABCC; timaCounter = 0; tima = 0; tma = 0; tac = 0;
            serialSb = 0; serialSc = 0; serialTransferring = false; serialCycles = 0;

            joySelect = 0x30; joyDir = 0x0F; joyBtn = 0x0F;
            lock (keyLock) { kbDir = kbBtn = padDir = padBtn = lastCombinedDir = lastCombinedBtn = 0x0F; pendingJoyIrq = false; }

            lcdc = 0x91; stat = 0x00; scy = scx = ly = lyc = wy = wx = 0; bgp = 0xFC; obp0 = obp1 = 0xFF;
            ppuCycles = 0; ppuMode = 2; winLine = 0; prevStatIrq = false; vblankReached = false; lcdOffFrames = 0;
            Audio.Reset(); ClearAllBuffers();
        }

        private void ClearAllBuffers()
        {
            int c0 = palette[0];
            for (int i = 0; i < backBuffer.Length; i++) backBuffer[i] = c0;
            lock (frameLock) { for (int i = 0; i < frontBuffer.Length; i++) frontBuffer[i] = prevFrontBuffer[i] = c0; }
        }

        private void CommitFrame()
        {
            lock (frameLock)
            {
                Buffer.BlockCopy(frontBuffer, 0, prevFrontBuffer, 0, frontBuffer.Length * 4);
                Buffer.BlockCopy(backBuffer, 0, frontBuffer, 0, backBuffer.Length * 4);
            }
        }

        public void CopyDisplayBuffer(int[] dst, bool blend)
        {
            lock (frameLock)
            {
                if (!blend) Buffer.BlockCopy(frontBuffer, 0, dst, 0, dst.Length * 4);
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

        public void SetKey(int btn, bool pressed)
        {
            lock (keyLock)
            {
                if (btn < 4) { byte m = (byte)(1 << btn); kbDir = pressed ? (byte)(kbDir & ~m) : (byte)(kbDir | m); }
                else if (btn < 8) { byte m = (byte)(1 << (btn - 4)); kbBtn = pressed ? (byte)(kbBtn & ~m) : (byte)(kbBtn | m); }
                UpdateJoyIrqLocked();
            }
        }

        public void SetGamepadState(byte dirMask, byte btnMask)
        {
            lock (keyLock) { padDir = (byte)(dirMask & 0x0F); padBtn = (byte)(btnMask & 0x0F); UpdateJoyIrqLocked(); }
        }

        private void UpdateJoyIrqLocked()
        {
            byte combDir = (byte)(kbDir & padDir), combBtn = (byte)(kbBtn & padBtn);
            if (((lastCombinedDir & ~combDir) != 0) || ((lastCombinedBtn & ~combBtn) != 0)) pendingJoyIrq = true;
            lastCombinedDir = combDir; lastCombinedBtn = combBtn;
        }

        private void SyncInput()
        {
            lock (keyLock) { joyDir = lastCombinedDir; joyBtn = lastCombinedBtn; if (pendingJoyIrq) { ifReg |= 0x10; pendingJoyIrq = false; } }
        }

        private bool CheckPreExecBreak()
        {
            if (skipNextBreakpoint) { skipNextBreakpoint = false; return false; }
            if (tempBreakpoint >= 0 && PC == tempBreakpoint) { tempBreakpoint = -1; BreakTriggered = true; LastBreakReason = string.Format("STEP OVER: PC=${0:X4}", PC); return true; }
            if (hasBreakpoints && execBreakpoints[PC]) { BreakTriggered = true; LastBreakReason = string.Format("BREAKPOINT: PC=${0:X4}", PC); return true; }
            return false;
        }

        public void RunFrame(bool dropAudioIfFull)
        {
            lock (emuLock)
            {
                if (!RomLoaded) return;
                SyncInput();
                if (hasCheats) ApplyCheatsInternal();
                vblankReached = false; int cycles = 0;
                bool debugCheck = hasBreakpoints || (tempBreakpoint >= 0);

                if ((lcdc & 0x80) == 0)
                {
                    while (cycles < 70224)
                    {
                        if (debugCheck && CheckPreExecBreak()) { CommitFrame(); return; }
                        int c = StepCpu(); totalCycles += c; UpdateTimers(c); UpdateSerial(c); UpdatePpu(c); Audio.Step(c, dropAudioIfFull); cycles += c;
                        if (BreakTriggered) { CommitFrame(); return; }
                        if (vblankReached) break;
                    }
                    if ((lcdc & 0x80) == 0 && ++lcdOffFrames >= 3)
                    {
                        int c0 = palette[0]; for (int i = 0; i < backBuffer.Length; i++) backBuffer[i] = c0; CommitFrame();
                    }
                }
                else
                {
                    lcdOffFrames = 0;
                    while (!vblankReached && cycles < 75000)
                    {
                        if (debugCheck && CheckPreExecBreak()) { CommitFrame(); return; }
                        int c = StepCpu(); totalCycles += c; UpdateTimers(c); UpdateSerial(c); UpdatePpu(c); Audio.Step(c, dropAudioIfFull); cycles += c;
                        if (BreakTriggered) { CommitFrame(); return; }
                    }
                }
            }
        }

        // ================= BUS, TIMERS, PPU & CPU =================

        private byte ReadByte(ushort addr)
        {
            if (addr < 0x4000) { int idx = ((mbcType == 1 && mbcMode == 1) ? ((ramBank << 5) % romBanks) : 0) * 0x4000 + addr; return idx < rom.Length ? rom[idx] : (byte)0xFF; }
            if (addr < 0x8000) { int idx = (((mbcType == 1) ? ((ramBank << 5) | romBank) : romBank) % romBanks) * 0x4000 + (addr - 0x4000); return idx < rom.Length ? rom[idx] : (byte)0xFF; }
            if (addr < 0xA000) return vram[addr - 0x8000];
            if (addr < 0xC000)
            {
                if (!ramEnabled || ramBanks == 0) return 0xFF;
                if (mbcType == 2) return (byte)(0xF0 | (eram[addr & 0x01FF] & 0x0F));
                if (mbcType == 3 && ramBank >= 0x08) return 0x00;
                return eram[((mbcType == 1 && mbcMode == 0) ? 0 : (ramBank % ramBanks)) * 0x2000 + (addr - 0xA000)];
            }
            if (addr < 0xE000) return wram[addr - 0xC000];
            if (addr < 0xFE00) return wram[addr - 0xE000];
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
            if (addr < 0xA000) { vram[addr - 0x8000] = val; return; }
            if (addr < 0xC000)
            {
                if (!ramEnabled || ramBanks == 0) return;
                if (mbcType == 2) { eram[addr & 0x01FF] = (byte)(val & 0x0F); if (hasBattery) { ramDirty = true; lastRamWriteTick = Environment.TickCount; } return; }
                if (mbcType == 3 && ramBank >= 0x08) return;
                eram[((mbcType == 1 && mbcMode == 0) ? 0 : (ramBank % ramBanks)) * 0x2000 + (addr - 0xA000)] = val;
                if (hasBattery) { ramDirty = true; lastRamWriteTick = Environment.TickCount; }
                return;
            }
            if (addr < 0xE000) { wram[addr - 0xC000] = val; return; }
            if (addr < 0xFE00) { wram[addr - 0xE000] = val; return; }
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
            switch (addr)
            {
                case 0xFF00:
                    SyncInput(); byte res = (byte)(0xC0 | joySelect | 0x0F);
                    if ((joySelect & 0x10) == 0) res &= (byte)(0xF0 | (joyDir & 0x0F));
                    if ((joySelect & 0x20) == 0) res &= (byte)(0xF0 | (joyBtn & 0x0F));
                    return res;
                case 0xFF01: return serialSb; case 0xFF02: return (byte)(serialSc | 0x7E);
                case 0xFF04: return (byte)(divCounter >> 8); case 0xFF05: return tima; case 0xFF06: return tma;
                case 0xFF07: return (byte)(tac | 0xF8); case 0xFF0F: return (byte)(ifReg | 0xE0);
                case 0xFF40: return lcdc;
                case 0xFF41: return (byte)(0x80 | (stat & 0x78) | ((ly == lyc) ? 4 : 0) | ((lcdc & 0x80) != 0 ? (ppuMode & 3) : 0));
                case 0xFF42: return scy; case 0xFF43: return scx; case 0xFF44: return ly; case 0xFF45: return lyc;
                case 0xFF47: return bgp; case 0xFF48: return obp0; case 0xFF49: return obp1; case 0xFF4A: return wy; case 0xFF4B: return wx;
                default: return io[addr - 0xFF00];
            }
        }

        private void WriteIO(ushort addr, byte val)
        {
            if (addr >= 0xFF10 && addr <= 0xFF3F) { Audio.WriteReg(addr, val); return; }
            switch (addr)
            {
                case 0xFF00: joySelect = (byte)(val & 0x30); break;
                case 0xFF01: serialSb = val; break;
                case 0xFF02:
                    serialSc = (byte)(val & 0x81);
                    if ((serialSc & 0x81) == 0x81)
                    {
                        lock (serialLock) { if (serialLog.Count >= 16384) serialLog.RemoveRange(0, 2048); serialLog.Add(serialSb); serialTotalBytes++; }
                        serialTransferring = true; serialCycles = 4096;
                    }
                    break;
                case 0xFF04: divCounter = 0; break; case 0xFF05: tima = val; break; case 0xFF06: tma = val; break;
                case 0xFF07: tac = (byte)(val & 0x07); break; case 0xFF0F: ifReg = (byte)(val & 0x1F); break;
                case 0xFF40:
                    bool wasOn = (lcdc & 0x80) != 0, nowOn = (val & 0x80) != 0; lcdc = val;
                    if (wasOn && !nowOn) { ly = 0; ppuCycles = 0; ppuMode = 0; winLine = 0; UpdateStatIrq(); }
                    else if (!wasOn && nowOn) { ly = 0; ppuCycles = 0; ppuMode = 2; winLine = 0; lcdOffFrames = 0; UpdateStatIrq(); }
                    break;
                case 0xFF41: stat = (byte)(val & 0x78); UpdateStatIrq(); break;
                case 0xFF42: scy = val; break; case 0xFF43: scx = val; break; case 0xFF44: break;
                case 0xFF45: lyc = val; UpdateStatIrq(); break;
                case 0xFF46: ushort src = (ushort)(val << 8); for (int i = 0; i < 0xA0; i++) oam[i] = ReadByte((ushort)(src + i)); break;
                case 0xFF47: bgp = val; break; case 0xFF48: obp0 = val; break; case 0xFF49: obp1 = val; break;
                case 0xFF4A: wy = val; break; case 0xFF4B: wx = val; break;
                default: io[addr - 0xFF00] = val; break;
            }
        }

        private void UpdateSerial(int cycles)
        {
            if (!serialTransferring) return;
            serialCycles -= cycles;
            if (serialCycles <= 0) { serialTransferring = false; serialSc &= 0x7F; serialSb = 0xFF; ifReg |= 0x08; }
        }

        private void UpdateTimers(int cycles)
        {
            divCounter = (divCounter + cycles) & 0xFFFF;
            if ((tac & 0x04) != 0)
            {
                int period = TimerPeriods[tac & 0x03]; timaCounter += cycles;
                while (timaCounter >= period) { timaCounter -= period; if (tima == 0xFF) { tima = tma; ifReg |= 0x04; } else tima++; }
            }
        }

        private void UpdateStatIrq()
        {
            if ((lcdc & 0x80) == 0) { prevStatIrq = false; return; }
            bool irq = ((stat & 0x40) != 0 && ly == lyc) || ((stat & 0x20) != 0 && ppuMode == 2) ||
                       ((stat & 0x10) != 0 && ppuMode == 1) || ((stat & 0x08) != 0 && ppuMode == 0);
            if (irq && !prevStatIrq) ifReg |= 0x02;
            prevStatIrq = irq;
        }

        private void UpdatePpu(int cycles)
        {
            if ((lcdc & 0x80) == 0) return;
            ppuCycles += cycles;
            if (ly < 144)
            {
                if (ppuCycles < 80) { if (ppuMode != 2) { ppuMode = 2; UpdateStatIrq(); } }
                else if (ppuCycles < 252) { if (ppuMode != 3) { ppuMode = 3; UpdateStatIrq(); } }
                else if (ppuCycles < 456) { if (ppuMode != 0) { ppuMode = 0; RenderScanline(); UpdateStatIrq(); } }
                else
                {
                    ppuCycles -= 456; ly++;
                    if (ly == 144) { ppuMode = 1; ifReg |= 0x01; CommitFrame(); vblankReached = true; UpdateStatIrq(); }
                    else { ppuMode = 2; UpdateStatIrq(); }
                }
            }
            else if (ppuCycles >= 456) { ppuCycles -= 456; ly++; if (ly >= 154) { ly = 0; winLine = 0; ppuMode = 2; } UpdateStatIrq(); }
        }

        private void RenderScanline()
        {
            int rowOffset = ly * 160;
            bool bgEnable = (lcdc & 0x01) != 0, unsignedData = (lcdc & 0x10) != 0;

            if (bgEnable && LayerBg)
            {
                int mapBase = ((lcdc & 0x08) != 0) ? 0x1C00 : 0x1800, y = (ly + scy) & 0xFF, tileRow = (y >> 3) * 32, fineY = y & 7;
                for (int px = 0; px < 160; px++)
                {
                    int x = (px + scx) & 0xFF; byte tileId = vram[mapBase + tileRow + (x >> 3)];
                    int tileAddr = unsignedData ? (tileId * 16) : (0x1000 + ((sbyte)tileId) * 16);
                    int bit = 7 - (x & 7), colIdx = (((vram[tileAddr + fineY * 2 + 1] >> bit) & 1) << 1) | ((vram[tileAddr + fineY * 2] >> bit) & 1);
                    bgColorIdx[px] = (byte)colIdx; backBuffer[rowOffset + px] = palette[(bgp >> (colIdx * 2)) & 3];
                }
            }
            else { int c0 = palette[0]; for (int px = 0; px < 160; px++) { bgColorIdx[px] = 0; backBuffer[rowOffset + px] = c0; } }

            if (bgEnable && (lcdc & 0x20) != 0 && ly >= wy && wx <= 166)
            {
                if (LayerWin)
                {
                    int winXStart = wx - 7, mapBase = ((lcdc & 0x40) != 0) ? 0x1C00 : 0x1800, tileRow = (winLine >> 3) * 32, fineY = winLine & 7;
                    for (int px = Math.Max(0, winXStart); px < 160; px++)
                    {
                        int x = px - winXStart; byte tileId = vram[mapBase + tileRow + (x >> 3)];
                        int tileAddr = unsignedData ? (tileId * 16) : (0x1000 + ((sbyte)tileId) * 16);
                        int bit = 7 - (x & 7), colIdx = (((vram[tileAddr + fineY * 2 + 1] >> bit) & 1) << 1) | ((vram[tileAddr + fineY * 2] >> bit) & 1);
                        bgColorIdx[px] = (byte)colIdx; backBuffer[rowOffset + px] = palette[(bgp >> (colIdx * 2)) & 3];
                    }
                }
                winLine++;
            }

            if ((lcdc & 0x02) != 0 && LayerObj)
            {
                int spriteH = ((lcdc & 0x04) != 0) ? 16 : 8, count = 0;
                for (int i = 0; i < 40 && count < 10; i++) { int sy = oam[i * 4] - 16; if (ly >= sy && ly < sy + spriteH) lineSprites[count++] = i; }
                for (int i = 1; i < count; i++) { int key = lineSprites[i], keyX = oam[key * 4 + 1], j = i - 1; while (j >= 0 && oam[lineSprites[j] * 4 + 1] > keyX) { lineSprites[j + 1] = lineSprites[j]; j--; } lineSprites[j + 1] = key; }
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
                        int px = sx + x; if (px < 0 || px >= 160 || spriteDrawn[px]) continue;
                        int bit = xFlip ? x : (7 - x), colIdx = (((hi >> bit) & 1) << 1) | ((lo >> bit) & 1);
                        if (colIdx == 0) continue;
                        spriteDrawn[px] = true;
                        if (!behindBg || bgColorIdx[px] == 0) backBuffer[rowOffset + px] = palette[(pal >> (colIdx * 2)) & 3];
                    }
                }
            }
        }

        private byte NextByte() { return ReadByte(PC++); }
        private ushort NextWord() { byte lo = ReadByte(PC++), hi = ReadByte(PC++); return (ushort)((hi << 8) | lo); }
        private void Push(ushort val) { SP--; WriteByte(SP, (byte)(val >> 8)); SP--; WriteByte(SP, (byte)(val & 0xFF)); }
        private ushort Pop() { byte lo = ReadByte(SP++), hi = ReadByte(SP++); return (ushort)((hi << 8) | lo); }

        private byte GetReg8(int r) { switch (r) { case 0: return B; case 1: return C; case 2: return D; case 3: return E; case 4: return H; case 5: return L; case 6: return ReadByte(HL); default: return A; } }
        private void SetReg8(int r, byte v) { switch (r) { case 0: B = v; break; case 1: C = v; break; case 2: D = v; break; case 3: E = v; break; case 4: H = v; break; case 5: L = v; break; case 6: WriteByte(HL, v); break; default: A = v; break; } }
        private byte Inc8(byte v) { byte res = (byte)(v + 1); FlagZ = (res == 0); FlagN = false; FlagH = ((v & 0x0F) + 1) > 0x0F; return res; }
        private byte Dec8(byte v) { byte res = (byte)(v - 1); FlagZ = (res == 0); FlagN = true; FlagH = (v & 0x0F) == 0; return res; }
        private void AddHL(ushort v) { int hl = HL, res = hl + v; FlagN = false; FlagH = ((hl & 0x0FFF) + (v & 0x0FFF)) > 0x0FFF; FlagC = res > 0xFFFF; HL = (ushort)res; }

        private void AluOp(int op, byte v)
        {
            int res, c;
            switch (op)
            {
                case 0: res = A + v; FlagZ = ((res & 0xFF) == 0); FlagN = false; FlagH = ((A & 0x0F) + (v & 0x0F)) > 0x0F; FlagC = res > 0xFF; A = (byte)res; break;
                case 1: c = FlagC ? 1 : 0; res = A + v + c; FlagZ = ((res & 0xFF) == 0); FlagN = false; FlagH = ((A & 0x0F) + (v & 0x0F) + c) > 0x0F; FlagC = res > 0xFF; A = (byte)res; break;
                case 2: res = A - v; FlagZ = ((res & 0xFF) == 0); FlagN = true; FlagH = (A & 0x0F) < (v & 0x0F); FlagC = A < v; A = (byte)res; break;
                case 3: c = FlagC ? 1 : 0; res = A - v - c; FlagZ = ((res & 0xFF) == 0); FlagN = true; FlagH = (A & 0x0F) < ((v & 0x0F) + c); FlagC = A < (v + c); A = (byte)res; break;
                case 4: A = (byte)(A & v); FlagZ = (A == 0); FlagN = false; FlagH = true; FlagC = false; break;
                case 5: A = (byte)(A ^ v); FlagZ = (A == 0); FlagN = false; FlagH = false; FlagC = false; break;
                case 6: A = (byte)(A | v); FlagZ = (A == 0); FlagN = false; FlagH = false; FlagC = false; break;
                case 7: res = A - v; FlagZ = ((res & 0xFF) == 0); FlagN = true; FlagH = (A & 0x0F) < (v & 0x0F); FlagC = A < v; break;
            }
        }

        private bool CheckCond(int cond) { switch (cond) { case 0: return !FlagZ; case 1: return FlagZ; case 2: return !FlagC; default: return FlagC; } }

        private int StepCpu()
        {
            currentOpPc = PC;
            byte pending = (byte)(ie & ifReg & 0x1F);
            if (halted) { if (pending != 0) halted = false; else return 4; }
            if (ime && pending != 0)
            {
                ime = false; eiPending = false;
                for (int i = 0; i < 5; i++)
                    if ((pending & (1 << i)) != 0) { ifReg = (byte)(ifReg & ~(1 << i)); Push(PC); PC = (ushort)(0x0040 + i * 8); return 20; }
            }
            bool enableImeAfter = eiPending; eiPending = false;
            if (traceEnabled) WriteTraceLineInternal();
            int cycles = ExecOpcode(NextByte());
            if (enableImeAfter) ime = true;
            return cycles;
        }

        private int ExecOpcode(byte op)
        {
            if (op >= 0x40 && op <= 0x7F) { if (op == 0x76) { halted = true; return 4; } int dst = (op >> 3) & 7, src = op & 7; SetReg8(dst, GetReg8(src)); return (dst == 6 || src == 6) ? 8 : 4; }
            if (op >= 0x80 && op <= 0xBF) { int src = op & 7; AluOp((op >> 3) & 7, GetReg8(src)); return (src == 6) ? 8 : 4; }

            switch (op)
            {
                case 0x00: return 4;
                case 0x01: BC = NextWord(); return 12; case 0x11: DE = NextWord(); return 12; case 0x21: HL = NextWord(); return 12; case 0x31: SP = NextWord(); return 12;
                case 0x02: WriteByte(BC, A); return 8; case 0x12: WriteByte(DE, A); return 8; case 0x22: WriteByte(HL, A); HL++; return 8; case 0x32: WriteByte(HL, A); HL--; return 8;
                case 0x0A: A = ReadByte(BC); return 8; case 0x1A: A = ReadByte(DE); return 8; case 0x2A: A = ReadByte(HL); HL++; return 8; case 0x3A: A = ReadByte(HL); HL--; return 8;
                case 0x03: BC++; return 8; case 0x13: DE++; return 8; case 0x23: HL++; return 8; case 0x33: SP++; return 8;
                case 0x0B: BC--; return 8; case 0x1B: DE--; return 8; case 0x2B: HL--; return 8; case 0x3B: SP--; return 8;
                case 0x04: case 0x0C: case 0x14: case 0x1C: case 0x24: case 0x2C: case 0x34: case 0x3C: { int r = (op >> 3) & 7; SetReg8(r, Inc8(GetReg8(r))); return (r == 6) ? 12 : 4; }
                case 0x05: case 0x0D: case 0x15: case 0x1D: case 0x25: case 0x2D: case 0x35: case 0x3D: { int r = (op >> 3) & 7; SetReg8(r, Dec8(GetReg8(r))); return (r == 6) ? 12 : 4; }
                case 0x06: case 0x0E: case 0x16: case 0x1E: case 0x26: case 0x2E: case 0x36: case 0x3E: { int r = (op >> 3) & 7; SetReg8(r, NextByte()); return (r == 6) ? 12 : 8; }
                case 0x07: { int c = (A >> 7) & 1; A = (byte)((A << 1) | c); FlagZ = FlagN = FlagH = false; FlagC = (c != 0); return 4; }
                case 0x0F: { int c = A & 1; A = (byte)((A >> 1) | (c << 7)); FlagZ = FlagN = FlagH = false; FlagC = (c != 0); return 4; }
                case 0x17: { int oldC = FlagC ? 1 : 0, c = (A >> 7) & 1; A = (byte)((A << 1) | oldC); FlagZ = FlagN = FlagH = false; FlagC = (c != 0); return 4; }
                case 0x1F: { int oldC = FlagC ? 1 : 0, c = A & 1; A = (byte)((A >> 1) | (oldC << 7)); FlagZ = FlagN = FlagH = false; FlagC = (c != 0); return 4; }
                case 0x08: { ushort a = NextWord(); WriteByte(a, (byte)(SP & 0xFF)); WriteByte((ushort)(a + 1), (byte)(SP >> 8)); return 20; }
                case 0x09: AddHL(BC); return 8; case 0x19: AddHL(DE); return 8; case 0x29: AddHL(HL); return 8; case 0x39: AddHL(SP); return 8;
                case 0x10: NextByte(); return 4;
                case 0x18: { sbyte off = (sbyte)NextByte(); PC = (ushort)(PC + off); return 12; }
                case 0x20: case 0x28: case 0x30: case 0x38: { sbyte off = (sbyte)NextByte(); if (CheckCond((op >> 3) & 3)) { PC = (ushort)(PC + off); return 12; } return 8; }
                case 0x27:
                {
                    int a = A;
                    if (!FlagN) { if (FlagH || (a & 0x0F) > 9) a += 0x06; if (FlagC || a > 0x9F) { a += 0x60; FlagC = true; } }
                    else { if (FlagH) a = (a - 6) & 0xFF; if (FlagC) a -= 0x60; }
                    A = (byte)(a & 0xFF); FlagZ = (A == 0); FlagH = false; return 4;
                }
                case 0x2F: A = (byte)~A; FlagN = true; FlagH = true; return 4;
                case 0x37: FlagN = false; FlagH = false; FlagC = true; return 4;
                case 0x3F: FlagN = false; FlagH = false; FlagC = !FlagC; return 4;
                case 0xC0: case 0xC8: case 0xD0: case 0xD8: if (CheckCond((op >> 3) & 3)) { PC = Pop(); return 20; } return 8;
                case 0xC9: PC = Pop(); return 16; case 0xD9: PC = Pop(); ime = true; return 16;
                case 0xC1: BC = Pop(); return 12; case 0xD1: DE = Pop(); return 12; case 0xE1: HL = Pop(); return 12;
                case 0xF1: { ushort v = Pop(); A = (byte)(v >> 8); F = (byte)(v & 0xF0); return 12; }
                case 0xC5: Push(BC); return 16; case 0xD5: Push(DE); return 16; case 0xE5: Push(HL); return 16;
                case 0xF5: Push((ushort)((A << 8) | (F & 0xF0))); return 16;
                case 0xC2: case 0xCA: case 0xD2: case 0xDA: { ushort a = NextWord(); if (CheckCond((op >> 3) & 3)) { PC = a; return 16; } return 12; }
                case 0xC3: PC = NextWord(); return 16; case 0xE9: PC = HL; return 4;
                case 0xC4: case 0xCC: case 0xD4: case 0xDC: { ushort a = NextWord(); if (CheckCond((op >> 3) & 3)) { Push(PC); PC = a; return 24; } return 12; }
                case 0xCD: { ushort a = NextWord(); Push(PC); PC = a; return 24; }
                case 0xC6: case 0xCE: case 0xD6: case 0xDE: case 0xE6: case 0xEE: case 0xF6: case 0xFE: AluOp((op >> 3) & 7, NextByte()); return 8;
                case 0xC7: case 0xCF: case 0xD7: case 0xDF: case 0xE7: case 0xEF: case 0xF7: case 0xFF: Push(PC); PC = (ushort)(op & 0x38); return 16;
                case 0xCB: return ExecCb(NextByte());
                case 0xE0: WriteByte((ushort)(0xFF00 + NextByte()), A); return 12;
                case 0xF0: A = ReadByte((ushort)(0xFF00 + NextByte())); return 12;
                case 0xE2: WriteByte((ushort)(0xFF00 + C), A); return 8;
                case 0xF2: A = ReadByte((ushort)(0xFF00 + C)); return 8;
                case 0xEA: WriteByte(NextWord(), A); return 16; case 0xFA: A = ReadByte(NextWord()); return 16;
                case 0xE8: { sbyte e = (sbyte)NextByte(); int u = e & 0xFF; FlagZ = FlagN = false; FlagH = ((SP & 0x0F) + (u & 0x0F)) > 0x0F; FlagC = ((SP & 0xFF) + u) > 0xFF; SP = (ushort)(SP + e); return 16; }
                case 0xF8: { sbyte e = (sbyte)NextByte(); int u = e & 0xFF; FlagZ = FlagN = false; FlagH = ((SP & 0x0F) + (u & 0x0F)) > 0x0F; FlagC = ((SP & 0xFF) + u) > 0xFF; HL = (ushort)(SP + e); return 12; }
                case 0xF9: SP = HL; return 8; case 0xF3: ime = false; eiPending = false; return 4; case 0xFB: eiPending = true; return 4;
                default: return 4;
            }
        }

        private int ExecCb(byte cb)
        {
            int r = cb & 7, bit = (cb >> 3) & 7, group = (cb >> 6) & 3;
            byte v = GetReg8(r);
            if (group == 0)
            {
                byte res = v; int c = 0;
                switch (bit)
                {
                    case 0: c = (v >> 7) & 1; res = (byte)((v << 1) | c); FlagC = (c != 0); break;
                    case 1: c = v & 1; res = (byte)((v >> 1) | (c << 7)); FlagC = (c != 0); break;
                    case 2: c = (v >> 7) & 1; res = (byte)((v << 1) | (FlagC ? 1 : 0)); FlagC = (c != 0); break;
                    case 3: c = v & 1; res = (byte)((v >> 1) | (FlagC ? 0x80 : 0)); FlagC = (c != 0); break;
                    case 4: c = (v >> 7) & 1; res = (byte)(v << 1); FlagC = (c != 0); break;
                    case 5: c = v & 1; res = (byte)((v >> 1) | (v & 0x80)); FlagC = (c != 0); break;
                    case 6: res = (byte)(((v & 0x0F) << 4) | ((v & 0xF0) >> 4)); FlagC = false; break;
                    case 7: c = v & 1; res = (byte)(v >> 1); FlagC = (c != 0); break;
                }
                FlagZ = (res == 0); FlagN = false; FlagH = false; SetReg8(r, res); return (r == 6) ? 16 : 8;
            }
            if (group == 1) { FlagZ = ((v & (1 << bit)) == 0); FlagN = false; FlagH = true; return (r == 6) ? 12 : 8; }
            if (group == 2) { SetReg8(r, (byte)(v & ~(1 << bit))); return (r == 6) ? 16 : 8; }
            SetReg8(r, (byte)(v | (1 << bit))); return (r == 6) ? 16 : 8;
        }
    }

    // ================= CONTROLS NATIUS DE VIDEO I DEV =================

    public class GbCanvas : Panel
    {
        public readonly int[] Pixels = new int[160 * 144];
        private GCHandle pixelHandle;
        private Bitmap displayBitmap;
        public bool IntegerScale = true, SmoothFilter = false;

        public GbCanvas()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.Opaque, true);
            UpdateStyles(); BackColor = Color.Black; Dock = DockStyle.Fill;
            pixelHandle = GCHandle.Alloc(Pixels, GCHandleType.Pinned);
            displayBitmap = new Bitmap(160, 144, 160 * 4, PixelFormat.Format32bppRgb, pixelHandle.AddrOfPinnedObject());
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics; g.Clear(Color.Black);
            int cw = ClientSize.Width, ch = ClientSize.Height;
            if (cw <= 0 || ch <= 0 || displayBitmap == null) return;
            int dw, dh;
            if (IntegerScale && cw >= 160 && ch >= 144) { int s = Math.Max(1, Math.Min(cw / 160, ch / 144)); dw = 160 * s; dh = 144 * s; }
            else { double s = Math.Min(cw / 160.0, ch / 144.0); dw = (int)Math.Round(160 * s); dh = (int)Math.Round(144 * s); }
            g.InterpolationMode = SmoothFilter ? InterpolationMode.HighQualityBilinear : InterpolationMode.NearestNeighbor;
            g.PixelOffsetMode = PixelOffsetMode.Half; g.CompositingMode = CompositingMode.SourceCopy; g.CompositingQuality = CompositingQuality.HighSpeed;
            g.DrawImage(displayBitmap, (cw - dw) / 2, (ch - dh) / 2, dw, dh);
        }

        protected override void OnResize(EventArgs e) { base.OnResize(e); Invalidate(); }
        protected override void Dispose(bool d) { if (d && displayBitmap != null) { displayBitmap.Dispose(); displayBitmap = null; } if (pixelHandle.IsAllocated) pixelHandle.Free(); base.Dispose(d); }
    }

    public class VramTilesCanvas : Panel
    {
        public readonly int[] Pixels = new int[128 * 192];
        private GCHandle handle; private Bitmap bmp;
        public bool ShowGrid = true; public int HoverTileX = -1, HoverTileY = -1;

        public VramTilesCanvas()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.Opaque, true);
            UpdateStyles(); Size = new Size(256, 384);
            handle = GCHandle.Alloc(Pixels, GCHandleType.Pinned);
            bmp = new Bitmap(128, 192, 128 * 4, PixelFormat.Format32bppRgb, handle.AddrOfPinnedObject());
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics; g.InterpolationMode = InterpolationMode.NearestNeighbor; g.PixelOffsetMode = PixelOffsetMode.Half;
            g.DrawImage(bmp, 0, 0, 256, 384);
            if (ShowGrid)
            {
                using (Pen pGrid = new Pen(Color.FromArgb(45, 0, 0, 0)))
                using (Pen pBlock = new Pen(Color.FromArgb(160, 255, 200, 0)))
                {
                    for (int x = 16; x < 256; x += 16) g.DrawLine(pGrid, x, 0, x, 384);
                    for (int y = 16; y < 384; y += 16) g.DrawLine(pGrid, 0, y, 256, y);
                    g.DrawLine(pBlock, 0, 128, 256, 128); g.DrawLine(pBlock, 0, 256, 256, 256);
                }
            }
            if (HoverTileX >= 0 && HoverTileX < 16 && HoverTileY >= 0 && HoverTileY < 24)
                using (Pen pSel = new Pen(Color.Cyan, 2f)) g.DrawRectangle(pSel, HoverTileX * 16, HoverTileY * 16, 16, 16);
        }

        protected override void Dispose(bool d) { if (d && bmp != null) { bmp.Dispose(); bmp = null; } if (handle.IsAllocated) handle.Free(); base.Dispose(d); }
    }

    public class TilemapCanvas : Panel
    {
        public readonly int[] Pixels = new int[256 * 256];
        private GCHandle handle; private Bitmap bmp;
        public bool ShowViewport = true, ShowGrid = true;
        public byte Scx = 0, Scy = 0; public int HoverTileX = -1, HoverTileY = -1;

        public TilemapCanvas()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.Opaque, true);
            UpdateStyles(); Size = new Size(512, 512);
            handle = GCHandle.Alloc(Pixels, GCHandleType.Pinned);
            bmp = new Bitmap(256, 256, 256 * 4, PixelFormat.Format32bppRgb, handle.AddrOfPinnedObject());
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics; g.InterpolationMode = InterpolationMode.NearestNeighbor; g.PixelOffsetMode = PixelOffsetMode.Half;
            g.DrawImage(bmp, 0, 0, 512, 512);
            if (ShowGrid)
                using (Pen pGrid = new Pen(Color.FromArgb(40, 0, 0, 0)))
                    for (int i = 16; i < 512; i += 16) { g.DrawLine(pGrid, i, 0, i, 512); g.DrawLine(pGrid, 0, i, 512, i); }
            if (ShowViewport)
                using (Pen pView = new Pen(Color.FromArgb(230, 255, 50, 50), 2f))
                {
                    int x1 = (Scx + 160) & 255, y1 = (Scy + 144) & 255;
                    DrawH(g, pView, Scx, x1, Scy); DrawH(g, pView, Scx, x1, y1); DrawV(g, pView, Scx, Scy, y1); DrawV(g, pView, x1, Scy, y1);
                }
            if (HoverTileX >= 0 && HoverTileX < 32 && HoverTileY >= 0 && HoverTileY < 32)
                using (Pen pSel = new Pen(Color.Cyan, 2f)) g.DrawRectangle(pSel, HoverTileX * 16, HoverTileY * 16, 16, 16);
        }

        private static void DrawH(Graphics g, Pen p, int x0, int x1, int y) { int sy = y * 2; if (x0 < x1) g.DrawLine(p, x0 * 2, sy, x1 * 2, sy); else { g.DrawLine(p, x0 * 2, sy, 512, sy); g.DrawLine(p, 0, sy, x1 * 2, sy); } }
        private static void DrawV(Graphics g, Pen p, int x, int y0, int y1) { int sx = x * 2; if (y0 < y1) g.DrawLine(p, sx, y0 * 2, sx, y1 * 2); else { g.DrawLine(p, sx, y0 * 2, sx, 512); g.DrawLine(p, sx, 0, sx, y1 * 2); } }
        protected override void Dispose(bool d) { if (d && bmp != null) { bmp.Dispose(); bmp = null; } if (handle.IsAllocated) handle.Free(); base.Dispose(d); }
    }

    public class ApuScopeCanvas : Panel
    {
        private readonly float[] ch1 = new float[Apu.ScopeSamples], ch2 = new float[Apu.ScopeSamples], ch3 = new float[Apu.ScopeSamples], ch4 = new float[Apu.ScopeSamples];
        private readonly byte[] waveRam = new byte[16];
        private ApuChannelInfo info;
        public bool StabilizeTrigger = true;

        private readonly Font fontTitle = new Font("Consolas", 9.5f, FontStyle.Bold), fontSmall = new Font("Consolas", 8.5f);
        private readonly SolidBrush bgBrush = new SolidBrush(Color.FromArgb(18, 20, 24)), boxBrush = new SolidBrush(Color.FromArgb(26, 29, 36));
        private readonly SolidBrush textBrush = new SolidBrush(Color.FromArgb(220, 225, 232)), mutedBrush = new SolidBrush(Color.FromArgb(130, 138, 150));
        private readonly Pen borderPen = new Pen(Color.FromArgb(52, 58, 70)), zeroPen = new Pen(Color.FromArgb(46, 52, 62));

        public ApuScopeCanvas()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.Opaque, true);
            UpdateStyles(); Dock = DockStyle.Fill;
        }

        public void UpdateFromApu(Apu apu) { apu.CopyScopeSnapshot(ch1, ch2, ch3, ch4, waveRam, out info); Invalidate(); }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics; g.SmoothingMode = SmoothingMode.AntiAlias;
            int w = ClientSize.Width, h = ClientSize.Height; g.FillRectangle(bgBrush, 0, 0, w, h);
            if (w < 200 || h < 200) return;

            int pad = 10, waveH = 112, gridH = Math.Max(140, h - waveH - pad * 3), cellW = (w - pad * 3) / 2, cellH = (gridH - pad) / 2;
            string[] dutyStr = { "12.5%", "25%", "50%", "75%" }, wVolStr = { "0%", "100%", "50%", "25%" };

            DrawScopeBox(g, new Rectangle(pad, pad, cellW, cellH), ch1, Color.FromArgb(120, 225, 130), string.Format("CH1 Pulse+Sweep  [{0}]", info.Ch1On ? "ON" : "off"), string.Format("{0:F0} Hz | Duty {1} | Vol {2}/15", info.Ch1On ? info.Ch1Hz : 0, dutyStr[info.Ch1Duty & 3], info.Ch1Vol), info.Ch1On, true);
            DrawScopeBox(g, new Rectangle(pad * 2 + cellW, pad, cellW, cellH), ch2, Color.FromArgb(80, 200, 250), string.Format("CH2 Pulse  [{0}]", info.Ch2On ? "ON" : "off"), string.Format("{0:F0} Hz | Duty {1} | Vol {2}/15", info.Ch2On ? info.Ch2Hz : 0, dutyStr[info.Ch2Duty & 3], info.Ch2Vol), info.Ch2On, true);
            DrawScopeBox(g, new Rectangle(pad, pad * 2 + cellH, cellW, cellH), ch3, Color.FromArgb(250, 195, 70), string.Format("CH3 Wave RAM  [{0}]", info.Ch3On ? "ON" : "off"), string.Format("{0:F0} Hz | Sortida {1}", info.Ch3On ? info.Ch3Hz : 0, wVolStr[info.Ch3VolCode & 3]), info.Ch3On, true);
            DrawScopeBox(g, new Rectangle(pad * 2 + cellW, pad * 2 + cellH, cellW, cellH), ch4, Color.FromArgb(235, 110, 210), string.Format("CH4 Noise LFSR  [{0}]", info.Ch4On ? "ON" : "off"), string.Format("Mode {0}-bit | Vol {1}/15", info.Ch4Width7 ? 7 : 15, info.Ch4Vol), info.Ch4On, false);
            DrawWaveRamBox(g, new Rectangle(pad, pad * 2 + gridH, w - pad * 2, waveH));
        }

        private void DrawScopeBox(Graphics g, Rectangle rect, float[] data, Color traceColor, string title, string sub, bool active, bool allowTrigger)
        {
            g.FillRectangle(boxBrush, rect); g.DrawRectangle(borderPen, rect);
            g.DrawString(title, fontTitle, active ? textBrush : mutedBrush, rect.X + 8, rect.Y + 6);
            g.DrawString(sub, fontSmall, mutedBrush, rect.X + 8, rect.Y + 23);
            int plotTop = rect.Y + 42, plotH = Math.Max(20, rect.Height - 50), plotLeft = rect.X + 8, plotW = Math.Max(20, rect.Width - 16);
            float midY = plotTop + plotH * 0.5f; g.DrawLine(zeroPen, plotLeft, midY, plotLeft + plotW, midY);

            int start = 0; const int drawLen = 128;
            if (StabilizeTrigger && allowTrigger && active)
                for (int i = 0; i < Apu.ScopeSamples - drawLen - 1; i++) if (data[i] <= 0f && data[i + 1] > 0f) { start = i; break; }

            PointF[] pts = new PointF[drawLen]; float amp = plotH * 0.44f;
            for (int i = 0; i < drawLen; i++)
            {
                float v = Math.Max(-1f, Math.Min(1f, data[start + i]));
                pts[i] = new PointF(plotLeft + (i * (float)plotW / (drawLen - 1)), midY - v * amp);
            }
            using (Pen p = new Pen(active ? traceColor : Color.FromArgb(75, traceColor), active ? 1.8f : 1.0f)) g.DrawLines(p, pts);
        }

        private void DrawWaveRamBox(Graphics g, Rectangle rect)
        {
            g.FillRectangle(boxBrush, rect); g.DrawRectangle(borderPen, rect);
            g.DrawString(string.Format("Wave RAM (0xFF30-0xFF3F) · 32 mostres 4-bit   |   NR52:{0}  NR50:L{1}/R{2}  NR51:${3:X2}",
                info.Power ? "ON" : "OFF", info.MasterVolL, info.MasterVolR, info.Panning), fontTitle, textBrush, rect.X + 8, rect.Y + 6);
            int left = rect.X + 10, top = rect.Y + 28, plotW = Math.Max(64, rect.Width - 20), plotH = Math.Max(24, rect.Height - 52);
            float barW = plotW / 32.0f;
            using (SolidBrush barBrush = new SolidBrush(Color.FromArgb(250, 195, 70)))
                for (int i = 0; i < 32; i++)
                {
                    int nib = ((i & 1) == 0) ? (waveRam[i >> 1] >> 4) : (waveRam[i >> 1] & 0x0F);
                    float bh = Math.Max(2f, (nib / 15.0f) * plotH);
                    g.FillRectangle(barBrush, left + i * barW + 1, top + plotH - bh, Math.Max(2f, barW - 2f), bh);
                }
            StringBuilder hex = new StringBuilder(48);
            for (int i = 0; i < 16; i++) { if (i > 0) hex.Append(' '); hex.Append(waveRam[i].ToString("X2")); }
            g.DrawString(hex.ToString(), fontSmall, mutedBrush, rect.X + 10, rect.Bottom - 18);
        }

        protected override void Dispose(bool d)
        {
            if (d) { fontTitle.Dispose(); fontSmall.Dispose(); bgBrush.Dispose(); boxBrush.Dispose(); textBrush.Dispose(); mutedBrush.Dispose(); borderPen.Dispose(); zeroPen.Dispose(); }
            base.Dispose(d);
        }
    }

    public class OamCanvas : Panel
    {
        public readonly int[] Pixels = new int[64 * 80];
        private GCHandle handle; private Bitmap bmp;
        public int HoverIndex = -1, SelectedIndex = 0;

        public OamCanvas()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.Opaque, true);
            UpdateStyles(); Size = new Size(256, 320);
            handle = GCHandle.Alloc(Pixels, GCHandleType.Pinned);
            bmp = new Bitmap(64, 80, 64 * 4, PixelFormat.Format32bppRgb, handle.AddrOfPinnedObject());
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics; g.InterpolationMode = InterpolationMode.NearestNeighbor; g.PixelOffsetMode = PixelOffsetMode.Half;
            g.DrawImage(bmp, 0, 0, 256, 320);
            using (Pen pGrid = new Pen(Color.FromArgb(90, 95, 110)))
            {
                for (int x = 32; x < 256; x += 32) g.DrawLine(pGrid, x, 0, x, 320);
                for (int y = 64; y < 320; y += 64) g.DrawLine(pGrid, 0, y, 256, y);
            }
            if (SelectedIndex >= 0 && SelectedIndex < 40)
                using (Pen pSel = new Pen(Color.Gold, 2f)) g.DrawRectangle(pSel, (SelectedIndex & 7) * 32 + 1, (SelectedIndex >> 3) * 64 + 1, 30, 62);
            if (HoverIndex >= 0 && HoverIndex < 40)
                using (Pen pHov = new Pen(Color.Cyan, 2f)) g.DrawRectangle(pHov, (HoverIndex & 7) * 32 + 1, (HoverIndex >> 3) * 64 + 1, 30, 62);
        }

        protected override void Dispose(bool d) { if (d && bmp != null) { bmp.Dispose(); bmp = null; } if (handle.IsAllocated) handle.Free(); base.Dispose(d); }
    }

    public class EmulatorRunner
    {
        private readonly Emulator emu;
        private readonly GbCanvas canvas;
        private readonly WaveOutPlayer audio;
        public readonly XInputReader Gamepad;
        private Thread thread;
        private volatile bool running;
        private int paintPending;

        public volatile bool Paused = false, KeyboardTurbo = false, ActiveTurbo = false, VSync = true, FrameBlend = true;
        public volatile int CurrentFps = 0;

        public EmulatorRunner(Emulator emu, GbCanvas canvas, WaveOutPlayer audio, XInputReader gamepad)
        {
            this.emu = emu; this.canvas = canvas; this.audio = audio; this.Gamepad = gamepad;
        }

        public void Start() { if (running) return; running = true; thread = new Thread(Loop) { IsBackground = true, Priority = ThreadPriority.AboveNormal }; thread.Start(); }
        public void Stop() { running = false; if (thread != null && thread.IsAlive) thread.Join(500); }

        public void ForceRepaint()
        {
            if (canvas.IsHandleCreated && !canvas.IsDisposed) { emu.CopyDisplayBuffer(canvas.Pixels, FrameBlend); canvas.Invalidate(); }
        }

        private void RequestRepaint()
        {
            if (Interlocked.Exchange(ref paintPending, 1) == 0)
            {
                try { if (canvas.IsHandleCreated && !canvas.IsDisposed) canvas.BeginInvoke((Action)DoPaint); else Interlocked.Exchange(ref paintPending, 0); }
                catch { Interlocked.Exchange(ref paintPending, 0); }
            }
        }

        private void DoPaint()
        {
            Interlocked.Exchange(ref paintPending, 0);
            if (!canvas.IsDisposed) { emu.CopyDisplayBuffer(canvas.Pixels, FrameBlend); canvas.Invalidate(); canvas.Update(); }
        }

        private void Loop()
        {
            Stopwatch sw = Stopwatch.StartNew();
            const double FrameMs = 1000.0 / 59.7275;
            double nextFrameMs = sw.Elapsed.TotalMilliseconds, fpsStartMs = nextFrameMs;
            int frames = 0;

            while (running)
            {
                byte pDir, pBtn; bool padTurbo = false;
                if (Gamepad != null) { Gamepad.Poll(out pDir, out pBtn, out padTurbo); emu.SetGamepadState(pDir, pBtn); }

                if (!emu.RomLoaded || Paused)
                {
                    if (audio != null) audio.FlushSilence();
                    ActiveTurbo = false; Thread.Sleep(16); nextFrameMs = sw.Elapsed.TotalMilliseconds;
                    CurrentFps = 0; frames = 0; fpsStartMs = nextFrameMs; continue;
                }

                bool isTurbo = KeyboardTurbo || padTurbo; ActiveTurbo = isTurbo;
                if (isTurbo)
                {
                    emu.Audio.SetRateSkew(1.0);
                    for (int k = 0; k < 3; k++) { emu.RunFrame(true); frames++; if (emu.BreakTriggered) { Paused = true; break; } }
                    RequestRepaint();
                    if (Paused) continue;
                    if (VSync) NativeMethods.DwmFlush(); else Thread.Sleep(1);
                    nextFrameMs = sw.Elapsed.TotalMilliseconds;
                }
                else
                {
                    if (audio != null && audio.IsAvailable)
                        emu.Audio.SetRateSkew(1.0 + Math.Max(-0.015, Math.Min(0.015, (audio.GetQueuedCount() - 2.5) * 0.0045)));

                    emu.RunFrame(false); frames++; RequestRepaint();
                    if (emu.BreakTriggered) { Paused = true; continue; }

                    nextFrameMs += FrameMs; double now = sw.Elapsed.TotalMilliseconds;
                    if (VSync)
                    {
                        while (running && (now = sw.Elapsed.TotalMilliseconds) < (nextFrameMs - 2.5))
                            if (NativeMethods.DwmFlush() != 0) { Thread.Sleep(1); break; }
                        now = sw.Elapsed.TotalMilliseconds;
                        if (Math.Abs(now - nextFrameMs) < 4.0 || (now - nextFrameMs) > 50.0) nextFrameMs = now;
                    }
                    else
                    {
                        while (running && (now = sw.Elapsed.TotalMilliseconds) < (nextFrameMs - 1.5)) Thread.Sleep(1);
                        while (running && (now = sw.Elapsed.TotalMilliseconds) < nextFrameMs) Thread.SpinWait(50);
                        if (now - nextFrameMs > 50.0) nextFrameMs = now;
                    }
                }

                double elapsedFps = sw.Elapsed.TotalMilliseconds - fpsStartMs;
                if (elapsedFps >= 500.0) { CurrentFps = (int)Math.Round(frames * 1000.0 / elapsedFps); frames = 0; fpsStartMs = sw.Elapsed.TotalMilliseconds; }
            }
        }
    }
}
'@
    try {
        Add-Type -TypeDefinition $csharpCode -Language CSharp -ReferencedAssemblies $refAssemblies -ErrorAction Stop
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show(
            "Error compilant el nucli C#:`n$($_.Exception.Message)",
            "Error de compilacio", "OK", "Error"
        ) | Out-Null
        return
    }
}
# ==============================================================================
# GameBoyDMG_Dev.ps1 (v8-Dev - GbDmgV8Dev) - PART 2 DE 2 (Capa PowerShell + UI)
# Codi creat per Gemini
# ==============================================================================

# --- Inicialitzacio DPI i rellotge ---
try { [GbDmgV8Dev.NativeMethods]::SetProcessDPIAware() | Out-Null } catch {}
[System.Windows.Forms.Application]::EnableVisualStyles()
[GbDmgV8Dev.NativeMethods]::timeBeginPeriod(1) | Out-Null

# --- Directori de configuracio (compatible amb script .ps1 i executable ps2exe) ---
$script:appDir = if ($PSScriptRoot) { $PSScriptRoot } else { [System.AppDomain]::CurrentDomain.BaseDirectory }
$script:configPath = Join-Path $script:appDir "GameBoyDMG_config.json"

# --- Paletes de color (RGB 24-bit positius) ---
$script:palettes = @(
    @{ Name = "DMG Verd Classic"; Colors = @(0xE0F8D0, 0x88C070, 0x346856, 0x081820) },
    @{ Name = "Game Boy Pocket";  Colors = @(0xE0E0E0, 0xA8A8A8, 0x545454, 0x101010) },
    @{ Name = "LCD BGB";          Colors = @(0x9BBC0F, 0x8BAC0F, 0x306230, 0x0F380F) },
    @{ Name = "Blanc i Negre";    Colors = @(0xFFFFFF, 0xAAAAAA, 0x555555, 0x000000) }
)

$script:initialRomPath = $RomPath
$script:audio = New-Object GbDmgV8Dev.WaveOutPlayer
$script:gamepad = New-Object GbDmgV8Dev.XInputReader
$script:emu = New-Object GbDmgV8Dev.Emulator($script:audio)
$script:canvas = New-Object GbDmgV8Dev.GbCanvas
$script:runner = New-Object GbDmgV8Dev.EmulatorRunner($script:emu, $script:canvas, $script:audio, $script:gamepad)
$script:currentRomPath = ""
$script:stateSlot = 1
$script:paletteIndex = 0
$script:recentRoms = @()
$script:mRecent = $null
$script:baseStatusText = "Arrossega una ROM .gb o ves a Arxiu -> Obrir ROM"
$script:toastUntil = [DateTime]::MinValue
$script:isShuttingDown = $false
$script:lastHandledBreakReason = ""

# Referencies a finestres Dev (Fases 1, 2 i 3)
$script:vramForm = $null
$script:vramTilesCanvas = $null
$script:tilemapCanvas = $null
$script:vramRegLabel = $null
$script:vramHoverLabel = $null
$script:chkVramBgp = $null
$script:cmbMapSel = $null
$script:cmbAddrSel = $null
$script:chkDevBg = $null
$script:chkDevWin = $null
$script:chkDevObj = $null

$script:serialForm = $null
$script:serialBox = $null
$script:serialInfoLabel = $null
$script:chkSerialHex = $null
$script:chkSerialAutoScroll = $null
$script:lastSerialBytes = -1
$script:lastSerialHexMode = $false

$script:scopeForm = $null
$script:scopeCanvas = $null
$script:chkScopeCh1 = $null
$script:chkScopeCh2 = $null
$script:chkScopeCh3 = $null
$script:chkScopeCh4 = $null

$script:cpuForm = $null
$script:cpuDisasmBox = $null
$script:cpuRegsBox = $null
$script:cpuStackBox = $null
$script:cpuBpList = $null
$script:cpuAddrInput = $null
$script:cpuDisasmAddrInput = $null
$script:chkCpuFollowPc = $null
$script:cpuBreakLbl = $null
$script:btnCpuRunPause = $null
$script:btnCpuTrace = $null
$script:cpuDisasmBase = [uint16]0x0100

$script:hexForm = $null
$script:hexDumpBox = $null
$script:hexAddrInput = $null
$script:hexPokeAddrInput = $null
$script:hexPokeValInput = $null
$script:chkHexAuto = $null
$script:hexStatusLbl = $null
$script:hexBaseAddr = [uint16]0xC000

$script:oamForm = $null
$script:oamCanvas = $null
$script:oamTableBox = $null
$script:oamHoverLbl = $null

$script:cheatForm = $null
$script:cheatValInput = $null
$script:chkCheatHex = $null
$script:chkCheatEram = $null
$script:cheatResList = $null
$script:cheatCountLbl = $null
$script:cheatFreezeAddr = $null
$script:cheatFreezeVal = $null
$script:cheatFreezeName = $null
$script:cheatActiveList = $null

# ==============================================================================
# PERSISTENCIA DE CONFIGURACIO (JSON)
# ==============================================================================

function Save-UserConfig {
    try {
        $cfg = [ordered]@{
            PaletteIndex = $script:paletteIndex
            Volume       = [Math]::Round([double]$script:emu.Audio.UserVolume, 2)
            Muted        = [bool]$script:emu.Audio.Muted
            FrameBlend   = [bool]$script:runner.FrameBlend
            IntegerScale = [bool]$script:canvas.IntegerScale
            VSync        = [bool]$script:runner.VSync
            SmoothFilter = [bool]$script:canvas.SmoothFilter
            SwapAB       = [bool]$script:gamepad.SwapAB
            RecentRoms   = @($script:recentRoms)
        }
        $json = $cfg | ConvertTo-Json -Depth 3
        [System.IO.File]::WriteAllText($script:configPath, $json, [System.Text.Encoding]::UTF8)
    }
    catch {}
}

function Load-UserConfig {
    if (-not (Test-Path -LiteralPath $script:configPath)) { return }
    try {
        $raw = [System.IO.File]::ReadAllText($script:configPath, [System.Text.Encoding]::UTF8)
        $cfg = $raw | ConvertFrom-Json
        if ($null -eq $cfg) { return }

        if ($null -ne $cfg.PaletteIndex) {
            $idx = [int]$cfg.PaletteIndex
            if ($idx -ge 0 -and $idx -lt $script:palettes.Count) { $script:paletteIndex = $idx }
        }
        if ($null -ne $cfg.Volume) {
            $v = [Math]::Max(0.0, [Math]::Min(1.0, [double]$cfg.Volume))
            $script:emu.Audio.UserVolume = [float]$v
        }
        if ($null -ne $cfg.Muted)        { $script:emu.Audio.Muted        = [bool]$cfg.Muted }
        if ($null -ne $cfg.FrameBlend)   { $script:runner.FrameBlend      = [bool]$cfg.FrameBlend }
        if ($null -ne $cfg.IntegerScale) { $script:canvas.IntegerScale    = [bool]$cfg.IntegerScale }
        if ($null -ne $cfg.VSync)        { $script:runner.VSync           = [bool]$cfg.VSync }
        if ($null -ne $cfg.SmoothFilter) { $script:canvas.SmoothFilter    = [bool]$cfg.SmoothFilter }
        if ($null -ne $cfg.SwapAB)       { $script:gamepad.SwapAB         = [bool]$cfg.SwapAB }

        if ($null -ne $cfg.RecentRoms) {
            $list = New-Object System.Collections.Generic.List[string]
            foreach ($r in @($cfg.RecentRoms)) {
                if ($list.Count -ge 4) { break }
                $s = [string]$r
                if (-not [string]::IsNullOrWhiteSpace($s)) {
                    $dup = $false
                    foreach ($ex in $list) {
                        if ($ex.Equals($s, [System.StringComparison]::OrdinalIgnoreCase)) { $dup = $true; break }
                    }
                    if (-not $dup) { $list.Add($s) }
                }
            }
            $script:recentRoms = @($list.ToArray())
        }
    }
    catch {}
}

# ==============================================================================
# UTILITATS, ROMS, BATERIA I SAVE STATES
# ==============================================================================

function Show-StatusToast([string]$text, [int]$seconds = 2) {
    if ($null -ne $script:statusLabel) { $script:statusLabel.Text = $text }
    $script:toastUntil = [DateTime]::Now.AddSeconds($seconds)
}

function Set-GbPalette([int]$index, [bool]$persist = $true) {
    if ($index -lt 0 -or $index -ge $script:palettes.Count) { return }
    $script:paletteIndex = $index
    $p = $script:palettes[$index].Colors
    $script:emu.SetPalette([int]$p[0], [int]$p[1], [int]$p[2], [int]$p[3])
    if ($null -ne $script:paletteItems) {
        for ($i = 0; $i -lt $script:paletteItems.Count; $i++) {
            $script:paletteItems[$i].Checked = ($i -eq $index)
        }
    }
    $script:runner.ForceRepaint()
    if ($persist) { Save-UserConfig }
}

function Parse-HexUInt16([string]$text, [ref]$result) {
    [uint16]$v = 0
    $ok = $script:emu.TryResolveAddress($text, [ref]$v)
    if ($ok) { $result.Value = $v }
    return $ok
}

function Parse-HexByte([string]$text, [ref]$result) {
    if ([string]::IsNullOrWhiteSpace($text)) { return $false }
    $clean = $text.Trim()
    if ($clean.StartsWith("0x", [System.StringComparison]::OrdinalIgnoreCase)) { $clean = $clean.Substring(2) }
    elseif ($clean.StartsWith("$")) { $clean = $clean.Substring(1) }
    [byte]$v = 0
    $ok = [byte]::TryParse($clean, [System.Globalization.NumberStyles]::HexNumber, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$v)
    if ($ok) { $result.Value = $v }
    return $ok
}

function Parse-SearchByte([string]$txt, [bool]$isHex, [ref]$valOut) {
    if ([string]::IsNullOrWhiteSpace($txt)) { return $false }
    [byte]$b = 0
    if ($isHex) {
        if (Parse-HexByte $txt ([ref]$b)) { $valOut.Value = $b; return $true }
        return $false
    }
    if ([byte]::TryParse($txt.Trim(), [ref]$b)) { $valOut.Value = $b; return $true }
    return $false
}

function Save-BatteryRam([bool]$onlyIfDirty = $false) {
    if (-not $script:currentRomPath -or -not $script:emu.HasBattery) { return }
    $ram = if ($onlyIfDirty) { $script:emu.ConsumeDirtySaveRam(1500) } else { $script:emu.GetSaveRam() }
    if ($null -ne $ram) {
        $savPath = [System.IO.Path]::ChangeExtension($script:currentRomPath, ".sav")
        try {
            [System.IO.File]::WriteAllBytes($savPath, $ram)
            if ($onlyIfDirty) { Show-StatusToast "Partida desada (.sav)" 2 }
        }
        catch {}
    }
}

function Get-StatePath([int]$slot) {
    if (-not $script:currentRomPath) { return "" }
    return [System.IO.Path]::ChangeExtension($script:currentRomPath, ".st$slot")
}

function Save-CurrentState {
    if (-not $script:emu.RomLoaded -or -not $script:currentRomPath) { return }
    try {
        $bytes = $script:emu.SaveState()
        $path = Get-StatePath $script:stateSlot
        [System.IO.File]::WriteAllBytes($path, $bytes)
        Show-StatusToast "Save State desat al Slot $($script:stateSlot)" 2
    }
    catch {
        Show-StatusToast "Error desant Save State: $($_.Exception.Message)" 3
    }
}

function Load-CurrentState {
    if (-not $script:emu.RomLoaded -or -not $script:currentRomPath) { return }
    $path = Get-StatePath $script:stateSlot
    if (-not (Test-Path -LiteralPath $path)) {
        Show-StatusToast "No hi ha cap Save State al Slot $($script:stateSlot)" 2
        return
    }
    try {
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $script:emu.LoadState($bytes)
        $script:runner.ForceRepaint()
        Update-CpuDebuggerView
        Update-HexViewer
        Show-StatusToast "Save State carregat del Slot $($script:stateSlot)" 2
    }
    catch {
        Show-StatusToast "Error carregant Slot $($script:stateSlot): $($_.Exception.Message)" 3
    }
}

function Select-StateSlot([int]$slot) {
    $script:stateSlot = $slot
    for ($i = 0; $i -lt $script:slotItems.Count; $i++) {
        $script:slotItems[$i].Checked = (($i + 1) -eq $slot)
    }
    $path = Get-StatePath $slot
    $exists = if ($path -and (Test-Path -LiteralPath $path)) { "ocupat" } else { "buit" }
    Show-StatusToast "Slot de Save State: $slot ($exists)" 2
}

function Toggle-PauseExecution {
    if ($script:runner.Paused) {
        $script:emu.ClearBreakForResume()
        $script:lastHandledBreakReason = ""
        $script:runner.Paused = $false
    }
    else {
        $script:runner.Paused = $true
    }
    Update-CpuDebuggerView
}

function Update-RecentRomsMenu {
    if ($null -eq $script:mRecent -or $script:mRecent.IsDisposed) { return }
    $script:mRecent.DropDownItems.Clear()

    if ($null -eq $script:recentRoms -or $script:recentRoms.Count -eq 0) {
        $empty = New-Object System.Windows.Forms.ToolStripMenuItem("(Cap ROM recent)")
        $empty.Enabled = $false
        [void]$script:mRecent.DropDownItems.Add($empty)
        return
    }

    for ($i = 0; $i -lt $script:recentRoms.Count; $i++) {
        $rPath = $script:recentRoms[$i]
        $fileName = ([System.IO.Path]::GetFileName($rPath)).Replace('&', '&&')
        $mi = New-Object System.Windows.Forms.ToolStripMenuItem("&$($i + 1). $fileName")
        $mi.Tag = $rPath
        $mi.ToolTipText = $rPath
        $mi.Add_Click({
            param($s, $e)
            $target = [string]$s.Tag
            if (Test-Path -LiteralPath $target) {
                Load-GbRom $target
            }
            else {
                $script:recentRoms = @($script:recentRoms | Where-Object { -not $_.Equals($target, [System.StringComparison]::OrdinalIgnoreCase) })
                Update-RecentRomsMenu
                Save-UserConfig
                Show-StatusToast "ROM no trobada (eliminada de recents)" 3
            }
        })
        [void]$script:mRecent.DropDownItems.Add($mi)
    }

    [void]$script:mRecent.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    $miClear = New-Object System.Windows.Forms.ToolStripMenuItem("Netejar historial")
    $miClear.Add_Click({
        $script:recentRoms = @()
        Update-RecentRomsMenu
        Save-UserConfig
        Show-StatusToast "Historial de ROMs recents netejat" 2
    })
    [void]$script:mRecent.DropDownItems.Add($miClear)
}

function Add-RecentRom([string]$path) {
    if ([string]::IsNullOrWhiteSpace($path)) { return }
    $full = [System.IO.Path]::GetFullPath($path)
    $list = New-Object System.Collections.Generic.List[string]
    $list.Add($full)
    foreach ($item in $script:recentRoms) {
        if ($list.Count -ge 4) { break }
        if (-not [string]::IsNullOrWhiteSpace($item) -and -not $item.Equals($full, [System.StringComparison]::OrdinalIgnoreCase)) {
            $list.Add($item)
        }
    }
    $script:recentRoms = @($list.ToArray())
    Update-RecentRomsMenu
    Save-UserConfig
}

function Load-GbRom([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return }
    Save-BatteryRam $false
    try {
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $script:emu.LoadRom($bytes)
        $script:currentRomPath = $path
        Add-RecentRom $path
        $script:lastSerialBytes = -1
        $script:lastHandledBreakReason = ""
        $extraMsg = ""

        $savPath = [System.IO.Path]::ChangeExtension($path, ".sav")
        if ($script:emu.HasBattery -and (Test-Path -LiteralPath $savPath)) {
            $script:emu.LoadSaveRam([System.IO.File]::ReadAllBytes($savPath))
            $extraMsg += " (.sav)"
        }

        $symPath = [System.IO.Path]::ChangeExtension($path, ".sym")
        if (Test-Path -LiteralPath $symPath) {
            try {
                $symCnt = $script:emu.LoadSymText([System.IO.File]::ReadAllText($symPath, [System.Text.Encoding]::UTF8))
                if ($symCnt -gt 0) { $extraMsg += " (.sym: $symCnt)" }
            }
            catch {}
        }

        $script:runner.Paused = $false
        $script:form.Text = "Game Boy DMG [Dev v8] - $($script:emu.RomTitle)"
        $script:baseStatusText = "$($script:emu.RomTitle) [$($script:emu.MbcName)]"
        if ($extraMsg) { Show-StatusToast "$($script:baseStatusText)$extraMsg" 3 }
        else { $script:statusLabel.Text = $script:baseStatusText }

        Update-CpuDebuggerView
        Update-HexViewer
        Refresh-CheatUi
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show("Error carregant la ROM:`n$($_.Exception.Message)", "Error", "OK", "Error") | Out-Null
    }
}

function Sync-PpuLayerChecks {
    $script:miLayerBg.Checked = $script:emu.LayerBg
    $script:miLayerWin.Checked = $script:emu.LayerWin
    $script:miLayerObj.Checked = $script:emu.LayerObj
    if ($null -ne $script:chkDevBg)  { $script:chkDevBg.Checked  = $script:emu.LayerBg }
    if ($null -ne $script:chkDevWin) { $script:chkDevWin.Checked = $script:emu.LayerWin }
    if ($null -ne $script:chkDevObj) { $script:chkDevObj.Checked = $script:emu.LayerObj }
}

function Sync-ApuChannelChecks {
    $script:miCh1.Checked = $script:emu.Audio.EnableCh1
    $script:miCh2.Checked = $script:emu.Audio.EnableCh2
    $script:miCh3.Checked = $script:emu.Audio.EnableCh3
    $script:miCh4.Checked = $script:emu.Audio.EnableCh4
    if ($null -ne $script:chkScopeCh1) { $script:chkScopeCh1.Checked = $script:emu.Audio.EnableCh1 }
    if ($null -ne $script:chkScopeCh2) { $script:chkScopeCh2.Checked = $script:emu.Audio.EnableCh2 }
    if ($null -ne $script:chkScopeCh3) { $script:chkScopeCh3.Checked = $script:emu.Audio.EnableCh3 }
    if ($null -ne $script:chkScopeCh4) { $script:chkScopeCh4.Checked = $script:emu.Audio.EnableCh4 }
}

# ==============================================================================
# HELPERS DE DEPURACIO (CPU, HEX, .SYM, TRACE I CHEATS)
# ==============================================================================

function Refresh-BreakpointList {
    if ($null -eq $script:cpuBpList -or $script:cpuBpList.IsDisposed) { return }
    $script:cpuBpList.BeginUpdate()
    $script:cpuBpList.Items.Clear()
    foreach ($a in $script:emu.GetBreakpoints()) { [void]$script:cpuBpList.Items.Add(('BP ${0:X4}' -f $a)) }
    foreach ($a in $script:emu.GetWatchpoints()) { [void]$script:cpuBpList.Items.Add(('WP ${0:X4}' -f $a)) }
    $script:cpuBpList.EndUpdate()
}

function Update-CpuDebuggerView {
    if ($null -eq $script:cpuForm -or $script:cpuForm.IsDisposed -or -not $script:cpuForm.Visible) { return }
    $s = $script:emu.GetCpuSnapshot()

    $fz = if (($s.F -band 0x80) -ne 0) { "Z" } else { "-" }
    $fn = if (($s.F -band 0x40) -ne 0) { "N" } else { "-" }
    $fh = if (($s.F -band 0x20) -ne 0) { "H" } else { "-" }
    $fc = if (($s.F -band 0x10) -ne 0) { "C" } else { "-" }
    $imeStr = if ($s.Ime) { "ON" } else { "OFF" }
    $hltStr = if ($s.Halted) { "YES" } else { "no" }

    $script:cpuRegsBox.Text = (
        "AF: `${0:X2}{1:X2}   BC: `${2:X2}{3:X2}`r`n" +
        "DE: `${4:X2}{5:X2}   HL: `${6:X2}{7:X2}`r`n" +
        "SP: `${8:X4}   PC: `${9:X4}`r`n" +
        "Flags: [{10}{11}{12}{13}]  IME:{14}  HALT:{15}`r`n" +
        "IE:`${16:X2} IF:`${17:X2}  LY:{18,3} Mode:{19}`r`n" +
        "ROM Bank:{20,3} RAM Bank:{21,2}  Sym:{23}`r`n" +
        "Cicles: {22}"
    ) -f $s.A, $s.F, $s.B, $s.C, $s.D, $s.E, $s.H, $s.L, $s.SP, $s.PC, $fz, $fn, $fh, $fc, $imeStr, $hltStr, $s.Ie, $s.IfReg, $s.Ly, $s.PpuMode, $s.RomBank, $s.RamBank, $s.TotalCycles, $script:emu.SymbolCount

    $script:cpuStackBox.Text = $script:emu.GetStackPreview(7)

    if ($script:chkCpuFollowPc.Checked) {
        $script:cpuDisasmBase = $s.PC
        $script:cpuDisasmAddrInput.Text = ('{0:X4}' -f $s.PC)
    }
    $script:cpuDisasmBox.Text = $script:emu.DisassembleRange($script:cpuDisasmBase, 36)

    $script:btnCpuRunPause.Text = if ($script:runner.Paused) { "Run (F5)" } else { "Pausa (F5)" }
    if ($null -ne $script:btnCpuTrace) {
        $script:btnCpuTrace.Text = if ($script:emu.IsTracing) { "Trace ON" } else { "Trace OFF" }
    }

    if ($script:emu.LastBreakReason) {
        $script:cpuBreakLbl.Text = $script:emu.LastBreakReason
        $script:cpuBreakLbl.ForeColor = [System.Drawing.Color]::FromArgb(255, 110, 110)
    }
    elseif ($script:runner.Paused) {
        $script:cpuBreakLbl.Text = "Estat: PAUSAT"
        $script:cpuBreakLbl.ForeColor = [System.Drawing.Color]::Khaki
    }
    else {
        $script:cpuBreakLbl.Text = "Estat: EN EXECUCIO"
        $script:cpuBreakLbl.ForeColor = [System.Drawing.Color]::FromArgb(136, 224, 128)
    }
}

function Invoke-CpuStepInto {
    if (-not $script:emu.RomLoaded) { return }
    $script:runner.Paused = $true
    $script:emu.StepInstruction()
    $script:runner.ForceRepaint()
    Update-CpuDebuggerView
    Update-HexViewer
}

function Invoke-CpuStepOver {
    if (-not $script:emu.RomLoaded) { return }
    $script:runner.Paused = $true
    if ($script:emu.PrepareStepOver()) {
        $script:lastHandledBreakReason = ""
        $script:runner.Paused = $false
    }
    else {
        $script:runner.ForceRepaint()
    }
    Update-CpuDebuggerView
    Update-HexViewer
}

function Invoke-CpuStepScanline {
    if (-not $script:emu.RomLoaded) { return }
    $script:runner.Paused = $true
    $script:emu.StepScanline()
    $script:runner.ForceRepaint()
    Update-CpuDebuggerView
    Update-HexViewer
}

function Invoke-CpuStepFrame {
    if (-not $script:emu.RomLoaded) { return }
    $script:runner.Paused = $true
    $script:emu.StepSingleFrame()
    $script:runner.ForceRepaint()
    Update-CpuDebuggerView
    Update-HexViewer
}

function Update-HexViewer {
    if ($null -eq $script:hexForm -or $script:hexForm.IsDisposed -or -not $script:hexForm.Visible) { return }
    $script:hexDumpBox.Text = $script:emu.GetHexDump($script:hexBaseAddr, 16)
}

function Set-HexBaseAddress([uint16]$addr) {
    $script:hexBaseAddr = [uint16]($addr -band 0xFFF0)
    if ($null -ne $script:hexAddrInput -and -not $script:hexAddrInput.IsDisposed) {
        $script:hexAddrInput.Text = ('{0:X4}' -f $script:hexBaseAddr)
    }
    Update-HexViewer
}

function Load-SymFileDialog {
    $ofd = New-Object System.Windows.Forms.OpenFileDialog
    $ofd.Filter = "Fitxers de simbols (*.sym)|*.sym|Tots els fitxers (*.*)|*.*"
    if ($ofd.ShowDialog() -eq "OK") {
        try {
            $cnt = $script:emu.LoadSymText([System.IO.File]::ReadAllText($ofd.FileName, [System.Text.Encoding]::UTF8))
            Show-StatusToast "Simbols carregats: $cnt" 3
            Update-CpuDebuggerView
            Refresh-CheatUi
        }
        catch {
            Show-StatusToast "Error carregant .sym: $($_.Exception.Message)" 3
        }
    }
}

function Toggle-CpuTraceLogger {
    if ($script:emu.IsTracing) {
        $lines = $script:emu.TraceLinesWritten
        $script:emu.StopTrace()
        if ($null -ne $script:miDevTrace)  { $script:miDevTrace.Checked = $false }
        if ($null -ne $script:btnCpuTrace) { $script:btnCpuTrace.Text = "Trace OFF" }
        Show-StatusToast "Trace aturat ($lines instruccions desades)" 3
        return
    }

    $sfd = New-Object System.Windows.Forms.SaveFileDialog
    $sfd.Filter = "CPU Trace Log (*.trace;*.log)|*.trace;*.log"
    $sfd.FileName = if ($script:currentRomPath) { [System.IO.Path]::GetFileNameWithoutExtension($script:currentRomPath) + ".trace" } else { "cpu.trace" }
    if ($sfd.ShowDialog() -eq "OK") {
        try {
            $script:emu.StartTrace($sfd.FileName)
            if ($null -ne $script:miDevTrace)  { $script:miDevTrace.Checked = $true }
            if ($null -ne $script:btnCpuTrace) { $script:btnCpuTrace.Text = "Trace ON" }
            Show-StatusToast "Trace Logger actiu -> $([System.IO.Path]::GetFileName($sfd.FileName))" 3
        }
        catch {
            Show-StatusToast "Error iniciant Trace: $($_.Exception.Message)" 3
        }
    }
}

function Refresh-CheatUi {
    if ($null -eq $script:cheatForm -or $script:cheatForm.IsDisposed) { return }
    $cnt = $script:emu.GetRamSearchCount()
    $script:cheatCountLbl.Text = "Resultats: $cnt (max 150)"

    $script:cheatResList.BeginUpdate()
    $script:cheatResList.Items.Clear()
    foreach ($line in $script:emu.GetRamSearchResults(150)) { [void]$script:cheatResList.Items.Add($line) }
    $script:cheatResList.EndUpdate()

    $script:cheatActiveList.BeginUpdate()
    $script:cheatActiveList.Items.Clear()
    foreach ($line in $script:emu.GetCheatsDisplay()) { [void]$script:cheatActiveList.Items.Add($line) }
    $script:cheatActiveList.EndUpdate()
}

# ==============================================================================
# FINESTRES DEV (FASE 1 + FASE 2 + FASE 3) - Tots els callbacks usen $s i $script:*
# ==============================================================================

function Show-VramViewer {
    if ($null -eq $script:vramForm -or $script:vramForm.IsDisposed) {
        $bgDark = [System.Drawing.Color]::FromArgb(24, 26, 32)
        $monoFont = New-Object System.Drawing.Font("Consolas", 9)

        $vf = New-Object System.Windows.Forms.Form
        $vf.Text = "Dev - Visor VRAM i Tilemaps"
        $vf.ClientSize = New-Object System.Drawing.Size(808, 636)
        $vf.FormBorderStyle = "FixedDialog"; $vf.MaximizeBox = $false; $vf.StartPosition = "Manual"
        $vf.Location = New-Object System.Drawing.Point(([Math]::Max(20, $script:form.Right + 10)), ([Math]::Max(20, $script:form.Top)))
        $vf.BackColor = $bgDark; $vf.ForeColor = [System.Drawing.Color]::Gainsboro

        $topPanel = New-Object System.Windows.Forms.Panel; $topPanel.Location = New-Object System.Drawing.Point(10, 8); $topPanel.Size = New-Object System.Drawing.Size(788, 64); $topPanel.BackColor = [System.Drawing.Color]::FromArgb(32, 35, 43)

        $lblLayers = New-Object System.Windows.Forms.Label; $lblLayers.Text = "Capes PPU:"; $lblLayers.Location = New-Object System.Drawing.Point(8, 10); $lblLayers.AutoSize = $true
        $chkBg  = New-Object System.Windows.Forms.CheckBox; $chkBg.Text  = "Background";    $chkBg.Location  = New-Object System.Drawing.Point(86, 8);  $chkBg.AutoSize  = $true; $chkBg.Checked  = $script:emu.LayerBg
        $chkWin = New-Object System.Windows.Forms.CheckBox; $chkWin.Text = "Window";        $chkWin.Location = New-Object System.Drawing.Point(180, 8); $chkWin.AutoSize = $true; $chkWin.Checked = $script:emu.LayerWin
        $chkObj = New-Object System.Windows.Forms.CheckBox; $chkObj.Text = "Sprites (OBJ)"; $chkObj.Location = New-Object System.Drawing.Point(254, 8); $chkObj.AutoSize = $true; $chkObj.Checked = $script:emu.LayerObj
        $chkBgp = New-Object System.Windows.Forms.CheckBox; $chkBgp.Text = "Paleta BGP a Tiles"; $chkBgp.Location = New-Object System.Drawing.Point(368, 8); $chkBgp.AutoSize = $true; $chkBgp.Checked = $false
        $chkVp  = New-Object System.Windows.Forms.CheckBox; $chkVp.Text  = "Viewport SCX/SCY";   $chkVp.Location  = New-Object System.Drawing.Point(515, 8); $chkVp.AutoSize  = $true; $chkVp.Checked  = $true
        $chkGrid = New-Object System.Windows.Forms.CheckBox; $chkGrid.Text = "Graella";          $chkGrid.Location = New-Object System.Drawing.Point(665, 8); $chkGrid.AutoSize = $true; $chkGrid.Checked = $true

        $chkBg.Add_Click({ param($s, $e) $script:emu.LayerBg = $s.Checked; Sync-PpuLayerChecks })
        $chkWin.Add_Click({ param($s, $e) $script:emu.LayerWin = $s.Checked; Sync-PpuLayerChecks })
        $chkObj.Add_Click({ param($s, $e) $script:emu.LayerObj = $s.Checked; Sync-PpuLayerChecks })

        $lblMap = New-Object System.Windows.Forms.Label; $lblMap.Text = "Tilemap:"; $lblMap.Location = New-Object System.Drawing.Point(8, 37); $lblMap.AutoSize = $true
        $cmbMap = New-Object System.Windows.Forms.ComboBox; $cmbMap.DropDownStyle = "DropDownList"; $cmbMap.Location = New-Object System.Drawing.Point(68, 34); $cmbMap.Size = New-Object System.Drawing.Size(130, 24)
        $cmbMap.Items.AddRange(@("Auto (BG LCDC)", "Mapa 0x9800", "Mapa 0x9C00")); $cmbMap.SelectedIndex = 0

        $lblAddr = New-Object System.Windows.Forms.Label; $lblAddr.Text = "Dades Tiles:"; $lblAddr.Location = New-Object System.Drawing.Point(210, 37); $lblAddr.AutoSize = $true
        $cmbAddr = New-Object System.Windows.Forms.ComboBox; $cmbAddr.DropDownStyle = "DropDownList"; $cmbAddr.Location = New-Object System.Drawing.Point(295, 34); $cmbAddr.Size = New-Object System.Drawing.Size(150, 24)
        $cmbAddr.Items.AddRange(@("Auto (LCDC bit 4)", "0x8000 (Unsigned)", "0x8800 (Signed)")); $cmbAddr.SelectedIndex = 0

        $topPanel.Controls.AddRange(@($lblLayers, $chkBg, $chkWin, $chkObj, $chkBgp, $chkVp, $chkGrid, $lblMap, $cmbMap, $lblAddr, $cmbAddr))

        $lblTilesTitle = New-Object System.Windows.Forms.Label; $lblTilesTitle.Text = "VRAM Tiles (0x8000-0x97FF · 384 tiles 2x)"; $lblTilesTitle.Location = New-Object System.Drawing.Point(10, 78); $lblTilesTitle.AutoSize = $true; $lblTilesTitle.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112)
        $lblMapTitle   = New-Object System.Windows.Forms.Label; $lblMapTitle.Text   = "Tilemap 256x256 (2x · vermell = pantalla 160x144)"; $lblMapTitle.Location = New-Object System.Drawing.Point(284, 78); $lblMapTitle.AutoSize = $true; $lblMapTitle.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112)

        $tilesC = New-Object GbDmgV8Dev.VramTilesCanvas; $tilesC.Location = New-Object System.Drawing.Point(10, 98); $tilesC.ShowGrid = $chkGrid.Checked
        $mapC   = New-Object GbDmgV8Dev.TilemapCanvas;   $mapC.Location   = New-Object System.Drawing.Point(284, 98); $mapC.ShowViewport = $chkVp.Checked; $mapC.ShowGrid = $chkGrid.Checked

        $regLbl = New-Object System.Windows.Forms.Label
        $regLbl.Location = New-Object System.Drawing.Point(10, 490); $regLbl.Size = New-Object System.Drawing.Size(262, 116)
        $regLbl.Font = $monoFont; $regLbl.ForeColor = [System.Drawing.Color]::FromArgb(200, 215, 225)
        $regLbl.BackColor = [System.Drawing.Color]::FromArgb(30, 33, 40); $regLbl.Padding = New-Object System.Windows.Forms.Padding(6); $regLbl.Text = "Registres PPU..."

        $hoverLbl = New-Object System.Windows.Forms.Label
        $hoverLbl.Location = New-Object System.Drawing.Point(10, 612); $hoverLbl.Size = New-Object System.Drawing.Size(788, 20)
        $hoverLbl.Font = $monoFont; $hoverLbl.ForeColor = [System.Drawing.Color]::Cyan; $hoverLbl.Text = "Passa el ratoli sobre un tile o el tilemap per inspeccionar adreces."

        $script:vramForm = $vf; $script:vramTilesCanvas = $tilesC; $script:tilemapCanvas = $mapC
        $script:vramRegLabel = $regLbl; $script:vramHoverLabel = $hoverLbl; $script:chkVramBgp = $chkBgp
        $script:cmbMapSel = $cmbMap; $script:cmbAddrSel = $cmbAddr
        $script:chkDevBg = $chkBg; $script:chkDevWin = $chkWin; $script:chkDevObj = $chkObj

        $chkVp.Add_CheckedChanged({ param($s, $e) $script:tilemapCanvas.ShowViewport = $s.Checked; $script:tilemapCanvas.Invalidate() })
        $chkGrid.Add_CheckedChanged({
            param($s, $e)
            $script:vramTilesCanvas.ShowGrid = $s.Checked; $script:vramTilesCanvas.Invalidate()
            $script:tilemapCanvas.ShowGrid = $s.Checked; $script:tilemapCanvas.Invalidate()
        })

        $tilesC.Add_MouseMove({
            param($s, $e)
            $tx = [int]([Math]::Floor($e.X / 16)); $ty = [int]([Math]::Floor($e.Y / 16))
            if ($tx -ge 0 -and $tx -lt 16 -and $ty -ge 0 -and $ty -lt 24) {
                $s.HoverTileX = $tx; $s.HoverTileY = $ty
                $idx = $ty * 16 + $tx; $addr = 0x8000 + ($idx * 16)
                $blk = [int]([Math]::Floor($idx / 128)); $idInBlk = $idx % 128
                $script:vramHoverLabel.Text = ('VRAM Tile #{0:D3} (Bloc {1} ID=${2:X2})  Adreca=${3:X4}..${4:X4}' -f $idx, $blk, $idInBlk, $addr, ($addr + 15))
                $s.Invalidate()
            }
        })
        $tilesC.Add_MouseLeave({ param($s, $e) $s.HoverTileX = -1; $s.HoverTileY = -1; $s.Invalidate() })

        $mapC.Add_MouseMove({
            param($s, $e)
            $tx = [int]([Math]::Floor($e.X / 16)); $ty = [int]([Math]::Floor($e.Y / 16))
            if ($tx -ge 0 -and $tx -lt 32 -and $ty -ge 0 -and $ty -lt 32) {
                $s.HoverTileX = $tx; $s.HoverTileY = $ty
                $script:vramHoverLabel.Text = $script:emu.GetTilemapHoverInfo($tx, $ty, $script:cmbMapSel.SelectedIndex, $script:cmbAddrSel.SelectedIndex)
                $s.Invalidate()
            }
        })
        $mapC.Add_MouseLeave({ param($s, $e) $s.HoverTileX = -1; $s.HoverTileY = -1; $s.Invalidate() })

        $vf.Controls.AddRange(@($topPanel, $lblTilesTitle, $lblMapTitle, $tilesC, $mapC, $regLbl, $hoverLbl))
        $vf.Add_FormClosing({ param($s, $e) if (-not $script:isShuttingDown) { $e.Cancel = $true; $s.Hide() } })
    }

    Sync-PpuLayerChecks
    $script:vramForm.Show()
    $script:vramForm.BringToFront()
}

function Show-SerialConsole {
    if ($null -eq $script:serialForm -or $script:serialForm.IsDisposed) {
        $sf = New-Object System.Windows.Forms.Form
        $sf.Text = "Dev - Consola Port Serie (0xFF01 SB / 0xFF02 SC)"
        $sf.ClientSize = New-Object System.Drawing.Size(540, 380); $sf.MinimumSize = New-Object System.Drawing.Size(420, 240)
        $sf.StartPosition = "Manual"
        $sf.Location = New-Object System.Drawing.Point(([Math]::Max(20, $script:form.Left + 40)), ([Math]::Max(20, $script:form.Top + 60)))
        $sf.BackColor = [System.Drawing.Color]::FromArgb(20, 22, 27); $sf.ForeColor = [System.Drawing.Color]::Gainsboro

        $topBar = New-Object System.Windows.Forms.Panel; $topBar.Dock = "Top"; $topBar.Height = 36; $topBar.BackColor = [System.Drawing.Color]::FromArgb(32, 35, 43)
        $chkHex  = New-Object System.Windows.Forms.CheckBox; $chkHex.Text  = "Mode HEX";    $chkHex.Location  = New-Object System.Drawing.Point(10, 8);  $chkHex.AutoSize  = $true
        $chkAuto = New-Object System.Windows.Forms.CheckBox; $chkAuto.Text = "Auto-scroll"; $chkAuto.Location = New-Object System.Drawing.Point(105, 8); $chkAuto.AutoSize = $true; $chkAuto.Checked = $true
        $btnCopy  = New-Object System.Windows.Forms.Button; $btnCopy.Text  = "Copiar";  $btnCopy.Location  = New-Object System.Drawing.Point(210, 5); $btnCopy.Size  = New-Object System.Drawing.Size(70, 25); $btnCopy.FlatStyle  = "Flat"
        $btnClear = New-Object System.Windows.Forms.Button; $btnClear.Text = "Netejar"; $btnClear.Location = New-Object System.Drawing.Point(288, 5); $btnClear.Size = New-Object System.Drawing.Size(72, 25); $btnClear.FlatStyle = "Flat"
        $lblInfo  = New-Object System.Windows.Forms.Label;  $lblInfo.Text  = "0 bytes"; $lblInfo.Location  = New-Object System.Drawing.Point(372, 10); $lblInfo.AutoSize = $true; $lblInfo.ForeColor = [System.Drawing.Color]::FromArgb(150, 165, 180)
        $topBar.Controls.AddRange(@($chkHex, $chkAuto, $btnCopy, $btnClear, $lblInfo))

        $tb = New-Object System.Windows.Forms.TextBox
        $tb.Dock = "Fill"; $tb.Multiline = $true; $tb.ReadOnly = $true; $tb.ScrollBars = "Both"; $tb.WordWrap = $false
        $tb.Font = New-Object System.Drawing.Font("Consolas", 10)
        $tb.BackColor = [System.Drawing.Color]::FromArgb(14, 16, 20); $tb.ForeColor = [System.Drawing.Color]::FromArgb(136, 224, 128); $tb.BorderStyle = "None"

        $script:serialForm = $sf; $script:serialBox = $tb; $script:serialInfoLabel = $lblInfo
        $script:chkSerialHex = $chkHex; $script:chkSerialAutoScroll = $chkAuto

        $btnCopy.Add_Click({ if ($script:serialBox.Text.Length -gt 0) { [System.Windows.Forms.Clipboard]::SetText($script:serialBox.Text) } })
        $btnClear.Add_Click({ $script:emu.ClearSerialLog(); $script:lastSerialBytes = -1; $script:serialBox.Text = "" })
        $chkHex.Add_CheckedChanged({ $script:lastSerialBytes = -1 })

        $sf.Controls.Add($tb); $sf.Controls.Add($topBar)
        $sf.Add_FormClosing({ param($s, $e) if (-not $script:isShuttingDown) { $e.Cancel = $true; $s.Hide() } })
    }

    $script:lastSerialBytes = -1
    $script:serialForm.Show()
    $script:serialForm.BringToFront()
}

function Show-ApuScope {
    if ($null -eq $script:scopeForm -or $script:scopeForm.IsDisposed) {
        $af = New-Object System.Windows.Forms.Form
        $af.Text = "Dev - Oscil·loscopi APU (4 Canals + Wave RAM)"
        $af.ClientSize = New-Object System.Drawing.Size(700, 480); $af.MinimumSize = New-Object System.Drawing.Size(540, 380)
        $af.StartPosition = "Manual"
        $af.Location = New-Object System.Drawing.Point(([Math]::Max(20, $script:form.Left + 80)), ([Math]::Max(20, $script:form.Top + 100)))
        $af.BackColor = [System.Drawing.Color]::FromArgb(18, 20, 24); $af.ForeColor = [System.Drawing.Color]::Gainsboro

        $topBar = New-Object System.Windows.Forms.Panel; $topBar.Dock = "Top"; $topBar.Height = 34; $topBar.BackColor = [System.Drawing.Color]::FromArgb(30, 33, 41)
        $c1 = New-Object System.Windows.Forms.CheckBox; $c1.Text = "CH1 Pulse+Sw"; $c1.Location = New-Object System.Drawing.Point(10, 7);  $c1.AutoSize = $true; $c1.Checked = $script:emu.Audio.EnableCh1
        $c2 = New-Object System.Windows.Forms.CheckBox; $c2.Text = "CH2 Pulse";    $c2.Location = New-Object System.Drawing.Point(130, 7); $c2.AutoSize = $true; $c2.Checked = $script:emu.Audio.EnableCh2
        $c3 = New-Object System.Windows.Forms.CheckBox; $c3.Text = "CH3 Wave";     $c3.Location = New-Object System.Drawing.Point(225, 7); $c3.AutoSize = $true; $c3.Checked = $script:emu.Audio.EnableCh3
        $c4 = New-Object System.Windows.Forms.CheckBox; $c4.Text = "CH4 Noise";    $c4.Location = New-Object System.Drawing.Point(315, 7); $c4.AutoSize = $true; $c4.Checked = $script:emu.Audio.EnableCh4
        $cTr = New-Object System.Windows.Forms.CheckBox; $cTr.Text = "Trigger estable"; $cTr.Location = New-Object System.Drawing.Point(420, 7); $cTr.AutoSize = $true; $cTr.Checked = $true

        $sc = New-Object GbDmgV8Dev.ApuScopeCanvas
        $script:scopeForm = $af; $script:scopeCanvas = $sc
        $script:chkScopeCh1 = $c1; $script:chkScopeCh2 = $c2; $script:chkScopeCh3 = $c3; $script:chkScopeCh4 = $c4

        $c1.Add_Click({ param($s, $e) $script:emu.Audio.EnableCh1 = $s.Checked; Sync-ApuChannelChecks })
        $c2.Add_Click({ param($s, $e) $script:emu.Audio.EnableCh2 = $s.Checked; Sync-ApuChannelChecks })
        $c3.Add_Click({ param($s, $e) $script:emu.Audio.EnableCh3 = $s.Checked; Sync-ApuChannelChecks })
        $c4.Add_Click({ param($s, $e) $script:emu.Audio.EnableCh4 = $s.Checked; Sync-ApuChannelChecks })
        $cTr.Add_CheckedChanged({ param($s, $e) $script:scopeCanvas.StabilizeTrigger = $s.Checked })

        $topBar.Controls.AddRange(@($c1, $c2, $c3, $c4, $cTr))
        $af.Controls.Add($sc); $af.Controls.Add($topBar)
        $af.Add_FormClosing({ param($s, $e) if (-not $script:isShuttingDown) { $e.Cancel = $true; $s.Hide(); $script:emu.Audio.ScopeCaptureEnabled = $false } })
    }

    Sync-ApuChannelChecks
    $script:emu.Audio.ScopeCaptureEnabled = $true
    $script:scopeForm.Show()
    $script:scopeForm.BringToFront()
}

function Show-CpuDebugger {
    if ($null -eq $script:cpuForm -or $script:cpuForm.IsDisposed) {
        $bgDark = [System.Drawing.Color]::FromArgb(20, 22, 27)
        $panelDark = [System.Drawing.Color]::FromArgb(30, 33, 41)
        $boxBg = [System.Drawing.Color]::FromArgb(14, 16, 20)
        $monoFont = New-Object System.Drawing.Font("Consolas", 9.5)

        $cf = New-Object System.Windows.Forms.Form
        $cf.Text = "Dev - Depurador CPU Sharp SM83"
        $cf.ClientSize = New-Object System.Drawing.Size(780, 680)
        $cf.MinimumSize = New-Object System.Drawing.Size(796, 718)
        $cf.KeyPreview = $true; $cf.StartPosition = "Manual"
        $cf.Location = New-Object System.Drawing.Point(([Math]::Max(20, $script:form.Right + 10)), ([Math]::Max(20, $script:form.Top)))
        $cf.BackColor = $bgDark; $cf.ForeColor = [System.Drawing.Color]::Gainsboro

        # Barra superior d'execucio + Trace Logger
        $topBar = New-Object System.Windows.Forms.Panel; $topBar.Location = New-Object System.Drawing.Point(10, 8); $topBar.Size = New-Object System.Drawing.Size(760, 38); $topBar.BackColor = $panelDark; $topBar.Anchor = "Top, Left, Right"
        $btnRun   = New-Object System.Windows.Forms.Button; $btnRun.Text   = "Pausa (F5)"; $btnRun.Location   = New-Object System.Drawing.Point(8, 6);   $btnRun.Size   = New-Object System.Drawing.Size(92, 26); $btnRun.FlatStyle   = "Flat"
        $btnInto  = New-Object System.Windows.Forms.Button; $btnInto.Text  = "Step (F11)"; $btnInto.Location  = New-Object System.Drawing.Point(106, 6); $btnInto.Size  = New-Object System.Drawing.Size(86, 26); $btnInto.FlatStyle  = "Flat"
        $btnOver  = New-Object System.Windows.Forms.Button; $btnOver.Text  = "Over (F8)";  $btnOver.Location  = New-Object System.Drawing.Point(198, 6); $btnOver.Size  = New-Object System.Drawing.Size(82, 26); $btnOver.FlatStyle  = "Flat"
        $btnLine  = New-Object System.Windows.Forms.Button; $btnLine.Text  = "Scanline";   $btnLine.Location  = New-Object System.Drawing.Point(286, 6); $btnLine.Size  = New-Object System.Drawing.Size(76, 26); $btnLine.FlatStyle  = "Flat"
        $btnFrm   = New-Object System.Windows.Forms.Button; $btnFrm.Text   = "Frame (F7)"; $btnFrm.Location   = New-Object System.Drawing.Point(368, 6); $btnFrm.Size   = New-Object System.Drawing.Size(88, 26); $btnFrm.FlatStyle   = "Flat"
        $btnTrace = New-Object System.Windows.Forms.Button; $btnTrace.Text = if ($script:emu.IsTracing) { "Trace ON" } else { "Trace OFF" }; $btnTrace.Location = New-Object System.Drawing.Point(462, 6); $btnTrace.Size = New-Object System.Drawing.Size(88, 26); $btnTrace.FlatStyle = "Flat"
        $lblBrk   = New-Object System.Windows.Forms.Label;  $lblBrk.Text   = "Estat: ..."; $lblBrk.Location   = New-Object System.Drawing.Point(558, 11); $lblBrk.Size  = New-Object System.Drawing.Size(196, 18); $lblBrk.Font = New-Object System.Drawing.Font("Consolas", 8.5, [System.Drawing.FontStyle]::Bold); $lblBrk.Anchor = "Top, Left, Right"
        $topBar.Controls.AddRange(@($btnRun, $btnInto, $btnOver, $btnLine, $btnFrm, $btnTrace, $lblBrk))

        # Panell esquerre: Desassemblador (36 linies, allargat i redimensionable)
        $lblDis = New-Object System.Windows.Forms.Label; $lblDis.Text = "Desassemblador (>: PC  *: Breakpoint  ; .sym)"; $lblDis.Location = New-Object System.Drawing.Point(10, 54); $lblDis.AutoSize = $true; $lblDis.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112)
        $chkFollow = New-Object System.Windows.Forms.CheckBox; $chkFollow.Text = "Seguir PC"; $chkFollow.Location = New-Object System.Drawing.Point(335, 52); $chkFollow.AutoSize = $true; $chkFollow.Checked = $true; $chkFollow.Anchor = "Top, Right"

        $txtDisAddr = New-Object System.Windows.Forms.TextBox; $txtDisAddr.Location = New-Object System.Drawing.Point(10, 76); $txtDisAddr.Size = New-Object System.Drawing.Size(110, 24); $txtDisAddr.Font = $monoFont; $txtDisAddr.Text = "0100"; $txtDisAddr.BackColor = $boxBg; $txtDisAddr.ForeColor = [System.Drawing.Color]::White
        $btnGoDis = New-Object System.Windows.Forms.Button; $btnGoDis.Text = "Anar"; $btnGoDis.Location = New-Object System.Drawing.Point(126, 75); $btnGoDis.Size = New-Object System.Drawing.Size(56, 26); $btnGoDis.FlatStyle = "Flat"
        $btnGoPc  = New-Object System.Windows.Forms.Button; $btnGoPc.Text  = "PC";   $btnGoPc.Location  = New-Object System.Drawing.Point(188, 75); $btnGoPc.Size = New-Object System.Drawing.Size(44, 26); $btnGoPc.FlatStyle  = "Flat"
        $btnSym   = New-Object System.Windows.Forms.Button; $btnSym.Text   = ".sym"; $btnSym.Location   = New-Object System.Drawing.Point(238, 75); $btnSym.Size  = New-Object System.Drawing.Size(54, 26); $btnSym.FlatStyle   = "Flat"

        $disBox = New-Object System.Windows.Forms.TextBox
        $disBox.Location = New-Object System.Drawing.Point(10, 108); $disBox.Size = New-Object System.Drawing.Size(420, 560); $disBox.Anchor = "Top, Bottom, Left, Right"
        $disBox.Multiline = $true; $disBox.ReadOnly = $true; $disBox.WordWrap = $false; $disBox.ScrollBars = "Vertical"
        $disBox.Font = $monoFont; $disBox.BackColor = $boxBg; $disBox.ForeColor = [System.Drawing.Color]::FromArgb(215, 225, 235)

        # Panell dret: Registres + Pila + Breakpoints/Watchpoints
        $lblRegs = New-Object System.Windows.Forms.Label; $lblRegs.Text = "Registres i Flags"; $lblRegs.Location = New-Object System.Drawing.Point(442, 54); $lblRegs.AutoSize = $true; $lblRegs.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112); $lblRegs.Anchor = "Top, Right"
        $regsBox = New-Object System.Windows.Forms.TextBox
        $regsBox.Location = New-Object System.Drawing.Point(442, 76); $regsBox.Size = New-Object System.Drawing.Size(328, 184); $regsBox.Anchor = "Top, Right"
        $regsBox.Multiline = $true; $regsBox.ReadOnly = $true; $regsBox.WordWrap = $false
        $regsBox.Font = $monoFont; $regsBox.BackColor = $boxBg; $regsBox.ForeColor = [System.Drawing.Color]::FromArgb(136, 224, 128)

        $lblStack = New-Object System.Windows.Forms.Label; $lblStack.Text = "Pila (SP)"; $lblStack.Location = New-Object System.Drawing.Point(442, 268); $lblStack.AutoSize = $true; $lblStack.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112); $lblStack.Anchor = "Top, Right"
        $stackBox = New-Object System.Windows.Forms.TextBox
        $stackBox.Location = New-Object System.Drawing.Point(442, 290); $stackBox.Size = New-Object System.Drawing.Size(328, 152); $stackBox.Anchor = "Top, Right"
        $stackBox.Multiline = $true; $stackBox.ReadOnly = $true; $stackBox.WordWrap = $false
        $stackBox.Font = $monoFont; $stackBox.BackColor = $boxBg; $stackBox.ForeColor = [System.Drawing.Color]::FromArgb(180, 210, 240)

        $lblBp = New-Object System.Windows.Forms.Label; $lblBp.Text = "Breakpoints (PC) i Watchpoints (Write)"; $lblBp.Location = New-Object System.Drawing.Point(442, 450); $lblBp.AutoSize = $true; $lblBp.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112); $lblBp.Anchor = "Top, Right"
        $txtBpAddr = New-Object System.Windows.Forms.TextBox; $txtBpAddr.Location = New-Object System.Drawing.Point(442, 472); $txtBpAddr.Size = New-Object System.Drawing.Size(68, 24); $txtBpAddr.Font = $monoFont; $txtBpAddr.Text = "0100"; $txtBpAddr.BackColor = $boxBg; $txtBpAddr.ForeColor = [System.Drawing.Color]::White; $txtBpAddr.Anchor = "Top, Right"
        $btnAddBp  = New-Object System.Windows.Forms.Button;  $btnAddBp.Text  = "+BP";     $btnAddBp.Location  = New-Object System.Drawing.Point(516, 471); $btnAddBp.Size  = New-Object System.Drawing.Size(48, 26); $btnAddBp.FlatStyle  = "Flat"; $btnAddBp.Anchor  = "Top, Right"
        $btnAddWp  = New-Object System.Windows.Forms.Button;  $btnAddWp.Text  = "+WP";     $btnAddWp.Location  = New-Object System.Drawing.Point(568, 471); $btnAddWp.Size  = New-Object System.Drawing.Size(48, 26); $btnAddWp.FlatStyle  = "Flat"; $btnAddWp.Anchor  = "Top, Right"
        $btnDelBp  = New-Object System.Windows.Forms.Button;  $btnDelBp.Text  = "Treure";  $btnDelBp.Location  = New-Object System.Drawing.Point(622, 471); $btnDelBp.Size  = New-Object System.Drawing.Size(68, 26); $btnDelBp.FlatStyle  = "Flat"; $btnDelBp.Anchor  = "Top, Right"
        $btnClrBp  = New-Object System.Windows.Forms.Button;  $btnClrBp.Text  = "Netejar"; $btnClrBp.Location  = New-Object System.Drawing.Point(694, 471); $btnClrBp.Size  = New-Object System.Drawing.Size(76, 26); $btnClrBp.FlatStyle  = "Flat"; $btnClrBp.Anchor  = "Top, Right"

        $bpList = New-Object System.Windows.Forms.ListBox
        $bpList.Location = New-Object System.Drawing.Point(442, 502); $bpList.Size = New-Object System.Drawing.Size(328, 166); $bpList.Anchor = "Top, Bottom, Right"
        $bpList.Font = $monoFont; $bpList.BackColor = $boxBg; $bpList.ForeColor = [System.Drawing.Color]::Khaki

        $script:cpuForm = $cf; $script:cpuDisasmBox = $disBox; $script:cpuRegsBox = $regsBox; $script:cpuStackBox = $stackBox
        $script:cpuBpList = $bpList; $script:cpuAddrInput = $txtBpAddr; $script:cpuDisasmAddrInput = $txtDisAddr
        $script:chkCpuFollowPc = $chkFollow; $script:cpuBreakLbl = $lblBrk; $script:btnCpuRunPause = $btnRun; $script:btnCpuTrace = $btnTrace

        $btnRun.Add_Click({ Toggle-PauseExecution })
        $btnInto.Add_Click({ Invoke-CpuStepInto })
        $btnOver.Add_Click({ Invoke-CpuStepOver })
        $btnLine.Add_Click({ Invoke-CpuStepScanline })
        $btnFrm.Add_Click({ Invoke-CpuStepFrame })
        $btnTrace.Add_Click({ Toggle-CpuTraceLogger })
        $btnSym.Add_Click({ Load-SymFileDialog })

        $btnGoDis.Add_Click({
            [uint16]$a = 0
            if (Parse-HexUInt16 $script:cpuDisasmAddrInput.Text ([ref]$a)) {
                $script:chkCpuFollowPc.Checked = $false
                $script:cpuDisasmBase = $a
                Update-CpuDebuggerView
            }
        })
        $btnGoPc.Add_Click({ $script:chkCpuFollowPc.Checked = $true; Update-CpuDebuggerView })

        $btnAddBp.Add_Click({
            [uint16]$a = 0
            if (Parse-HexUInt16 $script:cpuAddrInput.Text ([ref]$a)) { $script:emu.AddBreakpoint($a); Refresh-BreakpointList; Update-CpuDebuggerView }
        })
        $btnAddWp.Add_Click({
            [uint16]$a = 0
            if (Parse-HexUInt16 $script:cpuAddrInput.Text ([ref]$a)) { $script:emu.AddWatchpoint($a); Refresh-BreakpointList }
        })
        $btnDelBp.Add_Click({
            $sel = $script:cpuBpList.SelectedItem
            if ($null -ne $sel) {
                $str = [string]$sel; [uint16]$a = 0
                if (Parse-HexUInt16 ($str.Substring(3)) ([ref]$a)) {
                    if ($str.StartsWith("BP")) { $script:emu.RemoveBreakpoint($a) }
                    elseif ($str.StartsWith("WP")) { $script:emu.RemoveWatchpoint($a) }
                    Refresh-BreakpointList; Update-CpuDebuggerView
                }
            }
        })
        $btnClrBp.Add_Click({ $script:emu.ClearBreakpoints(); $script:emu.ClearWatchpoints(); Refresh-BreakpointList; Update-CpuDebuggerView })

        $cf.Add_KeyDown({
            param($s, $e)
            switch ($e.KeyCode) {
                ([System.Windows.Forms.Keys]::F5)  { Toggle-PauseExecution; $e.Handled = $true }
                ([System.Windows.Forms.Keys]::F7)  { Invoke-CpuStepFrame;   $e.Handled = $true }
                ([System.Windows.Forms.Keys]::F8)  { Invoke-CpuStepOver;    $e.Handled = $true }
                ([System.Windows.Forms.Keys]::F11) { Invoke-CpuStepInto;    $e.Handled = $true }
            }
        })

        $cf.Controls.AddRange(@($topBar, $lblDis, $chkFollow, $txtDisAddr, $btnGoDis, $btnGoPc, $btnSym, $disBox, $lblRegs, $regsBox, $lblStack, $stackBox, $lblBp, $txtBpAddr, $btnAddBp, $btnAddWp, $btnDelBp, $btnClrBp, $bpList))
        $cf.Add_FormClosing({ param($s, $e) if (-not $script:isShuttingDown) { $e.Cancel = $true; $s.Hide() } })
    }

    Refresh-BreakpointList
    $script:cpuForm.Show()
    $script:cpuForm.BringToFront()
    Update-CpuDebuggerView
}

function Show-HexEditor {
    if ($null -eq $script:hexForm -or $script:hexForm.IsDisposed) {
        $bgDark = [System.Drawing.Color]::FromArgb(20, 22, 27)
        $panelDark = [System.Drawing.Color]::FromArgb(30, 33, 41)
        $boxBg = [System.Drawing.Color]::FromArgb(14, 16, 20)
        $monoFont = New-Object System.Drawing.Font("Consolas", 9.5)

        $hf = New-Object System.Windows.Forms.Form
        $hf.Text = "Dev - Visor i Editor Hexadecimal de Memoria (64 KB)"
        $hf.ClientSize = New-Object System.Drawing.Size(700, 410); $hf.FormBorderStyle = "FixedDialog"; $hf.MaximizeBox = $false; $hf.StartPosition = "Manual"
        $hf.Location = New-Object System.Drawing.Point(([Math]::Max(20, $script:form.Left + 60)), ([Math]::Max(20, $script:form.Top + 120)))
        $hf.BackColor = $bgDark; $hf.ForeColor = [System.Drawing.Color]::Gainsboro

        $bar1 = New-Object System.Windows.Forms.Panel; $bar1.Location = New-Object System.Drawing.Point(10, 8); $bar1.Size = New-Object System.Drawing.Size(680, 34); $bar1.BackColor = $panelDark
        $regions = @(
            @{ Name = "ROM0"; Addr = [uint16]0x0000 }, @{ Name = "ROMN"; Addr = [uint16]0x4000 },
            @{ Name = "VRAM"; Addr = [uint16]0x8000 }, @{ Name = "ERAM"; Addr = [uint16]0xA000 },
            @{ Name = "WRAM"; Addr = [uint16]0xC000 }, @{ Name = "OAM";  Addr = [uint16]0xFE00 },
            @{ Name = "I/O";  Addr = [uint16]0xFF00 }, @{ Name = "HRAM"; Addr = [uint16]0xFF80 }
        )
        $x = 8
        foreach ($r in $regions) {
            $b = New-Object System.Windows.Forms.Button
            $b.Text = $r.Name; $b.Tag = $r.Addr; $b.Location = New-Object System.Drawing.Point($x, 5); $b.Size = New-Object System.Drawing.Size(78, 24); $b.FlatStyle = "Flat"
            $b.Add_Click({ param($s, $e) Set-HexBaseAddress ([uint16]$s.Tag) })
            $bar1.Controls.Add($b); $x += 83
        }

        $bar2 = New-Object System.Windows.Forms.Panel; $bar2.Location = New-Object System.Drawing.Point(10, 46); $bar2.Size = New-Object System.Drawing.Size(680, 34); $bar2.BackColor = $panelDark
        $lblAddr = New-Object System.Windows.Forms.Label; $lblAddr.Text = "Adreca/Sym:"; $lblAddr.Location = New-Object System.Drawing.Point(8, 9); $lblAddr.AutoSize = $true
        $txtAddr = New-Object System.Windows.Forms.TextBox; $txtAddr.Location = New-Object System.Drawing.Point(92, 6); $txtAddr.Size = New-Object System.Drawing.Size(96, 22); $txtAddr.Font = $monoFont; $txtAddr.Text = "C000"; $txtAddr.BackColor = $boxBg; $txtAddr.ForeColor = [System.Drawing.Color]::White
        $btnGo   = New-Object System.Windows.Forms.Button; $btnGo.Text   = "Anar";   $btnGo.Location   = New-Object System.Drawing.Point(194, 5); $btnGo.Size   = New-Object System.Drawing.Size(56, 24); $btnGo.FlatStyle   = "Flat"
        $btnPrev = New-Object System.Windows.Forms.Button; $btnPrev.Text = "-256 B"; $btnPrev.Location = New-Object System.Drawing.Point(258, 5); $btnPrev.Size = New-Object System.Drawing.Size(66, 24); $btnPrev.FlatStyle = "Flat"
        $btnNext = New-Object System.Windows.Forms.Button; $btnNext.Text = "+256 B"; $btnNext.Location = New-Object System.Drawing.Point(330, 5); $btnNext.Size = New-Object System.Drawing.Size(66, 24); $btnNext.FlatStyle = "Flat"
        $chkAuto = New-Object System.Windows.Forms.CheckBox; $chkAuto.Text = "Auto-refresc (20 Hz)"; $chkAuto.Location = New-Object System.Drawing.Point(412, 8); $chkAuto.AutoSize = $true; $chkAuto.Checked = $true
        $bar2.Controls.AddRange(@($lblAddr, $txtAddr, $btnGo, $btnPrev, $btnNext, $chkAuto))

        $dumpBox = New-Object System.Windows.Forms.TextBox
        $dumpBox.Location = New-Object System.Drawing.Point(10, 86); $dumpBox.Size = New-Object System.Drawing.Size(680, 266)
        $dumpBox.Multiline = $true; $dumpBox.ReadOnly = $true; $dumpBox.WordWrap = $false
        $dumpBox.Font = $monoFont; $dumpBox.BackColor = $boxBg; $dumpBox.ForeColor = [System.Drawing.Color]::FromArgb(205, 220, 235)

        $bar3 = New-Object System.Windows.Forms.Panel; $bar3.Location = New-Object System.Drawing.Point(10, 358); $bar3.Size = New-Object System.Drawing.Size(680, 42); $bar3.BackColor = $panelDark
        $lblPA = New-Object System.Windows.Forms.Label; $lblPA.Text = "Poke ($/Sym):"; $lblPA.Location = New-Object System.Drawing.Point(8, 12); $lblPA.AutoSize = $true
        $txtPA = New-Object System.Windows.Forms.TextBox; $txtPA.Location = New-Object System.Drawing.Point(102, 9); $txtPA.Size = New-Object System.Drawing.Size(76, 22); $txtPA.Font = $monoFont; $txtPA.Text = "C000"; $txtPA.BackColor = $boxBg; $txtPA.ForeColor = [System.Drawing.Color]::White
        $lblPV = New-Object System.Windows.Forms.Label; $lblPV.Text = "Val ($):"; $lblPV.Location = New-Object System.Drawing.Point(184, 12); $lblPV.AutoSize = $true
        $txtPV = New-Object System.Windows.Forms.TextBox; $txtPV.Location = New-Object System.Drawing.Point(242, 9); $txtPV.Size = New-Object System.Drawing.Size(42, 22); $txtPV.Font = $monoFont; $txtPV.Text = "00"; $txtPV.BackColor = $boxBg; $txtPV.ForeColor = [System.Drawing.Color]::White
        $btnPoke = New-Object System.Windows.Forms.Button; $btnPoke.Text = "Escriure (Poke)"; $btnPoke.Location = New-Object System.Drawing.Point(292, 8); $btnPoke.Size = New-Object System.Drawing.Size(112, 25); $btnPoke.FlatStyle = "Flat"
        $btnWp   = New-Object System.Windows.Forms.Button; $btnWp.Text   = "+Watchpoint";     $btnWp.Location   = New-Object System.Drawing.Point(410, 8); $btnWp.Size   = New-Object System.Drawing.Size(96, 25);  $btnWp.FlatStyle   = "Flat"
        $lblSt   = New-Object System.Windows.Forms.Label;  $lblSt.Text   = "";                $lblSt.Location   = New-Object System.Drawing.Point(514, 12); $lblSt.Size  = New-Object System.Drawing.Size(160, 18); $lblSt.ForeColor = [System.Drawing.Color]::Cyan
        $bar3.Controls.AddRange(@($lblPA, $txtPA, $lblPV, $txtPV, $btnPoke, $btnWp, $lblSt))

        $script:hexForm = $hf; $script:hexDumpBox = $dumpBox; $script:hexAddrInput = $txtAddr
        $script:hexPokeAddrInput = $txtPA; $script:hexPokeValInput = $txtPV; $script:chkHexAuto = $chkAuto; $script:hexStatusLbl = $lblSt

        $btnGo.Add_Click({ [uint16]$a = 0; if (Parse-HexUInt16 $script:hexAddrInput.Text ([ref]$a)) { Set-HexBaseAddress $a } })
        $btnPrev.Add_Click({ Set-HexBaseAddress ([uint16][Math]::Max(0, ([int]$script:hexBaseAddr) - 256)) })
        $btnNext.Add_Click({ Set-HexBaseAddress ([uint16][Math]::Min(0xFF00, ([int]$script:hexBaseAddr) + 256)) })
        $btnPoke.Add_Click({
            [uint16]$a = 0; [byte]$v = 0
            if (-not (Parse-HexUInt16 $script:hexPokeAddrInput.Text ([ref]$a)) -or -not (Parse-HexByte $script:hexPokeValInput.Text ([ref]$v))) {
                $script:hexStatusLbl.Text = "Hex/Sym no valid"; return
            }
            if ($script:emu.PokeByte($a, $v)) { $script:hexStatusLbl.Text = ('OK: ${0:X4} = ${1:X2}' -f $a, $v); Update-HexViewer }
            else { $script:hexStatusLbl.Text = "Adreca nomes lectura" }
        })
        $btnWp.Add_Click({
            [uint16]$a = 0
            if (Parse-HexUInt16 $script:hexPokeAddrInput.Text ([ref]$a)) {
                $script:emu.AddWatchpoint($a); Refresh-BreakpointList; $script:hexStatusLbl.Text = ('WP afegit: ${0:X4}' -f $a)
            }
        })

        $hf.Controls.AddRange(@($bar1, $bar2, $dumpBox, $bar3))
        $hf.Add_FormClosing({ param($s, $e) if (-not $script:isShuttingDown) { $e.Cancel = $true; $s.Hide() } })
    }

    $script:hexForm.Show()
    $script:hexForm.BringToFront()
    Update-HexViewer
}

function Show-OamInspector {
    if ($null -eq $script:oamForm -or $script:oamForm.IsDisposed) {
        $bgDark = [System.Drawing.Color]::FromArgb(20, 22, 27)
        $boxBg  = [System.Drawing.Color]::FromArgb(14, 16, 20)
        $monoFont = New-Object System.Drawing.Font("Consolas", 9)

        $of = New-Object System.Windows.Forms.Form
        $of.Text = "Dev - Inspector OAM (40 Sprites · 0xFE00-0xFE9F)"
        $of.ClientSize = New-Object System.Drawing.Size(700, 400); $of.FormBorderStyle = "FixedDialog"; $of.MaximizeBox = $false; $of.StartPosition = "Manual"
        $of.Location = New-Object System.Drawing.Point(([Math]::Max(20, $script:form.Right + 10)), ([Math]::Max(20, $script:form.Top + 40)))
        $of.BackColor = $bgDark; $of.ForeColor = [System.Drawing.Color]::Gainsboro

        $lblGrid = New-Object System.Windows.Forms.Label; $lblGrid.Text = "Miniatures OAM (#00-#39 · 4x)"; $lblGrid.Location = New-Object System.Drawing.Point(10, 8); $lblGrid.AutoSize = $true; $lblGrid.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112)
        $lblTbl  = New-Object System.Windows.Forms.Label; $lblTbl.Text  = "Taula d'atributs OAM en directe"; $lblTbl.Location  = New-Object System.Drawing.Point(278, 8); $lblTbl.AutoSize  = $true; $lblTbl.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112)

        $oc = New-Object GbDmgV8Dev.OamCanvas; $oc.Location = New-Object System.Drawing.Point(10, 28)

        $tbl = New-Object System.Windows.Forms.TextBox
        $tbl.Location = New-Object System.Drawing.Point(278, 28); $tbl.Size = New-Object System.Drawing.Size(412, 320)
        $tbl.Multiline = $true; $tbl.ReadOnly = $true; $tbl.WordWrap = $false; $tbl.ScrollBars = "Vertical"
        $tbl.Font = $monoFont; $tbl.BackColor = $boxBg; $tbl.ForeColor = [System.Drawing.Color]::FromArgb(205, 220, 235)

        $btnHexOam = New-Object System.Windows.Forms.Button
        $btnHexOam.Text = "Obrir OAM a Hex"; $btnHexOam.Location = New-Object System.Drawing.Point(10, 356); $btnHexOam.Size = New-Object System.Drawing.Size(130, 26); $btnHexOam.FlatStyle = "Flat"

        $hovLbl = New-Object System.Windows.Forms.Label
        $hovLbl.Location = New-Object System.Drawing.Point(150, 360); $hovLbl.Size = New-Object System.Drawing.Size(540, 20)
        $hovLbl.Font = $monoFont; $hovLbl.ForeColor = [System.Drawing.Color]::Cyan
        $hovLbl.Text = "Passa el ratoli o fes clic sobre un sprite per inspeccionar-lo."

        $script:oamForm = $of; $script:oamCanvas = $oc; $script:oamTableBox = $tbl; $script:oamHoverLbl = $hovLbl

        $oc.Add_MouseMove({
            param($s, $e)
            $c = [int]([Math]::Floor($e.X / 32)); $r = [int]([Math]::Floor($e.Y / 64))
            if ($c -ge 0 -and $c -lt 8 -and $r -ge 0 -and $r -lt 5) {
                $idx = $r * 8 + $c; $s.HoverIndex = $idx
                $script:oamHoverLbl.Text = $script:emu.GetOamSpriteInfo($idx); $s.Invalidate()
            }
        })
        $oc.Add_MouseClick({
            param($s, $e)
            $c = [int]([Math]::Floor($e.X / 32)); $r = [int]([Math]::Floor($e.Y / 64))
            if ($c -ge 0 -and $c -lt 8 -and $r -ge 0 -and $r -lt 5) {
                $s.SelectedIndex = $r * 8 + $c
                $script:oamHoverLbl.Text = $script:emu.GetOamSpriteInfo($s.SelectedIndex); $s.Invalidate()
            }
        })
        $oc.Add_MouseLeave({ param($s, $e) $s.HoverIndex = -1; $s.Invalidate() })

        $btnHexOam.Add_Click({
            Show-HexEditor
            Set-HexBaseAddress ([uint16]0xFE00)
            $script:hexPokeAddrInput.Text = ('{0:X4}' -f (0xFE00 + $script:oamCanvas.SelectedIndex * 4))
        })

        $of.Controls.AddRange(@($lblGrid, $lblTbl, $oc, $tbl, $btnHexOam, $hovLbl))
        $of.Add_FormClosing({ param($s, $e) if (-not $script:isShuttingDown) { $e.Cancel = $true; $s.Hide() } })
    }

    $script:oamForm.Show()
    $script:oamForm.BringToFront()
}

function Show-CheatSearcher {
    if ($null -eq $script:cheatForm -or $script:cheatForm.IsDisposed) {
        $bgDark = [System.Drawing.Color]::FromArgb(20, 22, 27)
        $panelDark = [System.Drawing.Color]::FromArgb(30, 33, 41)
        $boxBg = [System.Drawing.Color]::FromArgb(14, 16, 20)
        $monoFont = New-Object System.Drawing.Font("Consolas", 9)

        $chf = New-Object System.Windows.Forms.Form
        $chf.Text = "Dev - Cercador de RAM i Cheats (Congelar Valors)"
        $chf.ClientSize = New-Object System.Drawing.Size(760, 490); $chf.FormBorderStyle = "FixedDialog"; $chf.MaximizeBox = $false; $chf.StartPosition = "Manual"
        $chf.Location = New-Object System.Drawing.Point(([Math]::Max(20, $script:form.Left + 40)), ([Math]::Max(20, $script:form.Top + 80)))
        $chf.BackColor = $bgDark; $chf.ForeColor = [System.Drawing.Color]::Gainsboro

        $topP = New-Object System.Windows.Forms.Panel; $topP.Location = New-Object System.Drawing.Point(10, 8); $topP.Size = New-Object System.Drawing.Size(740, 72); $topP.BackColor = $panelDark
        $lblV = New-Object System.Windows.Forms.Label; $lblV.Text = "Valor:"; $lblV.Location = New-Object System.Drawing.Point(8, 11); $lblV.AutoSize = $true
        $txtV = New-Object System.Windows.Forms.TextBox; $txtV.Location = New-Object System.Drawing.Point(54, 8); $txtV.Size = New-Object System.Drawing.Size(60, 22); $txtV.Font = $monoFont; $txtV.Text = "3"; $txtV.BackColor = $boxBg; $txtV.ForeColor = [System.Drawing.Color]::White
        $chkH = New-Object System.Windows.Forms.CheckBox; $chkH.Text = "Hex"; $chkH.Location = New-Object System.Drawing.Point(122, 10); $chkH.AutoSize = $true
        $chkE = New-Object System.Windows.Forms.CheckBox; $chkE.Text = "Incloure ERAM"; $chkE.Location = New-Object System.Drawing.Point(176, 10); $chkE.AutoSize = $true

        $btnNewVal = New-Object System.Windows.Forms.Button; $btnNewVal.Text = "Nou (Exacte)";     $btnNewVal.Location = New-Object System.Drawing.Point(296, 7); $btnNewVal.Size = New-Object System.Drawing.Size(100, 25); $btnNewVal.FlatStyle = "Flat"
        $btnNewUnk = New-Object System.Windows.Forms.Button; $btnNewUnk.Text = "Nou (Desconegut)"; $btnNewUnk.Location = New-Object System.Drawing.Point(402, 7); $btnNewUnk.Size = New-Object System.Drawing.Size(124, 25); $btnNewUnk.FlatStyle = "Flat"
        $lblCnt    = New-Object System.Windows.Forms.Label;  $lblCnt.Text    = "Resultats: 0";     $lblCnt.Location    = New-Object System.Drawing.Point(536, 12); $lblCnt.AutoSize = $true; $lblCnt.ForeColor = [System.Drawing.Color]::Cyan

        $btnFltEq  = New-Object System.Windows.Forms.Button; $btnFltEq.Text  = "Filtrar Exacte"; $btnFltEq.Location  = New-Object System.Drawing.Point(8, 40);   $btnFltEq.Size  = New-Object System.Drawing.Size(112, 25); $btnFltEq.FlatStyle  = "Flat"
        $btnFltChg = New-Object System.Windows.Forms.Button; $btnFltChg.Text = "Ha canviat";     $btnFltChg.Location = New-Object System.Drawing.Point(126, 40); $btnFltChg.Size = New-Object System.Drawing.Size(96, 25);  $btnFltChg.FlatStyle = "Flat"
        $btnFltSam = New-Object System.Windows.Forms.Button; $btnFltSam.Text = "Sense canvis";   $btnFltSam.Location = New-Object System.Drawing.Point(228, 40); $btnFltSam.Size = New-Object System.Drawing.Size(102, 25); $btnFltSam.FlatStyle = "Flat"
        $btnFltInc = New-Object System.Windows.Forms.Button; $btnFltInc.Text = "Ha augmentat";   $btnFltInc.Location = New-Object System.Drawing.Point(336, 40); $btnFltInc.Size = New-Object System.Drawing.Size(106, 25); $btnFltInc.FlatStyle = "Flat"
        $btnFltDec = New-Object System.Windows.Forms.Button; $btnFltDec.Text = "Ha disminuit";   $btnFltDec.Location = New-Object System.Drawing.Point(448, 40); $btnFltDec.Size = New-Object System.Drawing.Size(106, 25); $btnFltDec.FlatStyle = "Flat"
        $btnRefr   = New-Object System.Windows.Forms.Button; $btnRefr.Text   = "Refrescar";      $btnRefr.Location   = New-Object System.Drawing.Point(640, 40); $btnRefr.Size   = New-Object System.Drawing.Size(92, 25);  $btnRefr.FlatStyle   = "Flat"
        $topP.Controls.AddRange(@($lblV, $txtV, $chkH, $chkE, $btnNewVal, $btnNewUnk, $lblCnt, $btnFltEq, $btnFltChg, $btnFltSam, $btnFltInc, $btnFltDec, $btnRefr))

        $lblRes = New-Object System.Windows.Forms.Label; $lblRes.Text = "Adreces trobades (doble clic -> carregar a Cheat)"; $lblRes.Location = New-Object System.Drawing.Point(10, 88); $lblRes.AutoSize = $true; $lblRes.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112)
        $resList = New-Object System.Windows.Forms.ListBox; $resList.Location = New-Object System.Drawing.Point(10, 108); $resList.Size = New-Object System.Drawing.Size(390, 332); $resList.Font = $monoFont; $resList.BackColor = $boxBg; $resList.ForeColor = [System.Drawing.Color]::FromArgb(205, 220, 235)
        $btnResWp  = New-Object System.Windows.Forms.Button; $btnResWp.Text  = "+Watchpoint"; $btnResWp.Location  = New-Object System.Drawing.Point(10, 448);  $btnResWp.Size  = New-Object System.Drawing.Size(104, 26); $btnResWp.FlatStyle  = "Flat"
        $btnResHex = New-Object System.Windows.Forms.Button; $btnResHex.Text = "Veure a Hex"; $btnResHex.Location = New-Object System.Drawing.Point(120, 448); $btnResHex.Size = New-Object System.Drawing.Size(100, 26); $btnResHex.FlatStyle = "Flat"

        $lblCht = New-Object System.Windows.Forms.Label; $lblCht.Text = "Cheats actius (congelats cada fotograma)"; $lblCht.Location = New-Object System.Drawing.Point(412, 88); $lblCht.AutoSize = $true; $lblCht.ForeColor = [System.Drawing.Color]::FromArgb(136, 192, 112)
        $txtFA = New-Object System.Windows.Forms.TextBox; $txtFA.Location = New-Object System.Drawing.Point(412, 108); $txtFA.Size = New-Object System.Drawing.Size(64, 22);  $txtFA.Font = $monoFont; $txtFA.Text = "C000"; $txtFA.BackColor = $boxBg; $txtFA.ForeColor = [System.Drawing.Color]::White
        $txtFV = New-Object System.Windows.Forms.TextBox; $txtFV.Location = New-Object System.Drawing.Point(482, 108); $txtFV.Size = New-Object System.Drawing.Size(42, 22);  $txtFV.Font = $monoFont; $txtFV.Text = "09";   $txtFV.BackColor = $boxBg; $txtFV.ForeColor = [System.Drawing.Color]::White
        $txtFN = New-Object System.Windows.Forms.TextBox; $txtFN.Location = New-Object System.Drawing.Point(530, 108); $txtFN.Size = New-Object System.Drawing.Size(128, 22); $txtFN.Font = $monoFont; $txtFN.Text = "Vides"; $txtFN.BackColor = $boxBg; $txtFN.ForeColor = [System.Drawing.Color]::White
        $btnAddC = New-Object System.Windows.Forms.Button; $btnAddC.Text = "Congelar"; $btnAddC.Location = New-Object System.Drawing.Point(664, 107); $btnAddC.Size = New-Object System.Drawing.Size(86, 24); $btnAddC.FlatStyle = "Flat"

        $actList = New-Object System.Windows.Forms.ListBox; $actList.Location = New-Object System.Drawing.Point(412, 138); $actList.Size = New-Object System.Drawing.Size(338, 302); $actList.Font = $monoFont; $actList.BackColor = $boxBg; $actList.ForeColor = [System.Drawing.Color]::Khaki
        $btnTogC = New-Object System.Windows.Forms.Button; $btnTogC.Text = "ON/OFF";       $btnTogC.Location = New-Object System.Drawing.Point(412, 448); $btnTogC.Size = New-Object System.Drawing.Size(68, 26); $btnTogC.FlatStyle = "Flat"
        $btnDelC = New-Object System.Windows.Forms.Button; $btnDelC.Text = "Treure";       $btnDelC.Location = New-Object System.Drawing.Point(484, 448); $btnDelC.Size = New-Object System.Drawing.Size(66, 26); $btnDelC.FlatStyle = "Flat"
        $btnSavC = New-Object System.Windows.Forms.Button; $btnSavC.Text = "Desar .cht";   $btnSavC.Location = New-Object System.Drawing.Point(564, 448); $btnSavC.Size = New-Object System.Drawing.Size(88, 26); $btnSavC.FlatStyle = "Flat"
        $btnLodC = New-Object System.Windows.Forms.Button; $btnLodC.Text = "Carregar .cht";$btnLodC.Location = New-Object System.Drawing.Point(656, 448); $btnLodC.Size = New-Object System.Drawing.Size(94, 26); $btnLodC.FlatStyle = "Flat"

        $script:cheatForm = $chf; $script:cheatValInput = $txtV; $script:chkCheatHex = $chkH; $script:chkCheatEram = $chkE
        $script:cheatResList = $resList; $script:cheatCountLbl = $lblCnt
        $script:cheatFreezeAddr = $txtFA; $script:cheatFreezeVal = $txtFV; $script:cheatFreezeName = $txtFN; $script:cheatActiveList = $actList

        $btnNewVal.Add_Click({
            [byte]$v = 0
            if (Parse-SearchByte $script:cheatValInput.Text $script:chkCheatHex.Checked ([ref]$v)) {
                [void]$script:emu.RamSearchNew($script:chkCheatEram.Checked, $true, $v); Refresh-CheatUi
            }
        })
        $btnNewUnk.Add_Click({ [void]$script:emu.RamSearchNew($script:chkCheatEram.Checked, $false, [byte]0); Refresh-CheatUi })
        $btnFltEq.Add_Click({
            [byte]$v = 0
            if (Parse-SearchByte $script:cheatValInput.Text $script:chkCheatHex.Checked ([ref]$v)) {
                [void]$script:emu.RamSearchFilter(0, $v); Refresh-CheatUi
            }
        })
        $btnFltChg.Add_Click({ [void]$script:emu.RamSearchFilter(1, [byte]0); Refresh-CheatUi })
        $btnFltSam.Add_Click({ [void]$script:emu.RamSearchFilter(2, [byte]0); Refresh-CheatUi })
        $btnFltInc.Add_Click({ [void]$script:emu.RamSearchFilter(3, [byte]0); Refresh-CheatUi })
        $btnFltDec.Add_Click({ [void]$script:emu.RamSearchFilter(4, [byte]0); Refresh-CheatUi })
        $btnRefr.Add_Click({ Refresh-CheatUi })

        $resList.Add_DoubleClick({
            $sel = $script:cheatResList.SelectedItem
            if ($null -ne $sel) {
                $addrStr = ([string]$sel).Substring(1, 4)
                $script:cheatFreezeAddr.Text = $addrStr
                [uint16]$a = 0
                if (Parse-HexUInt16 $addrStr ([ref]$a)) { $script:cheatFreezeVal.Text = ('{0:X2}' -f $script:emu.PeekByte($a)) }
            }
        })
        $btnResWp.Add_Click({
            $sel = $script:cheatResList.SelectedItem
            if ($null -ne $sel) {
                [uint16]$a = 0
                if (Parse-HexUInt16 (([string]$sel).Substring(1, 4)) ([ref]$a)) {
                    $script:emu.AddWatchpoint($a); Refresh-BreakpointList
                    Show-StatusToast ('Watchpoint afegit: ${0:X4}' -f $a) 2
                }
            }
        })
        $btnResHex.Add_Click({
            $sel = $script:cheatResList.SelectedItem
            if ($null -ne $sel) {
                [uint16]$a = 0
                if (Parse-HexUInt16 (([string]$sel).Substring(1, 4)) ([ref]$a)) {
                    Show-HexEditor; Set-HexBaseAddress $a; $script:hexPokeAddrInput.Text = ('{0:X4}' -f $a)
                }
            }
        })

        $btnAddC.Add_Click({
            [uint16]$a = 0; [byte]$v = 0
            if ((Parse-HexUInt16 $script:cheatFreezeAddr.Text ([ref]$a)) -and (Parse-HexByte $script:cheatFreezeVal.Text ([ref]$v))) {
                $script:emu.AddCheat($a, $v, $script:cheatFreezeName.Text); Refresh-CheatUi
            }
        })
        $btnTogC.Add_Click({ if ($script:cheatActiveList.SelectedIndex -ge 0) { $script:emu.ToggleCheat($script:cheatActiveList.SelectedIndex); Refresh-CheatUi } })
        $btnDelC.Add_Click({ if ($script:cheatActiveList.SelectedIndex -ge 0) { $script:emu.RemoveCheat($script:cheatActiveList.SelectedIndex); Refresh-CheatUi } })
        $btnSavC.Add_Click({
            if (-not $script:currentRomPath) { return }
            $p = [System.IO.Path]::ChangeExtension($script:currentRomPath, ".cht")
            [System.IO.File]::WriteAllLines($p, $script:emu.ExportCheatsLines(), [System.Text.Encoding]::UTF8)
            Show-StatusToast "Cheats desats (.cht)" 2
        })
        $btnLodC.Add_Click({
            if (-not $script:currentRomPath) { return }
            $p = [System.IO.Path]::ChangeExtension($script:currentRomPath, ".cht")
            if (Test-Path -LiteralPath $p) {
                $script:emu.ImportCheatsLines([System.IO.File]::ReadAllLines($p, [System.Text.Encoding]::UTF8))
                Refresh-CheatUi; Show-StatusToast "Cheats carregats (.cht)" 2
            }
            else { Show-StatusToast "No existeix cap fitxer .cht per a aquesta ROM" 2 }
        })

        $chf.Controls.AddRange(@($topP, $lblRes, $resList, $btnResWp, $btnResHex, $lblCht, $txtFA, $txtFV, $txtFN, $btnAddC, $actList, $btnTogC, $btnDelC, $btnSavC, $btnLodC))
        $chf.Add_FormClosing({ param($s, $e) if (-not $script:isShuttingDown) { $e.Cancel = $true; $s.Hide() } })
    }

    Refresh-CheatUi
    $script:cheatForm.Show()
    $script:cheatForm.BringToFront()
}

# ==============================================================================
# INTERFICIE PRINCIPAL WINFORMS
# ==============================================================================

Load-UserConfig

$script:form = New-Object System.Windows.Forms.Form
$script:form.Text = "Game Boy DMG [Dev v8] - PowerShell"
$script:form.MinimumSize = New-Object System.Drawing.Size(340, 360)
$script:form.StartPosition = "CenterScreen"
$script:form.BackColor = [System.Drawing.Color]::Black
$script:form.KeyPreview = $true
$script:form.AllowDrop = $true

$script:menuStrip = New-Object System.Windows.Forms.MenuStrip
$mFile = New-Object System.Windows.Forms.ToolStripMenuItem("&Arxiu")
$miOpen = New-Object System.Windows.Forms.ToolStripMenuItem("&Obrir ROM (.gb)...")
$miOpen.ShortcutKeys = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::O
$script:mRecent = New-Object System.Windows.Forms.ToolStripMenuItem("ROMs &recents")
$miSaveState = New-Object System.Windows.Forms.ToolStripMenuItem("Desar Save State (F9)")
$miLoadState = New-Object System.Windows.Forms.ToolStripMenuItem("Carregar Save State (F10)")
$mSlot = New-Object System.Windows.Forms.ToolStripMenuItem("Ranura Save State (1-5)")
$script:slotItems = @()
for ($s = 1; $s -le 5; $s++) {
    $si = New-Object System.Windows.Forms.ToolStripMenuItem("Slot $s")
    $si.Tag = $s; $si.Checked = ($s -eq 1)
    $si.Add_Click({ param($sender, $e) Select-StateSlot $sender.Tag })
    $mSlot.DropDownItems.Add($si) | Out-Null
    $script:slotItems += $si
}
$miReset = New-Object System.Windows.Forms.ToolStripMenuItem("&Reiniciar (R)")
$miPause = New-Object System.Windows.Forms.ToolStripMenuItem("&Pausa (P)")
$miExit  = New-Object System.Windows.Forms.ToolStripMenuItem("&Sortir")
$mFile.DropDownItems.AddRange(@(
    $miOpen, $script:mRecent, (New-Object System.Windows.Forms.ToolStripSeparator),
    $miSaveState, $miLoadState, $mSlot, (New-Object System.Windows.Forms.ToolStripSeparator),
    $miReset, $miPause, (New-Object System.Windows.Forms.ToolStripSeparator), $miExit
))
Update-RecentRomsMenu

$mVideo = New-Object System.Windows.Forms.ToolStripMenuItem("&Video")
$script:miBlend    = New-Object System.Windows.Forms.ToolStripMenuItem("LCD Ghosting / Anti-parpelleig (F5)");   $script:miBlend.Checked    = $script:runner.FrameBlend
$script:miIntScale = New-Object System.Windows.Forms.ToolStripMenuItem("Escalat enter exacte 1x/2x/3x/4x (F6)"); $script:miIntScale.Checked = $script:canvas.IntegerScale
$script:miVSync    = New-Object System.Windows.Forms.ToolStripMenuItem("VSync amb DWM (F7)");                    $script:miVSync.Checked    = $script:runner.VSync
$script:miSmooth   = New-Object System.Windows.Forms.ToolStripMenuItem("Filtre suau bilineal (F8)");             $script:miSmooth.Checked   = $script:canvas.SmoothFilter
$mVideo.DropDownItems.AddRange(@($script:miBlend, $script:miIntScale, $script:miVSync, $script:miSmooth))

$mAudio = New-Object System.Windows.Forms.ToolStripMenuItem("A&udio")
$script:miMute = New-Object System.Windows.Forms.ToolStripMenuItem("Silenciar (M)"); $script:miMute.Checked = $script:emu.Audio.Muted
$miVolUp = New-Object System.Windows.Forms.ToolStripMenuItem("Pujar volum (+)")
$miVolDown = New-Object System.Windows.Forms.ToolStripMenuItem("Baixar volum (-)")
$script:miCh1 = New-Object System.Windows.Forms.ToolStripMenuItem("Canal 1: Pulse + Sweep"); $script:miCh1.Checked = $true
$script:miCh2 = New-Object System.Windows.Forms.ToolStripMenuItem("Canal 2: Pulse");         $script:miCh2.Checked = $true
$script:miCh3 = New-Object System.Windows.Forms.ToolStripMenuItem("Canal 3: Wave");          $script:miCh3.Checked = $true
$script:miCh4 = New-Object System.Windows.Forms.ToolStripMenuItem("Canal 4: Noise");         $script:miCh4.Checked = $true
$miTestTone = New-Object System.Windows.Forms.ToolStripMenuItem("Provar so (to 440 Hz)")
$miAudioDiag = New-Object System.Windows.Forms.ToolStripMenuItem("Diagnostic d'audio...")
$mAudio.DropDownItems.AddRange(@(
    $script:miMute, $miVolUp, $miVolDown, (New-Object System.Windows.Forms.ToolStripSeparator),
    $script:miCh1, $script:miCh2, $script:miCh3, $script:miCh4, (New-Object System.Windows.Forms.ToolStripSeparator),
    $miTestTone, $miAudioDiag
))

$mPal = New-Object System.Windows.Forms.ToolStripMenuItem("&Paleta")
$script:paletteItems = @()
for ($i = 0; $i -lt $script:palettes.Count; $i++) {
    $item = New-Object System.Windows.Forms.ToolStripMenuItem("$($script:palettes[$i].Name) (F$($i+1))")
    $item.Tag = $i; $item.Checked = ($i -eq $script:paletteIndex)
    $item.Add_Click({ param($s, $e) Set-GbPalette $s.Tag $true })
    $mPal.DropDownItems.Add($item) | Out-Null
    $script:paletteItems += $item
}

# Menu Dev (Fases 1, 2 i 3)
$mDev = New-Object System.Windows.Forms.ToolStripMenuItem("&Dev")
$miDevVram   = New-Object System.Windows.Forms.ToolStripMenuItem("Visor VRAM i Tilemaps");              $miDevVram.ShortcutKeys   = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::D1
$miDevSerial = New-Object System.Windows.Forms.ToolStripMenuItem("Consola Port Serie (0xFF01/02)");     $miDevSerial.ShortcutKeys = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::D2
$miDevScope  = New-Object System.Windows.Forms.ToolStripMenuItem("Oscil·loscopi APU (4 Canals)");       $miDevScope.ShortcutKeys  = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::D3
$miDevCpu    = New-Object System.Windows.Forms.ToolStripMenuItem("Depurador CPU SM83 (Desassemblador)"); $miDevCpu.ShortcutKeys   = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::D4
$miDevHex    = New-Object System.Windows.Forms.ToolStripMenuItem("Visor / Editor Hexadecimal (64 KB)"); $miDevHex.ShortcutKeys    = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::D5
$miDevOam    = New-Object System.Windows.Forms.ToolStripMenuItem("Inspector OAM (40 Sprites)");         $miDevOam.ShortcutKeys    = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::D6
$miDevCheat  = New-Object System.Windows.Forms.ToolStripMenuItem("Cercador RAM i Cheats");              $miDevCheat.ShortcutKeys  = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::D7
$miDevSym    = New-Object System.Windows.Forms.ToolStripMenuItem("Carregar simbols (.sym)...")
$script:miDevTrace = New-Object System.Windows.Forms.ToolStripMenuItem("Trace Logger CPU a fitxer...")
$script:miLayerBg  = New-Object System.Windows.Forms.ToolStripMenuItem("Capa PPU: Background");         $script:miLayerBg.Checked  = $true
$script:miLayerWin = New-Object System.Windows.Forms.ToolStripMenuItem("Capa PPU: Window");             $script:miLayerWin.Checked = $true
$script:miLayerObj = New-Object System.Windows.Forms.ToolStripMenuItem("Capa PPU: Sprites (OBJ)");      $script:miLayerObj.Checked = $true
$miDevAll = New-Object System.Windows.Forms.ToolStripMenuItem("Obrir totes les eines Dev")
$mDev.DropDownItems.AddRange(@(
    $miDevVram, $miDevSerial, $miDevScope, (New-Object System.Windows.Forms.ToolStripSeparator),
    $miDevCpu, $miDevHex, (New-Object System.Windows.Forms.ToolStripSeparator),
    $miDevOam, $miDevCheat, $miDevSym, $script:miDevTrace, (New-Object System.Windows.Forms.ToolStripSeparator),
    $script:miLayerBg, $script:miLayerWin, $script:miLayerObj, (New-Object System.Windows.Forms.ToolStripSeparator),
    $miDevAll
))

$mCtrl = New-Object System.Windows.Forms.ToolStripMenuItem("&Controls")
$miSwapAB = New-Object System.Windows.Forms.ToolStripMenuItem("Comandament estil Nintendo (B=A, A=B)"); $miSwapAB.Checked = $script:gamepad.SwapAB
$miHelp = New-Object System.Windows.Forms.ToolStripMenuItem("Veure controls i dreceres...")
$mCtrl.DropDownItems.AddRange(@($miSwapAB, (New-Object System.Windows.Forms.ToolStripSeparator), $miHelp))

$miSwapAB.Add_Click({ param($s, $e) $script:gamepad.SwapAB = -not $script:gamepad.SwapAB; $s.Checked = $script:gamepad.SwapAB; Save-UserConfig })
$miHelp.Add_Click({
    $msg = @"
Teclat i XInput:
  Creueta (D-Pad) : Fletxes / WASD / D-Pad / Stick esquerre
  Boto A / B      : Z, J  /  X, K  (XInput: A,Y / B,X)
  Start / Select  : Enter / Shift o Backspace (XInput: Start / Back)
  Turbo (x3)      : Espai / Gatell dret (RT) o RB
  Pausa / Reset   : P / R  |  Save States: F9 / F10 (Ranures 1-5)

Eines Dev (v8-Dev - Fases 1, 2 i 3):
  Ctrl+1 : Visor VRAM, Tilemaps i capes PPU
  Ctrl+2 : Consola Port Serie (0xFF01/02 - Blargg / printf)
  Ctrl+3 : Oscil·loscopi APU (4 Canals + Wave RAM)
  Ctrl+4 : Depurador CPU SM83 (F5 Run, F11 Step, F8 Over, F7 Frame, Trace, .sym)
  Ctrl+5 : Visor / Editor Hexadecimal (64 KB + Poke + Watchpoints)
  Ctrl+6 : Inspector OAM (40 Sprites 4x + taula en viu)
  Ctrl+7 : Cercador de RAM i Cheats (congelacio + .cht)

Video i Audio (desat automatic a GameBoyDMG_config.json):
  F1-F4 Paletes | F5 LCD | F6 Enter | F7 VSync | F8 Suau | M Silenci | +/- Volum
"@
    [System.Windows.Forms.MessageBox]::Show($msg, "Controls Game Boy DMG [Dev v8]", "OK", "Information") | Out-Null
})

$script:menuStrip.Items.AddRange(@($mFile, $mVideo, $mAudio, $mPal, $mDev, $mCtrl))
$script:form.MainMenuStrip = $script:menuStrip

# Barra d'estat (tema fosc amb alt contrast)
$script:statusStrip = New-Object System.Windows.Forms.StatusStrip
$script:statusStrip.BackColor = [System.Drawing.Color]::FromArgb(30, 30, 30)
$script:statusStrip.ForeColor = [System.Drawing.Color]::Gainsboro
$script:statusStrip.SizingGrip = $false

$script:statusLabel = New-Object System.Windows.Forms.ToolStripStatusLabel($script:baseStatusText)
$script:statusLabel.Spring = $true; $script:statusLabel.TextAlign = "MiddleLeft"; $script:statusLabel.ForeColor = [System.Drawing.Color]::Gainsboro

$script:fpsLabel = New-Object System.Windows.Forms.ToolStripStatusLabel("0 FPS")
$script:fpsLabel.ForeColor = [System.Drawing.Color]::White

$script:statusStrip.Items.AddRange(@($script:statusLabel, $script:fpsLabel))

$script:form.Controls.Add($script:canvas)
$script:form.Controls.Add($script:statusStrip)
$script:form.Controls.Add($script:menuStrip)

Set-GbPalette $script:paletteIndex $false

# Funcions de commutacio (amb persistencia JSON)
function Toggle-Blend    { $script:runner.FrameBlend   = -not $script:runner.FrameBlend;   $script:miBlend.Checked    = $script:runner.FrameBlend;   $script:runner.ForceRepaint(); Save-UserConfig }
function Toggle-IntScale { $script:canvas.IntegerScale = -not $script:canvas.IntegerScale; $script:miIntScale.Checked = $script:canvas.IntegerScale; $script:canvas.Invalidate();   Save-UserConfig }
function Toggle-VSync    { $script:runner.VSync        = -not $script:runner.VSync;        $script:miVSync.Checked    = $script:runner.VSync;        Save-UserConfig }
function Toggle-Smooth   { $script:canvas.SmoothFilter = -not $script:canvas.SmoothFilter; $script:miSmooth.Checked   = $script:canvas.SmoothFilter; $script:canvas.Invalidate();   Save-UserConfig }
function Toggle-Mute     { $script:emu.Audio.Muted     = -not $script:emu.Audio.Muted;     $script:miMute.Checked     = $script:emu.Audio.Muted;     Save-UserConfig }
function Adjust-Volume([float]$delta) {
    $v = [Math]::Max(0.0, [Math]::Min(1.0, [Math]::Round($script:emu.Audio.UserVolume + $delta, 2)))
    $script:emu.Audio.UserVolume = [float]$v
    if ($v -gt 0 -and $script:emu.Audio.Muted) { $script:emu.Audio.Muted = $false; $script:miMute.Checked = $false }
    Save-UserConfig
}

$script:miBlend.Add_Click({ Toggle-Blend })
$script:miIntScale.Add_Click({ Toggle-IntScale })
$script:miVSync.Add_Click({ Toggle-VSync })
$script:miSmooth.Add_Click({ Toggle-Smooth })
$script:miMute.Add_Click({ Toggle-Mute })
$miVolUp.Add_Click({ Adjust-Volume 0.1 })
$miVolDown.Add_Click({ Adjust-Volume -0.1 })
$script:miCh1.Add_Click({ $script:emu.Audio.EnableCh1 = -not $script:emu.Audio.EnableCh1; Sync-ApuChannelChecks })
$script:miCh2.Add_Click({ $script:emu.Audio.EnableCh2 = -not $script:emu.Audio.EnableCh2; Sync-ApuChannelChecks })
$script:miCh3.Add_Click({ $script:emu.Audio.EnableCh3 = -not $script:emu.Audio.EnableCh3; Sync-ApuChannelChecks })
$script:miCh4.Add_Click({ $script:emu.Audio.EnableCh4 = -not $script:emu.Audio.EnableCh4; Sync-ApuChannelChecks })
$miTestTone.Add_Click({ $script:audio.PlayTestTone() })
$miAudioDiag.Add_Click({ [System.Windows.Forms.MessageBox]::Show($script:emu.Audio.GetDiagnosticText(), "Diagnostic d'audio", "OK", "Information") | Out-Null })

$miDevVram.Add_Click({ Show-VramViewer })
$miDevSerial.Add_Click({ Show-SerialConsole })
$miDevScope.Add_Click({ Show-ApuScope })
$miDevCpu.Add_Click({ Show-CpuDebugger })
$miDevHex.Add_Click({ Show-HexEditor })
$miDevOam.Add_Click({ Show-OamInspector })
$miDevCheat.Add_Click({ Show-CheatSearcher })
$miDevSym.Add_Click({ Load-SymFileDialog })
$script:miDevTrace.Add_Click({ Toggle-CpuTraceLogger })
$script:miLayerBg.Add_Click({ $script:emu.LayerBg = -not $script:emu.LayerBg; Sync-PpuLayerChecks })
$script:miLayerWin.Add_Click({ $script:emu.LayerWin = -not $script:emu.LayerWin; Sync-PpuLayerChecks })
$script:miLayerObj.Add_Click({ $script:emu.LayerObj = -not $script:emu.LayerObj; Sync-PpuLayerChecks })
$miDevAll.Add_Click({ Show-VramViewer; Show-SerialConsole; Show-ApuScope; Show-CpuDebugger; Show-HexEditor; Show-OamInspector; Show-CheatSearcher })

$miOpen.Add_Click({
    $ofd = New-Object System.Windows.Forms.OpenFileDialog
    $ofd.Filter = "Game Boy ROMs (*.gb;*.gbc)|*.gb;*.gbc|Tots els fitxers (*.*)|*.*"
    if ($ofd.ShowDialog() -eq "OK") { Load-GbRom $ofd.FileName }
})
$miSaveState.Add_Click({ Save-CurrentState })
$miLoadState.Add_Click({ Load-CurrentState })
$miReset.Add_Click({ if ($script:emu.RomLoaded) { $script:emu.Reset(); Update-CpuDebuggerView; Update-HexViewer } })
$miPause.Add_Click({ Toggle-PauseExecution })
$miExit.Add_Click({ $script:form.Close() })

$script:form.Add_DragEnter({
    param($s, $e)
    if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) { $e.Effect = [System.Windows.Forms.DragDropEffects]::Copy }
})
$script:form.Add_DragDrop({
    param($s, $e)
    $files = $e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)
    if ($files.Length -gt 0) { Load-GbRom $files[0] }
})

$script:keyMap = @{
    [System.Windows.Forms.Keys]::Right = 0; [System.Windows.Forms.Keys]::D = 0
    [System.Windows.Forms.Keys]::Left  = 1; [System.Windows.Forms.Keys]::A = 1
    [System.Windows.Forms.Keys]::Up    = 2; [System.Windows.Forms.Keys]::W = 2
    [System.Windows.Forms.Keys]::Down  = 3; [System.Windows.Forms.Keys]::S = 3
    [System.Windows.Forms.Keys]::Z     = 4; [System.Windows.Forms.Keys]::J = 4
    [System.Windows.Forms.Keys]::X     = 5; [System.Windows.Forms.Keys]::K = 5
    [System.Windows.Forms.Keys]::Back  = 6; [System.Windows.Forms.Keys]::ShiftKey = 6
    [System.Windows.Forms.Keys]::Return = 7
}

$script:form.Add_KeyDown({
    param($s, $e)
    if ($e.Control) { return }
    if ($script:keyMap.ContainsKey($e.KeyCode)) {
        $script:emu.SetKey($script:keyMap[$e.KeyCode], $true)
        $e.SuppressKeyPress = $true
        return
    }
    switch ($e.KeyCode) {
        ([System.Windows.Forms.Keys]::Space)    { $script:runner.KeyboardTurbo = $true; $e.SuppressKeyPress = $true }
        ([System.Windows.Forms.Keys]::P)        { Toggle-PauseExecution }
        ([System.Windows.Forms.Keys]::R)        { if ($script:emu.RomLoaded) { $script:emu.Reset(); Update-CpuDebuggerView; Update-HexViewer } }
        ([System.Windows.Forms.Keys]::M)        { Toggle-Mute }
        ([System.Windows.Forms.Keys]::Add)      { Adjust-Volume 0.1 }
        ([System.Windows.Forms.Keys]::Oemplus)  { Adjust-Volume 0.1 }
        ([System.Windows.Forms.Keys]::Subtract) { Adjust-Volume -0.1 }
        ([System.Windows.Forms.Keys]::OemMinus) { Adjust-Volume -0.1 }
        ([System.Windows.Forms.Keys]::F1)       { Set-GbPalette 0 $true }
        ([System.Windows.Forms.Keys]::F2)       { Set-GbPalette 1 $true }
        ([System.Windows.Forms.Keys]::F3)       { Set-GbPalette 2 $true }
        ([System.Windows.Forms.Keys]::F4)       { Set-GbPalette 3 $true }
        ([System.Windows.Forms.Keys]::F5)       { Toggle-Blend }
        ([System.Windows.Forms.Keys]::F6)       { Toggle-IntScale }
        ([System.Windows.Forms.Keys]::F7)       { Toggle-VSync }
        ([System.Windows.Forms.Keys]::F8)       { Toggle-Smooth }
        ([System.Windows.Forms.Keys]::F9)       { Save-CurrentState; $e.Handled = $true; $e.SuppressKeyPress = $true }
        ([System.Windows.Forms.Keys]::F10)      { Load-CurrentState; $e.Handled = $true; $e.SuppressKeyPress = $true }
        ([System.Windows.Forms.Keys]::D1)       { Select-StateSlot 1 }
        ([System.Windows.Forms.Keys]::D2)       { Select-StateSlot 2 }
        ([System.Windows.Forms.Keys]::D3)       { Select-StateSlot 3 }
        ([System.Windows.Forms.Keys]::D4)       { Select-StateSlot 4 }
        ([System.Windows.Forms.Keys]::D5)       { Select-StateSlot 5 }
    }
})

$script:form.Add_KeyUp({
    param($s, $e)
    if ($script:keyMap.ContainsKey($e.KeyCode)) {
        $script:emu.SetKey($script:keyMap[$e.KeyCode], $false)
        $e.SuppressKeyPress = $true
        return
    }
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Space) {
        $script:runner.KeyboardTurbo = $false
        $e.SuppressKeyPress = $true
    }
})

# Timer de refresc d'eines Dev (~20 Hz nomes quan les finestres son visibles)
$script:devTimer = New-Object System.Windows.Forms.Timer
$script:devTimer.Interval = 50
$script:devTimer.Add_Tick({
    if ($script:emu.BreakTriggered -and $script:emu.LastBreakReason -ne $script:lastHandledBreakReason) {
        $script:lastHandledBreakReason = $script:emu.LastBreakReason
        Show-StatusToast $script:emu.LastBreakReason 4
        if ($null -eq $script:cpuForm -or $script:cpuForm.IsDisposed -or -not $script:cpuForm.Visible) { Show-CpuDebugger }
        else { Update-CpuDebuggerView; $script:cpuForm.BringToFront() }
        Update-HexViewer
    }

    if ($null -ne $script:vramForm -and -not $script:vramForm.IsDisposed -and $script:vramForm.Visible) {
        $script:emu.RenderVramTiles($script:vramTilesCanvas.Pixels, $script:chkVramBgp.Checked)
        $script:vramTilesCanvas.Invalidate()

        [byte]$oScx = 0; [byte]$oScy = 0; [uint16]$oMapBase = 0
        $script:emu.RenderTilemap($script:tilemapCanvas.Pixels, $script:cmbMapSel.SelectedIndex, $script:cmbAddrSel.SelectedIndex, [ref]$oScx, [ref]$oScy, [ref]$oMapBase)
        $script:tilemapCanvas.Scx = $oScx; $script:tilemapCanvas.Scy = $oScy; $script:tilemapCanvas.Invalidate()

        $ppu = $script:emu.GetPpuSnapshot()
        $lcdOn = if (($ppu.Lcdc -band 0x80) -ne 0) { "ON" } else { "OFF" }
        $sprH  = if (($ppu.Lcdc -band 0x04) -ne 0) { "8x16" } else { "8x8" }
        $script:vramRegLabel.Text = (
            "LCDC:${0:X2} ({1} {2}) STAT:${3:X2}`r`n" +
            "SCX :${4:X2} ({4,3})  SCY :${5:X2} ({5,3})`r`n" +
            "LY  :${6:X2} ({6,3})  LYC :${7:X2} ({7,3})`r`n" +
            "WX  :${8:X2} ({8,3})  WY  :${9:X2} ({9,3})`r`n" +
            "BGP :${10:X2} OBP0:${11:X2} OBP1:${12:X2}`r`n" +
            "Mapa actiu: ${13:X4}"
        ) -f $ppu.Lcdc, $lcdOn, $sprH, $ppu.Stat, $ppu.Scx, $ppu.Scy, $ppu.Ly, $ppu.Lyc, $ppu.Wx, $ppu.Wy, $ppu.Bgp, $ppu.Obp0, $ppu.Obp1, $oMapBase
    }

    if ($null -ne $script:serialForm -and -not $script:serialForm.IsDisposed -and $script:serialForm.Visible) {
        $total = $script:emu.GetSerialTotalBytes()
        $hexMode = $script:chkSerialHex.Checked
        if ($total -ne $script:lastSerialBytes -or $hexMode -ne $script:lastSerialHexMode) {
            [byte]$oSb = 0; [byte]$oSc = 0
            $txt = $script:emu.GetSerialOutput($hexMode, [ref]$oSb, [ref]$oSc)
            $script:serialBox.Text = $txt
            if ($script:chkSerialAutoScroll.Checked -and $txt.Length -gt 0) {
                $script:serialBox.SelectionStart = $txt.Length; $script:serialBox.ScrollToCaret()
            }
            $script:serialInfoLabel.Text = ("{0} bytes | SB:${1:X2} SC:${2:X2}" -f $total, $oSb, $oSc)
            $script:lastSerialBytes = $total; $script:lastSerialHexMode = $hexMode
        }
    }

    if ($null -ne $script:scopeForm -and -not $script:scopeForm.IsDisposed -and $script:scopeForm.Visible) {
        $script:scopeCanvas.UpdateFromApu($script:emu.Audio)
    }

    if ($null -ne $script:oamForm -and -not $script:oamForm.IsDisposed -and $script:oamForm.Visible) {
        $script:emu.RenderOamSheet($script:oamCanvas.Pixels)
        $script:oamCanvas.Invalidate()
        $script:oamTableBox.Text = $script:emu.GetOamTableText()
    }

    if ($null -ne $script:cpuForm -and -not $script:cpuForm.IsDisposed -and $script:cpuForm.Visible -and -not $script:runner.Paused) {
        Update-CpuDebuggerView
    }

    if ($null -ne $script:hexForm -and -not $script:hexForm.IsDisposed -and $script:hexForm.Visible -and $script:chkHexAuto.Checked) {
        Update-HexViewer
    }
})

# Timer lleuger per barra d'estat i auto-desat .sav
$script:uiTimer = New-Object System.Windows.Forms.Timer
$script:uiTimer.Interval = 500
$script:uiTimer.Add_Tick({
    Save-BatteryRam $true

    if ($script:toastUntil -ne [DateTime]::MinValue -and [DateTime]::Now -ge $script:toastUntil) {
        $script:toastUntil = [DateTime]::MinValue
        $script:statusLabel.Text = $script:baseStatusText
    }

    $tag = if ($script:emu.BreakTriggered) { " [BREAK]" } elseif ($script:runner.Paused) { " [PAUSA]" } elseif ($script:runner.ActiveTurbo) { " [TURBO]" } else { "" }
    $trc = if ($script:emu.IsTracing) { " [TRACE]" } else { "" }
    $volPct = [int][Math]::Round($script:emu.Audio.UserVolume * 100)
    $pk = $script:audio.RecentPeak
    $script:audio.RecentPeak = 0

    if (-not $script:audio.IsAvailable) { $volStr = "AudioErr(O:$($script:audio.OpenError) P:$($script:audio.PrepareError))" }
    elseif ($script:audio.WriteError -ne 0) { $volStr = "WriteErr:$($script:audio.WriteError)" }
    elseif ($script:emu.Audio.Muted) { $volStr = "MUTE" }
    else { $sig = if ($pk -gt 50) { " [SO]" } else { "" }; $volStr = "Vol $volPct%$sig" }

    $padStr = if ($script:gamepad.Connected) { "  |  Pad$($script:gamepad.ConnectedIndex + 1)" } else { "" }
    $script:fpsLabel.Text = "$($script:runner.CurrentFps) FPS$tag$trc  |  S$($script:stateSlot)  |  $volStr$padStr"
})

$script:form.Add_Shown({
    $script:form.ClientSize = New-Object System.Drawing.Size(640, (576 + $script:menuStrip.Height + $script:statusStrip.Height))
    $script:runner.ForceRepaint()
    if ($script:initialRomPath) { Load-GbRom $script:initialRomPath }
    $script:runner.Start()
    $script:uiTimer.Start()
    $script:devTimer.Start()
})

$script:form.Add_FormClosing({
    $script:isShuttingDown = $true
    $script:devTimer.Stop()
    $script:uiTimer.Stop()
    $script:runner.Stop()
    $script:emu.StopTrace()
    Save-BatteryRam $false
    Save-UserConfig

    foreach ($w in @($script:vramForm, $script:serialForm, $script:scopeForm, $script:cpuForm, $script:hexForm, $script:oamForm, $script:cheatForm)) {
        if ($null -ne $w -and -not $w.IsDisposed) { $w.Close(); $w.Dispose() }
    }
})

$script:form.Add_FormClosed({
    $script:audio.Dispose()
    $script:canvas.Dispose()
    [GbDmgV8Dev.NativeMethods]::timeEndPeriod(1) | Out-Null
})

[void]$script:form.ShowDialog()