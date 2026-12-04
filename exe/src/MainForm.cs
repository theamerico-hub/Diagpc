using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows.Forms;

namespace DiagPCApp {

    public class MainForm : Form, IUi {
        Motor motor;
        Thread trabalho;
        volatile bool rodando;
        bool fecharAoTerminar, atualizando, temResultado;
        string ultimoModo, ultimoGpu;

        Font fLog = new Font("Consolas", 9.25f), fLogNeg = new Font("Consolas", 9.25f, FontStyle.Bold), fTag = new Font("Consolas", 8.75f, FontStyle.Bold), fAchado = new Font("Segoe UI", 9.75f);
        Dictionary<string, ItemMenu> menu = new Dictionary<string, ItemMenu>();
        Selo selo; Label topo, titulo, sub; FlowLayoutPanel cabBotoes, tl; Botao b1, b2, b3, tabA, tabL;
        Medidor mCpu, mGpu, mRam, m4; Etapas etapas; Grafico graf; RichTextBox rtAchados, rtLog; TabelaSensores sens;
        TableLayoutPanel vMon, vSet; FlowLayoutPanel pGpu;
        List<Opcao> modos = new List<Opcao>(), subGpu = new List<Opcao>();
        Marca ckRam, ckCpu, ckVram, ckGpu, ckDisco; Dictionary<string, Marca> extras = new Dictionary<string, Marca>();
        NumericUpDown nMin, nDias;

        public MainForm() {
            Program.Registrar("criando motor");
            motor = new Motor(this);
            motor.TemBateria = U.Wmi1("SELECT BatteryStatus FROM Win32_Battery") != null;
            motor.RamTotalGB = Math.Round(U.PD(U.Wmi1("SELECT TotalPhysicalMemory FROM Win32_ComputerSystem"), "TotalPhysicalMemory") / 1073741824.0);
            Program.Registrar("montando janela");
            Montar();
        }

        static Label Lbl(string texto, int x, int y, int w, int h, float tam = 9.5f, FontStyle est = FontStyle.Regular, Color? cor = null, string fonte = "Segoe UI") {
            return new Label { Text = texto, Location = new Point(x, y), Size = new Size(w, h), Font = new Font(fonte, tam, est), ForeColor = cor ?? DT.Texto, BackColor = Color.Transparent };
        }
        static TextBox Caixa(int x, int y, int w, string valor = "", bool multi = false) {
            TextBox t = new TextBox { Location = new Point(x, y), Width = w, BackColor = Color.FromArgb(28, 32, 41), ForeColor = DT.Texto, BorderStyle = BorderStyle.FixedSingle, Font = new Font("Segoe UI", 10f), Text = valor };
            if (multi) { t.Multiline = true; t.Height = 90; t.ScrollBars = ScrollBars.Vertical; }
            return t;
        }
        static Form Dialogo(string tit, int w, int h) {
            return new Form { Text = tit, ClientSize = new Size(w, h), StartPosition = FormStartPosition.CenterParent, FormBorderStyle = FormBorderStyle.FixedDialog, MaximizeBox = false, MinimizeBox = false, BackColor = DT.Lateral, ForeColor = DT.Texto, Font = new Font("Segoe UI", 9.5f), ShowInTaskbar = false };
        }
        static RowStyle RS(SizeType t, float v) { return new RowStyle(t, v); }
        static ColumnStyle CS(SizeType t, float v) { return new ColumnStyle(t, v); }

        void Montar() {
            Rectangle wa = Screen.PrimaryScreen.WorkingArea;
            Text = "DiagPC v" + Motor.Versao + " - feito por Danilo Américo";
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }
            ClientSize = new Size(Math.Min(1140, wa.Width - 40), Math.Min(750, wa.Height - 50));
            MinimumSize = new Size(1000, 640);
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = DT.Fundo; ForeColor = DT.Texto; Font = new Font("Segoe UI", 9.5f);
            DoubleBuffered = true;

            TableLayoutPanel raiz = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1, BackColor = DT.Fundo, Margin = new Padding(0), Padding = new Padding(0) };
            raiz.ColumnStyles.Add(CS(SizeType.Absolute, 204)); raiz.ColumnStyles.Add(CS(SizeType.Percent, 100)); raiz.RowStyles.Add(RS(SizeType.Percent, 100));
            Controls.Add(raiz);

            // ---- barra lateral ----
            TableLayoutPanel lat = new TableLayoutPanel { Dock = DockStyle.Fill, BackColor = DT.Lateral, Margin = new Padding(0), Padding = new Padding(12, 10, 12, 12), ColumnCount = 1, RowCount = 3 };
            lat.RowStyles.Add(RS(SizeType.Absolute, 74)); lat.RowStyles.Add(RS(SizeType.Percent, 100)); lat.RowStyles.Add(RS(SizeType.Absolute, 92));
            lat.Controls.Add(new Logo { Dock = DockStyle.Fill, Versao = Motor.Versao }, 0, 0);
            FlowLayoutPanel nav = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false, BackColor = DT.Lateral, Margin = new Padding(0) };
            string[][] itens = { new[] { "mon", "Monitor e testes", "" }, new[] { "res", "Resultados", "" }, new[] { "laudo", "Laudo PDF", "" }, new[] { "ad", "Antes e depois", "" }, new[] { "log", "Log completo", "" }, new[] { "cfg", "Configurações", "" }, new[] { "sup", "Enviar log", "\uE724" }, new[] { "ajuda", "Ajuda", "\uE897" } };
            foreach (string[] it in itens) {
                ItemMenu b = new ItemMenu { Text = it[1], Icone = it[2], Width = 178, Margin = new Padding(0, 0, 0, 3), Tag = it[0], Selecionado = it[0] == "mon" };
                nav.Controls.Add(b); menu[it[0]] = b;
            }
            lat.Controls.Add(nav, 0, 1);
            Cartao info = new Cartao { Dock = DockStyle.Fill, Preenchimento = Color.FromArgb(29, 33, 41), BackColor = DT.Lateral, Margin = new Padding(0) };
            string os = U.PS(U.Wmi1("SELECT Caption FROM Win32_OperatingSystem"), "Caption").Replace("Microsoft ", "");
            info.Controls.Add(Lbl(Environment.MachineName + "\n" + (motor.TemBateria ? "Notebook" : "Desktop") + " · " + os, 12, 10, 160, 40, 8.75f, FontStyle.Regular, DT.Suave));
            info.Controls.Add(Lbl("versão " + Motor.Versao, 12, 54, 160, 20, 9f, FontStyle.Bold, DT.Destaque));
            lat.Controls.Add(info, 0, 2);
            raiz.Controls.Add(lat, 0, 0);

            // ---- área principal ----
            TableLayoutPanel main = new TableLayoutPanel { Dock = DockStyle.Fill, BackColor = DT.Fundo, Margin = new Padding(0), Padding = new Padding(20, 14, 20, 16), ColumnCount = 1, RowCount = 4 };
            main.RowStyles.Add(RS(SizeType.Absolute, 66)); main.RowStyles.Add(RS(SizeType.Absolute, 104)); main.RowStyles.Add(RS(SizeType.Absolute, 42)); main.RowStyles.Add(RS(SizeType.Percent, 100));
            raiz.Controls.Add(main, 1, 0);

            Panel cab = new Panel { Dock = DockStyle.Fill, Margin = new Padding(0), BackColor = DT.Fundo };
            selo = new Selo { Location = new Point(0, 2), BackColor = DT.Fundo };
            topo = Lbl("NOVO TESTE", 120, 4, 520, 20, 9f, FontStyle.Bold, DT.Suave);
            selo.Resize += (s, e) => topo.Left = selo.Right + 10;
            tl = new FlowLayoutPanel { Location = new Point(0, 28), Size = new Size(700, 36), WrapContents = false, BackColor = DT.Fundo, Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right };
            titulo = Lbl("", 0, 0, 10, 30, 15f, FontStyle.Regular, DT.Texto, "Segoe UI Semibold"); titulo.AutoSize = true; titulo.Margin = new Padding(0);
            sub = Lbl("", 0, 0, 10, 24, 9.5f, FontStyle.Regular, DT.Suave, "Consolas"); sub.AutoSize = true; sub.Margin = new Padding(10, 9, 0, 0);
            tl.Controls.Add(titulo); tl.Controls.Add(sub);
            cabBotoes = new FlowLayoutPanel { FlowDirection = FlowDirection.RightToLeft, Dock = DockStyle.Right, Width = 470, BackColor = DT.Fundo, Padding = new Padding(0, 12, 0, 0) };
            b1 = NovoBotao(); b2 = NovoBotao(); b3 = NovoBotao();
            cab.Controls.Add(cabBotoes); cab.Controls.Add(selo); cab.Controls.Add(topo); cab.Controls.Add(tl);
            cab.Resize += (s, e) => tl.Width = Math.Max(200, cab.Width - cabBotoes.Width - 10);
            main.Controls.Add(cab, 0, 0);

            TableLayoutPanel tm = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 4, RowCount = 1, Margin = new Padding(0), BackColor = DT.Fundo };
            for (int i = 0; i < 4; i++) tm.ColumnStyles.Add(CS(SizeType.Percent, 25));
            string[] tit = { "Processador", "Placa de vídeo", "Memória", "Fonte +12V" };
            Medidor[] ms = new Medidor[4];
            for (int i = 0; i < 4; i++) { ms[i] = new Medidor { Titulo = tit[i], Dock = DockStyle.Fill, Margin = new Padding(0, 4, i < 3 ? 12 : 0, 4) }; tm.Controls.Add(ms[i], i, 0); }
            mCpu = ms[0]; mGpu = ms[1]; mRam = ms[2]; m4 = ms[3];
            main.Controls.Add(tm, 0, 1);

            etapas = new Etapas { Dock = DockStyle.Fill, Margin = new Padding(0, 8, 0, 0) };
            main.Controls.Add(etapas, 0, 2);

            Panel corpo = new Panel { Dock = DockStyle.Fill, Margin = new Padding(0, 6, 0, 0), BackColor = DT.Fundo };
            main.Controls.Add(corpo, 0, 3);

            // -- monitor
            vMon = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1, BackColor = DT.Fundo, Visible = false };
            vMon.ColumnStyles.Add(CS(SizeType.Percent, 61)); vMon.ColumnStyles.Add(CS(SizeType.Percent, 39));
            TableLayoutPanel esq = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2, Margin = new Padding(0, 0, 12, 0), BackColor = DT.Fundo };
            esq.RowStyles.Add(RS(SizeType.Percent, 46)); esq.RowStyles.Add(RS(SizeType.Percent, 54));
            graf = new Grafico { Titulo = "Temperaturas · últimos 10 min", Dock = DockStyle.Fill, Margin = new Padding(0, 0, 0, 12) };
            esq.Controls.Add(graf, 0, 0);
            Cartao ca = new Cartao { Dock = DockStyle.Fill, Margin = new Padding(0), Titulo = "Achados", Padding = new Padding(14, 38, 10, 10) };
            rtAchados = NovoRtf(); rtLog = NovoRtf(); rtLog.Visible = false;
            ca.Controls.Add(rtAchados); ca.Controls.Add(rtLog);
            tabA = new Botao { Text = "Achados", Estilo = "Primario", Size = new Size(86, 26), Font = new Font("Segoe UI", 8.5f, FontStyle.Bold), BackColor = DT.Cartao };
            tabL = new Botao { Text = "Log", Size = new Size(60, 26), Font = tabA.Font, BackColor = DT.Cartao };
            ca.Controls.Add(tabA); ca.Controls.Add(tabL);
            ca.Resize += (s, e) => { tabL.Location = new Point(ca.Width - 72, 7); tabA.Location = new Point(ca.Width - 164, 7); };
            tabA.BringToFront(); tabL.BringToFront();
            tabA.Click += (s, e) => MostrarAba(true); tabL.Click += (s, e) => MostrarAba(false);
            esq.Controls.Add(ca, 0, 1);
            vMon.Controls.Add(esq, 0, 0);
            sens = new TabelaSensores { Dock = DockStyle.Fill, Margin = new Padding(0) };
            vMon.Controls.Add(sens, 1, 0);
            corpo.Controls.Add(vMon);

            // -- configuração do teste
            vSet = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1, BackColor = DT.Fundo };
            vSet.ColumnStyles.Add(CS(SizeType.Percent, 50)); vSet.ColumnStyles.Add(CS(SizeType.Percent, 50));
            Cartao cM = new Cartao { Dock = DockStyle.Fill, Titulo = "Tipo de teste", Margin = new Padding(0, 0, 12, 0), Padding = new Padding(14, 36, 14, 10) };
            FlowLayoutPanel fm = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoScroll = true, BackColor = DT.Cartao };
            cM.Controls.Add(fm);
            string[][] lmod = { new[] { "Rapido", "Rápido", "~10 min · triagem rápida" }, new[] { "Completo", "Completo", "~35 min · recomendado para \"desliga\" e \"trava\"" }, new[] { "PlacaVideo", "Só placa de vídeo", "VRAM (PASS/FAIL), VRAM gradual ou estresse" }, new[] { "Vigia", "Modo vigia", "monitora por horas e pega travamento intermitente" }, new[] { "Uso", "Simular uso", "horas de navegação, vídeo, escritório, picos e ocioso" }, new[] { "Diagnostico", "Só diagnóstico", "~2 min · logs, SMART e inventário, sem estresse" }, new[] { "Personalizado", "Personalizado", "você escolhe os testes e o tempo" } };
            foreach (string[] md in lmod) {
                Opcao o = new Opcao { Text = md[1], Descricao = md[2], Tag = md[0], Grupo = "modo", Height = 44, Margin = new Padding(0, 0, 0, 6), Selecionado = md[0] == "Completo" };
                o.Escolhido += (s, e) => AtualizarOpcoes();
                fm.Controls.Add(o); modos.Add(o);
            }
            pGpu = new FlowLayoutPanel { Height = 40, WrapContents = false, BackColor = DT.Cartao, Margin = new Padding(26, 0, 0, 6), Visible = false };
            foreach (string[] sg in new[] { new[] { "Vram", "Só VRAM" }, new[] { "Gradual", "VRAM gradual" }, new[] { "Completo", "Estresse + VRAM" } }) {
                Opcao o = new Opcao { Text = sg[1], Tag = sg[0], Grupo = "gpu", Height = 34, Width = 150, Margin = new Padding(0, 0, 6, 0), Selecionado = sg[0] == "Vram" };
                o.Escolhido += (s, e) => AtualizarOpcoes();
                pGpu.Controls.Add(o); subGpu.Add(o);
            }
            fm.Controls.Add(pGpu);
            Panel lin = new Panel { Height = 36, BackColor = DT.Cartao, Margin = new Padding(0, 4, 0, 0) };
            lin.Controls.Add(Lbl("Duração (min)", 2, 8, 110, 22, 9.5f, FontStyle.Regular, DT.Suave));
            nMin = new NumericUpDown { Location = new Point(112, 5), Width = 80, Minimum = 2, Maximum = 1440, Value = 35 };
            lin.Controls.Add(Lbl("Logs (dias)", 222, 8, 80, 22, 9.5f, FontStyle.Regular, DT.Suave));
            nDias = new NumericUpDown { Location = new Point(302, 5), Width = 64, Minimum = 1, Maximum = 365, Value = 30 };
            foreach (NumericUpDown n in new[] { nMin, nDias }) { n.BackColor = Color.FromArgb(28, 32, 41); n.ForeColor = DT.Texto; n.BorderStyle = BorderStyle.FixedSingle; n.Font = new Font("Segoe UI", 10f); lin.Controls.Add(n); }
            fm.Controls.Add(lin);
            fm.Resize += (s, e) => { foreach (Control c in fm.Controls) if (c is Opcao || c is Panel) c.Width = fm.ClientSize.Width - c.Margin.Left - 4; };
            vSet.Controls.Add(cM, 0, 0);

            Cartao cE = new Cartao { Dock = DockStyle.Fill, Titulo = "Testes", Margin = new Padding(0), Padding = new Padding(14, 34, 14, 10) };
            FlowLayoutPanel fe = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoScroll = true, BackColor = DT.Cartao };
            cE.Controls.Add(fe);
            Func<string, string, Marca> nm = (t, d) => { Marca mk = new Marca { Text = t, Descricao = d, Marcado = true, Margin = new Padding(0, 0, 0, 1) }; fe.Controls.Add(mk); return mk; };
            ckRam = nm("Memória RAM", ""); ckCpu = nm("Processador (estresse)", ""); ckVram = nm("Memória de vídeo (VRAM)", "PASS/FAIL"); ckGpu = nm("Placa de vídeo (estresse)", ""); ckDisco = nm("SSD/HD (gravação e leitura)", "");
            Panel hx = new Panel { Height = 40, BackColor = DT.Cartao, Margin = new Padding(0, 6, 0, 2) };
            hx.Controls.Add(Lbl("Extras", 0, 12, 80, 22, 9.5f, FontStyle.Bold, DT.Suave));
            Botao bP = new Botao { Text = "Padrão", Size = new Size(78, 28), Location = new Point(80, 6), Font = new Font("Segoe UI", 8.75f, FontStyle.Bold), BackColor = DT.Cartao };
            Botao bT = new Botao { Text = "Tudo", Size = new Size(64, 28), Location = new Point(164, 6), Font = bP.Font, BackColor = DT.Cartao };
            hx.Controls.Add(bP); hx.Controls.Add(bT);
            fe.Controls.Add(hx);
            foreach (string k in Motor.ExtrasChaves) {
                Marca mk = new Marca { Text = Motor.ExtrasInfo[k][0], Descricao = Motor.ExtrasInfo[k][1], Marcado = motor.Extra(k), Margin = new Padding(0, 0, 0, 1) };
                if (k == "Bateria" && !motor.TemBateria) { mk.Marcado = false; mk.Enabled = false; mk.Descricao = "sem bateria neste PC"; }
                mk.Mudou += (s, e) => AtualizarOpcoes();
                extras[k] = mk; fe.Controls.Add(mk);
            }
            foreach (Marca c in new[] { ckRam, ckCpu, ckVram, ckGpu, ckDisco }) c.Mudou += (s, e) => AtualizarOpcoes();
            bP.Click += (s, e) => { motor.ExtrasPadrao(); MarcarExtras(); };
            bT.Click += (s, e) => { motor.ExtrasTudo(); MarcarExtras(); };
            fe.Resize += (s, e) => { foreach (Control c in fe.Controls) c.Width = fe.ClientSize.Width - 4; };
            vSet.Controls.Add(cE, 1, 0);
            corpo.Controls.Add(vSet);

            // ---- ações ----
            b1.Click += (s, e) => {
                if (b1.Text == "INICIAR TESTE") Iniciar();
                else if (b1.Text == "Parar") { if (MessageBox.Show(this, "Parar o teste agora? Um relatório parcial será gerado.", "DiagPC", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes) { motor.Cancelar = true; b1.Enabled = false; } }
                else if (b1.Text == "Abrir relatório") AbrirRelatorio();
            };
            b2.Click += (s, e) => {
                if (b2.Text == "Pular etapa") { motor.Pular = true; Log("Pulando etapa...", "Yellow"); }
                else if (b2.Text == "Laudo PDF") DialogoLaudo();
            };
            b3.Click += (s, e) => { TrocarVista(false); Cabecalho("pronto"); AtualizarOpcoes(); };
            menu["mon"].Click += (s, e) => { if (!rodando && !temResultado) TrocarVista(false); else { TrocarVista(true); MostrarAba(true); } };
            menu["log"].Click += (s, e) => { TrocarVista(true); MostrarAba(false); };
            menu["res"].Click += (s, e) => { if (temResultado) AbrirRelatorio(); else U.Abrir(Caminhos.Relatorios); };
            menu["ad"].Click += (s, e) => { if (temResultado) U.Abrir(motor.ArqHtml + "#antes-depois"); else MessageBox.Show(this, "A comparação aparece no relatório a partir do segundo teste do mesmo PC (extra \"Antes e depois\").", "DiagPC"); };
            menu["laudo"].Click += (s, e) => DialogoLaudo();
            menu["cfg"].Click += (s, e) => DialogoConfig();
            menu["sup"].Click += (s, e) => EnviarLog();
            menu["ajuda"].Click += (s, e) => AbrirGuia();
            Shown += (s, e) => VerificarAtualizacao();
            foreach (ItemMenu b in new[] { menu["mon"], menu["log"] }) {
                ItemMenu este = b;
                b.Click += (s, e) => { foreach (ItemMenu o in menu.Values) { o.Selecionado = o == este; o.Invalidate(); } };
            }
            FormClosing += (s, e) => {
                if (rodando) {
                    if (MessageBox.Show(this, "Um teste está em andamento. Parar e fechar? Um relatório parcial será gerado.", "DiagPC", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) == DialogResult.Yes) { motor.Cancelar = true; fecharAoTerminar = true; }
                    e.Cancel = true;
                }
            };

            mCpu.Definir("--", 0, DT.Apagado, DT.Apagado, "aguardando teste", "");
            mGpu.Definir("--", 0, DT.Apagado, DT.Apagado, "", "");
            mRam.Definir("--", 0, DT.Apagado, DT.Apagado, U.Ok(motor.RamTotalGB) ? U.N(motor.RamTotalGB) + " GB" : "", "");
            m4.Definir("--", 0, DT.Apagado, DT.Apagado, "", "");
            Cabecalho("pronto");
            TrocarVista(false);
            AtualizarOpcoes();
            Log("DiagPC versão " + Motor.Versao + " - feito por Danilo Américo", "Cyan");
        }

        Botao NovoBotao() { Botao b = new Botao { Size = new Size(146, 40), Margin = new Padding(8, 0, 0, 0), BackColor = DT.Fundo }; cabBotoes.Controls.Add(b); return b; }
        RichTextBox NovoRtf() { return new RichTextBox { Dock = DockStyle.Fill, ReadOnly = true, BorderStyle = BorderStyle.None, BackColor = DT.Cartao, ForeColor = DT.Texto, DetectUrls = false, WordWrap = true }; }

        void MarcarExtras() { foreach (KeyValuePair<string, Marca> kv in extras) if (kv.Value.Enabled) kv.Value.Marcado = motor.Extra(kv.Key); }
        void MostrarAba(bool achados) {
            rtAchados.Visible = achados; rtLog.Visible = !achados;
            tabA.Estilo = achados ? "Primario" : "Normal"; tabL.Estilo = achados ? "Normal" : "Primario"; tabA.Invalidate(); tabL.Invalidate();
        }
        void TrocarVista(bool mon) { vMon.Visible = mon; vSet.Visible = !mon; }
        void AbrirRelatorio() { if (motor.ArqHtml != null && File.Exists(motor.ArqHtml)) U.Abrir(motor.ArqHtml); }

        string ModoSel() { Opcao o = modos.FirstOrDefault(x => x.Selecionado); return o != null ? (string)o.Tag : "Completo"; }
        string GpuSel() { Opcao o = subGpu.FirstOrDefault(x => x.Selecionado); return o != null ? (string)o.Tag : "Completo"; }

        void LerSelecao() {
            motor.Modo = ModoSel(); motor.TesteGPU = GpuSel();
            motor.Minutos = (int)nMin.Value; motor.DiasLogs = (int)nDias.Value;
            motor.SemRAM = !ckRam.Marcado; motor.SemCPU = !ckCpu.Marcado; motor.SemVRAM = !ckVram.Marcado; motor.SemGPU = !ckGpu.Marcado; motor.SemDisco = !ckDisco.Marcado;
            foreach (KeyValuePair<string, Marca> kv in extras) motor.Extras[kv.Key] = kv.Value.Marcado;
        }

        void AtualizarOpcoes() {
            if (atualizando) return;
            atualizando = true;
            string m = ModoSel(), gs = GpuSel();
            pGpu.Visible = m == "PlacaVideo";
            bool pers = m == "Personalizado";
            Marca[] testes = { ckRam, ckCpu, ckVram, ckGpu, ckDisco };
            foreach (Marca c in testes) c.Enabled = pers;
            nMin.Enabled = pers || m == "PlacaVideo" || m == "Vigia" || m == "Uso";
            Dictionary<string, int[]> marcar = new Dictionary<string, int[]> {
                { "Rapido", new[] { 1, 1, 0, 1, 1 } }, { "Completo", new[] { 1, 1, 1, 1, 1 } }, { "Diagnostico", new[] { 0, 0, 0, 0, 0 } }, { "Vigia", new[] { 0, 0, 0, 0, 0 } }, { "Uso", new[] { 0, 0, 0, 0, 0 } },
                { "PlacaVideo", new[] { 0, 0, 1, gs == "Completo" ? 1 : 0, 0 } } };
            if (marcar.ContainsKey(m)) for (int i = 0; i < 5; i++) testes[i].Marcado = marcar[m][i] == 1;
            if (m != ultimoModo || (m == "PlacaVideo" && gs != ultimoGpu)) {
                int min = 0;
                switch (m) { case "Rapido": min = 10; break; case "Completo": min = 35; break; case "Diagnostico": min = 2; break; case "Vigia": min = 120; break; case "Uso": min = 120; break; case "Personalizado": min = 45; break; }
                if (m == "PlacaVideo") min = gs == "Vram" ? 10 : gs == "Gradual" ? 8 : 20;
                if (min > 0) nMin.Value = Math.Max(nMin.Minimum, Math.Min(nMin.Maximum, min));
                ultimoModo = m; ultimoGpu = gs;
            }
            atualizando = false;
            LerSelecao();
            motor.AjustarModo();
            etapas.Definir(motor.ListaEtapas().Select(k => Motor.NomesEtapa[k]).ToArray());
        }

        void Cabecalho(string estado) {
            if (estado == "pronto") {
                selo.Definir("PRONTO", Color.FromArgb(24, 40, 74), Color.FromArgb(122, 162, 255));
                topo.Text = "NOVO TESTE"; titulo.Text = "Escolha o tipo de teste"; sub.Text = "e os extras que quer rodar";
                b1.Text = "INICIAR TESTE"; b1.Estilo = "Primario"; b1.Visible = true; b1.Enabled = true;
                b2.Visible = false; b3.Visible = false;
            } else if (estado == "rodando") {
                selo.Definir("EM ANDAMENTO", Color.FromArgb(42, 29, 14), Color.FromArgb(251, 146, 60));
                b1.Text = "Parar"; b1.Estilo = "Perigo"; b1.Enabled = true;
                b2.Text = "Pular etapa"; b2.Estilo = "Normal"; b2.Visible = true; b2.Enabled = true;
                b3.Visible = false;
            } else {
                string cls = motor.VereditoCls;
                Color fundo = cls == "crit" ? Color.FromArgb(74, 29, 32) : cls == "aten" ? Color.FromArgb(67, 52, 26) : Color.FromArgb(23, 58, 43);
                Color txt = cls == "crit" ? Color.FromArgb(255, 138, 138) : cls == "aten" ? Color.FromArgb(245, 177, 76) : Color.FromArgb(95, 224, 165);
                selo.Definir("CONCLUÍDO", fundo, txt);
                topo.Text = topo.Text.Split('·')[0].Trim() + " · " + DateTime.Now.ToString("dd/MM HH:mm");
                titulo.Text = motor.Veredito; sub.Text = "";
                b1.Text = "Abrir relatório"; b1.Estilo = "Primario"; b1.Enabled = true;
                b2.Text = "Laudo PDF"; b2.Estilo = "Normal"; b2.Visible = true; b2.Enabled = true;
                b3.Text = "Novo teste"; b3.Visible = true;
            }
            foreach (Botao b in new[] { b1, b2, b3 }) b.Invalidate();
            cabBotoes.PerformLayout();
        }

        void Iniciar() {
            LerSelecao();
            TrocarVista(true); MostrarAba(true);
            rtAchados.Clear(); rtLog.Clear(); graf.Limpar(); sens.Limpar(); sens.Progresso = 0; sens.Atualizar();
            string nmo; Motor.NomesModo.TryGetValue(motor.Modo, out nmo);
            topo.Text = nmo + " · preparando";
            Cabecalho("rodando");
            foreach (ItemMenu b in menu.Values) b.Enabled = (string)b.Tag == "mon" || (string)b.Tag == "log";
            rodando = true;
            trabalho = new Thread(() => {
                try { motor.Executar(); }
                catch (Exception ex) { Log("Erro: " + ex.Message, "Red"); }
                finally { try { BeginInvoke(new Action(Terminou)); } catch { } }
            }) { IsBackground = true, Name = "DiagPC-motor" };
            trabalho.Start();
        }
        void Terminou() {
            rodando = false;
            temResultado = motor.ArqHtml != null && File.Exists(motor.ArqHtml);
            foreach (ItemMenu b in menu.Values) b.Enabled = true;
            sens.Progresso = 1; sens.TextoProgresso = "concluído"; sens.Atualizar();
            Cabecalho("fim");
            if (fecharAoTerminar) { Close(); return; }
            if (atualizacao != null) OferecerAtualizacao();
        }

        // ================= IUi =================
        void NaUi(Action a) {
            if (IsDisposed) return;
            if (InvokeRequired) { try { BeginInvoke(a); } catch { } } else a();
        }
        static Color Cor(string c) {
            switch (c) {
                case "Red": return Color.FromArgb(255, 120, 120);
                case "Yellow": return Color.FromArgb(245, 190, 90);
                case "Green": return Color.FromArgb(95, 224, 165);
                case "Cyan": return Color.FromArgb(122, 162, 255);
                case "DarkCyan": return Color.FromArgb(122, 150, 200);
                case "DarkGray": return Color.FromArgb(110, 118, 134);
                case "White": return Color.White;
                default: return Color.FromArgb(185, 192, 204);
            }
        }
        static void Rtf(RichTextBox rt, string t, Color cor, Font f) {
            rt.SelectionStart = rt.TextLength; rt.SelectionLength = 0; rt.SelectionColor = cor; rt.SelectionFont = f;
            rt.AppendText(t);
        }
        public void Log(string texto, string cor) {
            if (string.IsNullOrWhiteSpace(texto)) return;
            DateTime h = DateTime.Now;
            NaUi(() => { Rtf(rtLog, h.ToString("HH:mm:ss") + "  " + texto.Trim() + "\r\n", Cor(cor), cor == "Cyan" ? fLogNeg : fLog); rtLog.SelectionStart = rtLog.TextLength; rtLog.ScrollToCaret(); });
        }
        public void Achado(string nivel, string tit) {
            DateTime h = DateTime.Now;
            NaUi(() => {
                string rot = nivel == "CRITICO" ? " CRÍTICO " : nivel == "ATENCAO" ? " ATENÇÃO " : nivel == "INFO" ? "  INFO   " : "   OK    ";
                string cor = nivel == "CRITICO" ? "Red" : nivel == "ATENCAO" ? "Yellow" : nivel == "INFO" ? "DarkCyan" : "Green";
                Rtf(rtAchados, rot + "  ", Cor(cor), fTag);
                Rtf(rtAchados, tit, DT.Texto, fAchado);
                Rtf(rtAchados, "   " + h.ToString("HH:mm") + "\r\n", DT.Apagado, fTag);
                rtAchados.SelectionStart = rtAchados.TextLength; rtAchados.ScrollToCaret();
            });
        }
        public void Etapa(string tit, string s) {
            NaUi(() => { titulo.Text = tit; sub.Text = s; topo.Text = motor.TopoEtapa(); });
        }
        public void DefinirEtapas(string[] nomes) { NaUi(() => etapas.Definir(nomes)); }
        public void EstadoEtapa(int i, int estado) { NaUi(() => etapas.Estado(i, estado)); }
        public bool Perguntar(string msg, string tit, bool okCancelar) {
            bool r = false;
            Func<bool> f = () => { DialogResult d = MessageBox.Show(this, msg, tit, okCancelar ? MessageBoxButtons.OKCancel : MessageBoxButtons.YesNo, MessageBoxIcon.Question); return d == DialogResult.OK || d == DialogResult.Yes; };
            if (InvokeRequired) r = (bool)Invoke(f); else r = f();
            return r;
        }
        public void Avisar(string msg, string tit) {
            Action a = () => MessageBox.Show(this, msg, tit, MessageBoxButtons.OK, MessageBoxIcon.Information);
            if (InvokeRequired) Invoke(a); else a();
        }

        public void Leitura(Amostra s, string extra, double resta, double total) {
            Dictionary<string, double> mx; try { lock (motor.Amostras) mx = new Dictionary<string, double>(motor.MaxSens); } catch { mx = new Dictionary<string, double>(); }
            NaUi(() => {
                double ct = s.CpuTemp;
                Color cc = DT.CorTemp(ct, Motor.CpuAtencao, Motor.CpuCritico);
                mCpu.Definir(U.Ok(ct) ? U.N(ct) + "°" : "--", U.Ok(ct) ? ct / 110 : 0, cc, cc, U.F(s.CpuLoad, "%") + (U.Ok(s.CpuClock) ? " · " + U.N(s.CpuClock / 1000, 2) + " GHz" : ""), U.Ok(s.CpuPower) ? U.N(s.CpuPower) + " W" : "");
                double gt = s.GpuTemp;
                Color gc = DT.CorTemp(gt, Motor.GpuAtencao, Motor.GpuCritico);
                mGpu.Definir(U.Ok(gt) ? U.N(gt) + "°" : "--", U.Ok(gt) ? gt / 110 : 0, gc, gc, motor.GpuCurta + " · " + U.F(s.GpuLoad, "%"), U.Ok(s.GpuHotspot) ? "hot spot " + U.N(s.GpuHotspot) + "°" : U.Ok(s.GpuFps) ? U.N(s.GpuFps) + " FPS" : "");
                double ru = U.Ok(s.RamUso) ? s.RamUso : 0;
                mRam.Definir(U.N(ru) + "%", ru / 100, DT.Destaque, DT.Texto, U.Ok(motor.RamTotalGB) && motor.RamTotalGB > 0 ? U.N(motor.RamTotalGB * ru / 100, 1) + " / " + U.N(motor.RamTotalGB) + " GB" : "", U.Ok(s.DiscoTemp) ? "SSD " + U.N(s.DiscoTemp) + " °C" : "");
                if (U.Ok(s.V12)) {
                    bool ok = s.V12 >= 11.4 && s.V12 <= 12.6;
                    m4.Titulo = "Fonte +12V";
                    m4.Definir(U.N(s.V12, 2), (s.V12 - 11) / 2, ok ? DT.Verde : DT.Vermelho, DT.Texto, ok ? "dentro do limite" : "FORA do limite", U.Ok(s.FanCpu) ? "fan " + U.N(s.FanCpu) + " rpm" : "");
                } else if (U.Ok(s.Bateria)) {
                    m4.Titulo = "Bateria";
                    m4.Definir(U.N(s.Bateria) + "%", s.Bateria / 100, s.Bateria >= 30 ? DT.Verde : DT.Amarelo, DT.Texto, motor.BatSaude != null ? "saúde " + motor.BatSaude : "", "");
                } else if (U.Ok(s.FanCpu)) {
                    m4.Titulo = "Ventoinha CPU";
                    m4.Definir(U.N(s.FanCpu), s.FanCpu / 3000, DT.Verde, DT.Texto, "rpm", "");
                }
                sub.Text = extra + "   ·   resta " + U.Dur(resta);
                topo.Text = motor.TopoEtapa();
                if (motor.TotalPlanejado > 0) {
                    double dec = (DateTime.Now - motor.InicioGeral).TotalSeconds;
                    sens.Progresso = Math.Min(0.99, dec / motor.TotalPlanejado);
                    sens.TextoProgresso = U.N(sens.Progresso * 100) + "% · ~" + Math.Max(0, (int)((motor.TotalPlanejado - dec) / 60)) + " min";
                }
                graf.Adicionar(s.CpuTemp, s.GpuTemp, s.DiscoTemp);
                Sensores(s, mx);
            });
        }

        void Sensores(Amostra s, Dictionary<string, double> mx) {
            sens.Limpar();
            object[][] linhas = {
                new object[] { "CPU Package", "CpuTemp", " °C", 0, "temp" }, new object[] { "CPU Clock", "CpuClock", " GHz", 2, "ghz" }, new object[] { "CPU Power", "CpuPower", " W", 0, "" },
                new object[] { "Vcore", "Vcore", " V", 3, "" }, new object[] { "+12V", "V12", " V", 2, "v12" }, new object[] { "+5V", "V5", " V", 2, "v5" }, new object[] { "+3,3V", "V33", " V", 2, "v33" },
                new object[] { "Fan CPU", "FanCpu", " rpm", 0, "" }, new object[] { "GPU Core", "GpuTemp", " °C", 0, "gtemp" }, new object[] { "GPU Hot Spot", "GpuHotspot", " °C", 0, "" },
                new object[] { "Fan GPU", "GpuFan", " rpm", 0, "" }, new object[] { "VRAM usada", "VramUsada", " MB", 0, "" }, new object[] { "SSD", "DiscoTemp", " °C", 0, "" }, new object[] { "RAM em uso", "RamUso", "%", 0, "" } };
            foreach (object[] l in linhas) {
                string c = (string)l[1]; double v = s.Get(c), m; if (!mx.TryGetValue(c, out m)) m = double.NaN;
                if (!U.Ok(v) && !U.Ok(m)) continue;
                int d = (int)l[3]; string tipo = (string)l[4]; double div = tipo == "ghz" ? 1000 : 1;
                Color cor = DT.Texto;
                if (U.Ok(v)) {
                    if (tipo == "temp") cor = DT.CorTemp(v, Motor.CpuAtencao, Motor.CpuCritico);
                    else if (tipo == "gtemp") cor = DT.CorTemp(v, Motor.GpuAtencao, Motor.GpuCritico);
                    else if (tipo == "v12") cor = v >= 11.4 && v <= 12.6 ? DT.Lima : DT.Vermelho;
                    else if (tipo == "v5") cor = v >= 4.75 && v <= 5.25 ? DT.Lima : DT.Vermelho;
                    else if (tipo == "v33") cor = v >= 3.135 && v <= 3.465 ? DT.Lima : DT.Vermelho;
                }
                sens.Linha((string)l[0], U.Ok(v) ? U.N(v / div, d) + (string)l[2] : "--", U.Ok(m) ? U.N(m / div, d) : "", cor);
            }
            foreach (Pcie p in motor.PcieRepouso) sens.Linha("PCIe " + p.Tipo, "Gen" + p.GenAtual + " x" + p.LargAtual, "", DT.Texto);
            if (U.Ok(motor.LatenciaMax)) sens.Linha("Latência (pico)", U.N(motor.LatenciaMax, 1) + " ms", "", DT.Texto);
            sens.Atualizar();
        }

        // ================= atualização =================
        InfoAtualizacao atualizacao; bool atualizacaoOferecida;
        void VerificarAtualizacao() {
            try { string velho = Path.Combine(Path.GetDirectoryName(Application.ExecutablePath), "DiagPC.novo.exe"); if (File.Exists(velho)) File.Delete(velho); } catch { }
            Thread t = new Thread(() => {
                InfoAtualizacao i = Atualizador.Verificar();
                if (i == null) return;
                NaUi(() => { atualizacao = i; Log("Nova versão disponível: " + i.Versao, "Cyan"); if (!rodando) OferecerAtualizacao(); });
            }) { IsBackground = true, Name = "DiagPC-atualizacao" };
            t.Start();
        }
        void OferecerAtualizacao() {
            if (atualizacao == null || atualizacaoOferecida || rodando) return;
            atualizacaoOferecida = true;
            string msg = "Há uma versão nova do DiagPC: " + atualizacao.Versao + " (você está usando a " + Motor.Versao + ")." + (atualizacao.Notas != "" ? "\n\nNovidades: " + atualizacao.Notas : "") + "\n\nAtualizar agora? O DiagPC vai fechar e abrir de novo já atualizado.";
            if (MessageBox.Show(this, msg, "DiagPC - atualização", MessageBoxButtons.YesNo, MessageBoxIcon.Information) != DialogResult.Yes) return;
            Cursor = Cursors.WaitCursor;
            string erro;
            try { erro = Atualizador.Instalar(atualizacao); } catch (Exception ex) { erro = ex.Message; } finally { Cursor = Cursors.Default; }
            if (erro != null) { MessageBox.Show(this, erro, "DiagPC - atualização", MessageBoxButtons.OK, MessageBoxIcon.Warning); return; }
            Program.Registrar("atualização para " + atualizacao.Versao + " agendada; fechando");
            Close();
        }

        // ================= suporte e ajuda =================
        void EnviarLog() {
            Config cfg = Config.Ler();
            string quem, oque;
            using (Form d = Dialogo("DiagPC - enviar log para o suporte", 480, 330)) {
                d.Controls.Add(Lbl("Enviar log para o suporte", 20, 16, 440, 22, 10.5f, FontStyle.Bold));
                d.Controls.Add(Lbl(Suporte.Disponivel ? "Vai o log do DiagPC e o último relatório (dados do hardware e do Windows). Nenhum arquivo pessoal é enviado." : "Envio automático indisponível nesta cópia: o pacote será salvo na Área de Trabalho para você mandar.", 20, 42, 440, 36, 8.75f, FontStyle.Regular, DT.Suave));
                d.Controls.Add(Lbl("Seu nome / assistência", 20, 93, 150, 22, 9.5f, FontStyle.Regular, DT.Suave));
                TextBox tQuem = Caixa(170, 90, 290, cfg.EmpresaNome != "" ? cfg.EmpresaNome : ""); d.Controls.Add(tQuem);
                d.Controls.Add(Lbl("O que aconteceu?", 20, 133, 150, 22, 9.5f, FontStyle.Regular, DT.Suave));
                TextBox tOque = Caixa(170, 130, 290, "", true); d.Controls.Add(tOque);
                Botao ok = new Botao { Text = Suporte.Disponivel ? "Enviar" : "Salvar", Estilo = "Primario", Location = new Point(300, 276), Size = new Size(160, 38), BackColor = DT.Lateral };
                ok.Click += (s, e) => { d.DialogResult = DialogResult.OK; d.Close(); };
                d.Controls.Add(ok);
                if (d.ShowDialog(this) != DialogResult.OK) return;
                quem = tQuem.Text.Trim(); oque = tOque.Text.Trim();
            }
            string nome = "DiagPC-suporte_" + Environment.MachineName + "_" + DateTime.Now.ToString("yyyy-MM-dd_HH-mm") + ".zip";
            string tmp = Path.Combine(Path.GetTempPath(), nome);
            Cursor = Cursors.WaitCursor;
            try {
                CriarPacote(tmp, quem, oque);
                if (Suporte.Disponivel) {
                    string leg = "DiagPC " + Motor.Versao + " · " + Environment.MachineName + (quem != "" ? "\nDe: " + quem : "") + (oque != "" ? "\n" + oque : "") + (motor.Veredito != "" ? "\nResultado: " + motor.Veredito : "");
                    string erro = Suporte.Enviar(tmp, leg);
                    if (erro == null) {
                        Log("Log enviado para o suporte.", "Green");
                        MessageBox.Show(this, "Log enviado para o suporte. Obrigado!", "DiagPC", MessageBoxButtons.OK, MessageBoxIcon.Information);
                        return;
                    }
                    Log("Não foi possível enviar o log: " + erro, "Yellow");
                }
                string destino = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory), nome);
                File.Copy(tmp, destino, true);
                Process.Start("explorer.exe", "/select,\"" + destino + "\"");
                MessageBox.Show(this, (Suporte.Disponivel ? "Não consegui enviar pela internet agora. " : "") + "O pacote foi salvo na Área de Trabalho:\n\n" + nome + "\n\nMande esse .zip para o suporte (WhatsApp ou e-mail).", "DiagPC - enviar log", MessageBoxButtons.OK, MessageBoxIcon.Information);
            } catch (Exception ex) { MessageBox.Show(this, "Não foi possível criar o pacote de suporte: " + ex.Message, "DiagPC", MessageBoxButtons.OK, MessageBoxIcon.Warning); }
            finally { Cursor = Cursors.Default; try { File.Delete(tmp); } catch { } }
        }
        void CriarPacote(string destino, string quem, string oque) {
            string pasta = motor.PastaRel;
            if (pasta == null || !Directory.Exists(pasta)) {
                DirectoryInfo ult = null;
                try { ult = new DirectoryInfo(Caminhos.Relatorios).GetDirectories().OrderByDescending(x => x.LastWriteTime).FirstOrDefault(); } catch { }
                pasta = ult != null ? ult.FullName : null;
            }
            if (File.Exists(destino)) File.Delete(destino);
            using (ZipSimples z = new ZipSimples(destino)) {
                z.AdicionarTexto("informacoes.txt", "DiagPC " + Motor.Versao + "\r\nPC: " + Environment.MachineName + "\r\nWindows: " + U.PS(U.Wmi1("SELECT Caption FROM Win32_OperatingSystem"), "Caption") + " " + Environment.OSVersion.Version +
                    "\r\n64 bits: " + Environment.Is64BitOperatingSystem + "\r\n.NET: " + Environment.Version + "\r\nExecutável: " + Application.ExecutablePath + "\r\nGerado em: " + DateTime.Now.ToString("dd/MM/yyyy HH:mm:ss") +
                    "\r\nDe: " + quem + "\r\nO que aconteceu: " + oque + "\r\n");
                z.AdicionarTexto("log-da-tela.txt", rtLog.Text.Replace("\n", "\r\n"));
                z.AdicionarTexto("achados-da-tela.txt", rtAchados.Text.Replace("\n", "\r\n"));
                z.AdicionarArquivo(Program.ArqLog, "DiagPC-inicio.log");
                z.AdicionarArquivo(Path.Combine(Caminhos.Relatorios, ".estado-anterior.json"), "estado-anterior.json");
                if (pasta != null) foreach (string f in Directory.GetFiles(pasta)) if (!f.EndsWith(".pdf", StringComparison.OrdinalIgnoreCase)) z.AdicionarArquivo(f, "relatorio/" + Path.GetFileName(f));
            }
        }
        void AbrirGuia() {
            string f = Path.Combine(Path.GetTempPath(), "DiagPC-guia.html");
            try { File.WriteAllText(f, U.Recurso("guia.html") ?? "", new System.Text.UTF8Encoding(true)); U.Abrir(f); }
            catch (Exception ex) { MessageBox.Show(this, "Não foi possível abrir o guia: " + ex.Message, "DiagPC"); }
        }

        // ================= diálogos =================
        void DialogoConfig() {
            Config cfg = Config.Ler();
            using (Form d = Dialogo("DiagPC - configurações", 480, 420)) {
                d.Controls.Add(Lbl("Dados da empresa (aparecem no laudo PDF)", 20, 16, 440, 22, 10.5f, FontStyle.Bold));
                string[][] campos = { new[] { "Nome da empresa", cfg.EmpresaNome }, new[] { "Telefone / WhatsApp", cfg.EmpresaTelefone }, new[] { "Endereço / CNPJ", cfg.EmpresaEndereco }, new[] { "Técnico responsável", cfg.Tecnico } };
                TextBox[] tb = new TextBox[4]; int y = 50;
                for (int i = 0; i < 4; i++) { d.Controls.Add(Lbl(campos[i][0], 20, y + 3, 150, 22, 9.5f, FontStyle.Regular, DT.Suave)); tb[i] = Caixa(170, y, 290, campos[i][1]); d.Controls.Add(tb[i]); y += 38; }
                d.Controls.Add(Lbl("Logotipo", 20, y + 3, 150, 22, 9.5f, FontStyle.Regular, DT.Suave));
                TextBox tLogo = Caixa(170, y, 200, cfg.Logo); d.Controls.Add(tLogo);
                Botao bLogo = new Botao { Text = "Escolher...", Location = new Point(376, y - 3), Size = new Size(84, 32), Font = new Font("Segoe UI", 9f, FontStyle.Bold), BackColor = DT.Lateral };
                bLogo.Click += (s, e) => { using (OpenFileDialog o = new OpenFileDialog { Filter = "Imagens|*.png;*.jpg;*.jpeg;*.svg;*.gif" }) if (o.ShowDialog(d) == DialogResult.OK) tLogo.Text = o.FileName; };
                d.Controls.Add(bLogo); y += 54;
                Marca mPawn = new Marca { Text = "Manter o driver PawnIO instalado depois do teste", Location = new Point(20, y), Size = new Size(440, 26), BackColor = DT.Lateral, Marcado = cfg.ManterPawnIO };
                d.Controls.Add(mPawn);
                d.Controls.Add(Lbl("Desmarcado (recomendado no PC do cliente): o DiagPC instala só durante o teste e remove no fim.", 46, y + 26, 414, 36, 8.5f, FontStyle.Regular, DT.Apagado));
                Botao ok = new Botao { Text = "Salvar", Estilo = "Primario", Location = new Point(300, 370), Size = new Size(160, 38), BackColor = DT.Lateral };
                ok.Click += (s, e) => { d.DialogResult = DialogResult.OK; d.Close(); };
                d.Controls.Add(ok);
                if (d.ShowDialog(this) == DialogResult.OK) {
                    cfg.EmpresaNome = tb[0].Text.Trim(); cfg.EmpresaTelefone = tb[1].Text.Trim(); cfg.EmpresaEndereco = tb[2].Text.Trim(); cfg.Tecnico = tb[3].Text.Trim();
                    cfg.Logo = tLogo.Text.Trim(); cfg.ManterPawnIO = mPawn.Marcado;
                    cfg.Salvar();
                }
            }
        }

        void DialogoLaudo() {
            if (rodando || !temResultado) { MessageBox.Show(this, "Rode um teste primeiro: o laudo usa o resultado do último teste desta janela.", "DiagPC"); return; }
            Config cfg = Config.Ler();
            using (Form d = Dialogo("DiagPC - laudo técnico em PDF", 500, 430)) {
                d.Controls.Add(Lbl("Laudo técnico para o cliente", 20, 16, 460, 22, 10.5f, FontStyle.Bold));
                if (cfg.EmpresaNome == "") d.Controls.Add(Lbl("Dica: preencha os dados da sua empresa e o logotipo em Configurações.", 20, 40, 460, 20, 8.5f, FontStyle.Regular, DT.Amarelo));
                string pc; motor.Inv.TryGetValue("Computador", out pc);
                string eq = System.Text.RegularExpressions.Regex.Replace(pc ?? "", @"^[^-]+-\s*", "");
                string[][] campos = { new[] { "Cliente", "" }, new[] { "Telefone do cliente", "" }, new[] { "Nº da OS", "" }, new[] { "Equipamento", eq } };
                TextBox[] tb = new TextBox[4]; int y = 68;
                for (int i = 0; i < 4; i++) { d.Controls.Add(Lbl(campos[i][0], 20, y + 3, 150, 22, 9.5f, FontStyle.Regular, DT.Suave)); tb[i] = Caixa(170, y, 310, campos[i][1]); d.Controls.Add(tb[i]); y += 38; }
                d.Controls.Add(Lbl("Observações / serviço", 20, y + 3, 150, 22, 9.5f, FontStyle.Regular, DT.Suave));
                TextBox tObs = Caixa(170, y, 310, "", true); d.Controls.Add(tObs);
                Botao ok = new Botao { Text = "Gerar PDF", Estilo = "Primario", Location = new Point(320, 378), Size = new Size(160, 38), BackColor = DT.Lateral };
                ok.Click += (s, e) => { d.DialogResult = DialogResult.OK; d.Close(); };
                d.Controls.Add(ok);
                if (d.ShowDialog(this) == DialogResult.OK) {
                    DadosLaudo dl = new DadosLaudo { Cliente = tb[0].Text.Trim(), Telefone = tb[1].Text.Trim(), OS = tb[2].Text.Trim(), Equipamento = tb[3].Text.Trim(), Obs = tObs.Text.Trim() };
                    Cursor = Cursors.WaitCursor;
                    string arq;
                    try { arq = motor.GerarLaudo(dl); } finally { Cursor = Cursors.Default; }
                    Log("Laudo gerado: " + arq, "Green");
                    U.Abrir(arq);
                }
            }
        }
    }
}
