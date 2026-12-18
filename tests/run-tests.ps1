# run-tests.ps1 - tests for launcher\warp-pool.ps1 with no external module (Windows PowerShell 5.1+).
# Runs on a throwaway state folder: no tunnel, no network, no wireproxy. The functions that touch
# processes or the network (Measure-Slot, Test-SlotProcess, Test-Port, Start/Stop-SlotProcess)
# are replaced by stubs after the script is loaded with WPOOL_LIB_ONLY=1.
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1
# Exit code: 0 = all passed, 1 = at least one failure.
$ErrorActionPreference = 'Stop'
# v2.66.1: um launcher aberto exporta WPOOL_* para os filhos, e esses valores vencem o config.env do
# estado de teste. Sem limpar, o teste do teto lia WPOOL_MAX=16 do ambiente e falhava.
Get-ChildItem Env: | Where-Object { $_.Name -match '^(WPOOL_|POOL_)' } | ForEach-Object { Remove-Item ('Env:' + $_.Name) -ErrorAction SilentlyContinue }
$repo = Split-Path -Parent $PSScriptRoot
$poolScript = Join-Path $repo 'launcher\warp-pool.ps1'
$fixture = Join-Path $PSScriptRoot 'fixtures\rotation-history-2026-11-26.jsonl'
$script:fails = 0
$script:passes = 0
function Check([string]$name, [bool]$cond, [string]$detail = '') {
  if ($cond) { $script:passes++; Write-Host ('  ok    ' + $name) }
  else { $script:fails++; Write-Host ('  FALHA ' + $name + $(if ($detail) { '  -> ' + $detail } else { '' })) -ForegroundColor Red }
}
function New-TestState {
  $d = Join-Path ([IO.Path]::GetTempPath()) ('wpool-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
  New-Item -ItemType Directory -Force -Path (Join-Path $d 'pool\claims') | Out-Null
  New-Item -ItemType Directory -Force -Path (Join-Path $d 'instances\egress') | Out-Null
  return $d
}

# ---- 0. syntax of every .ps1 in the repo --------------------------------------------------------
Write-Host 'sintaxe'
foreach ($f in @(Get-ChildItem -LiteralPath $repo -Recurse -Filter '*.ps1' -File | Where-Object { $_.FullName -notmatch '\\node_modules\\' })) {
  $e = $null
  [void][Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$e)
  Check ('parse ' + $f.FullName.Substring($repo.Length + 1)) ($e.Count -eq 0) (@($e | Select-Object -First 1 | ForEach-Object { $_.Message + ' @' + $_.Extent.StartLineNumber }) -join '')
}
# PowerShell blocks embedded in the launcher (#>>>OC_X_PS ... #>>>OC_ENDX).
$bat = Join-Path $repo 'launcher\OpenCode Infinite.bat'
$lines = [IO.File]::ReadAllLines($bat)
for ($i = 0; $i -lt $lines.Count; $i++) {
  if ($lines[$i] -match '^#>>>(OC_[A-Z]+?)(_PS)?$' -and $lines[$i] -notmatch '^#>>>OC_END') {
    $tag = $Matches[1]
    $end = -1
    for ($j = $i + 1; $j -lt $lines.Count; $j++) { if ($lines[$j] -match '^#>>>') { $end = $j; break } }
    if ($end -lt 0) { continue }
    if ($lines[$end] -notmatch '^#>>>OC_END') { continue }
    $code = ($lines[($i + 1)..($end - 1)]) -join "`n"
    $e = $null
    [void][Management.Automation.Language.Parser]::ParseInput($code, [ref]$null, [ref]$e)
    Check ('parse bloco ' + $tag + ' do launcher') ($e.Count -eq 0) (@($e | Select-Object -First 1 | ForEach-Object { $_.Message + ' @+' + $_.Extent.StartLineNumber }) -join '')
  }
}

# ---- load warp-pool.ps1 as a library ------------------------------------------------------------
$st = New-TestState
$env:WPOOL_LIB_ONLY = '1'
. $poolScript -State $st -Action status
$env:WPOOL_LIB_ONLY = ''
# Stubs: no process, no network.
$script:fakeTrace = @{}
function Test-SlotProcess($s) { return $true }
function Test-Port([int]$port) { return $true }
function Start-SlotProcess([int]$n) { throw 'Start-SlotProcess must not run in tests' }
function Stop-SlotProcess([int]$n) { return $true }
function Measure-Slot($s, [int]$timeoutSec = 8) {
  $ip = [string]$s.ip
  if ($script:fakeTrace.ContainsKey([int]$s.slot)) { $ip = $script:fakeTrace[[int]$s.slot] }
  return @{ ok = $true; reason = ''; trace = [pscustomobject]@{ ip = $ip; colo = 'GRU'; warp = 'on' } }
}
$BurnedTtlHours = 1000000   # the fixture is from 26/11: keep it inside the window
function Set-TestSlot([int]$n, [string]$ip, $owner = $null) {
  $s = Get-Slot $n
  $s.ip = $ip; $s.health = 'up'; $s.colo = 'GRU'; $s.warp = 'on'; $s.owner = $owner; $s.pid = 4242
  if ($s.PSObject.Properties['ipSince']) { $s.ipSince = (Get-Date).AddSeconds(-30).ToString('o') }
  else { $s | Add-Member -NotePropertyName ipSince -NotePropertyValue ((Get-Date).AddSeconds(-30).ToString('o')) }
  Save-Slot $s
}

# ---- 1. Get-Family -------------------------------------------------------------------------------
Write-Host 'familia'
Check 'bac5 243c' ((Get-Family '2a09:bac5:f43:243c::39c:4') -eq '2a09:bac5:*:243c::39c') (Get-Family '2a09:bac5:f43:243c::39c:4')
Check 'bac1 36a8' ((Get-Family '2a09:bac1:1140:36a8::39c:2') -eq '2a09:bac1:*:36a8::39c')
Check 'hextet 3 nao conta' ((Get-Family '2a09:bac5:f41:297d::422:3d') -eq (Get-Family '2a09:bac5:f47:297d::422:76'))
Check 'sufixo diferente = familia diferente' ((Get-Family '2a09:bac1:1160:36a8::4d1:45') -ne (Get-Family '2a09:bac1:1160:36a8::39c:2'))
Check 'interface completa' ((Get-Family '2001:db8:1:2:3:4:5:6') -eq '2001:db8:*:2::3:4:5') (Get-Family '2001:db8:1:2:3:4:5:6')
Check 'ipv4 = vazio' ((Get-Family '104.28.1.1') -eq '')
Check 'lixo = vazio' ((Get-Family 'nada') -eq '')

# ---- 2. seeding from the 26/11 history ----------------------------------------------------------
Write-Host 'memoria de familias (historico de 26/11)'
Copy-Item -LiteralPath $fixture -Destination (Join-Path $poolDir 'rotation-history.jsonl')
$fams = Read-Families
Check 'semeou families-v2.json' (Test-Path -LiteralPath $familiesFile)
Check '36a8::39c queimada' (Test-FamilyBad '2a09:bac1:1100:36a8::39c:1')
Check '243c::39c queimada (as duas ultimas foram rapidas)' (Test-FamilyBad '2a09:bac5:f40:243c::39c:1')
Check '297d::422 boa' (-not (Test-FamilyBad '2a09:bac5:f40:297d::422:1'))
Check '1c8c::2d8 boa' (-not (Test-FamilyBad '2a09:bac5:f40:1c8c::2d8:1'))
$s297 = Get-FamilyScore '2a09:bac5:f40:297d::422:1'
$s243 = Get-FamilyScore '2a09:bac5:f40:243c::39c:1'
$s36 = Get-FamilyScore '2a09:bac1:1100:36a8::39c:1'
Check 'nota 297d > 243c > 36a8' ($s297 -gt $s243 -and $s243 -gt $s36) ("297d=$s297 243c=$s243 36a8=$s36")
Check 'familia desconhecida nota 0' ((Get-FamilyScore '2a09:dead:1:2::3:4') -eq 0)

# ---- 3. burned rule ----------------------------------------------------------------------------
Write-Host 'regra de queimada'
function Set-Outcomes([string]$fam, [string[]]$seq) {
  $all = Read-Families
  $q = @(); $g = @(); $t = (Get-Date).AddMinutes(-60)
  foreach ($k in $seq) { $t = $t.AddMinutes(5); if ($k -eq 'q') { $q += $t.ToString('o') } else { $g += $t.ToString('o') } }
  $all[$fam] = [ordered]@{ quick = $q; good = $g }
  Write-Json $familiesFile $all
}
Set-Outcomes '2001:db8:*:1::1' @('q', 'q');      Check 'q q = queimada' (Test-FamilyBad '2001:db8:0:1::1:9')
Set-Outcomes '2001:db8:*:1::1' @('q', 'q', 'g'); Check 'q q g = liberada por um IP que durou' (-not (Test-FamilyBad '2001:db8:0:1::1:9'))
Set-Outcomes '2001:db8:*:1::1' @('g', 'g', 'q', 'q'); Check 'g g q q = queimada (voltou a queimar)' (Test-FamilyBad '2001:db8:0:1::1:9')
Set-Outcomes '2001:db8:*:1::1' @('q');           Check 'uma queda so nao queima' (-not (Test-FamilyBad '2001:db8:0:1::1:9'))

# ---- 4. dedupe key ----------------------------------------------------------------------------
Write-Host 'dedupe'
$FamilyDedupe = 1
Check 'mesma familia = mesma chave' ((DedupeKey '2a09:bac5:f42:243c::39c:1') -eq (DedupeKey '2a09:bac5:f43:243c::39c:4'))
$FamilyDedupe = 0
Check 'sem dedupe por familia = IP inteiro' ((DedupeKey '2a09:bac5:f42:243c::39c:1') -ne (DedupeKey '2a09:bac5:f43:243c::39c:4'))
$FamilyDedupe = 1

# ---- 5. in-use rule ----------------------------------------------------------------------------
Write-Host 'slot em uso'
Check 'sem dono = livre' (-not (Test-SlotInUse ([pscustomobject]@{ owner = $null })))
Check 'dono lease = em uso' (Test-SlotInUse ([pscustomobject]@{ owner = [pscustomobject]@{ instance = 'x'; kind = 'lease' } }))
Check 'dono processo morto = livre' (-not (Test-SlotInUse ([pscustomobject]@{ owner = [pscustomobject]@{ instance = 'x'; kind = 'process'; pid = 999999; ticks = 1 } })))

# ---- 6. fast swap ------------------------------------------------------------------------------
Write-Host 'troca instantanea'
$own = [ordered]@{ instance = 'tst'; kind = 'lease'; at = (Get-Date).ToString('o'); renewedAt = (Get-Date).ToString('o') }
Set-TestSlot 1 '2a09:bac1:1140:36a8::39c:9' $own
Set-TestSlot 2 '2a09:bac5:f44:243c::39c:5'
Set-TestSlot 3 '2a09:bac5:f41:297d::422:7'
Set-TestSlot 4 '2a09:bac5:f41:1c96::2d9:7'
$Count = 4
Write-Json (Join-Path $claimsDir 'tst.json') ([ordered]@{ instance = 'tst'; slot = 1; port = 42001; ip = '2a09:bac1:1140:36a8::39c:9'; at = (Get-Date).ToString('o'); owner = $own })
$Swap = [switch]$true; $Instance = 'tst'; $Reason = 'quota'; $FastSwap = 1
$to = Invoke-SwapToSpare 1
Check 'trocou para a melhor familia (slot 3, 297d)' ($to -eq 3) ("foi para $to")
$c = Read-Json (Join-Path $claimsDir 'tst.json')
Check 'claim aponta para o slot novo' ([int]$c.slot -eq 3 -and [int]$c.port -eq (SlotPort 3))
Check 'slot novo tem o dono' ([string](Get-Slot 3).owner.instance -eq 'tst')
Check 'slot antigo ficou livre' ($null -eq (Get-Slot 1).owner)
Check 'IP antigo no burned[] do slot antigo' (@(Get-BurnedIps (Get-Slot 1)) -contains '2a09:bac1:1140:36a8::39c:9')
$last = Get-Content -LiteralPath (Join-Path $poolDir 'rotation-history.jsonl') -Tail 1 | ConvertFrom-Json
Check 'historico registra a troca' ([int]$last.swap -eq 3 -and [int]$last.slot -eq 1)
$Reason = 'exit'
Check 'motivo que nao e limite nao troca' ((Invoke-SwapToSpare 3) -eq 0)
$Reason = 'quota'; $FastSwap = 0
Check 'WPOOL_FAST_SWAP=0 nao troca' ((Invoke-SwapToSpare 3) -eq 0)
$FastSwap = 1
# Only burned spares left: no swap.
Set-TestSlot 4 '2a09:bac1:1100:36a8::39c:3'
Write-Json (Join-Path $claimsDir 'tst.json') ([ordered]@{ instance = 'tst'; slot = 3; port = (SlotPort 3); ip = '2a09:bac5:f41:297d::422:7'; at = (Get-Date).ToString('o'); owner = $own })
Check 'sem reserva boa nao troca' ((Invoke-SwapToSpare 3) -eq 0)
$Swap = [switch]$false

# ---- 7. claim picks the best family ------------------------------------------------------------
Write-Host 'claim'
foreach ($n in 1..4) { $s = Get-Slot $n; $s.owner = $null; $s.burned = @(); Save-Slot $s }
Get-ChildItem -LiteralPath $claimsDir -Filter '*.json' -File | Remove-Item -Force
Set-TestSlot 1 '2a09:bac1:1140:36a8::39c:9'
Set-TestSlot 2 '2a09:bac5:f44:1c96::2d9:5'
Set-TestSlot 3 '2a09:bac5:f41:297d::422:7'
Set-TestSlot 4 '2a09:bac5:f41:243c::39c:7'
$Instance = 'nova'; $OwnerPid = $PID
$rc = Invoke-Claim
$c = Read-Json (Join-Path $claimsDir 'nova.json')
Check 'claim pega a familia de maior nota (297d no slot 3)' ($rc -eq 0 -and [int]$c.slot -eq 3) ("rc=$rc slot=" + $c.slot)

# ---- 7b. window start (warp-pool 1.10) ---------------------------------------------------------
Write-Host 'arranque da janela (boot)'
$origRotateSlot = ${function:Rotate-Slot}
function Rotate-Slot { throw 'Rotate-Slot nao devia rodar' }
foreach ($n in 1..4) { $s = Get-Slot $n; $s.owner = $null; $s.burned = @(); Save-Slot $s }
Get-ChildItem -LiteralPath $claimsDir -Filter '*.json' -File | Remove-Item -Force
Set-TestSlot 1 '2a09:bac5:f41:297d::422:7'
Set-TestSlot 2 '2a09:bac5:f44:1c96::2d9:5'
Set-TestSlot 3 '2a09:bac5:f40:243c::39c:2'
Set-TestSlot 4 '2a09:bac1:1140:36a8::39c:9'
Check 'slot bom e sem uso = fresco' (Test-SlotFresh 1)
Check 'familia queimada nao e fresca' (-not (Test-SlotFresh 3))
$Instance = 'jan1'; $OwnerPid = $PID; $Reason = 'boot'; $Swap = [switch]$true; $Slot = 1
[void](Invoke-Claim)
$rc = $null
try { $rc = Invoke-Rotate } catch { $rc = 'rodou: ' + $_.Exception.Message }
Check 'boot em slot fresco nao gira o IP' ($rc -eq 0 -and [string](Get-Slot 1).ip -eq '2a09:bac5:f41:297d::422:7') ("rc=$rc")
# A window that starts on a burned family moves to a good free spare instead of rotating in place.
$own3 = [ordered]@{ instance = 'jan3'; kind = 'lease'; at = (Get-Date).ToString('o'); renewedAt = (Get-Date).ToString('o') }
$s3 = Get-Slot 3; $s3.owner = $own3; Save-Slot $s3
Write-Json (Join-Path $claimsDir 'jan3.json') ([ordered]@{ instance = 'jan3'; slot = 3; port = (SlotPort 3); ip = '2a09:bac5:f40:243c::39c:2'; at = (Get-Date).ToString('o'); owner = $own3 })
$Instance = 'jan3'; $Slot = 3
$fam243 = (Read-Families)['2a09:bac5:*:243c::39c']
$q0 = @($fam243.quick).Count
$rc = $null
try { $rc = Invoke-Rotate } catch { $rc = 'rodou: ' + $_.Exception.Message }
$c3 = Read-Json (Join-Path $claimsDir 'jan3.json')
Check 'boot em familia queimada troca para reserva boa (slot 2)' ($rc -eq 0 -and [int]$c3.slot -eq 2) ("rc=$rc slot=" + $c3.slot)
Check 'troca de boot nao ensina a memoria de familias' (@((Read-Families)['2a09:bac5:*:243c::39c'].quick).Count -eq $q0)
# Release: the exit the window used is not handed to the next window as fresh.
$Instance = 'jan1'
[void](Invoke-Release)
Check 'release poe o IP usado no burned[]' (@(Get-BurnedIps (Get-Slot 1)) -contains '2a09:bac5:f41:297d::422:7')
Check 'slot devolvido nao conta como fresco' (-not (Test-SlotFresh 1))
$Reason = ''; $Swap = [switch]$false; $Slot = 0
Set-Item -Path Function:\Rotate-Slot -Value $origRotateSlot

# ---- 8. dashboard ------------------------------------------------------------------------------
Write-Host 'painel'
$p = Write-Dashboard
$html = [IO.File]::ReadAllText($p)
Check 'painel gerado' ($html -like '*Pool de t&uacute;neis*')
Check 'painel lista os IPs' ($html -like '*2a09:bac5:f41:297d::422:7*' -and $html -like '*2a09:bac1:1140:36a8::39c:9*')
Check 'painel marca queimada' ($html -like '*queimada*')
Check 'painel tem os dois graficos' (([regex]::Matches($html, '<svg ')).Count -ge 2)
Check 'painel sem acento quebrado' ($html -notmatch 'Ã')
$noAscii = @([IO.File]::ReadAllText($poolScript).ToCharArray() | Where-Object { [int]$_ -gt 127 }).Count
Check 'warp-pool.ps1 so tem ASCII (o PowerShell 5.1 le .ps1 sem BOM como ANSI)' ($noAscii -eq 0) ("$noAscii caracteres")

# ---- 8b. translations ------------------------------------------------------------------------
Write-Host 'traducoes'
# pt.json has keys that differ only by case ('Yes'/'yes'), which ConvertFrom-Json rejects: plain text search.
$ptText = [IO.File]::ReadAllText((Join-Path $repo 'launcher\langs\pt.json'), [Text.Encoding]::UTF8)
foreach ($key in @('One tunnel per IP family', 'Instant swap on limit', 'Egress pool')) {
  Check ('pt.json traduz "' + $key + '"') ($ptText.Contains('"' + $key + '": "'))
}
$t396 = ([IO.File]::ReadAllLines($bat) | Where-Object { $_ -like 'set "T_396=*' } | Select-Object -First 1)
$t396key = ($t396 -replace '^set "T_396=', '' -replace '"$', '' -replace '%%', '%')
Check 'pt.json traduz a mensagem T_396 do --pool' ($ptText.Contains('"' + $t396key + '": "')) $t396key

# ---- 9. log limit ------------------------------------------------------------------------------
Write-Host 'limite de log'
$log = Join-Path $st 'big.jsonl'
[IO.File]::WriteAllLines($log, [string[]](1..300 | ForEach-Object { '{"n":' + $_ + ',"pad":"' + ('x' * 20) + '"}' }))
$r = Limit-LogFile $log 1 50
Check 'cortou' ($r -eq $true)
Check 'ficaram as 50 linhas mais novas' (@([IO.File]::ReadAllLines($log)).Count -eq 50 -and ([IO.File]::ReadAllLines($log))[-1] -like '*"n":300,*')
Check 'as antigas foram para .1' (@([IO.File]::ReadAllLines($log + '.1')).Count -eq 250)
Check 'arquivo pequeno nao mexe' ((Limit-LogFile $log 1024 10) -eq $false)

# ---- 10. tidy ----------------------------------------------------------------------------------
Write-Host 'tidy'
$old = (Get-Date).AddDays(-5)
foreach ($n in @('config.json', 'config.env', 'config.json.before-x.bak', 'config.env.before-y', 'OpenCode Infinite backup v1 1.bat', 'patterns.conf')) {
  $f = Join-Path $State $n; Set-Content -LiteralPath $f -Value 'x'; (Get-Item -LiteralPath $f).LastWriteTime = $old
}
New-Item -ItemType Directory -Force -Path (Join-Path $State 'backup\db-old') | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $State 'backup\db-new') | Out-Null
Set-Content -LiteralPath (Join-Path $State 'backup\db-old\opencode.db') -Value 'old'
Set-Content -LiteralPath (Join-Path $State 'backup\db-new\opencode.db') -Value 'new'
(Get-Item -LiteralPath (Join-Path $State 'backup\db-old')).LastWriteTime = $old
$Prune = [switch]$false
Invoke-Tidy | Out-Null
Check 'config.json ficou' (Test-Path -LiteralPath (Join-Path $State 'config.json'))
Check 'config.env ficou' (Test-Path -LiteralPath (Join-Path $State 'config.env'))
Check 'patterns.conf ficou' (Test-Path -LiteralPath (Join-Path $State 'patterns.conf'))
Check 'config.json.before-x.bak arquivado' ((-not (Test-Path -LiteralPath (Join-Path $State 'config.json.before-x.bak'))) -and (Test-Path -LiteralPath (Join-Path $State 'backup\estado-antigo\config.json.before-x.bak')))
Check 'backup .bat antigo arquivado' (Test-Path -LiteralPath (Join-Path $State 'backup\estado-antigo\OpenCode Infinite backup v1 1.bat'))
Check 'sem -Prune nada e apagado' ((Test-Path -LiteralPath (Join-Path $State 'backup\db-old')) -and (Test-Path -LiteralPath (Join-Path $State 'backup\db-new')))
$Prune = [switch]$true
Invoke-Tidy | Out-Null
Check '-Prune apaga a copia antiga do banco' (-not (Test-Path -LiteralPath (Join-Path $State 'backup\db-old')))
Check '-Prune mantem a copia mais nova' (Test-Path -LiteralPath (Join-Path $State 'backup\db-new\opencode.db'))
$Prune = [switch]$false

# ---- 11. hidden resume ------------------------------------------------------------------------
Write-Host 'retomada invisivel'
$env:OC_RESUME_LIB_ONLY = '1'
. (Join-Path $repo 'launcher\desktop-resume.ps1')
$env:OC_RESUME_LIB_ONLY = ''
$ht = Get-HiddenResumeText
Check 'texto oculto em portugues com acento certo' ($ht -like '*j' + [char]0xE1 + ' foi feito.') $ht
$sb = Get-SyntheticBody $ht | ConvertFrom-Json
Check 'corpo sintetico sem description (description faz o Desktop mostrar)' (-not $sb.PSObject.Properties['description'])
Check 'corpo sintetico com texto e metadata' ($sb.text -eq $ht -and $sb.metadata.source -eq 'openinfinite')
$env:OC_RESUME_HIDDEN_TEXT = 'texto proprio'
Check 'OC_RESUME_HIDDEN_TEXT troca o texto' ((Get-HiddenResumeText) -eq 'texto proprio')
$env:OC_RESUME_HIDDEN_TEXT = ''
foreach ($f in @('desktop-resume.ps1', 'resume-runner.ps1', 'warp-pool.ps1')) {
  $n = @([IO.File]::ReadAllText((Join-Path $repo ('launcher\' + $f))).ToCharArray() | Where-Object { [int]$_ -gt 127 }).Count
  Check ($f + ' so tem ASCII') ($n -eq 0) ("$n caracteres")
}
$launcherText = [IO.File]::ReadAllText($bat)
Check 'launcher tem a opcao RESUME_HIDDEN (padrao, validacao, Definicoes)' (([regex]::Matches($launcherText, 'RESUME_HIDDEN')).Count -ge 6)
Check 'launcher so esconde no modo continue' ($launcherText -match 'if "%RESUME_HIDDEN%"=="1" if /i not "%RESUME_MODE%"=="last" if /i not "%RESUME_MODE%"=="custom" set "OC_RESUME_HIDDEN=1"')

# Terminal windows: resume-runner.ps1 (private server + synthetic message).
$deskText = Get-HiddenResumeText
$deskBody = Get-SyntheticBody $deskText
$env:OC_RESUME_LIB_ONLY = '1'
. (Join-Path $repo 'launcher\resume-runner.ps1')
$env:OC_RESUME_LIB_ONLY = ''
Check 'terminal usa o mesmo texto oculto do Desktop' ((Get-HiddenResumeText) -eq $deskText)
Check 'terminal usa o mesmo corpo sintetico do Desktop' ((Get-SyntheticBody (Get-HiddenResumeText)) -eq $deskBody)
$fl = Get-ResumeFlags '-s ses_abc --standalone --auto -m opencode/deepseek-v4.1-flash-free#max'
Check 'flags: sessao, standalone, auto e modelo' ($fl.session -eq 'ses_abc' -and $fl.standalone -and $fl.auto -and $fl.model -eq 'opencode/deepseek-v4.1-flash-free#max')
$fl2 = Get-ResumeFlags '-c --auto'
Check 'flags sem -s: sem sessao (modo oculto nao roda)' (-not $fl2.session -and -not $fl2.standalone)
$mb = Get-ModelBody 'opencode/deepseek-v4.1-flash-free#max' | ConvertFrom-Json
Check 'corpo do modelo aninhado em "model"' ($mb.model.id -eq 'deepseek-v4.1-flash-free' -and $mb.model.providerID -eq 'opencode' -and $mb.model.variant -eq 'max')
Check 'modelo sem variante' (((Get-ModelBody 'opencode/x') | ConvertFrom-Json).model.PSObject.Properties['variant'] -eq $null)
Check 'modelo invalido = sem troca' ((Get-ModelBody 'semprovedor') -eq '')
$dp0 = @([IO.File]::ReadAllLines($bat) | Where-Object { $_ -like '*%~dp0*' -and $_ -notmatch '^\s*REM ' -and $_ -notlike 'set "OCI_DIR=%~dp0"' })
Check 'launcher nao usa %~dp0 depois do shift (usa OCI_DIR)' ($dp0.Count -eq 0) ($dp0 -join ' | ')
Check 'memoria de faixa queimada: 72 h no launcher e no pool' (($launcherText -match 'set "WPOOL_BURNED_TTL_HOURS=72"') -and ([IO.File]::ReadAllText($poolScript) -match "WPOOL_BURNED_TTL_HOURS' 72"))
Check 'vigia recarrega quando o warp-pool.ps1 muda' ([IO.File]::ReadAllText($poolScript) -match 'daemon-reload')
Check 'launcher liga o oculto no terminal so com sessao e --standalone' ($launcherText -match 'if "%RESUME_HIDDEN%"=="1" if defined CAP_STANDALONE if /i not "%RESUME_MODE%"=="last" if /i not "%RESUME_MODE%"=="custom" if defined RT_SESS set "OC_RESUME_HIDDEN=1"')

# resume-target.py check: a hidden resume waiting in session_inbox, or already a synthetic message,
# counts as sent; a plain user message still counts; other text does not.
$py = (Get-Command python -ErrorAction SilentlyContinue).Source
if ($py) {
  $dd = Join-Path $st 'ocdata'
  New-Item -ItemType Directory -Force -Path $dd | Out-Null
  $mk = @'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("create table session_message (id text, session_id text, type text, data text, time_created integer)")
con.execute("create table session_inbox (id text, session_id text, type text, payload text, delivery text, enqueued_seq integer, time_created integer)")
con.execute("insert into session_message values ('m1','ses_a','idle','{\"error\":\"Free usage limit reached\"}',1000)")
con.execute("insert into session_inbox values ('m2','ses_a','synthetic','{\"text\":\"O limite gratuito foi atingido e o IP foi trocado. Continue\"}','queue',1,2000)")
con.execute("insert into session_message values ('m3','ses_b','synthetic','{\"text\":\"O limite gratuito foi atingido e o IP foi trocado. Continue\"}',3000)")
con.execute("insert into session_message values ('m4','ses_c','user','{\"text\":\"voltamos, pode continuar\"}',4000)")
con.commit()
'@
  $mkPath = Join-Path $st 'mk.py'
  [IO.File]::WriteAllText($mkPath, $mk)
  & $py -I $mkPath (Join-Path $dd 'opencode.db')
  $env:OC_DATA_DIR = $dd
  $rt = Join-Path $repo 'launcher\resume-target.py'
  $q = 'O limite gratuito foi atingido e o IP foi trocado. Continue'
  $a = (& $py -I $rt check --session ses_a --since-ms 0 --text $q) | ConvertFrom-Json
  $b = (& $py -I $rt check --session ses_b --since-ms 0 --text $q) | ConvertFrom-Json
  $c = (& $py -I $rt check --session ses_c --since-ms 0 --text 'voltamos, pode continuar') | ConvertFrom-Json
  $d = (& $py -I $rt check --session ses_a --since-ms 0 --text 'outra coisa') | ConvertFrom-Json
  $env:OC_DATA_DIR = ''
  Check 'retomada oculta na fila conta como enviada' ([bool]$a.already_sent)
  Check 'retomada oculta ja no chat conta como enviada' ([bool]$b.already_sent)
  Check 'mensagem normal continua contando' ([bool]$c.already_sent)
  Check 'outro texto nao conta' (-not [bool]$d.already_sent)
} else { Write-Host '  (python ausente: checagem do resume-target.py pulada)' }

# ---- 12. /64 as the exit key (warp-pool 1.11) ---------------------------------------------------
Write-Host 'chave /64'
Check 'prefixo /64 do IPv6' ((Get-Prefix64 '2a09:bac1:1100:36a8::39c:3') -eq '2a09:bac1:1100:36a8') (Get-Prefix64 '2a09:bac1:1100:36a8::39c:3')
Check 'sufixo diferente, mesma /64' (Test-SamePrefix64 '2a09:bac1:1100:36a8::39c:3' '2a09:bac1:1100:36a8::61:1')
Check 'outra /64 nao casa' (-not (Test-SamePrefix64 '2a09:bac5:f42:243c::39c:3' '2a09:bac1:1100:36a8::39c:3'))
Check 'ipv4 nao tem /64' ((Get-Prefix64 '104.28.1.1') -eq '')
Check 'lixo nao tem /64' ((Get-Prefix64 'nada') -eq '')
$DedupePrefix = 64
Check 'chave /64: mesma /64 = mesma chave' ((UniqKey '2a09:bac1:1100:36a8::39c:3') -eq (UniqKey '2a09:bac1:1100:36a8::61:1'))
$DedupePrefix = 128
Check 'chave completa: sufixo diferente = chave diferente' ((UniqKey '2a09:bac1:1100:36a8::39c:3') -ne (UniqKey '2a09:bac1:1100:36a8::61:1'))
$DedupePrefix = 64
# A config written by an older launcher says 0 (full address). It must land on /64, not on /128.
$env:WPOOL_DEDUPE_PREFIX = '0'
. $poolScript -State $st -Action status 6>$null | Out-Null
Check 'config antiga (0) vale /64' ($DedupePrefix -eq 64) ([string]$DedupePrefix)
$env:WPOOL_DEDUPE_PREFIX = '128'
. $poolScript -State $st -Action status 6>$null | Out-Null
Check 'config 128 mantem o endereco completo' ($DedupePrefix -eq 128) ([string]$DedupePrefix)
$env:WPOOL_DEDUPE_PREFIX = ''
. $poolScript -State $st -Action status 6>$null | Out-Null
Check 'sem config o padrao e /64' ($DedupePrefix -eq 64) ([string]$DedupePrefix)
# Two slots in the same /64 are the same exit: the second one is marked degraded.
foreach ($n in 1..4) { $s = Get-Slot $n; $s.owner = $null; $s.burned = @(); Save-Slot $s }
Set-TestSlot 1 '2a09:bac5:f42:243c::39c:3'
Set-TestSlot 2 '2a09:bac5:f42:243c::39c:b'
Set-TestSlot 3 '2a09:bac5:f41:297d::422:7'
Set-TestSlot 4 '2a09:bac1:1140:36a8::2d9:3f'
$usl = @(Get-AllSlots | Sort-Object slot)
Update-Uniqueness $usl
Check 'dois slots na mesma /64: um fica degradado' (@($usl | Where-Object { $_.health -eq 'degraded' }).Count -eq 1) (($usl | ForEach-Object { [string]$_.slot + '=' + $_.health }) -join ' ')

# ---- 13. Rotate-Slot refuses the same /64 (warp-pool 1.11) --------------------------------------
Write-Host 'rotacao recusa a mesma /64'
$script:startSeq = @()
$script:startIdx = 0
function Start-Slot([int]$n, [switch]$NewIdentity, [string]$PrevIp = '', [int]$WaitSec = 25, [switch]$AvoidBurned, [switch]$NextEndpoint, [switch]$AvoidBadFamily, [string[]]$AvoidFamilies = @()) {
  $ip = $PrevIp
  if ($script:startIdx -lt $script:startSeq.Count) { $ip = [string]$script:startSeq[$script:startIdx] }
  $script:startIdx++
  $s = Get-Slot $n
  if ($ip) { $s.ip = $ip; $s.health = 'up'; Save-Slot $s }
  return @{ ok = $true; reason = ''; slot = $n; ip = $ip; port = [int]$s.port; trace = [pscustomobject]@{ ip = $ip; colo = 'GRU'; warp = 'on' } }
}
$Reason = 'quota'; $Cause = 'quota'; $Source = 'watcher'; $Matched = 'free usage limit'; $Streak = 3
Set-TestSlot 1 '2a09:bac1:1100:36a8::39c:3'
$script:startSeq = @('2a09:bac1:1100:36a8::61:1', '2a09:bac1:1100:36a8::2d9:9', '2a09:bac5:f45:9d1::1c:5')
$script:startIdx = 0
$rr = Rotate-Slot 1
$last = Get-Content -LiteralPath (Join-Path $poolDir 'rotation-history.jsonl') -Tail 1 | ConvertFrom-Json
Check 'mesma /64 recusada 2x e a 3a aceita' ([bool]$rr.ok -and [int]$rr.same64 -eq 2 -and [string]$rr.after -eq '2a09:bac5:f45:9d1::1c:5') ('ok=' + $rr.ok + ' same64=' + $rr.same64 + ' after=' + $rr.after)
Check 'historico guarda causa, origem, padrao e contagem' ([string]$last.cause -eq 'quota' -and [string]$last.source -eq 'watcher' -and [string]$last.matched -eq 'free usage limit' -and [int]$last.streak -eq 3 -and [int]$last.same64 -eq 2) ($last | ConvertTo-Json -Compress)
Check 'historico separa as /64 de antes e de depois' ([string]$last.beforePrefix -eq '2a09:bac1:1100:36a8' -and [string]$last.afterPrefix -eq '2a09:bac5:f45:9d1') ([string]$last.beforePrefix + ' -> ' + [string]$last.afterPrefix)
# Only the same /64 on offer: it is not accepted as a new exit (and the slot keeps serving).
Set-TestSlot 1 '2a09:bac1:1100:36a8::39c:3'
$script:startSeq = @('2a09:bac1:1100:36a8::61:1', '2a09:bac1:1100:36a8::2d9:9', '2a09:bac1:1100:36a8::3:3', '2a09:bac1:1100:36a8::7:7', '2a09:bac1:1100:36a8::8:8', '2a09:bac1:1100:36a8::9:9')
$script:startIdx = 0
$rr2 = Rotate-Slot 1
Check 'so a mesma /64: nao conta como IP novo' ((-not [bool]$rr2.ok) -and [int]$rr2.same64 -ge 4) ('ok=' + $rr2.ok + ' same64=' + $rr2.same64)

# ---- 14. diagnose verdict ----------------------------------------------------------------------
Write-Host 'diagnose'
$histPath = Join-Path $poolDir 'rotation-history.jsonl'
$histKeep = Join-Path $poolDir 'history-keep.jsonl'
Copy-Item -LiteralPath $histPath -Destination $histKeep -Force
function Write-History([int]$freshSeconds, [int]$reusedSeconds) {
  $out = New-Object Collections.Generic.List[string]
  $t = (Get-Date).AddHours(-6)
  $ips = @()
  for ($i = 1; $i -le 30; $i++) {
    $t = $t.AddMinutes(3)
    $ip = '2a09:bac1:' + (1000 + $i) + ':36a8::39c:1'
    $ips += $ip
    $out.Add((ConvertTo-Json -Compress -InputObject ([ordered]@{ at = $t.ToString('o'); slot = 1; ok = $true; before = $ip; afterPrefix = 'x'; livedSec = $freshSeconds; cause = 'quota'; source = 'watcher'; same64 = 0 })))
  }
  foreach ($ip in $ips) {
    $t = $t.AddMinutes(3)
    $out.Add((ConvertTo-Json -Compress -InputObject ([ordered]@{ at = $t.ToString('o'); slot = 1; ok = $true; before = $ip; afterPrefix = 'x'; livedSec = $reusedSeconds; cause = 'quota'; source = 'watcher'; same64 = 0 })))
  }
  [IO.File]::WriteAllLines($histPath, [string[]]$out, (New-Object Text.UTF8Encoding($false)))
}
Write-History 600 10
$outIp = (Invoke-Diagnose 6>&1 | Out-String)
Check 'veredito: o limite segue o IP' ($outIp -like '*follows the exit IP*') ($outIp.Trim())
Check 'diagnose mostra as duas linhas de amostra' ($outIp -like '*never seen before*' -and $outIp -like '*already used*')
Write-History 10 10
$outTime = (Invoke-Diagnose 6>&1 | Out-String)
Check 'veredito: o limite nao segue o IP (tempo/conta)' ($outTime -like '*not tied to the address*') ($outTime.Trim())
Move-Item -LiteralPath $histKeep -Destination $histPath -Force

# ---- 15. cause and streak wiring in the launcher -----------------------------------------------
Write-Host 'causa e contagem no launcher'
Check 'launcher tem a linha de causa no console (T_ROTC)' ($launcherText -match 'set "T_ROTC=')
Check 'pt.json traduz T_ROTC' ($ptText.Contains('"' + (([IO.File]::ReadAllLines($bat) | Where-Object { $_ -like 'set "T_ROTC=*' } | Select-Object -First 1) -replace '^set "T_ROTC=', '' -replace '"$', '' -replace '%%', '%') + '": "'))
Check 'a rotacao passa causa, origem, padrao e contagem ao pool' ($launcherText -match '-Cause "%OC_WPCAUSE%" -Source "%OC_WPSRC%" -Matched "%OC_WPMATCH%" -Streak %QUOTA_STREAK%')
Check 'o vigia grava HIT|source|cause|matched' ($launcherText -match "HIT\|watcher\|")
Check 'a retomada do Desktop grava a origem resume-api' ([IO.File]::ReadAllText((Join-Path $repo 'launcher\desktop-resume.ps1')) -match "HIT\|resume-api\|quota\|")
Check 'WPOOL_DEDUPE_PREFIX tem 64 como padrao' ($launcherText -match '(?m)^set "WPOOL_DEDUPE_PREFIX=64"')
Check 'o classificador nao roda por linha INFO/DEBUG' ($launcherText -match 'if\(\$tls -and \$l -match \$tls -and \$l -notmatch .level=\(INFO\|DEBUG\)')

# ---- 15b. knobs do pool no Schema da TUI (persistem no config.json) ------------------------------
Write-Host 'Schema do pool'
$schemaTtl = "  S 'WPOOL_QUOTA_TTL_HOURS' 'Egress pool' 'Quota burn TTL (hours or auto)' 'ostring' '6' 'Hours (1-168) a free-limit-only exit stays in burned[]. auto uses the global TTL measured in pool\quota-calendar.json.' 'now'"
Check 'Schema expoe WPOOL_QUOTA_TTL_HOURS (ostring, padrao 6)' ($launcherText.Contains($schemaTtl)) $schemaTtl
$schemaHor = "  S 'WPOOL_EXHAUST_HORIZON_MIN' 'Egress pool' 'Exhaustion horizon (min)' 'int' 45 'With no fresh /64 available, if the next quota return is further than this horizon (min) the pool stops rotating (exit 9).' 'now' 1 1440"
Check 'Schema expoe WPOOL_EXHAUST_HORIZON_MIN (int 45, faixa 1 1440)' ($launcherText.Contains($schemaHor)) $schemaHor
$schemaWg = "  S 'WPOOL_WG_DIR' 'Egress pool' 'WireGuard pool folder' 'dir' '' 'Folder with the per-slot WireGuard .conf files (slotNN.conf, slotNN.<tag>.conf); empty = WARP only.' 'now'"
Check 'Schema expoe WPOOL_WG_DIR (dir)' ($launcherText.Contains($schemaWg)) $schemaWg
$schemaDryMin = "  S 'WPOOL_ROTATE_DRY_MIN' 'Egress pool' 'Rotation dry window (min)' 'int' 30 'Empirical gate: only quota/watcher rotations inside this window (min) are counted when deciding that the pool is dry.' 'now' 1 1440"
Check 'Schema expoe WPOOL_ROTATE_DRY_MIN (int 30, faixa 1 1440)' ($launcherText.Contains($schemaDryMin)) $schemaDryMin
$schemaDryTries = "  S 'WPOOL_ROTATE_DRY_TRIES' 'Egress pool' 'Rotation dry tries' 'int' 4 'How many of the last quota/watcher rotations in the window must all have found no fresh /64 before the pool stops rotating (exit 9).' 'now' 1 20"
Check 'Schema expoe WPOOL_ROTATE_DRY_TRIES (int 4, faixa 1 20)' ($launcherText.Contains($schemaDryTries)) $schemaDryTries

# ---- 16. escala para 24 slots (warp-pool 1.12) --------------------------------------------------
Write-Host 'escala 24'
Check 'versao do pool 1.16' ($ScriptVersion -eq '1.16') $ScriptVersion
# v1.13: 'up' le o numero de slots do config, nao do pool-config.json de uma subida antiga.
Check 'up le o count do config, nao do pool-config antigo' ((Get-Content -LiteralPath $poolScript -Raw) -match "@\('up', 'boot'\) -notcontains .Action")
# Quota = /64 distintas, nao processos.
foreach ($n in 1..4) { $s = Get-Slot $n; $s.owner = $null; $s.burned = @(); $s.ip = ''; $s.health = 'down'; Save-Slot $s }
Set-TestSlot 1 '2a09:bac1:1100:36a8::39c:3'
Set-TestSlot 2 '2a09:bac1:1100:36a8::61:1'
Set-TestSlot 3 '2a09:bac5:f45:9d1::1c:5'
$sl = @(Get-AllSlots | Sort-Object slot)
$qs = Get-QuotaSlots $sl
Check 'quota slots conta /64, nao processos' ($qs.up -eq 3 -and $qs.distinct -eq 2) ('up=' + $qs.up + ' distinto=' + $qs.distinct)
# status confia no que o vigia acabou de verificar e desconfia do antigo
$HealthSec = 30
$s = Get-Slot 1; $s.verifiedAt = (Get-Date).ToString('o'); $s.health = 'up'; Save-Slot $s
Check 'slot verificado agora esta fresco' (Test-SlotVerified 1)
$s = Get-Slot 1; $s.verifiedAt = (Get-Date).AddMinutes(-10).ToString('o'); Save-Slot $s
Check 'slot verificado ha 10 min nao esta fresco' (-not (Test-SlotVerified 1))
$s = Get-Slot 1; $s.health = 'degraded'; $s.verifiedAt = (Get-Date).ToString('o'); Save-Slot $s
Check 'slot degradado nunca esta fresco' (-not (Test-SlotVerified 1))
$s = Get-Slot 1; $s.health = 'up'; Save-Slot $s
# pool-status.json carrega quotaSlots e o teto, para o dispatcher e o INICIAR.bat --pool
Write-PoolStatus @(Get-AllSlots)
$pst = Get-Content -LiteralPath (Join-Path $poolDir 'pool-status.json') -Raw | ConvertFrom-Json
Check 'pool-status publica quotaSlots' ([int]$pst.quotaSlots -eq 2 -and [int]$pst.distinct -eq 2) ('quotaSlots=' + $pst.quotaSlots + ' distinct=' + $pst.distinct)
Check 'pool-status publica o teto e a versao' ([int]$pst.max -eq 8 -and [string]$pst.version -eq '1.16') ('max=' + $pst.max + ' v=' + $pst.version)
# ritmo de registro: 8 por minuto, sem dormir no teste
$now = Get-Date
$stamps = @()
for ($i = 1; $i -le 8; $i++) { $stamps += $now.AddSeconds(-5 * $i).ToString('o') }
Check 'orcamento de registro cheio manda esperar' ((Get-RegisterWait $stamps 8 $now) -gt 0) ([string](Get-RegisterWait $stamps 8 $now))
Check 'registro com 7 no minuto passa direto' ((Get-RegisterWait @($stamps[0..6]) 8 $now) -eq 0)
Check 'carimbo antigo nao segura o registro' ((Get-RegisterWait @($now.AddMinutes(-3).ToString('o')) 1 $now) -eq 0)
Check 'teto duro e configuracao, nao 16 fixo' ([IO.File]::ReadAllText($poolScript) -match "WPOOL_MAX_HARD' 32")
Check 'teto duro nunca passa de 64' ([IO.File]::ReadAllText($poolScript) -match 'MaxHard -gt 64')
Check 'contagem do up respeita o teto' ([IO.File]::ReadAllText($poolScript) -match 'if \(\$Count -gt \$Max\) \{ \$Count = \$Max \}')
Check 'porta fora da faixa e recusada antes de subir' ([IO.File]::ReadAllText($poolScript) -match '65535 - \$PortBase')
Check 'launcher tem o teto duro como padrao' ($launcherText -match '(?m)^set "WPOOL_MAX_HARD=32"')
Check 'definicoes deixam 32 tuneis' ($launcherText -match "S 'WPOOL_COUNT' 'Egress pool' 'Tunnels in the pool' 'int' 4 '[^']*' 'now' 1 32")
Check 'definicoes deixam 32 como teto' ($launcherText -match "S 'WPOOL_MAX' 'Egress pool' 'Most tunnels' 'int' 8 '[^']*' 'now' 1 32")
Check 'ritmo de registro nas definicoes' ($launcherText -match "S 'WPOOL_REGISTER_PER_MIN'")
$poolBat = [IO.File]::ReadAllText((Join-Path $repo 'INICIAR.bat'))
Check 'INICIAR.bat --pool aceita ate 32 janelas' ($poolBat -match '\[1-9\] \[1-2\]\[0-9\] 3\[0-2\]')
Check 'INICIAR.bat --pool abre em ondas de 4' ($poolBat -match '\(%~1-2\)/4')
Check 'INICIAR.bat --pool limita pelas cotas vivas' ($poolBat -match 'quotaSlots')
Check 'INICIAR.bat --pool respeita WPOOL_MAX' ($poolBat -match 'WPOOL_MAX')
Check 'INICIAR.bat --pool avisa quando WPOOL_MAX corta o pedido' ($poolBat -match 'mas WPOOL_MAX=')
Check 'INICIAR.bat unifica launcher, instalar, pool, fila e --pool' ($poolBat.Contains('=="instalar" goto :dispatch_instalar') -and $poolBat.Contains('=="pool" goto :dispatch_pool') -and $poolBat.Contains('=="fila" goto :dispatch_fila') -and $poolBat.Contains('=="--pool" goto :dispatch_pool_launch'))
Check 'INICIAR.bat fila aceita prompt, arquivo e dispatcher' ($poolBat -match 'OCP_PROMPT=' -and $poolBat -match 'queue-add\.ps1' -and $poolBat -match '"-File" goto :fila_add_file' -and $poolBat -match '"dispatcher" goto :fila_dispatcher')
Check 'INICIAR.bat pool cobre diagnose, painel e limpeza' (($poolBat -match '-Action diagnose') -and ($poolBat -match '-Action dashboard') -and ($poolBat -match '-Action tidy'))
Check 'so o INICIAR.bat fica na raiz (sem bats antigos)' (((@(Get-ChildItem -LiteralPath $repo -Filter '*.bat' -File | ForEach-Object { $_.Name }) -join ',')) -eq 'INICIAR.bat')
$instSrc = [IO.File]::ReadAllText((Join-Path $repo 'scripts\instalar.ps1'))
Check 'instalador nao copia bats antigos' (($instSrc -notmatch "'POOL\.bat'") -and ($instSrc -notmatch "'FILA\.bat'"))
$wfSrc = [IO.File]::ReadAllText((Join-Path $repo '.github\workflows\release.yml'))
Check 'release faz hash so do INICIAR.bat' (($wfSrc -match 'sha256sum INICIAR\.bat') -and ($wfSrc -notmatch 'INSTALAR\.bat|INICIAR-POOL\.bat|POOL\.bat|FILA\.bat'))
$disp = [IO.File]::ReadAllText((Join-Path $repo 'launcher\multi-dispatcher.ps1'))
Check 'dispatcher limita workers as /64 vivas' ($disp -match 'PoolQuota' -and $disp -match 'pool_count_clamped')
# v1.12: boot em ondas, acao interna 'start', teto que acompanha o COUNT pedido
$poolSrc = [IO.File]::ReadAllText($poolScript)
Check 'acao start existe no ValidateSet' ($poolSrc -match "'boot','start','spawn'")
Check 'start roda o slot isolado' ($poolSrc -match 'Invoke-StartOne \}')
Check 'Start-SlotFull pega o lock do slot' ($poolSrc -match '(?m)^function Start-SlotFull\(\[int\]\$n\) \{[\s\S]{0,1200}?Lock-Slot \$n')
Check 'up sobe em ondas de WPOOL_BOOT_PARALLEL' ($poolSrc -match "WPOOL_BOOT_PARALLEL' 4")
Check 'onda espera os filhos antes do proximo lote' ($poolSrc -match 'WaitForExit\(300000\)')
Check 'teto acompanha o COUNT pedido' ($poolSrc -match 'if \(\$Max -lt \$Count\) \{ \$Max = \[Math\]::Min\(\$Count, \$MaxHard\) \}')
Check 'daemon mede os slots em paralelo' ($poolSrc -match 'Update-HealthParallel' -and $poolSrc -match '\$stale -notcontains \$n')
Check 'verify tambem registra ip-drift' ($poolSrc.Contains("ip-drift' @{ slot = ") -and $poolSrc.Contains("by = 'verify'"))
Check 'painel nao e regravado sem mudanca' ($poolSrc -match 'dashboard\.sig' -and $poolSrc -match '\$sig -ne \$lastSig')
Check 'painel mostra as cotas vivas' ((Write-Dashboard) -and ([IO.File]::ReadAllText((Join-Path $poolDir 'dashboard.html')) -match 'cotas vivas'))
Check 'painel tem o mapa de /64' ([IO.File]::ReadAllText((Join-Path $poolDir 'dashboard.html')) -match 'Faixas /64')
# as 6 descricoes novas do painel de Definicoes existem nos 7 idiomas
$newKeys = @(
  'Two tunnels in the same /64 count as one exit.',
  'The real ceiling is how many /64 the WARP hands out, not the machine.',
  '24 live tunnels already burn the /64 supply of a whole day.',
  'Cloudflare answers 429 when they arrive back to back.',
  'Above 4 the registrations start hitting the per-minute limit anyway.',
  'keeps INICIAR.bat pool status fast with 24 slots.'
)
$langMissing = @()
foreach ($lf in Get-ChildItem (Join-Path $repo 'launcher\langs') -Filter *.json) {
  if ($lf.BaseName -eq 'en') { continue }
  $raw = [IO.File]::ReadAllText($lf.FullName, [Text.Encoding]::UTF8)
  foreach ($k in $newKeys) { if (-not $raw.Contains($k)) { $langMissing += ($lf.BaseName + ':' + $k.Substring(0, 24)) } }
}
Check 'as descricoes novas estao nos 7 idiomas' ($langMissing.Count -eq 0) ($langMissing -join ' ')
Check 'definicoes expoem as ondas de boot' ($launcherText -match "S 'WPOOL_BOOT_PARALLEL' 'Egress pool' 'Tunnels booted at once' 'int' 4 '[^']*' 'next launch' 1 8")
Check 'definicoes expoem o paralelismo do status' ($launcherText -match "S 'WPOOL_STATUS_PARALLEL' 'Egress pool' 'Tunnels checked at once' 'int' 4 '[^']*' 'now' 1 8")

# ---- 9. agentes do orquestrador (frontmatter V2 e matriz) --------------------------------------
Write-Host 'agentes do orquestrador'
$agentDir = Join-Path $repo 'orchestrator\agents'
$agentPrimary = @('orchestrator', 'ask', 'debug')
$agentSubs = @('builder', 'tester', 'reviewer', 'researcher', 'reverser', 'architect', 'optimizer')
$agentExpected = @($agentPrimary + $agentSubs)
$agentLegacy = @('prompt', 'permission', 'tools', 'temperature', 'maxSteps', 'disable')
$agentMismatch = @()
$agentLegacyHits = @()
$agentPermIssues = @()

function Get-AgentFrontmatter([string]$path) {
  $raw = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
  if ($raw.Length -gt 0 -and $raw[0] -eq [char]0xFEFF) { $raw = $raw.Substring(1) }
  $m = [regex]::Match($raw, '\A---\r?\n([\s\S]*?)\r?\n---\r?\n')
  if (-not $m.Success) { return $null }
  return $m.Groups[1].Value
}
function Test-AgentPerm([string]$fm, [string]$action, [string]$resource, [string]$effect) {
  $pat = '(?m)^\s*-\s*action:\s*"?([^"\r\n]+?)"?\s*\r?\n\s*resource:\s*"?([^"\r\n]+?)"?\s*\r?\n\s*effect:\s*(\w+)'
  foreach ($m in [regex]::Matches($fm, $pat)) {
    if ($m.Groups[1].Value.Trim() -eq $action -and $m.Groups[2].Value.Trim() -eq $resource -and $m.Groups[3].Value.Trim() -eq $effect) { return $true }
  }
  return $false
}

foreach ($name in $agentExpected) {
  $path = Join-Path $agentDir ($name + '.md')
  if (-not (Test-Path -LiteralPath $path)) { $agentMismatch += ($name + ':missing'); continue }
  $fm = Get-AgentFrontmatter $path
  if (-not $fm) { $agentMismatch += ($name + ':nofrontmatter'); continue }
  $isPrimary = ($agentPrimary -contains $name)
  $wantMode = if ($isPrimary) { 'primary' } else { 'subagent' }
  if ($fm -notmatch ('(?m)^mode:\s*' + $wantMode + '\s*$')) { $agentMismatch += ($name + ':mode') }
  $wantModel = if ($isPrimary) { 'opencode/deepseek-v4.1-flash-free#max' } else { 'opencode/deepseek-v4.1-flash-free#max' }
  if ($fm -notmatch ('(?m)^model:\s*"?' + [regex]::Escape($wantModel) + '"?\s*$')) { $agentMismatch += ($name + ':model') }
  if ($fm -notmatch '(?m)^description:\s*\S') { $agentMismatch += ($name + ':description') }
  if ($fm -notmatch '(?m)^permissions:\s*$') { $agentMismatch += ($name + ':permissions') }
  if (-not $isPrimary -and $fm -notmatch '(?m)^steps:\s*[1-9][0-9]*\s*$') { $agentMismatch += ($name + ':steps') }
  foreach ($k in $agentLegacy) {
    if ($fm -match ('(?m)^' + $k + ':')) { $agentLegacyHits += ($name + ':' + $k) }
  }
  $denyAll = @('rea_*', 'openmotion_*', 'windows-mcp_*', 'browse_*')
  if ($name -eq 'researcher') { $denyAll = @('rea_*', 'openmotion_*', 'windows-mcp_*') }
  elseif ($name -eq 'reverser') { $denyAll = @('openmotion_*', 'windows-mcp_*', 'browse_*') }
  elseif ($name -eq 'debug') { $denyAll = @('rea_*', 'openmotion_*') }
  foreach ($act in $denyAll) {
    if (-not (Test-AgentPerm $fm $act '*' 'deny')) { $agentPermIssues += ($name + ':deny ' + $act) }
  }
  $allowed = @()
  if ($name -eq 'researcher') { $allowed += 'browse_*' }
  if ($name -eq 'reverser') { $allowed += 'rea_*' }
  if ($name -eq 'debug') { $allowed += @('browse_*', 'windows-mcp_*') }
  foreach ($act in $allowed) {
    if (Test-AgentPerm $fm $act '*' 'deny') { $agentPermIssues += ($name + ':deny indevido ' + $act) }
  }
}

$orchPath = Join-Path $agentDir 'orchestrator.md'
$orchFm = Get-AgentFrontmatter $orchPath
$orchText = [IO.File]::ReadAllText($orchPath, [Text.Encoding]::UTF8)
$orchMatrix = @('explore', 'builder', 'tester', 'reverser', 'reviewer', 'researcher', 'architect', 'optimizer', 'general')
$orchMissing = @()
foreach ($sub in $orchMatrix) {
  if (-not (Test-AgentPerm $orchFm 'subagent' $sub 'allow')) { $orchMissing += ('allow:' + $sub) }
  if ($orchText -notmatch ('\|\s*`' + [regex]::Escape($sub) + '`')) { $orchMissing += ('matriz:' + $sub) }
}

Check 'frontmatter V2 e modelos dos agentes' ($agentMismatch.Count -eq 0) ($agentMismatch -join ' ')
Check 'sem campos legados nos agentes' ($agentLegacyHits.Count -eq 0) ($agentLegacyHits -join ' ')
Check 'permissoes MCP por agente conforme a matriz' ($agentPermIssues.Count -eq 0) ($agentPermIssues -join ' ')
Check 'orquestrador permite subagentes e matriz cobre todos' ($orchMissing.Count -eq 0) ($orchMissing -join ' ')
Check 'nenhum agente ds-* no repo' (@(Get-ChildItem -LiteralPath $agentDir -Filter 'ds*.md' -File).Count -eq 0)
Check 'AGENTS.md existe e aponta os testes' ((Test-Path -LiteralPath (Join-Path $repo 'AGENTS.md')) -and ([IO.File]::ReadAllText((Join-Path $repo 'AGENTS.md'), [Text.Encoding]::UTF8).Contains('tests\run-tests.ps1')))
$orchReadme = [IO.File]::ReadAllText((Join-Path $repo 'orchestrator\README.md'), [Text.Encoding]::UTF8)
Check 'README do orquestrador cobre os novos agentes' ($orchReadme.Contains('architect') -and $orchReadme.Contains('optimizer') -and $orchReadme.Contains('opencode/deepseek-v4.1-flash-free#max'))

# ---- 17. queima por motivo (quota x saida morta) ------------------------------------------------
Write-Host 'queima por motivo'
$BurnedTtlHours = 72
$QuotaTtlHours = 6
$sBm = Get-Slot 4
$sBm.burned = @()
$nowBm = Get-Date
Add-Burned $sBm '2a09:bac5:f41:297d::422:a1' 'quota'
Add-Burned $sBm '2a09:bac5:f41:297e::422:a2' 'dead'
Add-Burned $sBm '2a09:bac5:f41:297f::422:a3' 'used'
$rq = [string]$sBm.burned[0].reason
$rd = [string]$sBm.burned[1].reason
$hq = ([DateTime]::Parse([string]$sBm.burned[0].until) - $nowBm).TotalHours
$hd = ([DateTime]::Parse([string]$sBm.burned[1].until) - $nowBm).TotalHours
Check 'Add-Burned grava o motivo na entrada' ($rq -eq 'quota' -and $rd -eq 'dead' -and [string]$sBm.burned[2].reason -eq 'used') ($rq + '/' + $rd)
Check 'quota usa WPOOL_QUOTA_TTL_HOURS (6 h)' ($hq -gt 5.9 -and $hq -lt 6.1) ([string]$hq)
Check 'dead e used usam WPOOL_BURNED_TTL_HOURS (72 h)' ($hd -gt 71.9 -and $hd -lt 72.1 -and (([DateTime]::Parse([string]$sBm.burned[2].until) - $nowBm).TotalHours -gt 71.8)) ([string]$hd)
Save-Slot $sBm
$sBm2 = Get-Slot 4
Check 'slot.json preserva o motivo' ((([string]$sBm2.burned[0].reason) -eq 'quota')) ([string]$sBm2.burned[0].reason)
$sGi = Get-Slot 4
$sGi.burned = @(
  [ordered]@{ ip = '2a09:bac5:f41:297d::422:b1'; at = (Get-Date).AddHours(-7).ToString('o'); until = (Get-Date).AddHours(-1).ToString('o'); reason = 'quota' },
  [ordered]@{ ip = '2a09:bac5:f41:297e::422:b2'; at = (Get-Date).AddHours(-7).ToString('o'); until = (Get-Date).AddHours(65).ToString('o'); reason = 'dead' },
  [ordered]@{ ip = '2a09:bac5:f41:297f::422:b3'; at = (Get-Date).AddHours(-7).ToString('o'); until = (Get-Date).AddHours(65).ToString('o') }
)
$gi = @(Get-BurnedIps $sGi)
Check 'Get-BurnedIps respeita o until: quota expirada some, dead fica' ((-not ($gi -contains '2a09:bac5:f41:297d::422:b1')) -and ($gi -contains '2a09:bac5:f41:297e::422:b2')) ($gi -join ',')
Check 'entrada legada sem reason e tratada como dead' ($gi -contains '2a09:bac5:f41:297f::422:b3') ($gi -join ',')
Add-Burned $sGi '2a09:bac5:f41:2981::422:b4' 'dead'
Check 'Add-Burned aceita slot com entrada legada sem reason' (@($sGi.burned | Where-Object { $_.ip -eq '2a09:bac5:f41:297f::422:b3' }).Count -eq 1)
# v1.16: burned por /64 (UniqKey): Add-Burned deduplica por chave e mantem o menor until;
# Get-BurnedIps tambem deduplica e Test-IpBurnedInSlot olha o /64 inteiro.
$sDp = Get-Slot 4
$sDp.burned = @(
  [ordered]@{ ip = '2a09:bac5:f41:2991::1'; at = (Get-Date).ToString('o'); until = (Get-Date).AddHours(10).ToString('o'); reason = 'dead' },
  [ordered]@{ ip = '2a09:bac5:f41:2991::2'; at = (Get-Date).ToString('o'); until = (Get-Date).AddHours(4).ToString('o'); reason = 'quota' }
)
Add-Burned $sDp '2a09:bac5:f41:2991::3' 'dead'
$dpUntilH = ([DateTime]::Parse([string]$sDp.burned[0].until) - (Get-Date)).TotalHours
Check 'Add-Burned deduplica por /64 mantendo o menor until' (@($sDp.burned).Count -eq 1 -and [string]$sDp.burned[0].reason -eq 'quota' -and $dpUntilH -gt 3.8 -and $dpUntilH -lt 4.2) ('n=' + @($sDp.burned).Count + ' r=' + [string]$sDp.burned[0].reason + ' h=' + $dpUntilH)
$sDpIps = [pscustomobject]@{ burned = @(
  [ordered]@{ ip = '2a09:bac5:f41:2992::1'; at = (Get-Date).ToString('o'); until = (Get-Date).AddHours(2).ToString('o'); reason = 'dead' },
  [ordered]@{ ip = '2a09:bac5:f41:2992::2'; at = (Get-Date).ToString('o'); until = (Get-Date).AddHours(2).ToString('o'); reason = 'dead' }
) }
Check 'Get-BurnedIps deduplica por /64' (@(Get-BurnedIps $sDpIps).Count -eq 1) ([string]@(Get-BurnedIps $sDpIps).Count)
Check 'Test-IpBurnedInSlot queima qualquer IP da /64 e nao outra' ((Test-IpBurnedInSlot $sDpIps '2a09:bac5:f41:2992::9') -and (-not (Test-IpBurnedInSlot $sDpIps '2a09:bac5:f41:2993::9')))
# v1.16: Import-FamilyHistory aceita linha legada (sem reason) e reason vazio como quota/watcher;
# motivo diferente (exit) nao ensina a memoria de familias.
$famFileT = Join-Path $poolDir 'families-v2.json'
$famHistT = Join-Path $poolDir 'rotation-history.jsonl'
$famBakF = $null; if (Test-Path -LiteralPath $famFileT) { $famBakF = [IO.File]::ReadAllText($famFileT) }
$famBakH = $null; if (Test-Path -LiteralPath $famHistT) { $famBakH = [IO.File]::ReadAllText($famHistT) }
Remove-Item -LiteralPath $famFileT -Force -ErrorAction SilentlyContinue
$ipLegA = '2a09:4111:1:2::3:4'
$ipLegB = '2a09:4222:1:2::3:4'
$ipLegC = '2a09:4333:1:2::3:4'
$atLeg = (Get-Date).ToString('o')
$legLines = @(
  (ConvertTo-Json -Compress -InputObject ([ordered]@{ at = $atLeg; before = $ipLegA; livedSec = 30 })),
  (ConvertTo-Json -Compress -InputObject ([ordered]@{ at = $atLeg; before = $ipLegB; livedSec = 30; reason = '' })),
  (ConvertTo-Json -Compress -InputObject ([ordered]@{ at = $atLeg; before = $ipLegC; livedSec = 30; reason = 'exit' }))
)
[IO.File]::WriteAllLines($famHistT, [string[]]$legLines, (New-Object Text.UTF8Encoding($false)))
$script:famSeeded = $false
$famsLeg = Read-Families
$famLegA = Get-Family $ipLegA
$famLegB = Get-Family $ipLegB
$famLegC = Get-Family $ipLegC
Check 'Import-FamilyHistory aceita linha sem reason e reason vazio; exit fica fora' ($famsLeg.ContainsKey($famLegA) -and $famsLeg.ContainsKey($famLegB) -and (-not $famsLeg.ContainsKey($famLegC))) ([string]$famsLeg.ContainsKey($famLegA) + '/' + [string]$famsLeg.ContainsKey($famLegB) + '/' + [string]$famsLeg.ContainsKey($famLegC))
$script:famSeeded = $false
if ($null -ne $famBakF) { [IO.File]::WriteAllText($famFileT, $famBakF, (New-Object Text.UTF8Encoding($false))) }
else { Remove-Item -LiteralPath $famFileT -Force -ErrorAction SilentlyContinue }
if ($null -ne $famBakH) { [IO.File]::WriteAllText($famHistT, $famBakH, (New-Object Text.UTF8Encoding($false))) }
else { Remove-Item -LiteralPath $famHistT -Force -ErrorAction SilentlyContinue }
$cfgTest = Join-Path $st 'config.json'
$encBm = New-Object Text.UTF8Encoding($false)
[IO.File]::WriteAllText($cfgTest, '{"settings":{"WPOOL_QUOTA_TTL_HOURS":999}}', $encBm)
$env:WPOOL_LIB_ONLY = '1'
. $poolScript -State $st -Action status
$env:WPOOL_LIB_ONLY = ''
Check 'WPOOL_QUOTA_TTL_HOURS acima de 168 vira 168' ($QuotaTtlHours -eq 168) ([string]$QuotaTtlHours)
[IO.File]::WriteAllText($cfgTest, '{"settings":{"WPOOL_QUOTA_TTL_HOURS":0}}', $encBm)
$env:WPOOL_LIB_ONLY = '1'
. $poolScript -State $st -Action status
$env:WPOOL_LIB_ONLY = ''
Check 'WPOOL_QUOTA_TTL_HOURS abaixo de 1 vira 1' ($QuotaTtlHours -eq 1) ([string]$QuotaTtlHours)
Remove-Item -LiteralPath $cfgTest -Force -ErrorAction SilentlyContinue
$env:WPOOL_LIB_ONLY = '1'
. $poolScript -State $st -Action status
$env:WPOOL_LIB_ONLY = ''
Check 'WPOOL_QUOTA_TTL_HOURS padrao e 6' ($QuotaTtlHours -eq 6) ([string]$QuotaTtlHours)
$batBm = [IO.File]::ReadAllText($bat)
Check 'launcher nao tem mais teto 16 em WPOOL_COUNT' (-not ($batBm -match 'call :numcfg WPOOL_COUNT 4 16'))
Check 'launcher nao tem mais teto 16 em WPOOL_MAX' (-not ($batBm -match 'call :numcfg WPOOL_MAX 8 16'))
Check 'launcher aceita WPOOL_COUNT e WPOOL_MAX ate 32 nas duas passagens' (([regex]::Matches($batBm, 'call :numcfg WPOOL_COUNT 4 32')).Count -eq 2 -and ([regex]::Matches($batBm, 'call :numcfg WPOOL_MAX 8 32')).Count -eq 2)
$dispBm = [IO.File]::ReadAllText((Join-Path $repo 'launcher\multi-dispatcher.ps1'))
Check 'dispatcher passa -Reason quota no rotate de quota' ($dispBm -match 'Invoke-PoolScript -Action ''rotate'' -SlotNumber \$beforeSlot -Reason ''quota'' -Source ''egress''')
Check 'dispatcher nao passa motivo no rotate de preflight' (-not ($dispBm -match 'Invoke-PoolScript -Action ''rotate'' -SlotNumber \(\[int\]\$w\.slot\) -Reason'))

# ---- 18. calendario de quota (v1.14) ----------------------------------------------------------
Write-Host 'calendario de quota'
function CalLine([DateTime]$at, [string]$bp, [string]$ap, [int]$lived, [string]$cause = '__omit__', [int]$swap = 0) {
  $o = [ordered]@{ at = $at.ToUniversalTime().ToString('o'); slot = 1; ok = $true; beforePrefix = $bp; afterPrefix = $ap; livedSec = $lived }
  if ($cause -ne '__omit__') { $o['cause'] = $cause }
  if ($swap -gt 0) { $o['swap'] = $swap }
  return (ConvertTo-Json -Compress -InputObject $o)
}
function Write-CalLines([string[]]$lines) {
  [IO.File]::WriteAllLines((Join-Path $poolDir 'rotation-history.jsonl'), $lines, (New-Object Text.UTF8Encoding($false)))
  $script:quotaCal = $null
}
function New-CalSamplesHistory([int[]]$deltas) {
  $base = [DateTime]::Parse('2026-12-02T00:00:00Z').ToUniversalTime()
  $x = '2a09:feed:0:0'
  $p = '2a09:cccc:3:3'
  $step = 20000
  foreach ($d in $deltas) { if (([int]$d + 20000) -gt $step) { $step = [int]$d + 20000 } }
  $out = New-Object Collections.Generic.List[string]
  for ($i = 0; $i -lt $deltas.Count; $i++) {
    $hitAt = $base.AddSeconds(($i + 1) * $step)
    $d = [int]$deltas[$i]
    $out.Add((CalLine ($hitAt.AddSeconds(-20)) $x $p -1))
    $out.Add((CalLine $hitAt $p $x 30 'quota'))
    $out.Add((CalLine ($hitAt.AddSeconds(10)) $x $p -1))
    $out.Add((CalLine ($hitAt.AddSeconds($d + 600)) $p $x 600 'dead'))
  }
  return [string[]]$out
}
$t0Cal = [DateTime]::Parse('2026-12-01T12:00:00Z').ToUniversalTime()
$calX = '2a09:ffff:9:9'
$calA = @('2a09:aaaa:1:1', '2a09:bbbb:2:2', '2a09:dddd:4:4', '2a09:eeee:5:5', '2a09:9999:7:7', '2a09:8888:8:8', '2a09:1111:6:6')
$calLines = @(
  (CalLine ($t0Cal.AddSeconds(0)) $calA[0] $calX 30 'quota'),
  (CalLine ($t0Cal.AddSeconds(60)) $calX $calA[0] -1),
  (CalLine ($t0Cal.AddSeconds(3600)) $calA[0] $calX 600 'dead'),
  (CalLine ($t0Cal.AddSeconds(4000)) $calA[1] $calX 10 'quota'),
  (CalLine ($t0Cal.AddSeconds(5000)) $calA[2] $calX 15 'quota' 2),
  (CalLine ($t0Cal.AddSeconds(5600)) $calX $calA[2] -1),
  (CalLine ($t0Cal.AddSeconds(9000)) $calA[2] $calX 600 'dead'),
  (CalLine ($t0Cal.AddSeconds(9500)) $calA[3] $calX 20 'dead'),
  (CalLine ($t0Cal.AddSeconds(10000)) $calX $calA[3] -1),
  (CalLine ($t0Cal.AddSeconds(13000)) $calA[3] $calX 600 'dead'),
  (CalLine ($t0Cal.AddSeconds(14000)) $calA[4] $calX 25 'quota'),
  (CalLine ($t0Cal.AddSeconds(21000)) $calA[4] $calX 600 'dead'),
  (CalLine ($t0Cal.AddSeconds(25000)) $calA[5] $calX 20 'quota'),
  (CalLine ($t0Cal.AddSeconds(25010)) $calX $calA[5] -1),
  (CalLine ($t0Cal.AddSeconds(25500)) $calA[5] $calX 600 'dead'),
  (CalLine ($t0Cal.AddSeconds(30000)) $calA[6] $calX 5),
  (CalLine ($t0Cal.AddSeconds(30010)) $calX $calA[6] -1),
  (CalLine ($t0Cal.AddSeconds(33000)) $calA[6] $calX 600 'dead')
)
Write-CalLines $calLines
$calResA = Update-QuotaCalendar 8
$prefA = $calResA.prefixes[$calA[0]]
Check 'calendario: par hit->revive casa e mede o intervalo' ([int]$prefA.samples -eq 1 -and [double]$prefA.p10Sec -eq 3000 -and [double]$prefA.medianSec -eq 3000 -and [double]$prefA.minSec -eq 3000 -and [double]$prefA.maxSec -eq 3000 -and [int]$prefA.hits -eq 1 -and [int]$prefA.censored -eq 0 -and [string]$prefA.lastHitAt -ne '' -and [string]$prefA.lastReviveAt -ne '') ($prefA | ConvertTo-Json -Compress)
$prefB0 = $calResA.prefixes[$calA[1]]
Check 'calendario: hit sem revive nao casa (censored de diagnostico)' ([int]$prefB0.samples -eq 0 -and [int]$prefB0.hits -eq 1 -and [int]$prefB0.censored -eq 1 -and [double]$prefB0.p10Sec -eq -1) ($prefB0 | ConvertTo-Json -Compress)
$prefD = $calResA.prefixes[$calA[2]]
Check 'calendario: linha com swap e descartada do pareamento' ([int]$prefD.samples -eq 0 -and [int]$prefD.hits -eq 0) ($prefD | ConvertTo-Json -Compress)
$prefE = $calResA.prefixes[$calA[3]]
Check 'calendario: cause fora de quota/watcher nao e hit' ([int]$prefE.hits -eq 0 -and [int]$prefE.samples -eq 0) ($prefE | ConvertTo-Json -Compress)
$prefG = $calResA.prefixes[$calA[4]]
Check 'calendario: colisao (before repetido sem after) descarta o par' ([int]$prefG.samples -eq 0 -and [int]$prefG.hits -eq 1 -and [int]$prefG.censored -eq 1) ($prefG | ConvertTo-Json -Compress)
$prefH = $calResA.prefixes[$calA[5]]
Check 'calendario: intervalo nao positivo e descartado' ([int]$prefH.samples -eq 0 -and [int]$prefH.hits -eq 1) ($prefH | ConvertTo-Json -Compress)
$prefI = $calResA.prefixes[$calA[6]]
Check 'calendario: linha sem cause entra como hit' ([int]$prefI.samples -eq 1 -and [double]$prefI.p10Sec -eq 2400) ($prefI | ConvertTo-Json -Compress)
Check 'calendario: global soma amostras e conta censored' ([int]$calResA.global.samples -eq 2 -and [int]$calResA.global.hits -eq 5 -and [int]$calResA.global.censored -eq 3 -and [int]$calResA.historyLines -eq 18 -and [int]$calResA.version -eq 1 -and [int]$calResA.quickSec -eq 120 -and [int]$calResA.goodSec -eq 300) ([string]$calResA.global.samples + '/' + [string]$calResA.global.hits + '/' + [string]$calResA.global.censored)
Check 'calendario: global com menos de 8 amostras nao publica ttl' ([int]$calResA.global.ttlHours -eq -1) ([string]$calResA.global.ttlHours)

$calDeltas = @(10800, 12000, 13000, 14000, 15000, 16000, 17000, 18000)
$calBLines = @(New-CalSamplesHistory $calDeltas)
Write-CalLines $calBLines
$calResB = Update-QuotaCalendar 8
$prefCalB = $calResB.prefixes['2a09:cccc:3:3']
Check 'calendario: P10 e mediana na amostra conhecida' ([int]$prefCalB.samples -eq 8 -and [double]$prefCalB.p10Sec -eq 10800 -and [double]$prefCalB.medianSec -eq 15000 -and [double]$prefCalB.minSec -eq 10800 -and [double]$prefCalB.maxSec -eq 18000 -and [int]$prefCalB.hits -eq 8 -and [int]$prefCalB.censored -eq 0) ($prefCalB | ConvertTo-Json -Compress)
Check 'calendario: global usa mediana e publica ttlHours com >= 8 amostras' ([int]$calResB.global.samples -eq 8 -and [double]$calResB.global.p10Sec -eq 10800 -and [double]$calResB.global.medianSec -eq 15000 -and [int]$calResB.global.ttlHours -eq 4) ($calResB.global | ConvertTo-Json -Compress)

$calFileT = Join-Path $poolDir 'quota-calendar.json'
$calRawObj = Read-Json $calFileT
$rePrefs = Get-CalField $calRawObj 'prefixes'
$rePref = Get-CalField $rePrefs '2a09:cccc:3:3'
$reGlob = Get-CalField $calRawObj 'global'
Check 'quota-calendar.json e gravado e relido com os mesmos valores' ((Test-Path -LiteralPath $calFileT) -and $null -ne $calRawObj -and [int](Get-CalField $calRawObj 'version') -eq 1 -and [int](Get-CalField $calRawObj 'historyLines') -eq 32 -and [int](Get-CalField $reGlob 'samples') -eq 8 -and [double](Get-CalField $reGlob 'p10Sec') -eq 10800 -and [double](Get-CalField $reGlob 'medianSec') -eq 15000 -and [int](Get-CalField $reGlob 'ttlHours') -eq 4 -and [int](Get-CalField $reGlob 'hits') -eq 8 -and [int](Get-CalField $reGlob 'censored') -eq 0 -and [int](Get-CalField $rePref 'samples') -eq 8 -and [double](Get-CalField $rePref 'p10Sec') -eq 10800) ([string](Get-CalField $reGlob 'samples'))
$script:quotaCal = $null
$calReload = Get-QuotaCalendar
$rlGlob = Get-CalField $calReload 'global'
Check 'Get-QuotaCalendar rele o calendario gravado quando historyLines confere' ([int](Get-CalField $rlGlob 'samples') -eq 8 -and [int](Get-CalField $rlGlob 'ttlHours') -eq 4 -and [string](Get-CalField $calReload 'generatedAt') -eq [string](Get-CalField $calRawObj 'generatedAt')) ([string](Get-CalField $rlGlob 'ttlHours'))

# Throttle: same line count -> returns the stored calendar untouched; +50 lines -> recalculates.
$calObjT = Read-Json $calFileT
$calObjT.generatedAt = '2000-01-01T00:00:00.0000000Z'
Write-Json $calFileT $calObjT
$script:quotaCal = $null
$histT = Join-Path $poolDir 'rotation-history.jsonl'
$linesBeforeT = @([IO.File]::ReadAllLines($histT) | Where-Object { $_.Trim() }).Count
$gotSame = Get-QuotaCalendar
$afterSame = Read-Json $calFileT
$sameOk = ([string](Get-CalField $gotSame 'generatedAt') -eq '2000-01-01T00:00:00.0000000Z') -and ([string](Get-CalField $afterSame 'generatedAt') -eq '2000-01-01T00:00:00.0000000Z') -and ([int](Get-CalField $afterSame 'historyLines') -eq $linesBeforeT)
$allT = New-Object Collections.Generic.List[string]
foreach ($ln in [IO.File]::ReadAllLines($histT)) { if ($ln.Trim()) { $allT.Add($ln) } }
for ($i = 0; $i -lt 50; $i++) { $allT.Add('{}') }
[IO.File]::WriteAllLines($histT, [string[]]$allT, (New-Object Text.UTF8Encoding($false)))
$script:quotaCal = $null
$gotAfterT = Get-QuotaCalendar
$afterDiffT = Read-Json $calFileT
$gAfterT = Get-CalField $gotAfterT 'global'
$recalcOk = ([int](Get-CalField $gotAfterT 'historyLines') -eq ($linesBeforeT + 50)) -and ([int](Get-CalField $afterDiffT 'historyLines') -eq ($linesBeforeT + 50)) -and ([string](Get-CalField $gotAfterT 'generatedAt') -ne '2000-01-01T00:00:00.0000000Z') -and ([int](Get-CalField $gAfterT 'samples') -eq 8) -and ([int](Get-CalField $gAfterT 'ttlHours') -eq 4)
Check 'Get-QuotaCalendar so recalcula com diferenca >= 50 linhas' ($sameOk -and $recalcOk) ('same=' + $sameOk + ' recalc=' + $recalcOk)

$cfgCal = Join-Path $st 'config.json'
$encCal = New-Object Text.UTF8Encoding($false)
[IO.File]::WriteAllText($cfgCal, '{"settings":{"WPOOL_QUOTA_TTL_HOURS":"auto"}}', $encCal)
$env:WPOOL_LIB_ONLY = '1'
. $poolScript -State $st -Action status
$env:WPOOL_LIB_ONLY = ''
Check 'WPOOL_QUOTA_TTL_HOURS=auto ativa o modo auto sem quebrar o parse' ($QuotaTtlAuto -eq $true -and $QuotaTtlHours -eq 6) ([string]$QuotaTtlAuto + '/' + [string]$QuotaTtlHours)
$script:quotaCal = $null
Check 'auto com samples >= 8 devolve o TTL aprendido (4 h)' ((Get-QuotaTtlHours) -eq 4) ([string](Get-QuotaTtlHours))
Write-CalLines $calLines
$null = Update-QuotaCalendar 8
Check 'auto com amostra insuficiente volta ao fixo 6' ((Get-QuotaTtlHours) -eq 6) ([string](Get-QuotaTtlHours))
Write-CalLines $calBLines
$BurnedTtlHours = 72
$null = Update-QuotaCalendar 8
$BurnedTtlHours = 2
Check 'auto respeita o teto BurnedTtlHours' ((Get-QuotaTtlHours) -eq 2) ([string](Get-QuotaTtlHours))
$BurnedTtlHours = 72
$deltasBig = @(720000, 720000, 720000, 720000, 720000, 720000, 720000, 720000)
Write-CalLines @(New-CalSamplesHistory $deltasBig)
$BurnedTtlHours = 1000000
$calBig = Update-QuotaCalendar 8
Check 'auto respeita o clamp de 168 h' ([int]$calBig.global.ttlHours -eq 200 -and (Get-QuotaTtlHours) -eq 168) ([string]$calBig.global.ttlHours + '/' + [string](Get-QuotaTtlHours))
$BurnedTtlHours = 72
[IO.File]::WriteAllText($cfgCal, '{"settings":{"WPOOL_QUOTA_TTL_HOURS":6}}', $encCal)
$env:WPOOL_LIB_ONLY = '1'
. $poolScript -State $st -Action status
$env:WPOOL_LIB_ONLY = ''
Check 'WPOOL_QUOTA_TTL_HOURS=6 numerico fica no modo fixo' ($QuotaTtlAuto -eq $false -and $QuotaTtlHours -eq 6 -and (Get-QuotaTtlHours) -eq 6) ([string]$QuotaTtlAuto + '/' + [string](Get-QuotaTtlHours))

$sDed = Get-Slot 3
$sDed.burned = @()
Add-Burned $sDed '2a09:dead:1:1::1' 'dead'
$tLongDed = [DateTime]::Parse([string]$sDed.burned[0].until)
Add-Burned $sDed '2a09:dead:1:1::1' 'quota'
$tShortDed = [DateTime]::Parse([string]$sDed.burned[0].until)
$rShortDed = [string]$sDed.burned[0].reason
Add-Burned $sDed '2a09:dead:1:1::1' 'dead'
$tAfterDed = [DateTime]::Parse([string]$sDed.burned[0].until)
Check 'Add-Burned encurta until de entrada existente e troca o reason' ($tShortDed -lt $tLongDed -and (($tLongDed - $tShortDed).TotalHours -gt 60) -and $rShortDed -eq 'quota' -and @($sDed.burned).Count -eq 1) ([string](($tLongDed - $tShortDed).TotalHours) + 'h ' + $rShortDed)
Check 'Add-Burned nunca alonga until de entrada existente' ([Math]::Abs(($tAfterDed - $tShortDed).TotalHours) -lt 0.01 -and [string]$sDed.burned[0].reason -eq 'quota' -and @($sDed.burned).Count -eq 1) ([string](($tAfterDed - $tShortDed).TotalHours) + 'h ' + [string]$sDed.burned[0].reason)

[IO.File]::WriteAllText($cfgCal, '{"settings":{"WPOOL_QUOTA_TTL_HOURS":"auto"}}', $encCal)
$env:WPOOL_LIB_ONLY = '1'
. $poolScript -State $st -Action status
$env:WPOOL_LIB_ONLY = ''
Write-CalLines $calBLines
$null = Update-QuotaCalendar 8
Write-PoolStatus @()
$pstCal = Read-Json (Join-Path $poolDir 'pool-status.json')
Check 'pool-status publica quotaTtlHours e quotaSamples' ($pstCal -and [int]$pstCal.quotaTtlHours -eq 4 -and [int]$pstCal.quotaSamples -eq 8) ([string]$pstCal.quotaTtlHours + '/' + [string]$pstCal.quotaSamples)
Remove-Item -LiteralPath $cfgCal -Force -ErrorAction SilentlyContinue

# ---- 19. parada por exaustao (v1.15) ----------------------------------------------------------
Write-Host 'parada por exaustao'
foreach ($sn in @(Get-SlotNumbers)) {
  Remove-Item -LiteralPath (SlotDir $sn) -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath (Join-Path $poolDir ((SlotName $sn) + '.lock')) -Force -ErrorAction SilentlyContinue
}
function ExBurn([string]$ip, [string]$reason, [int]$minutes) {
  return [pscustomobject]@{ ip = $ip; at = (Get-Date).ToString('o'); until = (Get-Date).AddMinutes($minutes).ToString('o'); reason = $reason }
}
function Set-ExSlot([int]$n, [string]$ip, $burned = @()) {
  $s = Get-Slot $n
  $s.ip = $ip; $s.health = 'up'; $s.colo = 'GRU'; $s.warp = 'on'; $s.pid = 4242; $s.owner = $null
  $s.burned = @($burned)
  Save-Slot $s
}
$exIpA = '2a09:f001:1:1::1'
$exIpB = '2a09:f002:2:2::1'

Set-ExSlot 1 $exIpA @((ExBurn $exIpA 'quota' 120))
Set-ExSlot 2 $exIpB @((ExBurn $exIpB 'quota' 180))
$ex1 = Test-PoolExhausted
$ex1NextOk = $false
try { $ex1NextOk = ([DateTime]::Parse([string]$ex1.nextFreeAt)).ToUniversalTime() -gt (Get-Date).ToUniversalTime().AddMinutes(45) } catch { }
Check 'exaustao: diagnostico nao conclui exaustao por historico (exhausted=false)' ([bool]$ex1.exhausted -eq $false -and [string]$ex1.why -eq '' -and [int]$ex1.available64 -eq 0 -and [string]$ex1.nextFreeAt -ne '' -and $ex1NextOk) ($ex1 | ConvertTo-Json -Compress)

Set-ExSlot 1 $exIpA @((ExBurn $exIpA 'dead' 600), (ExBurn $exIpA 'quota' -5))
Set-ExSlot 2 $exIpB @((ExBurn $exIpB 'dead' 600))
$ex2 = Test-PoolExhausted
Check 'exaustao: sem quota viva nextFreeAt vazio e nada disponivel' ([bool]$ex2.exhausted -eq $false -and [int]$ex2.available64 -eq 0 -and [string]$ex2.nextFreeAt -eq '' -and [string]$ex2.why -eq '') ($ex2 | ConvertTo-Json -Compress)

Set-ExSlot 1 $exIpA @((ExBurn $exIpA 'quota' 180))
Set-ExSlot 2 $exIpB @()
$ex3 = Test-PoolExhausted
Check 'exaustao: um /64 livre disponivel (available64=1)' ([bool]$ex3.exhausted -eq $false -and [int]$ex3.available64 -eq 1 -and [string]$ex3.why -eq '') ($ex3 | ConvertTo-Json -Compress)

Set-ExSlot 1 $exIpA @((ExBurn $exIpA 'quota' 10))
Set-ExSlot 2 $exIpB @((ExBurn $exIpB 'quota' 20))
$ex4 = Test-PoolExhausted
$ex4NextOk = $false
try { $ex4NextOk = ([DateTime]::Parse([string]$ex4.nextFreeAt)).ToUniversalTime() -le (Get-Date).ToUniversalTime().AddMinutes(15) -and ([DateTime]::Parse([string]$ex4.nextFreeAt)).ToUniversalTime() -gt (Get-Date).ToUniversalTime().AddMinutes(8) } catch { }
Check 'exaustao: nextFreeAt e a menor quota viva' ([bool]$ex4.exhausted -eq $false -and [int]$ex4.available64 -eq 0 -and [string]$ex4.why -eq '' -and $ex4NextOk) ($ex4 | ConvertTo-Json -Compress)

Set-ExSlot 1 $exIpA @((ExBurn '2a09:f002:2:2::9' 'dead' 60))
Set-ExSlot 2 $exIpB @((ExBurn '2a09:f001:1:1::9' 'dead' 60))
$ex5 = Test-PoolExhausted
Check 'exaustao: /64 queimado em outro slot nao fica disponivel' ([int]$ex5.available64 -eq 0 -and [string]$ex5.nextFreeAt -eq '' -and [bool]$ex5.exhausted -eq $false) ($ex5 | ConvertTo-Json -Compress)

Set-ExSlot 1 $exIpA @((ExBurn $exIpA 'quota' 120))
Set-ExSlot 2 $exIpB @((ExBurn $exIpB 'quota' 180))
Write-PoolStatus @(Get-AllSlots)
$pstEx = Read-Json (Join-Path $poolDir 'pool-status.json')
$pstExOk = ($null -ne $pstEx -and $null -ne $pstEx.PSObject.Properties['exhausted'] -and $null -ne $pstEx.PSObject.Properties['nextFreeAt'] -and $null -ne $pstEx.PSObject.Properties['available64'])
Check 'pool-status publica exhausted=false, nextFreeAt e available64' ($pstExOk -and [bool]$pstEx.exhausted -eq $false -and [int]$pstEx.available64 -eq 0 -and [string]$pstEx.nextFreeAt -ne '') ([string]$pstEx.exhausted + '/' + [string]$pstEx.nextFreeAt + '/' + [string]$pstEx.available64)

$cfgEx = Join-Path $st 'config.json'
$encEx = New-Object Text.UTF8Encoding($false)
[IO.File]::WriteAllText($cfgEx, '{"settings":{"WPOOL_EXHAUST_HORIZON_MIN":0}}', $encEx)
$env:WPOOL_LIB_ONLY = '1'
. $poolScript -State $st -Action status
$env:WPOOL_LIB_ONLY = ''
Check 'WPOOL_EXHAUST_HORIZON_MIN abaixo de 1 vira 1' ($ExhaustHorizonMin -eq 1) ([string]$ExhaustHorizonMin)
[IO.File]::WriteAllText($cfgEx, '{"settings":{"WPOOL_EXHAUST_HORIZON_MIN":99999}}', $encEx)
$env:WPOOL_LIB_ONLY = '1'
. $poolScript -State $st -Action status
$env:WPOOL_LIB_ONLY = ''
Check 'WPOOL_EXHAUST_HORIZON_MIN acima de 1440 vira 1440' ($ExhaustHorizonMin -eq 1440) ([string]$ExhaustHorizonMin)
Remove-Item -LiteralPath $cfgEx -Force -ErrorAction SilentlyContinue
$env:WPOOL_LIB_ONLY = '1'
. $poolScript -State $st -Action status
$env:WPOOL_LIB_ONLY = ''
Check 'WPOOL_EXHAUST_HORIZON_MIN padrao e 45' ($ExhaustHorizonMin -eq 45) ([string]$ExhaustHorizonMin)

# ---- 19b. gate empirico de rotacao (v1.15): knobs e Test-RotateDry ------------------------------
Write-Host 'gate empirico de rotacao'
[IO.File]::WriteAllText($cfgEx, '{"settings":{"WPOOL_ROTATE_DRY_MIN":0,"WPOOL_ROTATE_DRY_TRIES":0}}', $encEx)
$env:WPOOL_LIB_ONLY = '1'
. $poolScript -State $st -Action status
$env:WPOOL_LIB_ONLY = ''
Check 'WPOOL_ROTATE_DRY_MIN/TRIES abaixo de 1 viram 1' ($RotateDryMin -eq 1 -and $RotateDryTries -eq 1) ([string]$RotateDryMin + '/' + [string]$RotateDryTries)
[IO.File]::WriteAllText($cfgEx, '{"settings":{"WPOOL_ROTATE_DRY_MIN":99999,"WPOOL_ROTATE_DRY_TRIES":99}}', $encEx)
$env:WPOOL_LIB_ONLY = '1'
. $poolScript -State $st -Action status
$env:WPOOL_LIB_ONLY = ''
Check 'WPOOL_ROTATE_DRY_MIN/TRIES acima do teto viram 1440/20' ($RotateDryMin -eq 1440 -and $RotateDryTries -eq 20) ([string]$RotateDryMin + '/' + [string]$RotateDryTries)
Remove-Item -LiteralPath $cfgEx -Force -ErrorAction SilentlyContinue
$env:WPOOL_LIB_ONLY = '1'
. $poolScript -State $st -Action status
$env:WPOOL_LIB_ONLY = ''
Check 'WPOOL_ROTATE_DRY_MIN/TRIES padrao e 30/4' ($RotateDryMin -eq 30 -and $RotateDryTries -eq 4) ([string]$RotateDryMin + '/' + [string]$RotateDryTries)

function DryJsonT([int]$minutesAgo, [bool]$ok, [string]$reason = 'watcher', [string]$before = 'fd00:1:2:3::1', [string]$after = 'fd00:9:9:9::9') {
  return (ConvertTo-Json -Compress -InputObject ([ordered]@{
    at = (Get-Date).ToUniversalTime().AddMinutes(-1 * $minutesAgo).ToString('o')
    reason = $reason; ok = $ok; before = $before; after = $after
  }))
}
function Write-DryHistT([string[]]$lines) {
  [IO.File]::WriteAllLines((Join-Path $poolDir 'rotation-history.jsonl'), $lines, (New-Object Text.UTF8Encoding($false)))
}
$dryHistT = Join-Path $poolDir 'rotation-history.jsonl'
$dryHistBakT = $null
if (Test-Path -LiteralPath $dryHistT) { $dryHistBakT = [IO.File]::ReadAllText($dryHistT) }

Write-DryHistT @((DryJsonT 1 $false), (DryJsonT 2 $false), (DryJsonT 3 $false), (DryJsonT 4 $false))
$dryR1 = Test-RotateDry
Check 'rotate-dry: 4 tentativas recentes sem /64 novo = dry' ([bool]$dryR1.dry -eq $true -and [int]$dryR1.tries -eq 4 -and [int]$dryR1.fresh -eq 0) ('dry=' + $dryR1.dry + ' tries=' + $dryR1.tries + ' fresh=' + $dryR1.fresh)

Write-DryHistT @((DryJsonT 1 $false), (DryJsonT 2 $true 'watcher' 'fd00:1:2:3::1' 'fd00:2:2:3::1'), (DryJsonT 3 $false), (DryJsonT 4 $false))
$dryR2 = Test-RotateDry
Check 'rotate-dry: uma saida fresca entre as tentativas limpa o veredito' ([bool]$dryR2.dry -eq $false -and [int]$dryR2.fresh -eq 1) ('dry=' + $dryR2.dry + ' tries=' + $dryR2.tries + ' fresh=' + $dryR2.fresh)

Write-DryHistT @((DryJsonT 1 $false), (DryJsonT 2 $false), (DryJsonT 3 $false))
$dryR3 = Test-RotateDry
Check 'rotate-dry: menos tentativas que o minimo nao e dry' ([bool]$dryR3.dry -eq $false -and [int]$dryR3.tries -eq 3) ('dry=' + $dryR3.dry + ' tries=' + $dryR3.tries + ' fresh=' + $dryR3.fresh)

Write-DryHistT @((DryJsonT 180 $false), (DryJsonT 181 $false), (DryJsonT 182 $false), (DryJsonT 183 $false))
$dryR4 = Test-RotateDry
Check 'rotate-dry: tentativas fora da janela nao contam' ([bool]$dryR4.dry -eq $false -and [int]$dryR4.tries -eq 0) ('dry=' + $dryR4.dry + ' tries=' + $dryR4.tries + ' fresh=' + $dryR4.fresh)

Write-DryHistT @((DryJsonT 1 $false 'boot'), (DryJsonT 2 $false 'boot'), (DryJsonT 3 $false 'boot'), (DryJsonT 4 $false 'boot'))
$dryR5 = Test-RotateDry
Check 'rotate-dry: motivo boot nao entra no gate' ([bool]$dryR5.dry -eq $false -and [int]$dryR5.tries -eq 0) ('dry=' + $dryR5.dry + ' tries=' + $dryR5.tries + ' fresh=' + $dryR5.fresh)

# v1.16: Test-RotateDry valida o historico inteiro na janela: legadas (sem reason) e reason vazio
# contam; malformadas, IPv6 invalido, prefixo declarado divergente, mesma /64, familia queimada,
# slot queimado (swap tem prioridade sobre slot) e motivo nao-quota nao contam como saida nova.
$leg1 = ConvertTo-Json -Compress -InputObject ([ordered]@{ at = (Get-Date).ToUniversalTime().AddMinutes(-1).ToString('o'); ok = $false; before = 'fd00:1:2:3::1'; after = 'fd00:9:9:9::9' })
$leg2 = ConvertTo-Json -Compress -InputObject ([ordered]@{ at = (Get-Date).ToUniversalTime().AddMinutes(-2).ToString('o'); ok = $false; before = 'fd00:1:2:3::1'; after = 'fd00:9:9:9::9'; reason = '' })
Write-DryHistT @($leg1, $leg2, $leg1, $leg2)
$dryR6 = Test-RotateDry
Check 'rotate-dry: legadas sem reason e reason vazio contam como quota/watcher' ([bool]$dryR6.dry -eq $true -and [int]$dryR6.tries -eq 4 -and [int]$dryR6.fresh -eq 0) ('dry=' + $dryR6.dry + ' tries=' + $dryR6.tries + ' fresh=' + $dryR6.fresh)

$dryMal = @('{nao json', '{}', '[]', (ConvertTo-Json -Compress -InputObject ([ordered]@{ at = 'data-invalida'; ok = $true; reason = 'quota'; before = 'fd00:1:2:3::1'; after = 'fd00:9:9:9::9' })))
Write-DryHistT @($dryMal[0], (DryJsonT 4 $false), $dryMal[1], (DryJsonT 3 $false), $dryMal[2], (DryJsonT 2 $false), $dryMal[3], (DryJsonT 1 $false), (DryJsonT 5 $false 'exit'))
$dryR7 = Test-RotateDry
Check 'rotate-dry: linhas malformadas e data invalida sao ignoradas' ([bool]$dryR7.dry -eq $true -and [int]$dryR7.tries -eq 4) ('dry=' + $dryR7.dry + ' tries=' + $dryR7.tries)

Write-DryHistT @((DryJsonT 1 $true 'quota' 'fd00:1:2:3::1' 'nao-e-ip'), (DryJsonT 2 $true 'quota' 'fd00:1:2:3::1' 'fd00:1:2:3::2'), (DryJsonT 3 $true 'quota' 'fd00:1:2:3::1' 'fd00:9:9:9::9'))
$dryR8 = Test-RotateDry
Check 'rotate-dry: IPv6 invalido e mesma /64 nao sao saida nova' ([bool]$dryR8.dry -eq $false -and [int]$dryR8.tries -eq 3 -and [int]$dryR8.fresh -eq 1) ('dry=' + $dryR8.dry + ' tries=' + $dryR8.tries + ' fresh=' + $dryR8.fresh)
Write-DryHistT @((DryJsonT 1 $true 'quota' 'fd00:1:2:3::1' 'nao-e-ip'), (DryJsonT 2 $true 'quota' 'fd00:1:2:3::1' 'fd00:1:2:3::2'), (DryJsonT 3 $true 'quota' 'fd00:1:2:3::1' 'fd00:1:2:3::3'), (DryJsonT 4 $false 'quota'))
$dryR9 = Test-RotateDry
Check 'rotate-dry: quatro tentativas sem /64 novo = dry' ([bool]$dryR9.dry -eq $true -and [int]$dryR9.tries -eq 4 -and [int]$dryR9.fresh -eq 0) ('dry=' + $dryR9.dry + ' tries=' + $dryR9.tries + ' fresh=' + $dryR9.fresh)

$bpGood = Get-Prefix64 'fd00:1:2:3::1'
$apGood = Get-Prefix64 'fd00:9:9:9::9'
$pMismatch = ConvertTo-Json -Compress -InputObject ([ordered]@{ at = (Get-Date).ToUniversalTime().AddMinutes(-1).ToString('o'); reason = 'quota'; ok = $true; before = 'fd00:1:2:3::1'; after = 'fd00:9:9:9::9'; beforePrefix = 'fd00:9:9:9' })
$pMatch = ConvertTo-Json -Compress -InputObject ([ordered]@{ at = (Get-Date).ToUniversalTime().AddMinutes(-2).ToString('o'); reason = 'quota'; ok = $true; before = 'fd00:1:2:3::1'; after = 'fd00:9:9:9::9'; beforePrefix = $bpGood; afterPrefix = $apGood })
Write-DryHistT @($pMismatch)
$dryR10 = Test-RotateDry
Check 'rotate-dry: prefixo declarado divergente nao e saida nova' ([int]$dryR10.fresh -eq 0) ('fresh=' + $dryR10.fresh)
Write-DryHistT @($pMatch)
$dryR11 = Test-RotateDry
Check 'rotate-dry: prefixos declarados corretos aceitam a saida nova' ([int]$dryR11.fresh -eq 1) ('fresh=' + $dryR11.fresh)

# familia queimada: after fd00:9:9:9::9 na familia fd00:9:*:9::9
$famAfterDry = Get-Family 'fd00:9:9:9::9'
Set-Outcomes $famAfterDry @('q', 'q')
Write-DryHistT @((DryJsonT 1 $true 'quota' 'fd00:1:2:3::1' 'fd00:9:9:9::9'))
$dryR12 = Test-RotateDry
Check 'rotate-dry: saida em familia queimada nao e fresca' ([int]$dryR12.fresh -eq 0) ('fresh=' + $dryR12.fresh)
$allFamDry = Read-Families
if ($allFamDry.ContainsKey($famAfterDry)) { $allFamDry.Remove($famAfterDry); Write-Json $familiesFile $allFamDry }
Write-DryHistT @((DryJsonT 1 $true 'quota' 'fd00:1:2:3::1' 'fd00:9:9:9::9'))
$dryR13 = Test-RotateDry
Check 'rotate-dry: familia limpa volta a aceitar a saida' ([int]$dryR13.fresh -eq 1) ('fresh=' + $dryR13.fresh)

# slot queimado: slot 3 tem fd00:9:9:9::1 queimado (mesma /64 do after); swap tem prioridade sobre slot
$sD3 = Get-Slot 3
$sD3.burned = @([ordered]@{ ip = 'fd00:9:9:9::1'; at = (Get-Date).ToString('o'); until = (Get-Date).AddHours(2).ToString('o'); reason = 'dead' })
Save-Slot $sD3
$sD4 = Get-Slot 4
$sD4.burned = @()
Save-Slot $sD4
$slotLine = ConvertTo-Json -Compress -InputObject ([ordered]@{ at = (Get-Date).ToUniversalTime().AddMinutes(-1).ToString('o'); reason = 'quota'; ok = $true; slot = 3; before = 'fd00:1:2:3::1'; after = 'fd00:9:9:9::9' })
$swapLine = ConvertTo-Json -Compress -InputObject ([ordered]@{ at = (Get-Date).ToUniversalTime().AddMinutes(-1).ToString('o'); reason = 'quota'; ok = $true; slot = 3; swap = 4; before = 'fd00:1:2:3::1'; after = 'fd00:9:9:9::9' })
Write-DryHistT @($slotLine)
$dryR14 = Test-RotateDry
Check 'rotate-dry: saida queimada no slot alvo nao e fresca' ([int]$dryR14.fresh -eq 0) ('fresh=' + $dryR14.fresh)
Write-DryHistT @($swapLine)
$dryR15 = Test-RotateDry
Check 'rotate-dry: swap usa o slot de destino e nao o slot de origem' ([int]$dryR15.fresh -eq 1) ('fresh=' + $dryR15.fresh)
$sD4 = Get-Slot 4
$sD4.burned = @([ordered]@{ ip = 'fd00:9:9:9::2'; at = (Get-Date).ToString('o'); until = (Get-Date).AddHours(2).ToString('o'); reason = 'dead' })
Save-Slot $sD4
Write-DryHistT @($swapLine)
$dryR16 = Test-RotateDry
Check 'rotate-dry: swap com saida queimada no slot de destino e rejeitado' ([int]$dryR16.fresh -eq 0) ('fresh=' + $dryR16.fresh)

Write-DryHistT @((DryJsonT 1 $false), (DryJsonT 2 $false), (DryJsonT 3 $false))
$dryR17 = Test-RotateDry -MinTries 3
$dryR18 = Test-RotateDry -MinTries 4
Check 'rotate-dry: MinTries decide o empate com poucas tentativas' ([bool]$dryR17.dry -eq $true -and [int]$dryR17.tries -eq 3 -and [bool]$dryR18.dry -eq $false) ('m3=' + $dryR17.dry + ' m4=' + $dryR18.dry)

if ($null -ne $dryHistBakT) { [IO.File]::WriteAllText($dryHistT, $dryHistBakT, (New-Object Text.UTF8Encoding($false))) }
else { Remove-Item -LiteralPath $dryHistT -Force -ErrorAction SilentlyContinue }

$batEx = [IO.File]::ReadAllText($bat)
$reCap = 'set "OC_WPRC=0"\r?\n[^\r\n]*-File "%OC_POOL_STATE%\\warp-pool\.ps1" -Action rotate[^\r\n]*>nul 2>&1\r?\nset "OC_WPRC=%errorlevel%"\r?\nif "%OC_WPRC%"=="0" goto :vpn_run_pool_reread'
Check 'launcher captura o errorlevel do rotate em OC_WPRC' ($batEx -match $reCap)
$m9 = $batEx.IndexOf('if "%OC_WPRC%"=="9" goto :pool_exhausted')
$mVer = $batEx.IndexOf('rotate gave no new IP; verifying the current exit')
$hasQb = $batEx -match '(?m)^:pool_exhausted\r?$'
Check 'launcher no exit 9 vai para pool_exhausted antes do verify' ($m9 -ge 0 -and $hasQb -and $mVer -ge 0 -and $m9 -lt $mVer) ('m9=' + $m9 + ' verify=' + $mVer + ' label=' + $hasQb)
$reVer = 'call :log "warp pool: slot %OC_POOL_SLOT% rotate gave no new IP; verifying the current exit" vpn\r?\n"%PSX%" -NoProfile -ExecutionPolicy Bypass -File "%OC_POOL_STATE%\\warp-pool\.ps1" -Action verify -Slot %OC_POOL_SLOT% -State "%OC_POOL_STATE%" >nul 2>&1\r?\nif not errorlevel 1 goto :vpn_run_pool_reread'
Check 'launcher mantem o caminho de verify para os outros exits do rotate' ($batEx -match $reVer)
$nCmdPool = ([regex]::Matches($batEx, '-Command\s+"&\s*''?%OC_POOL_STATE%\\warp-pool\.ps1')).Count
Check 'launcher chama warp-pool so com -File (exit 7/9/2 reais)' ($nCmdPool -eq 0) ('restam=' + [string]$nCmdPool)
$nFilePool = ([regex]::Matches($batEx, '-File "%OC_POOL_STATE%\\warp-pool\.ps1" -Action')).Count
Check 'launcher usa -File -Action em todas as chamadas do pool' ($nFilePool -ge 10) ([string]$nFilePool)
Check 'OC_WPSWAP usa aspas duplas' ((-not ($batEx -match "OC_WPSWAP= -Swap -Instance '")) -and ($batEx -match 'OC_WPSWAP= -Swap -Instance "%OC_SID%"'))
Check 'quota_blocked segue para o RESLIMIT' ($batEx -match '(?m)^if defined RESLIMIT goto :quota_blocked\r?$')

# ---- 19c. Rotate-Slot transacional (v1.16) -----------------------------------------------------
Write-Host 'rotacao transacional'
$origStartSlotRot = ${function:Start-Slot}
$script:rotCalls = @()
$rotOldIp = '2a09:7000:1:1::1'
$rotIpSince0 = (Get-Date).AddMinutes(-10).ToString('o')
$sR = Get-Slot 4
$sR.ip = $rotOldIp; $sR.health = 'up'; $sR.pid = 4242; $sR.pidStart = [long]0; $sR.owner = $null; $sR.burned = @(); $sR.rotations = 0
$sR | Add-Member -NotePropertyName ipSince -NotePropertyValue $rotIpSince0 -Force
Save-Slot $sR
$Reason = ''
$rotHistT = Join-Path $poolDir 'rotation-history.jsonl'
function Start-Slot {
  param([int]$n, [switch]$NewIdentity, [string]$PrevIp = '', [int]$WaitSec = 25, [switch]$AvoidBurned, [switch]$NextEndpoint, [switch]$AvoidBadFamily, [string[]]$AvoidFamilies = @())
  $script:rotCalls += ('fail:' + [string]$NewIdentity)
  return @{ ok = $false; reason = 'no trace'; slot = $n; ip = '' }
}
$rFail = Rotate-Slot 4
$sRF = Get-Slot 4
$lkFree = Lock-Slot 4 100
$lockFreeOk = ($null -ne $lkFree); if ($lkFree) { $lkFree.Dispose() }
$lastRotLine = ([IO.File]::ReadAllLines($rotHistT) | Where-Object { $_.Trim() } | Select-Object -Last 1 | ConvertFrom-Json)
Check 'rotacao falha mantem IP, ipSince e nao queima o antigo' ((-not [bool]$rFail.ok) -and [string]$sRF.ip -eq $rotOldIp -and [string]$sRF.ipSince -eq $rotIpSince0 -and @($sRF.burned).Count -eq 0 -and [int]$sRF.rotations -eq 1 -and [string]$sRF.health -eq 'degraded' -and $lockFreeOk) ('ok=' + $rFail.ok + ' ip=' + $sRF.ip + ' since=' + $sRF.ipSince + ' burned=' + @($sRF.burned).Count + ' rot=' + $sRF.rotations + ' health=' + $sRF.health + ' lock=' + $lockFreeOk)
Check 'rotacao falha registra linha ok=false com before/after antigos' ([bool]$lastRotLine.ok -eq $false -and [string]$lastRotLine.before -eq $rotOldIp -and [string]$lastRotLine.after -eq $rotOldIp -and [int]$lastRotLine.same64 -eq 0) ([string]$lastRotLine.before + '->' + [string]$lastRotLine.after + ' ok=' + [string]$lastRotLine.ok)

$script:rotCalls = @()
function Start-Slot {
  param([int]$n, [switch]$NewIdentity, [string]$PrevIp = '', [int]$WaitSec = 25, [switch]$AvoidBurned, [switch]$NextEndpoint, [switch]$AvoidBadFamily, [string[]]$AvoidFamilies = @())
  $script:rotCalls += ('same:' + [string]$n + ':' + [string]$NewIdentity)
  return @{ ok = $true; reason = ''; slot = $n; ip = '2a09:7000:1:1::2'; port = 42004; trace = [pscustomobject]@{ ip = '2a09:7000:1:1::2'; colo = 'GRU'; warp = 'on' } }
}
$rSame = Rotate-Slot 4
$sRS = Get-Slot 4
$lastSameLine = ([IO.File]::ReadAllLines($rotHistT) | Where-Object { $_.Trim() } | Select-Object -Last 1 | ConvertFrom-Json)
Check 'rotacao same64 conta por tentativa e nao aceita como nova' ((-not [bool]$rSame.ok) -and [int]$rSame.same64 -eq 6 -and @($script:rotCalls).Count -eq 7 -and [string]$sRS.ip -eq $rotOldIp -and @($sRS.burned).Count -eq 0 -and [string]$sRS.ipSince -eq $rotIpSince0 -and [int]$sRS.rotations -eq 2 -and [int]$lastSameLine.same64 -eq 6 -and $lastSameLine.beforePrefix -eq $lastSameLine.afterPrefix) ('ok=' + $rSame.ok + ' same64=' + $rSame.same64 + ' calls=' + @($script:rotCalls).Count + ' ip=' + $sRS.ip + ' burn=' + @($sRS.burned).Count + ' hist=' + $lastSameLine.same64)

$script:rotCalls = @()
function Start-Slot {
  param([int]$n, [switch]$NewIdentity, [string]$PrevIp = '', [int]$WaitSec = 25, [switch]$AvoidBurned, [switch]$NextEndpoint, [switch]$AvoidBadFamily, [string[]]$AvoidFamilies = @())
  $script:rotCalls += ('ok:' + [string]$n)
  return @{ ok = $true; reason = ''; slot = $n; ip = '2a09:7001:2:2::9'; port = 42004; trace = [pscustomobject]@{ ip = '2a09:7001:2:2::9'; colo = 'GRU'; warp = 'on' } }
}
$rOk = Rotate-Slot 4 -BurnReason quota
$sRO = Get-Slot 4
$lastOkLine = ([IO.File]::ReadAllLines($rotHistT) | Where-Object { $_.Trim() } | Select-Object -Last 1 | ConvertFrom-Json)
$sinceAge = 9999.0
try { $sinceAge = ((Get-Date) - [DateTime]::Parse([string]$sRO.ipSince)).TotalSeconds } catch { }
$burnOld = @($sRO.burned | Where-Object { [string]$_.ip -eq $rotOldIp -and [string]$_.reason -eq 'quota' }).Count
Check 'rotacao com saida nova queima o antigo, zera ipSince e grava historico' ([bool]$rOk.ok -and [string]$sRO.ip -eq '2a09:7001:2:2::9' -and $sinceAge -ge 0 -and $sinceAge -lt 10 -and $burnOld -eq 1 -and (Test-IpBurnedInSlot $sRO $rotOldIp) -and [int]$sRO.rotations -eq 3 -and [bool]$lastOkLine.ok -and [string]$lastOkLine.before -eq $rotOldIp -and [string]$lastOkLine.after -eq '2a09:7001:2:2::9' -and $lastOkLine.afterPrefix -ne $lastOkLine.beforePrefix) ('ok=' + $rOk.ok + ' ip=' + $sRO.ip + ' age=' + $sinceAge + ' burn=' + $burnOld + ' rot=' + $sRO.rotations)
Set-Item -Path Function:\Start-Slot -Value $origStartSlotRot

# ---- 20. hibrido WARP/WireGuard por slot (v1.15) -------------------------------------------------
Write-Host 'hibrido manual'
foreach ($sn in @(Get-SlotNumbers)) {
  Remove-Item -LiteralPath (SlotDir $sn) -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath (Join-Path $poolDir ((SlotName $sn) + '.lock')) -Force -ErrorAction SilentlyContinue
}
$wgDirT = Join-Path $st 'wg'
New-Item -ItemType Directory -Force -Path $wgDirT | Out-Null
$encWgT = New-Object Text.UTF8Encoding($false)
function Write-WgTestFile([string]$name, [string]$text) {
  [IO.File]::WriteAllText((Join-Path $wgDirT $name), $text, $encWgT)
}
Write-WgTestFile 'slot02.conf' 'base-conf'
Write-WgTestFile 'slot02.home.conf' 'home-conf'
Write-WgTestFile 'slot02.work.conf' 'work-conf'
Write-WgTestFile 'slot03.conf' 'single-conf'
Write-WgTestFile 'slot020.conf' 'not-slot02'
Write-WgTestFile 'slot02x.conf' 'not-slot02'
$WgDir = $wgDirT

$cand2 = @(Get-WgCandidates 2)
$cand2Ok = ($cand2.Count -eq 3 -and $cand2[0] -eq 'slot02.conf' -and $cand2[1] -eq 'slot02.home.conf' -and $cand2[2] -eq 'slot02.work.conf')
Check 'wg-candidates: base primeiro e extras ordenados' $cand2Ok ($cand2 -join ',')
$cand3 = @(Get-WgCandidates 3)
Check 'wg-candidates: nao devolve .conf de outro slot' ($cand3.Count -eq 1 -and $cand3[0] -eq 'slot03.conf') ($cand3 -join ',')
Check 'wg-candidates: slot sem .conf devolve vazio' (@(Get-WgCandidates 1).Count -eq 0) ([string]@(Get-WgCandidates 1).Count)

$slot4Dir = SlotDir 4
New-Item -ItemType Directory -Force -Path $slot4Dir | Out-Null
[IO.File]::WriteAllText((SlotJsonPath 4), '{"slot":4,"port":42004,"ip":"","health":"down"}', $encWgT)
$sOld4 = Get-Slot 4
Check 'slot antigo sem wgFile/wgCandidates le sem erro' ([string]$sOld4.wgFile -eq '' -and [int]$sOld4.wgCandidates -eq 0 -and $null -ne $sOld4.PSObject.Properties['wgFile'] -and $null -ne $sOld4.PSObject.Properties['wgCandidates']) ([string]$sOld4.wgFile + '/' + [string]$sOld4.wgCandidates)

function Reset-WgSlot([int]$n, [string]$ip) {
  $s = Get-Slot $n
  $s.ip = $ip; $s.health = 'up'; $s.colo = 'GRU'; $s.warp = 'on'; $s.pid = 4242; $s.owner = $null
  $s.identity = 'manual'; $s.wgFile = ''; $s.wgCandidates = 0; $s.burned = @()
  Save-Slot $s
}
Reset-WgSlot 2 '2a09:4444:1:1::1'
Reset-WgSlot 3 '2a09:1234:1:1::1'
$Reason = ''; $Cause = ''; $Source = ''; $Matched = ''; $Streak = 0
$script:wgStartLog = @()
function Start-Slot([int]$n, [switch]$NewIdentity, [string]$PrevIp = '', [int]$WaitSec = 25, [switch]$AvoidBurned, [switch]$NextEndpoint, [switch]$AvoidBadFamily, [string[]]$AvoidFamilies = @()) {
  $s = Get-Slot $n
  $script:wgStartLog += ([string]$n + ':' + [string]$s.wgFile)
  $ip = $PrevIp
  if ($n -eq 3) { $ip = '2a09:1234:2:2::1' }
  elseif ($n -eq 2 -and [string]$s.wgFile -eq 'slot02.home.conf') { $ip = '2a09:5555:2:2::1' }
  if ($ip) { $s.ip = $ip; $s.health = 'up'; Save-Slot $s }
  return @{ ok = $true; reason = ''; slot = $n; ip = $ip; port = [int]$s.port; trace = [pscustomobject]@{ ip = $ip; colo = 'GRU'; warp = 'on' } }
}
$rot2 = Rotate-Slot 2
$s2After = Get-Slot 2
$prof2Txt = ''
try { $prof2Txt = [IO.File]::ReadAllText((Join-Path (SlotDir 2) 'profile.conf')) } catch { }
Check 'slot manual com 2+ .conf cicla para o outro candidato e grava wgFile' ([bool]$rot2.ok -and [string]$s2After.wgFile -eq 'slot02.home.conf' -and [int]$s2After.wgCandidates -eq 3 -and $prof2Txt -like '*home-conf*') ('ok=' + $rot2.ok + ' wgFile=' + $s2After.wgFile + ' cand=' + $s2After.wgCandidates + ' log=' + ($script:wgStartLog -join ' '))

$rot3 = Rotate-Slot 3
$s3After = Get-Slot 3
Check 'slot manual com um .conf mantem wgFile e wgCandidates=1' ([bool]$rot3.ok -and [string]$s3After.wgFile -eq 'slot03.conf' -and [int]$s3After.wgCandidates -eq 1) ('ok=' + $rot3.ok + ' wgFile=' + $s3After.wgFile + ' cand=' + $s3After.wgCandidates)

$sDup = Get-Slot 4
$sDup.wgFile = 'slot03.conf'; $sDup.wgCandidates = 1; $sDup.identity = 'manual'; $sDup.health = 'down'; $sDup.burned = @()
Save-Slot $sDup
$dup4 = Get-WgDuplicate 4
$evPathT = Join-Path $st 'recovery-events.jsonl'
$evBeforeT = ''
if (Test-Path -LiteralPath $evPathT) { $evBeforeT = [IO.File]::ReadAllText($evPathT) }
$dupRes = Start-SlotFull 4
$evAfterT = ''
if (Test-Path -LiteralPath $evPathT) { $evAfterT = [IO.File]::ReadAllText($evPathT) }
$newDupEv = ($evAfterT.Length -gt $evBeforeT.Length) -and ($evAfterT.Substring($evBeforeT.Length) -like '*wg-duplicate*')
Check 'wg conf duplicado entre slots e recusado' ($null -ne $dup4 -and [int]$dup4.other -eq 3 -and (-not $dupRes) -and $newDupEv) ('other=' + $(if ($dup4) { [string]$dup4.other } else { '-' }) + ' res=' + [string]$dupRes + ' ev=' + [string]$newDupEv)

Write-PoolStatus @(Get-AllSlots)
$pstWg = Read-Json (Join-Path $poolDir 'pool-status.json')
$manualNow = @(Get-AllSlots | Where-Object { [string]$_.identity -eq 'manual' }).Count
Check 'pool-status publica manualSlots' ($null -ne $pstWg -and $null -ne $pstWg.PSObject.Properties['manualSlots'] -and [int]$pstWg.manualSlots -eq $manualNow -and $manualNow -ge 2) ([string]$pstWg.manualSlots + '/' + $manualNow)

# ---- 21. locks, escrita atomica e transacoes (v1.16) ------------------------------------------
Write-Host 'locks e escrita atomica'
$childDir = Join-Path ([IO.Path]::GetTempPath()) ('wpool-child-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $childDir | Out-Null
$encChild = New-Object Text.UTF8Encoding($false)
function Quote-PsLit([string]$s) { return ("'" + ($s -replace "'", "''") + "'") }
function New-WpoolChild([string]$name, [string]$body) {
  $p = Join-Path $childDir $name
  $head = "`$ErrorActionPreference = 'Stop'`r`n`$env:WPOOL_LIB_ONLY = '1'`r`n"
  $head += ('. ' + (Quote-PsLit $poolScript) + ' -State ' + (Quote-PsLit $st) + ' -Action status' + "`r`n")
  $catch = '} catch { [IO.File]::WriteAllText(' + (Quote-PsLit ($p + '.err')) + ', [string]$_.Exception.ToString()); exit 99 }'
  [IO.File]::WriteAllText($p, ($head + "try {`r`n" + $body + "`r`n" + $catch + "`r`n"), $encChild)
  return $p
}
function Start-WpoolChild([string]$path) {
  $psx = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
  return Start-Process -FilePath $psx -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $path + '"')) -WindowStyle Hidden -PassThru
}
function Get-WpoolChildErr([string]$path) {
  $ep = $path + '.err'
  if (Test-Path -LiteralPath $ep) { try { return [IO.File]::ReadAllText($ep) } catch { } }
  return ''
}
function Wait-WpoolChild($p, [int]$ms = 30000) {
  $done = $false
  try { $done = $p.WaitForExit($ms) } catch { $done = $false }
  if (-not $done) { try { $p.Kill() } catch { }; return -1 }
  try { $p.Refresh() } catch { }
  return [int]$p.ExitCode
}

$cjTarget = Join-Path $childDir 'shared.json'
Write-Json $cjTarget ([ordered]@{ writer = 0; i = 0; pad = ('x' * 3000) })
$writerBodyT = @'
$pad = ('x' * 3000)
for ($i = 0; $i -lt 30; $i++) {
  Write-Json __TARGET__ ([ordered]@{ writer = __W__; i = $i; pad = $pad })
  Start-Sleep -Milliseconds 5
}
exit 0
'@
$readerBodyT = @'
$bad = 0; $nulls = 0
for ($i = 0; $i -lt 150; $i++) {
  $o = Read-Json __TARGET__
  if (-not $o) { $nulls++ }
  elseif (-not $o.PSObject.Properties['pad'] -or ([string]$o.pad).Length -ne 3000 -or -not $o.PSObject.Properties['writer']) { $bad++ }
  Start-Sleep -Milliseconds 8
}
[IO.File]::WriteAllText(__OUT__, ('nulls=' + $nulls + ' bad=' + $bad))
if ($nulls -gt 0 -or $bad -gt 0) { exit 2 }
exit 0
'@
$wProcs = @(); $wPaths = @()
for ($w = 1; $w -le 3; $w++) {
  $wb = $writerBodyT.Replace('__TARGET__', (Quote-PsLit $cjTarget)).Replace('__W__', [string]$w)
  $wp = New-WpoolChild ('writer' + $w + '.ps1') $wb
  $wPaths += $wp
  $wProcs += (Start-WpoolChild $wp)
}
$rPath = New-WpoolChild 'reader.ps1' ($readerBodyT.Replace('__TARGET__', (Quote-PsLit $cjTarget)).Replace('__OUT__', (Quote-PsLit (Join-Path $childDir 'reader.out'))))
$rProc = Start-WpoolChild $rPath
$wCodes = @()
foreach ($p in $wProcs) { $wCodes += (Wait-WpoolChild $p 30000) }
$rCode = Wait-WpoolChild $rProc 30000
$readerOut = ''; try { $readerOut = [IO.File]::ReadAllText((Join-Path $childDir 'reader.out')) } catch { }
$wErrs = @($wPaths | ForEach-Object { Get-WpoolChildErr $_ }) -join ''
Check 'Write-Json concorrente: escritores e leitor sem erro' (@($wCodes | Where-Object { $_ -ne 0 }).Count -eq 0 -and $rCode -eq 0) ('w=' + ($wCodes -join ',') + ' r=' + $rCode + ' out=' + $readerOut + ' err=' + $wErrs + (Get-WpoolChildErr $rPath))

$cjFinal = Read-Json $cjTarget
$cjBytes = [IO.File]::ReadAllBytes($cjTarget)
$cjBom = ($cjBytes.Length -ge 3 -and $cjBytes[0] -eq 0xEF -and $cjBytes[1] -eq 0xBB -and $cjBytes[2] -eq 0xBF)
$cjTmp = @(Get-ChildItem -LiteralPath $childDir -Filter 'shared.json.*.tmp' -File -ErrorAction SilentlyContinue).Count
Check 'Write-Json atomico deixa JSON valido, sem BOM e sem .tmp' ($null -ne $cjFinal -and ([string]$cjFinal.pad).Length -eq 3000 -and -not $cjBom -and $cjTmp -eq 0) ('bom=' + $cjBom + ' tmp=' + $cjTmp)

$rlk = Join-Path $childDir 'reentrant.lock'
$t1 = Lock-File $rlk 500
$t2 = Lock-File $rlk 500
if ($t2) { $t2.Dispose() }
$blocked = $false
try { $fsB = [IO.File]::Open($rlk, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None); $fsB.Dispose() } catch [IO.IOException] { $blocked = $true }
if ($t1) { $t1.Dispose() }
$openedAfter = $false
try { $fsA = [IO.File]::Open($rlk, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None); $fsA.Dispose(); $openedAfter = $true } catch [IO.IOException] { }
Check 'Lock-File reentrante: token interno nao solta o lock externo' ($null -ne $t1 -and $null -ne $t2 -and $blocked -and $openedAfter) ('blocked=' + $blocked + ' after=' + $openedAfter)

$readyFile = Join-Path $childDir 'lock-ready.txt'
$holderBody = @'
$lk = Lock-Slot 2 4000
if (-not $lk) { exit 5 }
[IO.File]::WriteAllText(__READY__, 'held')
Start-Sleep -Milliseconds 1400
$lk.Dispose()
exit 0
'@
$holderPath = New-WpoolChild 'slotholder.ps1' ($holderBody.Replace('__READY__', (Quote-PsLit $readyFile)))
$holderProc = Start-WpoolChild $holderPath
$waited = 0
while (-not (Test-Path -LiteralPath $readyFile) -and $waited -lt 6000) { Start-Sleep -Milliseconds 25; $waited += 25 }
$slot2Locked = $false
if ((Test-Path -LiteralPath $readyFile)) {
  $probe2 = Lock-Slot 2 120
  if ($probe2) { $probe2.Dispose() } else { $slot2Locked = $true }
}
$partial = Lock-Slots @(1, 2) 150
$rollbackOk = $false
if ($null -eq $partial) {
  $rb = Lock-Slot 1 200
  if ($rb) { $rb.Dispose(); $rollbackOk = $true }
}
$holderCode = Wait-WpoolChild $holderProc 10000
$afterRel = Lock-Slot 2 500
$afterOk = ($null -ne $afterRel)
if ($afterRel) { $afterRel.Dispose() }
Check 'Lock-Slot entre processos: espera o dono e Lock-Slots desfaz parcial' ($slot2Locked -and $rollbackOk -and $holderCode -eq 0 -and $afterOk) ('locked=' + $slot2Locked + ' partialNull=' + ($null -eq $partial) + ' rollback=' + $rollbackOk + ' holder=' + $holderCode + ' after=' + $afterOk + ' err=' + (Get-WpoolChildErr $holderPath))

$orderBodyT = @'
$bad = 0
for ($i = 0; $i -lt 40; $i++) {
  $l = Lock-Slots __SLOTS__ 4000
  if (-not $l) { $bad++; break }
  Start-Sleep -Milliseconds 4
  Dispose-Locks $l
}
if ($bad -gt 0) { exit 6 }
exit 0
'@
$oAPath = New-WpoolChild 'orderA.ps1' ($orderBodyT.Replace('__SLOTS__', '@(4, 3)'))
$oBPath = New-WpoolChild 'orderB.ps1' ($orderBodyT.Replace('__SLOTS__', '@(3, 4)'))
$oA = Start-WpoolChild $oAPath
$oB = Start-WpoolChild $oBPath
$oACode = Wait-WpoolChild $oA 30000
$oBCode = Wait-WpoolChild $oB 30000
Check 'Lock-Slots em ordem canonica nao trava entre dois processos' ($oACode -eq 0 -and $oBCode -eq 0) ('a=' + $oACode + ' b=' + $oBCode + ' err=' + (Get-WpoolChildErr $oAPath) + (Get-WpoolChildErr $oBPath))

Write-Host 'swap atomico e reap'
# Reloads earlier in the suite redefined the real functions; restore the no-process/no-network stubs.
function Test-SlotProcess($s) { return $true }
function Test-Port([int]$port) { return $true }
function Start-SlotProcess([int]$n) { throw 'Start-SlotProcess must not run in tests' }
function Stop-SlotProcess([int]$n) { return $true }
function Measure-Slot($s, [int]$timeoutSec = 8) {
  return @{ ok = $true; reason = ''; trace = [pscustomobject]@{ ip = [string]$s.ip; colo = 'GRU'; warp = 'on' } }
}
$origStartSlot21 = ${function:Start-Slot}
Get-ChildItem -LiteralPath $claimsDir -Filter '*.json' -File -ErrorAction SilentlyContinue | Remove-Item -Force
function Reset-SwapSlot([int]$n, [string]$ip, [string]$health = 'up', $owner = $null) {
  $s = Get-Slot $n
  $s.ip = $ip; $s.health = $health; $s.colo = 'GRU'; $s.warp = 'on'; $s.pid = 4242; $s.pidStart = [long]0
  $s.owner = $owner; $s.burned = @(); $s.rotations = 0
  Save-Slot $s
}
$swOld = '2a09:bac1:1140:36a8::39c:9'
$swNew = '2a09:bac5:f41:297d::422:7'
$swOwn = [ordered]@{ instance = 'swapx'; kind = 'lease'; at = (Get-Date).ToString('o'); renewedAt = (Get-Date).ToString('o') }
Reset-SwapSlot 1 $swOld 'up' $swOwn
$s2sw = Get-Slot 2; $s2sw.ip = $swNew; $s2sw.health = 'up'; $s2sw.pid = 4242; $s2sw.pidStart = [long]0; $s2sw.owner = $null; $s2sw.burned = @()
$s2sw | Add-Member -NotePropertyName ipSince -NotePropertyValue ((Get-Date).AddHours(-2).ToString('o')) -Force
Save-Slot $s2sw
Reset-SwapSlot 3 '' 'down'
Reset-SwapSlot 4 '' 'down'
$nowSw = (Get-Date).ToString('o')
Write-Json (Join-Path $claimsDir 'swapx.json') ([ordered]@{ instance = 'swapx'; slot = 1; port = (SlotPort 1); ip = $swOld; at = $nowSw; renewedAt = $nowSw; owner = $swOwn })
$Count = 4; $Max = 8; $FastSwap = 1; $Swap = [switch]$true; $Reason = 'quota'; $Instance = 'swapx'
$Cause = 'quota'; $Source = 'teste'; $Matched = 'quota'; $Streak = 1
$toSw = Invoke-SwapToSpare 1
$s1Sw = Get-Slot 1; $s2Sw = Get-Slot 2
$cSw = Read-Json (Join-Path $claimsDir 'swapx.json')
$egSw = Read-Json (Instance-EgressPath 'swapx')
$lastSw = ([IO.File]::ReadAllLines((Join-Path $poolDir 'rotation-history.jsonl')) | Where-Object { $_.Trim() } | Select-Object -Last 1 | ConvertFrom-Json)
$newSinceAge = 9999.0
try { $newSinceAge = ((Get-Date) - [DateTime]::Parse([string]$s2Sw.ipSince)).TotalSeconds } catch { }
$swLocks = Lock-Slots @(1, 2) 200
$swLocksFree = ($null -ne $swLocks)
if ($swLocks) { Dispose-Locks $swLocks }
$srcBurnedQuota = @($s1Sw.burned | Where-Object { [string]$_.ip -eq $swOld -and [string]$_.reason -eq 'quota' }).Count
Check 'swap atomico: claim, egress e slot novo mudam juntos e locks ficam livres' ($toSw -eq 2 -and $null -ne $cSw -and [int]$cSw.slot -eq 2 -and [int]$cSw.port -eq (SlotPort 2) -and [string]$cSw.ip -eq $swNew -and $null -ne $egSw -and [int]$egSw.slot -eq 2 -and [string]$egSw.ip -eq $swNew -and [string]$s2Sw.owner.instance -eq 'swapx' -and [string]$s2Sw.ip -eq $swNew -and $newSinceAge -ge 0 -and $newSinceAge -lt 15 -and $null -eq $s1Sw.owner -and $srcBurnedQuota -eq 1 -and (Test-IpBurnedInSlot $s1Sw $swOld) -and $swLocksFree) ('to=' + $toSw + ' claim=' + $(if ($cSw) { [string]$cSw.slot } else { '-' }) + ' eg=' + $(if ($egSw) { [string]$egSw.slot } else { '-' }) + ' age=' + $newSinceAge + ' burn=' + $srcBurnedQuota + ' locks=' + $swLocksFree + ' famBad=' + (Test-FamilyBad $swNew) + ' s2=' + [string]$s2Sw.health + '/' + [string]$s2Sw.ip + '/' + [string]$s2Sw.owner.instance + ' claimI=' + [string]$cSw.instance + ' sw=' + [string]$Swap + '/' + [string]$FastSwap + '/' + [string]$Reason + '/' + [string]$Instance + ' count=' + $Count)
Check 'swap atomico registra historico com slot de origem e destino' ([bool]$lastSw.ok -and [int]$lastSw.slot -eq 1 -and [int]$lastSw.swap -eq 2 -and [string]$lastSw.before -eq $swOld -and [string]$lastSw.after -eq $swNew -and [string]$lastSw.reason -eq 'quota') ([string]$lastSw.slot + '->' + [string]$lastSw.swap + ' ' + [string]$lastSw.before + '->' + [string]$lastSw.after)

# Reserva com dono vivo nao e usada e nada muda.
$swOwn2 = [ordered]@{ instance = 'swapy'; kind = 'lease'; at = (Get-Date).ToString('o'); renewedAt = (Get-Date).ToString('o') }
$otherOwn = [ordered]@{ instance = 'outro'; kind = 'lease'; at = (Get-Date).ToString('o'); renewedAt = (Get-Date).ToString('o') }
Reset-SwapSlot 1 $swOld 'up' $swOwn2
Reset-SwapSlot 2 $swNew 'up' $otherOwn
$Instance = 'swapy'
$nowSw2 = (Get-Date).ToString('o')
Write-Json (Join-Path $claimsDir 'swapy.json') ([ordered]@{ instance = 'swapy'; slot = 1; port = (SlotPort 1); ip = $swOld; at = $nowSw2; renewedAt = $nowSw2; owner = $swOwn2 })
$toSw2 = Invoke-SwapToSpare 1
$cSw2 = Read-Json (Join-Path $claimsDir 'swapy.json')
$s2Sw2 = Get-Slot 2
Check 'swap nao move claim para reserva ocupada' ($toSw2 -eq 0 -and [int]$cSw2.slot -eq 1 -and [string]$s2Sw2.owner.instance -eq 'outro' -and [string](Get-Slot 1).owner.instance -eq 'swapy') ('to=' + $toSw2 + ' claim=' + [string]$cSw2.slot)
$Swap = [switch]$false

Get-ChildItem -LiteralPath $claimsDir -Filter '*.json' -File -ErrorAction SilentlyContinue | Remove-Item -Force
$deadOwner = [ordered]@{ instance = 'deadinst'; kind = 'process'; pid = 999999; ticks = [long]1; name = 'none' }
$reapIp = '2a09:5200:1:2::1'
$sRp = Get-Slot 2
$sRp.ip = $reapIp; $sRp.health = 'up'; $sRp.owner = $deadOwner; $sRp.burned = @(); Save-Slot $sRp
Write-Json (Join-Path $claimsDir 'deadinst.json') ([ordered]@{ instance = 'deadinst'; slot = 2; port = (SlotPort 2); ip = $reapIp; at = (Get-Date).ToString('o'); renewedAt = (Get-Date).ToString('o'); owner = $deadOwner })
$egDeadDir = Join-Path $st 'instances\deadinst'
New-Item -ItemType Directory -Force -Path $egDeadDir | Out-Null
$egDeadFile = Join-Path $egDeadDir 'egress.json'
Write-Json $egDeadFile ([ordered]@{ slot = 2; port = (SlotPort 2); ip = $reapIp })
$evPathR = Join-Path $st 'recovery-events.jsonl'
$evLenR = 0
if (Test-Path -LiteralPath $evPathR) { $evLenR = (Get-Item -LiteralPath $evPathR).Length }
$rcReap = Invoke-Reap
$sRp2 = Get-Slot 2
$claimDeadGone = -not (Test-Path -LiteralPath (Join-Path $claimsDir 'deadinst.json'))
$egDeadGone = -not (Test-Path -LiteralPath $egDeadFile)
$burnUsed = @($sRp2.burned | Where-Object { [string]$_.ip -eq $reapIp -and [string]$_.reason -eq 'used' }).Count
$evDeltaR = ''
if (Test-Path -LiteralPath $evPathR) { $evAllR = [IO.File]::ReadAllText($evPathR, [Text.Encoding]::UTF8); if ($evAllR.Length -gt $evLenR) { $evDeltaR = $evAllR.Substring([int]$evLenR) } }
Check 'reap de dono morto limpa claim/egress e queima o IP como used' ($rcReap -eq 0 -and $claimDeadGone -and $egDeadGone -and $null -eq $sRp2.owner -and $burnUsed -eq 1 -and (Test-IpBurnedInSlot $sRp2 $reapIp) -and $evDeltaR -like '*"type":"reap"*' -and $evDeltaR -like '*deadinst*' -and $evDeltaR -like '*owner-gone*') ('rc=' + $rcReap + ' claimGone=' + $claimDeadGone + ' egGone=' + $egDeadGone + ' owner=' + [string]$sRp2.owner + ' burn=' + $burnUsed + ' ev=' + $evDeltaR.Trim())

$procLive = Get-Process -Id $PID
$liveOwner = [ordered]@{ instance = 'liveinst'; kind = 'process'; pid = [int]$PID; ticks = [long]$procLive.StartTime.Ticks; name = [string]$procLive.ProcessName }
$sLive = Get-Slot 3
$sLive.ip = '2a09:5201:1:2::1'; $sLive.health = 'up'; $sLive.owner = $liveOwner; $sLive.burned = @(); Save-Slot $sLive
$liveClaim = Join-Path $claimsDir 'liveinst.json'
Write-Json $liveClaim ([ordered]@{ instance = 'liveinst'; slot = 3; port = (SlotPort 3); ip = [string]$sLive.ip; at = (Get-Date).AddHours(-3).ToString('o'); owner = $liveOwner })
[void](Invoke-Reap)
$sLive2 = Get-Slot 3
Check 'reap poupa claim de dono vivo mesmo antigo' ((Test-Path -LiteralPath $liveClaim) -and [string]$sLive2.owner.instance -eq 'liveinst' -and @($sLive2.burned | Where-Object { [string]$_.ip -eq [string]$sLive2.ip -and [string]$_.reason -eq 'used' }).Count -eq 0) ('claim=' + (Test-Path -LiteralPath $liveClaim) + ' owner=' + [string]$sLive2.owner.instance)

$badClaimR = Join-Path $claimsDir 'malformed.json'
[IO.File]::WriteAllText($badClaimR, '{quebrado', $encChild)
[void](Invoke-Reap)
Check 'reap remove claim malformada' (-not (Test-Path -LiteralPath $badClaimR))
Remove-Item -LiteralPath $liveClaim -Force -ErrorAction SilentlyContinue
$sLiveCl = Get-Slot 3; $sLiveCl.owner = $null; Save-Slot $sLiveCl

Write-Host 'grow atomico e args de filhos'
$origEnsureBinsG = ${function:Ensure-Bins}
$origWriteJsonG = ${function:Write-Json}
$oldCountG = $Count; $oldMaxG = $Max
$Count = 4; $Max = 5
Write-Json $poolConfigFile ([ordered]@{ portBase = [int]$PortBase; count = 4; writtenAt = '2026-01-01T00:00:00.0000000Z' })
$cfgGPrev = [IO.File]::ReadAllBytes($poolConfigFile)
$script:growCalls = 0
function Ensure-Bins { }
function Start-Slot([int]$n, [switch]$NewIdentity, [string]$PrevIp = '', [int]$WaitSec = 25, [switch]$AvoidBurned, [switch]$NextEndpoint, [switch]$AvoidBadFamily, [string[]]$AvoidFamilies = @()) {
  $script:growCalls++
  return @{ ok = $false; reason = 'no trace'; slot = $n; ip = '' }
}
$rcGrowFail = Invoke-Grow
$cfgGAfter = [IO.File]::ReadAllBytes($poolConfigFile)
$cfgSame = ($cfgGAfter.Length -eq $cfgGPrev.Length)
if ($cfgSame) { for ($i = 0; $i -lt $cfgGPrev.Length; $i++) { if ($cfgGAfter[$i] -ne $cfgGPrev[$i]) { $cfgSame = $false; break } } }
Check 'grow que falha nao persiste count e tenta 3 vezes' ($rcGrowFail -eq 3 -and $script:growCalls -eq 3 -and $cfgSame) ('rc=' + $rcGrowFail + ' calls=' + $script:growCalls + ' same=' + $cfgSame)

function Start-Slot([int]$n, [switch]$NewIdentity, [string]$PrevIp = '', [int]$WaitSec = 25, [switch]$AvoidBurned, [switch]$NextEndpoint, [switch]$AvoidBadFamily, [string[]]$AvoidFamilies = @()) {
  $script:growCalls++
  return @{ ok = $true; reason = ''; slot = $n; ip = ('2a09:5300:1:1::' + [string]$n); port = (SlotPort $n) }
}
function Write-Json([string]$path, $obj) {
  if ($path -eq $poolConfigFile) { throw 'disk full (teste)' }
  & $origWriteJsonG $path $obj
}
$script:growCalls = 0
$evLenG = 0
if (Test-Path -LiteralPath $evPathR) { $evLenG = (Get-Item -LiteralPath $evPathR).Length }
$rcGrowCfg = Invoke-Grow
$cfgGAfter2 = [IO.File]::ReadAllBytes($poolConfigFile)
$cfgSame2 = ($cfgGAfter2.Length -eq $cfgGPrev.Length)
if ($cfgSame2) { for ($i = 0; $i -lt $cfgGPrev.Length; $i++) { if ($cfgGAfter2[$i] -ne $cfgGPrev[$i]) { $cfgSame2 = $false; break } } }
$evDeltaG = ''
if (Test-Path -LiteralPath $evPathR) { $evAllG = [IO.File]::ReadAllText($evPathR, [Text.Encoding]::UTF8); if ($evAllG.Length -gt $evLenG) { $evDeltaG = $evAllG.Substring([int]$evLenG) } }
$upProbeG = Lock-Pool 'up' 100
$upFreeG = ($null -ne $upProbeG)
if ($upProbeG) { $upProbeG.Dispose() }
Check 'grow restaura config se a gravacao do count falha' ($rcGrowCfg -eq 3 -and $script:growCalls -eq 1 -and $cfgSame2 -and $evDeltaG -like '*grow-config-failed*' -and $upFreeG) ('rc=' + $rcGrowCfg + ' calls=' + $script:growCalls + ' same=' + $cfgSame2 + ' free=' + $upFreeG + ' ev=' + $evDeltaG.Trim())

Set-Item -Path Function:\Write-Json -Value $origWriteJsonG
$script:growCalls = 0
$rcGrowOk = Invoke-Grow
$cfgGNow = Read-Json $poolConfigFile
Check 'grow so persiste count depois que o slot sobe' ($rcGrowOk -eq 0 -and $script:growCalls -eq 1 -and $null -ne $cfgGNow -and [int]$cfgGNow.count -eq 5 -and [int]$cfgGNow.portBase -eq [int]$PortBase) ('rc=' + $rcGrowOk + ' calls=' + $script:growCalls + ' count=' + $(if ($cfgGNow) { [string]$cfgGNow.count } else { '-' }))

Set-Item -Path Function:\Write-Json -Value $origWriteJsonG
Set-Item -Path Function:\Ensure-Bins -Value $origEnsureBinsG
Set-Item -Path Function:\Start-Slot -Value $origStartSlot21
$Count = $oldCountG; $Max = $oldMaxG

$svMax = $Max; $svCount = $Count; $svPortBase = $PortBase; $svDedupeTries = $DedupeTries; $svHealthSec = $HealthSec
$svLeaseMin = $LeaseMin; $svBurnedTtl = $BurnedTtlHours; $svWgDir = $WgDir; $svTraceUrl = $TraceUrl
$svAllowWarp = $AllowWarpTunnel; $svForce = $Force
$Max = 7; $Count = 2; $PortBase = 43000; $DedupeTries = 5; $HealthSec = 40; $LeaseMin = 12; $BurnedTtlHours = 50
$WgDir = 'C:\wg dir'; $TraceUrl = 'https://example.test/trace'; $AllowWarpTunnel = [switch]$true; $Force = [switch]$true
$args0 = Get-PoolChildArgs 'daemon' 0 'daemon'
$args4 = Get-PoolChildArgs 'start' 4 ''
$args0Ok = ($args0 -like ('* -File "' + $SelfPath + '" -Action daemon -Then daemon -State "' + $State + '" *') -and
  $args0 -like '* -Max 7 *' -and $args0 -like '* -Count 2 *' -and $args0 -like '* -PortBase 43000 *' -and
  $args0 -like '* -DedupeTries 5 *' -and $args0 -like '* -HealthSec 40 *' -and $args0 -like '* -LeaseMin 12 *' -and
  $args0 -like '* -BurnedTtlHours 50 *' -and $args0 -like '* -WgDir "C:\wg dir" *' -and
  $args0 -like '* -TraceUrl "https://example.test/trace" *' -and $args0 -like '* -AllowWarpTunnel*' -and
  $args0 -like '* -Force*' -and $args0 -notlike '*-Slot *')
$args4Ok = ($args4 -like '* -Action start -Slot 4 -State *' -and $args4 -notlike '*-Then *')
Check 'Get-PoolChildArgs repassa todos os parametros' ($args0Ok -and $args4Ok) ('a0=' + $args0 + ' | a4=' + $args4)
$Max = $svMax; $Count = $svCount; $PortBase = $svPortBase; $DedupeTries = $svDedupeTries; $HealthSec = $svHealthSec
$LeaseMin = $svLeaseMin; $BurnedTtlHours = $svBurnedTtl; $WgDir = $svWgDir; $TraceUrl = $svTraceUrl
$AllowWarpTunnel = $svAllowWarp; $Force = $svForce

Write-Host 'log trim concorrente'
$clog = Join-Path $childDir 'conc.jsonl'
$initConc = @(1..120 | ForEach-Object { '{"n":' + $_ + '}' })
[IO.File]::WriteAllLines($clog, [string[]]$initConc, $encChild)
$appendBodyT = @'
for ($i = 121; $i -le 180; $i++) {
  Append-LineLocked __LOG__ ('{"n":' + $i + '}' + "`r`n") 3000
  if (($i % 4) -eq 0) { Start-Sleep -Milliseconds 15 }
}
exit 0
'@
$appPath = New-WpoolChild 'appender.ps1' ($appendBodyT.Replace('__LOG__', (Quote-PsLit $clog)))
$appProc = Start-WpoolChild $appPath
$trimmedAny = $false
for ($i = 0; $i -lt 5; $i++) {
  Start-Sleep -Milliseconds 35
  if (Limit-LogFile $clog 1 25) { $trimmedAny = $true }
}
$appCode = Wait-WpoolChild $appProc 30000
$clLines = @()
if (Test-Path -LiteralPath ($clog + '.1')) { $clLines += @(Read-LinesShared ($clog + '.1') 0 2000) }
$clLines += @(Read-LinesShared $clog 0 2000)
$clNums = @(); $clBad = 0
foreach ($ln in $clLines) {
  if (-not $ln -or -not $ln.Trim()) { continue }
  try { $oCl = $ln | ConvertFrom-Json; $clNums += [int]$oCl.n } catch { $clBad++ }
}
$clSeqOk = ($clNums.Count -gt 25 -and $clBad -eq 0)
for ($i = 1; $i -lt $clNums.Count; $i++) { if ($clNums[$i] -ne ($clNums[$i - 1] + 1)) { $clSeqOk = $false; break } }
$clLast = 0; if ($clNums.Count -gt 0) { $clLast = $clNums[$clNums.Count - 1] }
$clTmp = @(Get-ChildItem -LiteralPath $childDir -Filter 'conc.jsonl.*.tmp' -File -ErrorAction SilentlyContinue).Count
$clLk = Lock-File ($clog + '.lock') 200
$clLkFree = ($null -ne $clLk)
if ($clLk) { $clLk.Dispose() }
Check 'Limit-LogFile concorrente com append: linhas integras, sequencia continua e lock livre' ($trimmedAny -and $appCode -eq 0 -and $clBad -eq 0 -and $clSeqOk -and $clLast -eq 180 -and $clTmp -eq 0 -and $clLkFree) ('trim=' + $trimmedAny + ' app=' + $appCode + ' bad=' + $clBad + ' seq=' + $clSeqOk + ' last=' + $clLast + ' n=' + $clNums.Count + ' tmp=' + $clTmp + ' lk=' + $clLkFree + ' first=' + $(if ($clNums.Count -gt 0) { [string]$clNums[0] } else { '-' }) + ' err=' + (Get-WpoolChildErr $appPath))
$evTxtCl = ''
if (Test-Path -LiteralPath $evPathR) { $evTxtCl = [IO.File]::ReadAllText($evPathR, [Text.Encoding]::UTF8) }
Check 'evento log-trimmed emitido no log de eventos' ($evTxtCl -like '*"type":"log-trimmed"*') ('eventsLen=' + $evTxtCl.Length)

Remove-Item -LiteralPath $childDir -Recurse -Force -ErrorAction SilentlyContinue
$WgDir = ''
Remove-Item -LiteralPath $st -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ''
Write-Host ('passaram: ' + $script:passes + '   falharam: ' + $script:fails)
if ($script:fails -gt 0) { exit 1 }
exit 0
