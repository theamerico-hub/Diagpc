using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Management;
using System.Net;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;

namespace DiagPCApp {

    public static class U {
        public static readonly CultureInfo PT = new CultureInfo("pt-BR");
        public static readonly CultureInfo INV = CultureInfo.InvariantCulture;
        public const double NaN = double.NaN;

        public static bool Ok(double v) { return !double.IsNaN(v); }
        public static double Max(double a, double b) { if (double.IsNaN(a)) return b; if (double.IsNaN(b)) return a; return Math.Max(a, b); }
        public static string F(double v, string un = "", int d = 0) { return double.IsNaN(v) ? "--" : v.ToString("N" + d, PT) + un; }
        public static string N(double v, int d = 0) { return double.IsNaN(v) ? "--" : v.ToString("N" + d, PT); }
        public static string Dur(double seg) {
            TimeSpan ts = TimeSpan.FromSeconds(Math.Max(0, seg));
            if (ts.TotalHours >= 1) return string.Format("{0}h{1:00}m", (int)Math.Floor(ts.TotalHours), ts.Minutes);
            return string.Format("{0:00}:{1:00}", (int)Math.Floor(ts.TotalMinutes), ts.Seconds);
        }
        public static string H(string s) { return WebUtility.HtmlEncode(s ?? ""); }
        public static string Fmt(string f, params object[] a) { return string.Format(PT, f, a); }

        // ---------- JSON ----------
        public static JavaScriptSerializer Js() { JavaScriptSerializer j = new JavaScriptSerializer(); j.MaxJsonLength = int.MaxValue; return j; }
        public static object JsonLer(string s) { try { return Js().DeserializeObject(s); } catch { return null; } }
        public static string JsonEscrever(object o) { return Js().Serialize(o); }
        public static object J(object o, params string[] path) {
            foreach (string p in path) {
                IDictionary<string, object> d = o as IDictionary<string, object>;
                if (d == null || !d.ContainsKey(p)) return null;
                o = d[p];
            }
            return o;
        }
        public static double JD(object o, params string[] path) {
            object v = J(o, path);
            if (v == null) return NaN;
            try { return Convert.ToDouble(v, INV); } catch { return NaN; }
        }
        public static string JS(object o, params string[] path) { object v = J(o, path); return v == null ? "" : Convert.ToString(v, INV); }
        public static List<object> JA(object o, params string[] path) {
            List<object> l = new List<object>();
            IEnumerable e = J(o, path) as IEnumerable;
            if (e == null || J(o, path) is string) return l;
            foreach (object x in e) l.Add(x);
            return l;
        }

        // ---------- WMI ----------
        public static List<ManagementBaseObject> Wmi(string consulta, string ns = @"root\cimv2") {
            List<ManagementBaseObject> l = new List<ManagementBaseObject>();
            try {
                using (ManagementObjectSearcher s = new ManagementObjectSearcher(ns, consulta)) {
                    s.Options.Timeout = TimeSpan.FromSeconds(20);
                    foreach (ManagementBaseObject o in s.Get()) l.Add(o);
                }
            } catch { }
            return l;
        }
        public static ManagementBaseObject Wmi1(string consulta, string ns = @"root\cimv2") { List<ManagementBaseObject> l = Wmi(consulta, ns); return l.Count > 0 ? l[0] : null; }
        public static object P(ManagementBaseObject o, string n) { if (o == null) return null; try { return o[n]; } catch { return null; } }
        public static string PS(ManagementBaseObject o, string n) { object v = P(o, n); return v == null ? "" : Convert.ToString(v, INV).Trim(); }
        public static double PD(ManagementBaseObject o, string n) { object v = P(o, n); if (v == null) return NaN; try { return Convert.ToDouble(v, INV); } catch { return NaN; } }
        public static DateTime? WmiData(object v) {
            if (v == null) return null;
            try { return ManagementDateTimeConverter.ToDateTime(Convert.ToString(v)); } catch { return null; }
        }

        // ---------- Processos ----------
        public static string Rodar(string exe, string args, int timeoutMs, out int codigo) {
            codigo = -1;
            try {
                ProcessStartInfo psi = new ProcessStartInfo(exe, args);
                psi.UseShellExecute = false; psi.CreateNoWindow = true;
                psi.RedirectStandardOutput = true; psi.RedirectStandardError = true;
                psi.StandardOutputEncoding = Encoding.UTF8;
                using (Process p = Process.Start(psi)) {
                    StringBuilder sb = new StringBuilder();
                    p.OutputDataReceived += (s, e) => { if (e.Data != null) lock (sb) sb.AppendLine(e.Data); };
                    p.ErrorDataReceived += (s, e) => { if (e.Data != null) lock (sb) sb.AppendLine(e.Data); };
                    p.BeginOutputReadLine(); p.BeginErrorReadLine();
                    if (!p.WaitForExit(timeoutMs)) { try { p.Kill(); } catch { } }
                    p.WaitForExit(2000);
                    codigo = p.HasExited ? p.ExitCode : -1;
                    lock (sb) return sb.ToString();
                }
            } catch (Exception ex) { return ex.Message; }
        }
        public static void Abrir(string alvo) { try { Process.Start(new ProcessStartInfo(alvo) { UseShellExecute = true }); } catch { } }

        public static bool Baixar(string url, string destino) {
            try {
                ServicePointManager.SecurityProtocol |= (SecurityProtocolType)3072;
                using (WebClient wc = new WebClient()) {
                    wc.Headers.Add("User-Agent", "DiagPC");
                    string tmp = destino + ".baixando";
                    wc.DownloadFile(url, tmp);
                    if (File.Exists(destino)) File.Delete(destino);
                    File.Move(tmp, destino);
                }
                return true;
            } catch { return false; }
        }

        public static string Navegador() {
            string pf86 = Environment.GetEnvironmentVariable("ProgramFiles(x86)") ?? "";
            string pf = Environment.GetEnvironmentVariable("ProgramFiles") ?? "";
            string la = Environment.GetEnvironmentVariable("LOCALAPPDATA") ?? "";
            string[] c = {
                Path.Combine(pf86, @"Microsoft\Edge\Application\msedge.exe"), Path.Combine(pf, @"Microsoft\Edge\Application\msedge.exe"),
                Path.Combine(pf, @"Google\Chrome\Application\chrome.exe"), Path.Combine(pf86, @"Google\Chrome\Application\chrome.exe"),
                Path.Combine(la, @"Google\Chrome\Application\chrome.exe")
            };
            foreach (string x in c) if (File.Exists(x)) return x;
            return null;
        }

        public static string Recurso(string nome) {
            Assembly a = Assembly.GetExecutingAssembly();
            using (Stream s = a.GetManifestResourceStream(nome)) {
                if (s == null) return null;
                using (StreamReader r = new StreamReader(s, Encoding.UTF8)) return r.ReadToEnd();
            }
        }
        public static bool ExtrairRecurso(string nome, string destino) {
            try {
                Assembly a = Assembly.GetExecutingAssembly();
                using (Stream s = a.GetManifestResourceStream(nome)) {
                    if (s == null) return false;
                    if (File.Exists(destino) && new FileInfo(destino).Length == s.Length) return true;
                    Directory.CreateDirectory(Path.GetDirectoryName(destino));
                    using (FileStream f = File.Create(destino)) s.CopyTo(f);
                }
                return true;
            } catch { return File.Exists(destino); }
        }

        public static string SoAlfaNum(string s) { return Regex.Replace(s ?? "", "[^0-9A-Za-z]", "").ToUpperInvariant(); }
    }

    // Leitura dos logs do Windows usando o leitor do próprio .NET Framework (carregado em tempo de execução)
    public class Evento {
        public DateTime Hora; public int Id; public string Fonte = ""; public int Nivel; public long RecordId;
        public string Mensagem = ""; public List<string> Props = new List<string>();
        public string Prop(int i) { return i < Props.Count ? Props[i] : ""; }
    }

    public static class Eventos {
        static Type _tQuery, _tReader, _tPath;
        static bool _ok;
        static void Iniciar() {
            if (_tQuery != null || _ok) return;
            _ok = true;
            try {
                Assembly core = Assembly.Load("System.Core, Version=4.0.0.0, Culture=neutral, PublicKeyToken=b77a5c561934e089");
                _tQuery = core.GetType("System.Diagnostics.Eventing.Reader.EventLogQuery");
                _tReader = core.GetType("System.Diagnostics.Eventing.Reader.EventLogReader");
                _tPath = core.GetType("System.Diagnostics.Eventing.Reader.PathType");
            } catch { _tQuery = null; }
        }

        public static List<Evento> Ler(string log, string provedor, int[] ids, DateTime desde, int max = 500) {
            List<Evento> l = new List<Evento>();
            Iniciar();
            if (_tQuery == null) return l;
            StringBuilder q = new StringBuilder("*[System[");
            List<string> partes = new List<string>();
            if (!string.IsNullOrEmpty(provedor)) partes.Add("Provider[@Name='" + provedor + "']");
            if (ids != null && ids.Length > 0) partes.Add("(" + string.Join(" or ", ids.Select(i => "EventID=" + i)) + ")");
            partes.Add("TimeCreated[@SystemTime>='" + desde.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.000Z", U.INV) + "']");
            q.Append(string.Join(" and ", partes)).Append("]]");
            try {
                object pathLog = Enum.Parse(_tPath, "LogName");
                dynamic query = Activator.CreateInstance(_tQuery, log, pathLog, q.ToString());
                query.ReverseDirection = true;
                using (dynamic reader = Activator.CreateInstance(_tReader, query)) {
                    for (int n = 0; n < max; n++) {
                        dynamic r = reader.ReadEvent();
                        if (r == null) break;
                        try {
                            Evento e = new Evento();
                            e.Id = (int)r.Id;
                            DateTime? tc = r.TimeCreated; e.Hora = tc.HasValue ? tc.Value : DateTime.MinValue;
                            e.Fonte = (string)r.ProviderName ?? "";
                            byte? lv = r.Level; e.Nivel = lv.HasValue ? lv.Value : 4;
                            long? rid = r.RecordId; e.RecordId = rid.HasValue ? rid.Value : 0;
                            try { e.Mensagem = (string)r.FormatDescription() ?? ""; } catch { e.Mensagem = ""; }
                            try { foreach (dynamic p in r.Properties) e.Props.Add(Convert.ToString((object)p.Value, U.INV)); } catch { }
                            if (string.IsNullOrEmpty(e.Mensagem)) e.Mensagem = string.Join(" ", e.Props);
                            l.Add(e);
                        } finally { try { r.Dispose(); } catch { } }
                    }
                }
            } catch { }
            return l;
        }
    }
}
