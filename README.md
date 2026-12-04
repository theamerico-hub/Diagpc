# DiagPC

Diagnóstico e teste de estresse de hardware para Windows 10/11, num programa só.
Você deixa rodando por 10 a 30 minutos e no final ele gera um relatório com os problemas encontrados:
superaquecimento, erro de memória, SSD/HD com defeito, placa de vídeo travando, desligamentos
inesperados, telas azuis e mais.

Feito por **Danilo Américo**.

## Como rodar

Abra o PowerShell e cole:

```powershell
irm https://raw.githubusercontent.com/theamerico-hub/Diagpc/main/iniciar.ps1 | iex
```

O comando baixa o DiagPC para `C:\DiagPC`, mostra a versão carregada e abre a interface gráfica como
administrador. Os relatórios ficam em `C:\DiagPC\Relatorios`.

A janela mostra medidores ao vivo (CPU, GPU, memória, fonte +12V ou bateria), a barra de etapas, o gráfico de
temperaturas, a tabela de sensores (tensões, ventoinhas, PCIe, latência) e os achados/log. Antes de começar você
escolhe o tipo de teste e os extras (**Padrão** = como nas versões anteriores, **Tudo** = todos os extras).
Para usar no console (texto): `DiagPC.ps1 -Console`.

Para usar no pendrive, baixe o repositório (Code > Download ZIP) e clique duas vezes em `Iniciar-DiagPC.bat`.

## Modos

| Modo | Tempo | Uso |
|---|---|---|
| Rápido | ~10 min | triagem (sem teste de VRAM) |
| Completo | ~35 min | "desliga sozinho", "trava" |
| Personalizado | você escolhe | testes longos ou só alguns testes |
| Só diagnóstico | ~2 min | logs, SMART e inventário, sem estresse |
| Só placa de vídeo – VRAM | ~10 min | teste da memória de vídeo com resultado PASS/FAIL |
| Só placa de vídeo – VRAM gradual | ~8 min | enche a VRAM aos poucos e registra onde a placa trava |
| Só placa de vídeo – Completo | ~20 min | VRAM + estresse da GPU |
| Modo vigia | horas | só monitora (sem estresse) e registra o que acontecia quando o PC travou |
| Simular uso | 2 h ou mais | ciclos de navegação, vídeo, escritório, jogo leve, picos e ocioso; pega congelamentos e diz em qual situação o defeito aparece |

Na interface: botões **Pular etapa** e **Parar** (gera relatório parcial). No console: tecla **P** pula a etapa e **Ctrl+C** interrompe.

## O que é testado

- **Temperaturas** de CPU, GPU e disco em repouso e sob carga, e queda de clock (throttling)
- **Processador:** estresse em todos os núcleos com conferência dos cálculos (detecta instabilidade)
- **Memória RAM:** padrões de bits em ~75% da memória livre
- **SSD/HD:** gravação e leitura sem cache, com conferência dos dados e da velocidade
- **Memória de vídeo (VRAM):** teste padrão de 5 minutos do memtest_vulkan com resultado **PASS/FAIL**
  (estilo MATS/MODS); se o Vulkan não funcionar, usa um teste WebGL2 pelo navegador
- **Placa de vídeo:** estresse WebGL em tela cheia; detecta travamento do driver
- **CPU + GPU juntos:** testa a fonte
- **Saúde dos discos em %** (estilo HD Sentinel), com o motivo da redução
- **Logs do Windows:** desligamentos inesperados, tela azul (com o código e a provável causa),
  erros de hardware WHEA, erros de disco, driver de vídeo reiniciando, programas travando
- Bateria, drivers com erro, pouca RAM, disco cheio, Windows em HD mecânico

**Se o PC desligar no meio do teste**, ligue e rode o DiagPC de novo: ele mostra em qual etapa e com
qual temperatura o PC desligou (ajuda a separar superaquecimento de problema de fonte).

## Extras (opcionais)

| Extra | O que faz |
|---|---|
| Tensões e ventoinhas | +12V/+5V/+3,3V e Vcore pela placa-mãe (padrão ATX ±5%, queda sob carga) e RPM de cada ventoinha (parada, não acelera) |
| CPU pesado (AVX2) | troca o estresse da CPU por um programa nativo com AVX2/FMA que esquenta como o Prime95 e confere os cálculos |
| Latência (travadinhas) | 40 s medindo picos de latência e % de DPC/interrupções (áudio estalando, travadinhas) |
| PCIe, XMP e overclock | largura/geração do link PCIe da GPU e do NVMe, XMP ativo, BCLK alterado, programas de overclock abertos |
| SSD 4K aleatório | leitura e escrita 4K fila 1 (estilo CrystalDiskMark) com latência de pico |
| RAM completa no boot | no fim agenda o Diagnóstico de Memória do Windows (100% da RAM) e reinicia; na próxima execução mostra PASS/FAIL |
| Bateria real | 10 min na bateria medindo consumo, quedas bruscas e autonomia estimada |
| Antes e depois | compara com o último teste do mesmo PC (temperaturas, velocidades, problemas) |

**Laudo PDF:** depois do teste, o botão *Laudo PDF* gera um laudo para o cliente (dados da sua empresa e
logotipo em *Configurações*; cliente, OS e observações na hora).

## Teste de VRAM (PASS/FAIL)

Usa o [memtest_vulkan](https://github.com/GpuZelenograd/memtest_vulkan), feito por uma oficina de reparo de
placas de vídeo. Ele grava e confere padrões na maior parte da VRAM livre e dá o veredito do teste padrão de
5 minutos. O relatório mostra um quadro **PASS** (verde) ou **FAIL** (vermelho) com a quantidade testada.

- **FAIL:** erros na memória de vídeo, ou a placa travou durante o teste.
- **INCONCLUSIVO:** o teste foi interrompido antes dos 5 minutos.
- Só roda em placa dedicada (NVIDIA, AMD, Intel Arc). Vídeo integrado usa a RAM do sistema.
- O log completo fica em `vram_memtest_vulkan.txt`, na pasta do relatório.

Diferença para o MATS/MODS: eles dão boot fora do Windows e testam 100% da VRAM. Dentro do Windows, o sistema e o
driver reservam uma parte da memória, então nenhum programa cobre tudo; o relatório mostra a porcentagem testada.

## Saúde do disco (%)

| Disco | Como é calculado |
|---|---|
| SSD NVMe | 100% − desgaste informado pelo SSD, limitado pela área reserva; erros de mídia descontam |
| SSD SATA | estatística padrão de desgaste ou atributo de vida útil do fabricante (231, 202, 169, 233, 177…) |
| HD | parte de 100% e desconta setores realocados (5), pendentes (197), incorrigíveis (198) e erros reportados (187) |

90–100% Excelente · 80–89% Boa · 50–79% Atenção · abaixo de 50% Ruim.
Erros de CRC (cabo SATA) são avisados à parte e não reduzem a saúde.
É uma estimativa própria, não o algoritmo do HD Sentinel, então os números podem diferir um pouco.

## Componentes de terceiros

- [LibreHardwareMonitor](https://github.com/LibreHardwareMonitor/LibreHardwareMonitor) v0.9.6 (MPL-2.0),
  baixado do GitHub oficial na primeira execução, para ler as temperaturas.
- [PawnIO](https://github.com/namazso/PawnIO.Setup) 2.1.0: driver assinado que o LibreHardwareMonitor usa para ler
  CPU e placa-mãe. O DiagPC instala sozinho quando precisa e remove no fim do teste (ou mantém, se marcado em Configurações). Substitui o antigo WinRing0, que o
  Windows Defender bloqueia; se um DiagPC antigo deixou o WinRing0 no PC, ele é removido automaticamente.
- [memtest_vulkan](https://github.com/GpuZelenograd/memtest_vulkan) v0.5.0 – `ferramentas/memtest_vulkan.exe`
  (licença zlib, © GpuZelenograd).
- `ferramentas/avx_stress.exe`: estresse AVX2 próprio do DiagPC (código em `fonte/avx_stress.c`).
- [smartmontools](https://www.smartmontools.org/) 7.4 – `ferramentas/smartctl.exe` (GPL-2.0, licença em
  `ferramentas/smartmontools-COPYING.txt`; código-fonte em https://github.com/smartmontools/smartmontools).

## Limitações

- O teste de RAM cobre a memória livre do Windows, não 100% dos endereços. Para confirmar um pente com
  defeito, use o MemTest86.
- O estresse de CPU esquenta menos que o Prime95 com AVX.
- Sem o driver PawnIO (se você recusar a instalação), a temperatura da CPU pode não aparecer; o resto funciona.
