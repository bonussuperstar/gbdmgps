# ==============================================================================
# WinampStereo99_D3D9.ps1
# Visualitzador Direct3D 9 Estereo estil Winamp Geiss / MilkDrop / AVS (1999)
# Llegeix el Named Pipe \\.\pipe\GbCgbV9Dev_MusicVis (Protocol GBMV v1)
# ==============================================================================

$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$csharpD3D9 = @"
using System;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace GbWinampStereo99
{
    [StructLayout(LayoutKind.Sequential)]
    public struct D3DPRESENT_PARAMETERS
    {
        public uint BackBufferWidth;
        public uint BackBufferHeight;
        public uint BackBufferFormat;
        public uint BackBufferCount;
        public uint MultiSampleType;
        public uint MultiSampleQuality;
        public uint SwapEffect;
        public IntPtr hDeviceWindow;
        [MarshalAs(UnmanagedType.Bool)]
        public bool Windowed;
        [MarshalAs(UnmanagedType.Bool)]
        public bool EnableAutoDepthStencil;
        public uint AutoDepthStencilFormat;
        public uint Flags;
        public uint FullScreen_RefreshRateInHz;
        public uint PresentationInterval;
    }

    public sealed class StereoAudioState
    {
        public readonly object SyncRoot = new object();
        public bool Connected;
        public uint FrameCounter;
        public byte NR50 = 0x77;
        public byte NR51 = 0xFF;
        public byte NR52 = 0x80;

        public float Ch1Freq;
        public int Ch1Vol;
        public int Ch1Duty;
        public bool Ch1Active;
        public bool Ch1Trigger;

        public float Ch2Freq;
        public int Ch2Vol;
        public int Ch2Duty;
        public bool Ch2Active;
        public bool Ch2Trigger;

        public float Ch3Freq;
        public int Ch3Level;
        public bool Ch3Active;
        public bool Ch3Trigger;
        public readonly byte[] WaveRam = new byte[16];

        public float Ch4Freq;
        public int Ch4Vol;
        public bool Ch4Narrow;
        public bool Ch4Active;
        public bool Ch4Trigger;

        public float LeftEnergy;
        public float RightEnergy;
        public float StereoBalance; // -1.0 (Esquerra) .. +1.0 (Dreta)

        public float Ch1L, Ch1R;
        public float Ch2L, Ch2R;
        public float Ch3L, Ch3R;
        public float Ch4L, Ch4R;
    }

    public sealed class PipeTelemetryReader : IDisposable
    {
        private readonly StereoAudioState _state;
        private readonly Thread _thread;
        private volatile bool _running = true;

        public PipeTelemetryReader(StereoAudioState state)
        {
            _state = state;
            _thread = new Thread(ReadLoop);
            _thread.IsBackground = true;
            _thread.Name = "GbmvStereoPipeClient";
            _thread.Start();
        }

        private void ReadLoop()
        {
            byte[] buf = new byte[128];
            while (_running)
            {
                try
                {
                    using (var pipe = new NamedPipeClientStream(".", "GbCgbV9Dev_MusicVis", PipeDirection.In))
                    {
                        pipe.Connect(1000);
                        lock (_state.SyncRoot) { _state.Connected = true; }

                        while (_running && pipe.IsConnected)
                        {
                            int read = 0;
                            while (read < 128)
                            {
                                int n = pipe.Read(buf, read, 128 - read);
                                if (n <= 0) break;
                                read += n;
                            }
                            if (read < 128) break;

                            if (buf[0] != 0x47 || buf[1] != 0x42 || buf[2] != 0x4D || buf[3] != 0x56)
                                continue;

                            ParseFrame(buf);
                        }
                    }
                }
                catch
                {
                    // Reintenta connexio mentre l'emulador arrenca o reinicia el pipe
                }

                lock (_state.SyncRoot) { _state.Connected = false; }
                if (_running) Thread.Sleep(250);
            }
        }

        private void ParseFrame(byte[] b)
        {
            uint frame = BitConverter.ToUInt32(b, 8);
            byte nr50 = b[12];
            byte nr51 = b[13];
            byte nr52 = b[14];

            float ch1Freq = BitConverter.ToSingle(b, 16);
            int ch1Vol = b[22] & 0x0F;
            int ch1Duty = b[23] & 0x03;
            bool ch1Act = b[24] != 0;
            bool ch1Trig = b[25] != 0;

            float ch2Freq = BitConverter.ToSingle(b, 32);
            int ch2Vol = b[38] & 0x0F;
            int ch2Duty = b[39] & 0x03;
            bool ch2Act = b[40] != 0;
            bool ch2Trig = b[41] != 0;

            float ch3Freq = BitConverter.ToSingle(b, 48);
            int ch3Lvl = b[54] & 0x03;
            bool ch3Act = b[55] != 0;
            bool ch3Trig = b[56] != 0;

            float ch4Freq = BitConverter.ToSingle(b, 80);
            int ch4Vol = b[84] & 0x0F;
            bool ch4Narrow = b[85] != 0;
            bool ch4Act = b[86] != 0;
            bool ch4Trig = b[87] != 0;

            // Volums mestres NR50 (0..7 -> 0.125..1.0)
            float masterL = (((nr50 >> 4) & 0x07) + 1) / 8.0f;
            float masterR = ((nr50 & 0x07) + 1) / 8.0f;

            float a1 = ch1Act ? (ch1Vol / 15.0f) : 0.0f;
            float a2 = ch2Act ? (ch2Vol / 15.0f) : 0.0f;
            float a3 = 0.0f;
            if (ch3Act)
            {
                if (ch3Lvl == 1) a3 = 1.0f;
                else if (ch3Lvl == 2) a3 = 0.5f;
                else if (ch3Lvl == 3) a3 = 0.25f;
            }
            float a4 = ch4Act ? (ch4Vol / 15.0f) : 0.0f;

            // Encaminament estereo NR51: bits 4..7 = Left, bits 0..3 = Right
            float c1L = ((nr51 & 0x10) != 0) ? a1 * masterL : 0.0f;
            float c2L = ((nr51 & 0x20) != 0) ? a2 * masterL : 0.0f;
            float c3L = ((nr51 & 0x40) != 0) ? a3 * masterL : 0.0f;
            float c4L = ((nr51 & 0x80) != 0) ? a4 * masterL : 0.0f;

            float c1R = ((nr51 & 0x01) != 0) ? a1 * masterR : 0.0f;
            float c2R = ((nr51 & 0x02) != 0) ? a2 * masterR : 0.0f;
            float c3R = ((nr51 & 0x04) != 0) ? a3 * masterR : 0.0f;
            float c4R = ((nr51 & 0x08) != 0) ? a4 * masterR : 0.0f;

            float sumL = Math.Min(1.5f, (c1L + c2L + c3L * 1.1f + c4L * 1.2f) * 0.45f);
            float sumR = Math.Min(1.5f, (c1R + c2R + c3R * 1.1f + c4R * 1.2f) * 0.45f);
            float denom = sumL + sumR;
            float balance = (denom > 0.001f) ? ((sumR - sumL) / denom) : 0.0f;

            lock (_state.SyncRoot)
            {
                _state.FrameCounter = frame;
                _state.NR50 = nr50;
                _state.NR51 = nr51;
                _state.NR52 = nr52;

                _state.Ch1Freq = ch1Freq; _state.Ch1Vol = ch1Vol; _state.Ch1Duty = ch1Duty; _state.Ch1Active = ch1Act; _state.Ch1Trigger = ch1Trig;
                _state.Ch2Freq = ch2Freq; _state.Ch2Vol = ch2Vol; _state.Ch2Duty = ch2Duty; _state.Ch2Active = ch2Act; _state.Ch2Trigger = ch2Trig;
                _state.Ch3Freq = ch3Freq; _state.Ch3Level = ch3Lvl; _state.Ch3Active = ch3Act; _state.Ch3Trigger = ch3Trig;
                Buffer.BlockCopy(b, 64, _state.WaveRam, 0, 16);

                _state.Ch4Freq = ch4Freq; _state.Ch4Vol = ch4Vol; _state.Ch4Narrow = ch4Narrow; _state.Ch4Active = ch4Act; _state.Ch4Trigger = ch4Trig;

                _state.Ch1L = c1L; _state.Ch1R = c1R;
                _state.Ch2L = c2L; _state.Ch2R = c2R;
                _state.Ch3L = c3L; _state.Ch3R = c3R;
                _state.Ch4L = c4L; _state.Ch4R = c4R;

                _state.LeftEnergy = sumL;
                _state.RightEnergy = sumR;
                _state.StereoBalance = balance;
            }
        }

        public void Dispose()
        {
            _running = false;
        }
    }

    public sealed class WinampD3D9Engine : IDisposable
    {
        [DllImport("d3d9.dll")]
        private static extern IntPtr Direct3DCreate9(uint sdkVersion);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int ReleaseDelegate(IntPtr self);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int CreateDeviceDelegate(IntPtr self, uint adapter, int deviceType, IntPtr hFocusWindow, uint behaviorFlags, ref D3DPRESENT_PARAMETERS pp, out IntPtr returnedDevice);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int ResetDelegate(IntPtr self, ref D3DPRESENT_PARAMETERS pp);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int PresentDelegate(IntPtr self, IntPtr srcRect, IntPtr dstRect, IntPtr hDestWindowOverride, IntPtr dirtyRegion);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int BeginSceneDelegate(IntPtr self);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int EndSceneDelegate(IntPtr self);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int ClearDelegate(IntPtr self, uint count, IntPtr rects, uint flags, uint color, float z, uint stencil);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int SetRenderStateDelegate(IntPtr self, uint state, uint value);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int SetTextureDelegate(IntPtr self, uint stage, IntPtr texture);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int DrawPrimitiveUPDelegate(IntPtr self, uint primitiveType, uint primitiveCount, IntPtr vertexStreamZeroData, uint vertexStreamZeroStride);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int SetFVFDelegate(IntPtr self, uint fvf);

        private IntPtr _d3d;
        private IntPtr _device;
        private D3DPRESENT_PARAMETERS _pp;

        private ResetDelegate _fnReset;
        private PresentDelegate _fnPresent;
        private BeginSceneDelegate _fnBeginScene;
        private EndSceneDelegate _fnEndScene;
        private ClearDelegate _fnClear;
        private SetRenderStateDelegate _fnSetRenderState;
        private SetTextureDelegate _fnSetTexture;
        private DrawPrimitiveUPDelegate _fnDrawPrimitiveUP;
        private SetFVFDelegate _fnSetFVF;

        private const int MaxVertices = 32768;
        private readonly int[] _vbuf = new int[MaxVertices * 5];
        private IntPtr _vptr;
        private int _vcount;

        // Estat visual animat (Winamp Geiss / MilkDrop)
        private float _time;
        private float _tunnelZ;
        private float _smoothL;
        private float _smoothR;
        private float _smoothBal;
        private float _shockwave;
        private float _beatFlash;
        private int _lastTriggerFrame;
        private bool _firstClearDone;

        // Starfield 3D
        private readonly float[] _starX = new float[180];
        private readonly float[] _starY = new float[180];
        private readonly float[] _starZ = new float[180];
        private readonly float[] _starSide = new float[180]; // -1 esquerra, +1 dreta

        public int PresetMode { get; set; }

        public WinampD3D9Engine(IntPtr hwnd, int width, int height)
        {
            _d3d = Direct3DCreate9(32);
            if (_d3d == IntPtr.Zero)
                throw new InvalidOperationException("No s'ha pogut inicialitzar Direct3DCreate9.");

            _pp = new D3DPRESENT_PARAMETERS
            {
                BackBufferWidth = (uint)Math.Max(1, width),
                BackBufferHeight = (uint)Math.Max(1, height),
                BackBufferFormat = 22, // D3DFMT_X8R8G8B8
                BackBufferCount = 1,
                MultiSampleType = 0,
                MultiSampleQuality = 0,
                SwapEffect = 1, // D3DSWAPEFFECT_DISCARD
                hDeviceWindow = hwnd,
                Windowed = true,
                EnableAutoDepthStencil = false,
                AutoDepthStencilFormat = 0,
                Flags = 0,
                FullScreen_RefreshRateInHz = 0,
                PresentationInterval = 0x80000000u // D3DPRESENT_INTERVAL_IMMEDIATE
            };

            IntPtr vtableD3D = Marshal.ReadIntPtr(_d3d);
            var fnCreateDevice = (CreateDeviceDelegate)(object)Marshal.GetDelegateForFunctionPointer(
                Marshal.ReadIntPtr(vtableD3D, 16 * IntPtr.Size), typeof(CreateDeviceDelegate));

            // Prova acceleracio maquinari i fa fallback a software vertex processing si cal
            int hr = fnCreateDevice(_d3d, 0, 1, hwnd, 0x00000040u, ref _pp, out _device);
            if (hr < 0 || _device == IntPtr.Zero)
            {
                hr = fnCreateDevice(_d3d, 0, 1, hwnd, 0x00000020u, ref _pp, out _device);
            }
            if (hr < 0 || _device == IntPtr.Zero)
                throw new InvalidOperationException("Error creant dispositiu Direct3D9 (HRESULT: 0x" + hr.ToString("X8") + ")");

            BindDeviceVTable();
            _vptr = Marshal.AllocHGlobal(MaxVertices * 20);

            var rng = new Random(1999);
            for (int i = 0; i < _starX.Length; i++)
            {
                _starSide[i] = (i % 2 == 0) ? -1.0f : 1.0f;
                _starX[i] = _starSide[i] * (0.15f + (float)rng.NextDouble() * 1.4f);
                _starY[i] = ((float)rng.NextDouble() * 2.0f - 1.0f) * 1.1f;
                _starZ[i] = 0.2f + (float)rng.NextDouble() * 4.8f;
            }
        }

        private void BindDeviceVTable()
        {
            IntPtr vt = Marshal.ReadIntPtr(_device);
            _fnReset = (ResetDelegate)(object)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vt, 16 * IntPtr.Size), typeof(ResetDelegate));
            _fnPresent = (PresentDelegate)(object)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vt, 17 * IntPtr.Size), typeof(PresentDelegate));
            _fnBeginScene = (BeginSceneDelegate)(object)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vt, 41 * IntPtr.Size), typeof(BeginSceneDelegate));
            _fnEndScene = (EndSceneDelegate)(object)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vt, 42 * IntPtr.Size), typeof(EndSceneDelegate));
            _fnClear = (ClearDelegate)(object)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vt, 43 * IntPtr.Size), typeof(ClearDelegate));
            _fnSetRenderState = (SetRenderStateDelegate)(object)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vt, 57 * IntPtr.Size), typeof(SetRenderStateDelegate));
            _fnSetTexture = (SetTextureDelegate)(object)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vt, 65 * IntPtr.Size), typeof(SetTextureDelegate));
            _fnDrawPrimitiveUP = (DrawPrimitiveUPDelegate)(object)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vt, 83 * IntPtr.Size), typeof(DrawPrimitiveUPDelegate));
            _fnSetFVF = (SetFVFDelegate)(object)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vt, 89 * IntPtr.Size), typeof(SetFVFDelegate));
        }

        public void Resize(int width, int height)
        {
            if (_device == IntPtr.Zero || width <= 0 || height <= 0) return;
            _pp.BackBufferWidth = (uint)width;
            _pp.BackBufferHeight = (uint)height;
            _fnReset(_device, ref _pp);
            _firstClearDone = false;
        }

        private void PushVertex(float x, float y, uint color)
        {
            if (_vcount >= MaxVertices) return;
            int idx = _vcount * 5;
            _vbuf[idx] = BitConverter.ToInt32(BitConverter.GetBytes(x), 0);
            _vbuf[idx + 1] = BitConverter.ToInt32(BitConverter.GetBytes(y), 0);
            _vbuf[idx + 2] = 0; // Z
            _vbuf[idx + 3] = 1065353216; // 1.0f RHW
            _vbuf[idx + 4] = unchecked((int)color);
            _vcount++;
        }

        private void FlushLines()
        {
            if (_vcount < 2) { _vcount = 0; return; }
            Marshal.Copy(_vbuf, 0, _vptr, _vcount * 5);
            // D3DPT_LINELIST = 2
            _fnDrawPrimitiveUP(_device, 2, (uint)(_vcount / 2), _vptr, 20);
            _vcount = 0;
        }

        private void FlushTriangles()
        {
            if (_vcount < 3) { _vcount = 0; return; }
            Marshal.Copy(_vbuf, 0, _vptr, _vcount * 5);
            // D3DPT_TRIANGLELIST = 4
            _fnDrawPrimitiveUP(_device, 4, (uint)(_vcount / 3), _vptr, 20);
            _vcount = 0;
        }

        private void DrawGlowLine(float x1, float y1, float x2, float y2, uint coreColor, uint glowColor, float spread)
        {
            // Nucli brillant
            PushVertex(x1, y1, coreColor);
            PushVertex(x2, y2, coreColor);
            // Halo fosforescent Winamp
            PushVertex(x1 - spread, y1 - spread, glowColor);
            PushVertex(x2 - spread, y2 - spread, glowColor);
            PushVertex(x1 + spread, y1 + spread, glowColor);
            PushVertex(x2 + spread, y2 + spread, glowColor);
        }

        private static uint HsvToArgb(int a, float h, float s, float v)
        {
            h = h - (float)Math.Floor(h);
            float c = v * s;
            float x = c * (1.0f - Math.Abs((h * 6.0f) % 2.0f - 1.0f));
            float m = v - c;
            float r = 0, g = 0, b = 0;
            int sector = (int)(h * 6.0f);
            switch (sector)
            {
                case 0: r = c; g = x; b = 0; break;
                case 1: r = x; g = c; b = 0; break;
                case 2: r = 0; g = c; b = x; break;
                case 3: r = 0; g = x; b = c; break;
                case 4: r = x; g = 0; b = c; break;
                default: r = c; g = 0; b = x; break;
            }
            uint ir = (uint)Math.Max(0, Math.Min(255, (int)((r + m) * 255.0f)));
            uint ig = (uint)Math.Max(0, Math.Min(255, (int)((g + m) * 255.0f)));
            uint ib = (uint)Math.Max(0, Math.Min(255, (int)((b + m) * 255.0f)));
            uint ia = (uint)Math.Max(0, Math.Min(255, a));
            return (ia << 24) | (ir << 16) | (ig << 8) | ib;
        }

        public void RenderFrame(StereoAudioState state, float dt)
        {
            if (_device == IntPtr.Zero) return;
            float w = _pp.BackBufferWidth;
            float h = _pp.BackBufferHeight;
            if (w <= 1 || h <= 1) return;

            float leftE, rightE, bal;
            float c1L, c1R, c2L, c2R, c3L, c3R, c4L, c4R;
            float f1, f2, f3;
            bool trig4, trig1, trig2;
            uint frameCnt;
            byte[] wave = new byte[16];

            lock (state.SyncRoot)
            {
                leftE = state.LeftEnergy;
                rightE = state.RightEnergy;
                bal = state.StereoBalance;
                c1L = state.Ch1L; c1R = state.Ch1R;
                c2L = state.Ch2L; c2R = state.Ch2R;
                c3L = state.Ch3L; c3R = state.Ch3R;
                c4L = state.Ch4L; c4R = state.Ch4R;
                f1 = state.Ch1Freq; f2 = state.Ch2Freq; f3 = state.Ch3Freq;
                trig4 = state.Ch4Trigger; trig1 = state.Ch1Trigger; trig2 = state.Ch2Trigger;
                frameCnt = state.FrameCounter;
                Buffer.BlockCopy(state.WaveRam, 0, wave, 0, 16);
            }

            // Demo suau si encara no arriba so del pipe
            _time += dt;
            if (leftE + rightE < 0.01f)
            {
                leftE = 0.28f + 0.18f * (float)Math.Sin(_time * 2.3f);
                rightE = 0.28f + 0.18f * (float)Math.Cos(_time * 2.7f);
                bal = (rightE - leftE) / (leftE + rightE + 0.001f);
                c1L = leftE; c2R = rightE;
                c3L = 0.2f; c3R = 0.2f;
                for (int i = 0; i < 16; i++)
                    wave[i] = (byte)(((int)(8 + 6 * Math.Sin(_time * 5.0 + i * 0.6)) << 4) | (int)(8 + 6 * Math.Cos(_time * 4.0 + i * 0.5)));
            }

            _smoothL += (leftE - _smoothL) * Math.Min(1.0f, dt * 16.0f);
            _smoothR += (rightE - _smoothR) * Math.Min(1.0f, dt * 16.0f);
            _smoothBal += (bal - _smoothBal) * Math.Min(1.0f, dt * 10.0f);

            if ((trig4 || trig1 || trig2) && (int)frameCnt != _lastTriggerFrame)
            {
                _lastTriggerFrame = (int)frameCnt;
                if (trig4 && (c4L + c4R) > 0.25f)
                {
                    _shockwave = 1.0f;
                    _beatFlash = 0.85f;
                }
            }
            _shockwave = Math.Max(0.0f, _shockwave - dt * 1.8f);
            _beatFlash = Math.Max(0.0f, _beatFlash - dt * 3.5f);

            float speed = 1.4f + (_smoothL + _smoothR) * 3.8f;
            _tunnelZ += dt * speed;

            if (!_firstClearDone)
            {
                _fnClear(_device, 0, IntPtr.Zero, 1, 0xFF030108u, 1.0f, 0);
                _firstClearDone = true;
            }

            if (_fnBeginScene(_device) < 0) return;

            // Estats D3D9 base: Sense iluminacio, sense Z-buffer, FVF XYZRHW | DIFFUSE
            _fnSetTexture(_device, 0, IntPtr.Zero);
            _fnSetRenderState(_device, 137, 0); // D3DRS_LIGHTING = FALSE
            _fnSetRenderState(_device, 7, 0);   // D3DRS_ZENABLE = FALSE
            _fnSetRenderState(_device, 27, 1);  // D3DRS_ALPHABLENDENABLE = TRUE
            _fnSetFVF(_device, 0x00000044u);    // D3DFVF_XYZRHW | D3DFVF_DIFFUSE

            // 1. Persistencia fosforescent estil Winamp Geiss (vel fosc semitransparent)
            _fnSetRenderState(_device, 19, 5);  // D3DRS_SRCBLEND = D3DBLEND_SRCALPHA
            _fnSetRenderState(_device, 20, 6);  // D3DRS_DESTBLEND = D3DBLEND_INVSRCALPHA

            uint flashR = (uint)(6 + _beatFlash * 28.0f * _smoothL);
            uint flashG = (uint)(3 + _beatFlash * 12.0f);
            uint flashB = (uint)(16 + _beatFlash * 36.0f * _smoothR);
            uint veilColor = (0x2A000000u) | (flashR << 16) | (flashG << 8) | flashB;

            _vcount = 0;
            PushVertex(0, 0, veilColor); PushVertex(w, 0, veilColor); PushVertex(w, h, veilColor);
            PushVertex(0, 0, veilColor); PushVertex(w, h, veilColor); PushVertex(0, h, veilColor);
            FlushTriangles();

            // 2. Mode Additiu (SRCALPHA + ONE) per a efectes neon brillants
            _fnSetRenderState(_device, 19, 5);  // D3DBLEND_SRCALPHA
            _fnSetRenderState(_device, 20, 2);  // D3DBLEND_ONE

            float cx = w * 0.5f + _smoothBal * (w * 0.14f);
            float cy = h * 0.5f + (float)Math.Sin(_time * 1.7f) * (h * 0.03f);
            float scale = Math.Min(w, h);

            int mode = PresetMode % 4;

            // --- CAPA A: Starfield Estereo 3D (Particules Esquerra Cian / Dreta Magenta) ---
            _vcount = 0;
            for (int i = 0; i < _starX.Length; i++)
            {
                float sideEnergy = (_starSide[i] < 0) ? _smoothL : _smoothR;
                float prevZ = _starZ[i];
                _starZ[i] -= dt * (0.9f + sideEnergy * 5.2f);
                if (_starZ[i] <= 0.12f)
                {
                    _starZ[i] += 4.8f;
                    prevZ = _starZ[i] + 0.15f;
                }

                float sx1 = cx + (_starX[i] / prevZ) * scale * 0.45f;
                float sy1 = cy + (_starY[i] / prevZ) * scale * 0.45f;
                float sx2 = cx + (_starX[i] / _starZ[i]) * scale * 0.45f;
                float sy2 = cy + (_starY[i] / _starZ[i]) * scale * 0.45f;

                float fade = Math.Max(0.0f, Math.Min(1.0f, (5.0f - _starZ[i]) / 4.5f));
                float hue = (_starSide[i] < 0) ? (0.52f + 0.06f * (float)Math.Sin(_time)) : (0.91f + 0.06f * (float)Math.Cos(_time));
                uint col = HsvToArgb((int)(fade * (120 + sideEnergy * 135)), hue, 0.85f, 0.5f + sideEnergy * 0.5f);
                PushVertex(sx1, sy1, col);
                PushVertex(sx2, sy2, col);
            }
            FlushLines();

            // --- CAPA B: Tunel 3D Poligonal giratori amb inclinacio estereo (Modes 0, 2, 3) ---
            if (mode == 0 || mode == 2 || mode == 3)
            {
                _vcount = 0;
                int rings = 14;
                int sides = (mode == 3) ? 8 : 12;
                float baseRoll = _time * 0.65f + _smoothBal * 0.85f;

                for (int r = 0; r < rings; r++)
                {
                    float z = ((r - (_tunnelZ % 1.0f)) * 0.36f) + 0.35f;
                    if (z <= 0.15f) continue;
                    float depthFade = Math.Max(0.0f, Math.Min(1.0f, 1.0f - (z / 5.4f)));
                    float radiusBase = (scale * 0.48f) / z;
                    float ringTwist = baseRoll + z * 0.42f + (float)Math.Sin(_time * 1.5f + z) * 0.25f;

                    for (int s = 0; s < sides; s++)
                    {
                        float a0 = ringTwist + (s * (float)(Math.PI * 2.0 / sides));
                        float a1 = ringTwist + ((s + 1) * (float)(Math.PI * 2.0 / sides));

                        int wIdx0 = (s * 32 / sides) & 31;
                        int wIdx1 = ((s + 1) * 32 / sides) & 31;
                        float s0 = (((wIdx0 & 1) == 0 ? (wave[wIdx0 >> 1] >> 4) : (wave[wIdx0 >> 1] & 0x0F)) - 7.5f) / 7.5f;
                        float s1 = (((wIdx1 & 1) == 0 ? (wave[wIdx1 >> 1] >> 4) : (wave[wIdx1 >> 1] & 0x0F)) - 7.5f) / 7.5f;

                        // Modulacio estereo segons meitat esquerra o dreta de l'anell
                        float panWeight0 = (float)Math.Cos(a0); // -1 esquerra, +1 dreta
                        float panWeight1 = (float)Math.Cos(a1);
                        float sideAmp0 = (panWeight0 < 0) ? _smoothL : _smoothR;
                        float sideAmp1 = (panWeight1 < 0) ? _smoothL : _smoothR;

                        float r0 = radiusBase * (1.0f + s0 * 0.24f * (0.3f + sideAmp0) + _shockwave * 0.15f);
                        float r1 = radiusBase * (1.0f + s1 * 0.24f * (0.3f + sideAmp1) + _shockwave * 0.15f);

                        float x0 = cx + (float)Math.Cos(a0) * r0;
                        float y0 = cy + (float)Math.Sin(a0) * r0;
                        float x1 = cx + (float)Math.Cos(a1) * r1;
                        float y1 = cy + (float)Math.Sin(a1) * r1;

                        float hue = (panWeight0 < 0)
                            ? (0.50f + 0.10f * (float)Math.Sin(_time + z))  // Cian/Blau Esquerra
                            : (0.92f + 0.10f * (float)Math.Cos(_time + z)); // Magenta/Taronja Dreta

                        int alpha = (int)(depthFade * (70 + sideAmp0 * 165));
                        uint col = HsvToArgb(alpha, hue, 0.90f, 0.65f + sideAmp0 * 0.35f);
                        PushVertex(x0, y0, col);
                        PushVertex(x1, y1, col);
                    }
                }
                FlushLines();
            }

            // --- CAPA C: Ales d'Espectre Estereo Mirall Esquerra vs Dreta (Modes 0, 1) ---
            if (mode == 0 || mode == 1)
            {
                _vcount = 0;
                int bars = 28;
                float wingHeight = h * 0.72f;
                float startY = (h - wingHeight) * 0.5f;
                float stepY = wingHeight / bars;

                float[] leftBands = new float[bars];
                float[] rightBands = new float[bars];

                for (int i = 0; i < bars; i++)
                {
                    float t = (float)i / bars;
                    int wIdx = (i * 32 / bars) & 31;
                    float wVal = (((wIdx & 1) == 0) ? (wave[wIdx >> 1] >> 4) : (wave[wIdx >> 1] & 0x0F)) / 15.0f;

                    float env = (float)Math.Sin(t * Math.PI);
                    float pulseL = (c1L * (float)Math.Abs(Math.Sin(t * 9.0f + _time * 6.0f)) + c2L * (float)Math.Abs(Math.Cos(t * 14.0f - _time * 5.0f)));
                    float pulseR = (c1R * (float)Math.Abs(Math.Sin(t * 9.0f + _time * 6.0f)) + c2R * (float)Math.Abs(Math.Cos(t * 14.0f - _time * 5.0f)));

                    leftBands[i] = env * (pulseL * 0.65f + c3L * wVal * 0.55f + c4L * ((i % 3 == 0) ? 0.5f : 0.1f));
                    rightBands[i] = env * (pulseR * 0.65f + c3R * wVal * 0.55f + c4R * ((i % 3 == 1) ? 0.5f : 0.1f));
                }

                for (int i = 0; i < bars - 1; i++)
                {
                    float y0 = startY + i * stepY;
                    float y1 = startY + (i + 1) * stepY;
                    float t = (float)i / bars;

                    // Ala Esquerra (Cian -> Verd Acid)
                    float lx0 = 24.0f + leftBands[i] * (w * 0.34f);
                    float lx1 = 24.0f + leftBands[i + 1] * (w * 0.34f);
                    uint lCore = HsvToArgb(230, 0.53f - t * 0.16f, 0.75f, 1.0f);
                    uint lGlow = HsvToArgb(110, 0.56f - t * 0.16f, 0.95f, 0.85f);
                    DrawGlowLine(lx0, y0, lx1, y1, lCore, lGlow, 2.5f);

                    // Ala Dreta (Magenta -> Or/Taronja)
                    float rx0 = (w - 24.0f) - rightBands[i] * (w * 0.34f);
                    float rx1 = (w - 24.0f) - rightBands[i + 1] * (w * 0.34f);
                    uint rCore = HsvToArgb(230, 0.92f + t * 0.14f, 0.75f, 1.0f);
                    uint rGlow = HsvToArgb(110, 0.90f + t * 0.14f, 0.95f, 0.85f);
                    DrawGlowLine(rx0, y0, rx1, y1, rCore, rGlow, 2.5f);
                }
                FlushLines();
            }

            // --- CAPA D: Oscil-loscopi Lissajous Estereo XY (L-R vs L+R) + Caleidoscopi ---
            _vcount = 0;
            int samples = 96;
            float lissRadius = scale * (0.20f + (_smoothL + _smoothR) * 0.18f + _shockwave * 0.08f);
            float rot = _time * 0.9f + _smoothBal * 1.2f;
            float cosR = (float)Math.Cos(rot);
            float sinR = (float)Math.Sin(rot);

            int symmetry = (mode == 3) ? 4 : 1;
            for (int sym = 0; sym < symmetry; sym++)
            {
                float symAng = sym * (float)(Math.PI * 0.5);
                float cS = (float)Math.Cos(symAng);
                float sS = (float)Math.Sin(symAng);

                float prevPx = 0, prevPy = 0;
                for (int i = 0; i <= samples; i++)
                {
                    float phase = (float)i / samples * (float)(Math.PI * 2.0);
                    int wIdx = (i * 32 / samples) & 31;
                    float wNorm = (((wIdx & 1) == 0 ? (wave[wIdx >> 1] >> 4) : (wave[wIdx >> 1] & 0x0F)) - 7.5f) / 7.5f;

                    float sq1 = (float)Math.Sign(Math.Sin(phase * 2.0f + _time * 8.0f));
                    float sq2 = (float)Math.Sign(Math.Cos(phase * 3.0f - _time * 6.0f));

                    // Senyal instantani Esquerre i Dret combinant els 4 canals segons NR51
                    float sigL = (c1L * sq1 * 0.55f) + (c2L * sq2 * 0.45f) + (c3L * wNorm * 0.85f) + (c4L * (float)Math.Sin(phase * 17.0f + _time * 30.0f) * 0.35f);
                    float sigR = (c1R * sq2 * 0.55f) + (c2R * sq1 * 0.45f) + (c3R * wNorm * 0.85f) + (c4R * (float)Math.Cos(phase * 19.0f - _time * 28.0f) * 0.35f);

                    // Eixos Lissajous: X = diferencia estereo (R - L), Y = suma mono (L + R)
                    float lx = (sigR - sigL) * 1.15f + (float)Math.Cos(phase) * 0.25f;
                    float ly = (sigL + sigR) * 0.75f + (float)Math.Sin(phase) * 0.25f;

                    // Rotacio suau i simetria caleidoscopica
                    float rx = (lx * cosR - ly * sinR);
                    float ry = (lx * sinR + ly * cosR);
                    float fx = (rx * cS - ry * sS) * lissRadius + cx;
                    float fy = (rx * sS + ry * cS) * lissRadius + cy;

                    if (i > 0)
                    {
                        float hue = ((float)i / samples) + _time * 0.25f;
                        uint core = HsvToArgb(245, hue, 0.55f, 1.0f);
                        uint glow = HsvToArgb(120, hue + 0.08f, 0.95f, 0.95f);
                        DrawGlowLine(prevPx, prevPy, fx, fy, core, glow, 2.2f);
                    }
                    prevPx = fx;
                    prevPy = fy;
                }
            }
            FlushLines();

            _fnEndScene(_device);
            _fnPresent(_device, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
        }

        public void Dispose()
        {
            if (_vptr != IntPtr.Zero) { Marshal.FreeHGlobal(_vptr); _vptr = IntPtr.Zero; }
            if (_device != IntPtr.Zero)
            {
                IntPtr vt = Marshal.ReadIntPtr(_device);
                var rel = (ReleaseDelegate)(object)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vt, 2 * IntPtr.Size), typeof(ReleaseDelegate));
                rel(_device);
                _device = IntPtr.Zero;
            }
            if (_d3d != IntPtr.Zero)
            {
                IntPtr vt = Marshal.ReadIntPtr(_d3d);
                var rel = (ReleaseDelegate)(object)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vt, 2 * IntPtr.Size), typeof(ReleaseDelegate));
                rel(_d3d);
                _d3d = IntPtr.Zero;
            }
        }
    }
}
"@

Add-Type -TypeDefinition $csharpD3D9 -Language CSharp

$state  = New-Object GbWinampStereo99.StereoAudioState
$reader = New-Object GbWinampStereo99.PipeTelemetryReader($state)

$form = New-Object System.Windows.Forms.Form
$form.Text = "GbCgbV9Dev - Winamp Stereo 99 (Direct3D 9)"
$form.ClientSize = New-Object System.Drawing.Size(960, 600)
$form.StartPosition = "CenterScreen"
$form.BackColor = [System.Drawing.Color]::Black

$hud = New-Object System.Windows.Forms.Label
$hud.AutoSize = $true
$hud.Location = New-Object System.Drawing.Point(12, 10)
$hud.ForeColor = [System.Drawing.Color]::Cyan
$hud.BackColor = [System.Drawing.Color]::FromArgb(140, 8, 12, 24)
$hud.Font = New-Object System.Drawing.Font("Consolas", 9.5, [System.Drawing.FontStyle]::Bold)
$hud.Text = "WINAMP STEREO 99 [D3D9] | [Espai] Mode  [F] Pantalla completa  [H] HUD  [Esc] Sortir"
$form.Controls.Add($hud)

$script:isFullscreen = $false
$script:savedBounds  = $form.Bounds
$script:savedBorder  = $form.FormBorderStyle

$form.Add_KeyDown({
    param($s, $e)
    switch ($e.KeyCode) {
        ([System.Windows.Forms.Keys]::Space) { $engine.PresetMode++ }
        ([System.Windows.Forms.Keys]::M)     { $engine.PresetMode++ }
        ([System.Windows.Forms.Keys]::H)     { $hud.Visible = -not $hud.Visible }
        ([System.Windows.Forms.Keys]::Escape){ $form.Close() }
        ([System.Windows.Forms.Keys]::F) {
            if (-not $script:isFullscreen) {
                $script:savedBounds = $form.Bounds
                $script:savedBorder = $form.FormBorderStyle
                $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
                $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal
                $form.Bounds = [System.Windows.Forms.Screen]::FromControl($form).Bounds
                $script:isFullscreen = $true
            } else {
                $form.FormBorderStyle = $script:savedBorder
                $form.Bounds = $script:savedBounds
                $script:isFullscreen = $false
            }
        }
        ([System.Windows.Forms.Keys]::F11) {
            if (-not $script:isFullscreen) {
                $script:savedBounds = $form.Bounds
                $script:savedBorder = $form.FormBorderStyle
                $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
                $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal
                $form.Bounds = [System.Windows.Forms.Screen]::FromControl($form).Bounds
                $script:isFullscreen = $true
            } else {
                $form.FormBorderStyle = $script:savedBorder
                $form.Bounds = $script:savedBounds
                $script:isFullscreen = $false
            }
        }
    }
})

$form.Show()
$engine = New-Object GbWinampStereo99.WinampD3D9Engine($form.Handle, $form.ClientSize.Width, $form.ClientSize.Height)

$form.Add_Resize({
    if ($null -ne $engine -and $form.WindowState -ne [System.Windows.Forms.FormWindowState]::Minimized) {
        $engine.Resize($form.ClientSize.Width, $form.ClientSize.Height)
    }
})

$presetNames = @("FULL RAVE ESTEREO", "ALES + LISSAJOUS XY", "TUNEL HIPERESPAI 3D", "CALEIDOSCOPI MILKDROP")
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$lastSec = $sw.Elapsed.TotalSeconds
$hudTick = 0

try {
    while ($form.Visible) {
        [System.Windows.Forms.Application]::DoEvents()
        if (-not $form.Visible) { break }

        $now = $sw.Elapsed.TotalSeconds
        $dt = [float]([Math]::Min(0.05, [Math]::Max(0.001, $now - $lastSec)))
        $lastSec = $now

        $engine.RenderFrame($state, $dt)

        $hudTick++
        if ($hud.Visible -and ($hudTick % 6) -eq 0) {
            $nr51 = $state.NR51
            $c1Pan = "$(if($nr51 -band 0x10){'L'}else{'-'})/$(if($nr51 -band 0x01){'R'}else{'-'})"
            $c2Pan = "$(if($nr51 -band 0x20){'L'}else{'-'})/$(if($nr51 -band 0x02){'R'}else{'-'})"
            $c3Pan = "$(if($nr51 -band 0x40){'L'}else{'-'})/$(if($nr51 -band 0x04){'R'}else{'-'})"
            $c4Pan = "$(if($nr51 -band 0x80){'L'}else{'-'})/$(if($nr51 -band 0x08){'R'}else{'-'})"
            $lBar = "#" * [int]([Math]::Min(12, [Math]::Round($state.LeftEnergy * 10)))
            $rBar = "#" * [int]([Math]::Min(12, [Math]::Round($state.RightEnergy * 10)))
            $pName = $presetNames[$engine.PresetMode % 4]
            $link = if ($state.Connected) { "PIPE OK" } else { "DEMO" }
            $hud.Text = "[$link] $pName | L[$($lBar.PadRight(12))] R[$($rBar.PadRight(12))] | NR51 CH1:$c1Pan CH2:$c2Pan CH3:$c3Pan CH4:$c4Pan | [Espai]Mode [F]Full [H]HUD"
        }

        [System.Threading.Thread]::Sleep(1)
    }
}
finally {
    $reader.Dispose()
    $engine.Dispose()
}