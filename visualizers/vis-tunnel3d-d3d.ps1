# ==============================================================================
# visualizers/vis-tunnel3d-d3d.ps1
# Visualitzador 3D en perspectiva Z accelerat per Direct3D 9 (GbCgbV9Dev_MusicVis)
# Inclou zoom òptic cap al centre amb rodeta del ratolí o tecles +/- (0 = reset)
# Colors: 1. Verd (CH1), 2. Blau (CH2), 3. Groc (CH3), 4. Morat (CH4)
# Codi creat per Gemini
# ==============================================================================

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Core

[System.Windows.Forms.Application]::EnableVisualStyles()

$d3dTunnelCode = @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace GbCgbV9Dev.Visualizers
{
    [StructLayout(LayoutKind.Sequential)]
    public struct D3DVertexT
    {
        public float X;
        public float Y;
        public float Z;
        public float RHW;
        public uint Color;

        public D3DVertexT(float x, float y, uint color)
        {
            X = x - 0.5f;
            Y = y - 0.5f;
            Z = 0.0f;
            RHW = 1.0f;
            Color = color;
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct D3DPRESENT_PARAMETERS_T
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

    public sealed class D3D9TunnelRenderer : IDisposable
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
            uint behaviorFlags, ref D3DPRESENT_PARAMETERS_T pp, out IntPtr ppReturnedDeviceInterface);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int ResetDelegate(IntPtr self, ref D3DPRESENT_PARAMETERS_T pp);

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
            [In] D3DVertexT[] pVertexStreamZeroData, uint vertexStreamZeroStride);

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

        private readonly List<D3DVertexT> alphaTris = new List<D3DVertexT>(4096);
        private readonly List<D3DVertexT> addTris = new List<D3DVertexT>(16384);
        private readonly List<D3DVertexT> lines = new List<D3DVertexT>(2048);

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

                D3DPRESENT_PARAMETERS_T pp = BuildPresentParams(width, height);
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

        private D3DPRESENT_PARAMETERS_T BuildPresentParams(int w, int h)
        {
            return new D3DPRESENT_PARAMETERS_T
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
            D3DPRESENT_PARAMETERS_T pp = BuildPresentParams(width, height);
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
            lines.Add(new D3DVertexT(x1, y1, color));
            lines.Add(new D3DVertexT(x2, y2, color));
        }

        public void AddQuadPoly(float x0, float y0, uint c0, float x1, float y1, uint c1, float x2, float y2, uint c2, float x3, float y3, uint c3, bool additive)
        {
            var target = additive ? addTris : alphaTris;
            var v0 = new D3DVertexT(x0, y0, c0);
            var v1 = new D3DVertexT(x1, y1, c1);
            var v2 = new D3DVertexT(x2, y2, c2);
            var v3 = new D3DVertexT(x3, y3, c3);
            target.Add(v0); target.Add(v1); target.Add(v2);
            target.Add(v0); target.Add(v2); target.Add(v3);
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

Add-Type -TypeDefinition $d3dTunnelCode -Language CSharp

$shared = [hashtable]::Synchronized(@{
    PipeName    = "GbCgbV9Dev_MusicVis"
    DepthSlices = 90
    SyncLock    = (New-Object object)
    StopFlag    = $false
    Client      = $null
    StatusText  = "Esperant connexio a \\.\pipe\GbCgbV9Dev_MusicVis..."
    Connected   = $false
    Ch1Hz       = [double]0.0; Ch1Vol = 0; Ch1Midi = -1
    Ch2Hz       = [double]0.0; Ch2Vol = 0; Ch2Midi = -1
    Ch3Hz       = [double]0.0; Ch3VolShift = 0; Ch3Midi = -1
    Ch4Hz       = [double]0.0; Ch4Vol = 0; Ch4Active = $false
    WaveSamples = (New-Object byte[] 32)
    ZHistory    = (New-Object System.Collections.Generic.List[int[]])
    PortalQueue = (New-Object System.Collections.Generic.Queue[int[]])
})

for ($i = 0; $i -lt $shared.DepthSlices; $i++) {
    [void]$shared.ZHistory.Add(@(-1, 0, -1, 0, -1, 0, -1, 0))
}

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

    function Convert-HzToMidiT([double]$hz) {
        if ($hz -lt 20.0 -or $hz -gt 16000.0) { return -1 }
        $m = [int][Math]::Round(69.0 + 12.0 * ([Math]::Log($hz / 440.0) / [Math]::Log(2.0)))
        if ($m -lt 30 -or $m -gt 108) { return -1 }
        return $m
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

                        $m1 = if ($ch1On) { Convert-HzToMidiT $c1Hz } else { -1 }
                        $m2 = if ($ch2On) { Convert-HzToMidiT $c2Hz } else { -1 }
                        $m3 = if ($ch3On) { Convert-HzToMidiT $c3Hz } else { -1 }
                        $n4 = if ($ch4On) { 45 + (15 - [Math]::Max(0, [Math]::Min(15, $c4Shift))) * 3 } else { -1 }

                        $v1 = if ($m1 -ge 0) { $c1Vol } else { 0 }
                        $v2 = if ($m2 -ge 0) { $c2Vol } else { 0 }
                        $v3 = if ($m3 -ge 0) { switch ($c3Shift) { 1 { 15 } 2 { 9 } 3 { 5 } default { 0 } } } else { 0 }
                        $v4 = if ($ch4On) { $c4Vol } else { 0 }

                        $curM = @($m1, $m2, $m3, $n4)
                        $curV = @($v1, $v2, $v3, $v4)

                        [System.Threading.Monitor]::Enter($shared.SyncLock)
                        try {
                            $shared.Connected   = $true
                            $shared.Ch1Hz       = $c1Hz; $shared.Ch1Vol = $v1; $shared.Ch1Midi = $m1
                            $shared.Ch2Hz       = $c2Hz; $shared.Ch2Vol = $v2; $shared.Ch2Midi = $m2
                            $shared.Ch3Hz       = $c3Hz; $shared.Ch3VolShift = if ($m3 -ge 0) { $c3Shift } else { 0 }; $shared.Ch3Midi = $m3
                            $shared.Ch4Hz       = $c4Hz; $shared.Ch4Vol = $v4; $shared.Ch4Active = $ch4On

                            for ($i = 0; $i -lt 16; $i++) {
                                $b = $accBuf[48 + $i]
                                $shared.WaveSamples[$i * 2]     = [byte](($b -shr 4) -band 0x0F)
                                $shared.WaveSamples[$i * 2 + 1] = [byte]($b -band 0x0F)
                            }

                            for ($ch = 0; $ch -lt 4; $ch++) {
                                if ($curM[$ch] -ge 0 -and $curV[$ch] -gt 0) {
                                    if ($curM[$ch] -ne $prevMidi[$ch] -or ($curV[$ch] - $prevVol[$ch]) -ge 3) {
                                        if ($shared.PortalQueue.Count -lt 48) {
                                            $shared.PortalQueue.Enqueue(@($ch, $curV[$ch]))
                                        }
                                    }
                                }
                                $prevMidi[$ch] = $curM[$ch]
                                $prevVol[$ch]  = $curV[$ch]
                            }

                            if ($shared.ZHistory.Count -ge $shared.DepthSlices) {
                                $shared.ZHistory.RemoveAt(0)
                            }
                            [void]$shared.ZHistory.Add(@($m1, $v1, $m2, $v2, $m3, $v3, $n4, $v4))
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

# --- Finestra WinForms + Superfície 3D ---
$form = New-Object System.Windows.Forms.Form
$form.Text = "Visualitzador 3D Perspectiva - Autopista APU i Horitzo Wave RAM (GBMV)"
$form.ClientSize = New-Object System.Drawing.Size(960, 640)
$form.MinimumSize = New-Object System.Drawing.Size(680, 480)
$form.StartPosition = "CenterScreen"
$form.BackColor = [System.Drawing.Color]::FromArgb(9, 10, 16)
$form.KeyPreview = $true

$hudPanel = New-Object System.Windows.Forms.Panel
$hudPanel.Name = "hudPanel"
$hudPanel.Dock = "Top"
$hudPanel.Height = 50
$hudPanel.BackColor = [System.Drawing.Color]::FromArgb(13, 15, 22)

$piHudBuf = $hudPanel.GetType().GetProperty("DoubleBuffered", [System.Reflection.BindingFlags]$([System.Reflection.BindingFlags]::Instance -bor [System.Reflection.BindingFlags]::NonPublic))
if ($null -ne $piHudBuf) { $piHudBuf.SetValue($hudPanel, $true, $null) }

$d3dSurface = New-Object System.Windows.Forms.Panel
$d3dSurface.Dock = "Fill"
$d3dSurface.BackColor = [System.Drawing.Color]::FromArgb(8, 9, 15)

$form.Controls.Add($d3dSurface)
$form.Controls.Add($hudPanel)

$renderer = New-Object GbCgbV9Dev.Visualizers.D3D9TunnelRenderer

$portals = New-Object System.Collections.Generic.List[hashtable]
$stars   = New-Object System.Collections.Generic.List[hashtable]
$rng     = New-Object System.Random
$script:gridScroll = 0.0
$script:zoomLevel  = 1.0

for ($s = 0; $s -lt 75; $s++) {
    [void]$stars.Add(@{
        X = [float](($rng.NextDouble() - 0.5) * 2.4)
        Y = [float](($rng.NextDouble() - 0.5) * 1.8)
        Z = [float](0.15 + $rng.NextDouble() * 0.85)
    })
}

# Controls de Zoom (rodeta del ratolí i tecles +/- / 0)
$applyZoom = {
    param([double]$factor)
    $next = $script:zoomLevel * $factor
    $script:zoomLevel = [Math]::Max(0.35, [Math]::Min(4.50, $next))
    $hudPanel.Invalidate()
}

$onMouseWheel = {
    param($s, $e)
    if ($e.Delta -gt 0) {
        & $applyZoom 1.10
    }
    elseif ($e.Delta -lt 0) {
        & $applyZoom (1.0 / 1.10)
    }
}

$form.Add_MouseWheel($onMouseWheel)
$d3dSurface.Add_MouseWheel($onMouseWheel)
$hudPanel.Add_MouseWheel($onMouseWheel)
$d3dSurface.Add_MouseEnter({ [void]$d3dSurface.Focus() })

$form.Add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Add -or $e.KeyCode -eq [System.Windows.Forms.Keys]::Oemplus) {
        & $applyZoom 1.12
        $e.Handled = $true
        $e.SuppressKeyPress = $true
    }
    elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::Subtract -or $e.KeyCode -eq [System.Windows.Forms.Keys]::OemMinus) {
        & $applyZoom (1.0 / 1.12)
        $e.Handled = $true
        $e.SuppressKeyPress = $true
    }
    elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::D0 -or $e.KeyCode -eq [System.Windows.Forms.Keys]::NumPad0) {
        $script:zoomLevel = 1.0
        $hudPanel.Invalidate()
        $e.Handled = $true
        $e.SuppressKeyPress = $true
    }
})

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

    $tag = if ($renderer.IsHardwareActive) { "[D3D9 3D TUNNEL]" } else { "[Sense D3D9]" }
    $zoomStr = [string]::Format("Zoom: {0:F2}x (+/-, Rodeta, 0=Reset)", $script:zoomLevel)
    $g.DrawString("$tag $stTxt  |  $zoomStr", $fontTitle, [System.Drawing.Brushes]::Gainsboro, 30, 7)

    $b1 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 80, 225, 125))
    $b2 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 80, 185, 255))
    $b3 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 248, 212, 65))
    $b4 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 190, 110, 255))

    $g.FillRectangle($b1, 12, 30, 10, 10);  $g.DrawString("Carril 1 (CH1): $n1 (V:$v1)", $fontSmall, $b1, 26, 28)
    $g.FillRectangle($b2, 225, 30, 10, 10); $g.DrawString("Carril 2 (CH2): $n2 (V:$v2)", $fontSmall, $b2, 239, 28)
    $g.FillRectangle($b3, 438, 30, 10, 10); $g.DrawString("Carril 3 (CH3): $n3 (S:$v3)", $fontSmall, $b3, 452, 28)
    $g.FillRectangle($b4, 651, 30, 10, 10); $g.DrawString("Carril 4 (CH4): V:$v4", $fontSmall, $b4, 665, 28)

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

    $slices = $shared.DepthSlices
    $zCopy = New-Object int[][] $slices
    $waveCopy = New-Object byte[] 32
    $newPortals = New-Object System.Collections.Generic.List[int[]]

    [System.Threading.Monitor]::Enter($shared.SyncLock)
    try {
        [Array]::Copy($shared.WaveSamples, $waveCopy, 32)
        for ($i = 0; $i -lt $slices; $i++) {
            $r = $shared.ZHistory[$i]
            $zCopy[$i] = @($r[0], $r[1], $r[2], $r[3], $r[4], $r[5], $r[6], $r[7])
        }
        $totalAct = $shared.Ch1Vol + $shared.Ch2Vol + $(if ($shared.Ch3VolShift -gt 0) { 10 } else { 0 }) + $shared.Ch4Vol
        while ($shared.PortalQueue.Count -gt 0) {
            [void]$newPortals.Add($shared.PortalQueue.Dequeue())
        }
    }
    finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }

    $vx = $w * 0.5
    $vy = $h * 0.44 # Punt de fuga central

    # Projecció perspectiva 3D amb distància focal modulada pel zoom
    $zNear = 0.14
    $zFar  = 1.00
    $zoom  = [float]$script:zoomLevel
    $focal = $zNear * $zoom

    $roadHalfW = $w * 0.085
    $floorOffY = $h * 0.085

    foreach ($ev in $newPortals) {
        [void]$portals.Add(@{
            Ch    = $ev[0]
            Vol   = $ev[1]
            Z     = $zFar
            Alpha = 235.0
        })
    }

    $speedMult = 1.0 + ($totalAct / 45.0)
    $script:gridScroll = ($script:gridScroll + 0.015 * $speedMult) % 0.08

    $renderer.BeginFrame()

    # 1. Estrelles en profunditat (Warp Starfield)
    for ($s = 0; $s -lt $stars.Count; $s++) {
        $st = $stars[$s]
        $z0 = $st.Z
        $st.Z -= (0.012 * $speedMult)
        if ($st.Z -le $zNear) {
            $st.X = [float](($rng.NextDouble() - 0.5) * 2.4)
            $st.Y = [float](($rng.NextDouble() - 0.5) * 1.8)
            $st.Z = $zFar
            $z0 = $zFar
        }
        $p0 = $focal / $z0
        $p1 = $focal / $st.Z
        $sx0 = $vx + ($st.X * $w * 0.45 * $p0)
        $sy0 = $vy + ($st.Y * $h * 0.45 * $p0)
        $sx1 = $vx + ($st.X * $w * 0.45 * $p1)
        $sy1 = $vy + ($st.Y * $h * 0.45 * $p1)
        $aSt = [int](190 * (1.0 - (($st.Z - $zNear) / ($zFar - $zNear))))
        $cSt = [GbCgbV9Dev.Visualizers.D3D9TunnelRenderer]::Argb($aSt, 175, 205, 255)
        $renderer.AddLine($sx0, $sy0, $sx1, $sy1, $cSt)
    }

    # 2. Graella perspectiva de l'autopista (5 línies longitudinals per als 4 carrils + travessers)
    $gridCol = [GbCgbV9Dev.Visualizers.D3D9TunnelRenderer]::Argb(75, 70, 95, 145)
    $pNear = $zoom
    $pFar  = $focal / $zFar
    for ($lane = -2; $lane -le 2; $lane++) {
        $lx = ($lane / 2.0) * $roadHalfW
        $xN = $vx + ($lx * $pNear)
        $yN = $vy + ($floorOffY * $pNear)
        $xF = $vx + ($lx * $pFar)
        $yF = $vy + ($floorOffY * $pFar)
        $renderer.AddLine($xF, $yF, $xN, $yN, $gridCol)
    }

    for ($zStep = ($zNear + $script:gridScroll); $zStep -lt $zFar; $zStep += 0.08) {
        $pr = $focal / $zStep
        $xl = $vx - ($roadHalfW * $pr)
        $xr = $vx + ($roadHalfW * $pr)
        $yf = $vy + ($floorOffY * $pr)
        $aG = [int](95 * [Math]::Min(1.5, $pr))
        $renderer.AddLine($xl, $yf, $xr, $yf, [GbCgbV9Dev.Visualizers.D3D9TunnelRenderer]::Argb($aG, 80, 110, 170))
    }

    # 3. Horitzó Wave RAM (32 columnes al fons + reflex invertit a sota)
    $horHalfW = $roadHalfW * $pFar * 1.35
    $horY     = $vy + ($floorOffY * $pFar) - 2.0
    $barStep  = ($horHalfW * 2.0) / 32.0
    $cWaveTop = [GbCgbV9Dev.Visualizers.D3D9TunnelRenderer]::Argb(220, 100, 245, 195)
    $cWaveBot = [GbCgbV9Dev.Visualizers.D3D9TunnelRenderer]::Argb(95, 50, 140, 200)
    $cRefl    = [GbCgbV9Dev.Visualizers.D3D9TunnelRenderer]::Argb(55, 80, 195, 175)

    for ($i = 0; $i -lt 32; $i++) {
        $amp = [float][Math]::Max(0, [Math]::Min(15, [int]$waveCopy[$i]))
        $bh  = ($amp / 15.0) * ($h * 0.14) * $zoom
        $bx0 = ($vx - $horHalfW) + ($i * $barStep) + 1.0
        $bx1 = $bx0 + [Math]::Max(1.5, $barStep - 2.0)
        if ($bh -gt 0.5) {
            $renderer.AddQuadPoly($bx0, ($horY - $bh), $cWaveTop, $bx1, ($horY - $bh), $cWaveTop, $bx1, $horY, $cWaveBot, $bx0, $horY, $cWaveBot, $true)
            $renderer.AddQuadPoly($bx0, $horY, $cRefl, $bx1, $horY, $cRefl, $bx1, ($horY + $bh * 0.45), 0, $bx0, ($horY + $bh * 0.45), 0, $true)
        }
    }

    # 4. Pòrtics de neó que avancen pel túnel en cada atac de nota
    for ($i = $portals.Count - 1; $i -ge 0; $i--) {
        $pt  = $portals[$i]
        $rgb = $chRgb[$pt.Ch]
        $pr  = $focal / $pt.Z
        $a   = [int]($pt.Alpha * [Math]::Min(1.0, ($zNear / $pt.Z) * 1.4))
        if ($a -gt 4) {
            $pxL = $vx - ($roadHalfW * 1.15 * $pr)
            $pxR = $vx + ($roadHalfW * 1.15 * $pr)
            $pyT = $vy - ($floorOffY * 1.25 * $pr)
            $pyB = $vy + ($floorOffY * $pr)
            $cP  = [GbCgbV9Dev.Visualizers.D3D9TunnelRenderer]::Argb($a, $rgb[0], $rgb[1], $rgb[2])
            $renderer.AddLine($pxL, $pyT, $pxR, $pyT, $cP)
            $renderer.AddLine($pxR, $pyT, $pxR, $pyB, $cP)
            $renderer.AddLine($pxL, $pyB, $pxL, $pyT, $cP)
        }
        $pt.Z     -= (0.016 * $speedMult)
        $pt.Alpha *= 0.965
        if ($pt.Z -le $zNear -or $pt.Alpha -lt 5.0) { $portals.RemoveAt($i) }
    }

    # 5. Cintes 3D de les notes (de l'horitzó zFar cap a la càmera zNear)
    $laneCenters = @(-0.75, -0.25, 0.25, 0.75)
    $laneHalfW   = 0.19

    for ($s = 0; $s -lt ($slices - 1); $s++) {
        $tNear = [float]$s / [float]($slices - 1)
        $tFar  = [float]($s + 1) / [float]($slices - 1)

        $z0 = $zNear + ($tNear * ($zFar - $zNear))
        $z1 = $zNear + ($tFar * ($zFar - $zNear))
        $p0 = $focal / $z0
        $p1 = $focal / $z1

        $row0 = $zCopy[$s]
        $row1 = $zCopy[$s + 1]

        for ($ch = 0; $ch -lt 4; $ch++) {
            $m0 = $row0[$ch * 2]; $v0 = $row0[$ch * 2 + 1]
            $m1 = $row1[$ch * 2]; $v1 = $row1[$ch * 2 + 1]
            if ($m0 -lt 0 -or $v0 -le 0) { continue }

            $rgb = $chRgb[$ch]
            $vNorm0 = [Math]::Min(1.0, $v0 / 15.0)
            $vNorm1 = if ($m1 -ge 0 -and $v1 -gt 0) { [Math]::Min(1.0, $v1 / 15.0) } else { $vNorm0 * 0.5 }

            $pitch0 = [Math]::Max(0.0, [Math]::Min(1.0, ($m0 - 30.0) / 78.0))
            $pitch1 = if ($m1 -ge 0) { [Math]::Max(0.0, [Math]::Min(1.0, ($m1 - 30.0) / 78.0)) } else { $pitch0 }

            $lc = $laneCenters[$ch] * $roadHalfW
            $lw = $laneHalfW * $roadHalfW * (0.55 + 0.45 * $vNorm0)

            $x0L = $vx + (($lc - $lw) * $p0)
            $x0R = $vx + (($lc + $lw) * $p0)
            $x1L = $vx + (($lc - $lw) * $p1)
            $x1R = $vx + (($lc + $lw) * $p1)

            $lift0 = $floorOffY * (0.12 + $pitch0 * 1.15)
            $lift1 = $floorOffY * (0.12 + $pitch1 * 1.15)

            $y0Base = $vy + ($floorOffY * $p0)
            $y1Base = $vy + ($floorOffY * $p1)
            $y0Top  = $vy + (($floorOffY - $lift0) * $p0)
            $y1Top  = $vy + (($floorOffY - $lift1) * $p1)

            $a0 = [int](225 * $vNorm0 * [Math]::Min(1.0, ($zNear / $z0) * 1.5))
            $a1 = [int](225 * $vNorm1 * [Math]::Min(1.0, ($zNear / $z1) * 1.5))

            $cTop0 = [GbCgbV9Dev.Visualizers.D3D9TunnelRenderer]::Argb($a0, [Math]::Min(255, $rgb[0] + 60), [Math]::Min(255, $rgb[1] + 60), [Math]::Min(255, $rgb[2] + 60))
            $cTop1 = [GbCgbV9Dev.Visualizers.D3D9TunnelRenderer]::Argb($a1, [Math]::Min(255, $rgb[0] + 60), [Math]::Min(255, $rgb[1] + 60), [Math]::Min(255, $rgb[2] + 60))
            $cBot0 = [GbCgbV9Dev.Visualizers.D3D9TunnelRenderer]::Argb([int]($a0 * 0.25), $rgb[0], $rgb[1], $rgb[2])
            $cBot1 = [GbCgbV9Dev.Visualizers.D3D9TunnelRenderer]::Argb([int]($a1 * 0.25), $rgb[0], $rgb[1], $rgb[2])

            $renderer.AddQuadPoly($x1L, $y1Top, $cTop1, $x1R, $y1Top, $cTop1, $x0R, $y0Top, $cTop0, $x0L, $y0Top, $cTop0, $true)
            $renderer.AddQuadPoly($x1L, $y1Top, $cBot1, $x0L, $y0Top, $cBot0, $x0L, $y0Base, 0, $x1L, $y1Base, 0, $true)
            $renderer.AddQuadPoly($x1R, $y1Top, $cBot1, $x0R, $y0Top, $cBot0, $x0R, $y0Base, 0, $x1R, $y1Base, 0, $true)
        }
    }

    $clearBg = [GbCgbV9Dev.Visualizers.D3D9TunnelRenderer]::Argb(255, 8, 9, 15)
    $renderer.EndFrameAndPresent($clearBg)
})

$form.Add_Shown({
    [void]$renderer.Initialize($d3dSurface.Handle, $d3dSurface.ClientSize.Width, $d3dSurface.ClientSize.Height)
    [void]$d3dSurface.Focus()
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