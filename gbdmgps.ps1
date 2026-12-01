# ==============================================================================
# GameBoyDMG.ps1 (v5 - GbDmgV5)
# Emulador autonom de Nintendo Game Boy (DMG-01) en PowerShell + C# (Add-Type)
# Codi creat per Gemini
# ==============================================================================

param(
    [string]$RomPath = ""
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

if (-not ([System.Management.Automation.PSTypeName]'GbDmgV5.Emulator').Type) {
    $refAssemblies = @(
        [System.Windows.Forms.Panel].Assembly.Location
        [System.Windows.Forms.IWin32Window].Assembly.Location
        [System.ComponentModel.Component].Assembly.Location
        [System.Drawing.Bitmap].Assembly.Location
        [System.Drawing.Color].Assembly.Location
        [System.Drawing.Rectangle].Assembly.Location
    ) | Where-Object { $_ } | Select-Object -Unique

    $csharpCode = @'
// Nucli Game Boy DMG (GbDmgV5) - Codi creat per Gemini
using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

namespace GbDmgV5
{
    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    public struct WAVEFORMATEX
    {
        public ushort wFormatTag;
        public ushort nChannels;
        public uint nSamplesPerSec;
        public uint nAvgBytesPerSec;
        public ushort nBlockAlign;
        public ushort wBitsPerSample;
        public ushort cbSize;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct WAVEHDR
    {
        public IntPtr lpData;
        public uint dwBufferLength;
        public uint dwBytesRecorded;
        public IntPtr dwUser;
        public uint dwFlags;
        public uint dwLoops;
        public IntPtr lpNext;
        public IntPtr reserved;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct XINPUT_GAMEPAD
    {
        public ushort wButtons;
        public byte bLeftTrigger;
        public byte bRightTrigger;
        public short sThumbLX;
        public short sThumbLY;
        public short sThumbRX;
        public short sThumbRY;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct XINPUT_STATE
    {
        public uint dwPacketNumber;
        public XINPUT_GAMEPAD Gamepad;
    }

    public static class NativeMethods
    {
        [DllImport("winmm.dll")]
        public static extern uint timeBeginPeriod(uint uPeriod);

        [DllImport("winmm.dll")]
        public static extern uint timeEndPeriod(uint uPeriod);

        [DllImport("user32.dll")]
        public static extern bool SetProcessDPIAware();

        [DllImport("dwmapi.dll")]
        public static extern int DwmFlush();

        [DllImport("winmm.dll")]
        public static extern uint waveOutGetNumDevs();

        [DllImport("winmm.dll")]
        public static extern int waveOutOpen(out IntPtr phwo, uint uDeviceID, ref WAVEFORMATEX pwfx, IntPtr dwCallback, IntPtr dwInstance, uint fdwOpen);

        [DllImport("winmm.dll")]
        public static extern int waveOutPrepareHeader(IntPtr hwo, IntPtr pwh, uint cbwh);

        [DllImport("winmm.dll")]
        public static extern int waveOutUnprepareHeader(IntPtr hwo, IntPtr pwh, uint cbwh);

        [DllImport("winmm.dll")]
        public static extern int waveOutWrite(IntPtr hwo, IntPtr pwh, uint cbwh);

        [DllImport("winmm.dll")]
        public static extern int waveOutReset(IntPtr hwo);

        [DllImport("winmm.dll")]
        public static extern int waveOutClose(IntPtr hwo);

        [DllImport("xinput1_4.dll", EntryPoint = "XInputGetState")]
        public static extern uint XInputGetState14(uint dwUserIndex, out XINPUT_STATE pState);

        [DllImport("xinput1_3.dll", EntryPoint = "XInputGetState")]
        public static extern uint XInputGetState13(uint dwUserIndex, out XINPUT_STATE pState);

        [DllImport("xinput9_1_0.dll", EntryPoint = "XInputGetState")]
        public static extern uint XInputGetState910(uint dwUserIndex, out XINPUT_STATE pState);
    }

    // Lector XInput natiu amb fallback automatic (1.4 -> 1.3 -> 9.1.0)
    public class XInputReader
    {
        private const ushort BTN_DPAD_UP    = 0x0001;
        private const ushort BTN_DPAD_DOWN  = 0x0002;
        private const ushort BTN_DPAD_LEFT  = 0x0004;
        private const ushort BTN_DPAD_RIGHT = 0x0008;
        private const ushort BTN_START      = 0x0010;
        private const ushort BTN_BACK       = 0x0020;
        private const ushort BTN_RB         = 0x0200;
        private const ushort BTN_A          = 0x1000;
        private const ushort BTN_B          = 0x2000;
        private const ushort BTN_X          = 0x4000;
        private const ushort BTN_Y          = 0x8000;
        private const int STICK_DEADZONE    = 8500;

        private int apiVersion = 0; // 14, 13, 910, 0=none
        private int activeSlot = -1;
        private int rescanCountdown = 0;

        public volatile bool SwapAB = false; // false = A/Y->A, B/X->B | true = B/Y->A, A/X->B (estil Nintendo)
        public volatile bool Connected = false;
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
            return 1167u; // ERROR_DEVICE_NOT_CONNECTED
        }

        // Retorna mascares actives a nivell baix (1 = lliure, 0 = premut)
        public void Poll(out byte dirMask, out byte btnMask, out bool turbo)
        {
            dirMask = 0x0F;
            btnMask = 0x0F;
            turbo = false;

            if (apiVersion == 0)
            {
                Connected = false;
                ConnectedIndex = -1;
                return;
            }

            XINPUT_STATE st = new XINPUT_STATE();
            bool ok = false;

            if (activeSlot >= 0)
            {
                if (GetState((uint)activeSlot, out st) == 0u)
                {
                    ok = true;
                }
                else
                {
                    activeSlot = -1;
                    rescanCountdown = 0;
                }
            }

            if (!ok)
            {
                if (rescanCountdown > 0)
                {
                    rescanCountdown--;
                    Connected = false;
                    ConnectedIndex = -1;
                    return;
                }

                for (uint i = 0; i < 4; i++)
                {
                    if (GetState(i, out st) == 0u)
                    {
                        activeSlot = (int)i;
                        ok = true;
                        break;
                    }
                }

                if (!ok)
                {
                    rescanCountdown = 60; // Re-escaneja cada ~1 segon si no hi ha comandament
                    Connected = false;
                    ConnectedIndex = -1;
                    return;
                }
            }

            Connected = true;
            ConnectedIndex = activeSlot;

            ushort b = st.Gamepad.wButtons;
            short lx = st.Gamepad.sThumbLX;
            short ly = st.Gamepad.sThumbLY;

            // Direccions (0:Right, 1:Left, 2:Up, 3:Down)
            if ((b & BTN_DPAD_RIGHT) != 0 || lx > STICK_DEADZONE)  dirMask &= unchecked((byte)~0x01);
            if ((b & BTN_DPAD_LEFT) != 0  || lx < -STICK_DEADZONE) dirMask &= unchecked((byte)~0x02);
            if ((b & BTN_DPAD_UP) != 0    || ly > STICK_DEADZONE)  dirMask &= unchecked((byte)~0x04);
            if ((b & BTN_DPAD_DOWN) != 0  || ly < -STICK_DEADZONE) dirMask &= unchecked((byte)~0x08);

            // Botons (0:A, 1:B, 2:Select, 3:Start)
            bool pressA, pressB;
            if (!SwapAB)
            {
                pressA = (b & (BTN_A | BTN_Y)) != 0;
                pressB = (b & (BTN_B | BTN_X)) != 0;
            }
            else
            {
                pressA = (b & (BTN_B | BTN_Y)) != 0;
                pressB = (b & (BTN_A | BTN_X)) != 0;
            }

            if (pressA)               btnMask &= unchecked((byte)~0x01);
            if (pressB)               btnMask &= unchecked((byte)~0x02);
            if ((b & BTN_BACK) != 0)  btnMask &= unchecked((byte)~0x04);
            if ((b & BTN_START) != 0) btnMask &= unchecked((byte)~0x08);

            turbo = (st.Gamepad.bRightTrigger > 80) || ((b & BTN_RB) != 0);
        }
    }

    // Reproductor PCM en temps real via winmm.dll (CALLBACK_NULL)
    public class WaveOutPlayer : IDisposable
    {
        private const uint WAVE_MAPPER = 0xFFFFFFFFu;
        private const ushort WAVE_FORMAT_PCM = 1;
        private const uint CALLBACK_NULL = 0u;
        private const int WHDR_DONE = 0x00000001;

        public const int SampleRate = 44100;
        public const int BufferFrames = 512;
        public const int BufferCount = 6;

        private class BufferSlot
        {
            public short[] Data;
            public GCHandle DataHandle;
            public IntPtr HeaderPtr;
            public bool Prepared;
            public bool Submitted;
        }

        private readonly object audioLock = new object();
        private IntPtr hWaveOut = IntPtr.Zero;
        private BufferSlot[] slots;
        private short[] staging = new short[BufferFrames * 2];
        private int stagingPos = 0;
        private int writeCursor = 0;
        private uint hdrSize;
        private int flagsOffset;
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

            WAVEFORMATEX fmt = new WAVEFORMATEX();
            fmt.wFormatTag = WAVE_FORMAT_PCM;
            fmt.nChannels = 2;
            fmt.nSamplesPerSec = SampleRate;
            fmt.wBitsPerSample = 16;
            fmt.nBlockAlign = 4;
            fmt.nAvgBytesPerSec = SampleRate * 4;
            fmt.cbSize = 0;

            OpenError = NativeMethods.waveOutOpen(out hWaveOut, WAVE_MAPPER, ref fmt, IntPtr.Zero, IntPtr.Zero, CALLBACK_NULL);
            if (OpenError != 0 && DeviceCount > 0)
            {
                OpenError = NativeMethods.waveOutOpen(out hWaveOut, 0u, ref fmt, IntPtr.Zero, IntPtr.Zero, CALLBACK_NULL);
            }
            if (OpenError != 0) { hWaveOut = IntPtr.Zero; return; }

            slots = new BufferSlot[BufferCount];
            for (int i = 0; i < BufferCount; i++)
            {
                BufferSlot s = new BufferSlot();
                s.Data = new short[BufferFrames * 2];
                s.DataHandle = GCHandle.Alloc(s.Data, GCHandleType.Pinned);
                s.HeaderPtr = Marshal.AllocHGlobal((int)hdrSize);

                WAVEHDR hdr = new WAVEHDR();
                hdr.lpData = s.DataHandle.AddrOfPinnedObject();
                hdr.dwBufferLength = (uint)(s.Data.Length * 2);
                hdr.dwBytesRecorded = 0;
                hdr.dwUser = IntPtr.Zero;
                hdr.dwFlags = 0;
                hdr.dwLoops = 0;
                hdr.lpNext = IntPtr.Zero;
                hdr.reserved = IntPtr.Zero;
                Marshal.StructureToPtr(hdr, s.HeaderPtr, false);

                int prep = NativeMethods.waveOutPrepareHeader(hWaveOut, s.HeaderPtr, hdrSize);
                if (prep == 0) s.Prepared = true;
                else PrepareError = prep;
                slots[i] = s;
            }
        }

        private void ReclaimFinished()
        {
            if (slots == null) return;
            for (int i = 0; i < BufferCount; i++)
            {
                BufferSlot s = slots[i];
                if (s.Submitted)
                {
                    int flags = Marshal.ReadInt32(s.HeaderPtr, flagsOffset);
                    if ((flags & WHDR_DONE) != 0) s.Submitted = false;
                }
            }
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
                if (stagingPos >= staging.Length)
                {
                    stagingPos = 0;
                    SubmitStagingLocked(dropIfFull);
                }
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
                    Monitor.Exit(audioLock);
                    Thread.Sleep(2);
                    Monitor.Enter(audioLock);
                    if (disposed) return;
                    ReclaimFinished();
                    target = FindFreeSlot();
                }
                if (target == null) return;
            }

            Buffer.BlockCopy(staging, 0, target.Data, 0, staging.Length * 2);
            int wr = NativeMethods.waveOutWrite(hWaveOut, target.HeaderPtr, hdrSize);
            if (wr == 0) { target.Submitted = true; BuffersSent++; }
            else WriteError = wr;
        }

        private BufferSlot FindFreeSlot()
        {
            for (int i = 0; i < BufferCount; i++)
            {
                int idx = (writeCursor + i) % BufferCount;
                if (slots[idx].Prepared && !slots[idx].Submitted)
                {
                    writeCursor = (idx + 1) % BufferCount;
                    return slots[idx];
                }
            }
            return null;
        }

        public void PlayTestTone()
        {
            if (!IsAvailable || disposed) return;
            int totalSamples = (int)(SampleRate * 0.35);
            for (int i = 0; i < totalSamples; i++)
            {
                double env = 1.0;
                if (i < 400) env = i / 400.0;
                else if (i > totalSamples - 1200) env = (totalSamples - i) / 1200.0;
                short s = (short)(Math.Sin(2.0 * Math.PI * 440.0 * i / SampleRate) * 14000.0 * env);
                PushSample(s, s, false);
            }
        }

        public void FlushSilence()
        {
            lock (audioLock)
            {
                stagingPos = 0;
                Array.Clear(staging, 0, staging.Length);
            }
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

    // APU completa de Game Boy DMG
    public class Apu
    {
        public const double BaseCyclesPerSample = 4194304.0 / WaveOutPlayer.SampleRate;

        private static readonly byte[,] DutyTable = new byte[,]
        {
            { 0, 0, 0, 0, 0, 0, 0, 1 },
            { 1, 0, 0, 0, 0, 0, 0, 1 },
            { 1, 0, 0, 0, 0, 1, 1, 1 },
            { 0, 1, 1, 1, 1, 1, 1, 0 }
        };

        private static readonly int[] NoiseDivisors = new int[] { 8, 16, 32, 48, 64, 80, 96, 112 };

        private static readonly byte[] ReadMasks = new byte[]
        {
            0x80, 0x3F, 0x00, 0xFF, 0xBF,
            0xFF, 0x3F, 0x00, 0xFF, 0xBF,
            0x7F, 0xFF, 0x9F, 0xFF, 0xBF,
            0xFF, 0xFF, 0x00, 0x00, 0xBF,
            0x00, 0x00, 0x70
        };

        private byte[] regs = new byte[0x20];
        private byte[] waveRam = new byte[16];

        private bool power;
        private int fsCounter;
        private int fsStep;

        private bool ch1Enabled, ch1Dac, ch1LenEn;
        private int ch1Duty, ch1DutyPos, ch1Freq, ch1Timer, ch1Len;
        private int ch1Vol, ch1EnvInit, ch1EnvPeriod, ch1EnvTimer;
        private bool ch1EnvUp, ch1EnvRunning;
        private int ch1SweepPeriod, ch1SweepShift, ch1SweepTimer, ch1SweepShadow;
        private bool ch1SweepNeg, ch1SweepEnabled, ch1SweepNegUsed;

        private bool ch2Enabled, ch2Dac, ch2LenEn;
        private int ch2Duty, ch2DutyPos, ch2Freq, ch2Timer, ch2Len;
        private int ch2Vol, ch2EnvInit, ch2EnvPeriod, ch2EnvTimer;
        private bool ch2EnvUp, ch2EnvRunning;

        private bool ch3Enabled, ch3Dac, ch3LenEn;
        private int ch3Freq, ch3Timer, ch3Len, ch3VolCode, ch3WavePos;
        private byte ch3SampleByte;

        private bool ch4Enabled, ch4Dac, ch4LenEn;
        private int ch4Timer, ch4Len, ch4Shift, ch4DivCode;
        private bool ch4Width7;
        private ushort ch4Lfsr;
        private int ch4Vol, ch4EnvInit, ch4EnvPeriod, ch4EnvTimer;
        private bool ch4EnvUp, ch4EnvRunning;

        private int masterVolL, masterVolR;
        private byte panning;

        private double cyclesPerSample = BaseCyclesPerSample;
        private double sampleAccum;
        private float mixSumL, mixSumR;
        private int mixCount;
        private float hpfCapL, hpfCapR;

        public volatile bool Muted = false;
        public volatile float UserVolume = 0.75f;
        public volatile bool EnableCh1 = true;
        public volatile bool EnableCh2 = true;
        public volatile bool EnableCh3 = true;
        public volatile bool EnableCh4 = true;

        private WaveOutPlayer player;

        public Apu(WaveOutPlayer player)
        {
            this.player = player;
            Reset();
        }

        public void SetRateSkew(double skew) { cyclesPerSample = BaseCyclesPerSample * skew; }

        public void SaveState(BinaryWriter w)
        {
            w.Write(regs);
            w.Write(waveRam);
            w.Write(power); w.Write(fsCounter); w.Write(fsStep);

            w.Write(ch1Enabled); w.Write(ch1Dac); w.Write(ch1LenEn);
            w.Write(ch1Duty); w.Write(ch1DutyPos); w.Write(ch1Freq); w.Write(ch1Timer); w.Write(ch1Len);
            w.Write(ch1Vol); w.Write(ch1EnvInit); w.Write(ch1EnvPeriod); w.Write(ch1EnvTimer);
            w.Write(ch1EnvUp); w.Write(ch1EnvRunning);
            w.Write(ch1SweepPeriod); w.Write(ch1SweepShift); w.Write(ch1SweepTimer); w.Write(ch1SweepShadow);
            w.Write(ch1SweepNeg); w.Write(ch1SweepEnabled); w.Write(ch1SweepNegUsed);

            w.Write(ch2Enabled); w.Write(ch2Dac); w.Write(ch2LenEn);
            w.Write(ch2Duty); w.Write(ch2DutyPos); w.Write(ch2Freq); w.Write(ch2Timer); w.Write(ch2Len);
            w.Write(ch2Vol); w.Write(ch2EnvInit); w.Write(ch2EnvPeriod); w.Write(ch2EnvTimer);
            w.Write(ch2EnvUp); w.Write(ch2EnvRunning);

            w.Write(ch3Enabled); w.Write(ch3Dac); w.Write(ch3LenEn);
            w.Write(ch3Freq); w.Write(ch3Timer); w.Write(ch3Len); w.Write(ch3VolCode); w.Write(ch3WavePos);
            w.Write(ch3SampleByte);

            w.Write(ch4Enabled); w.Write(ch4Dac); w.Write(ch4LenEn);
            w.Write(ch4Timer); w.Write(ch4Len); w.Write(ch4Shift); w.Write(ch4DivCode);
            w.Write(ch4Width7); w.Write(ch4Lfsr);
            w.Write(ch4Vol); w.Write(ch4EnvInit); w.Write(ch4EnvPeriod); w.Write(ch4EnvTimer);
            w.Write(ch4EnvUp); w.Write(ch4EnvRunning);

            w.Write(masterVolL); w.Write(masterVolR); w.Write(panning);
        }

        public void LoadState(BinaryReader r)
        {
            byte[] rRegs = r.ReadBytes(regs.Length); Buffer.BlockCopy(rRegs, 0, regs, 0, regs.Length);
            byte[] rWave = r.ReadBytes(waveRam.Length); Buffer.BlockCopy(rWave, 0, waveRam, 0, waveRam.Length);
            power = r.ReadBoolean(); fsCounter = r.ReadInt32(); fsStep = r.ReadInt32();

            ch1Enabled = r.ReadBoolean(); ch1Dac = r.ReadBoolean(); ch1LenEn = r.ReadBoolean();
            ch1Duty = r.ReadInt32(); ch1DutyPos = r.ReadInt32(); ch1Freq = r.ReadInt32(); ch1Timer = r.ReadInt32(); ch1Len = r.ReadInt32();
            ch1Vol = r.ReadInt32(); ch1EnvInit = r.ReadInt32(); ch1EnvPeriod = r.ReadInt32(); ch1EnvTimer = r.ReadInt32();
            ch1EnvUp = r.ReadBoolean(); ch1EnvRunning = r.ReadBoolean();
            ch1SweepPeriod = r.ReadInt32(); ch1SweepShift = r.ReadInt32(); ch1SweepTimer = r.ReadInt32(); ch1SweepShadow = r.ReadInt32();
            ch1SweepNeg = r.ReadBoolean(); ch1SweepEnabled = r.ReadBoolean(); ch1SweepNegUsed = r.ReadBoolean();

            ch2Enabled = r.ReadBoolean(); ch2Dac = r.ReadBoolean(); ch2LenEn = r.ReadBoolean();
            ch2Duty = r.ReadInt32(); ch2DutyPos = r.ReadInt32(); ch2Freq = r.ReadInt32(); ch2Timer = r.ReadInt32(); ch2Len = r.ReadInt32();
            ch2Vol = r.ReadInt32(); ch2EnvInit = r.ReadInt32(); ch2EnvPeriod = r.ReadInt32(); ch2EnvTimer = r.ReadInt32();
            ch2EnvUp = r.ReadBoolean(); ch2EnvRunning = r.ReadBoolean();

            ch3Enabled = r.ReadBoolean(); ch3Dac = r.ReadBoolean(); ch3LenEn = r.ReadBoolean();
            ch3Freq = r.ReadInt32(); ch3Timer = r.ReadInt32(); ch3Len = r.ReadInt32(); ch3VolCode = r.ReadInt32(); ch3WavePos = r.ReadInt32();
            ch3SampleByte = r.ReadByte();

            ch4Enabled = r.ReadBoolean(); ch4Dac = r.ReadBoolean(); ch4LenEn = r.ReadBoolean();
            ch4Timer = r.ReadInt32(); ch4Len = r.ReadInt32(); ch4Shift = r.ReadInt32(); ch4DivCode = r.ReadInt32();
            ch4Width7 = r.ReadBoolean(); ch4Lfsr = r.ReadUInt16();
            ch4Vol = r.ReadInt32(); ch4EnvInit = r.ReadInt32(); ch4EnvPeriod = r.ReadInt32(); ch4EnvTimer = r.ReadInt32();
            ch4EnvUp = r.ReadBoolean(); ch4EnvRunning = r.ReadBoolean();

            masterVolL = r.ReadInt32(); masterVolR = r.ReadInt32(); panning = r.ReadByte();

            sampleAccum = 0.0; mixSumL = 0f; mixSumR = 0f; mixCount = 0;
            hpfCapL = 0f; hpfCapR = 0f;
            if (player != null) player.FlushSilence();
        }

        public string GetDiagnosticText()
        {
            return string.Format(
                "waveOut:\n" +
                "  Dispositius detectats : {0}\n" +
                "  OpenError             : {1}\n" +
                "  PrepareError          : {2}\n" +
                "  WriteError            : {3}\n" +
                "  Buffers enviats       : {4}\n" +
                "  Buffers en cua        : {5}\n" +
                "  Pic PCM recent        : {6} / 32767\n\n" +
                "APU Game Boy:\n" +
                "  NR52 (Power)          : {7}\n" +
                "  NR50 (Vol L / R)      : {8} / {9}\n" +
                "  NR51 (Panning)        : 0x{10:X2}\n" +
                "  Canals actius         : CH1={11} CH2={12} CH3={13} CH4={14}",
                player != null ? player.DeviceCount : 0,
                player != null ? player.OpenError : -1,
                player != null ? player.PrepareError : -1,
                player != null ? player.WriteError : -1,
                player != null ? player.BuffersSent : 0,
                player != null ? player.GetQueuedCount() : 0,
                player != null ? player.RecentPeak : 0,
                power ? "ON" : "OFF",
                masterVolL, masterVolR, panning,
                ch1Enabled ? "ON" : "off",
                ch2Enabled ? "ON" : "off",
                ch3Enabled ? "ON" : "off",
                ch4Enabled ? "ON" : "off"
            );
        }

        public void Reset()
        {
            Array.Clear(regs, 0, regs.Length);
            for (int i = 0; i < 16; i++) waveRam[i] = (byte)((i & 1) == 0 ? 0x00 : 0xFF);

            DisableAllChannels();
            power = true;
            fsCounter = 0;
            fsStep = 0;

            WriteReg(0xFF26, 0x80);
            WriteReg(0xFF10, 0x80); WriteReg(0xFF11, 0xBF); WriteReg(0xFF12, 0xF3); WriteReg(0xFF14, 0xBF);
            WriteReg(0xFF16, 0x3F); WriteReg(0xFF17, 0x00); WriteReg(0xFF19, 0xBF);
            WriteReg(0xFF1A, 0x7F); WriteReg(0xFF1B, 0xFF); WriteReg(0xFF1C, 0x9F); WriteReg(0xFF1E, 0xBF);
            WriteReg(0xFF20, 0xFF); WriteReg(0xFF21, 0x00); WriteReg(0xFF22, 0x00); WriteReg(0xFF23, 0xBF);
            WriteReg(0xFF24, 0x77); WriteReg(0xFF25, 0xF3);

            ch1Enabled = ch2Enabled = ch3Enabled = ch4Enabled = false;
            sampleAccum = 0.0; mixSumL = 0f; mixSumR = 0f; mixCount = 0; hpfCapL = 0f; hpfCapR = 0f;
        }

        private void DisableAllChannels()
        {
            ch1Enabled = ch1Dac = ch1LenEn = false;
            ch1Duty = ch1DutyPos = ch1Freq = ch1Timer = ch1Len = 0;
            ch1Vol = ch1EnvInit = ch1EnvPeriod = ch1EnvTimer = 0;
            ch1EnvUp = ch1EnvRunning = false;
            ch1SweepPeriod = ch1SweepShift = ch1SweepTimer = ch1SweepShadow = 0;
            ch1SweepNeg = ch1SweepEnabled = ch1SweepNegUsed = false;

            ch2Enabled = ch2Dac = ch2LenEn = false;
            ch2Duty = ch2DutyPos = ch2Freq = ch2Timer = ch2Len = 0;
            ch2Vol = ch2EnvInit = ch2EnvPeriod = ch2EnvTimer = 0;
            ch2EnvUp = ch2EnvRunning = false;

            ch3Enabled = ch3Dac = ch3LenEn = false;
            ch3Freq = ch3Timer = ch3Len = ch3VolCode = ch3WavePos = 0;
            ch3SampleByte = 0;

            ch4Enabled = ch4Dac = ch4LenEn = false;
            ch4Timer = ch4Len = ch4Shift = ch4DivCode = 0;
            ch4Width7 = false; ch4Lfsr = 0x7FFF;
            ch4Vol = ch4EnvInit = ch4EnvPeriod = ch4EnvTimer = 0;
            ch4EnvUp = ch4EnvRunning = false;

            masterVolL = 0; masterVolR = 0; panning = 0;
        }

        public byte ReadReg(ushort addr)
        {
            if (addr >= 0xFF30 && addr <= 0xFF3F) return waveRam[addr - 0xFF30];
            int idx = addr - 0xFF10;
            if (idx < 0 || idx > 0x16) return 0xFF;

            if (addr == 0xFF26)
            {
                byte st = (byte)(power ? 0x80 : 0x00);
                if (ch1Enabled) st |= 0x01;
                if (ch2Enabled) st |= 0x02;
                if (ch3Enabled) st |= 0x04;
                if (ch4Enabled) st |= 0x08;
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
                power = nextPower;
                return;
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
                    ch1SweepNeg = newNeg;
                    ch1SweepShift = val & 7;
                    break;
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
            ch1Enabled = ch1Dac;
            if (ch1Len == 0) ch1Len = 64;
            ch1Timer = (2048 - ch1Freq) * 4;
            ch1Vol = ch1EnvInit;
            ch1EnvTimer = (ch1EnvPeriod == 0) ? 8 : ch1EnvPeriod;
            ch1EnvRunning = true;
            ch1SweepShadow = ch1Freq;
            ch1SweepTimer = (ch1SweepPeriod == 0) ? 8 : ch1SweepPeriod;
            ch1SweepEnabled = (ch1SweepPeriod != 0 || ch1SweepShift != 0);
            ch1SweepNegUsed = false;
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
            ch2Enabled = ch2Dac;
            if (ch2Len == 0) ch2Len = 64;
            ch2Timer = (2048 - ch2Freq) * 4;
            ch2Vol = ch2EnvInit;
            ch2EnvTimer = (ch2EnvPeriod == 0) ? 8 : ch2EnvPeriod;
            ch2EnvRunning = true;
        }

        private void TriggerCh3()
        {
            ch3Enabled = ch3Dac;
            if (ch3Len == 0) ch3Len = 256;
            ch3Timer = (2048 - ch3Freq) * 2;
            ch3WavePos = 0;
            ch3SampleByte = waveRam[0];
        }

        private void TriggerCh4()
        {
            ch4Enabled = ch4Dac;
            if (ch4Len == 0) ch4Len = 64;
            ch4Timer = NoiseDivisors[ch4DivCode] << ch4Shift;
            ch4Lfsr = 0x7FFF;
            ch4Vol = ch4EnvInit;
            ch4EnvTimer = (ch4EnvPeriod == 0) ? 8 : ch4EnvPeriod;
            ch4EnvRunning = true;
        }

        private void StepFrameSequencer()
        {
            if ((fsStep & 1) == 0)
            {
                if (ch1LenEn && ch1Len > 0) { ch1Len--; if (ch1Len == 0) ch1Enabled = false; }
                if (ch2LenEn && ch2Len > 0) { ch2Len--; if (ch2Len == 0) ch2Enabled = false; }
                if (ch3LenEn && ch3Len > 0) { ch3Len--; if (ch3Len == 0) ch3Enabled = false; }
                if (ch4LenEn && ch4Len > 0) { ch4Len--; if (ch4Len == 0) ch4Enabled = false; }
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
                            ch1SweepShadow = nf;
                            ch1Freq = nf;
                            regs[3] = (byte)(nf & 0xFF);
                            regs[4] = (byte)((regs[4] & 0xF8) | ((nf >> 8) & 7));
                            if (CalcSweepFreq() > 2047) ch1Enabled = false;
                        }
                        else if (nf > 2047) ch1Enabled = false;
                    }
                }
            }

            if (fsStep == 7)
            {
                if (ch1EnvPeriod > 0 && ch1EnvRunning && --ch1EnvTimer <= 0)
                {
                    ch1EnvTimer = ch1EnvPeriod;
                    if (ch1EnvUp && ch1Vol < 15) ch1Vol++; else if (!ch1EnvUp && ch1Vol > 0) ch1Vol--; else ch1EnvRunning = false;
                }
                if (ch2EnvPeriod > 0 && ch2EnvRunning && --ch2EnvTimer <= 0)
                {
                    ch2EnvTimer = ch2EnvPeriod;
                    if (ch2EnvUp && ch2Vol < 15) ch2Vol++; else if (!ch2EnvUp && ch2Vol > 0) ch2Vol--; else ch2EnvRunning = false;
                }
                if (ch4EnvPeriod > 0 && ch4EnvRunning && --ch4EnvTimer <= 0)
                {
                    ch4EnvTimer = ch4EnvPeriod;
                    if (ch4EnvUp && ch4Vol < 15) ch4Vol++; else if (!ch4EnvUp && ch4Vol > 0) ch4Vol--; else ch4EnvRunning = false;
                }
            }

            fsStep = (fsStep + 1) & 7;
        }

        public void Step(int cycles, bool dropAudioIfFull)
        {
            while (cycles > 0)
            {
                int step = (cycles >= 4) ? 4 : cycles;
                cycles -= step;

                if (power)
                {
                    fsCounter += step;
                    if (fsCounter >= 8192) { fsCounter -= 8192; StepFrameSequencer(); }

                    if (ch1Enabled)
                    {
                        ch1Timer -= step;
                        while (ch1Timer <= 0) { ch1Timer += (2048 - ch1Freq) * 4; ch1DutyPos = (ch1DutyPos + 1) & 7; }
                    }
                    if (ch2Enabled)
                    {
                        ch2Timer -= step;
                        while (ch2Timer <= 0) { ch2Timer += (2048 - ch2Freq) * 4; ch2DutyPos = (ch2DutyPos + 1) & 7; }
                    }
                    if (ch3Enabled)
                    {
                        ch3Timer -= step;
                        while (ch3Timer <= 0)
                        {
                            int p = (2048 - ch3Freq) * 2;
                            ch3Timer += (p > 0) ? p : 2;
                            ch3WavePos = (ch3WavePos + 1) & 31;
                            ch3SampleByte = waveRam[ch3WavePos >> 1];
                        }
                    }
                    if (ch4Enabled && ch4Shift < 14)
                    {
                        ch4Timer -= step;
                        while (ch4Timer <= 0)
                        {
                            int p = NoiseDivisors[ch4DivCode] << ch4Shift;
                            ch4Timer += (p > 0) ? p : 8;
                            int xorBit = (ch4Lfsr & 1) ^ ((ch4Lfsr >> 1) & 1);
                            ch4Lfsr = (ushort)((ch4Lfsr >> 1) | (xorBit << 14));
                            if (ch4Width7) ch4Lfsr = (ushort)((ch4Lfsr & ~(1 << 6)) | (xorBit << 6));
                        }
                    }

                    float c1 = 0f, c2 = 0f, c3 = 0f, c4 = 0f;
                    if (ch1Dac && EnableCh1) { int s = (ch1Enabled && DutyTable[ch1Duty, ch1DutyPos] != 0) ? ch1Vol : 0; c1 = (s / 7.5f) - 1.0f; }
                    if (ch2Dac && EnableCh2) { int s = (ch2Enabled && DutyTable[ch2Duty, ch2DutyPos] != 0) ? ch2Vol : 0; c2 = (s / 7.5f) - 1.0f; }
                    if (ch3Dac && EnableCh3)
                    {
                        int s = 0;
                        if (ch3Enabled && ch3VolCode != 0)
                        {
                            int nib = ((ch3WavePos & 1) == 0) ? (ch3SampleByte >> 4) : (ch3SampleByte & 0x0F);
                            if (ch3VolCode == 1) s = nib; else if (ch3VolCode == 2) s = nib >> 1; else s = nib >> 2;
                        }
                        c3 = (s / 7.5f) - 1.0f;
                    }
                    if (ch4Dac && EnableCh4) { int s = (ch4Enabled && (ch4Lfsr & 1) == 0) ? ch4Vol : 0; c4 = (s / 7.5f) - 1.0f; }

                    float left = 0f, right = 0f;
                    if ((panning & 0x10) != 0) left += c1;
                    if ((panning & 0x20) != 0) left += c2;
                    if ((panning & 0x40) != 0) left += c3;
                    if ((panning & 0x80) != 0) left += c4;

                    if ((panning & 0x01) != 0) right += c1;
                    if ((panning & 0x02) != 0) right += c2;
                    if ((panning & 0x04) != 0) right += c3;
                    if ((panning & 0x08) != 0) right += c4;

                    mixSumL += left * ((masterVolL + 1) / 32.0f);
                    mixSumR += right * ((masterVolR + 1) / 32.0f);
                }

                mixCount++;
                sampleAccum += step;

                if (sampleAccum >= cyclesPerSample)
                {
                    sampleAccum -= cyclesPerSample;
                    float inL = (mixCount > 0) ? (mixSumL / mixCount) : 0f;
                    float inR = (mixCount > 0) ? (mixSumR / mixCount) : 0f;
                    mixSumL = 0f; mixSumR = 0f; mixCount = 0;

                    float outL = inL - hpfCapL; hpfCapL = inL - outL * 0.996f;
                    float outR = inR - hpfCapR; hpfCapR = inR - outR * 0.996f;

                    short sL = 0, sR = 0;
                    if (!Muted && player != null && player.IsAvailable)
                    {
                        float gain = UserVolume * 28000.0f;
                        int iL = (int)(outL * gain);
                        int iR = (int)(outR * gain);
                        if (iL > 32767) iL = 32767; else if (iL < -32767) iL = -32767;
                        if (iR > 32767) iR = 32767; else if (iR < -32767) iR = -32767;
                        sL = (short)iL; sR = (short)iR;
                    }

                    if (player != null && player.IsAvailable) player.PushSample(sL, sR, dropAudioIfFull);
                }
            }
        }
    }

    public class Emulator
    {
        private readonly object emuLock = new object();
        private readonly object frameLock = new object();
        private readonly object keyLock = new object();

        public readonly Apu Audio;

        private byte A, F, B, C, D, E, H, L;
        private ushort SP, PC;
        private bool ime;
        private bool eiPending;
        private bool halted;

        private byte[] rom = new byte[0x8000];
        private uint romHash = 0;
        private byte[] vram = new byte[0x2000];
        private byte[] eram = new byte[0x2000];
        private byte[] wram = new byte[0x2000];
        private byte[] oam = new byte[0xA0];
        private byte[] hram = new byte[0x7F];
        private byte[] io = new byte[0x80];
        private byte ie;
        private byte ifReg;

        private int mbcType; // 0=NONE, 1=MBC1, 2=MBC2, 3=MBC3, 5=MBC5
        private int romBanks = 2;
        private int ramBanks = 0;
        private bool hasBattery;
        private bool ramEnabled;
        private int romBank = 1;
        private int ramBank = 0;
        private int mbcMode = 0;

        // Seguiment de RAM modificada per auto-desat .sav en calent
        private bool ramDirty = false;
        private int lastRamWriteTick = 0;

        private int divCounter;
        private int timaCounter;
        private byte tima, tma, tac;

        // Joypad: teclat + XInput combinats (actiu a nivell baix)
        private byte joySelect = 0x30;
        private byte joyDir = 0x0F;
        private byte joyBtn = 0x0F;
        private byte kbDir = 0x0F;
        private byte kbBtn = 0x0F;
        private byte padDir = 0x0F;
        private byte padBtn = 0x0F;
        private byte lastCombinedDir = 0x0F;
        private byte lastCombinedBtn = 0x0F;
        private bool pendingJoyIrq = false;

        private byte lcdc, stat, scy, scx, ly, lyc, bgp, obp0, obp1, wy, wx;
        private int ppuCycles;
        private int ppuMode;
        private int winLine;
        private bool prevStatIrq;
        private bool vblankReached;
        private int lcdOffFrames;
        private byte[] bgColorIdx = new byte[160];
        private bool[] spriteDrawn = new bool[160];
        private int[] lineSprites = new int[10];

        private int[] backBuffer = new int[160 * 144];
        private int[] frontBuffer = new int[160 * 144];
        private int[] prevFrontBuffer = new int[160 * 144];

        private int[] palette = new int[] {
            unchecked((int)0xFFE0F8D0),
            unchecked((int)0xFF88C070),
            unchecked((int)0xFF346856),
            unchecked((int)0xFF081820)
        };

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

        public Emulator(WaveOutPlayer audioPlayer)
        {
            Audio = new Apu(audioPlayer);
            RomTitle = "";
            MbcName = "NONE";
            ClearAllBuffers();
        }

        private static uint ComputeHash(byte[] data)
        {
            uint h = 2166136261u;
            for (int i = 0; i < data.Length; i++)
            {
                h ^= data[i];
                h *= 16777619u;
            }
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

                StringBuilder sb = new StringBuilder();
                for (int i = 0x0134; i <= 0x0142; i++)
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
                RomLoaded = true;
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

        // Retorna la RAM nomes si s'ha modificat i fa >= idleMs des de l'ultima escriptura
        public byte[] ConsumeDirtySaveRam(int idleMs)
        {
            lock (emuLock)
            {
                if (!hasBattery || ramBanks == 0 || !ramDirty) return null;
                int elapsed = unchecked(Environment.TickCount - lastRamWriteTick);
                if (elapsed < idleMs) return null;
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
                int len = Math.Min(saveData.Length, eram.Length);
                Buffer.BlockCopy(saveData, 0, eram, 0, len);
                ramDirty = false;
            }
        }

        // ================= SAVE STATES =================

        public byte[] SaveState()
        {
            lock (emuLock)
            {
                if (!RomLoaded) throw new InvalidOperationException("No hi ha cap ROM carregada.");

                using (MemoryStream ms = new MemoryStream())
                using (BinaryWriter w = new BinaryWriter(ms))
                {
                    w.Write((byte)'G'); w.Write((byte)'B'); w.Write((byte)'S'); w.Write((byte)'T');
                    w.Write((int)1);
                    w.Write(romHash);

                    w.Write(A); w.Write(F); w.Write(B); w.Write(C); w.Write(D); w.Write(E); w.Write(H); w.Write(L);
                    w.Write(SP); w.Write(PC);
                    w.Write(ime); w.Write(eiPending); w.Write(halted);

                    w.Write(vram);
                    w.Write(eram.Length);
                    w.Write(eram);
                    w.Write(wram);
                    w.Write(oam);
                    w.Write(hram);
                    w.Write(io);
                    w.Write(ie); w.Write(ifReg);

                    w.Write(ramEnabled); w.Write(romBank); w.Write(ramBank); w.Write(mbcMode);

                    w.Write(divCounter); w.Write(timaCounter); w.Write(tima); w.Write(tma); w.Write(tac);
                    w.Write(joySelect);

                    w.Write(lcdc); w.Write(stat); w.Write(scy); w.Write(scx); w.Write(ly); w.Write(lyc);
                    w.Write(bgp); w.Write(obp0); w.Write(obp1); w.Write(wy); w.Write(wx);
                    w.Write(ppuCycles); w.Write(ppuMode); w.Write(winLine); w.Write(prevStatIrq); w.Write(lcdOffFrames);

                    lock (frameLock)
                    {
                        for (int i = 0; i < frontBuffer.Length; i++) w.Write(frontBuffer[i]);
                    }

                    Audio.SaveState(w);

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
                if (!RomLoaded) throw new InvalidOperationException("No hi ha cap ROM carregada.");

                using (MemoryStream ms = new MemoryStream(data))
                using (BinaryReader r = new BinaryReader(ms))
                {
                    if (r.ReadByte() != 'G' || r.ReadByte() != 'B' || r.ReadByte() != 'S' || r.ReadByte() != 'T')
                        throw new InvalidDataException("Capcalera de Save State desconeguda.");

                    int ver = r.ReadInt32();
                    if (ver != 1)
                        throw new InvalidDataException("Versio de Save State no compatible.");

                    uint savedHash = r.ReadUInt32();
                    if (savedHash != romHash)
                        throw new InvalidOperationException("Aquest Save State pertany a una altra ROM.");

                    A = r.ReadByte(); F = r.ReadByte(); B = r.ReadByte(); C = r.ReadByte();
                    D = r.ReadByte(); E = r.ReadByte(); H = r.ReadByte(); L = r.ReadByte();
                    SP = r.ReadUInt16(); PC = r.ReadUInt16();
                    ime = r.ReadBoolean(); eiPending = r.ReadBoolean(); halted = r.ReadBoolean();

                    byte[] tmp;
                    tmp = r.ReadBytes(vram.Length); Buffer.BlockCopy(tmp, 0, vram, 0, vram.Length);
                    int eramLen = r.ReadInt32();
                    byte[] savedEram = r.ReadBytes(eramLen);
                    Array.Clear(eram, 0, eram.Length);
                    Buffer.BlockCopy(savedEram, 0, eram, 0, Math.Min(savedEram.Length, eram.Length));
                    tmp = r.ReadBytes(wram.Length); Buffer.BlockCopy(tmp, 0, wram, 0, wram.Length);
                    tmp = r.ReadBytes(oam.Length);  Buffer.BlockCopy(tmp, 0, oam, 0, oam.Length);
                    tmp = r.ReadBytes(hram.Length); Buffer.BlockCopy(tmp, 0, hram, 0, hram.Length);
                    tmp = r.ReadBytes(io.Length);   Buffer.BlockCopy(tmp, 0, io, 0, io.Length);
                    ie = r.ReadByte(); ifReg = r.ReadByte();

                    ramEnabled = r.ReadBoolean(); romBank = r.ReadInt32(); ramBank = r.ReadInt32(); mbcMode = r.ReadInt32();

                    divCounter = r.ReadInt32(); timaCounter = r.ReadInt32();
                    tima = r.ReadByte(); tma = r.ReadByte(); tac = r.ReadByte();
                    joySelect = r.ReadByte();

                    lcdc = r.ReadByte(); stat = r.ReadByte(); scy = r.ReadByte(); scx = r.ReadByte();
                    ly = r.ReadByte(); lyc = r.ReadByte();
                    bgp = r.ReadByte(); obp0 = r.ReadByte(); obp1 = r.ReadByte();
                    wy = r.ReadByte(); wx = r.ReadByte();
                    ppuCycles = r.ReadInt32(); ppuMode = r.ReadInt32(); winLine = r.ReadInt32();
                    prevStatIrq = r.ReadBoolean(); lcdOffFrames = r.ReadInt32();

                    lock (frameLock)
                    {
                        for (int i = 0; i < frontBuffer.Length; i++)
                        {
                            int px = r.ReadInt32();
                            frontBuffer[i] = px;
                            prevFrontBuffer[i] = px;
                            backBuffer[i] = px;
                        }
                    }

                    Audio.LoadState(r);

                    if (hasBattery) { ramDirty = true; lastRamWriteTick = Environment.TickCount; }
                }
            }
        }

        public void Reset() { lock (emuLock) { ResetInternal(); } }

        private void ResetInternal()
        {
            A = 0x01; F = 0xB0; B = 0x00; C = 0x13; D = 0x00; E = 0xD8; H = 0x01; L = 0x4D;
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

            joySelect = 0x30; joyDir = 0x0F; joyBtn = 0x0F;
            lock (keyLock)
            {
                kbDir = 0x0F; kbBtn = 0x0F; padDir = 0x0F; padBtn = 0x0F;
                lastCombinedDir = 0x0F; lastCombinedBtn = 0x0F;
                pendingJoyIrq = false;
            }

            lcdc = 0x91; stat = 0x00; scy = 0; scx = 0; ly = 0; lyc = 0;
            bgp = 0xFC; obp0 = 0xFF; obp1 = 0xFF; wy = 0; wx = 0;
            ppuCycles = 0; ppuMode = 2; winLine = 0; prevStatIrq = false;
            vblankReached = false; lcdOffFrames = 0;

            Audio.Reset();
            ClearAllBuffers();
        }

        private void ClearAllBuffers()
        {
            int c0 = palette[0];
            for (int i = 0; i < backBuffer.Length; i++) backBuffer[i] = c0;
            lock (frameLock)
            {
                for (int i = 0; i < frontBuffer.Length; i++) { frontBuffer[i] = c0; prevFrontBuffer[i] = c0; }
            }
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
                        int a = frontBuffer[i];
                        int b = prevFrontBuffer[i];
                        int avg = (((a ^ b) & 0x00FEFEFE) >> 1) + (a & b & 0x00FFFFFF);
                        dst[i] = unchecked((int)0xFF000000) | avg;
                    }
                }
            }
        }

        public void SetKey(int btn, bool pressed)
        {
            lock (keyLock)
            {
                if (btn < 4)
                {
                    byte mask = (byte)(1 << btn);
                    if (pressed) kbDir = (byte)(kbDir & ~mask);
                    else kbDir = (byte)(kbDir | mask);
                }
                else if (btn < 8)
                {
                    byte mask = (byte)(1 << (btn - 4));
                    if (pressed) kbBtn = (byte)(kbBtn & ~mask);
                    else kbBtn = (byte)(kbBtn | mask);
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
            {
                pendingJoyIrq = true;
            }
            lastCombinedDir = combDir;
            lastCombinedBtn = combBtn;
        }

        private void SyncInput()
        {
            lock (keyLock)
            {
                joyDir = lastCombinedDir;
                joyBtn = lastCombinedBtn;
                if (pendingJoyIrq)
                {
                    ifReg |= 0x10;
                    pendingJoyIrq = false;
                }
            }
        }

        public void RunFrame(bool dropAudioIfFull)
        {
            lock (emuLock)
            {
                if (!RomLoaded) return;
                SyncInput();
                vblankReached = false;
                int cycles = 0;

                if ((lcdc & 0x80) == 0)
                {
                    while (cycles < 70224)
                    {
                        int c = StepCpu();
                        UpdateTimers(c);
                        UpdatePpu(c);
                        Audio.Step(c, dropAudioIfFull);
                        cycles += c;
                        if (vblankReached) break;
                    }
                    if ((lcdc & 0x80) == 0)
                    {
                        lcdOffFrames++;
                        if (lcdOffFrames >= 3)
                        {
                            int c0 = palette[0];
                            for (int i = 0; i < backBuffer.Length; i++) backBuffer[i] = c0;
                            CommitFrame();
                        }
                    }
                }
                else
                {
                    lcdOffFrames = 0;
                    while (!vblankReached && cycles < 75000)
                    {
                        int c = StepCpu();
                        UpdateTimers(c);
                        UpdatePpu(c);
                        Audio.Step(c, dropAudioIfFull);
                        cycles += c;
                    }
                }
            }
        }

        // ================= MEMORY BUS =================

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
                int bank = (mbcType == 1) ? ((ramBank << 5) | romBank) : romBank;
                bank = bank % romBanks;
                int idx = bank * 0x4000 + (addr - 0x4000);
                return idx < rom.Length ? rom[idx] : (byte)0xFF;
            }
            if (addr < 0xA000) return vram[addr - 0x8000];
            if (addr < 0xC000)
            {
                if (!ramEnabled || ramBanks == 0) return 0xFF;
                if (mbcType == 2) return (byte)(0xF0 | (eram[addr & 0x01FF] & 0x0F));
                if (mbcType == 3 && ramBank >= 0x08) return 0x00;
                int rb = (mbcType == 1 && mbcMode == 0) ? 0 : (ramBank % ramBanks);
                return eram[rb * 0x2000 + (addr - 0xA000)];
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
            if (addr < 0x8000) { WriteMbc(addr, val); return; }
            if (addr < 0xA000) { vram[addr - 0x8000] = val; return; }
            if (addr < 0xC000)
            {
                if (!ramEnabled || ramBanks == 0) return;
                if (mbcType == 2)
                {
                    eram[addr & 0x01FF] = (byte)(val & 0x0F);
                    if (hasBattery) { ramDirty = true; lastRamWriteTick = Environment.TickCount; }
                    return;
                }
                if (mbcType == 3 && ramBank >= 0x08) return;
                int rb = (mbcType == 1 && mbcMode == 0) ? 0 : (ramBank % ramBanks);
                eram[rb * 0x2000 + (addr - 0xA000)] = val;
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
            else if (mbcType == 2)
            {
                if (addr < 0x4000)
                {
                    if ((addr & 0x0100) == 0) ramEnabled = ((val & 0x0F) == 0x0A);
                    else { int b = val & 0x0F; romBank = (b == 0) ? 1 : b; }
                }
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
                    SyncInput();
                    byte res = (byte)(0xC0 | joySelect | 0x0F);
                    if ((joySelect & 0x10) == 0) res &= (byte)(0xF0 | (joyDir & 0x0F));
                    if ((joySelect & 0x20) == 0) res &= (byte)(0xF0 | (joyBtn & 0x0F));
                    return res;
                case 0xFF04: return (byte)(divCounter >> 8);
                case 0xFF05: return tima;
                case 0xFF06: return tma;
                case 0xFF07: return (byte)(tac | 0xF8);
                case 0xFF0F: return (byte)(ifReg | 0xE0);
                case 0xFF40: return lcdc;
                case 0xFF41:
                    int mode = (lcdc & 0x80) != 0 ? (ppuMode & 3) : 0;
                    int coinc = (ly == lyc) ? 4 : 0;
                    return (byte)(0x80 | (stat & 0x78) | coinc | mode);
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

            switch (addr)
            {
                case 0xFF00: joySelect = (byte)(val & 0x30); break;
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

        private static readonly int[] TimerPeriods = { 1024, 16, 64, 256 };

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
                if (ppuCycles < 80) { if (ppuMode != 2) { ppuMode = 2; UpdateStatIrq(); } }
                else if (ppuCycles < 252) { if (ppuMode != 3) { ppuMode = 3; UpdateStatIrq(); } }
                else if (ppuCycles < 456) { if (ppuMode != 0) { ppuMode = 0; RenderScanline(); UpdateStatIrq(); } }
                else
                {
                    ppuCycles -= 456;
                    ly++;
                    if (ly == 144)
                    {
                        ppuMode = 1;
                        ifReg |= 0x01;
                        CommitFrame();
                        vblankReached = true;
                        UpdateStatIrq();
                    }
                    else { ppuMode = 2; UpdateStatIrq(); }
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
            int rowOffset = ly * 160;
            bool bgEnable = (lcdc & 0x01) != 0;
            bool unsignedData = (lcdc & 0x10) != 0;

            if (bgEnable)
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
                    byte lo = vram[tileAddr + fineY * 2];
                    byte hi = vram[tileAddr + fineY * 2 + 1];
                    int bit = 7 - (x & 7);
                    int colIdx = (((hi >> bit) & 1) << 1) | ((lo >> bit) & 1);
                    bgColorIdx[px] = (byte)colIdx;
                    backBuffer[rowOffset + px] = palette[(bgp >> (colIdx * 2)) & 3];
                }
            }
            else
            {
                int c0 = palette[0];
                for (int px = 0; px < 160; px++) { bgColorIdx[px] = 0; backBuffer[rowOffset + px] = c0; }
            }

            if (bgEnable && (lcdc & 0x20) != 0 && ly >= wy && wx <= 166)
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
                    byte lo = vram[tileAddr + fineY * 2];
                    byte hi = vram[tileAddr + fineY * 2 + 1];
                    int bit = 7 - (x & 7);
                    int colIdx = (((hi >> bit) & 1) << 1) | ((lo >> bit) & 1);
                    bgColorIdx[px] = (byte)colIdx;
                    backBuffer[rowOffset + px] = palette[(bgp >> (colIdx * 2)) & 3];
                }
                winLine++;
            }

            if ((lcdc & 0x02) != 0)
            {
                int spriteH = ((lcdc & 0x04) != 0) ? 16 : 8;
                int count = 0;

                for (int i = 0; i < 40 && count < 10; i++)
                {
                    int sy = oam[i * 4] - 16;
                    if (ly >= sy && ly < sy + spriteH) lineSprites[count++] = i;
                }

                for (int i = 1; i < count; i++)
                {
                    int key = lineSprites[i];
                    int keyX = oam[key * 4 + 1];
                    int j = i - 1;
                    while (j >= 0 && (oam[lineSprites[j] * 4 + 1] > keyX)) { lineSprites[j + 1] = lineSprites[j]; j--; }
                    lineSprites[j + 1] = key;
                }

                Array.Clear(spriteDrawn, 0, 160);

                for (int s = 0; s < count; s++)
                {
                    int idx = lineSprites[s] * 4;
                    int sy = oam[idx] - 16;
                    int sx = oam[idx + 1] - 8;
                    byte tile = oam[idx + 2];
                    byte attr = oam[idx + 3];

                    if (spriteH == 16) tile &= 0xFE;
                    int row = ly - sy;
                    if ((attr & 0x40) != 0) row = (spriteH - 1) - row;

                    int tileAddr = tile * 16 + row * 2;
                    byte lo = vram[tileAddr];
                    byte hi = vram[tileAddr + 1];
                    byte pal = ((attr & 0x10) != 0) ? obp1 : obp0;
                    bool xFlip = (attr & 0x20) != 0;
                    bool behindBg = (attr & 0x80) != 0;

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
                            backBuffer[rowOffset + px] = palette[(pal >> (colIdx * 2)) & 3];
                        }
                    }
                }
            }
        }

        // ================= CPU =================

        private byte NextByte() { return ReadByte(PC++); }
        private ushort NextWord() { byte lo = ReadByte(PC++); byte hi = ReadByte(PC++); return (ushort)((hi << 8) | lo); }
        private void Push(ushort val) { SP--; WriteByte(SP, (byte)(val >> 8)); SP--; WriteByte(SP, (byte)(val & 0xFF)); }
        private ushort Pop() { byte lo = ReadByte(SP++); byte hi = ReadByte(SP++); return (ushort)((hi << 8) | lo); }

        private byte GetReg8(int r)
        {
            switch (r)
            {
                case 0: return B; case 1: return C; case 2: return D; case 3: return E;
                case 4: return H; case 5: return L; case 6: return ReadByte(HL); default: return A;
            }
        }

        private void SetReg8(int r, byte v)
        {
            switch (r)
            {
                case 0: B = v; break; case 1: C = v; break; case 2: D = v; break; case 3: E = v; break;
                case 4: H = v; break; case 5: L = v; break; case 6: WriteByte(HL, v); break; default: A = v; break;
            }
        }

        private byte Inc8(byte v) { byte res = (byte)(v + 1); FlagZ = (res == 0); FlagN = false; FlagH = ((v & 0x0F) + 1) > 0x0F; return res; }
        private byte Dec8(byte v) { byte res = (byte)(v - 1); FlagZ = (res == 0); FlagN = true; FlagH = (v & 0x0F) == 0; return res; }

        private void AddHL(ushort v)
        {
            int hl = HL; int res = hl + v;
            FlagN = false; FlagH = ((hl & 0x0FFF) + (v & 0x0FFF)) > 0x0FFF; FlagC = res > 0xFFFF;
            HL = (ushort)res;
        }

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

        private bool CheckCond(int cond)
        {
            switch (cond) { case 0: return !FlagZ; case 1: return FlagZ; case 2: return !FlagC; default: return FlagC; }
        }

        private int StepCpu()
        {
            byte pending = (byte)(ie & ifReg & 0x1F);
            if (halted) { if (pending != 0) halted = false; else return 4; }

            if (ime && pending != 0)
            {
                ime = false; eiPending = false;
                for (int i = 0; i < 5; i++)
                {
                    if ((pending & (1 << i)) != 0)
                    {
                        ifReg = (byte)(ifReg & ~(1 << i));
                        Push(PC);
                        PC = (ushort)(0x0040 + i * 8);
                        return 20;
                    }
                }
            }

            bool enableImeAfter = eiPending;
            eiPending = false;
            byte op = NextByte();
            int cycles = ExecOpcode(op);
            if (enableImeAfter) ime = true;
            return cycles;
        }

        private int ExecOpcode(byte op)
        {
            if (op >= 0x40 && op <= 0x7F)
            {
                if (op == 0x76) { halted = true; return 4; }
                int dst = (op >> 3) & 7; int src = op & 7;
                SetReg8(dst, GetReg8(src));
                return (dst == 6 || src == 6) ? 8 : 4;
            }
            if (op >= 0x80 && op <= 0xBF)
            {
                int src = op & 7;
                AluOp((op >> 3) & 7, GetReg8(src));
                return (src == 6) ? 8 : 4;
            }

            switch (op)
            {
                case 0x00: return 4;
                case 0x01: BC = NextWord(); return 12; case 0x11: DE = NextWord(); return 12;
                case 0x21: HL = NextWord(); return 12; case 0x31: SP = NextWord(); return 12;
                case 0x02: WriteByte(BC, A); return 8; case 0x12: WriteByte(DE, A); return 8;
                case 0x22: WriteByte(HL, A); HL++; return 8; case 0x32: WriteByte(HL, A); HL--; return 8;
                case 0x0A: A = ReadByte(BC); return 8; case 0x1A: A = ReadByte(DE); return 8;
                case 0x2A: A = ReadByte(HL); HL++; return 8; case 0x3A: A = ReadByte(HL); HL--; return 8;
                case 0x03: BC++; return 8; case 0x13: DE++; return 8; case 0x23: HL++; return 8; case 0x33: SP++; return 8;
                case 0x0B: BC--; return 8; case 0x1B: DE--; return 8; case 0x2B: HL--; return 8; case 0x3B: SP--; return 8;
                case 0x04: case 0x0C: case 0x14: case 0x1C: case 0x24: case 0x2C: case 0x34: case 0x3C:
                    { int r = (op >> 3) & 7; SetReg8(r, Inc8(GetReg8(r))); return (r == 6) ? 12 : 4; }
                case 0x05: case 0x0D: case 0x15: case 0x1D: case 0x25: case 0x2D: case 0x35: case 0x3D:
                    { int r = (op >> 3) & 7; SetReg8(r, Dec8(GetReg8(r))); return (r == 6) ? 12 : 4; }
                case 0x06: case 0x0E: case 0x16: case 0x1E: case 0x26: case 0x2E: case 0x36: case 0x3E:
                    { int r = (op >> 3) & 7; SetReg8(r, NextByte()); return (r == 6) ? 12 : 8; }
                case 0x07: { int c = (A >> 7) & 1; A = (byte)((A << 1) | c); FlagZ = false; FlagN = false; FlagH = false; FlagC = (c != 0); return 4; }
                case 0x0F: { int c = A & 1; A = (byte)((A >> 1) | (c << 7)); FlagZ = false; FlagN = false; FlagH = false; FlagC = (c != 0); return 4; }
                case 0x17: { int oldC = FlagC ? 1 : 0; int c = (A >> 7) & 1; A = (byte)((A << 1) | oldC); FlagZ = false; FlagN = false; FlagH = false; FlagC = (c != 0); return 4; }
                case 0x1F: { int oldC = FlagC ? 1 : 0; int c = A & 1; A = (byte)((A >> 1) | (oldC << 7)); FlagZ = false; FlagN = false; FlagH = false; FlagC = (c != 0); return 4; }
                case 0x08: { ushort a = NextWord(); WriteByte(a, (byte)(SP & 0xFF)); WriteByte((ushort)(a + 1), (byte)(SP >> 8)); return 20; }
                case 0x09: AddHL(BC); return 8; case 0x19: AddHL(DE); return 8; case 0x29: AddHL(HL); return 8; case 0x39: AddHL(SP); return 8;
                case 0x10: NextByte(); return 4;
                case 0x18: { sbyte off = (sbyte)NextByte(); PC = (ushort)(PC + off); return 12; }
                case 0x20: case 0x28: case 0x30: case 0x38:
                    { sbyte off = (sbyte)NextByte(); if (CheckCond((op >> 3) & 3)) { PC = (ushort)(PC + off); return 12; } return 8; }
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
                case 0xEA: WriteByte(NextWord(), A); return 16;
                case 0xFA: A = ReadByte(NextWord()); return 16;
                case 0xE8: { sbyte e = (sbyte)NextByte(); int u = e & 0xFF; FlagZ = false; FlagN = false; FlagH = ((SP & 0x0F) + (u & 0x0F)) > 0x0F; FlagC = ((SP & 0xFF) + u) > 0xFF; SP = (ushort)(SP + e); return 16; }
                case 0xF8: { sbyte e = (sbyte)NextByte(); int u = e & 0xFF; FlagZ = false; FlagN = false; FlagH = ((SP & 0x0F) + (u & 0x0F)) > 0x0F; FlagC = ((SP & 0xFF) + u) > 0xFF; HL = (ushort)(SP + e); return 12; }
                case 0xF9: SP = HL; return 8;
                case 0xF3: ime = false; eiPending = false; return 4;
                case 0xFB: eiPending = true; return 4;
                default: return 4;
            }
        }

        private int ExecCb(byte cb)
        {
            int r = cb & 7; int bit = (cb >> 3) & 7; int group = (cb >> 6) & 3;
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
                FlagZ = (res == 0); FlagN = false; FlagH = false;
                SetReg8(r, res);
                return (r == 6) ? 16 : 8;
            }
            if (group == 1) { FlagZ = ((v & (1 << bit)) == 0); FlagN = false; FlagH = true; return (r == 6) ? 12 : 8; }
            if (group == 2) { SetReg8(r, (byte)(v & ~(1 << bit))); return (r == 6) ? 16 : 8; }
            SetReg8(r, (byte)(v | (1 << bit))); return (r == 6) ? 16 : 8;
        }
    }

    public class GbCanvas : Panel
    {
        public readonly int[] Pixels = new int[160 * 144];
        private GCHandle pixelHandle;
        private Bitmap displayBitmap;

        public bool IntegerScale = true;
        public bool SmoothFilter = false;

        public GbCanvas()
        {
            this.SetStyle(
                ControlStyles.AllPaintingInWmPaint |
                ControlStyles.UserPaint |
                ControlStyles.OptimizedDoubleBuffer |
                ControlStyles.Opaque, true);
            this.UpdateStyles();
            this.BackColor = Color.Black;
            this.Dock = DockStyle.Fill;

            pixelHandle = GCHandle.Alloc(Pixels, GCHandleType.Pinned);
            displayBitmap = new Bitmap(160, 144, 160 * 4, PixelFormat.Format32bppRgb, pixelHandle.AddrOfPinnedObject());
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.Clear(Color.Black);

            int cw = this.ClientSize.Width;
            int ch = this.ClientSize.Height;
            if (cw <= 0 || ch <= 0 || displayBitmap == null) return;

            int dw, dh;
            if (IntegerScale && cw >= 160 && ch >= 144)
            {
                int s = Math.Min(cw / 160, ch / 144);
                if (s < 1) s = 1;
                dw = 160 * s; dh = 144 * s;
            }
            else
            {
                double s = Math.Min(cw / 160.0, ch / 144.0);
                dw = (int)Math.Round(160 * s); dh = (int)Math.Round(144 * s);
            }

            int dx = (cw - dw) / 2;
            int dy = (ch - dh) / 2;

            g.InterpolationMode = SmoothFilter ? InterpolationMode.HighQualityBilinear : InterpolationMode.NearestNeighbor;
            g.PixelOffsetMode = PixelOffsetMode.Half;
            g.CompositingMode = CompositingMode.SourceCopy;
            g.CompositingQuality = CompositingQuality.HighSpeed;

            g.DrawImage(displayBitmap, dx, dy, dw, dh);
        }

        protected override void OnResize(EventArgs e) { base.OnResize(e); this.Invalidate(); }

        protected override void Dispose(bool disposing)
        {
            if (disposing && displayBitmap != null) { displayBitmap.Dispose(); displayBitmap = null; }
            if (pixelHandle.IsAllocated) pixelHandle.Free();
            base.Dispose(disposing);
        }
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

        public volatile bool Paused = false;
        public volatile bool KeyboardTurbo = false;
        public volatile bool ActiveTurbo = false;
        public volatile bool VSync = true;
        public volatile bool FrameBlend = true;
        public volatile int CurrentFps = 0;

        public EmulatorRunner(Emulator emu, GbCanvas canvas, WaveOutPlayer audio, XInputReader gamepad)
        {
            this.emu = emu;
            this.canvas = canvas;
            this.audio = audio;
            this.Gamepad = gamepad;
        }

        public void Start()
        {
            if (running) return;
            running = true;
            thread = new Thread(Loop);
            thread.IsBackground = true;
            thread.Priority = ThreadPriority.AboveNormal;
            thread.Start();
        }

        public void Stop()
        {
            running = false;
            if (thread != null && thread.IsAlive) thread.Join(500);
        }

        public void ForceRepaint()
        {
            if (canvas.IsHandleCreated && !canvas.IsDisposed)
            {
                emu.CopyDisplayBuffer(canvas.Pixels, FrameBlend);
                canvas.Invalidate();
            }
        }

        private void RequestRepaint()
        {
            if (Interlocked.Exchange(ref paintPending, 1) == 0)
            {
                try
                {
                    if (canvas.IsHandleCreated && !canvas.IsDisposed) canvas.BeginInvoke((Action)DoPaint);
                    else Interlocked.Exchange(ref paintPending, 0);
                }
                catch { Interlocked.Exchange(ref paintPending, 0); }
            }
        }

        private void DoPaint()
        {
            Interlocked.Exchange(ref paintPending, 0);
            if (!canvas.IsDisposed)
            {
                emu.CopyDisplayBuffer(canvas.Pixels, FrameBlend);
                canvas.Invalidate();
                canvas.Update();
            }
        }

        private void Loop()
        {
            Stopwatch sw = Stopwatch.StartNew();
            const double FrameMs = 1000.0 / 59.7275;
            double nextFrameMs = sw.Elapsed.TotalMilliseconds;
            double fpsStartMs = nextFrameMs;
            int frames = 0;

            while (running)
            {
                byte pDir, pBtn;
                bool padTurbo = false;
                if (Gamepad != null)
                {
                    Gamepad.Poll(out pDir, out pBtn, out padTurbo);
                    emu.SetGamepadState(pDir, pBtn);
                }

                if (!emu.RomLoaded || Paused)
                {
                    if (audio != null) audio.FlushSilence();
                    ActiveTurbo = false;
                    Thread.Sleep(16);
                    nextFrameMs = sw.Elapsed.TotalMilliseconds;
                    CurrentFps = 0;
                    frames = 0;
                    fpsStartMs = nextFrameMs;
                    continue;
                }

                bool isTurbo = KeyboardTurbo || padTurbo;
                ActiveTurbo = isTurbo;

                if (isTurbo)
                {
                    emu.Audio.SetRateSkew(1.0);
                    emu.RunFrame(true);
                    emu.RunFrame(true);
                    emu.RunFrame(true);
                    frames += 3;
                    RequestRepaint();
                    if (VSync) NativeMethods.DwmFlush();
                    else Thread.Sleep(1);
                    nextFrameMs = sw.Elapsed.TotalMilliseconds;
                }
                else
                {
                    if (audio != null && audio.IsAvailable)
                    {
                        int q = audio.GetQueuedCount();
                        double skew = 1.0 + Math.Max(-0.015, Math.Min(0.015, (q - 2.5) * 0.0045));
                        emu.Audio.SetRateSkew(skew);
                    }

                    emu.RunFrame(false);
                    frames++;
                    RequestRepaint();

                    nextFrameMs += FrameMs;
                    double now = sw.Elapsed.TotalMilliseconds;

                    if (VSync)
                    {
                        while (running && (now = sw.Elapsed.TotalMilliseconds) < (nextFrameMs - 2.5))
                        {
                            if (NativeMethods.DwmFlush() != 0) { Thread.Sleep(1); break; }
                        }
                        now = sw.Elapsed.TotalMilliseconds;
                        if (Math.Abs(now - nextFrameMs) < 4.0) nextFrameMs = now;
                        else if (now - nextFrameMs > 50.0) nextFrameMs = now;
                    }
                    else
                    {
                        while (running && (now = sw.Elapsed.TotalMilliseconds) < (nextFrameMs - 1.5)) Thread.Sleep(1);
                        while (running && (now = sw.Elapsed.TotalMilliseconds) < nextFrameMs) Thread.SpinWait(50);
                        if (now - nextFrameMs > 50.0) nextFrameMs = now;
                    }
                }

                double elapsedFps = sw.Elapsed.TotalMilliseconds - fpsStartMs;
                if (elapsedFps >= 500.0)
                {
                    CurrentFps = (int)Math.Round(frames * 1000.0 / elapsedFps);
                    frames = 0;
                    fpsStartMs = sw.Elapsed.TotalMilliseconds;
                }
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

# --- Inicialitzacio DPI i rellotge ---
try { [GbDmgV5.NativeMethods]::SetProcessDPIAware() | Out-Null } catch {}
[System.Windows.Forms.Application]::EnableVisualStyles()
[GbDmgV5.NativeMethods]::timeBeginPeriod(1) | Out-Null

# --- Paletes de color (RGB 24-bit positius, 100% compatible amb PS 5.1 i 7+) ---
$palettes = @(
    @{ Name = "DMG Verd Classic"; Colors = @(0xE0F8D0, 0x88C070, 0x346856, 0x081820) },
    @{ Name = "Game Boy Pocket";  Colors = @(0xE0E0E0, 0xA8A8A8, 0x545454, 0x101010) },
    @{ Name = "LCD BGB";          Colors = @(0x9BBC0F, 0x8BAC0F, 0x306230, 0x0F380F) },
    @{ Name = "Blanc i Negre";    Colors = @(0xFFFFFF, 0xAAAAAA, 0x555555, 0x000000) }
)

$script:audio = New-Object GbDmgV5.WaveOutPlayer
$script:gamepad = New-Object GbDmgV5.XInputReader
$script:emu = New-Object GbDmgV5.Emulator($script:audio)
$script:canvas = New-Object GbDmgV5.GbCanvas
$script:runner = New-Object GbDmgV5.EmulatorRunner($script:emu, $script:canvas, $script:audio, $script:gamepad)
$script:currentRomPath = ""
$script:stateSlot = 1
$script:baseStatusText = "Arrossega una ROM .gb o ves a Arxiu -> Obrir ROM"
$script:toastUntil = [DateTime]::MinValue

function Show-StatusToast([string]$text, [int]$seconds = 2) {
    $statusLabel.Text = $text
    $script:toastUntil = [DateTime]::Now.AddSeconds($seconds)
}

function Set-GbPalette([int]$index) {
    $p = $palettes[$index].Colors
    $script:emu.SetPalette([int]$p[0], [int]$p[1], [int]$p[2], [int]$p[3])
    $script:runner.ForceRepaint()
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
        Show-StatusToast "Save State carregat del Slot $($script:stateSlot)" 2
    }
    catch {
        Show-StatusToast "Error carregant Slot $($script:stateSlot): $($_.Exception.Message)" 3
    }
}

function Select-StateSlot([int]$slot) {
    $script:stateSlot = $slot
    for ($i = 0; $i -lt $slotItems.Count; $i++) {
        $slotItems[$i].Checked = (($i + 1) -eq $slot)
    }
    $path = Get-StatePath $slot
    $exists = if ($path -and (Test-Path -LiteralPath $path)) { "ocupat" } else { "buit" }
    Show-StatusToast "Slot de Save State: $slot ($exists)" 2
}

function Load-GbRom([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return }
    Save-BatteryRam $false
    try {
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $script:emu.LoadRom($bytes)
        $script:currentRomPath = $path
        $savPath = [System.IO.Path]::ChangeExtension($path, ".sav")
        $savMsg = ""
        if ($script:emu.HasBattery -and (Test-Path -LiteralPath $savPath)) {
            $script:emu.LoadSaveRam([System.IO.File]::ReadAllBytes($savPath))
            $savMsg = " (.sav carregat)"
        }
        $script:runner.Paused = $false
        $form.Text = "Game Boy DMG - $($script:emu.RomTitle)"
        $script:baseStatusText = "$($script:emu.RomTitle) [$($script:emu.MbcName)]"
        if ($savMsg) { Show-StatusToast "$($script:baseStatusText)$savMsg" 3 }
        else { $statusLabel.Text = $script:baseStatusText }
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show("Error carregant la ROM:`n$($_.Exception.Message)", "Error", "OK", "Error") | Out-Null
    }
}

# --- Interficie WinForms ---
$form = New-Object System.Windows.Forms.Form
$form.Text = "Game Boy DMG - PowerShell"
$form.MinimumSize = New-Object System.Drawing.Size(340, 360)
$form.StartPosition = "CenterScreen"
$form.BackColor = [System.Drawing.Color]::Black
$form.KeyPreview = $true
$form.AllowDrop = $true

# Menu
$menuStrip = New-Object System.Windows.Forms.MenuStrip
$mFile = New-Object System.Windows.Forms.ToolStripMenuItem("&Arxiu")
$miOpen = New-Object System.Windows.Forms.ToolStripMenuItem("&Obrir ROM (.gb)...")
$miOpen.ShortcutKeys = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::O
$miSaveState = New-Object System.Windows.Forms.ToolStripMenuItem("Desar Save State (F9)")
$miLoadState = New-Object System.Windows.Forms.ToolStripMenuItem("Carregar Save State (F10)")
$mSlot = New-Object System.Windows.Forms.ToolStripMenuItem("Ranura Save State (1-5)")
$slotItems = @()
for ($s = 1; $s -le 5; $s++) {
    $si = New-Object System.Windows.Forms.ToolStripMenuItem("Slot $s")
    $si.Tag = $s
    $si.Checked = ($s -eq 1)
    $si.Add_Click({ param($sender, $e) Select-StateSlot $sender.Tag })
    $mSlot.DropDownItems.Add($si) | Out-Null
    $slotItems += $si
}
$miReset = New-Object System.Windows.Forms.ToolStripMenuItem("&Reiniciar (R)")
$miPause = New-Object System.Windows.Forms.ToolStripMenuItem("&Pausa (P)")
$miExit = New-Object System.Windows.Forms.ToolStripMenuItem("&Sortir")
$mFile.DropDownItems.AddRange(@(
    $miOpen,
    (New-Object System.Windows.Forms.ToolStripSeparator),
    $miSaveState, $miLoadState, $mSlot,
    (New-Object System.Windows.Forms.ToolStripSeparator),
    $miReset, $miPause,
    (New-Object System.Windows.Forms.ToolStripSeparator),
    $miExit
))

$mVideo = New-Object System.Windows.Forms.ToolStripMenuItem("&Video")
$miBlend = New-Object System.Windows.Forms.ToolStripMenuItem("LCD Ghosting / Anti-parpelleig (F5)")
$miBlend.Checked = $true
$miIntScale = New-Object System.Windows.Forms.ToolStripMenuItem("Escalat enter exacte 1x/2x/3x/4x (F6)")
$miIntScale.Checked = $true
$miVSync = New-Object System.Windows.Forms.ToolStripMenuItem("VSync amb DWM (F7)")
$miVSync.Checked = $true
$miSmooth = New-Object System.Windows.Forms.ToolStripMenuItem("Filtre suau bilineal (F8)")
$miSmooth.Checked = $false
$mVideo.DropDownItems.AddRange(@($miBlend, $miIntScale, $miVSync, $miSmooth))

$mAudio = New-Object System.Windows.Forms.ToolStripMenuItem("A&udio")
$miMute = New-Object System.Windows.Forms.ToolStripMenuItem("Silenciar (M)")
$miVolUp = New-Object System.Windows.Forms.ToolStripMenuItem("Pujar volum (+)")
$miVolDown = New-Object System.Windows.Forms.ToolStripMenuItem("Baixar volum (-)")
$miCh1 = New-Object System.Windows.Forms.ToolStripMenuItem("Canal 1: Pulse + Sweep"); $miCh1.Checked = $true
$miCh2 = New-Object System.Windows.Forms.ToolStripMenuItem("Canal 2: Pulse");         $miCh2.Checked = $true
$miCh3 = New-Object System.Windows.Forms.ToolStripMenuItem("Canal 3: Wave");          $miCh3.Checked = $true
$miCh4 = New-Object System.Windows.Forms.ToolStripMenuItem("Canal 4: Noise");         $miCh4.Checked = $true
$miTestTone = New-Object System.Windows.Forms.ToolStripMenuItem("Provar so (to 440 Hz)")
$miAudioDiag = New-Object System.Windows.Forms.ToolStripMenuItem("Diagnostic d'audio...")
$mAudio.DropDownItems.AddRange(@(
    $miMute, $miVolUp, $miVolDown,
    (New-Object System.Windows.Forms.ToolStripSeparator),
    $miCh1, $miCh2, $miCh3, $miCh4,
    (New-Object System.Windows.Forms.ToolStripSeparator),
    $miTestTone, $miAudioDiag
))

$mPal = New-Object System.Windows.Forms.ToolStripMenuItem("&Paleta")
for ($i = 0; $i -lt $palettes.Count; $i++) {
    $item = New-Object System.Windows.Forms.ToolStripMenuItem("$($palettes[$i].Name) (F$($i+1))")
    $item.Tag = $i
    $item.Add_Click({ param($s, $e) Set-GbPalette $s.Tag })
    $mPal.DropDownItems.Add($item) | Out-Null
}

$mCtrl = New-Object System.Windows.Forms.ToolStripMenuItem("&Controls")
$miSwapAB = New-Object System.Windows.Forms.ToolStripMenuItem("Comandament estil Nintendo (B=A, A=B)")
$miSwapAB.Checked = $false
$miHelp = New-Object System.Windows.Forms.ToolStripMenuItem("Veure controls i dreceres...")
$mCtrl.DropDownItems.AddRange(@($miSwapAB, (New-Object System.Windows.Forms.ToolStripSeparator), $miHelp))

$miSwapAB.Add_Click({
    $script:gamepad.SwapAB = -not $script:gamepad.SwapAB
    $miSwapAB.Checked = $script:gamepad.SwapAB
})

$miHelp.Add_Click({
    $msg = @"
Teclat:
  Creueta (D-Pad) : Fletxes o WASD
  Boto A / B      : Z, J  /  X, K
  Start / Select  : Enter / Shift o Backspace
  Turbo (x3)      : Mantenir Espai
  Pausa / Reset   : P / R

Comandament XInput (Xbox / compatible):
  Creueta         : D-Pad o Stick esquerre
  Boto A / B      : A, Y / B, X  (invertible al menu Controls)
  Start / Select  : Start / Back (View)
  Turbo (x3)      : Gatell dret (RT) o RB

Save States i Bateria:
  F9 / F10        : Desar / Carregar Save State
  1 - 5           : Triar ranura (.st1 - .st5)
  Partides (.sav) : Auto-desat i carrega automatica

Video i Audio:
  F1-F4 Paletes | F5 LCD | F6 Enter | F7 VSync | F8 Suau
  M Silenci     | + / - Volum
"@
    [System.Windows.Forms.MessageBox]::Show($msg, "Controls Game Boy DMG", "OK", "Information") | Out-Null
})

$menuStrip.Items.AddRange(@($mFile, $mVideo, $mAudio, $mPal, $mCtrl))
$form.MainMenuStrip = $menuStrip

# Barra d'estat (tema fosc amb alt contrast)
$statusStrip = New-Object System.Windows.Forms.StatusStrip
$statusStrip.BackColor = [System.Drawing.Color]::FromArgb(30, 30, 30)
$statusStrip.ForeColor = [System.Drawing.Color]::Gainsboro
$statusStrip.SizingGrip = $false

$statusLabel = New-Object System.Windows.Forms.ToolStripStatusLabel($script:baseStatusText)
$statusLabel.Spring = $true
$statusLabel.TextAlign = "MiddleLeft"
$statusLabel.ForeColor = [System.Drawing.Color]::Gainsboro

$fpsLabel = New-Object System.Windows.Forms.ToolStripStatusLabel("0 FPS")
$fpsLabel.ForeColor = [System.Drawing.Color]::White

$statusStrip.Items.AddRange(@($statusLabel, $fpsLabel))

$form.Controls.Add($script:canvas)
$form.Controls.Add($statusStrip)
$form.Controls.Add($menuStrip)

# Funcions de commutacio
function Toggle-Blend { $script:runner.FrameBlend = -not $script:runner.FrameBlend; $miBlend.Checked = $script:runner.FrameBlend; $script:runner.ForceRepaint() }
function Toggle-IntScale { $script:canvas.IntegerScale = -not $script:canvas.IntegerScale; $miIntScale.Checked = $script:canvas.IntegerScale; $script:canvas.Invalidate() }
function Toggle-VSync { $script:runner.VSync = -not $script:runner.VSync; $miVSync.Checked = $script:runner.VSync }
function Toggle-Smooth { $script:canvas.SmoothFilter = -not $script:canvas.SmoothFilter; $miSmooth.Checked = $script:canvas.SmoothFilter; $script:canvas.Invalidate() }
function Toggle-Mute { $script:emu.Audio.Muted = -not $script:emu.Audio.Muted; $miMute.Checked = $script:emu.Audio.Muted }
function Adjust-Volume([float]$delta) {
    $v = [Math]::Max(0.0, [Math]::Min(1.0, [Math]::Round($script:emu.Audio.UserVolume + $delta, 2)))
    $script:emu.Audio.UserVolume = [float]$v
    if ($v -gt 0 -and $script:emu.Audio.Muted) { $script:emu.Audio.Muted = $false; $miMute.Checked = $false }
}

$miBlend.Add_Click({ Toggle-Blend })
$miIntScale.Add_Click({ Toggle-IntScale })
$miVSync.Add_Click({ Toggle-VSync })
$miSmooth.Add_Click({ Toggle-Smooth })
$miMute.Add_Click({ Toggle-Mute })
$miVolUp.Add_Click({ Adjust-Volume 0.1 })
$miVolDown.Add_Click({ Adjust-Volume -0.1 })
$miCh1.Add_Click({ $script:emu.Audio.EnableCh1 = -not $script:emu.Audio.EnableCh1; $miCh1.Checked = $script:emu.Audio.EnableCh1 })
$miCh2.Add_Click({ $script:emu.Audio.EnableCh2 = -not $script:emu.Audio.EnableCh2; $miCh2.Checked = $script:emu.Audio.EnableCh2 })
$miCh3.Add_Click({ $script:emu.Audio.EnableCh3 = -not $script:emu.Audio.EnableCh3; $miCh3.Checked = $script:emu.Audio.EnableCh3 })
$miCh4.Add_Click({ $script:emu.Audio.EnableCh4 = -not $script:emu.Audio.EnableCh4; $miCh4.Checked = $script:emu.Audio.EnableCh4 })
$miTestTone.Add_Click({ $script:audio.PlayTestTone() })
$miAudioDiag.Add_Click({
    [System.Windows.Forms.MessageBox]::Show($script:emu.Audio.GetDiagnosticText(), "Diagnostic d'audio", "OK", "Information") | Out-Null
})

$miOpen.Add_Click({
    $ofd = New-Object System.Windows.Forms.OpenFileDialog
    $ofd.Filter = "Game Boy ROMs (*.gb;*.gbc)|*.gb;*.gbc|Tots els fitxers (*.*)|*.*"
    if ($ofd.ShowDialog() -eq "OK") { Load-GbRom $ofd.FileName }
})
$miSaveState.Add_Click({ Save-CurrentState })
$miLoadState.Add_Click({ Load-CurrentState })
$miReset.Add_Click({ if ($script:emu.RomLoaded) { $script:emu.Reset() } })
$miPause.Add_Click({ $script:runner.Paused = -not $script:runner.Paused })
$miExit.Add_Click({ $form.Close() })

$form.Add_DragEnter({
    param($s, $e)
    if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) { $e.Effect = [System.Windows.Forms.DragDropEffects]::Copy }
})
$form.Add_DragDrop({
    param($s, $e)
    $files = $e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)
    if ($files.Length -gt 0) { Load-GbRom $files[0] }
})

$keyMap = @{
    [System.Windows.Forms.Keys]::Right    = 0
    [System.Windows.Forms.Keys]::D        = 0
    [System.Windows.Forms.Keys]::Left     = 1
    [System.Windows.Forms.Keys]::A        = 1
    [System.Windows.Forms.Keys]::Up       = 2
    [System.Windows.Forms.Keys]::W        = 2
    [System.Windows.Forms.Keys]::Down     = 3
    [System.Windows.Forms.Keys]::S        = 3
    [System.Windows.Forms.Keys]::Z        = 4
    [System.Windows.Forms.Keys]::J        = 4
    [System.Windows.Forms.Keys]::X        = 5
    [System.Windows.Forms.Keys]::K        = 5
    [System.Windows.Forms.Keys]::Back     = 6
    [System.Windows.Forms.Keys]::ShiftKey = 6
    [System.Windows.Forms.Keys]::Return   = 7
}

$form.Add_KeyDown({
    param($s, $e)
    if ($keyMap.ContainsKey($e.KeyCode)) {
        $script:emu.SetKey($keyMap[$e.KeyCode], $true)
        $e.SuppressKeyPress = $true
        return
    }
    switch ($e.KeyCode) {
        ([System.Windows.Forms.Keys]::Space)    { $script:runner.KeyboardTurbo = $true; $e.SuppressKeyPress = $true }
        ([System.Windows.Forms.Keys]::P)        { $script:runner.Paused = -not $script:runner.Paused }
        ([System.Windows.Forms.Keys]::R)        { if ($script:emu.RomLoaded) { $script:emu.Reset() } }
        ([System.Windows.Forms.Keys]::M)        { Toggle-Mute }
        ([System.Windows.Forms.Keys]::Add)      { Adjust-Volume 0.1 }
        ([System.Windows.Forms.Keys]::Oemplus)  { Adjust-Volume 0.1 }
        ([System.Windows.Forms.Keys]::Subtract) { Adjust-Volume -0.1 }
        ([System.Windows.Forms.Keys]::OemMinus) { Adjust-Volume -0.1 }
        ([System.Windows.Forms.Keys]::F1)       { Set-GbPalette 0 }
        ([System.Windows.Forms.Keys]::F2)       { Set-GbPalette 1 }
        ([System.Windows.Forms.Keys]::F3)       { Set-GbPalette 2 }
        ([System.Windows.Forms.Keys]::F4)       { Set-GbPalette 3 }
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

$form.Add_KeyUp({
    param($s, $e)
    if ($keyMap.ContainsKey($e.KeyCode)) {
        $script:emu.SetKey($keyMap[$e.KeyCode], $false)
        $e.SuppressKeyPress = $true
        return
    }
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Space) {
        $script:runner.KeyboardTurbo = $false
        $e.SuppressKeyPress = $true
    }
})

$uiTimer = New-Object System.Windows.Forms.Timer
$uiTimer.Interval = 500
$uiTimer.Add_Tick({
    # Auto-desat de RAM amb bateria (.sav) en calent
    Save-BatteryRam $true

    # Restaura el text base de la barra d'estat quan caduca el missatge temporal
    if ($script:toastUntil -ne [DateTime]::MinValue -and [DateTime]::Now -ge $script:toastUntil) {
        $script:toastUntil = [DateTime]::MinValue
        $statusLabel.Text = $script:baseStatusText
    }

    $tag = if ($script:runner.Paused) { " [PAUSA]" } elseif ($script:runner.ActiveTurbo) { " [TURBO]" } else { "" }
    $volPct = [int][Math]::Round($script:emu.Audio.UserVolume * 100)
    $pk = $script:audio.RecentPeak
    $script:audio.RecentPeak = 0

    if (-not $script:audio.IsAvailable) {
        $volStr = "AudioErr(O:$($script:audio.OpenError) P:$($script:audio.PrepareError))"
    }
    elseif ($script:audio.WriteError -ne 0) {
        $volStr = "WriteErr:$($script:audio.WriteError)"
    }
    elseif ($script:emu.Audio.Muted) {
        $volStr = "MUTE"
    }
    else {
        $sig = if ($pk -gt 50) { " [SO]" } else { "" }
        $volStr = "Vol $volPct%$sig"
    }

    $padStr = if ($script:gamepad.Connected) { "  |  Pad$($script:gamepad.ConnectedIndex + 1)" } else { "" }
    $fpsLabel.Text = "$($script:runner.CurrentFps) FPS$tag  |  S$($script:stateSlot)  |  $volStr$padStr"
})

$form.Add_Shown({
    $form.ClientSize = New-Object System.Drawing.Size(640, (576 + $menuStrip.Height + $statusStrip.Height))
    $script:runner.ForceRepaint()
    if ($RomPath) { Load-GbRom $RomPath }
    $script:runner.Start()
    $uiTimer.Start()
})

$form.Add_FormClosing({
    $uiTimer.Stop()
    $script:runner.Stop()
    Save-BatteryRam $false
})

$form.Add_FormClosed({
    $script:audio.Dispose()
    $script:canvas.Dispose()
    [GbDmgV5.NativeMethods]::timeEndPeriod(1) | Out-Null
})

[void]$form.ShowDialog()
