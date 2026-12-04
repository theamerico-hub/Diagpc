#!/bin/sh
# Compila o DiagPC.exe (.NET Framework 4.x, WinForms) com o Mono mcs.
set -e
cd "$(dirname "$0")"
RES=""
for f in recursos/gpu.html recursos/vram.html recursos/guia.html recursos/uso.html recursos/uso.mp4; do RES="$RES -resource:$f,$(basename $f)"; done
for f in smartctl.exe memtest_vulkan.exe avx_stress.exe; do RES="$RES -resource:recursos/$f,ferramentas/$f"; done
for f in recursos/lhm/*.dll; do RES="$RES -resource:$f,lhm/$(basename $f)"; done
# Referências do .NET Framework 4.8 (github.com/mono/reference-assemblies) para não usar APIs que só existem no Mono
REF=${REF48:-$(pwd)/ref48}
if [ ! -f "$REF/mscorlib.dll" ]; then rm -rf /tmp/refasm && git clone -q --depth 1 --filter=blob:none --sparse https://github.com/mono/reference-assemblies.git /tmp/refasm && (cd /tmp/refasm && git sparse-checkout set v4.8) && cp -r /tmp/refasm/v4.8 "$REF"; fi
# Envio de log pelo Telegram: exe/telegram.cfg (fora do Git) com o token do bot na 1a linha e o chat_id na 2a
rm -f /tmp/diagpc_suporte.cfg
if [ -f telegram.cfg ]; then
  python3 -c "import base64,sys;k=b'DiagPC-Danilo-Americo';d=open('telegram.cfg','rb').read().strip().replace(b'\r',b'');print(base64.b64encode(bytes(c^k[i%len(k)] for i,c in enumerate(d))).decode())" > /tmp/diagpc_suporte.cfg
  RES="$RES -resource:/tmp/diagpc_suporte.cfg,suporte.cfg"; echo "Envio de log pelo Telegram: ATIVADO"
else echo "Envio de log pelo Telegram: desativado (sem exe/telegram.cfg)"; fi
mcs -nologo -nostdlib -lib:"$REF" -lib:"$REF/Facades" -r:mscorlib.dll -target:winexe -platform:anycpu -optimize+ -out:DiagPC.exe -win32icon:recursos/icone.ico \
  -r:System.dll -r:System.Core.dll -r:System.Drawing.dll -r:System.Windows.Forms.dll -r:System.Management.dll \
  -r:System.Web.Extensions.dll -r:Microsoft.CSharp.dll -r:System.Xml.dll \
  $RES src/*.cs
ls -l DiagPC.exe

# versao.json (lido pela atualização automática) e pacote para distribuir
VER=$(grep -o 'Versao = "[^"]*"' src/Motor.cs | cut -d'"' -f2)
SHA=$(sha256sum DiagPC.exe | cut -d' ' -f1)
TAM=$(stat -c %s DiagPC.exe)
NOTAS=$(cat notas.txt 2>/dev/null | head -1)
python3 -c "import json,sys;print(json.dumps({'versao':sys.argv[1],'sha256':sys.argv[2],'tamanho':int(sys.argv[3]),'notas':sys.argv[4]},ensure_ascii=False,indent=1))" "$VER" "$SHA" "$TAM" "$NOTAS" > versao.json
rm -rf /tmp/diagpc_pacote && mkdir -p /tmp/diagpc_pacote/DiagPC/licencas dist
cp DiagPC.exe /tmp/diagpc_pacote/DiagPC/ && cp recursos/guia.html /tmp/diagpc_pacote/DiagPC/Guia-DiagPC.html && cp LEIA-ME.txt /tmp/diagpc_pacote/DiagPC/ && cp licencas/* /tmp/diagpc_pacote/DiagPC/licencas/
rm -f dist/DiagPC-$VER.zip && (cd /tmp/diagpc_pacote && zip -q -r -9 "$OLDPWD/dist/DiagPC-$VER.zip" DiagPC)
echo "Versão $VER -> dist/DiagPC-$VER.zip"
