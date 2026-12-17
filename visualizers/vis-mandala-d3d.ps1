# ==============================================================================
# visualizers/vis-mandala-d3d.ps1
# Visualitzador circular accelerat per Direct3D 9 (Named Pipe: GbCgbV9Dev_MusicVis)
# Nucli Wave RAM radial, 4 anells d'oscil·loscopi 360°, constel·lació de notes i partícules
# Colors: 1. Verd (CH1), 2. Blau (CH2), 3. Groc (CH3), 4. Morat (CH4)
# Codi creat per Gemini
# ==============================================================================

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Core

[System.Windows.Forms.Application]::EnableVisualStyles()

$d3dMandalaCode = @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace GbCgbV9Dev.Visualizers
{
    [StructLayout(LayoutKind.Sequential)]
    public struct D3DVertexM
    {
        public float X;
        public float Y;
        public float Z;
        public float RHW;
        public uint Color;

        public D3DVertexM(float x, float y, uint color)
        {
            X = x - 0.5f;
            Y = y - 0.5f;
            Z = 0.0f;
            RHW = 1.0f;
            Color = color;
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct D3DPRESENT_PARAMETERS_M
    {
        public uint BackBufferWidth;
        public uint BackBufferHeight;
        public uint BackBufferFormat;
        public uint BackBufferCount;
        public uint MultiSampleType;
        public uint MultiSampleQuality;
        public uint SwapEffect;
        public IntPtr hDeviceWindow;
        public int Windowed;
        public int EnableAutoDepthStencil;
        public uint AutoDepthStencilFormat;
        public uint Flags;
        public uint FullScreen_RefreshRateInHz;
        public uint PresentationInterval;
    }

    public sealed class D3D9MandalaRenderer : IDisposable
    {
        private const uint D3D_SDK_VERSION = 32;
        private const uint D3DDEVTYPE_HAL = 1;
        private const uint D3DCREATE_FPU_PRESERVE = 0x00000002;
        private const uint D3DCREATE_SOFTWARE_VERTEXPROCESSING = 0x00000020;
        private const uint D3DCREATE_HARDWARE_VERTEXPROCESSING = 0x00000040;
        private const uint D3DFMT_UNKNOWN = 0;
        private const uint D3DSWAPEFFECT_DISCARD = 1;
        private const uint D3DCLEAR_TARGET = 1;
        private const uint D3DPT_LINELIST = 2;
        private const uint D3DPT_TRIANGLELIST = 4;
        private const uint D3DFVF_XYZRHW = 0x004;
        private const uint D3DFVF_DIFFUSE = 0x040;
        private const uint FVF_2D = D3DFVF_XYZRHW | D3DFVF_DIFFUSE;

        private const uint D3DRS_ZENABLE = 7;
        private const uint D3DRS_SRCBLEND = 19;
        private const uint D3DRS_DESTBLEND = 20;
        private const uint D3DRS_CULLMODE = 22;
        private const uint D3DRS_ALPHABLENDENABLE = 27;
        private const uint D3DRS_LIGHTING = 137;

        private const uint D3DBLEND_ONE = 2;
        private const uint D3DBLEND_SRCALPHA = 5;
        private const uint D3DBLEND_INVSRCALPHA = 6;

        [DllImport("d3d9.dll")]
        private static extern IntPtr Direct3DCreate9(uint sdkVersion);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int ReleaseDelegate(IntPtr self);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int CreateDeviceDelegate(
            IntPtr self, uint adapter, uint deviceType, IntPtr hFocusWindow,
            uint behaviorFlags, ref D3DPRESENT_PARAMETERS_M pp, out IntPtr ppReturnedDeviceInterface);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int ResetDelegate(IntPtr self, ref D3DPRESENT_PARAMETERS_M pp);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int PresentDelegate(
            IntPtr self, IntPtr pSourceRect, IntPtr pDestRect, IntPtr hDestWindowOverride, IntPtr pDirtyRegion);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int BeginSceneDelegate(IntPtr self);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int EndSceneDelegate(IntPtr self);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int ClearDelegate(
            IntPtr self, uint count, IntPtr pRects, uint flags, uint color, float z, uint stencil);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int SetRenderStateDelegate(IntPtr self, uint state, uint value);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int SetFVFDelegate(IntPtr self, uint fvf);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int DrawPrimitiveUPDelegate(
            IntPtr self, uint primitiveType, uint primitiveCount,
            [In] D3DVertexM[] pVertexStreamZeroData, uint vertexStreamZeroStride);

        private IntPtr d3d9 = IntPtr.Zero;
        private IntPtr device = IntPtr.Zero;
        private IntPtr hwnd = IntPtr.Zero;
        private int width;
        private int height;
        private bool initialized = false;

        private ResetDelegate fnReset;
        private PresentDelegate fnPresent;
        private BeginSceneDelegate fnBeginScene;
        private EndSceneDelegate fnEndScene;
        private ClearDelegate fnClear;
        private SetRenderStateDelegate fnSetRenderState;
        private SetFVFDelegate fnSetFVF;
        private DrawPrimitiveUPDelegate fnDrawPrimitiveUP;

        private readonly List<D3DVertexM> alphaTris = new List<D3DVertexM>(4096);
        private readonly List<D3DVertexM> addTris = new List<D3DVertexM>(16384);
        private readonly List<D3DVertexM> lines = new List<D3DVertexM>(2048);

        public bool IsHardwareActive { get { return initialized && device != IntPtr.Zero; } }

        public bool Initialize(IntPtr windowHandle, int w, int h)
        {
            hwnd = windowHandle;
            width = Math.Max(64, w);
            height = Math.Max(64, h);

            try
            {
                d3d9 = Direct3DCreate9(D3D_SDK_VERSION);
                if (d3d9 == IntPtr.Zero) return false;

                IntPtr vtbl = Marshal.ReadIntPtr(d3d9);
                var fnCreate = (CreateDeviceDelegate)Marshal.GetDelegateForFunctionPointer(
                    Marshal.ReadIntPtr(vtbl, 16 * IntPtr.Size), typeof(CreateDeviceDelegate));

                D3DPRESENT_PARAMETERS_M pp = BuildPresentParams(width, height);
                int hr = fnCreate(d3d9, 0, D3DDEVTYPE_HAL, hwnd,
                    D3DCREATE_HARDWARE_VERTEXPROCESSING | D3DCREATE_FPU_PRESERVE, ref pp, out device);

                if (hr < 0 || device == IntPtr.Zero)
                {
                    pp = BuildPresentParams(width, height);
                    hr = fnCreate(d3d9, 0, D3DDEVTYPE_HAL, hwnd,
                        D3DCREATE_SOFTWARE_VERTEXPROCESSING | D3DCREATE_FPU_PRESERVE, ref pp, out device);
                }

                if (hr < 0 || device == IntPtr.Zero) return false;

                BindDeviceVTable();
                ConfigureDefaultStates();
                initialized = true;
                return true;
            }
            catch
            {
                return false;
            }
        }

        private D3DPRESENT_PARAMETERS_M BuildPresentParams(int w, int h)
        {
            return new D3DPRESENT_PARAMETERS_M
            {
                BackBufferWidth = (uint)Math.Max(64, w),
                BackBufferHeight = (uint)Math.Max(64, h),
                BackBufferFormat = D3DFMT_UNKNOWN,
                BackBufferCount = 1,
                MultiSampleType = 0,
                MultiSampleQuality = 0,
                SwapEffect = D3DSWAPEFFECT_DISCARD,
                hDeviceWindow = hwnd,
                Windowed = 1,
                EnableAutoDepthStencil = 0,
                AutoDepthStencilFormat = 0,
                Flags = 0,
                FullScreen_RefreshRateInHz = 0,
                PresentationInterval = 0x80000000
            };
        }

        private void BindDeviceVTable()
        {
            IntPtr vtbl = Marshal.ReadIntPtr(device);
            fnReset = (ResetDelegate)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vtbl, 16 * IntPtr.Size), typeof(ResetDelegate));
            fnPresent = (PresentDelegate)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vtbl, 17 * IntPtr.Size), typeof(PresentDelegate));
            fnBeginScene = (BeginSceneDelegate)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vtbl, 41 * IntPtr.Size), typeof(BeginSceneDelegate));
            fnEndScene = (EndSceneDelegate)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vtbl, 42 * IntPtr.Size), typeof(EndSceneDelegate));
            fnClear = (ClearDelegate)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vtbl, 43 * IntPtr.Size), typeof(ClearDelegate));
            fnSetRenderState = (SetRenderStateDelegate)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vtbl, 57 * IntPtr.Size), typeof(SetRenderStateDelegate));
            fnDrawPrimitiveUP = (DrawPrimitiveUPDelegate)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vtbl, 83 * IntPtr.Size), typeof(DrawPrimitiveUPDelegate));
            fnSetFVF = (SetFVFDelegate)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vtbl, 89 * IntPtr.Size), typeof(SetFVFDelegate));
        }

        private void ConfigureDefaultStates()
        {
            fnSetRenderState(device, D3DRS_ZENABLE, 0);
            fnSetRenderState(device, D3DRS_LIGHTING, 0);
            fnSetRenderState(device, D3DRS_CULLMODE, 1);
            fnSetRenderState(device, D3DRS_ALPHABLENDENABLE, 1);
            fnSetFVF(device, FVF_2D);
        }

        public void Resize(int w, int h)
        {
            if (!initialized || device == IntPtr.Zero) return;
            if (w < 64 || h < 64 || (w == width && h == height)) return;
            width = w;
            height = h;
            D3DPRESENT_PARAMETERS_M pp = BuildPresentParams(width, height);
            if (fnReset(device, ref pp) >= 0) ConfigureDefaultStates();
        }

        public void BeginFrame()
        {
            alphaTris.Clear();
            addTris.Clear();
            lines.Clear();
        }

        public static uint Argb(int a, int r, int g, int b)
        {
            uint ua = (uint)Math.Max(0, Math.Min(255, a));
            uint ur = (uint)Math.Max(0, Math.Min(255, r));
            uint ug = (uint)Math.Max(0, Math.Min(255, g));
            uint ub = (uint)Math.Max(0, Math.Min(255, b));
            return (ua << 24) | (ur << 16) | (ug << 8) | ub;
        }

        public void AddLine(float x1, float y1, float x2, float y2, uint color)
        {
            lines.Add(new D3DVertexM(x1, y1, color));
            lines.Add(new D3DVertexM(x2, y2, color));
        }

        public void AddTriangle(float x1, float y1, uint c1, float x2, float y2, uint c2, float x3, float y3, uint c3, bool additive)
        {
            var target = additive ? addTris : alphaTris;
            target.Add(new D3DVertexM(x1, y1, c1));
            target.Add(new D3DVertexM(x2, y2, c2));
            target.Add(new D3DVertexM(x3, y3, c3));
        }

        public void AddQuadPoly(float x0, float y0, uint c0, float x1, float y1, uint c1, float x2, float y2, uint c2, float x3, float y3, uint c3, bool additive)
        {
            var target = additive ? addTris : alphaTris;
            var v0 = new D3DVertexM(x0, y0, c0);
            var v1 = new D3DVertexM(x1, y1, c1);
            var v2 = new D3DVertexM(x2, y2, c2);
            var v3 = new D3DVertexM(x3, y3, c3);
            target.Add(v0); target.Add(v1); target.Add(v2);
            target.Add(v0); target.Add(v2); target.Add(v3);
        }

        public void AddRing(float cx, float cy, float innerR, float outerR, uint innerCol, uint outerCol, int segments, bool additive)
        {
            var target = additive ? addTris : alphaTris;
            double step = (Math.PI * 2.0) / segments;
            for (int i = 0; i < segments; i++)
            {
                double a0 = i * step;
                double a1 = (i + 1) * step;
                float c0 = (float)Math.Cos(a0), s0 = (float)Math.Sin(a0);
                float c1 = (float)Math.Cos(a1), s1 = (float)Math.Sin(a1);

                var i0 = new D3DVertexM(cx + c0 * innerR, cy + s0 * innerR, innerCol);
                var o0 = new D3DVertexM(cx + c0 * outerR, cy + s0 * outerR, outerCol);
                var o1 = new D3DVertexM(cx + c1 * outerR, cy + s1 * outerR, outerCol);
                var i1 = new D3DVertexM(cx + c1 * innerR, cy + s1 * innerR, innerCol);

                target.Add(i0); target.Add(o0); target.Add(o1);
                target.Add(i0); target.Add(o1); target.Add(i1);
            }
        }

        public void EndFrameAndPresent(uint clearColor)
        {
            if (!initialized || device == IntPtr.Zero) return;

            fnClear(device, 0, IntPtr.Zero, D3DCLEAR_TARGET, clearColor, 1.0f, 0);
            if (fnBeginScene(device) >= 0)
            {
                fnSetFVF(device, FVF_2D);

                if (alphaTris.Count >= 3)
                {
                    fnSetRenderState(device, D3DRS_SRCBLEND, D3DBLEND_SRCALPHA);
                    fnSetRenderState(device, D3DRS_DESTBLEND, D3DBLEND_INVSRCALPHA);
                    fnDrawPrimitiveUP(device, D3DPT_TRIANGLELIST, (uint)(alphaTris.Count / 3), alphaTris.ToArray(), 20);
                }

                if (lines.Count >= 2)
                {
                    fnSetRenderState(device, D3DRS_SRCBLEND, D3DBLEND_SRCALPHA);
                    fnSetRenderState(device, D3DRS_DESTBLEND, D3DBLEND_INVSRCALPHA);
                    fnDrawPrimitiveUP(device, D3DPT_LINELIST, (uint)(lines.Count / 2), lines.ToArray(), 20);
                }

                if (addTris.Count >= 3)
                {
                    fnSetRenderState(device, D3DRS_SRCBLEND, D3DBLEND_SRCALPHA);
                    fnSetRenderState(device, D3DRS_DESTBLEND, D3DBLEND_ONE);
                    fnDrawPrimitiveUP(device, D3DPT_TRIANGLELIST, (uint)(addTris.Count / 3), addTris.ToArray(), 20);
                }

                fnEndScene(device);
            }
            fnPresent(device, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
        }

        public void Dispose()
        {
            initialized = false;
            if (device != IntPtr.Zero)
            {
                try
                {
                    IntPtr vtbl = Marshal.ReadIntPtr(device);
                    var rel = (ReleaseDelegate)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vtbl, 2 * IntPtr.Size), typeof(ReleaseDelegate));
                    rel(device);
                }
                catch { }
                device = IntPtr.Zero;
            }
            if (d3d9 != IntPtr.Zero)
            {
                try
                {
                    IntPtr vtbl = Marshal.ReadIntPtr(d3d9);
                    var rel = (ReleaseDelegate)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(vtbl, 2 * IntPtr.Size), typeof(ReleaseDelegate));
                    rel(d3d9);
                }
                catch { }
                d3d9 = IntPtr.Zero;
            }
        }
    }
}
"@

Add-Type -TypeDefinition $d3dMandalaCode -Language CSharp

$shared = [hashtable]::Synchronized(@{
    PipeName    = "GbCgbV9Dev_MusicVis"
    SyncLock    = (New-Object object)
    StopFlag    = $false
    Client      = $null
    StatusText  = "Esperant connexio a \\.\pipe\GbCgbV9Dev_MusicVis..."
    Connected   = $false
    Nr50        = 0
    Nr51        = 0
    ChMask      = 0
    Ch1Hz       = [double]0.0; Ch1Vol = 0; Ch1Midi = -1
    Ch2Hz       = [double]0.0; Ch2Vol = 0; Ch2Midi = -1
    Ch3Hz       = [double]0.0; Ch3VolShift = 0; Ch3Midi = -1
    Ch4Hz       = [double]0.0; Ch4Vol = 0; Ch4Row = -1
    WaveSamples = (New-Object byte[] 32)
    Scope1      = (New-Object int[] 16)
    Scope2      = (New-Object int[] 16)
    Scope3      = (New-Object int[] 16)
    Scope4      = (New-Object int[] 16)
    OnsetQueue  = (New-Object System.Collections.Generic.Queue[int[]])
})

$script:noteNames = @("C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B")

function Format-MidiNote([int]$midi) {
    if ($midi -lt 0) { return "---" }
    $name = $script:noteNames[$midi % 12]
    $oct  = [int][Math]::Floor($midi / 12) - 1
    return "$name$oct"
}

$rs = [runspacefactory]::CreateRunspace()
$rs.Open()
$rs.SessionStateProxy.SetVariable("shared", $shared)

$psWorker = [powershell]::Create()
$psWorker.Runspace = $rs
[void]$psWorker.AddScript({
    $prevMidi = @(-1, -1, -1, -1)
    $prevVol  = @(0, 0, 0, 0)

    function Convert-HzToMidiW([double]$hz) {
        if ($hz -lt 20.0 -or $hz -gt 16000.0) { return -1 }
        $m = [int][Math]::Round(69.0 + 12.0 * ([Math]::Log($hz / 440.0) / [Math]::Log(2.0)))
        if ($m -lt 24 -or $m -gt 112) { return -1 }
        return $m
    }

    function Read-SByte16([byte[]]$buf, [int]$offset, [int[]]$dst) {
        for ($i = 0; $i -lt 16; $i++) {
            $b = [int]$buf[$offset + $i]
            $dst[$i] = if ($b -ge 128) { $b - 256 } else { $b }
        }
    }

    while (-not $shared.StopFlag) {
        $client = $null
        try {
            $client = New-Object System.IO.Pipes.NamedPipeClientStream(
                ".",
                $shared.PipeName,
                [System.IO.Pipes.PipeDirection]::In,
                [System.IO.Pipes.PipeOptions]::Asynchronous
            )
            $client.Connect(600)
            $shared.Client = $client

            [System.Threading.Monitor]::Enter($shared.SyncLock)
            try {
                $shared.Connected  = $true
                $shared.StatusText = "Connectat a \\.\pipe\$($shared.PipeName)"
            }
            finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }

            $readBuf = New-Object byte[] 4096
            $accBuf  = New-Object byte[] 16384
            $accLen  = 0

            while (-not $shared.StopFlag -and $client.IsConnected) {
                $avail = $client.Read($readBuf, 0, $readBuf.Length)
                if ($avail -le 0) { break }

                if (($accLen + $avail) -gt $accBuf.Length) { $accLen = 0 }
                [Array]::Copy($readBuf, 0, $accBuf, $accLen, $avail)
                $accLen += $avail

                while ($accLen -ge 128) {
                    if ($accBuf[0] -eq 0x47 -and $accBuf[1] -eq 0x42 -and $accBuf[2] -eq 0x4D -and $accBuf[3] -eq 0x56) {
                        $frame   = [System.BitConverter]::ToUInt32($accBuf, 8)
                        $nr50    = [int]$accBuf[16]
                        $nr51    = [int]$accBuf[17]
                        $chMask  = [int]$accBuf[18]
                        $c1Hz    = [double][System.BitConverter]::ToSingle($accBuf, 20)
                        $c2Hz    = [double][System.BitConverter]::ToSingle($accBuf, 24)
                        $c3Hz    = [double][System.BitConverter]::ToSingle($accBuf, 28)
                        $c4Hz    = [double][System.BitConverter]::ToSingle($accBuf, 32)
                        $c1Vol   = [int]$accBuf[36]
                        $c2Vol   = [int]$accBuf[38]
                        $c3Shift = [int]$accBuf[40]
                        $c4Vol   = [int]$accBuf[41]
                        $c4Shift = [int]$accBuf[43]

                        $ch1On = ($c1Vol -gt 0) -and (($chMask -eq 0) -or (($chMask -band 1) -ne 0))
                        $ch2On = ($c2Vol -gt 0) -and (($chMask -eq 0) -or (($chMask -band 2) -ne 0))
                        $ch3On = ($c3Shift -gt 0) -and (($chMask -eq 0) -or (($chMask -band 4) -ne 0))
                        $ch4On = ($c4Vol -gt 0) -and (($chMask -eq 0) -or (($chMask -band 8) -ne 0))

                        $m1 = if ($ch1On) { Convert-HzToMidiW $c1Hz } else { -1 }
                        $m2 = if ($ch2On) { Convert-HzToMidiW $c2Hz } else { -1 }
                        $m3 = if ($ch3On) { Convert-HzToMidiW $c3Hz } else { -1 }
                        $m4 = if ($ch4On) { (15 - [Math]::Max(0, [Math]::Min(15, $c4Shift))) % 12 } else { -1 }

                        $v1 = if ($m1 -ge 0) { $c1Vol } else { 0 }
                        $v2 = if ($m2 -ge 0) { $c2Vol } else { 0 }
                        $v3 = if ($m3 -ge 0) { switch ($c3Shift) { 1 { 15 } 2 { 9 } 3 { 5 } default { 0 } } } else { 0 }
                        $v4 = if ($ch4On) { $c4Vol } else { 0 }

                        $curM = @($m1, $m2, $m3, $m4)
                        $curV = @($v1, $v2, $v3, $v4)

                        [System.Threading.Monitor]::Enter($shared.SyncLock)
                        try {
                            $shared.Connected   = $true
                            $shared.Nr50        = $nr50
                            $shared.Nr51        = $nr51
                            $shared.ChMask      = $chMask
                            $shared.Ch1Hz       = $c1Hz; $shared.Ch1Vol = $v1; $shared.Ch1Midi = $m1
                            $shared.Ch2Hz       = $c2Hz; $shared.Ch2Vol = $v2; $shared.Ch2Midi = $m2
                            $shared.Ch3Hz       = $c3Hz; $shared.Ch3VolShift = if ($m3 -ge 0) { $c3Shift } else { 0 }; $shared.Ch3Midi = $m3
                            $shared.Ch4Hz       = $c4Hz; $shared.Ch4Vol = $v4; $shared.Ch4Row = $m4

                            for ($i = 0; $i -lt 16; $i++) {
                                $b = $accBuf[48 + $i]
                                $shared.WaveSamples[$i * 2]     = [byte](($b -shr 4) -band 0x0F)
                                $shared.WaveSamples[$i * 2 + 1] = [byte]($b -band 0x0F)
                            }
                            Read-SByte16 $accBuf 64 $shared.Scope1
                            Read-SByte16 $accBuf 80 $shared.Scope2
                            Read-SByte16 $accBuf 96 $shared.Scope3
                            Read-SByte16 $accBuf 112 $shared.Scope4

                            for ($ch = 0; $ch -lt 4; $ch++) {
                                if ($curM[$ch] -ge 0 -and $curV[$ch] -gt 0) {
                                    if ($curM[$ch] -ne $prevMidi[$ch] -or ($curV[$ch] - $prevVol[$ch]) -ge 3) {
                                        if ($shared.OnsetQueue.Count -lt 64) {
                                            $semi = $curM[$ch] % 12
                                            $shared.OnsetQueue.Enqueue(@($ch, $semi, $curV[$ch]))
                                        }
                                    }
                                }
                                $prevMidi[$ch] = $curM[$ch]
                                $prevVol[$ch]  = $curV[$ch]
                            }

                            $shared.StatusText = "Connectat a \\.\pipe\$($shared.PipeName) | Frame #$frame"
                        }
                        finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }

                        $rem = $accLen - 128
                        if ($rem -gt 0) { [Array]::Copy($accBuf, 128, $accBuf, 0, $rem) }
                        $accLen = $rem
                    }
                    else {
                        $rem = $accLen - 1
                        if ($rem -gt 0) { [Array]::Copy($accBuf, 1, $accBuf, 0, $rem) }
                        $accLen = $rem
                    }
                }
            }
        }
        catch {}
        finally {
            [System.Threading.Monitor]::Enter($shared.SyncLock)
            try {
                $shared.Connected = $false
                if (-not $shared.StopFlag) { $shared.StatusText = "Esperant connexio a \\.\pipe\$($shared.PipeName)..." }
            }
            finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }
            $shared.Client = $null
            if ($null -ne $client) { try { $client.Dispose() } catch {} }
        }
        if (-not $shared.StopFlag) { Start-Sleep -Milliseconds 350 }
    }
})
$asyncWorker = $psWorker.BeginInvoke()

# --- Interfície WinForms + Superfície D3D9 ---
$form = New-Object System.Windows.Forms.Form
$form.Text = "Visualitzador Circular D3D9 - Mandala Radial i Orbites APU (GBMV)"
$form.ClientSize = New-Object System.Drawing.Size(860, 740)
$form.MinimumSize = New-Object System.Drawing.Size(600, 560)
$form.StartPosition = "CenterScreen"
$form.BackColor = [System.Drawing.Color]::FromArgb(10, 11, 16)

$hudPanel = New-Object System.Windows.Forms.Panel
$hudPanel.Name = "hudPanel"
$hudPanel.Dock = "Top"
$hudPanel.Height = 50
$hudPanel.BackColor = [System.Drawing.Color]::FromArgb(13, 15, 22)

$piHudBuf = $hudPanel.GetType().GetProperty("DoubleBuffered", [System.Reflection.BindingFlags]$([System.Reflection.BindingFlags]::Instance -bor [System.Reflection.BindingFlags]::NonPublic))
if ($null -ne $piHudBuf) { $piHudBuf.SetValue($hudPanel, $true, $null) }

$d3dSurface = New-Object System.Windows.Forms.Panel
$d3dSurface.Dock = "Fill"
$d3dSurface.BackColor = [System.Drawing.Color]::FromArgb(8, 9, 14)

$form.Controls.Add($d3dSurface)
$form.Controls.Add($hudPanel)

$renderer = New-Object GbCgbV9Dev.Visualizers.D3D9MandalaRenderer

$beams     = New-Object System.Collections.Generic.List[hashtable]
$particles = New-Object System.Collections.Generic.List[hashtable]
$rng       = New-Object System.Random
$script:rotPhase = 0.0

$chRgb = @(
    @(80, 225, 125),   # 1. Verd
    @(80, 185, 255),   # 2. Blau
    @(248, 212, 65),   # 3. Groc
    @(190, 110, 255)   # 4. Morat
)

$hudPanel.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::FromArgb(13, 15, 22))

    [System.Threading.Monitor]::Enter($shared.SyncLock)
    try {
        $isConn = $shared.Connected
        $stTxt  = $shared.StatusText
        $v1 = $shared.Ch1Vol; $n1 = Format-MidiNote $shared.Ch1Midi
        $v2 = $shared.Ch2Vol; $n2 = Format-MidiNote $shared.Ch2Midi
        $v3 = $shared.Ch3VolShift; $n3 = Format-MidiNote $shared.Ch3Midi
        $v4 = $shared.Ch4Vol
    }
    finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }

    $fontTitle = New-Object System.Drawing.Font("Consolas", 9.5, [System.Drawing.FontStyle]::Bold)
    $fontSmall = New-Object System.Drawing.Font("Consolas", 8.5)

    $pillColor = if ($isConn) { [System.Drawing.Color]::FromArgb(64, 215, 125) } else { [System.Drawing.Color]::FromArgb(225, 145, 50) }
    $pillBrush = New-Object System.Drawing.SolidBrush($pillColor)
    $g.FillEllipse($pillBrush, 12, 10, 11, 11)

    $tag = if ($renderer.IsHardwareActive) { "[D3D9 MANDALA]" } else { "[Sense D3D9]" }
    $g.DrawString("$tag $stTxt", $fontTitle, [System.Drawing.Brushes]::Gainsboro, 30, 7)

    $b1 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 80, 225, 125))
    $b2 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 80, 185, 255))
    $b3 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 248, 212, 65))
    $b4 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 190, 110, 255))

    $g.FillRectangle($b1, 12, 30, 10, 10);  $g.DrawString("CH1: $n1 (V:$v1)", $fontSmall, $b1, 26, 28)
    $g.FillRectangle($b2, 180, 30, 10, 10); $g.DrawString("CH2: $n2 (V:$v2)", $fontSmall, $b2, 194, 28)
    $g.FillRectangle($b3, 348, 30, 10, 10); $g.DrawString("CH3: $n3 (S:$v3)", $fontSmall, $b3, 362, 28)
    $g.FillRectangle($b4, 516, 30, 10, 10); $g.DrawString("CH4 Noise (V:$v4)", $fontSmall, $b4, 530, 28)

    $fontTitle.Dispose(); $fontSmall.Dispose(); $pillBrush.Dispose()
    $b1.Dispose(); $b2.Dispose(); $b3.Dispose(); $b4.Dispose()
})

$d3dSurface.Add_Resize({
    if ($renderer.IsHardwareActive) {
        $renderer.Resize($d3dSurface.ClientSize.Width, $d3dSurface.ClientSize.Height)
    }
})

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 16
$timer.Add_Tick({
    if ($d3dSurface.IsDisposed) { return }
    $hudPanel.Invalidate()
    if (-not $renderer.IsHardwareActive) { return }

    $w = [float]$d3dSurface.ClientSize.Width
    $h = [float]$d3dSurface.ClientSize.Height
    if ($w -lt 100 -or $h -lt 100) { return }

    $waveCopy = New-Object byte[] 32
    $sc1 = New-Object int[] 16
    $sc2 = New-Object int[] 16
    $sc3 = New-Object int[] 16
    $sc4 = New-Object int[] 16
    $newOnsets = New-Object System.Collections.Generic.List[int[]]

    [System.Threading.Monitor]::Enter($shared.SyncLock)
    try {
        [Array]::Copy($shared.WaveSamples, $waveCopy, 32)
        [Array]::Copy($shared.Scope1, $sc1, 16)
        [Array]::Copy($shared.Scope2, $sc2, 16)
        [Array]::Copy($shared.Scope3, $sc3, 16)
        [Array]::Copy($shared.Scope4, $sc4, 16)
        $vols  = @($shared.Ch1Vol, $shared.Ch2Vol, $(if ($shared.Ch3VolShift -gt 0) { 12 } else { 0 }), $shared.Ch4Vol)
        $midis = @($shared.Ch1Midi, $shared.Ch2Midi, $shared.Ch3Midi, $shared.Ch4Row)
        $nr51  = $shared.Nr51
        while ($shared.OnsetQueue.Count -gt 0) {
            [void]$newOnsets.Add($shared.OnsetQueue.Dequeue())
        }
    }
    finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }

    $cx = $w * 0.5
    $cy = $h * 0.5
    $maxR = [Math]::Min($w, $h) * 0.45
    $script:rotPhase += 0.012

    # Genera raigs d'atac i partícules orbitals en el sector del semitò (0..11)
    foreach ($ev in $newOnsets) {
        $ch   = $ev[0]
        $semi = $ev[1]
        $vol  = $ev[2]
        $ang  = ($semi * ([Math]::PI * 2.0 / 12.0)) - ([Math]::PI * 0.5)

        [void]$beams.Add(@{
            Ch    = $ch
            Angle = [float]$ang
            Width = [float](0.05 + $vol * 0.008)
            Alpha = 230.0
        })

        $rSpawn = $maxR * (0.34 + $ch * 0.14)
        $px = $cx + [float]([Math]::Cos($ang) * $rSpawn)
        $py = $cy + [float]([Math]::Sin($ang) * $rSpawn)
        $cnt = if ($ch -eq 3) { 10 } else { 6 }
        for ($k = 0; $k -lt $cnt; $k++) {
            $pAng = $ang + (($rng.NextDouble() - 0.5) * 1.4)
            $spd  = 1.4 + $rng.NextDouble() * 2.6
            [void]$particles.Add(@{
                Ch    = $ch
                X     = $px
                Y     = $py
                Vx    = [float]([Math]::Cos($pAng) * $spd)
                Vy    = [float]([Math]::Sin($pAng) * $spd)
                Size  = [float](2.2 + $rng.NextDouble() * 2.4)
                Alpha = 255.0
            })
        }
    }

    $renderer.BeginFrame()

    # 1. Anells guia de fons i 12 radis dels semitons (rellotge musical)
    $guideCol = [GbCgbV9Dev.Visualizers.D3D9MandalaRenderer]::Argb(42, 70, 82, 112)
    for ($s = 0; $s -lt 12; $s++) {
        $a = ($s * ([Math]::PI * 2.0 / 12.0)) - ([Math]::PI * 0.5)
        $xIn  = $cx + [float]([Math]::Cos($a) * ($maxR * 0.24))
        $yIn  = $cy + [float]([Math]::Sin($a) * ($maxR * 0.24))
        $xOut = $cx + [float]([Math]::Cos($a) * ($maxR * 0.98))
        $yOut = $cy + [float]([Math]::Sin($a) * ($maxR * 0.98))
        $renderer.AddLine($xIn, $yIn, $xOut, $yOut, $guideCol)

        # Node del semitò al cercle exterior
        $nodeCol = [GbCgbV9Dev.Visualizers.D3D9MandalaRenderer]::Argb(90, 120, 140, 185)
        $renderer.AddRing($xOut, $yOut, 1.5, 4.5, $nodeCol, $guideCol, 10, $true)
    }

    # 2. Arcs laterals d'activitat estèreo (NR51: bits 0..3 Dreta, bits 4..7 Esquerra)
    $leftPower = 0
    $rightPower = 0
    for ($ch = 0; $ch -lt 4; $ch++) {
        if ($vols[$ch] -gt 0) {
            if (($nr51 -band (1 -shl ($ch + 4))) -ne 0) { $leftPower += $vols[$ch] }
            if (($nr51 -band (1 -shl $ch)) -ne 0) { $rightPower += $vols[$ch] }
        }
    }
    $panSegs = 28
    $rPanIn  = $maxR * 1.01
    $rPanOut = $maxR * 1.045
    if ($leftPower -gt 0) {
        $aL = [Math]::Min(220, 45 + $leftPower * 4)
        $cL = [GbCgbV9Dev.Visualizers.D3D9MandalaRenderer]::Argb($aL, 90, 210, 255)
        for ($i = 0; $i -lt $panSegs; $i++) {
            $a0 = ([Math]::PI * 0.62) + ($i / [double]$panSegs) * ([Math]::PI * 0.76)
            $a1 = ([Math]::PI * 0.62) + (($i + 1) / [double]$panSegs) * ([Math]::PI * 0.76)
            $renderer.AddQuadPoly(
                ($cx + [float]([Math]::Cos($a0) * $rPanIn)), ($cy + [float]([Math]::Sin($a0) * $rPanIn)), $cL,
                ($cx + [float]([Math]::Cos($a0) * $rPanOut)), ($cy + [float]([Math]::Sin($a0) * $rPanOut)), $cL,
                ($cx + [float]([Math]::Cos($a1) * $rPanOut)), ($cy + [float]([Math]::Sin($a1) * $rPanOut)), $cL,
                ($cx + [float]([Math]::Cos($a1) * $rPanIn)), ($cy + [float]([Math]::Sin($a1) * $rPanIn)), $cL,
                $true)
        }
    }
    if ($rightPower -gt 0) {
        $aR = [Math]::Min(220, 45 + $rightPower * 4)
        $cR = [GbCgbV9Dev.Visualizers.D3D9MandalaRenderer]::Argb($aR, 110, 240, 155)
        for ($i = 0; $i -lt $panSegs; $i++) {
            $a0 = (-([Math]::PI * 0.38)) + ($i / [double]$panSegs) * ([Math]::PI * 0.76)
            $a1 = (-([Math]::PI * 0.38)) + (($i + 1) / [double]$panSegs) * ([Math]::PI * 0.76)
            $renderer.AddQuadPoly(
                ($cx + [float]([Math]::Cos($a0) * $rPanIn)), ($cy + [float]([Math]::Sin($a0) * $rPanIn)), $cR,
                ($cx + [float]([Math]::Cos($a0) * $rPanOut)), ($cy + [float]([Math]::Sin($a0) * $rPanOut)), $cR,
                ($cx + [float]([Math]::Cos($a1) * $rPanOut)), ($cy + [float]([Math]::Sin($a1) * $rPanOut)), $cR,
                ($cx + [float]([Math]::Cos($a1) * $rPanIn)), ($cy + [float]([Math]::Sin($a1) * $rPanIn)), $cR,
                $true)
        }
    }

    # 3. Nucli central Wave RAM (estrella radial giratòria de 32 puntes)
    $coreBaseR = $maxR * 0.11
    $coreSpanR = $maxR * 0.14
    $cCenter = [GbCgbV9Dev.Visualizers.D3D9MandalaRenderer]::Argb(210, 70, 235, 195)
    $cEdge   = [GbCgbV9Dev.Visualizers.D3D9MandalaRenderer]::Argb(145, 248, 212, 65)
    for ($i = 0; $i -lt 32; $i++) {
        $next = ($i + 1) % 32
        $a0 = $script:rotPhase + ($i * ([Math]::PI * 2.0 / 32.0))
        $a1 = $script:rotPhase + (($i + 1) * ([Math]::PI * 2.0 / 32.0))
        $r0 = $coreBaseR + (($waveCopy[$i] / 15.0) * $coreSpanR)
        $r1 = $coreBaseR + (($waveCopy[$next] / 15.0) * $coreSpanR)

        $x0 = $cx + [float]([Math]::Cos($a0) * $r0)
        $y0 = $cy + [float]([Math]::Sin($a0) * $r0)
        $x1 = $cx + [float]([Math]::Cos($a1) * $r1)
        $y1 = $cy + [float]([Math]::Sin($a1) * $r1)

        $renderer.AddTriangle($cx, $cy, $cCenter, $x0, $y0, $cEdge, $x1, $y1, $cEdge, $true)
        $renderer.AddLine($x0, $y0, $x1, $y1, [GbCgbV9Dev.Visualizers.D3D9MandalaRenderer]::Argb(220, 190, 255, 225))
    }

    # 4. 4 anells orbitals d'oscil·loscopi (CH1 Verd, CH2 Blau, CH3 Groc, CH4 Morat)
    $scopes = @($sc1, $sc2, $sc3, $sc4)
    $orbitRadii = @(($maxR * 0.36), ($maxR * 0.52), ($maxR * 0.68), ($maxR * 0.85))
    $ringSegs = 64

    for ($ch = 0; $ch -lt 4; $ch++) {
        $v = $vols[$ch]
        if ($v -le 0) { continue } # Si V:0 (incloent CH4 en silenci), no es dibuixa l'òrbita

        $rgb = $chRgb[$ch]
        $sc  = $scopes[$ch]
        $baseR = $orbitRadii[$ch]
        $ampScale = ($maxR * 0.085) * ([Math]::Min(1.0, $v / 15.0))
        $thick = 2.2 + ($v / 15.0) * 3.8
        $dir = if (($ch % 2) -eq 0) { 1.0 } else { -1.0 }

        $cRibbon = [GbCgbV9Dev.Visualizers.D3D9MandalaRenderer]::Argb([int](120 + $v * 8), $rgb[0], $rgb[1], $rgb[2])
        $cCore   = [GbCgbV9Dev.Visualizers.D3D9MandalaRenderer]::Argb(245, [Math]::Min(255, $rgb[0] + 65), [Math]::Min(255, $rgb[1] + 65), [Math]::Min(255, $rgb[2] + 65))

        for ($seg = 0; $seg -lt $ringSegs; $seg++) {
            $t0 = ($seg / [double]$ringSegs) * 16.0
            $t1 = (($seg + 1) / [double]$ringSegs) * 16.0

            $idx0 = [int][Math]::Floor($t0) % 16
            $nxt0 = ($idx0 + 1) % 16
            $f0   = $t0 - [Math]::Floor($t0)
            $sVal0 = ($sc[$idx0] * (1.0 - $f0) + $sc[$nxt0] * $f0) / 128.0

            $idx1 = [int][Math]::Floor($t1) % 16
            $nxt1 = ($idx1 + 1) % 16
            $f1   = $t1 - [Math]::Floor($t1)
            $sVal1 = ($sc[$idx1] * (1.0 - $f1) + $sc[$nxt1] * $f1) / 128.0

            $r0 = $baseR + [float]($sVal0 * $ampScale)
            $r1 = $baseR + [float]($sVal1 * $ampScale)

            $ang0 = ($script:rotPhase * $dir * 0.6) + ($seg * ([Math]::PI * 2.0 / $ringSegs))
            $ang1 = ($script:rotPhase * $dir * 0.6) + (($seg + 1) * ([Math]::PI * 2.0 / $ringSegs))

            $c0 = [float][Math]::Cos($ang0); $sn0 = [float][Math]::Sin($ang0)
            $c1 = [float][Math]::Cos($ang1); $sn1 = [float][Math]::Sin($ang1)

            # Cinta additiva exterior
            $renderer.AddQuadPoly(
                ($cx + $c0 * ($r0 - $thick)), ($cy + $sn0 * ($r0 - $thick)), $cRibbon,
                ($cx + $c0 * ($r0 + $thick)), ($cy + $sn0 * ($r0 + $thick)), $cRibbon,
                ($cx + $c1 * ($r1 + $thick)), ($cy + $sn1 * ($r1 + $thick)), $cRibbon,
                ($cx + $c1 * ($r1 - $thick)), ($cy + $sn1 * ($r1 - $thick)), $cRibbon,
                $true)

            # Fil brillant central
            $renderer.AddLine(($cx + $c0 * $r0), ($cy + $sn0 * $r0), ($cx + $c1 * $r1), ($cy + $sn1 * $r1), $cCore)
        }

        # Far brillant a la posició angular del semitò actual d'aquest canal
        $mVal = $midis[$ch]
        if ($mVal -ge 0) {
            $nAng = (($mVal % 12) * ([Math]::PI * 2.0 / 12.0)) - ([Math]::PI * 0.5)
            $bx = $cx + [float]([Math]::Cos($nAng) * $baseR)
            $by = $cy + [float]([Math]::Sin($nAng) * $baseR)
            $renderer.AddRing($bx, $by, 1.0, (7.0 + $v * 0.4), $cCore, $cRibbon, 16, $true)
        }
    }

    # 5. Raigs d'atac additius des del nucli fins al semitò activat
    for ($i = $beams.Count - 1; $i -ge 0; $i--) {
        $bm  = $beams[$i]
        $rgb = $chRgb[$bm.Ch]
        $a   = [int]$bm.Alpha
        if ($a -gt 4) {
            $a0 = $bm.Angle - $bm.Width
            $a1 = $bm.Angle + $bm.Width
            $r0 = $maxR * 0.22
            $r1 = $maxR * 0.98
            $cIn  = [GbCgbV9Dev.Visualizers.D3D9MandalaRenderer]::Argb($a, $rgb[0], $rgb[1], $rgb[2])
            $cOut = [GbCgbV9Dev.Visualizers.D3D9MandalaRenderer]::Argb([int]($a * 0.15), $rgb[0], $rgb[1], $rgb[2])

            $renderer.AddQuadPoly(
                ($cx + [float]([Math]::Cos($a0) * $r0)), ($cy + [float]([Math]::Sin($a0) * $r0)), $cIn,
                ($cx + [float]([Math]::Cos($a0) * $r1)), ($cy + [float]([Math]::Sin($a0) * $r1)), $cOut,
                ($cx + [float]([Math]::Cos($a1) * $r1)), ($cy + [float]([Math]::Sin($a1) * $r1)), $cOut,
                ($cx + [float]([Math]::Cos($a1) * $r0)), ($cy + [float]([Math]::Sin($a1) * $r0)), $cIn,
                $true)
        }
        $bm.Alpha *= 0.87
        $bm.Width *= 1.04
        if ($bm.Alpha -lt 5.0) { $beams.RemoveAt($i) }
    }

    # 6. Partícules d'espurnes orbitals
    for ($i = $particles.Count - 1; $i -ge 0; $i--) {
        $pt  = $particles[$i]
        $rgb = $chRgb[$pt.Ch]
        $a   = [int]$pt.Alpha
        if ($a -gt 4) {
            $sz  = $pt.Size
            $col = [GbCgbV9Dev.Visualizers.D3D9MandalaRenderer]::Argb($a, [Math]::Min(255, $rgb[0] + 50), [Math]::Min(255, $rgb[1] + 50), [Math]::Min(255, $rgb[2] + 50))
            $renderer.AddQuadPoly(
                ($pt.X - $sz), ($pt.Y - $sz), $col,
                ($pt.X + $sz), ($pt.Y - $sz), $col,
                ($pt.X + $sz), ($pt.Y + $sz), $col,
                ($pt.X - $sz), ($pt.Y + $sz), $col,
                $true)
        }
        $pt.X += $pt.Vx
        $pt.Y += $pt.Vy
        $pt.Vx *= 0.96
        $pt.Vy *= 0.96
        $pt.Alpha *= 0.91
        if ($pt.Alpha -lt 6.0) { $particles.RemoveAt($i) }
    }

    $clearBg = [GbCgbV9Dev.Visualizers.D3D9MandalaRenderer]::Argb(255, 8, 9, 14)
    $renderer.EndFrameAndPresent($clearBg)
})

$form.Add_Shown({
    [void]$renderer.Initialize($d3dSurface.Handle, $d3dSurface.ClientSize.Width, $d3dSurface.ClientSize.Height)
    $timer.Start()
})

$form.Add_FormClosing({
    $timer.Stop()
    $shared.StopFlag = $true
    if ($null -ne $shared.Client) { try { $shared.Client.Dispose() } catch {} }
    $renderer.Dispose()
})

$form.Add_FormClosed({
    [System.Environment]::Exit(0)
})

$form.KeyPreview = $true
$form.Add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::H) {
        $stack = New-Object System.Collections.Generic.Stack[System.Windows.Forms.Control]
        $stack.Push($s)
        while ($stack.Count -gt 0) {
            $cur = $stack.Pop()
            foreach ($child in $cur.Controls) {
                if ($child.Name -eq "hudPanel") {
                    $child.Visible = -not $child.Visible
                    $s.PerformLayout()
                    $e.Handled = $true
                    $e.SuppressKeyPress = $true
                    return
                }
                if ($child.HasChildren) {
                    $stack.Push($child)
                }
            }
        }
    }
})
[void]$form.ShowDialog()