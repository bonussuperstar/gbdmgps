// core/EmulatorRunner.cs - GbCgbV9Dev
// Fil d'emulacio dedicat a 59.7275 FPS + VSync DwmFlush + DRC audio
// Codi creat per Gemini
using System;
using System.Diagnostics;
using System.Threading;

namespace GbCgbV9Dev
{
    public class EmulatorRunner
    {
        private ApuMusicPipeServer musicPipe = new ApuMusicPipeServer();
        public ApuMusicPipeServer MusicPipe { get { return musicPipe; } }
        private uint musicPipeFrameCounter = 0;

        private readonly Emulator emu;
        private readonly GbCanvas canvas;
        private readonly WaveOutPlayer audio;
        public readonly XInputReader Gamepad;
        private Thread thread;
        private volatile bool running;
        private int paintPending;


        public volatile bool Paused = false, KeyboardTurbo = false, ActiveTurbo = false, VSync = true, FrameBlend = true;
        public volatile int CurrentFps = 0;

        public EmulatorRunner(Emulator emu, GbCanvas canvas, WaveOutPlayer audio, XInputReader gamepad)
        {
            this.emu = emu;
            this.canvas = canvas;
            this.audio = audio;
            this.Gamepad = gamepad;
        }

        public void Start()
        {
            if (running) return;
            running = true;
            thread = new Thread(Loop) { IsBackground = true, Priority = ThreadPriority.AboveNormal };
            thread.Start();
        }

        public void Stop()
        {
            running = false;
            if (thread != null && thread.IsAlive) thread.Join(500);
        }

        public void Dispose()
        {
            Stop();
            if (musicPipe != null)
            {
                musicPipe.Dispose();
                musicPipe = null;
            }
        }

        private void CopyActiveFrameToCanvas()
        {
            bool showSgb = emu.IsSgbBorderVisible;
            canvas.SgbBorderActive = showSgb;
            if (showSgb) emu.CopySgbDisplayBuffer(canvas.SgbPixels, FrameBlend);
            else emu.CopyDisplayBuffer(canvas.Pixels, FrameBlend);
        }

        public void ForceRepaint()
        {
            if (canvas.IsHandleCreated && !canvas.IsDisposed)
            {
                CopyActiveFrameToCanvas();
                canvas.Invalidate();
            }
        }

        private void RequestRepaint()
        {
            if (Interlocked.Exchange(ref paintPending, 1) == 0)
            {
                try
                {
                    if (canvas.IsHandleCreated && !canvas.IsDisposed) canvas.BeginInvoke((Action)DoPaint);
                    else Interlocked.Exchange(ref paintPending, 0);
                }
                catch { Interlocked.Exchange(ref paintPending, 0); }
            }
        }

        private void DoPaint()
        {
            Interlocked.Exchange(ref paintPending, 0);
            if (!canvas.IsDisposed)
            {
                CopyActiveFrameToCanvas();
                canvas.Invalidate();
                canvas.Update();
            }
        }

        private void Loop()
        {
            Stopwatch sw = Stopwatch.StartNew();
            const double FrameMs = 1000.0 / 59.7275;
            double nextFrameMs = sw.Elapsed.TotalMilliseconds, fpsStartMs = nextFrameMs;
            int frames = 0;

            while (running)
            {
                byte pDir, pBtn;
                bool padTurbo = false;
                if (Gamepad != null)
                {
                    Gamepad.Poll(out pDir, out pBtn, out padTurbo);
                    emu.SetGamepadState(pDir, pBtn);
                }

                if (!emu.RomLoaded || Paused)
                {
                    if (audio != null) audio.FlushSilence();
                    ActiveTurbo = false;
                    Thread.Sleep(16);
                    nextFrameMs = sw.Elapsed.TotalMilliseconds;
                    CurrentFps = 0; frames = 0; fpsStartMs = nextFrameMs;
                    continue;
                }

                bool isTurbo = KeyboardTurbo || padTurbo;
                ActiveTurbo = isTurbo;

                if (isTurbo)
                {
                    emu.Audio.SetRateSkew(1.0);
                    for (int k = 0; k < 3; k++)
                    {
                        emu.RunFrame(true);
                        frames++;
                        if (emu.BreakTriggered) { Paused = true; break; }
                    }
                    RequestRepaint();
                    if (Paused) continue;
                    if (MusicPipe != null && MusicPipe.IsClientConnected && emu.Audio != null)
                    {
                        MusicPipe.PublishFrame(emu.Audio.BuildMusicTelemetry(musicPipeFrameCounter++, unchecked((uint)Environment.TickCount)));
                    }
                    if (VSync) NativeMethods.DwmFlush(); else Thread.Sleep(1);
                    nextFrameMs = sw.Elapsed.TotalMilliseconds;
                }
                else
                {
                    if (audio != null && audio.IsAvailable)
                        emu.Audio.SetRateSkew(1.0 + Math.Max(-0.015, Math.Min(0.015, (audio.GetQueuedCount() - 2.5) * 0.0045)));

                    emu.RunFrame(false);
                    frames++;
                    RequestRepaint();
                    if (emu.BreakTriggered) { Paused = true; continue; }

                    if (MusicPipe != null && MusicPipe.IsClientConnected && emu.Audio != null)
                    {
                        MusicPipe.PublishFrame(emu.Audio.BuildMusicTelemetry(musicPipeFrameCounter++, unchecked((uint)Environment.TickCount)));
                    }

                    nextFrameMs += FrameMs;
                    double now = sw.Elapsed.TotalMilliseconds;

                    if (VSync)
                    {
                        while (running && (now = sw.Elapsed.TotalMilliseconds) < (nextFrameMs - 2.5))
                            if (NativeMethods.DwmFlush() != 0) { Thread.Sleep(1); break; }
                        now = sw.Elapsed.TotalMilliseconds;
                        if (Math.Abs(now - nextFrameMs) < 4.0 || (now - nextFrameMs) > 50.0) nextFrameMs = now;
                    }
                    else
                    {
                        while (running && (now = sw.Elapsed.TotalMilliseconds) < (nextFrameMs - 1.5)) Thread.Sleep(1);
                        while (running && (now = sw.Elapsed.TotalMilliseconds) < nextFrameMs) Thread.SpinWait(50);
                        if (now - nextFrameMs > 50.0) nextFrameMs = now;
                    }
                }

                double elapsedFps = sw.Elapsed.TotalMilliseconds - fpsStartMs;
                if (elapsedFps >= 500.0)
                {
                    CurrentFps = (int)Math.Round(frames * 1000.0 / elapsedFps);
                    frames = 0;
                    fpsStartMs = sw.Elapsed.TotalMilliseconds;
                }
            }
        }
    }
}
