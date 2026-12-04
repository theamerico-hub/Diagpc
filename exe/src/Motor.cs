using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;

namespace DiagPCApp {

    public interface IUi {
        void Log(string texto, string cor);
        void Achado(string nivel, string titulo);
        void Etapa(string titulo, string sub);
        void Leitura(Amostra s, string extra, double resta, double total);
        void DefinirEtapas(string[] nomes);
        void EstadoEtapa(int indice, int estado);
        bool Perguntar(string msg, string titulo, bool okCancelar);
        void Avisar(string msg, string titulo);
    }

    public class CanceladoException : Exception { public CanceladoException() : base("Teste interrompido pelo usuário") { } }

    public partial class Motor {
        public const string Versao = "1.1";
        public static readonly string[] ExtrasChaves = { "Tensoes", "AVX", "Latencia", "PCIe", "SSD4K", "RamBoot", "Bateria", "AntesDepois" };
        public static readonly Dictionary<string, string[]> ExtrasInfo = new Dictionary<string, string[]> {
            { "Tensoes", new[] { "Tensões e ventoinhas", "fonte +12V/+5V/+3,3V e RPM" } },
            { "AVX", new[] { "CPU pesado (AVX2)", "esquenta como o Prime95" } },
            { "Latencia", new[] { "Latência (travadinhas)", "40 s em repouso" } },
            { "PCIe", new[] { "PCIe, XMP e overclock", "slot e perfis de clock" } },
            { "SSD4K", new[] { "SSD 4K aleatório", "estilo CrystalDiskMark" } },
            { "RamBoot", new[] { "RAM completa no boot", "agenda e reinicia no fim" } },
            { "Bateria", new[] { "Bateria real (notebook)", "descarga de 10 min" } },
            { "AntesDepois", new[] { "Antes e depois", "compara com o último teste" } }
        };
        public static readonly Dictionary<string, string> NomesEtapa = new Dictionary<string, string> {
            { "Repouso", "Repouso" }, { "Latencia", "Latência" }, { "Coleta", "Logs e SMART" }, { "SSD", "SSD" }, { "RAM", "RAM" }, { "CPU", "CPU" },
            { "VRAM", "VRAM" }, { "GPU", "GPU" }, { "Combo", "CPU+GPU" }, { "Vigia", "Vigia" }, { "Uso", "Uso simulado" }, { "Bateria", "Bateria" }
        };
        public static readonly Dictionary<string, string> NomesModo = new Dictionary<string, string> {
            { "Rapido", "TESTE RÁPIDO" }, { "Completo", "TESTE COMPLETO" }, { "PlacaVideo", "PLACA DE VÍDEO" }, { "Vigia", "MODO VIGIA" }, { "Uso", "SIMULAR USO" }, { "Diagnostico", "SÓ DIAGNÓSTICO" }, { "Personalizado", "PERSONALIZADO" }
        };

        // limites (°C)
        public const double CpuAtencao = 85, CpuCritico = 95, CpuRepAtencao = 65, CpuRepCritico = 80, GpuAtencao = 83, GpuCritico = 90;
        public const double HotAtencao = 95, HotCritico = 105, DiscoAtencao = 65, DiscoCritico = 75, EmergCpu = 102, EmergGpu = 97;

        // ---- configuração da execução ----
        public string Modo = "Completo", TesteGPU = "Completo";
        public int Minutos = 35, DiasLogs = 30;
        public bool SemCPU, SemRAM, SemDisco, SemGPU, SemVRAM;
        public Dictionary<string, bool> Extras = new Dictionary<string, bool>();
        public volatile bool Pular, Cancelar;
        public bool TemBateria;
        IUi ui;

        // ---- estado ----
        public List<Achado> Achados = new List<Achado>();
        public List<Amostra> Amostras = new List<Amostra>();
        public List<Fase> Fases = new List<Fase>();
        public List<Evento> EventosRel = new List<Evento>();
        public List<string> EventosTipo = new List<string>();
        public List<Disco> Discos = new List<Disco>();
        public List<string> Conclusoes = new List<string>();
        public Dictionary<string, string> Inv = new Dictionary<string, string>();
        public List<string> InvOrdem = new List<string>();
        public Dictionary<string, object> Flags = new Dictionary<string, object>();
        public Dictionary<string, ResultadoPF> PassFail = new Dictionary<string, ResultadoPF>();
        public List<string> PassFailOrdem = new List<string>();
        public Dictionary<string, double> MaxSens = new Dictionary<string, double>();
        public List<Pcie> PcieRepouso = new List<Pcie>(), PcieCarga = new List<Pcie>();
        public List<string[]> Modulos = new List<string[]>();
        public List<string[]> Gpus = new List<string[]>();
        public string PastaRel, ArqHtml, ArqTxt, ArqCsv, Veredito = "", VereditoCls = "ok", FaseAtual = "Início", UltimoStatus = "", GpuCurta = "vídeo";
        public DateTime InicioGeral, InicioTestes = DateTime.MinValue;
        public double TotalPlanejado, LatenciaMax = double.NaN, RamTotalGB;
        public List<string> PlanoEtapas = new List<string>();
        public Dictionary<string, int> Tempos = new Dictionary<string, int>();
        public int TamDiscoMB = 4096;
        public bool Concluido, EhNotebook;
        public ResultadoPF VramResultado;
        double[] resumo4k; double[] resumoBateria;
        int etapaIdx = -1; string etapaAtual; int etapaIniAchados;
        bool csvIniciado;

        public Motor(IUi ui) {
            this.ui = ui;
            foreach (string k in ExtrasChaves) Extras[k] = (k == "AntesDepois");
        }
        public bool Extra(string k) { bool v; return Extras.TryGetValue(k, out v) && v; }
        public void ExtrasPadrao() { foreach (string k in ExtrasChaves) Extras[k] = (k == "AntesDepois"); }
        public void ExtrasTudo() { foreach (string k in ExtrasChaves) Extras[k] = true; }
        public bool Flag(string k) { object v; return Flags.TryGetValue(k, out v) && v is bool && (bool)v; }
        public int FlagInt(string k) { object v; return Flags.TryGetValue(k, out v) && v is int ? (int)v : 0; }

        // ================= saída =================
        public void Log(string t, string cor = "Gray") { ui.Log(t, cor); }
        public void AddAchado(string nivel, string cat, string titulo, string det = "") {
            lock (Achados) Achados.Add(new Achado(nivel, cat, titulo, det));
            ui.Achado(nivel, titulo);
            string rot = nivel == "CRITICO" ? "[CRÍTICO]" : nivel == "ATENCAO" ? "[ATENÇÃO]" : nivel == "INFO" ? "[INFO]" : "[OK]";
            ui.Log(rot + " " + titulo, nivel == "CRITICO" ? "Red" : nivel == "ATENCAO" ? "Yellow" : nivel == "INFO" ? "DarkCyan" : "Green");
        }
        public void AddEvento(Evento e, string tipo) { EventosRel.Add(e); EventosTipo.Add(tipo); }
        public void SetInv(string k, string v) { if (!Inv.ContainsKey(k)) InvOrdem.Add(k); Inv[k] = v; }
        public void SetPassFail(string nome, ResultadoPF r) { if (!PassFail.ContainsKey(nome)) PassFailOrdem.Add(nome); PassFail[nome] = r; }
        public void Etapa(string titulo, string sub = "") {
            ui.Log("", "Gray"); ui.Log("> " + titulo, "Cyan"); if (sub != "") ui.Log("   " + sub, "DarkGray");
            ui.Etapa(titulo, sub);
        }
        void TestarCancelado() { if (Cancelar) throw new CanceladoException(); }
        public void Esperar(int ms) {
            Stopwatch sw = Stopwatch.StartNew();
            while (sw.ElapsedMilliseconds < ms && !Cancelar && !Pular) Thread.Sleep(30);
        }

        // ================= etapas (barra) =================
        void IniciarEtapa(string k) {
            etapaAtual = k; etapaIniAchados = Achados.Count;
            etapaIdx = PlanoEtapas.IndexOf(k);
            if (etapaIdx >= 0) ui.EstadoEtapa(etapaIdx, 4);
        }
        void FecharEtapa() {
            if (etapaAtual == null) return;
            int pior = 1;
            for (int j = etapaIniAchados; j < Achados.Count; j++) {
                if (Achados[j].Nivel == "CRITICO") pior = 3; else if (Achados[j].Nivel == "ATENCAO" && pior < 2) pior = 2;
            }
            int i = PlanoEtapas.IndexOf(etapaAtual);
            if (i >= 0) ui.EstadoEtapa(i, pior);
            etapaAtual = null;
        }
        public string TopoEtapa() {
            string m; NomesModo.TryGetValue(Modo, out m);
            return etapaIdx >= 0 ? string.Format("{0} · ETAPA {1} DE {2}", m, etapaIdx + 1, PlanoEtapas.Count) : m;
        }

        // ================= plano =================
        public List<string> ListaEtapas() {
            List<string> l = new List<string> { "Repouso" };
            if (Extra("Latencia")) l.Add("Latencia");
            l.Add("Coleta");
            if (!SemDisco) l.Add("SSD");
            if (!SemRAM) l.Add("RAM");
            if (!SemCPU) l.Add("CPU");
            if (!SemVRAM) l.Add("VRAM");
            if (!SemGPU) l.Add("GPU");
            if (!SemCPU && !SemGPU) l.Add("Combo");
            if (Modo == "Vigia") l.Add("Vigia");
            if (Modo == "Uso") l.Add("Uso");
            if (Extra("Bateria") && TemBateria) l.Add("Bateria");
            return l;
        }

        public void AjustarModo() {
            switch (Modo) {
                case "Rapido": SemVRAM = true; TamDiscoMB = 1024; break;
                case "Completo": TamDiscoMB = 4096; break;
                case "Diagnostico": SemCPU = SemRAM = SemDisco = SemGPU = SemVRAM = true; break;
                case "Vigia": case "Uso": SemCPU = SemRAM = SemDisco = SemGPU = SemVRAM = true; break;
                case "PlacaVideo": SemCPU = SemRAM = SemDisco = true; SemVRAM = false; SemGPU = TesteGPU != "Completo"; break;
                case "Personalizado": TamDiscoMB = Math.Min(8192, Math.Max(1024, Minutos * 100)); break;
            }
            if (Extra("SSD4K") && SemDisco && (Modo == "Personalizado" || Modo == "Completo" || Modo == "Rapido")) { SemDisco = false; TamDiscoMB = Math.Max(1024, TamDiscoMB); }
        }

        void MontarPlano() {
            AjustarModo();
            int tLat = Extra("Latencia") ? 40 : 0;
            int tBat = (Extra("Bateria") && TemBateria) ? 600 : 0;
            int tDisco = SemDisco ? 0 : TamDiscoMB / 30 + (Extra("SSD4K") ? 20 : 0);
            int fixo = 30 + (Modo == "PlacaVideo" ? 60 : 90) + tDisco + tLat;
            int orc = Math.Max(240, Minutos * 60 - fixo);
            Dictionary<string, double> pesos = new Dictionary<string, double>();
            if (!SemRAM) pesos["RAM"] = 0.25;
            if (!SemCPU) pesos["CPU"] = 0.20;
            if (!SemVRAM) pesos["VRAM"] = 0.22;
            if (!SemGPU) pesos["GPU"] = 0.18;
            if (!SemCPU && !SemGPU) pesos["Combo"] = 0.15;
            double soma = pesos.Values.Sum();
            Tempos.Clear();
            foreach (KeyValuePair<string, double> kv in pesos) Tempos[kv.Key] = (int)(orc * kv.Value / soma);
            if (Tempos.ContainsKey("VRAM") && Tempos["VRAM"] < 330 && TesteGPU != "Gradual") Tempos["VRAM"] = 330;
            if (Modo == "Vigia") Tempos["Vigia"] = Math.Max(300, Minutos * 60 - fixo);
            if (Modo == "Uso") Tempos["Uso"] = Math.Max(600, Minutos * 60 - fixo);
            PlanoEtapas = ListaEtapas();
            TotalPlanejado = fixo + tBat + Tempos.Values.Sum();
            ui.DefinirEtapas(PlanoEtapas.Select(k => NomesEtapa[k]).ToArray());
            List<string> pl = new List<string>();
            if (!SemDisco) pl.Add("SSD/HD (" + TamDiscoMB + " MB)");
            foreach (KeyValuePair<string, int> kv in Tempos) pl.Add(kv.Key + " " + U.Dur(kv.Value));
            List<string> ex = ExtrasChaves.Where(Extra).Select(k => ExtrasInfo[k][0]).ToList();
            Log("Modo: " + Modo + (Modo == "PlacaVideo" ? " (" + TesteGPU + ")" : "") + "  |  Testes: " + (pl.Count > 0 ? string.Join(", ", pl) : "nenhum estresse"), "White");
            Log("Extras: " + (ex.Count > 0 ? string.Join(", ", ex) : "nenhum"), "White");
        }

        void Reiniciar() {
            Achados.Clear(); Amostras.Clear(); Fases.Clear(); EventosRel.Clear(); EventosTipo.Clear(); Discos.Clear(); Conclusoes.Clear();
            Inv.Clear(); InvOrdem.Clear(); Flags.Clear(); PassFail.Clear(); PassFailOrdem.Clear(); MaxSens.Clear(); PcieRepouso.Clear(); PcieCarga.Clear();
            Modulos.Clear(); Gpus.Clear(); lock (UsoOcorrencias) UsoOcorrencias.Clear(); VramResultado = null; resumo4k = null; resumoBateria = null; LatenciaMax = double.NaN;
            Concluido = false; Pular = false; Cancelar = false; csvIniciado = false; etapaIdx = -1; etapaAtual = null; UltimoStatus = "";
            InicioGeral = DateTime.Now; InicioTestes = DateTime.MinValue; FaseAtual = "Início";
            PastaRel = Path.Combine(Caminhos.Relatorios, Environment.MachineName + "_" + DateTime.Now.ToString("yyyy-MM-dd_HH-mm-ss"));
            Directory.CreateDirectory(PastaRel);
            ArqCsv = Path.Combine(PastaRel, "amostras_sensores.csv");
            ArqHtml = Path.Combine(PastaRel, "relatorio.html");
            ArqTxt = Path.Combine(PastaRel, "resumo.txt");
        }

        // ================= estado em disco (desligamento durante o teste) =================
        string ArqEstado { get { return Path.Combine(Caminhos.Relatorios, ".estado.json"); } }
        void SalvarEstado(string status) {
            Amostra u = Amostras.Count > 0 ? Amostras[Amostras.Count - 1] : null;
            Dictionary<string, object> d = new Dictionary<string, object>();
            d["Status"] = status; d["PID"] = Process.GetCurrentProcess().Id;
            d["PIDInicio"] = Process.GetCurrentProcess().StartTime.ToString("yyyy-MM-ddTHH:mm:ss");
            d["UltimaAtualizacao"] = DateTime.Now.ToString("yyyy-MM-ddTHH:mm:ss"); d["Fase"] = FaseAtual; d["Pasta"] = PastaRel;
            d["CpuTemp"] = u != null && U.Ok(u.CpuTemp) ? (object)u.CpuTemp : null; d["GpuTemp"] = u != null && U.Ok(u.GpuTemp) ? (object)u.GpuTemp : null;
            d["CpuLoad"] = u != null && U.Ok(u.CpuLoad) ? (object)u.CpuLoad : null; d["GpuLoad"] = u != null && U.Ok(u.GpuLoad) ? (object)u.GpuLoad : null;
            double mc, mg; d["CpuTempMax"] = MaxSens.TryGetValue("CpuTemp", out mc) ? (object)mc : null; d["GpuTempMax"] = MaxSens.TryGetValue("GpuTemp", out mg) ? (object)mg : null;
            d["Detalhe"] = UltimoStatus;
            try { File.WriteAllText(ArqEstado, U.JsonEscrever(d)); } catch { }
        }

        // ================= amostras =================
        void AddAmostra(Amostra s) {
            lock (Amostras) Amostras.Add(s);
            foreach (string c in new[] { "CpuTemp", "CpuClock", "CpuPower", "Vcore", "V12", "V5", "V33", "FanCpu", "GpuTemp", "GpuHotspot", "GpuFan", "VramUsada", "DiscoTemp", "RamUso" }) {
                double v = s.Get(c); if (U.Ok(v)) { double m; MaxSens[c] = MaxSens.TryGetValue(c, out m) ? Math.Max(m, v) : v; }
            }
            try {
                string[] campos = { "CpuTemp", "CpuLoad", "CpuClock", "CpuPerf", "CpuPower", "GpuTemp", "GpuHotspot", "GpuLoad", "GpuClock", "GpuPower", "GpuFps", "DiscoTemp", "RamUso", "V12", "V5", "V33", "Vcore", "FanCpu", "GpuFan", "VramUsada", "Bateria" };
                if (!csvIniciado) { File.WriteAllText(ArqCsv, "Hora;Etapa;" + string.Join(";", campos) + "\r\n", new UTF8Encoding(true)); csvIniciado = true; }
                File.AppendAllText(ArqCsv, s.Hora.ToString("HH:mm:ss") + ";" + s.Fase + ";" + string.Join(";", campos.Select(c => U.Ok(s.Get(c)) ? s.Get(c).ToString("0.#", U.PT) : "")) + "\r\n", Encoding.UTF8);
            } catch { }
            SalvarEstado("Rodando");
        }

        // ================= motor das fases =================
        public delegate string StatusFn();
        public Fase RodarFase(string nome, int segundos, Action iniciar = null, Action parar = null, StatusFn status = null, Func<bool> terminou = null, int intervalo = 2) {
            FaseAtual = nome; UltimoStatus = "";
            Etapa(nome, "duração prevista: " + U.Dur(segundos));
            ui.Etapa(nome, "");
            Fase f = new Fase { Nome = nome, Inicio = DateTime.Now };
            Fases.Add(f);
            int quentes = 0;
            Pular = false;
            try {
                if (iniciar != null) iniciar();
                DateTime ini = DateTime.Now;
                while (true) {
                    double dec = (DateTime.Now - ini).TotalSeconds;
                    if (dec >= segundos) break;
                    if (terminou != null && terminou()) break;
                    Amostra s = LerSensores();
                    s.Fase = nome;
                    string extra = status != null ? status() : "";
                    UltimoStatus = extra;
                    AddAmostra(s);
                    ui.Leitura(s, extra, segundos - dec, segundos);
                    if ((U.Ok(s.CpuTemp) && s.CpuTemp >= EmergCpu) || (U.Ok(s.GpuTemp) && s.GpuTemp >= EmergGpu)) quentes++; else quentes = 0;
                    if (quentes >= 3) { f.Situacao = "Abortada"; f.Obs = "Temperatura em nível de emergência - etapa interrompida para proteger o hardware"; Flags["Emergencia"] = true; break; }
                    if (Cancelar) { f.Situacao = "Interrompida pelo usuário"; break; }
                    if (Pular) { f.Situacao = "Pulada pelo usuário"; Pular = false; break; }
                    int espera = (int)(intervalo * 1000 - (DateTime.Now - s.Hora).TotalMilliseconds);
                    if (espera > 50) Esperar(espera);
                }
            } finally {
                if (parar != null) try { parar(); } catch { }
                f.Fim = DateTime.Now;
                if (f.Situacao != "Concluída") Log("Etapa: " + f.Situacao + ". " + f.Obs, "Yellow");
            }
            return f;
        }

        public class Stats {
            public int N; public Dictionary<string, double> Max = new Dictionary<string, double>(), Med = new Dictionary<string, double>();
            public double M(string k) { double v; return Max.TryGetValue(k, out v) ? v : double.NaN; }
            public double A(string k) { double v; return Med.TryGetValue(k, out v) ? v : double.NaN; }
        }
        public Stats StatsFase(string nome) {
            List<Amostra> a; lock (Amostras) a = Amostras.Where(x => x.Fase == nome).ToList();
            Stats r = new Stats { N = a.Count };
            foreach (string c in Amostra.Campos) {
                List<double> v = a.Select(x => x.Get(c)).Where(U.Ok).ToList();
                if (v.Count > 0) { r.Max[c] = v.Max(); r.Med[c] = v.Average(); }
            }
            return r;
        }

        // ================= execução completa =================
        public void Executar() {
            Reiniciar();
            int nThreads = Environment.ProcessorCount;
            MontarPlano();
            VramInfo vg = InfoVram();
            GpuCurta = vg != null ? System.Text.RegularExpressions.Regex.Replace(vg.Nome, @"NVIDIA |GeForce |AMD |Radeon\(TM\) |\(R\)|\(TM\)|Graphics", "").Trim() : "vídeo";
            RamTotalGB = Math.Round(U.PD(U.Wmi1("SELECT TotalPhysicalMemory FROM Win32_ComputerSystem"), "TotalPhysicalMemory") / 1073741824.0);
            DiagSys.ManterAcordado(true);
            try {
                ExecucaoAnterior();
                SalvarEstado("Rodando");
                IniciarSensores();
                ResultadoRamBoot();

                IniciarEtapa("Repouso");
                RodarFase("Repouso", Modo == "Diagnostico" ? 15 : 30);
                AvaliarRepouso();
                FecharEtapa();
                if (Extra("PCIe")) PcieRepouso = LerPcie();
                if (Extra("Latencia")) { TestarCancelado(); IniciarEtapa("Latencia"); Seguro("Latência", TesteLatencia); FecharEtapa(); }

                TestarCancelado();
                IniciarEtapa("Coleta");
                Etapa("Coletando informações, logs e SMART");
                Seguro("Informações do computador", Inventario);
                Seguro("Logs do Windows", AnaliseEventos);
                if (Modo != "PlacaVideo") Seguro("Saúde dos discos", SaudeArmazenamento);
                FecharEtapa();
                TestarCancelado();
                InicioTestes = DateTime.Now;

                if (!SemDisco) { IniciarEtapa("SSD"); Seguro("Teste de disco", TesteDisco); FecharEtapa(); }
                TestarCancelado();
                if (!SemRAM) { IniciarEtapa("RAM"); Seguro("Teste de RAM", () => TesteRam(nThreads)); FecharEtapa(); }
                TestarCancelado();
                if (!SemCPU) { IniciarEtapa("CPU"); Seguro("Estresse da CPU", () => TesteCpu(nThreads)); FecharEtapa(); }
                TestarCancelado();
                if (!SemVRAM) { IniciarEtapa("VRAM"); Seguro("Teste de VRAM", () => TesteVram(Tempos.ContainsKey("VRAM") ? Tempos["VRAM"] : 330, Modo == "PlacaVideo" && TesteGPU == "Gradual")); FecharEtapa(); }
                TestarCancelado();
                bool gpuOk = false;
                if (!SemGPU) { IniciarEtapa("GPU"); Seguro("Estresse da GPU", () => { gpuOk = TesteGpu(); }); FecharEtapa(); }
                TestarCancelado();
                if (!SemCPU && !SemGPU && gpuOk) { IniciarEtapa("Combo"); Seguro("Teste combinado", () => TesteCombo(nThreads)); FecharEtapa(); }
                TestarCancelado();
                if (Modo == "Uso") { IniciarEtapa("Uso"); Seguro("Uso simulado", () => SimularUso(Tempos["Uso"])); FecharEtapa(); }
                TestarCancelado();
                if (Modo == "Vigia") { IniciarEtapa("Vigia"); Seguro("Modo vigia", () => Vigia(Tempos["Vigia"])); FecharEtapa(); }
                TestarCancelado();
                if (Extra("Bateria") && TemBateria) { IniciarEtapa("Bateria"); Seguro("Teste de bateria", () => TesteBateria(10)); FecharEtapa(); }

                if (Extra("Tensoes")) { Seguro("Tensões", AvaliarTensoes); Seguro("Ventoinhas", AvaliarVentoinhas); }
                if (Extra("PCIe")) { Seguro("PCIe", AvaliarPcie); Seguro("Overclock", AvaliarOverclock); }
                Seguro("Eventos durante o teste", EventosDuranteTeste);
                Concluido = true;
            } catch (CanceladoException) {
                Log("Teste interrompido pelo usuário", "Yellow");
            } finally {
                try { DiagCpu.Stop(); } catch { }
                try { PararCpuStress(); } catch { }
                try { DiagMem.Free(); } catch { }
                try { DiagDisk.Stop(); } catch { }
                try { DiagLat.Stop(); } catch { }
                try { PararNavegador(); } catch { }
                try { PararMemtest(); } catch { }
                try { DiagSys.ManterAcordado(false); } catch { }
                FecharSensores();
                if (!Concluido) AddAchado("INFO", "Execução", Cancelar ? "Teste interrompido pelo usuário - relatório parcial" : "Teste interrompido antes do fim - relatório parcial");
                try { GerarConclusoes(); GerarRelatorio(); } catch (Exception ex) { Log("Erro ao gerar relatório: " + ex.Message, "Red"); }
                try { SalvarResumo(); } catch { }
                SalvarEstado(Concluido ? "Concluido" : "Interrompido");
                if (Concluido && Extra("RamBoot")) try { PedirRamBoot(); } catch { }
            }
        }

        void Seguro(string nome, Action a) {
            try { a(); }
            catch (CanceladoException) { throw; }
            catch (Exception ex) { AddAchado("INFO", "Execução", "Erro interno na etapa: " + nome + " (as outras etapas continuaram)", ex.Message); }
        }
    }
}
