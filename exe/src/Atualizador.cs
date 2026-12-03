using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Security.Cryptography;
using System.Text;

namespace DiagPCApp {

    // Verifica no GitHub se há versão nova do DiagPC.exe e faz a troca do arquivo.
    // exe/versao.json no repositório: {"versao":"1.0","sha256":"...","tamanho":123,"notas":"..."}
    public class InfoAtualizacao { public string Versao, Sha256, Notas, Commit; public long Tamanho; }

    public static class Atualizador {
        const string Repo = "theamerico-hub/Diagpc";

        static WebClient Cliente(string accept) {
            WebClient w = new WebClient();
            w.Headers[HttpRequestHeader.UserAgent] = "DiagPC/" + Motor.Versao;
            if (accept != null) w.Headers[HttpRequestHeader.Accept] = accept;
            w.Encoding = Encoding.UTF8;
            return w;
        }

        public static int Comparar(string a, string b) {
            Func<string, Version> v = s => {
                string n = System.Text.RegularExpressions.Regex.Match(s ?? "", @"\d+(\.\d+){0,3}").Value;
                Version r; if (!n.Contains(".")) n += ".0";
                return Version.TryParse(n, out r) ? r : new Version(0, 0);
            };
            return v(a).CompareTo(v(b));
        }

        // Retorna a versão publicada se for mais nova que a atual; null se não houver (ou sem internet).
        public static InfoAtualizacao Verificar() {
            try {
                string sha;
                using (WebClient w = Cliente("application/vnd.github.sha")) sha = w.DownloadString("https://api.github.com/repos/" + Repo + "/commits/main").Trim();
                if (sha.Length < 7 || sha.Length > 64) return null;
                string json;
                using (WebClient w = Cliente(null)) json = w.DownloadString("https://raw.githubusercontent.com/" + Repo + "/" + sha + "/exe/versao.json");
                object j = U.JsonLer(json);
                InfoAtualizacao i = new InfoAtualizacao { Versao = U.JS(j, "versao"), Sha256 = U.JS(j, "sha256").ToLowerInvariant(), Notas = U.JS(j, "notas"), Tamanho = (long)U.JD(j, "tamanho"), Commit = sha };
                Program.Registrar("atualização: publicada " + i.Versao + ", atual " + Motor.Versao);
                return i.Versao != "" && Comparar(i.Versao, Motor.Versao) > 0 ? i : null;
            } catch (Exception ex) { Program.Registrar("atualização: não verificada (" + ex.Message + ")"); return null; }
        }

        // Baixa, confere o SHA-256 e agenda a troca do .exe ao fechar. Retorna mensagem de erro ou null se deu certo.
        public static string Instalar(InfoAtualizacao i) {
            string atual = Process.GetCurrentProcess().MainModule.FileName;
            string pasta = Path.GetDirectoryName(atual);
            string novo = Path.Combine(pasta, "DiagPC.novo.exe");
            try {
                using (WebClient w = Cliente(null)) w.DownloadFile("https://raw.githubusercontent.com/" + Repo + "/" + i.Commit + "/exe/DiagPC.exe", novo);
            } catch (Exception ex) { return "Não foi possível baixar a nova versão: " + ex.Message; }
            string hash;
            using (SHA256 h = SHA256.Create()) using (FileStream f = File.OpenRead(novo)) hash = BitConverter.ToString(h.ComputeHash(f)).Replace("-", "").ToLowerInvariant();
            if (i.Sha256 != "" && hash != i.Sha256) { try { File.Delete(novo); } catch { } return "O arquivo baixado não confere (download corrompido). Tente de novo mais tarde."; }
            string cmd = Path.Combine(Path.GetTempPath(), "diagpc_atualizar.cmd");
            int pid = Process.GetCurrentProcess().Id;
            File.WriteAllText(cmd,
                "@echo off\r\n" +
                ":espera\r\n" +
                "tasklist /FI \"PID eq " + pid + "\" | find \"" + pid + "\" >nul && (timeout /t 1 /nobreak >nul & goto espera)\r\n" +
                "move /y \"" + novo + "\" \"" + atual + "\" >nul\r\n" +
                "start \"\" \"" + atual + "\"\r\n" +
                "del \"%~f0\"\r\n", Encoding.Default);
            Process.Start(new ProcessStartInfo("cmd.exe", "/c \"" + cmd + "\"") { UseShellExecute = false, CreateNoWindow = true, WindowStyle = ProcessWindowStyle.Hidden });
            return null;
        }
    }
}
