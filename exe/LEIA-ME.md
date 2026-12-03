# DiagPC.exe (versão de teste)

Versão em C# (.NET Framework 4.x, WinForms) do DiagPC, com a mesma interface da versão PowerShell.
A versão PowerShell (`DiagPC.ps1` + `iniciar.ps1`) continua sendo a principal e não foi alterada.

- **Portátil:** um único `DiagPC.exe`, sem instalação. Pede administrador ao abrir.
- Já leva dentro: LibreHardwareMonitor 0.9.6, smartctl 7.4, memtest_vulkan 0.5.0, avx_stress, páginas de teste de GPU/VRAM.
- Relatórios em `Relatorios\` ao lado do .exe (ou na Área de Trabalho se a pasta não for gravável).
- Configurações (empresa, logotipo, técnico) em `config.json` ao lado do .exe.
- Ferramentas extraídas em `%LOCALAPPDATA%\DiagPC`.

Compilar (Linux com Mono): `./build.sh`
