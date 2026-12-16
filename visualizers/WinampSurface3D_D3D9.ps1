# ==============================================================================
# WinampSurface3D_D3D9.ps1
# Superficie 3D deformable en temps real estil Winamp Geiss / MilkDrop (D3D9)
# Llegeix el Named Pipe \\.\pipe\GbCgbV9Dev_MusicVis (Protocol GBMV v1)
# ==============================================================================

$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$csharpSurfaceD3D9 = @"
using System;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Threading;

namespace GbWinampSurface3D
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

    public sealed class StereoSurfaceState
    {
        public readonly object SyncRoot = new object();
        public bool Connected;
        public uint FrameCounter;
        public byte NR50 = 0x77;
        public byte NR51 = 0xFF;
        public byte NR52 = 0x80;

        public float Ch1Freq;
        public int Ch1Vol;
        public bool Ch1Active;
        public bool Ch1Trigger;

        public float Ch2Freq;
        public int Ch2Vol;
        public bool Ch2Active;
        public bool Ch2Trigger;

        public float Ch3Freq;
        public int Ch3Level;
        public bool Ch3Active;
        public bool Ch3Trigger;
        public readonly byte[] WaveRam = new byte[16];

        public float Ch4Freq;
        public int Ch4Vol;
        public bool Ch4Active;
        public bool Ch4Trigger;

        public float LeftEnergy;
        public float RightEnergy;
        public float StereoBalance;

        public float Ch1L, Ch1R;
        public float Ch2L, Ch2R;
        public float Ch3L, Ch3R;
        public float Ch4L, Ch4R;
    }

    public sealed class PipeSurfaceClient : IDisposable
    {
        private readonly StereoSurfaceState _state;
        private readonly Thread _thread;
        private volatile bool _running = true;

        public PipeSurfaceClient(StereoSurfaceState state)
        {
            _state = state;
            _thread = new Thread(ReadLoop);
            _thread.IsBackground = true;
            _thread.Name = "GbmvSurface3DPipe";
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

                            ParsePacket(buf);
                        }
                    }
                }
                catch
                {
                }

                lock (_state.SyncRoot) { _state.Connected = false; }
                if (_running) Thread.Sleep(250);
            }
        }

        private void ParsePacket(byte[] b)
        {
            uint frame = BitConverter.ToUInt32(b, 8);
            byte nr50 = b[12];
            byte nr51 = b[13];
            byte nr52 = b[14];

            float ch1Freq = BitConverter.ToSingle(b, 16);
            int ch1Vol = b[22] & 0x0F;
            bool ch1Act = b[24] != 0;
            bool ch1Trig = b[25] != 0;

            float ch2Freq = BitConverter.ToSingle(b, 32);
            int ch2Vol = b[38] & 0x0F;
            bool ch2Act = b[40] != 0;
            bool ch2Trig = b[41] != 0;

            float ch3Freq = BitConverter.ToSingle(b, 48);
            int ch3Lvl = b[54] & 0x03;
            bool ch3Act = b[55] != 0;
            bool ch3Trig = b[56] != 0;

            float ch4Freq = BitConverter.ToSingle(b, 80);
            int ch4Vol = b[84] & 0x0F;
            bool ch4Act = b[86] != 0;
            bool ch4Trig = b[87] != 0;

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

            float c1L = ((nr51 & 0x10) != 0) ? a1 * masterL : 0.0f;
            float c2L = ((nr51 & 0x20) != 0) ? a2 * masterL : 0.0f;
            float c3L = ((nr51 & 0x40) != 0) ? a3 * masterL : 0.0f;
            float c4L = ((nr51 & 0x80) != 0) ? a4 * masterL : 0.0f;

            float c1R = ((nr51 & 0x01) != 0) ? a1 * masterR : 0.0f;
            float c2R = ((nr51 & 0x02) != 0) ? a2 * masterR : 0.0f;
            float c3R = ((nr51 & 0x04) != 0) ? a3 * masterR : 0.0f;
            float c4R = ((nr51 & 0x08) != 0) ? a4 * masterR : 0.0f;

            float sumL = Math.Min(1.5f, (c1L + c2L + c3L * 1.15f + c4L * 1.25f) * 0.45f);
            float sumR = Math.Min(1.5f, (c1R + c2R + c3R * 1.15f + c4R * 1.25f) * 0.45f);
            float denom = sumL + sumR;
            float balance = (denom > 0.001f) ? ((sumR - sumL) / denom) : 0.0f;

            lock (_state.SyncRoot)
            {
                _state.FrameCounter = frame;
                _state.NR50 = nr50;
                _state.NR51 = nr51;
                _state.NR52 = nr52;

                _state.Ch1Freq = ch1Freq; _state.Ch1Vol = ch1Vol; _state.Ch1Active = ch1Act; _state.Ch1Trigger = ch1Trig;
                _state.Ch2Freq = ch2Freq; _state.Ch2Vol = ch2Vol; _state.Ch2Active = ch2Act; _state.Ch2Trigger = ch2Trig;
                _state.Ch3Freq = ch3Freq; _state.Ch3Level = ch3Lvl; _state.Ch3Active = ch3Act; _state.Ch3Trigger = ch3Trig;
                Buffer.BlockCopy(b, 64, _state.WaveRam, 0, 16);

                _state.Ch4Freq = ch4Freq; _state.Ch4Vol = ch4Vol; _state.Ch4Active = ch4Act; _state.Ch4Trigger = ch4Trig;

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

    public sealed class Surface3DD3D9Engine : IDisposable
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

        // Malla 3D de la superficie deformable
        private const int GridCols = 42;
        private const int GridRows = 34;
        private readonly float[] _projX = new float[GridCols * GridRows];
        private readonly float[] _projY = new float[GridCols * GridRows];
        private readonly float[] _heightMap = new float[GridCols * GridRows];
        private readonly uint[] _lineColors = new uint[GridCols * GridRows];
        private readonly uint[] _fillColors = new uint[GridCols * GridRows];
        private readonly bool[] _visMask = new bool[GridCols * GridRows];

        // Particules / espurnes que pugen dels cims
        private const int ParticleCount = 120;
        private readonly float[] _pX = new float[ParticleCount];
        private readonly float[] _pY = new float[ParticleCount];
        private readonly float[] _pZ = new float[ParticleCount];
        private readonly float[] _pVy = new float[ParticleCount];
        private readonly float[] _pLife = new float[ParticleCount];
        private readonly float[] _pSide = new float[ParticleCount];
        private readonly Random _rng = new Random(2000);

        // Animacio i camara
        private float _time;
        private float _scrollZ;
        private float _smoothL;
        private float _smoothR;
        private float _smoothBal;
        private float _shockRadius;
        private float _shockStrength;
        private float _beatFlash;
        private int _lastTriggerFrame;
        private bool _firstClearDone;

        public int SurfacePreset { get; set; }

        public Surface3DD3D9Engine(IntPtr hwnd, int width, int height)
        {
            _d3d = Direct3DCreate9(32);
            if (_d3d == IntPtr.Zero)
                throw new InvalidOperationException("No s'ha pogut inicialitzar Direct3DCreate9.");

            _pp = new D3DPRESENT_PARAMETERS
            {
                BackBufferWidth = (uint)Math.Max(1, width),
                BackBufferHeight = (uint)Math.Max(1, height),
                BackBufferFormat = 22,
                BackBufferCount = 1,
                MultiSampleType = 0,
                MultiSampleQuality = 0,
                SwapEffect = 1,
                hDeviceWindow = hwnd,
                Windowed = true,
                EnableAutoDepthStencil = false,
                AutoDepthStencilFormat = 0,
                Flags = 0,
                FullScreen_RefreshRateInHz = 0,
                PresentationInterval = 0x80000000u
            };

            IntPtr vtableD3D = Marshal.ReadIntPtr(_d3d);
            var fnCreateDevice = (CreateDeviceDelegate)(object)Marshal.GetDelegateForFunctionPointer(
                Marshal.ReadIntPtr(vtableD3D, 16 * IntPtr.Size), typeof(CreateDeviceDelegate));

            int hr = fnCreateDevice(_d3d, 0, 1, hwnd, 0x00000040u, ref _pp, out _device);
            if (hr < 0 || _device == IntPtr.Zero)
                hr = fnCreateDevice(_d3d, 0, 1, hwnd, 0x00000020u, ref _pp, out _device);
            if (hr < 0 || _device == IntPtr.Zero)
                throw new InvalidOperationException("Error creant dispositiu Direct3D9 (HRESULT: 0x" + hr.ToString("X8") + ")");

            BindDeviceVTable();
            _vptr = Marshal.AllocHGlobal(MaxVertices * 20);

            for (int i = 0; i < ParticleCount; i++)
            {
                RespawnParticle(i, true);
            }
        }

        private void RespawnParticle(int idx, bool randomY)
        {
            _pSide[idx] = (idx % 2 == 0) ? -1.0f : 1.0f;
            _pX[idx] = _pSide[idx] * (0.15f + (float)_rng.NextDouble() * 1.9f);
            _pZ[idx] = ((float)_rng.NextDouble() * 2.0f - 1.0f) * 2.1f;
            _pY[idx] = randomY ? ((float)_rng.NextDouble() * 1.4f) : 0.05f;
            _pVy[idx] = 0.35f + (float)_rng.NextDouble() * 0.85f;
            _pLife[idx] = 0.3f + (float)_rng.NextDouble() * 0.7f;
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
            _vbuf[idx + 2] = 0;
            _vbuf[idx + 3] = 1065353216;
            _vbuf[idx + 4] = unchecked((int)color);
            _vcount++;
        }

        private void FlushLines()
        {
            if (_vcount < 2) { _vcount = 0; return; }
            Marshal.Copy(_vbuf, 0, _vptr, _vcount * 5);
            _fnDrawPrimitiveUP(_device, 2, (uint)(_vcount / 2), _vptr, 20);
            _vcount = 0;
        }

        private void FlushTriangles()
        {
            if (_vcount < 3) { _vcount = 0; return; }
            Marshal.Copy(_vbuf, 0, _vptr, _vcount * 5);
            _fnDrawPrimitiveUP(_device, 4, (uint)(_vcount / 3), _vptr, 20);
            _vcount = 0;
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

        private static bool ProjectPoint(
            float wx, float wy, float wzRel,
            float cosYaw, float sinYaw,
            float cosPitch, float sinPitch,
            float cosRoll, float sinRoll,
            float camDist, float fov, float cx, float cy,
            out float sx, out float sy)
        {
            // 1. Yaw al voltant de Y
            float x1 = wx * cosYaw - wzRel * sinYaw;
            float z1 = wx * sinYaw + wzRel * cosYaw;

            // 2. Pitch (inclinacio de camara per veure la superficie des de dalt)
            float y2 = wy * cosPitch + z1 * sinPitch;
            float z2 = -wy * sinPitch + z1 * cosPitch + camDist;

            if (z2 <= 0.35f)
            {
                sx = 0; sy = 0;
                return false;
            }

            // 3. Projeccio perspectiva
            float px = (x1 / z2) * fov;
            float py = -(y2 / z2) * fov;

            // 4. Roll estereo al voltant del centre de pantalla
            sx = cx + (px * cosRoll - py * sinRoll);
            sy = cy + (px * sinRoll + py * cosRoll);
            return true;
        }

        public void RenderFrame(StereoSurfaceState state, float dt)
        {
            if (_device == IntPtr.Zero) return;
            float w = _pp.BackBufferWidth;
            float h = _pp.BackBufferHeight;
            if (w <= 1 || h <= 1) return;

            float leftE, rightE, bal;
            float c1L, c1R, c2L, c2R, c3L, c3R, c4L, c4R;
            float f1, f2, f3;
            bool trig1, trig2, trig3, trig4;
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
                trig1 = state.Ch1Trigger; trig2 = state.Ch2Trigger; trig3 = state.Ch3Trigger; trig4 = state.Ch4Trigger;
                frameCnt = state.FrameCounter;
                Buffer.BlockCopy(state.WaveRam, 0, wave, 0, 16);
            }

            _time += dt;

            // Mode demo suau si encara no arriba senyal del pipe
            if (leftE + rightE < 0.01f)
            {
                leftE = 0.30f + 0.20f * (float)Math.Sin(_time * 2.1f);
                rightE = 0.30f + 0.20f * (float)Math.Cos(_time * 2.5f);
                bal = (rightE - leftE) / (leftE + rightE + 0.001f);
                c1L = leftE; c2R = rightE;
                c3L = 0.25f; c3R = 0.25f;
                f1 = 440.0f; f2 = 660.0f; f3 = 220.0f;
                for (int i = 0; i < 16; i++)
                {
                    int hi = (int)(8 + 6.5 * Math.Sin(_time * 4.5 + i * 0.55));
                    int lo = (int)(8 + 6.5 * Math.Cos(_time * 3.8 + i * 0.45));
                    wave[i] = (byte)((hi << 4) | (lo & 0x0F));
                }
            }

            _smoothL += (leftE - _smoothL) * Math.Min(1.0f, dt * 15.0f);
            _smoothR += (rightE - _smoothR) * Math.Min(1.0f, dt * 15.0f);
            _smoothBal += (bal - _smoothBal) * Math.Min(1.0f, dt * 9.0f);

            if ((trig4 || trig1 || trig2 || trig3) && (int)frameCnt != _lastTriggerFrame)
            {
                _lastTriggerFrame = (int)frameCnt;
                if (trig4 && (c4L + c4R) > 0.20f)
                {
                    _shockRadius = 0.05f;
                    _shockStrength = Math.Min(1.2f, (c4L + c4R) * 0.85f);
                    _beatFlash = 0.75f;
                }
                else if ((trig1 || trig2) && _shockStrength < 0.25f)
                {
                    _shockRadius = 0.05f;
                    _shockStrength = 0.45f;
                }
            }

            _shockRadius += dt * 3.4f;
            _shockStrength = Math.Max(0.0f, _shockStrength - dt * 1.15f);
            _beatFlash = Math.Max(0.0f, _beatFlash - dt * 3.2f);

            float travelSpeed = 1.2f + (_smoothL + _smoothR) * 3.2f;
            _scrollZ += dt * travelSpeed;

            if (!_firstClearDone)
            {
                _fnClear(_device, 0, IntPtr.Zero, 1, 0xFF04020Au, 1.0f, 0);
                _firstClearDone = true;
            }

            if (_fnBeginScene(_device) < 0) return;

            _fnSetTexture(_device, 0, IntPtr.Zero);
            _fnSetRenderState(_device, 137, 0); // LIGHTING = FALSE
            _fnSetRenderState(_device, 7, 0);   // ZENABLE = FALSE
            _fnSetRenderState(_device, 27, 1);  // ALPHABLENDENABLE = TRUE
            _fnSetFVF(_device, 0x00000044u);    // XYZRHW | DIFFUSE

            // 1. Persistencia Winamp Geiss (vel fosc semitransparent per deixar estela)
            _fnSetRenderState(_device, 19, 5);  // SRCALPHA
            _fnSetRenderState(_device, 20, 6);  // INVSRCALPHA

            uint vR = (uint)(5 + _beatFlash * 22.0f * _smoothL);
            uint vG = (uint)(3 + _beatFlash * 10.0f);
            uint vB = (uint)(14 + _beatFlash * 30.0f * _smoothR);
            uint veil = 0x36000000u | (vR << 16) | (vG << 8) | vB;

            _vcount = 0;
            PushVertex(0, 0, veil); PushVertex(w, 0, veil); PushVertex(w, h, veil);
            PushVertex(0, 0, veil); PushVertex(w, h, veil); PushVertex(0, h, veil);
            FlushTriangles();

            // 2. Mode Additiu neó per a tota la geometria 3D
            _fnSetRenderState(_device, 19, 5);  // SRCALPHA
            _fnSetRenderState(_device, 20, 2);  // ONE

            int preset = SurfacePreset % 4;
            float fov = Math.Min(w, h) * 0.92f;
            float shakeX = (_beatFlash > 0.05f) ? ((float)Math.Sin(_time * 67.0f) * _beatFlash * 6.0f) : 0.0f;
            float shakeY = (_beatFlash > 0.05f) ? ((float)Math.Cos(_time * 73.0f) * _beatFlash * 5.0f) : 0.0f;
            float cx = w * 0.5f + _smoothBal * (w * 0.08f) + shakeX;
            float cy = h * 0.56f + shakeY;

            // Parametres de camara segons preset
            float yaw = (preset == 1) ? (_time * 0.35f) : ((float)Math.Sin(_time * 0.42f) * 0.32f + _smoothBal * 0.25f);
            float pitch = (preset == 2) ? 0.62f : (0.44f + (float)Math.Sin(_time * 0.31f) * 0.07f);
            float roll = _smoothBal * 0.22f + (float)Math.Sin(_time * 0.5f) * 0.05f;
            float camDist = (preset == 2) ? 4.8f : 4.35f;

            float cosYaw = (float)Math.Cos(yaw), sinYaw = (float)Math.Sin(yaw);
            float cosPitch = (float)Math.Cos(pitch), sinPitch = (float)Math.Sin(pitch);
            float cosRoll = (float)Math.Cos(roll), sinRoll = (float)Math.Sin(roll);

            // Factors de freqüència normalitzats
            float k1 = Math.Max(1.5f, Math.Min(9.0f, f1 / 140.0f));
            float k2 = Math.Max(1.5f, Math.Min(9.0f, f2 / 160.0f));

            // Calcula la malla d'altures 3D i la projeccio pantalla
            float maxPeakY = 0.0f;
            float peak1X = -0.8f, peak1Y = 0.3f, peak1Z = 0.0f;
            float peak2X = 0.8f, peak2Y = 0.3f, peak2Z = 0.0f;

            for (int r = 0; r < GridRows; r++)
            {
                float nz = (float)r / (GridRows - 1);      // 0 (a prop) .. 1 (lluny)
                float wzRel = (nz - 0.5f) * 4.4f;          // -2.2 .. +2.2
                float zTravel = wzRel + _scrollZ;

                int wIdx = (r * 32 / GridRows) & 31;
                float waveSample = (((wIdx & 1) == 0 ? (wave[wIdx >> 1] >> 4) : (wave[wIdx >> 1] & 0x0F)) - 7.5f) / 7.5f;

                for (int c = 0; c < GridCols; c++)
                {
                    int idx = r * GridCols + c;
                    float nx = (float)c / (GridCols - 1);  // 0 (esquerra) .. 1 (dreta)
                    float wx = (nx - 0.5f) * 4.8f;         // -2.4 .. +2.4

                    // Pes estereo suau entre canal esquerre (-1) i dret (+1)
                    float rightWeight = nx;
                    float leftWeight = 1.0f - nx;

                    float ch1Side = c1L * leftWeight + c1R * rightWeight;
                    float ch2Side = c2L * leftWeight + c2R * rightWeight;
                    float ch3Side = c3L * leftWeight + c3R * rightWeight;
                    float ch4Side = c4L * leftWeight + c4R * rightWeight;

                    float distCenter = (float)Math.Sqrt(wx * wx + wzRel * wzRel);

                    // Deformacio principal segons el preset
                    float wy = 0.0f;
                    if (preset == 0)
                    {
                        // Preset 0: Terreny Stereo Waves + WaveRAM
                        float w1 = (float)Math.Sin(wx * k1 * 0.85f + _time * 4.2f) * (float)Math.Cos(zTravel * 2.1f) * ch1Side * 0.72f;
                        float w2 = (float)Math.Cos(wx * k2 * 0.75f - zTravel * 2.8f) * ch2Side * 0.65f;
                        float w3 = waveSample * (float)Math.Cos(wx * 1.4f) * ch3Side * 0.85f;
                        float valley = (Math.Abs(wx) * 0.14f) * (leftWeight * _smoothL + rightWeight * _smoothR);
                        wy = w1 + w2 + w3 + valley;
                    }
                    else if (preset == 1)
                    {
                        // Preset 1: Vòrtex / Embut 3D giratori
                        float angle = (float)Math.Atan2(wzRel, wx);
                        float spiral = (float)Math.Sin(distCenter * 4.5f - _time * 5.0f + angle * 3.0f);
                        wy = spiral * (ch1Side * 0.55f + ch2Side * 0.55f) + waveSample * ch3Side * 0.75f - (0.35f / (distCenter + 0.45f)) * (_smoothL + _smoothR);
                    }
                    else if (preset == 2)
                    {
                        // Preset 2: Canyó Synthwave amb crestes laterals estereo
                        float ridge = (float)Math.Pow(Math.Abs(wx) / 2.4f, 1.7f) * (leftWeight * _smoothL + rightWeight * _smoothR) * 1.65f;
                        float pulse = (float)Math.Sin(zTravel * 3.6f + _time * 4.0f) * (ch1Side + ch2Side) * 0.48f;
                        wy = ridge + pulse + waveSample * ch3Side * 0.60f;
                    }
                    else
                    {
                        // Preset 3: Interferència de plasma MilkDrop
                        float p1 = (float)Math.Sin((wx + 1.1f) * 3.2f + _time * 4.8f) * (c1L + c3L) * 0.55f;
                        float p2 = (float)Math.Cos((wx - 1.1f) * 3.2f - _time * 4.8f) * (c2R + c3R) * 0.55f;
                        float p3 = (float)Math.Sin(zTravel * 3.0f + wx * 2.0f) * waveSample * (ch3Side + 0.15f) * 0.65f;
                        wy = p1 + p2 + p3;
                    }

                    // Ona de xoc radial del Canal 4 (Soroll / Percussio)
                    if (_shockStrength > 0.01f)
                    {
                        float dRing = Math.Abs(distCenter - _shockRadius);
                        if (dRing < 0.65f)
                        {
                            float bell = (float)Math.Cos((dRing / 0.65f) * Math.PI * 0.5);
                            wy += bell * bell * _shockStrength * (0.55f + ch4Side * 0.45f);
                        }
                    }

                    _heightMap[idx] = wy;

                    // Registra els cims esquerre i dret per ancorar els raigs del nucli
                    if (nx < 0.45f && wy > peak1Y) { peak1Y = wy; peak1X = wx; peak1Z = wzRel; }
                    if (nx > 0.55f && wy > peak2Y) { peak2Y = wy; peak2X = wx; peak2Z = wzRel; }
                    if (wy > maxPeakY) maxPeakY = wy;

                    float sx, sy;
                    _visMask[idx] = ProjectPoint(wx, wy, wzRel, cosYaw, sinYaw, cosPitch, sinPitch, cosRoll, sinRoll, camDist, fov, cx, cy, out sx, out sy);
                    _projX[idx] = sx;
                    _projY[idx] = sy;

                    // Color neó estereo: Esquerra Cian/Verd (hue ~0.50) <-> Dreta Magenta/Or (hue ~0.94)
                    float hueBase = (0.52f * leftWeight) + (0.95f * rightWeight);
                    float hueShift = wy * 0.14f + (float)Math.Sin(_time * 0.7f + nz * 2.0f) * 0.05f;
                    float depthFade = 1.0f - (nz * 0.52f);
                    float peakBoost = Math.Max(0.0f, Math.Min(1.0f, Math.Abs(wy) * 1.15f));

                    int lineAlpha = (int)(depthFade * (95 + peakBoost * 155));
                    int fillAlpha = (int)(depthFade * (14 + peakBoost * 38));

                    _lineColors[idx] = HsvToArgb(lineAlpha, hueBase + hueShift, 0.88f - peakBoost * 0.25f, 0.65f + peakBoost * 0.35f);
                    _fillColors[idx] = HsvToArgb(fillAlpha, hueBase + hueShift + 0.04f, 0.95f, 0.55f + peakBoost * 0.45f);
                }
            }

            // --- PASSADA 1: Poligons translúcids de la superficie 3D ---
            _vcount = 0;
            for (int r = 0; r < GridRows - 1; r++)
            {
                for (int c = 0; c < GridCols - 1; c++)
                {
                    int i00 = r * GridCols + c;
                    int i10 = i00 + 1;
                    int i01 = i00 + GridCols;
                    int i11 = i01 + 1;

                    if (!(_visMask[i00] && _visMask[i10] && _visMask[i01] && _visMask[i11])) continue;

                    PushVertex(_projX[i00], _projY[i00], _fillColors[i00]);
                    PushVertex(_projX[i10], _projY[i10], _fillColors[i10]);
                    PushVertex(_projX[i11], _projY[i11], _fillColors[i11]);

                    PushVertex(_projX[i00], _projY[i00], _fillColors[i00]);
                    PushVertex(_projX[i11], _projY[i11], _fillColors[i11]);
                    PushVertex(_projX[i01], _projY[i01], _fillColors[i01]);
                }
            }
            FlushTriangles();

            // --- PASSADA 2: Reixeta Wireframe Neó de la superficie 3D ---
            _vcount = 0;
            for (int r = 0; r < GridRows; r++)
            {
                for (int c = 0; c < GridCols; c++)
                {
                    int idx = r * GridCols + c;
                    if (!_visMask[idx]) continue;

                    if (c < GridCols - 1 && _visMask[idx + 1])
                    {
                        PushVertex(_projX[idx], _projY[idx], _lineColors[idx]);
                        PushVertex(_projX[idx + 1], _projY[idx + 1], _lineColors[idx + 1]);
                    }
                    if (r < GridRows - 1 && _visMask[idx + GridCols])
                    {
                        PushVertex(_projX[idx], _projY[idx], _lineColors[idx]);
                        PushVertex(_projX[idx + GridCols], _projY[idx + GridCols], _lineColors[idx + GridCols]);
                    }
                }
            }
            FlushLines();

            // --- PASSADA 3: Torres d'espectre a l'horitzó + Nucli flotant + Espurnes ---
            _vcount = 0;

            // 3A. Torres d'espectre estereo a l'horitzó (fila posterior r = GridRows - 1)
            int backRow = GridRows - 1;
            for (int c = 1; c < GridCols - 1; c += 2)
            {
                int idx = backRow * GridCols + c;
                if (!_visMask[idx]) continue;

                float nx = (float)c / (GridCols - 1);
                float wx = (nx - 0.5f) * 4.8f;
                float sideAmp = (nx < 0.5f) ? _smoothL : _smoothR;
                float barH = 0.12f + sideAmp * (0.45f + 0.55f * (float)Math.Abs(Math.Sin(c * 0.45f + _time * 5.0f)));
                float topY = _heightMap[idx] + barH;

                float bx, by, tx, ty;
                if (ProjectPoint(wx, topY, 2.2f, cosYaw, sinYaw, cosPitch, sinPitch, cosRoll, sinRoll, camDist, fov, cx, cy, out tx, out ty))
                {
                    bx = _projX[idx];
                    by = _projY[idx];
                    uint barCol = (nx < 0.5f)
                        ? HsvToArgb(190, 0.51f, 0.85f, 1.0f)
                        : HsvToArgb(190, 0.93f, 0.85f, 1.0f);

                    PushVertex(bx - 2.0f, by, barCol); PushVertex(tx - 2.0f, ty, barCol);
                    PushVertex(bx + 2.0f, by, barCol); PushVertex(tx + 2.0f, ty, barCol);
                    PushVertex(tx - 3.0f, ty, barCol); PushVertex(tx + 3.0f, ty, barCol);
                }
            }

            // 3B. Nucli d'energia estereo flotant sobre la superficie + raigs als cims
            float orbX = _smoothBal * 0.75f;
            float orbY = 1.05f + (float)Math.Sin(_time * 2.6f) * 0.14f + (_smoothL + _smoothR) * 0.22f;
            float orbZ = (float)Math.Cos(_time * 1.4f) * 0.35f;
            float osx, osy;
            if (ProjectPoint(orbX, orbY, orbZ, cosYaw, sinYaw, cosPitch, sinPitch, cosRoll, sinRoll, camDist, fov, cx, cy, out osx, out osy))
            {
                float orbRad = 14.0f + (_smoothL + _smoothR) * 18.0f + _beatFlash * 12.0f;
                int segs = 16;
                for (int s = 0; s < segs; s++)
                {
                    float a0 = _time * 2.2f + s * (float)(Math.PI * 2.0 / segs);
                    float a1 = _time * 2.2f + (s + 1) * (float)(Math.PI * 2.0 / segs);
                    uint oCol = HsvToArgb(210, (float)s / segs + _time * 0.3f, 0.75f, 1.0f);
                    PushVertex(osx + (float)Math.Cos(a0) * orbRad, osy + (float)Math.Sin(a0) * orbRad, oCol);
                    PushVertex(osx + (float)Math.Cos(a1) * orbRad, osy + (float)Math.Sin(a1) * orbRad, oCol);
                }

                // Raigs làser des del nucli cap als cims esquerre i dret del terreny
                float p1sx, p1sy, p2sx, p2sy;
                if (_smoothL > 0.08f && ProjectPoint(peak1X, peak1Y, peak1Z, cosYaw, sinYaw, cosPitch, sinPitch, cosRoll, sinRoll, camDist, fov, cx, cy, out p1sx, out p1sy))
                {
                    uint beamL = HsvToArgb((int)(90 + _smoothL * 150), 0.50f, 0.75f, 1.0f);
                    PushVertex(osx, osy, beamL); PushVertex(p1sx, p1sy, beamL);
                }
                if (_smoothR > 0.08f && ProjectPoint(peak2X, peak2Y, peak2Z, cosYaw, sinYaw, cosPitch, sinPitch, cosRoll, sinRoll, camDist, fov, cx, cy, out p2sx, out p2sy))
                {
                    uint beamR = HsvToArgb((int)(90 + _smoothR * 150), 0.94f, 0.75f, 1.0f);
                    PushVertex(osx, osy, beamR); PushVertex(p2sx, p2sy, beamR);
                }
            }

            // 3C. Espurnes / particules ascendents des dels cims
            for (int i = 0; i < ParticleCount; i++)
            {
                float sideE = (_pSide[i] < 0) ? _smoothL : _smoothR;
                _pY[i] += _pVy[i] * dt * (0.6f + sideE * 2.4f);
                _pLife[i] -= dt * (0.55f + sideE * 0.5f);
                if (_pLife[i] <= 0.0f)
                {
                    RespawnParticle(i, false);
                }

                float px1, py1, px2, py2;
                if (ProjectPoint(_pX[i], _pY[i], _pZ[i], cosYaw, sinYaw, cosPitch, sinPitch, cosRoll, sinRoll, camDist, fov, cx, cy, out px1, out py1) &&
                    ProjectPoint(_pX[i], _pY[i] + 0.09f + sideE * 0.14f, _pZ[i], cosYaw, sinYaw, cosPitch, sinPitch, cosRoll, sinRoll, camDist, fov, cx, cy, out px2, out py2))
                {
                    int pAlpha = (int)(Math.Max(0.0f, Math.Min(1.0f, _pLife[i])) * (110 + sideE * 145));
                    uint pCol = (_pSide[i] < 0)
                        ? HsvToArgb(pAlpha, 0.48f, 0.75f, 1.0f)
                        : HsvToArgb(pAlpha, 0.95f, 0.75f, 1.0f);
                    PushVertex(px1, py1, pCol);
                    PushVertex(px2, py2, pCol);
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

Add-Type -TypeDefinition $csharpSurfaceD3D9 -Language CSharp

$state  = New-Object GbWinampSurface3D.StereoSurfaceState
$reader = New-Object GbWinampSurface3D.PipeSurfaceClient($state)

$form = New-Object System.Windows.Forms.Form
$form.Text = "GbCgbV9Dev - Winamp 3D Stereo Surface (Direct3D 9)"
$form.ClientSize = New-Object System.Drawing.Size(1024, 640)
$form.StartPosition = "CenterScreen"
$form.BackColor = [System.Drawing.Color]::Black

$hud = New-Object System.Windows.Forms.Label
$hud.AutoSize = $true
$hud.Location = New-Object System.Drawing.Point(12, 10)
$hud.ForeColor = [System.Drawing.Color]::Cyan
$hud.BackColor = [System.Drawing.Color]::FromArgb(145, 8, 10, 22)
$hud.Font = New-Object System.Drawing.Font("Consolas", 9.5, [System.Drawing.FontStyle]::Bold)
$hud.Text = "3D STEREO SURFACE [D3D9] | [Espai] Terreny  [A] Auto-Pilot  [F] Pantalla completa  [H] HUD  [Esc] Sortir"
$form.Controls.Add($hud)

$script:isFullscreen = $false
$script:savedBounds  = $form.Bounds
$script:savedBorder  = $form.FormBorderStyle
$script:autoPilot    = $false

$form.Add_KeyDown({
    param($s, $e)
    switch ($e.KeyCode) {
        ([System.Windows.Forms.Keys]::Space) { $engine.SurfacePreset++ }
        ([System.Windows.Forms.Keys]::M)     { $engine.SurfacePreset++ }
        ([System.Windows.Forms.Keys]::A)     { $script:autoPilot = -not $script:autoPilot }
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
$engine = New-Object GbWinampSurface3D.Surface3DD3D9Engine($form.Handle, $form.ClientSize.Width, $form.ClientSize.Height)

$form.Add_Resize({
    if ($null -ne $engine -and $form.WindowState -ne [System.Windows.Forms.FormWindowState]::Minimized) {
        $engine.Resize($form.ClientSize.Width, $form.ClientSize.Height)
    }
})

$presetNames = @("TERRENY ESTEREO WAVERAM", "VORTEX 3D GIRATORI", "CANYO SYNTHWAVE L/R", "PLASMA MILKDROP")
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$lastSec = $sw.Elapsed.TotalSeconds
$autoTimer = 0.0
$hudTick = 0

try {
    while ($form.Visible) {
        [System.Windows.Forms.Application]::DoEvents()
        if (-not $form.Visible) { break }

        $now = $sw.Elapsed.TotalSeconds
        $dt = [float]([Math]::Min(0.05, [Math]::Max(0.001, $now - $lastSec)))
        $lastSec = $now

        if ($script:autoPilot) {
            $autoTimer += $dt
            if ($autoTimer -ge 10.0) {
                $autoTimer = 0.0
                $engine.SurfacePreset++
            }
        }

        $engine.RenderFrame($state, $dt)

        $hudTick++
        if ($hud.Visible -and ($hudTick % 6) -eq 0) {
            $nr51 = $state.NR51
            $c1Pan = "$(if($nr51 -band 0x10){'L'}else{'-'})/$(if($nr51 -band 0x01){'R'}else{'-'})"
            $c2Pan = "$(if($nr51 -band 0x20){'L'}else{'-'})/$(if($nr51 -band 0x02){'R'}else{'-'})"
            $c3Pan = "$(if($nr51 -band 0x40){'L'}else{'-'})/$(if($nr51 -band 0x04){'R'}else{'-'})"
            $c4Pan = "$(if($nr51 -band 0x80){'L'}else{'-'})/$(if($nr51 -band 0x08){'R'}else{'-'})"
            $lBar = "#" * [int]([Math]::Min(10, [Math]::Round($state.LeftEnergy * 8)))
            $rBar = "#" * [int]([Math]::Min(10, [Math]::Round($state.RightEnergy * 8)))
            $pName = $presetNames[$engine.SurfacePreset % 4]
            $link = if ($state.Connected) { "PIPE OK" } else { "DEMO" }
            $autoTxt = if ($script:autoPilot) { "AUTO:ON" } else { "AUTO:OFF" }
            $hud.Text = "[$link] $pName ($autoTxt) | L[$($lBar.PadRight(10))] R[$($rBar.PadRight(10))] | NR51 $c1Pan $c2Pan $c3Pan $c4Pan | [Espai]Mode [A]Auto [F]Full [H]HUD"
        }

        [System.Threading.Thread]::Sleep(1)
    }
}
finally {
    $reader.Dispose()
    $engine.Dispose()
}