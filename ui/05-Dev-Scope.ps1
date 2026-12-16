# ==============================================================================
# ui\05-Dev-Scope.ps1
# Oscil-loscopi APU en C# (2x2) + Histograma Wave RAM + Estereo + Mute Real
# ==============================================================================

$script:scopeForm   = $null
$script:scopeCanvas = $null

$csharpScopeControlV6 = @"
using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Reflection;
using System.Text;
using System.Windows.Forms;

namespace GbDevScope
{
    public sealed class ApuStereoScopeV6Control : PictureBox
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

        // Control de Mute real sobre $script:emu.Audio
        private MethodInfo _audioMuteMethod;
        private bool _audioMuteMethodInverted; // true = SetChannelMute(ch, muted), false = SetChannelEnabled(ch, enabled)
        private readonly MemberInfo[] _audioChMember = new MemberInfo[4];
        private bool _audioChMemberInverted;
        private bool[] _audioChBoolArray;
        private bool _audioChArrayInverted;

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

        // Estat visual i d'estat de canals (true = actiu/audible, false = aturat i mutejat)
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

        // Buffers preassignats
        private const int MaxSamples = 240;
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
        private readonly SolidBrush _dimBrush;
        private readonly SolidBrush _lblBrush;
        private readonly SolidBrush _waveHexBrush;
        private readonly SolidBrush _mutedBrush;
        private readonly Pen _gridPen;
        private readonly Pen _byteSepPen;
        private readonly Pen _borderPen;
        private readonly Pen _peakPen;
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

        public ApuStereoScopeV6Control()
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
            _dimBrush       = new SolidBrush(Color.FromArgb(44, 51, 66));
            _lblBrush       = new SolidBrush(Color.FromArgb(220, 230, 246));
            _waveHexBrush   = new SolidBrush(Color.FromArgb(255, 210, 95));
            _mutedBrush     = new SolidBrush(Color.FromArgb(110, 122, 145));

            _gridPen    = new Pen(Color.FromArgb(28, 35, 50), 1.0f);
            _byteSepPen = new Pen(Color.FromArgb(36, 44, 62), 1.0f);
            _borderPen  = new Pen(Color.FromArgb(52, 64, 88), 1.0f);
            _peakPen    = new Pen(Color.White, 2.0f);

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
                if (emu != null && _audioRef == null)
                {
                    MemberInfo am = FindMember(emu.GetType(), "Audio", "Apu", "APU");
                    object aObj = GetMemberValue(emu, am);
                    if (aObj != null) _audioRef = aObj;
                }
                EnsureBindings();
                ApplyAllChannelMutes();
            }
        }

        public void SetChannelEnabled(int index, bool enabled)
        {
            if (index >= 0 && index < 4)
            {
                _chEnabled[index] = enabled;
                EnsureBindings();
                ApplyChannelMuteToAudio(index, enabled);
                this.Invalidate();
            }
        }

        public void RestoreAllChannels()
        {
            for (int i = 0; i < 4; i++)
            {
                _chEnabled[i] = true;
                ApplyChannelMuteToAudio(i, true);
            }
        }

        public void UpdateFromApu(object audio)
        {
            if (this.IsDisposed || !this.Visible) return;

            if (!object.ReferenceEquals(_audioRef, audio))
            {
                _audioRef = audio;
                _bindingChecked = false;
                EnsureBindings();
                ApplyAllChannelMutes();
            }

            if (_paused) return;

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

        private static void SetMemberBool(object target, MemberInfo m, bool val)
        {
            if (target == null || m == null) return;
            PropertyInfo p = m as PropertyInfo;
            if (p != null && p.CanWrite)
            {
                p.SetValue(target, val, null);
                return;
            }
            FieldInfo f = m as FieldInfo;
            if (f != null)
            {
                f.SetValue(target, val);
            }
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

        private void BindAudioMuteControls()
        {
            _audioMuteMethod = null;
            _audioChBoolArray = null;
            for (int i = 0; i < 4; i++) _audioChMember[i] = null;

            if (_audioRef == null) return;
            Type at = _audioRef.GetType();
            const BindingFlags flags = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic;

            // 1. Cerca metodes (int ch, bool state)
            string[] enableMethods = new string[] { "SetChannelEnabled", "EnableChannel", "SetChEnabled" };
            for (int i = 0; i < enableMethods.Length; i++)
            {
                MethodInfo m = at.GetMethod(enableMethods[i], flags, null, new Type[] { typeof(int), typeof(bool) }, null);
                if (m != null) { _audioMuteMethod = m; _audioMuteMethodInverted = false; return; }
            }
            string[] muteMethods = new string[] { "SetChannelMute", "SetChannelMuted", "MuteChannel", "SetMute" };
            for (int i = 0; i < muteMethods.Length; i++)
            {
                MethodInfo m = at.GetMethod(muteMethods[i], flags, null, new Type[] { typeof(int), typeof(bool) }, null);
                if (m != null) { _audioMuteMethod = m; _audioMuteMethodInverted = true; return; }
            }

            // 2. Cerca propietats o camps individuals per canal (ex: Ch1Enabled, Channel1Enabled, Ch1Muted, etc.)
            string[] enableTemplates = new string[] { "Ch{0}Enabled", "Channel{0}Enabled", "EnableCh{0}", "EnableChannel{0}", "Ch{0}On", "Channel{0}On", "Ch{0}Unmuted" __EXTRA_ENABLE__ };
            for (int t = 0; t < enableTemplates.Length; t++)
            {
                string name1 = enableTemplates[t].Contains("{0}") ? string.Format(enableTemplates[t], 1) : enableTemplates[t];
                MemberInfo m1 = FindMember(at, name1);
                if (m1 != null)
                {
                    _audioChMember[0] = m1;
                    _audioChMember[1] = FindMember(at, enableTemplates[t].Contains("{0}") ? string.Format(enableTemplates[t], 2) : name1.Replace("1", "2"));
                    _audioChMember[2] = FindMember(at, enableTemplates[t].Contains("{0}") ? string.Format(enableTemplates[t], 3) : name1.Replace("1", "3"));
                    _audioChMember[3] = FindMember(at, enableTemplates[t].Contains("{0}") ? string.Format(enableTemplates[t], 4) : name1.Replace("1", "4"));
                    _audioChMemberInverted = false;
                    return;
                }
            }

            string[] muteTemplates = new string[] { "Ch{0}Muted", "Channel{0}Muted", "Ch{0}Mute", "Channel{0}Mute", "MuteCh{0}", "MuteChannel{0}", "UserMute{0}", "DebugMute{0}" __EXTRA_MUTE__ };
            for (int t = 0; t < muteTemplates.Length; t++)
            {
                string name1 = muteTemplates[t].Contains("{0}") ? string.Format(muteTemplates[t], 1) : muteTemplates[t];
                MemberInfo m1 = FindMember(at, name1);
                if (m1 != null)
                {
                    _audioChMember[0] = m1;
                    _audioChMember[1] = FindMember(at, muteTemplates[t].Contains("{0}") ? string.Format(muteTemplates[t], 2) : name1.Replace("1", "2"));
                    _audioChMember[2] = FindMember(at, muteTemplates[t].Contains("{0}") ? string.Format(muteTemplates[t], 3) : name1.Replace("1", "3"));
                    _audioChMember[3] = FindMember(at, muteTemplates[t].Contains("{0}") ? string.Format(muteTemplates[t], 4) : name1.Replace("1", "4"));
                    _audioChMemberInverted = true;
                    return;
                }
            }

            // 3. Cerca arrays bool[4] (ex: ChannelEnabled, ChMuted, Muted)
            string[] enableArrays = new string[] { "ChannelEnabled", "ChEnabled", "EnabledChannels" };
            for (int i = 0; i < enableArrays.Length; i++)
            {
                bool[] arr = GetMemberValue(_audioRef, FindMember(at, enableArrays[i])) as bool[];
                if (arr != null && arr.Length >= 4) { _audioChBoolArray = arr; _audioChArrayInverted = false; return; }
            }
            string[] muteArrays = new string[] { "ChannelMuted", "ChMuted", "ChannelMute", "MutedChannels", "Muted" };
            for (int i = 0; i < muteArrays.Length; i++)
            {
                bool[] arr = GetMemberValue(_audioRef, FindMember(at, muteArrays[i])) as bool[];
                if (arr != null && arr.Length >= 4) { _audioChBoolArray = arr; _audioChArrayInverted = true; return; }
            }
        }

        private void ApplyChannelMuteToAudio(int ch, bool enabled)
        {
            if (_audioRef == null || ch < 0 || ch >= 4) return;
            try
            {
                if (_audioMuteMethod != null)
                {
                    bool argVal = _audioMuteMethodInverted ? !enabled : enabled;
                    _audioMuteMethod.Invoke(_audioRef, new object[] { ch, argVal });
                    return;
                }
                if (_audioChMember[ch] != null)
                {
                    bool propVal = _audioChMemberInverted ? !enabled : enabled;
                    SetMemberBool(_audioRef, _audioChMember[ch], propVal);
                    return;
                }
                if (_audioChBoolArray != null && _audioChBoolArray.Length > ch)
                {
                    _audioChBoolArray[ch] = _audioChArrayInverted ? !enabled : enabled;
                }
            }
            catch
            {
            }
        }

        private void ApplyAllChannelMutes()
        {
            for (int i = 0; i < 4; i++)
            {
                ApplyChannelMuteToAudio(i, _chEnabled[i]);
            }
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

            BindAudioMuteControls();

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
            if (w < 240 || h < 240) return;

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

            int stereoPanH = 58;
            int waveHistH  = 74;
            int yStereoPan = h - stereoPanH - 6;
            int yWaveHist  = yStereoPan - waveHistH - 5;
            int lanesAreaH = yWaveHist - 8 - 5;
            int rowH       = Math.Max(36, (lanesAreaH - 10) / 3);

            int colW  = (w - 22) / 2;
            int col0X = 8;
            int col1X = 8 + colW + 6;

            string[] dutyNames = new string[] { "12.5%", "25%", "50%", "75%" };
            string[] lvl3Names = new string[] { "Mut", "100%", "50%", "25%" };

            string[] titles = new string[]
            {
                _chEnabled[0] ? string.Format("CH1 POLS+SWP | {0:N1}Hz | D:{1} | V:{2}", f1, dutyNames[d1], vol1) : "CH1 POLS+SWP | [MUTE]",
                _chEnabled[1] ? string.Format("CH2 POLS     | {0:N1}Hz | D:{1} | V:{2}", f2, dutyNames[d2], vol2) : "CH2 POLS     | [MUTE]",
                _chEnabled[2] ? string.Format("CH3 WAVE RAM | {0:N1}Hz | Niv:{1}", f3, lvl3Names[lvl3])         : "CH3 WAVE RAM | [MUTE]",
                _chEnabled[3] ? string.Format("CH4 SOROLL   | {0:N0}Hz | {1} | V:{2}", f4, narrow4 ? "7b" : "15b", vol4) : "CH4 SOROLL   | [MUTE]"
            };

            double cyc1 = Math.Max(1.0, Math.Min(24.0, f1 / 90.0));
            double cyc2 = Math.Max(1.0, Math.Min(24.0, f2 / 90.0));
            double cyc3 = Math.Max(1.0, Math.Min(16.0, f3 / 110.0));
            double thr1 = DutyThreshold(d1);
            double thr2 = DutyThreshold(d2);
            uint phaseSeed = (uint)(_phase * 12345.0);

            float ampScale = rowH * 0.30f;

            // 1. Dibuixa els 4 canals en graella 2x2 (CH1|CH2 a dalt, CH3|CH4 a sota)
            for (int ch = 0; ch < 4; ch++)
            {
                int gridCol = ch & 1;
                int gridRow = ch >> 1;
                int bx = (gridCol == 0) ? col0X : col1X;
                int by = 8 + gridRow * (rowH + 5);

                g.FillRectangle(_cardBrush, bx, by, colW, rowH);
                g.DrawRectangle(_borderPen, bx, by, colW, rowH);

                int chWaveX   = bx + 8;
                int chWaveW   = Math.Max(40, colW - 16);
                int chSamples = Math.Min(MaxSamples, Math.Max(48, chWaveW / 2));
                float midY    = by + rowH * 0.62f;

                g.DrawLine(_gridPen, chWaveX, midY, chWaveX + chWaveW, midY);
                g.DrawString(titles[ch], _fontTitle, (acts[ch] && _chEnabled[ch]) ? _lblBrush : _mutedBrush, bx + 6, by + 3);

                for (int s = 0; s < chSamples; s++)
                {
                    double u = ((double)s / chSamples) * _timeScale;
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

                    float px = chWaveX + ((float)s / (chSamples - 1)) * chWaveW;
                    _ptsBuf[s] = new PointF(px, midY - (float)(val * ampScale));
                }

                DrawPolyline(g, _chPens[ch], _ptsBuf, chSamples);
            }

            // 2. Dibuixa la fila 2 a amplada completa: Mescla Estereo L vs R
            int yStereo     = 8 + 2 * (rowH + 5);
            int stWaveX     = 16;
            int stWaveW     = Math.Max(80, w - 32);
            int stSamples   = Math.Min(MaxSamples, Math.Max(64, stWaveW / 2));
            float midStereo = yStereo + rowH * 0.60f;
            float ampStereo = rowH * 0.33f;

            for (int s = 0; s < stSamples; s++)
            {
                double u = ((double)s / stSamples) * _timeScale;

                double v1 = 0.0;
                if (act1 && _chEnabled[0])
                {
                    double ph = (u * cyc1 + _phase * 0.35) % 1.0;
                    v1 = ((ph < thr1) ? 1.0 : -1.0) * amp1;
                }

                double v2 = 0.0;
                if (act2 && _chEnabled[1])
                {
                    double ph = (u * cyc2 + _phase * 0.28) % 1.0;
                    v2 = ((ph < thr2) ? 1.0 : -1.0) * amp2;
                }

                double v3 = 0.0;
                if (act3 && _chEnabled[2])
                {
                    int wIdx = ((int)((u * cyc3 + _phase * 0.22) * 32.0)) & 31;
                    v3 = _waveNorm[wIdx] * amp3;
                }

                double v4 = 0.0;
                if (act4 && _chEnabled[3])
                {
                    uint hVal = unchecked((uint)s * 1103515245u + phaseSeed);
                    v4 = (((hVal >> 16) & 1u) == 1u ? 0.85 : -0.85) * amp4;
                }

                double mixL = 0.0, mixR = 0.0;
                if (toL[0]) mixL += v1 * gainL;
                if (toL[1]) mixL += v2 * gainL;
                if (toL[2]) mixL += v3 * gainL;
                if (toL[3]) mixL += v4 * gainL;

                if (toR[0]) mixR += v1 * gainR;
                if (toR[1]) mixR += v2 * gainR;
                if (toR[2]) mixR += v3 * gainR;
                if (toR[3]) mixR += v4 * gainR;

                float ml = Math.Max(-1.0f, Math.Min(1.0f, (float)(mixL * 0.45)));
                float mr = Math.Max(-1.0f, Math.Min(1.0f, (float)(mixR * 0.45)));
                float px = stWaveX + ((float)s / (stSamples - 1)) * stWaveW;

                _lPtsBuf[s] = new PointF(px, midStereo - ml * ampStereo);
                _rPtsBuf[s] = new PointF(px, midStereo - mr * ampStereo);
            }

            g.FillRectangle(_cardBrush, 8, yStereo, w - 16, rowH);
            g.DrawRectangle(_borderPen, 8, yStereo, w - 16, rowH);
            g.DrawLine(_gridPen, stWaveX, midStereo, stWaveX + stWaveW, midStereo);
            g.DrawString("MESCLA ESTEREO | L (SO2 Cian) vs R (SO1 Magenta)", _fontTitle, _lblBrush, 14, yStereo + 3);
            DrawPolyline(g, _leftWavePen, _lPtsBuf, stSamples);
            DrawPolyline(g, _rightWavePen, _rPtsBuf, stSamples);

            // 3. Bloc separat: Histograma de 32 columnes de Wave RAM ($FF30-$FF3F)
            DrawWaveRamHistogram(g, w, yWaveHist, waveHistH);

            // 4. Bloc separat: Panell inferior de balanc estereo L/R i NR50/NR51/NR52
            DrawStereoPanel(g, w, yStereoPan, stereoPanH, volL, volR, normL, normR, balance, acts, toL, toR);
        }

        private void DrawWaveRamHistogram(Graphics g, int w, int y, int panelH)
        {
            g.FillRectangle(_cardBrush, 8, y, w - 16, panelH);
            g.DrawRectangle(_borderPen, 8, y, w - 16, panelH);

            g.DrawString("WAVE RAM ($FF30-$FF3F) | 32 Mostres (0..15)", _fontTitle, _waveHexBrush, 14, y + 4);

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

            int chartX = 34;
            int chartY = y + 21;
            int chartW = Math.Max(96, w - 48);
            int chartH = panelH - 27;

            g.DrawString("15", _fontSmall, _mutedBrush, 13, chartY - 3);
            g.DrawString("0",  _fontSmall, _mutedBrush, 18, chartY + chartH - 9);
            g.DrawLine(_gridPen, chartX, chartY, chartX + chartW, chartY);
            g.DrawLine(_gridPen, chartX, chartY + (chartH / 2), chartX + chartW, chartY + (chartH / 2));
            g.DrawLine(_gridPen, chartX, chartY + chartH, chartX + chartW, chartY + chartH);

            float slotW = (float)chartW / 32.0f;
            int gap     = Math.Max(1, Math.Min(3, (int)Math.Round(slotW * 0.22f)));

            SmoothingMode prevMode = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.None;

            for (int i = 0; i < 32; i++)
            {
                int x0 = chartX + (int)Math.Round(i * slotW);
                int x1 = chartX + (int)Math.Round((i + 1) * slotW);

                if (i > 0 && (i % 2) == 0)
                {
                    g.DrawLine(_byteSepPen, x0, chartY, x0, chartY + chartH);
                }

                int val = _waveNibbles[i];
                if (val > 0)
                {
                    int barW = Math.Max(2, (x1 - x0) - gap);
                    int bx   = x0 + (gap / 2);
                    int barH = Math.Max(1, (int)Math.Round((val / 15.0f) * chartH));
                    int by   = chartY + chartH - barH;
                    g.FillRectangle(_barActiveBrush, bx, by, barW, barH);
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
                bool activeAndUnmuted = acts[i] && _chEnabled[i];
                g.DrawString("CH" + (i + 1), _fontSmall, activeAndUnmuted ? _lblBrush : _mutedBrush, cx, cy);

                int boxY = cy + 14;
                g.FillRectangle((toL[i] && _chEnabled[i]) ? _leftBrush : _dimBrush, cx, boxY, 16, 11);
                g.FillRectangle((toR[i] && _chEnabled[i]) ? _rightBrush : _dimBrush, cx + 19, boxY, 16, 11);
                g.DrawString("L", _fontSmall, _bgBrush, cx + 3, boxY - 1);
                g.DrawString("R", _fontSmall, _bgBrush, cx + 22, boxY - 1);
            }
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                _bgBrush.Dispose(); _cardBrush.Dispose(); _trackBrush.Dispose();
                _leftBrush.Dispose(); _rightBrush.Dispose(); _barActiveBrush.Dispose();
                _dimBrush.Dispose(); _lblBrush.Dispose(); _waveHexBrush.Dispose(); _mutedBrush.Dispose();
                _gridPen.Dispose(); _byteSepPen.Dispose(); _borderPen.Dispose(); _peakPen.Dispose();
                for (int i = 0; i < _chPens.Length; i++) _chPens[i].Dispose();
                _leftWavePen.Dispose(); _rightWavePen.Dispose();
                _fontTitle.Dispose(); _fontSmall.Dispose();
            }
            base.Dispose(disposing);
        }
    }
}
"@

$csharpScopeControlV6 = $csharpScopeControlV6.Replace("__EXTRA_ENABLE__", $extraEnableCSharp).Replace("__EXTRA_MUTE__", $extraMuteCSharp)

if (-not ([System.Management.Automation.PSTypeName]'GbDevScope.ApuStereoScopeV6Control').Type) {
    Add-Type -TypeDefinition $csharpScopeControlV6 -Language CSharp -ReferencedAssemblies @("System.Windows.Forms", "System.Drawing")
}

function Show-DevScope {
    if ($null -ne $script:scopeForm -and -not $script:scopeForm.IsDisposed) {
        $script:scopeForm.Activate()
        return
    }

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "GbCgbV9Dev - Oscil-loscopi APU (2x2 Canals + Histograma Wave RAM + Estereo)"
    $form.ClientSize = New-Object System.Drawing.Size(740, 520)
    $form.MinimumSize = New-Object System.Drawing.Size(520, 420)
    $form.StartPosition = "Manual"
    $form.BackColor = [System.Drawing.Color]::FromArgb(255, 10, 13, 20)
    $form.ForeColor = [System.Drawing.Color]::White

    if ($null -ne $script:form -and -not $script:form.IsDisposed) {
        $form.Location = New-Object System.Drawing.Point(($script:form.Right + 8), $script:form.Top)
    }

    $canvas = New-Object GbDevScope.ApuStereoScopeV6Control
    $canvas.Dock = [System.Windows.Forms.DockStyle]::Fill
    if ($null -ne $script:emu) {
        $canvas.SetCoreReference($script:emu)
    }

    $script:scopeTip = New-Object System.Windows.Forms.ToolTip

    $topBar = New-Object System.Windows.Forms.Panel
    $topBar.Dock = [System.Windows.Forms.DockStyle]::Top
    $topBar.Height = 32
    $topBar.BackColor = [System.Drawing.Color]::FromArgb(255, 20, 25, 38)
    $form.Controls.Add($topBar)

    $btnPause = New-Object System.Windows.Forms.Button
    $btnPause.Text = "Pausa"
    $btnPause.Size = New-Object System.Drawing.Size(74, 22)
    $btnPause.Location = New-Object System.Drawing.Point(8, 5)
    $btnPause.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $btnPause.ForeColor = [System.Drawing.Color]::Cyan
    $script:scopeTip.SetToolTip($btnPause, "Congela o repren el dibuix de les ones i l'histograma")
    $btnPause.Add_Click({
        if ($null -ne $script:scopeCanvas -and -not $script:scopeCanvas.IsDisposed) {
            $script:scopeCanvas.Paused = -not $script:scopeCanvas.Paused
            $this.Text = if ($script:scopeCanvas.Paused) { "Reprendre" } else { "Pausa" }
        }
    })
    $topBar.Controls.Add($btnPause)

    $cmbZoom = New-Object System.Windows.Forms.ComboBox
    $cmbZoom.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    [void]$cmbZoom.Items.AddRange(@("Temps 1x", "Temps 2x", "Temps 4x"))
    $cmbZoom.SelectedIndex = 0
    $cmbZoom.Size = New-Object System.Drawing.Size(86, 22)
    $cmbZoom.Location = New-Object System.Drawing.Point(88, 5)
    $script:scopeTip.SetToolTip($cmbZoom, "Base de temps horitzontal: 1x (detall d'ona), 2x o 4x (mostra mes cicles alhora)")
    $cmbZoom.Add_SelectedIndexChanged({
        if ($null -ne $script:scopeCanvas -and -not $script:scopeCanvas.IsDisposed) {
            $script:scopeCanvas.TimeScale = switch ($this.SelectedIndex) { 1 { 2.0 } 2 { 4.0 } default { 1.0 } }
            $script:scopeCanvas.Invalidate()
        }
    })
    $topBar.Controls.Add($cmbZoom)

    $chLabels = @("CH1 (Pols 1)", "CH2 (Pols 2)", "CH3 (Ona)", "CH4 (Soroll)")
    for ($i = 0; $i -lt 4; $i++) {
        $chk = New-Object System.Windows.Forms.CheckBox
        $chk.Text = "CH$($i + 1)"
        $chk.Checked = $true
        $chk.AutoSize = $true
        $chk.Location = New-Object System.Drawing.Point((186 + $i * 54), 7)
        $chk.Tag = $i
        $script:scopeTip.SetToolTip($chk, "Activa o silencia (mute) l'audio real i l'animacio de $($chLabels[$i])")
        $chk.Add_CheckedChanged({
            param($s, $e)
            if ($null -ne $script:scopeCanvas -and -not $script:scopeCanvas.IsDisposed) {
                $script:scopeCanvas.SetChannelEnabled([int]$s.Tag, $s.Checked)
            }
        })
        $topBar.Controls.Add($chk)
    }

    $form.Controls.Add($canvas)
    $canvas.BringToFront()

    $form.Add_FormClosed({
        if ($null -ne $script:scopeCanvas -and -not $script:scopeCanvas.IsDisposed) {
            $script:scopeCanvas.RestoreAllChannels()
        }
        if ($null -ne $script:scopeTip) { $script:scopeTip.Dispose(); $script:scopeTip = $null }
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
