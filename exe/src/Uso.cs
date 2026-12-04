using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Management;
using System.Threading;

namespace DiagPCApp {

    // Modo "Simular uso": ciclos de cenas de uso real (navegação, vídeo, escritório, jogo leve, picos, ocioso)
    // por horas, vigiando travamentos, congelamentos do Windows, erros e temperaturas.
    public partial class Motor {

        public class Ocorrencia { public DateTime Hora; public string Cena, Tipo, Texto; public bool Critica; }
        public readonly List<Ocorrencia> UsoOcorrencias = new List<Ocorrencia>();
        static readonly string[] CenasUso = { "Navegação", "Vídeo", "Escritório", "Jogo leve", "Picos", "Ocioso" };
        static readonly Dictionary<string, int> DuracaoCena = new Dictionary<string, int> { { "Navegação", 180 }, { "Vídeo", 180 }, { "Escritório", 180 }, { "Jogo leve", 180 }, { "Picos", 180 }, { "Ocioso", 240 } };

        string cenaAtual = "";
        volatile bool vigiaCongelamento, escritorioAtivo;
        Thread tCongela, tEscritorio;

        void AddOcorrencia(string tipo, string texto, bool critica, DateTime? hora = null) {
            Ocorrencia o = new Ocorrencia { Hora = hora ?? DateTime.Now, Cena = cenaAtual, Tipo = tipo, Texto = texto, Critica = critica };
            int n; lock (UsoOcorrencias) { UsoOcorrencias.Add(o); n = UsoOcorrencias.Count; }
            if (n == 31) { AddAchado("INFO", "Uso simulado", "Muitas ocorrências: as próximas aparecem só no relatório (seção Uso simulado)"); return; }
            if (n > 31) { Log(o.Hora.ToString("HH:mm:ss") + " - " + texto + " (durante " + o.Cena + ")", critica ? "Red" : "Yellow"); return; }
            AddAchado(critica ? "CRITICO" : "ATENCAO", "Uso simulado", o.Hora.ToString("HH:mm:ss") + " - " + texto + " (durante " + o.Cena + ")");
        }

        // ---------- detector de congelamento: um relógio que deveria "bater" a cada 100 ms ----------
        void IniciarDetectorCongelamento() {
            vigiaCongelamento = true;
            tCongela = new Thread(() => {
                Stopwatch sw = Stopwatch.StartNew(); long ant = sw.ElapsedMilliseconds;
                while (vigiaCongelamento) {
                    Thread.Sleep(100);
                    long agora = sw.ElapsedMilliseconds, gap = agora - ant - 100; ant = agora;
                    if (gap >= 1500) {
                        Amostra u; lock (Amostras) u = Amostras.LastOrDefault();
                        string leit = u != null ? U.Fmt(" - CPU {0}, GPU {1}", U.F(u.CpuTemp, "°C"), U.F(u.GpuTemp, "°C")) : "";
                        AddOcorrencia("Congelamento", U.Fmt("Windows congelou por {0:N1} s{1}", gap / 1000.0, leit), gap >= 5000, DateTime.Now.AddMilliseconds(-gap));
                    }
                }
            }) { IsBackground = true, Priority = ThreadPriority.Highest, Name = "DiagPC-congelamento" };
            tCongela.Start();
        }

        // ---------- cena "Escritório": compactar, copiar arquivos e picos curtos em 1-2 núcleos ----------
        void IniciarEscritorio() {
            escritorioAtivo = true;
            tEscritorio = new Thread(() => {
                Random r = new Random();
                string pasta = Path.Combine(Path.GetTempPath(), "diagpc_uso");
                try { Directory.CreateDirectory(pasta); } catch { }
                byte[] bloco = new byte[4 << 20];
                while (escritorioAtivo) {
                    try {
                        switch (r.Next(3)) {
                            case 0: // compactar e descompactar (como abrir/salvar arquivos grandes)
                                for (int i = 0; i < bloco.Length; i++) bloco[i] = (byte)(r.Next(16) + (i % 64 == 0 ? r.Next(200) : 0));
                                using (MemoryStream m = new MemoryStream()) {
                                    for (int k = 0; k < 8 && escritorioAtivo; k++) using (DeflateStream d = new DeflateStream(m, CompressionMode.Compress, true)) d.Write(bloco, 0, bloco.Length);
                                }
                                break;
                            case 1: { // copiar arquivos (como mover fotos/documentos)
                                    string a = Path.Combine(pasta, "origem.bin"), b = Path.Combine(pasta, "copia.bin");
                                    r.NextBytes(bloco);
                                    using (FileStream f = new FileStream(a, FileMode.Create)) for (int k = 0; k < 48 && escritorioAtivo; k++) f.Write(bloco, 0, bloco.Length);
                                    File.Copy(a, b, true); File.Delete(a); File.Delete(b);
                                    break;
                                }
                            default: { // pico de cálculo em 1-2 núcleos (como abrir programa ou recalcular planilha)
                                    int n = 1 + r.Next(2); DateTime fim = DateTime.Now.AddSeconds(3 + r.Next(8));
                                    Thread[] ts = new Thread[n];
                                    for (int i = 0; i < n; i++) { ts[i] = new Thread(() => { double x = 1; while (DateTime.Now < fim && escritorioAtivo) for (int j = 0; j < 100000; j++) x = Math.Sqrt(x * 1.000001 + j); }) { IsBackground = true }; ts[i].Start(); }
                                    foreach (Thread t in ts) t.Join();
                                    break;
                                }
                        }
                    } catch { }
                    for (int s = 0; s < 10 + r.Next(30) && escritorioAtivo; s++) Thread.Sleep(100);
                }
                try { Directory.Delete(pasta, true); } catch { }
            }) { IsBackground = true, Name = "DiagPC-escritorio" };
            tEscritorio.Start();
        }
        void PararEscritorio() { escritorioAtivo = false; if (tEscritorio != null) try { tEscritorio.Join(15000); } catch { } }

        // ---------- navegador em janela normal (como um usuário) ----------
        bool AbrirUso(string cena) {
            string nav = U.Navegador();
            if (nav == null) return false;
            string pasta = Path.Combine(Path.GetTempPath(), "diagpc_uso_pag");
            Directory.CreateDirectory(pasta);
            string html = Path.Combine(pasta, "uso.html");
            File.WriteAllText(html, U.Recurso("uso.html"), System.Text.Encoding.UTF8);
            U.ExtrairRecurso("uso.mp4", Path.Combine(pasta, "uso.mp4"));
            string perfil = Path.Combine(Path.GetTempPath(), "diagpc_navegador");
            string url = "file:///" + html.Replace('\\', '/') + "?cena=" + cena;
            GpuFalhaMsg = null; GpuTitulo = null;
            Process.Start(new ProcessStartInfo(nav, "--app=\"" + url + "\" --start-maximized --no-first-run --no-default-browser-check --autoplay-policy=no-user-gesture-required --user-data-dir=\"" + perfil + "\" --ignore-gpu-blocklist --disable-backgrounding-occluded-windows --disable-renderer-backgrounding --disable-background-timer-throttling --disable-features=CalculateNativeWinOcclusion") { UseShellExecute = false });
            NavAtivo = true;
            return true;
        }

        // ---------- eventos do Windows (como no modo vigia) ----------
        void ChecarEventosUso(DateTime desde, HashSet<string> vistos) {
            List<Evento> nv = new List<Evento>();
            nv.AddRange(Eventos.Ler("System", "Microsoft-Windows-WHEA-Logger", null, desde));
            nv.AddRange(Eventos.Ler("System", "Display", new[] { 4101 }, desde));
            nv.AddRange(Eventos.Ler("System", "disk", new[] { 7, 51, 153 }, desde));
            foreach (string pv in new[] { "storahci", "stornvme" }) nv.AddRange(Eventos.Ler("System", pv, new[] { 129 }, desde));
            nv.AddRange(Eventos.Ler("Application", "Application Hang", new[] { 1002 }, desde));
            foreach (Evento ev in nv.OrderBy(e => e.Hora)) {
                if (!vistos.Add(ev.RecordId + "-" + ev.Fonte)) continue;
                string tipo, texto; bool crit = true;
                if (ev.Fonte == "Display") { tipo = "Driver de vídeo"; texto = "driver de vídeo travou e reiniciou"; }
                else if (ev.Fonte == "Application Hang") { tipo = "Programa"; texto = "programa parou de responder: " + ev.Prop(0); crit = false; }
                else if (ev.Fonte.Contains("WHEA")) { tipo = "WHEA"; texto = "erro de hardware (WHEA)"; }
                else { tipo = "Disco"; texto = "erro/reset de disco (" + ev.Fonte + " " + ev.Id + ")"; }
                AddOcorrencia(tipo, texto, crit, ev.Hora);
                AddEvento(ev, "Durante o uso simulado");
            }
        }

        // ---------- execução ----------
        void SimularUso(int seg) {
            DateTime ini = DateTime.Now, fimTotal = ini.AddSeconds(seg), ultEventos = DateTime.Now;
            HashSet<string> vistos = new HashSet<string>();
            Random r = new Random();
            int ciclo = 0, nThreads = Environment.ProcessorCount;
            bool semNavegador = U.Navegador() == null;
            if (semNavegador) AddAchado("INFO", "Uso simulado", "Edge/Chrome não encontrado: cenas de navegação, vídeo, jogo e picos de vídeo ficaram de fora");
            IniciarDetectorCongelamento();
            try {
                while (DateTime.Now < fimTotal && !Cancelar) {
                    ciclo++;
                    List<string> ordem = CenasUso.OrderBy(x => r.Next()).ToList();
                    int iO = ordem.IndexOf("Ocioso"), iP = ordem.IndexOf("Picos");
                    if (iO >= 0 && iP >= 0 && iO != iP + 1 && r.Next(2) == 0) { ordem.Remove("Ocioso"); ordem.Insert(ordem.IndexOf("Picos") + 1, "Ocioso"); }
                    foreach (string cena in ordem) {
                        if (DateTime.Now >= fimTotal || Cancelar) break;
                        if (semNavegador && cena != "Escritório" && cena != "Ocioso" && cena != "Picos") continue;
                        cenaAtual = cena;
                        int dur = (int)Math.Min(DuracaoCena[cena], (fimTotal - DateTime.Now).TotalSeconds);
                        if (dur < 20) break;
                        DateTime iniCena = DateTime.Now; bool cpuPico = false;
                        int cicloLocal = ciclo;
                        Action iniciar = () => {
                            switch (cena) {
                                case "Navegação": AbrirUso("nav"); break;
                                case "Vídeo": AbrirUso("video"); break;
                                case "Jogo leve": AbrirUso("jogo"); DiagCpu.Start(Math.Max(1, Math.Min(2, nThreads / 4))); break;
                                case "Picos": if (!semNavegador) AbrirUso("picos"); break;
                                case "Escritório": IniciarEscritorio(); break;
                            }
                        };
                        Action parar = () => {
                            if (cena == "Escritório") PararEscritorio();
                            try { DiagCpu.Stop(); } catch { }
                            if (NavAtivo) PararNavegador();
                            if (GpuFalhaMsg != null && !UsoOcorrencias.Any(o => o.Tipo == "Falha de vídeo" && (DateTime.Now - o.Hora).TotalMinutes < 5)) AddOcorrencia("Falha de vídeo", "placa de vídeo falhou na página de teste: " + GpuFalhaMsg.Replace("DiagPC Uso FALHA ", ""), true);
                        };
                        RodarFase("Uso: " + cena, dur, iniciar, parar, () => {
                            double s = (DateTime.Now - iniCena).TotalSeconds;
                            if (cena == "Picos") {
                                bool deveria = s % 60 < 20;
                                if (deveria && !cpuPico) { DiagCpu.Start(nThreads); cpuPico = true; }
                                else if (!deveria && cpuPico) { DiagCpu.Stop(); cpuPico = false; }
                            }
                            if ((DateTime.Now - ultEventos).TotalSeconds >= 60) { ultEventos = DateTime.Now; try { ChecarEventosUso(ini, vistos); } catch { } }
                            int n; lock (UsoOcorrencias) n = UsoOcorrencias.Count;
                            string det = cena == "Picos" ? (cpuPico ? " (pico)" : " (calmo)") : "";
                            return U.Fmt("{0}{1} · ciclo {2} · {3} ocorrência(s) · total resta {4}", cena, det, cicloLocal, n, U.Dur(Math.Max(0, (fimTotal - DateTime.Now).TotalSeconds)));
                        });
                        Pular = false;
                    }
                }
            } finally {
                vigiaCongelamento = false;
                PararEscritorio();
                try { DiagCpu.Stop(); } catch { }
                try { PararNavegador(); } catch { }
                cenaAtual = "";
            }
            try { ChecarEventosUso(ini, vistos); } catch { }
            AvaliarUso(ini, ciclo);
        }

        void AvaliarUso(DateTime ini, int ciclos) {
            double horas = (DateTime.Now - ini).TotalHours;
            SetInv("Uso simulado", U.Fmt("{0} ({1} ciclo(s) de navegação, vídeo, escritório, jogo leve, picos e ocioso)", U.Dur((DateTime.Now - ini).TotalSeconds), ciclos));
            List<Amostra> a; lock (Amostras) a = Amostras.Where(x => x.Fase.StartsWith("Uso: ")).ToList();
            Amostra mc = a.Where(x => U.Ok(x.CpuTemp)).OrderByDescending(x => x.CpuTemp).FirstOrDefault();
            Amostra mg = a.Where(x => U.Ok(x.GpuTemp)).OrderByDescending(x => x.GpuTemp).FirstOrDefault();
            if (mc != null) TempCpu(mc.CpuTemp, "no uso simulado (cena " + mc.Fase.Substring(5) + ")");
            if (mg != null) { Stats st = new Stats(); st.Max["GpuTemp"] = mg.GpuTemp; double h = a.Select(x => x.GpuHotspot).Where(U.Ok).DefaultIfEmpty(double.NaN).Max(); if (U.Ok(h)) st.Max["GpuHotspot"] = h; TempGpu(st, "no uso simulado (cena " + mg.Fase.Substring(5) + ")"); }
            List<Ocorrencia> oc; lock (UsoOcorrencias) oc = UsoOcorrencias.ToList();
            Dictionary<string, int> porCena = oc.GroupBy(o => o.Cena).ToDictionary(g => g.Key, g => g.Count());
            Flags["UsoCenas"] = porCena;
            int congel = oc.Count(o => o.Tipo == "Congelamento");
            if (oc.Count == 0) { AddAchado("OK", "Uso simulado", U.Fmt("{0:N1} h de uso simulado sem travamentos, congelamentos ou erros", horas)); return; }
            Flags["UsoProblemas"] = oc.Count;
            string resumo = string.Join(", ", porCena.OrderByDescending(k => k.Value).Select(k => k.Key + " " + k.Value + "x"));
            AddAchado(oc.Any(o => o.Critica) ? "CRITICO" : "ATENCAO", "Uso simulado", U.Fmt("{0} ocorrência(s) em {1:N1} h de uso simulado{2}", oc.Count, horas, congel > 0 ? " (" + congel + " congelamento(s) do Windows)" : ""), "Por cena: " + resumo + ".");
        }

        string ConclusaoUso() {
            object o; if (!Flags.TryGetValue("UsoCenas", out o)) return null;
            Dictionary<string, int> c = o as Dictionary<string, int>;
            if (c == null || c.Count == 0) return null;
            int total = c.Values.Sum(); string pior = c.OrderByDescending(k => k.Value).First().Key;
            if (c[pior] * 2 < total) return "Problemas no uso simulado espalhados em várias situações (" + string.Join(", ", c.Select(k => k.Key + " " + k.Value + "x")) + "): suspeite de software/drivers ou de defeito intermitente geral (RAM, fonte). Compare com os outros testes do relatório.";
            switch (pior) {
                case "Picos": return "Os problemas aconteceram nos PICOS de carga (CPU e GPU subindo de repente): sinal clássico de FONTE fraca/defeituosa ou VRM da placa-mãe. Teste com outra fonte.";
                case "Ocioso": return "Os problemas aconteceram com o PC OCIOSO: comum em Ryzen e em placas com estados de economia de energia instáveis. Atualize a BIOS e o chipset; teste desativar C-States/Global C-State Control e usar o plano \"Equilibrado\".";
                case "Vídeo": return "Os problemas aconteceram reproduzindo VÍDEO: driver de vídeo (reinstale com DDU), decodificador da GPU ou extensões/codecs. Se for notebook com duas placas, teste o vídeo integrado.";
                case "Jogo leve": return "Os problemas aconteceram com a placa de vídeo em carga média: driver, temperatura ou GPU instável. Veja as temperaturas da GPU no relatório.";
                case "Navegação": return "Os problemas aconteceram NAVEGANDO: navegador/extensões, aceleração de hardware do navegador, driver de vídeo ou pouca RAM.";
                case "Escritório": return "Os problemas aconteceram em uso de ESCRITÓRIO (cópia de arquivos e compactação): SSD/HD (travadinhas de disco), controladora/cabo SATA ou RAM.";
            }
            return null;
        }
    }
}
