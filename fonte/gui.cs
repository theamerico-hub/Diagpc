using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Windows.Forms;

// Controles visuais do DiagPC 2.0 (tema escuro, layout "Opção 4")
public static class DT {
    public static Color Fundo = Color.FromArgb(15, 17, 22);
    public static Color Lateral = Color.FromArgb(22, 25, 32);
    public static Color Cartao = Color.FromArgb(24, 28, 36);
    public static Color Trilho = Color.FromArgb(39, 44, 55);
    public static Color Texto = Color.FromArgb(228, 232, 239);
    public static Color Suave = Color.FromArgb(139, 147, 163);
    public static Color Apagado = Color.FromArgb(95, 104, 121);
    public static Color Destaque = Color.FromArgb(79, 124, 255);
    public static Color Vermelho = Color.FromArgb(255, 107, 107);
    public static Color Amarelo = Color.FromArgb(245, 177, 76);
    public static Color Verde = Color.FromArgb(62, 207, 142);
    public static Color Lima = Color.FromArgb(163, 230, 53);
    public static string FonteUI = "Segoe UI";
    public static string FonteMono = "Consolas";

    public static GraphicsPath Arredondado(RectangleF r, float raio) {
        GraphicsPath p = new GraphicsPath();
        float d = Math.Min(raio * 2, Math.Min(r.Width, r.Height));
        if (d <= 1) { p.AddRectangle(r); return p; }
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }
    public static void Qualidade(Graphics g) {
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;
        g.PixelOffsetMode = PixelOffsetMode.HighQuality;
    }
    public static Color CorTemp(double v, double aten, double crit) {
        if (double.IsNaN(v)) return Apagado;
        if (v >= crit) return Vermelho;
        if (v >= aten) return Amarelo;
        return Verde;
    }
    public static Color Fundir(Color a, Color b, float t) {
        return Color.FromArgb((int)(a.R + (b.R - a.R) * t), (int)(a.G + (b.G - a.G) * t), (int)(a.B + (b.B - a.B) * t));
    }
}

public class DControl : Control {
    public DControl() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.SupportsTransparentBackColor, true);
        BackColor = DT.Fundo; ForeColor = DT.Texto;
    }
}

// Painel com cantos arredondados e título opcional
public class Cartao : Panel {
    public int Raio = 13;
    public Color Preenchimento = DT.Cartao;
    public string Titulo = "";
    public Cartao() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        BackColor = DT.Fundo;
        Padding = new Padding(14, 12, 14, 12);
    }
    protected override void OnPaint(PaintEventArgs e) {
        DT.Qualidade(e.Graphics);
        using (GraphicsPath p = DT.Arredondado(new RectangleF(0, 0, Width - 1, Height - 1), Raio))
        using (SolidBrush b = new SolidBrush(Preenchimento)) e.Graphics.FillPath(b, p);
        if (!string.IsNullOrEmpty(Titulo)) {
            using (Font f = new Font(DT.FonteUI, 9.5f, FontStyle.Bold))
            using (SolidBrush b = new SolidBrush(DT.Suave)) e.Graphics.DrawString(Titulo, f, b, 14, 11);
        }
    }
}

// Medidor redondo (CPU, GPU, memória, fonte)
public class Medidor : DControl {
    public string Titulo = "";
    public string Centro = "--";
    public string Linha1 = "";
    public string Linha2 = "";
    public double Fracao = 0;
    public Color CorArco = DT.Destaque;
    public Color CorCentro = DT.Texto;
    public Color Preenchimento = DT.Cartao;
    public void Definir(string centro, double fracao, Color arco, Color corCentro, string l1, string l2) {
        Centro = centro; Fracao = Math.Max(0, Math.Min(1, fracao)); CorArco = arco; CorCentro = corCentro; Linha1 = l1; Linha2 = l2; Invalidate();
    }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        using (GraphicsPath p = DT.Arredondado(new RectangleF(0, 0, Width - 1, Height - 1), 13))
        using (SolidBrush b = new SolidBrush(Preenchimento)) g.FillPath(b, p);
        float d = Math.Min(Height - 22, 76); if (d < 30) d = 30;
        RectangleF anel = new RectangleF(12, (Height - d) / 2f, d, d);
        float esp = d * 0.13f;
        RectangleF a2 = RectangleF.Inflate(anel, -esp / 2, -esp / 2);
        using (Pen trilho = new Pen(DT.Trilho, esp)) g.DrawEllipse(trilho, a2);
        if (Fracao > 0.005) using (Pen arco = new Pen(CorArco, esp)) { arco.StartCap = LineCap.Round; arco.EndCap = LineCap.Round; g.DrawArc(arco, a2, -90, (float)(360 * Fracao)); }
        float tam = Centro.Length > 4 ? d * 0.19f : d * 0.25f;
        using (Font f = new Font(DT.FonteUI, Math.Max(7f, tam), FontStyle.Bold, GraphicsUnit.Pixel))
        using (SolidBrush b = new SolidBrush(CorCentro))
        using (StringFormat sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center })
            g.DrawString(Centro, f, b, anel, sf);
        float x = anel.Right + 12;
        RectangleF areaTxt = new RectangleF(x, 0, Math.Max(10, Width - x - 8), Height);
        using (Font ft = new Font(DT.FonteUI, 10f, FontStyle.Bold))
        using (Font fm = new Font(DT.FonteMono, 9f))
        using (SolidBrush bt = new SolidBrush(DT.Texto))
        using (SolidBrush bs = new SolidBrush(DT.Suave))
        using (StringFormat sf = new StringFormat { Trimming = StringTrimming.EllipsisCharacter, FormatFlags = StringFormatFlags.NoWrap }) {
            float y = Height / 2f - 26;
            g.DrawString(Titulo, ft, bt, new RectangleF(x, y, areaTxt.Width, 20), sf);
            g.DrawString(Linha1, fm, bs, new RectangleF(x, y + 21, areaTxt.Width, 17), sf);
            g.DrawString(Linha2, fm, bs, new RectangleF(x, y + 37, areaTxt.Width, 17), sf);
        }
    }
}

// Gráfico de linhas (temperaturas)
public class Grafico : DControl {
    public string Titulo = "Temperaturas";
    public string[] Nomes = new string[] { "CPU", "GPU", "SSD" };
    public Color[] Cores = new Color[] { DT.Vermelho, DT.Destaque, DT.Lima };
    public double Min = 20, Max = 105;
    public int Capacidade = 300;
    List<double>[] _s = new List<double>[] { new List<double>(), new List<double>(), new List<double>() };
    public void Limpar() { foreach (List<double> l in _s) l.Clear(); Invalidate(); }
    public void Adicionar(double a, double b, double c) {
        double[] v = new double[] { a, b, c };
        for (int i = 0; i < 3; i++) { _s[i].Add(v[i]); if (_s[i].Count > Capacidade) _s[i].RemoveAt(0); }
        Invalidate();
    }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        using (GraphicsPath p = DT.Arredondado(new RectangleF(0, 0, Width - 1, Height - 1), 13))
        using (SolidBrush b = new SolidBrush(DT.Cartao)) g.FillPath(b, p);
        using (Font ft = new Font(DT.FonteUI, 9.5f, FontStyle.Bold))
        using (SolidBrush bs = new SolidBrush(DT.Suave)) g.DrawString(Titulo, ft, bs, 14, 10);
        float lx = Width - 14;
        using (Font fl = new Font(DT.FonteUI, 9f)) {
            for (int i = Nomes.Length - 1; i >= 0; i--) {
                double ult = _s[i].Count > 0 ? _s[i][_s[i].Count - 1] : double.NaN;
                string t = Nomes[i] + (double.IsNaN(ult) ? "" : " " + Math.Round(ult) + "°");
                SizeF sz = g.MeasureString(t, fl);
                lx -= sz.Width;
                using (SolidBrush b = new SolidBrush(Cores[i])) { g.DrawString(t, fl, b, lx, 11); g.FillRectangle(b, lx - 12, 16, 8, 8); }
                lx -= 22;
            }
        }
        RectangleF area = new RectangleF(44, 38, Width - 58, Height - 50);
        if (area.Width < 20 || area.Height < 20) return;
        using (Pen grade = new Pen(DT.Trilho, 1))
        using (Font fm = new Font(DT.FonteMono, 8f))
        using (SolidBrush bm = new SolidBrush(DT.Apagado)) {
            for (int t = 40; t <= 100; t += 20) {
                float y = (float)(area.Bottom - (t - Min) / (Max - Min) * area.Height);
                g.DrawLine(grade, area.Left, y, area.Right, y);
                g.DrawString(t + "°", fm, bm, 8, y - 7);
            }
        }
        for (int i = 0; i < 3; i++) {
            List<double> s = _s[i];
            if (s.Count < 2) continue;
            List<PointF> pts = new List<PointF>();
            for (int k = 0; k < s.Count; k++) {
                if (double.IsNaN(s[k])) continue;
                float x = area.Left + area.Width * k / (float)Math.Max(1, Capacidade - 1);
                double v = Math.Max(Min, Math.Min(Max, s[k]));
                float y = (float)(area.Bottom - (v - Min) / (Max - Min) * area.Height);
                pts.Add(new PointF(x, y));
            }
            if (pts.Count > 1) using (Pen pn = new Pen(Cores[i], 2f)) { pn.LineJoin = LineJoin.Round; g.DrawLines(pn, pts.ToArray()); }
        }
    }
}

// Barra de etapas (estado: 0 pendente, 1 ok, 2 atenção, 3 crítico, 4 em andamento)
public class Etapas : DControl {
    public string[] Nomes = new string[0];
    public int[] Estados = new int[0];
    public void Definir(string[] nomes) { Nomes = nomes; Estados = new int[nomes.Length]; Invalidate(); }
    public void Estado(int i, int e) { if (i >= 0 && i < Estados.Length) { Estados[i] = e; Invalidate(); } }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        int n = Nomes.Length; if (n == 0) return;
        float gap = 5, w = (Width - gap * (n - 1)) / n;
        using (Font f = new Font(DT.FonteUI, 8.5f))
        using (Font fb = new Font(DT.FonteUI, 8.5f, FontStyle.Bold)) {
            for (int i = 0; i < n; i++) {
                float x = i * (w + gap);
                Color c = DT.Trilho, ct = DT.Apagado; Font fo = f;
                switch (Estados[i]) {
                    case 1: c = DT.Verde; ct = DT.Suave; break;
                    case 2: c = DT.Amarelo; ct = DT.Suave; break;
                    case 3: c = DT.Vermelho; ct = DT.Suave; break;
                    case 4: c = DT.Destaque; ct = Color.White; fo = fb; break;
                }
                using (GraphicsPath p = DT.Arredondado(new RectangleF(x, 2, w, 5), 2.5f))
                using (SolidBrush b = new SolidBrush(c)) g.FillPath(b, p);
                using (SolidBrush b = new SolidBrush(ct))
                using (StringFormat sf = new StringFormat { Trimming = StringTrimming.EllipsisCharacter, FormatFlags = StringFormatFlags.NoWrap })
                    g.DrawString(Nomes[i], fo, b, new RectangleF(x, 11, w, 18), sf);
            }
        }
    }
}

// Tabela de sensores (nome, atual, máx)
public class TabelaSensores : DControl {
    public string Titulo = "Sensores";
    List<string[]> _l = new List<string[]>();
    List<Color> _c = new List<Color>();
    public double Progresso = -1;
    public string TextoProgresso = "";
    public void Limpar() { _l.Clear(); _c.Clear(); }
    public void Linha(string nome, string atual, string max, Color cor) { _l.Add(new string[] { nome, atual, max }); _c.Add(cor); }
    public void Atualizar() { Invalidate(); }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        using (GraphicsPath p = DT.Arredondado(new RectangleF(0, 0, Width - 1, Height - 1), 13))
        using (SolidBrush b = new SolidBrush(DT.Cartao)) g.FillPath(b, p);
        using (Font ft = new Font(DT.FonteUI, 9.5f, FontStyle.Bold))
        using (SolidBrush bs = new SolidBrush(DT.Suave)) g.DrawString(Titulo, ft, bs, 14, 10);
        float c1 = 14, c2 = Width * 0.52f, c3 = Width * 0.80f, y = 36, lh = 21;
        float baseProg = Progresso >= 0 ? 46 : 0;
        using (Font fm = new Font(DT.FonteMono, 9f))
        using (Font fmb = new Font(DT.FonteMono, 9f, FontStyle.Bold))
        using (SolidBrush ba = new SolidBrush(DT.Apagado))
        using (SolidBrush bt = new SolidBrush(DT.Texto))
        using (StringFormat sf = new StringFormat { Trimming = StringTrimming.EllipsisCharacter, FormatFlags = StringFormatFlags.NoWrap }) {
            g.DrawString("sensor", fm, ba, c1, y); g.DrawString("atual", fm, ba, c2, y); g.DrawString("máx", fm, ba, c3, y);
            y += lh + 2;
            for (int i = 0; i < _l.Count; i++) {
                if (y + lh > Height - 8 - baseProg) break;
                g.DrawString(_l[i][0], fm, bt, new RectangleF(c1, y, c2 - c1 - 4, lh), sf);
                using (SolidBrush bc = new SolidBrush(_c[i])) g.DrawString(_l[i][1], _c[i] == DT.Texto ? fm : fmb, bc, new RectangleF(c2, y, c3 - c2 - 4, lh), sf);
                g.DrawString(_l[i][2], fm, bt, new RectangleF(c3, y, Width - c3 - 8, lh), sf);
                y += lh;
            }
            if (_l.Count == 0) g.DrawString("Os sensores aparecem quando o teste começa.", fm, ba, new RectangleF(c1, y, Width - 28, 40));
        }
        if (Progresso >= 0) {
            float py = Height - 34;
            using (Font f = new Font(DT.FonteUI, 8.5f))
            using (SolidBrush bs = new SolidBrush(DT.Suave)) {
                g.DrawString("Progresso geral", f, bs, 14, py - 4);
                SizeF sz = g.MeasureString(TextoProgresso, f);
                g.DrawString(TextoProgresso, f, bs, Width - 14 - sz.Width, py - 4);
            }
            RectangleF tr = new RectangleF(14, py + 14, Width - 28, 7);
            using (GraphicsPath p = DT.Arredondado(tr, 3.5f)) using (SolidBrush b = new SolidBrush(DT.Trilho)) g.FillPath(b, p);
            if (Progresso > 0) {
                RectangleF fr = new RectangleF(tr.X, tr.Y, (float)(tr.Width * Math.Min(1, Progresso)), tr.Height);
                using (GraphicsPath p = DT.Arredondado(fr, 3.5f)) using (SolidBrush b = new SolidBrush(DT.Destaque)) g.FillPath(b, p);
            }
        }
    }
}

// Botão plano com estados (Primario, Perigo, Normal) e desabilitado legível
public class Botao : DControl {
    public string Estilo = "Normal";
    bool _sobre;
    public Botao() { Cursor = Cursors.Hand; Font = new Font(DT.FonteUI, 10f, FontStyle.Bold); Height = 38; }
    protected override void OnMouseEnter(EventArgs e) { _sobre = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { _sobre = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        Color fundo, texto, borda = Color.Empty;
        if (Estilo == "Primario") { fundo = DT.Destaque; texto = Color.White; }
        else if (Estilo == "Perigo") { fundo = Color.FromArgb(58, 26, 30); texto = Color.FromArgb(255, 138, 138); }
        else { fundo = Color.FromArgb(26, 30, 38); texto = DT.Texto; borda = Color.FromArgb(49, 56, 70); }
        if (!Enabled) { fundo = Color.FromArgb(30, 33, 40); texto = DT.Apagado; borda = Color.FromArgb(40, 45, 55); }
        else if (_sobre) fundo = DT.Fundir(fundo, Color.White, 0.08f);
        using (GraphicsPath p = DT.Arredondado(new RectangleF(0.5f, 0.5f, Width - 2, Height - 2), 9)) {
            using (SolidBrush b = new SolidBrush(fundo)) g.FillPath(b, p);
            if (borda != Color.Empty) using (Pen pn = new Pen(borda)) g.DrawPath(pn, p);
        }
        using (SolidBrush b = new SolidBrush(texto))
        using (StringFormat sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center })
            g.DrawString(Text, Font, b, new RectangleF(0, 0, Width, Height), sf);
    }
}

// Item de menu lateral
public class ItemMenu : DControl {
    public string Icone = "";
    public bool Selecionado;
    bool _sobre;
    public ItemMenu() { Cursor = Cursors.Hand; Height = 38; BackColor = DT.Lateral; Font = new Font(DT.FonteUI, 10f); }
    protected override void OnMouseEnter(EventArgs e) { _sobre = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { _sobre = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        if (Selecionado || _sobre) {
            using (GraphicsPath p = DT.Arredondado(new RectangleF(0, 0, Width - 1, Height - 1), 8))
            using (SolidBrush b = new SolidBrush(Selecionado ? Color.FromArgb(35, 40, 52) : Color.FromArgb(28, 32, 41))) g.FillPath(b, p);
        }
        Color c = Selecionado ? Color.White : Color.FromArgb(163, 171, 186);
        using (Font fi = new Font("Segoe MDL2 Assets", 11f))
        using (SolidBrush b = new SolidBrush(Selecionado ? DT.Destaque : c)) g.DrawString(Icone, fi, b, 10, (Height - 16) / 2f);
        using (Font ft = new Font(DT.FonteUI, 10f, Selecionado ? FontStyle.Bold : FontStyle.Regular))
        using (SolidBrush b = new SolidBrush(c))
        using (StringFormat sf = new StringFormat { LineAlignment = StringAlignment.Center, FormatFlags = StringFormatFlags.NoWrap, Trimming = StringTrimming.EllipsisCharacter })
            g.DrawString(Text, ft, b, new RectangleF(36, 0, Width - 40, Height), sf);
    }
}

// Etiqueta de status (EM ANDAMENTO, CONCLUÍDO...)
public class Selo : DControl {
    public Color CorFundo = Color.FromArgb(42, 29, 14);
    public Color CorTexto = Color.FromArgb(251, 146, 60);
    public Selo() { Font = new Font(DT.FonteUI, 8.5f, FontStyle.Bold); Height = 22; }
    public void Definir(string t, Color fundo, Color texto) {
        Text = t; CorFundo = fundo; CorTexto = texto;
        using (Graphics g = CreateGraphics()) Width = (int)g.MeasureString(t, Font).Width + 18;
        Invalidate();
    }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        if (string.IsNullOrEmpty(Text)) return;
        using (GraphicsPath p = DT.Arredondado(new RectangleF(0, 0, Width - 1, Height - 1), 5))
        using (SolidBrush b = new SolidBrush(CorFundo)) g.FillPath(b, p);
        using (SolidBrush b = new SolidBrush(CorTexto))
        using (StringFormat sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center })
            g.DrawString(Text, Font, b, new RectangleF(0, 0, Width, Height), sf);
    }
}

// Cartão de opção selecionável (modos de teste)
public class Opcao : DControl {
    public string Descricao = "";
    public bool Selecionado;
    public string Grupo = "";
    bool _sobre;
    public event EventHandler Escolhido;
    public Opcao() { Cursor = Cursors.Hand; Height = 46; BackColor = DT.Cartao; }
    protected override void OnMouseEnter(EventArgs e) { _sobre = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { _sobre = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }
    protected override void OnClick(EventArgs e) {
        if (!Enabled) return;
        if (Parent != null) foreach (Control c in Parent.Controls) { Opcao o = c as Opcao; if (o != null && o != this && o.Grupo == Grupo && o.Selecionado) { o.Selecionado = false; o.Invalidate(); } }
        Selecionado = true; Invalidate();
        if (Escolhido != null) Escolhido(this, EventArgs.Empty);
        base.OnClick(e);
    }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        Color fundo = Selecionado ? Color.FromArgb(30, 38, 62) : (_sobre ? Color.FromArgb(31, 35, 45) : Color.FromArgb(28, 32, 41));
        using (GraphicsPath p = DT.Arredondado(new RectangleF(0.5f, 0.5f, Width - 2, Height - 2), 9)) {
            using (SolidBrush b = new SolidBrush(fundo)) g.FillPath(b, p);
            using (Pen pn = new Pen(Selecionado ? DT.Destaque : Color.FromArgb(44, 50, 62), Selecionado ? 1.6f : 1f)) g.DrawPath(pn, p);
        }
        float cx = 14, cy = Height / 2f;
        using (Pen pn = new Pen(Selecionado ? DT.Destaque : DT.Apagado, 1.6f)) g.DrawEllipse(pn, cx, cy - 7, 14, 14);
        if (Selecionado) using (SolidBrush b = new SolidBrush(DT.Destaque)) g.FillEllipse(b, cx + 3.5f, cy - 3.5f, 7, 7);
        Color ct = Enabled ? DT.Texto : DT.Apagado;
        bool temDesc = !string.IsNullOrEmpty(Descricao) && Height >= 40;
        using (Font ft = new Font(DT.FonteUI, 10f, FontStyle.Bold))
        using (Font fd = new Font(DT.FonteUI, 8.75f))
        using (SolidBrush bt = new SolidBrush(ct))
        using (SolidBrush bd = new SolidBrush(DT.Suave))
        using (StringFormat sf = new StringFormat { FormatFlags = StringFormatFlags.NoWrap, Trimming = StringTrimming.EllipsisCharacter }) {
            if (temDesc) {
                g.DrawString(Text, ft, bt, new RectangleF(38, cy - 19, Width - 46, 20), sf);
                g.DrawString(Descricao, fd, bd, new RectangleF(38, cy + 1, Width - 46, 18), sf);
            } else {
                sf.LineAlignment = StringAlignment.Center;
                g.DrawString(Text, ft, bt, new RectangleF(38, 0, Width - 46, Height), sf);
            }
        }
    }
}

// Caixa de seleção escura
public class Marca : DControl {
    bool _v;
    public string Descricao = "";
    public event EventHandler Mudou;
    public bool Marcado { get { return _v; } set { if (_v != value) { _v = value; Invalidate(); if (Mudou != null) Mudou(this, EventArgs.Empty); } } }
    public Marca() { Cursor = Cursors.Hand; Height = 26; BackColor = DT.Cartao; }
    protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }
    protected override void OnClick(EventArgs e) { if (Enabled) Marcado = !Marcado; base.OnClick(e); }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        RectangleF cx = new RectangleF(2, (Height - 16) / 2f, 16, 16);
        using (GraphicsPath p = DT.Arredondado(cx, 4)) {
            if (_v) using (SolidBrush b = new SolidBrush(Enabled ? DT.Destaque : DT.Apagado)) g.FillPath(b, p);
            else using (Pen pn = new Pen(Enabled ? DT.Suave : DT.Trilho, 1.4f)) g.DrawPath(pn, p);
        }
        if (_v) using (Pen pn = new Pen(Color.White, 2f)) { pn.StartCap = LineCap.Round; pn.EndCap = LineCap.Round; g.DrawLines(pn, new PointF[] { new PointF(cx.X + 4, cx.Y + 8.5f), new PointF(cx.X + 7, cx.Y + 11.5f), new PointF(cx.X + 12.5f, cx.Y + 5) }); }
        using (Font ft = new Font(DT.FonteUI, 9.75f))
        using (Font fd = new Font(DT.FonteUI, 8.5f))
        using (SolidBrush bt = new SolidBrush(Enabled ? DT.Texto : DT.Apagado))
        using (SolidBrush bd = new SolidBrush(DT.Apagado))
        using (StringFormat sf = new StringFormat { LineAlignment = StringAlignment.Center, FormatFlags = StringFormatFlags.NoWrap, Trimming = StringTrimming.EllipsisCharacter }) {
            SizeF sz = g.MeasureString(Text, ft);
            g.DrawString(Text, ft, bt, new RectangleF(26, 0, Width - 28, Height), sf);
            if (!string.IsNullOrEmpty(Descricao)) g.DrawString(Descricao, fd, bd, new RectangleF(30 + sz.Width, 1, Math.Max(0, Width - 34 - sz.Width), Height), sf);
        }
    }
}

// Logotipo da barra lateral
public class Logo : DControl {
    public string Versao = "";
    public Logo() { BackColor = DT.Lateral; Height = 64; }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics; DT.Qualidade(g);
        RectangleF q = new RectangleF(6, 12, 34, 34);
        using (GraphicsPath p = DT.Arredondado(q, 9)) using (SolidBrush b = new SolidBrush(DT.Destaque)) g.FillPath(b, p);
        using (Pen pn = new Pen(Color.White, 2.3f)) {
            pn.LineJoin = LineJoin.Round; pn.StartCap = LineCap.Round; pn.EndCap = LineCap.Round;
            g.DrawLines(pn, new PointF[] { new PointF(12, 29), new PointF(17, 29), new PointF(20.5f, 21), new PointF(25.5f, 37), new PointF(29, 29), new PointF(34, 29) });
        }
        using (Font f1 = new Font(DT.FonteUI, 13f, FontStyle.Bold))
        using (Font f2 = new Font(DT.FonteUI, 8f))
        using (SolidBrush bw = new SolidBrush(Color.White))
        using (SolidBrush ba = new SolidBrush(DT.Destaque))
        using (SolidBrush bs = new SolidBrush(DT.Suave)) {
            g.DrawString("DIAG", f1, bw, 46, 10);
            SizeF s = g.MeasureString("DIAG", f1);
            g.DrawString("PC", f1, ba, 46 + s.Width - 7, 10);
            g.DrawString("por Danilo Américo", f2, bs, 47, 32);
        }
    }
}
