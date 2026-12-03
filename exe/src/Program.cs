using System;
using System.Diagnostics;
using System.IO;
using System.Security.Principal;
using System.Threading;
using System.Windows.Forms;

namespace DiagPCApp {
    static class Program {
        public static string ArqLog;

        public static void Registrar(string t) {
            try { File.AppendAllText(ArqLog, DateTime.Now.ToString("HH:mm:ss.fff") + "  " + t + "\r\n"); } catch { }
        }
        static void Erro(Exception ex, string onde) {
            Registrar("ERRO (" + onde + "): " + ex);
            try { MessageBox.Show("O DiagPC encontrou um erro e não pôde continuar (" + onde + "):\n\n" + ex.GetType().Name + ": " + ex.Message + "\n\nDetalhes salvos em:\n" + ArqLog, "DiagPC - erro", MessageBoxButtons.OK, MessageBoxIcon.Error); } catch { }
        }

        [STAThread]
        static void Main(string[] args) {
            ArqLog = Path.Combine(Path.GetTempPath(), "DiagPC-inicio.log");
            try { File.WriteAllText(ArqLog, ""); } catch { }
            AppDomain.CurrentDomain.UnhandledException += (s, e) => Erro(e.ExceptionObject as Exception ?? new Exception("" + e.ExceptionObject), "geral");
            try {
                Registrar("DiagPC " + Motor.Versao + " iniciando: " + Application.ExecutablePath + " | .NET " + Environment.Version + " | " + Environment.OSVersion + " | 64 bits: " + Environment.Is64BitProcess);
                bool admin;
                using (WindowsIdentity id = WindowsIdentity.GetCurrent()) admin = new WindowsPrincipal(id).IsInRole(WindowsBuiltInRole.Administrator);
                Registrar("administrador: " + admin);
                if (!admin && Array.IndexOf(args, "--elevado") < 0) {
                    try { Process.Start(new ProcessStartInfo(Application.ExecutablePath, "--elevado") { UseShellExecute = true, Verb = "runas" }); }
                    catch { MessageBox.Show("O DiagPC precisa rodar como administrador para ler sensores, SMART e logs do Windows.", "DiagPC", MessageBoxButtons.OK, MessageBoxIcon.Warning); }
                    return;
                }
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
                Application.ThreadException += (s, e) => { Registrar("ERRO (interface): " + e.Exception); MessageBox.Show("Erro inesperado: " + e.Exception.Message, "DiagPC", MessageBoxButtons.OK, MessageBoxIcon.Error); };
                System.Net.ServicePointManager.SecurityProtocol |= (System.Net.SecurityProtocolType)3072;
                Caminhos.Iniciar();
                Registrar("pastas: " + Caminhos.Relatorios + " | " + Caminhos.Ferramentas);
                MainForm f = new MainForm();
                Registrar("janela criada");
                Application.Run(f);
                Registrar("janela fechada");
            } catch (Exception ex) { Erro(ex, "inicialização"); }
        }
    }
}
