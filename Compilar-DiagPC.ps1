<#
===============================================================================
 Compilar-DiagPC.ps1  -  gera o DiagPC.exe profissional
 feito por Danilo Americo
-------------------------------------------------------------------------------
 - Compila o DiagPC.ps1 para .exe usando o modulo ps2exe
 - Grava metadados no .exe (nome, empresa, produto, versao, copyright, icone)
 - Embute manifesto de elevacao (pede Administrador ao abrir)
 - A versao e lida automaticamente da linha $VersaoDiag do DiagPC.ps1

 Uso:
   powershell -ExecutionPolicy Bypass -File .\Compilar-DiagPC.ps1
   .\Compilar-DiagPC.ps1 -ComConsole     # mantem a janela de console (debug)

 Requisitos: Windows PowerShell 5.1+ e internet na 1a vez (instala o ps2exe).
 Observacao: o DiagPC.exe continua precisando da pasta 'ferramentas' ao lado.
===============================================================================
#>

[CmdletBinding()]
param(
    [switch]$ComConsole,                 # por padrao compila sem console (GUI limpa)
    [string]$Entrada = "$PSScriptRoot\DiagPC.ps1",
    [string]$Saida   = "$PSScriptRoot\DiagPC.exe",
    [string]$Icone   = "$PSScriptRoot\DiagPC.ico"
)

$ErrorActionPreference = 'Stop'

Write-Host 'DiagPC - compilacao do executavel' -ForegroundColor Cyan
Write-Host ('=' * 50) -ForegroundColor DarkCyan

if (-not (Test-Path $Entrada)) { throw "Nao encontrei $Entrada" }

# --- Garante o modulo ps2exe ---
if (-not (Get-Module -ListAvailable -Name ps2exe)) {
    Write-Host 'Instalando o modulo ps2exe (CurrentUser)...' -ForegroundColor Yellow
    try { Set-PSRepository -Name PSGallery -InstallationPolicy Trusted -ErrorAction SilentlyContinue } catch {}
    Install-Module ps2exe -Scope CurrentUser -Force -AllowClobber
}
Import-Module ps2exe -ErrorAction Stop

# --- Le a versao do proprio DiagPC.ps1 ($VersaoDiag = 'x.y.z') ---
$versao = '1.0.0'
$m = Select-String -Path $Entrada -Pattern "VersaoDiag\s*=\s*'([^']+)'" -ErrorAction SilentlyContinue | Select-Object -First 1
if ($m) { $versao = $m.Matches[0].Groups[1].Value }
# ps2exe espera 4 campos (x.y.z.w)
$verExe = $versao
while (($verExe -split '\.').Count -lt 4) { $verExe += '.0' }
$ano = (Get-Date).Year

Write-Host ("Entrada : {0}" -f $Entrada)
Write-Host ("Saida   : {0}" -f $Saida)
Write-Host ("Versao  : {0}  (exe {1})" -f $versao, $verExe)
Write-Host ("Icone   : {0}" -f $(if (Test-Path $Icone) { $Icone } else { '(sem icone)' }))
Write-Host ("Console : {0}" -f $(if ($ComConsole) { 'sim' } else { 'nao (GUI)' }))
Write-Host ''

# --- Parametros de compilacao (metadados + manifesto admin) ---
$params = @{
    inputFile   = $Entrada
    outputFile  = $Saida
    title       = 'DiagPC'
    description = 'DiagPC - Diagnostico e teste de hardware'
    company     = 'Danilo Americo'
    product     = 'DiagPC'
    copyright   = "(c) $ano Danilo Americo"
    version     = $verExe
    requireAdmin = $true          # <- manifesto: pede Administrador ao abrir
    x64         = $true
}
if (Test-Path $Icone)  { $params.iconFile  = $Icone }
if (-not $ComConsole)  { $params.noConsole = $true }

Invoke-PS2EXE @params

if (Test-Path $Saida) {
    $tam = (Get-Item $Saida).Length / 1MB
    Write-Host ''
    Write-Host ('OK! {0} gerado ({1:N1} MB).' -f (Split-Path $Saida -Leaf), $tam) -ForegroundColor Green
    Write-Host 'Dica: deixe a pasta "ferramentas" na mesma pasta do .exe.' -ForegroundColor DarkGray
} else {
    throw 'A compilacao nao gerou o executavel.'
}
