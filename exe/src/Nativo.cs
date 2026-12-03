using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.Win32.SafeHandles;

public static class DiagSys {
    [DllImport("kernel32.dll")] private static extern uint SetThreadExecutionState(uint esFlags);
    [DllImport("kernel32.dll")] private static extern IntPtr GetStdHandle(int nStdHandle);
    [DllImport("kernel32.dll")] private static extern bool GetConsoleMode(IntPtr h, out uint mode);
    [DllImport("kernel32.dll")] private static extern bool SetConsoleMode(IntPtr h, uint mode);

    public static void ManterAcordado(bool ligado) {
        SetThreadExecutionState(ligado ? 0x80000003u : 0x80000000u);
    }
    [DllImport("kernel32.dll")] private static extern IntPtr GetConsoleWindow();
    [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    public static void OcultarConsole() { try { IntPtr h = GetConsoleWindow(); if (h != IntPtr.Zero) ShowWindow(h, 0); } catch { } }
    private static string _dirDll;
    private static bool _resolver;
    public static void ResolverDe(string dir) {
        _dirDll = dir;
        if (_resolver) return;
        _resolver = true;
        AppDomain.CurrentDomain.AssemblyResolve += (s, e) => {
            try {
                string n = new System.Reflection.AssemblyName(e.Name).Name;
                string p = Path.Combine(_dirDll, n + ".dll");
                if (File.Exists(p)) return System.Reflection.Assembly.LoadFrom(p);
            } catch { }
            return null;
        };
    }
    public static void DesativarQuickEdit() {
        try {
            IntPtr h = GetStdHandle(-10);
            uint modo;
            if (GetConsoleMode(h, out modo)) { modo &= ~0x40u; modo |= 0x80u; SetConsoleMode(h, modo); }
        } catch { }
    }
}

public static class DiagCpu {
    private static volatile bool _run;
    private static List<Thread> _threads = new List<Thread>();
    public static long Errors;
    public static long Iterations;

    public static void Start(int threads) {
        Stop();
        Interlocked.Exchange(ref Errors, 0);
        Interlocked.Exchange(ref Iterations, 0);
        _run = true;
        for (int i = 0; i < threads; i++) {
            Thread t = new Thread(Worker);
            t.IsBackground = true;
            t.Priority = ThreadPriority.BelowNormal;
            t.Start();
            _threads.Add(t);
        }
    }
    public static void Stop() {
        _run = false;
        foreach (Thread t in _threads) { t.Join(5000); }
        _threads.Clear();
    }
    private static double Work(double[] buf) {
        Array.Clear(buf, 0, buf.Length);
        int mask = buf.Length - 1;
        double acc = 0.0;
        for (int i = 1; i < 120000; i++) {
            double x = i * 0.0007;
            acc += Math.Sqrt(x) * Math.Sin(x) + Math.Log(x + 1.0) * Math.Cos(x * 0.5);
            int k = (i * 7919) & mask;
            buf[k] = buf[k] * 0.5 + acc * 1e-6;
        }
        ulong h = 14695981039346656037UL;
        for (uint i = 0; i < 300000; i++) {
            h ^= i;
            h *= 1099511628211UL;
            h = (h << 13) | (h >> 51);
        }
        double s = 0.0;
        for (int i = 0; i < buf.Length; i++) s += buf[i];
        return acc + s + (double)(h & 0xFFFFFUL);
    }
    private static void Worker() {
        double[] buf = new double[32768];
        double reference = Work(buf);
        while (_run) {
            double v = Work(buf);
            if (v != reference) Interlocked.Increment(ref Errors);
            Interlocked.Increment(ref Iterations);
        }
    }
}

public static class DiagMem {
    private static volatile bool _run;
    private static List<Thread> _threads = new List<Thread>();
    private static List<ulong[]> _blocks = new List<ulong[]>();
    private const int BlockLongs = 8 * 1024 * 1024; // 64 MB por bloco
    public static long Errors;
    public static long Passes;
    public static long VerifiedMB;
    public static long AllocatedMB;
    public static string FirstError = "";

    public static long Allocate(long targetMB) {
        Free();
        long got = 0;
        try {
            while (got + 64 <= targetMB) {
                ulong[] b = new ulong[BlockLongs];
                _blocks.Add(b);
                got += 64;
            }
        } catch (OutOfMemoryException) { }
        AllocatedMB = got;
        return got;
    }
    public static void Start(int threads) {
        _run = true;
        Errors = 0; Passes = 0; VerifiedMB = 0; FirstError = "";
        int n = Math.Max(1, Math.Min(threads, _blocks.Count));
        for (int t = 0; t < n; t++) {
            int id = t; int total = n;
            Thread th = new Thread(() => Worker(id, total));
            th.IsBackground = true;
            th.Start();
            _threads.Add(th);
        }
    }
    public static void Stop() {
        _run = false;
        foreach (Thread t in _threads) t.Join(15000);
        _threads.Clear();
    }
    public static void Free() {
        Stop();
        _blocks.Clear();
        AllocatedMB = 0;
        GC.Collect(); GC.WaitForPendingFinalizers(); GC.Collect();
    }
    private static ulong Next(ref ulong s) { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s; }
    private static ulong Value(int pat, ulong idx, ulong seed, ref ulong rng) {
        switch (pat) {
            case 0: return 0x5555555555555555UL;
            case 1: return 0xAAAAAAAAAAAAAAAAUL;
            case 2: return idx ^ seed;
            case 3: return ~(idx ^ seed);
            case 4: return Next(ref rng);
            default:
                ulong bit = 1UL << (int)(idx & 63UL);
                return ((idx & 64UL) == 0UL) ? bit : ~bit;
        }
    }
    private static void Worker(int id, int n) {
        long pass = 0;
        while (_run) {
            for (int pat = 0; pat < 6 && _run; pat++) {
                ulong seed = ((ulong)(pass + 1) * 0x9E3779B97F4A7C15UL) ^ ((ulong)pat << 56);
                for (int b = id; b < _blocks.Count && _run; b += n) {
                    ulong[] a = _blocks[b];
                    ulong baseIdx = (ulong)b * (ulong)BlockLongs;
                    ulong rng = seed ^ baseIdx ^ 0xDEADBEEFUL; if (rng == 0) rng = 1;
                    for (int i = 0; i < a.Length; i++) a[i] = Value(pat, baseIdx + (ulong)i, seed, ref rng);
                }
                for (int b = id; b < _blocks.Count && _run; b += n) {
                    ulong[] a = _blocks[b];
                    ulong baseIdx = (ulong)b * (ulong)BlockLongs;
                    ulong rng = seed ^ baseIdx ^ 0xDEADBEEFUL; if (rng == 0) rng = 1;
                    for (int i = 0; i < a.Length; i++) {
                        ulong e = Value(pat, baseIdx + (ulong)i, seed, ref rng);
                        ulong g = a[i];
                        if (g != e) {
                            long c = Interlocked.Increment(ref Errors);
                            if (c == 1) FirstError = string.Format("bloco {0}, posicao {1}, padrao {2}: esperado 0x{3:X16}, lido 0x{4:X16} (bits trocados 0x{5:X16})", b, i, pat, e, g, e ^ g);
                        }
                    }
                    Interlocked.Add(ref VerifiedMB, 64);
                }
            }
            pass++;
            if (id == 0) Interlocked.Increment(ref Passes);
        }
    }
}

public static class DiagDisk {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool WriteFile(SafeFileHandle h, IntPtr buf, uint n, out uint written, IntPtr ov);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool ReadFile(SafeFileHandle h, IntPtr buf, uint n, out uint read, IntPtr ov);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetFilePointerEx(SafeFileHandle h, long dist, out long novo, uint metodo);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr VirtualAlloc(IntPtr addr, UIntPtr size, uint type, uint protect);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool VirtualFree(IntPtr addr, UIntPtr size, uint type);

    private const uint GENERIC_READ = 0x80000000, GENERIC_WRITE = 0x40000000;
    private const uint CREATE_ALWAYS = 2, OPEN_EXISTING = 3;
    private const uint NO_BUFFERING = 0x20000000, WRITE_THROUGH = 0x80000000, SEQUENTIAL = 0x08000000;
    private const int CH = 4 * 1024 * 1024;

    public static volatile bool Cancel;
    public static volatile bool Done;
    public static volatile bool SetupFailed;
    public static string Etapa = "";
    public static double WriteMBps, ReadMBps;
    public static long Mismatches, IoErrors, DoneMB, TotalMB, WrittenMB;
    public static string Error = "";
    public static bool Do4k;
    public static double R4kMBps, W4kMBps, R4kIops, W4kIops, R4kP99, W4kP99, W4kMax;
    private static Thread _t;

    public static void Start(string path, long totalMB) { Start(path, totalMB, false); }
    public static void Start(string path, long totalMB, bool do4k) {
        Do4k = do4k; R4kMBps = 0; W4kMBps = 0; R4kIops = 0; W4kIops = 0; R4kP99 = 0; W4kP99 = 0; W4kMax = 0;
        Cancel = false; Done = false; SetupFailed = false; Etapa = "Preparando";
        WriteMBps = 0; ReadMBps = 0; Mismatches = 0; IoErrors = 0; DoneMB = 0; WrittenMB = 0;
        TotalMB = (totalMB / 4) * 4; Error = "";
        _t = new Thread(() => Run(path, TotalMB));
        _t.IsBackground = true;
        _t.Start();
    }
    public static void Stop() { Cancel = true; if (_t != null) _t.Join(60000); }

    private static void Teste4k(string path, IntPtr buf, int segundos, bool escrita, out double mbps, out double iops, out double p99, out double max) {
        mbps = 0; iops = 0; p99 = 0; max = 0;
        uint flags = NO_BUFFERING | (escrita ? WRITE_THROUGH : 0u);
        using (SafeFileHandle h = CreateFile(path, escrita ? (GENERIC_READ | GENERIC_WRITE) : GENERIC_READ, 1, IntPtr.Zero, OPEN_EXISTING, flags, IntPtr.Zero)) {
            if (h.IsInvalid) return;
            long blocos = WrittenMB * 256;
            ulong rng = 88172645463325252UL;
            List<double> lat = new List<double>();
            Stopwatch total = Stopwatch.StartNew(), sw = new Stopwatch();
            while (total.Elapsed.TotalSeconds < segundos && !Cancel) {
                rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17;
                long bl = (long)(rng % (ulong)blocos), np;
                SetFilePointerEx(h, bl * 4096, out np, 0);
                uint n; sw.Restart();
                bool ok = escrita ? WriteFile(h, buf, 4096, out n, IntPtr.Zero) : ReadFile(h, buf, 4096, out n, IntPtr.Zero);
                sw.Stop();
                if (!ok) { IoErrors++; Error = "Erro de E/S no teste 4K (Win32 " + Marshal.GetLastWin32Error() + ")"; break; }
                lat.Add(sw.Elapsed.TotalMilliseconds);
            }
            double seg = total.Elapsed.TotalSeconds;
            if (lat.Count == 0 || seg <= 0) return;
            iops = lat.Count / seg; mbps = iops * 4096 / 1048576.0;
            lat.Sort();
            p99 = lat[(int)Math.Min(lat.Count - 1, Math.Floor(lat.Count * 0.99))];
            max = lat[lat.Count - 1];
        }
    }

    private static void MakeChunk(long[] baseData, long[] dst, long chunk) {
        Array.Copy(baseData, dst, baseData.Length);
        for (int i = 0; i < dst.Length; i += 512) dst[i] = chunk * 1000003L + i;
    }

    private static void Run(string path, long totalMB) {
        IntPtr buf = IntPtr.Zero;
        int L = CH / 8;
        long chunks = totalMB / 4;
        long[] baseData = new long[L], exp = new long[L], got = new long[L];
        Random r = new Random(12345);
        byte[] tmp = new byte[8];
        for (int i = 0; i < L; i++) { r.NextBytes(tmp); baseData[i] = BitConverter.ToInt64(tmp, 0); }
        try {
            buf = VirtualAlloc(IntPtr.Zero, (UIntPtr)(uint)CH, 0x3000, 0x04);
            if (buf == IntPtr.Zero) { SetupFailed = true; Error = "VirtualAlloc falhou"; return; }
            Stopwatch sw = new Stopwatch();
            Etapa = "Gravando";
            using (SafeFileHandle hw = CreateFile(path, GENERIC_WRITE, 0, IntPtr.Zero, CREATE_ALWAYS, NO_BUFFERING | WRITE_THROUGH, IntPtr.Zero)) {
                if (hw.IsInvalid) { SetupFailed = true; Error = "Nao foi possivel criar o arquivo de teste (Win32 " + Marshal.GetLastWin32Error() + ")"; return; }
                for (long c = 0; c < chunks && !Cancel; c++) {
                    MakeChunk(baseData, exp, c);
                    Marshal.Copy(exp, 0, buf, L);
                    uint w;
                    sw.Start();
                    bool ok = WriteFile(hw, buf, (uint)CH, out w, IntPtr.Zero);
                    sw.Stop();
                    if (!ok || w != CH) { IoErrors++; Error = "Erro de ESCRITA no bloco " + c + " (Win32 " + Marshal.GetLastWin32Error() + ")"; break; }
                    DoneMB = (c + 1) * 4;
                }
            }
            WrittenMB = DoneMB;
            if (sw.Elapsed.TotalSeconds > 0) WriteMBps = WrittenMB / sw.Elapsed.TotalSeconds;
            if (Cancel || WrittenMB == 0) return;

            Etapa = "Lendo e verificando";
            DoneMB = 0;
            sw.Reset();
            using (SafeFileHandle hr = CreateFile(path, GENERIC_READ, 1, IntPtr.Zero, OPEN_EXISTING, NO_BUFFERING | SEQUENTIAL, IntPtr.Zero)) {
                if (hr.IsInvalid) { SetupFailed = true; Error = "Nao foi possivel abrir o arquivo de teste (Win32 " + Marshal.GetLastWin32Error() + ")"; return; }
                long wchunks = WrittenMB / 4;
                for (long c = 0; c < wchunks && !Cancel; c++) {
                    uint rd;
                    sw.Start();
                    bool ok = ReadFile(hr, buf, (uint)CH, out rd, IntPtr.Zero);
                    sw.Stop();
                    if (!ok || rd != CH) { IoErrors++; Error = "Erro de LEITURA no bloco " + c + " (Win32 " + Marshal.GetLastWin32Error() + ")"; break; }
                    Marshal.Copy(buf, got, 0, L);
                    MakeChunk(baseData, exp, c);
                    for (int i = 0; i < L; i++) {
                        if (got[i] != exp[i]) {
                            Mismatches++;
                            if (Error == "") Error = "Dados CORROMPIDOS no bloco " + c + ", offset " + ((long)i * 8);
                        }
                    }
                    DoneMB = (c + 1) * 4;
                }
            }
            if (sw.Elapsed.TotalSeconds > 0) ReadMBps = DoneMB / sw.Elapsed.TotalSeconds;
            if (Do4k && !Cancel && WrittenMB >= 64 && IoErrors == 0) {
                double m, io, p99, mx;
                Etapa = "4K leitura";
                Teste4k(path, buf, 10, false, out m, out io, out p99, out mx); R4kMBps = m; R4kIops = io; R4kP99 = p99;
                Etapa = "4K escrita";
                Teste4k(path, buf, 10, true, out m, out io, out p99, out mx); W4kMBps = m; W4kIops = io; W4kP99 = p99; W4kMax = mx;
            }
        } catch (Exception ex) {
            SetupFailed = true; Error = ex.Message;
        } finally {
            if (buf != IntPtr.Zero) VirtualFree(buf, UIntPtr.Zero, 0x8000);
            try { File.Delete(path); } catch { }
            Etapa = "Concluido";
            Done = true;
        }
    }
}
public static class DiagLat {
    [DllImport("winmm.dll")] private static extern uint timeBeginPeriod(uint p);
    [DllImport("winmm.dll")] private static extern uint timeEndPeriod(uint p);
    private static volatile bool _run;
    private static Thread _t;
    public static double MaxMs, AvgMs;
    public static long Amostras, Acima2, Acima4, Acima10;
    public static void Start() {
        Stop();
        MaxMs = 0; AvgMs = 0; Amostras = 0; Acima2 = 0; Acima4 = 0; Acima10 = 0;
        _run = true;
        _t = new Thread(Loop); _t.IsBackground = true; _t.Priority = ThreadPriority.Highest; _t.Start();
    }
    public static void Stop() { _run = false; if (_t != null) { _t.Join(3000); _t = null; } }
    private static void Loop() {
        timeBeginPeriod(1);
        try {
            Stopwatch sw = new Stopwatch(); double soma = 0;
            Thread.Sleep(300);
            while (_run) {
                sw.Restart(); Thread.Sleep(1); sw.Stop();
                double o = sw.Elapsed.TotalMilliseconds - 1.0; if (o < 0) o = 0;
                soma += o; Amostras++;
                if (o > MaxMs) MaxMs = o;
                if (o > 2) Acima2++; if (o > 4) Acima4++; if (o > 10) Acima10++;
                AvgMs = soma / Amostras;
            }
        } finally { timeEndPeriod(1); }
    }
}

public static class DiagProc {
    private static Process _p;
    private static List<string> _l = new List<string>();
    private static object _k = new object();
    public static void Start(string exe, string dir) { Start(exe, dir, ""); }
    public static void Start(string exe, string dir, string args) {
        lock (_k) { _l = new List<string>(); }
        ProcessStartInfo psi = new ProcessStartInfo(exe, args);
        psi.UseShellExecute = false; psi.CreateNoWindow = true; psi.WorkingDirectory = dir;
        psi.RedirectStandardOutput = true; psi.RedirectStandardError = true; psi.RedirectStandardInput = true;
        _p = new Process(); _p.StartInfo = psi;
        _p.OutputDataReceived += (s, e) => { if (e.Data != null) lock (_k) { _l.Add(e.Data); } };
        _p.ErrorDataReceived += (s, e) => { if (e.Data != null) lock (_k) { _l.Add(e.Data); } };
        _p.Start(); _p.BeginOutputReadLine(); _p.BeginErrorReadLine();
    }
    public static string[] Lines() { lock (_k) { return _l.ToArray(); } }
    public static void Send(string s) { try { _p.StandardInput.WriteLine(s); _p.StandardInput.Flush(); } catch { } }
    public static bool Exited { get { try { return _p == null || _p.HasExited; } catch { return true; } } }
    public static int Pid { get { try { return (_p != null && !_p.HasExited) ? _p.Id : 0; } catch { return 0; } } }
}
