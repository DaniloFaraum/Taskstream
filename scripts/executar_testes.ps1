# TaskStream - Item 6: executa TODOS os testes automatizados e grava o relatório em docs\testes\resultado_execucao.txt
# Uso (na pasta do Item 6):  powershell -ExecutionPolicy Bypass -File scripts\executar_testes.ps1
# Pré-requisitos: Docker Desktop, Go 1.23+, Flutter 3.16+. O e2e roda se a API estiver no ar em http://localhost:8086.
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root 'docs\testes\resultado_execucao.txt'
$log = New-Object System.Collections.Generic.List[string]
function Say($s) { Write-Host $s; $log.Add($s) }
function Count($lines, $pattern) { @($lines | Select-String -Pattern $pattern).Count }

Say "TaskStream - execução dos testes automatizados (Item 6)"
Say ("Data: " + (Get-Date -Format 'dd/MM/yyyy HH:mm'))
Say ("Go: " + (go version))
Say ("Flutter: " + ((flutter --version 2>&1 | Select-Object -First 1) -join ''))
Say ""

Set-Location $root
Say "== Banco (PostgreSQL 16 em container)"
docker compose up -d db 2>&1 | Out-Null
Start-Sleep -Seconds 8
Say ((docker ps --filter name=taskstream6-db --format '{{.Names}} {{.Status}}') -join '')

Say ""
Say "== Backend Go (go vet + go test -race)"
Set-Location (Join-Path $root 'backend')
$env:GOTOOLCHAIN = 'local'
$vet = go vet ./... 2>&1
Say ("go vet: " + $(if ($LASTEXITCODE -eq 0) { 'sem problemas' } else { 'PROBLEMAS: ' + ($vet -join ' ') }))
$env:CGO_ENABLED = '1'
$go = go test -race -count=1 -v ./... 2>&1
$goPass = Count $go '^--- PASS'; $goFail = Count $go '^--- FAIL'; $goSkip = Count $go '^--- SKIP'
Say "go test: $goPass passaram, $goFail falharam, $goSkip pulados"
$go | Select-String '^--- (FAIL|SKIP)' | ForEach-Object { Say ("  " + $_.Line) }

Say ""
Say "== App Flutter (analyze + test)"
Set-Location (Join-Path $root 'mobile')
flutter pub get 2>&1 | Out-Null
$an = flutter analyze --no-pub 2>&1
Say ("flutter analyze: " + (($an | Select-Object -Last 1) -join ''))
$ft = flutter test --no-pub --reporter expanded 2>&1
$last = ($ft | Select-String -Pattern 'All tests passed|Some tests failed' | Select-Object -Last 1)
$sum = ($ft | Select-String -Pattern '^\d\d:\d\d \+\d+' | Select-Object -Last 1)
Say ("flutter test: " + $(if ($sum) { $sum.Line } else { '?' }))
$ft | Select-String -Pattern '\[E\]$' | ForEach-Object { Say ("  FALHA: " + $_.Line) }

Say ""
Say "== E2E (app Flutter contra a API real em :8086)"
$up = $false
try { Invoke-WebRequest -UseBasicParsing http://localhost:8086/ -TimeoutSec 3 | Out-Null; $up = $true } catch {}
if ($up) {
  $e2e = flutter test --no-pub --dart-define=TS_API_URL=http://localhost:8086 test/e2e_api_test.dart 2>&1
  Say ("e2e: " + (($e2e | Select-Object -Last 1) -join ''))
} else {
  Say "e2e: PULADO (suba a API com 'cd backend; go run .' e rode de novo)"
}

Set-Location $root
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $out) | Out-Null
$log | Set-Content -Encoding UTF8 $out
Write-Host ""
Write-Host "Relatório gravado em $out"
