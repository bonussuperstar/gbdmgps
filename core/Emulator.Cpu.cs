// core/Emulator.Cpu.cs - GbCgbV9Dev
// CPU Sharp SM83 completa (256 opcodes base + 256 CB) + CGB STOP Speed Switch
// Codi creat per Gemini
using System;

namespace GbCgbV9Dev
{
    public partial class Emulator
    {
        private byte A, F, B, C, D, E, H, L;
        private ushort SP, PC;
        private bool ime, eiPending, halted;

        private bool FlagZ { get { return (F & 0x80) != 0; } set { F = value ? (byte)(F | 0x80) : (byte)(F & ~0x80); } }
        private bool FlagN { get { return (F & 0x40) != 0; } set { F = value ? (byte)(F | 0x40) : (byte)(F & ~0x40); } }
        private bool FlagH { get { return (F & 0x20) != 0; } set { F = value ? (byte)(F | 0x20) : (byte)(F & ~0x20); } }
        private bool FlagC { get { return (F & 0x10) != 0; } set { F = value ? (byte)(F | 0x10) : (byte)(F & ~0x10); } }

        private ushort BC { get { return (ushort)((B << 8) | C); } set { B = (byte)(value >> 8); C = (byte)(value & 0xFF); } }
        private ushort DE { get { return (ushort)((D << 8) | E); } set { D = (byte)(value >> 8); E = (byte)(value & 0xFF); } }
        private ushort HL { get { return (ushort)((H << 8) | L); } set { H = (byte)(value >> 8); L = (byte)(value & 0xFF); } }

        private byte NextByte() { return ReadByte(PC++); }
        private ushort NextWord() { byte lo = ReadByte(PC++), hi = ReadByte(PC++); return (ushort)((hi << 8) | lo); }
        private void Push(ushort val) { SP--; WriteByte(SP, (byte)(val >> 8)); SP--; WriteByte(SP, (byte)(val & 0xFF)); }
        private ushort Pop() { byte lo = ReadByte(SP++), hi = ReadByte(SP++); return (ushort)((hi << 8) | lo); }

        private byte GetReg8(int r)
        {
            switch (r)
            {
                case 0: return B; case 1: return C; case 2: return D; case 3: return E;
                case 4: return H; case 5: return L; case 6: return ReadByte(HL); default: return A;
            }
        }

        private void SetReg8(int r, byte v)
        {
            switch (r)
            {
                case 0: B = v; break; case 1: C = v; break; case 2: D = v; break; case 3: E = v; break;
                case 4: H = v; break; case 5: L = v; break; case 6: WriteByte(HL, v); break; default: A = v; break;
            }
        }

        private byte Inc8(byte v) { byte res = (byte)(v + 1); FlagZ = (res == 0); FlagN = false; FlagH = ((v & 0x0F) + 1) > 0x0F; return res; }
        private byte Dec8(byte v) { byte res = (byte)(v - 1); FlagZ = (res == 0); FlagN = true; FlagH = (v & 0x0F) == 0; return res; }

        private void AddHL(ushort v)
        {
            int hl = HL, res = hl + v;
            FlagN = false;
            FlagH = ((hl & 0x0FFF) + (v & 0x0FFF)) > 0x0FFF;
            FlagC = res > 0xFFFF;
            HL = (ushort)res;
        }

        private void AluOp(int op, byte v)
        {
            int res, c;
            switch (op)
            {
                case 0: res = A + v; FlagZ = ((res & 0xFF) == 0); FlagN = false; FlagH = ((A & 0x0F) + (v & 0x0F)) > 0x0F; FlagC = res > 0xFF; A = (byte)res; break;
                case 1: c = FlagC ? 1 : 0; res = A + v + c; FlagZ = ((res & 0xFF) == 0); FlagN = false; FlagH = ((A & 0x0F) + (v & 0x0F) + c) > 0x0F; FlagC = res > 0xFF; A = (byte)res; break;
                case 2: res = A - v; FlagZ = ((res & 0xFF) == 0); FlagN = true; FlagH = (A & 0x0F) < (v & 0x0F); FlagC = A < v; A = (byte)res; break;
                case 3: c = FlagC ? 1 : 0; res = A - v - c; FlagZ = ((res & 0xFF) == 0); FlagN = true; FlagH = (A & 0x0F) < ((v & 0x0F) + c); FlagC = A < (v + c); A = (byte)res; break;
                case 4: A = (byte)(A & v); FlagZ = (A == 0); FlagN = false; FlagH = true; FlagC = false; break;
                case 5: A = (byte)(A ^ v); FlagZ = (A == 0); FlagN = false; FlagH = false; FlagC = false; break;
                case 6: A = (byte)(A | v); FlagZ = (A == 0); FlagN = false; FlagH = false; FlagC = false; break;
                case 7: res = A - v; FlagZ = ((res & 0xFF) == 0); FlagN = true; FlagH = (A & 0x0F) < (v & 0x0F); FlagC = A < v; break;
            }
        }

        private bool CheckCond(int cond)
        {
            switch (cond) { case 0: return !FlagZ; case 1: return FlagZ; case 2: return !FlagC; default: return FlagC; }
        }

        private int StepCpu()
        {
            currentOpPc = PC;
            byte pending = (byte)(ie & ifReg & 0x1F);
            if (halted)
            {
                if (pending != 0) halted = false;
                else return 4;
            }

            if (ime && pending != 0)
            {
                ime = false;
                eiPending = false;
                for (int i = 0; i < 5; i++)
                {
                    if ((pending & (1 << i)) != 0)
                    {
                        ifReg = (byte)(ifReg & ~(1 << i));
                        Push(PC);
                        PC = (ushort)(0x0040 + i * 8);
                        return 20;
                    }
                }
            }

            bool enableImeAfter = eiPending;
            eiPending = false;
            if (traceEnabled) WriteTraceLineInternal();
            int cycles = ExecOpcode(NextByte());
            if (enableImeAfter) ime = true;
            return cycles;
        }

        private int ExecOpcode(byte op)
        {
            if (op >= 0x40 && op <= 0x7F)
            {
                if (op == 0x76) { halted = true; return 4; }
                int dst = (op >> 3) & 7, src = op & 7;
                SetReg8(dst, GetReg8(src));
                return (dst == 6 || src == 6) ? 8 : 4;
            }
            if (op >= 0x80 && op <= 0xBF)
            {
                int src = op & 7;
                AluOp((op >> 3) & 7, GetReg8(src));
                return (src == 6) ? 8 : 4;
            }

            switch (op)
            {
                case 0x00: return 4;
                case 0x01: BC = NextWord(); return 12;
                case 0x11: DE = NextWord(); return 12;
                case 0x21: HL = NextWord(); return 12;
                case 0x31: SP = NextWord(); return 12;
                case 0x02: WriteByte(BC, A); return 8;
                case 0x12: WriteByte(DE, A); return 8;
                case 0x22: WriteByte(HL, A); HL++; return 8;
                case 0x32: WriteByte(HL, A); HL--; return 8;
                case 0x0A: A = ReadByte(BC); return 8;
                case 0x1A: A = ReadByte(DE); return 8;
                case 0x2A: A = ReadByte(HL); HL++; return 8;
                case 0x3A: A = ReadByte(HL); HL--; return 8;
                case 0x03: BC++; return 8; case 0x13: DE++; return 8; case 0x23: HL++; return 8; case 0x33: SP++; return 8;
                case 0x0B: BC--; return 8; case 0x1B: DE--; return 8; case 0x2B: HL--; return 8; case 0x3B: SP--; return 8;
                case 0x04: case 0x0C: case 0x14: case 0x1C: case 0x24: case 0x2C: case 0x34: case 0x3C:
                    { int r = (op >> 3) & 7; SetReg8(r, Inc8(GetReg8(r))); return (r == 6) ? 12 : 4; }
                case 0x05: case 0x0D: case 0x15: case 0x1D: case 0x25: case 0x2D: case 0x35: case 0x3D:
                    { int r = (op >> 3) & 7; SetReg8(r, Dec8(GetReg8(r))); return (r == 6) ? 12 : 4; }
                case 0x06: case 0x0E: case 0x16: case 0x1E: case 0x26: case 0x2E: case 0x36: case 0x3E:
                    { int r = (op >> 3) & 7; SetReg8(r, NextByte()); return (r == 6) ? 12 : 8; }
                case 0x07: { int c = (A >> 7) & 1; A = (byte)((A << 1) | c); FlagZ = FlagN = FlagH = false; FlagC = (c != 0); return 4; }
                case 0x0F: { int c = A & 1; A = (byte)((A >> 1) | (c << 7)); FlagZ = FlagN = FlagH = false; FlagC = (c != 0); return 4; }
                case 0x17: { int oldC = FlagC ? 1 : 0, c = (A >> 7) & 1; A = (byte)((A << 1) | oldC); FlagZ = FlagN = FlagH = false; FlagC = (c != 0); return 4; }
                case 0x1F: { int oldC = FlagC ? 1 : 0, c = A & 1; A = (byte)((A >> 1) | (oldC << 7)); FlagZ = FlagN = FlagH = false; FlagC = (c != 0); return 4; }
                case 0x08: { ushort a = NextWord(); WriteByte(a, (byte)(SP & 0xFF)); WriteByte((ushort)(a + 1), (byte)(SP >> 8)); return 20; }
                case 0x09: AddHL(BC); return 8; case 0x19: AddHL(DE); return 8; case 0x29: AddHL(HL); return 8; case 0x39: AddHL(SP); return 8;
                case 0x10:
                    NextByte();
                    PerformSpeedSwitchIfArmed(); // Commuta 4.19 MHz <-> 8.38 MHz en CGB
                    return 4;
                case 0x18: { sbyte off = (sbyte)NextByte(); PC = (ushort)(PC + off); return 12; }
                case 0x20: case 0x28: case 0x30: case 0x38:
                    { sbyte off = (sbyte)NextByte(); if (CheckCond((op >> 3) & 3)) { PC = (ushort)(PC + off); return 12; } return 8; }
                case 0x27:
                {
                    int a = A;
                    if (!FlagN) { if (FlagH || (a & 0x0F) > 9) a += 0x06; if (FlagC || a > 0x9F) { a += 0x60; FlagC = true; } }
                    else { if (FlagH) a = (a - 6) & 0xFF; if (FlagC) a -= 0x60; }
                    A = (byte)(a & 0xFF); FlagZ = (A == 0); FlagH = false; return 4;
                }
                case 0x2F: A = (byte)~A; FlagN = true; FlagH = true; return 4;
                case 0x37: FlagN = false; FlagH = false; FlagC = true; return 4;
                case 0x3F: FlagN = false; FlagH = false; FlagC = !FlagC; return 4;
                case 0xC0: case 0xC8: case 0xD0: case 0xD8: if (CheckCond((op >> 3) & 3)) { PC = Pop(); return 20; } return 8;
                case 0xC9: PC = Pop(); return 16;
                case 0xD9: PC = Pop(); ime = true; return 16;
                case 0xC1: BC = Pop(); return 12; case 0xD1: DE = Pop(); return 12; case 0xE1: HL = Pop(); return 12;
                case 0xF1: { ushort v = Pop(); A = (byte)(v >> 8); F = (byte)(v & 0xF0); return 12; }
                case 0xC5: Push(BC); return 16; case 0xD5: Push(DE); return 16; case 0xE5: Push(HL); return 16;
                case 0xF5: Push((ushort)((A << 8) | (F & 0xF0))); return 16;
                case 0xC2: case 0xCA: case 0xD2: case 0xDA: { ushort a = NextWord(); if (CheckCond((op >> 3) & 3)) { PC = a; return 16; } return 12; }
                case 0xC3: PC = NextWord(); return 16;
                case 0xE9: PC = HL; return 4;
                case 0xC4: case 0xCC: case 0xD4: case 0xDC: { ushort a = NextWord(); if (CheckCond((op >> 3) & 3)) { Push(PC); PC = a; return 24; } return 12; }
                case 0xCD: { ushort a = NextWord(); Push(PC); PC = a; return 24; }
                case 0xC6: case 0xCE: case 0xD6: case 0xDE: case 0xE6: case 0xEE: case 0xF6: case 0xFE: AluOp((op >> 3) & 7, NextByte()); return 8;
                case 0xC7: case 0xCF: case 0xD7: case 0xDF: case 0xE7: case 0xEF: case 0xF7: case 0xFF: Push(PC); PC = (ushort)(op & 0x38); return 16;
                case 0xCB: return ExecCb(NextByte());
                case 0xE0: WriteByte((ushort)(0xFF00 + NextByte()), A); return 12;
                case 0xF0: A = ReadByte((ushort)(0xFF00 + NextByte())); return 12;
                case 0xE2: WriteByte((ushort)(0xFF00 + C), A); return 8;
                case 0xF2: A = ReadByte((ushort)(0xFF00 + C)); return 8;
                case 0xEA: WriteByte(NextWord(), A); return 16;
                case 0xFA: A = ReadByte(NextWord()); return 16;
                case 0xE8: { sbyte e = (sbyte)NextByte(); int u = e & 0xFF; FlagZ = FlagN = false; FlagH = ((SP & 0x0F) + (u & 0x0F)) > 0x0F; FlagC = ((SP & 0xFF) + u) > 0xFF; SP = (ushort)(SP + e); return 16; }
                case 0xF8: { sbyte e = (sbyte)NextByte(); int u = e & 0xFF; FlagZ = FlagN = false; FlagH = ((SP & 0x0F) + (u & 0x0F)) > 0x0F; FlagC = ((SP & 0xFF) + u) > 0xFF; HL = (ushort)(SP + e); return 12; }
                case 0xF9: SP = HL; return 8;
                case 0xF3: ime = false; eiPending = false; return 4;
                case 0xFB: eiPending = true; return 4;
                default: return 4;
            }
        }

        private int ExecCb(byte cb)
        {
            int r = cb & 7, bit = (cb >> 3) & 7, group = (cb >> 6) & 3;
            byte v = GetReg8(r);

            if (group == 0)
            {
                byte res = v; int c = 0;
                switch (bit)
                {
                    case 0: c = (v >> 7) & 1; res = (byte)((v << 1) | c); FlagC = (c != 0); break;
                    case 1: c = v & 1; res = (byte)((v >> 1) | (c << 7)); FlagC = (c != 0); break;
                    case 2: c = (v >> 7) & 1; res = (byte)((v << 1) | (FlagC ? 1 : 0)); FlagC = (c != 0); break;
                    case 3: c = v & 1; res = (byte)((v >> 1) | (FlagC ? 0x80 : 0)); FlagC = (c != 0); break;
                    case 4: c = (v >> 7) & 1; res = (byte)(v << 1); FlagC = (c != 0); break;
                    case 5: c = v & 1; res = (byte)((v >> 1) | (v & 0x80)); FlagC = (c != 0); break;
                    case 6: res = (byte)(((v & 0x0F) << 4) | ((v & 0xF0) >> 4)); FlagC = false; break;
                    case 7: c = v & 1; res = (byte)(v >> 1); FlagC = (c != 0); break;
                }
                FlagZ = (res == 0); FlagN = false; FlagH = false;
                SetReg8(r, res);
                return (r == 6) ? 16 : 8;
            }
            if (group == 1) { FlagZ = ((v & (1 << bit)) == 0); FlagN = false; FlagH = true; return (r == 6) ? 12 : 8; }
            if (group == 2) { SetReg8(r, (byte)(v & ~(1 << bit))); return (r == 6) ? 16 : 8; }
            SetReg8(r, (byte)(v | (1 << bit)));
            return (r == 6) ? 16 : 8;
        }
    }
}