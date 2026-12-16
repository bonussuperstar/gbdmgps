// core/AudioAndInput.cs - GbCgbV9Dev
// Entrada XInput, sortida d'audio PCM via winmm.dll (waveOut) i APU de 4 canals + telemetria GBMV
// Codi creat per Gemini
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace GbCgbV9Dev
{
    public sealed class XInputReader
    {
        public volatile bool SwapAB = false;
        public bool Connected { get; private set; }
        public int ConnectedIndex { get; private set; }
        private int lastScanTick = 0;
        private int activeDll = 0; // 0 = sense detectar, 1 = 1.4, 2 = 1.3, 3 = 9.1.0

        public XInputReader()
        {
            Connected = false;
            ConnectedIndex = -1;
        }

        private uint CallXInput(int idx, out XINPUT_STATE state)
        {
            state = new XINPUT_STATE();
            uint uIdx = (uint)idx;

            if (activeDll == 1) return NativeMethods.XInputGetState14(uIdx, out state);
            if (activeDll == 2) return NativeMethods.XInputGetState13(uIdx, out state);
            if (activeDll == 3) return NativeMethods.XInputGetState910(uIdx, out state);

            try { uint r14 = NativeMethods.XInputGetState14(uIdx, out state); activeDll = 1; return r14; }
            catch (DllNotFoundException) { }
            catch (EntryPointNotFoundException) { }

            try { uint r13 = NativeMethods.XInputGetState13(uIdx, out state); activeDll = 2; return r13; }
            catch (DllNotFoundException) { }
            catch (EntryPointNotFoundException) { }

            try { uint r910 = NativeMethods.XInputGetState910(uIdx, out state); activeDll = 3; return r910; }
            catch (DllNotFoundException) { }
            catch (EntryPointNotFoundException) { }

            return 1167;
        }

        public bool Poll(out byte dirMask, out byte btnMask, out bool turboHeld)
        {
            dirMask = 0x0F; btnMask = 0x0F; turboHeld = false;

            int now = Environment.TickCount;
            if (!Connected && unchecked(now - lastScanTick) < 1000) return false;
            lastScanTick = now;

            int startIdx = Connected ? ConnectedIndex : 0;
            for (int offset = 0; offset < 4; offset++)
            {
                int idx = (startIdx + offset) % 4;
                XINPUT_STATE state;
                if (CallXInput(idx, out state) == 0)
                {
                    Connected = true; ConnectedIndex = idx;
                    ushort b = state.Gamepad.wButtons;
                    const short DZ = 7849;
                    short lx = state.Gamepad.sThumbLX, ly = state.Gamepad.sThumbLY;
                    bool up = ((b & 0x0001) != 0) || (ly > DZ);
                    bool down = ((b & 0x0002) != 0) || (ly < -DZ);
                    bool left = ((b & 0x0004) != 0) || (lx < -DZ);
                    bool right = ((b & 0x0008) != 0) || (lx > DZ);

                    byte d = 0x0F;
                    if (right) d &= unchecked((byte)~0x01);
                    if (left)  d &= unchecked((byte)~0x02);
                    if (up)    d &= unchecked((byte)~0x04);
                    if (down)  d &= unchecked((byte)~0x08);

                    bool rawA = (b & 0x1000) != 0, rawB = (b & 0x2000) != 0, rawX = (b & 0x4000) != 0, rawY = (b & 0x8000) != 0;
                    bool gbA = SwapAB ? (rawB || rawX) : (rawA || rawY);
                    bool gbB = SwapAB ? (rawA || rawY) : (rawB || rawX);

                    byte k = 0x0F;
                    if (gbA) k &= unchecked((byte)~0x01);
                    if (gbB) k &= unchecked((byte)~0x02);
                    if ((b & 0x0020) != 0) k &= unchecked((byte)~0x04);
                    if ((b & 0x0010) != 0) k &= unchecked((byte)~0x08);

                    dirMask = d; btnMask = k;
                    turboHeld = (state.Gamepad.bRightTrigger > 128) || ((b & 0x0200) != 0);
                    return true;
                }
            }
            Connected = false; ConnectedIndex = -1;
            return false;
        }

        public void Dispose() { }
    }

    public sealed class WaveOutPlayer : IDisposable
    {
        public const int SampleRate = 44100;
        private const int BufferCount = 6, SamplesPerBuffer = 512, BytesPerBuffer = SamplesPerBuffer * 4;
        private const uint WHDR_DONE = 0x00000001;
        private const uint WHDR_INQUEUE = 0x00000010;

        private readonly object waveLock = new object();
        private IntPtr hWaveOut = IntPtr.Zero;
        private readonly IntPtr[] hdrPtrs = new IntPtr[BufferCount];
        private readonly GCHandle[] bufHandles = new GCHandle[BufferCount];
        private readonly byte[][] waveBuffers = new byte[BufferCount][];
        private readonly short[] stagingSamples = new short[SamplesPerBuffer * 2];
        private int stagingPos = 0, nextBufIdx = 0;
        private bool prepared = false, disposed = false;

        public bool IsAvailable { get; private set; }
        public int OpenError { get; private set; }
        public int PrepareError { get; private set; }
        public int WriteError { get; private set; }
        public string SelectedDeviceName { get; private set; }
        public volatile int RecentPeak = 0;

        public WaveOutPlayer()
        {
            SelectedDeviceName = "Cap";
            for (int i = 0; i < BufferCount; i++) waveBuffers[i] = new byte[BytesPerBuffer];
            TryOpenAndPrepare();
        }

        private void TryOpenAndPrepare()
        {
            WAVEFORMATEX fmt = new WAVEFORMATEX
            {
                wFormatTag = 1, nChannels = 2, nSamplesPerSec = SampleRate,
                wBitsPerSample = 16, nBlockAlign = 4, nAvgBytesPerSec = SampleRate * 4, cbSize = 0
            };

            int hr = NativeMethods.waveOutOpen(out hWaveOut, unchecked((uint)-1), ref fmt, IntPtr.Zero, IntPtr.Zero, 0);
            if (hr == 0)
            {
                SelectedDeviceName = "WAVE_MAPPER (-1)";
            }
            else
            {
                uint numDevs = NativeMethods.waveOutGetNumDevs();
                for (uint devId = 0; devId < numDevs; devId++)
                {
                    hr = NativeMethods.waveOutOpen(out hWaveOut, devId, ref fmt, IntPtr.Zero, IntPtr.Zero, 0);
                    if (hr == 0)
                    {
                        SelectedDeviceName = "Dispositiu #" + devId;
                        break;
                    }
                }
            }

            OpenError = hr;
            if (hr != 0 || hWaveOut == IntPtr.Zero) { IsAvailable = false; return; }

            int hdrSize = Marshal.SizeOf(typeof(WAVEHDR));
            for (int i = 0; i < BufferCount; i++)
            {
                bufHandles[i] = GCHandle.Alloc(waveBuffers[i], GCHandleType.Pinned);
                WAVEHDR hdr = new WAVEHDR
                {
                    lpData = bufHandles[i].AddrOfPinnedObject(),
                    dwBufferLength = (uint)BytesPerBuffer,
                    dwFlags = 0,
                    dwLoops = 0
                };
                IntPtr pHdr = Marshal.AllocHGlobal(hdrSize);
                Marshal.StructureToPtr(hdr, pHdr, false);
                hdrPtrs[i] = pHdr;
                int phr = NativeMethods.waveOutPrepareHeader(hWaveOut, pHdr, (uint)hdrSize);
                if (phr != 0) { PrepareError = phr; IsAvailable = false; return; }
            }
            prepared = true; IsAvailable = true;
        }

        public void SetPlaybackRate(int samplesPerSec)
        {
        }

        public int GetQueuedCount()
        {
            if (!IsAvailable || !prepared || hWaveOut == IntPtr.Zero) return 0;
            int queued = 0;
            for (int i = 0; i < BufferCount; i++)
            {
                WAVEHDR hdr = (WAVEHDR)Marshal.PtrToStructure(hdrPtrs[i], typeof(WAVEHDR));
                if ((hdr.dwFlags & WHDR_INQUEUE) != 0) queued++;
            }
            return queued;
        }

        public void PushSample(short left, short right, bool dropIfFull)
        {
            if (!IsAvailable || !prepared || disposed) return;
            int absL = left == short.MinValue ? 32767 : Math.Abs((int)left);
            int absR = right == short.MinValue ? 32767 : Math.Abs((int)right);
            int pk = Math.Max(absL, absR);
            if (pk > RecentPeak) RecentPeak = pk;

            stagingSamples[stagingPos++] = left;
            stagingSamples[stagingPos++] = right;
            if (stagingPos < SamplesPerBuffer * 2) return;
            stagingPos = 0;

            lock (waveLock)
            {
                if (disposed || !IsAvailable || hWaveOut == IntPtr.Zero) return;
                int hdrSize = Marshal.SizeOf(typeof(WAVEHDR));

                for (int attempt = 0; attempt < BufferCount; attempt++)
                {
                    int idx = (nextBufIdx + attempt) % BufferCount;
                    WAVEHDR hdr = (WAVEHDR)Marshal.PtrToStructure(hdrPtrs[idx], typeof(WAVEHDR));
                    if ((hdr.dwFlags & WHDR_INQUEUE) == 0)
                    {
                        Buffer.BlockCopy(stagingSamples, 0, waveBuffers[idx], 0, BytesPerBuffer);
                        hdr.dwBufferLength = (uint)BytesPerBuffer;
                        hdr.dwFlags &= ~WHDR_DONE;
                        Marshal.StructureToPtr(hdr, hdrPtrs[idx], false);
                        int wHr = NativeMethods.waveOutWrite(hWaveOut, hdrPtrs[idx], (uint)hdrSize);
                        if (wHr != 0) WriteError = wHr;
                        nextBufIdx = (idx + 1) % BufferCount;
                        return;
                    }
                }

                if (!dropIfFull)
                {
                    for (int wait = 0; wait < 10; wait++)
                    {
                        System.Threading.Thread.Sleep(1);
                        WAVEHDR hdr = (WAVEHDR)Marshal.PtrToStructure(hdrPtrs[nextBufIdx], typeof(WAVEHDR));
                        if ((hdr.dwFlags & WHDR_INQUEUE) == 0)
                        {
                            Buffer.BlockCopy(stagingSamples, 0, waveBuffers[nextBufIdx], 0, BytesPerBuffer);
                            hdr.dwBufferLength = (uint)BytesPerBuffer;
                            hdr.dwFlags &= ~WHDR_DONE;
                            Marshal.StructureToPtr(hdr, hdrPtrs[nextBufIdx], false);
                            int wHr = NativeMethods.waveOutWrite(hWaveOut, hdrPtrs[nextBufIdx], (uint)hdrSize);
                            if (wHr != 0) WriteError = wHr;
                            nextBufIdx = (nextBufIdx + 1) % BufferCount;
                            return;
                        }
                    }
                }
            }
        }

        public void PlayTestTone()
        {
            if (!IsAvailable || !prepared || disposed) return;
            const int totalSamples = SampleRate / 2;
            short[] tone = new short[totalSamples * 2];
            for (int i = 0; i < totalSamples; i++)
            {
                double env = 1.0 - (i / (double)totalSamples);
                short s = (short)(Math.Sin(2.0 * Math.PI * 440.0 * i / SampleRate) * 9000.0 * env);
                tone[i * 2] = s; tone[i * 2 + 1] = s;
            }
            lock (waveLock)
            {
                if (disposed || !IsAvailable || hWaveOut == IntPtr.Zero) return;
                int hdrSize = Marshal.SizeOf(typeof(WAVEHDR));
                int offset = 0;
                while (offset < tone.Length * 2)
                {
                    for (int i = 0; i < BufferCount && offset < tone.Length * 2; i++)
                    {
                        WAVEHDR hdr = (WAVEHDR)Marshal.PtrToStructure(hdrPtrs[i], typeof(WAVEHDR));
                        if ((hdr.dwFlags & WHDR_INQUEUE) == 0)
                        {
                            int chunk = Math.Min(BytesPerBuffer, tone.Length * 2 - offset);
                            Buffer.BlockCopy(tone, offset, waveBuffers[i], 0, chunk);
                            hdr.dwBufferLength = (uint)chunk;
                            hdr.dwFlags &= ~WHDR_DONE;
                            Marshal.StructureToPtr(hdr, hdrPtrs[i], false);
                            NativeMethods.waveOutWrite(hWaveOut, hdrPtrs[i], (uint)hdrSize);
                            offset += chunk;
                        }
                    }
                    System.Threading.Thread.Sleep(5);
                }
            }
        }

         public void Reset() { stagingPos = 0; }

         public void FlushSilence()
         {
             if (!IsAvailable || !prepared || disposed) return;
             lock (waveLock)
             {
                 if (disposed || !IsAvailable || hWaveOut == IntPtr.Zero) return;
                 Array.Clear(stagingSamples, 0, stagingSamples.Length);
                 stagingPos = 0;
                 if (GetQueuedCount() > 0) return;

                 int hdrSize = Marshal.SizeOf(typeof(WAVEHDR));
                 for (int i = 0; i < BufferCount; i++)
                 {
                     WAVEHDR hdr = (WAVEHDR)Marshal.PtrToStructure(hdrPtrs[i], typeof(WAVEHDR));
                     if ((hdr.dwFlags & WHDR_INQUEUE) == 0)
                     {
                         Array.Clear(waveBuffers[i], 0, BytesPerBuffer);
                         hdr.dwBufferLength = (uint)BytesPerBuffer;
                         hdr.dwFlags &= ~WHDR_DONE;
                         Marshal.StructureToPtr(hdr, hdrPtrs[i], false);
                         NativeMethods.waveOutWrite(hWaveOut, hdrPtrs[i], (uint)hdrSize);
                         break;
                     }
                 }
             }
         }

        public void Dispose()
        {
            lock (waveLock)
            {
                if (disposed) return;
                disposed = true; IsAvailable = false;
                if (hWaveOut != IntPtr.Zero)
                {
                    NativeMethods.waveOutReset(hWaveOut);
                    int hdrSize = Marshal.SizeOf(typeof(WAVEHDR));
                    for (int i = 0; i < BufferCount; i++)
                    {
                        if (hdrPtrs[i] != IntPtr.Zero)
                        {
                            if (prepared) NativeMethods.waveOutUnprepareHeader(hWaveOut, hdrPtrs[i], (uint)hdrSize);
                            Marshal.FreeHGlobal(hdrPtrs[i]); hdrPtrs[i] = IntPtr.Zero;
                        }
                        if (bufHandles[i].IsAllocated) bufHandles[i].Free();
                    }
                    NativeMethods.waveOutClose(hWaveOut); hWaveOut = IntPtr.Zero;
                }
            }
        }
    }

    public sealed class Apu
    {
        public const int ScopeSamples = 256;
        private const int CpuFreq = 4194304, SampleRate = WaveOutPlayer.SampleRate, ScopeLen = ScopeSamples;

        private static readonly byte[][] DutyTable = {
            new byte[] { 0,0,0,0,0,0,0,1 }, new byte[] { 1,0,0,0,0,0,0,1 },
            new byte[] { 1,0,0,0,0,1,1,1 }, new byte[] { 0,1,1,1,1,1,1,0 }
        };
        private static readonly int[] NoiseDivisors = { 8, 16, 32, 48, 64, 80, 96, 112 };

        private struct PulseCh
        {
            public bool Enabled, DacOn, LenEnabled, EnvAdd;
            public byte Duty, Vol, EnvInit, EnvPeriod, EnvTimer, SweepPeriod, SweepTimer, SweepDir, SweepShift;
            public int FreqReg, Timer, DutyPos, LenCounter, ShadowFreq;
        }
        private struct WaveCh
        {
            public bool Enabled, DacOn, LenEnabled;
            public byte VolCode, SampleBuf;
            public int FreqReg, Timer, Pos, LenCounter;
        }
        private struct NoiseCh
        {
            public bool Enabled, DacOn, LenEnabled, EnvAdd, Width7;
            public byte Vol, EnvInit, EnvPeriod, EnvTimer, ClockShift, DivCode;
            public ushort Lfsr;
            public int Timer, LenCounter;
        }

        private readonly WaveOutPlayer player;
        private readonly object scopeLock = new object();
        private PulseCh ch1, ch2; private WaveCh ch3; private NoiseCh ch4;
        private bool apuPowered, frameSeqDir;
        private byte nr50, nr51;
        private int frameSeqTimer;
        private readonly byte[] waveRam = new byte[16];
        private double sampleAccum, sumL, sumR;
        private int sampleCount;
        private float capL, capR;

        private readonly sbyte[] ch1Scope = new sbyte[ScopeLen], ch2Scope = new sbyte[ScopeLen];
        private readonly sbyte[] ch3Scope = new sbyte[ScopeLen], ch4Scope = new sbyte[ScopeLen];
        private int ch1ScopePos = 0, ch2ScopePos = 0, ch3ScopePos = 0, ch4ScopePos = 0, scopeSubSample = 0;
        public volatile bool ScopeCaptureEnabled = false;

        public volatile bool Muted = false;
        public volatile float UserVolume = 0.75f;
        public volatile bool EnableCh1 = true, EnableCh2 = true, EnableCh3 = true, EnableCh4 = true;
        private volatile float rateSkew = 1.0f;

        public void SetRateSkew(double skew)
        {
            if (skew < 0.85) skew = 0.85;
            else if (skew > 1.15) skew = 1.15;
            rateSkew = (float)skew;
        }

        public Apu(WaveOutPlayer audioPlayer) { player = audioPlayer; Reset(); }

        public void Reset()
        {
            apuPowered = true; nr50 = 0x77; nr51 = 0xF3; frameSeqTimer = 0; frameSeqDir = false;
            ch1 = new PulseCh(); ch2 = new PulseCh(); ch3 = new WaveCh(); ch4 = new NoiseCh { Lfsr = 0x7FFF };
            for (int i = 0; i < 16; i++) waveRam[i] = (byte)((i % 2 == 0) ? 0x0F : 0x00);
            sampleAccum = 0; sumL = sumR = 0; sampleCount = 0; capL = capR = 0;
            lock (scopeLock)
            {
                Array.Clear(ch1Scope, 0, ScopeLen); Array.Clear(ch2Scope, 0, ScopeLen);
                Array.Clear(ch3Scope, 0, ScopeLen); Array.Clear(ch4Scope, 0, ScopeLen);
                ch1ScopePos = ch2ScopePos = ch3ScopePos = ch4ScopePos = scopeSubSample = 0;
            }
        }

        public string GetDiagnosticText()
        {
            StringBuilder sb = new StringBuilder();
            sb.AppendLine("APU & WaveOut Diagnostic (v9-CGB)");
            sb.AppendLine("------------------------------------");
            sb.AppendFormat("Audio Available : {0}\r\n", player.IsAvailable);
            sb.AppendFormat("Device          : {0}\r\n", player.SelectedDeviceName);
            sb.AppendFormat("Open / Prep / Wr: {0} / {1} / {2}\r\n", player.OpenError, player.PrepareError, player.WriteError);
            sb.AppendFormat("Muted / Volume  : {0} / {1}%\r\n", Muted, (int)Math.Round(UserVolume * 100));
            sb.AppendFormat("Channels 1-4    : {0} / {1} / {2} / {3}\r\n", EnableCh1, EnableCh2, EnableCh3, EnableCh4);
            sb.AppendFormat("APU Powered     : {0} (NR50=${1:X2}, NR51=${2:X2})\r\n", apuPowered, nr50, nr51);
            return sb.ToString();
        }

        public void CopyScopeSnapshot(sbyte[] dst1, sbyte[] dst2, sbyte[] dst3, sbyte[] dst4, byte[] dstWave16)
        {
            lock (scopeLock)
            {
                CopyRingOrderedSByte(ch1Scope, ch1ScopePos, dst1);
                CopyRingOrderedSByte(ch2Scope, ch2ScopePos, dst2);
                CopyRingOrderedSByte(ch3Scope, ch3ScopePos, dst3);
                CopyRingOrderedSByte(ch4Scope, ch4ScopePos, dst4);
                if (dstWave16 != null && dstWave16.Length >= 16) Buffer.BlockCopy(waveRam, 0, dstWave16, 0, 16);
            }
        }

        public void CopyScopeSnapshot(float[] dst1, float[] dst2, float[] dst3, float[] dst4, byte[] dstWave16, out ApuChannelInfo info)
        {
            ScopeCaptureEnabled = true;
            lock (scopeLock)
            {
                CopyRingOrderedFloat(ch1Scope, ch1ScopePos, dst1);
                CopyRingOrderedFloat(ch2Scope, ch2ScopePos, dst2);
                CopyRingOrderedFloat(ch3Scope, ch3ScopePos, dst3);
                CopyRingOrderedFloat(ch4Scope, ch4ScopePos, dst4);
                if (dstWave16 != null && dstWave16.Length >= 16) Buffer.BlockCopy(waveRam, 0, dstWave16, 0, 16);
            }

            info = new ApuChannelInfo();
            info.Power = apuPowered;
            info.MasterVolL = (byte)((nr50 >> 4) & 7);
            info.MasterVolR = (byte)(nr50 & 7);
            info.Panning = nr51;

            info.Ch1On = ch1.Enabled;
            int p1 = 2048 - ch1.FreqReg;
            info.Ch1Hz = (ch1.Enabled && p1 > 0) ? (131072f / p1) : 0f;
            info.Ch1Duty = ch1.Duty;
            info.Ch1Vol = ch1.Vol;

            info.Ch2On = ch2.Enabled;
            int p2 = 2048 - ch2.FreqReg;
            info.Ch2Hz = (ch2.Enabled && p2 > 0) ? (131072f / p2) : 0f;
            info.Ch2Duty = ch2.Duty;
            info.Ch2Vol = ch2.Vol;

            info.Ch3On = ch3.Enabled;
            int p3 = 2048 - ch3.FreqReg;
            info.Ch3Hz = (ch3.Enabled && p3 > 0) ? (65536f / p3) : 0f;
            info.Ch3VolCode = ch3.VolCode;

            info.Ch4On = ch4.Enabled;
            info.Ch4Width7 = ch4.Width7;
            info.Ch4Vol = ch4.Vol;
        }

        private static void CopyRingOrderedSByte(sbyte[] src, int pos, sbyte[] dst)
        {
            if (dst == null || dst.Length < ScopeLen) return;
            int tail = ScopeLen - pos;
            if (tail > 0) Array.Copy(src, pos, dst, 0, tail);
            if (pos > 0) Array.Copy(src, 0, dst, tail, pos);
        }

        private static void CopyRingOrderedFloat(sbyte[] src, int pos, float[] dst)
        {
            if (dst == null || dst.Length < ScopeLen) return;
            for (int i = 0; i < ScopeLen; i++)
            {
                int idx = (pos + i) & (ScopeLen - 1);
                dst[i] = src[idx] / 127f;
            }
        }

        public MusicTelemetryFrame BuildMusicTelemetry(uint frame, uint timestampMs)
        {
            ScopeCaptureEnabled = true;
            MusicTelemetryFrame f = new MusicTelemetryFrame();
            f.Frame = frame;
            f.TimestampMs = timestampMs;
            f.Nr50 = nr50;
            f.Nr51 = nr51;

            byte mask = 0;
            if (ch1.Enabled && EnableCh1) mask |= 1;
            if (ch2.Enabled && EnableCh2) mask |= 2;
            if (ch3.Enabled && EnableCh3) mask |= 4;
            if (ch4.Enabled && EnableCh4) mask |= 8;
            f.ChMask = mask;

            int p1 = 2048 - ch1.FreqReg;
            f.Ch1FreqHz = (ch1.Enabled && p1 > 0) ? (131072f / p1) : 0f;
            f.Ch1Vol = ch1.Vol;
            f.Ch1Duty = ch1.Duty;

            int p2 = 2048 - ch2.FreqReg;
            f.Ch2FreqHz = (ch2.Enabled && p2 > 0) ? (131072f / p2) : 0f;
            f.Ch2Vol = ch2.Vol;
            f.Ch2Duty = ch2.Duty;

            int p3 = 2048 - ch3.FreqReg;
            f.Ch3FreqHz = (ch3.Enabled && ch3.VolCode != 0 && p3 > 0) ? (65536f / p3) : 0f;
            f.Ch3VolShift = ch3.VolCode;

            float divBase = (ch4.DivCode == 0) ? 0.5f : ch4.DivCode;
            float denom = 262144f / divBase;
            f.Ch4FreqHz = (ch4.Enabled && ch4.ClockShift < 14) ? (denom / (1 << (ch4.ClockShift + 1))) : 0f;
            f.Ch4Vol = ch4.Vol;
            f.Ch4Div = ch4.DivCode;
            f.Ch4Shift = ch4.ClockShift;
            f.Ch4Width7 = ch4.Width7 ? (byte)1 : (byte)0;

            f.WaveRam = new byte[16];
            Buffer.BlockCopy(waveRam, 0, f.WaveRam, 0, 16);

            f.ScopeCh1 = new sbyte[16];
            f.ScopeCh2 = new sbyte[16];
            f.ScopeCh3 = new sbyte[16];
            f.ScopeCh4 = new sbyte[16];
            lock (scopeLock)
            {
                CopyTail16(ch1Scope, ch1ScopePos, f.ScopeCh1);
                CopyTail16(ch2Scope, ch2ScopePos, f.ScopeCh2);
                CopyTail16(ch3Scope, ch3ScopePos, f.ScopeCh3);
                CopyTail16(ch4Scope, ch4ScopePos, f.ScopeCh4);
            }
            return f;
        }

        private static void CopyTail16(sbyte[] ring, int pos, sbyte[] dst16)
        {
            if (ring == null || ring.Length == 0) return;
            int n = ring.Length;
            for (int i = 0; i < 16; i++)
            {
                int idx = (pos - 16 + i) % n;
                if (idx < 0) idx += n;
                dst16[i] = ring[idx];
            }
        }

        public byte ReadReg(ushort addr)
        {
            if (addr >= 0xFF30 && addr <= 0xFF3F) return (!ch3.Enabled || !apuPowered) ? (byte)0xFF : waveRam[addr - 0xFF30];
            switch (addr)
            {
                case 0xFF10: return (byte)(0x80 | (ch1.SweepPeriod << 4) | (ch1.SweepDir != 0 ? 8 : 0) | ch1.SweepShift);
                case 0xFF11: return (byte)(0x3F | (ch1.Duty << 6));
                case 0xFF12: return (byte)((ch1.EnvInit << 4) | (ch1.EnvAdd ? 8 : 0) | ch1.EnvPeriod);
                case 0xFF13: return 0xFF;
                case 0xFF14: return (byte)(0xBF | (ch1.LenEnabled ? 0x40 : 0));
                case 0xFF16: return (byte)(0x3F | (ch2.Duty << 6));
                case 0xFF17: return (byte)((ch2.EnvInit << 4) | (ch2.EnvAdd ? 8 : 0) | ch2.EnvPeriod);
                case 0xFF18: return 0xFF;
                case 0xFF19: return (byte)(0xBF | (ch2.LenEnabled ? 0x40 : 0));
                case 0xFF1A: return (byte)(0x7F | (ch3.DacOn ? 0x80 : 0));
                case 0xFF1B: return 0xFF;
                case 0xFF1C: return (byte)(0x9F | (ch3.VolCode << 5));
                case 0xFF1D: return 0xFF;
                case 0xFF1E: return (byte)(0xBF | (ch3.LenEnabled ? 0x40 : 0));
                case 0xFF20: return 0xFF;
                case 0xFF21: return (byte)((ch4.EnvInit << 4) | (ch4.EnvAdd ? 8 : 0) | ch4.EnvPeriod);
                case 0xFF22: return (byte)((ch4.ClockShift << 4) | (ch4.Width7 ? 8 : 0) | ch4.DivCode);
                case 0xFF23: return (byte)(0xBF | (ch4.LenEnabled ? 0x40 : 0));
                case 0xFF24: return nr50;
                case 0xFF25: return nr51;
                case 0xFF26:
                    byte st = (byte)(0x70 | (apuPowered ? 0x80 : 0));
                    if (ch1.Enabled) st |= 0x01; if (ch2.Enabled) st |= 0x02;
                    if (ch3.Enabled) st |= 0x04; if (ch4.Enabled) st |= 0x08;
                    return st;
                default: return 0xFF;
            }
        }

        public void WriteReg(ushort addr, byte val)
        {
            if (addr >= 0xFF30 && addr <= 0xFF3F) { waveRam[addr - 0xFF30] = val; return; }
            if (addr == 0xFF26)
            {
                bool p = (val & 0x80) != 0;
                if (!p && apuPowered) { ClearRegsOnPowerOff(); apuPowered = false; }
                else if (p && !apuPowered) { apuPowered = true; frameSeqTimer = 0; frameSeqDir = false; }
                return;
            }
            if (!apuPowered) return;

            switch (addr)
            {
                case 0xFF10: ch1.SweepPeriod = (byte)((val >> 4) & 7); ch1.SweepDir = (byte)((val >> 3) & 1); ch1.SweepShift = (byte)(val & 7); break;
                case 0xFF11: ch1.Duty = (byte)((val >> 6) & 3); ch1.LenCounter = 64 - (val & 0x3F); break;
                case 0xFF12: ch1.EnvInit = (byte)((val >> 4) & 0x0F); ch1.EnvAdd = (val & 0x08) != 0; ch1.EnvPeriod = (byte)(val & 7); ch1.DacOn = (val & 0xF8) != 0; if (!ch1.DacOn) ch1.Enabled = false; break;
                case 0xFF13: ch1.FreqReg = (ch1.FreqReg & ~0xFF) | val; break;
                case 0xFF14: ch1.FreqReg = (ch1.FreqReg & 0xFF) | ((val & 7) << 8); ch1.LenEnabled = (val & 0x40) != 0; if ((val & 0x80) != 0) TriggerPulse(ref ch1, true); break;
                case 0xFF16: ch2.Duty = (byte)((val >> 6) & 3); ch2.LenCounter = 64 - (val & 0x3F); break;
                case 0xFF17: ch2.EnvInit = (byte)((val >> 4) & 0x0F); ch2.EnvAdd = (val & 0x08) != 0; ch2.EnvPeriod = (byte)(val & 7); ch2.DacOn = (val & 0xF8) != 0; if (!ch2.DacOn) ch2.Enabled = false; break;
                case 0xFF18: ch2.FreqReg = (ch2.FreqReg & ~0xFF) | val; break;
                case 0xFF19: ch2.FreqReg = (ch2.FreqReg & 0xFF) | ((val & 7) << 8); ch2.LenEnabled = (val & 0x40) != 0; if ((val & 0x80) != 0) TriggerPulse(ref ch2, false); break;
                case 0xFF1A: ch3.DacOn = (val & 0x80) != 0; if (!ch3.DacOn) ch3.Enabled = false; break;
                case 0xFF1B: ch3.LenCounter = 256 - val; break;
                case 0xFF1C: ch3.VolCode = (byte)((val >> 5) & 3); break;
                case 0xFF1D: ch3.FreqReg = (ch3.FreqReg & ~0xFF) | val; break;
                case 0xFF1E: ch3.FreqReg = (ch3.FreqReg & 0xFF) | ((val & 7) << 8); ch3.LenEnabled = (val & 0x40) != 0; if ((val & 0x80) != 0) TriggerWave(); break;
                case 0xFF20: ch4.LenCounter = 64 - (val & 0x3F); break;
                case 0xFF21: ch4.EnvInit = (byte)((val >> 4) & 0x0F); ch4.EnvAdd = (val & 0x08) != 0; ch4.EnvPeriod = (byte)(val & 7); ch4.DacOn = (val & 0xF8) != 0; if (!ch4.DacOn) ch4.Enabled = false; break;
                case 0xFF22: ch4.ClockShift = (byte)((val >> 4) & 0x0F); ch4.Width7 = (val & 8) != 0; ch4.DivCode = (byte)(val & 7); break;
                case 0xFF23: ch4.LenEnabled = (val & 0x40) != 0; if ((val & 0x80) != 0) TriggerNoise(); break;
                case 0xFF24: nr50 = val; break;
                case 0xFF25: nr51 = val; break;
            }
        }

        private void ClearRegsOnPowerOff()
        {
            nr50 = nr51 = 0;
            ch1 = new PulseCh(); ch2 = new PulseCh(); ch3 = new WaveCh(); ch4 = new NoiseCh { Lfsr = 0x7FFF };
        }

        private void TriggerPulse(ref PulseCh p, bool withSweep)
        {
            if (p.LenCounter == 0) p.LenCounter = 64;
            p.Timer = (2048 - p.FreqReg) * 4;
            p.Vol = p.EnvInit; p.EnvTimer = p.EnvPeriod; p.Enabled = p.DacOn;
            if (withSweep)
            {
                p.ShadowFreq = p.FreqReg; p.SweepTimer = (p.SweepPeriod > 0) ? p.SweepPeriod : (byte)8;
                if (p.SweepShift > 0) CalcSweepFreq(ref p, false);
            }
        }

        private void TriggerWave()
        {
            if (ch3.LenCounter == 0) ch3.LenCounter = 256;
            ch3.Timer = (2048 - ch3.FreqReg) * 2; ch3.Pos = 0; ch3.Enabled = ch3.DacOn;
        }

        private void TriggerNoise()
        {
            if (ch4.LenCounter == 0) ch4.LenCounter = 64;
            ch4.Timer = NoiseDivisors[ch4.DivCode] << ch4.ClockShift;
            ch4.Lfsr = 0x7FFF; ch4.Vol = ch4.EnvInit; ch4.EnvTimer = ch4.EnvPeriod; ch4.Enabled = ch4.DacOn;
        }

        private int CalcSweepFreq(ref PulseCh p, bool commit)
        {
            int delta = p.ShadowFreq >> p.SweepShift;
            int next = (p.SweepDir != 0) ? (p.ShadowFreq - delta) : (p.ShadowFreq + delta);
            if (next > 2047) { if (commit) p.Enabled = false; return -1; }
            if (commit && p.SweepShift > 0 && next >= 0) { p.ShadowFreq = next; p.FreqReg = next; }
            return next;
        }

        public void Step(int cycles, bool dropIfFull)
        {
            if (!apuPowered) { EmitSilence(cycles, dropIfFull); return; }

            for (int i = 0; i < cycles; i++)
            {
                if (++frameSeqTimer >= 8192) { frameSeqTimer = 0; StepFrameSequencer(); }
                StepChannels1Tick(); AccumulateSample();
                if (sampleAccum >= CpuFreq) { sampleAccum -= CpuFreq; FlushOneSample(dropIfFull); }
            }
        }

        private void StepFrameSequencer()
        {
            int step = frameSeqDir ? 1 : 0; frameSeqDir = !frameSeqDir;
            if ((step & 1) == 0) { TickLength(ref ch1.Enabled, ch1.LenEnabled, ref ch1.LenCounter); TickLength(ref ch2.Enabled, ch2.LenEnabled, ref ch2.LenCounter); TickLength(ref ch3.Enabled, ch3.LenEnabled, ref ch3.LenCounter); TickLength(ref ch4.Enabled, ch4.LenEnabled, ref ch4.LenCounter); }
            if (step == 1 && ch1.SweepPeriod > 0 && --ch1.SweepTimer <= 0) { ch1.SweepTimer = ch1.SweepPeriod; if (CalcSweepFreq(ref ch1, true) >= 0 && ch1.SweepShift > 0) CalcSweepFreq(ref ch1, false); }
            if (step == 1) { TickEnvelope(ref ch1.Vol, ch1.EnvAdd, ch1.EnvPeriod, ref ch1.EnvTimer); TickEnvelope(ref ch2.Vol, ch2.EnvAdd, ch2.EnvPeriod, ref ch2.EnvTimer); TickEnvelope(ref ch4.Vol, ch4.EnvAdd, ch4.EnvPeriod, ref ch4.EnvTimer); }
        }

        private static void TickLength(ref bool en, bool lenEn, ref int cnt) { if (lenEn && cnt > 0 && --cnt == 0) en = false; }
        private static void TickEnvelope(ref byte vol, bool add, byte period, ref byte timer) { if (period > 0 && --timer <= 0) { timer = period; if (add && vol < 15) vol++; else if (!add && vol > 0) vol--; } }

        private void StepChannels1Tick()
        {
            if (--ch1.Timer <= 0) { ch1.Timer = Math.Max(4, (2048 - ch1.FreqReg) * 4); ch1.DutyPos = (ch1.DutyPos + 1) & 7; }
            if (--ch2.Timer <= 0) { ch2.Timer = Math.Max(4, (2048 - ch2.FreqReg) * 4); ch2.DutyPos = (ch2.DutyPos + 1) & 7; }
            if (--ch3.Timer <= 0) { ch3.Timer = Math.Max(2, (2048 - ch3.FreqReg) * 2); ch3.Pos = (ch3.Pos + 1) & 31; byte b = waveRam[ch3.Pos >> 1]; ch3.SampleBuf = (byte)(((ch3.Pos & 1) == 0) ? ((b >> 4) & 0x0F) : (b & 0x0F)); }
            if (--ch4.Timer <= 0) { ch4.Timer = Math.Max(4, NoiseDivisors[ch4.DivCode] << ch4.ClockShift); int xorBit = (ch4.Lfsr & 1) ^ ((ch4.Lfsr >> 1) & 1); ch4.Lfsr = (ushort)((ch4.Lfsr >> 1) | (xorBit << 14)); if (ch4.Width7) ch4.Lfsr = (ushort)((ch4.Lfsr & ~0x0040) | (xorBit << 6)); }
        }

        private void AccumulateSample()
        {
            float d1 = (!ch1.Enabled || !ch1.DacOn || !EnableCh1) ? 0f : ((DutyTable[ch1.Duty][ch1.DutyPos] != 0 ? 1f : -1f) * (ch1.Vol / 15f));
            float d2 = (!ch2.Enabled || !ch2.DacOn || !EnableCh2) ? 0f : ((DutyTable[ch2.Duty][ch2.DutyPos] != 0 ? 1f : -1f) * (ch2.Vol / 15f));
            float d3 = 0f;
            if (ch3.Enabled && ch3.DacOn && EnableCh3 && ch3.VolCode > 0) d3 = (((ch3.SampleBuf >> (ch3.VolCode - 1)) / 15f) * 2f) - 1f;
            float d4 = (!ch4.Enabled || !ch4.DacOn || !EnableCh4) ? 0f : ((((~ch4.Lfsr) & 1) != 0 ? 1f : -1f) * (ch4.Vol / 15f));

            if (ScopeCaptureEnabled && ++scopeSubSample >= 128)
            {
                scopeSubSample = 0;
                lock (scopeLock)
                {
                    ch1Scope[ch1ScopePos] = (sbyte)Math.Max(-127, Math.Min(127, (int)(d1 * 127f))); ch1ScopePos = (ch1ScopePos + 1) & 255;
                    ch2Scope[ch2ScopePos] = (sbyte)Math.Max(-127, Math.Min(127, (int)(d2 * 127f))); ch2ScopePos = (ch2ScopePos + 1) & 255;
                    ch3Scope[ch3ScopePos] = (sbyte)Math.Max(-127, Math.Min(127, (int)(d3 * 127f))); ch3ScopePos = (ch3ScopePos + 1) & 255;
                    ch4Scope[ch4ScopePos] = (sbyte)Math.Max(-127, Math.Min(127, (int)(d4 * 127f))); ch4ScopePos = (ch4ScopePos + 1) & 255;
                }
            }

            float l = 0f, r = 0f;
            if ((nr51 & 0x10) != 0) l += d1; if ((nr51 & 0x01) != 0) r += d1;
            if ((nr51 & 0x20) != 0) l += d2; if ((nr51 & 0x02) != 0) r += d2;
            if ((nr51 & 0x40) != 0) l += d3; if ((nr51 & 0x04) != 0) r += d3;
            if ((nr51 & 0x80) != 0) l += d4; if ((nr51 & 0x08) != 0) r += d4;

            float volL = (((nr50 >> 4) & 7) + 1) / 8f, volR = ((nr50 & 7) + 1) / 8f;
            sumL += (l * 0.25f) * volL; sumR += (r * 0.25f) * volR;
            sampleCount++; sampleAccum += SampleRate * rateSkew;
        }

        private void FlushOneSample(bool dropIfFull)
        {
            if (sampleCount <= 0) { sumL = sumR = 0; return; }
            float outL = (float)(sumL / sampleCount), outR = (float)(sumR / sampleCount);
            sumL = sumR = 0; sampleCount = 0;

            float hpL = outL - capL; capL = outL - hpL * 0.996f;
            float hpR = outR - capR; capR = outR - hpR * 0.996f;

            float gain = Muted ? 0f : UserVolume;
            short sL = (short)Math.Max(-32767, Math.Min(32767, (int)(hpL * gain * 24000f)));
            short sR = (short)Math.Max(-32767, Math.Min(32767, (int)(hpR * gain * 24000f)));
            player.PushSample(sL, sR, dropIfFull);
        }

        private void EmitSilence(int cycles, bool dropIfFull)
        {
            for (int i = 0; i < cycles; i++)
            {
                sampleAccum += SampleRate * rateSkew;
                if (sampleAccum >= CpuFreq) { sampleAccum -= CpuFreq; player.PushSample(0, 0, dropIfFull); }
            }
        }

        public void SaveState(BinaryWriter w)
        {
            w.Write(apuPowered); w.Write(nr50); w.Write(nr51); w.Write(frameSeqTimer); w.Write(frameSeqDir);
            w.Write(waveRam);
            w.Write(ch1.Enabled); w.Write(ch1.DacOn); w.Write(ch1.LenEnabled); w.Write(ch1.EnvAdd); w.Write(ch1.Duty); w.Write(ch1.Vol); w.Write(ch1.EnvInit); w.Write(ch1.EnvPeriod); w.Write(ch1.EnvTimer); w.Write(ch1.SweepPeriod); w.Write(ch1.SweepTimer); w.Write(ch1.SweepDir); w.Write(ch1.SweepShift); w.Write(ch1.FreqReg); w.Write(ch1.Timer); w.Write(ch1.DutyPos); w.Write(ch1.LenCounter); w.Write(ch1.ShadowFreq);
            w.Write(ch2.Enabled); w.Write(ch2.DacOn); w.Write(ch2.LenEnabled); w.Write(ch2.EnvAdd); w.Write(ch2.Duty); w.Write(ch2.Vol); w.Write(ch2.EnvInit); w.Write(ch2.EnvPeriod); w.Write(ch2.EnvTimer); w.Write(ch2.FreqReg); w.Write(ch2.Timer); w.Write(ch2.DutyPos); w.Write(ch2.LenCounter);
            w.Write(ch3.Enabled); w.Write(ch3.DacOn); w.Write(ch3.LenEnabled); w.Write(ch3.VolCode); w.Write(ch3.SampleBuf); w.Write(ch3.FreqReg); w.Write(ch3.Timer); w.Write(ch3.Pos); w.Write(ch3.LenCounter);
            w.Write(ch4.Enabled); w.Write(ch4.DacOn); w.Write(ch4.LenEnabled); w.Write(ch4.EnvAdd); w.Write(ch4.Width7); w.Write(ch4.Vol); w.Write(ch4.EnvInit); w.Write(ch4.EnvPeriod); w.Write(ch4.EnvTimer); w.Write(ch4.ClockShift); w.Write(ch4.DivCode); w.Write(ch4.Lfsr); w.Write(ch4.Timer); w.Write(ch4.LenCounter);
        }

        public void LoadState(BinaryReader r)
        {
            apuPowered = r.ReadBoolean(); nr50 = r.ReadByte(); nr51 = r.ReadByte(); frameSeqTimer = r.ReadInt32(); frameSeqDir = r.ReadBoolean();
            Buffer.BlockCopy(r.ReadBytes(16), 0, waveRam, 0, 16);
            ch1.Enabled = r.ReadBoolean(); ch1.DacOn = r.ReadBoolean(); ch1.LenEnabled = r.ReadBoolean(); ch1.EnvAdd = r.ReadBoolean(); ch1.Duty = r.ReadByte(); ch1.Vol = r.ReadByte(); ch1.EnvInit = r.ReadByte(); ch1.EnvPeriod = r.ReadByte(); ch1.EnvTimer = r.ReadByte(); ch1.SweepPeriod = r.ReadByte(); ch1.SweepTimer = r.ReadByte(); ch1.SweepDir = r.ReadByte(); ch1.SweepShift = r.ReadByte(); ch1.FreqReg = r.ReadInt32(); ch1.Timer = r.ReadInt32(); ch1.DutyPos = r.ReadInt32(); ch1.LenCounter = r.ReadInt32(); ch1.ShadowFreq = r.ReadInt32();
            ch2.Enabled = r.ReadBoolean(); ch2.DacOn = r.ReadBoolean(); ch2.LenEnabled = r.ReadBoolean(); ch2.EnvAdd = r.ReadBoolean(); ch2.Duty = r.ReadByte(); ch2.Vol = r.ReadByte(); ch2.EnvInit = r.ReadByte(); ch2.EnvPeriod = r.ReadByte(); ch2.EnvTimer = r.ReadByte(); ch2.FreqReg = r.ReadInt32(); ch2.Timer = r.ReadInt32(); ch2.DutyPos = r.ReadInt32(); ch2.LenCounter = r.ReadInt32();
            ch3.Enabled = r.ReadBoolean(); ch3.DacOn = r.ReadBoolean(); ch3.LenEnabled = r.ReadBoolean(); ch3.VolCode = r.ReadByte(); ch3.SampleBuf = r.ReadByte(); ch3.FreqReg = r.ReadInt32(); ch3.Timer = r.ReadInt32(); ch3.Pos = r.ReadInt32(); ch3.LenCounter = r.ReadInt32();
            ch4.Enabled = r.ReadBoolean(); ch4.DacOn = r.ReadBoolean(); ch4.LenEnabled = r.ReadBoolean(); ch4.EnvAdd = r.ReadBoolean(); ch4.Width7 = r.ReadBoolean(); ch4.Vol = r.ReadByte(); ch4.EnvInit = r.ReadByte(); ch4.EnvPeriod = r.ReadByte(); ch4.EnvTimer = r.ReadByte(); ch4.ClockShift = r.ReadByte(); ch4.DivCode = r.ReadByte(); ch4.Lfsr = r.ReadUInt16(); ch4.Timer = r.ReadInt32(); ch4.LenCounter = r.ReadInt32();
            sampleAccum = 0; sumL = sumR = 0; sampleCount = 0; capL = capR = 0;
        }
    }
}