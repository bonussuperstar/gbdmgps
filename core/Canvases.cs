// core/Canvases.cs - GbCgbV9Dev
// Controls GDI+ sobre memoria pinned: GbCanvas, VRAM, Tilemap, Scope, OAM i CGB CRAM
// Codi creat per Gemini
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

namespace GbCgbV9Dev
{
    public class GbCanvas : Panel
    {
        public readonly int[] Pixels = new int[160 * 144];
        public readonly int[] SgbPixels = new int[256 * 224];
        private GCHandle pixelHandle, sgbHandle;
        private Bitmap displayBitmap, sgbBitmap;
        public bool IntegerScale = true;
        public bool SgbBorderActive = false;

        public GbCanvas()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.Opaque, true);
            UpdateStyles();
            BackColor = Color.Black;
            Dock = DockStyle.Fill;

            pixelHandle = GCHandle.Alloc(Pixels, GCHandleType.Pinned);
            displayBitmap = new Bitmap(160, 144, 160 * 4, PixelFormat.Format32bppRgb, pixelHandle.AddrOfPinnedObject());

            sgbHandle = GCHandle.Alloc(SgbPixels, GCHandleType.Pinned);
            sgbBitmap = new Bitmap(256, 224, 256 * 4, PixelFormat.Format32bppRgb, sgbHandle.AddrOfPinnedObject());
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.Clear(Color.Black);
            int cw = ClientSize.Width, ch = ClientSize.Height;
            Bitmap bmp = SgbBorderActive ? sgbBitmap : displayBitmap;
            int bw = SgbBorderActive ? 256 : 160;
            int bh = SgbBorderActive ? 224 : 144;
            if (cw <= 0 || ch <= 0 || bmp == null) return;

            int dw, dh;
            if (IntegerScale && cw >= bw && ch >= bh)
            {
                int s = Math.Max(1, Math.Min(cw / bw, ch / bh));
                dw = bw * s;
                dh = bh * s;
            }
            else
            {
                double s = Math.Min(cw / (double)bw, ch / (double)bh);
                dw = (int)Math.Round(bw * s);
                dh = (int)Math.Round(bh * s);
            }

            g.InterpolationMode = InterpolationMode.NearestNeighbor;
            g.PixelOffsetMode = PixelOffsetMode.Half;
            g.CompositingMode = CompositingMode.SourceCopy;
            g.CompositingQuality = CompositingQuality.HighSpeed;
            g.DrawImage(bmp, (cw - dw) / 2, (ch - dh) / 2, dw, dh);
        }

        protected override void OnResize(EventArgs e) { base.OnResize(e); Invalidate(); }

        protected override void Dispose(bool d)
        {
            if (d)
            {
                if (displayBitmap != null) { displayBitmap.Dispose(); displayBitmap = null; }
                if (sgbBitmap != null) { sgbBitmap.Dispose(); sgbBitmap = null; }
            }
            if (pixelHandle.IsAllocated) pixelHandle.Free();
            if (sgbHandle.IsAllocated) sgbHandle.Free();
            base.Dispose(d);
        }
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

    // Visor en directe de les 16 paletes CGB (8 BG + 8 OBJ x 4 colors RGB555)
    public class CgbPaletteCanvas : Panel
    {
        private readonly int[] bgPal = new int[32];
        private readonly int[] objPal = new int[32];
        private bool cgbActive = false;

        private readonly Font fontLbl = new Font("Consolas", 8f, FontStyle.Regular);
        private readonly SolidBrush bgBrush = new SolidBrush(Color.FromArgb(28, 31, 38));
        private readonly SolidBrush textBrush = new SolidBrush(Color.FromArgb(190, 200, 212));
        private readonly Pen borderPen = new Pen(Color.FromArgb(65, 72, 86));

        public CgbPaletteCanvas()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.Opaque, true);
            UpdateStyles();
            Size = new Size(256, 136);
        }

        public void UpdateFromEmulator(Emulator emu)
        {
            cgbActive = emu.IsCgbMode;
            emu.CopyCgbPalettes(bgPal, objPal);
            Invalidate();
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.FillRectangle(bgBrush, 0, 0, Width, Height);
            g.DrawRectangle(borderPen, 0, 0, Width - 1, Height - 1);

            if (!cgbActive)
            {
                g.DrawString("CRAM CGB (inactiu en mode DMG)", fontLbl, textBrush, 8, 58);
                return;
            }

            g.DrawString("BG Pal 0-7", fontLbl, textBrush, 6, 4);
            g.DrawString("OBJ Pal 0-7", fontLbl, textBrush, 134, 4);

            for (int p = 0; p < 8; p++)
            {
                int y = 20 + p * 14;
                g.DrawString(p.ToString(), fontLbl, textBrush, 4, y - 1);
                g.DrawString(p.ToString(), fontLbl, textBrush, 132, y - 1);

                for (int c = 0; c < 4; c++)
                {
                    using (SolidBrush bBg = new SolidBrush(Color.FromArgb(bgPal[p * 4 + c])))
                    {
                        g.FillRectangle(bBg, 18 + c * 26, y, 24, 11);
                        g.DrawRectangle(borderPen, 18 + c * 26, y, 24, 11);
                    }
                    using (SolidBrush bObj = new SolidBrush(Color.FromArgb(objPal[p * 4 + c])))
                    {
                        g.FillRectangle(bObj, 146 + c * 26, y, 24, 11);
                        g.DrawRectangle(borderPen, 146 + c * 26, y, 24, 11);
                    }
                }
            }
        }

        protected override void Dispose(bool d)
        {
            if (d) { fontLbl.Dispose(); bgBrush.Dispose(); textBrush.Dispose(); borderPen.Dispose(); }
            base.Dispose(d);
        }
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
            g.DrawString(string.Format("Wave RAM (0xFF30-0xFF3F) - 32 mostres 4-bit  |  NR52:{0}  NR50:L{1}/R{2}  NR51:${3:X2}",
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
}