using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Management;
using System.Text.RegularExpressions;
using System.Xml;
using Microsoft.Win32;

namespace DiagPCApp {

    public class VramInfo { public string Nome; public long MB; public bool Dedicada; }

    public partial class Motor {

        // ================= execução anterior =================
        void ExecucaoAnterior() {
            if (!File.Exists(ArqEstado)) return;
            object e = U.JsonLer(File.ReadAllText(ArqEstado));
            if (e == null || U.JS(e, "Status") != "Rodando") return;
            try {
                Process p = Process.GetProcessById((int)U.JD(e, "PID"));
                if (p.Id != Process.GetCurrentProcess().Id && p.StartTime.ToString("yyyy-MM-ddTHH:mm:ss") == U.JS(e, "PIDInicio")) {
                    ui.Avisar("Já existe outro DiagPC rodando neste computador. Feche-o antes.", "DiagPC");
                    throw new CanceladoException();
                }
            } catch (CanceladoException) { throw; } catch { }
            Etapa("Execução anterior não terminou");
            DateTime ultima = DateTime.ParseExact(U.JS(e, "UltimaAtualizacao"), "yyyy-MM-ddTHH:mm:ss", U.INV);
            DateTime boot = U.WmiData(U.P(U.Wmi1("SELECT LastBootUpTime FROM Win32_OperatingSystem"), "LastBootUpTime")) ?? DateTime.Now;
            string det = U.JS(e, "Detalhe");
            string leit = U.Fmt("Últimas leituras antes de parar: CPU {0} ({1}), GPU {2} ({3}). Máximas da sessão: CPU {4}, GPU {5}.{6} Dados da sessão: {7}",
                U.F(U.JD(e, "CpuTemp"), "°C"), U.F(U.JD(e, "CpuLoad"), "% carga"), U.F(U.JD(e, "GpuTemp"), "°C"), U.F(U.JD(e, "GpuLoad"), "% carga"),
                U.F(U.JD(e, "CpuTempMax"), "°C"), U.F(U.JD(e, "GpuTempMax"), "°C"), det != "" ? " Último status do teste: " + det + "." : "", U.JS(e, "Pasta"));
            string fase = U.JS(e, "Fase");
            if (boot > ultima) {
                List<Evento> kp = Eventos.Ler("System", "Microsoft-Windows-Kernel-Power", new[] { 41 }, ultima.AddMinutes(-2));
                Flags["DesligouNoTeste"] = true;
                double ct = U.JD(e, "CpuTemp"), gt = U.JD(e, "GpuTemp");
                Flags["TempAoDesligar"] = U.Max(ct, gt);
                Flags["QuenteAoDesligar"] = (U.Ok(ct) && ct >= CpuAtencao) || (U.Ok(gt) && gt >= GpuAtencao);
                if (kp.Count > 0) AddAchado("CRITICO", "Desligamento durante o teste", U.Fmt("O computador DESLIGOU/REINICIOU SOZINHO durante o teste anterior (etapa: {0}, às {1:dd/MM HH:mm:ss})", fase, ultima), leit);
                else AddAchado("ATENCAO", "Desligamento durante o teste", U.Fmt("O computador reiniciou durante o teste anterior (etapa: {0}, às {1:dd/MM HH:mm:ss}) - pode ter sido manual", fase, ultima), leit);
                if (Tem(fase, "memória de vídeo")) {
                    bool quente = U.Ok(gt) && gt >= GpuAtencao;
                    SetVram(new ResultadoPF("FAIL", "travamento do PC durante o teste de VRAM", U.Fmt("O PC travou/reiniciou durante o teste de memória de vídeo ({0:dd/MM HH:mm}). {1}GPU a {2} no momento.{3}", ultima,
                        det != "" ? "Último status: " + det + ". " : "", U.F(gt, " °C"), quente ? " Temperatura alta: pode ser superaquecimento das memórias/placa." : " Sem temperatura alta: aponta para defeito na VRAM (chip, solda) ou na alimentação das memórias.")));
                } else if (Tem(fase, "placa de vídeo|combinado")) Flags["GpuFalhou"] = true;
                else if (Tem(fase, "bateria")) AddAchado("CRITICO", "Bateria", "O notebook desligou NA BATERIA durante o teste de bateria", "Último status: " + det + ". Bateria com célula fraca ou descalibrada: desliga antes de chegar a 0%.");
            } else AddAchado("INFO", "Execução anterior", "O teste anterior foi interrompido (janela fechada) na etapa: " + fase, leit);
            try { File.Copy(ArqEstado, Path.Combine(Caminhos.Relatorios, ".estado-anterior.json"), true); File.Delete(ArqEstado); } catch { }
        }

        // ================= repouso =================
        void AvaliarRepouso() {
            Stats st = StatsFase("Repouso");
            double ct = st.A("CpuTemp");
            if (U.Ok(ct)) {
                if (ct >= CpuRepCritico) { Flags["CpuQuente"] = true; AddAchado("CRITICO", "Temperatura", U.Fmt("Processador muito quente EM REPOUSO: {0:N0} °C", ct), "Cooler parado/solto, pasta térmica seca ou poeira acumulada."); }
                else if (ct >= CpuRepAtencao) { Flags["CpuMorno"] = true; AddAchado("ATENCAO", "Temperatura", U.Fmt("Processador quente em repouso: {0:N0} °C", ct), "O normal em repouso é 30-55 °C (notebooks até ~60 °C)."); }
                else AddAchado("OK", "Temperatura", U.Fmt("Processador em repouso: {0:N0} °C", ct), fonteTempCpu.Contains("ACPI") ? "Leitura pela zona térmica ACPI (aproximada)." : "");
            } else {
                AddAchado("INFO", "Temperatura", "Não foi possível ler a temperatura do processador",
                    lhm != null && !PawnIOInstalado() ? "O driver PawnIO não foi instalado, então o processador não pôde ser lido." : lhm != null ? "Este processador não informou temperatura (modelo não suportado pela versão atual)." : "Sensor indisponível (" + lhmErro + ").");
            }
            if (U.Ok(st.A("GpuTemp")) && st.A("GpuTemp") >= 70) AddAchado("ATENCAO", "Temperatura", U.Fmt("Placa de vídeo quente em repouso: {0:N0} °C", st.A("GpuTemp")), "Ventoinhas da placa podem estar paradas/sujas.");
            if (U.Ok(st.A("CpuLoad")) && st.A("CpuLoad") >= 30) {
                string top = string.Join(", ", Process.GetProcesses().OrderByDescending(p => { try { return p.TotalProcessorTime.TotalSeconds; } catch { return 0; } }).Take(5).Select(p => p.ProcessName));
                AddAchado("ATENCAO", "Desempenho", U.Fmt("Processador {0:N0}% ocupado em repouso", st.A("CpuLoad")), "Algo está consumindo CPU em segundo plano (mais CPU acumulada: " + top + "). Pode ser atualização do Windows, antivírus ou malware.");
            }
        }

        // ================= inventário =================
        void Inventario() {
            ManagementBaseObject cs = U.Wmi1("SELECT Manufacturer, Model, TotalPhysicalMemory FROM Win32_ComputerSystem");
            ManagementBaseObject os = U.Wmi1("SELECT Caption, BuildNumber, LastBootUpTime, FreePhysicalMemory, TotalVisibleMemorySize FROM Win32_OperatingSystem");
            ManagementBaseObject cpu = U.Wmi1("SELECT Name, NumberOfCores, NumberOfLogicalProcessors FROM Win32_Processor");
            ManagementBaseObject bb = U.Wmi1("SELECT Manufacturer, Product FROM Win32_BaseBoard");
            ManagementBaseObject bios = U.Wmi1("SELECT SMBIOSBIOSVersion, ReleaseDate FROM Win32_BIOS");
            List<ManagementBaseObject> gpus = U.Wmi("SELECT Name, DriverVersion, DriverDate, CurrentHorizontalResolution, CurrentVerticalResolution FROM Win32_VideoController");
            List<ManagementBaseObject> mods = U.Wmi("SELECT DeviceLocator, Capacity, Speed, ConfiguredClockSpeed, Manufacturer, PartNumber FROM Win32_PhysicalMemory");
            ManagementBaseObject enc = U.Wmi1("SELECT ChassisTypes FROM Win32_SystemEnclosure");
            int[] nb = { 8, 9, 10, 11, 12, 14, 18, 21, 30, 31, 32 };
            ushort[] ch = U.P(enc, "ChassisTypes") as ushort[];
            EhNotebook = TemBateria || (ch != null && ch.Any(c => nb.Contains(c)));

            SetInv("Computador", Environment.MachineName + " - " + U.PS(cs, "Manufacturer") + " " + U.PS(cs, "Model"));
            SetInv("Tipo", EhNotebook ? "Notebook" : "Desktop");
            SetInv("Windows", U.PS(os, "Caption") + " (build " + U.PS(os, "BuildNumber") + ")");
            DateTime? lb = U.WmiData(U.P(os, "LastBootUpTime"));
            if (lb.HasValue) SetInv("Ligado desde", U.Fmt("{0:dd/MM/yyyy HH:mm} ({1})", lb.Value, U.Dur((DateTime.Now - lb.Value).TotalSeconds)));
            SetInv("Processador", U.PS(cpu, "Name") + " - " + U.PS(cpu, "NumberOfCores") + " núcleos / " + U.PS(cpu, "NumberOfLogicalProcessors") + " threads");
            SetInv("Placa-mãe", U.PS(bb, "Manufacturer") + " " + U.PS(bb, "Product"));
            DateTime? bd = U.WmiData(U.P(bios, "ReleaseDate"));
            SetInv("BIOS", U.PS(bios, "SMBIOSBIOSVersion") + (bd.HasValue ? " (" + bd.Value.ToString("dd/MM/yyyy") + ")" : ""));
            double totalGB = U.PD(cs, "TotalPhysicalMemory") / 1073741824.0;
            SetInv("Memória RAM", U.Fmt("{0:N1} GB ({1} pente(s))", totalGB, mods.Count));
            foreach (ManagementBaseObject m in mods)
                Modulos.Add(new[] { U.PS(m, "DeviceLocator"), U.Fmt("{0:N0} GB", U.PD(m, "Capacity") / 1073741824.0), U.PS(m, "Speed") + " MHz (configurada " + U.PS(m, "ConfiguredClockSpeed") + ")", U.PS(m, "Manufacturer"), U.PS(m, "PartNumber") });
            foreach (ManagementBaseObject g in gpus) {
                DateTime? dd = U.WmiData(U.P(g, "DriverDate"));
                Gpus.Add(new[] { U.PS(g, "Name"), U.PS(g, "DriverVersion"), dd.HasValue ? dd.Value.ToString("dd/MM/yyyy") : "", U.PS(g, "CurrentHorizontalResolution") + "x" + U.PS(g, "CurrentVerticalResolution") });
                string n = U.PS(g, "Name");
                if (Tem(n, "Basic Display|Básico|Basico|Microsoft Basic")) AddAchado("ATENCAO", "Placa de vídeo", "Driver de vídeo não instalado (" + n + ")", "Instale o driver do fabricante (NVIDIA, AMD ou Intel).");
                else if (dd.HasValue && dd.Value < DateTime.Now.AddYears(-2)) AddAchado("INFO", "Placa de vídeo", U.Fmt("Driver de vídeo antigo: {0} ({1:dd/MM/yyyy})", n, dd.Value), "Atualizar o driver pode resolver travamentos e telas pretas.");
            }
            SetInv("Placa(s) de vídeo", string.Join(" + ", Gpus.Select(g => g[0])));

            if (totalGB < 7.5) { Flags["PoucaRam"] = true; AddAchado("ATENCAO", "Memória RAM", U.Fmt("Pouca memória RAM: {0:N1} GB", totalGB), "Windows 10/11 com menos de 8 GB fica lento e \"travando\" com navegador e programas abertos. Recomendado 8-16 GB."); }
            if (mods.Count == 1 && !EhNotebook) AddAchado("INFO", "Memória RAM", "Apenas 1 pente de memória (single channel)", "Com 2 pentes iguais (dual channel) o desempenho melhora, principalmente em vídeo integrado.");
            if (mods.Count > 1 && (mods.Select(m => U.PS(m, "Capacity")).Distinct().Count() > 1 || mods.Select(m => U.PS(m, "Speed")).Distinct().Count() > 1))
                AddAchado("INFO", "Memória RAM", "Pentes de memória diferentes entre si", "Pentes de tamanhos/velocidades diferentes podem causar instabilidade em algumas placas. Se houver tela azul, teste um pente de cada vez.");
            double uso = 100 - U.PD(os, "FreePhysicalMemory") / U.PD(os, "TotalVisibleMemorySize") * 100;
            if (uso >= 85) AddAchado("ATENCAO", "Memória RAM", U.Fmt("Uso de RAM muito alto em repouso: {0:N0}%", uso), "Muitos programas abertos ou em segundo plano. Causa lentidão e travamentos.");
            if (bd.HasValue && bd.Value < DateTime.Now.AddYears(-5)) AddAchado("INFO", "Placa-mãe", "BIOS de " + bd.Value.Year, "BIOS muito antiga. Se houver instabilidade, verifique atualização no site do fabricante.");

            string sd = Environment.GetEnvironmentVariable("SystemDrive") ?? "C:";
            ManagementBaseObject vol = U.Wmi1("SELECT FreeSpace, Size FROM Win32_LogicalDisk WHERE DeviceID='" + sd + "'");
            if (vol != null) {
                double livre = U.PD(vol, "FreeSpace"), tam = U.PD(vol, "Size"), pct = livre / tam * 100;
                SetInv("Disco do sistema", U.Fmt("{0} {1:N0} GB livres de {2:N0} GB ({3:N0}%)", sd, livre / 1073741824, tam / 1073741824, pct));
                if (pct < 5 || livre < 5.0 * 1073741824) { Flags["DiscoCheio"] = true; AddAchado("CRITICO", "Armazenamento", U.Fmt("Disco {0} quase cheio: {1:N1} GB livres ({2:N0}%)", sd, livre / 1073741824, pct), "Disco cheio causa travamentos, falhas de atualização e lentidão extrema."); }
                else if (pct < 15) { Flags["DiscoCheio"] = true; AddAchado("ATENCAO", "Armazenamento", U.Fmt("Pouco espaço livre em {0}: {1:N0}%", sd, pct), "Mantenha pelo menos 15-20% livre."); }
            }
            List<ManagementBaseObject> err = U.Wmi("SELECT Name, DeviceID, ConfigManagerErrorCode FROM Win32_PnPEntity WHERE ConfigManagerErrorCode <> 0").Where(x => { double c = U.PD(x, "ConfigManagerErrorCode"); return c != 22 && c != 45; }).ToList();
            if (err.Count > 0) AddAchado("ATENCAO", "Drivers", err.Count + " dispositivo(s) com erro no Gerenciador de Dispositivos",
                string.Join("; ", err.Take(10).Select(x => (U.PS(x, "Name") != "" ? U.PS(x, "Name") : U.PS(x, "DeviceID")) + " (código " + U.PS(x, "ConfigManagerErrorCode") + ")")) + ". Código 28 = sem driver; 10/43 = falha ao iniciar/dispositivo com problema.");
            else AddAchado("OK", "Drivers", "Nenhum dispositivo com erro no Gerenciador de Dispositivos");
            int c0; string pl = U.Rodar("powercfg.exe", "/getactivescheme", 10000, out c0);
            Match mp = Regex.Match(pl ?? "", @"\((.+)\)");
            if (mp.Success) SetInv("Plano de energia", mp.Groups[1].Value);
            if (Tem(pl, "Economi|Power saver")) AddAchado("INFO", "Energia", "Plano de energia em \"Economia de energia\"", "Limita o desempenho do processador. Use \"Equilibrado\" ou \"Alto desempenho\".");

            ManagementBaseObject bat = U.Wmi1("SELECT BatteryStatus FROM Win32_Battery");
            if (bat != null) {
                if (U.PD(bat, "BatteryStatus") == 1) { Flags["NaBateria"] = true; AddAchado("ATENCAO", "Energia", "O notebook está rodando NA BATERIA", "Ligue o carregador: na bateria o processador é limitado e o resultado do teste de estresse fica distorcido."); }
                try {
                    string xml = Path.Combine(Path.GetTempPath(), "diagpc_bateria.xml");
                    U.Rodar("powercfg.exe", "/batteryreport /xml /output \"" + xml + "\"", 30000, out c0);
                    XmlDocument x = new XmlDocument(); x.Load(xml);
                    foreach (XmlElement b in x.GetElementsByTagName("Battery")) {
                        double design = Num(b, "DesignCapacity"), full = Num(b, "FullChargeCapacity");
                        if (design > 0 && U.Ok(full)) {
                            double saude = full / design * 100;
                            string cic = b.GetElementsByTagName("CycleCount").Count > 0 ? b.GetElementsByTagName("CycleCount")[0].InnerText : "?";
                            string txt = U.Fmt("Capacidade original {0:N0} mWh, atual {1:N0} mWh, ciclos: {2}", design, full, cic);
                            SetInv("Bateria", U.Fmt("{0:N0}% de saúde ({1})", saude, txt));
                            BatSaude = U.Fmt("{0:N0}%", saude);
                            if (saude < 50) AddAchado("CRITICO", "Bateria", U.Fmt("Bateria muito desgastada: {0:N0}% da capacidade original", saude), txt + ". Pode desligar sozinho fora da tomada. Troca recomendada.");
                            else if (saude < 75) AddAchado("ATENCAO", "Bateria", U.Fmt("Bateria desgastada: {0:N0}% da capacidade original", saude), txt);
                            else AddAchado("OK", "Bateria", U.Fmt("Bateria com {0:N0}% da capacidade original", saude), txt);
                        }
                    }
                } catch { }
            }
        }
        public string BatSaude;
        static double Num(XmlElement e, string tag) {
            XmlNodeList l = e.GetElementsByTagName(tag);
            double v; return l.Count > 0 && double.TryParse(l[0].InnerText, System.Globalization.NumberStyles.Float, U.INV, out v) ? v : double.NaN;
        }

        // ================= logs do Windows =================
        static readonly Dictionary<int, string> BugChecks = new Dictionary<int, string> {
            { 0x0A, "IRQL_NOT_LESS_OR_EQUAL|driver ou RAM" }, { 0x19, "BAD_POOL_HEADER|driver ou RAM" }, { 0x1A, "MEMORY_MANAGEMENT|RAM" }, { 0x1E, "KMODE_EXCEPTION_NOT_HANDLED|driver" },
            { 0x24, "NTFS_FILE_SYSTEM|disco" }, { 0x3B, "SYSTEM_SERVICE_EXCEPTION|driver" }, { 0x4E, "PFN_LIST_CORRUPT|RAM" }, { 0x50, "PAGE_FAULT_IN_NONPAGED_AREA|RAM ou driver" },
            { 0x77, "KERNEL_STACK_INPAGE_ERROR|disco" }, { 0x7A, "KERNEL_DATA_INPAGE_ERROR|disco" }, { 0x7E, "SYSTEM_THREAD_EXCEPTION_NOT_HANDLED|driver" }, { 0x9F, "DRIVER_POWER_STATE_FAILURE|driver/energia" },
            { 0xC2, "BAD_POOL_CALLER|driver" }, { 0xD1, "DRIVER_IRQL_NOT_LESS_OR_EQUAL|driver" }, { 0xEF, "CRITICAL_PROCESS_DIED|disco ou sistema" }, { 0xF4, "CRITICAL_OBJECT_TERMINATION|disco" },
            { 0x101, "CLOCK_WATCHDOG_TIMEOUT|processador/overclock" }, { 0x116, "VIDEO_TDR_FAILURE|placa de vídeo" }, { 0x117, "VIDEO_TDR_TIMEOUT_DETECTED|placa de vídeo" }, { 0x119, "VIDEO_SCHEDULER_INTERNAL_ERROR|placa de vídeo" },
            { 0x124, "WHEA_UNCORRECTABLE_ERROR|hardware (CPU, RAM, tensão, overclock)" }, { 0x133, "DPC_WATCHDOG_VIOLATION|driver ou firmware do SSD" }, { 0x139, "KERNEL_SECURITY_CHECK_FAILURE|driver ou RAM" },
            { 0x13A, "KERNEL_MODE_HEAP_CORRUPTION|driver" }, { 0x1E0, "VIDEO_TDR|placa de vídeo" }, { 0xA0, "INTERNAL_POWER_ERROR|energia" }
        };

        void AnaliseEventos() {
            Etapa("Analisando logs do Windows (últimos " + DiasLogs + " dias)");
            DateTime desde = DateTime.Now.AddDays(-DiasLogs);
            List<Evento> kp = Eventos.Ler("System", "Microsoft-Windows-Kernel-Power", new[] { 41 }, desde);
            if (kp.Count > 0) {
                int semTela = kp.Count(e => { long v; return !long.TryParse(e.Prop(0), out v) || v == 0; });
                AddAchado(kp.Count >= 3 ? "CRITICO" : "ATENCAO", "Desligamentos", U.Fmt("{0} desligamento(s)/reinício(s) inesperado(s) nos últimos {1} dias", kp.Count, DiasLogs),
                    U.Fmt("{0} sem tela azul (queda de energia, fonte, superaquecimento, ou alguém segurou o botão de ligar porque travou). Mais recentes: {1}", semTela, string.Join(", ", kp.Take(8).Select(e => e.Hora.ToString("dd/MM HH:mm")))));
                Flags["Desligamentos"] = kp.Count; Flags["DesligSemTela"] = semTela;
                foreach (Evento e in kp.Take(20)) AddEvento(e, "Desligamento inesperado");
            } else AddAchado("OK", "Desligamentos", "Nenhum desligamento inesperado registrado nos últimos " + DiasLogs + " dias");

            List<Evento> bsod = new List<Evento>();
            bsod.AddRange(Eventos.Ler("System", "Microsoft-Windows-WER-SystemErrorReporting", new[] { 1001 }, desde));
            bsod.AddRange(Eventos.Ler("System", "BugCheck", new[] { 1001 }, desde));
            Dictionary<long, int> cods = new Dictionary<long, int>();
            foreach (Evento e in bsod) {
                Match m = Regex.Match(e.Mensagem + " " + string.Join(" ", e.Props), "0x[0-9a-fA-F]{8}");
                if (m.Success) { long c = Convert.ToInt64(m.Value, 16); cods[c] = cods.ContainsKey(c) ? cods[c] + 1 : 1; }
                AddEvento(e, "Tela azul (BSOD)");
            }
            string[] dumps = new string[0];
            try { dumps = Directory.GetFiles(Path.Combine(Environment.GetEnvironmentVariable("WINDIR"), "Minidump"), "*.dmp"); } catch { }
            if (bsod.Count > 0 || dumps.Length > 0) {
                List<string> partes = new List<string>();
                foreach (KeyValuePair<long, int> kv in cods) {
                    string nm, cat = "";
                    if (BugChecks.TryGetValue((int)kv.Key, out nm)) { string[] pp = nm.Split('|'); nm = pp[0]; cat = pp[1]; } else nm = "código não catalogado";
                    if (Tem(cat, "RAM")) Flags["BsodRam"] = true;
                    if (Tem(cat, "disco")) Flags["BsodDisco"] = true;
                    if (Tem(cat, "vídeo")) Flags["BsodGpu"] = true;
                    if (Tem(cat, "hardware|processador")) Flags["BsodHw"] = true;
                    partes.Add(string.Format("0x{0:X} {1} ({2}x){3}", kv.Key, nm, kv.Value, cat != "" ? " -> suspeita: " + cat : ""));
                }
                string det = string.Join("; ", partes);
                if (dumps.Length > 0) det += (det != "" ? ". " : "") + U.Fmt("{0} arquivo(s) de minidump em C:\\Windows\\Minidump (mais recente {1:dd/MM/yyyy HH:mm}) - analise com WinDbg ou BlueScreenView.", dumps.Length, dumps.Select(File.GetLastWriteTime).Max());
                int n = Math.Max(bsod.Count, dumps.Length);
                AddAchado(n >= 2 ? "CRITICO" : "ATENCAO", "Tela azul", n + " tela(s) azul(is) registrada(s)", det);
                Flags["Bsod"] = n;
            } else AddAchado("OK", "Tela azul", "Nenhuma tela azul registrada nos últimos " + DiasLogs + " dias");

            List<Evento> whea = Eventos.Ler("System", "Microsoft-Windows-WHEA-Logger", null, desde);
            if (whea.Count > 0) {
                int fatais = whea.Count(e => e.Nivel <= 2), corr = whea.Count - fatais;
                string ex = string.Join(" / ", (whea[0].Mensagem ?? "").Split('\n').Where(l => Tem(l, "Component|Componente|Error Source|Origem|Tipo")).Take(3).Select(l => l.Trim()));
                Flags["Whea"] = whea.Count;
                if (fatais > 0) { Flags["WheaFatal"] = true; AddAchado("CRITICO", "Erro de hardware (WHEA)", U.Fmt("{0} erro(s) FATAL(is) de hardware e {1} corrigido(s)", fatais, corr), "O próprio processador/placa reportou erro de hardware. " + ex + " Causas comuns: overclock/XMP, tensão instável, CPU, RAM, placa-mãe ou fonte."); }
                else if (corr >= 5) AddAchado("ATENCAO", "Erro de hardware (WHEA)", corr + " erro(s) de hardware corrigido(s)", "O hardware corrigiu sozinho, mas não deveria acontecer com frequência. " + ex + " Geralmente PCIe (placa de vídeo/SSD NVMe mal encaixado, slot, energia) ou memória.");
                else AddAchado("INFO", "Erro de hardware (WHEA)", corr + " erro(s) de hardware corrigido(s)", ex);
                foreach (Evento e in whea.Take(15)) AddEvento(e, "Erro de hardware WHEA");
            } else AddAchado("OK", "Erro de hardware (WHEA)", "Nenhum erro de hardware WHEA registrado");

            List<Evento> graves = new List<Evento>(), leves = new List<Evento>();
            graves.AddRange(Eventos.Ler("System", "disk", new[] { 7, 51 }, desde));
            graves.AddRange(Eventos.Ler("System", "Ntfs", new[] { 55 }, desde));
            leves.AddRange(Eventos.Ler("System", "disk", new[] { 11, 153 }, desde));
            foreach (string pv in new[] { "storahci", "stornvme", "iaStorA", "iaStorAC", "iaStorAVC", "storport" }) leves.AddRange(Eventos.Ler("System", pv, new[] { 11, 129 }, desde));
            if (graves.Count > 0) {
                Flags["DiscoErros"] = true;
                string dev = string.Join(", ", graves.Select(e => Regex.Match(e.Mensagem, @"Harddisk\d+").Value).Where(x => x != "").Distinct());
                AddAchado("CRITICO", "Erros de disco", graves.Count + " erro(s) grave(s) de disco (blocos defeituosos / erro de paginação / sistema de arquivos corrompido)", "Dispositivo(s): " + dev + " (Harddisk0 normalmente é o disco do Windows; pendrives/HDs externos também aparecem aqui). Faça backup.");
                foreach (Evento e in graves.Take(15)) AddEvento(e, "Erro de disco");
            }
            if (leves.Count > 0) {
                Flags["DiscoAvisos"] = leves.Count;
                AddAchado(leves.Count >= 10 ? "CRITICO" : "ATENCAO", "Erros de disco", leves.Count + " aviso(s) de disco (tentativas de leitura repetidas / reset do controlador)", "Típico de travamentos de alguns segundos. Verifique cabo SATA, porta, firmware do SSD e saúde do disco.");
                foreach (Evento e in leves.Take(15)) AddEvento(e, "Aviso de disco");
            }
            if (graves.Count == 0 && leves.Count == 0) AddAchado("OK", "Erros de disco", "Nenhum erro de disco nos logs");

            List<Evento> tdr = Eventos.Ler("System", "Display", new[] { 4101 }, desde);
            foreach (string pv in new[] { "nvlddmkm", "amdkmdag", "amdkmdap", "igfx", "igfxn" }) tdr.AddRange(Eventos.Ler("System", pv, null, desde).Where(e => e.Nivel <= 2));
            if (tdr.Count > 0) {
                Flags["Tdr"] = tdr.Count;
                AddAchado(tdr.Count >= 5 ? "CRITICO" : "ATENCAO", "Placa de vídeo", "Driver de vídeo parou de responder/reiniciou " + tdr.Count + " vez(es)", "Tela preta/piscando ou travamento em jogos. Causas: driver, superaquecimento da GPU, GPU com defeito, overclock ou fonte fraca.");
                foreach (Evento e in tdr.Take(15)) AddEvento(e, "Driver de vídeo");
            } else AddAchado("OK", "Placa de vídeo", "Nenhum travamento do driver de vídeo registrado");

            List<Evento> thr = Eventos.Ler("System", "Microsoft-Windows-Kernel-Processor-Power", new[] { 37 }, desde);
            if (thr.Count >= 10) { Flags["ThrottleLog"] = true; AddAchado("ATENCAO", "Temperatura", "Firmware limitou a velocidade do processador " + thr.Count + " vezes", "Geralmente por temperatura alta (poeira, pasta térmica, cooler) ou limite de energia."); }
            else if (thr.Count > 0) AddAchado("INFO", "Temperatura", "Firmware limitou a velocidade do processador " + thr.Count + " vez(es)");

            List<Evento> hang = Eventos.Ler("Application", "Application Hang", new[] { 1002 }, desde);
            List<Evento> crash = Eventos.Ler("Application", "Application Error", new[] { 1000 }, desde);
            Func<List<Evento>, string> resumo = l => string.Join(", ", l.GroupBy(e => e.Prop(0)).OrderByDescending(g => g.Count()).Take(6).Select(g => g.Key + " (" + g.Count() + "x)"));
            if (hang.Count > 0) { Flags["AppHangs"] = hang.Count; AddAchado(hang.Count >= 15 ? "ATENCAO" : "INFO", "Travamentos", hang.Count + " programa(s) \"não respondendo\" registrados", "Mais frequentes: " + resumo(hang)); }
            if (crash.Count > 0) AddAchado(crash.Count >= 30 ? "ATENCAO" : "INFO", "Travamentos", crash.Count + " programa(s) fecharam com erro", "Mais frequentes: " + resumo(crash));

            List<Evento> md = Eventos.Ler("System", "Microsoft-Windows-MemoryDiagnostics-Results", null, DateTime.Now.AddDays(-365));
            if (md.Count > 0) {
                Evento ult = md.OrderByDescending(e => e.Hora).First();
                if (ult.Id == 1202) { Flags["RamErros"] = true; AddAchado("CRITICO", "Memória RAM", U.Fmt("Diagnóstico de Memória do Windows encontrou ERROS ({0:dd/MM/yyyy})", ult.Hora), "Teste cada pente separadamente para achar o defeituoso."); }
                else if (ult.Id == 1201) AddAchado("INFO", "Memória RAM", U.Fmt("Diagnóstico de Memória do Windows sem erros ({0:dd/MM/yyyy})", ult.Hora));
            }
        }

        void EventosDuranteTeste() {
            if (InicioTestes == DateTime.MinValue) return;
            DateTime d = InicioTestes;
            List<Evento> whea = Eventos.Ler("System", "Microsoft-Windows-WHEA-Logger", null, d);
            if (whea.Count > 0) { Flags["WheaFatal"] = true; AddAchado("CRITICO", "Erro de hardware (WHEA)", whea.Count + " erro(s) de hardware aconteceram DURANTE o teste", "Hardware instável sob carga."); }
            List<Evento> tdr = Eventos.Ler("System", "Display", new[] { 4101 }, d);
            if (tdr.Count > 0) { Flags["Tdr"] = FlagInt("Tdr") + 1; AddAchado("CRITICO", "Placa de vídeo", "O driver de vídeo travou/reiniciou " + tdr.Count + " vez(es) DURANTE o teste", "Placa de vídeo instável sob carga (temperatura, defeito, driver ou fonte)."); }
            List<Evento> dk = Eventos.Ler("System", "disk", new[] { 7, 51, 153 }, d);
            foreach (string pv in new[] { "storahci", "stornvme" }) dk.AddRange(Eventos.Ler("System", pv, new[] { 129 }, d));
            if (dk.Count > 0) { Flags["DiscoErros"] = true; AddAchado("CRITICO", "Erros de disco", dk.Count + " erro(s) de disco DURANTE o teste"); }
            foreach (Evento e in whea.Concat(tdr).Concat(dk)) AddEvento(e, "Durante o teste");
        }

        // ================= saúde dos discos (SMART) =================
        const string NsStorage = @"root\Microsoft\Windows\Storage";
        void SaudeArmazenamento() {
            Etapa("Verificando saúde dos discos (SMART)");
            string sd = (Environment.GetEnvironmentVariable("SystemDrive") ?? "C:").TrimEnd(':');
            string discoSis = U.PS(U.Wmi1("SELECT DiskNumber FROM MSFT_Partition WHERE DriveLetter='" + sd + "'", NsStorage), "DiskNumber");
            string[] midia = { "Unspecified", "", "", "HDD", "SSD", "SCM" };
            Dictionary<int, string> barr = new Dictionary<int, string> { { 1, "SCSI" }, { 3, "ATA" }, { 6, "Fibre" }, { 7, "USB" }, { 8, "RAID" }, { 10, "SAS" }, { 11, "SATA" }, { 12, "SD" }, { 13, "MMC" }, { 17, "NVMe" } };
            foreach (ManagementBaseObject d in U.Wmi("SELECT * FROM MSFT_PhysicalDisk", NsStorage)) {
                Disco x = new Disco();
                x.Nome = U.PS(d, "FriendlyName"); x.Serial = U.SoAlfaNum(U.PS(d, "SerialNumber"));
                int mt = (int)(U.Ok(U.PD(d, "MediaType")) ? U.PD(d, "MediaType") : 0); x.Tipo = mt >= 0 && mt < midia.Length ? midia[mt] : "";
                int bt = (int)(U.Ok(U.PD(d, "BusType")) ? U.PD(d, "BusType") : 0); string bs; x.Barramento = barr.TryGetValue(bt, out bs) ? bs : bt.ToString();
                x.Tamanho = U.Fmt("{0:N0} GB", U.PD(d, "Size") / 1073741824);
                int hs = (int)(U.Ok(U.PD(d, "HealthStatus")) ? U.PD(d, "HealthStatus") : 5); x.SaudeWin = hs == 0 ? "Healthy" : hs == 1 ? "Warning" : hs == 2 ? "Unhealthy" : "Unknown";
                x.Sistema = U.PS(d, "DeviceId") == discoSis;
                x.Rotulo = x.Nome + (x.Sistema ? " (Windows)" : "");
                try {
                    foreach (ManagementObject rc in ((ManagementObject)d).GetRelated("MSFT_StorageReliabilityCounter")) {
                        double t = U.PD(rc, "Temperature"); if (U.Ok(t) && t > 0) x.Temperatura = U.N(t) + " °C";
                        x.WearWin = U.PD(rc, "Wear"); if (U.Ok(x.WearWin)) x.Desgaste = U.N(x.WearWin) + "%";
                        double re = U.PD(rc, "ReadErrorsUncorrected"), we = U.PD(rc, "WriteErrorsUncorrected");
                        x.ErrosNaoCorrigidos = (U.Ok(re) ? re : 0) + (U.Ok(we) ? we : 0);
                        double h = U.PD(rc, "PowerOnHours"); if (U.Ok(h) && h > 0) x.Horas = U.N(h);
                        if (U.Ok(t) && t >= DiscoCritico) AddAchado("CRITICO", "Temperatura", "Disco " + x.Nome + " muito quente em repouso: " + U.N(t) + " °C", "SSD NVMe sem dissipador/ventilação ou HD com problema.");
                        else if (U.Ok(t) && t >= DiscoAtencao) AddAchado("ATENCAO", "Temperatura", "Disco " + x.Nome + " quente: " + U.N(t) + " °C");
                    }
                } catch { }
                Discos.Add(x);
                if (hs == 2) { Flags["SmartRuim"] = true; AddAchado("CRITICO", "Saúde do disco", "Disco " + x.Nome + " com status do Windows RUIM (Unhealthy)", "O disco está falhando. Faça backup imediatamente e substitua."); }
                else if (hs == 1) { Flags["SmartRuim"] = true; AddAchado("CRITICO", "Saúde do disco", "Disco " + x.Nome + " com ALERTA do Windows (Warning)", "Faça backup e planeje a troca."); }
                if (x.Sistema && x.Tipo == "HDD") { Flags["HddSistema"] = true; AddAchado("ATENCAO", "Desempenho", "Windows instalado em HD mecânico (" + x.Nome + ")", "Causa número 1 de lentidão e \"travadinhas\" no Windows 10/11. Troca por SSD resolve."); }
            }
            foreach (ManagementBaseObject f in U.Wmi("SELECT InstanceName, PredictFailure FROM MSStorageDriver_FailurePredictStatus", @"root\wmi"))
                if (U.P(f, "PredictFailure") is bool && (bool)U.P(f, "PredictFailure")) { Flags["SmartRuim"] = true; AddAchado("CRITICO", "Saúde do disco", "SMART prevê FALHA iminente de um disco", U.PS(f, "InstanceName") + ". Faça backup imediatamente."); }

            int lidos = 0;
            string sc = Path.Combine(Caminhos.Ferramentas, "smartctl.exe");
            if (U.ExtrairRecurso("ferramentas/smartctl.exe", sc)) {
                int c; string scan = U.Rodar(sc, "--scan-open -j", 60000, out c);
                foreach (object dev in U.JA(U.JsonLer(scan), "devices")) {
                    string nome = U.JS(dev, "name"), tipo = U.JS(dev, "type");
                    string args = tipo.Contains("nvme") ? "-a -j -d " + tipo + " " + nome : "-a -l devstat -j -d " + tipo + " " + nome;
                    object j = U.JsonLer(U.Rodar(sc, args, 60000, out c));
                    if (j == null || (U.J(j, "ata_smart_attributes") == null && U.J(j, "nvme_smart_health_information_log") == null)) continue;
                    string nm = U.JS(j, "model_name").Trim(); if (nm == "") nm = nome;
                    string ser = U.SoAlfaNum(U.JS(j, "serial_number"));
                    Disco x = Discos.FirstOrDefault(dd => ser != "" && dd.Serial != "" && (dd.Serial == ser || dd.Serial.Contains(ser) || ser.Contains(dd.Serial)))
                        ?? Discos.FirstOrDefault(dd => dd.SaudePct < 0 && (dd.Nome.Contains(nm) || nm.Contains(dd.Nome)));
                    if (x == null) { x = new Disco { Nome = nm, Rotulo = nm, Serial = ser, Barramento = tipo, Tamanho = U.Fmt("{0:N0} GB", U.JD(j, "user_capacity", "bytes") / 1073741824) }; Discos.Add(x); }
                    bool ssd; string mot;
                    x.SaudePct = SaudePct(j, out mot, out ssd); x.SaudeRotulo = RotuloSaude(x.SaudePct); x.SaudeMotivo = mot; lidos++;
                    if (x.Tipo == "" || x.Tipo == "Unspecified") x.Tipo = ssd ? "SSD" : "HDD";
                    if (x.Temperatura == "--" && U.Ok(U.JD(j, "temperature", "current"))) x.Temperatura = U.N(U.JD(j, "temperature", "current")) + " °C";
                    if (x.Horas == "--" && U.Ok(U.JD(j, "power_on_time", "hours"))) x.Horas = U.N(U.JD(j, "power_on_time", "hours"));
                    foreach (object a in U.JA(j, "ata_smart_attributes", "table")) {
                        double rv = U.JD(a, "raw", "value"); int id = (int)U.JD(a, "id");
                        if (!U.Ok(rv) || rv <= 0) continue;
                        if (id == 5) { Flags["SmartRuim"] = true; AddAchado(rv > 50 ? "CRITICO" : "ATENCAO", "Saúde do disco", nm + " - " + rv + " setor(es) realocado(s)", "Setores defeituosos já substituídos. Se aumentar, o disco está morrendo."); }
                        if (id == 197) { Flags["SmartRuim"] = true; AddAchado("CRITICO", "Saúde do disco", nm + " - " + rv + " setor(es) pendente(s)", "Setores instáveis/ilegíveis: causa travamentos longos."); }
                        if (id == 198) { Flags["SmartRuim"] = true; AddAchado("CRITICO", "Saúde do disco", nm + " - " + rv + " setor(es) incorrigível(is)"); }
                        if (id == 199) AddAchado("ATENCAO", "Saúde do disco", nm + " - " + rv + " erro(s) de comunicação (CRC)", "Troque o cabo SATA ou a porta. Não reduz a saúde do disco.");
                    }
                }
            }
            if (lhm != null) {
                foreach (Lhm.Hw hw in lhm.Ler().Where(h => h.Tipo == "Storage")) {
                    Disco x = Discos.FirstOrDefault(dd => dd.Nome.Contains(hw.Nome) || hw.Nome.Contains(dd.Nome));
                    if (x == null) continue;
                    Lhm.Sensor tp = hw.Sensores.FirstOrDefault(s => s.Tipo == "Temperature" && s.Valor > 0);
                    if (x.Temperatura == "--" && tp != null) x.Temperatura = U.N(tp.Valor) + " °C";
                    if (x.SaudePct >= 0) continue;
                    Lhm.Sensor usado = hw.Sensores.FirstOrDefault(s => s.Nome == "Percentage Used" && U.Ok(s.Valor));
                    Lhm.Sensor resta = hw.Sensores.FirstOrDefault(s => s.Nome == "Remaining Life" && U.Ok(s.Valor));
                    Lhm.Sensor spare = hw.Sensores.FirstOrDefault(s => s.Nome == "Available Spare" && U.Ok(s.Valor));
                    double p = double.NaN; List<string> mot = new List<string>();
                    if (usado != null) { p = 100 - Math.Min(100, usado.Valor); if (usado.Valor > 0) mot.Add("desgaste " + U.N(usado.Valor) + "%"); }
                    else if (resta != null) { p = Math.Min(100, resta.Valor); if (p < 100) mot.Add("vida útil restante " + U.N(resta.Valor) + "%"); }
                    if (U.Ok(p) && spare != null && spare.Valor < 100) { p = Math.Min(p, spare.Valor); mot.Add("área reserva " + U.N(spare.Valor) + "%"); }
                    if (U.Ok(p)) { mot.Add("fonte: LibreHardwareMonitor"); x.SaudePct = (int)Math.Round(Math.Max(0, p)); x.SaudeRotulo = RotuloSaude(x.SaudePct); x.SaudeMotivo = string.Join(", ", mot); lidos++; }
                }
            }
            foreach (Disco x in Discos.Where(dd => dd.SaudePct < 0 && U.Ok(dd.WearWin))) {
                double p = 100 - Math.Min(100, x.WearWin);
                if (U.Ok(x.ErrosNaoCorrigidos) && x.ErrosNaoCorrigidos > 0) p = Math.Max(0, p - 5 - Math.Min(45, x.ErrosNaoCorrigidos));
                x.SaudePct = (int)p; x.SaudeRotulo = RotuloSaude(x.SaudePct); x.SaudeMotivo = x.WearWin > 0 ? "desgaste " + U.N(x.WearWin) + "% (Windows)" : "";
            }
            List<Disco> sem = Discos.Where(dd => dd.SaudePct < 0).ToList();
            if (sem.Count > 0) {
                string det = sem.Any(dd => dd.Barramento == "RAID") ? "O disco está atrás de uma controladora Intel RST/VMD (modo RAID), que bloqueia a leitura do SMART. Programas como CrystalDiskInfo também costumam não ler nesse caso." : "";
                AddAchado("INFO", "Saúde do disco", "Saúde em % indisponível para: " + string.Join(", ", sem.Select(dd => dd.Nome)), det);
            }
            foreach (Disco x in Discos.Where(dd => dd.SaudePct >= 0)) {
                string tit = U.Fmt("Disco {0}: saúde {1}% ({2})", x.Nome, x.SaudePct, x.SaudeRotulo);
                string det = x.SaudeMotivo != "" ? "Motivo: " + x.SaudeMotivo + "." : "Nenhum desgaste ou defeito registrado.";
                if (x.SaudePct < 50) { Flags["SmartRuim"] = true; AddAchado("CRITICO", "Saúde do disco", tit, det + " Faça backup imediatamente e substitua o disco."); }
                else if (x.SaudePct < 80) AddAchado("ATENCAO", "Saúde do disco", tit, det + " Acompanhe e planeje a troca.");
                else AddAchado("OK", "Saúde do disco", tit, det);
            }
        }

        public static string RotuloSaude(int p) { return p >= 90 ? "Excelente" : p >= 80 ? "Boa" : p >= 50 ? "Atenção" : "Ruim"; }

        static object Attr(object j, int id) { return U.JA(j, "ata_smart_attributes", "table").FirstOrDefault(a => (int)U.JD(a, "id") == id); }
        public static int SaudePct(object j, out string motivo, out bool ssd) {
            List<string> mot = new List<string>();
            double saude = 100;
            bool nvme = U.JS(j, "device", "protocol") == "NVMe" || U.J(j, "nvme_smart_health_information_log") != null;
            ssd = nvme || U.JD(j, "rotation_rate") == 0;
            if (nvme) {
                object n = U.J(j, "nvme_smart_health_information_log");
                double pu = U.JD(n, "percentage_used"), sp = U.JD(n, "available_spare"), me = U.JD(n, "media_errors"), cw = U.JD(n, "critical_warning");
                if (U.Ok(pu)) { saude = 100 - Math.Min(100, pu); if (pu > 0) mot.Add("desgaste " + pu + "%"); }
                if (U.Ok(sp) && sp < 100) { saude = Math.Min(saude, sp); mot.Add("área reserva " + sp + "%"); }
                if (U.Ok(me) && me > 0) { saude -= 5 + Math.Min(45, me); mot.Add(me + " erro(s) de mídia"); }
                int c = U.Ok(cw) ? (int)cw : 0;
                if ((c & 1) != 0) { saude = Math.Min(saude, 10); mot.Add("reserva abaixo do limite"); }
                if ((c & 4) != 0) { saude = Math.Min(saude, 20); mot.Add("confiabilidade degradada"); }
                if ((c & 8) != 0) { saude = Math.Min(saude, 1); mot.Add("SSD em modo somente leitura"); }
            } else {
                if (ssd) {
                    double usado = double.NaN;
                    foreach (object pg in U.JA(j, "ata_device_statistics", "pages")) foreach (object e in U.JA(pg, "table")) if (Tem(U.JS(e, "name"), "Percentage Used Endurance")) usado = U.JD(e, "value");
                    if (U.Ok(usado)) { saude = 100 - Math.Min(100, usado); if (usado > 0) mot.Add("desgaste " + usado + "%"); }
                    else foreach (int id in new[] { 231, 202, 169, 233, 177, 248, 173 }) {
                            object a = Attr(j, id); double v = U.JD(a, "value");
                            if (a != null && Tem(U.JS(a, "name"), "Life|Wear|Endurance|Remain") && v >= 0 && v <= 100) { saude = v; if (v < 100) mot.Add("vida útil restante " + v + "% (atributo " + id + ")"); break; }
                        }
                }
                Func<int, double> raw = id => { double v = U.JD(Attr(j, id), "raw", "value"); return U.Ok(v) ? v : 0; };
                double r5 = raw(5), r197 = raw(197), r198 = raw(198), r187 = raw(187), r10 = raw(10);
                double pen = Math.Min(200, r5) * 0.5 + Math.Min(100, r197) * 2 + Math.Min(100, r198) * 2 + Math.Min(100, r187);
                if (r10 > 0 && !ssd) { pen += 10; mot.Add(r10 + " falha(s) de rotação do motor"); }
                if (r5 > 0) mot.Add(r5 + " setor(es) realocado(s)");
                if (r197 > 0) mot.Add(r197 + " setor(es) pendente(s)");
                if (r198 > 0) mot.Add(r198 + " setor(es) incorrigível(is)");
                if (r187 > 0) mot.Add(r187 + " erro(s) não corrigido(s) reportado(s)");
                if (pen > 0 && pen < 3) pen = 3;
                saude -= pen;
                foreach (object a in U.JA(j, "ata_smart_attributes", "table"))
                    if (U.JS(a, "when_failed") == "now") { saude = Math.Min(saude, 5); mot.Add("atributo " + U.JS(a, "id") + " " + U.JS(a, "name") + " abaixo do limite do fabricante"); }
            }
            object pass = U.J(j, "smart_status", "passed");
            if (pass is bool && !(bool)pass) { saude = Math.Min(saude, 1); mot.Add("SMART reprovado"); }
            motivo = string.Join(", ", mot);
            return (int)Math.Round(Math.Max(0, Math.Min(100, saude)));
        }

        // ================= VRAM =================
        public static VramInfo InfoVram() {
            List<VramInfo> l = new List<VramInfo>();
            try {
                using (RegistryKey k = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}")) {
                    if (k != null) foreach (string sub in k.GetSubKeyNames().Where(n => Regex.IsMatch(n, @"^\d{4}$"))) {
                            try {
                                using (RegistryKey s = k.OpenSubKey(sub)) {
                                    string nome = Convert.ToString(s.GetValue("DriverDesc") ?? "");
                                    if (nome == "") continue;
                                    object m = s.GetValue("HardwareInformation.qwMemorySize");
                                    long mem = 0;
                                    if (m is long) mem = (long)m;
                                    else {
                                        object m2 = s.GetValue("HardwareInformation.MemorySize");
                                        if (m2 is byte[] && ((byte[])m2).Length >= 4) mem = BitConverter.ToUInt32((byte[])m2, 0);
                                        else if (m2 is int) mem = (uint)(int)m2;
                                    }
                                    if (mem > 0) l.Add(new VramInfo { Nome = nome, MB = mem / 1048576 });
                                }
                            } catch { }
                        }
                }
            } catch { }
            if (l.Count == 0) foreach (ManagementBaseObject g in U.Wmi("SELECT Name, AdapterRAM FROM Win32_VideoController")) l.Add(new VramInfo { Nome = U.PS(g, "Name"), MB = (long)(U.PD(g, "AdapterRAM") / 1048576) });
            VramInfo v = l.Where(x => !Tem(x.Nome, "Microsoft|Remote|Virtual|Basic|Parsec|Citrix")).OrderByDescending(x => x.MB).FirstOrDefault();
            if (v != null) v.Dedicada = Tem(v.Nome, "NVIDIA|GeForce|Quadro|RTX|GTX|Radeon|AMD|FirePro|Arc") && !Tem(v.Nome, @"Radeon\(TM\) Graphics$|Vega \d+ Graphics") && v.MB >= 900;
            return v;
        }
    }
}
