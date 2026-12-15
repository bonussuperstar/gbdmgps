// core/NativeAndStructs.cs - GbCgbV9Dev
// Codi creat per Gemini
using System;
using System.Runtime.InteropServices;

namespace GbCgbV9Dev
{
    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    public struct WAVEFORMATEX
    {
        public ushort wFormatTag, nChannels;
        public uint nSamplesPerSec, nAvgBytesPerSec;
        public ushort nBlockAlign, wBitsPerSample, cbSize;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct WAVEHDR
    {
        public IntPtr lpData;
        public uint dwBufferLength, dwBytesRecorded;
        public IntPtr dwUser;
        public uint dwFlags, dwLoops;
        public IntPtr lpNext, reserved;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct XINPUT_GAMEPAD
    {
        public ushort wButtons;
        public byte bLeftTrigger, bRightTrigger;
        public short sThumbLX, sThumbLY, sThumbRX, sThumbRY;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct XINPUT_STATE
    {
        public uint dwPacketNumber;
        public XINPUT_GAMEPAD Gamepad;
    }

    public struct PpuSnapshot
    {
        public byte Lcdc, Stat, Scx, Scy, Ly, Lyc, Wy, Wx, Bgp, Obp0, Obp1;
        public bool CgbMode;
        public int VramBank;
        public bool HdmaActive;
    }

    public struct CpuSnapshot
    {
        public byte A, F, B, C, D, E, H, L;
        public ushort SP, PC;
        public bool Ime, Halted;
        public byte Ie, IfReg, Ly, Lcdc, Stat;
        public int PpuMode, RomBank, RamBank, MbcType;
        public bool CgbMode, DoubleSpeed;
        public int VramBank, WramBank;
        public long TotalCycles;
    }

    public struct CheatEntry
    {
        public int Bank; // -1 = bus directe / DMG, 0..7 = banc WRAM explicit (CGB)
        public ushort Addr;
        public byte Value;
        public bool Enabled;
        public string Label;
    }

    public struct ApuChannelInfo
    {
        public bool Power;
        public int MasterVolL, MasterVolR;
        public byte Panning;
        public bool Ch1On; public double Ch1Hz; public int Ch1Vol, Ch1Duty;
        public bool Ch2On; public double Ch2Hz; public int Ch2Vol, Ch2Duty;
        public bool Ch3On; public double Ch3Hz; public int Ch3VolCode;
        public bool Ch4On; public int Ch4Vol; public bool Ch4Width7;
    }

    public static class NativeMethods
    {
        [DllImport("winmm.dll")] public static extern uint timeBeginPeriod(uint uPeriod);
        [DllImport("winmm.dll")] public static extern uint timeEndPeriod(uint uPeriod);
        [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
        [DllImport("dwmapi.dll")] public static extern int DwmFlush();

        [DllImport("winmm.dll")] public static extern uint waveOutGetNumDevs();
        [DllImport("winmm.dll")] public static extern int waveOutOpen(out IntPtr phwo, uint uDeviceID, ref WAVEFORMATEX pwfx, IntPtr dwCallback, IntPtr dwInstance, uint fdwOpen);
        [DllImport("winmm.dll")] public static extern int waveOutPrepareHeader(IntPtr hwo, IntPtr pwh, uint cbwh);
        [DllImport("winmm.dll")] public static extern int waveOutUnprepareHeader(IntPtr hwo, IntPtr pwh, uint cbwh);
        [DllImport("winmm.dll")] public static extern int waveOutWrite(IntPtr hwo, IntPtr pwh, uint cbwh);
        [DllImport("winmm.dll")] public static extern int waveOutReset(IntPtr hwo);
        [DllImport("winmm.dll")] public static extern int waveOutClose(IntPtr hwo);

        [DllImport("xinput1_4.dll", EntryPoint = "XInputGetState")] public static extern uint XInputGetState14(uint dwUserIndex, out XINPUT_STATE pState);
        [DllImport("xinput1_3.dll", EntryPoint = "XInputGetState")] public static extern uint XInputGetState13(uint dwUserIndex, out XINPUT_STATE pState);
        [DllImport("xinput9_1_0.dll", EntryPoint = "XInputGetState")] public static extern uint XInputGetState910(uint dwUserIndex, out XINPUT_STATE pState);
    }
}