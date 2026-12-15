// core/AudioAndInput.cs - GbCgbV9Dev
// XInputReader (1.4/1.3/9.1.0), WaveOutPlayer (winmm.dll) i Apu (4 canals + Scope)
// Codi creat per Gemini
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;

namespace GbCgbV9Dev
{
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
}