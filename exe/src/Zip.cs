using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Text;

namespace DiagPCApp {
    // Gravador de .zip simples (Deflate do System.dll), para não depender do System.IO.Compression.FileSystem.
    public class ZipSimples : IDisposable {
        class Item { public string Nome; public uint Crc; public long Comp, Orig, Pos; public ushort Hora, Data; }
        readonly FileStream fs; readonly List<Item> itens = new List<Item>();
        static readonly uint[] Tab = CriarTab();
        static uint[] CriarTab() { uint[] t = new uint[256]; for (uint i = 0; i < 256; i++) { uint c = i; for (int k = 0; k < 8; k++) c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1; t[i] = c; } return t; }
        static uint Crc(byte[] b) { uint c = 0xFFFFFFFF; foreach (byte x in b) c = Tab[(c ^ x) & 0xFF] ^ (c >> 8); return c ^ 0xFFFFFFFF; }

        public ZipSimples(string arquivo) { fs = new FileStream(arquivo, FileMode.Create, FileAccess.Write); }

        public void Adicionar(string nome, byte[] dados) {
            byte[] comp;
            using (MemoryStream m = new MemoryStream()) { using (DeflateStream d = new DeflateStream(m, CompressionMode.Compress, true)) d.Write(dados, 0, dados.Length); comp = m.ToArray(); }
            DateTime t = DateTime.Now;
            Item it = new Item { Nome = nome.Replace('\\', '/'), Crc = Crc(dados), Comp = comp.Length, Orig = dados.Length, Pos = fs.Position,
                Hora = (ushort)((t.Hour << 11) | (t.Minute << 5) | (t.Second / 2)), Data = (ushort)(((t.Year - 1980) << 9) | (t.Month << 5) | t.Day) };
            byte[] n = Encoding.UTF8.GetBytes(it.Nome);
            BinaryWriter w = new BinaryWriter(fs);
            w.Write(0x04034b50u); w.Write((ushort)20); w.Write((ushort)0x0800); w.Write((ushort)8); w.Write(it.Hora); w.Write(it.Data);
            w.Write(it.Crc); w.Write((uint)it.Comp); w.Write((uint)it.Orig); w.Write((ushort)n.Length); w.Write((ushort)0); w.Write(n); w.Write(comp);
            w.Flush();
            itens.Add(it);
        }
        public void AdicionarTexto(string nome, string texto) { byte[] b = Encoding.UTF8.GetBytes(texto); byte[] bom = { 0xEF, 0xBB, 0xBF }; byte[] r = new byte[b.Length + 3]; bom.CopyTo(r, 0); b.CopyTo(r, 3); Adicionar(nome, r); }
        public void AdicionarArquivo(string caminho, string nome) {
            try {
                if (!File.Exists(caminho)) return;
                using (FileStream f = new FileStream(caminho, FileMode.Open, FileAccess.Read, FileShare.ReadWrite)) using (MemoryStream m = new MemoryStream()) { f.CopyTo(m); Adicionar(nome, m.ToArray()); }
            } catch { }
        }
        public void Dispose() {
            BinaryWriter w = new BinaryWriter(fs);
            long ini = fs.Position;
            foreach (Item it in itens) {
                byte[] n = Encoding.UTF8.GetBytes(it.Nome);
                w.Write(0x02014b50u); w.Write((ushort)20); w.Write((ushort)20); w.Write((ushort)0x0800); w.Write((ushort)8); w.Write(it.Hora); w.Write(it.Data);
                w.Write(it.Crc); w.Write((uint)it.Comp); w.Write((uint)it.Orig); w.Write((ushort)n.Length); w.Write((ushort)0); w.Write((ushort)0);
                w.Write((ushort)0); w.Write((ushort)0); w.Write(0u); w.Write((uint)it.Pos); w.Write(n);
            }
            long fim = fs.Position;
            w.Write(0x06054b50u); w.Write((ushort)0); w.Write((ushort)0); w.Write((ushort)itens.Count); w.Write((ushort)itens.Count); w.Write((uint)(fim - ini)); w.Write((uint)ini); w.Write((ushort)0);
            w.Flush(); fs.Dispose();
        }
    }
}
