using System;
using System.Collections.Generic;
using System.IO;

namespace DiagPCApp {

    public class Amostra {
        public DateTime Hora = DateTime.Now;
        public string Fase = "";
        public double CpuTemp = double.NaN, CpuLoad = double.NaN, CpuClock = double.NaN, CpuPerf = double.NaN, CpuPower = double.NaN;
        public double GpuTemp = double.NaN, GpuHotspot = double.NaN, GpuLoad = double.NaN, GpuClock = double.NaN, GpuPower = double.NaN, GpuFps = double.NaN;
        public double DiscoTemp = double.NaN, RamUso = double.NaN;
        public double V12 = double.NaN, V5 = double.NaN, V33 = double.NaN, Vcore = double.NaN, FanCpu = double.NaN, GpuFan = double.NaN, VramUsada = double.NaN, BusClock = double.NaN, Bateria = double.NaN;
        public Dictionary<string, double> Fans;

        public static readonly string[] Campos = { "CpuTemp", "CpuLoad", "CpuClock", "CpuPerf", "CpuPower", "GpuTemp", "GpuHotspot", "GpuLoad", "GpuClock", "GpuPower", "GpuFps", "DiscoTemp", "RamUso", "V12", "V5", "V33", "Vcore", "FanCpu", "GpuFan", "VramUsada", "BusClock", "Bateria" };
        public double Get(string c) {
            switch (c) {
                case "CpuTemp": return CpuTemp; case "CpuLoad": return CpuLoad; case "CpuClock": return CpuClock; case "CpuPerf": return CpuPerf; case "CpuPower": return CpuPower;
                case "GpuTemp": return GpuTemp; case "GpuHotspot": return GpuHotspot; case "GpuLoad": return GpuLoad; case "GpuClock": return GpuClock; case "GpuPower": return GpuPower; case "GpuFps": return GpuFps;
                case "DiscoTemp": return DiscoTemp; case "RamUso": return RamUso; case "V12": return V12; case "V5": return V5; case "V33": return V33; case "Vcore": return Vcore;
                case "FanCpu": return FanCpu; case "GpuFan": return GpuFan; case "VramUsada": return VramUsada; case "BusClock": return BusClock; case "Bateria": return Bateria;
            }
            return double.NaN;
        }
    }

    public class Achado {
        public string Nivel, Categoria, Titulo, Detalhe;
        public Achado(string n, string c, string t, string d) { Nivel = n; Categoria = c; Titulo = t; Detalhe = d ?? ""; }
    }

    public class Fase {
        public string Nome; public DateTime Inicio; public DateTime? Fim; public string Situacao = "Concluída"; public string Obs = "";
    }

    public class Disco {
        public string Nome = "", Rotulo = "", Serial = "", Tipo = "", Barramento = "", Tamanho = "", SaudeWin = "", Status = "";
        public string Temperatura = "--", Horas = "--", Desgaste = "--";
        public double WearWin = double.NaN, ErrosNaoCorrigidos = double.NaN;
        public int SaudePct = -1; public string SaudeRotulo = "--", SaudeMotivo = "";
        public bool Sistema;
    }

    public class ResultadoPF {
        public string Resultado, Metodo, Detalhe;
        public ResultadoPF(string r, string m, string d) { Resultado = r; Metodo = m; Detalhe = d; }
    }

    public class Pcie {
        public string Nome = "", Tipo = ""; public int GenAtual, GenMax, LargAtual, LargMax;
    }

    public class Config {
        public string EmpresaNome = "", EmpresaTelefone = "", EmpresaEndereco = "", Logo = "", Tecnico = "Danilo Américo";
        public bool ManterPawnIO;

        public static string Arquivo { get { return Path.Combine(Caminhos.Base, "config.json"); } }
        public static Config Ler() {
            Config c = new Config();
            try {
                if (File.Exists(Arquivo)) {
                    object o = U.JsonLer(File.ReadAllText(Arquivo));
                    c.EmpresaNome = U.JS(o, "EmpresaNome"); c.EmpresaTelefone = U.JS(o, "EmpresaTelefone"); c.EmpresaEndereco = U.JS(o, "EmpresaEndereco");
                    c.Logo = U.JS(o, "Logo"); string t = U.JS(o, "Tecnico"); if (t != "") c.Tecnico = t;
                    object m = U.J(o, "ManterPawnIO"); c.ManterPawnIO = m is bool && (bool)m;
                }
            } catch { }
            return c;
        }
        public void Salvar() {
            try {
                Dictionary<string, object> d = new Dictionary<string, object>();
                d["EmpresaNome"] = EmpresaNome; d["EmpresaTelefone"] = EmpresaTelefone; d["EmpresaEndereco"] = EmpresaEndereco;
                d["Logo"] = Logo; d["Tecnico"] = Tecnico; d["ManterPawnIO"] = ManterPawnIO;
                File.WriteAllText(Arquivo, U.JsonEscrever(d));
            } catch { }
        }
    }

    public static class Caminhos {
        public static string Base, Relatorios, Ferramentas;
        public static void Iniciar() {
            string exeDir = AppDomain.CurrentDomain.BaseDirectory;
            Base = exeDir;
            try {
                string t = Path.Combine(exeDir, "Relatorios");
                Directory.CreateDirectory(t);
                string f = Path.Combine(t, ".teste"); File.WriteAllText(f, "x"); File.Delete(f);
                Relatorios = t;
            } catch {
                Base = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "DiagPC");
                Relatorios = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Desktop), "DiagPC-Relatorios");
                Directory.CreateDirectory(Base); Directory.CreateDirectory(Relatorios);
            }
            Ferramentas = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "DiagPC", "ferramentas");
            Directory.CreateDirectory(Ferramentas);
        }
    }
}
