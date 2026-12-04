#Requires -Version 5.1
<#
.SYNOPSIS
    DiagPC - Diagnóstico e teste de estresse de hardware para Windows 10/11.

.DESCRIPTION
    Roda por 10-30 minutos (ou o tempo que você escolher) e entrega um relatório com
    os problemas encontrados:
      - Temperaturas de CPU / GPU / SSD em repouso e sob carga (LibreHardwareMonitor)
      - Estresse de CPU com verificação de cálculo (detecta instabilidade, estilo Prime95)
      - Teste de memória RAM (padrões de bits, detecta pente com defeito)
      - Teste de SSD/HD (gravação + leitura sem cache, verifica integridade e velocidade)
      - Estresse de placa de vídeo (WebGL em tela cheia, detecta travamento do driver)
      - Teste combinado CPU+GPU (fonte, energia)
      - Saúde dos discos em % (estilo HD Sentinel), desgaste, setores ruins
      - Análise dos logs do Windows: desligamentos inesperados, tela azul (com o código),
        erros de hardware WHEA, erros de disco, driver de vídeo reiniciando, travamentos
      - Bateria (notebook), drivers com erro, pouca RAM, disco cheio, Windows em HD
    Se o PC desligar no meio do teste, rode o DiagPC de novo: ele detecta e informa
    em que etapa e com qual temperatura o PC desligou.

.EXAMPLE
    Clique duas vezes em Iniciar-DiagPC.bat
.EXAMPLE
    .\DiagPC.ps1 -Modo Completo
    .\DiagPC.ps1 -Modo Personalizado -Minutos 60 -SemGPU
#>
[CmdletBinding()]
param(
    [ValidateSet('Rapido', 'Completo', 'Diagnostico', 'Personalizado', 'PlacaVideo', 'Vigia', 'Uso')]
    [string]$Modo,
    [ValidateRange(2, 1440)]
    [int]$Minutos,
    [switch]$SemCPU,
    [switch]$SemRAM,
    [switch]$SemDisco,
    [switch]$SemGPU,
    [switch]$SemVRAM,
    [ValidateSet('Vram', 'Gradual', 'Completo')]
    [string]$TesteGPU = 'Completo',
    [string[]]$Extras,
    [ValidateRange(1, 365)]
    [int]$DiasLogs = 30,
    [switch]$NaoAbrir,
    [switch]$Console
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$VersaoDiag = '2.0.4'

# ---------------------------------------------------------------------------
#  Administrador
# ---------------------------------------------------------------------------
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'O DiagPC precisa de permissão de administrador. Solicitando...' -ForegroundColor Yellow
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    foreach ($k in $PSBoundParameters.Keys) {
        $v = $PSBoundParameters[$k]
        if ($v -is [switch]) { if ($v.IsPresent) { $argList += "-$k" } }
        else { $argList += "-$k"; $argList += "$v" }
    }
    try { Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $argList }
    catch { Write-Host 'Não foi possível obter permissão de administrador.' -ForegroundColor Red; Read-Host 'ENTER para sair' | Out-Null }
    exit
}

try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
try { $Host.UI.RawUI.WindowTitle = "DiagPC $VersaoDiag - Diagnóstico de hardware" } catch {}

# ---------------------------------------------------------------------------
#  Pastas
# ---------------------------------------------------------------------------
$Base = $PSScriptRoot
if (-not $Base) { $Base = (Get-Location).Path }
$ToolsDir = Join-Path $Base 'ferramentas'
$RelRoot = Join-Path $Base 'Relatorios'
try {
    New-Item -ItemType Directory -Path $ToolsDir, $RelRoot -Force -ErrorAction Stop | Out-Null
    $teste = Join-Path $RelRoot '.teste'
    Set-Content -Path $teste -Value 'x' -ErrorAction Stop; Remove-Item $teste -Force
} catch {
    $RelRoot = Join-Path ([Environment]::GetFolderPath('Desktop')) 'DiagPC-Relatorios'
    $ToolsDir = Join-Path $env:LOCALAPPDATA 'DiagPC\ferramentas'
    New-Item -ItemType Directory -Path $ToolsDir, $RelRoot -Force | Out-Null
}
$ArqEstado = Join-Path $RelRoot '.estado.json'
$script:ParamsOriginais = @{} + $PSBoundParameters
$script:Gui = $false

$RepoRaw = 'https://raw.githubusercontent.com/theamerico-hub/Diagpc/main'
$LhmVersao = '0.9.6'
$LhmUrl = 'https://github.com/LibreHardwareMonitor/LibreHardwareMonitor/releases/download/v0.9.6/LibreHardwareMonitor.zip'
$PawnUrl = 'https://github.com/namazso/PawnIO.Setup/releases/download/2.1.0/PawnIO_setup.exe'

# Limites de temperatura (°C)
$LIM = @{
    CpuAtencao = 85; CpuCritico = 95
    CpuRepousoAtencao = 65; CpuRepousoCritico = 80
    GpuAtencao = 83; GpuCritico = 90
    HotspotAtencao = 95; HotspotCritico = 105
    DiscoAtencao = 65; DiscoCritico = 75
    EmergCpu = 102; EmergGpu = 97
}

# ---------------------------------------------------------------------------
#  Código nativo (C#): estresse de CPU, teste de RAM, teste de disco
# ---------------------------------------------------------------------------
$CodigoCSharp = @'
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

public static class DiagUso {
    // Detector de congelamento: um relógio que deveria bater a cada 100 ms. Cada atraso >= 1,5 s vira "ticks|ms" na fila.
    public static System.Collections.Concurrent.ConcurrentQueue<string> Gaps = new System.Collections.Concurrent.ConcurrentQueue<string>();
    static volatile bool _cong, _esc;
    static Thread _tc, _te;
    public static void StartCongelamento() {
        _cong = true;
        _tc = new Thread(() => {
            Stopwatch sw = Stopwatch.StartNew(); long ant = sw.ElapsedMilliseconds;
            while (_cong) {
                Thread.Sleep(100);
                long agora = sw.ElapsedMilliseconds, gap = agora - ant - 100; ant = agora;
                if (gap >= 1500) Gaps.Enqueue(DateTime.Now.AddMilliseconds(-gap).Ticks + "|" + gap);
            }
        });
        _tc.IsBackground = true; _tc.Priority = ThreadPriority.Highest; _tc.Start();
    }
    public static void StopCongelamento() { _cong = false; }
    // Cena "Escritório": compactar, copiar arquivos e picos curtos em 1-2 núcleos
    public static void StartEscritorio() {
        _esc = true;
        _te = new Thread(() => {
            Random r = new Random();
            string pasta = Path.Combine(Path.GetTempPath(), "diagpc_uso");
            try { Directory.CreateDirectory(pasta); } catch { }
            byte[] bloco = new byte[4 << 20];
            while (_esc) {
                try {
                    int op = r.Next(3);
                    if (op == 0) {
                        for (int i = 0; i < bloco.Length; i++) bloco[i] = (byte)(r.Next(16) + (i % 64 == 0 ? r.Next(200) : 0));
                        using (MemoryStream m = new MemoryStream())
                            for (int k = 0; k < 8 && _esc; k++) using (System.IO.Compression.DeflateStream d = new System.IO.Compression.DeflateStream(m, System.IO.Compression.CompressionMode.Compress, true)) d.Write(bloco, 0, bloco.Length);
                    } else if (op == 1) {
                        string a = Path.Combine(pasta, "origem.bin"), c = Path.Combine(pasta, "copia.bin");
                        r.NextBytes(bloco);
                        using (FileStream f = new FileStream(a, FileMode.Create)) for (int k = 0; k < 48 && _esc; k++) f.Write(bloco, 0, bloco.Length);
                        File.Copy(a, c, true); File.Delete(a); File.Delete(c);
                    } else {
                        int n = 1 + r.Next(2); DateTime fim = DateTime.Now.AddSeconds(3 + r.Next(8));
                        Thread[] ts = new Thread[n];
                        for (int i = 0; i < n; i++) { ts[i] = new Thread(() => { double x = 1; while (DateTime.Now < fim && _esc) for (int j = 0; j < 100000; j++) x = Math.Sqrt(x * 1.000001 + j); }); ts[i].IsBackground = true; ts[i].Start(); }
                        foreach (Thread t in ts) t.Join();
                    }
                } catch { }
                int esp = 10 + r.Next(30);
                for (int s = 0; s < esp && _esc; s++) Thread.Sleep(100);
            }
            try { Directory.Delete(pasta, true); } catch { }
        });
        _te.IsBackground = true; _te.Start();
    }
    public static void StopEscritorio() { _esc = false; if (_te != null) try { _te.Join(15000); } catch { } }
}
'@

if (-not ('DiagUso' -as [type])) {
    try { Add-Type -TypeDefinition $CodigoCSharp -Language CSharp -ErrorAction Stop }
    catch {
        Write-Host "Erro ao compilar o módulo de testes: $($_.Exception.Message)" -ForegroundColor Red
        Read-Host 'ENTER para sair' | Out-Null
        exit 1
    }
}

# ---------------------------------------------------------------------------
#  Página de estresse da GPU (WebGL)
# ---------------------------------------------------------------------------
$GpuHtml = @'
<!DOCTYPE html><html><head><meta charset="utf-8"><title>DiagPC GPU iniciando</title>
<style>html,body{margin:0;height:100%;background:#000;overflow:hidden;cursor:none}
canvas{width:100vw;height:100vh;display:block}
#o{position:fixed;top:14px;left:14px;color:#fff;font:16px "Segoe UI",Arial,sans-serif;background:rgba(0,0,0,.65);padding:10px 14px;border-radius:8px}</style></head>
<body><canvas id="c"></canvas><div id="o">DiagPC - teste de placa de vídeo</div>
<script>
var q=new URLSearchParams(location.search),dur=+(q.get('s')||300),t0=performance.now();
var c=document.getElementById('c'),o=document.getElementById('o'),lost=false;
function fmt(s){s=Math.max(0,Math.round(s));return Math.floor(s/60)+':'+('0'+(s%60)).slice(-2);}
function fail(m){lost=true;document.title='DiagPC GPU FALHA '+m;o.style.background='#b00000';o.textContent='FALHA NA PLACA DE VIDEO: '+m;}
var gl=c.getContext('webgl',{antialias:false,powerPreference:'high-performance',preserveDrawingBuffer:false})||c.getContext('experimental-webgl');
if(!gl){fail('WebGL indisponivel (driver de video?)');}else{
 var vs='attribute vec2 p;void main(){gl_Position=vec4(p,0.0,1.0);}';
 var fs='precision highp float;uniform vec2 R;uniform float T;uniform float N;'+
 'void main(){vec2 uv=(gl_FragCoord.xy*2.0-R)/R.y;vec3 col=vec3(0.0);'+
 'for(int i=0;i<2000;i++){float f=float(i);if(f>=N)break;'+
 'vec2 p=uv*(1.0+0.15*sin(T*0.3+f*0.01));p+=vec2(sin(T*0.5+f*0.37),cos(T*0.4+f*0.23))*0.6;'+
 'float d=abs(length(p)-0.25-0.2*sin(f*0.11+T));'+
 'col+=(0.5+0.5*cos(vec3(0.0,2.0,4.0)+f*0.05+T))*0.0015/(d+0.002);}'+
 'col*=48.0/max(N,48.0);col=col/(1.0+col);gl_FragColor=vec4(col,1.0);}';
 function sh(t,s){var x=gl.createShader(t);gl.shaderSource(x,s);gl.compileShader(x);if(!gl.getShaderParameter(x,gl.COMPILE_STATUS))fail('shader: '+gl.getShaderInfoLog(x));return x;}
 var pr=gl.createProgram();gl.attachShader(pr,sh(gl.VERTEX_SHADER,vs));gl.attachShader(pr,sh(gl.FRAGMENT_SHADER,fs));gl.linkProgram(pr);gl.useProgram(pr);
 var b=gl.createBuffer();gl.bindBuffer(gl.ARRAY_BUFFER,b);
 gl.bufferData(gl.ARRAY_BUFFER,new Float32Array([-1,-1,1,-1,-1,1,-1,1,1,-1,1,1]),gl.STATIC_DRAW);
 var lp=gl.getAttribLocation(pr,'p');gl.enableVertexAttribArray(lp);gl.vertexAttribPointer(lp,2,gl.FLOAT,false,0,0);
 var uR=gl.getUniformLocation(pr,'R'),uT=gl.getUniformLocation(pr,'T'),uN=gl.getUniformLocation(pr,'N');
 c.addEventListener('webglcontextlost',function(e){e.preventDefault();fail('contexto WebGL perdido - driver/GPU travou ou reiniciou');},false);
 var n=32,frames=0,last=performance.now(),fps=0,W=0,H=0;
 function resize(){var d=window.devicePixelRatio||1,w=Math.floor(innerWidth*d),h=Math.floor(innerHeight*d);if(w!==W||h!==H){W=w;H=h;c.width=w;c.height=h;gl.viewport(0,0,w,h);}}
 function frame(now){if(lost)return;resize();
  gl.uniform2f(uR,W,H);gl.uniform1f(uT,(now-t0)/1000);gl.uniform1f(uN,n);gl.drawArrays(gl.TRIANGLES,0,6);
  frames++;
  if(now-last>=1000){fps=frames*1000/(now-last);frames=0;last=now;
   if(fps>40&&n<2000)n=Math.min(2000,Math.ceil(n*1.3));else if(fps<22&&n>8)n=Math.max(8,Math.floor(n*0.8));
   var rest=dur-(now-t0)/1000;
   document.title='DiagPC GPU fps='+fps.toFixed(0)+' carga='+n;
   o.textContent='DiagPC - teste de placa de video | '+fps.toFixed(0)+' FPS | carga '+n+' | restante '+fmt(rest)+' | Alt+Tab mostra o console';}
  requestAnimationFrame(frame);}
 requestAnimationFrame(frame);}
</script></body></html>
'@

# ---------------------------------------------------------------------------
#  Página das cenas do modo "Simular uso" (navegação, vídeo, jogo leve, picos)
# ---------------------------------------------------------------------------
$UsoHtml = @'
<!DOCTYPE html>
<html lang="pt-BR"><head><meta charset="utf-8"><title>DiagPC Uso</title>
<style>
*{box-sizing:border-box}html,body{margin:0;height:100%;background:#101318;color:#e6e9ef;font-family:"Segoe UI",Arial,sans-serif;overflow:hidden}
#barra{position:fixed;top:0;left:0;right:0;height:38px;background:#171b22;display:flex;align-items:center;gap:12px;padding:0 16px;font-size:13px;z-index:5;border-bottom:1px solid #262c36}
#barra b{color:#7aa2ff}#barra span{color:#8b94a3}
#pag{position:absolute;top:38px;left:0;right:0;bottom:0;overflow-y:auto;padding:24px 8%}
.card{background:#1a1f27;border-radius:12px;padding:18px;margin:0 0 18px;display:flex;gap:18px;align-items:center;box-shadow:0 2px 6px rgba(0,0,0,.3);animation:ent .6s ease}
.card canvas{border-radius:8px;flex:none}
.card h3{margin:0 0 6px;font-size:18px}.card p{margin:0;color:#aab2bf;line-height:1.5;font-size:14px}
@keyframes ent{from{opacity:0;transform:translateY(20px)}to{opacity:1;transform:none}}
.giro{width:46px;height:46px;border-radius:50%;border:5px solid #2a3140;border-top-color:#4f7cff;animation:g 1s linear infinite;flex:none}
@keyframes g{to{transform:rotate(360deg)}}
video,#gl{position:absolute;top:38px;left:0;width:100%;height:calc(100% - 38px);object-fit:contain;background:#000;display:none}
</style></head><body>
<div id="barra"><b>DiagPC</b><span id="cena">simulando uso</span><span id="info"></span></div>
<div id="pag"></div>
<video id="vid" src="uso.mp4" muted loop playsinline></video>
<canvas id="gl"></canvas>
<script>
var q={};location.search.substring(1).split('&').forEach(function(p){var k=p.split('=');q[k[0]]=decodeURIComponent(k[1]||'')});
var cena=q.cena||'nav',nomes={nav:'Navegação',video:'Vídeo',jogo:'Jogo leve',picos:'Picos'};
var lost=false,fps=0,fr=0,t0=performance.now(),extra='';
document.getElementById('cena').textContent='Simulando uso: '+(nomes[cena]||cena);
function titulo(){if(!lost)document.title='DiagPC Uso cena='+cena+' fps='+fps.toFixed(0)+extra;}
function fail(m){lost=true;document.title='DiagPC Uso FALHA '+m;document.getElementById('info').textContent='FALHA: '+m;}
function conta(){fr++;var n=performance.now();if(n-t0>=1000){fps=fr*1000/(n-t0);fr=0;t0=n;titulo();}}
var pal=['Notícias','Receitas','Esportes','Tecnologia','Viagens','Música','Ciência','Economia','Cinema','Games'];
var txt='Lorem ipsum dolor sit amet, consectetur adipiscing elit. Integer posuere erat a ante venenatis dapibus posuere velit aliquet. Donec ullamcorper nulla non metus auctor fringilla. Maecenas faucibus mollis interdum. Cras mattis consectetur purus sit amet fermentum. ';
function imagem(c){var x=c.getContext('2d'),w=c.width,h=c.height,g=x.createLinearGradient(0,0,w,h);
 g.addColorStop(0,'hsl('+(Math.random()*360|0)+',60%,45%)');g.addColorStop(1,'hsl('+(Math.random()*360|0)+',60%,25%)');x.fillStyle=g;x.fillRect(0,0,w,h);
 for(var i=0;i<400;i++){x.fillStyle='hsla('+(Math.random()*360|0)+',70%,60%,.25)';x.beginPath();x.arc(Math.random()*w,Math.random()*h,Math.random()*30,0,7);x.fill();}}
function novaPagina(){var p=document.getElementById('pag');p.innerHTML='';p.scrollTop=0;
 for(var i=0;i<14;i++){var d=document.createElement('div');d.className='card';var c=document.createElement('canvas');c.width=360;c.height=200;imagem(c);
  var t=document.createElement('div');t.innerHTML='<h3>'+pal[Math.random()*pal.length|0]+': artigo '+(Math.random()*9000+1000|0)+'</h3><p>'+txt.repeat(1+(Math.random()*3|0))+'</p>';
  d.appendChild(c);d.appendChild(t);if(i%5==2){var s=document.createElement('div');s.className='giro';d.appendChild(s);}p.appendChild(d);}
 var arr=[];for(var k=0;k<200000;k++)arr.push({id:k,v:Math.random()});arr.sort(function(a,b){return a.v-b.v});}
function nav(){novaPagina();var p=document.getElementById('pag'),v=0;setInterval(novaPagina,12000);
 (function rola(){v+=0.06;p.scrollTop+=Math.max(0,Math.sin(v))*6;conta();requestAnimationFrame(rola)})();}
function video(){var v=document.getElementById('vid');v.style.display='block';v.play().catch(function(e){fail('video '+e.message)});
 v.addEventListener('error',function(){fail('video nao reproduz')});
 (function f(){conta();if(v.getVideoPlaybackQuality){var qq=v.getVideoPlaybackQuality();extra=' perdidos='+qq.droppedVideoFrames;}requestAnimationFrame(f)})();}
var FS='precision highp float;uniform float t;uniform vec2 r;uniform float pes;'+
'void main(){vec2 p=(gl_FragCoord.xy*2.0-r)/r.y;vec3 c=vec3(0);float n=pes;'+
'for(float i=0.0;i<160.0;i++){if(i>=n)break;vec2 q=p+vec2(sin(t*.7+i*.37),cos(t*.5+i*.21))*.6;float d=length(q);c+=vec3(.5+.5*sin(i*.1+t),.5+.5*sin(i*.13+1.),.5+.5*sin(i*.17+2.))*.004/(d*d+.002);}'+
'gl_FragColor=vec4(1.0-exp(-c),1.0);}';
function gl3d(){var c=document.getElementById('gl');c.style.display='block';var g=c.getContext('webgl',{powerPreference:'high-performance'});
 if(!g){fail('sem WebGL');return;}
 c.addEventListener('webglcontextlost',function(e){e.preventDefault();fail('contexto WebGL perdido (driver de video reiniciou)')});
 function sh(tp,s){var o=g.createShader(tp);g.shaderSource(o,s);g.compileShader(o);return o}
 var pr=g.createProgram();g.attachShader(pr,sh(g.VERTEX_SHADER,'attribute vec2 a;void main(){gl_Position=vec4(a,0,1);}'));g.attachShader(pr,sh(g.FRAGMENT_SHADER,FS));g.linkProgram(pr);g.useProgram(pr);
 var b=g.createBuffer();g.bindBuffer(g.ARRAY_BUFFER,b);g.bufferData(g.ARRAY_BUFFER,new Float32Array([-1,-1,3,-1,-1,3]),g.STATIC_DRAW);
 var a=g.getAttribLocation(pr,'a');g.enableVertexAttribArray(a);g.vertexAttribPointer(a,2,g.FLOAT,false,0,0);
 var ut=g.getUniformLocation(pr,'t'),ur=g.getUniformLocation(pr,'r'),up=g.getUniformLocation(pr,'pes'),ini=performance.now();
 (function f(){if(lost)return;var w=c.clientWidth,h=c.clientHeight;if(c.width!=w||c.height!=h){c.width=w;c.height=h;}
  var s=(performance.now()-ini)/1000,peso=40;
  if(cena=='picos'){var ciclo=s%60;peso=ciclo<20?160:8;extra=ciclo<20?' fase=pico':' fase=calmo';}
  g.viewport(0,0,w,h);g.uniform1f(ut,s);g.uniform2f(ur,w,h);g.uniform1f(up,peso);g.drawArrays(g.TRIANGLES,0,3);conta();requestAnimationFrame(f)})();}
if(cena=='nav')nav();else if(cena=='video')video();else gl3d();
titulo();
</script></body></html>
'@

$VramHtml = @'
<!DOCTYPE html><html><head><meta charset="utf-8"><title>DiagPC VRAM iniciando</title>
<style>html,body{margin:0;height:100%;background:#0b0d10;overflow:hidden;cursor:none;font-family:"Segoe UI",Arial,sans-serif;color:#e6e9ee}
#c{position:fixed;left:0;top:0;width:8px;height:8px}
#box{position:fixed;top:50%;left:50%;transform:translate(-50%,-50%);text-align:center;width:80%}
#t{font-size:30px;font-weight:600;margin-bottom:14px}#o{font-size:18px;color:#aab2bd;white-space:pre-line}
#bar{height:10px;background:#22262d;border-radius:5px;margin-top:22px;overflow:hidden}#bar div{height:100%;width:0;background:#2f6fdb}</style></head>
<body><canvas id="c"></canvas><div id="box"><div id="t">DiagPC - teste da memória de vídeo (VRAM)</div><div id="o">Iniciando...</div><div id="bar"><div id="b"></div></div></div>
<script>
var q=new URLSearchParams(location.search),dur=+(q.get('s')||300),alvoMB=+(q.get('mb')||1024),t0=performance.now(),gradual=q.get('gradual')==='1';
var c=document.getElementById('c'),o=document.getElementById('o'),bar=document.getElementById('b'),T=document.getElementById('t');
var gl=null,pr=null,uT,uS,uP,uW,W=4096,texs=[],fbs=[],buf=null,u32=null,maxTex=0,limite=null;
var estado='iniciando',passada=0,erros=0,primeiro='',verifMB=0,idx=0,fase='escrita';
function fmt(s){s=Math.max(0,Math.round(s));return Math.floor(s/60)+':'+('0'+(s%60)).slice(-2);}
function mbAloc(){return Math.round(texs.length*W*W*4/1048576);}
function info(){return 'mb='+mbAloc()+' alvo='+alvoMB+' passada='+passada+' erros='+erros+' verificado='+Math.round(verifMB);}
function titulo(st){document.title='DiagPC VRAM '+st+' '+info();}
function fail(m){estado='falha';titulo('FALHA '+m);T.textContent='FALHA NA MEMÓRIA DE VÍDEO';T.style.color='#ff6b6b';o.textContent=m;}
function hex(v){return '0x'+('00000000'+(v>>>0).toString(16).toUpperCase()).slice(-8);}
function fm(h){h^=h>>>16;h=Math.imul(h,0x85ebca6b);h^=h>>>13;h=Math.imul(h,0xc2b2ae35);h^=h>>>16;return h>>>0;}
function seedDe(p){return Math.imul(p+1,0x9E3779B1)>>>0;}
var VS='#version 300 es\nvoid main(){vec2 p=vec2(float((gl_VertexID<<1)&2),float(gl_VertexID&2));gl_Position=vec4(p*2.0-1.0,0.0,1.0);}';
var FS='#version 300 es\nprecision highp float;precision highp int;\nuniform uint uT;uniform uint uS;uniform uint uP;uniform uint uW;out vec4 o;\n'+
'uint fm(uint h){h^=h>>16u;h*=0x85ebca6bu;h^=h>>13u;h*=0xc2b2ae35u;h^=h>>16u;return h;}\n'+
'void main(){uvec2 p=uvec2(gl_FragCoord.xy);uint i=p.y*uW+p.x;uint tx=uT*0x9E3779B9u;uint v;\n'+
'if(uP==0u)v=fm(i^tx^uS);else if(uP==1u)v=~fm(i^tx^uS);\n'+
'else if(uP==2u)v=(((i&1u)==0u)?0x55555555u:0xAAAAAAAAu)^(((uS&1u)!=0u)?0xFFFFFFFFu:0u);\n'+
'else v=1u<<((i+uS)&31u);\n'+
'o=vec4(float(v&255u),float((v>>8u)&255u),float((v>>16u)&255u),float(v>>24u))/255.0;}';
function sh(t,s){var x=gl.createShader(t);gl.shaderSource(x,s);gl.compileShader(x);if(!gl.getShaderParameter(x,gl.COMPILE_STATUS))throw new Error('shader: '+gl.getShaderInfoLog(x));return x;}
function escrever(ti,fb,pat,seed){gl.bindFramebuffer(gl.FRAMEBUFFER,fb);gl.viewport(0,0,W,W);gl.useProgram(pr);
 gl.uniform1ui(uT,ti);gl.uniform1ui(uS,seed);gl.uniform1ui(uP,pat);gl.uniform1ui(uW,W);gl.drawArrays(gl.TRIANGLES,0,3);}
function init(){
 try{
  gl=c.getContext('webgl2',{antialias:false,depth:false,stencil:false,alpha:true,powerPreference:'high-performance',preserveDrawingBuffer:false});
  if(!gl){document.title='DiagPC VRAM SEMWEBGL2';o.textContent='WebGL2 indisponível neste navegador/driver.';estado='falha';return;}
  gl.disable(gl.DITHER);gl.disable(gl.BLEND);
  W=Math.min(4096,gl.getParameter(gl.MAX_TEXTURE_SIZE));
  pr=gl.createProgram();gl.attachShader(pr,sh(gl.VERTEX_SHADER,VS));gl.attachShader(pr,sh(gl.FRAGMENT_SHADER,FS));gl.linkProgram(pr);
  if(!gl.getProgramParameter(pr,gl.LINK_STATUS))throw new Error('link: '+gl.getProgramInfoLog(pr));
  gl.bindVertexArray(gl.createVertexArray());
  uT=gl.getUniformLocation(pr,'uT');uS=gl.getUniformLocation(pr,'uS');uP=gl.getUniformLocation(pr,'uP');uW=gl.getUniformLocation(pr,'uW');
  if(!buf){buf=new Uint8Array(W*W*4);u32=new Uint32Array(buf.buffer);}
  texs=[];fbs=[];
  maxTex=(limite!==null)?limite:Math.max(1,Math.floor(alvoMB/(W*W*4/1048576)));
  estado='alocando';setTimeout(alocar,0);
 }catch(e){fail(e.message);}
}
function alocar(){
 if(estado!=='alocando')return;
 var ini=performance.now();
 while(texs.length<maxTex&&performance.now()-ini<60){
  var t=gl.createTexture();gl.bindTexture(gl.TEXTURE_2D,t);gl.texStorage2D(gl.TEXTURE_2D,1,gl.RGBA8,W,W);
  if(gl.getError()!==gl.NO_ERROR){gl.deleteTexture(t);maxTex=texs.length;break;}
  var f=gl.createFramebuffer();gl.bindFramebuffer(gl.FRAMEBUFFER,f);gl.framebufferTexture2D(gl.FRAMEBUFFER,gl.COLOR_ATTACHMENT0,gl.TEXTURE_2D,t,0);
  if(gl.checkFramebufferStatus(gl.FRAMEBUFFER)!==gl.FRAMEBUFFER_COMPLETE){gl.deleteFramebuffer(f);gl.deleteTexture(t);maxTex=texs.length;break;}
  escrever(texs.length,f,0,gradual?seedDe(0):12345);gl.finish();
  if(gl.getError()===gl.OUT_OF_MEMORY){gl.deleteFramebuffer(f);gl.deleteTexture(t);maxTex=texs.length;break;}
  texs.push(t);fbs.push(f);
  if(gradual){verificar(texs.length-1);break;}
 }
 titulo(gradual?'gradual':'alocando');o.textContent=(gradual?'VRAM gradual: ':'Reservando memória de vídeo: ')+mbAloc()+' de '+alvoMB+' MB'+(gradual?(erros?'  |  ERROS: '+erros:'  |  sem erros até aqui'):'');bar.style.width=Math.min(100,texs.length/Math.max(1,maxTex)*100)+'%';
 if(estado!=='alocando')return;
 if(texs.length<maxTex){setTimeout(alocar,gradual?700:0);return;}
 if(!texs.length){fail('não foi possível reservar memória de vídeo');return;}
 estado='testando';fase=gradual?'verificacao':'escrita';idx=0;setTimeout(ciclo,0);
}
function verificar(ti){
 gl.bindFramebuffer(gl.FRAMEBUFFER,fbs[ti]);gl.readPixels(0,0,W,W,gl.RGBA,gl.UNSIGNED_BYTE,buf);
 var pat=passada%4,seed=seedDe(passada),tx=Math.imul(ti,0x9E3779B9)>>>0,n=W*W,e,err=0,i,v;
 if(pat===0){for(i=0;i<n;i++){e=fm(i^tx^seed);if(u32[i]!==e){err++;if(!primeiro)primeiro='bloco '+ti+' pos '+i+' esperado '+hex(e)+' lido '+hex(u32[i]);}}}
 else if(pat===1){for(i=0;i<n;i++){e=(~fm(i^tx^seed))>>>0;if(u32[i]!==e){err++;if(!primeiro)primeiro='bloco '+ti+' pos '+i+' esperado '+hex(e)+' lido '+hex(u32[i]);}}}
 else if(pat===2){var a=(seed&1)?0xAAAAAAAA:0x55555555,b=(seed&1)?0x55555555:0xAAAAAAAA;for(i=0;i<n;i++){e=(i&1)?b:a;if(u32[i]!==e){err++;if(!primeiro)primeiro='bloco '+ti+' pos '+i+' esperado '+hex(e)+' lido '+hex(u32[i]);}}}
 else{for(i=0;i<n;i++){e=(1<<((i+seed)&31))>>>0;if(u32[i]!==e){err++;if(!primeiro)primeiro='bloco '+ti+' pos '+i+' esperado '+hex(e)+' lido '+hex(u32[i]);}}}
 erros+=err;verifMB+=W*W*4/1048576;
}
function ciclo(){
 if(estado!=='testando')return;
 var ini=performance.now();
 try{
  if(fase==='escrita'){
   while(idx<texs.length&&performance.now()-ini<40){escrever(idx,fbs[idx],passada%4,seedDe(passada));idx++;}
   if(idx>=texs.length){gl.finish();fase='verificacao';idx=0;}
  }else{
   verificar(idx);idx++;
   if(idx>=texs.length){passada++;fase='escrita';idx=0;}
  }
  if(gl.isContextLost()){fail('contexto WebGL perdido durante o teste (driver/VRAM travou)');return;}
 }catch(e){fail(e.message);return;}
 var rest=dur-(performance.now()-t0)/1000,prog=(fase==='escrita'?idx/texs.length*0.2:0.2+idx/texs.length*0.8);
 titulo(erros?'ERROS':'testando');
 bar.style.width=Math.round(prog*100)+'%';bar.style.background=erros?'#c62828':'#2f6fdb';
 o.textContent='Memória testada: '+mbAloc()+' MB   |   passada '+(passada+1)+' ('+(fase==='escrita'?'gravando':'verificando')+')\n'+
  (erros?('ERROS ENCONTRADOS: '+erros+'\n'+primeiro):'Erros: 0')+'\nRestante: '+fmt(rest)+'   (Alt+Tab mostra o DiagPC)';
 setTimeout(ciclo,0);
}
c.addEventListener('webglcontextlost',function(e){e.preventDefault();
 if(estado==='alocando'||estado==='iniciando'){limite=Math.max(1,Math.floor(texs.length*0.7));estado='recuperando';titulo('recuperando');o.textContent='Limite de memória do navegador atingido, ajustando...';}
 else if(estado!=='falha'){fail('contexto WebGL perdido durante o teste (driver/VRAM travou)');}},false);
c.addEventListener('webglcontextrestored',function(){if(estado==='recuperando')init();},false);
init();
</script></body></html>
'@

# ---------------------------------------------------------------------------
#  Estado global
# ---------------------------------------------------------------------------
$script:Achados = New-Object System.Collections.Generic.List[object]
$script:Amostras = New-Object System.Collections.Generic.List[object]
$script:Fases = New-Object System.Collections.Generic.List[object]
$script:Eventos = New-Object System.Collections.Generic.List[object]
$script:Discos = New-Object System.Collections.Generic.List[object]
$script:Inv = [ordered]@{}
$script:Flags = @{}
$script:Conclusoes = New-Object System.Collections.Generic.List[string]
$script:FaseAtual = 'Início'
$script:InicioGeral = Get-Date
$script:InicioTestes = $null
$script:PidInicio = (Get-Process -Id $PID).StartTime.ToString('yyyy-MM-ddTHH:mm:ss')
$script:MaxCpu = $null
$script:MaxGpu = $null
$script:LHM = $null
$script:LHMErro = ''
$script:NvSmi = $null
$script:GpuAtivo = $false
$script:CsvIniciado = $false
$script:Concluido = $false
$script:EhNotebook = $false
$script:FonteTempCpu = ''
$Cult = [Globalization.CultureInfo]::InvariantCulture

# ---------------------------------------------------------------------------
#  Utilidades
# ---------------------------------------------------------------------------
function Add-Achado {
    param(
        [ValidateSet('CRITICO', 'ATENCAO', 'INFO', 'OK')][string]$Nivel,
        [string]$Categoria, [string]$Titulo, [string]$Detalhe = ''
    )
    $script:Achados.Add([pscustomobject]@{ Nivel = $Nivel; Categoria = $Categoria; Titulo = $Titulo; Detalhe = $Detalhe })
    if ($script:Gui) { Add-GuiAchado $Nivel $Titulo }
    $cor = @{ CRITICO = 'Red'; ATENCAO = 'Yellow'; INFO = 'DarkCyan'; OK = 'Green' }[$Nivel]
    $rot = @{ CRITICO = '[CRÍTICO]'; ATENCAO = '[ATENÇÃO]'; INFO = '[INFO]   '; OK = '[OK]     ' }[$Nivel]
    Write-Host ("   {0} {1}" -f $rot, $Titulo) -ForegroundColor $cor
}

function Add-Evento($ev, [string]$tipo) {
    $msg = ''
    try { $msg = ($ev.Message -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 3) -join ' ' } catch {}
    if (-not $msg) { try { $msg = ($ev.Properties | ForEach-Object { $_.Value }) -join ' ' } catch {} }
    if ($msg.Length -gt 260) { $msg = $msg.Substring(0, 260) + '...' }
    $script:Eventos.Add([pscustomobject]@{ Hora = $ev.TimeCreated; Tipo = $tipo; Fonte = $ev.ProviderName; Id = $ev.Id; Descricao = $msg })
}

function Get-Eventos {
    param([string]$Log, [string]$Provider, [int[]]$Id, [datetime]$Desde)
    $f = @{ LogName = $Log; StartTime = $Desde }
    if ($Provider) { $f.ProviderName = $Provider }
    if ($Id) { $f.Id = $Id }
    try { return @(Get-WinEvent -FilterHashtable $f -ErrorAction Stop) }
    catch {
        if ($_.Exception.Message -notmatch 'No events were found|Nenhum evento|não foram encontrados|nao foram encontrados') {
            # alguns PCs recusam a consulta com Id: tenta sem Id e filtra depois
            try {
                $f.Remove('Id')
                $r = @(Get-WinEvent -FilterHashtable $f -ErrorAction Stop)
                if ($Id) { $r = @($r | Where-Object { $Id -contains $_.Id }) }
                return $r
            } catch { return @() }
        }
        return @()
    }
}

function Invoke-Seguro([string]$nome, [scriptblock]$bloco) {
    try { & $bloco }
    catch {
        Write-Host ''
        Add-Achado INFO 'Execução' "Erro interno na etapa: $nome (as outras etapas continuaram)" $_.Exception.Message
    }
}

function ConvertTo-Data($v) {
    if ($v -is [datetime]) { return $v }
    return [datetime]::ParseExact("$v", 'yyyy-MM-ddTHH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-Num($v) {
    if ($null -eq $v) { return $null }
    $d = 0.0
    if ([double]::TryParse(([string]$v).Trim(), [Globalization.NumberStyles]::Float, $Cult, [ref]$d)) { return $d }
    return $null
}

function Get-Max($a, $b) {
    if ($null -eq $a) { return $b }
    if ($null -eq $b) { return $a }
    return [Math]::Max([double]$a, [double]$b)
}

function Fmt($v, [string]$u = '', [int]$d = 0) {
    if ($null -eq $v) { return '--' }
    return ("{0:N$d}{1}" -f [double]$v, $u)
}

function Format-Duracao([double]$seg) {
    $ts = [TimeSpan]::FromSeconds([Math]::Max(0, $seg))
    if ($ts.TotalHours -ge 1) { return '{0}h{1:00}m' -f [int][Math]::Floor($ts.TotalHours), $ts.Minutes }
    return '{0:00}:{1:00}' -f [int][Math]::Floor($ts.TotalMinutes), $ts.Seconds
}

function Write-Etapa([string]$titulo, [string]$sub = '') {
    if ($script:Gui) {
        Add-GuiLog ''
        Add-GuiLog ("> " + $titulo) 'Cyan' -Negrito
        if ($sub) { Add-GuiLog "   $sub" 'DarkGray' }
        $script:G.titulo.Text = $titulo; $script:G.sub.Text = ''
        if ($script:Rodando -and $null -ne $script:EtapaIdx -and $script:EtapaIdx -ge 0) { $script:G.topo.Text = ('{0} · ETAPA {1} DE {2}' -f $script:G.topo.Text.Split('·')[0].Trim(), ($script:EtapaIdx + 1), @($script:PlanoEtapas).Count) }
        [System.Windows.Forms.Application]::DoEvents()
        return
    }
    Write-Host ''
    Write-Host (("== {0} " -f $titulo).PadRight(78, '=')) -ForegroundColor Cyan
    if ($sub) { Write-Host "   $sub" -ForegroundColor DarkGray }
}

function Write-Linha([string]$t) {
    if ($script:Gui) { return }
    $w = 119
    try { $w = [Console]::WindowWidth - 1 } catch {}
    if ($w -lt 40) { $w = 79 }
    if ($t.Length -gt $w) { $t = $t.Substring(0, $w) }
    Write-Host ("`r" + $t.PadRight($w)) -NoNewline -ForegroundColor Gray
}

function Test-TeclaPular {
    if ($script:Gui) {
        [System.Windows.Forms.Application]::DoEvents()
        if ($script:PularSolicitado) { $script:PularSolicitado = $false; return $true }
        return $false
    }
    try {
        while ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true)
            if ($k.Key -eq 'P') { return $true }
        }
    } catch {}
    return $false
}

function HtmlEnc([string]$s) { return [System.Net.WebUtility]::HtmlEncode($s) }

# ---------------------------------------------------------------------------
#  Estado em disco (detecta se o PC desligou durante o teste)
# ---------------------------------------------------------------------------
function Save-Estado([string]$status) {
    $u = $null
    if ($script:Amostras.Count) { $u = $script:Amostras[$script:Amostras.Count - 1] }
    $o = [ordered]@{
        Status = $status; PID = $PID; PIDInicio = $script:PidInicio
        Inicio = $script:InicioGeral.ToString('yyyy-MM-ddTHH:mm:ss')
        UltimaAtualizacao = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss')
        Fase = $script:FaseAtual; Pasta = $PastaRel
        CpuTemp = $(if ($u) { $u.CpuTemp }); GpuTemp = $(if ($u) { $u.GpuTemp })
        CpuLoad = $(if ($u) { $u.CpuLoad }); GpuLoad = $(if ($u) { $u.GpuLoad })
        CpuTempMax = $script:MaxCpu; GpuTempMax = $script:MaxGpu
        Detalhe = "$($script:UltimoStatus)"
    }
    try { ($o | ConvertTo-Json) | Set-Content -Path $ArqEstado -Encoding UTF8 -ErrorAction Stop } catch {}
}

function Test-ExecucaoAnterior {
    if (-not (Test-Path $ArqEstado)) { return }
    $e = $null
    try { $e = Get-Content $ArqEstado -Raw | ConvertFrom-Json } catch { return }
    if (-not $e -or $e.Status -ne 'Rodando') { return }

    $p = Get-Process -Id $e.PID -ErrorAction SilentlyContinue
    if ($p -and $p.Id -ne $PID -and $p.StartTime.ToString('yyyy-MM-ddTHH:mm:ss') -eq $e.PIDInicio) {
        if ($script:Gui) { [Windows.Forms.MessageBox]::Show('Já existe outro DiagPC rodando neste computador. Feche-o antes.', 'DiagPC') | Out-Null; throw 'Outro DiagPC já está rodando' }
        Write-Host 'Já existe outro DiagPC rodando neste computador. Feche-o antes.' -ForegroundColor Red
        Read-Host 'ENTER para sair' | Out-Null
        exit
    }

    Write-Etapa 'Execução anterior não terminou'
    $ultima = ConvertTo-Data $e.UltimaAtualizacao
    $boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
    $leit = 'Últimas leituras antes de parar: CPU {0} ({1}), GPU {2} ({3}). Máximas da sessão: CPU {4}, GPU {5}.{7} Dados da sessão: {6}' -f `
        (Fmt $e.CpuTemp '°C'), (Fmt $e.CpuLoad '% carga'), (Fmt $e.GpuTemp '°C'), (Fmt $e.GpuLoad '% carga'),
        (Fmt $e.CpuTempMax '°C'), (Fmt $e.GpuTempMax '°C'), $e.Pasta, $(if ($e.Detalhe) { " Último status do teste: $($e.Detalhe)." } else { '' })

    if ($boot -gt $ultima) {
        $kp = Get-Eventos 'System' 'Microsoft-Windows-Kernel-Power' @(41) $ultima.AddMinutes(-2)
        $script:Flags.DesligouNoTeste = $true
        $script:Flags.FaseDesligou = "$($e.Fase)"
        $script:Flags.TempAoDesligar = (Get-Max $e.CpuTemp $e.GpuTemp)
        $script:Flags.QuenteAoDesligar = (($null -ne $e.CpuTemp -and $e.CpuTemp -ge $LIM.CpuAtencao) -or ($null -ne $e.GpuTemp -and $e.GpuTemp -ge $LIM.GpuAtencao))
        if ($kp.Count) {
            Add-Achado CRITICO 'Desligamento durante o teste' ("O computador DESLIGOU/REINICIOU SOZINHO durante o teste anterior (etapa: {0}, às {1:dd/MM HH:mm:ss})" -f $e.Fase, $ultima) $leit
        } else {
            Add-Achado ATENCAO 'Desligamento durante o teste' ("O computador reiniciou durante o teste anterior (etapa: {0}, às {1:dd/MM HH:mm:ss}) - pode ter sido manual" -f $e.Fase, $ultima) $leit
        }
        if ("$($e.Fase)" -match 'memória de vídeo') {
            $quente = ($null -ne $e.GpuTemp -and $e.GpuTemp -ge $LIM.GpuAtencao)
            Set-ResultadoVram ([pscustomobject]@{
                    Resultado = 'FAIL'; Metodo = 'travamento do PC durante o teste de VRAM'
                    Detalhe = ('O PC travou/reiniciou durante o teste de memória de vídeo ({0:dd/MM HH:mm}). {1}GPU a {2} no momento.{3}' -f $ultima, $(if ($e.Detalhe) { "Último status: $($e.Detalhe). " } else { '' }), (Fmt $e.GpuTemp ' °C'), $(if ($quente) { ' Temperatura alta: pode ser superaquecimento das memórias/placa.' } else { ' Sem temperatura alta: aponta para defeito na VRAM (chip, solda) ou na alimentação das memórias.' }))
                    Testado = '' })
        } elseif ("$($e.Fase)" -match 'placa de vídeo|combinado') {
            $script:Flags.GpuFalhou = $true
        } elseif ("$($e.Fase)" -match 'bateria') {
            Add-Achado CRITICO 'Bateria' 'O notebook desligou NA BATERIA durante o teste de bateria' "Último status: $($e.Detalhe). Bateria com célula fraca ou descalibrada: desliga antes de chegar a 0%."
        }
    } else {
        Add-Achado INFO 'Execução anterior' ("O teste anterior foi interrompido (janela fechada) na etapa: {0}" -f $e.Fase) $leit
    }
    try { Move-Item $ArqEstado (Join-Path $RelRoot '.estado-anterior.json') -Force } catch {}
}

# ---------------------------------------------------------------------------
#  Sensores
# ---------------------------------------------------------------------------
function Remove-WinRing0 {
    # remove o driver WinRing0 deixado pelo LibreHardwareMonitor antigo (0.9.4), que o Defender marca como vulnerável
    try {
        $drv = @(Get-CimInstance Win32_SystemDriver -ErrorAction Stop | Where-Object {
                $_.Name -match 'WinRing0' -or "$($_.PathName)" -match 'WinRing0' -or ($_.Name -like 'R0*' -and $_.DisplayName -eq $_.Name -and "$($_.PathName)" -match '\.sys') })
        foreach ($d in $drv) {
            & sc.exe stop $d.Name 2>&1 | Out-Null
            & sc.exe delete $d.Name 2>&1 | Out-Null
            $p = "$($d.PathName)" -replace '^\\\?\?\\', ''
            if ($p -and (Test-Path $p)) { Remove-Item $p -Force -ErrorAction SilentlyContinue }
            Write-Host "   Driver antigo WinRing0 removido ($($d.Name))." -ForegroundColor Gray
        }
    } catch {}
    foreach ($f in 'LibreHardwareMonitorLib.dll', 'HidSharp.dll', 'Aga.Controls.dll', 'OxyPlot.dll', 'OxyPlot.WindowsForms.dll', 'Microsoft.Win32.TaskScheduler.dll', 'Newtonsoft.Json.dll', 'System.CodeDom.dll') {
        Remove-Item (Join-Path $ToolsDir $f) -Force -ErrorAction SilentlyContinue
    }
}

function Get-PawnIOUninstall {
    foreach ($raiz in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall') {
        $k = Get-ChildItem $raiz -ErrorAction SilentlyContinue | ForEach-Object { Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue } | Where-Object { "$($_.DisplayName)" -like 'PawnIO*' } | Select-Object -First 1
        if ($k) { return $k }
    }
    return $null
}

function Test-PawnIO { return [bool]((Get-PawnIOUninstall) -or (Get-Service -Name 'PawnIO' -ErrorAction SilentlyContinue)) }

function Install-PawnIO {
    try {
        Write-Host '   Instalando o driver PawnIO...' -ForegroundColor Gray
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $exe = Join-Path $env:TEMP 'PawnIO_setup.exe'
        Invoke-WebRequest -Uri $PawnUrl -OutFile $exe -UseBasicParsing -TimeoutSec 90 -ErrorAction Stop
        Unblock-File $exe -ErrorAction SilentlyContinue
        $p = Start-Process -FilePath $exe -ArgumentList '-install', '-silent' -Wait -PassThru -WindowStyle Hidden
        Start-Sleep -Milliseconds 800
        if (Test-PawnIO) { $script:PawnInstalado = $true; Write-Host '   PawnIO instalado.' -ForegroundColor Green; return $true }
        $script:LHMErro = "instalação do PawnIO falhou (código $($p.ExitCode))"
    } catch { $script:LHMErro = "PawnIO: $($_.Exception.Message)" }
    return $false
}

function Uninstall-PawnIO {
    $k = Get-PawnIOUninstall
    if (-not $k) { return }
    $cmd = "$($k.QuietUninstallString)"
    if (-not $cmd) { $cmd = "$($k.UninstallString) -uninstall -silent" }
    try { & cmd.exe /c $cmd 2>&1 | Out-Null; Write-Host '   Driver PawnIO removido.' -ForegroundColor Gray } catch {}
}

function Confirm-PawnIO {
    $msg = 'Para ler temperatura, clock e consumo do processador (e tensões/ventoinhas da placa-mãe) o DiagPC precisa do driver PawnIO: assinado, de código aberto, o mesmo usado pelo LibreHardwareMonitor e FanControl. Ele substitui o WinRing0, que o Windows Defender bloqueia.' + "`n`n" + 'Instalar agora? Ele é removido automaticamente quando o teste terminar.'
    if ($script:Gui) {
        $r = [Windows.Forms.MessageBox]::Show($msg, 'DiagPC - sensores do processador', 'YesNo', 'Question')
        return ("$r" -eq 'Yes')
    }
    Write-Host ''
    Write-Host ('   ' + ($msg -replace "`n`n", "`n   ")) -ForegroundColor White
    return (Read-SimNao 'Instalar o PawnIO?')
}

function Initialize-Sensores {
    Write-Etapa 'Inicializando sensores de temperatura'
    Remove-WinRing0
    $lhmDir = Join-Path $ToolsDir 'lhm'
    $dll = Join-Path $lhmDir 'LibreHardwareMonitorLib.dll'
    $marca = Join-Path $lhmDir 'versao.txt'
    $okVersao = (Test-Path $dll) -and (Test-Path $marca) -and ((Get-Content $marca -Raw -ErrorAction SilentlyContinue) -match [regex]::Escape($LhmVersao))
    if (-not $okVersao) {
        try {
            Write-Host "   Baixando LibreHardwareMonitor $LhmVersao (leitura de sensores)..." -ForegroundColor Gray
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
            $zip = Join-Path $env:TEMP 'diagpc_lhm.zip'
            $tmp = Join-Path $env:TEMP 'diagpc_lhm'
            Invoke-WebRequest -Uri $LhmUrl -OutFile $zip -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
            if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
            Expand-Archive -Path $zip -DestinationPath $tmp -Force
            if (Test-Path $lhmDir) { Remove-Item $lhmDir -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -ItemType Directory -Path $lhmDir -Force | Out-Null
            Get-ChildItem $tmp -Filter *.dll | Copy-Item -Destination $lhmDir -Force
            Set-Content -Path $marca -Value $LhmVersao
        } catch {
            $script:LHMErro = "Download falhou: $($_.Exception.Message)"
        }
    }
    if ((Test-Path $dll) -and -not (Test-PawnIO)) {
        [void](Install-PawnIO)
    }
    if (Test-Path $dll) {
        try {
            Get-ChildItem $lhmDir -Filter *.dll | Unblock-File -ErrorAction SilentlyContinue
            [DiagSys]::ResolverDe($lhmDir)
            if (-not ('LibreHardwareMonitor.Hardware.Computer' -as [type])) { Add-Type -Path $dll -ErrorAction Stop }
            $c = New-Object LibreHardwareMonitor.Hardware.Computer
            $c.IsCpuEnabled = $true
            $c.IsGpuEnabled = $true
            $c.IsMemoryEnabled = $true
            $c.IsMotherboardEnabled = $true
            $c.IsStorageEnabled = $true
            $c.Open()
            $script:LHM = $c
            Write-Host "   LibreHardwareMonitor $LhmVersao carregado$(if (Test-PawnIO) { ' (driver PawnIO)' } else { ' (sem PawnIO: CPU e placa-mãe sem sensores)' })." -ForegroundColor Green
        } catch {
            $script:LHMErro = "Falha ao carregar: $($_.Exception.Message)"
        }
    }
    if (-not $script:LHM) {
        Write-Host "   Sensores avançados indisponíveis ($($script:LHMErro))" -ForegroundColor Yellow
        Write-Host '   Usando sensores básicos do Windows (temperatura da CPU pode não aparecer).' -ForegroundColor Yellow
    }
    foreach ($cand in @((Join-Path $env:WINDIR 'System32\nvidia-smi.exe'), "$env:ProgramFiles\NVIDIA Corporation\NVSMI\nvidia-smi.exe")) {
        if (Test-Path $cand) { $script:NvSmi = $cand; break }
    }
    if (-not $script:NvSmi) { $cmd = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue; if ($cmd) { $script:NvSmi = $cmd.Source } }
}

# NVMe: o LibreHardwareMonitor também publica os LIMITES do SSD (ex.: 'Warning Temperature' 84 °C) como sensores de
# temperatura. Usa a temperatura principal (Composite), igual ao HD Sentinel/CrystalDiskInfo, e ignora os limites.
function Select-TempDisco($sensores) {
    $v = @($sensores | Where-Object { $_.SensorType.ToString() -eq 'Temperature' -and $null -ne $_.Value -and $_.Value -gt 0 -and $_.Value -lt 125 -and $_.Name -notmatch 'Warning|Critical|Threshold|Limit|Max|Min|Alarm|Trip' })
    $c = $v | Where-Object { $_.Name -match 'Composite' } | Select-Object -First 1
    if (-not $c) { $c = $v | Where-Object { $_.Name -eq 'Temperature' } | Select-Object -First 1 }
    if (-not $c) { $c = $v | Select-Object -First 1 }
    return $c
}

function Read-Sensores {
    $s = [pscustomobject]@{
        Hora = Get-Date; Fase = $script:FaseAtual
        CpuTemp = $null; CpuLoad = $null; CpuClock = $null; CpuPerf = $null; CpuPower = $null
        GpuTemp = $null; GpuHotspot = $null; GpuLoad = $null; GpuClock = $null; GpuPower = $null
        DiscoTemp = $null; RamUso = $null; GpuFps = $null
        V12 = $null; V5 = $null; V33 = $null; Vcore = $null; FanCpu = $null; Fans = $null; GpuFan = $null; VramUsada = $null; BusClock = $null; Bateria = $null
    }
    if ($script:LHM) {
        try {
            $melhorGpuLoad = -1
            foreach ($hw in $script:LHM.Hardware) {
                $hw.Update()
                $sens = @($hw.Sensors)
                foreach ($sub in $hw.SubHardware) { $sub.Update(); $sens += @($sub.Sensors) }
                $tipo = $hw.HardwareType.ToString()
                $temps = @($sens | Where-Object { $_.SensorType.ToString() -eq 'Temperature' -and $null -ne $_.Value -and $_.Value -gt 0 -and $_.Value -lt 150 })
                if ($tipo -eq 'Cpu') {
                    $t = @($temps | Where-Object { $_.Name -notmatch 'Distance|TjMax|Average' })
                    if ($t.Count) { $s.CpuTemp = Get-Max $s.CpuTemp ($t | Measure-Object Value -Maximum).Maximum; $script:FonteTempCpu = 'LibreHardwareMonitor' }
                    $l = $sens | Where-Object { $_.SensorType.ToString() -eq 'Load' -and $_.Name -eq 'CPU Total' } | Select-Object -First 1
                    if ($l -and $null -ne $l.Value) { $s.CpuLoad = [double]$l.Value }
                    $ck = @($sens | Where-Object { $_.SensorType.ToString() -eq 'Clock' -and $_.Name -like 'Core #*' -and $_.Value -gt 0 })
                    if ($ck.Count) { $s.CpuClock = ($ck | Measure-Object Value -Average).Average }
                    $pw = $sens | Where-Object { $_.SensorType.ToString() -eq 'Power' -and $_.Name -match 'Package' -and $null -ne $_.Value } | Select-Object -First 1
                    if ($pw) { $s.CpuPower = [double]$pw.Value }
                    $vc = $sens | Where-Object { $_.SensorType.ToString() -eq 'Voltage' -and $_.Name -match 'Core|VID' -and $_.Value -gt 0.3 } | Select-Object -First 1
                    if ($vc -and $null -eq $s.Vcore) { $s.Vcore = [double]$vc.Value }
                    $bc = $sens | Where-Object { $_.SensorType.ToString() -eq 'Clock' -and $_.Name -eq 'Bus Speed' -and $_.Value -gt 0 } | Select-Object -First 1
                    if ($bc) { $s.BusClock = [double]$bc.Value }
                } elseif ($tipo -eq 'Motherboard') {
                    foreach ($x in $sens) {
                        if ($null -eq $x.Value) { continue }
                        $st = $x.SensorType.ToString(); $nm = "$($x.Name)"
                        if ($st -eq 'Voltage') {
                            if ($nm -match '^\+?12 ?V' -and $x.Value -gt 6) { $s.V12 = [double]$x.Value }
                            elseif ($nm -match '^\+?5 ?V' -and $nm -notmatch 'SB|Standby|Dual' -and $x.Value -gt 2.5) { $s.V5 = [double]$x.Value }
                            elseif ($nm -match '^\+?3\.3 ?V|^3VCC' -and $x.Value -gt 1.5) { $s.V33 = [double]$x.Value }
                            elseif ($nm -match 'Vcore|CPU Core' -and $x.Value -gt 0.3) { $s.Vcore = [double]$x.Value }
                        } elseif ($st -eq 'Fan') {
                            if (-not $s.Fans) { $s.Fans = @{} }
                            $s.Fans[$nm] = [double]$x.Value
                            if ($null -eq $s.FanCpu -or $nm -match 'CPU') { if ($nm -match 'CPU' -or $null -eq $s.FanCpu) { $s.FanCpu = [double]$x.Value } }
                        }
                    }
                } elseif ($tipo -like 'Gpu*') {
                    $gfan = $sens | Where-Object { $_.SensorType.ToString() -eq 'Fan' -and $null -ne $_.Value } | Select-Object -First 1
                    if ($gfan) { $s.GpuFan = Get-Max $s.GpuFan $gfan.Value }
                    $vu = $sens | Where-Object { $_.Name -eq 'GPU Memory Used' -and $null -ne $_.Value } | Select-Object -First 1
                    if ($vu) { $s.VramUsada = Get-Max $s.VramUsada $vu.Value }
                    $core = $temps | Where-Object { $_.Name -eq 'GPU Core' } | Select-Object -First 1
                    if (-not $core) { $core = $temps | Where-Object { $_.Name -notmatch 'Hot ?Spot|Memory|Junction' } | Select-Object -First 1 }
                    $hot = $temps | Where-Object { $_.Name -match 'Hot ?Spot|Junction' } | Select-Object -First 1
                    if ($core) { $s.GpuTemp = Get-Max $s.GpuTemp $core.Value }
                    if ($hot) { $s.GpuHotspot = Get-Max $s.GpuHotspot $hot.Value }
                    $ld = @($sens | Where-Object { $_.SensorType.ToString() -eq 'Load' -and $_.Name -match '^GPU Core$|^D3D 3D$' -and $null -ne $_.Value })
                    if ($ld.Count) {
                        $v = ($ld | Measure-Object Value -Maximum).Maximum
                        if ($v -gt $melhorGpuLoad) {
                            $melhorGpuLoad = $v; $s.GpuLoad = [double]$v
                            $gc = $sens | Where-Object { $_.SensorType.ToString() -eq 'Clock' -and $_.Name -eq 'GPU Core' } | Select-Object -First 1
                            if ($gc) { $s.GpuClock = $gc.Value }
                            $gp = $sens | Where-Object { $_.SensorType.ToString() -eq 'Power' -and $_.Name -match 'Package|Board|Total|GPU Power|GPU Core' -and $null -ne $_.Value } | Select-Object -First 1
                            if ($gp) { $s.GpuPower = $gp.Value }
                        }
                    }
                } elseif ($tipo -eq 'Storage') {
                    $dt = Select-TempDisco $temps; if ($dt) { $s.DiscoTemp = Get-Max $s.DiscoTemp $dt.Value }
                }
            }
        } catch {}
    }
    # Contadores do Windows (nomes não traduzidos)
    try {
        $pi = Get-CimInstance -ClassName Win32_PerfFormattedData_Counters_ProcessorInformation -Filter "Name='_Total'" -ErrorAction Stop
        if ($null -eq $s.CpuLoad) { $s.CpuLoad = [double]$pi.PercentProcessorTime }
        $s.CpuPerf = [double]$pi.PercentProcessorPerformance
        if ($null -eq $s.CpuClock -and $pi.ProcessorFrequency) { $s.CpuClock = [double]$pi.ProcessorFrequency * $pi.PercentProcessorPerformance / 100 }
    } catch {}
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $s.RamUso = 100 - ($os.FreePhysicalMemory / $os.TotalVisibleMemorySize * 100)
    } catch {}
    if ($script:TemBateria) {
        try { $bt = Get-CimInstance Win32_Battery -ErrorAction Stop | Select-Object -First 1; if ($bt) { $s.Bateria = [double]$bt.EstimatedChargeRemaining } } catch {}
    }
    # Fallback NVIDIA
    if ($null -eq $s.GpuTemp -and $script:NvSmi) {
        try {
            $o = & $script:NvSmi --query-gpu=temperature.gpu,utilization.gpu,clocks.sm,power.draw --format=csv,noheader,nounits 2>$null | Select-Object -First 1
            $p = $o -split ',\s*'
            $s.GpuTemp = Get-Num $p[0]; $s.GpuLoad = Get-Num $p[1]; $s.GpuClock = Get-Num $p[2]; $s.GpuPower = Get-Num $p[3]
        } catch {}
    }
    # Fallback ACPI (impreciso)
    if ($null -eq $s.CpuTemp -and -not $script:SemAcpi) {
        try {
            $tz = @(Get-CimInstance -Namespace root/wmi -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction Stop)
            $m = ($tz | ForEach-Object { $_.CurrentTemperature / 10 - 273.15 } | Where-Object { $_ -gt 5 -and $_ -lt 130 } | Measure-Object -Maximum).Maximum
            if ($m) { $s.CpuTemp = $m; $script:FonteTempCpu = 'zona térmica ACPI (aproximado)' } else { $script:SemAcpi = $true }
        } catch { $script:SemAcpi = $true }
    }
    # Fallback carga GPU
    if ($null -eq $s.GpuLoad -and $script:GpuAtivo) {
        try {
            $ge = @(Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -ErrorAction Stop | Where-Object { $_.Name -like '*engtype_3D' })
            $v = ($ge | Measure-Object UtilizationPercentage -Sum).Sum
            if ($null -ne $v) { $s.GpuLoad = [Math]::Min(100, [double]$v) }
        } catch {}
    }
    # FPS do teste de GPU (lido do título da janela)
    if ($script:GpuAtivo) {
        $w = Get-Process -Name msedge, chrome -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -like 'DiagPC*' } | Select-Object -First 1
        if ($w) {
            $script:GpuTitulo = $w.MainWindowTitle
            if ($w.MainWindowTitle -match 'fps=(\d+)') { $s.GpuFps = [double]$Matches[1] }
            if ($w.MainWindowTitle -like '*FALHA*') { $script:GpuFalhaMsg = $w.MainWindowTitle }
        }
    }
    return $s
}

function Add-Amostra($s) {
    $script:Amostras.Add($s)
    foreach ($p in 'CpuTemp', 'CpuClock', 'CpuPower', 'Vcore', 'V12', 'V5', 'V33', 'FanCpu', 'GpuTemp', 'GpuHotspot', 'GpuFan', 'VramUsada', 'DiscoTemp', 'RamUso') {
        if ($null -ne $s.$p) { $script:MaxSens[$p] = Get-Max $script:MaxSens[$p] $s.$p }
    }
    $script:MaxCpu = Get-Max $script:MaxCpu $s.CpuTemp
    $script:MaxGpu = Get-Max $script:MaxGpu $s.GpuTemp
    $props = 'CpuTemp', 'CpuLoad', 'CpuClock', 'CpuPerf', 'CpuPower', 'GpuTemp', 'GpuHotspot', 'GpuLoad', 'GpuClock', 'GpuPower', 'GpuFps', 'DiscoTemp', 'RamUso', 'V12', 'V5', 'V33', 'Vcore', 'FanCpu', 'GpuFan', 'VramUsada', 'Bateria'
    try {
        if (-not $script:CsvIniciado) {
            Set-Content -Path $ArqCsv -Value ('Hora;Etapa;' + ($props -join ';')) -Encoding UTF8
            $script:CsvIniciado = $true
        }
        $vals = foreach ($p in $props) { if ($null -eq $s.$p) { '' } else { '{0:0.#}' -f [double]$s.$p } }
        Add-Content -Path $ArqCsv -Value ((@($s.Hora.ToString('HH:mm:ss'), $s.Fase) + @($vals)) -join ';') -Encoding UTF8
    } catch {}
    Save-Estado 'Rodando'
}

function Format-Leitura($s) {
    $cpu = 'CPU {0} {1}' -f (Fmt $s.CpuLoad '%'), (Fmt $s.CpuTemp '°C')
    if ($s.CpuClock) { $cpu += ' {0:N2}GHz' -f ($s.CpuClock / 1000) }
    $gpu = 'GPU {0} {1}' -f (Fmt $s.GpuLoad '%'), (Fmt $s.GpuTemp '°C')
    if ($null -ne $s.GpuFps) { $gpu += " {0:N0}fps" -f $s.GpuFps }
    return '{0} | {1} | RAM {2}' -f $cpu, $gpu, (Fmt $s.RamUso '%')
}

# ---------------------------------------------------------------------------
#  Motor das etapas
# ---------------------------------------------------------------------------
function Invoke-Fase {
    param(
        [string]$Nome, [int]$Segundos,
        [scriptblock]$Iniciar = {}, [scriptblock]$Parar = {},
        [scriptblock]$Status = { '' }, [scriptblock]$Terminou = { $false },
        [int]$Intervalo = 2
    )
    $script:FaseAtual = $Nome
    $script:UltimoStatus = ''
    Write-Etapa $Nome ("duração prevista: {0}{1}" -f (Format-Duracao $Segundos), $(if ($script:Gui) { '' } else { '   (aperte P para pular esta etapa)' }))
    $reg = [pscustomobject]@{ Nome = $Nome; Inicio = Get-Date; Fim = $null; Situacao = 'Concluída'; Obs = '' }
    $script:Fases.Add($reg)
    $quentes = 0
    try {
        & $Iniciar
        $inicio = Get-Date
        while ($true) {
            $dec = ((Get-Date) - $inicio).TotalSeconds
            if ($dec -ge $Segundos) { break }
            if (& $Terminou) { break }
            $s = Read-Sensores
            $extra = & $Status
            $script:UltimoStatus = "$extra"
            Add-Amostra $s
            Write-Linha (' {0} | {1} | resta {2}' -f (Format-Leitura $s), $extra, (Format-Duracao ($Segundos - $dec)))
            if ($script:Gui) { Update-GuiLeitura $s $extra ($Segundos - $dec) $Segundos }
            if ($script:CancelarSolicitado) { $reg.Situacao = 'Interrompida pelo usuário'; break }
            if (($null -ne $s.CpuTemp -and $s.CpuTemp -ge $LIM.EmergCpu) -or ($null -ne $s.GpuTemp -and $s.GpuTemp -ge $LIM.EmergGpu)) { $quentes++ } else { $quentes = 0 }
            if ($quentes -ge 3) {
                $reg.Situacao = 'Abortada'
                $reg.Obs = 'Temperatura em nível de emergência - etapa interrompida para proteger o hardware'
                $script:Flags.Emergencia = $true
                break
            }
            if (Test-TeclaPular) { $reg.Situacao = 'Pulada pelo usuário'; break }
            $espera = [int]($Intervalo * 1000 - ((Get-Date) - $s.Hora).TotalMilliseconds)
            if ($espera -gt 50) { Wait-Ms $espera }
        }
    } finally {
        & $Parar
        $reg.Fim = Get-Date
        Write-Host ''
        if ($reg.Situacao -ne 'Concluída') { Write-Host "   Etapa: $($reg.Situacao). $($reg.Obs)" -ForegroundColor Yellow }
    }
}

function Get-StatsFase([string]$nome) {
    $a = @($script:Amostras | Where-Object { $_.Fase -eq $nome })
    $r = [ordered]@{ N = $a.Count }
    foreach ($p in 'CpuTemp', 'GpuTemp', 'GpuHotspot', 'DiscoTemp', 'CpuPower', 'GpuPower') {
        $m = @($a | Where-Object { $null -ne $_.$p } | ForEach-Object { $_.$p })
        $r["${p}Max"] = $(if ($m.Count) { ($m | Measure-Object -Maximum).Maximum } else { $null })
        $r["${p}Med"] = $(if ($m.Count) { ($m | Measure-Object -Average).Average } else { $null })
    }
    foreach ($p in 'CpuLoad', 'GpuLoad', 'CpuClock', 'CpuPerf', 'GpuFps', 'RamUso') {
        $m = @($a | Where-Object { $null -ne $_.$p } | ForEach-Object { $_.$p })
        $r["${p}Med"] = $(if ($m.Count) { ($m | Measure-Object -Average).Average } else { $null })
    }
    return [pscustomobject]$r
}

function Find-Navegador {
    $c = @(
        "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
        "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
        "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
        "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
        "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe"
    )
    foreach ($x in $c) { if ($x -and (Test-Path $x)) { return $x } }
    return $null
}

function Start-GpuStress([int]$segundos, [string]$pagina = 'gpu', [string]$extra = '') {
    $nav = Find-Navegador
    if (-not $nav) { return $false }
    $html = Join-Path $env:TEMP "diagpc_$pagina.html"
    Set-Content -Path $html -Value $(if ($pagina -eq 'vram') { $VramHtml } else { $GpuHtml }) -Encoding UTF8
    $perfil = Join-Path $env:TEMP 'diagpc_navegador'
    $url = 'file:///' + ($html -replace '\\', '/') + "?s=$segundos$extra"
    $a = @("--kiosk", "`"$url`"", '--edge-kiosk-type=fullscreen', '--no-first-run', '--no-default-browser-check',
        "--user-data-dir=`"$perfil`"", '--ignore-gpu-blocklist', '--force_high_performance_gpu',
        '--disable-backgrounding-occluded-windows', '--disable-renderer-backgrounding',
        '--disable-background-timer-throttling', '--disable-features=CalculateNativeWinOcclusion')
    $script:GpuFalhaMsg = $null
    $script:GpuTitulo = $null
    Start-Process -FilePath $nav -ArgumentList $a | Out-Null
    $script:GpuAtivo = $true
    $script:GpuNavegador = Split-Path $nav -Leaf
    return $true
}

function Stop-GpuStress {
    try {
        Get-CimInstance Win32_Process -Filter "Name='msedge.exe' OR Name='chrome.exe'" -ErrorAction Stop |
            Where-Object { $_.CommandLine -like '*diagpc_navegador*' } |
            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    } catch {}
    $script:GpuAtivo = $false
}

# ---------------------------------------------------------------------------
#  Teste de memória de vídeo (VRAM)
# ---------------------------------------------------------------------------
function Get-VramInfo {
    $lista = @()
    $base = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    foreach ($k in @(Get-ChildItem $base -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' })) {
        $p = Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue
        if (-not $p -or -not $p.DriverDesc) { continue }
        $mem = $p.'HardwareInformation.qwMemorySize'
        if (-not $mem) {
            $m2 = $p.'HardwareInformation.MemorySize'
            if ($m2 -is [byte[]] -and $m2.Length -ge 4) { $mem = [BitConverter]::ToUInt32($m2, 0) } elseif ($m2) { $mem = $m2 }
        }
        if ($mem) { $lista += [pscustomobject]@{ Nome = "$($p.DriverDesc)"; MB = [int64]([double]$mem / 1MB) } }
    }
    if (-not $lista.Count) {
        $lista = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | ForEach-Object { [pscustomobject]@{ Nome = "$($_.Name)"; MB = [int64]([double]$_.AdapterRAM / 1MB) } })
    }
    $v = $lista | Where-Object { $_.Nome -notmatch 'Microsoft|Remote|Virtual|Basic|Parsec|Citrix' } | Sort-Object MB -Descending | Select-Object -First 1
    if (-not $v) { return $null }
    $v | Add-Member -NotePropertyName Dedicada -NotePropertyValue ($v.Nome -match 'NVIDIA|GeForce|Quadro|RTX|GTX|Radeon|AMD|FirePro|Arc' -and $v.Nome -notmatch 'Radeon\(TM\) Graphics$|Vega \d+ Graphics' -and $v.MB -ge 900)
    return $v
}

function Get-AlvoVramMB($vi) {
    $livre = $null
    if ($script:LHM) {
        try {
            foreach ($hw in $script:LHM.Hardware) {
                if ($hw.HardwareType.ToString() -notlike 'Gpu*') { continue }
                $hw.Update()
                $s = $hw.Sensors | Where-Object { $_.Name -eq 'GPU Memory Free' -and $_.Value -gt 0 } | Select-Object -First 1
                if ($s) { $livre = [double]$s.Value }
            }
        } catch {}
    }
    if ($livre) { $alvo = [Math]::Min($livre - 256, $vi.MB * 0.9) } else { $alvo = $vi.MB * 0.75 }
    return [int][Math]::Max(256, $alvo)
}

function Get-MemtestVulkan {
    $p = Join-Path $ToolsDir 'memtest_vulkan.exe'
    if (Test-Path $p) { return $p }
    try {
        Write-Host '   Baixando memtest_vulkan (teste de VRAM)...' -ForegroundColor Gray
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri "$RepoRaw/ferramentas/memtest_vulkan.exe" -OutFile $p -UseBasicParsing -TimeoutSec 90 -ErrorAction Stop
        Unblock-File $p -ErrorAction SilentlyContinue
        return $p
    } catch { return $null }
}

function Stop-MemtestVulkan {
    try { $id = [DiagProc]::Pid; if ($id -gt 0) { & taskkill.exe /PID $id /T /F 2>&1 | Out-Null } } catch {}
    Get-Process -Name 'memtest_vulkan*' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}

function Update-Vulkan {
    $l = @([DiagProc]::Lines())
    $devs = @($l | Where-Object { $_ -match '^\s*\d+:\s*Bus=' })
    if (-not $script:VkEscolhido -and $devs.Count -ge 2 -and ((Get-Date) - $script:VkInicio).TotalSeconds -ge 2) {
        $melhor = $devs | Where-Object { $_ -match 'NVIDIA|GeForce|Quadro|RTX|GTX|Radeon|AMD|Arc' -and $_ -notmatch 'llvmpipe|Microsoft' } | Select-Object -First 1
        if ($melhor -and $melhor -match '^\s*(\d+):') { [DiagProc]::Send($Matches[1]); Write-SmartLog "memtest_vulkan: escolhido dispositivo $($Matches[1])" }
        $script:VkEscolhido = $true
    }
    $txt = $l -join "`n"
    if ($txt -match 'Error found|ERRORS FOUND|runtime error|ERROR_DEVICE_LOST' -or [DiagProc]::Exited) { $script:VkFim = $true }
    $n = @($l | Where-Object { $_ -match 'iteration\. Passed' }).Count
    $gb = ''; $m = [regex]::Match($txt, 'Standard 5-minute test of.*?([\d\.,]+)\s*GB'); if ($m.Success) { $gb = "$($m.Groups[1].Value)GB " }
    if (-not $n) { return 'iniciando memtest_vulkan...' }
    return ('VRAM {0}progresso {1} {2}' -f $gb, $n, $(if ($txt -match 'Error found') { 'ERROS!' } else { 'erros 0' }))
}

function Get-ResultadoVulkan($vi, [string]$situacao) {
    $l = @([DiagProc]::Lines()); $txt = $l -join "`n"
    $its = @($l | Where-Object { $_ -match 'iteration\. Passed' })
    $gb = $null; $m = [regex]::Match($txt, 'Standard 5-minute test of.*?([\d\.,]+)\s*GB')
    if ($m.Success) { $gb = Get-Num ($m.Groups[1].Value -replace ',', '.') }
    $tam = 'tamanho não informado'
    if ($gb) { $tam = '{0:N1} GB' -f $gb; if ($vi.MB) { $tam += (' (~{0:N0}% de {1:N1} GB)' -f ($gb * 1024 / $vi.MB * 100), ($vi.MB / 1024)) } }
    $mk = { param($r, $d) [pscustomobject]@{ Resultado = $r; Metodo = 'memtest_vulkan'; Detalhe = $d; Testado = $tam } }
    $errLine = $l | Where-Object { $_ -match 'Error found' } | Select-Object -First 1
    if ($errLine -or $txt -match 'ERRORS FOUND') { return (& $mk 'FAIL' ("Erros na memória de vídeo. {0} Testado: {1}." -f "$errLine".Trim(), $tam)) }
    if ($txt -match 'ERROR_DEVICE_LOST|THEN runtime error') { return (& $mk 'FAIL' "A placa de vídeo travou durante o teste de memória (device lost). Testado: $tam.") }
    if (-not $its.Count) {
        $mot = ($l | Where-Object { $_ -match 'error|ERROR|fail|Fail' } | Select-Object -First 2) -join ' '
        return (& $mk 'INDISPONIVEL' $(if ($mot) { $mot } else { 'sem resposta do memtest_vulkan' }))
    }
    if ($txt -match 'Standard 5-minute test PASSed') { return (& $mk 'PASS' ("Nenhum erro no teste padrão de 5 minutos. Testado: {0}." -f $tam)) }
    return (& $mk 'INCONCLUSIVO' ("Teste interrompido antes dos 5 minutos padrão ({0}); sem erros até ali. Testado: {1}." -f $situacao, $tam))
}

function Set-ResultadoVram($r) {
    $script:VramResultado = $r
    Set-PassFail 'Memória de vídeo (VRAM)' $r
    switch ($r.Resultado) {
        'PASS' { Add-Achado OK 'Memória de vídeo' "VRAM: PASS ($($r.Metodo))" $r.Detalhe }
        'FAIL' { $script:Flags.VramErros = $true; Add-Achado CRITICO 'Memória de vídeo' "VRAM: FAIL - memória de vídeo com defeito ($($r.Metodo))" $r.Detalhe }
        default { Add-Achado ATENCAO 'Memória de vídeo' "VRAM: INCONCLUSIVO ($($r.Metodo))" $r.Detalhe }
    }
    $cor = @{ PASS = 'Green'; FAIL = 'Red' }[$r.Resultado]; if (-not $cor) { $cor = 'Yellow' }
    Write-Host ''
    Write-Host ("   ============  MEMÓRIA DE VÍDEO: {0}  ============" -f $r.Resultado) -ForegroundColor $cor
}

function Invoke-TesteVram([int]$seg, [switch]$Gradual) {
    $nome = $(if ($Gradual) { 'Teste de memória de vídeo (VRAM gradual)' } else { 'Teste de memória de vídeo (VRAM)' })
    $vi = Get-VramInfo
    if (-not $vi -or -not $vi.Dedicada) {
        Add-Achado INFO 'Memória de vídeo' 'Teste de VRAM não aplicável: sem placa de vídeo dedicada' 'Vídeo integrado usa a memória RAM do sistema, que já é coberta pelo teste de RAM.'
        return
    }
    $script:Inv['Memória de vídeo'] = '{0:N1} GB ({1})' -f ($vi.MB / 1024), $vi.Nome
    $vk = $(if ($Gradual) { $null } else { Get-MemtestVulkan })
    if ($vk) {
        $segVk = [Math]::Max(330, $seg)
        $script:VkFim = $false; $script:VkEscolhido = $false; $script:VkInicio = Get-Date
        Invoke-Fase -Nome $nome -Segundos $segVk `
            -Iniciar { Stop-MemtestVulkan; [DiagProc]::Start($vk, (Split-Path $vk)); $script:VkInicio = Get-Date } `
            -Parar { Stop-MemtestVulkan } `
            -Status { Update-Vulkan } `
            -Terminou { $script:VkFim }
        $sit = $script:Fases[$script:Fases.Count - 1].Situacao
        $r = Get-ResultadoVulkan $vi $sit
        try { [DiagProc]::Lines() | Set-Content (Join-Path $script:PastaRel 'vram_memtest_vulkan.txt') -Encoding UTF8 } catch {}
        if ($r.Resultado -ne 'INDISPONIVEL') { Set-ResultadoVram $r; return }
        Write-Host "   memtest_vulkan não funcionou neste PC ($($r.Detalhe)). Usando o teste pelo navegador." -ForegroundColor Yellow
        $seg = [Math]::Min([Math]::Max(180, $seg), 300)
    }
    # Reserva (ou modo gradual): WebGL2 no navegador
    $alvo = $(if ($Gradual) { [int]($vi.MB * 0.95) } else { Get-AlvoVramMB $vi })
    $q = $(if ($Gradual) { "&mb=$alvo&gradual=1" } else { "&mb=$alvo" })
    $script:okVramNav = $false
    Invoke-Fase -Nome $(if ($Gradual) { $nome } else { "$nome - navegador" }) -Segundos $seg `
        -Iniciar { $script:okVramNav = Start-GpuStress $seg 'vram' $q; if ($script:okVramNav) { Wait-Ms 3000 } } `
        -Parar { Stop-GpuStress } `
        -Terminou { (-not $script:okVramNav) -or ("$($script:GpuTitulo)" -match 'FALHA|SEMWEBGL2') } `
        -Status { $t = "$($script:GpuTitulo)"; if ($t -match 'mb=(\d+).*passada=(\d+).*erros=(\d+)') { '{3}VRAM {0} MB passada {1} erros {2}' -f $Matches[1], $Matches[2], $Matches[3], $(if ($t -match 'gradual') { 'gradual · ' } else { '' }) } else { 'iniciando...' } }
    $t = "$($script:GpuTitulo)"
    $mb = 0; $pas = 0; $er = 0
    if ($t -match 'mb=(\d+)') { $mb = [int]$Matches[1] }
    if ($t -match 'passada=(\d+)') { $pas = [int]$Matches[1] }
    if ($t -match 'erros=(\d+)') { $er = [int]$Matches[1] }
    $tam = '{0:N1} GB (~{1:N0}% de {2:N1} GB)' -f ($mb / 1024), ($mb / [Math]::Max(1, $vi.MB) * 100), ($vi.MB / 1024)
    $mk = { param($r, $d) [pscustomobject]@{ Resultado = $r; Metodo = $(if ($Gradual) { 'VRAM gradual (WebGL2)' } else { 'navegador WebGL2' }); Detalhe = $d; Testado = $tam } }
    if (-not $script:okVramNav) { Add-Achado INFO 'Memória de vídeo' 'Teste de VRAM não executado: Edge/Chrome não encontrado' ''; return }
    if ($t -match 'SEMWEBGL2') { Set-ResultadoVram (& $mk 'INCONCLUSIVO' 'WebGL2 indisponível neste driver.'); return }
    if ($er -gt 0) { Set-ResultadoVram (& $mk 'FAIL' ("{0} erro(s) na memória de vídeo. Testado: {1}." -f $er, $tam)); return }
    if ($t -match 'FALHA') { $script:Flags.GpuFalhou = $true; Set-ResultadoVram (& $mk 'FAIL' ("A placa de vídeo travou durante o teste de memória. {0}" -f ($t -replace '^DiagPC VRAM ', ''))); return }
    if ($Gradual -and $t -match 'FALHA') { Set-ResultadoVram (& $mk 'FAIL' ("A placa travou ao chegar em ~{0} MB de VRAM em uso." -f $mb)); return }
    if ($Gradual -and $mb -gt 0) { Set-ResultadoVram (& $mk $(if ($pas -ge 1) { 'PASS' } else { 'INCONCLUSIVO' }) ("Chegou a {0} sem travar nem errar ({1} passada(s) completas depois de ocupar)." -f $tam, $pas)); return }
    if ($pas -ge 1) { Set-ResultadoVram (& $mk 'PASS' ("Nenhum erro em {0} passada(s). Testado: {1}. Cobertura menor que a do memtest_vulkan." -f $pas, $tam)); return }
    Set-ResultadoVram (& $mk 'INCONCLUSIVO' "O teste não completou nenhuma passada. Testado: $tam.")
}

function Get-HtmlVramAntigo {
    $r = $script:VramResultado
    if (-not $r) { return '' }
    $cls = @{ PASS = 'ok'; FAIL = 'crit' }[$r.Resultado]; if (-not $cls) { $cls = 'aten' }
    return ("<div class='pf {0}'><span>MEMÓRIA DE VÍDEO (VRAM)</span><b>{1}</b></div><div class='det' style='margin:-10px 0 16px'>{2} &middot; método: {3}</div>" -f $cls, $r.Resultado, (HtmlEnc $r.Detalhe), (HtmlEnc $r.Metodo))
}

# ---------------------------------------------------------------------------
#  Coletas
# ---------------------------------------------------------------------------
function Get-Inventario {
    Write-Etapa 'Coletando informações do computador'
    $cs = Get-CimInstance Win32_ComputerSystem
    $os = Get-CimInstance Win32_OperatingSystem
    $cpu = @(Get-CimInstance Win32_Processor)[0]
    $bb = Get-CimInstance Win32_BaseBoard
    $bios = Get-CimInstance Win32_BIOS
    $gpus = @(Get-CimInstance Win32_VideoController)
    $mods = @(Get-CimInstance Win32_PhysicalMemory)
    $enc = Get-CimInstance Win32_SystemEnclosure

    $notebookTipos = 8, 9, 10, 11, 12, 14, 18, 21, 30, 31, 32
    if (@($enc.ChassisTypes | Where-Object { $notebookTipos -contains $_ }).Count) { $script:EhNotebook = $true }
    if (Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue) { $script:EhNotebook = $true }

    $script:Inv['Computador'] = '{0} - {1} {2}' -f $env:COMPUTERNAME, $cs.Manufacturer, $cs.Model
    $script:Inv['Tipo'] = $(if ($script:EhNotebook) { 'Notebook' } else { 'Desktop' })
    $script:Inv['Windows'] = '{0} (build {1})' -f $os.Caption, $os.BuildNumber
    $script:Inv['Ligado desde'] = '{0:dd/MM/yyyy HH:mm} ({1})' -f $os.LastBootUpTime, (Format-Duracao ((Get-Date) - $os.LastBootUpTime).TotalSeconds)
    $script:Inv['Processador'] = '{0} - {1} núcleos / {2} threads' -f $cpu.Name.Trim(), $cpu.NumberOfCores, $cpu.NumberOfLogicalProcessors
    $script:Inv['Placa-mãe'] = '{0} {1}' -f $bb.Manufacturer, $bb.Product
    $biosData = $bios.ReleaseDate
    $script:Inv['BIOS'] = '{0} ({1:dd/MM/yyyy})' -f $bios.SMBIOSBIOSVersion, $biosData
    $totalGB = $cs.TotalPhysicalMemory / 1GB
    $script:Inv['Memória RAM'] = '{0:N1} GB ({1} pente(s))' -f $totalGB, $mods.Count
    $script:Modulos = foreach ($m in $mods) {
        [pscustomobject]@{
            Slot = $m.DeviceLocator; Tamanho = '{0:N0} GB' -f ($m.Capacity / 1GB)
            Velocidade = '{0} MHz (configurada {1})' -f $m.Speed, $m.ConfiguredClockSpeed
            Fabricante = "$($m.Manufacturer)".Trim(); Modelo = "$($m.PartNumber)".Trim()
        }
    }
    $script:Gpus = foreach ($g in $gpus) {
        $drvData = $null; try { $drvData = $g.DriverDate } catch {}
        [pscustomobject]@{ Nome = $g.Name; Driver = $g.DriverVersion; DataDriver = $drvData; Resolucao = '{0}x{1}' -f $g.CurrentHorizontalResolution, $g.CurrentVerticalResolution }
    }
    $script:Inv['Placa(s) de vídeo'] = ($gpus | ForEach-Object { $_.Name }) -join ' + '

    # RAM
    if ($totalGB -lt 7.5) {
        $script:Flags.PoucaRam = $true
        Add-Achado ATENCAO 'Memória RAM' ('Pouca memória RAM: {0:N1} GB' -f $totalGB) 'Windows 10/11 com menos de 8 GB fica lento e "travando" com navegador e programas abertos. Recomendado 8-16 GB.'
    }
    if ($mods.Count -eq 1 -and -not $script:EhNotebook) {
        Add-Achado INFO 'Memória RAM' 'Apenas 1 pente de memória (single channel)' 'Com 2 pentes iguais (dual channel) o desempenho melhora, principalmente em vídeo integrado.'
    }
    $tamanhos = @($mods | ForEach-Object { $_.Capacity } | Select-Object -Unique)
    $velocs = @($mods | ForEach-Object { $_.Speed } | Select-Object -Unique)
    if ($mods.Count -gt 1 -and ($tamanhos.Count -gt 1 -or $velocs.Count -gt 1)) {
        Add-Achado INFO 'Memória RAM' 'Pentes de memória diferentes entre si' 'Pentes de tamanhos/velocidades diferentes podem causar instabilidade em algumas placas. Se houver tela azul, teste um pente de cada vez.'
    }
    $usoRam = 100 - ($os.FreePhysicalMemory / $os.TotalVisibleMemorySize * 100)
    if ($usoRam -ge 85) {
        Add-Achado ATENCAO 'Memória RAM' ('Uso de RAM muito alto em repouso: {0:N0}%' -f $usoRam) 'Muitos programas abertos ou em segundo plano. Causa lentidão e travamentos.'
    }

    # Vídeo
    foreach ($g in $gpus) {
        if ($g.Name -match 'Basic Display|Básico|Basico|Microsoft Basic') {
            Add-Achado ATENCAO 'Placa de vídeo' "Driver de vídeo não instalado ($($g.Name))" 'Instale o driver do fabricante (NVIDIA, AMD ou Intel).'
        } elseif ($g.DriverDate -and $g.DriverDate -lt (Get-Date).AddYears(-2)) {
            Add-Achado INFO 'Placa de vídeo' ('Driver de vídeo antigo: {0} ({1:dd/MM/yyyy})' -f $g.Name, $g.DriverDate) 'Atualizar o driver pode resolver travamentos e telas pretas.'
        }
    }

    # BIOS
    if ($biosData -and $biosData -lt (Get-Date).AddYears(-5)) {
        Add-Achado INFO 'Placa-mãe' ('BIOS de {0:yyyy}' -f $biosData) 'BIOS muito antiga. Se houver instabilidade, verifique atualização no site do fabricante.'
    }

    # Disco do sistema - espaço
    $vol = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'"
    if ($vol) {
        $livrePct = $vol.FreeSpace / $vol.Size * 100
        $script:Inv['Disco do sistema'] = '{0} {1:N0} GB livres de {2:N0} GB ({3:N0}%)' -f $env:SystemDrive, ($vol.FreeSpace / 1GB), ($vol.Size / 1GB), $livrePct
        if ($livrePct -lt 5 -or $vol.FreeSpace -lt 5GB) {
            $script:Flags.DiscoCheio = $true
            Add-Achado CRITICO 'Armazenamento' ('Disco {0} quase cheio: {1:N1} GB livres ({2:N0}%)' -f $env:SystemDrive, ($vol.FreeSpace / 1GB), $livrePct) 'Disco cheio causa travamentos, falhas de atualização e lentidão extrema.'
        } elseif ($livrePct -lt 15) {
            $script:Flags.DiscoCheio = $true
            Add-Achado ATENCAO 'Armazenamento' ('Pouco espaço livre em {0}: {1:N0}%' -f $env:SystemDrive, $livrePct) 'Mantenha pelo menos 15-20% livre.'
        }
    }

    # Dispositivos com erro
    try {
        $erros = @(Get-CimInstance Win32_PnPEntity -ErrorAction Stop | Where-Object { $_.ConfigManagerErrorCode -ne 0 -and $_.ConfigManagerErrorCode -ne 22 -and $_.ConfigManagerErrorCode -ne 45 })
        if ($erros.Count) {
            $lista = ($erros | Select-Object -First 10 | ForEach-Object { '{0} (código {1})' -f $(if ($_.Name) { $_.Name } else { $_.DeviceID }), $_.ConfigManagerErrorCode }) -join '; '
            Add-Achado ATENCAO 'Drivers' ("{0} dispositivo(s) com erro no Gerenciador de Dispositivos" -f $erros.Count) "$lista. Código 28 = sem driver; 10/43 = falha ao iniciar/dispositivo com problema."
        } else {
            Add-Achado OK 'Drivers' 'Nenhum dispositivo com erro no Gerenciador de Dispositivos'
        }
    } catch {}

    # Plano de energia
    try {
        $pl = (powercfg /getactivescheme) -join ' '
        if ($pl -match '\((.+)\)') { $script:Inv['Plano de energia'] = $Matches[1] }
        if ($pl -match 'Economi|Power saver') {
            Add-Achado INFO 'Energia' 'Plano de energia em "Economia de energia"' 'Limita o desempenho do processador. Use "Equilibrado" ou "Alto desempenho".'
        }
    } catch {}

    # Bateria
    $bat = @(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue)
    if ($bat.Count) {
        if ($bat[0].BatteryStatus -eq 1) {
            $script:Flags.NaBateria = $true
            Add-Achado ATENCAO 'Energia' 'O notebook está rodando NA BATERIA' 'Ligue o carregador: na bateria o processador é limitado e o resultado do teste de estresse fica distorcido.'
        }
        try {
            $xmlPath = Join-Path $env:TEMP 'diagpc_bateria.xml'
            powercfg /batteryreport /xml /output "$xmlPath" | Out-Null
            [xml]$x = Get-Content $xmlPath -Raw
            foreach ($b in $x.GetElementsByTagName('Battery')) {
                $design = Get-Num $b.DesignCapacity; $full = Get-Num $b.FullChargeCapacity
                if ($design -gt 0 -and $null -ne $full) {
                    $saude = $full / $design * 100
                    $txt = 'Capacidade original {0:N0} mWh, atual {1:N0} mWh, ciclos: {2}' -f $design, $full, $b.CycleCount
                    $script:Inv['Bateria'] = '{0:N0}% de saúde ({1})' -f $saude, $txt
                    if ($saude -lt 50) { Add-Achado CRITICO 'Bateria' ('Bateria muito desgastada: {0:N0}% da capacidade original' -f $saude) "$txt. Pode desligar sozinho fora da tomada. Troca recomendada." }
                    elseif ($saude -lt 75) { Add-Achado ATENCAO 'Bateria' ('Bateria desgastada: {0:N0}% da capacidade original' -f $saude) $txt }
                    else { Add-Achado OK 'Bateria' ('Bateria com {0:N0}% da capacidade original' -f $saude) $txt }
                }
            }
        } catch {}
    }
}

function Get-AnaliseEventos {
    Write-Etapa "Analisando logs do Windows (últimos $DiasLogs dias)"
    $desde = (Get-Date).AddDays(-$DiasLogs)

    # Desligamentos inesperados
    $kp = Get-Eventos 'System' 'Microsoft-Windows-Kernel-Power' @(41) $desde
    if ($kp.Count) {
        $semTela = @($kp | Where-Object { $v = 0; try { $v = [int64]$_.Properties[0].Value } catch {}; $v -eq 0 })
        $datas = ($kp | Select-Object -First 8 | ForEach-Object { $_.TimeCreated.ToString('dd/MM HH:mm') }) -join ', '
        $nivel = $(if ($kp.Count -ge 3) { 'CRITICO' } else { 'ATENCAO' })
        Add-Achado $nivel 'Desligamentos' ('{0} desligamento(s)/reinício(s) inesperado(s) nos últimos {1} dias' -f $kp.Count, $DiasLogs) `
            ('{0} sem tela azul (queda de energia, fonte, superaquecimento, ou alguém segurou o botão de ligar porque travou). Mais recentes: {1}' -f $semTela.Count, $datas)
        $script:Flags.Desligamentos = $kp.Count
        $script:Flags.DesligSemTela = $semTela.Count
        $kp | Select-Object -First 20 | ForEach-Object { Add-Evento $_ 'Desligamento inesperado' }
    } else {
        Add-Achado OK 'Desligamentos' "Nenhum desligamento inesperado registrado nos últimos $DiasLogs dias"
    }

    # Telas azuis
    $bsod = @()
    foreach ($prov in 'Microsoft-Windows-WER-SystemErrorReporting', 'BugCheck') {
        $bsod += Get-Eventos 'System' $prov @(1001) $desde
    }
    $codNomes = @{
        0x0A = 'IRQL_NOT_LESS_OR_EQUAL|driver ou RAM'; 0x19 = 'BAD_POOL_HEADER|driver ou RAM'
        0x1A = 'MEMORY_MANAGEMENT|RAM'; 0x1E = 'KMODE_EXCEPTION_NOT_HANDLED|driver'
        0x24 = 'NTFS_FILE_SYSTEM|disco'; 0x3B = 'SYSTEM_SERVICE_EXCEPTION|driver'
        0x4E = 'PFN_LIST_CORRUPT|RAM'; 0x50 = 'PAGE_FAULT_IN_NONPAGED_AREA|RAM ou driver'
        0x77 = 'KERNEL_STACK_INPAGE_ERROR|disco'; 0x7A = 'KERNEL_DATA_INPAGE_ERROR|disco'
        0x7E = 'SYSTEM_THREAD_EXCEPTION_NOT_HANDLED|driver'; 0x9F = 'DRIVER_POWER_STATE_FAILURE|driver/energia'
        0xC2 = 'BAD_POOL_CALLER|driver'; 0xD1 = 'DRIVER_IRQL_NOT_LESS_OR_EQUAL|driver'
        0xEF = 'CRITICAL_PROCESS_DIED|disco ou sistema'; 0xF4 = 'CRITICAL_OBJECT_TERMINATION|disco'
        0x101 = 'CLOCK_WATCHDOG_TIMEOUT|processador/overclock'; 0x116 = 'VIDEO_TDR_FAILURE|placa de vídeo'
        0x117 = 'VIDEO_TDR_TIMEOUT_DETECTED|placa de vídeo'; 0x119 = 'VIDEO_SCHEDULER_INTERNAL_ERROR|placa de vídeo'
        0x124 = 'WHEA_UNCORRECTABLE_ERROR|hardware (CPU, RAM, tensão, overclock)'; 0x133 = 'DPC_WATCHDOG_VIOLATION|driver ou firmware do SSD'
        0x139 = 'KERNEL_SECURITY_CHECK_FAILURE|driver ou RAM'; 0x13A = 'KERNEL_MODE_HEAP_CORRUPTION|driver'
        0x1E0 = 'VIDEO_TDR|placa de vídeo'; 0xA0 = 'INTERNAL_POWER_ERROR|energia'
    }
    $codigos = @{}
    foreach ($e in $bsod) {
        $txt = "$($e.Message) " + (($e.Properties | ForEach-Object { "$($_.Value)" }) -join ' ')
        $m = [regex]::Match($txt, '0x[0-9a-fA-F]{8}')
        if ($m.Success) {
            $cod = [Convert]::ToInt64($m.Value, 16)
            if (-not $codigos.ContainsKey($cod)) { $codigos[$cod] = 0 }
            $codigos[$cod]++
        }
        Add-Evento $e 'Tela azul (BSOD)'
    }
    $dumps = @(Get-ChildItem "$env:WINDIR\Minidump" -Filter *.dmp -ErrorAction SilentlyContinue)
    if ($bsod.Count -or $dumps.Count) {
        $partes = foreach ($k in $codigos.Keys) {
            $nm = $codNomes[[int]$k]
            $cat = ''
            if ($nm) { $nmP = $nm -split '\|'; $cat = $nmP[1]; $nm = $nmP[0] } else { $nm = 'código não catalogado' }
            if ($cat -match 'RAM') { $script:Flags.BsodRam = $true }
            if ($cat -match 'disco') { $script:Flags.BsodDisco = $true }
            if ($cat -match 'vídeo') { $script:Flags.BsodGpu = $true }
            if ($cat -match 'hardware|processador') { $script:Flags.BsodHw = $true }
            '0x{0:X} {1} ({2}x){3}' -f $k, $nm, $codigos[$k], $(if ($cat) { " -> suspeita: $cat" } else { '' })
        }
        $det = ($partes -join '; ')
        if ($dumps.Count) { $det += ('{0}{1} arquivo(s) de minidump em C:\Windows\Minidump (mais recente {2:dd/MM/yyyy HH:mm}) - analise com WinDbg ou BlueScreenView.' -f $(if ($det) { '. ' } else { '' }), $dumps.Count, ($dumps | Sort-Object LastWriteTime -Descending | Select-Object -First 1).LastWriteTime) }
        $n = [Math]::Max($bsod.Count, $dumps.Count)
        Add-Achado $(if ($n -ge 2) { 'CRITICO' } else { 'ATENCAO' }) 'Tela azul' ('{0} tela(s) azul(is) registrada(s)' -f $n) $det
        $script:Flags.Bsod = $n
    } else {
        Add-Achado OK 'Tela azul' "Nenhuma tela azul registrada nos últimos $DiasLogs dias"
    }

    # WHEA
    $whea = Get-Eventos 'System' 'Microsoft-Windows-WHEA-Logger' $null $desde
    if ($whea.Count) {
        $fatais = @($whea | Where-Object { $_.Level -le 2 })
        $corr = $whea.Count - $fatais.Count
        $ex = ''
        try { $ex = (($whea | Select-Object -First 1).Message -split "`r?`n" | Where-Object { $_ -match 'Component|Componente|Error Source|Origem|Tipo' } | Select-Object -First 3) -join ' / ' } catch {}
        $script:Flags.Whea = $whea.Count
        if ($fatais.Count) {
            $script:Flags.WheaFatal = $true
            Add-Achado CRITICO 'Erro de hardware (WHEA)' ('{0} erro(s) FATAL(is) de hardware e {1} corrigido(s)' -f $fatais.Count, $corr) "O próprio processador/placa reportou erro de hardware. $ex Causas comuns: overclock/XMP, tensão instável, CPU, RAM, placa-mãe ou fonte."
        } elseif ($corr -ge 5) {
            Add-Achado ATENCAO 'Erro de hardware (WHEA)' ('{0} erro(s) de hardware corrigido(s)' -f $corr) "O hardware corrigiu sozinho, mas não deveria acontecer com frequência. $ex Geralmente PCIe (placa de vídeo/SSD NVMe mal encaixado, slot, energia) ou memória."
        } else {
            Add-Achado INFO 'Erro de hardware (WHEA)' ('{0} erro(s) de hardware corrigido(s)' -f $corr) $ex
        }
        $whea | Select-Object -First 15 | ForEach-Object { Add-Evento $_ 'Erro de hardware WHEA' }
    } else {
        Add-Achado OK 'Erro de hardware (WHEA)' 'Nenhum erro de hardware WHEA registrado'
    }

    # Erros de disco
    $graves = @(); $leves = @()
    $graves += Get-Eventos 'System' 'disk' @(7, 51) $desde
    $graves += Get-Eventos 'System' 'Ntfs' @(55) $desde
    $leves += Get-Eventos 'System' 'disk' @(11, 153) $desde
    foreach ($pv in 'storahci', 'stornvme', 'iaStorA', 'iaStorAC', 'iaStorAVC', 'storport') { $leves += Get-Eventos 'System' $pv @(11, 129) $desde }
    if ($graves.Count) {
        $script:Flags.DiscoErros = $true
        $dev = (($graves | ForEach-Object { if ($_.Message -match '(Harddisk\d+)') { $Matches[1] } }) | Select-Object -Unique) -join ', '
        Add-Achado CRITICO 'Erros de disco' ('{0} erro(s) grave(s) de disco (blocos defeituosos / erro de paginação / sistema de arquivos corrompido)' -f $graves.Count) "Dispositivo(s): $dev (Harddisk0 normalmente é o disco do Windows; pendrives/HDs externos também aparecem aqui). Faça backup."
        $graves | Select-Object -First 15 | ForEach-Object { Add-Evento $_ 'Erro de disco' }
    }
    if ($leves.Count) {
        $script:Flags.DiscoAvisos = $leves.Count
        Add-Achado $(if ($leves.Count -ge 10) { 'CRITICO' } else { 'ATENCAO' }) 'Erros de disco' ('{0} aviso(s) de disco (tentativas de leitura repetidas / reset do controlador)' -f $leves.Count) 'Típico de travamentos de alguns segundos. Verifique cabo SATA, porta, firmware do SSD e saúde do disco.'
        $leves | Select-Object -First 15 | ForEach-Object { Add-Evento $_ 'Aviso de disco' }
    }
    if (-not $graves.Count -and -not $leves.Count) { Add-Achado OK 'Erros de disco' 'Nenhum erro de disco nos logs' }

    # Driver de vídeo
    $tdr = Get-Eventos 'System' 'Display' @(4101) $desde
    $nv = @(); foreach ($pv in 'nvlddmkm', 'amdkmdag', 'amdkmdap', 'igfx', 'igfxn') { $nv += @(Get-Eventos 'System' $pv $null $desde | Where-Object { $_.Level -le 2 }) }
    $totalTdr = $tdr.Count + $nv.Count
    if ($totalTdr) {
        $script:Flags.Tdr = $totalTdr
        Add-Achado $(if ($totalTdr -ge 5) { 'CRITICO' } else { 'ATENCAO' }) 'Placa de vídeo' ('Driver de vídeo parou de responder/reiniciou {0} vez(es)' -f $totalTdr) 'Tela preta/piscando ou travamento em jogos. Causas: driver, superaquecimento da GPU, GPU com defeito, overclock ou fonte fraca.'
        @($tdr) + @($nv) | Select-Object -First 15 | ForEach-Object { Add-Evento $_ 'Driver de vídeo' }
    } else {
        Add-Achado OK 'Placa de vídeo' 'Nenhum travamento do driver de vídeo registrado'
    }

    # Limitação térmica pelo firmware
    $thr = Get-Eventos 'System' 'Microsoft-Windows-Kernel-Processor-Power' @(37) $desde
    if ($thr.Count -ge 10) {
        $script:Flags.ThrottleLog = $true
        Add-Achado ATENCAO 'Temperatura' ('Firmware limitou a velocidade do processador {0} vezes' -f $thr.Count) 'Geralmente por temperatura alta (poeira, pasta térmica, cooler) ou limite de energia.'
        $thr | Select-Object -First 5 | ForEach-Object { Add-Evento $_ 'Processador limitado' }
    } elseif ($thr.Count) {
        Add-Achado INFO 'Temperatura' ('Firmware limitou a velocidade do processador {0} vez(es)' -f $thr.Count) ''
    }

    # Programas travando / fechando
    $hang = Get-Eventos 'Application' 'Application Hang' @(1002) $desde
    $crash = Get-Eventos 'Application' 'Application Error' @(1000) $desde
    $resumoApps = {
        param($evs)
        ($evs | ForEach-Object { try { "$($_.Properties[0].Value)" } catch { '?' } } | Group-Object | Sort-Object Count -Descending | Select-Object -First 6 | ForEach-Object { '{0} ({1}x)' -f $_.Name, $_.Count }) -join ', '
    }
    if ($hang.Count) {
        $script:Flags.AppHangs = $hang.Count
        Add-Achado $(if ($hang.Count -ge 15) { 'ATENCAO' } else { 'INFO' }) 'Travamentos' ('{0} programa(s) "não respondendo" registrados' -f $hang.Count) ('Mais frequentes: ' + (& $resumoApps $hang))
    }
    if ($crash.Count) {
        Add-Achado $(if ($crash.Count -ge 30) { 'ATENCAO' } else { 'INFO' }) 'Travamentos' ('{0} programa(s) fecharam com erro' -f $crash.Count) ('Mais frequentes: ' + (& $resumoApps $crash))
    }

    # Resultado do Diagnóstico de Memória do Windows
    $md = Get-Eventos 'System' 'Microsoft-Windows-MemoryDiagnostics-Results' $null (Get-Date).AddDays(-365)
    if ($md.Count) {
        $ult = $md | Sort-Object TimeCreated -Descending | Select-Object -First 1
        if ($ult.Id -eq 1202) {
            $script:Flags.RamErros = $true
            Add-Achado CRITICO 'Memória RAM' ('Diagnóstico de Memória do Windows encontrou ERROS ({0:dd/MM/yyyy})' -f $ult.TimeCreated) 'Teste cada pente separadamente para achar o defeituoso.'
        } elseif ($ult.Id -eq 1201) {
            Add-Achado INFO 'Memória RAM' ('Diagnóstico de Memória do Windows sem erros ({0:dd/MM/yyyy})' -f $ult.TimeCreated) ''
        }
    }
}

function Get-Smartctl {
    foreach ($c in @((Join-Path $ToolsDir 'smartctl.exe'), "$env:ProgramFiles\smartmontools\bin\smartctl.exe")) { if (Test-Path $c) { return $c } }
    $cmd = Get-Command smartctl.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    try {
        Write-Host '   Baixando smartctl (smartmontools)...' -ForegroundColor Gray
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $dest = Join-Path $ToolsDir 'smartctl.exe'
        Invoke-WebRequest -Uri "$RepoRaw/ferramentas/smartctl.exe" -OutFile $dest -UseBasicParsing -TimeoutSec 90 -ErrorAction Stop
        Unblock-File $dest -ErrorAction SilentlyContinue
        return $dest
    } catch {
        Write-Host "   smartctl indisponível ($($_.Exception.Message)). Saúde % só para discos NVMe." -ForegroundColor Yellow
        return $null
    }
}

function Write-SmartLog([string]$t) {
    try { Add-Content -Path (Join-Path $PastaRel 'smart_log.txt') -Value ('[{0:HH:mm:ss}] {1}' -f (Get-Date), $t) -Encoding UTF8 } catch {}
}

function ConvertFrom-JsonSeguro([string]$txt) {
    if (-not $txt) { return $null }
    try { return ($txt | ConvertFrom-Json -ErrorAction Stop) }
    catch {
        Write-SmartLog "ConvertFrom-Json falhou ($($_.Exception.Message)); usando JavaScriptSerializer"
        try {
            Add-Type -AssemblyName System.Web.Extensions -ErrorAction Stop
            $js = New-Object System.Web.Script.Serialization.JavaScriptSerializer
            $js.MaxJsonLength = 67108864
            return $js.DeserializeObject($txt)
        } catch { Write-SmartLog "JavaScriptSerializer falhou: $($_.Exception.Message)"; return $null }
    }
}

function Get-SerialNorm([string]$s) { return ($s -replace '[^0-9A-Za-z]', '').ToUpperInvariant() }

function Get-SmartAttr($j, [int]$id) {
    foreach ($a in @($j.ata_smart_attributes.table)) { if ($a.id -eq $id) { return $a } }
    return $null
}

# Calcula a saúde em % (estilo HD Sentinel) a partir do JSON do smartctl
function Get-SaudePct($j) {
    $motivos = New-Object System.Collections.Generic.List[string]
    $saude = 100.0
    $ehNvme = ("$($j.device.protocol)" -eq 'NVMe') -or ($null -ne $j.nvme_smart_health_information_log)
    $ehSsd = $ehNvme -or ($j.rotation_rate -eq 0)

    if ($ehNvme) {
        $n = $j.nvme_smart_health_information_log
        if ($n) {
            if ($null -ne $n.percentage_used) {
                $saude = 100 - [Math]::Min(100, [double]$n.percentage_used)
                if ($n.percentage_used -gt 0) { $motivos.Add("desgaste $($n.percentage_used)%") }
            }
            if ($null -ne $n.available_spare -and $n.available_spare -lt 100) {
                $saude = [Math]::Min($saude, [double]$n.available_spare)
                $motivos.Add("área reserva $($n.available_spare)%")
            }
            if ($n.media_errors -gt 0) {
                $saude -= 5 + [Math]::Min(45, [double]$n.media_errors)
                $motivos.Add("$($n.media_errors) erro(s) de mídia")
            }
            $cw = [int]$n.critical_warning
            if ($cw -band 1) { $saude = [Math]::Min($saude, 10); $motivos.Add('reserva abaixo do limite') }
            if ($cw -band 4) { $saude = [Math]::Min($saude, 20); $motivos.Add('confiabilidade degradada') }
            if ($cw -band 8) { $saude = [Math]::Min($saude, 1); $motivos.Add('SSD em modo somente leitura') }
        }
    } else {
        if ($ehSsd) {
            # 1) estatística padrão "Percentage Used Endurance Indicator"
            $usado = $null
            foreach ($pg in @($j.ata_device_statistics.pages)) {
                foreach ($e in @($pg.table)) { if ($e.name -match 'Percentage Used Endurance') { $usado = [double]$e.value } }
            }
            if ($null -ne $usado) {
                $saude = 100 - [Math]::Min(100, $usado)
                if ($usado -gt 0) { $motivos.Add("desgaste $usado%") }
            } else {
                # 2) atributo de vida útil do fabricante (valor normalizado = % restante)
                foreach ($id in 231, 202, 169, 233, 177, 248, 173) {
                    $a = Get-SmartAttr $j $id
                    if ($a -and "$($a.name)" -match 'Life|Wear|Endurance|Remain' -and $a.value -ge 0 -and $a.value -le 100) {
                        $saude = [double]$a.value
                        if ($a.value -lt 100) { $motivos.Add("vida útil restante $($a.value)% (atributo $id)") }
                        break
                    }
                }
            }
        }
        # setores defeituosos e erros (HD e SSD SATA)
        $raw = { param($id) $a = Get-SmartAttr $j $id; if ($a) { [double]$a.raw.value } else { 0 } }
        $r5 = & $raw 5; $r197 = & $raw 197; $r198 = & $raw 198; $r187 = & $raw 187; $r10 = & $raw 10
        $pen = [Math]::Min(200, $r5) * 0.5 + [Math]::Min(100, $r197) * 2 + [Math]::Min(100, $r198) * 2 + [Math]::Min(100, $r187) * 1
        if ($r10 -gt 0 -and -not $ehSsd) { $pen += 10; $motivos.Add("$r10 falha(s) de rotação do motor") }
        if ($r5 -gt 0) { $motivos.Add("$r5 setor(es) realocado(s)") }
        if ($r197 -gt 0) { $motivos.Add("$r197 setor(es) pendente(s)") }
        if ($r198 -gt 0) { $motivos.Add("$r198 setor(es) incorrigível(is)") }
        if ($r187 -gt 0) { $motivos.Add("$r187 erro(s) não corrigido(s) reportado(s)") }
        if ($pen -gt 0 -and $pen -lt 3) { $pen = 3 }
        $saude -= $pen
        foreach ($a in @($j.ata_smart_attributes.table)) {
            if ("$($a.when_failed)" -eq 'now') { $saude = [Math]::Min($saude, 5); $motivos.Add("atributo $($a.id) $($a.name) abaixo do limite do fabricante") }
        }
    }
    if ($j.smart_status -and $j.smart_status.passed -eq $false) { $saude = [Math]::Min($saude, 1); $motivos.Add('SMART reprovado') }
    $saude = [int][Math]::Round([Math]::Max(0, [Math]::Min(100, $saude)))
    return [pscustomobject]@{ Pct = $saude; Motivos = ($motivos -join ', '); Ssd = $ehSsd }
}

function Get-RotuloSaude([int]$p) {
    if ($p -ge 90) { return 'Excelente' }
    if ($p -ge 80) { return 'Boa' }
    if ($p -ge 50) { return 'Atenção' }
    return 'Ruim'
}

function Get-SaudeArmazenamento {
    Write-Etapa 'Verificando saúde dos discos (SMART)'
    $sysDisk = $null
    try { $sysDisk = (Get-Partition -DriveLetter $env:SystemDrive.TrimEnd(':') -ErrorAction Stop).DiskNumber } catch {}
    $pds = @(Get-PhysicalDisk -ErrorAction SilentlyContinue)
    foreach ($d in $pds) {
        $rc = $null
        try { $rc = $d | Get-StorageReliabilityCounter -ErrorAction Stop } catch {}
        $nome = "$($d.FriendlyName)".Trim()
        $ehSistema = ("$($d.DeviceId)" -eq "$sysDisk")
        $row = [pscustomobject]@{
            Disco = $nome + $(if ($ehSistema) { ' (Windows)' } else { '' })
            Nome = $nome; Serial = (Get-SerialNorm "$($d.SerialNumber)")
            Tipo = "$($d.MediaType)"; Barramento = "$($d.BusType)"
            Tamanho = '{0:N0} GB' -f ($d.Size / 1GB)
            SaudePct = $null; SaudeRotulo = '--'; SaudeMotivo = ''
            Saude = "$($d.HealthStatus)"; Status = ($d.OperationalStatus -join ', ')
            Temperatura = $(if ($rc -and $rc.Temperature) { "$($rc.Temperature) °C" } else { '--' })
            Desgaste = $(if ($rc -and $null -ne $rc.Wear) { "$($rc.Wear)%" } else { '--' })
            ErrosNaoCorrigidos = $(if ($rc) { [int64]$rc.ReadErrorsUncorrected + [int64]$rc.WriteErrorsUncorrected } else { '--' })
            HorasLigado = $(if ($rc -and $rc.PowerOnHours) { $rc.PowerOnHours } else { '--' })
            WearWin = $(if ($rc) { $rc.Wear } else { $null })
        }
        $script:Discos.Add($row)
        if ("$($d.HealthStatus)" -eq 'Unhealthy') {
            $script:Flags.SmartRuim = $true
            Add-Achado CRITICO 'Saúde do disco' "Disco $nome com status do Windows RUIM (Unhealthy)" 'O disco está falhando. Faça backup imediatamente e substitua.'
        } elseif ("$($d.HealthStatus)" -eq 'Warning') {
            $script:Flags.SmartRuim = $true
            Add-Achado CRITICO 'Saúde do disco' "Disco $nome com ALERTA do Windows (Warning)" "Status: $($row.Status). Faça backup e planeje a troca."
        }
        if ($rc) {
            if ($rc.Temperature -ge $LIM.DiscoCritico) { Add-Achado CRITICO 'Temperatura' "Disco $nome muito quente em repouso: $($rc.Temperature) °C" 'SSD NVMe sem dissipador/ventilação ou HD com problema.' }
            elseif ($rc.Temperature -ge $LIM.DiscoAtencao) { Add-Achado ATENCAO 'Temperatura' "Disco $nome quente: $($rc.Temperature) °C" '' }
        }
        if ($ehSistema -and "$($d.MediaType)" -eq 'HDD') {
            $script:Flags.HddSistema = $true
            Add-Achado ATENCAO 'Desempenho' "Windows instalado em HD mecânico ($nome)" 'Causa número 1 de lentidão e "travadinhas" no Windows 10/11. Troca por SSD resolve.'
        }
    }
    try {
        $fp = @(Get-CimInstance -Namespace root/wmi -ClassName MSStorageDriver_FailurePredictStatus -ErrorAction Stop | Where-Object { $_.PredictFailure })
        foreach ($f in $fp) { $script:Flags.SmartRuim = $true; Add-Achado CRITICO 'Saúde do disco' 'SMART prevê FALHA iminente de um disco' "$($f.InstanceName). Faça backup imediatamente." }
    } catch {}

    # smartctl: atributos completos + saúde em %
    foreach ($r in $script:Discos) { Write-SmartLog ("Windows: {0} | tipo {1} | barramento {2} | serial {3} | status {4} | desgaste {5}" -f $r.Nome, $r.Tipo, $r.Barramento, $r.Serial, $r.Saude, $r.Desgaste) }
    $lidosSmart = 0
    $sc = Get-Smartctl
    Write-SmartLog "smartctl: $(if ($sc) { $sc } else { 'indisponível' })"
    if ($sc) {
        $scanTxt = ''
        try { $scanTxt = (& $sc --scan-open -j 2>&1 | ForEach-Object { "$_" }) -join "`n" } catch { Write-SmartLog "scan falhou: $($_.Exception.Message)" }
        Write-SmartLog "scan (código $LASTEXITCODE): $scanTxt"
        $scan = ConvertFrom-JsonSeguro $scanTxt
        foreach ($dev in @($scan.devices)) {
            if (-not $dev) { continue }
            try {
                $argsSc = @('-a', '-j', '-d', "$($dev.type)", "$($dev.name)")
                if ("$($dev.type)" -notmatch 'nvme') { $argsSc = @('-a', '-l', 'devstat', '-j', '-d', "$($dev.type)", "$($dev.name)") }
                $txt = (& $sc @argsSc 2>$null | ForEach-Object { "$_" }) -join "`n"
                Write-SmartLog ("{0} ({1}) código {2}, {3} caracteres" -f $dev.name, $dev.type, $LASTEXITCODE, $txt.Length)
                $j = ConvertFrom-JsonSeguro $txt
                if (-not $j -or (-not $j.ata_smart_attributes -and -not $j.nvme_smart_health_information_log)) {
                    $msgs = ''
                    try { $msgs = (@($j.smartctl.messages) | ForEach-Object { $_.string }) -join ' / ' } catch {}
                    Write-SmartLog "  sem dados SMART. $msgs"
                    continue
                }
                $nm = "$($j.model_name)".Trim()
                if (-not $nm) { $nm = "$($dev.name)" }

                # associa ao disco do Windows pelo número de série (ou modelo)
                $ser = Get-SerialNorm "$($j.serial_number)"
                $row = $script:Discos | Where-Object { $ser -and $_.Serial -and ($_.Serial -eq $ser -or $_.Serial.Contains($ser) -or $ser.Contains($_.Serial)) } | Select-Object -First 1
                if (-not $row) { $row = $script:Discos | Where-Object { $null -eq $_.SaudePct -and $nm -and ($_.Nome -like "*$nm*" -or $nm -like "*$($_.Nome)*") } | Select-Object -First 1 }
                if (-not $row) {
                    $row = [pscustomobject]@{
                        Disco = $nm; Nome = $nm; Serial = $ser; Tipo = ''; Barramento = "$($dev.type)"
                        Tamanho = $(if ($j.user_capacity.bytes) { '{0:N0} GB' -f ($j.user_capacity.bytes / 1GB) } else { '--' })
                        SaudePct = $null; SaudeRotulo = '--'; SaudeMotivo = ''; Saude = '--'; Status = ''
                        Temperatura = '--'; Desgaste = '--'; ErrosNaoCorrigidos = '--'; HorasLigado = '--'; WearWin = $null
                    }
                    $script:Discos.Add($row)
                }
                $h = Get-SaudePct $j
                $lidosSmart++
                Write-SmartLog "  $nm (serial $ser): saúde $($h.Pct)% - $($h.Motivos)"
                $row.SaudePct = $h.Pct; $row.SaudeRotulo = Get-RotuloSaude $h.Pct; $row.SaudeMotivo = $h.Motivos
                if ($row.Tipo -in '', 'Unspecified') { $row.Tipo = $(if ($h.Ssd) { 'SSD' } else { 'HDD' }) }
                if ($row.Temperatura -eq '--' -and $j.temperature.current) { $row.Temperatura = "$($j.temperature.current) °C" }
                if ($row.HorasLigado -eq '--' -and $j.power_on_time.hours) { $row.HorasLigado = $j.power_on_time.hours }

                foreach ($at in @($j.ata_smart_attributes.table)) {
                    if (-not $at) { continue }
                    $rv = [int64]$at.raw.value
                    switch ([int]$at.id) {
                        5 { if ($rv -gt 0) { $script:Flags.SmartRuim = $true; Add-Achado $(if ($rv -gt 50) { 'CRITICO' } else { 'ATENCAO' }) 'Saúde do disco' "$nm - $rv setor(es) realocado(s)" 'Setores defeituosos já substituídos. Se aumentar, o disco está morrendo.' } }
                        197 { if ($rv -gt 0) { $script:Flags.SmartRuim = $true; Add-Achado CRITICO 'Saúde do disco' "$nm - $rv setor(es) pendente(s)" 'Setores instáveis/ilegíveis: causa travamentos longos.' } }
                        198 { if ($rv -gt 0) { $script:Flags.SmartRuim = $true; Add-Achado CRITICO 'Saúde do disco' "$nm - $rv setor(es) incorrigível(is)" '' } }
                        199 { if ($rv -gt 0) { Add-Achado ATENCAO 'Saúde do disco' "$nm - $rv erro(s) de comunicação (CRC)" 'Troque o cabo SATA ou a porta. Não reduz a saúde do disco.' } }
                    }
                }
            } catch { Write-SmartLog "  erro em $($dev.name): $($_.Exception.Message)" }
        }
    }

    # LibreHardwareMonitor: segunda fonte (NVMe "Percentage Used", SATA "Remaining Life")
    if ($script:LHM) {
        try {
            foreach ($hw in $script:LHM.Hardware) {
                if ($hw.HardwareType.ToString() -ne 'Storage') { continue }
                $hw.Update()
                $nmL = "$($hw.Name)".Trim()
                $row = $script:Discos | Where-Object { $_.Nome -like "*$nmL*" -or $nmL -like "*$($_.Nome)*" } | Select-Object -First 1
                $sens = @($hw.Sensors)
                Write-SmartLog ("LHM: {0} -> {1}" -f $nmL, (($sens | ForEach-Object { '{0}={1}' -f $_.Name, $_.Value }) -join '; '))
                if (-not $row) { continue }
                $tmp = Select-TempDisco $sens
                if ($row.Temperatura -eq '--' -and $tmp) { $row.Temperatura = '{0:N0} °C' -f $tmp.Value }
                if ($null -ne $row.SaudePct) { continue }
                $usado = $sens | Where-Object { $_.Name -eq 'Percentage Used' -and $null -ne $_.Value } | Select-Object -First 1
                $resta = $sens | Where-Object { $_.Name -eq 'Remaining Life' -and $null -ne $_.Value } | Select-Object -First 1
                $spare = $sens | Where-Object { $_.Name -eq 'Available Spare' -and $null -ne $_.Value } | Select-Object -First 1
                $p = $null; $mot = @()
                if ($usado) { $p = 100 - [Math]::Min(100, [double]$usado.Value); if ($usado.Value -gt 0) { $mot += ('desgaste {0:N0}%' -f $usado.Value) } }
                elseif ($resta) { $p = [Math]::Min(100, [double]$resta.Value); if ($p -lt 100) { $mot += ('vida útil restante {0:N0}%' -f $resta.Value) } }
                if ($null -ne $p -and $spare -and $spare.Value -lt 100) { $p = [Math]::Min($p, [double]$spare.Value); $mot += ('área reserva {0:N0}%' -f $spare.Value) }
                if ($null -ne $p) {
                    $p = [int][Math]::Round([Math]::Max(0, $p))
                    $row.SaudePct = $p; $row.SaudeRotulo = Get-RotuloSaude $p
                    $row.SaudeMotivo = (@($mot) + 'fonte: LibreHardwareMonitor') -join ', '
                    $lidosSmart++
                }
            }
        } catch { Write-SmartLog "LHM storage erro: $($_.Exception.Message)" }
    }

    # sem smartctl: usa o desgaste informado pelo Windows (normalmente só NVMe)
    foreach ($row in $script:Discos) {
        if ($null -eq $row.SaudePct -and $null -ne $row.WearWin) {
            $p = 100 - [Math]::Min(100, [int]$row.WearWin)
            if ($row.ErrosNaoCorrigidos -is [int64] -and $row.ErrosNaoCorrigidos -gt 0) { $p = [Math]::Max(0, $p - 5 - [Math]::Min(45, $row.ErrosNaoCorrigidos)) }
            $row.SaudePct = $p; $row.SaudeRotulo = Get-RotuloSaude $p
            $row.SaudeMotivo = $(if ($row.WearWin -gt 0) { "desgaste $($row.WearWin)% (Windows)" } else { '' })
        }
    }

    $semDados = @($script:Discos | Where-Object { $null -eq $_.SaudePct })
    if ($semDados.Count) {
        $raid = @($semDados | Where-Object { $_.Barramento -match 'RAID' })
        $det = 'Veja smart_log.txt na pasta do relatório.'
        if ($raid.Count) { $det = 'O disco está atrás de uma controladora Intel RST/VMD (modo RAID), que bloqueia a leitura do SMART. Programas como CrystalDiskInfo também costumam não ler nesse caso. ' + $det }
        Add-Achado INFO 'Saúde do disco' ('Saúde em % indisponível para: {0}' -f (($semDados | ForEach-Object { $_.Nome }) -join ', ')) $det
    }

    # resultado por disco
    foreach ($row in $script:Discos) {
        if ($null -eq $row.SaudePct) { continue }
        $tit = 'Disco {0}: saúde {1}% ({2})' -f $row.Nome, $row.SaudePct, $row.SaudeRotulo
        $det = $(if ($row.SaudeMotivo) { "Motivo: $($row.SaudeMotivo)." } else { 'Nenhum desgaste ou defeito registrado.' })
        if ($row.SaudePct -lt 50) {
            $script:Flags.SmartRuim = $true
            Add-Achado CRITICO 'Saúde do disco' $tit "$det Faça backup imediatamente e substitua o disco."
        } elseif ($row.SaudePct -lt 80) {
            Add-Achado ATENCAO 'Saúde do disco' $tit "$det Acompanhe e planeje a troca."
        } else {
            Add-Achado OK 'Saúde do disco' $tit $det
        }
    }
}

# ---------------------------------------------------------------------------
#  Avaliação das etapas
# ---------------------------------------------------------------------------
function Test-TempCpu($max, [string]$contexto) {
    if ($null -eq $max) { return }
    $obsNb = $(if ($script:EhNotebook) { ' Em notebooks é comum chegar perto disso, mas indica refrigeração no limite.' } else { '' })
    if ($max -ge $LIM.CpuCritico) {
        $script:Flags.CpuQuente = $true
        Add-Achado CRITICO 'Temperatura' ('Processador SUPERAQUECENDO: {0:N0} °C {1}' -f $max, $contexto) "Limite típico 95-105 °C: o processador reduz a velocidade e pode desligar o PC. Limpeza, troca de pasta térmica e verificação do cooler.$obsNb"
    } elseif ($max -ge $LIM.CpuAtencao) {
        $script:Flags.CpuMorno = $true
        Add-Achado ATENCAO 'Temperatura' ('Processador quente: {0:N0} °C {1}' -f $max, $contexto) "Recomenda-se limpeza e troca da pasta térmica.$obsNb"
    } else {
        Add-Achado OK 'Temperatura' ('Processador: máximo de {0:N0} °C {1}' -f $max, $contexto)
    }
}

function Test-TempGpu($st, [string]$contexto) {
    if ($null -ne $st.GpuTempMax) {
        if ($st.GpuTempMax -ge $LIM.GpuCritico) {
            $script:Flags.GpuQuente = $true
            Add-Achado CRITICO 'Temperatura' ('Placa de vídeo SUPERAQUECENDO: {0:N0} °C {1}' -f $st.GpuTempMax, $contexto) 'Limpeza, verificação das ventoinhas da placa e troca de pasta/thermal pads.'
        } elseif ($st.GpuTempMax -ge $LIM.GpuAtencao) {
            $script:Flags.GpuMorno = $true
            Add-Achado ATENCAO 'Temperatura' ('Placa de vídeo quente: {0:N0} °C {1}' -f $st.GpuTempMax, $contexto) 'Verifique poeira e ventoinhas.'
        } else {
            Add-Achado OK 'Temperatura' ('Placa de vídeo: máximo de {0:N0} °C {1}' -f $st.GpuTempMax, $contexto)
        }
    }
    if ($null -ne $st.GpuHotspotMax) {
        if ($st.GpuHotspotMax -ge $LIM.HotspotCritico) { $script:Flags.GpuQuente = $true; Add-Achado CRITICO 'Temperatura' ('Hot spot da GPU em {0:N0} °C {1}' -f $st.GpuHotspotMax, $contexto) 'Pasta térmica da GPU ressecada ou mal aplicada.' }
        elseif ($st.GpuHotspotMax -ge $LIM.HotspotAtencao) { Add-Achado ATENCAO 'Temperatura' ('Hot spot da GPU em {0:N0} °C {1}' -f $st.GpuHotspotMax, $contexto) '' }
        elseif ($null -ne $st.GpuTempMax -and ($st.GpuHotspotMax - $st.GpuTempMax) -ge 25) { Add-Achado ATENCAO 'Temperatura' ('Diferença grande entre núcleo e hot spot da GPU: {0:N0} °C' -f ($st.GpuHotspotMax - $st.GpuTempMax)) 'Sinal clássico de pasta térmica ruim na placa de vídeo.' }
    }
}

function Test-Throttling([string]$fase) {
    $a = @($script:Amostras | Where-Object { $_.Fase -eq $fase -and $_.CpuLoad -ge 85 -and $null -ne $_.CpuPerf })
    if ($a.Count -lt 12) { return }
    $ini = ($a | Select-Object -First 5 | Measure-Object CpuPerf -Average).Average
    $fim = ($a | Select-Object -Last ([int]($a.Count / 2)) | Measure-Object CpuPerf -Average).Average
    if ($ini -gt 0) {
        $queda = ($ini - $fim) / $ini * 100
        if ($queda -ge 20) {
            $script:Flags.Throttle = $true
            Add-Achado ATENCAO 'Desempenho' ('Processador perdeu {0:N0}% da velocidade durante a carga ({1:N0}% -> {2:N0}% da nominal)' -f $queda, $ini, $fim) 'Thermal throttling (aquecimento) ou limite de energia (fonte/carregador/VRM).'
        }
    }
    if ($fim -lt 50 -and -not $script:Flags.NaBateria) {
        $script:Flags.Throttle = $true
        Add-Achado ATENCAO 'Desempenho' ('Processador rodando a {0:N0}% da velocidade nominal sob carga máxima' -f $fim) 'Muito abaixo do normal: superaquecimento, plano de energia, carregador de notebook errado/fraco ou BIOS limitando.'
    }
}

function Test-EventosDuranteTeste {
    if (-not $script:InicioTestes) { return }
    $d = $script:InicioTestes
    $whea = Get-Eventos 'System' 'Microsoft-Windows-WHEA-Logger' $null $d
    if ($whea.Count) { $script:Flags.WheaFatal = $true; Add-Achado CRITICO 'Erro de hardware (WHEA)' ('{0} erro(s) de hardware aconteceram DURANTE o teste' -f $whea.Count) 'Hardware instável sob carga.' }
    $tdr = Get-Eventos 'System' 'Display' @(4101) $d
    if ($tdr.Count) { $script:Flags.Tdr = 1 + [int]$script:Flags.Tdr; Add-Achado CRITICO 'Placa de vídeo' ('O driver de vídeo travou/reiniciou {0} vez(es) DURANTE o teste' -f $tdr.Count) 'Placa de vídeo instável sob carga (temperatura, defeito, driver ou fonte).' }
    $dk = @(); $dk += Get-Eventos 'System' 'disk' @(7, 51, 153) $d
    foreach ($pv in 'storahci', 'stornvme') { $dk += Get-Eventos 'System' $pv @(129) $d }
    if ($dk.Count) { $script:Flags.DiscoErros = $true; Add-Achado CRITICO 'Erros de disco' ('{0} erro(s) de disco DURANTE o teste' -f $dk.Count) '' }
    @($whea) + @($tdr) + @($dk) | Where-Object { $_ } | ForEach-Object { Add-Evento $_ 'Durante o teste' }
}

# ---------------------------------------------------------------------------
#  Conclusões
# ---------------------------------------------------------------------------
function Get-Conclusoes {
    $F = $script:Flags
    $C = $script:Conclusoes
    $quente = $F.CpuQuente -or $F.GpuQuente
    if ($F.DesligouNoTeste) {
        if ($F.QuenteAoDesligar) { $C.Add("O PC desligou durante o teste anterior com temperatura alta ($(Fmt $F.TempAoDesligar '°C')): SUPERAQUECIMENTO é a causa mais provável. Limpeza completa, pasta térmica nova e conferir coolers.") }
        elseif ($F.FaseDesligou -eq 'Uso: Picos') { $C.Add('O PC desligou no uso simulado bem nos PICOS de carga, sem temperatura alta: forte suspeita de FONTE (não aguenta a subida brusca de consumo) ou VRM da placa-mãe.') }
        elseif ($F.FaseDesligou -eq 'Uso: Ocioso') { $C.Add('O PC desligou/reiniciou no uso simulado com o PC OCIOSO: suspeite de estados de economia de energia (C-States), BIOS/chipset desatualizados ou fonte com problema em carga baixa.') }
        else { $C.Add('O PC desligou durante o teste anterior SEM temperatura alta: forte suspeita de FONTE (fraca, defeituosa ou genérica), alimentação (tomada/estabilizador/filtro) ou placa-mãe/VRM.') }
    }
    if ($F.Desligamentos -and $F.DesligSemTela) {
        if ($quente) { $C.Add('Desligamentos sem tela azul + temperaturas críticas no teste: provável SUPERAQUECIMENTO.') }
        elseif ($F.Emergencia) { $C.Add('Temperatura chegou ao nível de emergência no teste: resolva a refrigeração antes de qualquer outra coisa.') }
        elseif (-not @($script:Fases | Where-Object { $_.Nome -match 'Estresse|combinado' }).Count) { $C.Add('Há desligamentos sem tela azul nos logs, mas nenhum teste de estresse foi feito nesta execução: rode o modo Completo para ver se é superaquecimento ou fonte.') }
        else { $C.Add('Desligamentos sem tela azul, mas as temperaturas ficaram normais e o PC aguentou o teste: verifique fonte (falha intermitente), cabo de força, tomada/estabilizador, botão power e se o usuário está forçando o desligamento depois de travar.') }
    }
    $cu = Get-ConclusaoUso; if ($cu) { $C.Add($cu) }
    if ($F.RamErros -or $F.BsodRam) { $C.Add('MEMÓRIA RAM suspeita: teste um pente por vez, limpe os contatos (borracha), desative XMP/DOCP na BIOS. Para confirmar, use MemTest86 em pendrive.') }
    if ($F.DiscoErros -or $F.SmartRuim -or $F.BsodDisco) { $C.Add('SSD/HD com problema: faça BACKUP imediatamente e substitua. Em SATA, troque o cabo antes de condenar o disco.') }
    elseif ($F.DiscoAvisos) { $C.Add('Avisos de disco nos logs (resets/retentativas) explicam travamentos de alguns segundos: cabo SATA, firmware do SSD, modo AHCI e saúde do disco.') }
    if ($F.FonteRuim) { $C.Add('FONTE com tensão fora do padrão ATX: troque a fonte (ou teste com outra) antes de qualquer outro reparo. Tensão errada causa desligamentos, travamentos e pode danificar componentes.') }
    if ($F.Latencia) { $C.Add('Latência alta do sistema (travadinhas, áudio estalando): atualize/reinstale drivers de Wi-Fi, som e chipset; use o LatencyMon para achar o culpado.') }
    if ($F.VramErros) { $C.Add('MEMÓRIA DE VÍDEO (VRAM) com defeito - FAIL: chip de memória, solda (reballing/troca de chip), superaquecimento das memórias ou overclock de memória. Sintomas típicos: artefatos, tela preta, travamento em jogos, erro 43.') }
    if ($F.Tdr -or $F.BsodGpu -or $F.GpuFalhou) { $C.Add('PLACA DE VÍDEO/driver: reinstale o driver limpo (DDU + driver novo do site). Se continuar com temperatura normal, suspeite da GPU ou da fonte.') }
    if ($F.CpuErros -or $F.WheaFatal -or $F.BsodHw) { $C.Add('INSTABILIDADE de hardware: remova overclock/undervolt, restaure padrões da BIOS (e atualize a BIOS). Persistindo: CPU, placa-mãe ou fonte.') }
    if ($quente -or $F.Throttle -or $F.CpuMorno -or $F.GpuMorno -or $F.ThrottleLog) { $C.Add('REFRIGERAÇÃO: limpeza de poeira, pasta térmica nova, conferir se todas as ventoinhas giram (e o fluxo de ar do gabinete).') }
    if ($F.HddSistema) { $C.Add('Lentidão/travadinhas: Windows em HD mecânico. Trocar por SSD é a melhoria mais efetiva.') }
    if ($F.PoucaRam) { $C.Add('Pouca RAM: upgrade para 8-16 GB.') }
    if ($F.DiscoCheio) { $C.Add('Libere espaço no disco do sistema (Limpeza de Disco, arquivos temporários, desinstalar programas).') }
    if ($F.AppHangs -ge 15 -and -not $C.Count) { $C.Add('Muitos programas "não respondendo", sem falha de hardware detectada: provável causa de software (programas em segundo plano, antivírus, Windows corrompido). Rode "sfc /scannow" e "DISM /Online /Cleanup-Image /RestoreHealth".') }
    if (-not $C.Count) { $C.Add('Nenhum problema de hardware encontrado nos testes. Se o defeito relatado continuar, suspeite de software/drivers (sfc /scannow, DISM, drivers atualizados) ou de falha intermitente: rode o modo Completo com mais tempo (60 min).') }
}

# ---------------------------------------------------------------------------
#  Relatório
# ---------------------------------------------------------------------------
function New-GraficoSvg {
    $a = $script:Amostras.ToArray()
    if ($a.Count -lt 3) { return '' }
    $W = 1000; $H = 260; $padL = 40; $padB = 22; $padT = 10
    $ymin = 20; $ymax = 110
    $n = $a.Count
    $X = { param($i) $padL + ($W - $padL - 10) * $i / ($n - 1) }
    $Y = { param($v) $padT + ($H - $padT - $padB) * (1 - ([Math]::Min($ymax, [Math]::Max($ymin, $v)) - $ymin) / ($ymax - $ymin)) }
    $Yl = { param($v) $padT + ($H - $padT - $padB) * (1 - [Math]::Min(100, [Math]::Max(0, $v)) / 100) }
    $sb = New-Object Text.StringBuilder
    [void]$sb.Append("<svg viewBox='0 0 $W $H' class='graf' xmlns='http://www.w3.org/2000/svg'>")
    foreach ($t in 30, 50, 70, 90, 110) {
        $yy = (& $Y $t).ToString('0.#', $Cult)
        [void]$sb.Append("<line x1='$padL' x2='$($W-10)' y1='$yy' y2='$yy' stroke='#e3e6ea'/><text x='4' y='$yy' font-size='11' fill='#888' dy='4'>$t°</text>")
    }
    $fasePrev = $null
    for ($i = 0; $i -lt $n; $i++) {
        if ($a[$i].Fase -ne $fasePrev) {
            $xx = (& $X $i).ToString('0.#', $Cult)
            [void]$sb.Append("<line x1='$xx' x2='$xx' y1='$padT' y2='$($H-$padB)' stroke='#b9c0c8' stroke-dasharray='3,3'/><text x='$xx' y='$($H-6)' font-size='10' fill='#666' dx='3'>$(HtmlEnc $a[$i].Fase)</text>")
            $fasePrev = $a[$i].Fase
        }
    }
    $series = @(
        @{ P = 'CpuLoad'; Cor = '#c9ced6'; Esc = $Yl; W = 1.2 },
        @{ P = 'CpuTemp'; Cor = '#d9363e'; Esc = $Y; W = 2 },
        @{ P = 'GpuTemp'; Cor = '#2f6fdb'; Esc = $Y; W = 2 }
    )
    foreach ($s in $series) {
        $pts = for ($i = 0; $i -lt $n; $i++) {
            $v = $a[$i].($s.P)
            if ($null -ne $v) { '{0},{1}' -f (& $X $i).ToString('0.#', $Cult), (& $s.Esc $v).ToString('0.#', $Cult) }
        }
        if (@($pts).Count -gt 1) { [void]$sb.Append("<polyline fill='none' stroke='$($s.Cor)' stroke-width='$($s.W)' points='$($pts -join ' ')'/>") }
    }
    [void]$sb.Append('</svg>')
    return $sb.ToString()
}

function New-Relatorio {
    Write-Etapa 'Gerando relatório'
    $ordem = @{ CRITICO = 0; ATENCAO = 1; INFO = 2; OK = 3 }
    $achados = @($script:Achados | Sort-Object { $ordem[$_.Nivel] })
    $nCrit = @($achados | Where-Object Nivel -eq 'CRITICO').Count
    $nAt = @($achados | Where-Object Nivel -eq 'ATENCAO').Count
    if ($nCrit) { $veredito = "PROBLEMAS ENCONTRADOS: $nCrit crítico(s), $nAt ponto(s) de atenção"; $vcls = 'crit' }
    elseif ($nAt) { $veredito = "$nAt ponto(s) de atenção - nenhum problema crítico"; $vcls = 'aten' }
    else { $veredito = 'Nenhum problema encontrado'; $vcls = 'ok' }
    $script:Veredito = $veredito; $script:VereditoCls = $vcls
    $dur = Format-Duracao ((Get-Date) - $script:InicioGeral).TotalSeconds
    $rotulo = @{ CRITICO = 'CRÍTICO'; ATENCAO = 'ATENÇÃO'; INFO = 'INFO'; OK = 'OK' }

    $nOk = @($achados | Where-Object Nivel -eq 'OK').Count
    $sb = New-Object Text.StringBuilder
    [void]$sb.Append(@"
<!DOCTYPE html><html lang="pt-BR"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>DiagPC - $(HtmlEnc $env:COMPUTERNAME)</title>
<style>
body{font-family:"Segoe UI",Roboto,Arial,sans-serif;background:#f3f5f8;color:#1d2330;margin:0;padding:24px}
.box{max-width:1080px;margin:0 auto}
.cab{display:flex;justify-content:space-between;align-items:center;background:#2f5fd0;color:#fff;border-radius:12px;padding:16px 22px}
.cab h1{margin:0;font-size:24px}.cab .marca{font-size:12px;opacity:.9;margin-top:2px}
.cab .meta{text-align:right;font-size:12.5px;line-height:1.5;opacity:.97}
h2{font-size:18px;margin:28px 0 10px;border-bottom:2px solid #dde2e8;padding-bottom:6px}
.resumo{display:flex;gap:12px;margin:16px 0;flex-wrap:wrap}
.card{flex:1;min-width:120px;background:#fff;border-radius:10px;padding:12px 14px;box-shadow:0 1px 2px rgba(0,0,0,.06);border-top:3px solid #c9ced6}
.card .n{font-size:26px;font-weight:700;line-height:1}.card .l{font-size:12px;color:#5b6573;margin-top:4px}
.card.c{border-top-color:#c62828}.card.c .n{color:#c62828}
.card.a{border-top-color:#e08a00}.card.a .n{color:#e08a00}
.card.o{border-top-color:#2e7d32}.card.o .n{color:#2e7d32}
.card.i{border-top-color:#2f6fdb}.card.i .n{color:#2f6fdb;font-size:18px;padding-top:4px}
.ver{padding:16px 20px;border-radius:10px;font-size:20px;font-weight:600;margin:14px 0;color:#fff}
.ver.crit{background:#c62828}.ver.aten{background:#e08a00}.ver.ok{background:#2e7d32}
table{width:100%;border-collapse:collapse;background:#fff;border-radius:8px;overflow:hidden;font-size:14px;box-shadow:0 1px 2px rgba(0,0,0,.06)}
th,td{text-align:left;padding:8px 10px;border-bottom:1px solid #eceff3;vertical-align:top}th{background:#e9edf2;font-weight:600}
.tag{display:inline-block;min-width:70px;text-align:center;padding:2px 8px;border-radius:6px;font-size:12px;font-weight:700;color:#fff}
.CRITICO{background:#c62828}.ATENCAO{background:#e08a00}.INFO{background:#4b7bb5}.OK{background:#2e7d32}
.det{color:#555;font-size:13px;margin-top:3px}
ul.conc li{margin:6px 0;background:#fff;padding:10px 12px;border-radius:8px;list-style:none;border-left:4px solid #2f6fdb}
ul.conc{padding:0}
.graf{width:100%;background:#fff;border-radius:8px}
.leg span{margin-right:16px;font-size:13px}.leg i{display:inline-block;width:14px;height:4px;margin-right:5px;vertical-align:middle}
.pf{display:flex;justify-content:space-between;align-items:center;padding:14px 20px;border-radius:10px;margin:0 0 14px;color:#fff;font-weight:600}
.pf b{font-size:28px;letter-spacing:2px}.pf.ok{background:#2e7d32}.pf.crit{background:#c62828}.pf.aten{background:#e08a00}
.barra{height:8px;background:#e6e9ee;border-radius:4px;margin:2px 0 4px;overflow:hidden}.barra div{height:100%}
.nota{font-size:12px;color:#6b7480;margin-top:24px}
@media print{body{background:#fff;padding:0}.card,table{box-shadow:none}.cab{-webkit-print-color-adjust:exact;print-color-adjust:exact}h2{page-break-after:avoid}tr{page-break-inside:avoid}}
</style></head><body><div class="box">
<div class="cab"><div><h1>Relatório de diagnóstico</h1><div class="marca">DiagPC $VersaoDiag · por Danilo Américo</div></div>
<div class="meta">$(HtmlEnc $script:Inv['Computador'])<br>$(Get-Date -Format 'dd/MM/yyyy HH:mm') · duração $dur · modo $(HtmlEnc $Modo)</div></div>
<div class="resumo">
<div class="card c"><div class="n">$nCrit</div><div class="l">Crítico(s)</div></div>
<div class="card a"><div class="n">$nAt</div><div class="l">Atenção</div></div>
<div class="card o"><div class="n">$nOk</div><div class="l">OK</div></div>
<div class="card i"><div class="n">$dur</div><div class="l">Duração do teste</div></div>
</div>
<div class="ver $vcls">$(HtmlEnc $veredito)</div>
$(Get-HtmlPassFail)
<h2>Conclusão / prováveis causas</h2><ul class="conc">
"@)
    foreach ($c in $script:Conclusoes) { [void]$sb.Append("<li>$(HtmlEnc $c)</li>") }
    [void]$sb.Append('</ul><h2>Problemas e verificações</h2><table><tr><th style="width:90px">Nível</th><th style="width:170px">Área</th><th>Resultado</th></tr>')
    foreach ($x in $achados) {
        $det = $(if ($x.Detalhe) { "<div class='det'>$(HtmlEnc $x.Detalhe)</div>" } else { '' })
        [void]$sb.Append("<tr><td><span class='tag $($x.Nivel)'>$($rotulo[$x.Nivel])</span></td><td>$(HtmlEnc $x.Categoria)</td><td>$(HtmlEnc $x.Titulo)$det</td></tr>")
    }
    [void]$sb.Append('</table>')

    # Etapas
    [void]$sb.Append('<h2>Etapas executadas</h2><table><tr><th>Etapa</th><th>Duração</th><th>Situação</th><th>CPU máx</th><th>CPU carga</th><th>CPU clock</th><th>GPU máx</th><th>GPU carga</th><th>Disco máx</th></tr>')
    $fasesRel = @($script:Fases)
    if (@($script:Fases | Where-Object { $_.Nome -like 'Uso: *' }).Count) {
        $fasesRel = @()
        foreach ($f in $script:Fases) {
            if ($f.Nome -notlike 'Uso: *') { $fasesRel += $f; continue }
            if (@($fasesRel | Where-Object { $_.Nome -eq $f.Nome }).Count) { continue }
            $g = @($script:Fases | Where-Object { $_.Nome -eq $f.Nome })
            $seg = 0; foreach ($x in $g) { $seg += ($(if ($x.Fim) { $x.Fim } else { Get-Date }) - $x.Inicio).TotalSeconds }
            $fasesRel += [pscustomobject]@{ Nome = $f.Nome; Inicio = (Get-Date).AddSeconds(-$seg); Fim = Get-Date; Situacao = "$($g.Count)x"; Obs = '' }
        }
    }
    foreach ($f in $fasesRel) {
        $st = Get-StatsFase $f.Nome
        $durF = $(if ($f.Fim) { Format-Duracao ($f.Fim - $f.Inicio).TotalSeconds } else { '--' })
        $sit = HtmlEnc $f.Situacao; if ($f.Obs) { $sit += "<div class='det'>$(HtmlEnc $f.Obs)</div>" }
        [void]$sb.Append(('<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td><td>{4}</td><td>{5}</td><td>{6}</td><td>{7}</td><td>{8}</td></tr>' -f (HtmlEnc $f.Nome), $durF, $sit,
                (Fmt $st.CpuTempMax ' °C'), (Fmt $st.CpuLoadMed '%'), $(if ($st.CpuClockMed) { '{0:N2} GHz' -f ($st.CpuClockMed / 1000) } else { '--' }),
                (Fmt $st.GpuTempMax ' °C'), (Fmt $st.GpuLoadMed '%'), (Fmt $st.DiscoTempMax ' °C')))
    }
    [void]$sb.Append('</table>')

    $svg = New-GraficoSvg
    if ($svg) {
        [void]$sb.Append("<h2>Temperaturas ao longo do teste</h2><div class='leg'><span><i style='background:#d9363e'></i>CPU °C</span><span><i style='background:#2f6fdb'></i>GPU °C</span><span><i style='background:#c9ced6'></i>Carga da CPU (%)</span></div>$svg")
    }

    if ($script:Modo -eq 'Uso') {
        [void]$sb.Append('<h2>Uso simulado - ocorrências</h2>')
        $ocs = @($script:UsoOcorrencias)
        if (-not $ocs.Count) { [void]$sb.Append("<div class='det'>Nenhum travamento, congelamento ou erro durante o uso simulado.</div>") }
        else {
            [void]$sb.Append("<table><tr><th style='width:90px'>Hora</th><th style='width:120px'>Cena</th><th style='width:130px'>Tipo</th><th>Detalhe</th></tr>")
            foreach ($o in ($ocs | Sort-Object Hora)) { [void]$sb.Append(("<tr><td>{0:dd/MM HH:mm:ss}</td><td>{1}</td><td><span class='tag {2}'>{3}</span></td><td>{4}</td></tr>" -f $o.Hora, (HtmlEnc $o.Cena), $(if ($o.Critica) { 'CRITICO' } else { 'ATENCAO' }), (HtmlEnc $o.Tipo), (HtmlEnc $o.Texto))) }
            [void]$sb.Append('</table>')
        }
    }
    [void]$sb.Append((Get-HtmlAntesDepois))

    # Hardware
    [void]$sb.Append('<h2>Hardware</h2><table>')
    foreach ($k in $script:Inv.Keys) { [void]$sb.Append("<tr><th style='width:200px'>$(HtmlEnc $k)</th><td>$(HtmlEnc ([string]$script:Inv[$k]))</td></tr>") }
    [void]$sb.Append("<tr><th>Sensores</th><td>$(HtmlEnc $(if ($script:LHM) { 'LibreHardwareMonitor' } else { "Básicos do Windows - $($script:LHMErro)" }))</td></tr></table>")

    if ($script:Modulos) {
        [void]$sb.Append('<h2>Memória RAM</h2><table><tr><th>Slot</th><th>Tamanho</th><th>Velocidade</th><th>Fabricante</th><th>Modelo</th></tr>')
        foreach ($m in $script:Modulos) { [void]$sb.Append("<tr><td>$(HtmlEnc $m.Slot)</td><td>$($m.Tamanho)</td><td>$($m.Velocidade)</td><td>$(HtmlEnc $m.Fabricante)</td><td>$(HtmlEnc $m.Modelo)</td></tr>") }
        [void]$sb.Append('</table>')
    }
    if ($script:Discos.Count) {
        [void]$sb.Append('<h2>Discos</h2><table><tr><th>Disco</th><th>Saúde</th><th>Tipo</th><th>Tamanho</th><th>Status Windows</th><th>Temp.</th><th>Horas ligado</th></tr>')
        foreach ($d in $script:Discos) {
            if ($null -ne $d.SaudePct) {
                $cor = $(if ($d.SaudePct -ge 80) { '#2e7d32' } elseif ($d.SaudePct -ge 50) { '#e08a00' } else { '#c62828' })
                $sd = "<div class='barra'><div style='width:$($d.SaudePct)%;background:$cor'></div></div><b style='color:$cor'>$($d.SaudePct)%</b> $($d.SaudeRotulo)"
                if ($d.SaudeMotivo) { $sd += "<div class='det'>$(HtmlEnc $d.SaudeMotivo)</div>" }
            } else { $sd = '--' }
            [void]$sb.Append("<tr><td>$(HtmlEnc $d.Disco)<div class='det'>$(HtmlEnc $d.Barramento)</div></td><td style='min-width:190px'>$sd</td><td>$($d.Tipo)</td><td>$($d.Tamanho)</td><td>$($d.Saude)</td><td>$($d.Temperatura)</td><td>$($d.HorasLigado)</td></tr>")
        }
        [void]$sb.Append('</table>')
    }
    if ($script:Gpus) {
        [void]$sb.Append('<h2>Placa(s) de vídeo</h2><table><tr><th>Nome</th><th>Driver</th><th>Data do driver</th><th>Resolução</th></tr>')
        foreach ($g in $script:Gpus) { [void]$sb.Append(("<tr><td>{0}</td><td>{1}</td><td>{2:dd/MM/yyyy}</td><td>{3}</td></tr>" -f (HtmlEnc $g.Nome), $g.Driver, $g.DataDriver, $g.Resolucao)) }
        [void]$sb.Append('</table>')
    }
    if ($script:Eventos.Count) {
        [void]$sb.Append('<h2>Eventos relevantes do Windows</h2><table><tr><th style="width:120px">Data</th><th style="width:150px">Tipo</th><th>Fonte / descrição</th></tr>')
        foreach ($e in ($script:Eventos | Sort-Object Hora -Descending | Select-Object -First 60)) {
            [void]$sb.Append(("<tr><td>{0:dd/MM/yyyy HH:mm}</td><td>{1}</td><td>{2} ({3})<div class='det'>{4}</div></td></tr>" -f $e.Hora, (HtmlEnc $e.Tipo), (HtmlEnc $e.Fonte), $e.Id, (HtmlEnc $e.Descricao)))
        }
        [void]$sb.Append('</table>')
    }
    [void]$sb.Append("<div class='nota'>DiagPC $VersaoDiag - feito por Danilo Américo. Saúde dos discos em % calculada pelo DiagPC a partir do SMART (smartmontools). Leituras a cada 2 s em amostras_sensores.csv (mesma pasta). O teste de RAM cobre a memória livre do Windows; para teste completo de todos os endereços use MemTest86 (pendrive) ou o Diagnóstico de Memória do Windows (mdsched.exe). Temperaturas via LibreHardwareMonitor.</div></div></body></html>")
    Set-Content -Path $ArqHtml -Value $sb.ToString() -Encoding UTF8

    # TXT
    $t = New-Object Text.StringBuilder
    [void]$t.AppendLine("DiagPC $VersaoDiag (feito por Danilo Américo) - $($script:Inv['Computador'])")
    [void]$t.AppendLine("Data: $(Get-Date -Format 'dd/MM/yyyy HH:mm')  Duração: $dur  Modo: $Modo")
    [void]$t.AppendLine("RESULTADO: $veredito")
    [void]$t.AppendLine('')
    [void]$t.AppendLine('CONCLUSÃO:')
    foreach ($c in $script:Conclusoes) { [void]$t.AppendLine(" - $c") }
    [void]$t.AppendLine('')
    foreach ($x in $achados) {
        [void]$t.AppendLine(('[{0}] {1}: {2}' -f $rotulo[$x.Nivel], $x.Categoria, $x.Titulo))
        if ($x.Detalhe) { [void]$t.AppendLine("      $($x.Detalhe)") }
    }
    [void]$t.AppendLine('')
    foreach ($k in $script:Inv.Keys) { [void]$t.AppendLine(('{0}: {1}' -f $k, $script:Inv[$k])) }
    Set-Content -Path $ArqTxt -Value $t.ToString() -Encoding UTF8

    Write-Host ''
    $cor = @{ crit = 'Red'; aten = 'Yellow'; ok = 'Green' }[$vcls]
    Write-Host "   RESULTADO: $veredito" -ForegroundColor $cor
    foreach ($c in $script:Conclusoes) { Write-Host "   -> $c" -ForegroundColor White }
    Write-Host ''
    Write-Host "   Relatório: $ArqHtml" -ForegroundColor Cyan
}

# ---------------------------------------------------------------------------
#  Menu
# ---------------------------------------------------------------------------
function Show-Banner {
    Clear-Host
    Write-Host ''
    Write-Host '  ____  _             ____   ____ ' -ForegroundColor Cyan
    Write-Host ' |  _ \(_) __ _  __ _|  _ \ / ___|' -ForegroundColor Cyan
    Write-Host ' | | | | |/ _` |/ _` | |_) | |    ' -ForegroundColor Cyan
    Write-Host ' | |_| | | (_| | (_| |  __/| |___ ' -ForegroundColor Cyan
    Write-Host ' |____/|_|\__,_|\__, |_|    \____|' -ForegroundColor Cyan
    Write-Host '                |___/   diagnóstico de hardware v' -NoNewline -ForegroundColor Cyan
    Write-Host $VersaoDiag -ForegroundColor Cyan
    Write-Host '                        feito por Danilo Américo' -ForegroundColor DarkGray
    Write-Host ''
}

# ---------------------------------------------------------------------------
#  Plano de testes
# ---------------------------------------------------------------------------
function Read-SimNao([string]$p, [bool]$padrao = $true) {
    $sufixo = $(if ($padrao) { '[S/n]' } else { '[s/N]' })
    $r = Read-Host "   $p $sufixo"
    if (-not $r) { return $padrao }
    return ($r -match '^[sSyY]')
}

function Read-MenuConsole {
    if (-not $script:Modo) {
        Write-Host '   Escolha o modo:' -ForegroundColor White
        Write-Host '   [1] Rápido       ~10 min  (triagem)'
        Write-Host '   [2] Completo     ~35 min  (recomendado para "desliga sozinho" / "trava")'
        Write-Host '   [3] Personalizado         (você escolhe tempo e testes)'
        Write-Host '   [4] Só diagnóstico ~2 min (logs, SMART, inventário - sem estresse)'
        Write-Host '   [5] Só placa de vídeo     (VRAM, VRAM gradual ou estresse completo)'
        Write-Host '   [6] Modo vigia            (monitora por horas, pega travamento intermitente)'
        Write-Host '   [7] Simular uso           (horas de navegação, vídeo, escritório, picos e ocioso)'
        Write-Host ''
        $op = Read-Host '   Opção [2]'
        switch ($op) {
            '1' { $script:Modo = 'Rapido' }
            '3' { $script:Modo = 'Personalizado' }
            '4' { $script:Modo = 'Diagnostico' }
            '5' { $script:Modo = 'PlacaVideo' }
            '6' { $script:Modo = 'Vigia' }
            '7' { $script:Modo = 'Uso' }
            default { $script:Modo = 'Completo' }
        }
    }
    if ($script:Modo -eq 'PlacaVideo' -and -not $script:ParamsOriginais.ContainsKey('TesteGPU')) {
        Write-Host '   [1] Só memória de vídeo (VRAM)      ~10 min  (PASS/FAIL)'
        Write-Host '   [2] VRAM gradual                    ~8 min   (acha o ponto onde trava)'
        Write-Host '   [3] Completo: estresse + VRAM       ~20 min'
        $o = Read-Host '   Opção [3]'
        $script:TesteGPU = $(switch ($o) { '1' { 'Vram' } '2' { 'Gradual' } default { 'Completo' } })
    }
    if ($script:Modo -in 'Vigia', 'Uso' -and -not $script:Minutos) {
        $h = Read-Host $(if ($script:Modo -eq 'Uso') { '   Quantas horas de uso simulado? [2]' } else { '   Quantas horas de monitoramento? [2]' })
        $script:MinutosEscolhido = 120; if ($h -match '^\d+([\.,]\d+)?$') { $script:MinutosEscolhido = [int]([double]($h -replace ',', '.') * 60) }
    }
    if ($script:Modo -eq 'Personalizado') {
        if (-not $script:Minutos) {
            $m = Read-Host '   Duração total em minutos [45]'
            $script:MinutosEscolhido = 45; if ($m -match '^\d+$' -and [int]$m -ge 5) { $script:MinutosEscolhido = [int]$m }
        }
        if (-not $script:ParamsOriginais.ContainsKey('SemRAM')) { $script:SemRAM = [switch](-not (Read-SimNao 'Testar memória RAM?')) }
        if (-not $script:ParamsOriginais.ContainsKey('SemCPU')) { $script:SemCPU = [switch](-not (Read-SimNao 'Estresse do processador?')) }
        if (-not $script:ParamsOriginais.ContainsKey('SemVRAM')) { $script:SemVRAM = [switch](-not (Read-SimNao 'Testar memória de vídeo (VRAM)?')) }
        if (-not $script:ParamsOriginais.ContainsKey('SemGPU')) { $script:SemGPU = [switch](-not (Read-SimNao 'Estresse da placa de vídeo?')) }
        if (-not $script:ParamsOriginais.ContainsKey('SemDisco')) { $script:SemDisco = [switch](-not (Read-SimNao 'Teste de gravação/leitura do SSD/HD?')) }
    }
    if (-not $script:ParamsOriginais.ContainsKey('Extras')) {
        Write-Host ''
        Write-Host '   Extras: [1] Padrão (só antes e depois)  [2] Tudo  [3] Escolher um por um' -ForegroundColor White
        $o = Read-Host '   Opção [1]'
        switch ($o) {
            '2' { Set-ExtrasTudo }
            '3' { foreach ($k in $ExtrasInfo.Keys) { $script:ExtrasSel[$k] = Read-SimNao ("{0} ({1})?" -f $ExtrasInfo[$k].Nome, $ExtrasInfo[$k].Desc) $script:ExtrasSel[$k] } }
            default { Set-ExtrasPadrao }
        }
    }
}

function Set-ExtrasDeParametro {
    if (-not $script:ParamsOriginais.ContainsKey('Extras')) { return }
    Set-ExtrasPadrao
    foreach ($x in $script:ParamsOriginais['Extras']) {
        if ($x -match '^(Tudo|Todos|All)$') { Set-ExtrasTudo }
        elseif ($x -match '^(Padrao|Padrão|Nenhum)$') { Set-ExtrasPadrao }
        else { foreach ($k in $ExtrasInfo.Keys) { if ($k -like $x) { $script:ExtrasSel[$k] = $true } } }
    }
}

function Initialize-Plano {
    $script:tamDiscoMB = 4096
    $min = $script:MinutosEscolhido
    if (-not $min) { $min = $script:Minutos }
    switch ($script:Modo) {
        'Rapido' { if (-not $min) { $min = 10 }; $script:tamDiscoMB = 1024; $script:SemVRAM = $true }
        'Completo' { if (-not $min) { $min = 35 }; $script:tamDiscoMB = 4096 }
        'Diagnostico' { $min = 2; $script:SemCPU = $true; $script:SemRAM = $true; $script:SemDisco = $true; $script:SemGPU = $true; $script:SemVRAM = $true }
        'Uso' { if (-not $min) { $min = 120 }; $script:SemCPU = $true; $script:SemRAM = $true; $script:SemDisco = $true; $script:SemGPU = $true; $script:SemVRAM = $true }
        'Vigia' { if (-not $min) { $min = 120 }; $script:SemCPU = $true; $script:SemRAM = $true; $script:SemDisco = $true; $script:SemGPU = $true; $script:SemVRAM = $true }
        'PlacaVideo' {
            if (-not $min) { $min = $(switch ($script:TesteGPU) { 'Vram' { 10 } 'Gradual' { 8 } default { 20 } }) }
            $script:SemCPU = $true; $script:SemRAM = $true; $script:SemDisco = $true; $script:SemVRAM = $false
            $script:SemGPU = ($script:TesteGPU -ne 'Completo')
        }
        'Personalizado' { if (-not $min) { $min = 45 }; $script:tamDiscoMB = [Math]::Min(8192, [Math]::Max(1024, $min * 100)) }
    }
    if ((Test-Extra 'SSD4K') -and $script:SemDisco -and $script:Modo -in 'Personalizado', 'Completo', 'Rapido') { $script:SemDisco = $false; $script:tamDiscoMB = [Math]::Max(1024, $script:tamDiscoMB) }
    $script:MinutosPlano = $min
    $tLat = $(if (Test-Extra 'Latencia') { 40 } else { 0 })
    $tBat = $(if ((Test-Extra 'Bateria') -and $script:TemBateria) { 600 } else { 0 })
    $tDisco = $(if ($script:SemDisco) { 0 } else { [int]($script:tamDiscoMB / 30) + $(if (Test-Extra 'SSD4K') { 20 } else { 0 }) })
    $tempoFixo = 30 + $(if ($script:Modo -eq 'PlacaVideo') { 60 } else { 90 }) + $tDisco + $tLat
    $orcamento = [Math]::Max(240, $min * 60 - $tempoFixo)
    $script:pesos = [ordered]@{}
    if (-not $script:SemRAM) { $script:pesos.RAM = 0.25 }
    if (-not $script:SemCPU) { $script:pesos.CPU = 0.20 }
    if (-not $script:SemVRAM) { $script:pesos.VRAM = 0.22 }
    if (-not $script:SemGPU) { $script:pesos.GPU = 0.18 }
    if (-not $script:SemCPU -and -not $script:SemGPU) { $script:pesos.Combo = 0.15 }
    $script:tempos = @{}
    $somaPesos = ($script:pesos.Values | Measure-Object -Sum).Sum
    foreach ($k in $script:pesos.Keys) { $script:tempos[$k] = [int]($orcamento * $script:pesos[$k] / $somaPesos) }
    if ($script:tempos.ContainsKey('VRAM') -and $script:tempos.VRAM -lt 330 -and $script:TesteGPU -ne 'Gradual') { $script:tempos.VRAM = 330 }
    if ($script:Modo -eq 'Vigia') { $script:tempos.Vigia = [Math]::Max(300, $min * 60 - $tempoFixo) }
    if ($script:Modo -eq 'Uso') { $script:tempos.Uso = [Math]::Max(600, $min * 60 - $tempoFixo) }
    $script:PlanoEtapas = @(Get-ListaEtapas)
    $script:TotalPlanejado = $tempoFixo + $tBat + (($script:tempos.Values | Measure-Object -Sum).Sum)

    $planos = @()
    if (-not $script:SemDisco) { $planos += "SSD/HD ($($script:tamDiscoMB) MB)" }
    foreach ($k in $script:tempos.Keys) { $planos += '{0} {1}' -f @{ RAM = 'RAM'; CPU = 'CPU'; VRAM = 'VRAM'; GPU = 'GPU'; Combo = 'CPU+GPU'; Vigia = 'Vigia'; Uso = 'Uso simulado' }[$k], (Format-Duracao $script:tempos[$k]) }
    $ex = @($ExtrasInfo.Keys | Where-Object { $script:ExtrasSel[$_] } | ForEach-Object { $ExtrasInfo[$_].Nome })
    Write-Host ''
    Write-Host "   Modo: $($script:Modo)$(if ($script:Modo -eq 'PlacaVideo') { " ($($script:TesteGPU))" })  |  Testes: $(if ($planos) { $planos -join ', ' } else { 'nenhum estresse' })" -ForegroundColor White
    Write-Host "   Extras: $(if ($ex.Count) { $ex -join ', ' } else { 'nenhum' })" -ForegroundColor White
    Write-Host '   Feche os programas abertos. Não use o PC durante o teste. Notebook: deixe na TOMADA.' -ForegroundColor Yellow
    Write-Host '   Se o PC desligar sozinho no meio do teste, ligue e rode o DiagPC de novo: ele vai registrar isso.' -ForegroundColor Yellow
    Write-Host ''
}

function Reset-Estado {
    $script:PastaRel = Join-Path $RelRoot ('{0}_{1:yyyy-MM-dd_HH-mm-ss}' -f $env:COMPUTERNAME, (Get-Date))
    New-Item -ItemType Directory -Path $script:PastaRel -Force | Out-Null
    $script:ArqCsv = Join-Path $script:PastaRel 'amostras_sensores.csv'
    $script:ArqHtml = Join-Path $script:PastaRel 'relatorio.html'
    $script:ArqTxt = Join-Path $script:PastaRel 'resumo.txt'
    $script:Achados = New-Object System.Collections.Generic.List[object]
    $script:Amostras = New-Object System.Collections.Generic.List[object]
    $script:Fases = New-Object System.Collections.Generic.List[object]
    $script:UsoOcorrencias = New-Object System.Collections.Generic.List[object]
    $script:Eventos = New-Object System.Collections.Generic.List[object]
    $script:Discos = New-Object System.Collections.Generic.List[object]
    $script:Conclusoes = New-Object System.Collections.Generic.List[string]
    $script:Inv = [ordered]@{}
    $script:Flags = @{}
    $script:FaseAtual = 'Início'
    $script:InicioGeral = Get-Date
    $script:InicioTestes = $null
    $script:MaxCpu = $null; $script:MaxGpu = $null
    $script:LHM = $null; $script:LHMErro = ''
    $script:GpuAtivo = $false; $script:okGpuIni = $false
    $script:CsvIniciado = $false; $script:Concluido = $false
    $script:EhNotebook = $false; $script:FonteTempCpu = ''; $script:SemAcpi = $false
    $script:PularSolicitado = $false; $script:CancelarSolicitado = $false
    $script:Modulos = $null; $script:Gpus = $null
    $script:VramResultado = $null; $script:VkFim = $false; $script:okVramNav = $false; $script:UltimoStatus = ''
    $script:PassFail = [ordered]@{}; $script:EstadoEtapa = @{}; $script:MaxSens = @{}; $script:EtapaIdx = $null; $script:EtapaAtual = $null
    $script:PcieRepouso = @(); $script:PcieCarga = @(); $script:LatenciaMax = $null; $script:Resumo4k = $null; $script:ResumoBateria = $null
    $script:CpuModoAvx = $false; $script:PcieMedido = $false
}

function Test-Cancelado { if ($script:CancelarSolicitado) { throw 'Teste interrompido pelo usuário' } }

function Wait-Ms([int]$ms) {
    if ($ms -le 0) { return }
    if ($script:Gui) {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.ElapsedMilliseconds -lt $ms) {
            [System.Windows.Forms.Application]::DoEvents()
            if ($script:CancelarSolicitado -or $script:PularSolicitado) { break }
            Start-Sleep -Milliseconds 30
        }
    } else { Start-Sleep -Milliseconds $ms }
}

# ---------------------------------------------------------------------------
#  Execução dos testes
# ---------------------------------------------------------------------------
function Start-Diagnostico {
    Reset-Estado
    Initialize-Plano
    if ($script:Gui) { $script:G.etapas.Definir([string[]]@($script:PlanoEtapas | ForEach-Object { $NomesEtapa[$_] })) }
    $vg = Get-VramInfo
    $script:GpuCurta = $(if ($vg) { ($vg.Nome -replace 'NVIDIA |GeForce |AMD |Radeon\(TM\) |\(R\)|\(TM\)|Graphics', '').Trim() } else { 'vídeo' })
    $nThreads = [Environment]::ProcessorCount
    $tamDiscoMB = $script:tamDiscoMB; $tempos = $script:tempos; $pesos = $script:pesos
    $Modo = $script:Modo; $SemCPU = $script:SemCPU; $SemRAM = $script:SemRAM; $SemGPU = $script:SemGPU; $SemDisco = $script:SemDisco; $SemVRAM = $script:SemVRAM
    $DiasLogs = $script:DiasLogs
    try {
        Test-ExecucaoAnterior
        Save-Estado 'Rodando'
        [DiagSys]::ManterAcordado($true)
        Initialize-Sensores
        Test-RamBootResultado

        Start-Etapa 'Repouso'
        Invoke-Fase -Nome 'Repouso' -Segundos $(if ($Modo -eq 'Diagnostico') { 15 } else { 30 })
        $st = Get-StatsFase 'Repouso'
        if ($null -ne $st.CpuTempMed) {
            if ($st.CpuTempMed -ge $LIM.CpuRepousoCritico) { $script:Flags.CpuQuente = $true; Add-Achado CRITICO 'Temperatura' ('Processador muito quente EM REPOUSO: {0:N0} °C' -f $st.CpuTempMed) 'Cooler parado/solto, pasta térmica seca ou poeira acumulada.' }
            elseif ($st.CpuTempMed -ge $LIM.CpuRepousoAtencao) { $script:Flags.CpuMorno = $true; Add-Achado ATENCAO 'Temperatura' ('Processador quente em repouso: {0:N0} °C' -f $st.CpuTempMed) 'O normal em repouso é 30-55 °C (notebooks até ~60 °C).' }
            else { Add-Achado OK 'Temperatura' ('Processador em repouso: {0:N0} °C' -f $st.CpuTempMed) $(if ($script:FonteTempCpu -like '*ACPI*') { 'Leitura pela zona térmica ACPI (aproximada).' } else { '' }) }
        } else {
            $motivoT = $(if ($script:LHM -and -not (Test-PawnIO)) { 'O driver PawnIO não foi instalado, então o processador não pôde ser lido. GPU e discos continuam sendo lidos.' } elseif ($script:LHM) { 'O LibreHardwareMonitor carregou com o PawnIO, mas este processador não informou temperatura (modelo não suportado pela versão atual).' } else { "Sensor indisponível ($($script:LHMErro))." })
            Add-Achado INFO 'Temperatura' 'Não foi possível ler a temperatura do processador' $motivoT
        }
        if ($null -ne $st.GpuTempMed -and $st.GpuTempMed -ge 70) { Add-Achado ATENCAO 'Temperatura' ('Placa de vídeo quente em repouso: {0:N0} °C' -f $st.GpuTempMed) 'Ventoinhas da placa podem estar paradas/sujas.' }
        if ($null -ne $st.CpuLoadMed -and $st.CpuLoadMed -ge 30) {
            $top = (Get-Process | Sort-Object CPU -Descending | Select-Object -First 5 | ForEach-Object { $_.ProcessName }) -join ', '
            Add-Achado ATENCAO 'Desempenho' ('Processador {0:N0}% ocupado em repouso' -f $st.CpuLoadMed) "Algo está consumindo CPU em segundo plano (processos com mais CPU acumulada: $top). Pode ser atualização do Windows, antivírus ou malware."
        }

        Stop-Etapa
        if (Test-Extra 'PCIe') { $script:PcieRepouso = @(Get-PcieLinks) }
        if (Test-Extra 'Latencia') { Test-Cancelado; Start-Etapa 'Latencia'; Invoke-Seguro 'Latência' { Invoke-TesteLatencia }; Stop-Etapa }

        Test-Cancelado
        Start-Etapa 'Coleta'
        Write-Etapa 'Coletando informações, logs e SMART'
        Invoke-Seguro 'Informações do computador' { Get-Inventario }
        Invoke-Seguro 'Logs do Windows' { Get-AnaliseEventos }
        if ($Modo -ne 'PlacaVideo') { Invoke-Seguro 'Saúde dos discos' { Get-SaudeArmazenamento } }
        Stop-Etapa
        Test-Cancelado
        $script:InicioTestes = Get-Date

        # --- Disco ---
        if (-not $SemDisco) {
            Start-Etapa 'SSD'
            $ehSsd = $false
            try { $num0 = (Get-Partition -DriveLetter $env:SystemDrive.TrimEnd(':')).DiskNumber; $pd0 = Get-PhysicalDisk | Where-Object { "$($_.DeviceId)" -eq "$num0" }; $ehSsd = ("$($pd0.MediaType)" -eq 'SSD' -or "$($pd0.BusType)" -eq 'NVMe') } catch {}
            $vol = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'"
            $livreMB = [int64]($vol.FreeSpace / 1MB)
            $tam = [int64][Math]::Min($tamDiscoMB, ($livreMB - 3072) * 0.5)
            $tam = [int64]([Math]::Floor($tam / 4) * 4)
            if ($tam -ge 256) {
                $arqTeste = Join-Path $env:SystemDrive 'diagpc_teste_disco.tmp'
                Invoke-Fase -Nome 'Teste de SSD/HD' -Segundos 1800 `
                    -Iniciar { [DiagDisk]::Start($arqTeste, $tam, (Test-Extra 'SSD4K')) } `
                    -Terminou { [DiagDisk]::Done } `
                    -Parar { if (-not [DiagDisk]::Done) { [DiagDisk]::Stop() } } `
                    -Status { '{0} {1}/{2} MB' -f [DiagDisk]::Etapa, [DiagDisk]::DoneMB, [DiagDisk]::TotalMB }
                $w = [DiagDisk]::WriteMBps; $r = [DiagDisk]::ReadMBps
                $script:Inv['Velocidade do disco (teste)'] = 'gravação {0:N0} MB/s, leitura {1:N0} MB/s ({2} MB)' -f $w, $r, [DiagDisk]::WrittenMB
                if ([DiagDisk]::IoErrors -gt 0 -or [DiagDisk]::Mismatches -gt 0) {
                    $script:Flags.DiscoErros = $true
                    Add-Achado CRITICO 'Teste de disco' 'FALHA no teste de gravação/leitura do disco' ("{0}. {1} bloco(s) de dados corrompidos. Disco, cabo ou controlador com defeito (ou RAM instável)." -f [DiagDisk]::Error, [DiagDisk]::Mismatches)
                } elseif ([DiagDisk]::SetupFailed) {
                    Add-Achado INFO 'Teste de disco' 'Teste de disco não pôde ser executado' ([DiagDisk]::Error)
                } elseif ([DiagDisk]::WrittenMB -gt 0) {
                    $sysPd = $null
                    try { $num = (Get-Partition -DriveLetter $env:SystemDrive.TrimEnd(':')).DiskNumber; $sysPd = Get-PhysicalDisk | Where-Object { "$($_.DeviceId)" -eq "$num" } } catch {}
                    $ehSsd = ($sysPd -and "$($sysPd.MediaType)" -eq 'SSD')
                    $txtV = 'Gravação {0:N0} MB/s, leitura {1:N0} MB/s, {2} MB verificados sem erro' -f $w, $r, [DiagDisk]::WrittenMB
                    if ($ehSsd -and ($w -lt 80 -or $r -lt 150)) { Add-Achado ATENCAO 'Teste de disco' "SSD lento: $txtV" 'Para SSD o esperado é acima de ~300 MB/s (SATA) ou ~1000 MB/s (NVMe). Causas: SSD cheio, sem cache/QLC saturado, modo IDE na BIOS, desgaste ou superaquecimento.' }
                    elseif (-not $ehSsd -and $r -lt 50) { Add-Achado ATENCAO 'Teste de disco' "Disco muito lento: $txtV" 'HD mecânico desgastado ou com setores ruins.' }
                    else { Add-Achado OK 'Teste de disco' $txtV }
                }
                if (Test-Extra 'SSD4K') { Test-Ssd4k $ehSsd }
                $st = Get-StatsFase 'Teste de SSD/HD'
                if ($null -ne $st.DiscoTempMax -and $st.DiscoTempMax -ge 75) { Add-Achado ATENCAO 'Temperatura' ('SSD/HD chegou a {0:N0} °C durante o teste' -f $st.DiscoTempMax) 'SSD NVMe acima de ~75 °C reduz velocidade (throttling). Dissipador ou ventilação.' }

                try {
                    Write-Host '   Verificando sistema de arquivos (sem alterar nada)...' -ForegroundColor Gray
                    $letra = $env:SystemDrive.TrimEnd(':')
                    $job = Start-Job -ScriptBlock { param($l) (Repair-Volume -DriveLetter $l -Scan -ErrorAction Stop).ToString() } -ArgumentList $letra
                    $limJob = (Get-Date).AddSeconds(300)
                    while ($job.State -eq 'Running' -and (Get-Date) -lt $limJob -and -not $script:CancelarSolicitado) { Wait-Ms 500 }
                    if ($job.State -eq 'Completed') {
                        $res = "$(Receive-Job $job -ErrorAction SilentlyContinue)"
                        if ($res -and $res -ne 'NoErrorsFound') {
                            Add-Achado ATENCAO 'Sistema de arquivos' "Sistema de arquivos com problemas ($res)" "Rode 'chkdsk $($env:SystemDrive) /f' e reinicie."
                        } elseif ($res) { Add-Achado OK 'Sistema de arquivos' 'Sistema de arquivos sem erros' }
                    }
                    Remove-Job $job -Force -ErrorAction SilentlyContinue
                } catch {}
            } else {
                Add-Achado INFO 'Teste de disco' 'Teste de disco pulado: pouco espaço livre' ''
            }
            Stop-Etapa
        }

        Test-Cancelado
        # --- RAM ---
        if (-not $SemRAM) {
            Start-Etapa 'RAM'
            $os = Get-CimInstance Win32_OperatingSystem
            $livreMB = [int64]($os.FreePhysicalMemory / 1KB)
            $alvo = [int64]($livreMB * 0.75) - 512
            if (-not [Environment]::Is64BitProcess) { $alvo = [Math]::Min($alvo, 1200) }
            $totalMB = [int64]($os.TotalVisibleMemorySize / 1KB)
            if ($alvo -ge 256) {
                Invoke-Fase -Nome 'Teste de memória RAM' -Segundos $tempos.RAM `
                    -Iniciar { Write-Host '   Reservando memória...' -ForegroundColor Gray; [void][DiagMem]::Allocate($alvo); [DiagMem]::Start($nThreads) } `
                    -Parar { [DiagMem]::Free() } `
                    -Status { 'RAM {0:N1}GB passada {1} erros {2}' -f ([DiagMem]::AllocatedMB / 1024), [DiagMem]::Passes, [DiagMem]::Errors }
                $alocGB = '{0:N1} GB' -f ($alvo / 1024)
                $pct = $alvo / $totalMB * 100
                if ([DiagMem]::Errors -gt 0) {
                    $script:Flags.RamErros = $true
                    Add-Achado CRITICO 'Memória RAM' ('ERROS DE MEMÓRIA: {0} erro(s) encontrados no teste' -f [DiagMem]::Errors) ("Primeiro erro: {0}. Pente de memória com defeito, mal encaixado, XMP/overclock instável ou slot/placa-mãe. Teste um pente por vez." -f [DiagMem]::FirstError)
                } elseif ([DiagMem]::VerifiedMB -gt 0) {
                    Add-Achado OK 'Memória RAM' ('Teste de memória sem erros ({0} testados, ~{1:N0}% da RAM, {2:N0} GB verificados)' -f $alocGB, $pct, ([DiagMem]::VerifiedMB / 1024)) 'Para cobrir 100% da memória, use MemTest86 em pendrive.'
                }
            } else {
                Add-Achado INFO 'Memória RAM' 'Teste de RAM pulado: pouca memória livre' ''
            }
            Stop-Etapa
        }

        Test-Cancelado
        # --- CPU ---
        if (-not $SemCPU) {
            Start-Etapa 'CPU'
            Invoke-Fase -Nome 'Estresse do processador' -Segundos $tempos.CPU `
                -Iniciar { Start-CpuStress $tempos.CPU $nThreads } -Parar { $script:CpuFim = Get-CpuStress; Stop-CpuStress } `
                -Status { $c = Get-CpuStress; '{0} · {1} threads · cálculos {2:N0} · erros {3}' -f $c.Modo, $nThreads, $c.It, $c.Err }
            $st = Get-StatsFase 'Estresse do processador'
            $cf = $script:CpuFim
            if ($cf.Err -gt 0) {
                $script:Flags.CpuErros = $true
                Add-Achado CRITICO 'Processador' ('O processador ERROU {0} cálculo(s) sob carga ({1})' -f $cf.Err, $cf.Modo) 'Instabilidade: overclock/undervolt, tensão, superaquecimento, fonte ou CPU/placa-mãe com defeito.'
            } else {
                Add-Achado OK 'Processador' ('Estresse do processador sem erros de cálculo ({0:N0} verificações, modo {1})' -f $cf.It, $cf.Modo)
            }
            Test-TempCpu $st.CpuTempMax 'sob carga máxima'
            Test-Throttling 'Estresse do processador'
            if ($null -ne $st.CpuPowerMax) { $script:Inv['Consumo da CPU (máx.)'] = '{0:N0} W' -f $st.CpuPowerMax }
            Stop-Etapa
        }

        Test-Cancelado
        # --- VRAM ---
        if (-not $SemVRAM) {
            Start-Etapa 'VRAM'
            if ($Modo -eq 'PlacaVideo' -and $script:TesteGPU -eq 'Gradual') { Invoke-Seguro 'Teste de VRAM gradual' { Invoke-TesteVram $tempos.VRAM -Gradual } }
            else { Invoke-Seguro 'Teste de VRAM' { Invoke-TesteVram $tempos.VRAM } }
            Stop-Etapa
        }

        Test-Cancelado
        # --- GPU ---
        if (-not $SemGPU) {
            Start-Etapa 'GPU'
            $okGpu = $false
            $script:GpuFaseIni = Get-Date
            Invoke-Fase -Nome 'Estresse da placa de vídeo' -Segundos $tempos.GPU `
                -Iniciar { $script:okGpuIni = Start-GpuStress $tempos.GPU; if ($script:okGpuIni) { Wait-Ms 4000 } } `
                -Parar { Stop-GpuStress } `
                -Terminou { -not $script:okGpuIni } `
                -Status {
                if ((Test-Extra 'PCIe') -and -not $script:PcieMedido -and ((Get-Date) - $script:GpuFaseIni).TotalSeconds -ge 20) { $script:PcieCarga = @(Get-PcieLinks | Where-Object { $_.Tipo -eq 'GPU' }); $script:PcieMedido = $true }
                if ($script:GpuFalhaMsg) { 'FALHA' } else { 'teste WebGL' }
            }
            $okGpu = $script:okGpuIni
            if (-not $okGpu) {
                Add-Achado INFO 'Placa de vídeo' 'Teste de GPU não executado: Edge/Chrome não encontrado' ''
            } else {
                $st = Get-StatsFase 'Estresse da placa de vídeo'
                if ($script:GpuFalhaMsg) {
                    $script:Flags.GpuFalhou = $true
                    Add-Achado CRITICO 'Placa de vídeo' 'A placa de vídeo FALHOU durante o teste' $script:GpuFalhaMsg
                } elseif ($null -eq $script:GpuTitulo) {
                    Add-Achado INFO 'Placa de vídeo' 'Não foi possível confirmar se o teste de GPU rodou' 'A janela do teste não foi identificada.'
                } else {
                    $txt = 'Estresse da placa de vídeo concluído sem falhas'
                    if ($null -ne $st.GpuFpsMed) { $txt += (' (média {0:N0} FPS, carga {1})' -f $st.GpuFpsMed, (Fmt $st.GpuLoadMed '%')) }
                    Add-Achado OK 'Placa de vídeo' $txt
                    if ($null -ne $st.GpuLoadMed -and $st.GpuLoadMed -lt 60) {
                        Add-Achado INFO 'Placa de vídeo' ('Carga média da GPU ficou em {0:N0}% no teste' -f $st.GpuLoadMed) 'Em notebook com duas placas o navegador pode ter usado o vídeo integrado. Para forçar a dedicada: Configurações > Sistema > Tela > Elementos gráficos > Edge > Alto desempenho.'
                    }
                }
                Test-TempGpu $st 'sob carga máxima'
                if ($null -eq $st.GpuTempMax) { Add-Achado INFO 'Temperatura' 'Temperatura da placa de vídeo não disponível' 'Vídeo integrado normalmente não informa temperatura separada.' }
            }
            Stop-Etapa
        }

        Test-Cancelado
        # --- Combinado ---
        if ($pesos.Contains('Combo') -and $script:okGpuIni) {
            Start-Etapa 'Combo'
            Invoke-Fase -Nome 'Teste combinado CPU+GPU' -Segundos $tempos.Combo `
                -Iniciar { Start-CpuStress $tempos.Combo $nThreads; [void](Start-GpuStress $tempos.Combo); Wait-Ms 3000 } `
                -Parar { $script:CpuFim = Get-CpuStress; Stop-CpuStress; Stop-GpuStress } `
                -Status { 'erros CPU {0}' -f (Get-CpuStress).Err }
            $st = Get-StatsFase 'Teste combinado CPU+GPU'
            $f = $script:Fases[$script:Fases.Count - 1]
            if ($script:CpuFim.Err -gt 0) {
                $script:Flags.CpuErros = $true
                Add-Achado CRITICO 'Processador' ('Erros de cálculo no teste combinado: {0}' -f $script:CpuFim.Err) 'Instável com carga total do sistema: suspeita de fonte ou tensão.'
            }
            Test-TempCpu $st.CpuTempMax 'no teste combinado'
            Test-TempGpu $st 'no teste combinado'
            if ($f.Situacao -eq 'Concluída') {
                $pot = ''
                if ($null -ne $st.CpuPowerMax -or $null -ne $st.GpuPowerMax) { $pot = 'Consumo medido: CPU {0}, GPU {1}.' -f (Fmt $st.CpuPowerMax ' W'), (Fmt $st.GpuPowerMax ' W') }
                Add-Achado OK 'Energia' ('O sistema aguentou CPU + GPU em carga máxima por {0} sem desligar' -f (Format-Duracao ($f.Fim - $f.Inicio).TotalSeconds)) "$pot Bom sinal para a fonte (não descarta falha intermitente)."
            }
            Stop-Etapa
        }

        Test-Cancelado
        # --- Vigia ---
        if ($Modo -eq 'Vigia') { Start-Etapa 'Vigia'; Invoke-Seguro 'Modo vigia' { Invoke-Vigia $tempos.Vigia }; Stop-Etapa }
        Test-Cancelado
        # --- Simular uso ---
        if ($Modo -eq 'Uso') { Start-Etapa 'Uso'; Invoke-Seguro 'Uso simulado' { Invoke-SimularUso $tempos.Uso }; Stop-Etapa }

        Test-Cancelado
        # --- Bateria ---
        if ((Test-Extra 'Bateria') -and $script:TemBateria) { Start-Etapa 'Bateria'; Invoke-Seguro 'Teste de bateria' { Invoke-TesteBateria 10 }; Stop-Etapa }

        # --- Avaliações finais dos extras ---
        if (Test-Extra 'Tensoes') { Invoke-Seguro 'Tensões' { Test-Tensoes }; Invoke-Seguro 'Ventoinhas' { Test-Ventoinhas } }
        if (Test-Extra 'PCIe') { Invoke-Seguro 'PCIe' { Test-Pcie }; Invoke-Seguro 'Overclock' { Test-Overclock } }

        Test-Cancelado
        Invoke-Seguro 'Eventos durante o teste' { Test-EventosDuranteTeste }
        $script:Concluido = $true
    }
    finally {
        try { [DiagCpu]::Stop() } catch {}
        try { Stop-CpuStress } catch {}
        try { [DiagLat]::Stop() } catch {}
        try { [DiagMem]::Free() } catch {}
        try { [DiagDisk]::Stop() } catch {}
        try { Stop-GpuStress } catch {}
        try { Stop-MemtestVulkan } catch {}
        try { [DiagSys]::ManterAcordado($false) } catch {}
        try { if ($script:LHM) { $script:LHM.Close(); $script:LHM = $null } } catch {}
        if ($script:PawnInstalado -and -not (Get-Config).ManterPawnIO) { try { Uninstall-PawnIO } catch {}; $script:PawnInstalado = $false }
        if (-not $script:Concluido) { Add-Achado INFO 'Execução' $(if ($script:CancelarSolicitado) { 'Teste interrompido pelo usuário - relatório parcial' } else { 'Teste interrompido antes do fim - relatório parcial' }) '' }
        try { Get-Conclusoes; New-Relatorio } catch { Write-Host "Erro ao gerar relatório: $($_.Exception.Message)" -ForegroundColor Red }
        try { Save-Resumo } catch {}
        Save-Estado $(if ($script:Concluido) { 'Concluido' } else { 'Interrompido' })
        if (-not $NaoAbrir -and (Test-Path $ArqHtml)) { Start-Process $ArqHtml }
        if ($script:Concluido -and (Test-Extra 'RamBoot')) { try { Request-RamBoot } catch {} }
    }

}


# ---------------------------------------------------------------------------
#  Extras (versão 2.0)
# ---------------------------------------------------------------------------
$ExtrasInfo = [ordered]@{
    Tensoes     = @{ Nome = 'Tensões e ventoinhas'; Desc = 'fonte +12V/+5V/+3,3V e RPM' }
    AVX         = @{ Nome = 'CPU pesado (AVX2)'; Desc = 'esquenta como o Prime95' }
    Latencia    = @{ Nome = 'Latência (travadinhas)'; Desc = '40 s em repouso' }
    PCIe        = @{ Nome = 'PCIe, XMP e overclock'; Desc = 'slot e perfis de clock' }
    SSD4K       = @{ Nome = 'SSD 4K aleatório'; Desc = 'estilo CrystalDiskMark' }
    RamBoot     = @{ Nome = 'RAM completa no boot'; Desc = 'agenda e reinicia no fim' }
    Bateria     = @{ Nome = 'Bateria real (notebook)'; Desc = 'descarga de 10 min' }
    AntesDepois = @{ Nome = 'Antes e depois'; Desc = 'compara com o último teste' }
}
$script:ExtrasSel = @{}
function Set-ExtrasPadrao { foreach ($k in $ExtrasInfo.Keys) { $script:ExtrasSel[$k] = ($k -eq 'AntesDepois') } }
function Set-ExtrasTudo { foreach ($k in $ExtrasInfo.Keys) { $script:ExtrasSel[$k] = $true } }
function Test-Extra([string]$k) { return [bool]$script:ExtrasSel[$k] }
Set-ExtrasPadrao

function Get-Ferramenta([string]$nome) {
    $p = Join-Path $ToolsDir $nome
    if (Test-Path $p) { return $p }
    try {
        Write-Host "   Baixando $nome..." -ForegroundColor Gray
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri "$RepoRaw/ferramentas/$nome" -OutFile $p -UseBasicParsing -TimeoutSec 90 -ErrorAction Stop
        Unblock-File $p -ErrorAction SilentlyContinue
        return $p
    } catch { return $null }
}

# ---- Configuração (dados da empresa para o laudo, PawnIO) ----
$ArqConfig = Join-Path $Base 'config.json'
function Get-Config {
    $c = $null
    try { if (Test-Path $ArqConfig) { $c = Get-Content $ArqConfig -Raw -Encoding UTF8 | ConvertFrom-Json } } catch {}
    $o = [ordered]@{ EmpresaNome = ''; EmpresaTelefone = ''; EmpresaEndereco = ''; Logo = ''; Tecnico = 'Danilo Américo'; ManterPawnIO = $false }
    if ($c) { foreach ($k in @($o.Keys)) { if ($null -ne $c.$k) { $o[$k] = $c.$k } } }
    return $o
}
function Save-Config($o) { try { ($o | ConvertTo-Json) | Set-Content $ArqConfig -Encoding UTF8 } catch {} }

# ---- Etapas (barra de progresso por etapa) ----
$NomesEtapa = @{
    Repouso = 'Repouso'; Latencia = 'Latência'; Coleta = 'Logs e SMART'; SSD = 'SSD'; RAM = 'RAM'; CPU = 'CPU'
    VRAM = 'VRAM'; GPU = 'GPU'; Combo = 'CPU+GPU'; Vigia = 'Vigia'; Uso = 'Uso simulado'; Bateria = 'Bateria'
}
function Start-Etapa([string]$k) {
    $script:EtapaAtual = $k
    $script:EtapaIniAchados = $script:Achados.Count
    $i = [array]::IndexOf([string[]]@($script:PlanoEtapas), $k)
    $script:EtapaIdx = $i
    if ($script:Gui -and $i -ge 0) { $script:G.etapas.Estado($i, 4); [System.Windows.Forms.Application]::DoEvents() }
}
function Stop-Etapa {
    $k = $script:EtapaAtual
    if (-not $k) { return }
    $pior = 1
    for ($j = $script:EtapaIniAchados; $j -lt $script:Achados.Count; $j++) {
        switch ($script:Achados[$j].Nivel) { 'CRITICO' { $pior = 3 } 'ATENCAO' { if ($pior -lt 2) { $pior = 2 } } }
    }
    $script:EstadoEtapa[$k] = $pior
    $i = [array]::IndexOf([string[]]@($script:PlanoEtapas), $k)
    if ($script:Gui -and $i -ge 0) { $script:G.etapas.Estado($i, $pior) }
    $script:EtapaAtual = $null
}

# ---- Resultados PASS/FAIL (quadros no topo do relatório) ----
function Set-PassFail([string]$nome, $r) {
    $script:PassFail[$nome] = $r
}
function Get-HtmlPassFail {
    $sb = ''
    foreach ($k in $script:PassFail.Keys) {
        $r = $script:PassFail[$k]
        $cls = @{ PASS = 'ok'; FAIL = 'crit' }["$($r.Resultado)"]; if (-not $cls) { $cls = 'aten' }
        $sb += ("<div class='pf {0}'><span>{1}</span><b>{2}</b></div><div class='det' style='margin:-10px 0 16px'>{3} &middot; método: {4}</div>" -f $cls, (HtmlEnc $k.ToUpper()), $r.Resultado, (HtmlEnc $r.Detalhe), (HtmlEnc $r.Metodo))
    }
    return $sb
}

# ---- Tensões e ventoinhas ----
$Trilhos = @(
    @{ P = 'V12'; Nome = '+12V'; Nom = 12.0 },
    @{ P = 'V5'; Nome = '+5V'; Nom = 5.0 },
    @{ P = 'V33'; Nome = '+3,3V'; Nom = 3.3 }
)
function Test-Tensoes {
    $a = $script:Amostras.ToArray()
    $algum = $false
    foreach ($t in $Trilhos) {
        $vals = @($a | Where-Object { $null -ne $_.($t.P) -and $_.($t.P) -gt 0.5 })
        if ($vals.Count -lt 3) { continue }
        $algum = $true
        $min = ($vals | Sort-Object { $_.($t.P) } | Select-Object -First 1)
        $max = ($vals | Measure-Object $t.P -Maximum).Maximum
        $vmin = [double]$min.($t.P)
        $rep = @($vals | Where-Object { $_.Fase -eq 'Repouso' })
        $base = $(if ($rep.Count) { ($rep | Measure-Object $t.P -Average).Average } else { $max })
        $lo = $t.Nom * 0.95; $hi = $t.Nom * 1.05
        $faixa = '{0:N2}–{1:N2} V' -f $vmin, $max
        $script:Inv["Tensão $($t.Nome)"] = $faixa
        if ($vmin -lt $lo -or $max -gt $hi) {
            $script:Flags.FonteRuim = $true
            Add-Achado CRITICO 'Fonte' ("{0} fora do padrão ATX: {1} (limite {2:N2}–{3:N2} V)" -f $t.Nome, $faixa, $lo, $hi) ("Menor valor durante: {0}. Fonte fraca/defeituosa (capacitores), cabo ou conector com mau contato. Leitura da placa-mãe (±2%)." -f $min.Fase)
        } elseif ($base -gt 0 -and (($base - $vmin) / $base) -ge 0.03) {
            Add-Achado ATENCAO 'Fonte' ("{0} cai {1:N1}% sob carga ({2:N2} → {3:N2} V)" -f $t.Nome, (($base - $vmin) / $base * 100), $base, $vmin) ("Dentro do limite, mas a queda é grande (durante: {0}). Fonte trabalhando no limite." -f $min.Fase)
        } else {
            Add-Achado OK 'Fonte' ("{0} estável: {1}" -f $t.Nome, $faixa)
        }
    }
    if (-not $algum) {
        Add-Achado INFO 'Fonte' 'Tensões da fonte não disponíveis neste PC' 'A placa-mãe não informa +12V/+5V/+3,3V (comum em notebooks e placas de marca, ou sem o driver PawnIO).'
    }
}

function Test-Ventoinhas {
    $a = $script:Amostras.ToArray()
    $nomes = @{}
    foreach ($s in $a) { if ($s.Fans) { foreach ($k in $s.Fans.Keys) { $nomes[$k] = $true } } }
    $resumo = @()
    $rep = @($a | Where-Object { $_.Fase -eq 'Repouso' })
    $cpuRep = ($rep | Where-Object { $null -ne $_.CpuTemp } | Measure-Object CpuTemp -Average).Average
    $cpuMax = ($a | Where-Object { $null -ne $_.CpuTemp } | Measure-Object CpuTemp -Maximum).Maximum
    $aqueceu = ($cpuRep -and $cpuMax -and ($cpuMax - $cpuRep) -ge 20)
    $acelerou = $false
    foreach ($n in $nomes.Keys) {
        $v = @($a | Where-Object { $_.Fans -and $_.Fans.ContainsKey($n) } | ForEach-Object { [double]$_.Fans[$n] })
        if (-not $v.Count) { continue }
        $mx = ($v | Measure-Object -Maximum).Maximum
        if ($mx -gt 0) { $resumo += ('{0} {1:N0} rpm' -f $n, $mx) }
        $vr = @($rep | Where-Object { $_.Fans -and $_.Fans.ContainsKey($n) } | ForEach-Object { [double]$_.Fans[$n] })
        $mr = $(if ($vr.Count) { ($vr | Measure-Object -Average).Average } else { 0 })
        if ($mr -gt 0 -and $mx -ge $mr * 1.15) { $acelerou = $true }
        if ($mx -gt 0) {
            $idx = -1; for ($i = 0; $i -lt $v.Count; $i++) { if ($v[$i] -gt 0) { $idx = $i; break } }
            $depois = @($v | Select-Object -Skip ([Math]::Max(0, $idx)))
            if ($idx -ge 0 -and @($depois | Where-Object { $_ -eq 0 }).Count -ge 3 -and $n -match 'CPU|Fan #1') {
                Add-Achado CRITICO 'Ventoinhas' "Ventoinha '$n' parou durante o teste" 'Ventoinha travando, rolamento gasto ou conector com mau contato.'
            }
        } elseif ($n -match 'CPU') {
            Add-Achado ATENCAO 'Ventoinhas' "Ventoinha '$n' com 0 RPM o tempo todo" 'Parada, desconectada, ou ligada em outro conector que não o CPU_FAN.'
        }
    }
    $gpuFanZero = @($a | Where-Object { $null -ne $_.GpuTemp -and $_.GpuTemp -ge 72 -and $null -ne $_.GpuFan -and $_.GpuFan -eq 0 }).Count
    if ($gpuFanZero -ge 3) { Add-Achado CRITICO 'Ventoinhas' 'Ventoinha da placa de vídeo parada com a GPU acima de 72 °C' 'Ventoinha da placa travada ou com defeito (o modo zero-RPM só vale em temperatura baixa).' }
    $gf = @($a | Where-Object { $null -ne $_.GpuFan } | Measure-Object GpuFan -Maximum)
    if ($gf.Count -and $gf.Maximum -gt 0) { $resumo += ('GPU {0:N0} rpm' -f $gf.Maximum) }
    if ($resumo.Count) {
        $script:Inv['Ventoinhas (máx.)'] = $resumo -join ', '
        if ($aqueceu -and -not $acelerou -and $nomes.Count) { Add-Achado ATENCAO 'Ventoinhas' 'As ventoinhas não aceleraram quando o processador esquentou' 'Curva de ventoinha desligada/limitada na BIOS ou controle quebrado.' }
        elseif ($nomes.Count) { Add-Achado OK 'Ventoinhas' ('Ventoinhas funcionando ({0})' -f ($resumo -join ', ')) }
    } else {
        Add-Achado INFO 'Ventoinhas' 'RPM das ventoinhas não disponível neste PC' 'Notebooks e algumas placas não informam a rotação.'
    }
}

# ---- PCIe, XMP e overclock ----
function Get-PcieLinks {
    $lista = @()
    $gen = @{ 1 = 'Gen1'; 2 = 'Gen2'; 3 = 'Gen3'; 4 = 'Gen4'; 5 = 'Gen5'; 6 = 'Gen6' }
    try {
        $devs = @(Get-PnpDevice -PresentOnly -ErrorAction Stop | Where-Object { $_.InstanceId -like 'PCI\*' -and ($_.Class -eq 'Display' -or "$($_.FriendlyName)" -match 'NVM') })
        foreach ($d in $devs) {
            $pr = @{}
            foreach ($p in @(Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName 'DEVPKEY_PciDevice_CurrentLinkSpeed', 'DEVPKEY_PciDevice_CurrentLinkWidth', 'DEVPKEY_PciDevice_MaxLinkSpeed', 'DEVPKEY_PciDevice_MaxLinkWidth' -ErrorAction SilentlyContinue)) { $pr[$p.KeyName] = $p.Data }
            if (-not $pr['DEVPKEY_PciDevice_CurrentLinkWidth']) { continue }
            $lista += [pscustomobject]@{
                Nome = "$($d.FriendlyName)"; Tipo = $(if ($d.Class -eq 'Display') { 'GPU' } else { 'NVMe' })
                GenAtual = [int]$pr['DEVPKEY_PciDevice_CurrentLinkSpeed']; GenMax = [int]$pr['DEVPKEY_PciDevice_MaxLinkSpeed']
                LarguraAtual = [int]$pr['DEVPKEY_PciDevice_CurrentLinkWidth']; LarguraMax = [int]$pr['DEVPKEY_PciDevice_MaxLinkWidth']
                Texto = '{0} x{1} (suporta {2} x{3})' -f $gen[[int]$pr['DEVPKEY_PciDevice_CurrentLinkSpeed']], $pr['DEVPKEY_PciDevice_CurrentLinkWidth'], $gen[[int]$pr['DEVPKEY_PciDevice_MaxLinkSpeed']], $pr['DEVPKEY_PciDevice_MaxLinkWidth']
            }
        }
    } catch {}
    return $lista
}

function Test-Pcie {
    $ocioso = @($script:PcieRepouso)
    $carga = @($script:PcieCarga)
    foreach ($d in $ocioso) {
        $script:Inv["PCIe $($d.Tipo)"] = "$($d.Nome): $($d.Texto)"
        if ($d.LarguraMax -gt 0 -and $d.LarguraAtual -lt $d.LarguraMax) {
            Add-Achado ATENCAO 'PCIe' ("{0} rodando em x{1} (suporta x{2})" -f $d.Nome, $d.LarguraAtual, $d.LarguraMax) 'Slot secundário, placa mal encaixada, sujeira nos contatos, riser/extensor, ou limite da placa-mãe/CPU. Confira o slot e limpe o conector.'
        }
    }
    foreach ($d in $carga) {
        if ($d.GenMax -gt 0 -and $d.GenAtual -lt $d.GenMax -and $d.GenAtual -le 2) {
            Add-Achado ATENCAO 'PCIe' ("{0} em Gen{1} mesmo sob carga (suporta Gen{2})" -f $d.Nome, $d.GenAtual, $d.GenMax) 'Riser/extensor, slot com problema ou BIOS limitando a geração do PCIe.'
        }
    }
    if ($ocioso.Count -and -not @($script:Achados | Where-Object { $_.Categoria -eq 'PCIe' }).Count) {
        Add-Achado OK 'PCIe' ('Links PCIe na largura correta: ' + (($ocioso | ForEach-Object { "$($_.Tipo) x$($_.LarguraAtual)" }) -join ', '))
    }
}

function Test-Overclock {
    $mods = @(Get-CimInstance Win32_PhysicalMemory -ErrorAction SilentlyContinue)
    foreach ($m in $mods) {
        if ($m.ConfiguredClockSpeed -and $m.Speed -and $m.ConfiguredClockSpeed -gt $m.Speed) {
            $txt = 'Memória a {0} MT/s, acima do padrão do pente ({1} MT/s): perfil XMP/DOCP ou overclock ativo' -f $m.ConfiguredClockSpeed, $m.Speed
            if ($script:Flags.RamErros -or $script:Flags.BsodRam -or $script:Flags.WheaFatal) { Add-Achado ATENCAO 'Overclock' $txt 'Com erros de memória/tela azul, desative o XMP na BIOS e teste de novo.' }
            else { Add-Achado INFO 'Overclock' $txt 'Se houver instabilidade, o primeiro teste é desativar o XMP.' }
            break
        }
    }
    $bus = @($script:Amostras.ToArray() | Where-Object { $null -ne $_.BusClock } | Measure-Object BusClock -Average)
    if ($bus.Count -and $bus.Average -gt 101.5) { Add-Achado ATENCAO 'Overclock' ('Clock base do processador (BCLK) alterado: {0:N1} MHz' -f $bus.Average) 'Overclock pelo BCLK afeta CPU, RAM e PCIe. Volte para 100 MHz na BIOS ao diagnosticar.' }
    $ferr = @{ 'MSIAfterburner' = 'MSI Afterburner'; 'ThrottleStop' = 'ThrottleStop'; 'XtuService' = 'Intel XTU'; 'PerfTune' = 'Intel XTU'; 'AMDRyzenMasterDriver' = 'AMD Ryzen Master'; 'RyzenMaster' = 'AMD Ryzen Master'; 'PrecisionX_x64' = 'EVGA Precision'; 'GPUTweakII' = 'ASUS GPU Tweak'; 'GPUTweakIII' = 'ASUS GPU Tweak' }
    $achou = @()
    foreach ($k in $ferr.Keys) { if (Get-Process -Name $k -ErrorAction SilentlyContinue) { $achou += $ferr[$k] } }
    if ($achou.Count) { Add-Achado INFO 'Overclock' ('Ferramenta de overclock/undervolt aberta: {0}' -f (($achou | Select-Object -Unique) -join ', ')) 'Perfis de clock/tensão aplicados por ela podem causar instabilidade. Para diagnóstico, feche e restaure o padrão.' }
}

# ---- Latência ----
function Invoke-TesteLatencia {
    $script:DpcAmostras = New-Object System.Collections.Generic.List[double]
    Invoke-Fase -Nome 'Latência (travadinhas)' -Segundos 40 `
        -Iniciar { [DiagLat]::Start() } -Parar { [DiagLat]::Stop() } `
        -Status {
        try { $p = Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction Stop; $script:DpcAmostras.Add([double]$p.PercentDPCTime + [double]$p.PercentInterruptTime) } catch {}
        'pico {0:N1} ms · acima de 4 ms: {1}' -f [DiagLat]::MaxMs, [DiagLat]::Acima4
    }
    $max = [DiagLat]::MaxMs; $a4 = [DiagLat]::Acima4; $a10 = [DiagLat]::Acima10
    $dpc = $(if ($script:DpcAmostras.Count) { ($script:DpcAmostras | Measure-Object -Average).Average } else { $null })
    $script:LatenciaMax = $max
    $txt = 'pico {0:N1} ms, média {1:N2} ms, {2} picos acima de 4 ms{3}' -f $max, [DiagLat]::AvgMs, $a4, $(if ($null -ne $dpc) { (', DPC+interrupções {0:N1}% da CPU' -f $dpc) } else { '' })
    $script:Inv['Latência'] = $txt
    $dica = 'Causa travadinhas, áudio estalando e mouse engasgando. Para achar o driver culpado use o LatencyMon (os mais comuns: Wi-Fi, placa de som, ACPI/gerenciamento de energia, driver de vídeo).'
    if ($a10 -ge 3 -or ($null -ne $dpc -and $dpc -ge 5)) { Add-Achado ATENCAO 'Latência' "Latência ALTA: $txt" $dica; $script:Flags.Latencia = $true }
    elseif ($a4 -ge 5 -or ($null -ne $dpc -and $dpc -ge 2)) { Add-Achado ATENCAO 'Latência' "Latência um pouco alta: $txt" $dica; $script:Flags.Latencia = $true }
    else { Add-Achado OK 'Latência' "Latência normal: $txt" }
}

# ---- CPU: estresse padrão (C#) ou pesado (AVX2, programa nativo) ----
function Start-CpuStress([int]$seg, [int]$threads) {
    $script:CpuModoAvx = $false
    if (Test-Extra 'AVX') {
        $exe = Get-Ferramenta 'avx_stress.exe'
        if ($exe) {
            try { [DiagProc]::Start($exe, (Split-Path $exe), ('{0} {1}' -f ($seg + 30), $threads)); $script:CpuModoAvx = $true } catch {}
        }
    }
    if (-not $script:CpuModoAvx) { [DiagCpu]::Start($threads) }
}
function Stop-CpuStress {
    if ($script:CpuModoAvx) {
        try { $id = [DiagProc]::Pid; if ($id -gt 0) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue } } catch {}
        Get-Process -Name 'avx_stress' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    } else { [DiagCpu]::Stop() }
}
function Get-CpuStress {
    if ($script:CpuModoAvx) {
        $l = [DiagProc]::Lines() | Where-Object { $_ -match 'it=(\d+) err=(\d+) modo=(\w+)' } | Select-Object -Last 1
        if ($l -and $l -match 'it=(\d+) err=(\d+) modo=(\w+)') { return [pscustomobject]@{ It = [int64]$Matches[1]; Err = [int64]$Matches[2]; Modo = $Matches[3].ToUpper() } }
        return [pscustomobject]@{ It = 0; Err = 0; Modo = 'AVX' }
    }
    return [pscustomobject]@{ It = [DiagCpu]::Iterations; Err = [DiagCpu]::Errors; Modo = 'padrão' }
}

# ---- SSD 4K ----
function Test-Ssd4k([bool]$ehSsd) {
    $r = [DiagDisk]::R4kMBps; $w = [DiagDisk]::W4kMBps
    if ($r -le 0 -and $w -le 0) { return }
    $txt = 'Leitura 4K {0:N1} MB/s ({1:N0} IOPS), escrita 4K {2:N1} MB/s ({3:N0} IOPS); latência de escrita 99% {4:N1} ms, pico {5:N0} ms' -f $r, [DiagDisk]::R4kIops, $w, [DiagDisk]::W4kIops, [DiagDisk]::W4kP99, [DiagDisk]::W4kMax
    $script:Inv['Disco 4K (fila 1)'] = $txt
    $script:Resumo4k = @{ R = $r; W = $w }
    if (-not $ehSsd) { Add-Achado INFO 'SSD 4K' $txt 'HD mecânico costuma ficar abaixo de 1-2 MB/s em 4K: por isso trava ao abrir programas.'; return }
    if ($r -lt 15 -or $w -lt 15) { Add-Achado ATENCAO 'SSD 4K' "SSD lento em arquivos pequenos: $txt" 'Esperado para SSD: acima de ~20-25 MB/s. SSD sem DRAM/QLC, cheio, sem TRIM, em modo IDE ou com firmware antigo. É o que mais pesa no dia a dia.' }
    elseif ([DiagDisk]::W4kP99 -gt 50 -or [DiagDisk]::W4kMax -gt 300) { Add-Achado ATENCAO 'SSD 4K' "SSD com picos de atraso na escrita: $txt" 'Picos assim causam travadinhas de alguns segundos. Típico de SSD sem cache cheio ou superaquecendo.' }
    else { Add-Achado OK 'SSD 4K' $txt }
}

# ---- RAM completa no boot (Diagnóstico de Memória do Windows) ----
$ArqRamBoot = Join-Path $RelRoot '.ram_boot.json'
function Request-RamBoot {
    $msg = 'Agendar o teste COMPLETO de memória RAM? O Windows reinicia, testa 100% da RAM fora do Windows (10-20 min) e volta sozinho. Depois rode o DiagPC de novo para ver o resultado (PASS/FAIL).' + "`n`n" + 'Dica: na tela azul do teste, F1 permite escolher o modo Estendido (mais completo e mais demorado).' + "`n`n" + 'Reiniciar agora?'
    $ok = $false
    if ($script:Gui) { $ok = ("$([Windows.Forms.MessageBox]::Show($msg, 'DiagPC - RAM no boot', 'YesNo', 'Question'))" -eq 'Yes') }
    else { Write-Host ''; Write-Host ('   ' + ($msg -replace "`n`n", "`n   ")) -ForegroundColor White; $ok = Read-SimNao 'Agendar e reiniciar agora?' $false }
    if (-not $ok) { return }
    try { (@{ Agendado = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss'); Pasta = $script:PastaRel } | ConvertTo-Json) | Set-Content $ArqRamBoot -Encoding UTF8 } catch {}
    $r = & bcdedit.exe /bootsequence '{memdiag}' 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Host '   Teste de RAM agendado. Reiniciando em 10 segundos...' -ForegroundColor Yellow
        & shutdown.exe /r /t 10 /c 'DiagPC: reiniciando para o teste completo de memoria RAM' | Out-Null
    } else {
        Write-Host "   Não foi possível agendar pelo bcdedit ($r). Abrindo o Diagnóstico de Memória do Windows." -ForegroundColor Yellow
        Start-Process mdsched.exe
    }
}
function Test-RamBootResultado {
    if (-not (Test-Path $ArqRamBoot)) { return }
    $e = $null; try { $e = Get-Content $ArqRamBoot -Raw | ConvertFrom-Json } catch {}
    if (-not $e) { return }
    $desde = ConvertTo-Data $e.Agendado
    $ev = @(Get-Eventos 'System' 'Microsoft-Windows-MemoryDiagnostics-Results' $null $desde) | Sort-Object TimeCreated -Descending | Select-Object -First 1
    if (-not $ev) {
        Add-Achado INFO 'Memória RAM' ('Teste de RAM no boot agendado em {0:dd/MM HH:mm} ainda sem resultado' -f $desde) 'Ele roda no próximo reinício. Se já reiniciou, o teste pode ter sido cancelado (ESC) ou pulado.'
        return
    }
    $nome = 'Memória RAM (teste no boot)'
    if ($ev.Id -eq 1202) {
        $script:Flags.RamErros = $true
        Set-PassFail $nome ([pscustomobject]@{ Resultado = 'FAIL'; Metodo = 'Diagnóstico de Memória do Windows'; Detalhe = ('Erros de hardware encontrados em {0:dd/MM HH:mm}. Teste um pente por vez para achar o defeituoso.' -f $ev.TimeCreated) })
        Add-Achado CRITICO 'Memória RAM' 'Teste completo de RAM no boot: FAIL (erros encontrados)' 'Pente com defeito, mal encaixado, slot ou XMP instável.'
    } else {
        Set-PassFail $nome ([pscustomobject]@{ Resultado = 'PASS'; Metodo = 'Diagnóstico de Memória do Windows'; Detalhe = ('Nenhum erro em 100% da RAM ({0:dd/MM HH:mm}).' -f $ev.TimeCreated) })
        Add-Achado OK 'Memória RAM' 'Teste completo de RAM no boot: PASS'
    }
    Remove-Item $ArqRamBoot -Force -ErrorAction SilentlyContinue
}

# ---- Bateria real (descarga) ----
function Get-BateriaWmi {
    try {
        $b = Get-CimInstance -Namespace root/wmi -ClassName BatteryStatus -ErrorAction Stop | Select-Object -First 1
        $f = Get-CimInstance -Namespace root/wmi -ClassName BatteryFullChargedCapacity -ErrorAction SilentlyContinue | Select-Object -First 1
        $w = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1
        return [pscustomobject]@{ Restante = [double]$b.RemainingCapacity; Taxa = [double]$b.DischargeRate; Volt = [double]$b.Voltage / 1000; Descarregando = [bool]$b.Discharging; Tomada = [bool]$b.PowerOnline; Cheia = [double]$f.FullChargedCapacity; Pct = [double]$w.EstimatedChargeRemaining }
    } catch { return $null }
}
function Invoke-TesteBateria([int]$minutos) {
    if (-not (Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue)) { Add-Achado INFO 'Bateria' 'Teste de bateria pulado: este PC não tem bateria' ''; return }
    $msg = 'Teste de bateria real: DESCONECTE O CARREGADOR agora. O DiagPC vai medir o consumo e a autonomia por ' + $minutos + ' minutos com uso leve. Clique OK depois de tirar da tomada.'
    if ($script:Gui) { if ("$([Windows.Forms.MessageBox]::Show($msg, 'DiagPC - bateria', 'OKCancel', 'Information'))" -ne 'OK') { Add-Achado INFO 'Bateria' 'Teste de bateria cancelado' ''; return } }
    else { Write-Host "   $msg" -ForegroundColor Yellow; Read-Host '   ENTER para continuar' | Out-Null }
    $lim = (Get-Date).AddSeconds(90)
    do { $b = Get-BateriaWmi; if ($b -and $b.Descarregando) { break }; Wait-Ms 1500 } while ((Get-Date) -lt $lim -and -not $script:CancelarSolicitado)
    if (-not $b -or -not $b.Descarregando) { Add-Achado INFO 'Bateria' 'Teste de bateria não iniciado: o carregador continuou conectado' ''; return }
    $script:BatIni = $b; $script:BatAmostras = New-Object System.Collections.Generic.List[object]
    $script:BatUlt = $null; $script:BatQueda = $false
    Invoke-Fase -Nome 'Teste de bateria' -Segundos ($minutos * 60) `
        -Iniciar { [DiagCpu]::Start(1) } -Parar { [DiagCpu]::Stop() } `
        -Status {
        $x = Get-BateriaWmi
        if ($x) {
            $script:BatAmostras.Add($x)
            if ($script:BatUlt -and ($script:BatUlt.Pct - $x.Pct) -ge 8) { $script:BatQueda = $true }
            $script:BatUlt = $x
            '{0:N0}% · {1:N1} W · {2:N2} V' -f $x.Pct, ($x.Taxa / 1000), $x.Volt
        } else { 'lendo bateria...' }
    }
    $fim = $script:BatUlt
    if (-not $fim) { return }
    $min = ((Get-Date) - $script:Fases[$script:Fases.Count - 1].Inicio).TotalMinutes
    $taxas = @($script:BatAmostras | Where-Object { $_.Taxa -gt 0 } | ForEach-Object { $_.Taxa })
    $w = $(if ($taxas.Count) { ($taxas | Measure-Object -Average).Average / 1000 } else { ($script:BatIni.Restante - $fim.Restante) / 1000 / [Math]::Max(0.1, $min / 60) })
    $aut = $(if ($w -gt 0 -and $fim.Cheia -gt 0) { $fim.Cheia / 1000 / $w } else { $null })
    $txt = 'Consumo médio {0:N1} W em uso leve; caiu {1:N0}% em {2:N0} min ({3:N0} → {4:N0}%); autonomia estimada com carga cheia: {5}' -f $w, ($script:BatIni.Pct - $fim.Pct), $min, $script:BatIni.Pct, $fim.Pct, $(if ($aut) { '{0:N1} h' -f $aut } else { '--' })
    $script:Inv['Bateria (teste real)'] = $txt
    $script:ResumoBateria = @{ Watts = $w; Autonomia = $aut }
    if ($script:BatQueda) { Add-Achado CRITICO 'Bateria' "Queda brusca de carga durante o teste: $txt" 'Célula fraca ou bateria descalibrada: o notebook pode desligar de repente com carga "sobrando".' }
    elseif ($aut -and $aut -lt 1) { Add-Achado ATENCAO 'Bateria' "Autonomia baixa: $txt" 'Bateria gasta (ou consumo alto em repouso). Troca recomendada se o cliente usa fora da tomada.' }
    else { Add-Achado OK 'Bateria' $txt }
    if ($script:Gui) { [Windows.Forms.MessageBox]::Show('Teste de bateria concluído. Pode reconectar o carregador.', 'DiagPC') | Out-Null } else { Write-Host '   Pode reconectar o carregador.' -ForegroundColor Green }
}

# ---- Modo vigia ----
function Invoke-Vigia([int]$seg) {
    $script:VigiaDesde = Get-Date
    $script:VigiaUltCheck = Get-Date
    $script:VigiaVistos = @{}
    Invoke-Fase -Nome 'Modo vigia' -Segundos $seg -Intervalo 5 -Status {
        if (((Get-Date) - $script:VigiaUltCheck).TotalSeconds -ge 60) {
            $script:VigiaUltCheck = Get-Date
            $novos = @()
            $novos += Get-Eventos 'System' 'Microsoft-Windows-WHEA-Logger' $null $script:VigiaDesde
            $novos += Get-Eventos 'System' 'Display' @(4101) $script:VigiaDesde
            $novos += Get-Eventos 'System' 'disk' @(7, 51, 153) $script:VigiaDesde
            $novos += Get-Eventos 'Application' 'Application Hang' @(1002) $script:VigiaDesde
            foreach ($ev in $novos) {
                $k = "$($ev.RecordId)-$($ev.ProviderName)"
                if ($script:VigiaVistos.ContainsKey($k)) { continue }
                $script:VigiaVistos[$k] = $true
                $perto = $script:Amostras.ToArray() | Where-Object { [Math]::Abs(($_.Hora - $ev.TimeCreated).TotalSeconds) -le 10 } | Select-Object -Last 1
                $leit = $(if ($perto) { ' (CPU {0}, GPU {1}, RAM {2})' -f (Fmt $perto.CpuTemp '°C'), (Fmt $perto.GpuTemp '°C'), (Fmt $perto.RamUso '%') } else { '' })
                $tipo = switch ($ev.ProviderName) { 'Display' { 'driver de vídeo travou' } 'Application Hang' { "programa travou: $(try { $ev.Properties[0].Value } catch { '?' })" } 'Microsoft-Windows-WHEA-Logger' { 'erro de hardware (WHEA)' } default { 'erro de disco' } }
                $niv = $(if ($ev.ProviderName -eq 'Application Hang') { 'ATENCAO' } else { 'CRITICO' })
                Add-Achado $niv 'Vigia' ('{0:HH:mm:ss} - {1}{2}' -f $ev.TimeCreated, $tipo, $leit) ''
                Add-Evento $ev 'Durante o modo vigia'
            }
        }
        'monitorando · {0} ocorrência(s)' -f $script:VigiaVistos.Count
    }
    $st = Get-StatsFase 'Modo vigia'
    Test-TempCpu $st.CpuTempMax 'durante o modo vigia'
    Test-TempGpu $st 'durante o modo vigia'
    if (-not $script:VigiaVistos.Count) { Add-Achado OK 'Vigia' ('Nenhum travamento ou erro durante {0} de monitoramento' -f (Format-Duracao ((Get-Date) - $script:VigiaDesde).TotalSeconds)) }
}

# ---- Modo "Simular uso" ----
$CenasUso = @('Navegação', 'Vídeo', 'Escritório', 'Jogo leve', 'Picos', 'Ocioso')
$DuracaoCena = @{ 'Navegação' = 180; 'Vídeo' = 180; 'Escritório' = 180; 'Jogo leve' = 180; 'Picos' = 180; 'Ocioso' = 240 }

function Add-OcorrenciaUso([string]$tipo, [string]$texto, [bool]$critica, $hora = $null) {
    if (-not $hora) { $hora = Get-Date }
    $o = [pscustomobject]@{ Hora = $hora; Cena = $script:CenaUso; Tipo = $tipo; Texto = $texto; Critica = $critica }
    $script:UsoOcorrencias.Add($o)
    $n = $script:UsoOcorrencias.Count
    $linha = '{0:HH:mm:ss} - {1} (durante {2})' -f $hora, $texto, $o.Cena
    if ($n -eq 31) { Add-Achado INFO 'Uso simulado' 'Muitas ocorrências: as próximas aparecem só no relatório (seção Uso simulado)'; return }
    if ($n -gt 31) { Write-Host "   $linha" -ForegroundColor $(if ($critica) { 'Red' } else { 'Yellow' }); return }
    Add-Achado $(if ($critica) { 'CRITICO' } else { 'ATENCAO' }) 'Uso simulado' $linha ''
}

function Read-CongelamentosUso {
    $item = $null
    while ([DiagUso]::Gaps.TryDequeue([ref]$item)) {
        $p = $item -split '\|'
        $hora = New-Object DateTime ([long]$p[0]); $ms = [double]$p[1]
        $u = $(if ($script:Amostras.Count) { $script:Amostras[$script:Amostras.Count - 1] } else { $null })
        $leit = $(if ($u) { ' - CPU {0}, GPU {1}' -f (Fmt $u.CpuTemp '°C'), (Fmt $u.GpuTemp '°C') } else { '' })
        Add-OcorrenciaUso 'Congelamento' ('Windows congelou por {0:N1} s{1}' -f ($ms / 1000), $leit) ($ms -ge 5000) $hora
    }
}

function Start-UsoNavegador([string]$cena) {
    $nav = Find-Navegador
    if (-not $nav) { return $false }
    $pasta = Join-Path $env:TEMP 'diagpc_uso_pag'
    New-Item -ItemType Directory -Path $pasta -Force | Out-Null
    $html = Join-Path $pasta 'uso.html'
    Set-Content -Path $html -Value $UsoHtml -Encoding UTF8
    $mp4 = Join-Path $pasta 'uso.mp4'
    if (-not (Test-Path $mp4)) { $f = Get-Ferramenta 'uso.mp4'; if ($f) { Copy-Item $f $mp4 -Force } }
    $perfil = Join-Path $env:TEMP 'diagpc_navegador'
    $url = 'file:///' + ($html -replace '\\', '/') + "?cena=$cena"
    $a = @("--app=`"$url`"", '--start-maximized', '--no-first-run', '--no-default-browser-check', '--autoplay-policy=no-user-gesture-required',
        "--user-data-dir=`"$perfil`"", '--ignore-gpu-blocklist', '--disable-backgrounding-occluded-windows', '--disable-renderer-backgrounding',
        '--disable-background-timer-throttling', '--disable-features=CalculateNativeWinOcclusion')
    $script:GpuFalhaMsg = $null; $script:GpuTitulo = $null
    Start-Process -FilePath $nav -ArgumentList $a | Out-Null
    $script:GpuAtivo = $true
    return $true
}

function Test-EventosUso {
    $novos = @()
    $novos += Get-Eventos 'System' 'Microsoft-Windows-WHEA-Logger' $null $script:UsoDesde
    $novos += Get-Eventos 'System' 'Display' @(4101) $script:UsoDesde
    $novos += Get-Eventos 'System' 'disk' @(7, 51, 153) $script:UsoDesde
    foreach ($pv in 'storahci', 'stornvme') { $novos += Get-Eventos 'System' $pv @(129) $script:UsoDesde }
    $novos += Get-Eventos 'Application' 'Application Hang' @(1002) $script:UsoDesde
    foreach ($ev in @($novos | Where-Object { $_ } | Sort-Object TimeCreated)) {
        $k = "$($ev.RecordId)-$($ev.ProviderName)"
        if ($script:UsoVistos.ContainsKey($k)) { continue }
        $script:UsoVistos[$k] = $true
        $crit = $true
        switch -Wildcard ($ev.ProviderName) {
            'Display' { $tipo = 'Driver de vídeo'; $texto = 'driver de vídeo travou e reiniciou' }
            'Application Hang' { $tipo = 'Programa'; $texto = "programa parou de responder: $(try { $ev.Properties[0].Value } catch { '?' })"; $crit = $false }
            '*WHEA*' { $tipo = 'WHEA'; $texto = 'erro de hardware (WHEA)' }
            default { $tipo = 'Disco'; $texto = "erro/reset de disco ($($ev.ProviderName) $($ev.Id))" }
        }
        Add-OcorrenciaUso $tipo $texto $crit $ev.TimeCreated
        Add-Evento $ev 'Durante o uso simulado'
    }
}

function Invoke-SimularUso([int]$seg) {
    $script:UsoDesde = Get-Date
    $fimTotal = $script:UsoDesde.AddSeconds($seg)
    $script:UsoVistos = @{}
    $script:UsoUltEventos = Get-Date
    $script:UsoCiclo = 0
    $semNav = -not (Find-Navegador)
    if ($semNav) { Add-Achado INFO 'Uso simulado' 'Edge/Chrome não encontrado: cenas de navegação, vídeo e jogo leve ficaram de fora' }
    $threads = [Environment]::ProcessorCount
    [DiagUso]::StartCongelamento()
    try {
        while ((Get-Date) -lt $fimTotal -and -not $script:CancelarSolicitado) {
            $script:UsoCiclo++
            $ordem = [System.Collections.Generic.List[string]]@($CenasUso | Sort-Object { Get-Random })
            if ((Get-Random -Maximum 2) -eq 0) { [void]$ordem.Remove('Ocioso'); $ordem.Insert($ordem.IndexOf('Picos') + 1, 'Ocioso') }
            foreach ($cena in $ordem) {
                if ((Get-Date) -ge $fimTotal -or $script:CancelarSolicitado) { break }
                if ($semNav -and $cena -notin 'Escritório', 'Ocioso', 'Picos') { continue }
                $dur = [int][Math]::Min($DuracaoCena[$cena], ($fimTotal - (Get-Date)).TotalSeconds)
                if ($dur -lt 20) { break }
                $script:CenaUso = $cena
                $script:UsoIniCena = Get-Date
                $script:UsoCpuPico = $false
                $script:UsoFim = $fimTotal
                $script:UsoSemNav = $semNav
                Invoke-Fase -Nome "Uso: $cena" -Segundos $dur `
                    -Iniciar {
                        switch ($script:CenaUso) {
                            'Navegação' { [void](Start-UsoNavegador 'nav') }
                            'Vídeo' { [void](Start-UsoNavegador 'video') }
                            'Jogo leve' { [void](Start-UsoNavegador 'jogo'); [DiagCpu]::Start([Math]::Max(1, [Math]::Min(2, [int]([Environment]::ProcessorCount / 4)))) }
                            'Picos' { if (-not $script:UsoSemNav) { [void](Start-UsoNavegador 'picos') } }
                            'Escritório' { [DiagUso]::StartEscritorio() }
                        }
                    } `
                    -Parar {
                        if ($script:CenaUso -eq 'Escritório') { [DiagUso]::StopEscritorio() }
                        try { [DiagCpu]::Stop() } catch {}
                        if ($script:GpuAtivo) { Stop-GpuStress }
                        if ($script:GpuFalhaMsg) { Add-OcorrenciaUso 'Falha de vídeo' ('placa de vídeo falhou na página de teste: ' + ($script:GpuFalhaMsg -replace 'DiagPC Uso FALHA ', '')) $true; $script:GpuFalhaMsg = $null }
                        Read-CongelamentosUso
                    } `
                    -Status {
                        $s = ((Get-Date) - $script:UsoIniCena).TotalSeconds
                        if ($script:CenaUso -eq 'Picos') {
                            $deveria = ($s % 60) -lt 20
                            if ($deveria -and -not $script:UsoCpuPico) { [DiagCpu]::Start([Environment]::ProcessorCount); $script:UsoCpuPico = $true }
                            elseif (-not $deveria -and $script:UsoCpuPico) { [DiagCpu]::Stop(); $script:UsoCpuPico = $false }
                        }
                        Read-CongelamentosUso
                        if (((Get-Date) - $script:UsoUltEventos).TotalSeconds -ge 60) { $script:UsoUltEventos = Get-Date; try { Test-EventosUso } catch {} }
                        $det = $(if ($script:CenaUso -eq 'Picos') { if ($script:UsoCpuPico) { ' (pico)' } else { ' (calmo)' } } else { '' })
                        '{0}{1} · ciclo {2} · {3} ocorrência(s) · total resta {4}' -f $script:CenaUso, $det, $script:UsoCiclo, $script:UsoOcorrencias.Count, (Format-Duracao ([Math]::Max(0, ($script:UsoFim - (Get-Date)).TotalSeconds)))
                    }
                $script:PularSolicitado = $false
            }
        }
    } finally {
        [DiagUso]::StopCongelamento()
        [DiagUso]::StopEscritorio()
        try { [DiagCpu]::Stop() } catch {}
        try { Stop-GpuStress } catch {}
        Read-CongelamentosUso
        $script:CenaUso = ''
    }
    try { Test-EventosUso } catch {}
    Test-AvaliacaoUso
}

function Test-AvaliacaoUso {
    $tot = ((Get-Date) - $script:UsoDesde).TotalSeconds; $horas = $tot / 3600
    $script:Inv['Uso simulado'] = '{0} ({1} ciclo(s) de navegação, vídeo, escritório, jogo leve, picos e ocioso)' -f (Format-Duracao $tot), $script:UsoCiclo
    $a = @($script:Amostras | Where-Object { $_.Fase -like 'Uso: *' })
    $mc = $a | Where-Object { $null -ne $_.CpuTemp } | Sort-Object CpuTemp -Descending | Select-Object -First 1
    $mg = $a | Where-Object { $null -ne $_.GpuTemp } | Sort-Object GpuTemp -Descending | Select-Object -First 1
    if ($mc) { Test-TempCpu $mc.CpuTemp ('no uso simulado (cena {0})' -f $mc.Fase.Substring(5)) }
    if ($mg) {
        $hs = @($a | Where-Object { $null -ne $_.GpuHotspot } | ForEach-Object { $_.GpuHotspot })
        $st = [pscustomobject]@{ GpuTempMax = $mg.GpuTemp; GpuHotspotMax = $(if ($hs.Count) { ($hs | Measure-Object -Maximum).Maximum } else { $null }) }
        Test-TempGpu $st ('no uso simulado (cena {0})' -f $mg.Fase.Substring(5))
    }
    $oc = @($script:UsoOcorrencias)
    $porCena = [ordered]@{}
    foreach ($g in ($oc | Group-Object Cena | Sort-Object Count -Descending)) { $porCena[$g.Name] = $g.Count }
    $script:Flags.UsoCenas = $porCena
    if (-not $oc.Count) { Add-Achado OK 'Uso simulado' ('{0:N1} h de uso simulado sem travamentos, congelamentos ou erros' -f $horas); return }
    $congel = @($oc | Where-Object { $_.Tipo -eq 'Congelamento' }).Count
    $resumo = ($porCena.Keys | ForEach-Object { "$_ $($porCena[$_])x" }) -join ', '
    Add-Achado $(if (@($oc | Where-Object { $_.Critica }).Count) { 'CRITICO' } else { 'ATENCAO' }) 'Uso simulado' ('{0} ocorrência(s) em {1:N1} h de uso simulado{2}' -f $oc.Count, $horas, $(if ($congel) { " ($congel congelamento(s) do Windows)" } else { '' })) "Por cena: $resumo."
}

function Get-ConclusaoUso {
    $c = $script:Flags.UsoCenas
    if (-not $c -or -not $c.Count) { return $null }
    $total = 0; foreach ($v in $c.Values) { $total += $v }
    $pior = @($c.Keys)[0]
    if ($c[$pior] * 2 -lt $total) { return "Problemas no uso simulado espalhados em várias situações ($((@($c.Keys) | ForEach-Object { "$_ $($c[$_])x" }) -join ', ')): suspeite de software/drivers ou de defeito intermitente geral (RAM, fonte). Compare com os outros testes do relatório." }
    switch ($pior) {
        'Picos' { return 'Os problemas aconteceram nos PICOS de carga (CPU e GPU subindo de repente): sinal clássico de FONTE fraca/defeituosa ou VRM da placa-mãe. Teste com outra fonte.' }
        'Ocioso' { return 'Os problemas aconteceram com o PC OCIOSO: comum em Ryzen e em placas com estados de economia de energia instáveis. Atualize a BIOS e o chipset; teste desativar C-States/Global C-State Control e usar o plano "Equilibrado".' }
        'Vídeo' { return 'Os problemas aconteceram reproduzindo VÍDEO: driver de vídeo (reinstale com DDU), decodificador da GPU ou extensões/codecs. Se for notebook com duas placas, teste o vídeo integrado.' }
        'Jogo leve' { return 'Os problemas aconteceram com a placa de vídeo em carga média: driver, temperatura ou GPU instável. Veja as temperaturas da GPU no relatório.' }
        'Navegação' { return 'Os problemas aconteceram NAVEGANDO: navegador/extensões, aceleração de hardware do navegador, driver de vídeo ou pouca RAM.' }
        'Escritório' { return 'Os problemas aconteceram em uso de ESCRITÓRIO (cópia de arquivos e compactação): SSD/HD (travadinhas de disco), controladora/cabo SATA ou RAM.' }
    }
    return $null
}

# ---- Antes e depois ----
function Get-UuidPc { try { return "$((Get-CimInstance Win32_ComputerSystemProduct -ErrorAction Stop).UUID)" } catch { return $env:COMPUTERNAME } }
function Get-ResumoAtual {
    $a = $script:Amostras.ToArray()
    $estresse = @($a | Where-Object { $_.Fase -match 'Estresse|combinado|vigia|VRAM|Placa' })
    $rep = @($a | Where-Object { $_.Fase -eq 'Repouso' })
    $r = [ordered]@{
        Versao = $VersaoDiag; Data = $script:InicioGeral.ToString('yyyy-MM-ddTHH:mm:ss'); Uuid = (Get-UuidPc); Pc = $env:COMPUTERNAME; Modo = $script:Modo
        CpuRepouso = ($rep | Where-Object { $null -ne $_.CpuTemp } | Measure-Object CpuTemp -Average).Average
        CpuCarga = ($estresse | Where-Object { $null -ne $_.CpuTemp } | Measure-Object CpuTemp -Maximum).Maximum
        GpuCarga = ($estresse | Where-Object { $null -ne $_.GpuTemp } | Measure-Object GpuTemp -Maximum).Maximum
        ClockCarga = ($estresse | Where-Object { $_.CpuLoad -ge 85 -and $null -ne $_.CpuClock } | Measure-Object CpuClock -Average).Average
        DiscoGrav = $(if ([DiagDisk]::WrittenMB -gt 0) { [DiagDisk]::WriteMBps } else { $null })
        DiscoLeit = $(if ([DiagDisk]::WrittenMB -gt 0) { [DiagDisk]::ReadMBps } else { $null })
        Disco4kL = $(if ($script:Resumo4k) { $script:Resumo4k.R } else { $null })
        Disco4kE = $(if ($script:Resumo4k) { $script:Resumo4k.W } else { $null })
        SaudeDisco = ($script:Discos | Where-Object { $null -ne $_.SaudePct } | Measure-Object SaudePct -Minimum).Minimum
        Criticos = @($script:Achados | Where-Object Nivel -eq 'CRITICO').Count
        Atencoes = @($script:Achados | Where-Object Nivel -eq 'ATENCAO').Count
        Vram = $(if ($script:VramResultado) { "$($script:VramResultado.Resultado)" } else { $null })
        BateriaW = $(if ($script:ResumoBateria) { $script:ResumoBateria.Watts } else { $null })
    }
    return $r
}
function Save-Resumo {
    try { (Get-ResumoAtual | ConvertTo-Json) | Set-Content (Join-Path $script:PastaRel 'resumo.json') -Encoding UTF8 } catch {}
}
function Get-ResumoAnterior {
    $uuid = Get-UuidPc
    $cands = Get-ChildItem $RelRoot -Directory -ErrorAction SilentlyContinue | Where-Object { $_.FullName -ne $script:PastaRel } | Sort-Object LastWriteTime -Descending
    foreach ($d in $cands) {
        $f = Join-Path $d.FullName 'resumo.json'
        if (-not (Test-Path $f)) { continue }
        try { $j = Get-Content $f -Raw | ConvertFrom-Json; if ($j.Uuid -eq $uuid) { return $j } } catch {}
    }
    return $null
}
function Get-HtmlAntesDepois {
    if (-not (Test-Extra 'AntesDepois')) { return '' }
    $ant = Get-ResumoAnterior
    if (-not $ant) { return "<h2 id='antes-depois'>Antes e depois</h2><div class='det'>Primeiro teste deste computador: a próxima execução vai comparar com esta.</div>" }
    $at = Get-ResumoAtual
    $metr = @(
        @('Processador em repouso', 'CpuRepouso', '°C', -1), @('Processador sob carga (máx.)', 'CpuCarga', '°C', -1), @('Clock sob carga', 'ClockCarga', ' MHz', 1),
        @('Placa de vídeo sob carga (máx.)', 'GpuCarga', '°C', -1), @('SSD gravação', 'DiscoGrav', ' MB/s', 1), @('SSD leitura', 'DiscoLeit', ' MB/s', 1),
        @('SSD 4K leitura', 'Disco4kL', ' MB/s', 1), @('SSD 4K escrita', 'Disco4kE', ' MB/s', 1), @('Saúde do disco', 'SaudeDisco', '%', 1),
        @('Consumo na bateria', 'BateriaW', ' W', -1), @('Problemas críticos', 'Criticos', '', -1), @('Pontos de atenção', 'Atencoes', '', -1)
    )
    $dAnt = ConvertTo-Data $ant.Data
    $h = "<h2 id='antes-depois'>Antes e depois</h2><table><tr><th>Medida</th><th>Antes ({0:dd/MM HH:mm})</th><th>Agora</th><th>Diferença</th></tr>" -f $dAnt
    $linhas = 0
    foreach ($m in $metr) {
        $va = $ant.($m[1]); $vn = $at[$m[1]]
        if ($null -eq $va -or $null -eq $vn) { continue }
        $diff = [double]$vn - [double]$va
        $melhor = ($diff * $m[3]) -gt 0
        $cor = $(if ([Math]::Abs($diff) -lt 0.5) { '#666' } elseif ($melhor) { '#2e7d32' } else { '#c62828' })
        $seta = $(if ([Math]::Abs($diff) -lt 0.5) { '=' } elseif ($diff -gt 0) { '▲' } else { '▼' })
        $h += ("<tr><td>{0}</td><td>{1:N0}{4}</td><td>{2:N0}{4}</td><td style='color:{5};font-weight:600'>{6} {3:+#,##0;-#,##0;0}{4}</td></tr>" -f $m[0], [double]$va, [double]$vn, $diff, $m[2], $cor, $seta)
        $linhas++
    }
    if ($ant.Vram -and $at.Vram) { $h += "<tr><td>Memória de vídeo</td><td>$($ant.Vram)</td><td>$($at.Vram)</td><td></td></tr>"; $linhas++ }
    if (-not $linhas) { return "<h2 id='antes-depois'>Antes e depois</h2><div class='det'>O teste anterior ({0:dd/MM HH:mm}, modo {1}) não tem medidas em comum com este.</div>" -f $dAnt, $ant.Modo }
    return $h + '</table>'
}

# ---- Laudo em PDF ----
function ConvertTo-DataUri([string]$arq) {
    if (-not $arq -or -not (Test-Path $arq)) { return $null }
    $ext = [IO.Path]::GetExtension($arq).TrimStart('.').ToLower(); if ($ext -eq 'jpg') { $ext = 'jpeg' }; if ($ext -eq 'svg') { $ext = 'svg+xml' }
    return "data:image/$ext;base64," + [Convert]::ToBase64String([IO.File]::ReadAllBytes($arq))
}
function New-Laudo([hashtable]$dados) {
    $cfg = Get-Config
    $logo = ConvertTo-DataUri $cfg.Logo
    $ordem = @{ CRITICO = 0; ATENCAO = 1; OK = 2; INFO = 3 }
    $rot = @{ CRITICO = 'Problema'; ATENCAO = 'Atenção'; OK = 'OK'; INFO = 'Info' }
    $cores = @{ CRITICO = '#c62828'; ATENCAO = '#b26a00'; OK = '#2e7d32'; INFO = '#4b6b9b' }
    $nC = @($script:Achados | Where-Object Nivel -eq 'CRITICO').Count; $nA = @($script:Achados | Where-Object Nivel -eq 'ATENCAO').Count
    $ger = $(if ($nC) { 'Foram encontrados problemas que exigem reparo.' } elseif ($nA) { 'Equipamento funcional, com pontos de atenção.' } else { 'Nenhum problema de hardware encontrado nos testes.' })
    $corGer = $(if ($nC) { '#c62828' } elseif ($nA) { '#b26a00' } else { '#2e7d32' })
    $verGer = $(if ($nC) { 'REPROVADO' } elseif ($nA) { 'APROVADO COM RESSALVAS' } else { 'APROVADO' })
    $uuidPc = (Get-UuidPc)
    $sb = New-Object Text.StringBuilder
    [void]$sb.Append(@"
<!DOCTYPE html><html lang="pt-BR"><head><meta charset="utf-8"><title>Laudo técnico</title>
<style>
@page{size:A4;margin:12mm 14mm 14mm}
*{box-sizing:border-box}
body{font-family:"Segoe UI",Arial,sans-serif;color:#1d2330;font-size:10.5pt;margin:0;line-height:1.45}
.faixa{display:flex;justify-content:space-between;align-items:center;background:#2f5fd0;color:#fff;border-radius:10px;padding:14px 18px}
.faixa .marca{display:flex;align-items:center;gap:12px}
.faixa img{max-height:52px;max-width:180px;background:#fff;border-radius:6px;padding:3px}
.faixa .nome{font-size:15pt;font-weight:700;line-height:1.2}
.faixa .emp{text-align:right;font-size:9pt;line-height:1.5;opacity:.95}
.doc{display:flex;justify-content:space-between;align-items:flex-end;margin:16px 0 4px;border-bottom:2px solid #dde3ec;padding-bottom:6px}
h1{font-size:17pt;margin:0;color:#1d2330}
.osbox{text-align:right;font-size:9.5pt;color:#555}
.osbox b{color:#2f5fd0;font-size:11pt}
h2{font-size:12pt;margin:18px 0 6px;color:#2f5fd0;border-left:4px solid #2f5fd0;padding-left:8px}
.grid{display:grid;grid-template-columns:1fr 1fr;gap:3px 24px;font-size:10pt;margin-top:10px}
.grid div{padding:3px 0;border-bottom:1px dotted #e3e6ea}
.grid b{color:#555;font-weight:600}
.ver{margin-top:14px;border-radius:10px;overflow:hidden;border:1px solid #e3e6ea}
.ver .cab{display:flex;align-items:center;gap:14px;padding:12px 16px;color:#fff}
.ver .sel{font-size:15pt;font-weight:800;letter-spacing:.5px}
.ver .txt{font-size:10.5pt;opacity:.97}
.ver .chips{display:flex;gap:8px;padding:8px 16px;background:#f7f9fc;font-size:9.5pt}
.ver .chip{padding:2px 10px;border-radius:12px;font-weight:700}
.chip.c{background:#fde8e8;color:#c62828}.chip.a{background:#fbf1df;color:#b26a00}.chip.o{background:#e6f4ea;color:#2e7d32}
table{width:100%;border-collapse:collapse;font-size:9.5pt;margin-top:4px}
td,th{border-bottom:1px solid #e3e6ea;padding:5px 7px;text-align:left;vertical-align:top}
th{background:#eef2f9;font-weight:600;color:#33445c}
.tag{font-weight:700;font-size:8.5pt}
.pf{display:inline-block;padding:2px 10px;border-radius:12px;color:#fff;font-weight:700;font-size:8.5pt}
.saude{display:inline-block;padding:2px 9px;border-radius:12px;font-weight:700;font-size:8.5pt}
ul{margin:6px 0;padding-left:20px}li{margin:3px 0}
.disc{margin-top:14px;font-size:8.5pt;color:#667;background:#f7f9fc;border:1px solid #eceff3;border-radius:8px;padding:8px 12px}
.ass{margin-top:40px;display:flex;justify-content:space-between;gap:40px}
.ass div{flex:1;border-top:1px solid #333;padding-top:4px;text-align:center;font-size:9.5pt}
.rod{margin-top:16px;font-size:8pt;color:#99a;text-align:center;border-top:1px solid #eceff3;padding-top:8px}
</style></head><body>
<div class="faixa">
<div class="marca">$(if ($logo) { "<img src='$logo' alt='logo'>" } else { "<div class='nome'>$(HtmlEnc $cfg.EmpresaNome)</div>" })</div>
<div class="emp"><b>$(HtmlEnc $cfg.EmpresaNome)</b><br>$(HtmlEnc $cfg.EmpresaTelefone)<br>$(HtmlEnc $cfg.EmpresaEndereco)</div></div>
<div class="doc"><h1>Laudo técnico de diagnóstico</h1>
<div class="osbox">Nº da OS<br><b>$(HtmlEnc $(if ($dados.OS) { $dados.OS } else { '—' }))</b><br>$(Get-Date -Format 'dd/MM/yyyy HH:mm')</div></div>
<div class="grid">
<div><b>Cliente:</b> $(HtmlEnc $dados.Cliente)</div><div><b>Telefone:</b> $(HtmlEnc $dados.Telefone)</div>
<div><b>Equipamento:</b> $(HtmlEnc $dados.Equipamento)</div><div><b>Técnico:</b> $(HtmlEnc $cfg.Tecnico)</div>
<div><b>Processador:</b> $(HtmlEnc ([string]$script:Inv['Processador']))</div><div><b>Memória:</b> $(HtmlEnc ([string]$script:Inv['Memória RAM']))</div>
<div><b>Vídeo:</b> $(HtmlEnc ([string]$script:Inv['Placa(s) de vídeo']))</div><div><b>Sistema:</b> $(HtmlEnc ([string]$script:Inv['Windows']))</div>
</div>
<div class="ver">
<div class="cab" style="background:$corGer"><span class="sel">$verGer</span><span class="txt">$(HtmlEnc $ger)</span></div>
<div class="chips"><span class="chip c">$nC problema(s) crítico(s)</span><span class="chip a">$nA ponto(s) de atenção</span><span class="chip o">$(@($script:PassFail.Values | Where-Object { $_.Resultado -eq 'PASS' }).Count) teste(s) PASS</span></div>
</div>
"@)
    if ($script:PassFail.Count) {
        [void]$sb.Append('<h2>Testes com resultado PASS/FAIL</h2><table><tr><th>Teste</th><th>Resultado</th><th>Detalhe</th></tr>')
        foreach ($k in $script:PassFail.Keys) {
            $r = $script:PassFail[$k]; $c = @{ PASS = '#2e7d32'; FAIL = '#c62828' }["$($r.Resultado)"]; if (-not $c) { $c = '#b26a00' }
            [void]$sb.Append(("<tr><td>{0}</td><td><span class='pf' style='background:{1}'>{2}</span></td><td>{3}</td></tr>" -f (HtmlEnc $k), $c, $r.Resultado, (HtmlEnc $r.Detalhe)))
        }
        [void]$sb.Append('</table>')
    }
    [void]$sb.Append('<h2>Resultados dos testes</h2><table><tr><th style="width:80px">Situação</th><th style="width:130px">Área</th><th>Resultado</th></tr>')
    foreach ($x in ($script:Achados | Where-Object { $_.Nivel -ne 'INFO' -and $_.Categoria -ne 'Execução' } | Sort-Object { $ordem[$_.Nivel] })) {
        [void]$sb.Append(("<tr><td class='tag' style='color:{0}'>{1}</td><td>{2}</td><td>{3}</td></tr>" -f $cores[$x.Nivel], $rot[$x.Nivel], (HtmlEnc $x.Categoria), (HtmlEnc $x.Titulo)))
    }
    [void]$sb.Append('</table>')
    $disc = @($script:Discos | Where-Object { $null -ne $_.SaudePct })
    if ($disc.Count) {
        [void]$sb.Append('<h2>Armazenamento</h2><table><tr><th>Disco</th><th>Saúde</th><th>Tipo</th><th>Tamanho</th></tr>')
        foreach ($d in $disc) {
            $cs = $(if ($d.SaudePct -ge 90) { '#e6f4ea;color:#2e7d32' } elseif ($d.SaudePct -ge 50) { '#fbf1df;color:#b26a00' } else { '#fde8e8;color:#c62828' })
            [void]$sb.Append(("<tr><td>{0}</td><td><span class='saude' style='background:{1}'>{2}% · {3}</span></td><td>{4}</td><td>{5}</td></tr>" -f (HtmlEnc $d.Disco), $cs, $d.SaudePct, (HtmlEnc $d.SaudeRotulo), (HtmlEnc $d.Tipo), (HtmlEnc $d.Tamanho)))
        }
        [void]$sb.Append('</table>')
    }
    [void]$sb.Append('<h2>Diagnóstico e recomendações</h2><ul>')
    foreach ($c in $script:Conclusoes) { [void]$sb.Append("<li>$(HtmlEnc $c)</li>") }
    [void]$sb.Append('</ul>')
    if ($dados.Obs) { [void]$sb.Append("<h2>Observações do técnico</h2><div style='white-space:pre-line'>$(HtmlEnc $dados.Obs)</div>") }
    [void]$sb.Append("<div class='disc'>Este laudo reflete o estado do equipamento durante os testes automatizados realizados em $(Get-Date -Format 'dd/MM/yyyy'). Defeitos intermitentes podem não se manifestar na janela de teste. O teste de RAM cobre a memória livre do Windows; para varredura completa use MemTest86. A saúde dos discos é estimada a partir dos atributos SMART (smartmontools) e não garante contra falhas súbitas. Recomenda-se backup dos dados antes de qualquer intervenção.</div>")
    [void]$sb.Append("<div class='ass'><div>$(HtmlEnc $cfg.Tecnico)<br>Técnico responsável</div><div>$(HtmlEnc $dados.Cliente)<br>Cliente</div></div>")
    [void]$sb.Append("<div class='rod'>Gerado pelo DiagPC $VersaoDiag em $(Get-Date -Format 'dd/MM/yyyy HH:mm') · testes automatizados de temperatura, memória, disco, vídeo e registros do Windows.<br>Identificador de verificação: $(HtmlEnc $uuidPc) · documento gerado automaticamente.</div></body></html>")
    $html = Join-Path $script:PastaRel 'laudo.html'
    Set-Content -Path $html -Value $sb.ToString() -Encoding UTF8
    $pdf = Join-Path $script:PastaRel ('Laudo_{0}_{1:yyyy-MM-dd}.pdf' -f (($dados.Cliente -replace '[^\w\- ]', '').Trim() -replace '\s+', '_'), (Get-Date))
    $nav = Find-Navegador
    if ($nav) {
        $perfil = Join-Path $env:TEMP 'diagpc_pdf'
        $url = 'file:///' + ($html -replace '\\', '/')
        $a = @('--headless=new', '--disable-gpu', '--no-pdf-header-footer', '--print-to-pdf-no-header', "--user-data-dir=`"$perfil`"", "--print-to-pdf=`"$pdf`"", "`"$url`"")
        try { $p = Start-Process -FilePath $nav -ArgumentList $a -PassThru -WindowStyle Hidden; [void]$p.WaitForExit(40000) } catch {}
    }
    if (Test-Path $pdf) { return $pdf }
    return $html
}

$CodigoGui = @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Windows.Forms;

// Controles visuais do DiagPC 2.0 (tema escuro, layout "Opção 4")
public static class DT {
    public static Color Fundo = Color.FromArgb(15, 17, 22);
    public static Color Lateral = Color.FromArgb(22, 25, 32);
    public static Color Cartao = Color.FromArgb(24, 28, 36);
    public static Color Trilho = Color.FromArgb(39, 44, 55);
    public static Color Texto = Color.FromArgb(228, 232, 239);
    public static Color Suave = Color.FromArgb(139, 147, 163);
    public static Color Apagado = Color.FromArgb(95, 104, 121);
    public static Color Destaque = Color.FromArgb(79, 124, 255);
    public static Color Vermelho = Color.FromArgb(255, 107, 107);
    public static Color Amarelo = Color.FromArgb(245, 177, 76);
    public static Color Verde = Color.FromArgb(62, 207, 142);
    public static Color Lima = Color.FromArgb(163, 230, 53);
    public static string FonteUI = "Segoe UI";
    public static string FonteMono = "Consolas";

    public static GraphicsPath Arredondado(RectangleF r, float raio) {
        GraphicsPath p = new GraphicsPath();
        float d = Math.Min(raio * 2, Math.Min(r.Width, r.Height));
        if (d <= 1) { p.AddRectangle(r); return p; }
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }
    public static void Qualidade(Graphics g) {
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;
        g.PixelOffsetMode = PixelOffsetMode.HighQuality;
    }
    public static Color CorTemp(double v, double aten, double crit) {
        if (double.IsNaN(v)) return Apagado;
        if (v >= crit) return Vermelho;
        if (v >= aten) return Amarelo;
        return Verde;
    }
    public static Color Fundir(Color a, Color b, float t) {
        return Color.FromArgb((int)(a.R + (b.R - a.R) * t), (int)(a.G + (b.G - a.G) * t), (int)(a.B + (b.B - a.B) * t));
    }
}

public class DControl : Control {
    public DControl() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.SupportsTransparentBackColor, true);
        BackColor = DT.Fundo; ForeColor = DT.Texto;
    }
}

// Painel com cantos arredondados e título opcional
public class Cartao : Panel {
    public int Raio = 13;
    public Color Preenchimento = DT.Cartao;
    public string Titulo = "";
    public Cartao() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        BackColor = DT.Fundo;
        Padding = new Padding(14, 12, 14, 12);
    }
    protected override void OnPaint(PaintEventArgs e) {
        DT.Qualidade(e.Graphics);
        using (GraphicsPath p = DT.Arredondado(new RectangleF(0, 0, Width - 1, Height - 1), Raio))
        using (SolidBrush b = new SolidBrush(Preenchimento)) e.Graphics.FillPath(b, p);
        if (!string.IsNullOrEmpty(Titulo)) {
            using (Font f = new Font(DT.FonteUI, 9.5f, FontStyle.Bold))
            using (SolidBrush b = new SolidBrush(DT.Suave)) e.Graphics.DrawString(Titulo, f, b, 14, 11);
        }
    }
}

// Medidor redondo (CPU, GPU, memória, fonte)
public class Medidor : DControl {
    public string Titulo = "";
    public string Centro = "--";
    public string Linha1 = "";
    public string Linha2 = "";
    public double Fracao = 0;
    public Color CorArco = DT.Destaque;
    public Color CorCentro = DT.Texto;
    public Color Preenchimento = DT.Cartao;
    public void Definir(string centro, double fracao, Color arco, Color corCentro, string l1, string l2) {
        Centro = centro; Fracao = Math.Max(0, Math.Min(1, fracao)); CorArco = arco; CorCentro = corCentro; Linha1 = l1; Linha2 = l2; Invalidate();
    }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        using (GraphicsPath p = DT.Arredondado(new RectangleF(0, 0, Width - 1, Height - 1), 13))
        using (SolidBrush b = new SolidBrush(Preenchimento)) g.FillPath(b, p);
        float d = Math.Min(Height - 22, 76); if (d < 30) d = 30;
        RectangleF anel = new RectangleF(12, (Height - d) / 2f, d, d);
        float esp = d * 0.13f;
        RectangleF a2 = RectangleF.Inflate(anel, -esp / 2, -esp / 2);
        using (Pen trilho = new Pen(DT.Trilho, esp)) g.DrawEllipse(trilho, a2);
        if (Fracao > 0.005) using (Pen arco = new Pen(CorArco, esp)) { arco.StartCap = LineCap.Round; arco.EndCap = LineCap.Round; g.DrawArc(arco, a2, -90, (float)(360 * Fracao)); }
        float tam = Centro.Length > 4 ? d * 0.19f : d * 0.25f;
        using (Font f = new Font(DT.FonteUI, Math.Max(7f, tam), FontStyle.Bold, GraphicsUnit.Pixel))
        using (SolidBrush b = new SolidBrush(CorCentro))
        using (StringFormat sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center })
            g.DrawString(Centro, f, b, anel, sf);
        float x = anel.Right + 12;
        RectangleF areaTxt = new RectangleF(x, 0, Math.Max(10, Width - x - 8), Height);
        using (Font ft = new Font(DT.FonteUI, 10f, FontStyle.Bold))
        using (Font fm = new Font(DT.FonteMono, 9f))
        using (SolidBrush bt = new SolidBrush(DT.Texto))
        using (SolidBrush bs = new SolidBrush(DT.Suave))
        using (StringFormat sf = new StringFormat { Trimming = StringTrimming.EllipsisCharacter, FormatFlags = StringFormatFlags.NoWrap }) {
            float y = Height / 2f - 26;
            g.DrawString(Titulo, ft, bt, new RectangleF(x, y, areaTxt.Width, 20), sf);
            g.DrawString(Linha1, fm, bs, new RectangleF(x, y + 21, areaTxt.Width, 17), sf);
            g.DrawString(Linha2, fm, bs, new RectangleF(x, y + 37, areaTxt.Width, 17), sf);
        }
    }
}

// Gráfico de linhas (temperaturas)
public class Grafico : DControl {
    public string Titulo = "Temperaturas";
    public string[] Nomes = new string[] { "CPU", "GPU", "SSD" };
    public Color[] Cores = new Color[] { DT.Vermelho, DT.Destaque, DT.Lima };
    public double Min = 20, Max = 105;
    public int Capacidade = 300;
    List<double>[] _s = new List<double>[] { new List<double>(), new List<double>(), new List<double>() };
    public void Limpar() { foreach (List<double> l in _s) l.Clear(); Invalidate(); }
    public void Adicionar(double a, double b, double c) {
        double[] v = new double[] { a, b, c };
        for (int i = 0; i < 3; i++) { _s[i].Add(v[i]); if (_s[i].Count > Capacidade) _s[i].RemoveAt(0); }
        Invalidate();
    }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        using (GraphicsPath p = DT.Arredondado(new RectangleF(0, 0, Width - 1, Height - 1), 13))
        using (SolidBrush b = new SolidBrush(DT.Cartao)) g.FillPath(b, p);
        using (Font ft = new Font(DT.FonteUI, 9.5f, FontStyle.Bold))
        using (SolidBrush bs = new SolidBrush(DT.Suave)) g.DrawString(Titulo, ft, bs, 14, 10);
        float lx = Width - 14;
        using (Font fl = new Font(DT.FonteUI, 9f)) {
            for (int i = Nomes.Length - 1; i >= 0; i--) {
                double ult = _s[i].Count > 0 ? _s[i][_s[i].Count - 1] : double.NaN;
                string t = Nomes[i] + (double.IsNaN(ult) ? "" : " " + Math.Round(ult) + "°");
                SizeF sz = g.MeasureString(t, fl);
                lx -= sz.Width;
                using (SolidBrush b = new SolidBrush(Cores[i])) { g.DrawString(t, fl, b, lx, 11); g.FillRectangle(b, lx - 12, 16, 8, 8); }
                lx -= 22;
            }
        }
        RectangleF area = new RectangleF(44, 38, Width - 58, Height - 50);
        if (area.Width < 20 || area.Height < 20) return;
        using (Pen grade = new Pen(DT.Trilho, 1))
        using (Font fm = new Font(DT.FonteMono, 8f))
        using (SolidBrush bm = new SolidBrush(DT.Apagado)) {
            for (int t = 40; t <= 100; t += 20) {
                float y = (float)(area.Bottom - (t - Min) / (Max - Min) * area.Height);
                g.DrawLine(grade, area.Left, y, area.Right, y);
                g.DrawString(t + "°", fm, bm, 8, y - 7);
            }
        }
        for (int i = 0; i < 3; i++) {
            List<double> s = _s[i];
            if (s.Count < 2) continue;
            List<PointF> pts = new List<PointF>();
            for (int k = 0; k < s.Count; k++) {
                if (double.IsNaN(s[k])) continue;
                float x = area.Left + area.Width * k / (float)Math.Max(1, Capacidade - 1);
                double v = Math.Max(Min, Math.Min(Max, s[k]));
                float y = (float)(area.Bottom - (v - Min) / (Max - Min) * area.Height);
                pts.Add(new PointF(x, y));
            }
            if (pts.Count > 1) using (Pen pn = new Pen(Cores[i], 2f)) { pn.LineJoin = LineJoin.Round; g.DrawLines(pn, pts.ToArray()); }
        }
    }
}

// Barra de etapas (estado: 0 pendente, 1 ok, 2 atenção, 3 crítico, 4 em andamento)
public class Etapas : DControl {
    public string[] Nomes = new string[0];
    public int[] Estados = new int[0];
    public void Definir(string[] nomes) { Nomes = nomes; Estados = new int[nomes.Length]; Invalidate(); }
    public void Estado(int i, int e) { if (i >= 0 && i < Estados.Length) { Estados[i] = e; Invalidate(); } }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        int n = Nomes.Length; if (n == 0) return;
        float gap = 5, w = (Width - gap * (n - 1)) / n;
        using (Font f = new Font(DT.FonteUI, 8.5f))
        using (Font fb = new Font(DT.FonteUI, 8.5f, FontStyle.Bold)) {
            for (int i = 0; i < n; i++) {
                float x = i * (w + gap);
                Color c = DT.Trilho, ct = DT.Apagado; Font fo = f;
                switch (Estados[i]) {
                    case 1: c = DT.Verde; ct = DT.Suave; break;
                    case 2: c = DT.Amarelo; ct = DT.Suave; break;
                    case 3: c = DT.Vermelho; ct = DT.Suave; break;
                    case 4: c = DT.Destaque; ct = Color.White; fo = fb; break;
                }
                using (GraphicsPath p = DT.Arredondado(new RectangleF(x, 2, w, 5), 2.5f))
                using (SolidBrush b = new SolidBrush(c)) g.FillPath(b, p);
                using (SolidBrush b = new SolidBrush(ct))
                using (StringFormat sf = new StringFormat { Trimming = StringTrimming.EllipsisCharacter, FormatFlags = StringFormatFlags.NoWrap })
                    g.DrawString(Nomes[i], fo, b, new RectangleF(x, 11, w, 18), sf);
            }
        }
    }
}

// Tabela de sensores (nome, atual, máx)
public class TabelaSensores : DControl {
    public string Titulo = "Sensores";
    List<string[]> _l = new List<string[]>();
    List<Color> _c = new List<Color>();
    public double Progresso = -1;
    public string TextoProgresso = "";
    public void Limpar() { _l.Clear(); _c.Clear(); }
    public void Linha(string nome, string atual, string max, Color cor) { _l.Add(new string[] { nome, atual, max }); _c.Add(cor); }
    public void Atualizar() { Invalidate(); }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        using (GraphicsPath p = DT.Arredondado(new RectangleF(0, 0, Width - 1, Height - 1), 13))
        using (SolidBrush b = new SolidBrush(DT.Cartao)) g.FillPath(b, p);
        using (Font ft = new Font(DT.FonteUI, 9.5f, FontStyle.Bold))
        using (SolidBrush bs = new SolidBrush(DT.Suave)) g.DrawString(Titulo, ft, bs, 14, 10);
        float c1 = 14, c2 = Width * 0.52f, c3 = Width * 0.80f, y = 36, lh = 21;
        float baseProg = Progresso >= 0 ? 46 : 0;
        using (Font fm = new Font(DT.FonteMono, 9f))
        using (Font fmb = new Font(DT.FonteMono, 9f, FontStyle.Bold))
        using (SolidBrush ba = new SolidBrush(DT.Apagado))
        using (SolidBrush bt = new SolidBrush(DT.Texto))
        using (StringFormat sf = new StringFormat { Trimming = StringTrimming.EllipsisCharacter, FormatFlags = StringFormatFlags.NoWrap }) {
            g.DrawString("sensor", fm, ba, c1, y); g.DrawString("atual", fm, ba, c2, y); g.DrawString("máx", fm, ba, c3, y);
            y += lh + 2;
            for (int i = 0; i < _l.Count; i++) {
                if (y + lh > Height - 8 - baseProg) break;
                g.DrawString(_l[i][0], fm, bt, new RectangleF(c1, y, c2 - c1 - 4, lh), sf);
                using (SolidBrush bc = new SolidBrush(_c[i])) g.DrawString(_l[i][1], _c[i] == DT.Texto ? fm : fmb, bc, new RectangleF(c2, y, c3 - c2 - 4, lh), sf);
                g.DrawString(_l[i][2], fm, bt, new RectangleF(c3, y, Width - c3 - 8, lh), sf);
                y += lh;
            }
            if (_l.Count == 0) g.DrawString("Os sensores aparecem quando o teste começa.", fm, ba, new RectangleF(c1, y, Width - 28, 40));
        }
        if (Progresso >= 0) {
            float py = Height - 34;
            using (Font f = new Font(DT.FonteUI, 8.5f))
            using (SolidBrush bs = new SolidBrush(DT.Suave)) {
                g.DrawString("Progresso geral", f, bs, 14, py - 4);
                SizeF sz = g.MeasureString(TextoProgresso, f);
                g.DrawString(TextoProgresso, f, bs, Width - 14 - sz.Width, py - 4);
            }
            RectangleF tr = new RectangleF(14, py + 14, Width - 28, 7);
            using (GraphicsPath p = DT.Arredondado(tr, 3.5f)) using (SolidBrush b = new SolidBrush(DT.Trilho)) g.FillPath(b, p);
            if (Progresso > 0) {
                RectangleF fr = new RectangleF(tr.X, tr.Y, (float)(tr.Width * Math.Min(1, Progresso)), tr.Height);
                using (GraphicsPath p = DT.Arredondado(fr, 3.5f)) using (SolidBrush b = new SolidBrush(DT.Destaque)) g.FillPath(b, p);
            }
        }
    }
}

// Botão plano com estados (Primario, Perigo, Normal) e desabilitado legível
public class Botao : DControl {
    public string Estilo = "Normal";
    bool _sobre;
    public Botao() { Cursor = Cursors.Hand; Font = new Font(DT.FonteUI, 10f, FontStyle.Bold); Height = 38; }
    protected override void OnMouseEnter(EventArgs e) { _sobre = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { _sobre = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        Color fundo, texto, borda = Color.Empty;
        if (Estilo == "Primario") { fundo = DT.Destaque; texto = Color.White; }
        else if (Estilo == "Perigo") { fundo = Color.FromArgb(58, 26, 30); texto = Color.FromArgb(255, 138, 138); }
        else { fundo = Color.FromArgb(26, 30, 38); texto = DT.Texto; borda = Color.FromArgb(49, 56, 70); }
        if (!Enabled) { fundo = Color.FromArgb(30, 33, 40); texto = DT.Apagado; borda = Color.FromArgb(40, 45, 55); }
        else if (_sobre) fundo = DT.Fundir(fundo, Color.White, 0.08f);
        using (GraphicsPath p = DT.Arredondado(new RectangleF(0.5f, 0.5f, Width - 2, Height - 2), 9)) {
            using (SolidBrush b = new SolidBrush(fundo)) g.FillPath(b, p);
            if (borda != Color.Empty) using (Pen pn = new Pen(borda)) g.DrawPath(pn, p);
        }
        using (SolidBrush b = new SolidBrush(texto))
        using (StringFormat sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center })
            g.DrawString(Text, Font, b, new RectangleF(0, 0, Width, Height), sf);
    }
}

// Item de menu lateral
public class ItemMenu : DControl {
    public string Icone = "";
    public bool Selecionado;
    bool _sobre;
    public ItemMenu() { Cursor = Cursors.Hand; Height = 38; BackColor = DT.Lateral; Font = new Font(DT.FonteUI, 10f); }
    protected override void OnMouseEnter(EventArgs e) { _sobre = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { _sobre = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        if (Selecionado || _sobre) {
            using (GraphicsPath p = DT.Arredondado(new RectangleF(0, 0, Width - 1, Height - 1), 8))
            using (SolidBrush b = new SolidBrush(Selecionado ? Color.FromArgb(35, 40, 52) : Color.FromArgb(28, 32, 41))) g.FillPath(b, p);
        }
        Color c = Selecionado ? Color.White : Color.FromArgb(163, 171, 186);
        using (Font fi = new Font("Segoe MDL2 Assets", 11f))
        using (SolidBrush b = new SolidBrush(Selecionado ? DT.Destaque : c)) g.DrawString(Icone, fi, b, 10, (Height - 16) / 2f);
        using (Font ft = new Font(DT.FonteUI, 10f, Selecionado ? FontStyle.Bold : FontStyle.Regular))
        using (SolidBrush b = new SolidBrush(c))
        using (StringFormat sf = new StringFormat { LineAlignment = StringAlignment.Center, FormatFlags = StringFormatFlags.NoWrap, Trimming = StringTrimming.EllipsisCharacter })
            g.DrawString(Text, ft, b, new RectangleF(36, 0, Width - 40, Height), sf);
    }
}

// Etiqueta de status (EM ANDAMENTO, CONCLUÍDO...)
public class Selo : DControl {
    public Color CorFundo = Color.FromArgb(42, 29, 14);
    public Color CorTexto = Color.FromArgb(251, 146, 60);
    public Selo() { Font = new Font(DT.FonteUI, 8.5f, FontStyle.Bold); Height = 22; }
    public void Definir(string t, Color fundo, Color texto) {
        Text = t; CorFundo = fundo; CorTexto = texto;
        using (Graphics g = CreateGraphics()) Width = (int)g.MeasureString(t, Font).Width + 18;
        Invalidate();
    }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        if (string.IsNullOrEmpty(Text)) return;
        using (GraphicsPath p = DT.Arredondado(new RectangleF(0, 0, Width - 1, Height - 1), 5))
        using (SolidBrush b = new SolidBrush(CorFundo)) g.FillPath(b, p);
        using (SolidBrush b = new SolidBrush(CorTexto))
        using (StringFormat sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center })
            g.DrawString(Text, Font, b, new RectangleF(0, 0, Width, Height), sf);
    }
}

// Cartão de opção selecionável (modos de teste)
public class Opcao : DControl {
    public string Descricao = "";
    public bool Selecionado;
    public string Grupo = "";
    bool _sobre;
    public event EventHandler Escolhido;
    public Opcao() { Cursor = Cursors.Hand; Height = 46; BackColor = DT.Cartao; }
    protected override void OnMouseEnter(EventArgs e) { _sobre = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { _sobre = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }
    protected override void OnClick(EventArgs e) {
        if (!Enabled) return;
        if (Parent != null) foreach (Control c in Parent.Controls) { Opcao o = c as Opcao; if (o != null && o != this && o.Grupo == Grupo && o.Selecionado) { o.Selecionado = false; o.Invalidate(); } }
        Selecionado = true; Invalidate();
        if (Escolhido != null) Escolhido(this, EventArgs.Empty);
        base.OnClick(e);
    }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        Color fundo = Selecionado ? Color.FromArgb(30, 38, 62) : (_sobre ? Color.FromArgb(31, 35, 45) : Color.FromArgb(28, 32, 41));
        using (GraphicsPath p = DT.Arredondado(new RectangleF(0.5f, 0.5f, Width - 2, Height - 2), 9)) {
            using (SolidBrush b = new SolidBrush(fundo)) g.FillPath(b, p);
            using (Pen pn = new Pen(Selecionado ? DT.Destaque : Color.FromArgb(44, 50, 62), Selecionado ? 1.6f : 1f)) g.DrawPath(pn, p);
        }
        float cx = 14, cy = Height / 2f;
        using (Pen pn = new Pen(Selecionado ? DT.Destaque : DT.Apagado, 1.6f)) g.DrawEllipse(pn, cx, cy - 7, 14, 14);
        if (Selecionado) using (SolidBrush b = new SolidBrush(DT.Destaque)) g.FillEllipse(b, cx + 3.5f, cy - 3.5f, 7, 7);
        Color ct = Enabled ? DT.Texto : DT.Apagado;
        bool temDesc = !string.IsNullOrEmpty(Descricao) && Height >= 40;
        using (Font ft = new Font(DT.FonteUI, 10f, FontStyle.Bold))
        using (Font fd = new Font(DT.FonteUI, 8.75f))
        using (SolidBrush bt = new SolidBrush(ct))
        using (SolidBrush bd = new SolidBrush(DT.Suave))
        using (StringFormat sf = new StringFormat { FormatFlags = StringFormatFlags.NoWrap, Trimming = StringTrimming.EllipsisCharacter }) {
            if (temDesc) {
                g.DrawString(Text, ft, bt, new RectangleF(38, cy - 19, Width - 46, 20), sf);
                g.DrawString(Descricao, fd, bd, new RectangleF(38, cy + 1, Width - 46, 18), sf);
            } else {
                sf.LineAlignment = StringAlignment.Center;
                g.DrawString(Text, ft, bt, new RectangleF(38, 0, Width - 46, Height), sf);
            }
        }
    }
}

// Caixa de seleção escura
public class Marca : DControl {
    bool _v;
    public string Descricao = "";
    public event EventHandler Mudou;
    public bool Marcado { get { return _v; } set { if (_v != value) { _v = value; Invalidate(); if (Mudou != null) Mudou(this, EventArgs.Empty); } } }
    public Marca() { Cursor = Cursors.Hand; Height = 26; BackColor = DT.Cartao; }
    protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }
    protected override void OnClick(EventArgs e) { if (Enabled) Marcado = !Marcado; base.OnClick(e); }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        RectangleF cx = new RectangleF(2, (Height - 16) / 2f, 16, 16);
        using (GraphicsPath p = DT.Arredondado(cx, 4)) {
            if (_v) using (SolidBrush b = new SolidBrush(Enabled ? DT.Destaque : DT.Apagado)) g.FillPath(b, p);
            else using (Pen pn = new Pen(Enabled ? DT.Suave : DT.Trilho, 1.4f)) g.DrawPath(pn, p);
        }
        if (_v) using (Pen pn = new Pen(Color.White, 2f)) { pn.StartCap = LineCap.Round; pn.EndCap = LineCap.Round; g.DrawLines(pn, new PointF[] { new PointF(cx.X + 4, cx.Y + 8.5f), new PointF(cx.X + 7, cx.Y + 11.5f), new PointF(cx.X + 12.5f, cx.Y + 5) }); }
        using (Font ft = new Font(DT.FonteUI, 9.75f))
        using (Font fd = new Font(DT.FonteUI, 8.5f))
        using (SolidBrush bt = new SolidBrush(Enabled ? DT.Texto : DT.Apagado))
        using (SolidBrush bd = new SolidBrush(DT.Apagado))
        using (StringFormat sf = new StringFormat { LineAlignment = StringAlignment.Center, FormatFlags = StringFormatFlags.NoWrap, Trimming = StringTrimming.EllipsisCharacter }) {
            SizeF sz = g.MeasureString(Text, ft);
            g.DrawString(Text, ft, bt, new RectangleF(26, 0, Width - 28, Height), sf);
            if (!string.IsNullOrEmpty(Descricao)) g.DrawString(Descricao, fd, bd, new RectangleF(30 + sz.Width, 1, Math.Max(0, Width - 34 - sz.Width), Height), sf);
        }
    }
}

// Logotipo da barra lateral
public class Logo : DControl {
    public string Versao = "";
    public Logo() { BackColor = DT.Lateral; Height = 64; }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        RectangleF q = new RectangleF(6, 12, 34, 34);
        using (GraphicsPath p = DT.Arredondado(q, 9)) using (SolidBrush b = new SolidBrush(DT.Destaque)) g.FillPath(b, p);
        using (Pen pn = new Pen(Color.White, 2.3f)) {
            pn.LineJoin = LineJoin.Round; pn.StartCap = LineCap.Round; pn.EndCap = LineCap.Round;
            g.DrawLines(pn, new PointF[] { new PointF(12, 29), new PointF(17, 29), new PointF(20.5f, 21), new PointF(25.5f, 37), new PointF(29, 29), new PointF(34, 29) });
        }
        using (Font f1 = new Font(DT.FonteUI, 13f, FontStyle.Bold))
        using (Font f2 = new Font(DT.FonteUI, 8f))
        using (SolidBrush bw = new SolidBrush(Color.White))
        using (SolidBrush ba = new SolidBrush(DT.Destaque))
        using (SolidBrush bs = new SolidBrush(DT.Suave)) {
            g.DrawString("DIAG", f1, bw, 46, 10);
            SizeF s = g.MeasureString("DIAG", f1);
            g.DrawString("PC", f1, ba, 46 + s.Width - 7, 10);
            g.DrawString("por Danilo Américo", f2, bs, 47, 32);
        }
    }
}
'@

# ---------------------------------------------------------------------------
#  Interface gráfica 2.0 (layout "Opção 4")
# ---------------------------------------------------------------------------
function Get-CorGui([string]$c) {
    switch ($c) {
        'Red' { return [Drawing.Color]::FromArgb(255, 120, 120) }
        'Yellow' { return [Drawing.Color]::FromArgb(245, 190, 90) }
        'Green' { return [Drawing.Color]::FromArgb(95, 224, 165) }
        'Cyan' { return [Drawing.Color]::FromArgb(122, 162, 255) }
        'DarkCyan' { return [Drawing.Color]::FromArgb(122, 150, 200) }
        'DarkGray' { return [Drawing.Color]::FromArgb(110, 118, 134) }
        'White' { return [Drawing.Color]::White }
        default { return [Drawing.Color]::FromArgb(185, 192, 204) }
    }
}

function Add-RtfLinha($rt, [string]$t, $cor, $fonte) {
    if (-not $rt) { return }
    $rt.SelectionStart = $rt.TextLength
    $rt.SelectionLength = 0
    $rt.SelectionColor = $cor
    if ($fonte) { $rt.SelectionFont = $fonte }
    $rt.AppendText($t + "`r`n")
    $rt.SelectionStart = $rt.TextLength
    $rt.ScrollToCaret()
}

function Add-GuiLog([string]$t, [string]$cor = 'Gray', [switch]$Negrito) {
    if (-not $script:G) { return }
    Add-RtfLinha $script:G.log ('{0:HH:mm:ss}  {1}' -f (Get-Date), $t) (Get-CorGui $cor) $(if ($Negrito) { $script:G.fLogNeg } else { $script:G.fLog })
    [System.Windows.Forms.Application]::DoEvents()
}

function Add-GuiAchado([string]$nivel, [string]$titulo) {
    if (-not $script:G) { return }
    $rt = $script:G.achados
    $rot = @{ CRITICO = ' CRÍTICO '; ATENCAO = ' ATENÇÃO '; INFO = '  INFO   '; OK = '   OK    ' }[$nivel]
    $cor = @{ CRITICO = 'Red'; ATENCAO = 'Yellow'; INFO = 'DarkCyan'; OK = 'Green' }[$nivel]
    $rt.SelectionStart = $rt.TextLength; $rt.SelectionLength = 0
    $rt.SelectionColor = Get-CorGui $cor; $rt.SelectionFont = $script:G.fTag
    $rt.AppendText($rot + '  ')
    $rt.SelectionColor = [DT]::Texto; $rt.SelectionFont = $script:G.fAchado
    $rt.AppendText($titulo)
    $rt.SelectionColor = [DT]::Apagado; $rt.SelectionFont = $script:G.fTag
    $rt.AppendText(('   {0:HH:mm}' -f (Get-Date)) + "`r`n")
    $rt.SelectionStart = $rt.TextLength; $rt.ScrollToCaret()
}

function Set-GuiCabecalho([string]$estado) {
    $G = $script:G
    switch ($estado) {
        'pronto' {
            $G.selo.Definir('PRONTO', [Drawing.Color]::FromArgb(24, 40, 74), [Drawing.Color]::FromArgb(122, 162, 255))
            $G.topo.Text = 'NOVO TESTE'; $G.titulo.Text = 'Escolha o tipo de teste'; $G.sub.Text = 'e os extras que quer rodar'
            $G.b1.Text = 'INICIAR TESTE'; $G.b1.Estilo = 'Primario'; $G.b1.Visible = $true; $G.b1.Enabled = $true
            $G.b2.Visible = $false; $G.b3.Visible = $false
        }
        'rodando' {
            $G.selo.Definir('EM ANDAMENTO', [Drawing.Color]::FromArgb(42, 29, 14), [Drawing.Color]::FromArgb(251, 146, 60))
            $G.b1.Text = 'Parar'; $G.b1.Estilo = 'Perigo'; $G.b1.Enabled = $true
            $G.b2.Text = 'Pular etapa'; $G.b2.Estilo = 'Normal'; $G.b2.Visible = $true; $G.b2.Enabled = $true
            $G.b3.Visible = $false
        }
        'fim' {
            $cls = "$($script:VereditoCls)"
            $fundo = @{ crit = [Drawing.Color]::FromArgb(74, 29, 32); aten = [Drawing.Color]::FromArgb(67, 52, 26) }[$cls]; if (-not $fundo) { $fundo = [Drawing.Color]::FromArgb(23, 58, 43) }
            $txt = @{ crit = [Drawing.Color]::FromArgb(255, 138, 138); aten = [Drawing.Color]::FromArgb(245, 177, 76) }[$cls]; if (-not $txt) { $txt = [Drawing.Color]::FromArgb(95, 224, 165) }
            $G.selo.Definir('CONCLUÍDO', $fundo, $txt)
            $G.topo.Text = ('{0} · {1:dd/MM HH:mm}' -f $G.topo.Text.Split('·')[0].Trim(), (Get-Date))
            $G.titulo.Text = "$($script:Veredito)"; $G.sub.Text = ''
            $G.b1.Text = 'Abrir relatório'; $G.b1.Estilo = 'Primario'; $G.b1.Enabled = $true
            $G.b2.Text = 'Laudo PDF'; $G.b2.Estilo = 'Normal'; $G.b2.Visible = $true; $G.b2.Enabled = $true
            $G.b3.Text = 'Novo teste'; $G.b3.Visible = $true
        }
    }
    foreach ($b in $G.b1, $G.b2, $G.b3) { $b.Invalidate() }
    $G.cabBotoes.PerformLayout()
}

function Update-GuiLeitura($s, [string]$extra, [double]$resta, [double]$total) {
    $G = $script:G
    $nan = [double]::NaN
    $ct = $(if ($null -ne $s.CpuTemp) { [double]$s.CpuTemp } else { $nan })
    $l1 = '{0}{1}' -f (Fmt $s.CpuLoad '%'), $(if ($s.CpuClock) { ' · {0:N2} GHz' -f ($s.CpuClock / 1000) } else { '' })
    $G.mCpu.Definir($(if ([double]::IsNaN($ct)) { '--' } else { '{0:N0}°' -f $ct }), $(if ([double]::IsNaN($ct)) { 0 } else { $ct / 110 }), [DT]::CorTemp($ct, $LIM.CpuAtencao, $LIM.CpuCritico), [DT]::CorTemp($ct, $LIM.CpuAtencao, $LIM.CpuCritico), $l1, $(if ($null -ne $s.CpuPower) { '{0:N0} W' -f $s.CpuPower } else { '' }))
    $gt = $(if ($null -ne $s.GpuTemp) { [double]$s.GpuTemp } else { $nan })
    $G.mGpu.Definir($(if ([double]::IsNaN($gt)) { '--' } else { '{0:N0}°' -f $gt }), $(if ([double]::IsNaN($gt)) { 0 } else { $gt / 110 }), [DT]::CorTemp($gt, $LIM.GpuAtencao, $LIM.GpuCritico), [DT]::CorTemp($gt, $LIM.GpuAtencao, $LIM.GpuCritico), ('{0} · {1}' -f $script:GpuCurta, (Fmt $s.GpuLoad '%')), $(if ($null -ne $s.GpuHotspot) { 'hot spot {0:N0}°' -f $s.GpuHotspot } elseif ($null -ne $s.GpuFps) { '{0:N0} FPS' -f $s.GpuFps } else { '' }))
    $ru = $(if ($null -ne $s.RamUso) { [double]$s.RamUso } else { 0 })
    $G.mRam.Definir(('{0:N0}%' -f $ru), $ru / 100, [DT]::Destaque, [DT]::Texto, $(if ($script:RamTotalGB) { '{0:N1} / {1:N0} GB' -f ($script:RamTotalGB * $ru / 100), $script:RamTotalGB } else { '' }), $(if ($null -ne $s.DiscoTemp) { 'SSD {0:N0} °C' -f $s.DiscoTemp } else { '' }))
    if ($null -ne $s.V12) {
        $ok = ($s.V12 -ge 11.4 -and $s.V12 -le 12.6)
        $G.m4.Titulo = 'Fonte +12V'
        $G.m4.Definir(('{0:N2}' -f $s.V12), (($s.V12 - 11) / 2), $(if ($ok) { [DT]::Verde } else { [DT]::Vermelho }), [DT]::Texto, $(if ($ok) { 'dentro do limite' } else { 'FORA do limite' }), $(if ($null -ne $s.FanCpu) { 'fan {0:N0} rpm' -f $s.FanCpu } else { '' }))
    } elseif ($null -ne $s.Bateria) {
        $G.m4.Titulo = 'Bateria'
        $G.m4.Definir(('{0:N0}%' -f $s.Bateria), ($s.Bateria / 100), $(if ($s.Bateria -ge 30) { [DT]::Verde } else { [DT]::Amarelo }), [DT]::Texto, $(if ($script:BatSaude) { "saúde $($script:BatSaude)" } else { '' }), '')
    } elseif ($null -ne $s.FanCpu) {
        $G.m4.Titulo = 'Ventoinha CPU'
        $G.m4.Definir(('{0:N0}' -f $s.FanCpu), ($s.FanCpu / 3000), [DT]::Verde, [DT]::Texto, 'rpm', '')
    }
    $G.sub.Text = "$extra   ·   resta $(Format-Duracao $resta)"
    if ($script:TotalPlanejado -gt 0) {
        $dec = ((Get-Date) - $script:InicioGeral).TotalSeconds
        $G.sens.Progresso = [Math]::Min(0.99, $dec / $script:TotalPlanejado)
        $G.sens.TextoProgresso = '{0:N0}% · ~{1} min' -f ($G.sens.Progresso * 100), [Math]::Max(0, [int](($script:TotalPlanejado - $dec) / 60))
    }
    $G.graf.Adicionar($(if ($null -ne $s.CpuTemp) { [double]$s.CpuTemp } else { $nan }), $(if ($null -ne $s.GpuTemp) { [double]$s.GpuTemp } else { $nan }), $(if ($null -ne $s.DiscoTemp) { [double]$s.DiscoTemp } else { $nan }))
    Update-GuiSensores $s
    [System.Windows.Forms.Application]::DoEvents()
}

function Update-GuiSensores($s) {
    $t = $script:G.sens
    $t.Limpar()
    $mx = $script:MaxSens
    $linhas = @(
        @('CPU Package', 'CpuTemp', ' °C', 0, 'temp'), @('CPU Clock', 'CpuClock', ' GHz', 2, 'ghz'), @('CPU Power', 'CpuPower', ' W', 0, ''),
        @('Vcore', 'Vcore', ' V', 3, ''), @('+12V', 'V12', ' V', 2, 'v12'), @('+5V', 'V5', ' V', 2, 'v5'), @('+3,3V', 'V33', ' V', 2, 'v33'),
        @('Fan CPU', 'FanCpu', ' rpm', 0, ''), @('GPU Core', 'GpuTemp', ' °C', 0, 'gtemp'), @('GPU Hot Spot', 'GpuHotspot', ' °C', 0, ''),
        @('Fan GPU', 'GpuFan', ' rpm', 0, ''), @('VRAM usada', 'VramUsada', ' MB', 0, ''), @('SSD', 'DiscoTemp', ' °C', 0, ''), @('RAM em uso', 'RamUso', '%', 0, '')
    )
    foreach ($l in $linhas) {
        $v = $s.($l[1]); $m = $mx[$l[1]]
        if ($null -eq $v -and $null -eq $m) { continue }
        $fmt = "{0:N$($l[3])}"
        $div = $(if ($l[4] -eq 'ghz') { 1000 } else { 1 })
        $atual = $(if ($null -ne $v) { ($fmt -f ([double]$v / $div)) + $l[2] } else { '--' })
        $max = $(if ($null -ne $m) { $fmt -f ([double]$m / $div) } else { '' })
        $cor = [DT]::Texto
        switch ($l[4]) {
            'temp' { if ($null -ne $v) { $cor = [DT]::CorTemp([double]$v, $LIM.CpuAtencao, $LIM.CpuCritico) } }
            'gtemp' { if ($null -ne $v) { $cor = [DT]::CorTemp([double]$v, $LIM.GpuAtencao, $LIM.GpuCritico) } }
            'v12' { if ($null -ne $v) { $cor = $(if ($v -ge 11.4 -and $v -le 12.6) { [DT]::Lima } else { [DT]::Vermelho }) } }
            'v5' { if ($null -ne $v) { $cor = $(if ($v -ge 4.75 -and $v -le 5.25) { [DT]::Lima } else { [DT]::Vermelho }) } }
            'v33' { if ($null -ne $v) { $cor = $(if ($v -ge 3.135 -and $v -le 3.465) { [DT]::Lima } else { [DT]::Vermelho }) } }
        }
        $t.Linha($l[0], $atual, $max, $cor)
    }
    foreach ($p in @($script:PcieRepouso)) { if ($p) { $t.Linha("PCIe $($p.Tipo)", ('Gen{0} x{1}' -f $p.GenAtual, $p.LarguraAtual), '', [DT]::Texto) } }
    if ($null -ne $script:LatenciaMax) { $t.Linha('Latência (pico)', ('{0:N1} ms' -f $script:LatenciaMax), '', [DT]::Texto) }
    $t.Atualizar()
}

function New-Lbl([string]$texto, [int]$x, [int]$y, [int]$w, [int]$h, [float]$tam = 9.5, [string]$estilo = 'Regular', $cor = $null, [string]$fonte = 'Segoe UI') {
    $l = New-Object Windows.Forms.Label
    $l.Text = $texto; $l.Location = New-Object Drawing.Point($x, $y); $l.Size = New-Object Drawing.Size($w, $h)
    $l.Font = New-Object Drawing.Font($fonte, $tam, [Drawing.FontStyle]$estilo)
    $l.ForeColor = $(if ($cor) { $cor } else { [DT]::Texto }); $l.BackColor = [Drawing.Color]::Transparent
    return $l
}

function New-CaixaTexto([int]$x, [int]$y, [int]$w, [string]$valor = '', [switch]$Multi) {
    $t = New-Object Windows.Forms.TextBox
    $t.Location = New-Object Drawing.Point($x, $y); $t.Width = $w
    $t.BackColor = [Drawing.Color]::FromArgb(28, 32, 41); $t.ForeColor = [DT]::Texto; $t.BorderStyle = 'FixedSingle'
    $t.Font = New-Object Drawing.Font('Segoe UI', 10)
    if ($Multi) { $t.Multiline = $true; $t.Height = 90; $t.ScrollBars = 'Vertical' }
    $t.Text = $valor
    return $t
}

function New-Dialogo([string]$titulo, [int]$w, [int]$h) {
    $d = New-Object Windows.Forms.Form
    $d.Text = $titulo; $d.ClientSize = New-Object Drawing.Size($w, $h); $d.StartPosition = 'CenterParent'
    $d.FormBorderStyle = 'FixedDialog'; $d.MaximizeBox = $false; $d.MinimizeBox = $false
    $d.BackColor = [DT]::Lateral; $d.ForeColor = [DT]::Texto; $d.Font = New-Object Drawing.Font('Segoe UI', 9.5)
    return $d
}

function Show-ConfigDialog {
    $cfg = Get-Config
    $d = New-Dialogo 'DiagPC - configurações' 480 420
    $d.Controls.Add((New-Lbl 'Dados da empresa (aparecem no laudo PDF)' 20 16 440 22 10.5 'Bold'))
    $campos = @(@('Nome da empresa', 'EmpresaNome'), @('Telefone / WhatsApp', 'EmpresaTelefone'), @('Endereço / CNPJ', 'EmpresaEndereco'), @('Técnico responsável', 'Tecnico'))
    $y = 50; $tb = @{}
    foreach ($c in $campos) {
        $d.Controls.Add((New-Lbl $c[0] 20 ($y + 3) 150 22 9.5 'Regular' ([DT]::Suave)))
        $tb[$c[1]] = New-CaixaTexto 170 $y 290 "$($cfg[$c[1]])"; $d.Controls.Add($tb[$c[1]]); $y += 38
    }
    $d.Controls.Add((New-Lbl 'Logotipo' 20 ($y + 3) 150 22 9.5 'Regular' ([DT]::Suave)))
    $tLogo = New-CaixaTexto 170 $y 200 "$($cfg.Logo)"; $d.Controls.Add($tLogo)
    $bLogo = New-Object Botao; $bLogo.Text = 'Escolher...'; $bLogo.Location = New-Object Drawing.Point(376, ($y - 3)); $bLogo.Size = New-Object Drawing.Size(84, 32); $bLogo.Font = New-Object Drawing.Font('Segoe UI', 9, [Drawing.FontStyle]::Bold); $bLogo.BackColor = [DT]::Lateral
    $bLogo.Add_Click({ $o = New-Object Windows.Forms.OpenFileDialog; $o.Filter = 'Imagens|*.png;*.jpg;*.jpeg;*.svg;*.gif'; if ($o.ShowDialog() -eq 'OK') { $tLogo.Text = $o.FileName } }.GetNewClosure())
    $d.Controls.Add($bLogo); $y += 54
    $mPawn = New-Object Marca; $mPawn.Text = 'Manter o driver PawnIO instalado depois do teste'; $mPawn.Location = New-Object Drawing.Point(20, $y); $mPawn.Size = New-Object Drawing.Size(440, 26); $mPawn.BackColor = [DT]::Lateral; $mPawn.Marcado = [bool]$cfg.ManterPawnIO
    $d.Controls.Add($mPawn)
    $d.Controls.Add((New-Lbl 'Desmarcado (recomendado no PC do cliente): o DiagPC instala só durante o teste e remove no fim.' 46 ($y + 26) 414 36 8.5 'Regular' ([DT]::Apagado)))
    $ok = New-Object Botao; $ok.Text = 'Salvar'; $ok.Estilo = 'Primario'; $ok.Location = New-Object Drawing.Point(300, 370); $ok.Size = New-Object Drawing.Size(160, 38); $ok.BackColor = [DT]::Lateral
    $ok.Add_Click({ $d.DialogResult = 'OK'; $d.Close() }.GetNewClosure())
    $d.Controls.Add($ok)
    if ($d.ShowDialog($script:G.f) -eq 'OK') {
        foreach ($c in $campos) { $cfg[$c[1]] = $tb[$c[1]].Text.Trim() }
        $cfg.Logo = $tLogo.Text.Trim(); $cfg.ManterPawnIO = $mPawn.Marcado
        Save-Config $cfg
    }
}

function Show-LaudoDialog {
    if (-not $script:ArqHtml -or -not (Test-Path $script:ArqHtml)) { [Windows.Forms.MessageBox]::Show('Rode um teste primeiro: o laudo usa o resultado do último teste desta janela.', 'DiagPC') | Out-Null; return }
    $cfg = Get-Config
    $d = New-Dialogo 'DiagPC - laudo técnico em PDF' 500 430
    $d.Controls.Add((New-Lbl 'Laudo técnico para o cliente' 20 16 460 22 10.5 'Bold'))
    if (-not $cfg.EmpresaNome) { $d.Controls.Add((New-Lbl 'Dica: preencha os dados da sua empresa e o logotipo em Configurações.' 20 40 460 20 8.5 'Regular' ([DT]::Amarelo))) }
    $eq = "$($script:Inv['Computador'])" -replace '^[^-]+-\s*', ''
    $campos = @(@('Cliente', 'Cliente', ''), @('Telefone do cliente', 'Telefone', ''), @('Nº da OS', 'OS', ''), @('Equipamento', 'Equipamento', $eq))
    $y = 68; $tb = @{}
    foreach ($c in $campos) {
        $d.Controls.Add((New-Lbl $c[0] 20 ($y + 3) 150 22 9.5 'Regular' ([DT]::Suave)))
        $tb[$c[1]] = New-CaixaTexto 170 $y 310 $c[2]; $d.Controls.Add($tb[$c[1]]); $y += 38
    }
    $d.Controls.Add((New-Lbl 'Observações / serviço' 20 ($y + 3) 150 22 9.5 'Regular' ([DT]::Suave)))
    $tObs = New-CaixaTexto 170 $y 310 '' -Multi; $d.Controls.Add($tObs)
    $ok = New-Object Botao; $ok.Text = 'Gerar PDF'; $ok.Estilo = 'Primario'; $ok.Location = New-Object Drawing.Point(320, 378); $ok.Size = New-Object Drawing.Size(160, 38); $ok.BackColor = [DT]::Lateral
    $ok.Add_Click({ $d.DialogResult = 'OK'; $d.Close() }.GetNewClosure())
    $d.Controls.Add($ok)
    if ($d.ShowDialog($script:G.f) -eq 'OK') {
        $dados = @{}; foreach ($c in $campos) { $dados[$c[1]] = $tb[$c[1]].Text.Trim() }; $dados.Obs = $tObs.Text.Trim()
        $script:G.f.Cursor = 'WaitCursor'
        $arq = New-Laudo $dados
        $script:G.f.Cursor = 'Default'
        Add-GuiLog "Laudo gerado: $arq" 'Green'
        Start-Process $arq
    }
}

function Get-ListaEtapas {
    $l = @('Repouso')
    if (Test-Extra 'Latencia') { $l += 'Latencia' }
    $l += 'Coleta'
    if (-not $script:SemDisco) { $l += 'SSD' }
    if (-not $script:SemRAM) { $l += 'RAM' }
    if (-not $script:SemCPU) { $l += 'CPU' }
    if (-not $script:SemVRAM) { $l += 'VRAM' }
    if (-not $script:SemGPU) { $l += 'GPU' }
    if (-not $script:SemCPU -and -not $script:SemGPU) { $l += 'Combo' }
    if ($script:Modo -eq 'Vigia') { $l += 'Vigia' }
    if ($script:Modo -eq 'Uso') { $l += 'Uso' }
    if ((Test-Extra 'Bateria') -and $script:TemBateria) { $l += 'Bateria' }
    return $l
}

function Read-SelecaoGui {
    $G = $script:G
    $sel = $G.modos | Where-Object { $_.Selecionado } | Select-Object -First 1
    $script:Modo = $(if ($sel) { "$($sel.Tag)" } else { 'Completo' })
    $gs = $G.subGpu | Where-Object { $_.Selecionado } | Select-Object -First 1
    $script:TesteGPU = $(if ($gs) { "$($gs.Tag)" } else { 'Completo' })
    $script:MinutosEscolhido = [int]$G.nMin.Value
    $script:SemRAM = -not $G.ckRam.Marcado; $script:SemCPU = -not $G.ckCpu.Marcado; $script:SemVRAM = -not $G.ckVram.Marcado
    $script:SemGPU = -not $G.ckGpu.Marcado; $script:SemDisco = -not $G.ckDisco.Marcado
    foreach ($k in $ExtrasInfo.Keys) { $script:ExtrasSel[$k] = $G.extras[$k].Marcado }
    $script:DiasLogs = [int]$G.nDias.Value
}

function Update-GuiOpcoes {
    $G = $script:G
    if ($G.atualizando) { return }
    $G.atualizando = $true
    $sel = $G.modos | Where-Object { $_.Selecionado } | Select-Object -First 1
    $m = "$($sel.Tag)"
    $gs = "$(($G.subGpu | Where-Object { $_.Selecionado } | Select-Object -First 1).Tag)"
    $G.pGpu.Visible = ($m -eq 'PlacaVideo')
    $pers = ($m -eq 'Personalizado')
    $testes = @($G.ckRam, $G.ckCpu, $G.ckVram, $G.ckGpu, $G.ckDisco)
    foreach ($c in $testes) { $c.Enabled = $pers }
    $G.nMin.Enabled = ($m -in 'Personalizado', 'PlacaVideo', 'Vigia', 'Uso')
    $marcar = @{
        Rapido = @(1, 1, 0, 1, 1); Completo = @(1, 1, 1, 1, 1); Diagnostico = @(0, 0, 0, 0, 0); Vigia = @(0, 0, 0, 0, 0); Uso = @(0, 0, 0, 0, 0)
        PlacaVideo = @(0, 0, 1, $(if ($gs -eq 'Completo') { 1 } else { 0 }), 0)
    }
    if ($marcar.ContainsKey($m)) { for ($i = 0; $i -lt 5; $i++) { $testes[$i].Marcado = [bool]$marcar[$m][$i] } }
    if ($m -ne $G.ultimoModo -or ($m -eq 'PlacaVideo' -and $gs -ne $G.ultimoGpu)) {
        $min = @{ Rapido = 10; Completo = 35; Diagnostico = 2; Vigia = 120; Uso = 120; Personalizado = 45 }[$m]
        if ($m -eq 'PlacaVideo') { $min = @{ Vram = 10; Gradual = 8; Completo = 20 }[$gs] }
        if ($min) { $G.nMin.Value = [Math]::Max($G.nMin.Minimum, [Math]::Min($G.nMin.Maximum, $min)) }
        $G.ultimoModo = $m; $G.ultimoGpu = $gs
    }
    $G.atualizando = $false
    Read-SelecaoGui
    if ($script:Modo -eq 'Rapido' -or $script:Modo -eq 'Diagnostico') { $script:SemVRAM = $true }
    if ($script:Modo -eq 'PlacaVideo') { $script:SemCPU = $true; $script:SemRAM = $true; $script:SemDisco = $true }
    $chaves = Get-ListaEtapas
    $G.etapas.Definir([string[]]@($chaves | ForEach-Object { $NomesEtapa[$_] }))
}

function Show-Gui {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()
    if (-not ('Medidor' -as [type])) { Add-Type -TypeDefinition $CodigoGui -ReferencedAssemblies System.Windows.Forms, System.Drawing -Language CSharp -ErrorAction Stop }
    $script:Gui = $true
    $script:TemBateria = [bool](Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue)
    $script:RamTotalGB = [Math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)

    function script:Write-Host {
        param([Parameter(Position = 0, ValueFromPipeline = $true)]$Object, [switch]$NoNewline, $ForegroundColor, $BackgroundColor, $Separator)
        $t = "$Object"
        if (-not $t.Trim() -or $t.StartsWith("`r")) { return }
        Add-GuiLog $t.Trim() $(if ($ForegroundColor) { "$ForegroundColor" } else { 'Gray' })
    }

    $G = @{}; $script:G = $G
    $G.fLog = New-Object Drawing.Font('Consolas', 9.25)
    $G.fLogNeg = New-Object Drawing.Font('Consolas', 9.25, [Drawing.FontStyle]::Bold)
    $G.fTag = New-Object Drawing.Font('Consolas', 8.75, [Drawing.FontStyle]::Bold)
    $G.fAchado = New-Object Drawing.Font('Segoe UI', 9.75)

    $f = New-Object Windows.Forms.Form
    $G.f = $f
    $wa = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $f.Text = "DiagPC v$VersaoDiag - feito por Danilo Américo"
    $f.ClientSize = New-Object Drawing.Size([Math]::Min(1140, $wa.Width - 40), [Math]::Min(750, $wa.Height - 50))
    $f.MinimumSize = New-Object Drawing.Size(1000, 640)
    $f.StartPosition = 'CenterScreen'
    $f.BackColor = [DT]::Fundo; $f.ForeColor = [DT]::Texto
    $f.Font = New-Object Drawing.Font('Segoe UI', 9.5)

    $raiz = New-Object Windows.Forms.TableLayoutPanel
    $raiz.Dock = 'Fill'; $raiz.ColumnCount = 2; $raiz.RowCount = 1; $raiz.BackColor = [DT]::Fundo; $raiz.Margin = 0; $raiz.Padding = 0
    [void]$raiz.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute', 204)))
    [void]$raiz.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100)))
    [void]$raiz.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100)))
    $f.Controls.Add($raiz)

    # ---- barra lateral ----
    $lat = New-Object Windows.Forms.TableLayoutPanel
    $lat.Dock = 'Fill'; $lat.BackColor = [DT]::Lateral; $lat.Margin = 0; $lat.Padding = New-Object Windows.Forms.Padding(12, 10, 12, 12)
    $lat.ColumnCount = 1; $lat.RowCount = 3
    [void]$lat.RowStyles.Add((New-Object Windows.Forms.RowStyle('Absolute', 74)))
    [void]$lat.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100)))
    [void]$lat.RowStyles.Add((New-Object Windows.Forms.RowStyle('Absolute', 92)))
    $logo = New-Object Logo; $logo.Dock = 'Fill'
    $lat.Controls.Add($logo, 0, 0)
    $nav = New-Object Windows.Forms.FlowLayoutPanel
    $nav.Dock = 'Fill'; $nav.FlowDirection = 'TopDown'; $nav.WrapContents = $false; $nav.BackColor = [DT]::Lateral; $nav.Margin = 0
    $G.menu = @{}
    $itens = @(@('mon', 'Monitor e testes', [char]0xE9D9), @('res', 'Resultados', [char]0xE8A5), @('laudo', 'Laudo PDF', [char]0xE749), @('ad', 'Antes e depois', [char]0xE81C), @('log', 'Log completo', [char]0xE7C3), @('cfg', 'Configurações', [char]0xE713))
    foreach ($it in $itens) {
        $b = New-Object ItemMenu; $b.Text = $it[1]; $b.Icone = "$($it[2])"; $b.Width = 178; $b.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 3); $b.Tag = $it[0]
        $b.Selecionado = ($it[0] -eq 'mon')
        $nav.Controls.Add($b); $G.menu[$it[0]] = $b
    }
    $lat.Controls.Add($nav, 0, 1)
    $info = New-Object Cartao; $info.Dock = 'Fill'; $info.Preenchimento = [Drawing.Color]::FromArgb(29, 33, 41); $info.BackColor = [DT]::Lateral; $info.Margin = 0
    $tipo = $(if ($script:TemBateria) { 'Notebook' } else { 'Desktop' })
    $os = (Get-CimInstance Win32_OperatingSystem).Caption -replace 'Microsoft ', ''
    $li = New-Lbl "$env:COMPUTERNAME`n$tipo · $os" 12 10 160 40 8.75 'Regular' ([DT]::Suave); $info.Controls.Add($li)
    $lv = New-Lbl "versão $VersaoDiag" 12 54 160 20 9 'Bold' ([DT]::Destaque); $info.Controls.Add($lv)
    $lat.Controls.Add($info, 0, 2)
    $raiz.Controls.Add($lat, 0, 0)

    # ---- área principal ----
    $main = New-Object Windows.Forms.TableLayoutPanel
    $main.Dock = 'Fill'; $main.BackColor = [DT]::Fundo; $main.Margin = 0; $main.Padding = New-Object Windows.Forms.Padding(20, 14, 20, 16)
    $main.ColumnCount = 1; $main.RowCount = 4
    foreach ($h in @(@('Absolute', 66), @('Absolute', 104), @('Absolute', 42), @('Percent', 100))) { [void]$main.RowStyles.Add((New-Object Windows.Forms.RowStyle($h[0], $h[1]))) }
    $raiz.Controls.Add($main, 1, 0)

    # cabeçalho
    $cab = New-Object Windows.Forms.Panel; $cab.Dock = 'Fill'; $cab.Margin = 0; $cab.BackColor = [DT]::Fundo
    $G.selo = New-Object Selo; $G.selo.Location = New-Object Drawing.Point(0, 2); $G.selo.BackColor = [DT]::Fundo
    $G.topo = New-Lbl 'NOVO TESTE' 120 4 520 20 9 'Bold' ([DT]::Suave)
    $G.selo.Add_Resize({ $script:G.topo.Left = $script:G.selo.Right + 10 })
    $tl = New-Object Windows.Forms.FlowLayoutPanel; $tl.Location = New-Object Drawing.Point(0, 28); $tl.Size = New-Object Drawing.Size(700, 36); $tl.WrapContents = $false; $tl.BackColor = [DT]::Fundo; $tl.Anchor = 'Top,Left,Right'
    $G.titulo = New-Lbl '' 0 0 10 30 15 'Regular' ([DT]::Texto) 'Segoe UI Semibold'; $G.titulo.AutoSize = $true; $G.titulo.Margin = 0
    $G.sub = New-Lbl '' 0 0 10 24 9.5 'Regular' ([DT]::Suave) 'Consolas'; $G.sub.AutoSize = $true; $G.sub.Margin = New-Object Windows.Forms.Padding(10, 9, 0, 0)
    $tl.Controls.Add($G.titulo); $tl.Controls.Add($G.sub)
    $G.cabBotoes = New-Object Windows.Forms.FlowLayoutPanel; $G.cabBotoes.FlowDirection = 'RightToLeft'; $G.cabBotoes.Dock = 'Right'; $G.cabBotoes.Width = 470; $G.cabBotoes.BackColor = [DT]::Fundo; $G.cabBotoes.Padding = New-Object Windows.Forms.Padding(0, 12, 0, 0)
    foreach ($n in 'b1', 'b2', 'b3') { $b = New-Object Botao; $b.Size = New-Object Drawing.Size(146, 40); $b.Margin = New-Object Windows.Forms.Padding(8, 0, 0, 0); $b.BackColor = [DT]::Fundo; $G[$n] = $b; $G.cabBotoes.Controls.Add($b) }
    $cab.Controls.Add($G.cabBotoes); $cab.Controls.Add($G.selo); $cab.Controls.Add($G.topo); $cab.Controls.Add($tl)
    $G.tl = $tl
    $cab.Add_Resize({ $script:G.tl.Width = [Math]::Max(200, $this.Width - $script:G.cabBotoes.Width - 10) })
    $main.Controls.Add($cab, 0, 0)

    # medidores
    $tm = New-Object Windows.Forms.TableLayoutPanel; $tm.Dock = 'Fill'; $tm.ColumnCount = 4; $tm.RowCount = 1; $tm.Margin = 0; $tm.BackColor = [DT]::Fundo
    for ($i = 0; $i -lt 4; $i++) { [void]$tm.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 25))) }
    $tit = @('Processador', 'Placa de vídeo', 'Memória', 'Fonte +12V')
    $nomesM = @('mCpu', 'mGpu', 'mRam', 'm4')
    for ($i = 0; $i -lt 4; $i++) {
        $m = New-Object Medidor; $m.Titulo = $tit[$i]; $m.Dock = 'Fill'; $m.Margin = New-Object Windows.Forms.Padding(0, 4, $(if ($i -lt 3) { 12 } else { 0 }), 4)
        $tm.Controls.Add($m, $i, 0); $G[$nomesM[$i]] = $m
    }
    $main.Controls.Add($tm, 0, 1)

    # etapas
    $G.etapas = New-Object Etapas; $G.etapas.Dock = 'Fill'; $G.etapas.Margin = New-Object Windows.Forms.Padding(0, 8, 0, 0)
    $main.Controls.Add($G.etapas, 0, 2)

    # corpo: configuração (antes) e monitor (durante/depois)
    $corpo = New-Object Windows.Forms.Panel; $corpo.Dock = 'Fill'; $corpo.Margin = New-Object Windows.Forms.Padding(0, 6, 0, 0); $corpo.BackColor = [DT]::Fundo
    $main.Controls.Add($corpo, 0, 3)

    # -- monitor
    $vMon = New-Object Windows.Forms.TableLayoutPanel; $vMon.Dock = 'Fill'; $vMon.ColumnCount = 2; $vMon.RowCount = 1; $vMon.BackColor = [DT]::Fundo; $vMon.Visible = $false
    [void]$vMon.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 61)))
    [void]$vMon.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 39)))
    $esq = New-Object Windows.Forms.TableLayoutPanel; $esq.Dock = 'Fill'; $esq.ColumnCount = 1; $esq.RowCount = 2; $esq.Margin = New-Object Windows.Forms.Padding(0, 0, 12, 0); $esq.BackColor = [DT]::Fundo
    [void]$esq.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 46)))
    [void]$esq.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 54)))
    $G.graf = New-Object Grafico; $G.graf.Titulo = 'Temperaturas · últimos 10 min'; $G.graf.Dock = 'Fill'; $G.graf.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 12)
    $esq.Controls.Add($G.graf, 0, 0)
    $ca = New-Object Cartao; $ca.Dock = 'Fill'; $ca.Margin = 0; $ca.Titulo = 'Achados'; $ca.Padding = New-Object Windows.Forms.Padding(14, 38, 10, 10)
    foreach ($n in 'achados', 'log') {
        $rt = New-Object Windows.Forms.RichTextBox; $rt.Dock = 'Fill'; $rt.ReadOnly = $true; $rt.BorderStyle = 'None'; $rt.BackColor = [DT]::Cartao; $rt.ForeColor = [DT]::Texto; $rt.DetectUrls = $false; $rt.WordWrap = $true
        $G[$n] = $rt; $ca.Controls.Add($rt)
    }
    $G.log.Visible = $false
    $G.tabA = New-Object Botao; $G.tabA.Text = 'Achados'; $G.tabA.Estilo = 'Primario'; $G.tabA.Size = New-Object Drawing.Size(86, 26); $G.tabA.Font = New-Object Drawing.Font('Segoe UI', 8.5, [Drawing.FontStyle]::Bold); $G.tabA.BackColor = [DT]::Cartao
    $G.tabL = New-Object Botao; $G.tabL.Text = 'Log'; $G.tabL.Size = New-Object Drawing.Size(60, 26); $G.tabL.Font = $G.tabA.Font; $G.tabL.BackColor = [DT]::Cartao
    $G.tabA.Anchor = 'Top,Right'; $G.tabL.Anchor = 'Top,Right'
    $ca.Controls.Add($G.tabA); $ca.Controls.Add($G.tabL)
    $ca.Add_Resize({ $script:G.tabL.Location = New-Object Drawing.Point(($this.Width - 72), 7); $script:G.tabA.Location = New-Object Drawing.Point(($this.Width - 164), 7) })
    $G.tabA.BringToFront(); $G.tabL.BringToFront()
    $mostrar = { param($qual) $G = $script:G; $G.achados.Visible = ($qual -eq 'a'); $G.log.Visible = ($qual -eq 'l'); $G.tabA.Estilo = $(if ($qual -eq 'a') { 'Primario' } else { 'Normal' }); $G.tabL.Estilo = $(if ($qual -eq 'l') { 'Primario' } else { 'Normal' }); $G.tabA.Invalidate(); $G.tabL.Invalidate() }
    $G.mostrarAba = $mostrar
    $G.tabA.Add_Click({ & $script:G.mostrarAba 'a' })
    $G.tabL.Add_Click({ & $script:G.mostrarAba 'l' })
    $esq.Controls.Add($ca, 0, 1)
    $vMon.Controls.Add($esq, 0, 0)
    $G.sens = New-Object TabelaSensores; $G.sens.Dock = 'Fill'; $G.sens.Margin = 0
    $vMon.Controls.Add($G.sens, 1, 0)
    $corpo.Controls.Add($vMon); $G.vMon = $vMon

    # -- configuração do teste
    $vSet = New-Object Windows.Forms.TableLayoutPanel; $vSet.Dock = 'Fill'; $vSet.ColumnCount = 2; $vSet.RowCount = 1; $vSet.BackColor = [DT]::Fundo
    [void]$vSet.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 50)))
    [void]$vSet.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 50)))
    $cM = New-Object Cartao; $cM.Dock = 'Fill'; $cM.Titulo = 'Tipo de teste'; $cM.Margin = New-Object Windows.Forms.Padding(0, 0, 12, 0); $cM.Padding = New-Object Windows.Forms.Padding(14, 36, 14, 10)
    $fm = New-Object Windows.Forms.FlowLayoutPanel; $fm.Dock = 'Fill'; $fm.FlowDirection = 'TopDown'; $fm.WrapContents = $false; $fm.AutoScroll = $true; $fm.BackColor = [DT]::Cartao
    $cM.Controls.Add($fm)
    $G.modos = @()
    $modos = @(@('Rapido', 'Rápido', '~10 min · triagem rápida'), @('Completo', 'Completo', '~35 min · recomendado para "desliga" e "trava"'), @('PlacaVideo', 'Só placa de vídeo', 'VRAM (PASS/FAIL), VRAM gradual ou estresse'), @('Vigia', 'Modo vigia', 'monitora por horas e pega travamento intermitente'), @('Uso', 'Simular uso', 'horas de navegação, vídeo, escritório, picos e ocioso'), @('Diagnostico', 'Só diagnóstico', '~2 min · logs, SMART e inventário, sem estresse'), @('Personalizado', 'Personalizado', 'você escolhe os testes e o tempo'))
    foreach ($md in $modos) {
        $o = New-Object Opcao; $o.Text = $md[1]; $o.Descricao = $md[2]; $o.Tag = $md[0]; $o.Grupo = 'modo'; $o.Height = 44; $o.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 6)
        $o.Selecionado = ($md[0] -eq 'Completo')
        $o.Add_Escolhido({ Update-GuiOpcoes })
        $fm.Controls.Add($o); $G.modos += $o
    }
    $G.pGpu = New-Object Windows.Forms.FlowLayoutPanel; $G.pGpu.Height = 40; $G.pGpu.WrapContents = $false; $G.pGpu.BackColor = [DT]::Cartao; $G.pGpu.Margin = New-Object Windows.Forms.Padding(26, 0, 0, 6); $G.pGpu.Visible = $false
    $G.subGpu = @()
    foreach ($sg in @(@('Vram', 'Só VRAM'), @('Gradual', 'VRAM gradual'), @('Completo', 'Estresse + VRAM'))) {
        $o = New-Object Opcao; $o.Text = $sg[1]; $o.Tag = $sg[0]; $o.Grupo = 'gpu'; $o.Height = 34; $o.Width = 150; $o.Margin = New-Object Windows.Forms.Padding(0, 0, 6, 0)
        $o.Selecionado = ($sg[0] -eq 'Vram'); $o.Add_Escolhido({ Update-GuiOpcoes })
        $G.pGpu.Controls.Add($o); $G.subGpu += $o
    }
    $fm.Controls.Add($G.pGpu)
    $lin = New-Object Windows.Forms.Panel; $lin.Height = 36; $lin.BackColor = [DT]::Cartao; $lin.Margin = New-Object Windows.Forms.Padding(0, 4, 0, 0)
    $lin.Controls.Add((New-Lbl 'Duração (min)' 2 8 110 22 9.5 'Regular' ([DT]::Suave)))
    $G.nMin = New-Object Windows.Forms.NumericUpDown; $G.nMin.Location = New-Object Drawing.Point(112, 5); $G.nMin.Width = 80; $G.nMin.Minimum = 2; $G.nMin.Maximum = 1440; $G.nMin.Value = 35
    $lin.Controls.Add((New-Lbl 'Logs (dias)' 222 8 80 22 9.5 'Regular' ([DT]::Suave)))
    $G.nDias = New-Object Windows.Forms.NumericUpDown; $G.nDias.Location = New-Object Drawing.Point(302, 5); $G.nDias.Width = 64; $G.nDias.Minimum = 1; $G.nDias.Maximum = 365; $G.nDias.Value = $script:DiasLogs
    foreach ($n in $G.nMin, $G.nDias) { $n.BackColor = [Drawing.Color]::FromArgb(28, 32, 41); $n.ForeColor = [DT]::Texto; $n.BorderStyle = 'FixedSingle'; $n.Font = New-Object Drawing.Font('Segoe UI', 10); $lin.Controls.Add($n) }
    $fm.Controls.Add($lin)
    $fm.Add_Resize({ foreach ($c in $this.Controls) { if ($c -is [Opcao] -or $c -is [Windows.Forms.Panel]) { $c.Width = $this.ClientSize.Width - $c.Margin.Left - 4 } } })
    $vSet.Controls.Add($cM, 0, 0)

    $cE = New-Object Cartao; $cE.Dock = 'Fill'; $cE.Titulo = 'Testes'; $cE.Margin = 0; $cE.Padding = New-Object Windows.Forms.Padding(14, 34, 14, 10)
    $fe = New-Object Windows.Forms.FlowLayoutPanel; $fe.Dock = 'Fill'; $fe.FlowDirection = 'TopDown'; $fe.WrapContents = $false; $fe.AutoScroll = $true; $fe.BackColor = [DT]::Cartao
    $cE.Controls.Add($fe)
    $testes = @(@('ckRam', 'Memória RAM', ''), @('ckCpu', 'Processador (estresse)', ''), @('ckVram', 'Memória de vídeo (VRAM)', 'PASS/FAIL'), @('ckGpu', 'Placa de vídeo (estresse)', ''), @('ckDisco', 'SSD/HD (gravação e leitura)', ''))
    foreach ($t in $testes) { $mk = New-Object Marca; $mk.Text = $t[1]; $mk.Descricao = $t[2]; $mk.Marcado = $true; $mk.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 1); $G[$t[0]] = $mk; $fe.Controls.Add($mk) }
    $hx = New-Object Windows.Forms.Panel; $hx.Height = 40; $hx.BackColor = [DT]::Cartao; $hx.Margin = New-Object Windows.Forms.Padding(0, 6, 0, 2)
    $hx.Controls.Add((New-Lbl 'Extras' 0 12 80 22 9.5 'Bold' ([DT]::Suave)))
    $bP = New-Object Botao; $bP.Text = 'Padrão'; $bP.Size = New-Object Drawing.Size(78, 28); $bP.Location = New-Object Drawing.Point(80, 6); $bP.Font = New-Object Drawing.Font('Segoe UI', 8.75, [Drawing.FontStyle]::Bold); $bP.BackColor = [DT]::Cartao
    $bT = New-Object Botao; $bT.Text = 'Tudo'; $bT.Size = New-Object Drawing.Size(64, 28); $bT.Location = New-Object Drawing.Point(164, 6); $bT.Font = $bP.Font; $bT.BackColor = [DT]::Cartao
    $hx.Controls.Add($bP); $hx.Controls.Add($bT)
    $fe.Controls.Add($hx)
    $G.extras = @{}
    foreach ($k in $ExtrasInfo.Keys) {
        $mk = New-Object Marca; $mk.Text = $ExtrasInfo[$k].Nome; $mk.Descricao = $ExtrasInfo[$k].Desc; $mk.Marcado = [bool]$script:ExtrasSel[$k]; $mk.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 1)
        if ($k -eq 'Bateria' -and -not $script:TemBateria) { $mk.Marcado = $false; $mk.Enabled = $false; $mk.Descricao = 'sem bateria neste PC' }
        $mk.Add_Mudou({ Update-GuiOpcoes })
        $G.extras[$k] = $mk; $fe.Controls.Add($mk)
    }
    foreach ($c in @($G.ckRam, $G.ckCpu, $G.ckVram, $G.ckGpu, $G.ckDisco)) { $c.Add_Mudou({ Update-GuiOpcoes }) }
    $bP.Add_Click({ Set-ExtrasPadrao; foreach ($k in $script:G.extras.Keys) { if ($script:G.extras[$k].Enabled) { $script:G.extras[$k].Marcado = $script:ExtrasSel[$k] } } })
    $bT.Add_Click({ Set-ExtrasTudo; foreach ($k in $script:G.extras.Keys) { if ($script:G.extras[$k].Enabled) { $script:G.extras[$k].Marcado = $true } } })
    $fe.Add_Resize({ foreach ($c in $this.Controls) { $c.Width = $this.ClientSize.Width - 4 } })
    $vSet.Controls.Add($cE, 1, 0)
    $corpo.Controls.Add($vSet); $G.vSet = $vSet

    $G.trocarVista = { param($mon) $script:G.vMon.Visible = $mon; $script:G.vSet.Visible = -not $mon }

    # ---- ações ----
    $G.acaoIniciar = {
        $G = $script:G
        Read-SelecaoGui
        & $G.trocarVista $true
        & $G.mostrarAba 'a'
        $G.achados.Clear(); $G.log.Clear(); $G.graf.Limpar(); $G.sens.Limpar(); $G.sens.Progresso = 0; $G.sens.Atualizar()
        $G.topo.Text = ('{0} · {1}' -f (@{ Rapido = 'TESTE RÁPIDO'; Completo = 'TESTE COMPLETO'; PlacaVideo = 'PLACA DE VÍDEO'; Vigia = 'MODO VIGIA'; Uso = 'SIMULAR USO'; Diagnostico = 'SÓ DIAGNÓSTICO'; Personalizado = 'PERSONALIZADO' }[$script:Modo]), 'preparando')
        Set-GuiCabecalho 'rodando'
        foreach ($b in $G.menu.Values) { $b.Enabled = ($b.Tag -in 'mon', 'log') }
        $script:Rodando = $true
        try { Start-Diagnostico } catch { Add-GuiLog ("   " + $_.Exception.Message) 'Yellow' }
        finally {
            $script:Rodando = $false
            foreach ($b in $G.menu.Values) { $b.Enabled = $true }
            $G.sens.Progresso = 1; $G.sens.TextoProgresso = 'concluído'; $G.sens.Atualizar()
            Set-GuiCabecalho 'fim'
            if ($script:FecharAoTerminar) { $G.f.Close() }
        }
    }
    $G.b1.Add_Click({
            $G = $script:G
            switch ($G.b1.Text) {
                'INICIAR TESTE' { & $G.acaoIniciar }
                'Parar' { if ("$([Windows.Forms.MessageBox]::Show('Parar o teste agora? Um relatório parcial será gerado.', 'DiagPC', 'YesNo', 'Question'))" -eq 'Yes') { $script:CancelarSolicitado = $true; $G.b1.Enabled = $false } }
                'Abrir relatório' { if ($script:ArqHtml -and (Test-Path $script:ArqHtml)) { Start-Process $script:ArqHtml } }
            }
        })
    $G.b2.Add_Click({
            $G = $script:G
            if ($G.b2.Text -eq 'Pular etapa') { $script:PularSolicitado = $true; Add-GuiLog 'Pulando etapa...' 'Yellow' }
            elseif ($G.b2.Text -eq 'Laudo PDF') { Show-LaudoDialog }
        })
    $G.b3.Add_Click({ & $script:G.trocarVista $false; Set-GuiCabecalho 'pronto'; Update-GuiOpcoes })
    $G.menu['mon'].Add_Click({ if (-not $script:Rodando -and -not $script:ArqHtml) { & $script:G.trocarVista $false } else { & $script:G.trocarVista $true; & $script:G.mostrarAba 'a' } })
    $G.menu['log'].Add_Click({ & $script:G.trocarVista $true; & $script:G.mostrarAba 'l' })
    $G.menu['res'].Add_Click({ if ($script:ArqHtml -and (Test-Path $script:ArqHtml)) { Start-Process $script:ArqHtml } else { Start-Process explorer.exe $RelRoot } })
    $G.menu['ad'].Add_Click({ if ($script:ArqHtml -and (Test-Path $script:ArqHtml)) { Start-Process $script:ArqHtml } else { [Windows.Forms.MessageBox]::Show('A comparação aparece no relatório a partir do segundo teste do mesmo PC (extra "Antes e depois").', 'DiagPC') | Out-Null } })
    $G.menu['laudo'].Add_Click({ Show-LaudoDialog })
    $G.menu['cfg'].Add_Click({ Show-ConfigDialog })
    foreach ($b in $G.menu['mon'], $G.menu['log']) { $b.Add_Click({ foreach ($o in $script:G.menu.Values) { $o.Selecionado = ($o -eq $this); $o.Invalidate() } }) }

    $f.Add_FormClosing({
            param($s, $e)
            if ($script:Rodando) {
                $r = [Windows.Forms.MessageBox]::Show('Um teste está em andamento. Parar e fechar? Um relatório parcial será gerado.', 'DiagPC', 'YesNo', 'Warning')
                if ("$r" -eq 'Yes') { $script:CancelarSolicitado = $true; $script:FecharAoTerminar = $true }
                $e.Cancel = $true
            }
        })

    $G.mCpu.Definir('--', 0, [DT]::Apagado, [DT]::Apagado, 'aguardando teste', '')
    $G.mGpu.Definir('--', 0, [DT]::Apagado, [DT]::Apagado, '', '')
    $G.mRam.Definir('--', 0, [DT]::Apagado, [DT]::Apagado, "$($script:RamTotalGB) GB", '')
    $G.m4.Definir('--', 0, [DT]::Apagado, [DT]::Apagado, '', '')
    Set-GuiCabecalho 'pronto'
    & $G.trocarVista $false
    Update-GuiOpcoes
    Add-GuiLog "DiagPC versão $VersaoDiag - feito por Danilo Américo" 'Cyan' -Negrito
    [DiagSys]::OcultarConsole()
    [void]$f.ShowDialog()
}

# ---------------------------------------------------------------------------
#  Início
# ---------------------------------------------------------------------------
$script:TemBateria = [bool](Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue)
Set-ExtrasDeParametro
if ($Console -or $Modo) {
    [DiagSys]::DesativarQuickEdit()
    Show-Banner
    Read-MenuConsole
    try { Start-Diagnostico } catch { Write-Host "   $($_.Exception.Message)" -ForegroundColor Yellow }
    Write-Host ''
    Read-Host '   Pressione ENTER para fechar' | Out-Null
} else {
    try { Show-Gui }
    catch {
        Write-Host "Erro na interface gráfica: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host 'Use o modo console:  DiagPC.ps1 -Console' -ForegroundColor Yellow
        Read-Host 'ENTER para sair' | Out-Null
    }
}
