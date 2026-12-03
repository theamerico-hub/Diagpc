using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Management;
using System.Reflection;
using System.Text.RegularExpressions;
using Microsoft.Win32;

namespace DiagPCApp {

    // Acesso ao LibreHardwareMonitor por reflexão (a DLL vai embutida no .exe)
    public class Lhm {
        object comp; Type tC;
        PropertyInfo hSensors, hSub, hType, hName, sName, sType, sValue;
        MethodInfo hUpdate;
        public class Sensor { public string Nome, Tipo; public double Valor; }
        public class Hw { public string Tipo, Nome; public List<Sensor> Sensores = new List<Sensor>(); }

        static PropertyInfo Prop(Type t, string n) {
            PropertyInfo p = t.GetProperty(n);
            if (p != null) return p;
            foreach (Type i in t.GetInterfaces()) { p = i.GetProperty(n); if (p != null) return p; }
            return null;
        }
        public void Abrir(string dll) {
            Assembly a = Assembly.LoadFrom(dll);
            tC = a.GetType("LibreHardwareMonitor.Hardware.Computer", true);
            comp = Activator.CreateInstance(tC);
            foreach (string n in new[] { "IsCpuEnabled", "IsGpuEnabled", "IsMemoryEnabled", "IsMotherboardEnabled", "IsStorageEnabled" }) {
                PropertyInfo p = tC.GetProperty(n); if (p != null) p.SetValue(comp, true, null);
            }
            tC.GetMethod("Open", Type.EmptyTypes).Invoke(comp, null);
            Type ih = a.GetType("LibreHardwareMonitor.Hardware.IHardware", true);
            Type isn = a.GetType("LibreHardwareMonitor.Hardware.ISensor", true);
            hSensors = Prop(ih, "Sensors"); hSub = Prop(ih, "SubHardware"); hType = Prop(ih, "HardwareType"); hName = Prop(ih, "Name");
            hUpdate = ih.GetMethod("Update");
            sName = Prop(isn, "Name"); sType = Prop(isn, "SensorType"); sValue = Prop(isn, "Value");
        }
        public List<Hw> Ler() {
            List<Hw> r = new List<Hw>();
            IEnumerable hws = tC.GetProperty("Hardware").GetValue(comp, null) as IEnumerable;
            if (hws == null) return r;
            foreach (object h in hws) {
                try {
                    hUpdate.Invoke(h, null);
                    Hw x = new Hw { Tipo = Convert.ToString(hType.GetValue(h, null)), Nome = Convert.ToString(hName.GetValue(h, null)) };
                    AddSensores(h, x);
                    IEnumerable subs = hSub.GetValue(h, null) as IEnumerable;
                    if (subs != null) foreach (object sh in subs) { try { hUpdate.Invoke(sh, null); AddSensores(sh, x); } catch { } }
                    r.Add(x);
                } catch { }
            }
            return r;
        }
        void AddSensores(object h, Hw x) {
            IEnumerable ss = hSensors.GetValue(h, null) as IEnumerable;
            if (ss == null) return;
            foreach (object s in ss) {
                object v = sValue.GetValue(s, null);
                x.Sensores.Add(new Sensor { Nome = Convert.ToString(sName.GetValue(s, null)), Tipo = Convert.ToString(sType.GetValue(s, null)), Valor = v == null ? double.NaN : Convert.ToDouble(v) });
            }
        }
        public void Fechar() { try { tC.GetMethod("Close").Invoke(comp, null); } catch { } }
    }

    public partial class Motor {
        public const string LhmVersao = "0.9.6";
        const string PawnUrl = "https://github.com/namazso/PawnIO.Setup/releases/download/2.1.0/PawnIO_setup.exe";
        Lhm lhm; string lhmErro = ""; bool pawnInstalado; string nvSmi; bool semAcpi; string fonteTempCpu = "";
        public string GpuTitulo, GpuFalhaMsg; public bool NavAtivo;

        void RemoverWinRing0() {
            foreach (ManagementBaseObject d in U.Wmi("SELECT Name, DisplayName, PathName FROM Win32_SystemDriver")) {
                string n = U.PS(d, "Name"), dn = U.PS(d, "DisplayName"), p = U.PS(d, "PathName");
                bool alvo = n.IndexOf("WinRing0", StringComparison.OrdinalIgnoreCase) >= 0 || p.IndexOf("WinRing0", StringComparison.OrdinalIgnoreCase) >= 0
                    || (n.StartsWith("R0") && dn == n && p.EndsWith(".sys", StringComparison.OrdinalIgnoreCase));
                if (!alvo) continue;
                int c;
                U.Rodar("sc.exe", "stop " + n, 10000, out c);
                U.Rodar("sc.exe", "delete " + n, 10000, out c);
                string arq = Regex.Replace(p, @"^\\\?\?\\", "");
                try { if (File.Exists(arq)) File.Delete(arq); } catch { }
                Log("Driver antigo WinRing0 removido (" + n + ").", "Gray");
            }
        }

        static RegistryKey ChavePawn() {
            foreach (string raiz in new[] { @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall", @"SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall" }) {
                try {
                    using (RegistryKey k = Registry.LocalMachine.OpenSubKey(raiz)) {
                        if (k == null) continue;
                        foreach (string sub in k.GetSubKeyNames()) {
                            RegistryKey s = k.OpenSubKey(sub);
                            if (s != null && Convert.ToString(s.GetValue("DisplayName") ?? "").StartsWith("PawnIO", StringComparison.OrdinalIgnoreCase)) return s;
                            if (s != null) s.Close();
                        }
                    }
                } catch { }
            }
            return null;
        }
        public static bool PawnIOInstalado() {
            using (RegistryKey k = ChavePawn()) if (k != null) return true;
            try { using (RegistryKey s = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Services\PawnIO")) return s != null; } catch { return false; }
        }
        bool InstalarPawnIO() {
            Log("Instalando o driver PawnIO...", "Gray");
            string exe = Path.Combine(Path.GetTempPath(), "PawnIO_setup.exe");
            if (!U.Baixar(PawnUrl, exe)) { lhmErro = "não foi possível baixar o PawnIO"; return false; }
            int c; U.Rodar(exe, "-install -silent", 120000, out c);
            System.Threading.Thread.Sleep(800);
            if (PawnIOInstalado()) { pawnInstalado = true; Log("PawnIO instalado.", "Green"); return true; }
            lhmErro = "instalação do PawnIO falhou (código " + c + ")";
            return false;
        }
        void DesinstalarPawnIO() {
            using (RegistryKey k = ChavePawn()) {
                if (k == null) return;
                string cmd = Convert.ToString(k.GetValue("QuietUninstallString") ?? "");
                if (cmd == "") cmd = Convert.ToString(k.GetValue("UninstallString") ?? "") + " -uninstall -silent";
                int c; U.Rodar("cmd.exe", "/c " + cmd, 60000, out c);
                Log("Driver PawnIO removido.", "Gray");
            }
        }

        void IniciarSensores() {
            Etapa("Inicializando sensores de temperatura");
            RemoverWinRing0();
            string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "DiagPC", "lhm-" + LhmVersao);
            bool ok = true;
            foreach (string r in System.Reflection.Assembly.GetExecutingAssembly().GetManifestResourceNames().Where(n => n.StartsWith("lhm/")))
                ok &= U.ExtrairRecurso(r, Path.Combine(dir, r.Substring(4)));
            string dll = Path.Combine(dir, "LibreHardwareMonitorLib.dll");
            if (ok && File.Exists(dll)) {
                if (!PawnIOInstalado()) InstalarPawnIO();
                try {
                    DiagSys.ResolverDe(dir);
                    lhm = new Lhm(); lhm.Abrir(dll);
                    Log("LibreHardwareMonitor " + LhmVersao + " carregado" + (PawnIOInstalado() ? " (driver PawnIO)." : " (sem PawnIO: CPU e placa-mãe sem sensores)."), "Green");
                } catch (Exception ex) { lhm = null; lhmErro = "falha ao carregar: " + (ex.InnerException != null ? ex.InnerException.Message : ex.Message); }
            } else lhmErro = "biblioteca de sensores não encontrada";
            if (lhm == null) Log("Sensores avançados indisponíveis (" + lhmErro + "). Usando sensores básicos do Windows.", "Yellow");
            foreach (string c in new[] { Path.Combine(Environment.SystemDirectory, "nvidia-smi.exe"), Path.Combine(Environment.GetEnvironmentVariable("ProgramFiles") ?? "", @"NVIDIA Corporation\NVSMI\nvidia-smi.exe") })
                if (File.Exists(c)) { nvSmi = c; break; }
        }

        void FecharSensores() {
            if (lhm != null) { lhm.Fechar(); lhm = null; }
            if (pawnInstalado && !Config.Ler().ManterPawnIO) { try { DesinstalarPawnIO(); } catch { } pawnInstalado = false; }
        }

        // NVMe: o LibreHardwareMonitor também publica os LIMITES do SSD (ex.: "Warning Temperature" 84 °C) como sensores de
        // temperatura. Usa a temperatura principal (Composite), igual ao HD Sentinel/CrystalDiskInfo, e ignora limites.
        public static Lhm.Sensor TempDisco(IEnumerable<Lhm.Sensor> temps) {
            List<Lhm.Sensor> v = temps.Where(x => x.Tipo == "Temperature" && U.Ok(x.Valor) && x.Valor > 0 && x.Valor < 125 && !Tem(x.Nome, "Warning|Critical|Threshold|Limit|Max|Min|Alarm|Trip")).ToList();
            return v.FirstOrDefault(x => Tem(x.Nome, "Composite")) ?? v.FirstOrDefault(x => x.Nome == "Temperature") ?? v.FirstOrDefault();
        }
        static bool Tem(string s, string padrao) { return Regex.IsMatch(s ?? "", padrao, RegexOptions.IgnoreCase); }

        public Amostra LerSensores() {
            Amostra s = new Amostra { Fase = FaseAtual };
            if (lhm != null) {
                try {
                    double melhorGpuLoad = -1;
                    foreach (Lhm.Hw hw in lhm.Ler()) {
                        List<Lhm.Sensor> sens = hw.Sensores;
                        List<Lhm.Sensor> temps = sens.Where(x => x.Tipo == "Temperature" && U.Ok(x.Valor) && x.Valor > 0 && x.Valor < 150).ToList();
                        if (hw.Tipo == "Cpu") {
                            List<Lhm.Sensor> t = temps.Where(x => !Tem(x.Nome, "Distance|TjMax|Average")).ToList();
                            if (t.Count > 0) { s.CpuTemp = U.Max(s.CpuTemp, t.Max(x => x.Valor)); fonteTempCpu = "LibreHardwareMonitor"; }
                            Lhm.Sensor l = sens.FirstOrDefault(x => x.Tipo == "Load" && x.Nome == "CPU Total" && U.Ok(x.Valor)); if (l != null) s.CpuLoad = l.Valor;
                            List<Lhm.Sensor> ck = sens.Where(x => x.Tipo == "Clock" && x.Nome.StartsWith("Core #") && x.Valor > 0).ToList(); if (ck.Count > 0) s.CpuClock = ck.Average(x => x.Valor);
                            Lhm.Sensor pw = sens.FirstOrDefault(x => x.Tipo == "Power" && Tem(x.Nome, "Package") && U.Ok(x.Valor)); if (pw != null) s.CpuPower = pw.Valor;
                            Lhm.Sensor vc = sens.FirstOrDefault(x => x.Tipo == "Voltage" && Tem(x.Nome, "Core|VID") && x.Valor > 0.3); if (vc != null && !U.Ok(s.Vcore)) s.Vcore = vc.Valor;
                            Lhm.Sensor bc = sens.FirstOrDefault(x => x.Tipo == "Clock" && x.Nome == "Bus Speed" && x.Valor > 0); if (bc != null) s.BusClock = bc.Valor;
                        } else if (hw.Tipo == "Motherboard") {
                            foreach (Lhm.Sensor x in sens) {
                                if (!U.Ok(x.Valor)) continue;
                                if (x.Tipo == "Voltage") {
                                    if (Tem(x.Nome, @"^\+?12 ?V") && x.Valor > 6) s.V12 = x.Valor;
                                    else if (Tem(x.Nome, @"^\+?5 ?V") && !Tem(x.Nome, "SB|Standby|Dual") && x.Valor > 2.5) s.V5 = x.Valor;
                                    else if (Tem(x.Nome, @"^\+?3\.3 ?V|^3VCC") && x.Valor > 1.5) s.V33 = x.Valor;
                                    else if (Tem(x.Nome, "Vcore|CPU Core") && x.Valor > 0.3) s.Vcore = x.Valor;
                                } else if (x.Tipo == "Fan") {
                                    if (s.Fans == null) s.Fans = new Dictionary<string, double>();
                                    s.Fans[x.Nome] = x.Valor;
                                    if (Tem(x.Nome, "CPU") || !U.Ok(s.FanCpu)) s.FanCpu = x.Valor;
                                }
                            }
                        } else if (hw.Tipo.StartsWith("Gpu")) {
                            Lhm.Sensor core = temps.FirstOrDefault(x => x.Nome == "GPU Core") ?? temps.FirstOrDefault(x => !Tem(x.Nome, "Hot ?Spot|Memory|Junction"));
                            Lhm.Sensor hot = temps.FirstOrDefault(x => Tem(x.Nome, "Hot ?Spot|Junction"));
                            if (core != null) s.GpuTemp = U.Max(s.GpuTemp, core.Valor);
                            if (hot != null) s.GpuHotspot = U.Max(s.GpuHotspot, hot.Valor);
                            Lhm.Sensor gf = sens.FirstOrDefault(x => x.Tipo == "Fan" && U.Ok(x.Valor)); if (gf != null) s.GpuFan = U.Max(s.GpuFan, gf.Valor);
                            Lhm.Sensor vu = sens.FirstOrDefault(x => x.Nome == "GPU Memory Used" && U.Ok(x.Valor)); if (vu != null) s.VramUsada = U.Max(s.VramUsada, vu.Valor);
                            List<Lhm.Sensor> ld = sens.Where(x => x.Tipo == "Load" && Tem(x.Nome, "^GPU Core$|^D3D 3D$") && U.Ok(x.Valor)).ToList();
                            if (ld.Count > 0) {
                                double v = ld.Max(x => x.Valor);
                                if (v > melhorGpuLoad) {
                                    melhorGpuLoad = v; s.GpuLoad = v;
                                    Lhm.Sensor gc = sens.FirstOrDefault(x => x.Tipo == "Clock" && x.Nome == "GPU Core"); if (gc != null) s.GpuClock = gc.Valor;
                                    Lhm.Sensor gp = sens.FirstOrDefault(x => x.Tipo == "Power" && Tem(x.Nome, "Package|Board|Total|GPU Power|GPU Core") && U.Ok(x.Valor)); if (gp != null) s.GpuPower = gp.Valor;
                                }
                            }
                        } else if (hw.Tipo == "Storage") {
                            Lhm.Sensor dt = TempDisco(temps); if (dt != null) s.DiscoTemp = U.Max(s.DiscoTemp, dt.Valor);
                        }
                    }
                } catch { }
            }
            ManagementBaseObject pi = U.Wmi1("SELECT PercentProcessorTime, PercentProcessorPerformance, ProcessorFrequency FROM Win32_PerfFormattedData_Counters_ProcessorInformation WHERE Name='_Total'");
            if (pi != null) {
                if (!U.Ok(s.CpuLoad)) s.CpuLoad = U.PD(pi, "PercentProcessorTime");
                s.CpuPerf = U.PD(pi, "PercentProcessorPerformance");
                double fq = U.PD(pi, "ProcessorFrequency");
                if (!U.Ok(s.CpuClock) && U.Ok(fq) && U.Ok(s.CpuPerf)) s.CpuClock = fq * s.CpuPerf / 100;
            }
            ManagementBaseObject os = U.Wmi1("SELECT FreePhysicalMemory, TotalVisibleMemorySize FROM Win32_OperatingSystem");
            if (os != null) { double fr = U.PD(os, "FreePhysicalMemory"), tot = U.PD(os, "TotalVisibleMemorySize"); if (tot > 0) s.RamUso = 100 - fr / tot * 100; }
            if (TemBateria) { ManagementBaseObject b = U.Wmi1("SELECT EstimatedChargeRemaining FROM Win32_Battery"); if (b != null) s.Bateria = U.PD(b, "EstimatedChargeRemaining"); }
            if (!U.Ok(s.GpuTemp) && nvSmi != null) {
                int c; string o = U.Rodar(nvSmi, "--query-gpu=temperature.gpu,utilization.gpu,clocks.sm,power.draw --format=csv,noheader,nounits", 5000, out c);
                string[] p = (o ?? "").Split('\n')[0].Split(',');
                Func<int, double> num = i => { double v; return i < p.Length && double.TryParse(p[i].Trim(), System.Globalization.NumberStyles.Float, U.INV, out v) ? v : double.NaN; };
                s.GpuTemp = num(0); s.GpuLoad = num(1); s.GpuClock = num(2); s.GpuPower = num(3);
            }
            if (!U.Ok(s.CpuTemp) && !semAcpi) {
                List<ManagementBaseObject> tz = U.Wmi("SELECT CurrentTemperature FROM MSAcpi_ThermalZoneTemperature", @"root\wmi");
                List<double> v = tz.Select(z => U.PD(z, "CurrentTemperature") / 10 - 273.15).Where(t => t > 5 && t < 130).ToList();
                if (v.Count > 0) { s.CpuTemp = v.Max(); fonteTempCpu = "zona térmica ACPI (aproximado)"; } else semAcpi = true;
            }
            if (NavAtivo) {
                foreach (string pn in new[] { "msedge", "chrome" }) {
                    foreach (Process p in Process.GetProcessesByName(pn)) {
                        try {
                            string t = p.MainWindowTitle ?? "";
                            if (!t.StartsWith("DiagPC")) continue;
                            GpuTitulo = t;
                            Match m = Regex.Match(t, @"fps=(\d+)"); if (m.Success) s.GpuFps = double.Parse(m.Groups[1].Value, U.INV);
                            if (t.Contains("FALHA")) GpuFalhaMsg = t;
                        } catch { }
                    }
                }
                if (!U.Ok(s.GpuLoad)) {
                    List<ManagementBaseObject> ge = U.Wmi("SELECT Name, UtilizationPercentage FROM Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine");
                    double sum = ge.Where(g => U.PS(g, "Name").EndsWith("engtype_3D")).Sum(g => { double v = U.PD(g, "UtilizationPercentage"); return U.Ok(v) ? v : 0; });
                    if (ge.Count > 0) s.GpuLoad = Math.Min(100, sum);
                }
            }
            return s;
        }
    }
}
