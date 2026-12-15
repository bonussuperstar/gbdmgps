// core/Emulator.Debug.cs - GbCgbV9Dev
// Desassemblador SM83, .sym, BP/WP O(1), Peek/Poke (DMG+CGB), OAM color,
// Cercador RAM 8 bancs WRAM (32 KB), Cheats bancats i Trace Logger
// Codi creat per Gemini
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;

namespace GbCgbV9Dev
{
    public partial class Emulator
    {
        private struct SearchHit
        {
            public ushort Addr;
            public sbyte Bank; // -1 = bus directe (ERAM/HRAM/DMG), 0..7 = banc WRAM explicit
            public byte PrevVal;
        }

        // Breakpoints i Watchpoints O(1)
        private readonly bool[] execBreakpoints = new bool[65536];
        private readonly bool[] writeWatchpoints = new bool[65536];
        private int bpCount = 0, wpCount = 0, tempBreakpoint = -1;
        private volatile bool hasBreakpoints = false, hasWatchpoints = false;
        private bool skipNextBreakpoint = false, inPoke = false;
        private ushort currentOpPc = 0x0100;
        private long totalCycles = 0;

        public volatile bool BreakTriggered = false;
        public volatile string LastBreakReason = "";

        // Simbols .sym, Cercador RAM (DMG + 8 bancs WRAM CGB) / Cheats i Trace Logger
        private readonly Dictionary<int, string> symbolsByBankAddr = new Dictionary<int, string>();
        private readonly Dictionary<string, ushort> symbolToAddr = new Dictionary<string, ushort>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, int> symbolToBank = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        private volatile bool hasSymbols = false;

        private List<SearchHit> searchHits = new List<SearchHit>();
        private readonly List<CheatEntry> cheats = new List<CheatEntry>();
        private volatile bool hasCheats = false;

        private StreamWriter traceWriter = null;
        private volatile bool traceEnabled = false;
        public long TraceLinesWritten { get; private set; }
        public bool IsTracing { get { return traceEnabled; } }
        public int SymbolCount { get { return symbolsByBankAddr.Count; } }

        private static readonly string[] Reg8Names = { "B", "C", "D", "E", "H", "L", "(HL)", "A" };
        private static readonly string[] AluNames = { "ADD A, ", "ADC A, ", "SUB ", "SBC A, ", "AND ", "XOR ", "OR ", "CP " };
        private static readonly string[] CbRotNames = { "RLC", "RRC", "RL", "RR", "SLA", "SRA", "SWAP", "SRL" };
        private static readonly string[] CondNames = { "NZ", "Z", "NC", "C" };

        private void ClearDebugOnRomLoad()
        {
            symbolsByBankAddr.Clear();
            symbolToAddr.Clear();
            symbolToBank.Clear();
            hasSymbols = false;
            searchHits.Clear();
            cheats.Clear();
            hasCheats = false;
        }

        private void ResetDebugState()
        {
            totalCycles = 0;
            BreakTriggered = false;
            LastBreakReason = "";
            tempBreakpoint = -1;
            skipNextBreakpoint = false;
        }

        // ================= SIMBOLS .SYM (RGBDS / GBDK / BGB) =================

        public void ClearSymbols()
        {
            lock (emuLock)
            {
                symbolsByBankAddr.Clear();
                symbolToAddr.Clear();
                symbolToBank.Clear();
                hasSymbols = false;
            }
        }

        public int LoadSymText(string content)
        {
            lock (emuLock)
            {
                symbolsByBankAddr.Clear();
                symbolToAddr.Clear();
                symbolToBank.Clear();
                if (string.IsNullOrEmpty(content)) { hasSymbols = false; return 0; }

                string[] lines = content.Split(new char[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);
                for (int i = 0; i < lines.Length; i++)
                {
                    string line = lines[i];
                    int semi = line.IndexOf(';');
                    if (semi >= 0) line = line.Substring(0, semi);
                    line = line.Trim();
                    if (line.Length == 0) continue;

                    string[] parts = line.Split(new char[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
                    if (parts.Length < 2) continue;
                    string[] ba = parts[0].Split(':');
                    if (ba.Length != 2) continue;

                    int bank;
                    ushort addr;
                    if (int.TryParse(ba[0], NumberStyles.HexNumber, CultureInfo.InvariantCulture, out bank) &&
                        ushort.TryParse(ba[1], NumberStyles.HexNumber, CultureInfo.InvariantCulture, out addr))
                    {
                        string sym = parts[1].Trim();
                        if (sym.Length > 0)
                        {
                            symbolsByBankAddr[(bank << 16) | addr] = sym;
                            symbolToAddr[sym] = addr;
                            symbolToBank[sym] = bank;
                        }
                    }
                }
                hasSymbols = (symbolsByBankAddr.Count > 0);
                return symbolsByBankAddr.Count;
            }
        }

        public bool TryResolveBankedAddress(string text, out int bank, out ushort addr)
        {
            bank = -1;
            addr = 0;
            if (string.IsNullOrWhiteSpace(text)) return false;
            string clean = text.Trim();

            // Format bancat explicit: BB:AAAA (p. ex. 02:D120 o 2:D120)
            int colon = clean.IndexOf(':');
            if (colon > 0 && colon < clean.Length - 1)
            {
                string bPart = clean.Substring(0, colon).Trim();
                string aPart = clean.Substring(colon + 1).Trim();
                if (bPart.StartsWith("B", StringComparison.OrdinalIgnoreCase)) bPart = bPart.Substring(1);
                if (aPart.StartsWith("0x", StringComparison.OrdinalIgnoreCase)) aPart = aPart.Substring(2);
                else if (aPart.StartsWith("$")) aPart = aPart.Substring(1);

                int parsedBank;
                ushort parsedAddr;
                if (int.TryParse(bPart, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out parsedBank) &&
                    ushort.TryParse(aPart, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out parsedAddr))
                {
                    addr = parsedAddr;
                    if (parsedAddr >= 0xC000 && parsedAddr < 0xE000 && parsedBank >= 0 && parsedBank <= 7)
                        bank = (parsedAddr < 0xD000) ? 0 : (parsedBank == 0 ? 1 : parsedBank);
                    else
                        bank = -1;
                    return true;
                }
                return false;
            }

            // Resolució per nom de simbol (.sym)
            if (hasSymbols)
            {
                lock (emuLock)
                {
                    ushort symAddr;
                    if (symbolToAddr.TryGetValue(clean, out symAddr))
                    {
                        addr = symAddr;
                        int symBank;
                        if (cgbMode && symAddr >= 0xC000 && symAddr < 0xE000 &&
                            symbolToBank.TryGetValue(clean, out symBank) && symBank >= 0 && symBank <= 7)
                        {
                            bank = (symAddr < 0xD000) ? 0 : (symBank == 0 ? 1 : symBank);
                        }
                        return true;
                    }
                }
            }

            if (clean.StartsWith("0x", StringComparison.OrdinalIgnoreCase)) clean = clean.Substring(2);
            else if (clean.StartsWith("$")) clean = clean.Substring(1);
            return ushort.TryParse(clean, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out addr);
        }

        public bool TryResolveAddress(string text, out ushort addr)
        {
            int ignoredBank;
            return TryResolveBankedAddress(text, out ignoredBank, out addr);
        }

        private int GetEffectiveBankForAddrInternal(ushort addr)
        {
            if (addr < 0x4000) return (mbcType == 1 && mbcMode == 1) ? ((ramBank << 5) % romBanks) : 0;
            if (addr < 0x8000) return ((mbcType == 1) ? ((ramBank << 5) | romBank) : romBank) % romBanks;
            if (addr < 0xA000) return cgbMode ? (vramBank & 1) : 0;
            if (addr < 0xC000) return (mbcType == 1 && mbcMode == 0) ? 0 : (ramBanks > 0 ? (ramBank % ramBanks) : 0);
            if (addr >= 0xD000 && addr < 0xE000) return EffectiveWramBank();
            return 0;
        }

        private string GetSymbolAtInternal(ushort addr)
        {
            if (!hasSymbols) return null;
            return GetSymbolAtBankedInternal(GetEffectiveBankForAddrInternal(addr), addr);
        }

        private string GetSymbolAtBankedInternal(int bank, ushort addr)
        {
            if (!hasSymbols) return null;
            int effBank = (bank >= 0) ? bank : GetEffectiveBankForAddrInternal(addr);
            string sym;
            if (symbolsByBankAddr.TryGetValue((effBank << 16) | addr, out sym)) return sym;
            if (effBank != 0 && symbolsByBankAddr.TryGetValue(addr, out sym)) return sym;
            return null;
        }

        // ================= INSPECTOR OAM (DMG + CGB COLOR) =================

        public void RenderOamSheet(int[] dst64x80)
        {
            lock (emuLock)
            {
                int spriteH = ((lcdc & 0x04) != 0) ? 16 : 8;
                int yPad = (spriteH == 8) ? 4 : 0;
                int bgA = unchecked((int)0xFF22262E);
                int bgB = unchecked((int)0xFF2C313C);

                for (int y = 0; y < 80; y++)
                    for (int x = 0; x < 64; x++)
                        dst64x80[y * 64 + x] = (((x >> 1) ^ (y >> 1)) & 1) == 0 ? bgA : bgB;

                for (int i = 0; i < 40; i++)
                {
                    int ox = (i & 7) * 8;
                    int oy = (i >> 3) * 16;
                    byte tile = oam[i * 4 + 2];
                    byte attr = oam[i * 4 + 3];
                    if (spriteH == 16) tile &= 0xFE;

                    int tBank = (cgbMode && (attr & 0x08) != 0) ? 0x2000 : 0;
                    int cgbPalIdx = attr & 7;
                    byte dmgPal = ((attr & 0x10) != 0) ? obp1 : obp0;
                    bool xFlip = (attr & 0x20) != 0;
                    bool yFlip = (attr & 0x40) != 0;

                    for (int r = 0; r < spriteH; r++)
                    {
                        int srcRow = yFlip ? (spriteH - 1 - r) : r;
                        int tileAddr = tBank + tile * 16 + srcRow * 2;
                        if (tileAddr + 1 >= vram.Length) continue;
                        byte lo = vram[tileAddr], hi = vram[tileAddr + 1];
                        int dstRow = (oy + yPad + r) * 64 + ox;

                        for (int c = 0; c < 8; c++)
                        {
                            int bit = xFlip ? c : (7 - c);
                            int ci = (((hi >> bit) & 1) << 1) | ((lo >> bit) & 1);
                            if (ci != 0)
                            {
                                dst64x80[dstRow + c] = cgbMode
                                    ? objPalArgb[cgbPalIdx * 4 + ci]
                                    : palette[(dmgPal >> (ci * 2)) & 3];
                            }
                        }
                    }
                }
            }
        }

        public string GetOamSpriteInfo(int idx)
        {
            if (idx < 0 || idx >= 40) return "";
            lock (emuLock)
            {
                int o = idx * 4;
                int sy = oam[o] - 16, sx = oam[o + 1] - 8;
                byte tile = oam[o + 2], attr = oam[o + 3];
                bool vis = (sx > -8 && sx < 160 && sy > -16 && sy < 144);

                if (cgbMode)
                {
                    return string.Format(
                        "OAM #{0:D2} (${1:X4}) Pos=({2,3},{3,3}) {4} Tile=${5:X2} B{6} Pal=OBP{7} Flags=[{8}{9}{10}]",
                        idx, 0xFE00 + o, sx, sy, vis ? "VIS" : "off", tile,
                        (attr & 0x08) != 0 ? 1 : 0, attr & 7,
                        (attr & 0x80) != 0 ? "BG " : "---",
                        (attr & 0x40) != 0 ? "Y" : "-",
                        (attr & 0x20) != 0 ? "X" : "-");
                }

                return string.Format(
                    "OAM #{0:D2} (${1:X4}) Pos=({2,3},{3,3}) {4} Tile=${5:X2} (VRAM=${6:X4}) Pal={7} Flags=[{8}{9}{10}]",
                    idx, 0xFE00 + o, sx, sy, vis ? "VIS" : "off", tile, 0x8000 + tile * 16,
                    (attr & 0x10) != 0 ? "OBP1" : "OBP0",
                    (attr & 0x80) != 0 ? "BG " : "---",
                    (attr & 0x40) != 0 ? "Y" : "-",
                    (attr & 0x20) != 0 ? "X" : "-");
            }
        }

        public string GetOamTableText()
        {
            lock (emuLock)
            {
                StringBuilder sb = new StringBuilder(40 * 56);
                int spriteH = ((lcdc & 0x04) != 0) ? 16 : 8;
                sb.AppendFormat("Mode: {0} | Sprites: 8x{1} | OBJ: {2}\r\n",
                    cgbMode ? "CGB" : "DMG", spriteH, (lcdc & 0x02) != 0 ? "ON" : "OFF");
                sb.Append("ID  Addr   X    Y   Tile Pal   Pri Y X Vis\r\n");
                sb.Append("------------------------------------------\r\n");

                for (int i = 0; i < 40; i++)
                {
                    int o = i * 4;
                    int sy = oam[o] - 16, sx = oam[o + 1] - 8;
                    byte tile = oam[o + 2], attr = oam[o + 3];
                    bool vis = (sx > -8 && sx < 160 && sy > -spriteH && sy < 144);
                    string palStr = cgbMode
                        ? string.Format("B{0}:P{1}", (attr & 0x08) != 0 ? 1 : 0, attr & 7)
                        : ((attr & 0x10) != 0 ? "OBP1 " : "OBP0 ");

                    sb.AppendFormat("{0:D2} ${1:X4} {2,4} {3,4}  ${4:X2}  {5} {6}  {7} {8} {9}\r\n",
                        i, 0xFE00 + o, sx, sy, tile, palStr,
                        (attr & 0x80) != 0 ? "BG" : "FG",
                        (attr & 0x40) != 0 ? "Y" : ".",
                        (attr & 0x20) != 0 ? "X" : ".",
                        vis ? "ON" : "-");
                }
                return sb.ToString();
            }
        }

        // ================= CERCADOR DE RAM (8 BANCS WRAM CGB) I CHEATS =================

        private byte PeekRamBankedInternal(int bank, ushort addr)
        {
            if (bank >= 0 && addr >= 0xC000 && addr < 0xE000)
            {
                if (addr < 0xD000) return wram[addr - 0xC000];
                int b = cgbMode ? (bank == 0 ? 1 : (bank & 7)) : 1;
                return wram[b * 0x1000 + (addr - 0xD000)];
            }
            return PeekByteInternal(addr);
        }

        public byte PeekBankedByte(int bank, ushort addr)
        {
            lock (emuLock) { return PeekRamBankedInternal(bank, addr); }
        }

        private bool PokeRamBankedUnlocked(int bank, ushort addr, byte val)
        {
            if (bank >= 0 && addr >= 0xC000 && addr < 0xE000)
            {
                if (addr < 0xD000) { wram[addr - 0xC000] = val; return true; }
                int b = cgbMode ? (bank == 0 ? 1 : (bank & 7)) : 1;
                wram[b * 0x1000 + (addr - 0xD000)] = val;
                return true;
            }
            return PokeByteUnlocked(addr, val);
        }

        private void ScanRegionBankedInternal(sbyte bank, ushort start, ushort end, bool filterVal, byte targetVal)
        {
            for (int a = start; a <= end; a++)
            {
                ushort ua = (ushort)a;
                byte cur = PeekRamBankedInternal(bank, ua);
                if (!filterVal || cur == targetVal)
                {
                    searchHits.Add(new SearchHit { Addr = ua, Bank = bank, PrevVal = cur });
                }
            }
        }

        public int RamSearchNew(bool includeEram, bool filterVal, byte targetVal)
        {
            return RamSearchNew(includeEram, true, filterVal, targetVal);
        }

        public int RamSearchNew(bool includeEram, bool allWramBanks, bool filterVal, byte targetVal)
        {
            lock (emuLock)
            {
                searchHits.Clear();

                if (includeEram && ramBanks > 0)
                    ScanRegionBankedInternal(-1, 0xA000, (mbcType == 2) ? (ushort)0xA1FF : (ushort)0xBFFF, filterVal, targetVal);

                if (cgbMode && allWramBanks)
                {
                    // Escaneja els 8 bancs complets de WRAM (32 KB): B0 ($C000-$CFFF) i B1..B7 ($D000-$DFFF)
                    ScanRegionBankedInternal(0, 0xC000, 0xCFFF, filterVal, targetVal);
                    for (sbyte b = 1; b <= 7; b++)
                        ScanRegionBankedInternal(b, 0xD000, 0xDFFF, filterVal, targetVal);
                }
                else
                {
                    ScanRegionBankedInternal(-1, 0xC000, 0xDFFF, filterVal, targetVal);
                }

                ScanRegionBankedInternal(-1, 0xFF80, 0xFFFE, filterVal, targetVal);
                return searchHits.Count;
            }
        }

        public int RamSearchFilter(int mode, byte targetVal)
        {
            lock (emuLock)
            {
                List<SearchHit> next = new List<SearchHit>(searchHits.Count);
                for (int i = 0; i < searchHits.Count; i++)
                {
                    SearchHit h = searchHits[i];
                    byte cur = PeekRamBankedInternal(h.Bank, h.Addr);
                    byte prev = h.PrevVal;
                    bool keep =
                        (mode == 0 && cur == targetVal) ||
                        (mode == 1 && cur != prev) ||
                        (mode == 2 && cur == prev) ||
                        (mode == 3 && cur > prev) ||
                        (mode == 4 && cur < prev);
                    if (keep)
                    {
                        h.PrevVal = cur;
                        next.Add(h);
                    }
                }
                searchHits = next;
                return searchHits.Count;
            }
        }

        public string[] GetRamSearchResults(int maxCount)
        {
            lock (emuLock)
            {
                int n = Math.Min(maxCount, searchHits.Count);
                string[] res = new string[n];
                for (int i = 0; i < n; i++)
                {
                    SearchHit h = searchHits[i];
                    byte cur = PeekRamBankedInternal(h.Bank, h.Addr);
                    string sym = GetSymbolAtBankedInternal(h.Bank, h.Addr);
                    string addrStr = (h.Bank >= 0)
                        ? string.Format("{0:X2}:{1:X4}", h.Bank, h.Addr)
                        : string.Format("  ${0:X4}", h.Addr);
                    res[i] = string.Format("{0} | Val: {1,3} (${1:X2}) | Abans: {2,3} (${2:X2}){3}",
                        addrStr, cur, h.PrevVal, sym != null ? ("  [" + sym + "]") : "");
                }
                return res;
            }
        }

        public string GetRamSearchToken(int index)
        {
            lock (emuLock)
            {
                if (index < 0 || index >= searchHits.Count) return "";
                SearchHit h = searchHits[index];
                if (h.Bank >= 0) return string.Format("{0:X2}:{1:X4}", h.Bank, h.Addr);
                return string.Format("{0:X4}", h.Addr);
            }
        }

        public int GetRamSearchCount() { lock (emuLock) { return searchHits.Count; } }

        private void ApplyCheatsInternal()
        {
            if (!hasCheats) return;
            inPoke = true;
            try
            {
                for (int i = 0; i < cheats.Count; i++)
                    if (cheats[i].Enabled) PokeRamBankedUnlocked(cheats[i].Bank, cheats[i].Addr, cheats[i].Value);
            }
            finally { inPoke = false; }
        }

        public void AddCheat(ushort addr, byte val, string label)
        {
            AddCheat(-1, addr, val, label);
        }

        public void AddCheat(int bank, ushort addr, byte val, string label)
        {
            lock (emuLock)
            {
                int normBank = (bank >= 0 && addr >= 0xC000 && addr < 0xE000)
                    ? ((addr < 0xD000) ? 0 : (bank == 0 ? 1 : (bank & 7)))
                    : -1;
                string defLbl = (normBank >= 0)
                    ? string.Format("Cheat {0:X2}:{1:X4}", normBank, addr)
                    : string.Format("Cheat ${0:X4}", addr);

                cheats.Add(new CheatEntry
                {
                    Bank = normBank,
                    Addr = addr,
                    Value = val,
                    Enabled = true,
                    Label = string.IsNullOrWhiteSpace(label) ? defLbl : label.Trim()
                });
                hasCheats = true;
            }
        }

        public void ToggleCheat(int index)
        {
            lock (emuLock)
            {
                if (index >= 0 && index < cheats.Count)
                {
                    CheatEntry c = cheats[index];
                    c.Enabled = !c.Enabled;
                    cheats[index] = c;
                }
            }
        }

        public void RemoveCheat(int index)
        {
            lock (emuLock)
            {
                if (index >= 0 && index < cheats.Count)
                {
                    cheats.RemoveAt(index);
                    hasCheats = (cheats.Count > 0);
                }
            }
        }

        public void ClearCheats() { lock (emuLock) { cheats.Clear(); hasCheats = false; } }

        public string[] GetCheatsDisplay()
        {
            lock (emuLock)
            {
                string[] res = new string[cheats.Count];
                for (int i = 0; i < cheats.Count; i++)
                {
                    CheatEntry c = cheats[i];
                    string addrStr = (c.Bank >= 0)
                        ? string.Format("{0:X2}:{1:X4}", c.Bank, c.Addr)
                        : string.Format("  ${0:X4}", c.Addr);
                    res[i] = string.Format("[{0}] {1} = ${2:X2} ({2,3}) | {3}",
                        c.Enabled ? "ON " : "off", addrStr, c.Value, c.Label);
                }
                return res;
            }
        }

        public string[] ExportCheatsLines()
        {
            lock (emuLock)
            {
                string[] res = new string[cheats.Count];
                for (int i = 0; i < cheats.Count; i++)
                {
                    CheatEntry c = cheats[i];
                    res[i] = string.Format("{0:X4}|{1:X2}|{2}|{3}|{4}",
                        c.Addr, c.Value, c.Enabled ? 1 : 0, c.Label.Replace("|", "-"), c.Bank);
                }
                return res;
            }
        }

        public void ImportCheatsLines(string[] lines)
        {
            lock (emuLock)
            {
                cheats.Clear();
                if (lines != null)
                {
                    for (int i = 0; i < lines.Length; i++)
                    {
                        string[] p = lines[i].Split('|');
                        ushort a; byte v;
                        if (p.Length >= 4 &&
                            ushort.TryParse(p[0], NumberStyles.HexNumber, CultureInfo.InvariantCulture, out a) &&
                            byte.TryParse(p[1], NumberStyles.HexNumber, CultureInfo.InvariantCulture, out v))
                        {
                            int b = -1;
                            if (p.Length >= 5) int.TryParse(p[4], NumberStyles.Integer, CultureInfo.InvariantCulture, out b);
                            cheats.Add(new CheatEntry { Bank = b, Addr = a, Value = v, Enabled = (p[2] == "1"), Label = p[3] });
                        }
                    }
                }
                hasCheats = (cheats.Count > 0);
            }
        }

        // ================= TRACE LOGGER DE CPU =================

        public void StartTrace(string filePath)
        {
            lock (emuLock)
            {
                StopTraceUnlocked();
                traceWriter = new StreamWriter(filePath, false, Encoding.UTF8, 65536);
                traceWriter.WriteLine("# Game Boy DMG/CGB Trace Log (GbCgbV9Dev - Codi creat per Gemini)");
                traceWriter.WriteLine("# Spd Bank:PC | Bytes    | Instruction               | AF   BC   DE   HL   SP   LY");
                TraceLinesWritten = 0;
                traceEnabled = true;
            }
        }

        public void StopTrace() { lock (emuLock) { StopTraceUnlocked(); } }

        private void StopTraceUnlocked()
        {
            traceEnabled = false;
            if (traceWriter != null)
            {
                try { traceWriter.Flush(); traceWriter.Dispose(); } catch { }
                traceWriter = null;
            }
        }

        private void WriteTraceLineInternal()
        {
            if (traceWriter == null) return;
            ushort a = PC;
            int bank = GetEffectiveBankForAddrInternal(a), len;
            string mnem = DisassembleOneInternal(a, out len);
            string bStr = len == 1 ? string.Format("{0:X2}      ", PeekByteInternal(a))
                        : len == 2 ? string.Format("{0:X2} {1:X2}   ", PeekByteInternal(a), PeekByteInternal((ushort)(a + 1)))
                                   : string.Format("{0:X2} {1:X2} {2:X2}", PeekByteInternal(a), PeekByteInternal((ushort)(a + 1)), PeekByteInternal((ushort)(a + 2)));

            traceWriter.WriteLine(string.Format(
                "{0} {1:X2}:{2:X4} | {3} | {4,-25} | {5:X2}{6:X2} {7:X2}{8:X2} {9:X2}{10:X2} {11:X2}{12:X2} {13:X4} {14:X2}",
                doubleSpeed ? "2x" : "1x", bank, a, bStr, mnem, A, F, B, C, D, E, H, L, SP, ly));
            TraceLinesWritten++;
        }

        // ================= DEPURADOR CPU, BREAKPOINTS I HEX =================

        public CpuSnapshot GetCpuSnapshot()
        {
            lock (emuLock)
            {
                return new CpuSnapshot
                {
                    A = A, F = F, B = B, C = C, D = D, E = E, H = H, L = L, SP = SP, PC = PC,
                    Ime = ime, Halted = halted, Ie = ie, IfReg = ifReg, Ly = ly, Lcdc = lcdc, Stat = stat,
                    PpuMode = ppuMode, RomBank = romBank, RamBank = ramBank, MbcType = mbcType,
                    CgbMode = cgbMode, DoubleSpeed = doubleSpeed, VramBank = vramBank, WramBank = EffectiveWramBank(),
                    TotalCycles = totalCycles
                };
            }
        }

        public string GetStackPreview(int entries)
        {
            lock (emuLock)
            {
                StringBuilder sb = new StringBuilder();
                for (int i = 0; i < entries; i++)
                {
                    ushort a = (ushort)(SP + i * 2);
                    ushort val = (ushort)((PeekByteInternal((ushort)(a + 1)) << 8) | PeekByteInternal(a));
                    if (i > 0) sb.Append("\r\n");
                    sb.AppendFormat("{0}${1:X4}: ${2:X4}", i == 0 ? ">" : " ", a, val);
                }
                return sb.ToString();
            }
        }

        public void AddBreakpoint(ushort addr) { lock (emuLock) { if (!execBreakpoints[addr]) { execBreakpoints[addr] = true; bpCount++; hasBreakpoints = true; } } }
        public void RemoveBreakpoint(ushort addr) { lock (emuLock) { if (execBreakpoints[addr]) { execBreakpoints[addr] = false; bpCount--; hasBreakpoints = (bpCount > 0); } } }
        public void ClearBreakpoints() { lock (emuLock) { Array.Clear(execBreakpoints, 0, 65536); bpCount = 0; hasBreakpoints = false; tempBreakpoint = -1; } }
        public ushort[] GetBreakpoints() { lock (emuLock) { List<ushort> l = new List<ushort>(bpCount); for (int i = 0; i < 65536; i++) if (execBreakpoints[i]) l.Add((ushort)i); return l.ToArray(); } }

        public void AddWatchpoint(ushort addr) { lock (emuLock) { if (!writeWatchpoints[addr]) { writeWatchpoints[addr] = true; wpCount++; hasWatchpoints = true; } } }
        public void RemoveWatchpoint(ushort addr) { lock (emuLock) { if (writeWatchpoints[addr]) { writeWatchpoints[addr] = false; wpCount--; hasWatchpoints = (wpCount > 0); } } }
        public void ClearWatchpoints() { lock (emuLock) { Array.Clear(writeWatchpoints, 0, 65536); wpCount = 0; hasWatchpoints = false; } }
        public ushort[] GetWatchpoints() { lock (emuLock) { List<ushort> l = new List<ushort>(wpCount); for (int i = 0; i < 65536; i++) if (writeWatchpoints[i]) l.Add((ushort)i); return l.ToArray(); } }

        public void ClearBreakForResume()
        {
            lock (emuLock) { BreakTriggered = false; LastBreakReason = ""; skipNextBreakpoint = true; }
        }

        private bool CheckPreExecBreak()
        {
            if (skipNextBreakpoint) { skipNextBreakpoint = false; return false; }
            if (tempBreakpoint >= 0 && PC == tempBreakpoint)
            {
                tempBreakpoint = -1; BreakTriggered = true;
                LastBreakReason = string.Format("STEP OVER: PC=${0:X4}", PC);
                return true;
            }
            if (hasBreakpoints && execBreakpoints[PC])
            {
                BreakTriggered = true;
                LastBreakReason = string.Format("BREAKPOINT: PC=${0:X4}", PC);
                return true;
            }
            return false;
        }

        public void StepInstruction()
        {
            lock (emuLock)
            {
                if (!romLoaded) return;
                SyncInput();
                BreakTriggered = false; LastBreakReason = ""; tempBreakpoint = -1; skipNextBreakpoint = false;
                int c = StepCpu();
                StepSubsystems(c, true);
            }
        }

        public bool PrepareStepOver()
        {
            lock (emuLock)
            {
                if (!romLoaded) return false;
                byte op = PeekByteInternal(PC);
                bool isCall = (op == 0xCD || op == 0xC4 || op == 0xCC || op == 0xD4 || op == 0xDC);
                bool isRst = ((op & 0xC7) == 0xC7);
                if (isCall || isRst)
                {
                    tempBreakpoint = (ushort)(PC + (isCall ? 3 : 1));
                    BreakTriggered = false; LastBreakReason = ""; skipNextBreakpoint = true;
                    return true;
                }
                SyncInput();
                BreakTriggered = false; LastBreakReason = ""; tempBreakpoint = -1; skipNextBreakpoint = false;
                int c = StepCpu();
                StepSubsystems(c, true);
                return false;
            }
        }

        public void StepScanline()
        {
            lock (emuLock)
            {
                if (!romLoaded) return;
                SyncInput();
                BreakTriggered = false; LastBreakReason = ""; tempBreakpoint = -1;
                byte startLy = ly;
                int guardBase = 0;
                while (ly == startLy && guardBase < 1000)
                {
                    int c = StepCpu();
                    guardBase += StepSubsystems(c, true);
                }
                CommitFrame();
            }
        }

        public void StepSingleFrame()
        {
            lock (emuLock) { BreakTriggered = false; LastBreakReason = ""; tempBreakpoint = -1; skipNextBreakpoint = true; }
            RunFrame(true);
        }

        private byte PeekByteInternal(ushort addr)
        {
            if (addr < 0x4000)
            {
                int idx = ((mbcType == 1 && mbcMode == 1) ? ((ramBank << 5) % romBanks) : 0) * 0x4000 + addr;
                return idx < rom.Length ? rom[idx] : (byte)0xFF;
            }
            if (addr < 0x8000)
            {
                int idx = (((mbcType == 1) ? ((ramBank << 5) | romBank) : romBank) % romBanks) * 0x4000 + (addr - 0x4000);
                return idx < rom.Length ? rom[idx] : (byte)0xFF;
            }
            if (addr < 0xA000)
            {
                int vBase = cgbMode ? (vramBank * 0x2000) : 0;
                return vram[vBase + (addr - 0x8000)];
            }
            if (addr < 0xC000)
            {
                if (mbcType == 3 && ramBank >= 0x08 && ramBank <= 0x0C) return ReadMbc3RtcReg(ramBank);
                if (ramBanks == 0) return 0xFF;
                if (mbcType == 2) return (byte)(0xF0 | (eram[addr & 0x01FF] & 0x0F));
                return eram[((mbcType == 1 && mbcMode == 0) ? 0 : (ramBank % ramBanks)) * 0x2000 + (addr - 0xA000)];
            }
            if (addr < 0xD000) return wram[addr - 0xC000];
            if (addr < 0xE000) return wram[EffectiveWramBank() * 0x1000 + (addr - 0xD000)];
            if (addr < 0xF000) return wram[addr - 0xE000];
            if (addr < 0xFE00) return wram[EffectiveWramBank() * 0x1000 + (addr - 0xF000)];
            if (addr < 0xFEA0) return oam[addr - 0xFE00];
            if (addr < 0xFF00) return 0xFF;
            if (addr < 0xFF80)
            {
                if (addr == 0xFF00)
                {
                    byte res = (byte)(0xC0 | joySelect | 0x0F);
                    if ((joySelect & 0x10) == 0) res &= (byte)(0xF0 | (joyDir & 0x0F));
                    if ((joySelect & 0x20) == 0) res &= (byte)(0xF0 | (joyBtn & 0x0F));
                    return res;
                }
                return ReadIO(addr);
            }
            if (addr < 0xFFFF) return hram[addr - 0xFF80];
            return ie;
        }

        public byte PeekByte(ushort addr) { lock (emuLock) { return PeekByteInternal(addr); } }

        public bool PokeByte(ushort addr, byte val)
        {
            lock (emuLock)
            {
                inPoke = true;
                try { return PokeByteUnlocked(addr, val); }
                finally { inPoke = false; }
            }
        }

        private bool PokeByteUnlocked(ushort addr, byte val)
        {
            if (addr < 0x8000) return false;
            if (addr < 0xA000)
            {
                int vBase = cgbMode ? (vramBank * 0x2000) : 0;
                vram[vBase + (addr - 0x8000)] = val;
                return true;
            }
            if (addr < 0xC000)
            {
                if (mbcType == 3 && ramBank >= 0x08 && ramBank <= 0x0C) { WriteMbc3RtcReg(ramBank, val); return true; }
                if (ramBanks == 0) return false;
                if (mbcType == 2) { eram[addr & 0x01FF] = (byte)(val & 0x0F); return true; }
                eram[((mbcType == 1 && mbcMode == 0) ? 0 : (ramBank % ramBanks)) * 0x2000 + (addr - 0xA000)] = val;
                if (hasBattery) { ramDirty = true; lastRamWriteTick = Environment.TickCount; }
                return true;
            }
            if (addr < 0xD000) { wram[addr - 0xC000] = val; return true; }
            if (addr < 0xE000) { wram[EffectiveWramBank() * 0x1000 + (addr - 0xD000)] = val; return true; }
            if (addr < 0xF000) { wram[addr - 0xE000] = val; return true; }
            if (addr < 0xFE00) { wram[EffectiveWramBank() * 0x1000 + (addr - 0xF000)] = val; return true; }
            if (addr < 0xFEA0) { oam[addr - 0xFE00] = val; return true; }
            if (addr < 0xFF00) return false;
            if (addr < 0xFF80) { WriteIO(addr, val); return true; }
            if (addr < 0xFFFF) { hram[addr - 0xFF80] = val; return true; }
            ie = val;
            return true;
        }

        public string GetHexDump(ushort startAddr, int rows)
        {
            lock (emuLock)
            {
                StringBuilder sb = new StringBuilder(rows * 78);
                int baseAddr = startAddr & 0xFFF0;
                for (int r = 0; r < rows; r++)
                {
                    int rowAddr = baseAddr + r * 16;
                    if (rowAddr > 0xFFFF) break;
                    if (r > 0) sb.Append("\r\n");
                    sb.AppendFormat("{0:X4}: ", rowAddr);

                    char[] ascii = new char[16];
                    for (int i = 0; i < 16; i++)
                    {
                        byte b = PeekByteInternal((ushort)(rowAddr + i));
                        sb.AppendFormat("{0:X2} ", b);
                        if (i == 7) sb.Append(' ');
                        ascii[i] = (b >= 32 && b <= 126) ? (char)b : '.';
                    }
                    sb.Append(" |");
                    sb.Append(ascii);
                    sb.Append('|');
                }
                return sb.ToString();
            }
        }

        public string DisassembleRange(ushort startAddr, int lines)
        {
            lock (emuLock)
            {
                StringBuilder sb = new StringBuilder(lines * 48);
                int addr = startAddr;
                for (int i = 0; i < lines; i++)
                {
                    if (addr > 0xFFFF) break;
                    ushort a = (ushort)addr;
                    string lbl = GetSymbolAtInternal(a);
                    if (lbl != null)
                    {
                        if (sb.Length > 0) sb.Append("\r\n");
                        sb.AppendFormat("   ; --- {0}: ---", lbl);
                    }

                    int len;
                    string mnem = DisassembleOneInternal(a, out len);
                    string bStr = len == 1 ? string.Format("{0:X2}      ", PeekByteInternal(a))
                                : len == 2 ? string.Format("{0:X2} {1:X2}   ", PeekByteInternal(a), PeekByteInternal((ushort)(a + 1)))
                                           : string.Format("{0:X2} {1:X2} {2:X2}", PeekByteInternal(a), PeekByteInternal((ushort)(a + 1)), PeekByteInternal((ushort)(a + 2)));

                    string targetNote = "";
                    if (hasSymbols)
                    {
                        byte op = PeekByteInternal(a);
                        ushort target = 0;
                        bool hasTarget = false;
                        if (op == 0xC3 || op == 0xCD || op == 0xC2 || op == 0xCA || op == 0xD2 || op == 0xDA ||
                            op == 0xC4 || op == 0xCC || op == 0xD4 || op == 0xDC || op == 0xEA || op == 0xFA ||
                            op == 0x01 || op == 0x11 || op == 0x21 || op == 0x31 || op == 0x08)
                        {
                            target = (ushort)((PeekByteInternal((ushort)(a + 2)) << 8) | PeekByteInternal((ushort)(a + 1)));
                            hasTarget = true;
                        }
                        else if (op == 0x18 || op == 0x20 || op == 0x28 || op == 0x30 || op == 0x38)
                        {
                            target = (ushort)(a + 2 + (sbyte)PeekByteInternal((ushort)(a + 1)));
                            hasTarget = true;
                        }
                        else if (op == 0xE0 || op == 0xF0)
                        {
                            target = (ushort)(0xFF00 + PeekByteInternal((ushort)(a + 1)));
                            hasTarget = true;
                        }
                        if (hasTarget)
                        {
                            string tSym = GetSymbolAtInternal(target);
                            if (tSym != null) targetNote = " ; " + tSym;
                        }
                    }

                    if (sb.Length > 0) sb.Append("\r\n");
                    sb.AppendFormat("{0}{1} {2:X4}: {3}  {4}{5}", (a == PC) ? '>' : ' ', execBreakpoints[a] ? '*' : ' ', a, bStr, mnem, targetNote);
                    addr += len;
                }
                return sb.ToString();
            }
        }

        private string DisassembleOneInternal(ushort addr, out int len)
        {
            byte op = PeekByteInternal(addr), b1 = PeekByteInternal((ushort)(addr + 1)), b2 = PeekByteInternal((ushort)(addr + 2));
            ushort w = (ushort)((b2 << 8) | b1);
            len = 1;
            if (op >= 0x40 && op <= 0x7F) return op == 0x76 ? "HALT" : string.Format("LD {0}, {1}", Reg8Names[(op >> 3) & 7], Reg8Names[op & 7]);
            if (op >= 0x80 && op <= 0xBF) return AluNames[(op >> 3) & 7] + Reg8Names[op & 7];

            switch (op)
            {
                case 0x00: return "NOP";
                case 0x01: len = 3; return string.Format("LD BC, ${0:X4}", w); case 0x11: len = 3; return string.Format("LD DE, ${0:X4}", w);
                case 0x21: len = 3; return string.Format("LD HL, ${0:X4}", w); case 0x31: len = 3; return string.Format("LD SP, ${0:X4}", w);
                case 0x02: return "LD (BC), A"; case 0x12: return "LD (DE), A"; case 0x22: return "LD (HL+), A"; case 0x32: return "LD (HL-), A";
                case 0x0A: return "LD A, (BC)"; case 0x1A: return "LD A, (DE)"; case 0x2A: return "LD A, (HL+)"; case 0x3A: return "LD A, (HL-)";
                case 0x03: return "INC BC"; case 0x13: return "INC DE"; case 0x23: return "INC HL"; case 0x33: return "INC SP";
                case 0x0B: return "DEC BC"; case 0x1B: return "DEC DE"; case 0x2B: return "DEC HL"; case 0x3B: return "DEC SP";
                case 0x04: case 0x0C: case 0x14: case 0x1C: case 0x24: case 0x2C: case 0x34: case 0x3C: return "INC " + Reg8Names[(op >> 3) & 7];
                case 0x05: case 0x0D: case 0x15: case 0x1D: case 0x25: case 0x2D: case 0x35: case 0x3D: return "DEC " + Reg8Names[(op >> 3) & 7];
                case 0x06: case 0x0E: case 0x16: case 0x1E: case 0x26: case 0x2E: case 0x36: case 0x3E: len = 2; return string.Format("LD {0}, ${1:X2}", Reg8Names[(op >> 3) & 7], b1);
                case 0x07: return "RLCA"; case 0x0F: return "RRCA"; case 0x17: return "RLA"; case 0x1F: return "RRA";
                case 0x08: len = 3; return string.Format("LD (${0:X4}), SP", w);
                case 0x09: return "ADD HL, BC"; case 0x19: return "ADD HL, DE"; case 0x29: return "ADD HL, HL"; case 0x39: return "ADD HL, SP";
                case 0x10: len = 2; return "STOP";
                case 0x18: len = 2; return string.Format("JR ${0:X4}", (ushort)(addr + 2 + (sbyte)b1));
                case 0x20: case 0x28: case 0x30: case 0x38: len = 2; return string.Format("JR {0}, ${1:X4}", CondNames[(op >> 3) & 3], (ushort)(addr + 2 + (sbyte)b1));
                case 0x27: return "DAA"; case 0x2F: return "CPL"; case 0x37: return "SCF"; case 0x3F: return "CCF";
                case 0xC0: case 0xC8: case 0xD0: case 0xD8: return "RET " + CondNames[(op >> 3) & 3];
                case 0xC9: return "RET"; case 0xD9: return "RETI";
                case 0xC1: return "POP BC"; case 0xD1: return "POP DE"; case 0xE1: return "POP HL"; case 0xF1: return "POP AF";
                case 0xC5: return "PUSH BC"; case 0xD5: return "PUSH DE"; case 0xE5: return "PUSH HL"; case 0xF5: return "PUSH AF";
                case 0xC2: case 0xCA: case 0xD2: case 0xDA: len = 3; return string.Format("JP {0}, ${1:X4}", CondNames[(op >> 3) & 3], w);
                case 0xC3: len = 3; return string.Format("JP ${0:X4}", w); case 0xE9: return "JP (HL)";
                case 0xC4: case 0xCC: case 0xD4: case 0xDC: len = 3; return string.Format("CALL {0}, ${1:X4}", CondNames[(op >> 3) & 3], w);
                case 0xCD: len = 3; return string.Format("CALL ${0:X4}", w);
                case 0xC6: case 0xCE: case 0xD6: case 0xDE: case 0xE6: case 0xEE: case 0xF6: case 0xFE: len = 2; return string.Format("{0}${1:X2}", AluNames[(op >> 3) & 7], b1);
                case 0xC7: case 0xCF: case 0xD7: case 0xDF: case 0xE7: case 0xEF: case 0xF7: case 0xFF: return string.Format("RST ${0:X2}", op & 0x38);
                case 0xCB:
                    len = 2; int r = b1 & 7, bit = (b1 >> 3) & 7, grp = (b1 >> 6) & 3;
                    if (grp == 0) return string.Format("{0} {1}", CbRotNames[bit], Reg8Names[r]);
                    return string.Format("{0} {1}, {2}", grp == 1 ? "BIT" : (grp == 2 ? "RES" : "SET"), bit, Reg8Names[r]);
                case 0xE0: len = 2; return string.Format("LDH ($FF{0:X2}), A", b1);
                case 0xF0: len = 2; return string.Format("LDH A, ($FF{0:X2})", b1);
                case 0xE2: return "LD ($FF00+C), A"; case 0xF2: return "LD A, ($FF00+C)";
                case 0xEA: len = 3; return string.Format("LD (${0:X4}), A", w); case 0xFA: len = 3; return string.Format("LD A, (${0:X4})", w);
                case 0xE8: len = 2; return string.Format("ADD SP, {0}", (sbyte)b1);
                case 0xF8: len = 2; return string.Format("LD HL, SP{0:+0;-0;+0}", (sbyte)b1);
                case 0xF9: return "LD SP, HL"; case 0xF3: return "DI"; case 0xFB: return "EI";
                default: return string.Format("DB ${0:X2}", op);
            }
        }
    }
}