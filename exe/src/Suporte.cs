using System;
using System.IO;
using System.Net;
using System.Reflection;
using System.Text;

namespace DiagPCApp {

    // Envio do pacote de suporte para o Telegram do Danilo (bot próprio do DiagPC).
    // O token e o chat ficam no recurso "suporte.cfg", gerado pelo build.sh a partir de exe/telegram.cfg
    // (arquivo fora do Git). Sem ele, o DiagPC só salva o .zip na Área de Trabalho.
    public static class Suporte {
        static string token, chat;
        static bool lido;
        static readonly byte[] Chave = Encoding.ASCII.GetBytes("DiagPC-Danilo-Americo");

        public static string Ofuscar(string s) {
            byte[] b = Encoding.UTF8.GetBytes(s);
            for (int i = 0; i < b.Length; i++) b[i] ^= Chave[i % Chave.Length];
            return Convert.ToBase64String(b);
        }
        static string Revelar(string s) {
            byte[] b = Convert.FromBase64String(s.Trim());
            for (int i = 0; i < b.Length; i++) b[i] ^= Chave[i % Chave.Length];
            return Encoding.UTF8.GetString(b);
        }
        static void Ler() {
            if (lido) return;
            lido = true;
            try {
                string c = U.Recurso("suporte.cfg");
                if (string.IsNullOrEmpty(c)) return;
                string[] l = Revelar(c).Split('\n');
                if (l.Length >= 2) { token = l[0].Trim(); chat = l[1].Trim(); }
            } catch { }
        }
        public static bool Disponivel { get { Ler(); return !string.IsNullOrEmpty(token) && !string.IsNullOrEmpty(chat); } }

        // Envia o arquivo. Retorna null se deu certo, ou a mensagem de erro.
        public static string Enviar(string arquivo, string legenda) {
            if (!Disponivel) return "envio automático não configurado nesta cópia do DiagPC";
            try {
                string limite = "----DiagPC" + DateTime.Now.Ticks.ToString("x");
                HttpWebRequest r = (HttpWebRequest)WebRequest.Create("https://api.telegram.org/bot" + token + "/sendDocument");
                r.Method = "POST"; r.Timeout = 120000; r.ReadWriteTimeout = 120000;
                r.ContentType = "multipart/form-data; boundary=" + limite;
                r.UserAgent = "DiagPC/" + Motor.Versao;
                if (legenda.Length > 1000) legenda = legenda.Substring(0, 1000) + "...";
                using (Stream s = r.GetRequestStream()) {
                    Action<string> esc = t => { byte[] b = Encoding.UTF8.GetBytes(t); s.Write(b, 0, b.Length); };
                    esc("--" + limite + "\r\nContent-Disposition: form-data; name=\"chat_id\"\r\n\r\n" + chat + "\r\n");
                    esc("--" + limite + "\r\nContent-Disposition: form-data; name=\"caption\"\r\n\r\n" + legenda + "\r\n");
                    esc("--" + limite + "\r\nContent-Disposition: form-data; name=\"document\"; filename=\"" + Path.GetFileName(arquivo) + "\"\r\nContent-Type: application/zip\r\n\r\n");
                    using (FileStream f = File.OpenRead(arquivo)) f.CopyTo(s);
                    esc("\r\n--" + limite + "--\r\n");
                }
                using (HttpWebResponse resp = (HttpWebResponse)r.GetResponse())
                using (StreamReader sr = new StreamReader(resp.GetResponseStream())) {
                    string txt = sr.ReadToEnd();
                    return txt.Contains("\"ok\":true") ? null : "resposta inesperada do Telegram";
                }
            } catch (WebException ex) {
                string det = ex.Message;
                try { if (ex.Response != null) using (StreamReader sr = new StreamReader(ex.Response.GetResponseStream())) det += " " + sr.ReadToEnd(); } catch { }
                Program.Registrar("suporte: falha no envio: " + det);
                return "sem conexão com o servidor de suporte (" + ex.Message + ")";
            } catch (Exception ex) { return ex.Message; }
        }
    }
}
