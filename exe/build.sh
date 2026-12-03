#!/bin/sh
# Compila o DiagPC.exe (.NET Framework 4.x, WinForms) com o Mono mcs.
set -e
cd "$(dirname "$0")"
RES=""
for f in recursos/gpu.html recursos/vram.html; do RES="$RES -resource:$f,$(basename $f)"; done
for f in smartctl.exe memtest_vulkan.exe avx_stress.exe; do RES="$RES -resource:recursos/$f,ferramentas/$f"; done
for f in recursos/lhm/*.dll; do RES="$RES -resource:$f,lhm/$(basename $f)"; done
mcs -nologo -target:winexe -platform:anycpu -optimize+ -out:DiagPC.exe -win32icon:recursos/icone.ico \
  -r:System.dll -r:System.Core.dll -r:System.Drawing.dll -r:System.Windows.Forms.dll -r:System.Management.dll \
  -r:System.Web.Extensions.dll -r:Microsoft.CSharp.dll -r:System.Xml.dll \
  $RES src/*.cs
ls -l DiagPC.exe
