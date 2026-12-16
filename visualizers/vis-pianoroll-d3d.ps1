# ==============================================================================
# visualizers/vis-pianoroll-d3d.ps1
# Visualitzador musical accelerat per maquinari Direct3D 9 (Named Pipe: GbCgbV9Dev_MusicVis)
# Efectes GPU: Esteles additives, ones de xoc d'atac, espurnes i Wave RAM amb pics
# Colors: 1. Verd (CH1), 2. Blau (CH2), 3. Groc (CH3), 4. Morat (CH4)
# Codi creat per Gemini
# ==============================================================================

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Core

[System.Windows.Forms.Application]::EnableVisualStyles()

$d3dCode = @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace GbCgbV9Dev.Visualizers
{
    [StructLayout(LayoutKind.Sequential)]
    public struct D3DVertex
    {
        public float X;
        public float Y;
        public float Z;
        public float RHW;
        public uint Color;

        public D3DVertex(float x, float y, uint color)
        {
            X = x - 0.5f;
            Y = y - 0.5f;
            Z = 0.0f;
            RHW = 1.0f;
            Color = color;
        }
    }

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
        public int Windowed;
        public int EnableAutoDepthStencil;
        public uint AutoDepthStencilFormat;
        public uint Flags;
        public uint FullScreen_RefreshRateInHz;
        public uint PresentationInterval;
    }

    public sealed class D3D9PianoRenderer : IDisposable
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
            uint behaviorFlags, ref D3DPRESENT_PARAMETERS pp, out IntPtr ppReturnedDeviceInterface);

        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int ResetDelegate(IntPtr self, ref D3DPRESENT_PARAMETERS pp);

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
            [In] D3DVertex[] pVertexStreamZeroData, uint vertexStreamZeroStride);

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

        private readonly List<D3DVertex> alphaTris = new List<D3DVertex>(8192);
        private readonly List<D3DVertex> addTris = new List<D3DVertex>(16384);
        private readonly List<D3DVertex> lines = new List<D3DVertex>(1024);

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

                D3DPRESENT_PARAMETERS pp = BuildPresentParams(width, height);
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

        private D3DPRESENT_PARAMETERS BuildPresentParams(int w, int h)
        {
            return new D3DPRESENT_PARAMETERS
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
                PresentationInterval = 0x80000000 // D3DPRESENT_INTERVAL_IMMEDIATE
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
            D3DPRESENT_PARAMETERS pp = BuildPresentParams(width, height);
            if (fnReset(device, ref pp) >= 0)
            {
                ConfigureDefaultStates();
            }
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
            lines.Add(new D3DVertex(x1, y1, color));
            lines.Add(new D3DVertex(x2, y2, color));
        }

        public void AddQuadGradient(float x1, float y1, float x2, float y2, uint cTopLeft, uint cTopRight, uint cBottomRight, uint cBottomLeft, bool additive)
        {
            var target = additive ? addTris : alphaTris;
            var v0 = new D3DVertex(x1, y1, cTopLeft);
            var v1 = new D3DVertex(x2, y1, cTopRight);
            var v2 = new D3DVertex(x2, y2, cBottomRight);
            var v3 = new D3DVertex(x1, y2, cBottomLeft);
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

                var i0 = new D3DVertex(cx + c0 * innerR, cy + s0 * innerR, innerCol);
                var o0 = new D3DVertex(cx + c0 * outerR, cy + s0 * outerR, outerCol);
                var o1 = new D3DVertex(cx + c1 * outerR, cy + s1 * outerR, outerCol);
                var i1 = new D3DVertex(cx + c1 * innerR, cy + s1 * innerR, innerCol);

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

                // 1. Fons i panells amb alpha normal
                if (alphaTris.Count >= 3)
                {
                    fnSetRenderState(device, D3DRS_SRCBLEND, D3DBLEND_SRCALPHA);
                    fnSetRenderState(device, D3DRS_DESTBLEND, D3DBLEND_INVSRCALPHA);
                    fnDrawPrimitiveUP(device, D3DPT_TRIANGLELIST, (uint)(alphaTris.Count / 3), alphaTris.ToArray(), 20);
                }

                // 2. Graella i contorns
                if (lines.Count >= 2)
                {
                    fnSetRenderState(device, D3DRS_SRCBLEND, D3DBLEND_SRCALPHA);
                    fnSetRenderState(device, D3DRS_DESTBLEND, D3DBLEND_INVSRCALPHA);
                    fnDrawPrimitiveUP(device, D3DPT_LINELIST, (uint)(lines.Count / 2), lines.ToArray(), 20);
                }

                // 3. Efectes D3D amb fusio additiva (esteles, halos, ones de xoc i espurnes)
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

Add-Type -TypeDefinition $d3dCode -Language CSharp

$shared = [hashtable]::Synchronized(@{
    PipeName    = "GbCgbV9Dev_MusicVis"
    MidiMin     = 24   # C1 (24..35 reservat per a percussio CH4)
    MidiMax     = 108  # C8
    HistoryCols = 140
    SyncLock    = (New-Object object)
    StopFlag    = $false
    Client      = $null
    StatusText  = "Esperant connexio a \\.\pipe\GbCgbV9Dev_MusicVis..."
    Connected   = $false
    FrameNum    = [uint32]0
    Ch1Hz       = [double]0.0
    Ch2Hz       = [double]0.0
    Ch3Hz       = [double]0.0
    Ch4Hz       = [double]0.0
    Ch1Vol      = 0
    Ch2Vol      = 0
    Ch3VolShift = 0
    Ch4Vol      = 0
    WaveSamples = (New-Object byte[] 32)
    # Cada columna guarda @(m1, v1, m2, v2, m3, v3, m4, v4)
    RollHistory = (New-Object System.Collections.Generic.List[int[]])
    # Cua d'esdeveniments d'atac per generar ones de xoc i espurnes al fil gràfic
    OnsetQueue  = (New-Object System.Collections.Generic.Queue[int[]])
})

for ($i = 0; $i -lt $shared.HistoryCols; $i++) {
    [void]$shared.RollHistory.Add(@(-1, 0, -1, 0, -1, 0, -1, 0))
}

$script:noteNames = @("C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B")

function Convert-HzToMidi([double]$hz) {
    if ($hz -lt 20.0 -or $hz -gt 16000.0) { return -1 }
    $midi = [int][Math]::Round(69.0 + 12.0 * ([Math]::Log($hz / 440.0) / [Math]::Log(2.0)))
    if ($midi -lt 36 -or $midi -gt $shared.MidiMax) { return -1 }
    return $midi
}

function Format-MidiNote([int]$midi) {
    if ($midi -lt 0) { return "---" }
    $name = $script:noteNames[$midi % 12]
    $oct  = [int][Math]::Floor($midi / 12) - 1
    return "$name$oct"
}

# --- Fil lector del Named Pipe ---
$rs = [runspacefactory]::CreateRunspace()
$rs.Open()
$rs.SessionStateProxy.SetVariable("shared", $shared)

$psWorker = [powershell]::Create()
$psWorker.Runspace = $rs
[void]$psWorker.AddScript({
    $prevMidi = @(-1, -1, -1, -1)
    $prevVol  = @(0, 0, 0, 0)

    function Convert-HzToMidiWorker([double]$hz) {
        if ($hz -lt 20.0 -or $hz -gt 16000.0) { return -1 }
        $m = [int][Math]::Round(69.0 + 12.0 * ([Math]::Log($hz / 440.0) / [Math]::Log(2.0)))
        if ($m -lt 36 -or $m -gt $shared.MidiMax) { return -1 }
        return $m
    }

    function Convert-NoiseToRowWorker([double]$hz, [int]$vol, [int]$shift, [int]$chMask) {
        if ($vol -le 0) { return -1 }
        if ($chMask -ne 0 -and (($chMask -band 8) -eq 0)) { return -1 }
        if ($hz -gt 0.0) {
            $norm = ([Math]::Log([Math]::Max(60.0, [Math]::Min(16000.0, $hz)) / 60.0) / [Math]::Log(16000.0 / 60.0))
            $offset = [int][Math]::Round($norm * 11.0)
            return (24 + [Math]::Max(0, [Math]::Min(11, $offset)))
        }
        $invShift = [Math]::Max(0, [Math]::Min(11, 13 - $shift))
        return (24 + $invShift)
    }

    function Push-SnapshotWorker([uint32]$frame, [int]$chMask, [double]$c1Hz, [int]$c1Vol, [double]$c2Hz, [int]$c2Vol, [double]$c3Hz, [int]$c3Shift, [double]$c4Hz, [int]$c4Vol, [int]$c4Shift, [byte[]]$wave16) {
        $ch1On = ($c1Vol -gt 0) -and (($chMask -eq 0) -or (($chMask -band 1) -ne 0))
        $ch2On = ($c2Vol -gt 0) -and (($chMask -eq 0) -or (($chMask -band 2) -ne 0))
        $ch3On = ($c3Shift -gt 0) -and (($chMask -eq 0) -or (($chMask -band 4) -ne 0))

        $m1 = if ($ch1On) { Convert-HzToMidiWorker $c1Hz } else { -1 }
        $m2 = if ($ch2On) { Convert-HzToMidiWorker $c2Hz } else { -1 }
        $m3 = if ($ch3On) { Convert-HzToMidiWorker $c3Hz } else { -1 }
        $m4 = Convert-NoiseToRowWorker $c4Hz $c4Vol $c4Shift $chMask

        $v1 = if ($m1 -ge 0) { $c1Vol } else { 0 }
        $v2 = if ($m2 -ge 0) { $c2Vol } else { 0 }
        # Mapeja volShift (1=100%, 2=50%, 3=25%) a escala 0..15 per homogeneïtat visual
        $v3 = if ($m3 -ge 0) { switch ($c3Shift) { 1 { 15 } 2 { 9 } 3 { 5 } default { 0 } } } else { 0 }
        $v4 = if ($m4 -ge 0) { $c4Vol } else { 0 }

        $curM = @($m1, $m2, $m3, $m4)
        $curV = @($v1, $v2, $v3, $v4)

        [System.Threading.Monitor]::Enter($shared.SyncLock)
        try {
            $shared.Connected   = $true
            $shared.FrameNum    = $frame
            $shared.Ch1Hz       = $c1Hz
            $shared.Ch2Hz       = $c2Hz
            $shared.Ch3Hz       = $c3Hz
            $shared.Ch4Hz       = $c4Hz
            $shared.Ch1Vol      = $v1
            $shared.Ch2Vol      = $v2
            $shared.Ch3VolShift = if ($m3 -ge 0) { $c3Shift } else { 0 }
            $shared.Ch4Vol      = $v4

            # Detecta atacs (nova nota o re-trigger d'envolupant)
            for ($ch = 0; $ch -lt 4; $ch++) {
                if ($curM[$ch] -ge 0 -and $curV[$ch] -gt 0) {
                    if ($curM[$ch] -ne $prevMidi[$ch] -or ($curV[$ch] - $prevVol[$ch]) -ge 3) {
                        if ($shared.OnsetQueue.Count -lt 64) {
                            $shared.OnsetQueue.Enqueue(@($ch, $curM[$ch], $curV[$ch]))
                        }
                    }
                }
                $prevMidi[$ch] = $curM[$ch]
                $prevVol[$ch]  = $curV[$ch]
            }

            if ($null -ne $wave16) {
                for ($i = 0; $i -lt 16; $i++) {
                    $b = if ($i -lt $wave16.Length) { $wave16[$i] } else { [byte]0 }
                    $shared.WaveSamples[$i * 2]     = [byte](($b -shr 4) -band 0x0F)
                    $shared.WaveSamples[$i * 2 + 1] = [byte]($b -band 0x0F)
                }
            }

            if ($shared.RollHistory.Count -ge $shared.HistoryCols) {
                $shared.RollHistory.RemoveAt(0)
            }
            [void]$shared.RollHistory.Add(@($m1, $v1, $m2, $v2, $m3, $v3, $m4, $v4))
            $shared.StatusText = "Connectat a \\.\pipe\$($shared.PipeName) | Frame #$frame"
        }
        finally {
            [System.Threading.Monitor]::Exit($shared.SyncLock)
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

                while ($accLen -ge 4) {
                    if ($accBuf[0] -eq 0x47 -and $accBuf[1] -eq 0x42 -and $accBuf[2] -eq 0x4D -and $accBuf[3] -eq 0x56) {
                        if ($accLen -lt 128) { break }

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

                        $wave16 = New-Object byte[] 16
                        [Array]::Copy($accBuf, 48, $wave16, 0, 16)
                        Push-SnapshotWorker $frame $chMask $c1Hz $c1Vol $c2Hz $c2Vol $c3Hz $c3Shift $c4Hz $c4Vol $c4Shift $wave16

                        $rem = $accLen - 128
                        if ($rem -gt 0) { [Array]::Copy($accBuf, 128, $accBuf, 0, $rem) }
                        $accLen = $rem
                    }
                    else {
                        $nlIdx = [Array]::IndexOf($accBuf, [byte]10, 0, $accLen)
                        if ($nlIdx -lt 0) { break }

                        $line = [System.Text.Encoding]::UTF8.GetString($accBuf, 0, $nlIdx).Trim("`r")
                        $consumed = $nlIdx + 1
                        $rem = $accLen - $consumed
                        if ($rem -gt 0) { [Array]::Copy($accBuf, $consumed, $accBuf, 0, $rem) }
                        $accLen = $rem

                        if ($line.Length -gt 0) {
                            try {
                                $obj = $line | ConvertFrom-Json
                                if ($null -ne $obj -and $obj.magic -eq "GBMV") {
                                    $wb = New-Object byte[] 16
                                    $wh = [string]$obj.wave
                                    if ($wh.Length -ge 32) {
                                        for ($k = 0; $k -lt 16; $k++) { $wb[$k] = [Convert]::ToByte($wh.Substring($k * 2, 2), 16) }
                                    }
                                    $jm = if ($null -ne $obj.chMask) { [int]$obj.chMask } else { 0 }
                                    Push-SnapshotWorker ([uint32]$obj.frame) $jm ([double]$obj.ch1.hz) ([int]$obj.ch1.vol) ([double]$obj.ch2.hz) ([int]$obj.ch2.vol) ([double]$obj.ch3.hz) ([int]$obj.ch3.volShift) ([double]$obj.ch4.hz) ([int]$obj.ch4.vol) 6 $wb
                                }
                            }
                            catch {}
                        }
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

# --- Interfície gràfica amb HUD superior + superfície Direct3D 9 ---
$form = New-Object System.Windows.Forms.Form
$form.Text = "Visualitzador Musical D3D9 - Esteles, Ones de Xoc i Particules (GBMV)"
$form.ClientSize = New-Object System.Drawing.Size(940, 620)
$form.MinimumSize = New-Object System.Drawing.Size(680, 460)
$form.StartPosition = "CenterScreen"
$form.BackColor = [System.Drawing.Color]::FromArgb(12, 14, 20)

$hudPanel = New-Object System.Windows.Forms.Panel
$hudPanel.Dock = "Top"
$hudPanel.Height = 52
$hudPanel.BackColor = [System.Drawing.Color]::FromArgb(14, 16, 23)

$piHudBuf = $hudPanel.GetType().GetProperty("DoubleBuffered", [System.Reflection.BindingFlags]$([System.Reflection.BindingFlags]::Instance -bor [System.Reflection.BindingFlags]::NonPublic))
if ($null -ne $piHudBuf) { $piHudBuf.SetValue($hudPanel, $true, $null) }

$d3dSurface = New-Object System.Windows.Forms.Panel
$d3dSurface.Dock = "Fill"
$d3dSurface.BackColor = [System.Drawing.Color]::FromArgb(10, 12, 18)

$form.Controls.Add($d3dSurface)
$form.Controls.Add($hudPanel)

$renderer = New-Object GbCgbV9Dev.Visualizers.D3D9PianoRenderer

# Estat d'efectes D3D (ones de xoc i partícules)
$shockwaves = New-Object System.Collections.Generic.List[hashtable]
$particles  = New-Object System.Collections.Generic.List[hashtable]
$wavePeaks  = New-Object float[] 32
$rng        = New-Object System.Random

# Paleta RGB dels 4 canals (1. Verd, 2. Blau, 3. Groc, 4. Morat)
$chRgb = @(
    @(80, 225, 125),   # CH1 Verd
    @(80, 185, 255),   # CH2 Blau
    @(248, 212, 65),   # CH3 Groc
    @(190, 110, 255)   # CH4 Morat
)

$hudPanel.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::FromArgb(14, 16, 23))

    [System.Threading.Monitor]::Enter($shared.SyncLock)
    try {
        $isConn = $shared.Connected
        $stTxt  = $shared.StatusText
        $v1     = $shared.Ch1Vol
        $v2     = $shared.Ch2Vol
        $v3     = $shared.Ch3VolShift
        $v4     = $shared.Ch4Vol
        $n1     = if ($v1 -gt 0) { Format-MidiNote (Convert-HzToMidi $shared.Ch1Hz) } else { "---" }
        $n2     = if ($v2 -gt 0) { Format-MidiNote (Convert-HzToMidi $shared.Ch2Hz) } else { "---" }
        $n3     = if ($v3 -gt 0) { Format-MidiNote (Convert-HzToMidi $shared.Ch3Hz) } else { "---" }
    }
    finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }

    $fontTitle = New-Object System.Drawing.Font("Consolas", 9.5, [System.Drawing.FontStyle]::Bold)
    $fontSmall = New-Object System.Drawing.Font("Consolas", 8.5)

    $pillColor = if ($isConn) { [System.Drawing.Color]::FromArgb(64, 215, 125) } else { [System.Drawing.Color]::FromArgb(225, 145, 50) }
    $pillBrush = New-Object System.Drawing.SolidBrush($pillColor)
    $g.FillEllipse($pillBrush, 12, 10, 11, 11)

    $modeTag = if ($renderer.IsHardwareActive) { "[D3D9 GPU]" } else { "[Sense D3D9]" }
    $g.DrawString("$modeTag $stTxt", $fontTitle, [System.Drawing.Brushes]::Gainsboro, 30, 7)

    $b1 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 80, 225, 125))
    $b2 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 80, 185, 255))
    $b3 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 248, 212, 65))
    $b4 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 190, 110, 255))

    $g.FillRectangle($b1, 12, 31, 10, 10);  $g.DrawString("CH1: $n1 (V:$v1)", $fontSmall, $b1, 26, 29)
    $g.FillRectangle($b2, 185, 31, 10, 10); $g.DrawString("CH2: $n2 (V:$v2)", $fontSmall, $b2, 199, 29)
    $g.FillRectangle($b3, 358, 31, 10, 10); $g.DrawString("CH3: $n3 (S:$v3)", $fontSmall, $b3, 372, 29)
    $g.FillRectangle($b4, 531, 31, 10, 10); $g.DrawString("CH4 Noise (V:$v4)", $fontSmall, $b4, 545, 29)

    $fontTitle.Dispose(); $fontSmall.Dispose(); $pillBrush.Dispose()
    $b1.Dispose(); $b2.Dispose(); $b3.Dispose(); $b4.Dispose()
})

$d3dSurface.Add_Resize({
    if ($renderer.IsHardwareActive) {
        $renderer.Resize($d3dSurface.ClientSize.Width, $d3dSurface.ClientSize.Height)
    }
})

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 16  # ~60 FPS
$timer.Add_Tick({
    if ($d3dSurface.IsDisposed) { return }
    $hudPanel.Invalidate()

    if (-not $renderer.IsHardwareActive) { return }

    $w = [float]$d3dSurface.ClientSize.Width
    $h = [float]$d3dSurface.ClientSize.Height
    if ($w -lt 80 -or $h -lt 80) { return }

    $cols = $shared.HistoryCols
    $histCopy = New-Object int[][] $cols
    $waveCopy = New-Object byte[] 32
    $newOnsets = New-Object System.Collections.Generic.List[int[]]

    [System.Threading.Monitor]::Enter($shared.SyncLock)
    try {
        [Array]::Copy($shared.WaveSamples, $waveCopy, 32)
        for ($i = 0; $i -lt $cols; $i++) {
            $r = $shared.RollHistory[$i]
            $histCopy[$i] = @($r[0], $r[1], $r[2], $r[3], $r[4], $r[5], $r[6], $r[7])
        }
        while ($shared.OnsetQueue.Count -gt 0) {
            [void]$newOnsets.Add($shared.OnsetQueue.Dequeue())
        }
    }
    finally { [System.Threading.Monitor]::Exit($shared.SyncLock) }

    $rollLeft   = 18.0
    $rollTop    = 10.0
    $rollWidth  = [Math]::Max(100.0, $w - 36.0)
    $rollHeight = [Math]::Max(140.0, ($h - 32.0) * 0.70)

    $midiSpan = [float]($shared.MidiMax - $shared.MidiMin + 1)
    $rowH     = $rollHeight / $midiSpan
    $colW     = $rollWidth / [float]$cols

    # Converteix nous atacs en ones de xoc i espurnes D3D al capçal dret (playhead)
    $headX = $rollLeft + $rollWidth - ($colW * 0.5)
    foreach ($ev in $newOnsets) {
        $ch   = $ev[0]
        $midi = $ev[1]
        $vol  = $ev[2]
        $rel  = [float]($midi - $shared.MidiMin)
        $hy   = $rollTop + $rollHeight - (($rel + 0.5) * $rowH)

        [void]$shockwaves.Add(@{
            Ch     = $ch
            X      = $headX
            Y      = $hy
            Radius = 3.0
            MaxR   = [float](18.0 + $vol * 2.2)
            Alpha  = 235.0
        })

        $sparkCount = if ($ch -eq 3) { 8 } else { 5 }
        for ($sp = 0; $sp -lt $sparkCount; $sp++) {
            $ang = ($rng.NextDouble() * [Math]::PI * 1.4) + ([Math]::PI * 0.3) # cap a l'esquerra/amunt/avall
            $spd = 1.2 + ($rng.NextDouble() * (1.8 + $vol * 0.18))
            [void]$particles.Add(@{
                Ch    = $ch
                X     = $headX
                Y     = $hy
                Vx    = [float]([Math]::Cos($ang) * $spd)
                Vy    = [float]([Math]::Sin($ang) * $spd)
                Size  = [float](2.0 + $rng.NextDouble() * 2.2)
                Alpha = 255.0
            })
        }
    }

    $renderer.BeginFrame()

    # 1. Fons del panell del Piano Roll
    $bgPanel = [GbCgbV9Dev.Visualizers.D3D9PianoRenderer]::Argb(255, 16, 19, 27)
    $renderer.AddQuadGradient($rollLeft, $rollTop, ($rollLeft + $rollWidth), ($rollTop + $rollHeight), $bgPanel, $bgPanel, $bgPanel, $bgPanel, $false)

    # 2. Graella d'octaves i línia separadora de CH4
    $gridCol  = [GbCgbV9Dev.Visualizers.D3D9PianoRenderer]::Argb(55, 65, 75, 98)
    $noiseCol = [GbCgbV9Dev.Visualizers.D3D9PianoRenderer]::Argb(140, 145, 90, 210)
    for ($m = $shared.MidiMin; $m -le $shared.MidiMax; $m++) {
        $rel = [float]($m - $shared.MidiMin)
        $yPos = $rollTop + $rollHeight - (($rel + 1.0) * $rowH)
        if ($m -eq 36) {
            $renderer.AddLine($rollLeft, ($yPos + $rowH), ($rollLeft + $rollWidth), ($yPos + $rowH), $noiseCol)
        }
        elseif (($m % 12) -eq 0) {
            $renderer.AddLine($rollLeft, $yPos, ($rollLeft + $rollWidth), $yPos, $gridCol)
        }
    }

    # Línia de capçal de temps real a la dreta
    $playheadCol = [GbCgbV9Dev.Visualizers.D3D9PianoRenderer]::Argb(110, 255, 255, 255)
    $renderer.AddLine($headX, $rollTop, $headX, ($rollTop + $rollHeight), $playheadCol)

    # 3. Esteles additives de les notes (cua esvaïda a l'esquerra + halo volumètric)
    $baseH = [Math]::Max(3.2, $rowH * 1.15)
    for ($c = 0; $c -lt $cols; $c++) {
        $ageNorm = [float]$c / [float][Math]::Max(1, ($cols - 1)) # 0 = antic (esquerra), 1 = recent (dreta)
        $trailFactor = [Math]::Pow($ageNorm, 1.45)
        $x0 = $rollLeft + ($c * $colW)
        $x1 = $x0 + $colW + 0.8

        $row = $histCopy[$c]
        for ($ch = 0; $ch -lt 4; $ch++) {
            $midiVal = $row[$ch * 2]
            $volVal  = $row[$ch * 2 + 1]
            if ($midiVal -lt $shared.MidiMin -or $midiVal -gt $shared.MidiMax -or $volVal -le 0) { continue }

            $rgb = $chRgb[$ch]
            $volNorm = [Math]::Min(1.0, $volVal / 15.0)
            $rel = [float]($midiVal - $shared.MidiMin)
            $cy  = $rollTop + $rollHeight - (($rel + 0.5) * $rowH)

            # L'estela s'estreny cap a l'esquerra
            $halfH = ($baseH * (0.35 + 0.65 * $trailFactor) * (0.55 + 0.45 * $volNorm)) * 0.5
            $haloHalfH = $halfH * 2.1

            $aLeft  = [int](185 * $trailFactor * $volNorm)
            $aRight = [int](230 * [Math]::Min(1.0, ($ageNorm + 0.03)) * $volNorm)

            $cCoreL = [GbCgbV9Dev.Visualizers.D3D9PianoRenderer]::Argb($aLeft, $rgb[0], $rgb[1], $rgb[2])
            $cCoreR = [GbCgbV9Dev.Visualizers.D3D9PianoRenderer]::Argb($aRight, $rgb[0], $rgb[1], $rgb[2])
            $renderer.AddQuadGradient($x0, ($cy - $halfH), $x1, ($cy + $halfH), $cCoreL, $cCoreR, $cCoreR, $cCoreL, $true)

            # Halo exterior suau additiu
            $cHaloL = [GbCgbV9Dev.Visualizers.D3D9PianoRenderer]::Argb([int]($aLeft * 0.28), $rgb[0], $rgb[1], $rgb[2])
            $cHaloR = [GbCgbV9Dev.Visualizers.D3D9PianoRenderer]::Argb([int]($aRight * 0.34), $rgb[0], $rgb[1], $rgb[2])
            $renderer.AddQuadGradient($x0, ($cy - $haloHalfH), $x1, ($cy + $haloHalfH), $cHaloL, $cHaloR, $cHaloR, $cHaloL, $true)
        }
    }

    # 4. Capçals incandescents per a les notes actives a la columna més recent
    $lastRow = $histCopy[$cols - 1]
    for ($ch = 0; $ch -lt 4; $ch++) {
        $midiVal = $lastRow[$ch * 2]
        $volVal  = $lastRow[$ch * 2 + 1]
        if ($midiVal -ge $shared.MidiMin -and $midiVal -le $shared.MidiMax -and $volVal -gt 0) {
            $rgb = $chRgb[$ch]
            $rel = [float]($midiVal - $shared.MidiMin)
            $cy  = $rollTop + $rollHeight - (($rel + 0.5) * $rowH)
            $rOuter = [float](6.0 + $volVal * 0.55)
            $rInner = [float](2.8 + $volVal * 0.22)

            $cOuter = [GbCgbV9Dev.Visualizers.D3D9PianoRenderer]::Argb(165, $rgb[0], $rgb[1], $rgb[2])
            $cHot   = [GbCgbV9Dev.Visualizers.D3D9PianoRenderer]::Argb(245, 255, 255, 255)
            $renderer.AddQuadGradient(($headX - $rOuter), ($cy - $rOuter), ($headX + $rOuter), ($cy + $rOuter), $cOuter, $cOuter, $cOuter, $cOuter, $true)
            $renderer.AddQuadGradient(($headX - $rInner), ($cy - $rInner), ($headX + $rInner), ($cy + $rInner), $cHot, $cHot, $cHot, $cHot, $true)
        }
    }

    # 5. Ones de xoc d'atac (anells expansius D3D)
    for ($i = $shockwaves.Count - 1; $i -ge 0; $i--) {
        $sw = $shockwaves[$i]
        $rgb = $chRgb[$sw.Ch]
        $a = [int]$sw.Alpha
        if ($a -gt 4) {
            $cIn  = [GbCgbV9Dev.Visualizers.D3D9PianoRenderer]::Argb([int]($a * 0.25), $rgb[0], $rgb[1], $rgb[2])
            $cOut = [GbCgbV9Dev.Visualizers.D3D9PianoRenderer]::Argb($a, [Math]::Min(255, $rgb[0] + 55), [Math]::Min(255, $rgb[1] + 55), [Math]::Min(255, $rgb[2] + 55))
            $renderer.AddRing($sw.X, $sw.Y, [Math]::Max(1.0, $sw.Radius - 3.2), $sw.Radius, $cIn, $cOut, 24, $true)
        }
        $sw.Radius += 1.65
        $sw.Alpha  *= 0.88
        $sw.X      -= ($colW * 0.45)
        if ($sw.Alpha -lt 5.0 -or $sw.Radius -gt $sw.MaxR) {
            $shockwaves.RemoveAt($i)
        }
    }

    # 6. Espurnes de partícules D3D
    for ($i = $particles.Count - 1; $i -ge 0; $i--) {
        $pt = $particles[$i]
        $rgb = $chRgb[$pt.Ch]
        $a = [int]$pt.Alpha
        if ($a -gt 4) {
            $sz = $pt.Size
            $cPt = [GbCgbV9Dev.Visualizers.D3D9PianoRenderer]::Argb($a, [Math]::Min(255, $rgb[0] + 45), [Math]::Min(255, $rgb[1] + 45), [Math]::Min(255, $rgb[2] + 45))
            $renderer.AddQuadGradient(($pt.X - $sz), ($pt.Y - $sz), ($pt.X + $sz), ($pt.Y + $sz), $cPt, $cPt, $cPt, $cPt, $true)
        }
        $pt.X     += $pt.Vx
        $pt.Y     += $pt.Vy
        $pt.Vy    += 0.08
        $pt.Alpha *= 0.91
        if ($pt.Alpha -lt 6.0) {
            $particles.RemoveAt($i)
        }
    }

    # 7. Wave RAM inferior (32 barres D3D amb degradat + pics flotants)
    $waveTop    = $rollTop + $rollHeight + 14.0
    $waveHeight = [Math]::Max(65.0, $h - $waveTop - 12.0)
    $renderer.AddQuadGradient($rollLeft, $waveTop, ($rollLeft + $rollWidth), ($waveTop + $waveHeight), $bgPanel, $bgPanel, $bgPanel, $bgPanel, $false)

    $slotW = $rollWidth / 32.0
    $pad   = [Math]::Max(1.2, $slotW * 0.16)
    $barW  = [Math]::Max(2.0, $slotW - $pad * 2.0)

    $cBarTop = [GbCgbV9Dev.Visualizers.D3D9PianoRenderer]::Argb(235, 110, 245, 195)
    $cBarBot = [GbCgbV9Dev.Visualizers.D3D9PianoRenderer]::Argb(90, 45, 130, 175)
    $cPeak   = [GbCgbV9Dev.Visualizers.D3D9PianoRenderer]::Argb(240, 220, 255, 240)

    for ($i = 0; $i -lt 32; $i++) {
        $amp = [float][Math]::Max(0, [Math]::Min(15, [int]$waveCopy[$i]))
        if ($amp -ge $wavePeaks[$i]) { $wavePeaks[$i] = $amp }
        else { $wavePeaks[$i] = [Math]::Max(0.0, $wavePeaks[$i] - 0.25) }

        $bx = $rollLeft + ($i * $slotW) + $pad
        $byBase = $waveTop + $waveHeight - 3.0
        $bh = ($amp / 15.0) * ($waveHeight - 8.0)

        if ($bh -gt 0.5) {
            $renderer.AddQuadGradient($bx, ($byBase - $bh), ($bx + $barW), $byBase, $cBarTop, $cBarTop, $cBarBot, $cBarBot, $true)
        }

        $pkH = ($wavePeaks[$i] / 15.0) * ($waveHeight - 8.0)
        $pkY = $byBase - $pkH
        $renderer.AddQuadGradient($bx, ($pkY - 2.0), ($bx + $barW), $pkY, $cPeak, $cPeak, $cPeak, $cPeak, $true)
    }

    $clearBg = [GbCgbV9Dev.Visualizers.D3D9PianoRenderer]::Argb(255, 10, 12, 18)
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

[void]$form.ShowDialog()