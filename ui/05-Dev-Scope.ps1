# ==============================================================================
# ui\05-Dev-Scope.ps1
# Oscil-loscopi APU en C# (25 FPS) amb Histograma Wave RAM 16B i Estereo L/R
# ==============================================================================

$script:scopeForm   = $null
$script:scopeCanvas = $null

$csharpScopeControlV3 = @"
using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Reflection;
using System.Text;
using System.Windows.Forms;

namespace GbDevScope
{
    public sealed class ApuStereoScopeV3Control : PictureBox
    {
        private object _emuRef;
        private object _audioRef;

        // Reflexio cachejada un sol cop
        private bool _bindingChecked;
        private object _readTarget;
        private MethodInfo _readMethod;
        private bool _readTakesUshort;
        private byte[] _directMemory;
        private readonly object[] _argBox = new object[1];

        // Enllac directe a la Wave RAM de 16 bytes dins $script:emu.Audio
        private object _waveTarget;
        private MemberInfo _waveMember;

        private MemberInfo _propNr50;
        private MemberInfo _propNr51;
        private MemberInfo _propNr52;
        private MemberInfo _propVol1;
        private MemberInfo _propVol2;
        private MemberInfo _propVol4;

        // Limitador a ~26 FPS (38 ms) per no frenar l'emulador
        private readonly Stopwatch _throttler = Stopwatch.StartNew();
        private long _lastRenderMs;

        // Estat visual
        private bool _paused;
        private double _timeScale = 1.0;
        private double _phase;
        private double _peakL;
        private double _peakR;
        private readonly bool[] _chEnabled = new bool[] { true, true, true, true };

        // Registres APU i Wave RAM (16 bytes / 32 mostres de 4 bits 0..15)
        private byte _nr11, _nr12, _nr13, _nr14;
        private byte _nr21, _nr22, _nr23, _nr24;
        private byte _nr30, _nr32, _nr33, _nr34;
        private byte _nr42, _nr43;
        private byte _nr50 = 0x77, _nr51 = 0xFF, _nr52 = 0x80;
        private int _dynVol1 = -1, _dynVol2 = -1, _dynVol4 = -1;
        private readonly byte[] _waveBytes = new byte[16];
        private readonly int[] _waveNibbles = new int[32];
        private readonly float[] _waveNorm = new float[32];
        private readonly StringBuilder _hexSb = new StringBuilder(64);

        // Buffers preassignats (zero allocacions a OnPaint)
        private const int MaxSamples = 220;
        private readonly PointF[] _ptsBuf  = new PointF[MaxSamples];
        private readonly PointF[] _lPtsBuf = new PointF[MaxSamples];
        private readonly PointF[] _rPtsBuf = new PointF[MaxSamples];

        // Recursos GDI+ cachejats
        private readonly SolidBrush _bgBrush;
        private readonly SolidBrush _cardBrush;
        private readonly SolidBrush _trackBrush;
        private readonly SolidBrush _leftBrush;
        private readonly SolidBrush _rightBrush;
        private readonly SolidBrush _barActiveBrush;
        private readonly SolidBrush _barIdleBrush;
        private readonly SolidBrush _dimBrush;
        private readonly SolidBrush _lblBrush;
        private readonly SolidBrush _waveHexBrush;
        private readonly SolidBrush _mutedBrush;
        private readonly Pen _gridPen;
        private readonly Pen _byteSepPen;
        private readonly Pen _borderPen;
        private readonly Pen _peakPen;
        private readonly Pen _barCapPen;
        private readonly Pen[] _chPens;
        private readonly Pen _leftWavePen;
        private readonly Pen _rightWavePen;
        private readonly Font _fontTitle;
        private readonly Font _fontSmall;

        public bool Paused
        {
            get { return _paused; }
            set { _paused = value; }
        }

        public double TimeScale
        {
            get { return _timeScale; }
            set { _timeScale = (value > 0.1) ? value : 1.0; }
        }

        public ApuStereoScopeV3Control()
        {
            this.DoubleBuffered = true;
            this.ResizeRedraw = true;
            this.BackColor = Color.FromArgb(10, 13, 20);

            _bgBrush        = new SolidBrush(Color.FromArgb(10, 13, 20));
            _cardBrush      = new SolidBrush(Color.FromArgb(16, 20, 30));
            _trackBrush     = new SolidBrush(Color.FromArgb(26, 32, 46));
            _leftBrush      = new SolidBrush(Color.FromArgb(0, 212, 238));
            _rightBrush     = new SolidBrush(Color.FromArgb(245, 72, 156));
            _barActiveBrush = new SolidBrush(Color.FromArgb(255, 195, 55));
            _barIdleBrush   = new SolidBrush(Color.FromArgb(175, 135, 45));
            _dimBrush       = new SolidBrush(Color.FromArgb(44, 51, 66));
            _lblBrush       = new SolidBrush(Color.FromArgb(220, 230, 246));
            _waveHexBrush   = new SolidBrush(Color.FromArgb(255, 210, 95));
            _mutedBrush     = new SolidBrush(Color.FromArgb(110, 122, 145));

            _gridPen    = new Pen(Color.FromArgb(28, 35, 50), 1.0f);
            _byteSepPen = new Pen(Color.FromArgb(36, 44, 62), 1.0f);
            _borderPen  = new Pen(Color.FromArgb(52, 64, 88), 1.0f);
            _peakPen    = new Pen(Color.White, 2.0f);
            _barCapPen  = new Pen(Color.FromArgb(255, 245, 185), 1.5f);

            _chPens = new Pen[]
            {
                new Pen(Color.FromArgb(0, 215, 245), 1.5f),
                new Pen(Color.FromArgb(70, 235, 135), 1.5f),
                new Pen(Color.FromArgb(255, 195, 55), 1.5f),
                new Pen(Color.FromArgb(255, 95, 110), 1.4f)
            };
            _leftWavePen  = new Pen(Color.FromArgb(225, 0, 212, 238), 1.5f);
            _rightWavePen = new Pen(Color.FromArgb(225, 245, 72, 156), 1.5f);

            _fontTitle = new Font("Consolas", 8.25f, FontStyle.Bold);
            _fontSmall = new Font("Consolas", 7.4f, FontStyle.Regular);
        }

        public void SetCoreReference(object emu)
        {
            if (!object.ReferenceEquals(_emuRef, emu))
            {
                _emuRef = emu;
                _bindingChecked = false;
            }
        }

        public void SetChannelEnabled(int index, bool enabled)
        {
            if (index >= 0 && index < 4)
            {
                _chEnabled[index] = enabled;
                this.Invalidate();
            }
        }

        public void UpdateFromApu(object audio)
        {
            if (_paused || this.IsDisposed || !this.Visible) return;

            if (!object.ReferenceEquals(_audioRef, audio))
            {
                _audioRef = audio;
                _bindingChecked = false;
            }

            long now = _throttler.ElapsedMilliseconds;
            if ((now - _lastRenderMs) < 38) return;
            _lastRenderMs = now;

            _phase = (_phase + 0.14) % 10000.0;
            SampleApuRegisters();
            this.Invalidate();
        }

        private static MemberInfo FindMember(Type t, params string[] names)
        {
            const BindingFlags flags = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic;
            for (int i = 0; i < names.Length; i++)
            {
                PropertyInfo p = t.GetProperty(names[i], flags);
                if (p != null) return p;
                FieldInfo f = t.GetField(names[i], flags);
                if (f != null) return f;
            }
            return null;
        }

        private static object GetMemberValue(object target, MemberInfo m)
        {
            if (target == null || m == null) return null;
            PropertyInfo p = m as PropertyInfo;
            if (p != null) return p.GetValue(target, null);
            FieldInfo f = m as FieldInfo;
            if (f != null) return f.GetValue(target);
            return null;
        }

        private static MethodInfo FindByteReader(object obj, out bool takesUshort)
        {
            takesUshort = false;
            if (obj == null) return null;
            Type t = obj.GetType();
            const BindingFlags flags = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic;
            string[] names = new string[] { "ReadByte", "PeekByte", "Read8", "Peek8", "Read", "Peek" };
            for (int i = 0; i < names.Length; i++)
            {
                MethodInfo mU16 = t.GetMethod(names[i], flags, null, new Type[] { typeof(ushort) }, null);
                if (mU16 != null) { takesUshort = true; return mU16; }

                MethodInfo mI32 = t.GetMethod(names[i], flags, null, new Type[] { typeof(int) }, null);
                if (mI32 != null) { takesUshort = false; return mI32; }
            }
            return null;
        }

        private static MemberInfo FindWaveArrayMember(object obj)
        {
            if (obj == null) return null;
            Type t = obj.GetType();
            const BindingFlags flags = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic;

            FieldInfo[] fields = t.GetFields(flags);
            for (int i = 0; i < fields.Length; i++)
            {
                if (fields[i].FieldType == typeof(byte[]) && fields[i].Name.IndexOf("wave", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    byte[] arr = fields[i].GetValue(obj) as byte[];
                    if (arr != null && (arr.Length == 16 || arr.Length == 32)) return fields[i];
                }
            }
            PropertyInfo[] props = t.GetProperties(flags);
            for (int i = 0; i < props.Length; i++)
            {
                if (props[i].PropertyType == typeof(byte[]) && props[i].Name.IndexOf("wave", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    byte[] arr = props[i].GetValue(obj, null) as byte[];
                    if (arr != null && (arr.Length == 16 || arr.Length == 32)) return props[i];
                }
            }
            for (int i = 0; i < fields.Length; i++)
            {
                if (fields[i].FieldType == typeof(byte[]))
                {
                    byte[] arr = fields[i].GetValue(obj) as byte[];
                    if (arr != null && arr.Length == 16) return fields[i];
                }
            }
            return null;
        }

        private void EnsureBindings()
        {
            if (_bindingChecked) return;
            _bindingChecked = true;

            _readTarget = null;
            _readMethod = null;
            _directMemory = null;
            _waveTarget = null;
            _waveMember = null;

            object[] candidates = new object[] { _audioRef, _emuRef };
            for (int i = 0; i < candidates.Length; i++)
            {
                object c = candidates[i];
                if (c == null) continue;

                MemberInfo wm = FindWaveArrayMember(c);
                if (wm != null)
                {
                    _waveTarget = c;
                    _waveMember = wm;
                    break;
                }
            }

            object[] memCandidates = new object[] { _emuRef, _audioRef };
            for (int i = 0; i < memCandidates.Length; i++)
            {
                object c = memCandidates[i];
                if (c == null) continue;

                bool u16;
                MethodInfo m = FindByteReader(c, out u16);
                if (m != null)
                {
                    _readTarget = c;
                    _readMethod = m;
                    _readTakesUshort = u16;
                    break;
                }

                MemberInfo mmuMem = FindMember(c.GetType(), "Mmu", "MMU", "Bus", "MemoryController");
                object mmuObj = GetMemberValue(c, mmuMem);
                if (mmuObj != null)
                {
                    m = FindByteReader(mmuObj, out u16);
                    if (m != null)
                    {
                        _readTarget = mmuObj;
                        _readMethod = m;
                        _readTakesUshort = u16;
                        break;
                    }
                }

                MemberInfo rawMem = FindMember(c.GetType(), "Memory", "Mem", "Io", "IO");
                byte[] arr = GetMemberValue(c, rawMem) as byte[];
                if (arr != null && arr.Length > 0xFF40)
                {
                    _directMemory = arr;
                    break;
                }
            }

            if (_audioRef != null)
            {
                Type at = _audioRef.GetType();
                _propNr50 = FindMember(at, "NR50", "Nr50");
                _propNr51 = FindMember(at, "NR51", "Nr51");
                _propNr52 = FindMember(at, "NR52", "Nr52");
                _propVol1 = FindMember(at, "Ch1Volume", "Channel1Volume", "Vol1");
                _propVol2 = FindMember(at, "Ch2Volume", "Channel2Volume", "Vol2");
                _propVol4 = FindMember(at, "Ch4Volume", "Channel4Volume", "Vol4");
            }
        }

        private byte ReadReg(int addr)
        {
            if (_directMemory != null)
            {
                return (addr < _directMemory.Length) ? _directMemory[addr] : (byte)0;
            }
            if (_readMethod != null && _readTarget != null)
            {
                _argBox[0] = _readTakesUshort ? (object)(ushort)addr : (object)addr;
                object res = _readMethod.Invoke(_readTarget, _argBox);
                return Convert.ToByte(res);
            }
            return 0;
        }

        private void SampleApuRegisters()
        {
            EnsureBindings();
            try
            {
                _nr11 = ReadReg(0xFF11); _nr12 = ReadReg(0xFF12); _nr13 = ReadReg(0xFF13); _nr14 = ReadReg(0xFF14);
                _nr21 = ReadReg(0xFF16); _nr22 = ReadReg(0xFF17); _nr23 = ReadReg(0xFF18); _nr24 = ReadReg(0xFF19);
                _nr30 = ReadReg(0xFF1A); _nr32 = ReadReg(0xFF1C); _nr33 = ReadReg(0xFF1D); _nr34 = ReadReg(0xFF1E);
                _nr42 = ReadReg(0xFF21); _nr43 = ReadReg(0xFF22);
                _nr50 = ReadReg(0xFF24); _nr51 = ReadReg(0xFF25); _nr52 = ReadReg(0xFF26);

                if (_audioRef != null)
                {
                    object v50 = GetMemberValue(_audioRef, _propNr50);
                    if (v50 != null) _nr50 = Convert.ToByte(v50);
                    object v51 = GetMemberValue(_audioRef, _propNr51);
                    if (v51 != null) _nr51 = Convert.ToByte(v51);
                    object v52 = GetMemberValue(_audioRef, _propNr52);
                    if (v52 != null) _nr52 = Convert.ToByte(v52);

                    object dv1 = GetMemberValue(_audioRef, _propVol1);
                    _dynVol1 = (dv1 != null) ? Convert.ToInt32(dv1) : -1;
                    object dv2 = GetMemberValue(_audioRef, _propVol2);
                    _dynVol2 = (dv2 != null) ? Convert.ToInt32(dv2) : -1;
                    object dv4 = GetMemberValue(_audioRef, _propVol4);
                    _dynVol4 = (dv4 != null) ? Convert.ToInt32(dv4) : -1;
                }

                bool gotDirectWave = false;
                if (_waveTarget != null && _waveMember != null)
                {
                    byte[] rawWave = GetMemberValue(_waveTarget, _waveMember) as byte[];
                    if (rawWave != null)
                    {
                        if (rawWave.Length == 16)
                        {
                            Buffer.BlockCopy(rawWave, 0, _waveBytes, 0, 16);
                            gotDirectWave = true;
                        }
                        else if (rawWave.Length == 32)
                        {
                            for (int i = 0; i < 16; i++)
                            {
                                _waveBytes[i] = (byte)(((rawWave[i * 2] & 0x0F) << 4) | (rawWave[i * 2 + 1] & 0x0F));
                            }
                            gotDirectWave = true;
                        }
                    }
                }

                if (!gotDirectWave)
                {
                    for (int i = 0; i < 16; i++)
                    {
                        _waveBytes[i] = ReadReg(0xFF30 + i);
                    }
                }

                for (int i = 0; i < 16; i++)
                {
                    byte wb = _waveBytes[i];
                    int hi = (wb >> 4) & 0x0F;
                    int lo = wb & 0x0F;
                    _waveNibbles[i * 2]     = hi;
                    _waveNibbles[i * 2 + 1] = lo;
                    _waveNorm[i * 2]        = (hi - 7.5f) / 7.5f;
                    _waveNorm[i * 2 + 1]    = (lo - 7.5f) / 7.5f;
                }
            }
            catch
            {
            }
        }

        private static double DutyThreshold(int duty)
        {
            if (duty == 0) return 0.125;
            if (duty == 1) return 0.25;
            if (duty == 2) return 0.50;
            return 0.75;
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            int w = this.ClientSize.Width;
            int h = this.ClientSize.Height;
            if (w < 140 || h < 260) return;

            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.Clear(Color.FromArgb(10, 13, 20));

            bool apuOn = (_nr52 & 0x80) != 0;

            int p1 = ((_nr14 & 0x07) << 8) | _nr13;
            double f1 = (p1 < 2048) ? (131072.0 / Math.Max(1, 2048 - p1)) : 0.0;
            int d1 = (_nr11 >> 6) & 0x03;
            bool act1 = apuOn && ((_nr12 & 0xF8) != 0) && ((_nr52 & 0x01) != 0);
            int vol1 = (_dynVol1 >= 0) ? _dynVol1 : ((_nr12 >> 4) & 0x0F);
            double amp1 = act1 ? Math.Max(0.0, Math.Min(1.0, vol1 / 15.0)) : 0.0;

            int p2 = ((_nr24 & 0x07) << 8) | _nr23;
            double f2 = (p2 < 2048) ? (131072.0 / Math.Max(1, 2048 - p2)) : 0.0;
            int d2 = (_nr21 >> 6) & 0x03;
            bool act2 = apuOn && ((_nr22 & 0xF8) != 0) && ((_nr52 & 0x02) != 0);
            int vol2 = (_dynVol2 >= 0) ? _dynVol2 : ((_nr22 >> 4) & 0x0F);
            double amp2 = act2 ? Math.Max(0.0, Math.Min(1.0, vol2 / 15.0)) : 0.0;

            int p3 = ((_nr34 & 0x07) << 8) | _nr33;
            double f3 = (p3 < 2048) ? (65536.0 / Math.Max(1, 2048 - p3)) : 0.0;
            int lvl3 = (_nr32 >> 5) & 0x03;
            bool act3 = apuOn && ((_nr30 & 0x80) != 0) && ((_nr52 & 0x04) != 0);
            double amp3 = 0.0;
            if (act3)
            {
                if (lvl3 == 1) amp3 = 1.0;
                else if (lvl3 == 2) amp3 = 0.5;
                else if (lvl3 == 3) amp3 = 0.25;
            }

            int s4 = (_nr43 >> 4) & 0x0F;
            int r4Code = _nr43 & 0x07;
            double r4 = (r4Code == 0) ? 0.5 : (double)r4Code;
            double f4 = 524288.0 / (r4 * Math.Pow(2.0, s4 + 1));
            bool narrow4 = (_nr43 & 0x08) != 0;
            bool act4 = apuOn && ((_nr42 & 0xF8) != 0) && ((_nr52 & 0x08) != 0);
            int vol4 = (_dynVol4 >= 0) ? _dynVol4 : ((_nr42 >> 4) & 0x0F);
            double amp4 = act4 ? Math.Max(0.0, Math.Min(1.0, vol4 / 15.0)) : 0.0;

            int volL = (_nr50 >> 4) & 0x07;
            int volR = _nr50 & 0x07;
            double gainL = apuOn ? ((volL + 1) / 8.0) : 0.0;
            double gainR = apuOn ? ((volR + 1) / 8.0) : 0.0;

            double[] amps = new double[] { amp1, amp2, amp3, amp4 };
            bool[] acts   = new bool[] { act1, act2, act3, act4 };
            bool[] toL    = new bool[4];
            bool[] toR    = new bool[4];
            double sumL = 0.0, sumR = 0.0;

            for (int c = 0; c < 4; c++)
            {
                toL[c] = (_nr51 & (0x10 << c)) != 0;
                toR[c] = (_nr51 & (0x01 << c)) != 0;
                if (_chEnabled[c])
                {
                    if (toL[c]) sumL += amps[c] * gainL;
                    if (toR[c]) sumR += amps[c] * gainR;
                }
            }

            double normL = Math.Min(1.0, sumL / 2.4);
            double normR = Math.Min(1.0, sumR / 2.4);
            double denom = normL + normR;
            double balance = (denom > 0.001) ? ((normR - normL) / denom) : 0.0;

            // Distribucio vertical:
            // - 5 pistes d'oscil-loscopi a dalt (CH1, CH2, CH3, CH4, Stereo L/R)
            // - Bloc separat 1: Histograma de 32 columnes de Wave RAM (76 px)
            // - Bloc separat 2: Panell de balanc estereo L/R i NR50/NR51 (58 px)
            int waveHistH   = 76;
            int stereoPanH  = 58;
            int bottomTotal = waveHistH + stereoPanH + 18;
            int lanesAreaH  = h - bottomTotal - 8;
            int laneH       = Math.Max(28, (lanesAreaH - 20) / 5);

            int waveX   = 16;
            int waveW   = Math.Max(80, w - 32);
            int samples = Math.Min(MaxSamples, Math.Max(64, waveW / 2));

            string[] dutyNames = new string[] { "12.5%", "25%", "50%", "75%" };
            string[] lvl3Names = new string[] { "Mut", "100%", "50%", "25%" };

            string[] titles = new string[]
            {
                string.Format("CH1 POLS+SWEEP | {0:N1} Hz | Duty {1} | Vol {2}/15", f1, dutyNames[d1], vol1),
                string.Format("CH2 POLS       | {0:N1} Hz | Duty {1} | Vol {2}/15", f2, dutyNames[d2], vol2),
                string.Format("CH3 ONA (WAVE) | {0:N1} Hz | Nivell {1}", f3, lvl3Names[lvl3]),
                string.Format("CH4 SOROLL     | {0:N0} Hz | LFSR {1} | Vol {2}/15", f4, narrow4 ? "7-bit" : "15-bit", vol4),
                "MESCLA ESTEREO | L (SO2 Cian) vs R (SO1 Magenta)"
            };

            double cyc1 = Math.Max(1.0, Math.Min(24.0, f1 / 90.0));
            double cyc2 = Math.Max(1.0, Math.Min(24.0, f2 / 90.0));
            double cyc3 = Math.Max(1.0, Math.Min(16.0, f3 / 110.0));
            double thr1 = DutyThreshold(d1);
            double thr2 = DutyThreshold(d2);
            uint phaseSeed = (uint)(_phase * 12345.0);

            int yStereo = 8 + 4 * (laneH + 5);
            float midStereo = yStereo + laneH * 0.58f;
            float ampStereo = laneH * 0.34f;
            float ampScale  = laneH * 0.30f;

            // 1. Dibuixa les 4 pistes d'oscil-loscopi dels canals
            for (int ch = 0; ch < 4; ch++)
            {
                int ly = 8 + ch * (laneH + 5);
                g.FillRectangle(_cardBrush, 8, ly, w - 16, laneH);
                g.DrawRectangle(_borderPen, 8, ly, w - 16, laneH);

                float midY = ly + laneH * 0.62f;
                g.DrawLine(_gridPen, waveX, midY, waveX + waveW, midY);
                g.DrawString(titles[ch], _fontTitle, (acts[ch] && _chEnabled[ch]) ? _lblBrush : _mutedBrush, 14, ly + 3);

                for (int s = 0; s < samples; s++)
                {
                    double u = ((double)s / samples) * _timeScale;
                    double val = 0.0;

                    if (acts[ch] && _chEnabled[ch])
                    {
                        if (ch == 0)
                        {
                            double ph = (u * cyc1 + _phase * 0.35) % 1.0;
                            val = ((ph < thr1) ? 1.0 : -1.0) * amp1;
                        }
                        else if (ch == 1)
                        {
                            double ph = (u * cyc2 + _phase * 0.28) % 1.0;
                            val = ((ph < thr2) ? 1.0 : -1.0) * amp2;
                        }
                        else if (ch == 2)
                        {
                            int wIdx = ((int)((u * cyc3 + _phase * 0.22) * 32.0)) & 31;
                            val = _waveNorm[wIdx] * amp3;
                        }
                        else
                        {
                            uint hVal = unchecked((uint)s * 1103515245u + phaseSeed);
                            val = (((hVal >> 16) & 1u) == 1u ? 0.85 : -0.85) * amp4;
                        }
                    }

                    float px = waveX + ((float)s / (samples - 1)) * waveW;
                    _ptsBuf[s] = new PointF(px, midY - (float)(val * ampScale));

                    if (ch == 0)
                    {
                        _lPtsBuf[s] = new PointF(px, (float)(toL[0] ? val * gainL : 0.0));
                        _rPtsBuf[s] = new PointF(px, (float)(toR[0] ? val * gainR : 0.0));
                    }
                    else
                    {
                        if (toL[ch]) _lPtsBuf[s].Y += (float)(val * gainL);
                        if (toR[ch]) _rPtsBuf[s].Y += (float)(val * gainR);
                    }
                }

                DrawPolyline(g, _chPens[ch], _ptsBuf, samples);
            }

            // 2. Dibuixa la 5a pista: Mescla Estereo L vs R
            for (int s = 0; s < samples; s++)
            {
                float ml = Math.Max(-1.0f, Math.Min(1.0f, _lPtsBuf[s].Y * 0.45f));
                float mr = Math.Max(-1.0f, Math.Min(1.0f, _rPtsBuf[s].Y * 0.45f));
                _lPtsBuf[s].Y = midStereo - ml * ampStereo;
                _rPtsBuf[s].Y = midStereo - mr * ampStereo;
            }

            g.FillRectangle(_cardBrush, 8, yStereo, w - 16, laneH);
            g.DrawRectangle(_borderPen, 8, yStereo, w - 16, laneH);
            g.DrawLine(_gridPen, waveX, midStereo, waveX + waveW, midStereo);
            g.DrawString(titles[4], _fontTitle, _lblBrush, 14, yStereo + 3);
            DrawPolyline(g, _leftWavePen, _lPtsBuf, samples);
            DrawPolyline(g, _rightWavePen, _rPtsBuf, samples);

            // 3. Bloc separat: Histograma de 32 columnes de Wave RAM ($FF30-$FF3F)
            int yWaveHist = h - stereoPanH - waveHistH - 12;
            DrawWaveRamHistogram(g, w, yWaveHist, waveHistH, act3 && _chEnabled[2]);

            // 4. Bloc separat: Panell inferior de balanc estereo L/R i NR50/NR51/NR52
            int yStereoPan = h - stereoPanH - 6;
            DrawStereoPanel(g, w, yStereoPan, stereoPanH, volL, volR, normL, normR, balance, acts, toL, toR);
        }

        private void DrawWaveRamHistogram(Graphics g, int w, int y, int panelH, bool ch3Active)
        {
            g.FillRectangle(_cardBrush, 8, y, w - 16, panelH);
            g.DrawRectangle(_borderPen, 8, y, w - 16, panelH);

            g.DrawString("WAVE RAM ($FF30-$FF3F) | 32 Mostres (0..15)", _fontTitle, ch3Active ? _lblBrush : _waveHexBrush, 14, y + 4);

            // Bolcat hexadecimal dels 16 bytes a la dreta de la capcalera
            if (w >= 540)
            {
                _hexSb.Length = 0;
                for (int b = 0; b < 16; b++)
                {
                    if (b > 0) _hexSb.Append(' ');
                    _hexSb.Append(_waveBytes[b].ToString("X2"));
                }
                g.DrawString(_hexSb.ToString(), _fontSmall, _waveHexBrush, w - 342, y + 5);
            }

            // Area de dibuix de les 32 columnes
            int chartX = 34;
            int chartY = y + 21;
            int chartW = Math.Max(96, w - 48);
            int chartH = panelH - 27;

            // Etiquetes d'escala vertical (15, 8, 0) i linies horitzontals de graella
            g.DrawString("15", _fontSmall, _mutedBrush, 13, chartY - 3);
            g.DrawString("0",  _fontSmall, _mutedBrush, 18, chartY + chartH - 9);
            g.DrawLine(_gridPen, chartX, chartY, chartX + chartW, chartY);
            g.DrawLine(_gridPen, chartX, chartY + (chartH / 2), chartX + chartW, chartY + (chartH / 2));
            g.DrawLine(_gridPen, chartX, chartY + chartH, chartX + chartW, chartY + chartH);

            float slotW = (float)chartW / 32.0f;
            float gap   = Math.Max(1.0f, Math.Min(3.0f, slotW * 0.22f));
            float barW  = Math.Max(2.0f, slotW - gap);
            SolidBrush fillBrush = ch3Active ? _barActiveBrush : _barIdleBrush;

            // Dibuix sense suavitzat per a columnes rectangulars nitides
            SmoothingMode prevMode = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.None;

            for (int i = 0; i < 32; i++)
            {
                float bx = chartX + i * slotW + (gap * 0.5f);

                // Separador subtil cada 2 columnes (1 byte = 2 nibbles)
                if (i > 0 && (i % 2) == 0)
                {
                    float sepX = chartX + i * slotW;
                    g.DrawLine(_byteSepPen, sepX, chartY, sepX, chartY + chartH);
                }

                // Fons de la columna (capacitat maxima 15)
                g.FillRectangle(_trackBrush, bx, chartY, barW, chartH);

                // Altura proporcional al valor de 4 bits (0..15)
                int val = _waveNibbles[i];
                if (val > 0)
                {
                    float barH = (val / 15.0f) * chartH;
                    float by   = chartY + chartH - barH;
                    g.FillRectangle(fillBrush, bx, by, barW, barH);
                    g.DrawLine(_barCapPen, bx, by, bx + barW - 1.0f, by);
                }
            }

            g.SmoothingMode = prevMode;
        }

        private static void DrawPolyline(Graphics g, Pen pen, PointF[] pts, int count)
        {
            for (int i = 1; i < count; i++)
            {
                g.DrawLine(pen, pts[i - 1], pts[i]);
            }
        }

        private void DrawStereoPanel(
            Graphics g, int w, int y, int panelH,
            int volL, int volR, double normL, double normR, double balance,
            bool[] acts, bool[] toL, bool[] toR)
        {
            if (w < 260) return;

            if (normL >= _peakL) _peakL = normL;
            else _peakL = Math.Max(0.0, _peakL - 0.018);

            if (normR >= _peakR) _peakR = normR;
            else _peakR = Math.Max(0.0, _peakR - 0.018);

            g.FillRectangle(_cardBrush, 8, y, w - 16, panelH);
            g.DrawRectangle(_borderPen, 8, y, w - 16, panelH);

            int vuX  = 16;
            int vuW  = Math.Max(110, (int)((w - 40) * 0.45));
            int barX = vuX + 64;
            int barW = Math.Max(36, vuW - 68);

            g.DrawString(string.Format("L [SO2:{0}/7]", volL), _fontSmall, _lblBrush, vuX, y + 6);
            g.FillRectangle(_trackBrush, barX, y + 8, barW, 8);
            int fillL = (int)(barW * normL);
            if (fillL > 0) g.FillRectangle(_leftBrush, barX, y + 8, fillL, 8);
            int pkLX = barX + (int)(barW * _peakL);
            g.DrawLine(_peakPen, pkLX, y + 7, pkLX, y + 17);

            g.DrawString(string.Format("R [SO1:{0}/7]", volR), _fontSmall, _lblBrush, vuX, y + 22);
            g.FillRectangle(_trackBrush, barX, y + 24, barW, 8);
            int fillR = (int)(barW * normR);
            if (fillR > 0) g.FillRectangle(_rightBrush, barX, y + 24, fillR, 8);
            int pkRX = barX + (int)(barW * _peakR);
            g.DrawLine(_peakPen, pkRX, y + 23, pkRX, y + 33);

            int balY = y + 40;
            g.DrawString("BAL L/R", _fontSmall, _mutedBrush, vuX, balY - 2);
            g.FillRectangle(_trackBrush, barX, balY, barW, 7);
            int midX = barX + (barW / 2);
            g.DrawLine(_borderPen, midX, balY - 2, midX, balY + 9);
            int needleX = midX + (int)((barW / 2 - 3) * balance);
            SolidBrush nBrush = (balance < -0.08) ? _leftBrush : ((balance > 0.08) ? _rightBrush : _lblBrush);
            g.FillRectangle(nBrush, needleX - 3, balY - 1, 6, 9);

            int matX = vuX + vuW + 16;
            string hexHeader = string.Format("NR50: ${0:X2}   NR51: ${1:X2}   NR52: ${2:X2}", _nr50, _nr51, _nr52);
            g.DrawString(hexHeader, _fontTitle, _lblBrush, matX, y + 6);

            int cellW = Math.Max(46, (w - matX - 20) / 4);
            for (int i = 0; i < 4; i++)
            {
                int cx = matX + (i * cellW);
                int cy = y + 24;
                g.DrawString("CH" + (i + 1), _fontSmall, acts[i] ? _lblBrush : _mutedBrush, cx, cy);

                int boxY = cy + 14;
                g.FillRectangle(toL[i] ? _leftBrush : _dimBrush, cx, boxY, 16, 11);
                g.FillRectangle(toR[i] ? _rightBrush : _dimBrush, cx + 19, boxY, 16, 11);
                g.DrawString("L", _fontSmall, _bgBrush, cx + 3, boxY - 1);
                g.DrawString("R", _fontSmall, _bgBrush, cx + 22, boxY - 1);
            }
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                _bgBrush.Dispose(); _cardBrush.Dispose(); _trackBrush.Dispose();
                _leftBrush.Dispose(); _rightBrush.Dispose();
                _barActiveBrush.Dispose(); _barIdleBrush.Dispose();
                _dimBrush.Dispose(); _lblBrush.Dispose(); _waveHexBrush.Dispose(); _mutedBrush.Dispose();
                _gridPen.Dispose(); _byteSepPen.Dispose(); _borderPen.Dispose();
                _peakPen.Dispose(); _barCapPen.Dispose();
                for (int i = 0; i < _chPens.Length; i++) _chPens[i].Dispose();
                _leftWavePen.Dispose(); _rightWavePen.Dispose();
                _fontTitle.Dispose(); _fontSmall.Dispose();
            }
            base.Dispose(disposing);
        }
    }
}
"@

if (-not ([System.Management.Automation.PSTypeName]'GbDevScope.ApuStereoScopeV3Control').Type) {
    Add-Type -TypeDefinition $csharpScopeControlV3 -Language CSharp -ReferencedAssemblies @("System.Windows.Forms", "System.Drawing")
}

function Show-DevScope {
    if ($null -ne $script:scopeForm -and -not $script:scopeForm.IsDisposed) {
        $script:scopeForm.Activate()
        return
    }

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "GbCgbV9Dev - Oscil-loscopi APU (Histograma Wave RAM + Estereo)"
    $form.ClientSize = New-Object System.Drawing.Size(680, 580)
    $form.MinimumSize = New-Object System.Drawing.Size(480, 460)
    $form.StartPosition = "Manual"
    $form.BackColor = [System.Drawing.Color]::FromArgb(255, 10, 13, 20)
    $form.ForeColor = [System.Drawing.Color]::White

    if ($null -ne $script:form -and -not $script:form.IsDisposed) {
        $form.Location = New-Object System.Drawing.Point(($script:form.Right + 8), $script:form.Top)
    }

    $canvas = New-Object GbDevScope.ApuStereoScopeV3Control
    $canvas.Dock = [System.Windows.Forms.DockStyle]::Fill
    if ($null -ne $script:emu) {
        $canvas.SetCoreReference($script:emu)
    }

    $topBar = New-Object System.Windows.Forms.Panel
    $topBar.Dock = [System.Windows.Forms.DockStyle]::Top
    $topBar.Height = 32
    $topBar.BackColor = [System.Drawing.Color]::FromArgb(255, 20, 25, 38)
    $form.Controls.Add($topBar)

    $btnPause = New-Object System.Windows.Forms.Button
    $btnPause.Text = "Pausa"
    $btnPause.Size = New-Object System.Drawing.Size(68, 22)
    $btnPause.Location = New-Object System.Drawing.Point(8, 5)
    $btnPause.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $btnPause.ForeColor = [System.Drawing.Color]::Cyan
    $btnPause.Add_Click({
        $canvas.Paused = -not $canvas.Paused
        $btnPause.Text = if ($canvas.Paused) { "Reprendre" } else { "Pausa" }
    })
    $topBar.Controls.Add($btnPause)

    $cmbZoom = New-Object System.Windows.Forms.ComboBox
    $cmbZoom.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    [void]$cmbZoom.Items.AddRange(@("Zoom 1x", "Zoom 2x", "Zoom 4x"))
    $cmbZoom.SelectedIndex = 0
    $cmbZoom.Size = New-Object System.Drawing.Size(78, 22)
    $cmbZoom.Location = New-Object System.Drawing.Point(82, 5)
    $cmbZoom.Add_SelectedIndexChanged({
        $canvas.TimeScale = switch ($cmbZoom.SelectedIndex) { 1 { 2.0 } 2 { 4.0 } default { 1.0 } }
        $canvas.Invalidate()
    })
    $topBar.Controls.Add($cmbZoom)

    for ($i = 0; $i -lt 4; $i++) {
        $chk = New-Object System.Windows.Forms.CheckBox
        $chk.Text = "CH$($i + 1)"
        $chk.Checked = $true
        $chk.AutoSize = $true
        $chk.Location = New-Object System.Drawing.Point((176 + $i * 54), 7)
        $chk.Tag = $i
        $chk.Add_CheckedChanged({
            param($s, $e)
            $canvas.SetChannelEnabled([int]$s.Tag, $s.Checked)
        })
        $topBar.Controls.Add($chk)
    }

    $form.Controls.Add($canvas)
    $canvas.BringToFront()

    $form.Add_FormClosed({
        $script:scopeCanvas = $null
        $script:scopeForm   = $null
    })

    $script:scopeForm   = $form
    $script:scopeCanvas = $canvas
    $form.Show()
}

Set-Alias -Name Show-ApuScope    -Value Show-DevScope -Scope Script -Force
Set-Alias -Name Show-ScopeWindow -Value Show-DevScope -Scope Script -Force
Set-Alias -Name Open-DevScope    -Value Show-DevScope -Scope Script -Force
Set-Alias -Name Show-ApuScope -Value Show-DevScope -Scope Script -Force
