using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace DiagPCApp {

    public class DadosLaudo { public string Cliente = "", Telefone = "", OS = "", Equipamento = "", Obs = ""; }

    public partial class Motor {
        static readonly Dictionary<string, int> OrdemNivel = new Dictionary<string, int> { { "CRITICO", 0 }, { "ATENCAO", 1 }, { "INFO", 2 }, { "OK", 3 } };
        static readonly Dictionary<string, string> RotuloNivel = new Dictionary<string, string> { { "CRITICO", "CRÍTICO" }, { "ATENCAO", "ATENÇÃO" }, { "INFO", "INFO" }, { "OK", "OK" } };

        // ================= conclusões =================
        void GerarConclusoes() {
            Conclusoes.Clear();
            List<string> C = Conclusoes;
            bool quente = Flag("CpuQuente") || Flag("GpuQuente");
            if (Flag("DesligouNoTeste")) {
                object t; Flags.TryGetValue("TempAoDesligar", out t);
                if (Flag("QuenteAoDesligar")) C.Add("O PC desligou durante o teste anterior com temperatura alta (" + U.F(t is double ? (double)t : double.NaN, "°C") + "): SUPERAQUECIMENTO é a causa mais provável. Limpeza completa, pasta térmica nova e conferir coolers.");
                else if (Convert.ToString(Flags.ContainsKey("FaseDesligou") ? Flags["FaseDesligou"] : "") == "Uso: Picos") C.Add("O PC desligou no uso simulado bem nos PICOS de carga, sem temperatura alta: forte suspeita de FONTE (não aguenta a subida brusca de consumo) ou VRM da placa-mãe.");
                else if (Convert.ToString(Flags.ContainsKey("FaseDesligou") ? Flags["FaseDesligou"] : "") == "Uso: Ocioso") C.Add("O PC desligou/reiniciou no uso simulado com o PC OCIOSO: suspeite de estados de economia de energia (C-States), BIOS/chipset desatualizados ou fonte com problema em carga baixa.");
                else C.Add("O PC desligou durante o teste anterior SEM temperatura alta: forte suspeita de FONTE (fraca, defeituosa ou genérica), alimentação (tomada/estabilizador/filtro) ou placa-mãe/VRM.");
            }
            if (FlagInt("Desligamentos") > 0 && FlagInt("DesligSemTela") > 0) {
                if (quente) C.Add("Desligamentos sem tela azul + temperaturas críticas no teste: provável SUPERAQUECIMENTO.");
                else if (Flag("Emergencia")) C.Add("Temperatura chegou ao nível de emergência no teste: resolva a refrigeração antes de qualquer outra coisa.");
                else if (!Fases.Any(f => Tem(f.Nome, "Estresse|combinado"))) C.Add("Há desligamentos sem tela azul nos logs, mas nenhum teste de estresse foi feito nesta execução: rode o modo Completo para ver se é superaquecimento ou fonte.");
                else C.Add("Desligamentos sem tela azul, mas as temperaturas ficaram normais e o PC aguentou o teste: verifique fonte (falha intermitente), cabo de força, tomada/estabilizador, botão power e se o usuário está forçando o desligamento depois de travar.");
            }
            string cu = ConclusaoUso(); if (cu != null) C.Add(cu);
            if (Flag("RamErros") || Flag("BsodRam")) C.Add("MEMÓRIA RAM suspeita: teste um pente por vez, limpe os contatos (borracha), desative XMP/DOCP na BIOS. Para confirmar, use MemTest86 em pendrive.");
            if (Flag("DiscoErros") || Flag("SmartRuim") || Flag("BsodDisco")) C.Add("SSD/HD com problema: faça BACKUP imediatamente e substitua. Em SATA, troque o cabo antes de condenar o disco.");
            else if (FlagInt("DiscoAvisos") > 0) C.Add("Avisos de disco nos logs (resets/retentativas) explicam travamentos de alguns segundos: cabo SATA, firmware do SSD, modo AHCI e saúde do disco.");
            if (Flag("FonteRuim")) C.Add("FONTE com tensão fora do padrão ATX: troque a fonte (ou teste com outra) antes de qualquer outro reparo. Tensão errada causa desligamentos, travamentos e pode danificar componentes.");
            if (Flag("Latencia")) C.Add("Latência alta do sistema (travadinhas, áudio estalando): atualize/reinstale drivers de Wi-Fi, som e chipset; use o LatencyMon para achar o culpado.");
            if (Flag("VramErros")) C.Add("MEMÓRIA DE VÍDEO (VRAM) com defeito - FAIL: chip de memória, solda (reballing/troca de chip), superaquecimento das memórias ou overclock de memória. Sintomas típicos: artefatos, tela preta, travamento em jogos, erro 43.");
            if (FlagInt("Tdr") > 0 || Flag("BsodGpu") || Flag("GpuFalhou")) C.Add("PLACA DE VÍDEO/driver: reinstale o driver limpo (DDU + driver novo do site). Se continuar com temperatura normal, suspeite da GPU ou da fonte.");
            if (Flag("CpuErros") || Flag("WheaFatal") || Flag("BsodHw")) C.Add("INSTABILIDADE de hardware: remova overclock/undervolt, restaure padrões da BIOS (e atualize a BIOS). Persistindo: CPU, placa-mãe ou fonte.");
            if (quente || Flag("Throttle") || Flag("CpuMorno") || Flag("GpuMorno") || Flag("ThrottleLog")) C.Add("REFRIGERAÇÃO: limpeza de poeira, pasta térmica nova, conferir se todas as ventoinhas giram (e o fluxo de ar do gabinete).");
            if (Flag("HddSistema")) C.Add("Lentidão/travadinhas: Windows em HD mecânico. Trocar por SSD é a melhoria mais efetiva.");
            if (Flag("PoucaRam")) C.Add("Pouca RAM: upgrade para 8-16 GB.");
            if (Flag("DiscoCheio")) C.Add("Libere espaço no disco do sistema (Limpeza de Disco, arquivos temporários, desinstalar programas).");
            if (FlagInt("AppHangs") >= 15 && C.Count == 0) C.Add("Muitos programas \"não respondendo\", sem falha de hardware detectada: provável causa de software (programas em segundo plano, antivírus, Windows corrompido). Rode \"sfc /scannow\" e \"DISM /Online /Cleanup-Image /RestoreHealth\".");
            if (C.Count == 0) C.Add("Nenhum problema de hardware encontrado nos testes. Se o defeito relatado continuar, suspeite de software/drivers (sfc /scannow, DISM, drivers atualizados) ou de falha intermitente: rode o modo Completo com mais tempo (60 min).");
        }

        // ================= gráfico =================
        string GraficoSvg() {
            Amostra[] a; lock (Amostras) a = Amostras.ToArray();
            if (a.Length < 3) return "";
            double W = 1000, H = 260, padL = 40, padB = 22, padT = 10, ymin = 20, ymax = 110; int n = a.Length;
            Func<int, double> X = i => padL + (W - padL - 10) * i / (n - 1);
            Func<double, double> Y = v => padT + (H - padT - padB) * (1 - (Math.Min(ymax, Math.Max(ymin, v)) - ymin) / (ymax - ymin));
            Func<double, double> Yl = v => padT + (H - padT - padB) * (1 - Math.Min(100, Math.Max(0, v)) / 100);
            Func<double, string> s = v => v.ToString("0.#", U.INV);
            StringBuilder sb = new StringBuilder();
            sb.Append("<svg viewBox='0 0 1000 260' class='graf' xmlns='http://www.w3.org/2000/svg'>");
            foreach (int t in new[] { 30, 50, 70, 90, 110 }) { string yy = s(Y(t)); sb.Append("<line x1='40' x2='990' y1='" + yy + "' y2='" + yy + "' stroke='#e3e6ea'/><text x='4' y='" + yy + "' font-size='11' fill='#888' dy='4'>" + t + "°</text>"); }
            string prev = null;
            for (int i = 0; i < n; i++) if (a[i].Fase != prev) { string xx = s(X(i)); sb.Append("<line x1='" + xx + "' x2='" + xx + "' y1='10' y2='238' stroke='#b9c0c8' stroke-dasharray='3,3'/><text x='" + xx + "' y='254' font-size='10' fill='#666' dx='3'>" + U.H(a[i].Fase) + "</text>"); prev = a[i].Fase; }
            foreach (object[] se in new[] { new object[] { "CpuLoad", "#c9ced6", Yl, "1.2" }, new object[] { "CpuTemp", "#d9363e", Y, "2" }, new object[] { "GpuTemp", "#2f6fdb", Y, "2" } }) {
                Func<double, double> esc = (Func<double, double>)se[2];
                List<string> pts = new List<string>();
                for (int i = 0; i < n; i++) { double v = a[i].Get((string)se[0]); if (U.Ok(v)) pts.Add(s(X(i)) + "," + s(esc(v))); }
                if (pts.Count > 1) sb.Append("<polyline fill='none' stroke='" + se[1] + "' stroke-width='" + se[3] + "' points='" + string.Join(" ", pts) + "'/>");
            }
            return sb.Append("</svg>").ToString();
        }

        string HtmlPassFail() {
            StringBuilder sb = new StringBuilder();
            foreach (string k in PassFailOrdem) {
                ResultadoPF r = PassFail[k];
                string cls = r.Resultado == "PASS" ? "ok" : r.Resultado == "FAIL" ? "crit" : "aten";
                sb.AppendFormat("<div class='pf {0}'><span>{1}</span><b>{2}</b></div><div class='det' style='margin:-10px 0 16px'>{3} &middot; método: {4}</div>", cls, U.H(k.ToUpper()), r.Resultado, U.H(r.Detalhe), U.H(r.Metodo));
            }
            return sb.ToString();
        }

        // ================= relatório =================
        void GerarRelatorio() {
            Etapa("Gerando relatório");
            List<Achado> ach; lock (Achados) ach = Achados.OrderBy(x => OrdemNivel[x.Nivel]).ToList();
            int nCrit = ach.Count(x => x.Nivel == "CRITICO"), nAt = ach.Count(x => x.Nivel == "ATENCAO");
            if (nCrit > 0) { Veredito = "PROBLEMAS ENCONTRADOS: " + nCrit + " crítico(s), " + nAt + " ponto(s) de atenção"; VereditoCls = "crit"; }
            else if (nAt > 0) { Veredito = nAt + " ponto(s) de atenção - nenhum problema crítico"; VereditoCls = "aten"; }
            else { Veredito = "Nenhum problema encontrado"; VereditoCls = "ok"; }
            string dur = U.Dur((DateTime.Now - InicioGeral).TotalSeconds);
            string pc; Inv.TryGetValue("Computador", out pc); pc = pc ?? Environment.MachineName;
            string modoNome; NomesModo.TryGetValue(Modo, out modoNome);

            StringBuilder sb = new StringBuilder();
            sb.Append("<!DOCTYPE html><html lang=\"pt-BR\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>DiagPC - " + U.H(Environment.MachineName) + "</title><style>");
            sb.Append(@"body{font-family:""Segoe UI"",Roboto,Arial,sans-serif;background:#f3f5f8;color:#1d2330;margin:0;padding:24px}
.box{max-width:1080px;margin:0 auto}
h1{margin:0 0 4px;font-size:26px}h2{font-size:18px;margin:28px 0 10px;border-bottom:2px solid #dde2e8;padding-bottom:6px}
.sub{color:#5b6573;font-size:14px}
.ver{padding:16px 20px;border-radius:10px;font-size:20px;font-weight:600;margin:18px 0;color:#fff}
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
</style></head><body><div class=""box"">");
            sb.Append("<h1>Relatório DiagPC</h1><div class=\"sub\">" + U.H(pc) + " &middot; " + DateTime.Now.ToString("dd/MM/yyyy HH:mm") + " &middot; duração " + dur + " &middot; modo " + U.H(modoNome ?? Modo) + "</div>");
            sb.Append("<div class=\"ver " + VereditoCls + "\">" + U.H(Veredito) + "</div>" + HtmlPassFail());
            sb.Append("<h2>Conclusão / prováveis causas</h2><ul class=\"conc\">");
            foreach (string c in Conclusoes) sb.Append("<li>" + U.H(c) + "</li>");
            sb.Append("</ul><h2>Problemas e verificações</h2><table><tr><th style=\"width:90px\">Nível</th><th style=\"width:170px\">Área</th><th>Resultado</th></tr>");
            foreach (Achado x in ach) sb.Append("<tr><td><span class='tag " + x.Nivel + "'>" + RotuloNivel[x.Nivel] + "</span></td><td>" + U.H(x.Categoria) + "</td><td>" + U.H(x.Titulo) + (x.Detalhe != "" ? "<div class='det'>" + U.H(x.Detalhe) + "</div>" : "") + "</td></tr>");
            sb.Append("</table><h2>Etapas executadas</h2><table><tr><th>Etapa</th><th>Duração</th><th>Situação</th><th>CPU máx</th><th>CPU carga</th><th>CPU clock</th><th>GPU máx</th><th>GPU carga</th><th>Disco máx</th></tr>");
            List<Fase> fasesRel = Fases;
            if (Fases.Count(x => x.Nome.StartsWith("Uso: ")) > 0) {
                fasesRel = new List<Fase>();
                foreach (Fase f in Fases) {
                    if (!f.Nome.StartsWith("Uso: ")) { fasesRel.Add(f); continue; }
                    if (fasesRel.Any(x => x.Nome == f.Nome)) continue;
                    List<Fase> g = Fases.Where(x => x.Nome == f.Nome).ToList();
                    double seg = g.Sum(x => ((x.Fim ?? DateTime.Now) - x.Inicio).TotalSeconds);
                    fasesRel.Add(new Fase { Nome = f.Nome, Inicio = DateTime.Now.AddSeconds(-seg), Fim = DateTime.Now, Situacao = g.Count + "x", Obs = "" });
                }
            }
            foreach (Fase f in fasesRel) {
                Stats st = StatsFase(f.Nome);
                string sit = U.H(f.Situacao) + (f.Obs != "" ? "<div class='det'>" + U.H(f.Obs) + "</div>" : "");
                sb.AppendFormat("<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td><td>{4}</td><td>{5}</td><td>{6}</td><td>{7}</td><td>{8}</td></tr>", U.H(f.Nome), f.Fim.HasValue ? U.Dur((f.Fim.Value - f.Inicio).TotalSeconds) : "--", sit,
                    U.F(st.M("CpuTemp"), " °C"), U.F(st.A("CpuLoad"), "%"), U.Ok(st.A("CpuClock")) ? U.F(st.A("CpuClock") / 1000, " GHz", 2) : "--", U.F(st.M("GpuTemp"), " °C"), U.F(st.A("GpuLoad"), "%"), U.F(st.M("DiscoTemp"), " °C"));
            }
            sb.Append("</table>");
            string svg = GraficoSvg();
            if (svg != "") sb.Append("<h2>Temperaturas ao longo do teste</h2><div class='leg'><span><i style='background:#d9363e'></i>CPU °C</span><span><i style='background:#2f6fdb'></i>GPU °C</span><span><i style='background:#c9ced6'></i>Carga da CPU (%)</span></div>" + svg);
            List<Ocorrencia> ocs; lock (UsoOcorrencias) ocs = UsoOcorrencias.ToList();
            if (Modo == "Uso") {
                sb.Append("<h2>Uso simulado - ocorrências</h2>");
                if (ocs.Count == 0) sb.Append("<div class='det'>Nenhum travamento, congelamento ou erro durante o uso simulado.</div>");
                else {
                    sb.Append("<table><tr><th style='width:90px'>Hora</th><th style='width:120px'>Cena</th><th style='width:130px'>Tipo</th><th>Detalhe</th></tr>");
                    foreach (Ocorrencia o in ocs.OrderBy(x => x.Hora)) sb.Append("<tr><td>" + o.Hora.ToString("dd/MM HH:mm:ss") + "</td><td>" + U.H(o.Cena) + "</td><td><span class='tag " + (o.Critica ? "CRITICO" : "ATENCAO") + "'>" + U.H(o.Tipo) + "</span></td><td>" + U.H(o.Texto) + "</td></tr>");
                    sb.Append("</table>");
                }
            }
            sb.Append(HtmlAntesDepois());
            sb.Append("<h2>Hardware</h2><table>");
            foreach (string k in InvOrdem) sb.Append("<tr><th style='width:200px'>" + U.H(k) + "</th><td>" + U.H(Inv[k]) + "</td></tr>");
            sb.Append("<tr><th>Sensores</th><td>" + U.H(lhm != null ? "LibreHardwareMonitor " + LhmVersao : "Básicos do Windows - " + lhmErro) + "</td></tr></table>");
            if (Modulos.Count > 0) {
                sb.Append("<h2>Memória RAM</h2><table><tr><th>Slot</th><th>Tamanho</th><th>Velocidade</th><th>Fabricante</th><th>Modelo</th></tr>");
                foreach (string[] m in Modulos) sb.Append("<tr><td>" + string.Join("</td><td>", m.Select(U.H)) + "</td></tr>");
                sb.Append("</table>");
            }
            if (Discos.Count > 0) {
                sb.Append("<h2>Discos</h2><table><tr><th>Disco</th><th>Saúde</th><th>Tipo</th><th>Tamanho</th><th>Status Windows</th><th>Temp.</th><th>Horas ligado</th></tr>");
                foreach (Disco d in Discos) {
                    string sd = "--";
                    if (d.SaudePct >= 0) {
                        string cor = d.SaudePct >= 80 ? "#2e7d32" : d.SaudePct >= 50 ? "#e08a00" : "#c62828";
                        sd = "<div class='barra'><div style='width:" + d.SaudePct + "%;background:" + cor + "'></div></div><b style='color:" + cor + "'>" + d.SaudePct + "%</b> " + d.SaudeRotulo + (d.SaudeMotivo != "" ? "<div class='det'>" + U.H(d.SaudeMotivo) + "</div>" : "");
                    }
                    sb.Append("<tr><td>" + U.H(d.Rotulo) + "<div class='det'>" + U.H(d.Barramento) + "</div></td><td style='min-width:190px'>" + sd + "</td><td>" + d.Tipo + "</td><td>" + d.Tamanho + "</td><td>" + d.SaudeWin + "</td><td>" + d.Temperatura + "</td><td>" + d.Horas + "</td></tr>");
                }
                sb.Append("</table>");
            }
            if (Gpus.Count > 0) {
                sb.Append("<h2>Placa(s) de vídeo</h2><table><tr><th>Nome</th><th>Driver</th><th>Data do driver</th><th>Resolução</th></tr>");
                foreach (string[] g in Gpus) sb.Append("<tr><td>" + string.Join("</td><td>", g.Select(U.H)) + "</td></tr>");
                sb.Append("</table>");
            }
            if (EventosRel.Count > 0) {
                sb.Append("<h2>Eventos relevantes do Windows</h2><table><tr><th style=\"width:120px\">Data</th><th style=\"width:150px\">Tipo</th><th>Fonte / descrição</th></tr>");
                foreach (int i in Enumerable.Range(0, EventosRel.Count).OrderByDescending(i => EventosRel[i].Hora).Take(60)) {
                    Evento e = EventosRel[i];
                    string desc = (e.Mensagem ?? "").Trim(); if (desc.Length > 400) desc = desc.Substring(0, 400) + "...";
                    sb.Append("<tr><td>" + e.Hora.ToString("dd/MM/yyyy HH:mm") + "</td><td>" + U.H(EventosTipo[i]) + "</td><td>" + U.H(e.Fonte) + " (" + e.Id + ")<div class='det'>" + U.H(desc) + "</div></td></tr>");
                }
                sb.Append("</table>");
            }
            sb.Append("<div class='nota'>DiagPC " + Versao + " - feito por Danilo Américo. Saúde dos discos em % calculada pelo DiagPC a partir do SMART (smartmontools). Leituras a cada 2 s em amostras_sensores.csv (mesma pasta). O teste de RAM cobre a memória livre do Windows; para teste completo de todos os endereços use o extra \"RAM completa no boot\" ou MemTest86. Temperaturas via LibreHardwareMonitor.</div></div></body></html>");
            File.WriteAllText(ArqHtml, sb.ToString(), new UTF8Encoding(true));

            StringBuilder t = new StringBuilder();
            t.AppendLine("DiagPC " + Versao + " (feito por Danilo Américo) - " + pc);
            t.AppendLine("Data: " + DateTime.Now.ToString("dd/MM/yyyy HH:mm") + "  Duração: " + dur + "  Modo: " + (modoNome ?? Modo));
            t.AppendLine("RESULTADO: " + Veredito).AppendLine().AppendLine("CONCLUSÃO:");
            foreach (string c in Conclusoes) t.AppendLine(" - " + c);
            t.AppendLine();
            foreach (string k in PassFailOrdem) t.AppendLine(k.ToUpper() + ": " + PassFail[k].Resultado + " - " + PassFail[k].Detalhe);
            foreach (Achado x in ach) { t.AppendLine("[" + RotuloNivel[x.Nivel] + "] " + x.Categoria + ": " + x.Titulo); if (x.Detalhe != "") t.AppendLine("      " + x.Detalhe); }
            t.AppendLine();
            foreach (string k in InvOrdem) t.AppendLine(k + ": " + Inv[k]);
            File.WriteAllText(ArqTxt, t.ToString(), new UTF8Encoding(true));
            Log("", "Gray");
            Log("RESULTADO: " + Veredito, VereditoCls == "crit" ? "Red" : VereditoCls == "aten" ? "Yellow" : "Green");
            foreach (string c in Conclusoes) Log("-> " + c, "White");
            Log("Relatório: " + ArqHtml, "Cyan");
        }

        // ================= antes e depois =================
        static string UuidPc() { string u = U.PS(U.Wmi1("SELECT UUID FROM Win32_ComputerSystemProduct"), "UUID"); return u != "" ? u : Environment.MachineName; }
        Dictionary<string, object> ResumoAtual() {
            Amostra[] a; lock (Amostras) a = Amostras.ToArray();
            List<Amostra> est = a.Where(x => Tem(x.Fase, "Estresse|combinado|vigia|VRAM|Placa")).ToList(), rep = a.Where(x => x.Fase == "Repouso").ToList();
            Func<IEnumerable<double>, Func<IEnumerable<double>, double>, object> ag = (v, f) => { List<double> l = v.Where(U.Ok).ToList(); return l.Count > 0 ? (object)Math.Round(f(l), 1) : null; };
            Dictionary<string, object> r = new Dictionary<string, object>();
            r["Versao"] = Versao; r["Data"] = InicioGeral.ToString("yyyy-MM-ddTHH:mm:ss"); r["Uuid"] = UuidPc(); r["Pc"] = Environment.MachineName; r["Modo"] = Modo;
            r["CpuRepouso"] = ag(rep.Select(x => x.CpuTemp), Enumerable.Average);
            r["CpuCarga"] = ag(est.Select(x => x.CpuTemp), Enumerable.Max);
            r["GpuCarga"] = ag(est.Select(x => x.GpuTemp), Enumerable.Max);
            r["ClockCarga"] = ag(est.Where(x => x.CpuLoad >= 85).Select(x => x.CpuClock), Enumerable.Average);
            r["DiscoGrav"] = DiagDisk.WrittenMB > 0 ? (object)Math.Round(DiagDisk.WriteMBps) : null;
            r["DiscoLeit"] = DiagDisk.WrittenMB > 0 ? (object)Math.Round(DiagDisk.ReadMBps) : null;
            r["Disco4kL"] = resumo4k != null ? (object)resumo4k[0] : null; r["Disco4kE"] = resumo4k != null ? (object)resumo4k[1] : null;
            List<Disco> ds = Discos.Where(d => d.SaudePct >= 0).ToList(); r["SaudeDisco"] = ds.Count > 0 ? (object)ds.Min(d => d.SaudePct) : null;
            lock (Achados) { r["Criticos"] = Achados.Count(x => x.Nivel == "CRITICO"); r["Atencoes"] = Achados.Count(x => x.Nivel == "ATENCAO"); }
            r["Vram"] = VramResultado != null ? VramResultado.Resultado : null;
            r["BateriaW"] = resumoBateria != null ? (object)Math.Round(resumoBateria[0], 1) : null;
            return r;
        }
        void SalvarResumo() { File.WriteAllText(Path.Combine(PastaRel, "resumo.json"), U.JsonEscrever(ResumoAtual()), Encoding.UTF8); }
        object ResumoAnterior() {
            string uuid = UuidPc();
            try {
                foreach (DirectoryInfo d in new DirectoryInfo(Caminhos.Relatorios).GetDirectories().Where(x => x.FullName.TrimEnd('\\') != PastaRel.TrimEnd('\\')).OrderByDescending(x => x.LastWriteTime)) {
                    string f = Path.Combine(d.FullName, "resumo.json");
                    if (!File.Exists(f)) continue;
                    object j = U.JsonLer(File.ReadAllText(f));
                    if (U.JS(j, "Uuid") == uuid) return j;
                }
            } catch { }
            return null;
        }
        string HtmlAntesDepois() {
            if (!Extra("AntesDepois")) return "";
            object ant = ResumoAnterior();
            if (ant == null) return "<h2 id='antes-depois'>Antes e depois</h2><div class='det'>Primeiro teste deste computador: a próxima execução vai comparar com esta.</div>";
            Dictionary<string, object> at = ResumoAtual();
            object[][] metr = {
                new object[] { "Processador em repouso", "CpuRepouso", "°C", -1 }, new object[] { "Processador sob carga (máx.)", "CpuCarga", "°C", -1 }, new object[] { "Clock sob carga", "ClockCarga", " MHz", 1 },
                new object[] { "Placa de vídeo sob carga (máx.)", "GpuCarga", "°C", -1 }, new object[] { "SSD gravação", "DiscoGrav", " MB/s", 1 }, new object[] { "SSD leitura", "DiscoLeit", " MB/s", 1 },
                new object[] { "SSD 4K leitura", "Disco4kL", " MB/s", 1 }, new object[] { "SSD 4K escrita", "Disco4kE", " MB/s", 1 }, new object[] { "Saúde do disco", "SaudeDisco", "%", 1 },
                new object[] { "Consumo na bateria", "BateriaW", " W", -1 }, new object[] { "Problemas críticos", "Criticos", "", -1 }, new object[] { "Pontos de atenção", "Atencoes", "", -1 } };
            DateTime dAnt; DateTime.TryParseExact(U.JS(ant, "Data"), "yyyy-MM-ddTHH:mm:ss", U.INV, System.Globalization.DateTimeStyles.None, out dAnt);
            StringBuilder h = new StringBuilder("<h2 id='antes-depois'>Antes e depois</h2><table><tr><th>Medida</th><th>Antes (" + dAnt.ToString("dd/MM HH:mm") + ")</th><th>Agora</th><th>Diferença</th></tr>");
            int linhas = 0;
            foreach (object[] m in metr) {
                double va = U.JD(ant, (string)m[1]); object o; at.TryGetValue((string)m[1], out o);
                if (!U.Ok(va) || o == null) continue;
                double vn = Convert.ToDouble(o), diff = vn - va; string un = (string)m[2];
                bool igual = Math.Abs(diff) < 0.5, melhor = diff * (int)m[3] > 0;
                string cor = igual ? "#666" : melhor ? "#2e7d32" : "#c62828", seta = igual ? "=" : diff > 0 ? "▲" : "▼";
                h.AppendFormat(U.PT, "<tr><td>{0}</td><td>{1:N0}{4}</td><td>{2:N0}{4}</td><td style='color:{5};font-weight:600'>{6} {3:+#,##0;-#,##0;0}{4}</td></tr>", m[0], va, vn, diff, un, cor, seta);
                linhas++;
            }
            string vAnt = U.JS(ant, "Vram"); object vAt; at.TryGetValue("Vram", out vAt);
            if (vAnt != "" && vAt != null) { h.Append("<tr><td>Memória de vídeo</td><td>" + vAnt + "</td><td>" + vAt + "</td><td></td></tr>"); linhas++; }
            if (linhas == 0) return "<h2 id='antes-depois'>Antes e depois</h2><div class='det'>O teste anterior (" + dAnt.ToString("dd/MM HH:mm") + ", modo " + U.H(U.JS(ant, "Modo")) + ") não tem medidas em comum com este.</div>";
            return h.Append("</table>").ToString();
        }

        // ================= laudo =================
        static string DataUri(string arq) {
            if (string.IsNullOrEmpty(arq) || !File.Exists(arq)) return null;
            string ext = Path.GetExtension(arq).TrimStart('.').ToLower(); if (ext == "jpg") ext = "jpeg"; if (ext == "svg") ext = "svg+xml";
            return "data:image/" + ext + ";base64," + Convert.ToBase64String(File.ReadAllBytes(arq));
        }
        public string GerarLaudo(DadosLaudo dados) {
            Config cfg = Config.Ler();
            string logo = DataUri(cfg.Logo);
            Dictionary<string, int> ordem = new Dictionary<string, int> { { "CRITICO", 0 }, { "ATENCAO", 1 }, { "OK", 2 }, { "INFO", 3 } };
            Dictionary<string, string> rot = new Dictionary<string, string> { { "CRITICO", "Problema" }, { "ATENCAO", "Atenção" }, { "OK", "OK" }, { "INFO", "Info" } };
            Dictionary<string, string> cores = new Dictionary<string, string> { { "CRITICO", "#c62828" }, { "ATENCAO", "#b26a00" }, { "OK", "#2e7d32" }, { "INFO", "#4b6b9b" } };
            List<Achado> ach; lock (Achados) ach = Achados.ToList();
            int nC = ach.Count(x => x.Nivel == "CRITICO"), nA = ach.Count(x => x.Nivel == "ATENCAO");
            string ger = nC > 0 ? "Foram encontrados problemas que exigem reparo." : nA > 0 ? "Equipamento funcional, com pontos de atenção." : "Nenhum problema de hardware encontrado nos testes.";
            string corGer = nC > 0 ? "#c62828" : nA > 0 ? "#b26a00" : "#2e7d32";
            Func<string, string> inv = k => { string v; return Inv.TryGetValue(k, out v) ? U.H(v) : ""; };
            StringBuilder sb = new StringBuilder();
            sb.Append(@"<!DOCTYPE html><html lang=""pt-BR""><head><meta charset=""utf-8""><title>Laudo técnico</title>
<style>
@page{size:A4;margin:14mm 14mm 16mm}
body{font-family:""Segoe UI"",Arial,sans-serif;color:#1d2330;font-size:11pt;margin:0}
.top{display:flex;justify-content:space-between;align-items:center;border-bottom:3px solid #2f5fd0;padding-bottom:10px}
.top img{max-height:60px;max-width:200px}
.emp{text-align:right;font-size:10pt;color:#444;line-height:1.4}
h1{font-size:18pt;margin:16px 0 4px}h2{font-size:12.5pt;margin:18px 0 6px;color:#2f5fd0}
.grid{display:grid;grid-template-columns:1fr 1fr;gap:4px 24px;font-size:10.5pt}
.grid b{color:#555;font-weight:600}
.ger{padding:10px 14px;border-radius:8px;color:#fff;font-weight:600;margin-top:10px}
table{width:100%;border-collapse:collapse;font-size:10pt}td,th{border-bottom:1px solid #e3e6ea;padding:5px 6px;text-align:left;vertical-align:top}
th{background:#f1f3f7}
.tag{font-weight:700;font-size:9pt}
.pf{display:inline-block;padding:2px 10px;border-radius:5px;color:#fff;font-weight:700}
.ass{margin-top:46px;display:flex;justify-content:space-between;gap:40px}.ass div{flex:1;border-top:1px solid #333;padding-top:4px;text-align:center;font-size:10pt}
.rod{margin-top:20px;font-size:8.5pt;color:#888;text-align:center}
</style></head><body>");
            sb.Append("<div class=\"top\"><div>" + (logo != null ? "<img src='" + logo + "' alt='logo'>" : "<div style='font-size:16pt;font-weight:700'>" + U.H(cfg.EmpresaNome) + "</div>") + "</div>");
            sb.Append("<div class=\"emp\"><b>" + U.H(cfg.EmpresaNome) + "</b><br>" + U.H(cfg.EmpresaTelefone) + "<br>" + U.H(cfg.EmpresaEndereco) + "</div></div>");
            sb.Append("<h1>Laudo técnico de diagnóstico</h1><div class=\"grid\">");
            sb.Append("<div><b>Cliente:</b> " + U.H(dados.Cliente) + "</div><div><b>Telefone:</b> " + U.H(dados.Telefone) + "</div>");
            sb.Append("<div><b>Nº da OS:</b> " + U.H(dados.OS) + "</div><div><b>Data:</b> " + DateTime.Now.ToString("dd/MM/yyyy HH:mm") + "</div>");
            sb.Append("<div><b>Equipamento:</b> " + U.H(dados.Equipamento) + "</div><div><b>Técnico:</b> " + U.H(cfg.Tecnico) + "</div>");
            sb.Append("<div><b>Processador:</b> " + inv("Processador") + "</div><div><b>Memória:</b> " + inv("Memória RAM") + "</div>");
            sb.Append("<div><b>Vídeo:</b> " + inv("Placa(s) de vídeo") + "</div><div><b>Sistema:</b> " + inv("Windows") + "</div></div>");
            sb.Append("<div class=\"ger\" style=\"background:" + corGer + "\">Resultado geral: " + U.H(ger) + "</div>");
            if (PassFailOrdem.Count > 0) {
                sb.Append("<h2>Testes com resultado PASS/FAIL</h2><table><tr><th>Teste</th><th>Resultado</th><th>Detalhe</th></tr>");
                foreach (string k in PassFailOrdem) { ResultadoPF r = PassFail[k]; string c = r.Resultado == "PASS" ? "#2e7d32" : r.Resultado == "FAIL" ? "#c62828" : "#b26a00"; sb.Append("<tr><td>" + U.H(k) + "</td><td><span class='pf' style='background:" + c + "'>" + r.Resultado + "</span></td><td>" + U.H(r.Detalhe) + "</td></tr>"); }
                sb.Append("</table>");
            }
            sb.Append("<h2>Resultados dos testes</h2><table><tr><th style=\"width:80px\">Situação</th><th style=\"width:130px\">Área</th><th>Resultado</th></tr>");
            foreach (Achado x in ach.Where(x => x.Nivel != "INFO" && x.Categoria != "Execução").OrderBy(x => ordem[x.Nivel]))
                sb.Append("<tr><td class='tag' style='color:" + cores[x.Nivel] + "'>" + rot[x.Nivel] + "</td><td>" + U.H(x.Categoria) + "</td><td>" + U.H(x.Titulo) + "</td></tr>");
            sb.Append("</table>");
            List<Disco> disc = Discos.Where(d => d.SaudePct >= 0).ToList();
            if (disc.Count > 0) {
                sb.Append("<h2>Armazenamento</h2><table><tr><th>Disco</th><th>Saúde</th><th>Tipo</th><th>Tamanho</th></tr>");
                foreach (Disco d in disc) sb.Append("<tr><td>" + U.H(d.Rotulo) + "</td><td>" + d.SaudePct + "% (" + d.SaudeRotulo + ")</td><td>" + d.Tipo + "</td><td>" + d.Tamanho + "</td></tr>");
                sb.Append("</table>");
            }
            sb.Append("<h2>Diagnóstico e recomendações</h2><ul>");
            foreach (string c in Conclusoes) sb.Append("<li>" + U.H(c) + "</li>");
            sb.Append("</ul>");
            if (dados.Obs != "") sb.Append("<h2>Observações do técnico</h2><div style='white-space:pre-line'>" + U.H(dados.Obs) + "</div>");
            sb.Append("<div class='ass'><div>" + U.H(cfg.Tecnico) + "<br>Técnico responsável</div><div>" + U.H(dados.Cliente) + "<br>Cliente</div></div>");
            sb.Append("<div class='rod'>Gerado pelo DiagPC " + Versao + " em " + DateTime.Now.ToString("dd/MM/yyyy HH:mm") + " · testes de hardware automatizados (temperaturas, memória, disco, vídeo e registros do Windows).</div></body></html>");
            string html = Path.Combine(PastaRel, "laudo.html");
            File.WriteAllText(html, sb.ToString(), new UTF8Encoding(true));
            string nomeCli = Regex.Replace(Regex.Replace(dados.Cliente, @"[^\w\- ]", "").Trim(), @"\s+", "_");
            string pdf = Path.Combine(PastaRel, "Laudo_" + nomeCli + "_" + DateTime.Now.ToString("yyyy-MM-dd") + ".pdf");
            string nav = U.Navegador();
            if (nav != null) {
                string perfil = Path.Combine(Path.GetTempPath(), "diagpc_pdf");
                string url = "file:///" + html.Replace('\\', '/');
                try {
                    Process p = Process.Start(new ProcessStartInfo(nav, "--headless=new --disable-gpu --no-pdf-header-footer --print-to-pdf-no-header --user-data-dir=\"" + perfil + "\" --print-to-pdf=\"" + pdf + "\" \"" + url + "\"") { UseShellExecute = false, CreateNoWindow = true });
                    p.WaitForExit(40000);
                } catch { }
            }
            return File.Exists(pdf) ? pdf : html;
        }
    }
}
