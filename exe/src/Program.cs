using System;
using System.Diagnostics;
using System.Security.Principal;
using System.Threading;
using System.Windows.Forms;

namespace DiagPCApp {
    static class Program {
        [STAThread]
        static void Main(string[] args) {
            bool admin;
            using (WindowsIdentity id = WindowsIdentity.GetCurrent()) admin = new WindowsPrincipal(id).IsInRole(WindowsBuiltInRole.Administrator);
            if (!admin) {
                try { Process.Start(new ProcessStartInfo(Application.ExecutablePath, string.Join(" ", args)) { UseShellExecute = true, Verb = "runas" }); }
                catch { MessageBox.Show("O DiagPC precisa rodar como administrador para ler sensores, SMART e logs do Windows.", "DiagPC", MessageBoxButtons.OK, MessageBoxIcon.Warning); }
                return;
            }
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
            Application.ThreadException += (s, e) => MessageBox.Show("Erro inesperado: " + e.Exception.Message, "DiagPC", MessageBoxButtons.OK, MessageBoxIcon.Error);
            System.Net.ServicePointManager.SecurityProtocol |= (System.Net.SecurityProtocolType)3072;
            Caminhos.Iniciar();
            Application.Run(new MainForm());
        }
    }
}
