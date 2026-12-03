using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Management;
using System.Text.RegularExpressions;

namespace DiagPCApp {

    public partial class Motor {

        // ================= avaliação de temperatura =================
        void TempCpu(double max, string ctx) {
            if (!U.Ok(max)) return;
            string nb = EhNotebook ? " Em notebooks é comum chegar perto disso, mas indica refrigeração no limite." : "";
            if (max >= CpuCritico) { Flags["CpuQuente"] = true; AddAchado("CRITICO", "Temperatura", U.Fmt("Processador SUPERAQUECENDO: {0:N0} °C {1}", max, ctx), "Limite típico 95-105 °C: o processador reduz a velocidade e pode desligar o PC. Limpeza, troca de pasta térmica e verificação do cooler." + nb); }
            else if (max >= CpuAtencao) { Flags["CpuMorno"] = true; AddAchado("ATENCAO", "Temperatura", U.Fmt("Processador quente: {0:N0} °C {1}", max, ctx), "Recomenda-se limpeza e troca da pasta térmica." + nb); }
            else AddAchado("OK", "Temperatura", U.Fmt("Processador: máximo de {0:N0} °C {1}", max, ctx));
        }
        void TempGpu(Stats st, string ctx) {
            double g = st.M("GpuTemp"), h = st.M("GpuHotspot");
            if (U.Ok(g)) {
                if (g >= GpuCritico) { Flags["GpuQuente"] = true; AddAchado("CRITICO", "Temperatura", U.Fmt("Placa de vídeo SUPERAQUECENDO: {0:N0} °C {1}", g, ctx), "Limpeza, verificação das ventoinhas da placa e troca de pasta/thermal pads."); }
                else if (g >= GpuAtencao) { Flags["GpuMorno"] = true; AddAchado("ATENCAO", "Temperatura", U.Fmt("Placa de vídeo quente: {0:N0} °C {1}", g, ctx), "Verifique poeira e ventoinhas."); }
                else AddAchado("OK", "Temperatura", U.Fmt("Placa de vídeo: máximo de {0:N0} °C {1}", g, ctx));
            }
            if (U.Ok(h)) {
                if (h >= HotCritico) { Flags["GpuQuente"] = true; AddAchado("CRITICO", "Temperatura", U.Fmt("Hot spot da GPU em {0:N0} °C {1}", h, ctx), "Pasta térmica da GPU ressecada ou mal aplicada."); }
                else if (h >= HotAtencao) AddAchado("ATENCAO", "Temperatura", U.Fmt("Hot spot da GPU em {0:N0} °C {1}", h, ctx));
                else if (U.Ok(g) && h - g >= 25) AddAchado("ATENCAO", "Temperatura", U.Fmt("Diferença grande entre núcleo e hot spot da GPU: {0:N0} °C", h - g), "Sinal clássico de pasta térmica ruim na placa de vídeo.");
            }
        }
        void Throttling(string fase) {
            List<Amostra> a; lock (Amostras) a = Amostras.Where(x => x.Fase == fase && x.CpuLoad >= 85 && U.Ok(x.CpuPerf)).ToList();
            if (a.Count < 12) return;
            double ini = a.Take(5).Average(x => x.CpuPerf), fim = a.Skip(a.Count / 2).Average(x => x.CpuPerf);
            if (ini > 0 && (ini - fim) / ini >= 0.20) { Flags["Throttle"] = true; AddAchado("ATENCAO", "Desempenho", U.Fmt("Processador perdeu {0:N0}% da velocidade durante a carga ({1:N0}% -> {2:N0}% da nominal)", (ini - fim) / ini * 100, ini, fim), "Thermal throttling (aquecimento) ou limite de energia (fonte/carregador/VRM)."); }
            if (fim < 50 && !Flag("NaBateria")) { Flags["Throttle"] = true; AddAchado("ATENCAO", "Desempenho", U.Fmt("Processador rodando a {0:N0}% da velocidade nominal sob carga máxima", fim), "Muito abaixo do normal: superaquecimento, plano de energia, carregador de notebook errado/fraco ou BIOS limitando."); }
        }

        // ================= disco =================
        void TesteDisco() {
            string sd = Environment.GetEnvironmentVariable("SystemDrive") ?? "C:";
            bool ehSsd = false;
            foreach (Disco d in Discos) if (d.Sistema) ehSsd = d.Tipo == "SSD" || d.Barramento == "NVMe";
            if (Discos.Count == 0) {
                string dn = U.PS(U.Wmi1("SELECT DiskNumber FROM MSFT_Partition WHERE DriveLetter='" + sd.TrimEnd(':') + "'", NsStorage), "DiskNumber");
                ManagementBaseObject pd = U.Wmi1("SELECT MediaType, BusType FROM MSFT_PhysicalDisk WHERE DeviceId='" + dn + "'", NsStorage);
                ehSsd = U.PD(pd, "MediaType") == 4 || U.PD(pd, "BusType") == 17;
            }
            double livreMB = U.PD(U.Wmi1("SELECT FreeSpace FROM Win32_LogicalDisk WHERE DeviceID='" + sd + "'"), "FreeSpace") / 1048576;
            long tam = (long)Math.Floor(Math.Min(TamDiscoMB, (livreMB - 3072) * 0.5) / 4) * 4;
            if (tam < 256) { AddAchado("INFO", "Teste de disco", "Teste de disco pulado: pouco espaço livre"); return; }
            string arq = Path.Combine(sd + "\\", "diagpc_teste_disco.tmp");
            bool k4 = Extra("SSD4K");
            RodarFase("Teste de SSD/HD", 1800, () => DiagDisk.Start(arq, tam, k4), () => { if (!DiagDisk.Done) DiagDisk.Stop(); },
                () => DiagDisk.Etapa + " " + DiagDisk.DoneMB + "/" + DiagDisk.TotalMB + " MB", () => DiagDisk.Done);
            double w = DiagDisk.WriteMBps, r = DiagDisk.ReadMBps;
            SetInv("Velocidade do disco (teste)", U.Fmt("gravação {0:N0} MB/s, leitura {1:N0} MB/s ({2} MB)", w, r, DiagDisk.WrittenMB));
            if (DiagDisk.IoErrors > 0 || DiagDisk.Mismatches > 0) { Flags["DiscoErros"] = true; AddAchado("CRITICO", "Teste de disco", "FALHA no teste de gravação/leitura do disco", U.Fmt("{0}. {1} bloco(s) de dados corrompidos. Disco, cabo ou controlador com defeito (ou RAM instável).", DiagDisk.Error, DiagDisk.Mismatches)); }
            else if (DiagDisk.SetupFailed) AddAchado("INFO", "Teste de disco", "Teste de disco não pôde ser executado", DiagDisk.Error);
            else if (DiagDisk.WrittenMB > 0) {
                string t = U.Fmt("Gravação {0:N0} MB/s, leitura {1:N0} MB/s, {2} MB verificados sem erro", w, r, DiagDisk.WrittenMB);
                if (ehSsd && (w < 80 || r < 150)) AddAchado("ATENCAO", "Teste de disco", "SSD lento: " + t, "Para SSD o esperado é acima de ~300 MB/s (SATA) ou ~1000 MB/s (NVMe). Causas: SSD cheio, sem cache/QLC saturado, modo IDE na BIOS, desgaste ou superaquecimento.");
                else if (!ehSsd && r < 50) AddAchado("ATENCAO", "Teste de disco", "Disco muito lento: " + t, "HD mecânico desgastado ou com setores ruins.");
                else AddAchado("OK", "Teste de disco", t);
            }
            if (k4 && (DiagDisk.R4kMBps > 0 || DiagDisk.W4kMBps > 0)) {
                string t = U.Fmt("Leitura 4K {0:N1} MB/s ({1:N0} IOPS), escrita 4K {2:N1} MB/s ({3:N0} IOPS); latência de escrita 99% {4:N1} ms, pico {5:N0} ms", DiagDisk.R4kMBps, DiagDisk.R4kIops, DiagDisk.W4kMBps, DiagDisk.W4kIops, DiagDisk.W4kP99, DiagDisk.W4kMax);
                SetInv("Disco 4K (fila 1)", t); resumo4k = new[] { DiagDisk.R4kMBps, DiagDisk.W4kMBps };
                if (!ehSsd) AddAchado("INFO", "SSD 4K", t, "HD mecânico costuma ficar abaixo de 1-2 MB/s em 4K: por isso trava ao abrir programas.");
                else if (DiagDisk.R4kMBps < 15 || DiagDisk.W4kMBps < 15) AddAchado("ATENCAO", "SSD 4K", "SSD lento em arquivos pequenos: " + t, "Esperado para SSD: acima de ~20-25 MB/s. SSD sem DRAM/QLC, cheio, sem TRIM, em modo IDE ou com firmware antigo.");
                else if (DiagDisk.W4kP99 > 50 || DiagDisk.W4kMax > 300) AddAchado("ATENCAO", "SSD 4K", "SSD com picos de atraso na escrita: " + t, "Picos assim causam travadinhas de alguns segundos. Típico de SSD sem cache cheio ou superaquecendo.");
                else AddAchado("OK", "SSD 4K", t);
            }
            Stats st = StatsFase("Teste de SSD/HD");
            if (U.Ok(st.M("DiscoTemp")) && st.M("DiscoTemp") >= 75) AddAchado("ATENCAO", "Temperatura", U.Fmt("SSD/HD chegou a {0:N0} °C durante o teste", st.M("DiscoTemp")), "SSD NVMe acima de ~75 °C reduz velocidade (throttling). Dissipador ou ventilação.");
            int c; string res = U.Rodar("powershell.exe", "-NoProfile -Command \"(Repair-Volume -DriveLetter " + sd.TrimEnd(':') + " -Scan -ErrorAction Stop).ToString()\"", 300000, out c).Trim();
            if (res == "NoErrorsFound") AddAchado("OK", "Sistema de arquivos", "Sistema de arquivos sem erros");
            else if (Regex.IsMatch(res, "^(ScanNeeded|SpotFixNeeded|FullRepairNeeded)")) AddAchado("ATENCAO", "Sistema de arquivos", "Sistema de arquivos com problemas (" + res + ")", "Rode 'chkdsk " + sd + " /f' e reinicie.");
        }

        // ================= RAM =================
        void TesteRam(int n) {
            ManagementBaseObject os = U.Wmi1("SELECT FreePhysicalMemory, TotalVisibleMemorySize FROM Win32_OperatingSystem");
            long livre = (long)(U.PD(os, "FreePhysicalMemory") / 1024), total = (long)(U.PD(os, "TotalVisibleMemorySize") / 1024);
            long alvo = (long)(livre * 0.75) - 512;
            if (!Environment.Is64BitProcess) alvo = Math.Min(alvo, 1200);
            if (alvo < 256) { AddAchado("INFO", "Memória RAM", "Teste de RAM pulado: pouca memória livre"); return; }
            RodarFase("Teste de memória RAM", Tempos["RAM"], () => { Log("Reservando memória...", "Gray"); DiagMem.Allocate(alvo); DiagMem.Start(n); }, () => DiagMem.Free(),
                () => U.Fmt("RAM {0:N1}GB passada {1} erros {2}", DiagMem.AllocatedMB / 1024.0, DiagMem.Passes, DiagMem.Errors));
            if (DiagMem.Errors > 0) { Flags["RamErros"] = true; AddAchado("CRITICO", "Memória RAM", U.Fmt("ERROS DE MEMÓRIA: {0} erro(s) encontrados no teste", DiagMem.Errors), "Primeiro erro: " + DiagMem.FirstError + ". Pente de memória com defeito, mal encaixado, XMP/overclock instável ou slot/placa-mãe. Teste um pente por vez."); }
            else if (DiagMem.VerifiedMB > 0) AddAchado("OK", "Memória RAM", U.Fmt("Teste de memória sem erros ({0:N1} GB testados, ~{1:N0}% da RAM, {2:N0} GB verificados)", alvo / 1024.0, alvo * 100.0 / total, DiagMem.VerifiedMB / 1024.0), "Para cobrir 100% da memória, use o extra \"RAM completa no boot\" ou o MemTest86.");
        }

        // ================= CPU =================
        bool cpuAvx;
        void IniciarCpuStress(int seg, int n) {
            cpuAvx = false;
            if (Extra("AVX")) {
                string exe = Path.Combine(Caminhos.Ferramentas, "avx_stress.exe");
                if (U.ExtrairRecurso("ferramentas/avx_stress.exe", exe)) { try { DiagProc.Start(exe, Caminhos.Ferramentas, (seg + 30) + " " + n); cpuAvx = true; } catch { } }
            }
            if (!cpuAvx) DiagCpu.Start(n);
        }
        void PararCpuStress() {
            if (cpuAvx) { try { int id = DiagProc.Pid; if (id > 0) Process.GetProcessById(id).Kill(); } catch { } foreach (Process p in Process.GetProcessesByName("avx_stress")) try { p.Kill(); } catch { } }
            else DiagCpu.Stop();
        }
        long[] CpuStatus(out string modo) {
            if (cpuAvx) {
                string l = DiagProc.Lines().LastOrDefault(x => Regex.IsMatch(x, @"it=\d+ err=\d+"));
                modo = "AVX";
                if (l != null) { Match m = Regex.Match(l, @"it=(\d+) err=(\d+) modo=(\w+)"); if (m.Success) { modo = m.Groups[3].Value.ToUpper(); return new[] { long.Parse(m.Groups[1].Value), long.Parse(m.Groups[2].Value) }; } }
                return new long[] { 0, 0 };
            }
            modo = "padrão"; return new[] { DiagCpu.Iterations, DiagCpu.Errors };
        }
        void TesteCpu(int n) {
            long[] fim = { 0, 0 }; string modoFim = "";
            RodarFase("Estresse do processador", Tempos["CPU"], () => IniciarCpuStress(Tempos["CPU"], n), () => { fim = CpuStatus(out modoFim); PararCpuStress(); },
                () => { string m; long[] c = CpuStatus(out m); return U.Fmt("{0} · {1} threads · cálculos {2:N0} · erros {3}", m, n, c[0], c[1]); });
            Stats st = StatsFase("Estresse do processador");
            if (fim[1] > 0) { Flags["CpuErros"] = true; AddAchado("CRITICO", "Processador", U.Fmt("O processador ERROU {0} cálculo(s) sob carga ({1})", fim[1], modoFim), "Instabilidade: overclock/undervolt, tensão, superaquecimento, fonte ou CPU/placa-mãe com defeito."); }
            else AddAchado("OK", "Processador", U.Fmt("Estresse do processador sem erros de cálculo ({0:N0} verificações, modo {1})", fim[0], modoFim));
            TempCpu(st.M("CpuTemp"), "sob carga máxima");
            Throttling("Estresse do processador");
            if (U.Ok(st.M("CpuPower"))) SetInv("Consumo da CPU (máx.)", U.N(st.M("CpuPower")) + " W");
        }

        // ================= navegador (GPU / VRAM) =================
        bool IniciarNavegador(int seg, string pagina, string extra) {
            string nav = U.Navegador();
            if (nav == null) return false;
            string html = Path.Combine(Path.GetTempPath(), "diagpc_" + pagina + ".html");
            File.WriteAllText(html, U.Recurso(pagina == "vram" ? "vram.html" : "gpu.html"), System.Text.Encoding.UTF8);
            string perfil = Path.Combine(Path.GetTempPath(), "diagpc_navegador");
            string url = "file:///" + html.Replace('\\', '/') + "?s=" + seg + extra;
            string args = "--kiosk \"" + url + "\" --edge-kiosk-type=fullscreen --no-first-run --no-default-browser-check --user-data-dir=\"" + perfil + "\" --ignore-gpu-blocklist --force_high_performance_gpu --disable-backgrounding-occluded-windows --disable-renderer-backgrounding --disable-background-timer-throttling --disable-features=CalculateNativeWinOcclusion";
            GpuFalhaMsg = null; GpuTitulo = null;
            Process.Start(new ProcessStartInfo(nav, args) { UseShellExecute = false });
            NavAtivo = true;
            return true;
        }
        void PararNavegador() {
            foreach (ManagementBaseObject p in U.Wmi("SELECT ProcessId, CommandLine FROM Win32_Process WHERE Name='msedge.exe' OR Name='chrome.exe'"))
                if (U.PS(p, "CommandLine").Contains("diagpc_navegador")) try { Process.GetProcessById((int)U.PD(p, "ProcessId")).Kill(); } catch { }
            NavAtivo = false;
        }

        bool TesteGpu() {
            bool ok = false; DateTime ini = DateTime.Now; bool pcieFeito = false;
            RodarFase("Estresse da placa de vídeo", Tempos["GPU"], () => { ok = IniciarNavegador(Tempos["GPU"], "gpu", ""); if (ok) Esperar(4000); }, PararNavegador,
                () => {
                    if (Extra("PCIe") && !pcieFeito && (DateTime.Now - ini).TotalSeconds >= 20) { PcieCarga = LerPcie().Where(p => p.Tipo == "GPU").ToList(); pcieFeito = true; }
                    return GpuFalhaMsg != null ? "FALHA" : "teste WebGL";
                }, () => !ok);
            if (!ok) { AddAchado("INFO", "Placa de vídeo", "Teste de GPU não executado: Edge/Chrome não encontrado"); return false; }
            Stats st = StatsFase("Estresse da placa de vídeo");
            if (GpuFalhaMsg != null) { Flags["GpuFalhou"] = true; AddAchado("CRITICO", "Placa de vídeo", "A placa de vídeo FALHOU durante o teste", GpuFalhaMsg); }
            else if (GpuTitulo == null) AddAchado("INFO", "Placa de vídeo", "Não foi possível confirmar se o teste de GPU rodou", "A janela do teste não foi identificada.");
            else {
                AddAchado("OK", "Placa de vídeo", "Estresse da placa de vídeo concluído sem falhas" + (U.Ok(st.A("GpuFps")) ? U.Fmt(" (média {0:N0} FPS, carga {1})", st.A("GpuFps"), U.F(st.A("GpuLoad"), "%")) : ""));
                if (U.Ok(st.A("GpuLoad")) && st.A("GpuLoad") < 60) AddAchado("INFO", "Placa de vídeo", U.Fmt("Carga média da GPU ficou em {0:N0}% no teste", st.A("GpuLoad")), "Em notebook com duas placas o navegador pode ter usado o vídeo integrado. Para forçar a dedicada: Configurações > Sistema > Tela > Elementos gráficos > Edge > Alto desempenho.");
            }
            TempGpu(st, "sob carga máxima");
            if (!U.Ok(st.M("GpuTemp"))) AddAchado("INFO", "Temperatura", "Temperatura da placa de vídeo não disponível", "Vídeo integrado normalmente não informa temperatura separada.");
            return true;
        }

        void TesteCombo(int n) {
            long[] fim = { 0, 0 }; string m = "";
            Fase f = RodarFase("Teste combinado CPU+GPU", Tempos["Combo"], () => { IniciarCpuStress(Tempos["Combo"], n); IniciarNavegador(Tempos["Combo"], "gpu", ""); Esperar(3000); },
                () => { fim = CpuStatus(out m); PararCpuStress(); PararNavegador(); }, () => { string mm; return "erros CPU " + CpuStatus(out mm)[1]; });
            Stats st = StatsFase("Teste combinado CPU+GPU");
            if (fim[1] > 0) { Flags["CpuErros"] = true; AddAchado("CRITICO", "Processador", "Erros de cálculo no teste combinado: " + fim[1], "Instável com carga total do sistema: suspeita de fonte ou tensão."); }
            TempCpu(st.M("CpuTemp"), "no teste combinado");
            TempGpu(st, "no teste combinado");
            if (f.Situacao == "Concluída") {
                string pot = U.Ok(st.M("CpuPower")) || U.Ok(st.M("GpuPower")) ? U.Fmt("Consumo medido: CPU {0}, GPU {1}. ", U.F(st.M("CpuPower"), " W"), U.F(st.M("GpuPower"), " W")) : "";
                AddAchado("OK", "Energia", "O sistema aguentou CPU + GPU em carga máxima por " + U.Dur((f.Fim.Value - f.Inicio).TotalSeconds) + " sem desligar", pot + "Bom sinal para a fonte (não descarta falha intermitente).");
            }
        }

        // ================= VRAM =================
        void PararMemtest() {
            try { int id = DiagProc.Pid; if (id > 0) { int c; U.Rodar("taskkill.exe", "/PID " + id + " /T /F", 10000, out c); } } catch { }
            foreach (Process p in Process.GetProcessesByName("memtest_vulkan")) try { p.Kill(); } catch { }
        }
        void SetVram(ResultadoPF r) {
            VramResultado = r; SetPassFail("Memória de vídeo (VRAM)", r);
            if (r.Resultado == "PASS") AddAchado("OK", "Memória de vídeo", "VRAM: PASS (" + r.Metodo + ")", r.Detalhe);
            else if (r.Resultado == "FAIL") { Flags["VramErros"] = true; AddAchado("CRITICO", "Memória de vídeo", "VRAM: FAIL - memória de vídeo com defeito (" + r.Metodo + ")", r.Detalhe); }
            else AddAchado("ATENCAO", "Memória de vídeo", "VRAM: INCONCLUSIVO (" + r.Metodo + ")", r.Detalhe);
            Log("============  MEMÓRIA DE VÍDEO: " + r.Resultado + "  ============", r.Resultado == "PASS" ? "Green" : r.Resultado == "FAIL" ? "Red" : "Yellow");
        }
        double AlvoVram(VramInfo vi) {
            double livre = double.NaN;
            if (lhm != null) foreach (Lhm.Hw h in lhm.Ler().Where(x => x.Tipo.StartsWith("Gpu"))) { Lhm.Sensor s = h.Sensores.FirstOrDefault(x => x.Nome == "GPU Memory Free" && x.Valor > 0); if (s != null) livre = s.Valor; }
            double a = U.Ok(livre) ? Math.Min(livre - 256, vi.MB * 0.9) : vi.MB * 0.75;
            return Math.Max(256, a);
        }
        void TesteVram(int seg, bool gradual) {
            string nome = gradual ? "Teste de memória de vídeo (VRAM gradual)" : "Teste de memória de vídeo (VRAM)";
            VramInfo vi = InfoVram();
            if (vi == null || !vi.Dedicada) { AddAchado("INFO", "Memória de vídeo", "Teste de VRAM não aplicável: sem placa de vídeo dedicada", "Vídeo integrado usa a memória RAM do sistema, que já é coberta pelo teste de RAM."); return; }
            SetInv("Memória de vídeo", U.Fmt("{0:N1} GB ({1})", vi.MB / 1024.0, vi.Nome));
            string vk = Path.Combine(Caminhos.Ferramentas, "memtest_vulkan.exe");
            if (!gradual && U.ExtrairRecurso("ferramentas/memtest_vulkan.exe", vk)) {
                bool fimVk = false, escolhido = false; DateTime ini = DateTime.Now;
                Fase f = RodarFase(nome, Math.Max(330, seg), () => { PararMemtest(); DiagProc.Start(vk, Caminhos.Ferramentas); ini = DateTime.Now; }, PararMemtest, () => {
                    string[] l = DiagProc.Lines();
                    List<string> devs = l.Where(x => Regex.IsMatch(x, @"^\s*\d+:\s*Bus=")).ToList();
                    if (!escolhido && devs.Count >= 2 && (DateTime.Now - ini).TotalSeconds >= 2) {
                        string m = devs.FirstOrDefault(x => Tem(x, "NVIDIA|GeForce|Quadro|RTX|GTX|Radeon|AMD|Arc") && !Tem(x, "llvmpipe|Microsoft"));
                        if (m != null) DiagProc.Send(Regex.Match(m, @"^\s*(\d+):").Groups[1].Value);
                        escolhido = true;
                    }
                    string txt = string.Join("\n", l);
                    if (Tem(txt, "Error found|ERRORS FOUND|runtime error|ERROR_DEVICE_LOST") || DiagProc.Exited) fimVk = true;
                    int nIt = l.Count(x => x.Contains("iteration. Passed"));
                    Match g = Regex.Match(txt, @"Standard 5-minute test of.*?([\d\.,]+)\s*GB");
                    return nIt == 0 ? "iniciando memtest_vulkan..." : U.Fmt("VRAM {0}progresso {1} {2}", g.Success ? g.Groups[1].Value + "GB " : "", nIt, txt.Contains("Error found") ? "ERROS!" : "erros 0");
                }, () => fimVk);
                ResultadoPF r = ResultadoVulkan(vi, f.Situacao);
                try { File.WriteAllLines(Path.Combine(PastaRel, "vram_memtest_vulkan.txt"), DiagProc.Lines()); } catch { }
                if (r.Resultado != "INDISPONIVEL") { SetVram(r); return; }
                Log("memtest_vulkan não funcionou neste PC (" + r.Detalhe + "). Usando o teste pelo navegador.", "Yellow");
                seg = Math.Min(Math.Max(180, seg), 300);
            }
            int alvo = (int)(gradual ? vi.MB * 0.95 : AlvoVram(vi));
            bool okNav = false;
            RodarFase(gradual ? nome : nome + " - navegador", seg, () => { okNav = IniciarNavegador(seg, "vram", "&mb=" + alvo + (gradual ? "&gradual=1" : "")); if (okNav) Esperar(3000); }, PararNavegador, () => {
                Match m = Regex.Match(GpuTitulo ?? "", @"mb=(\d+).*passada=(\d+).*erros=(\d+)");
                return m.Success ? U.Fmt("{3}VRAM {0} MB passada {1} erros {2}", m.Groups[1].Value, m.Groups[2].Value, m.Groups[3].Value, (GpuTitulo ?? "").Contains("gradual") ? "gradual · " : "") : "iniciando...";
            }, () => !okNav || Tem(GpuTitulo, "FALHA|SEMWEBGL2"));
            string t = GpuTitulo ?? "";
            Func<string, int> num = k => { Match m = Regex.Match(t, k + @"=(\d+)"); return m.Success ? int.Parse(m.Groups[1].Value) : 0; };
            int mb = num("mb"), pas = num("passada"), er = num("erros");
            string tam = U.Fmt("{0:N1} GB (~{1:N0}% de {2:N1} GB)", mb / 1024.0, mb * 100.0 / Math.Max(1, vi.MB), vi.MB / 1024.0);
            string met = gradual ? "VRAM gradual (WebGL2)" : "navegador WebGL2";
            if (!okNav) { AddAchado("INFO", "Memória de vídeo", "Teste de VRAM não executado: Edge/Chrome não encontrado"); return; }
            if (t.Contains("SEMWEBGL2")) { SetVram(new ResultadoPF("INCONCLUSIVO", met, "WebGL2 indisponível neste driver.")); return; }
            if (er > 0) { SetVram(new ResultadoPF("FAIL", met, er + " erro(s) na memória de vídeo. Testado: " + tam + ".")); return; }
            if (gradual && t.Contains("FALHA")) { SetVram(new ResultadoPF("FAIL", met, "A placa travou ao chegar em ~" + mb + " MB de VRAM em uso.")); return; }
            if (t.Contains("FALHA")) { Flags["GpuFalhou"] = true; SetVram(new ResultadoPF("FAIL", met, "A placa de vídeo travou durante o teste de memória. " + t.Replace("DiagPC VRAM ", ""))); return; }
            if (gradual && mb > 0) { SetVram(new ResultadoPF(pas >= 1 ? "PASS" : "INCONCLUSIVO", met, U.Fmt("Chegou a {0} sem travar nem errar ({1} passada(s) completas depois de ocupar).", tam, pas))); return; }
            if (pas >= 1) { SetVram(new ResultadoPF("PASS", met, U.Fmt("Nenhum erro em {0} passada(s). Testado: {1}. Cobertura menor que a do memtest_vulkan.", pas, tam))); return; }
            SetVram(new ResultadoPF("INCONCLUSIVO", met, "O teste não completou nenhuma passada. Testado: " + tam + "."));
        }
        ResultadoPF ResultadoVulkan(VramInfo vi, string situacao) {
            string[] l = DiagProc.Lines(); string txt = string.Join("\n", l);
            int its = l.Count(x => x.Contains("iteration. Passed"));
            Match m = Regex.Match(txt, @"Standard 5-minute test of.*?([\d\.,]+)\s*GB");
            string tam = "tamanho não informado";
            if (m.Success) { double gb = double.Parse(m.Groups[1].Value.Replace(',', '.'), U.INV); tam = U.Fmt("{0:N1} GB (~{1:N0}% de {2:N1} GB)", gb, gb * 1024 * 100 / Math.Max(1, vi.MB), vi.MB / 1024.0); }
            string err = l.FirstOrDefault(x => x.Contains("Error found"));
            if (err != null || txt.Contains("ERRORS FOUND")) return new ResultadoPF("FAIL", "memtest_vulkan", "Erros na memória de vídeo. " + (err ?? "").Trim() + " Testado: " + tam + ".");
            if (Tem(txt, "ERROR_DEVICE_LOST|THEN runtime error")) return new ResultadoPF("FAIL", "memtest_vulkan", "A placa de vídeo travou durante o teste de memória (device lost). Testado: " + tam + ".");
            if (its == 0) { string mot = string.Join(" ", l.Where(x => Tem(x, "error|fail")).Take(2)); return new ResultadoPF("INDISPONIVEL", "memtest_vulkan", mot != "" ? mot : "sem resposta do memtest_vulkan"); }
            if (txt.Contains("Standard 5-minute test PASSed")) return new ResultadoPF("PASS", "memtest_vulkan", "Nenhum erro no teste padrão de 5 minutos. Testado: " + tam + ".");
            return new ResultadoPF("INCONCLUSIVO", "memtest_vulkan", "Teste interrompido antes dos 5 minutos padrão (" + situacao + "); sem erros até ali. Testado: " + tam + ".");
        }

        // ================= latência =================
        void TesteLatencia() {
            List<double> dpc = new List<double>();
            RodarFase("Latência (travadinhas)", 40, DiagLat.Start, DiagLat.Stop, () => {
                ManagementBaseObject p = U.Wmi1("SELECT PercentDPCTime, PercentInterruptTime FROM Win32_PerfFormattedData_PerfOS_Processor WHERE Name='_Total'");
                if (p != null) dpc.Add(U.PD(p, "PercentDPCTime") + U.PD(p, "PercentInterruptTime"));
                return U.Fmt("pico {0:N1} ms · acima de 4 ms: {1}", DiagLat.MaxMs, DiagLat.Acima4);
            });
            double d = dpc.Count > 0 ? dpc.Where(U.Ok).DefaultIfEmpty(double.NaN).Average() : double.NaN;
            LatenciaMax = DiagLat.MaxMs;
            string txt = U.Fmt("pico {0:N1} ms, média {1:N2} ms, {2} picos acima de 4 ms{3}", DiagLat.MaxMs, DiagLat.AvgMs, DiagLat.Acima4, U.Ok(d) ? U.Fmt(", DPC+interrupções {0:N1}% da CPU", d) : "");
            SetInv("Latência", txt);
            string dica = "Causa travadinhas, áudio estalando e mouse engasgando. Para achar o driver culpado use o LatencyMon (os mais comuns: Wi-Fi, placa de som, ACPI/gerenciamento de energia, driver de vídeo).";
            if (DiagLat.Acima10 >= 3 || (U.Ok(d) && d >= 5)) { Flags["Latencia"] = true; AddAchado("ATENCAO", "Latência", "Latência ALTA: " + txt, dica); }
            else if (DiagLat.Acima4 >= 5 || (U.Ok(d) && d >= 2)) { Flags["Latencia"] = true; AddAchado("ATENCAO", "Latência", "Latência um pouco alta: " + txt, dica); }
            else AddAchado("OK", "Latência", "Latência normal: " + txt);
        }

        // ================= vigia =================
        void Vigia(int seg) {
            DateTime desde = DateTime.Now, ultCheck = DateTime.Now;
            HashSet<string> vistos = new HashSet<string>();
            RodarFase("Modo vigia", seg, null, null, () => {
                if ((DateTime.Now - ultCheck).TotalSeconds >= 60) {
                    ultCheck = DateTime.Now;
                    List<Evento> nv = new List<Evento>();
                    nv.AddRange(Eventos.Ler("System", "Microsoft-Windows-WHEA-Logger", null, desde));
                    nv.AddRange(Eventos.Ler("System", "Display", new[] { 4101 }, desde));
                    nv.AddRange(Eventos.Ler("System", "disk", new[] { 7, 51, 153 }, desde));
                    nv.AddRange(Eventos.Ler("Application", "Application Hang", new[] { 1002 }, desde));
                    foreach (Evento ev in nv) {
                        string k = ev.RecordId + "-" + ev.Fonte;
                        if (!vistos.Add(k)) continue;
                        Amostra perto; lock (Amostras) perto = Amostras.LastOrDefault(a => Math.Abs((a.Hora - ev.Hora).TotalSeconds) <= 10);
                        string leit = perto != null ? U.Fmt(" (CPU {0}, GPU {1}, RAM {2})", U.F(perto.CpuTemp, "°C"), U.F(perto.GpuTemp, "°C"), U.F(perto.RamUso, "%")) : "";
                        string tipo = ev.Fonte == "Display" ? "driver de vídeo travou" : ev.Fonte == "Application Hang" ? "programa travou: " + ev.Prop(0) : ev.Fonte.Contains("WHEA") ? "erro de hardware (WHEA)" : "erro de disco";
                        AddAchado(ev.Fonte == "Application Hang" ? "ATENCAO" : "CRITICO", "Vigia", ev.Hora.ToString("HH:mm:ss") + " - " + tipo + leit);
                        AddEvento(ev, "Durante o modo vigia");
                    }
                }
                return "monitorando · " + vistos.Count + " ocorrência(s)";
            }, null, 5);
            Stats st = StatsFase("Modo vigia");
            TempCpu(st.M("CpuTemp"), "durante o modo vigia");
            TempGpu(st, "durante o modo vigia");
            if (vistos.Count == 0) AddAchado("OK", "Vigia", "Nenhum travamento ou erro durante " + U.Dur((DateTime.Now - desde).TotalSeconds) + " de monitoramento");
        }

        // ================= bateria =================
        class Bat { public double Restante, Taxa, Volt, Cheia, Pct; public bool Descarregando; }
        Bat LerBateria() {
            ManagementBaseObject b = U.Wmi1("SELECT RemainingCapacity, DischargeRate, Voltage, Discharging FROM BatteryStatus", @"root\wmi");
            if (b == null) return null;
            ManagementBaseObject f = U.Wmi1("SELECT FullChargedCapacity FROM BatteryFullChargedCapacity", @"root\wmi");
            ManagementBaseObject w = U.Wmi1("SELECT EstimatedChargeRemaining FROM Win32_Battery");
            object dis = U.P(b, "Discharging");
            return new Bat { Restante = U.PD(b, "RemainingCapacity"), Taxa = U.PD(b, "DischargeRate"), Volt = U.PD(b, "Voltage") / 1000, Descarregando = dis is bool && (bool)dis, Cheia = U.PD(f, "FullChargedCapacity"), Pct = U.PD(w, "EstimatedChargeRemaining") };
        }
        void TesteBateria(int minutos) {
            if (!ui.Perguntar("Teste de bateria real: DESCONECTE O CARREGADOR agora. O DiagPC vai medir o consumo e a autonomia por " + minutos + " minutos com uso leve. Clique OK depois de tirar da tomada.", "DiagPC - bateria", true)) { AddAchado("INFO", "Bateria", "Teste de bateria cancelado"); return; }
            Bat b = null; DateTime lim = DateTime.Now.AddSeconds(90);
            do { b = LerBateria(); if (b != null && b.Descarregando) break; Esperar(1500); } while (DateTime.Now < lim && !Cancelar);
            if (b == null || !b.Descarregando) { AddAchado("INFO", "Bateria", "Teste de bateria não iniciado: o carregador continuou conectado"); return; }
            Bat ini = b, ult = null; bool queda = false; List<double> taxas = new List<double>();
            Fase f = RodarFase("Teste de bateria", minutos * 60, () => DiagCpu.Start(1), DiagCpu.Stop, () => {
                Bat x = LerBateria();
                if (x == null) return "lendo bateria...";
                if (x.Taxa > 0) taxas.Add(x.Taxa);
                if (ult != null && ult.Pct - x.Pct >= 8) queda = true;
                ult = x;
                return U.Fmt("{0:N0}% · {1:N1} W · {2:N2} V", x.Pct, x.Taxa / 1000, x.Volt);
            });
            if (ult == null) return;
            double min = (DateTime.Now - f.Inicio).TotalMinutes;
            double w = taxas.Count > 0 ? taxas.Average() / 1000 : (ini.Restante - ult.Restante) / 1000 / Math.Max(0.1, min / 60);
            double aut = w > 0 && ult.Cheia > 0 ? ult.Cheia / 1000 / w : double.NaN;
            string txt = U.Fmt("Consumo médio {0:N1} W em uso leve; caiu {1:N0}% em {2:N0} min ({3:N0} → {4:N0}%); autonomia estimada com carga cheia: {5}", w, ini.Pct - ult.Pct, min, ini.Pct, ult.Pct, U.Ok(aut) ? U.N(aut, 1) + " h" : "--");
            SetInv("Bateria (teste real)", txt); resumoBateria = new[] { w, aut };
            if (queda) AddAchado("CRITICO", "Bateria", "Queda brusca de carga durante o teste: " + txt, "Célula fraca ou bateria descalibrada: o notebook pode desligar de repente com carga \"sobrando\".");
            else if (U.Ok(aut) && aut < 1) AddAchado("ATENCAO", "Bateria", "Autonomia baixa: " + txt, "Bateria gasta (ou consumo alto em repouso). Troca recomendada se o cliente usa fora da tomada.");
            else AddAchado("OK", "Bateria", txt);
            ui.Avisar("Teste de bateria concluído. Pode reconectar o carregador.", "DiagPC");
        }

        // ================= RAM completa no boot =================
        string ArqRamBoot { get { return Path.Combine(Caminhos.Relatorios, ".ram_boot.json"); } }
        void PedirRamBoot() {
            if (!ui.Perguntar("Agendar o teste COMPLETO de memória RAM? O Windows reinicia, testa 100% da RAM fora do Windows (10-20 min) e volta sozinho. Depois abra o DiagPC de novo para ver o resultado (PASS/FAIL).\n\nDica: na tela azul do teste, F1 permite escolher o modo Estendido (mais completo e mais demorado).\n\nReiniciar agora?", "DiagPC - RAM no boot", false)) return;
            try { File.WriteAllText(ArqRamBoot, U.JsonEscrever(new Dictionary<string, object> { { "Agendado", DateTime.Now.ToString("yyyy-MM-ddTHH:mm:ss") } })); } catch { }
            int c; string r = U.Rodar("bcdedit.exe", "/bootsequence {memdiag}", 20000, out c);
            if (c == 0) { Log("Teste de RAM agendado. Reiniciando em 10 segundos...", "Yellow"); U.Rodar("shutdown.exe", "/r /t 10 /c \"DiagPC: reiniciando para o teste completo de memoria RAM\"", 10000, out c); }
            else { Log("Não foi possível agendar pelo bcdedit (" + r.Trim() + "). Abrindo o Diagnóstico de Memória do Windows.", "Yellow"); U.Abrir("mdsched.exe"); }
        }
        void ResultadoRamBoot() {
            if (!File.Exists(ArqRamBoot)) return;
            object e = U.JsonLer(File.ReadAllText(ArqRamBoot));
            DateTime desde; if (!DateTime.TryParseExact(U.JS(e, "Agendado"), "yyyy-MM-ddTHH:mm:ss", U.INV, System.Globalization.DateTimeStyles.None, out desde)) return;
            Evento ev = Eventos.Ler("System", "Microsoft-Windows-MemoryDiagnostics-Results", null, desde).OrderByDescending(x => x.Hora).FirstOrDefault();
            if (ev == null) { AddAchado("INFO", "Memória RAM", U.Fmt("Teste de RAM no boot agendado em {0:dd/MM HH:mm} ainda sem resultado", desde), "Ele roda no próximo reinício. Se já reiniciou, o teste pode ter sido cancelado (ESC) ou pulado."); return; }
            string nome = "Memória RAM (teste no boot)";
            if (ev.Id == 1202) { Flags["RamErros"] = true; SetPassFail(nome, new ResultadoPF("FAIL", "Diagnóstico de Memória do Windows", U.Fmt("Erros de hardware encontrados em {0:dd/MM HH:mm}. Teste um pente por vez para achar o defeituoso.", ev.Hora))); AddAchado("CRITICO", "Memória RAM", "Teste completo de RAM no boot: FAIL (erros encontrados)", "Pente com defeito, mal encaixado, slot ou XMP instável."); }
            else { SetPassFail(nome, new ResultadoPF("PASS", "Diagnóstico de Memória do Windows", U.Fmt("Nenhum erro em 100% da RAM ({0:dd/MM HH:mm}).", ev.Hora))); AddAchado("OK", "Memória RAM", "Teste completo de RAM no boot: PASS"); }
            try { File.Delete(ArqRamBoot); } catch { }
        }

        // ================= PCIe, XMP e overclock =================
        public List<Pcie> LerPcie() {
            List<Pcie> l = new List<Pcie>();
            string[] chaves = { "DEVPKEY_PciDevice_CurrentLinkSpeed", "DEVPKEY_PciDevice_CurrentLinkWidth", "DEVPKEY_PciDevice_MaxLinkSpeed", "DEVPKEY_PciDevice_MaxLinkWidth" };
            foreach (ManagementBaseObject d in U.Wmi("SELECT * FROM Win32_PnPEntity WHERE DeviceID LIKE 'PCI\\\\%'")) {
                string cls = U.PS(d, "PNPClass"), nome = U.PS(d, "Name");
                if (cls != "Display" && !Tem(nome, "NVM")) continue;
                try {
                    ManagementObject mo = (ManagementObject)d;
                    ManagementBaseObject inP = mo.GetMethodParameters("GetDeviceProperties");
                    inP["devicePropertyKeys"] = chaves;
                    ManagementBaseObject outP = mo.InvokeMethod("GetDeviceProperties", inP, null);
                    ManagementBaseObject[] props = outP["deviceProperties"] as ManagementBaseObject[];
                    Dictionary<string, int> v = new Dictionary<string, int>();
                    if (props != null) foreach (ManagementBaseObject p in props) { object dt = U.P(p, "Data"); if (dt != null) v[U.PS(p, "KeyName")] = Convert.ToInt32(dt); }
                    int la; if (!v.TryGetValue("DEVPKEY_PciDevice_CurrentLinkWidth", out la) || la == 0) continue;
                    Pcie x = new Pcie { Nome = nome, Tipo = cls == "Display" ? "GPU" : "NVMe", LargAtual = la };
                    v.TryGetValue("DEVPKEY_PciDevice_CurrentLinkSpeed", out x.GenAtual); v.TryGetValue("DEVPKEY_PciDevice_MaxLinkSpeed", out x.GenMax); v.TryGetValue("DEVPKEY_PciDevice_MaxLinkWidth", out x.LargMax);
                    l.Add(x);
                } catch { }
            }
            return l;
        }
        void AvaliarPcie() {
            foreach (Pcie d in PcieRepouso) {
                SetInv("PCIe " + d.Tipo, U.Fmt("{0}: Gen{1} x{2} (suporta Gen{3} x{4})", d.Nome, d.GenAtual, d.LargAtual, d.GenMax, d.LargMax));
                if (d.LargMax > 0 && d.LargAtual < d.LargMax) AddAchado("ATENCAO", "PCIe", U.Fmt("{0} rodando em x{1} (suporta x{2})", d.Nome, d.LargAtual, d.LargMax), "Slot secundário, placa mal encaixada, sujeira nos contatos, riser/extensor, ou limite da placa-mãe/CPU. Confira o slot e limpe o conector.");
            }
            foreach (Pcie d in PcieCarga)
                if (d.GenMax > 0 && d.GenAtual < d.GenMax && d.GenAtual <= 2) AddAchado("ATENCAO", "PCIe", U.Fmt("{0} em Gen{1} mesmo sob carga (suporta Gen{2})", d.Nome, d.GenAtual, d.GenMax), "Riser/extensor, slot com problema ou BIOS limitando a geração do PCIe.");
            if (PcieRepouso.Count > 0 && !Achados.Any(a => a.Categoria == "PCIe")) AddAchado("OK", "PCIe", "Links PCIe na largura correta: " + string.Join(", ", PcieRepouso.Select(p => p.Tipo + " x" + p.LargAtual)));
        }
        void AvaliarOverclock() {
            foreach (ManagementBaseObject m in U.Wmi("SELECT Speed, ConfiguredClockSpeed FROM Win32_PhysicalMemory")) {
                double cfg = U.PD(m, "ConfiguredClockSpeed"), sp = U.PD(m, "Speed");
                if (U.Ok(cfg) && U.Ok(sp) && cfg > sp) {
                    string t = U.Fmt("Memória a {0:N0} MT/s, acima do padrão do pente ({1:N0} MT/s): perfil XMP/DOCP ou overclock ativo", cfg, sp);
                    if (Flag("RamErros") || Flag("BsodRam") || Flag("WheaFatal")) AddAchado("ATENCAO", "Overclock", t, "Com erros de memória/tela azul, desative o XMP na BIOS e teste de novo.");
                    else AddAchado("INFO", "Overclock", t, "Se houver instabilidade, o primeiro teste é desativar o XMP.");
                    break;
                }
            }
            List<double> bus; lock (Amostras) bus = Amostras.Select(a => a.BusClock).Where(U.Ok).ToList();
            if (bus.Count > 0 && bus.Average() > 101.5) AddAchado("ATENCAO", "Overclock", U.Fmt("Clock base do processador (BCLK) alterado: {0:N1} MHz", bus.Average()), "Overclock pelo BCLK afeta CPU, RAM e PCIe. Volte para 100 MHz na BIOS ao diagnosticar.");
            Dictionary<string, string> fer = new Dictionary<string, string> { { "MSIAfterburner", "MSI Afterburner" }, { "ThrottleStop", "ThrottleStop" }, { "XtuService", "Intel XTU" }, { "PerfTune", "Intel XTU" }, { "AMDRyzenMasterDriver", "AMD Ryzen Master" }, { "RyzenMaster", "AMD Ryzen Master" }, { "PrecisionX_x64", "EVGA Precision" }, { "GPUTweakII", "ASUS GPU Tweak" }, { "GPUTweakIII", "ASUS GPU Tweak" } };
            List<string> achou = fer.Where(kv => Process.GetProcessesByName(kv.Key).Length > 0).Select(kv => kv.Value).Distinct().ToList();
            if (achou.Count > 0) AddAchado("INFO", "Overclock", "Ferramenta de overclock/undervolt aberta: " + string.Join(", ", achou), "Perfis de clock/tensão aplicados por ela podem causar instabilidade. Para diagnóstico, feche e restaure o padrão.");
        }

        // ================= tensões e ventoinhas =================
        void AvaliarTensoes() {
            List<Amostra> a; lock (Amostras) a = Amostras.ToList();
            bool algum = false;
            foreach (object[] t in new[] { new object[] { "V12", "+12V", 12.0 }, new object[] { "V5", "+5V", 5.0 }, new object[] { "V33", "+3,3V", 3.3 } }) {
                string c = (string)t[0], nome = (string)t[1]; double nom = (double)t[2];
                List<Amostra> v = a.Where(x => U.Ok(x.Get(c)) && x.Get(c) > 0.5).ToList();
                if (v.Count < 3) continue;
                algum = true;
                Amostra mn = v.OrderBy(x => x.Get(c)).First(); double vmin = mn.Get(c), vmax = v.Max(x => x.Get(c));
                List<Amostra> rep = v.Where(x => x.Fase == "Repouso").ToList();
                double bas = rep.Count > 0 ? rep.Average(x => x.Get(c)) : vmax;
                double lo = nom * 0.95, hi = nom * 1.05;
                string faixa = U.Fmt("{0:N2}–{1:N2} V", vmin, vmax);
                SetInv("Tensão " + nome, faixa);
                if (vmin < lo || vmax > hi) { Flags["FonteRuim"] = true; AddAchado("CRITICO", "Fonte", U.Fmt("{0} fora do padrão ATX: {1} (limite {2:N2}–{3:N2} V)", nome, faixa, lo, hi), "Menor valor durante: " + mn.Fase + ". Fonte fraca/defeituosa (capacitores), cabo ou conector com mau contato. Leitura da placa-mãe (±2%)."); }
                else if (bas > 0 && (bas - vmin) / bas >= 0.03) AddAchado("ATENCAO", "Fonte", U.Fmt("{0} cai {1:N1}% sob carga ({2:N2} → {3:N2} V)", nome, (bas - vmin) / bas * 100, bas, vmin), "Dentro do limite, mas a queda é grande (durante: " + mn.Fase + "). Fonte trabalhando no limite.");
                else AddAchado("OK", "Fonte", nome + " estável: " + faixa);
            }
            if (!algum) AddAchado("INFO", "Fonte", "Tensões da fonte não disponíveis neste PC", "A placa-mãe não informa +12V/+5V/+3,3V (comum em notebooks e placas de marca, ou sem o driver PawnIO).");
        }
        void AvaliarVentoinhas() {
            List<Amostra> a; lock (Amostras) a = Amostras.ToList();
            HashSet<string> nomes = new HashSet<string>();
            foreach (Amostra s in a) if (s.Fans != null) foreach (string k in s.Fans.Keys) nomes.Add(k);
            List<string> resumo = new List<string>();
            List<Amostra> rep = a.Where(x => x.Fase == "Repouso").ToList();
            double cRep = rep.Select(x => x.CpuTemp).Where(U.Ok).DefaultIfEmpty(double.NaN).Average();
            double cMax = a.Select(x => x.CpuTemp).Where(U.Ok).DefaultIfEmpty(double.NaN).Max();
            bool aqueceu = U.Ok(cRep) && U.Ok(cMax) && cMax - cRep >= 20, acelerou = false;
            foreach (string n in nomes) {
                List<double> v = a.Where(x => x.Fans != null && x.Fans.ContainsKey(n)).Select(x => x.Fans[n]).ToList();
                if (v.Count == 0) continue;
                double mx = v.Max(); if (mx > 0) resumo.Add(n + " " + U.N(mx) + " rpm");
                List<double> vr = rep.Where(x => x.Fans != null && x.Fans.ContainsKey(n)).Select(x => x.Fans[n]).ToList();
                double mr = vr.Count > 0 ? vr.Average() : 0;
                if (mr > 0 && mx >= mr * 1.15) acelerou = true;
                if (mx > 0) {
                    int idx = v.FindIndex(x => x > 0);
                    if (idx >= 0 && v.Skip(idx).Count(x => x == 0) >= 3 && Tem(n, "CPU|Fan #1")) AddAchado("CRITICO", "Ventoinhas", "Ventoinha '" + n + "' parou durante o teste", "Ventoinha travando, rolamento gasto ou conector com mau contato.");
                } else if (Tem(n, "CPU")) AddAchado("ATENCAO", "Ventoinhas", "Ventoinha '" + n + "' com 0 RPM o tempo todo", "Parada, desconectada, ou ligada em outro conector que não o CPU_FAN.");
            }
            if (a.Count(x => U.Ok(x.GpuTemp) && x.GpuTemp >= 72 && U.Ok(x.GpuFan) && x.GpuFan == 0) >= 3) AddAchado("CRITICO", "Ventoinhas", "Ventoinha da placa de vídeo parada com a GPU acima de 72 °C", "Ventoinha da placa travada ou com defeito (o modo zero-RPM só vale em temperatura baixa).");
            double gf = a.Select(x => x.GpuFan).Where(U.Ok).DefaultIfEmpty(0).Max(); if (gf > 0) resumo.Add("GPU " + U.N(gf) + " rpm");
            if (resumo.Count > 0) {
                SetInv("Ventoinhas (máx.)", string.Join(", ", resumo));
                if (aqueceu && !acelerou && nomes.Count > 0) AddAchado("ATENCAO", "Ventoinhas", "As ventoinhas não aceleraram quando o processador esquentou", "Curva de ventoinha desligada/limitada na BIOS ou controle quebrado.");
                else if (nomes.Count > 0) AddAchado("OK", "Ventoinhas", "Ventoinhas funcionando (" + string.Join(", ", resumo) + ")");
            } else AddAchado("INFO", "Ventoinhas", "RPM das ventoinhas não disponível neste PC", "Notebooks e algumas placas não informam a rotação.");
        }
    }
}
