#!/bin/sh
# Compila o DiagPC.exe (.NET Framework 4.x, WinForms) com o Mono mcs.
set -e
cd "$(dirname "$0")"
RES=""
for f in recursos/gpu.html recursos/vram.html; do RES="$RES -resource:$f,$(basename $f)"; done
for f in smartctl.exe memtest_vulkan.exe avx_stress.exe; do RES="$RES -resource:recursos/$f,ferramentas/$f"; done
for f in recursos/lhm/*.dll; do RES="$RES -resource:$f,lhm/$(basename $f)"; done
# Referências do .NET Framework 4.8 (github.com/mono/reference-assemblies) para não usar APIs que só existem no Mono
REF=${REF48:-$(pwd)/ref48}
if [ ! -f "$REF/mscorlib.dll" ]; then rm -rf /tmp/refasm && git clone -q --depth 1 --filter=blob:none --sparse https://github.com/mono/reference-assemblies.git /tmp/refasm && (cd /tmp/refasm && git sparse-checkout set v4.8) && cp -r /tmp/refasm/v4.8 "$REF"; fi
mcs -nologo -nostdlib -lib:"$REF" -lib:"$REF/Facades" -r:mscorlib.dll -target:winexe -platform:anycpu -optimize+ -out:DiagPC.exe -win32icon:recursos/icone.ico \
  -r:System.dll -r:System.Core.dll -r:System.Drawing.dll -r:System.Windows.Forms.dll -r:System.Management.dll \
  -r:System.Web.Extensions.dll -r:Microsoft.CSharp.dll -r:System.Xml.dll \
  $RES src/*.cs
ls -l DiagPC.exe
