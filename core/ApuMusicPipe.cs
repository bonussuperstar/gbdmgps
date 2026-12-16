// core/ApuMusicPipe.cs - GbCgbV9Dev
// Servidor no bloquejant de Named Pipe per exportar telemetria musical de l'APU (GBMV v1)
// Codi creat per Gemini
using System;
using System.Globalization;
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Threading;

namespace GbCgbV9Dev
{
    public enum MusicPipeFormat
    {
        Binary = 1,
        JsonLine = 2
    }

    public struct MusicTelemetryFrame
    {
        public uint Frame;
        public uint TimestampMs;
        public byte Nr50;
        public byte Nr51;
        public byte ChMask;

        public float Ch1FreqHz;
        public byte Ch1Vol;
        public byte Ch1Duty;

        public float Ch2FreqHz;
        public byte Ch2Vol;
        public byte Ch2Duty;

        public float Ch3FreqHz;
        public byte Ch3VolShift;

        public float Ch4FreqHz;
        public byte Ch4Vol;
        public byte Ch4Div;
        public byte Ch4Shift;
        public byte Ch4Width7;

        public byte[] WaveRam;   // 16 bytes
        public sbyte[] ScopeCh1; // 16 mostres
        public sbyte[] ScopeCh2; // 16 mostres
        public sbyte[] ScopeCh3; // 16 mostres
        public sbyte[] ScopeCh4; // 16 mostres
    }

    public sealed class ApuMusicPipeServer : IDisposable
    {
        private readonly object pipeLock = new object();
        private readonly string pipeName;
        private volatile MusicPipeFormat format = MusicPipeFormat.Binary;
        private volatile bool running = false;
        private volatile bool disposed = false;

        private Thread workerThread;
        private NamedPipeServerStream currentServer;
        private volatile bool clientConnected = false;
        private volatile bool hasPendingFrame = false;
        private byte[] pendingPayload;
        private long framesPublished = 0;

        public string PipeName { get { return pipeName; } }
        public bool IsRunning { get { return running && !disposed; } }
        public bool IsClientConnected { get { return clientConnected; } }
        public long FramesPublished { get { return Interlocked.Read(ref framesPublished); } }

        public MusicPipeFormat Format
        {
            get { return format; }
            set { format = value; }
        }

        public ApuMusicPipeServer(string name = "GbCgbV9Dev_MusicVis")
        {
            pipeName = string.IsNullOrWhiteSpace(name) ? "GbCgbV9Dev_MusicVis" : name.Trim();
        }

        public void Start()
        {
            if (disposed || running) return;
            running = true;
            workerThread = new Thread(WorkerLoop);
            workerThread.IsBackground = true;
            workerThread.Name = "GbCgbV9Dev_ApuMusicPipe";
            workerThread.Start();
        }

        public void Stop()
        {
            running = false;
            lock (pipeLock)
            {
                CloseServerLocked();
                Monitor.PulseAll(pipeLock);
            }
            if (workerThread != null && workerThread.IsAlive && Thread.CurrentThread != workerThread)
            {
                workerThread.Join(500);
            }
        }

        // No bloquejant: serialitza si hi ha client i sobreescriu l'ultim paquet pendent
        public void PublishFrame(MusicTelemetryFrame frame)
        {
            if (!running || disposed || !clientConnected) return;

            byte[] encoded;
            try
            {
                encoded = (format == MusicPipeFormat.JsonLine) ? EncodeJsonLine(frame) : EncodeBinary(frame);
            }
            catch
            {
                return;
            }

            lock (pipeLock)
            {
                if (!running || disposed) return;
                pendingPayload = encoded;
                hasPendingFrame = true;
                Monitor.Pulse(pipeLock);
            }
        }

        private void WorkerLoop()
        {
            while (running && !disposed)
            {
                NamedPipeServerStream srv = null;
                try
                {
                    srv = new NamedPipeServerStream(
                        pipeName,
                        PipeDirection.Out,
                        1,
                        PipeTransmissionMode.Byte,
                        PipeOptions.Asynchronous);

                    lock (pipeLock)
                    {
                        if (!running || disposed) { srv.Dispose(); return; }
                        currentServer = srv;
                        clientConnected = false;
                    }

                    IAsyncResult waitRes = srv.BeginWaitForConnection(null, null);
                    while (running && !disposed && !waitRes.AsyncWaitHandle.WaitOne(100))
                    {
                    }
                    if (!running || disposed) break;

                    srv.EndWaitForConnection(waitRes);
                    clientConnected = true;

                    while (running && !disposed && srv.IsConnected)
                    {
                        byte[] payload = null;
                        lock (pipeLock)
                        {
                            while (running && !disposed && srv.IsConnected && !hasPendingFrame)
                            {
                                Monitor.Wait(pipeLock, 50);
                            }
                            if (hasPendingFrame && pendingPayload != null)
                            {
                                payload = pendingPayload;
                                pendingPayload = null;
                                hasPendingFrame = false;
                            }
                        }

                        if (payload != null && payload.Length > 0 && srv.IsConnected)
                        {
                            IAsyncResult writeRes = srv.BeginWrite(payload, 0, payload.Length, null, null);
                            // Espera acotada per no quedar penjat si el client mor sobtadament
                            if (!writeRes.AsyncWaitHandle.WaitOne(250))
                            {
                                break;
                            }
                            srv.EndWrite(writeRes);
                            Interlocked.Increment(ref framesPublished);
                        }
                    }
                }
                catch
                {
                    // Desconnexio o error de pipe: torna a escoltar al seguent cicle
                }
                finally
                {
                    clientConnected = false;
                    lock (pipeLock)
                    {
                        if (ReferenceEquals(currentServer, srv)) currentServer = null;
                        CloseServerStream(srv);
                    }
                }
            }
        }

        private void CloseServerLocked()
        {
            clientConnected = false;
            hasPendingFrame = false;
            pendingPayload = null;
            CloseServerStream(currentServer);
            currentServer = null;
        }

        private static void CloseServerStream(NamedPipeServerStream s)
        {
            if (s == null) return;
            try { if (s.IsConnected) s.Disconnect(); } catch { }
            try { s.Dispose(); } catch { }
        }

        private static byte[] EncodeBinary(MusicTelemetryFrame f)
        {
            // Capcalera 12 B + camps escalars 36 B + WaveRam 16 B + 4x16 mostres Scope 64 B = 128 B
            byte[] buf = new byte[128];
            using (MemoryStream ms = new MemoryStream(buf, true))
            using (BinaryWriter w = new BinaryWriter(ms, Encoding.ASCII))
            {
                w.Write((byte)'G'); w.Write((byte)'B'); w.Write((byte)'M'); w.Write((byte)'V');
                w.Write((ushort)1);
                w.Write((ushort)MusicPipeFormat.Binary);
                w.Write(f.Frame);
                w.Write(f.TimestampMs);

                w.Write(f.Nr50);
                w.Write(f.Nr51);
                w.Write(f.ChMask);
                w.Write((byte)0);

                w.Write(f.Ch1FreqHz);
                w.Write(f.Ch2FreqHz);
                w.Write(f.Ch3FreqHz);
                w.Write(f.Ch4FreqHz);

                w.Write(f.Ch1Vol);
                w.Write(f.Ch1Duty);
                w.Write(f.Ch2Vol);
                w.Write(f.Ch2Duty);
                w.Write(f.Ch3VolShift);
                w.Write(f.Ch4Vol);
                w.Write(f.Ch4Div);
                w.Write(f.Ch4Shift);
                w.Write(f.Ch4Width7);
                w.Write((byte)0);
                w.Write((byte)0);
                w.Write((byte)0);

                WriteFixedBytes(w, f.WaveRam, 16);
                WriteFixedSBytes(w, f.ScopeCh1, 16);
                WriteFixedSBytes(w, f.ScopeCh2, 16);
                WriteFixedSBytes(w, f.ScopeCh3, 16);
                WriteFixedSBytes(w, f.ScopeCh4, 16);
                w.Flush();
            }
            return buf;
        }

        private static byte[] EncodeJsonLine(MusicTelemetryFrame f)
        {
            CultureInfo inv = CultureInfo.InvariantCulture;
            StringBuilder waveHex = new StringBuilder(32);
            if (f.WaveRam != null)
            {
                int n = Math.Min(16, f.WaveRam.Length);
                for (int i = 0; i < n; i++) waveHex.Append(f.WaveRam[i].ToString("X2"));
            }
            while (waveHex.Length < 32) waveHex.Append('0');

            string json = string.Format(
                inv,
                "{{\"magic\":\"GBMV\",\"v\":1,\"frame\":{0},\"tMs\":{1},\"nr50\":{2},\"nr51\":{3},\"chMask\":{4}," +
                "\"ch1\":{{\"hz\":{5:0.##},\"vol\":{6},\"duty\":{7}}}," +
                "\"ch2\":{{\"hz\":{8:0.##},\"vol\":{9},\"duty\":{10}}}," +
                "\"ch3\":{{\"hz\":{11:0.##},\"volShift\":{12}}}," +
                "\"ch4\":{{\"hz\":{13:0.##},\"vol\":{14},\"width7\":{15}}}," +
                "\"wave\":\"{16}\"}}\n",
                f.Frame, f.TimestampMs, f.Nr50, f.Nr51, f.ChMask,
                f.Ch1FreqHz, f.Ch1Vol, f.Ch1Duty,
                f.Ch2FreqHz, f.Ch2Vol, f.Ch2Duty,
                f.Ch3FreqHz, f.Ch3VolShift,
                f.Ch4FreqHz, f.Ch4Vol, f.Ch4Width7,
                waveHex.ToString());

            return Encoding.UTF8.GetBytes(json);
        }

        private static void WriteFixedBytes(BinaryWriter w, byte[] src, int len)
        {
            for (int i = 0; i < len; i++)
                w.Write((src != null && i < src.Length) ? src[i] : (byte)0);
        }

        private static void WriteFixedSBytes(BinaryWriter w, sbyte[] src, int len)
        {
            for (int i = 0; i < len; i++)
                w.Write((src != null && i < src.Length) ? src[i] : (sbyte)0);
        }

        public void Dispose()
        {
            if (disposed) return;
            disposed = true;
            Stop();
        }
    }
}