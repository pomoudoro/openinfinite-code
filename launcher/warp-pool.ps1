# warp-pool.ps1 - WARP egress pool (wgcf + wireproxy).
# One wireproxy per slot, each with its own wgcf identity. The exit IP must be IPv6 and unique:
# the free WARP IPv4 egress is shared CGNAT, so only the per-device IPv6 tells slots apart.
# Profiles are normalized to keep the device IPv6 and ::/0, DNS = 1.1.1.1 and the peer fixed at
# 162.159.192.1:2408 (the AAAA of engage.cloudflareclient.com is unreachable on this host).
# No adapter, no route change, no administrator prompt, no warp-cli state change.
# State: <State>\instances\egress\slotNN, <State>\pool, <State>\bin, <State>\recovery-events.jsonl.
# Never prints PrivateKey or PresharedKey.
[CmdletBinding()]
param(
  [ValidateSet('up','status','claim','release','rotate','verify','down','daemon','reap','grow','boot','start','spawn','stats','dashboard','tidy','diagnose')]
  [string]$Action = 'status',
  # spawn: the action the detached process runs (boot or daemon).
  [ValidateSet('boot','daemon')]
  [string]$Then = 'daemon',
  # grow: the pool never grows past this many slots.
  [int]$Max = 0,
  # rotate: why the launcher rotates (its WHY). quota/watcher = the free limit came back, which
  # feeds the burned-family memory; net/auth/model/country/exit/boot/swap say nothing about a limit.
  [string]$Reason = '',
  # rotate (v1.11): the classified cause of the rotation, from the launcher's patterns.conf. It is
  # the same as Reason when the launcher already classifies; -Source is where it was seen and
  # -Matched the pattern that fired, so rotation-history answers "why did this exit stop working".
  [string]$Cause = '',
  [string]$Source = '',
  [string]$Matched = '',
  # rotate: how many limit hits in a row this rotation answers (launcher QUOTA_STREAK).
  [int]$Streak = 0,
  [int]$Count = 0,
  [int]$Slot = 0,
  [string]$Instance = '',
  # claim: the long-lived process that owns the claim (launcher cmd.exe, dispatcher). 0 = the
  # parent of this PowerShell, which is the caller when it runs the script directly.
  [int]$OwnerPid = 0,
  [switch]$Force,
  # rotate: try the fast swap to a free verified slot first (v1.5; needs -Instance and Reason quota/watcher;
  # v1.10 also boot, where a fresh slot is kept without rotating).
  [switch]$Swap,
  # dashboard: write pool\dashboard.html without opening it.
  [switch]$NoOpen,
  # tidy: also delete old opencode.db snapshots and old .bak copies in backup\ (see Invoke-Tidy).
  [switch]$Prune,
  [switch]$AllowWarpTunnel,
  [string]$State = ($env:LOCALAPPDATA + '\opencode-infinite'),
  [int]$PortBase = 0,
  [int]$DedupeTries = 0,
  [int]$HealthSec = 0,
  [int]$LeaseMin = 0,
  [int]$BurnedTtlHours = 0,
  [string]$WgDir = '',
  # The API host itself (opencode.ai has AAAA): a passing trace proves the API sees the slot's IP.
  [string]$TraceUrl = 'https://opencode.ai/cdn-cgi/trace'
)
$ErrorActionPreference = 'Stop'

$WgcfVer = '2.3.1'
$WgcfSha = 'e222fd9443d7cb3264d825a3e86967797fc9c938507c5d93e3cc21e4aed11dcc'
$WgcfUrl = 'https://github.com/ViRb3/wgcf/releases/download/v2.3.1/wgcf_2.3.1_windows_amd64.exe'
$WpVer = '1.1.3'
$WpSha = 'bce041ea9fe0f8a3351301dcbe29cdf6a523bb25cf9c62f17ebb5699a8051d0f'
$WpExeSha = 'b176b561fd8bf15d828fcab484cfd5b4fb941cb9f61807901ca64b955af27e1f'
$WpUrl = 'https://github.com/windtf/wireproxy/releases/download/v1.1.3/wireproxy_windows_amd64.tar.gz'
$PeerEndpoint = '162.159.192.1:2408'
# WARP endpoints a slot cycles through when it is rebuilt. Measured from this host: one identity
# answered on all of these; 162.159.193.1:2408 did not. A rebuilt slot moves to the next one, so
# an endpoint that stopped answering the slot's handshakes is not retried in a loop.
$PeerEndpoints = @('162.159.192.1:2408', '188.114.97.1:2408', '162.159.195.1:2408', '162.159.192.1:4500', '188.114.96.1:500')
$ScriptVersion = '1.16'

$SelfPath = $MyInvocation.MyCommand.Path
$State = [IO.Path]::GetFullPath($State)
$poolDir = Join-Path $State 'pool'
$claimsDir = Join-Path $poolDir 'claims'
$egressDir = Join-Path (Join-Path $State 'instances') 'egress'
$binDir = Join-Path $State 'bin'
$statusFile = Join-Path $poolDir 'pool-status.json'
$quotaCalFile = Join-Path $poolDir 'quota-calendar.json'
$poolConfigFile = Join-Path $poolDir 'pool-config.json'
$stopFlag = Join-Path $poolDir 'stop.flag'
$daemonLock = Join-Path $poolDir 'daemon.lock'
$eventsFile = Join-Path $State 'recovery-events.jsonl'

# config.json -> .settings.WPOOL_*; an explicit parameter always wins.
$cfg = $null
$cfgPath = Join-Path $State 'config.json'
if (Test-Path -LiteralPath $cfgPath) {
  try { $cfg = (Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json) } catch { $cfg = $null }
}
$settings = $null
if ($cfg -and $cfg.PSObject.Properties['settings']) { $settings = $cfg.settings }
function CfgVal([string]$name, $default) {
  if ($settings -and $settings.PSObject.Properties[$name]) {
    $v = $settings.$name
    if ($null -ne $v -and [string]$v -ne '') { return $v }
  }
  return $default
}
if (-not $PSBoundParameters.ContainsKey('Count')) { $Count = [int](CfgVal 'WPOOL_COUNT' 4) }
if (-not $PSBoundParameters.ContainsKey('PortBase')) { $PortBase = [int](CfgVal 'WPOOL_PORT_BASE' 42000) }
if (-not $PSBoundParameters.ContainsKey('DedupeTries')) { $DedupeTries = [int](CfgVal 'WPOOL_DEDUPE_TRIES' 3) }
if (-not $PSBoundParameters.ContainsKey('HealthSec')) { $HealthSec = [int](CfgVal 'WPOOL_HEALTH_SEC' 30) }
if (-not $PSBoundParameters.ContainsKey('LeaseMin')) { $LeaseMin = [int](CfgVal 'WPOOL_LEASE_MIN' 15) }
if (-not $PSBoundParameters.ContainsKey('BurnedTtlHours')) { $BurnedTtlHours = [int](CfgVal 'WPOOL_BURNED_TTL_HOURS' 72) }
# WPOOL_QUOTA_TTL_HOURS: how long an exit that only hit the free limit (quota) stays in the slot's
# burned[]. A number is a fixed TTL in hours (default 6, clamped to 1..168); dead/used/swap keep
# WPOOL_BURNED_TTL_HOURS (72 h). 'auto' uses the global TTL measured in pool\quota-calendar.json
# (only with >= 8 samples; otherwise falls back to 6 h). Invalid values fall back to 6.
$quotaTtlRaw = [string](CfgVal 'WPOOL_QUOTA_TTL_HOURS' '6')
$QuotaTtlAuto = $false
$QuotaTtlHours = 6
if ($quotaTtlRaw.Trim().ToLowerInvariant() -eq 'auto') {
  $QuotaTtlAuto = $true
} else {
  $nq = 0
  if ([int]::TryParse($quotaTtlRaw.Trim(), [ref]$nq)) { $QuotaTtlHours = $nq }
}
if ($QuotaTtlHours -lt 1) { $QuotaTtlHours = 1 }
if ($QuotaTtlHours -gt 168) { $QuotaTtlHours = 168 }
# WPOOL_EXHAUST_HORIZON_MIN: with no fresh /64 available, a live quota entry whose until is
# further away than this many minutes proves the pool is exhausted (default 45, clamped 1..1440).
$ExhaustHorizonMin = 45
$hzRaw = [string](CfgVal 'WPOOL_EXHAUST_HORIZON_MIN' '45')
$hn = 0
if ([int]::TryParse($hzRaw.Trim(), [ref]$hn)) { $ExhaustHorizonMin = $hn }
if ($ExhaustHorizonMin -lt 1) { $ExhaustHorizonMin = 1 }
if ($ExhaustHorizonMin -gt 1440) { $ExhaustHorizonMin = 1440 }
# WPOOL_ROTATE_DRY_MIN / WPOOL_ROTATE_DRY_TRIES: the empirical gate that replaced the pre-rotation
# Test-PoolExhausted. Test-RotateDry reads rotation-history.jsonl: when the last N quota/watcher
# rotations inside the window all came back without a fresh /64 (failed, same /64 or a burned
# family) the pool is dry and 'rotate' stops with exit 9 instead of rotating forever. 30 min / 4.
$RotateDryMin = 30
$rdmRaw = [string](CfgVal 'WPOOL_ROTATE_DRY_MIN' '30')
$rdm = 0
if ([int]::TryParse($rdmRaw.Trim(), [ref]$rdm)) { $RotateDryMin = $rdm }
if ($RotateDryMin -lt 1) { $RotateDryMin = 1 }
if ($RotateDryMin -gt 1440) { $RotateDryMin = 1440 }
$RotateDryTries = 4
$rdtRaw = [string](CfgVal 'WPOOL_ROTATE_DRY_TRIES' '4')
$rdt = 0
if ([int]::TryParse($rdtRaw.Trim(), [ref]$rdt)) { $RotateDryTries = $rdt }
if ($RotateDryTries -lt 1) { $RotateDryTries = 1 }
if ($RotateDryTries -gt 20) { $RotateDryTries = 20 }
if (-not $PSBoundParameters.ContainsKey('WgDir')) { $WgDir = [string](CfgVal 'WPOOL_WG_DIR' '') }
$RotateMode = [string](CfgVal 'WPOOL_ROTATE_MODE' 'reconnect')
$VerifyProbe = [int](CfgVal 'WPOOL_VERIFY_PROBE' 0)
# Only the WARP app in TUNNEL mode can capture the slots' UDP (plan, limit 1). In proxy mode
# (warp-cli "Mode: WarpProxy", the setup this project uses) the slots go out by the normal route
# and never touch it, so proxy mode is always allowed. WPOOL_ALLOW_WARP_TUNNEL=1 (default) also
# allows tunnel mode; 0 makes 'up' refuse with exit 6 while the app is connected in tunnel mode.
# The launcher exports its effective value; config.json is the fallback for INICIAR.bat pool / manual runs.
$allowCfg = [string]$env:WPOOL_ALLOW_WARP_TUNNEL
if ($allowCfg -notmatch '^[01]$') { $allowCfg = [string](CfgVal 'WPOOL_ALLOW_WARP_TUNNEL' 1) }
if (-not $AllowWarpTunnel -and $allowCfg -eq '1') { $AllowWarpTunnel = [switch]$true }
if (-not $TraceUrl) { $TraceUrl = 'https://opencode.ai/cdn-cgi/trace' }
# 64 (default since 1.11) = two slots whose exit IPv6 share the first 64 bits count as the same
# exit (dedupe, burned, collision). 0 = the full address. Measured on 2026-12-15 over 1682
# rotations: exits never seen before died within 60 s 2 times out of 270 (0.7%), exits already
# used died within 60 s 197 times out of 1409 (14%). A reconnect that keeps the /64 and only
# changes the interface id is therefore not a new exit - and with the full address as the key the
# pool accepted it 9 times in 102 rotations on that day and never escalated to a new identity.
function EnvOrCfgInt([string]$name, [int]$default) {
  $e = [string][Environment]::GetEnvironmentVariable($name)
  if ($e -match '^\d+$') { return [int]$e }
  return [int](CfgVal $name $default)
}
$DedupePrefix = EnvOrCfgInt 'WPOOL_DEDUPE_PREFIX' 64
# v1.11: 0 used to mean "full address". The history says the quota follows the /64, so 0 and 64 both
# mean /64 now; 128 keeps the full address for whoever wants to reproduce the old behaviour. A config
# file written by an older launcher still says 0 and would otherwise keep the bug alive.
if ($DedupePrefix -eq 128) { $DedupePrefix = 128 } else { $DedupePrefix = 64 }
# v1.13: config.json wins over the inherited environment for the ceiling. The launcher exports its own
# WPOOL_MAX, so env-first let a window opened before a config change raise the ceiling back (measured:
# config 8, launcher 16, 'status' reported max=16 and 'grow' went to 16).
if (-not $PSBoundParameters.ContainsKey('Max')) { $Max = [int](CfgVal 'WPOOL_MAX' (EnvOrCfgInt 'WPOOL_MAX' 8)) }
if ($Max -lt 1) { $Max = 8 }
# v1.12: the ceiling used to be a literal 16. It is a setting now (default 32): a 7950X3D with
# 63 GB runs 24 tunnels without effort, and the real limit is how many /64 the WARP hands out
# (measured: 62 distinct /64 over 1689 rotations, 39 in the busiest day).
$MaxHard = EnvOrCfgInt 'WPOOL_MAX_HARD' 32
if ($MaxHard -lt 1) { $MaxHard = 1 }
if ($MaxHard -gt 64) { $MaxHard = 64 }
if ($Max -gt $MaxHard) { $Max = $MaxHard }
# v1.12: the grow ceiling is never below what the user asked the pool to keep alive. With
# WPOOL_COUNT=24 and WPOOL_MAX left at 8, 'up' would quietly build 8 tunnels and the other 16
# windows would pile onto the same exits.
if ($Max -lt $Count) { $Max = [Math]::Min($Count, $MaxHard) }
# Ports: slot n listens on PortBase + n, so the count has to fit in the port band.
if ($PortBase -gt 0 -and ($PortBase + [Math]::Max($Count, $Max)) -gt 65535) {
  Write-Host ('WPOOL_PORT_BASE ' + $PortBase + ' leaves room for ' + (65535 - $PortBase) + ' slots; lower the count or move the base')
  exit 2
}

function Ensure-Dirs {
  foreach ($d in @($State, $poolDir, $claimsDir, $egressDir)) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
  }
}
$script:lockHeld = $null
function Close-LockToken([string]$key) {
  if ($null -eq $script:lockHeld -or -not $script:lockHeld.ContainsKey($key)) { return }
  $e = $script:lockHeld[$key]
  $e.Refs = [int]$e.Refs - 1
  if ($e.Refs -le 0) {
    try { $e.Stream.Dispose() } catch { }
    [void]$script:lockHeld.Remove($key)
  }
}
function New-LockToken([string]$key) {
  $tok = New-Object psobject
  $tok | Add-Member -MemberType NoteProperty -Name Key -Value $key
  $tok | Add-Member -MemberType ScriptMethod -Name Dispose -Value { Close-LockToken $this.Key }
  return $tok
}
function Lock-File([string]$path, [int]$timeoutMs) {
  if ($null -eq $script:lockHeld) { $script:lockHeld = @{} }
  $key = [IO.Path]::GetFullPath($path).ToLowerInvariant()
  # Reentrant inside one process (wrapper + inner function): the file handle stays exclusive to
  # other processes until the outermost token is disposed.
  if ($script:lockHeld.ContainsKey($key)) {
    $script:lockHeld[$key].Refs = [int]$script:lockHeld[$key].Refs + 1
    return (New-LockToken $key)
  }
  $end = (Get-Date).AddMilliseconds([Math]::Max(0, $timeoutMs))
  $dir = Split-Path -Parent $path
  if ($dir -and -not (Test-Path -LiteralPath $dir)) { try { New-Item -ItemType Directory -Force -Path $dir | Out-Null } catch { } }
  while ($true) {
    try {
      $fs = [IO.File]::Open($path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
      $script:lockHeld[$key] = @{ Refs = 1; Stream = $fs }
      return (New-LockToken $key)
    } catch [IO.IOException] {
      if ((Get-Date) -ge $end) { return $null }
      Start-Sleep -Milliseconds 100
    } catch { return $null }
  }
}
function Lock-Slots([int[]]$nums, [int]$timeoutMs) {
  $uniq = @($nums | Where-Object { $_ -gt 0 } | Sort-Object -Unique)
  $held = @()
  $deadline = (Get-Date).AddMilliseconds([Math]::Max(0, $timeoutMs))
  foreach ($n in $uniq) {
    $rem = [int][Math]::Max(0, ($deadline - (Get-Date)).TotalMilliseconds)
    $lk = Lock-Slot ([int]$n) $rem
    if (-not $lk) {
      foreach ($h in $held) { try { $h.Dispose() } catch { } }
      return $null
    }
    $held += $lk
  }
  return ,$held
}
function Dispose-Locks($locks) {
  foreach ($l in @($locks)) { if ($l) { try { $l.Dispose() } catch { } } }
}
# Shared-read text with retry: a writer appending or an atomic replace never makes a reader fail.
# Windows File.Replace can expose a brief gap where the target name does not exist; a missing
# path is retried for a short grace before being reported as absent.
function Read-FileText([string]$path, [int]$timeoutMs = 1000) {
  $end = (Get-Date).AddMilliseconds([Math]::Max(0, $timeoutMs))
  $missEnd = (Get-Date).AddMilliseconds(30)
  while ($true) {
    $fs = $null; $sr = $null
    try {
      $share = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
      $fs = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, $share)
      $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8, $true)
      return $sr.ReadToEnd()
    } catch [IO.FileNotFoundException] {
      if ((Get-Date) -ge $missEnd) { return $null }
      Start-Sleep -Milliseconds 5
    } catch [IO.DirectoryNotFoundException] {
      if ((Get-Date) -ge $missEnd) { return $null }
      Start-Sleep -Milliseconds 5
    } catch [IO.IOException] {
      if ((Get-Date) -ge $end) { throw }
      Start-Sleep -Milliseconds 25
    } catch [System.UnauthorizedAccessException] {
      if ((Get-Date) -ge $end) { throw }
      Start-Sleep -Milliseconds 25
    } finally {
      if ($sr) { try { $sr.Dispose() } catch { } }
      if ($fs) { try { $fs.Dispose() } catch { } }
    }
  }
}
function Read-LinesShared([string]$path, [int]$tail = 0, [int]$timeoutMs = 1000) {
  $end = (Get-Date).AddMilliseconds([Math]::Max(0, $timeoutMs))
  $missEnd = (Get-Date).AddMilliseconds(30)
  while ($true) {
    $fs = $null; $sr = $null
    try {
      $share = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
      $fs = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, $share)
      $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8, $true)
      $list = New-Object System.Collections.Generic.List[string]
      while ($true) {
        $ln = $sr.ReadLine()
        if ($null -eq $ln) { break }
        $list.Add($ln)
      }
      if ($tail -gt 0 -and $list.Count -gt $tail) {
        return @($list.GetRange($list.Count - $tail, $tail))
      }
      return @($list.ToArray())
    } catch [IO.FileNotFoundException] {
      if ((Get-Date) -ge $missEnd) { return @() }
      Start-Sleep -Milliseconds 5
    } catch [IO.DirectoryNotFoundException] {
      if ((Get-Date) -ge $missEnd) { return @() }
      Start-Sleep -Milliseconds 5
    } catch [IO.IOException] {
      if ((Get-Date) -ge $end) { return @() }
      Start-Sleep -Milliseconds 25
    } catch [System.UnauthorizedAccessException] {
      if ((Get-Date) -ge $end) { return @() }
      Start-Sleep -Milliseconds 25
    } finally {
      if ($sr) { try { $sr.Dispose() } catch { } }
      if ($fs) { try { $fs.Dispose() } catch { } }
    }
  }
}
function Write-FileAtomic([string]$path, [string]$text) {
  $parent = Split-Path -Parent $path
  if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
  $tmp = $path + '.' + $PID + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
  $enc = New-Object Text.UTF8Encoding($false)
  try {
    $fs = [IO.File]::Open($tmp, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
      $bytes = $enc.GetBytes($text)
      $fs.Write($bytes, 0, $bytes.Length)
      try { $fs.Flush($true) } catch { $fs.Flush() }
    } finally { $fs.Dispose() }
    $end = (Get-Date).AddMilliseconds(3000)
    while ($true) {
      try {
        if (Test-Path -LiteralPath $path) { [IO.File]::Replace($tmp, $path, [NullString]::Value, $true) }
        else { [IO.File]::Move($tmp, $path) }
        return
      } catch [IO.IOException] {
        if ((Get-Date) -ge $end) { throw }
        Start-Sleep -Milliseconds 50
      } catch [System.UnauthorizedAccessException] {
        if ((Get-Date) -ge $end) { throw }
        Start-Sleep -Milliseconds 50
      }
    }
  } finally {
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
  }
}
function Append-LineLocked([string]$path, [string]$line, [int]$timeoutMs = 3000) {
  $lk = Lock-File ($path + '.lock') $timeoutMs
  if (-not $lk) { throw ('lock timeout: ' + $path + '.lock') }
  try {
    $enc = New-Object Text.UTF8Encoding($false)
    $end = (Get-Date).AddMilliseconds([Math]::Max(250, $timeoutMs))
    $dir = Split-Path -Parent $path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    while ($true) {
      try { [IO.File]::AppendAllText($path, $line, $enc); return }
      catch [IO.IOException] {
        if ((Get-Date) -ge $end) { throw }
        Start-Sleep -Milliseconds 25
      } catch [System.UnauthorizedAccessException] {
        if ((Get-Date) -ge $end) { throw }
        Start-Sleep -Milliseconds 25
      }
    }
  } finally { $lk.Dispose() }
}
function Write-Event([string]$type, $data) {
  if (-not (Test-Path -LiteralPath $State)) { return }
  $o = [ordered]@{ timestamp = (Get-Date).ToString('o'); type = $type; data = $data }
  $line = ConvertTo-Json -InputObject $o -Compress -Depth 6
  for ($i = 0; $i -lt 3; $i++) {
    try { Append-LineLocked $eventsFile ($line + "`r`n") 1500; return }
    catch {
      if ($i -eq 2) { try { [Console]::Error.WriteLine('warn: event log append failed: ' + $_.Exception.Message) } catch { } }
      else { Start-Sleep -Milliseconds 25 }
    }
  }
}
function Write-HistoryLine([string]$line) {
  try { Append-LineLocked (Join-Path $poolDir 'rotation-history.jsonl') ($line + "`r`n") 3000 }
  catch { Write-Event 'history-error' @{ error = $_.Exception.Message } }
}
function Read-Json([string]$path) {
  try {
    $raw = Read-FileText $path 1000
    if ($null -eq $raw -or -not $raw.Trim()) { return $null }
    return ($raw | ConvertFrom-Json)
  } catch { return $null }
}
function Write-Json([string]$path, $obj) {
  $json = ConvertTo-Json -InputObject $obj -Depth 10
  Write-FileAtomic $path ($json + "`r`n")
}
# Effective pool config persisted by 'up'. An explicit parameter always wins; otherwise the
# persisted values win over config.json defaults so status/rotate/down/verify/daemon keep the base.
# v1.13: 'up' and 'boot' are the exception on the count. They used to read the count from this file,
# so a pool-config.json written by an earlier 24-slot run kept forcing 24 after the config was
# reduced, and the only way out was deleting the file by hand. A start reads the count from config.
$persistedCfg = Read-Json $poolConfigFile
if ($persistedCfg) {
  if (-not $PSBoundParameters.ContainsKey('PortBase') -and $persistedCfg.PSObject.Properties['portBase']) {
    try {
      $v = [int]$persistedCfg.portBase
      if ($v -gt 0 -and ($v + [Math]::Max(1, [int]$Count)) -le 65535) { $PortBase = $v }
    } catch { }
  }
  if (-not $PSBoundParameters.ContainsKey('Count') -and $persistedCfg.PSObject.Properties['count'] -and @('up', 'boot') -notcontains $Action) {
    try {
      $v = [int]$persistedCfg.count
      if ($v -ge 1 -and ([int]$PortBase + $v) -le 65535) { $Count = $v }
    } catch { }
  }
}
function SlotName([int]$n) { return ('slot{0:D2}' -f $n) }
function SlotDir([int]$n) { return (Join-Path $egressDir (SlotName $n)) }
function SlotJsonPath([int]$n) { return (Join-Path (SlotDir $n) 'slot.json') }
function SlotPort([int]$n) { return ($PortBase + $n) }
function Test-SlotPortInRange([int]$port) {
  if ([int]$PortBase -le 0 -or [int]$Count -lt 1) { return $false }
  return ($port -gt [int]$PortBase -and $port -le ([int]$PortBase + [int]$Count))
}
function New-Slot([int]$n) {
  return [pscustomobject][ordered]@{
    slot = $n
    port = (SlotPort $n)
    pid = 0
    pidStart = [long]0
    identity = ''
    conf = ''
    ip = ''
    colo = ''
    warp = ''
    health = 'down'
    verifiedAt = ''
    burned = @()
    rotations = 0
    lastCheck = ''
    lastSelfRotateAt = ''
    owner = $null
    wgFile = ''
    wgCandidates = 0
  }
}
function Get-Slot([int]$n) {
  $o = Read-Json (SlotJsonPath $n)
  if ($null -eq $o) { $o = New-Slot $n }
  $defaults = [ordered]@{
    slot = $n; port = (SlotPort $n); pid = 0; pidStart = [long]0; identity = ''; conf = '';
    ip = ''; colo = ''; warp = ''; health = 'down'; verifiedAt = ''; burned = @();
    rotations = 0; lastCheck = ''; lastSelfRotateAt = ''; owner = $null; epIdx = 0; endpoint = '';
    wgFile = ''; wgCandidates = 0
  }
  foreach ($k in $defaults.Keys) {
    if ($null -eq $o.PSObject.Properties[$k]) {
      $o | Add-Member -NotePropertyName $k -NotePropertyValue $defaults[$k]
    }
  }
  $o.slot = [int]$n
  $o.port = [int]$o.port
  $o.pid = [int]$o.pid
  $o.pidStart = [long]$o.pidStart
  $o.rotations = [int]$o.rotations
  $o.wgFile = [string]$o.wgFile
  $o.wgCandidates = [int]$o.wgCandidates
  if ($null -eq $o.burned) { $o.burned = @() }
  else { $o.burned = @($o.burned | Where-Object { $null -ne $_ }) }
  return $o
}
function Save-Slot($s) {
  $dir = SlotDir ([int]$s.slot)
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  $s.lastCheck = (Get-Date).ToString('o')
  Write-Json (SlotJsonPath ([int]$s.slot)) $s
}
# Caller holds the slot lock (slot.json + claims/egress for this slot move together).
function Refresh-ClaimIp([int]$n) {
  $slotPath = SlotJsonPath $n
  if (-not (Test-Path -LiteralPath $slotPath)) { return }
  $s = Read-Json $slotPath
  if ($null -eq $s) { return }
  $ip = [string]$s.ip
  $colo = [string]$s.colo
  if (-not (Test-Path -LiteralPath $claimsDir)) { return }
  foreach ($cf in @(Get-ChildItem -LiteralPath $claimsDir -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
    $c = Read-Json $cf.FullName
    if ($null -eq $c -or -not $c.PSObject.Properties['slot']) { continue }
    try { if ([int]$c.slot -ne $n) { continue } } catch { continue }
    try {
      $c.ip = $ip
      Write-Json $cf.FullName $c
      if ($c.PSObject.Properties['instance'] -and $c.instance) {
        Write-Json (Instance-EgressPath ([string]$c.instance)) ([ordered]@{ slot = $n; port = [int]$c.port; proxy = [string]$c.proxy; ip = $ip; colo = $colo })
      }
    } catch {
      Write-Event 'claim-ip-refresh-error' @{ slot = $n; file = $cf.Name; error = $_.Exception.Message }
    }
  }
}
function Get-SlotNumbers {
  $nums = @()
  if (Test-Path -LiteralPath $egressDir) {
    foreach ($d in @(Get-ChildItem -LiteralPath $egressDir -Directory -ErrorAction SilentlyContinue)) {
      if ($d.Name -match '^slot(\d+)$') { $nums += [int]$matches[1] }
    }
  }
  return @($nums | Sort-Object -Unique)
}
function Get-AllSlots {
  $arr = @()
  foreach ($n in @(Get-SlotNumbers)) { $arr += Get-Slot $n }
  return $arr
}
function Get-ProcessByPidStart([int]$procId, [long]$ticks) {
  if ($procId -le 0 -or $ticks -le 0) { return $null }
  try {
    $p = Get-Process -Id $procId -ErrorAction Stop
    if ($p.StartTime.Ticks -eq $ticks) { return $p }
  } catch { }
  return $null
}
function Get-SlotProcesses($s) {
  $found = @()
  $seen = @{}
  $reg = Get-ProcessByPidStart ([int]$s.pid) ([long]$s.pidStart)
  if ($reg) { $found += $reg; $seen[[int]$reg.Id] = $true }
  # Also find a wireproxy whose command line points at this slot's run.conf. This catches a
  # process left behind when the recorded pid was cleared (e.g. a hung handshake), and never
  # matches a process from another state/pool because the path is absolute and slot-specific.
  $run = [string]$s.conf
  if (-not $run) { $run = Join-Path (SlotDir ([int]$s.slot)) 'run.conf' }
  if ($run) {
    $runLc = ([IO.Path]::GetFullPath($run)).ToLowerInvariant()
    try {
      $wps = @(Get-CimInstance -ClassName Win32_Process -Filter "Name = 'wireproxy.exe'" -ErrorAction Stop)
      foreach ($wp in $wps) {
        $cl = [string]$wp.CommandLine
        if (-not $cl -or -not $cl.ToLowerInvariant().Contains($runLc)) { continue }
        $id = [int]$wp.ProcessId
        if ($seen.ContainsKey($id)) { continue }
        $p = $null
        try { $p = Get-Process -Id $id -ErrorAction Stop } catch { }
        if ($p) { $found += $p; $seen[$id] = $true }
      }
    } catch { }
  }
  return @($found)
}
function Test-SlotProcess($s) {
  return (@(Get-SlotProcesses $s).Count -gt 0)
}
function Test-Port([int]$port) {
  if ($port -le 0) { return $false }
  $c = $null
  try {
    $c = New-Object Net.Sockets.TcpClient
    $ar = $c.BeginConnect('127.0.0.1', $port, $null, $null)
    if (-not $ar.AsyncWaitHandle.WaitOne(500)) { return $false }
    $c.EndConnect($ar)
    return $true
  } catch { return $false }
  finally { if ($c) { try { $c.Close() } catch { } } }
}
function Parse-Trace([string]$text) {
  $ip = ''; $warp = ''; $colo = ''
  foreach ($ln in ($text -split "`r?`n")) {
    if ($ln -like 'ip=*') { $ip = $ln.Substring(3).Trim() }
    elseif ($ln -like 'warp=*') { $warp = $ln.Substring(5).Trim() }
    elseif ($ln -like 'colo=*') { $colo = $ln.Substring(5).Trim() }
  }
  if (-not $ip) { return $null }
  return [ordered]@{ ip = $ip; warp = $warp; colo = $colo }
}
function Get-Trace([int]$port, [int]$timeoutSec = 8) {
  if ($port -le 0) { return $null }
  if ($timeoutSec -lt 2) { $timeoutSec = 2 }
  $proxy = 'http://127.0.0.1:' + $port
  $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
  if ($curl) {
    # Hard wall-clock bound: curl --max-time/--connect-timeout plus WaitForExit, so a stuck
    # CGNAT proxy cannot stall a status/daemon cycle. No second .NET attempt after a timeout.
    $out = Join-Path $poolDir ('trace-' + [guid]::NewGuid().ToString('N') + '.out')
    $err = $out + '.err'
    $p = $null
    try {
      # The CONNECT through wireproxy can take a few seconds on a cold tunnel, so the
      # connect timeout must not be shorter than the overall bounded budget.
      $connectSec = [string]$timeoutSec
      $argv = @('-s', '-S', '--connect-timeout', $connectSec, '--max-time', [string]$timeoutSec, '-x', $proxy, $TraceUrl)
      $oldNo = $env:NO_PROXY; $oldNo2 = $env:no_proxy; $oldEa = $ErrorActionPreference
      try {
        $ErrorActionPreference = 'Continue'
        $env:NO_PROXY = ''; $env:no_proxy = ''
        $p = Start-Process -FilePath $curl.Source -ArgumentList $argv -WindowStyle Hidden -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
      } finally {
        $ErrorActionPreference = $oldEa; $env:NO_PROXY = $oldNo; $env:no_proxy = $oldNo2
      }
      if ($p) {
        if (-not $p.WaitForExit(($timeoutSec * 1000) + 2000)) {
          try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch { }
        } elseif (Test-Path -LiteralPath $out) {
          # ExitCode is not reliable after WaitForExit(timeout) with redirected streams on
          # PS 5.1; the parsed trace itself is the validity check.
          $r = Parse-Trace ([IO.File]::ReadAllText($out))
          if ($r) { return $r }
        }
      }
    } catch { }
    finally {
      Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue
      Remove-Item -LiteralPath $err -Force -ErrorAction SilentlyContinue
    }
    return $null
  }
  $resp = $null; $sr = $null
  try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $req = [Net.HttpWebRequest]::Create($TraceUrl)
    $req.Proxy = New-Object Net.WebProxy($proxy)
    $req.Timeout = $timeoutSec * 1000
    $req.ReadWriteTimeout = $timeoutSec * 1000
    $resp = $req.GetResponse()
    $sr = New-Object IO.StreamReader($resp.GetResponseStream())
    return (Parse-Trace $sr.ReadToEnd())
  } catch { return $null }
  finally {
    if ($sr) { try { $sr.Close() } catch { } }
    if ($resp) { try { $resp.Close() } catch { } }
  }
}
function Measure-Slot($s, [int]$timeoutSec = 8) {
  if (-not (Test-SlotProcess $s)) { return @{ ok = $false; reason = 'process dead'; trace = $null } }
  if (-not (Test-Port ([int]$s.port))) { return @{ ok = $false; reason = 'port closed'; trace = $null } }
  $t = Get-Trace ([int]$s.port) $timeoutSec
  if (-not $t) { return @{ ok = $false; reason = 'no trace'; trace = $null } }
  if ($t.ip -notlike '*:*') { return @{ ok = $false; reason = 'ipv4 egress'; trace = $t } }
  if ($t.warp -ne 'on') { return @{ ok = $false; reason = 'warp off'; trace = $t } }
  return @{ ok = $true; reason = ''; trace = $t }
}
# First 64 bits of an IPv6 exit ("2a09:bac1:1120:36a8"); '' for IPv4 or garbage.
function Get-Prefix64([string]$ip) {
  if (-not $ip -or $ip -notlike '*:*') { return '' }
  try {
    $b = ([Net.IPAddress]::Parse($ip)).GetAddressBytes()
    $h = @()
    for ($i = 0; $i -lt 8; $i += 2) { $h += ('{0:x}' -f (([int]$b[$i] -shl 8) -bor [int]$b[$i + 1])) }
    return ($h -join ':')
  } catch { return '' }
}
# v1.11: the /64 is the smallest block a WARP device gets, and a reconnect keeps it while the
# interface id changes. Two exits that share it are the same exit for rotation purposes.
function Test-SamePrefix64([string]$a, [string]$b) {
  $pa = Get-Prefix64 $a
  $pb = Get-Prefix64 $b
  return [bool]($pa -and $pb -and $pa -eq $pb)
}
# ---- burned exit families ------------------------------------------------------------------
# Measured on 2026-11-26: exits in 2a09:bac5:... lasted 8-22 min of real use, while every exit in
# 2a09:bac1:...:36a8 (the range the WARP app also hands out, shared by many users) hit the free
# limit again within 10 s, so a slot kept rotating into the same burned range in a 10 s loop.
# v1.4: a "family" is no longer the first 32 bits. Measured on 2026-11-26 (25 rotations): inside
# 2a09:bac5 the exits ...:243c::39c:N burned in 8-89 s while ...:297d::422:N, ...:1c8c::2d8:N and
# ...:1c96::2d9:N lasted 5-35 min. What tells them apart is hextet 4 plus the interface id without
# its last hextet; hextet 3 (f41..f47) only follows the endpoint/colo. So the family of
# 2a09:bac5:f43:243c::39c:4 is "2a09:bac5:*:243c::39c". The pool remembers, per family, exits that
# hit the limit quickly and exits that lasted, and refuses exits from a family that only burns.
$FamQuickSec = 120
$FamGoodSec = 300
# families-v2.json: keyed by the narrow family. The old families.json (/32 keys) is left alone.
$familiesFile = Join-Path $poolDir 'families-v2.json'
function Get-Family([string]$ip) {
  if (-not $ip -or $ip -notlike '*:*') { return '' }
  try { $b = ([Net.IPAddress]::Parse($ip)).GetAddressBytes() } catch { return '' }
  $h = @()
  for ($i = 0; $i -lt 16; $i += 2) { $h += ('{0:x}' -f (([int]$b[$i] -shl 8) -bor [int]$b[$i + 1])) }
  $tail = @($h[4], $h[5], $h[6])
  while ($tail.Count -gt 0 -and $tail[0] -eq '0') { $tail = @($tail | Select-Object -Skip 1) }
  return ($h[0] + ':' + $h[1] + ':*:' + $h[3] + '::' + ($tail -join ':'))
}
function Read-Families {
  Import-FamilyHistory
  $o = Read-Json $familiesFile
  $h = @{}
  if ($o) { foreach ($pr in $o.PSObject.Properties) { $h[$pr.Name] = $pr.Value } }
  return $h
}
# First run of v1.4: seed families-v2.json from rotation-history.jsonl (rows whose reason is
# quota/watcher, or empty on lines written before the reason existed), with their own timestamps,
# so the pool already knows yesterday's burned families instead of relearning them in a 10 s loop.
$script:famSeeded = $false
function Import-FamilyHistory {
  if ($script:famSeeded) { return }
  $script:famSeeded = $true
  if (Test-Path -LiteralPath $familiesFile) { return }
  $hist = Join-Path $poolDir 'rotation-history.jsonl'
  $all = [ordered]@{}
  if (Test-Path -LiteralPath $hist) {
    foreach ($l in @(Read-LinesShared $hist)) {
      if (-not $l -or -not $l.Trim()) { continue }
      try { $r = $l | ConvertFrom-Json } catch { continue }
      # A line with a reason other than quota/watcher (exit, stop, '' = daemon/manual) is not a limit.
      # Legacy lines written before reason existed count as quota/watcher.
      if ($r.PSObject.Properties['reason']) {
        $rs = ([string]$r.reason).ToLowerInvariant()
        if ($rs -and @('quota', 'watcher') -notcontains $rs) { continue }
      }
      $lived = [int]$r.livedSec
      $fam = Get-Family ([string]$r.before)
      if (-not $fam -or $lived -lt 0) { continue }
      $kind = ''
      if ($lived -lt $FamQuickSec) { $kind = 'quick' } elseif ($lived -ge $FamGoodSec) { $kind = 'good' }
      if (-not $kind) { continue }
      if (-not $all.Contains($fam)) { $all[$fam] = [ordered]@{ quick = @(); good = @() } }
      $all[$fam][$kind] = @($all[$fam][$kind]) + [string]$r.at
    }
  }
  try { Write-Json $familiesFile $all; Write-Event 'families-seeded' @{ families = $all.Count } } catch { }
}
# Outcomes of a family within the TTL, oldest first: @{ t = DateTime; k = 'quick'|'good' }.
function Get-FamilyOutcomes([string]$fam, $all = $null) {
  $list = @()
  if (-not $fam) { return $list }
  if ($null -eq $all) { $all = Read-Families }
  if (-not $all.ContainsKey($fam)) { return $list }
  $f = $all[$fam]
  $ttl = [Math]::Max(1, $BurnedTtlHours)
  $now = Get-Date
  foreach ($k in @('quick', 'good')) {
    foreach ($t in @($f.$k)) {
      try { $d = [DateTime]::Parse([string]$t); if (($now - $d).TotalHours -lt $ttl) { $list += [pscustomobject]@{ t = $d; k = $k } } } catch { }
    }
  }
  return @($list | Sort-Object t)
}
function Get-FamilyCounts([string]$fam, $all = $null) {
  $o = @(Get-FamilyOutcomes $fam $all)
  $last2 = @($o | Select-Object -Last 2)
  $bad = (@($o | Where-Object { $_.k -eq 'quick' }).Count -ge 2 -and $last2.Count -eq 2 -and @($last2 | Where-Object { $_.k -eq 'quick' }).Count -eq 2)
  return @{ quick = @($o | Where-Object { $_.k -eq 'quick' }).Count; good = @($o | Where-Object { $_.k -eq 'good' }).Count; burned = $bad }
}
# Burned = 2+ quick limits within the TTL and the last two outcomes were both quick. One exit that
# lasted clears it; a family that worked in the morning but burns now (243c::39c on 26/11) is
# refused after two quick limits instead of waiting for its good runs to age out.
function Test-FamilyBad([string]$ip) {
  $fam = Get-Family $ip
  if (-not $fam) { return $false }
  return [bool](Get-FamilyCounts $fam).burned
}
# v1.5: how well a family has done within the TTL: +1 per exit that lasted, -1 per quick limit,
# with the newest outcome counted twice. Unknown families score 0, between good and bad ones.
function Get-FamilyScore([string]$ip, $all = $null) {
  $o = @(Get-FamilyOutcomes (Get-Family $ip) $all)
  $score = 0
  foreach ($x in $o) { if ($x.k -eq 'good') { $score++ } else { $score-- } }
  if ($o.Count) { if ($o[-1].k -eq 'good') { $score++ } else { $score-- } }
  return $score
}
function Add-FamilyOutcome([string]$ip, [string]$kind) {
  $fam = Get-Family $ip
  if (-not $fam -or ($kind -ne 'quick' -and $kind -ne 'good')) { return }
  $lk = Lock-Pool 'families' 5000
  if (-not $lk) { return }
  try {
    $all = Read-Families
    $wasBad = [bool](Get-FamilyCounts $fam $all).burned
    $f = $null
    if ($all.ContainsKey($fam)) { $f = $all[$fam] }
    $q = @(); $g = @()
    if ($f) { $q = @($f.quick | Where-Object { $_ }); $g = @($f.good | Where-Object { $_ }) }
    # Keep only outcomes inside the TTL before applying the per-kind cap, so old entries never
    # crowd out recent ones at the 50-line limit.
    $ttl = [Math]::Max(1, [int]$BurnedTtlHours)
    $now = Get-Date
    $prune = {
      param($arr)
      return @($arr | Where-Object {
        try { (($now - [DateTime]::Parse([string]$_)).TotalHours -lt $ttl) } catch { $false }
      } | Select-Object -Last 50)
    }
    $q = & $prune $q
    $g = & $prune $g
    if ($kind -eq 'quick') { $q = @($q) + $now.ToString('o') } else { $g = @($g) + $now.ToString('o') }
    $all[$fam] = [ordered]@{ quick = @($q | Select-Object -Last 50); good = @($g | Select-Object -Last 50) }
    $out = [ordered]@{}
    foreach ($k in @($all.Keys | Sort-Object)) { $out[$k] = $all[$k] }
    Write-Json $familiesFile $out
    if (-not $wasBad -and [bool](Get-FamilyCounts $fam $all).burned) { Write-Event 'family-burned' @{ family = $fam; ip = $ip } }
  } finally { $lk.Dispose() }
}
# What counts as "the same exit": the full IP, or its /64 with WPOOL_DEDUPE_PREFIX=64.
function UniqKey([string]$ip) {
  if ($DedupePrefix -eq 64) { $p = Get-Prefix64 $ip; if ($p) { return ($p + '::/64') } }
  return $ip
}
# Dedupe key (v1.4): with WPOOL_FAMILY_DEDUPE=1 (default) two free slots in the same family count
# as the same exit, so 4 tunnels are 4 different ranges and not 2 ranges twice. Only used to
# rotate free duplicates; Update-Uniqueness (which marks 'degraded') keeps the strict key.
$FamilyDedupe = EnvOrCfgInt 'WPOOL_FAMILY_DEDUPE' 1
# v1.5: 1 (default) = a window that hits the limit moves to a free verified slot at once (-Swap).
$FastSwap = EnvOrCfgInt 'WPOOL_FAST_SWAP' 1
function DedupeKey([string]$ip) {
  if ($FamilyDedupe -eq 1) { $f = Get-Family $ip; if ($f) { return $f } }
  return (UniqKey $ip)
}
# Per-slot cooldown for rotations the pool starts by itself (family dedupe, burned replacement):
# when every family is burned or taken, a slot is retried every 10 min, not every HealthSec.
# The timestamp is persisted in slot.json (lastSelfRotateAt), so a daemon reload or a second
# process does not reset the cooldown, and is written only after the slot lock is held.
$script:selfRotateAt = @{}
function Test-SelfRotateDue([int]$n) {
  $now = Get-Date
  if ($script:selfRotateAt.ContainsKey($n) -and ($now - $script:selfRotateAt[$n]).TotalSeconds -lt 600) { return $false }
  $s = Get-Slot $n
  if ($s.PSObject.Properties['lastSelfRotateAt'] -and [string]$s.lastSelfRotateAt) {
    try {
      $dt = [DateTime]::Parse([string]$s.lastSelfRotateAt)
      $age = ($now - $dt).TotalSeconds
      if ($age -ge -5 -and $age -lt 600) { $script:selfRotateAt[$n] = $dt; return $false }
    } catch { }
  }
  return $true
}
# Caller holds the slot lock.
function Set-SelfRotateDue([int]$n) {
  $now = Get-Date
  $script:selfRotateAt[$n] = $now
  $s = Get-Slot $n
  $val = $now.ToString('o')
  if ($s.PSObject.Properties['lastSelfRotateAt']) { $s.lastSelfRotateAt = $val }
  else { $s | Add-Member -NotePropertyName lastSelfRotateAt -NotePropertyValue $val }
  Save-Slot $s
}
function Update-Uniqueness($slots) {
  $seen = @{}
  $dups = $false
  foreach ($s0 in @($slots | Sort-Object slot)) {
    $n = [int]$s0.slot
    $lk = Lock-Slot $n 5000
    if (-not $lk) { continue }
    try {
      $s = Get-Slot $n
      if ($s.health -eq 'up' -and $s.ip) {
        $key = UniqKey ([string]$s.ip)
        if ($seen.ContainsKey($key)) {
          $dups = $true
          if ($s.health -ne 'degraded') { $s.health = 'degraded'; Save-Slot $s }
          $s0.health = 'degraded'
        } else { $seen[$key] = $n }
      }
    } finally { $lk.Dispose() }
  }
  $script:uniquenessDuplicates = $dups
}
# v1.12: a slot the daemon verified within HealthSec is trusted by 'status' and by the claim, instead
# of being probed again.
function Test-SlotVerified([int]$n) {
  $s = Get-Slot $n
  if ([string]$s.health -ne 'up') { return $false }
  if (-not $s.PSObject.Properties['verifiedAt'] -or -not $s.verifiedAt) { return $false }
  try {
    $age = ((Get-Date) - [DateTime]::Parse([string]$s.verifiedAt)).TotalSeconds
    return ($age -ge 0 -and $age -lt [Math]::Max(30, $HealthSec))
  } catch { return $false }
}
# v1.12: at 24 slots the number that matters is not how many processes are up, but how many distinct
# /64 are serving - two slots in the same /64 share one free quota.
function Get-QuotaSlots($slots) {
  $live = @($slots | Where-Object { $_.health -eq 'up' -and $_.ip })
  # UniqKey, not DedupeKey: the family key is wider than the /64 and would merge ranges that carry
  # separate quotas. The quota follows the /64.
  $keys = @($live | ForEach-Object { UniqKey ([string]$_.ip) } | Where-Object { $_ } | Sort-Object -Unique)
  $used = @($slots | ForEach-Object { if ($_.ip) { UniqKey ([string]$_.ip) } } | Where-Object { $_ } | Sort-Object -Unique)
  return @{ up = $live.Count; distinct = $keys.Count; used = $used.Count; slots = @($slots).Count }
}
# Plan item 8: slots past the configured count (left by an earlier, larger 'up' or 'grow') are
# stopped and their folders removed, unless a live window or dispatcher still holds them.
function Invoke-RetireExtra([int]$keep) {
  foreach ($n in @(Get-SlotNumbers)) {
    if ($n -le $keep) { continue }
    $s = Get-Slot $n
    if ((Test-OwnerAlive $s.owner) -eq $true) { continue }
    $lk = Lock-Slot $n 2000
    if (-not $lk) { continue }
    try { Stop-SlotProcess $n | Out-Null } finally { $lk.Dispose() }
    try {
      Remove-Item -LiteralPath (SlotDir $n) -Recurse -Force -ErrorAction Stop
      Remove-Item -LiteralPath (Join-Path $poolDir ((SlotName $n) + '.lock')) -Force -ErrorAction SilentlyContinue
      Write-Event 'slot-retired' @{ slot = $n; keep = $keep }
    } catch { Write-Event 'slot-retire-error' @{ slot = $n; error = $_.Exception.Message } }
  }
}
function Write-PoolStatus($slots) {
  $arr = @()
  foreach ($s in @($slots | Sort-Object slot)) {
    $arr += [ordered]@{
      slot = [int]$s.slot; port = [int]$s.port; ip = [string]$s.ip; colo = [string]$s.colo;
      warp = [string]$s.warp; health = [string]$s.health; owner = $s.owner; pid = [int]$s.pid;
      verifiedAt = [string]$s.verifiedAt
    }
  }
  $upSlots = @($arr | Where-Object { $_.health -eq 'up' -and $_.ip })
  $up = $upSlots.Count
  $manualSlots = @($slots | Where-Object { [string]$_.identity -eq 'manual' }).Count
  # v1.12: distinct counts /64 keys, not full addresses - a reconnect that keeps the range is the
  # same quota. 'quotaSlots' is what a dispatcher may use as a worker count.
  $distinct = @($upSlots | ForEach-Object { UniqKey ([string]$_.ip) } | Where-Object { $_ } | Sort-Object -Unique).Count
  $quotaSamples = 0
  try {
    $qcalS = Get-QuotaCalendar
    $gS = Get-CalField $qcalS 'global'
    if ($gS) { $quotaSamples = [int](Get-CalField $gS 'samples') }
  } catch { }
  $exOn = $false; $exAvail = 0; $exNext = ''
  try {
    $exS = Test-PoolExhausted
    if ($exS) {
      $exOn = [bool]$exS.exhausted
      if ($exS.PSObject.Properties['available64']) { $exAvail = [int]$exS.available64 }
      elseif ($exS.PSObject.Properties['available']) { $exAvail = [int]$exS.available }
      $exNext = [string]$exS.nextFreeAt
    }
  } catch { }
  $o = [ordered]@{
    generatedAt = (Get-Date).ToString('o'); state = $State; portBase = $PortBase;
    count = $arr.Count; configured = $Count; max = $Max;
    up = $up; distinct = $distinct; quotaSlots = $distinct; dedupePrefix = $DedupePrefix; version = $ScriptVersion;
    quotaTtlHours = [int](Get-QuotaTtlHours); quotaSamples = [int]$quotaSamples;
    manualSlots = [int]$manualSlots;
    exhausted = [bool]$exOn; nextFreeAt = [string]$exNext; available64 = [int]$exAvail;
    slots = $arr
  }
  Write-Json $statusFile $o
}
function Show-Table($slots) {
  $rows = @()
  foreach ($s in @($slots | Sort-Object slot)) {
    $ip = '-'; if ($s.ip) { $ip = [string]$s.ip }
    $colo = '-'; if ($s.colo) { $colo = [string]$s.colo }
    $owner = '-'
    if ($s.owner -and $s.owner.instance) { $owner = [string]$s.owner.instance }
    $fam = '-'
    if ($s.ip) { $fam = Get-Family ([string]$s.ip); if (Test-FamilyBad ([string]$s.ip)) { $fam += ' (burned)' } }
    $rows += [pscustomobject]@{ Slot = [int]$s.slot; Port = [int]$s.port; IP = $ip; Family = $fam; Colo = $colo; Health = [string]$s.health; Owner = $owner }
  }
  if ($rows.Count -eq 0) { Write-Host 'no slots'; return }
  Write-Host ''
  $rows | Format-Table -AutoSize | Out-String -Width 220 | Write-Host
}
function Lock-Slot([int]$n, [int]$timeoutMs) {
  return (Lock-File (Join-Path $poolDir ((SlotName $n) + '.lock')) $timeoutMs)
}

function Lock-Pool([string]$name, [int]$timeoutMs) {
  return (Lock-File (Join-Path $poolDir ($name + '.lock')) $timeoutMs)
}
# Claim owner = a long-lived process identified by pid + start ticks (never a recycled pid).
function Get-OwnerIdentity([int]$ownerPid) {
  $id = $ownerPid
  if ($id -le 0) {
    try { $id = [int](Get-CimInstance -ClassName Win32_Process -Filter ('ProcessId=' + $PID) -ErrorAction Stop).ParentProcessId } catch { $id = 0 }
  }
  if ($id -le 0) { return $null }
  try {
    $p = Get-Process -Id $id -ErrorAction Stop
    return [ordered]@{ pid = [int]$id; ticks = [long]$p.StartTime.Ticks; name = [string]$p.ProcessName }
  } catch { return $null }
}
# $true = owner process alive, $false = gone, $null = unknown (claim written before v1.1).
function Test-OwnerAlive($owner) {
  if (-not $owner) { return $null }
  if (-not $owner.PSObject.Properties['kind'] -or [string]$owner.kind -ne 'process') { return $null }
  $procId = 0; $ticks = [long]0
  try { $procId = [int]$owner.pid; $ticks = [long]$owner.ticks } catch { return $null }
  if ($procId -le 0 -or $ticks -le 0) { return $null }
  return ($null -ne (Get-ProcessByPidStart $procId $ticks))
}
# v1.7: in use = an owner that is alive OR unknown (a lease claim, or one written before v1.1).
# Rotations the pool starts by itself (burned replacement, family dedupe) never touch such a slot.
function Test-SlotInUse($s) {
  if (-not $s -or -not $s.owner) { return $false }
  return ((Test-OwnerAlive $s.owner) -ne $false)
}
function Instance-EgressPath([string]$inst) {
  return (Join-Path (Join-Path (Join-Path $State 'instances') $inst) 'egress.json')
}

function Invoke-NativeQuiet {
  param([string]$Exe, [string[]]$Argv)
  $old = $ErrorActionPreference
  try {
    $ErrorActionPreference = 'Continue'
    & $Exe @Argv 2>&1 | Out-Null
    return $LASTEXITCODE
  } finally { $ErrorActionPreference = $old }
}
function Download-File([string]$url, [string]$dest) {
  $tmp = $dest + '.part'
  Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
  $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
  if ($curl) {
    $old = $ErrorActionPreference
    try {
      $ErrorActionPreference = 'Continue'
      & $curl.Source -L --fail --silent --show-error --max-time 300 -o $tmp $url 2>&1 | Out-Null
      $rc = $LASTEXITCODE
    } finally { $ErrorActionPreference = $old }
    if ($rc -ne 0) {
      Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
      throw ('download failed: ' + $url)
    }
  } else {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $tmp -TimeoutSec 300
  }
  Move-Item -LiteralPath $tmp -Destination $dest -Force
}
function Ensure-Bins {
  if (-not (Test-Path -LiteralPath $binDir)) { New-Item -ItemType Directory -Force -Path $binDir | Out-Null }
  $wgcf = Join-Path $binDir 'wgcf.exe'
  $wgcfOk = $false
  if (Test-Path -LiteralPath $wgcf) {
    try { $wgcfOk = ((Get-FileHash -LiteralPath $wgcf -Algorithm SHA256).Hash.ToLower() -eq $WgcfSha) } catch { $wgcfOk = $false }
  }
  if (-not $wgcfOk) {
    Remove-Item -LiteralPath $wgcf -Force -ErrorAction SilentlyContinue
    $tmp = Join-Path $binDir 'wgcf.exe.download'
    Download-File $WgcfUrl $tmp
    $h = (Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash.ToLower()
    if ($h -ne $WgcfSha) {
      Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
      throw ('wgcf sha256 mismatch: ' + $h)
    }
    Move-Item -LiteralPath $tmp -Destination $wgcf -Force
    Write-Event 'bin' @{ name = 'wgcf'; version = $WgcfVer; sha256 = $h }
  }
  $wp = Join-Path $binDir 'wireproxy.exe'
  $wpOk = $false
  if (Test-Path -LiteralPath $wp) {
    try { $wpOk = ((Get-FileHash -LiteralPath $wp -Algorithm SHA256).Hash.ToLower() -eq $WpExeSha) } catch { $wpOk = $false }
  }
  if (-not $wpOk) {
    Remove-Item -LiteralPath $wp -Force -ErrorAction SilentlyContinue
    $tgz = Join-Path $binDir 'wireproxy.tar.gz'
    Remove-Item -LiteralPath $tgz -Force -ErrorAction SilentlyContinue
    Download-File $WpUrl $tgz
    $h = (Get-FileHash -LiteralPath $tgz -Algorithm SHA256).Hash.ToLower()
    if ($h -ne $WpSha) {
      Remove-Item -LiteralPath $tgz -Force -ErrorAction SilentlyContinue
      throw ('wireproxy archive sha256 mismatch: ' + $h)
    }
    $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
    $old = $ErrorActionPreference
    try {
      $ErrorActionPreference = 'Continue'
      & $tar -xzf $tgz -C $binDir wireproxy.exe 2>&1 | Out-Null
      $trc = $LASTEXITCODE
    } finally { $ErrorActionPreference = $old }
    if ($trc -ne 0) {
      Remove-Item -LiteralPath $tgz -Force -ErrorAction SilentlyContinue
      throw 'tar could not unpack wireproxy'
    }
    Remove-Item -LiteralPath $tgz -Force -ErrorAction SilentlyContinue
    $h2 = (Get-FileHash -LiteralPath $wp -Algorithm SHA256).Hash.ToLower()
    if ($h2 -ne $WpExeSha) {
      Remove-Item -LiteralPath $wp -Force -ErrorAction SilentlyContinue
      throw ('wireproxy exe sha256 mismatch: ' + $h2)
    }
    Write-Event 'bin' @{ name = 'wireproxy'; version = $WpVer; sha256 = $h2 }
  }
  return @{ wgcf = $wgcf; wireproxy = $wp }
}
function Find-WarpCli {
  $cands = @(
    (Join-Path $env:ProgramFiles 'Cloudflare\Cloudflare WARP\warp-cli.exe'),
    (Join-Path ${env:ProgramFiles(x86)} 'Cloudflare\Cloudflare WARP\warp-cli.exe'),
    (Join-Path $env:LOCALAPPDATA 'Cloudflare\Cloudflare WARP\warp-cli.exe')
  )
  foreach ($c in $cands) {
    if ($c -and (Test-Path -LiteralPath $c)) { return $c }
  }
  $cmd = Get-Command warp-cli.exe -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  return ''
}
function Test-WarpConnected {
  $wc = Find-WarpCli
  if (-not $wc) { return $false }
  $out = Join-Path $env:TEMP ('wpool-warp-' + [guid]::NewGuid().ToString('N') + '.out')
  $err = $out + '.err'
  try {
    $p = Start-Process -FilePath $wc -ArgumentList @('--accept-tos', 'status') -WindowStyle Hidden -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
    if (-not $p.WaitForExit(8000)) {
      try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch { }
      return $false
    }
    $txt = ''
    if (Test-Path -LiteralPath $out) { $txt = [IO.File]::ReadAllText($out) }
    $txt = $txt -replace '\x1b\[[0-9;]*m', ''
    # warp-cli 2024+ prints "Status update: Connected"; older builds print "Status: Connected"
    # or a bare "Connected". "Disconnected"/"Connecting" must not match.
    if ($txt -notmatch '(?im)^\s*(Status(\s+update)?\s*:\s*)?Connected\b') { return $false }
    # Connected in proxy mode ("Mode: WarpProxy on port 40000") captures nothing: not a tunnel.
    $p2 = Start-Process -FilePath $wc -ArgumentList @('--accept-tos', 'settings') -WindowStyle Hidden -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
    if (-not $p2.WaitForExit(8000)) { try { Stop-Process -Id $p2.Id -Force -ErrorAction SilentlyContinue } catch { }; return $true }
    $set = ''
    if (Test-Path -LiteralPath $out) { $set = [IO.File]::ReadAllText($out) -replace '\x1b\[[0-9;]*m', '' }
    if ($set -match '(?im)Mode:\s*WarpProxy') { return $false }
    return $true
  } catch { return $false }
  finally {
    Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $err -Force -ErrorAction SilentlyContinue
  }
}
function Convert-ProfileText([string]$text, [int]$port) {
  $lines = @($text -split "`r?`n")
  $out = New-Object System.Collections.Generic.List[string]
  $section = ''
  $seenDns = $false; $seenEndpoint = $false; $seenAllowed = $false; $hasV6 = $false; $seenKeepalive = $false
  foreach ($ln in $lines) {
    $t = $ln.Trim()
    if ($t -match '^\[(.+)\]$') {
      if ($section -eq 'interface' -and -not $seenDns) { $out.Add('DNS = 1.1.1.1'); $seenDns = $true }
      if ($section -eq 'peer') {
        if (-not $seenEndpoint) { $out.Add('Endpoint = ' + $PeerEndpoint); $seenEndpoint = $true }
        if (-not $seenAllowed) { $out.Add('AllowedIPs = 0.0.0.0/0, ::/0'); $seenAllowed = $true }
        if (-not $seenKeepalive) { $out.Add('PersistentKeepalive = 25'); $seenKeepalive = $true }
      }
      $section = $matches[1].Trim().ToLower()
      if ($section -eq 'http') { continue }
      $out.Add('[' + $matches[1].Trim() + ']')
      continue
    }
    if ($section -eq 'http') { continue }
    if ($t -eq '' -or $t.StartsWith('#') -or $t.StartsWith(';')) { $out.Add($ln.TrimEnd()); continue }
    $eq = $t.IndexOf('=')
    if ($eq -lt 1) { $out.Add($t); continue }
    $k = $t.Substring(0, $eq).Trim()
    $v = $t.Substring($eq + 1).Trim()
    $kl = $k.ToLower()
    if ($kl -eq 'dns') { if (-not $seenDns) { $out.Add('DNS = 1.1.1.1'); $seenDns = $true }; continue }
    if ($kl -eq 'endpoint') { if (-not $seenEndpoint) { $out.Add('Endpoint = ' + $PeerEndpoint); $seenEndpoint = $true }; continue }
    if ($kl -eq 'allowedips') { if (-not $seenAllowed) { $out.Add('AllowedIPs = 0.0.0.0/0, ::/0'); $seenAllowed = $true }; continue }
    if ($kl -eq 'persistentkeepalive') { $seenKeepalive = $true; $out.Add('PersistentKeepalive = ' + $v); continue }
    if ($kl -eq 'address') {
      if ($v -match ':') { $hasV6 = $true }
      $out.Add('Address = ' + $v)
      continue
    }
    $out.Add($k + ' = ' + $v)
  }
  if ($section -eq 'interface' -and -not $seenDns) { $out.Add('DNS = 1.1.1.1') }
  if ($section -eq 'peer') {
    if (-not $seenEndpoint) { $out.Add('Endpoint = ' + $PeerEndpoint) }
    if (-not $seenAllowed) { $out.Add('AllowedIPs = 0.0.0.0/0, ::/0') }
    # Pool slots sit idle most of the time; without a keepalive the UDP mapping in the router (or in
    # the WARP client tunnel) expires and the next trace or request stalls until a new handshake.
    if (-not $seenKeepalive) { $out.Add('PersistentKeepalive = 25') }
  }
  if (-not $hasV6) { throw 'profile has no IPv6 Address' }
  $joined = $out -join "`r`n"
  if ($joined -notmatch '(?im)^\s*PrivateKey\s*=\s*\S+') { throw 'profile has no PrivateKey' }
  if ($joined -notmatch '(?im)^\s*PublicKey\s*=\s*\S+') { throw 'profile has no PublicKey' }
  $out.Add('')
  $out.Add('[http]')
  $out.Add('BindAddress = 127.0.0.1:' + $port)
  return (($out -join "`r`n") + "`r`n")
}
function Write-RunConf([int]$n, [switch]$NextEndpoint) {
  $dir = SlotDir $n
  $prof = Join-Path $dir 'profile.conf'
  if (-not (Test-Path -LiteralPath $prof)) { throw ('profile.conf missing for slot ' + $n) }
  $lk = Lock-Slot $n 5000
  if (-not $lk) { throw ('slot ' + $n + ' is locked; run.conf not written') }
  try {
    $txt = Read-FileText $prof 3000
    $s = Get-Slot $n
    $port = [int]$s.port
    if (-not (Test-SlotPortInRange $port)) { $port = SlotPort $n }
    $idx = 0
    try { $idx = [int]$s.epIdx } catch { $idx = 0 }
    if ($NextEndpoint) { $idx++ }
    $idx = (($idx % $PeerEndpoints.Count) + $PeerEndpoints.Count) % $PeerEndpoints.Count
    $endpoint = $PeerEndpoints[$idx]
    # Normalize first: a bad profile must not move epIdx/endpoint in slot.json.
    $script:PeerEndpoint = $endpoint
    $norm = Convert-ProfileText $txt $port
    $s.epIdx = $idx
    $s.endpoint = $endpoint
    Save-Slot $s
    $run = Join-Path $dir 'run.conf'
    Write-FileAtomic $run $norm
    return $run
  } finally { $lk.Dispose() }
}
function Get-WgCandidates([int]$n) {
  if (-not $WgDir) { return @() }
  if (-not (Test-Path -LiteralPath $WgDir -PathType Container)) { return @() }
  $base = (SlotName $n) + '.conf'
  $rx = '^' + [regex]::Escape((SlotName $n)) + '(\..+)?\.conf$'
  $baseName = ''
  $extras = @()
  foreach ($f in @(Get-ChildItem -LiteralPath $WgDir -File -ErrorAction SilentlyContinue)) {
    if ($f.Name -notmatch $rx) { continue }
    if ($f.Name -ieq $base) { $baseName = $f.Name }
    else { $extras += $f.Name }
  }
  $out = @()
  if ($baseName) { $out += $baseName }
  foreach ($x in @($extras | Sort-Object)) { $out += $x }
  return @($out)
}
function Get-SlotWgPath([int]$n) {
  if (-not $WgDir) { return '' }
  $s = Get-Slot $n
  $wf = [string]$s.wgFile
  if (-not $wf) {
    $c = @(Get-WgCandidates $n)
    if ($c.Count -eq 0) { return '' }
    $wf = [string]$c[0]
  }
  $p = $wf
  if (-not [IO.Path]::IsPathRooted($p)) { $p = Join-Path $WgDir $p }
  try { return [IO.Path]::GetFullPath($p) } catch { return [string]$p }
}
function Get-WgDuplicate([int]$n) {
  if (-not $WgDir) { return $null }
  $p = Get-SlotWgPath $n
  if (-not $p) { return $null }
  $k = $p.ToLowerInvariant()
  foreach ($o in @(Get-SlotNumbers | Sort-Object)) {
    if ([int]$o -eq [int]$n) { continue }
    $op = Get-SlotWgPath ([int]$o)
    if (-not $op) { continue }
    if ($op.ToLowerInvariant() -eq $k) {
      return [pscustomobject]@{ slot = [int]$n; other = [int]$o; file = $p }
    }
  }
  return $null
}
function Use-ManualLocked([int]$n) {
  if (-not $WgDir) { return $false }
  $cands = @(Get-WgCandidates $n)
  if ($cands.Count -eq 0) { return $false }
  $s = Get-Slot $n
  $cur = [string]$s.wgFile
  $pick = ''
  if ($cur) {
    foreach ($c in $cands) { if ($c -ieq $cur) { $pick = [string]$c; break } }
  }
  if (-not $pick) {
    foreach ($c in $cands) {
      if ($c -ieq $cur) { continue }
      $pick = [string]$c
      break
    }
  }
  if (-not $pick) { $pick = [string]$cands[0] }
  $src = Join-Path $WgDir $pick
  if (-not (Test-Path -LiteralPath $src)) { return $false }
  $dir = SlotDir $n
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  $txt = Read-FileText $src 2000
  Write-FileAtomic (Join-Path $dir 'profile.conf') $txt
  $s.wgFile = $pick
  $s.wgCandidates = [int]$cands.Count
  $s.identity = 'manual'
  Save-Slot $s
  return $true
}
function Use-Manual([int]$n) {
  if (-not $WgDir) { return $false }
  $lk = Lock-Slot $n 10000
  if (-not $lk) { return $false }
  try { return (Use-ManualLocked $n) } finally { $lk.Dispose() }
}
# v1.12: a pool of 24 that boots at once registered 24 devices back to back. Cloudflare starts
# answering 429 and the slot fails without a profile. Registrations are paced: at most
# WPOOL_REGISTER_PER_MIN per minute, shared by every process through a timestamp file, with the
# pool lock. Reused identities (an existing account.toml) cost nothing.
# v1.12: the pacing rule is a pure function, so the tests can check it without sleeping.
function Get-RegisterWait($stamps, [int]$perMin, [datetime]$now) {
  if ($perMin -lt 1) { return 0 }
  $recent = @()
  foreach ($x in @($stamps)) {
    if (-not $x) { continue }
    try { $t = [DateTime]::Parse([string]$x) } catch { continue }
    $age = ($now - $t).TotalSeconds
    if ($age -lt 60 -and $age -ge -5) { $recent += $t }
  }
  if ($recent.Count -lt $perMin) { return 0 }
  $first = @($recent | Sort-Object | Select-Object -First 1)[0]
  return [int][Math]::Ceiling(60 - ($now - $first).TotalSeconds)
}
function Wait-RegisterBudget {
  $perMin = EnvOrCfgInt 'WPOOL_REGISTER_PER_MIN' 8
  if ($perMin -lt 1) { $perMin = 1 }
  if ($perMin -gt 30) { $perMin = 30 }
  $file = Join-Path $poolDir 'register.stamps'
  for ($try = 0; $try -lt 60; $try++) {
    $wait = 0
    $lk = Lock-Pool 'register' 5000
    if (-not $lk) { Start-Sleep -Milliseconds 400; continue }
    try {
      $now = Get-Date
      $stamps = @()
      $raw = Read-FileText $file 1000
      if ($raw) { $stamps = @($raw -split "`r?`n" | Where-Object { $_.Trim() }) }
      $wait = Get-RegisterWait $stamps $perMin $now
      if ($wait -le 0) {
        $recent = @()
        foreach ($x in $stamps) {
          try { $t = [DateTime]::Parse([string]$x) } catch { continue }
          $age = ($now - $t).TotalSeconds
          if ($age -lt 60 -and $age -ge -5) { $recent += $t }
        }
        $out = @($recent | Sort-Object | ForEach-Object { $_.ToString('o') })
        $out += $now.ToString('o')
        Write-FileAtomic $file (($out -join "`r`n") + "`r`n")
        return $true
      }
    } finally { $lk.Dispose() }
    if ($wait -gt 0) { Start-Sleep -Seconds ([Math]::Min(15, [Math]::Max(1, $wait))) }
  }
  return $false
}
function New-WgcfIdentity([int]$n) {
  $bins = Ensure-Bins
  $dir = SlotDir $n
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  $acct = Join-Path $dir 'account.toml'
  $prof = Join-Path $dir 'profile.conf'
  Remove-Item -LiteralPath $acct -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $prof -Force -ErrorAction SilentlyContinue
  $name = 'warp-pool-' + (SlotName $n)
  $ok = $false
  # 4 tries with backoff: a 429 from the registration endpoint is transient, a single retry was not
  # enough when several slots asked at the same moment (v1.12).
  for ($i = 1; $i -le 4; $i++) {
    [void](Wait-RegisterBudget)
    $rc = Invoke-NativeQuiet -Exe $bins.wgcf -Argv @('register', '--accept-tos', '--config', $acct, '--name', $name, '--model', 'PC')
    if ($rc -eq 0 -and (Test-Path -LiteralPath $acct)) { $ok = $true; break }
    Start-Sleep -Seconds ([Math]::Min(20, 2 * $i))
  }
  if (-not $ok) { throw ('wgcf register failed for slot ' + $n) }
  $rc = Invoke-NativeQuiet -Exe $bins.wgcf -Argv @('generate', '--config', $acct, '--profile', $prof)
  if ($rc -ne 0 -or -not (Test-Path -LiteralPath $prof)) { throw ('wgcf generate failed for slot ' + $n) }
  if ((Get-Item -LiteralPath $prof).Length -lt 100) { throw ('wgcf profile is empty for slot ' + $n) }
  Write-Event 'identity' @{ slot = $n; kind = 'wgcf'; name = $name }
  return 'wgcf'
}
function Ensure-Identity([int]$n, [switch]$NewIdentity) {
  if (Use-Manual $n) { return 'manual' }
  $dir = SlotDir $n
  $prof = Join-Path $dir 'profile.conf'
  $acct = Join-Path $dir 'account.toml'
  if (-not $NewIdentity -and (Test-Path -LiteralPath $prof) -and (Get-Item -LiteralPath $prof).Length -gt 0) {
    if (Test-Path -LiteralPath $acct) { return 'wgcf' }
    return 'manual'
  }
  return (New-WgcfIdentity $n)
}
# CreateProcess with no inherited handles, no console (CREATE_NO_WINDOW) and, when the caller's job
# allows it, out of that job (CREATE_BREAKAWAY_FROM_JOB): a slot outlives whoever started it.
# Compiled only when a wireproxy is started, so claim/status/release stay fast.
function Ensure-Detached {
  if ('OpenInfinite.Detached' -as [type]) { return }
  Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
namespace OpenInfinite {
  public static class Detached {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct STARTUPINFO {
      public int cb; public string lpReserved; public string lpDesktop; public string lpTitle;
      public int dwX; public int dwY; public int dwXSize; public int dwYSize;
      public int dwXCountChars; public int dwYCountChars; public int dwFillAttribute; public int dwFlags;
      public short wShowWindow; public short cbReserved2; public IntPtr lpReserved2;
      public IntPtr hStdInput; public IntPtr hStdOutput; public IntPtr hStdError;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct PROCESS_INFORMATION { public IntPtr hProcess; public IntPtr hThread; public int dwProcessId; public int dwThreadId; }
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool CreateProcessW(string app, StringBuilder cmd, IntPtr pa, IntPtr ta, bool inherit,
      uint flags, IntPtr env, string cwd, ref STARTUPINFO si, out PROCESS_INFORMATION pi);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr h);
    public static int Start(string exe, string args, string cwd) {
      const uint CREATE_NO_WINDOW = 0x08000000, CREATE_NEW_PROCESS_GROUP = 0x00000200, CREATE_BREAKAWAY_FROM_JOB = 0x01000000;
      int err = 0;
      foreach (uint extra in new uint[] { CREATE_BREAKAWAY_FROM_JOB, 0 }) {
        STARTUPINFO si = new STARTUPINFO();
        si.cb = Marshal.SizeOf(typeof(STARTUPINFO));
        PROCESS_INFORMATION pi;
        StringBuilder cmd = new StringBuilder("\"" + exe + "\" " + args);
        if (CreateProcessW(exe, cmd, IntPtr.Zero, IntPtr.Zero, false, CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP | extra, IntPtr.Zero, cwd, ref si, out pi)) {
          CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
          return pi.dwProcessId;
        }
        err = Marshal.GetLastWin32Error();
      }
      throw new Win32Exception(err);
    }
  }
}
'@
}
function Start-SlotProcess([int]$n) {
  $bins = Ensure-Bins
  Ensure-Detached
  $dir = SlotDir $n
  $lk = Lock-Slot $n 15000
  if (-not $lk) { throw ('slot ' + $n + ' lock timeout while starting') }
  try {
    $run = Join-Path $dir 'run.conf'
    if (-not (Test-Path -LiteralPath $run)) { throw ('run.conf missing for slot ' + $n) }
    # Plan, up step 3: the port is pinned to the slot. A port already taken fails the slot instead of
    # starting a second wireproxy that cannot bind (and whose trace would measure someone else's proxy).
    $s0 = Get-Slot $n
    $port0 = [int]$s0.port
    if (-not (Test-SlotPortInRange $port0)) { $port0 = SlotPort $n }
    if (Test-Port $port0) {
      if (Test-SlotProcess $s0) { throw ('slot ' + $n + ' already has a running wireproxy on port ' + $port0) }
      throw ('port ' + $port0 + ' is in use by another program; slot ' + $n + ' not started')
    }
    # v1.0 used Start-Process -Redirect*, which inherits every handle of this PowerShell and its
    # console. A caller reading this script through a pipe (the dispatcher's '2>&1 | Out-Null')
    # then waited until the wireproxy exited -- i.e. forever -- and closing the launcher window that
    # booted the pool killed the slots on its console. -s keeps wireproxy silent, so no log is lost.
    foreach ($old in @('out.log', 'err.log')) { Remove-Item -LiteralPath (Join-Path $dir $old) -Force -ErrorAction SilentlyContinue }
    $newPid = 0
    try { $newPid = [OpenInfinite.Detached]::Start($bins.wireproxy, ('-s -c "' + $run + '"'), $dir) }
    catch { throw ('wireproxy did not start for slot ' + $n + ': ' + $_.Exception.Message) }
    $p = $null
    try { $p = Get-Process -Id $newPid -ErrorAction Stop } catch { }
    if (-not $p) { throw ('wireproxy exited at once for slot ' + $n) }
    $ticks = [long]0
    try { $ticks = $p.StartTime.Ticks } catch { }
    $s = Get-Slot $n
    if (-not (Test-SlotPortInRange ([int]$s.port))) { $s.port = SlotPort $n }
    $s.pid = [int]$p.Id
    $s.pidStart = [long]$ticks
    $s.conf = $run
    Save-Slot $s
    return $s
  } finally { $lk.Dispose() }
}
function Stop-SlotProcess([int]$n) {
  $lk = Lock-Slot $n 15000
  if (-not $lk) { return (Get-Slot $n) }
  try {
    $s = Get-Slot $n
    # Only processes registered by this slot (pid + start ticks) or whose command line
    # references this slot's run.conf may be stopped. A hung handshake is covered too.
    $procs = @(Get-SlotProcesses $s)
    foreach ($p in $procs) {
      try { Stop-Process -Id ([int]$p.Id) -Force -ErrorAction Stop }
      catch { Write-Event 'stop-error' @{ slot = $n; pid = [int]$p.Id; error = $_.Exception.Message } }
    }
    $alive = @()
    foreach ($p in $procs) {
      $exited = $false
      $end = (Get-Date).AddSeconds(5)
      while ((Get-Date) -lt $end) {
        try { if ($p.HasExited) { $exited = $true; break } } catch { $exited = $true; break }
        Start-Sleep -Milliseconds 100
      }
      if (-not $exited) { $alive += [int]$p.Id }
    }
    $s = Get-Slot $n
    if ($alive.Count -eq 0) {
      # Clear pid/pidStart only after every targeted process is confirmed gone. A failed
      # Stop-Process must not leave a live wireproxy orphaned from its slot record.
      $s.pid = 0
      $s.pidStart = [long]0
      $s.health = 'down'
    } else {
      # Keep the recorded identity so a later sweep can retry the stop.
      Write-Event 'stop-error' @{ slot = $n; pids = ($alive -join ','); error = 'processes still alive after stop' }
    }
    Save-Slot $s
    $end = (Get-Date).AddSeconds(2)
    while ((Get-Date) -lt $end -and (Test-Port ([int]$s.port))) { Start-Sleep -Milliseconds 100 }
    return $s
  } finally { $lk.Dispose() }
}
function Get-BurnedIps($s) {
  $seen = @{}
  $ips = @()
  if (-not $s) { return $ips }
  foreach ($b in @($s.burned)) {
    if (-not $b) { continue }
    $bip = [string](Get-CalField $b 'ip')
    if (-not $bip) { continue }
    # v1.14: each entry carries its own until (quota = WPOOL_QUOTA_TTL_HOURS, the rest =
    # WPOOL_BURNED_TTL_HOURS). Entries written before the reason field existed have no reason:
    # they are read as 'dead' and keep the long until they were saved with.
    $bu = [string](Get-CalField $b 'until')
    $expired = $false
    if ($bu) { try { if ([DateTime]::Parse($bu) -lt (Get-Date)) { $expired = $true } } catch { } }
    if ($expired) { continue }
    $k = UniqKey $bip
    if ($seen.ContainsKey($k)) { continue }
    $seen[$k] = $true
    $ips += $bip
  }
  return $ips
}
# One rule for "this exit is already burned for this slot": exact IP or the same /64 key
# (UniqKey follows WPOOL_DEDUPE_PREFIX; 64 is the default).
function Test-IpBurnedInSlot($s, [string]$ip) {
  if (-not $s -or -not $ip) { return $false }
  $key = UniqKey $ip
  $now = Get-Date
  foreach ($b in @($s.burned)) {
    if (-not $b) { continue }
    $bip = [string](Get-CalField $b 'ip')
    if (-not $bip) { continue }
    $bu = [string](Get-CalField $b 'until')
    if ($bu) { try { if ([DateTime]::Parse($bu) -lt $now) { continue } } catch { } }
    if ($bip -eq $ip) { return $true }
    if ((UniqKey $bip) -eq $key) { return $true }
    if ($DedupePrefix -eq 64 -and $key -like '*::/64' -and (Test-SamePrefix64 $bip $ip)) { return $true }
  }
  return $false
}
# ---- v1.14 quota calendar ---------------------------------------------------------------------
# Measures from rotation-history.jsonl how long the free quota took to reset after a hit:
# hit(P) = line with beforePrefix P and livedSec in [0, quickSec); lines with a non-empty cause
# count only for quota/watcher (lines written before cause existed count). reviveAt(P) = at -
# livedSec of the first later line on P with livedSec >= goodSec; sample = reviveAt - hitAt when
# positive. Pairs where P leaves twice with no afterPrefix P in between (Update-Uniqueness
# collision) and swap lines are dropped. Only the global TTL is used (WPOOL_QUOTA_TTL_HOURS=auto);
# per-prefix numbers are diagnostic. Measured 2026-12-16: 2066 lines, 45 samples, P10 999 s.
function Get-CalField($obj, [string]$name) {
  if ($null -eq $obj) { return $null }
  if ($obj -is [System.Collections.IDictionary]) {
    if ($obj.Contains($name)) { return $obj[$name] }
    return $null
  }
  if ($obj.PSObject.Properties[$name]) { return $obj.$name }
  return $null
}
function Get-HistoryLineCount {
  $hist = Join-Path $poolDir 'rotation-history.jsonl'
  if (-not (Test-Path -LiteralPath $hist)) { return 0 }
  try { return @(Read-LinesShared $hist 0 2000 | Where-Object { $_ -and $_.Trim() }).Count } catch { return 0 }
}
function Get-SortedP10($sorted) {
  $arr = @($sorted)
  $n = $arr.Count
  if ($n -le 0) { return -1.0 }
  $idx = [int][Math]::Floor(0.10 * ($n - 1))
  if ($idx -lt 0) { $idx = 0 }
  if ($idx -ge $n) { $idx = $n - 1 }
  return [double]$arr[$idx]
}
function Get-CalStats($samples) {
  $arr = @($samples | Sort-Object)
  $n = $arr.Count
  if ($n -le 0) { return @{ samples = 0; p10Sec = -1.0; medianSec = -1.0; minSec = -1.0; maxSec = -1.0 } }
  $med = [double]$arr[[int][Math]::Floor($n / 2)]
  $p10 = Get-SortedP10 $arr
  return @{ samples = $n; p10Sec = [double]$p10; medianSec = $med; minSec = [double]$arr[0]; maxSec = [double]$arr[$n - 1] }
}
function Update-QuotaCalendar([int]$MinGlobalSamples = 8) {
  Ensure-Dirs
  if ($MinGlobalSamples -lt 1) { $MinGlobalSamples = 8 }
  $hist = Join-Path $poolDir 'rotation-history.jsonl'
  $states = @{}
  $globalSamples = New-Object System.Collections.ArrayList
  $rows = @()
  $historyLines = 0
  if (Test-Path -LiteralPath $hist) {
    try { $raw = @(Read-LinesShared $hist 0 3000 | Where-Object { $_ -and $_.Trim() }) } catch { $raw = @() }
    $historyLines = $raw.Count
    foreach ($ln in $raw) { try { $r = $ln | ConvertFrom-Json } catch { continue }; if ($r) { $rows += $r } }
  }
  $quick = 120
  if ($null -ne $FamQuickSec) { $quick = [int]$FamQuickSec }
  $good = 300
  if ($null -ne $FamGoodSec) { $good = [int]$FamGoodSec }
  foreach ($r in $rows) {
    if ($r.PSObject.Properties['swap']) { continue }
    if (-not $r.PSObject.Properties['at'] -or -not $r.at) { continue }
    $at = $null
    try { $at = ([DateTime]::Parse([string]$r.at)).ToUniversalTime() } catch { continue }
    $lived = -1
    if ($r.PSObject.Properties['livedSec'] -and $null -ne $r.livedSec) { try { $lived = [int]$r.livedSec } catch { $lived = -1 } }
    $bp = ''
    if ($r.PSObject.Properties['beforePrefix']) { $bp = [string]$r.beforePrefix }
    $ap = ''
    if ($r.PSObject.Properties['afterPrefix']) { $ap = [string]$r.afterPrefix }
    if ($bp) {
      if (-not $states.ContainsKey($bp)) {
        $states[$bp] = @{ had = $false; entry = $false; pend = $null; samples = (New-Object System.Collections.ArrayList); hits = 0; lastHit = $null; lastRevive = $null }
      }
      $st = $states[$bp]
      $collision = ($st.had -and -not $st.entry)
      $cause = ''
      if ($r.PSObject.Properties['cause'] -and $r.cause) { $cause = [string]$r.cause }
      $isHit = ($lived -ge 0 -and $lived -lt $quick -and ($cause -eq '' -or $cause -eq 'quota' -or $cause -eq 'watcher'))
      if ($isHit) {
        $st.hits++
        $st.lastHit = $at
        $st.pend = $at
      }
      if ($lived -ge $good) {
        $reviveAt = $at.AddSeconds(-$lived)
        $st.lastRevive = $reviveAt
        if ($null -ne $st.pend) {
          if (-not $collision) {
            $delta = ($reviveAt - $st.pend).TotalSeconds
            if ($delta -gt 0) {
              [void]$st.samples.Add([double]$delta)
              [void]$globalSamples.Add([double]$delta)
            }
          }
          $st.pend = $null
        }
      } elseif ($collision -and $null -ne $st.pend) {
        $st.pend = $null
      }
      $st.had = $true
      $st.entry = $false
    }
    if ($ap) {
      if (-not $states.ContainsKey($ap)) {
        $states[$ap] = @{ had = $false; entry = $false; pend = $null; samples = (New-Object System.Collections.ArrayList); hits = 0; lastHit = $null; lastRevive = $null }
      }
      $states[$ap].entry = $true
    }
  }
  $gst = Get-CalStats $globalSamples
  $allHits = 0
  $prefixes = [ordered]@{}
  foreach ($k in @($states.Keys | Sort-Object)) {
    $st = $states[$k]
    $allHits += [int]$st.hits
    $ps = Get-CalStats $st.samples
    if ([int]$ps.samples -le 0 -and [int]$st.hits -le 0 -and $null -eq $st.lastRevive) { continue }
    $censored = [Math]::Max(0, [int]$st.hits - [int]$ps.samples)
    $prefixes[$k] = [ordered]@{
      samples = [int]$ps.samples; hits = [int]$st.hits; censored = [int]$censored;
      p10Sec = $(if ([int]$ps.samples -gt 0) { [double]$ps.p10Sec } else { -1 });
      medianSec = $(if ([int]$ps.samples -gt 0) { [double]$ps.medianSec } else { -1 });
      minSec = $(if ([int]$ps.samples -gt 0) { [double]$ps.minSec } else { -1 });
      maxSec = $(if ([int]$ps.samples -gt 0) { [double]$ps.maxSec } else { -1 });
      lastHitAt = $(if ($st.lastHit) { $st.lastHit.ToString('o') } else { '' });
      lastReviveAt = $(if ($st.lastRevive) { $st.lastRevive.ToString('o') } else { '' })
    }
  }
  $globalTtl = -1
  if ([int]$gst.samples -ge $MinGlobalSamples -and [double]$gst.medianSec -ge 0) {
    # v1.14: the pool does not probe the quota before handing the IP to the window, so a /64
    # still limited reaches the chat; the learned TTL follows the median reset, not the P10.
    $globalTtl = [int][Math]::Round([double]$gst.medianSec / 3600.0)
    if ($globalTtl -lt 1) { $globalTtl = 1 }
    $cap = [int]$BurnedTtlHours
    if ($cap -le 0) { $cap = 24 }
    if ($globalTtl -gt $cap) { $globalTtl = $cap }
  }
  $globalCensored = [Math]::Max(0, $allHits - [int]$gst.samples)
  $cal = [ordered]@{
    version = 1
    generatedAt = (Get-Date).ToString('o')
    historyLines = [int]$historyLines
    quickSec = [int]$quick
    goodSec = [int]$good
    global = [ordered]@{
      samples = [int]$gst.samples; hits = [int]$allHits; censored = [int]$globalCensored;
      p10Sec = $(if ([int]$gst.samples -gt 0) { [double]$gst.p10Sec } else { -1 });
      medianSec = $(if ([int]$gst.samples -gt 0) { [double]$gst.medianSec } else { -1 });
      minSec = $(if ([int]$gst.samples -gt 0) { [double]$gst.minSec } else { -1 });
      maxSec = $(if ([int]$gst.samples -gt 0) { [double]$gst.maxSec } else { -1 });
      ttlHours = [int]$globalTtl
    }
    prefixes = $prefixes
  }
  Write-Json $quotaCalFile $cal
  $script:quotaCal = $cal
  return $cal
}
function Get-QuotaCalendar([switch]$Refresh) {
  $lines = Get-HistoryLineCount
  if (-not $Refresh) {
    if (-not (Test-Path -LiteralPath $quotaCalFile)) { return (Update-QuotaCalendar 8) }
    if ($null -ne $script:quotaCal -and [Math]::Abs($lines - [int]$script:quotaCal.historyLines) -lt 50) { return $script:quotaCal }
    $stored = Read-Json $quotaCalFile
    if ($stored -and $stored.PSObject.Properties['historyLines'] -and [Math]::Abs($lines - [int]$stored.historyLines) -lt 50) {
      $script:quotaCal = $stored
      return $stored
    }
  }
  return (Update-QuotaCalendar 8)
}
function Get-QuotaTtlHours {
  if (-not $QuotaTtlAuto) { return [int]$QuotaTtlHours }
  $cap = [int]$BurnedTtlHours
  if ($cap -le 0) { $cap = 24 }
  try {
    $cal = Get-QuotaCalendar
    $g = Get-CalField $cal 'global'
    if ($g -and [int](Get-CalField $g 'samples') -ge 8 -and [int](Get-CalField $g 'ttlHours') -ge 1) {
      $h = [int](Get-CalField $g 'ttlHours')
      if ($h -lt 1) { $h = 1 }
      if ($h -gt $cap) { $h = $cap }
      if ($h -gt 168) { $h = 168 }
      return $h
    }
  } catch { }
  return [int]$QuotaTtlHours
}
# ---- v1.15/v1.16 pool diagnostics -----------------------------------------------------------
# Diagnostic only: available = distinct up /64s that are not in any slot's live burned[] (same
# IP or same /64) and not in a burned family. nextFreeAt = earliest live quota until across
# every slot's burned[]. exhausted is always false here: the pool never concludes exhaustion
# from cumulative burned history; Test-RotateDry is the empirical rotation gate.
function Test-PoolExhausted {
  $slots = @(Get-AllSlots)
  $now = (Get-Date).ToUniversalTime()
  $burnedIps = @()
  foreach ($s in $slots) {
    foreach ($bip in @(Get-BurnedIps $s)) { if ($bip) { $burnedIps += [string]$bip } }
  }
  $available = 0
  $seen = @{}
  foreach ($s in $slots) {
    $ip = [string]$s.ip
    if ([string]$s.health -ne 'up' -or -not $ip) { continue }
    $pref = Get-Prefix64 $ip
    if (-not $pref) { $pref = $ip }
    if ($seen.ContainsKey($pref)) { continue }
    $seen[$pref] = $true
    $burned = $false
    foreach ($bip in $burnedIps) {
      if ($bip -eq $ip -or (Test-SamePrefix64 $ip $bip)) { $burned = $true; break }
    }
    if ($burned) { continue }
    if (Test-FamilyBad $ip) { continue }
    $available++
  }
  $nextDt = $null
  foreach ($s in $slots) {
    foreach ($b in @($s.burned)) {
      if (-not $b) { continue }
      $bip = [string](Get-CalField $b 'ip')
      if (-not $bip) { continue }
      if ([string](Get-CalField $b 'reason') -ne 'quota') { continue }
      $bu = [string](Get-CalField $b 'until')
      if (-not $bu) { continue }
      $ud = $null
      try { $ud = ([DateTime]::Parse($bu)).ToUniversalTime() } catch { continue }
      if ($ud -le $now) { continue }
      if ($null -eq $nextDt -or $ud -lt $nextDt) { $nextDt = $ud }
    }
  }
  $nextFreeAt = ''
  if ($null -ne $nextDt) { $nextFreeAt = $nextDt.ToString('o') }
  return @{ exhausted = $false; available64 = [int]$available; nextFreeAt = [string]$nextFreeAt; why = '' }
}
# ---- v1.15/v1.16 empirical rotation gate -----------------------------------------------------
# Reads rotation-history.jsonl (shared read, whole file) inside the window. Only quota/watcher
# attempts count; legacy lines without 'reason' and empty reason count as quota/watcher, other
# reasons and malformed lines are ignored. A line is fresh only when ok=true, before and after
# are valid IPv6 /64s that differ, declared prefixes (when present) match, the after family is
# not burned and the after IP is not in the target slot's live burned[] (swap lines target the
# 'swap' slot). Tie: with fewer than MinTries lines in the window the gate is not dry.
function Test-RotateDry {
  param([int]$WindowMin = 0, [int]$MinTries = 0)
  $w = $WindowMin
  if ($w -le 0) { $w = [int]$RotateDryMin }
  $mt = $MinTries
  if ($mt -le 0) { $mt = [int]$RotateDryTries }
  $hist = Join-Path $poolDir 'rotation-history.jsonl'
  $lines = @()
  try { $lines = @(Read-LinesShared $hist 0 2000) } catch { $lines = @() }
  $now = (Get-Date).ToUniversalTime()
  $from = $now.AddMinutes(-1 * $w)
  $kept = @()
  foreach ($ln in $lines) {
    if (-not $ln -or -not $ln.Trim()) { continue }
    $e = $null
    try { $e = $ln | ConvertFrom-Json } catch { $e = $null }
    if (-not $e) { continue }
    if (-not $e.PSObject.Properties['at']) { continue }
    $rs = ''
    if ($e.PSObject.Properties['reason']) { $rs = [string]$e.reason }
    if ($rs -and $rs -ine 'quota' -and $rs -ine 'watcher') { continue }
    $dt = $null
    try { $dt = ([DateTime]::Parse([string]$e.at)).ToUniversalTime() } catch { $dt = $null }
    if ($null -eq $dt -or $dt -lt $from -or $dt -gt $now) { continue }
    $kept += ,$e
  }
  $slotCache = @{}
  $fresh = 0
  $lastN = @()
  if ($kept.Count -gt 0) { $lastN = @($kept | Select-Object -Last $mt) }
  foreach ($e in $lastN) {
    if (-not $e.PSObject.Properties['ok']) { continue }
    $okv = $false
    try { $okv = [bool]$e.ok } catch { $okv = $false }
    if (-not $okv) { continue }
    $before = ''
    $after = ''
    if ($e.PSObject.Properties['before']) { $before = [string]$e.before }
    if ($e.PSObject.Properties['after']) { $after = [string]$e.after }
    if (-not $before -or -not $after) { continue }
    $bp = Get-Prefix64 $before
    $ap = Get-Prefix64 $after
    if (-not $bp -or -not $ap) { continue }
    if ($e.PSObject.Properties['beforePrefix'] -and [string]$e.beforePrefix -and ([string]$e.beforePrefix -ne $bp)) { continue }
    if ($e.PSObject.Properties['afterPrefix'] -and [string]$e.afterPrefix -and ([string]$e.afterPrefix -ne $ap)) { continue }
    if ($ap -eq $bp) { continue }
    if (Test-FamilyBad $after) { continue }
    $targetSlot = 0
    if ($e.PSObject.Properties['swap'] -and [string]$e.swap) {
      try { $targetSlot = [int]$e.swap } catch { $targetSlot = 0 }
    }
    if ($targetSlot -le 0 -and $e.PSObject.Properties['slot']) {
      try { $targetSlot = [int]$e.slot } catch { $targetSlot = 0 }
    }
    if ($targetSlot -gt 0) {
      $ts = $null
      if ($slotCache.ContainsKey($targetSlot)) { $ts = $slotCache[$targetSlot] }
      else {
        $ts = Get-Slot $targetSlot
        $slotCache[$targetSlot] = $ts
      }
      if ($ts -and (Test-IpBurnedInSlot $ts $after)) { continue }
    }
    $fresh++
  }
  $dry = [bool]($kept.Count -ge $mt -and $fresh -eq 0)
  return @{ dry = [bool]$dry; tries = [int]$kept.Count; fresh = [int]$fresh; windowMin = [int]$w }
}
# $avoid = IPs that do not count as a new exit (the previous IP plus the slot's live burned[]).
function Wait-SlotHealthy([int]$n, [int]$seconds, [string[]]$avoid = @(), [switch]$AvoidBadFamily, [string[]]$AvoidFamilies = @()) {
  $end = (Get-Date).AddSeconds($seconds)
  $last = $null
  $refused = 0
  $avoidKeys = @($avoid | Where-Object { $_ } | ForEach-Object { UniqKey ([string]$_) })
  while ((Get-Date) -lt $end) {
    $s = Get-Slot $n
    if (-not (Test-SlotProcess $s)) { return @{ ok = $false; reason = 'process dead'; trace = $null } }
    $m = Measure-Slot $s 8
    if ($m.ok) {
      $ip = [string]$m.trace.ip
      $isOld = ($avoidKeys.Count -gt 0 -and $avoidKeys -contains (UniqKey $ip))
      $isBad = ($AvoidBadFamily -and (Test-FamilyBad $ip))
      # v1.4: a family another slot already uses (family dedupe) counts as taken.
      $isTaken = (@($AvoidFamilies | Where-Object { $_ }).Count -gt 0 -and $AvoidFamilies -contains (DedupeKey $ip))
      if (-not $isOld -and -not $isBad -and -not $isTaken) { return $m }
      $last = $m
      # The exit of a live tunnel rarely changes within seconds: two refusals in a row are enough,
      # the caller moves on to the next endpoint or identity instead of waiting out the timeout.
      $refused++
      if ($refused -ge 2) {
        if ($isBad) { Write-Event 'exit-refused' @{ slot = $n; ip = $ip; family = (Get-Family $ip); endpoint = [string]$s.endpoint } }
        return @{ ok = $false; reason = $(if ($isBad) { 'burned family' } elseif ($isTaken) { 'family taken' } else { 'same ip' }); trace = $m.trace }
      }
    }
    Start-Sleep -Milliseconds 1000
  }
  if ($last) { return @{ ok = $false; reason = 'same ip'; trace = $last.trace } }
  return @{ ok = $false; reason = 'no trace'; trace = $null }
}
function Start-Slot([int]$n, [switch]$NewIdentity, [string]$PrevIp = '', [int]$WaitSec = 25, [switch]$AvoidBurned, [switch]$NextEndpoint, [switch]$AvoidBadFamily, [string[]]$AvoidFamilies = @()) {
  $identity = ''
  $avoid = @()
  $started = $null
  # The slot files, identity and process start happen under the slot lock; the health wait
  # (network probes) runs without it and the result is revalidated under the lock before saving.
  $lk = Lock-Slot $n 30000
  if (-not $lk) { return @{ ok = $false; reason = 'slot lock timeout'; slot = $n; ip = '' } }
  try {
    $s = Get-Slot $n
    if (-not (Test-SlotPortInRange ([int]$s.port))) { $s.port = SlotPort $n }
    # One wireproxy per slot: any process still serving this slot is stopped first, so a restart,
    # a reconnect or a new identity never races a second wireproxy for the same port.
    if (Test-SlotProcess $s) { Stop-SlotProcess $n | Out-Null; $s = Get-Slot $n }
    if ($PrevIp) { $avoid += $PrevIp }
    if ($AvoidBurned) { $avoid += @(Get-BurnedIps $s) }
    try {
      $identity = Ensure-Identity $n -NewIdentity:$NewIdentity
      $run = Write-RunConf $n -NextEndpoint:$NextEndpoint
      $s = Get-Slot $n
      $s.identity = $identity
      $s.conf = $run
      Save-Slot $s
      $started = Start-SlotProcess $n
    } catch {
      Write-Event 'slot-error' @{ slot = $n; error = $_.Exception.Message }
      return @{ ok = $false; reason = $_.Exception.Message; slot = $n; ip = '' }
    }
  } finally { $lk.Dispose() }
  $m = Wait-SlotHealthy $n $WaitSec $avoid -AvoidBadFamily:$AvoidBadFamily -AvoidFamilies $AvoidFamilies
  if (-not $m.ok) {
    Stop-SlotProcess $n | Out-Null
    return @{ ok = $false; reason = $m.reason; slot = $n; ip = '' }
  }
  $newIp = [string]$m.trace.ip
  $lk = Lock-Slot $n 5000
  if (-not $lk) { return @{ ok = $false; reason = 'slot lock timeout after start'; slot = $n; ip = '' } }
  try {
    $cur = Get-Slot $n
    if ($started -and ([int]$cur.pid -ne [int]$started.pid -or [long]$cur.pidStart -ne [long]$started.pidStart)) {
      return @{ ok = $false; reason = 'slot changed during start'; slot = $n; ip = '' }
    }
    $cur.ip = $newIp
    $cur.colo = [string]$m.trace.colo
    $cur.warp = [string]$m.trace.warp
    $cur.health = 'up'
    $cur.verifiedAt = (Get-Date).ToString('o')
    Save-Slot $cur
    Write-Event 'slot-up' @{ slot = $n; port = [int]$cur.port; ip = $cur.ip; colo = $cur.colo; identity = $identity }
    return @{ ok = $true; reason = ''; slot = $n; ip = $cur.ip; port = [int]$cur.port; trace = $m.trace }
  } finally { $lk.Dispose() }
}
function Add-Burned($s, [string]$ip, [string]$reason = 'dead') {
  if (-not $s -or -not $ip) { return }
  if (@('quota', 'dead', 'used', 'swap') -notcontains $reason) { $reason = 'dead' }
  $hours = $BurnedTtlHours
  if ($hours -le 0) { $hours = 24 }
  # v1.14: a quota hit is a time limit that resets, so it gets its own short TTL
  # (WPOOL_QUOTA_TTL_HOURS, default 6 h); dead/used/swap keep WPOOL_BURNED_TTL_HOURS (72 h).
  if ($reason -eq 'quota') {
    $hours = Get-QuotaTtlHours
    if ($hours -lt 1) { $hours = 1 }
    if ($hours -gt 168) { $hours = 168 }
    if ([int]$BurnedTtlHours -gt 0 -and $hours -gt [int]$BurnedTtlHours) { $hours = [int]$BurnedTtlHours }
  }
  $nowB = Get-Date
  $untilDt = $nowB.AddHours($hours)
  $until = $untilDt.ToString('o')
  # One entry per UniqKey: expired entries are dropped, duplicates collapse to the earliest
  # until, and an existing entry keeps its until unless the new one is earlier (a quota hit
  # shortens the TTL; a later until never extends what was already recorded).
  $key = UniqKey $ip
  $out = @()
  $idx = @{}
  foreach ($b in @($s.burned)) {
    if (-not $b) { continue }
    $bip = [string](Get-CalField $b 'ip')
    if (-not $bip) { continue }
    $bu = [string](Get-CalField $b 'until')
    $expired = $false
    if ($bu) { try { if ([DateTime]::Parse($bu) -lt $nowB) { $expired = $true } } catch { } }
    if ($expired) { continue }
    $br = [string](Get-CalField $b 'reason')
    if (-not $br) { $br = 'dead' }
    $bat = [string](Get-CalField $b 'at')
    $entry = [ordered]@{ ip = $bip; at = $bat; until = $bu; reason = $br }
    $bk = UniqKey $bip
    if ($idx.ContainsKey($bk)) {
      $old = $out[[int]$idx[$bk]]
      $oldU = $null; $newU = $null
      try { if ($old.until) { $oldU = [DateTime]::Parse([string]$old.until) } } catch { }
      try { if ($bu) { $newU = [DateTime]::Parse($bu) } } catch { }
      if ($null -ne $newU -and ($null -eq $oldU -or $newU -lt $oldU)) { $out[[int]$idx[$bk]] = $entry }
      continue
    }
    $idx[$bk] = $out.Count
    $out += $entry
  }
  if ($idx.ContainsKey($key)) {
    $i = [int]$idx[$key]
    $oldU = $null
    try { if ($out[$i].until) { $oldU = [DateTime]::Parse([string]$out[$i].until) } } catch { }
    if ($null -eq $oldU -or $untilDt -lt $oldU) {
      $out[$i]['until'] = $until
      $out[$i]['reason'] = $reason
    }
  } else {
    $out += [ordered]@{ ip = $ip; at = $nowB.ToString('o'); until = $until; reason = $reason }
  }
  $s.burned = $out
}
# v1.10: an exit a window already used goes into the slot's burned[] when the window lets go of it
# (release, reap). The next window then gets a fresh exit: claim puts that slot last, the boot
# check below does not count it as fresh, and the daemon rotates it in the background.
function Add-UsedExit($s) {
  if ($s -and $s.ip) { Add-Burned $s ([string]$s.ip) 'used' }
}
# v1.10: a slot a window just claimed is "fresh" when its exit answers, is not in a burned family
# and is not in its own burned[] (no window used it since its last rotation). Measured 02/12: every
# window forced a rotation on its fresh slot at start; it took 5 to 60 s and once moved a slot from
# a good family (3cd::61) into a burned one (243c::39c) after the rotation ran out of tries.
function Test-SlotFresh([int]$n) {
  $s = Get-Slot $n
  if ($s.health -ne 'up' -or -not $s.ip) { return $false }
  if (-not (Test-SlotProcess $s)) { return $false }
  $m = Measure-Slot $s 8
  if (-not $m.ok -or -not $m.trace -or -not $m.trace.ip) { return $false }
  $ip = [string]$m.trace.ip
  $lk = Lock-Slot $n 5000
  if (-not $lk) { return $false }
  try {
    $cur = Get-Slot $n
    if ([string]$cur.health -ne 'up' -or [int]$cur.pid -ne [int]$s.pid -or [long]$cur.pidStart -ne [long]$s.pidStart) { return $false }
    if ($ip -ne [string]$cur.ip) {
      $cur.ip = $ip
      $cur.colo = [string]$m.trace.colo
      $cur.warp = [string]$m.trace.warp
      $cur.verifiedAt = (Get-Date).ToString('o')
      Save-Slot $cur
      Refresh-ClaimIp $n
    }
    if ($ip -notlike '*:*') { return $false }
    if (Test-FamilyBad $ip) { return $false }
    # v1.11: with WPOOL_DEDUPE_PREFIX=64 (default) an exit that only changes the interface id inside
    # a /64 a window already used is not fresh either - the quota follows the /64, not the address.
    if (Test-IpBurnedInSlot $cur $ip) { return $false }
    return $true
  } finally { $lk.Dispose() }
}
function Rotate-Slot([int]$n, [switch]$ForceIdentity, [int]$MaxIdentity = 2, [int]$WaitSec = 20, [string[]]$AvoidFamilies = @(), [string]$BurnReason = 'dead') {
  $lk = Lock-Slot $n 15000
  if (-not $lk) { return @{ ok = $false; slot = $n; before = ''; after = ''; same64 = 0; reason = 'slot lock timeout' } }
  try {
    return (Rotate-SlotLocked $n -ForceIdentity:$ForceIdentity -MaxIdentity $MaxIdentity -WaitSec $WaitSec -AvoidFamilies $AvoidFamilies -BurnReason $BurnReason)
  } finally { $lk.Dispose() }
}
# Caller holds the slot lock. The old exit is burned and ipSince moves only when a valid new exit
# was reached; a failed rotation leaves the slot serving its old exit with its original ipSince.
function Rotate-SlotLocked([int]$n, [switch]$ForceIdentity, [int]$MaxIdentity = 2, [int]$WaitSec = 20, [string[]]$AvoidFamilies = @(), [string]$BurnReason = 'dead') {
  $s = Get-Slot $n
  $oldIp = [string]$s.ip
  # How long the old exit served, measured before the rotation itself takes any time.
  $lived = -1
  if ($s.PSObject.Properties['ipSince'] -and $s.ipSince) { try { $lived = [int]((Get-Date) - [DateTime]::Parse([string]$s.ipSince)).TotalSeconds } catch { } }
  # The free limit came back (launcher WHY = quota/watcher): remember how the old exit's family did.
  if ($oldIp -and $lived -ge 0 -and @('quota', 'watcher') -contains $Reason.ToLowerInvariant()) {
    if ($lived -lt $FamQuickSec) { Add-FamilyOutcome $oldIp 'quick' }
    elseif ($lived -ge $FamGoodSec) { Add-FamilyOutcome $oldIp 'good' }
  }
  $manual = Use-ManualLocked $n
  $success = $false
  $lastIp = $oldIp
  $oldPrefix = Get-Prefix64 $oldIp
  $same64 = 0
  # v1.11: a reconnect that lands in the same /64 is not a new exit. Measured 2026-12-15: exits
  # never seen before died within 60 s in 0.7% of the cases, exits already used in 14%. Before this
  # check the pool accepted a new interface id inside the old /64 as a rotation (9 of 102 rotations
  # that day) and never escalated to a new identity, so the chat came back to the same quota bucket.
  # Start-Slot stops the old wireproxy on every attempt.
  if (-not $ForceIdentity) {
    for ($i = 1; $i -le 4; $i++) {
      $r = Start-Slot $n -PrevIp $oldIp -WaitSec $WaitSec -AvoidBurned -AvoidBadFamily -NextEndpoint:($i -ge 2) -AvoidFamilies $AvoidFamilies
      if (-not $r.ok) {
        # 'same ip' is the Wait-SlotHealthy refusal for an exit the avoid list already had; with
        # WPOOL_DEDUPE_PREFIX=64 that list is keyed by /64, so it is the same /64 again.
        if ($r.reason -eq 'same ip' -and $oldPrefix) { $same64++ }
        continue
      }
      if ($oldPrefix -and (Test-SamePrefix64 ([string]$r.ip) $oldIp)) {
        $same64++
        Write-Event 'same64-refused' @{ slot = $n; ip = [string]$r.ip; prefix = $oldPrefix; attempt = $i }
        continue
      }
      $lastIp = [string]$r.ip
      $success = $true
      break
    }
  }
  if (-not $success -and -not $manual) {
    for ($i = 1; $i -le $MaxIdentity; $i++) {
      $r = Start-Slot $n -NewIdentity -PrevIp $oldIp -WaitSec 25 -AvoidBurned -AvoidBadFamily -NextEndpoint -AvoidFamilies $AvoidFamilies
      if (-not $r.ok) { continue }
      if ($oldPrefix -and (Test-SamePrefix64 ([string]$r.ip) $oldIp)) {
        $same64++
        Write-Event 'same64-refused' @{ slot = $n; ip = [string]$r.ip; prefix = $oldPrefix; identity = $i }
        continue
      }
      $lastIp = [string]$r.ip
      $success = $true
      break
    }
  }
  if (-not $success -and $manual) {
    $mcands = @(Get-WgCandidates $n)
    $ms = Get-Slot $n
    $curWg = [string]$ms.wgFile
    if ($mcands.Count -gt 1) {
      $tried = 0
      foreach ($cand in $mcands) {
        if ([string]$cand -ieq $curWg) { continue }
        $tried++
        $src = Join-Path $WgDir ([string]$cand)
        $dir = SlotDir $n
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        $candTxt = Read-FileText $src 2000
        if ($null -eq $candTxt) { continue }
        Write-FileAtomic (Join-Path $dir 'profile.conf') $candTxt
        $ms = Get-Slot $n
        $ms.wgFile = [string]$cand
        $ms.wgCandidates = [int]$mcands.Count
        $ms.identity = 'manual'
        Save-Slot $ms
        $r = Start-Slot $n -PrevIp $oldIp -WaitSec 20 -AvoidBurned -AvoidBadFamily -NextEndpoint -AvoidFamilies $AvoidFamilies
        if (-not $r.ok) { continue }
        if (Test-SamePrefix64 ([string]$r.ip) $oldIp) {
          $same64++
          Write-Event 'same64-refused' @{ slot = $n; ip = [string]$r.ip; prefix = $oldPrefix; candidate = [string]$cand }
          continue
        }
        $lastIp = [string]$r.ip
        $success = $true
        break
      }
      if (-not $success -and $tried -gt 0) {
        $ms = Get-Slot $n
        $ms.wgFile = $curWg
        $ms.wgCandidates = [int]$mcands.Count
        Save-Slot $ms
        if ($curWg) {
          $oldSrc = Join-Path $WgDir $curWg
          if (Test-Path -LiteralPath $oldSrc) {
            $oldTxt = Read-FileText $oldSrc 2000
            if ($null -ne $oldTxt) {
              $dir = SlotDir $n
              if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
              Write-FileAtomic (Join-Path $dir 'profile.conf') $oldTxt
            }
          }
        }
      }
    }
  }
  if (-not $success) {
    # Keep the slot serving even when no new IP was found: a stale exit beats a dead port.
    $r = Start-Slot $n -WaitSec 25
    if ($r.ok) { $lastIp = [string]$r.ip }
  }
  $newOk = [bool]($success -and $lastIp -and $lastIp -like '*:*' -and (-not $oldIp -or $lastIp -ne $oldIp))
  $s = Get-Slot $n
  $s.rotations = [int]$s.rotations + 1
  $nowIso = (Get-Date).ToString('o')
  if ($newOk) {
    $burnKind = $(if ($BurnReason -ieq 'quota') { 'quota' } else { 'dead' })
    if ($oldIp) { Add-Burned $s $oldIp $burnKind }
    if ($s.PSObject.Properties['ipSince']) { $s.ipSince = $nowIso }
    else { $s | Add-Member -NotePropertyName ipSince -NotePropertyValue $nowIso }
    $s.ip = $lastIp
    $s.health = 'up'
  } else {
    # A failed rotation leaves the slot's recorded exit and ipSince as they were.
    if ($oldIp) { $s.ip = $oldIp }
    if ([int]$s.pid -gt 0) { $s.health = 'degraded' }
  }
  # One line per rotation: the /64 of both exits, how long the old exit lasted, why the launcher
  # rotated (v1.11: cause/source/matched/streak) and how many attempts came back in the same /64.
  # 'stats' and 'diagnose' read it to tell an IP-based limit from a time-based one.
  $ownerName = ''
  if ($s.owner -and $s.owner.instance) { $ownerName = [string]$s.owner.instance }
  $causeUsed = $Cause
  if (-not $causeUsed) { $causeUsed = $Reason }
  try {
    $line = ConvertTo-Json -Compress -InputObject ([ordered]@{
      at = $nowIso; slot = $n; owner = $ownerName; ok = [bool]$newOk;
      before = $oldIp; beforePrefix = (Get-Prefix64 $oldIp); after = $lastIp; afterPrefix = (Get-Prefix64 $lastIp);
      livedSec = $lived; endpoint = [string]$s.endpoint; reason = $Reason;
      cause = $causeUsed; source = $Source; matched = $Matched; streak = [int]$Streak;
      same64 = [int]$same64; dedupePrefix = [int]$DedupePrefix;
      beforeFamily = (Get-Family $oldIp); afterFamily = (Get-Family $lastIp) })
    Write-HistoryLine $line
  } catch { }
  if ($newOk) {
    Write-Event 'rotate' @{ slot = $n; before = $oldIp; after = $lastIp; cause = $causeUsed; source = $Source; same64 = [int]$same64 }
  } else {
    Write-Event 'rotate-failed' @{ slot = $n; before = $oldIp; after = $lastIp; cause = $causeUsed; source = $Source; same64 = [int]$same64 }
  }
  Save-Slot $s
  Refresh-ClaimIp $n
  return @{ ok = $newOk; slot = $n; before = $oldIp; after = $lastIp; same64 = [int]$same64 }
}

function Invoke-Up {
  Ensure-Dirs
  if ($Count -lt 1) { Write-Host 'up requires Count >= 1'; return 1 }
  if ($PortBase -le 0 -or (($PortBase + $Count) -gt 65535)) { Write-Host 'bad PortBase/Count'; return 1 }
  # Two 'up' runs at once (launcher boot + INICIAR.bat pool up, two windows) used to start two wireproxies per
  # slot and register identities over each other. The second one now waits and then finds the
  # slots already up, which is fast.
  $upLock = Lock-Pool 'up' 600000
  if (-not $upLock) { Write-Host 'another up is still running after 10 minutes'; return 4 }
  try { return (Invoke-UpLocked) } finally { $upLock.Dispose() }
}
function Write-UpProgress([int]$done, [int]$total, [string]$what) {
  try { Write-Json (Join-Path $poolDir 'up-progress.json') ([ordered]@{ done = $done; total = $total; what = $what; at = (Get-Date).ToString('o') }) } catch { }
}
# A slot past the configured count that a live window or dispatcher still uses (it was added by
# 'grow') keeps the count up to it, so 'up' never retires a tunnel in use.
function Get-EffectiveCount([int]$configured) {
  $eff = $configured
  foreach ($s in @(Get-AllSlots)) {
    if ([int]$s.slot -le $eff) { continue }
    if ((Test-OwnerAlive $s.owner) -eq $true) { $eff = [int]$s.slot }
  }
  return $eff
}
# v1.12: the per-slot start, lifted out of 'up' so the boot can run slots in parallel child
# processes ('-Action start -Slot n'). Everything it touches is that slot's own files, under the
# slot lock, so two children never collide.
function Start-SlotFull([int]$n) {
  if ($WgDir) {
    $dup = Get-WgDuplicate $n
    if ($dup) {
      Write-Event 'wg-duplicate' @{ slot = [int]$dup.slot; other = [int]$dup.other; file = [string]$dup.file }
      Write-Host ('duplicate wireguard conf between slots ' + [int]$dup.other + ' and ' + [int]$dup.slot + ': ' + [string]$dup.file)
      return $false
    }
  }
  # Wait for any action already touching the slot, then release the lock: network probes
  # (Measure-Slot / Wait-SlotHealthy) run without holding a slot lock.
  $lk = Lock-Slot $n 90000
  if (-not $lk) { Write-Host ('slot ' + $n + ' is locked by another pool action; skipped'); return $false }
  $wasUp = $false; $pid0 = 0; $ticks0 = [long]0
  try {
    $s = Get-Slot $n
    if ([int]$s.port -eq (SlotPort $n) -and (Test-SlotProcess $s)) {
      $wasUp = $true; $pid0 = [int]$s.pid; $ticks0 = [long]$s.pidStart
    }
  } finally { $lk.Dispose() }
  if ($wasUp) {
    $s0 = Get-Slot $n
    $m = Measure-Slot $s0 8
    if (-not $m.ok) { Start-Sleep -Seconds 2; $m = Measure-Slot $s0 8 }
    if ($m.ok) {
      $lk = Lock-Slot $n 5000
      if ($lk) {
        try {
          $cur = Get-Slot $n
          if ([int]$cur.pid -eq $pid0 -and [long]$cur.pidStart -eq $ticks0) {
            $drift = ([string]$cur.ip -and [string]$cur.ip -ne [string]$m.trace.ip)
            if ($drift) { Write-Event 'ip-drift' @{ slot = $n; before = [string]$cur.ip; after = [string]$m.trace.ip; by = 'start' } }
            $cur.ip = [string]$m.trace.ip
            $cur.colo = [string]$m.trace.colo
            $cur.warp = [string]$m.trace.warp
            $cur.health = 'up'
            $cur.verifiedAt = (Get-Date).ToString('o')
            Save-Slot $cur
            if ($drift) { Refresh-ClaimIp $n }
            Write-Host ('slot ' + $n + ' already up on port ' + (SlotPort $n) + ' ip ' + $cur.ip)
            return $true
          }
        } finally { $lk.Dispose() }
      }
    }
  }
  $ok = $false
  # Measured: a slot that gets no handshake reply usually has a stalled UDP path, not a bad
  # identity -- the same identity and endpoint answer again from a new process (new source
  # port). So attempt 2 only restarts; attempt 3 registers a new identity.
  for ($attempt = 1; $attempt -le 3; $attempt++) {
    try {
      $r = Start-Slot $n -NewIdentity:($attempt -ge 3) -NextEndpoint:($attempt -ge 2) -WaitSec 25
      if ($r.ok) { $ok = $true; break }
      Write-Event 'slot-attempt' @{ slot = $n; attempt = $attempt; ok = $false; reason = $r.reason }
      Write-Host ('slot ' + $n + ' attempt ' + $attempt + ' failed: ' + $r.reason)
    } catch {
      Write-Host ('slot ' + $n + ' attempt ' + $attempt + ' error: ' + $_.Exception.Message)
      Write-Event 'slot-error' @{ slot = $n; attempt = $attempt; error = $_.Exception.Message }
    }
    Stop-SlotProcess $n | Out-Null
  }
  if (-not $ok) {
    $lk = Lock-Slot $n 5000
    if ($lk) {
      try {
        $s = Get-Slot $n
        $s.health = 'down'
        $s.ip = ''
        $s.warp = ''
        Save-Slot $s
      } finally { $lk.Dispose() }
    }
    Write-Host ('slot ' + $n + ' is down')
  }
  return $ok
}
function Invoke-StartOne {
  if ($Slot -le 0) { Write-Host 'start requires -Slot'; return 1 }
  Ensure-Dirs
  Ensure-Bins | Out-Null
  if (Start-SlotFull $Slot) { return 0 }
  return 3
}
# Single source of truth for the command line of every child warp-pool process (boot waves,
# verify probes, spawn and daemon reload), so settings forwarded by the launcher reach the child.
function Get-PoolChildArgs([string]$childAction, [int]$childSlot = 0, [string]$childThen = '') {
  $a = '-NoProfile -ExecutionPolicy Bypass -File "' + $SelfPath + '" -Action ' + $childAction
  if ($childThen) { $a += ' -Then ' + $childThen }
  if ($childSlot -gt 0) { $a += ' -Slot ' + [string]$childSlot }
  $a += ' -State "' + $State + '"'
  $a += ' -Max ' + [int]$Max
  $a += ' -Count ' + [int]$Count
  $a += ' -PortBase ' + [int]$PortBase
  $a += ' -DedupeTries ' + [int]$DedupeTries
  $a += ' -HealthSec ' + [int]$HealthSec
  $a += ' -LeaseMin ' + [int]$LeaseMin
  $a += ' -BurnedTtlHours ' + [int]$BurnedTtlHours
  if ($WgDir) { $a += ' -WgDir "' + [string]$WgDir + '"' }
  if ($TraceUrl) { $a += ' -TraceUrl "' + [string]$TraceUrl + '"' }
  if ($AllowWarpTunnel) { $a += ' -AllowWarpTunnel' }
  if ($Force) { $a += ' -Force' }
  return $a
}
function Invoke-UpLocked {
  $Count = Get-EffectiveCount $Count
  # v1.12: WPOOL_MAX is the ceiling for 'up' too, not only for 'grow'.
  if ($Count -gt $Max) { $Count = $Max }
  if ($Count -lt 1) { $Count = 1 }
  if ($WgDir) {
    foreach ($n in 1..$Count) {
      $dup = Get-WgDuplicate $n
      if ($dup) {
        Write-Event 'wg-duplicate' @{ slot = [int]$dup.slot; other = [int]$dup.other; file = [string]$dup.file }
        Write-Host ('duplicate wireguard conf between slots ' + [int]$dup.other + ' and ' + [int]$dup.slot + ': ' + [string]$dup.file)
        return 3
      }
    }
  }
  # Persist the effective base/count so every later action without explicit parameters reuses it.
  Write-Json $poolConfigFile ([ordered]@{ portBase = [int]$PortBase; count = [int]$Count; writtenAt = (Get-Date).ToString('o') })
  if (Test-Path -LiteralPath $stopFlag) { Remove-Item -LiteralPath $stopFlag -Force -ErrorAction SilentlyContinue }
  $warpUp = Test-WarpConnected
  if ($warpUp -and -not $AllowWarpTunnel) {
    Write-Host 'the WARP app is connected in tunnel mode; disconnect it, switch it to proxy mode, or set WPOOL_ALLOW_WARP_TUNNEL=1'
    Write-Event 'warp-client-refused' @{ tunnelMode = $true }
    return 6
  }
  if ($warpUp) { Write-Event 'warp-client-stacked' @{ tunnelMode = $true; note = 'slots run inside the WARP app tunnel' } }
  Write-UpProgress 0 $Count 'binaries'
  Ensure-Bins | Out-Null
  # v1.12: one slot at a time was fine for 4. At 24, a slow slot (3 attempts x 25 s) pushed the boot
  # past 10 minutes. Slots are independent files behind a per-slot lock, so they boot in waves of
  # WPOOL_BOOT_PARALLEL (4) child processes; each child does exactly what the inline path did.
  $bootPar = EnvOrCfgInt 'WPOOL_BOOT_PARALLEL' 4
  if ($bootPar -lt 1) { $bootPar = 1 }
  if ($bootPar -gt 8) { $bootPar = 8 }
  if ($env:WPOOL_LIB_ONLY) { $bootPar = 1 }
  $psx = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $wave = @()
  $waveSlots = @()
  for ($n = 1; $n -le $Count; $n++) {
    Write-UpProgress ($n - 1) $Count ('slot ' + $n)
    if ($bootPar -le 1) { [void](Start-SlotFull $n); continue }
    $log = Join-Path $poolDir ('boot-' + (SlotName $n) + '.log')
    $cmd = Get-PoolChildArgs 'start' $n
    try {
      $wave += Start-Process -FilePath $psx -ArgumentList $cmd -WindowStyle Hidden -PassThru -RedirectStandardOutput $log -RedirectStandardError ($log + '.err')
      $waveSlots += $n
    } catch { [void](Start-SlotFull $n) }
    if ($wave.Count -ge $bootPar -or $n -eq $Count) {
      foreach ($p in $wave) { try { [void]$p.WaitForExit(300000) } catch { } }
      foreach ($wn in $waveSlots) {
        $ws = Get-Slot $wn
        if ($ws.health -eq 'up' -and $ws.ip) { Write-Host ('slot ' + $wn + ' up: ' + [string]$ws.ip) }
        else { Write-Host ('slot ' + $wn + ' is down (see pool\' + 'boot-' + (SlotName $wn) + '.log)') }
      }
      $wave = @()
      $waveSlots = @()
    }
  }
  Write-UpProgress $Count $Count 'dedupe'
  for ($t = 1; $t -le [Math]::Max(1, $DedupeTries); $t++) {
    $ips = @(Get-AllSlots | Where-Object { [int]$_.slot -le $Count -and $_.health -eq 'up' -and $_.ip } | ForEach-Object { DedupeKey ([string]$_.ip) })
    if ($ips.Count -eq @($ips | Sort-Object -Unique).Count) { break }
    Invoke-DaemonDedupe
  }
  Write-UpProgress $Count $Count 'burned families'
  Invoke-ReplaceBurned
  Invoke-RetireExtra $Count
  Write-UpProgress $Count $Count 'done'
  $slots = @(Get-AllSlots)
  Update-Uniqueness $slots
  $slots = @(Get-AllSlots)
  Write-PoolStatus $slots
  Show-Table $slots
  $up = @($slots | Where-Object { $_.health -eq 'up' -and $_.ip }).Count
  $distinct = @($slots | Where-Object { $_.health -eq 'up' -and $_.ip } | ForEach-Object { UniqKey ([string]$_.ip) } | Sort-Object -Unique).Count
  if ($up -eq 0) { return 3 }
  if ($up -gt 1 -and $distinct -lt $up) { return 2 }
  return 0
}
function Invoke-Status {
  Ensure-Dirs
  # v1.12: 'status' probed every slot in line (8 s timeout each). With 24 slots and a couple of dead
  # ones the command took minutes. A slot the daemon verified recently is trusted, and the rest are
  # verified in parallel by short-lived child processes (verify -Slot n), so status answers in seconds.
  $nums = @(Get-SlotNumbers)
  if ($Count -ge 1) { $nums = @($nums | Where-Object { $_ -le $Count }) }
  $due = @($nums | Where-Object { -not (Test-SlotVerified $_) })
  if ($due.Count -and -not $env:WPOOL_LIB_ONLY) {
    $par = EnvOrCfgInt 'WPOOL_STATUS_PARALLEL' 4
    if ($par -lt 1) { $par = 1 }
    if ($par -gt 8) { $par = 8 }
    $psx = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    for ($i = 0; $i -lt $due.Count; $i += $par) {
      $batch = @($due[$i..([Math]::Min($i + $par - 1, $due.Count - 1))])
      $procs = @()
      foreach ($n in $batch) {
        $cmd = Get-PoolChildArgs 'verify' $n
        try { $procs += Start-Process -FilePath $psx -ArgumentList $cmd -WindowStyle Hidden -PassThru } catch { }
      }
      foreach ($p in $procs) { try { [void]$p.WaitForExit(30000) } catch { } }
    }
  } elseif ($due.Count) {
    foreach ($n in $due) {
      $s = Get-Slot $n
      $pid0 = [int]$s.pid; $ticks0 = [long]$s.pidStart; $ip0 = [string]$s.ip
      $m = Measure-Slot $s 8
      $lk = Lock-Slot $n 5000
      if (-not $lk) { continue }
      try {
        $cur = Get-Slot $n
        if ([int]$cur.pid -ne $pid0 -or [long]$cur.pidStart -ne $ticks0) { continue }
        if ($m.ok) {
          $newIp = [string]$m.trace.ip
          $drift = ($ip0 -and $ip0 -ne $newIp)
          if ($drift) { Write-Event 'ip-drift' @{ slot = $n; before = $ip0; after = $newIp; by = 'status' } }
          $cur.ip = $newIp
          $cur.colo = [string]$m.trace.colo
          $cur.warp = [string]$m.trace.warp
          $cur.health = 'up'
          $cur.verifiedAt = (Get-Date).ToString('o')
          Save-Slot $cur
          if ($drift) { Refresh-ClaimIp $n }
        } else {
          if (-not (Test-SlotProcess $cur) -or -not (Test-Port ([int]$cur.port))) { $cur.health = 'down' }
          else { $cur.health = 'degraded' }
          Save-Slot $cur
        }
      } finally { $lk.Dispose() }
    }
  }
  $slots = @(Get-AllSlots)
  Update-Uniqueness $slots
  $slots = @(Get-AllSlots)
  Write-PoolStatus $slots
  Show-Table $slots
  $qs = Get-QuotaSlots $slots
  Write-Host ''
  Write-Host ('quota slots: ' + $qs.distinct + '/' + $qs.up + ' up in a distinct /64 (' + $qs.used + ' /64 in use, ' + $qs.slots + ' slot(s) configured)')
  return 0
}
function Invoke-Claim {
  if (-not $Instance) { Write-Host 'claim requires -Instance'; return 1 }
  if ($Instance -notmatch '^[A-Za-z0-9._-]{1,64}$' -or $Instance -ieq 'egress') { Write-Host 'bad Instance name'; return 1 }
  Ensure-Dirs
  $nums = @(Get-SlotNumbers)
  # Only the configured slots are handed out; slot folders past the count are leftovers.
  if ($Count -ge 1) { $nums = @($nums | Where-Object { $_ -le $Count }) }
  if ($nums.Count -eq 0) { Write-Host 'no slots'; return 7 }
  $ownerId = Get-OwnerIdentity $OwnerPid
  $claimPath = Join-Path $claimsDir ($Instance + '.json')
  $existing = Read-Json $claimPath
  $order = @()
  if ($existing -and $existing.slot) { $order += [int]$existing.slot }
  # Free slots whose exit is in a burned family (or still in the slot's own burned[], left by a
  # swap) go last; the others go best family first (v1.5): a new window starts on an exit that works.
  $good = @(); $bad = @()
  $famAll = Read-Families
  foreach ($n in $nums) {
    if ($order -contains $n) { continue }
    $sn = Get-Slot $n
    $ipn = [string]$sn.ip
    if ((Test-FamilyBad $ipn) -or ($ipn -and (Test-IpBurnedInSlot $sn $ipn))) { $bad += $n }
    else { $good += [pscustomobject]@{ n = $n; score = (Get-FamilyScore $ipn $famAll) } }
  }
  $order += @($good | Sort-Object @{ Expression = 'score'; Descending = $true }, n | ForEach-Object { [int]$_.n }) + $bad
  $end = (Get-Date).AddSeconds(10)
  foreach ($n in $order) {
    $remaining = [int][Math]::Max(0, ($end - (Get-Date)).TotalMilliseconds)
    if ($remaining -le 0) { break }
    # The instance may still be named by other slots: lock every involved slot in ascending order
    # before revalidating and writing claim/egress/slot files.
    $owned = @()
    foreach ($m in $nums) {
      if ($m -eq $n) { continue }
      $om = Get-Slot $m
      if ($om.owner -and [string]$om.owner.instance -eq $Instance) { $owned += $m }
    }
    $locks = Lock-Slots (@($n) + $owned) $remaining
    if (-not $locks) { continue }
    try {
      $s = Get-Slot $n
      if ($s.health -ne 'up' -or -not $s.ip) { continue }
      if (-not (Test-SlotProcess $s) -or -not (Test-Port ([int]$s.port))) {
        $s.health = 'down'
        Save-Slot $s
        continue
      }
      $ownerInstance = ''
      if ($s.owner -and $s.owner.instance) { $ownerInstance = [string]$s.owner.instance }
      if ($ownerInstance -and $ownerInstance -ne $Instance) {
        # A slot whose owner process is gone is free again (same rule as reap); a live or
        # unknown owner keeps it.
        if ((Test-OwnerAlive $s.owner) -ne $false) { continue }
        Add-UsedExit $s
        $ocPath = Join-Path $claimsDir ($ownerInstance + '.json')
        $oc = Read-Json $ocPath
        if ($oc -and $oc.PSObject.Properties['slot'] -and [int]$oc.slot -eq $n -and [string]$oc.instance -eq $ownerInstance) {
          Remove-Item -LiteralPath $ocPath -Force -ErrorAction SilentlyContinue
          $egPath = Instance-EgressPath $ownerInstance
          $eg = Read-Json $egPath
          if ($eg -and $eg.PSObject.Properties['slot'] -and [int]$eg.slot -eq $n) {
            Remove-Item -LiteralPath $egPath -Force -ErrorAction SilentlyContinue
          }
          Write-Event 'reap' @{ instance = $ownerInstance; slot = $n; reason = 'owner-gone-on-claim' }
        }
      }
      $now = (Get-Date).ToString('o')
      $at = $now
      $existingNow = Read-Json $claimPath
      if ($existingNow -and [int]$existingNow.slot -eq $n -and $existingNow.at) { $at = [string]$existingNow.at }
      $owner = [ordered]@{ instance = $Instance; at = $at; renewedAt = $now }
      if ($ownerId) {
        $owner.kind = 'process'; $owner.pid = [int]$ownerId.pid; $owner.ticks = [long]$ownerId.ticks; $owner.process = [string]$ownerId.name
      } else { $owner.kind = 'lease' }
      $s.owner = $owner
      Save-Slot $s
      $claim = [ordered]@{
        instance = $Instance; slot = $n; port = [int]$s.port;
        proxy = ('http://127.0.0.1:' + $s.port); ip = [string]$s.ip; at = $at; renewedAt = $now;
        owner = $owner
      }
      Write-Json $claimPath $claim
      # Plan: instances\<instance>\egress.json says exactly where this instance leaves from.
      Write-Json (Instance-EgressPath $Instance) ([ordered]@{ slot = $n; port = [int]$s.port; proxy = ('http://127.0.0.1:' + $s.port); ip = [string]$s.ip; colo = [string]$s.colo })
      # The instance moved to another slot (its old one went down): the old slot stops naming it.
      foreach ($m in $owned) {
        if ($m -eq $n) { continue }
        $o = Get-Slot $m
        if ($o.owner -and [string]$o.owner.instance -eq $Instance) { $o.owner = $null; Save-Slot $o }
      }
      Write-Event 'claim' @{ instance = $Instance; slot = $n; port = [int]$s.port; ownerPid = $(if ($ownerId) { [int]$ownerId.pid } else { 0 }) }
      Write-Host ('claimed slot ' + $n + ' port ' + $s.port + ' for ' + $Instance)
      return 0
    } finally { Dispose-Locks $locks }
  }
  Write-Host ('no free slot for ' + $Instance)
  return 7
}
function Invoke-Release {
  if (-not $Instance) { Write-Host 'release requires -Instance'; return 1 }
  if ($Instance -notmatch '^[A-Za-z0-9._-]{1,64}$') { Write-Host 'bad Instance name'; return 1 }
  Ensure-Dirs
  $claimPath = Join-Path $claimsDir ($Instance + '.json')
  $egressPath = Instance-EgressPath $Instance
  $nums = @()
  $existing = Read-Json $claimPath
  if ($existing -and $existing.slot) { $nums += [int]$existing.slot }
  foreach ($n in @(Get-SlotNumbers)) {
    if ($nums -contains $n) { continue }
    $s = Get-Slot $n
    if ($s.owner -and $s.owner.instance -eq $Instance) { $nums += $n }
  }
  foreach ($n in @($nums | Sort-Object -Unique)) {
    $lock = Lock-Slot $n 5000
    if (-not $lock) { continue }
    try {
      $s = Get-Slot $n
      if ($s.owner -and $s.owner.instance -eq $Instance) {
        $s.owner = $null
        Add-UsedExit $s
        Save-Slot $s
        Write-Event 'release' @{ instance = $Instance; slot = $n }
      }
      $c = Read-Json $claimPath
      if ($c -and [string]$c.instance -eq $Instance -and $c.PSObject.Properties['slot'] -and [int]$c.slot -eq $n) {
        Remove-Item -LiteralPath $claimPath -Force -ErrorAction SilentlyContinue
        $eg = Read-Json $egressPath
        if (-not $eg -or -not $eg.PSObject.Properties['slot'] -or [int]$eg.slot -eq $n) {
          Remove-Item -LiteralPath $egressPath -Force -ErrorAction SilentlyContinue
        }
      }
    } finally { $lock.Dispose() }
  }
  Write-Host ('released ' + $Instance)
  return 0
}
# v1.5 fast swap: when the free limit comes back (Reason quota/watcher) and the window passes -Swap
# and -Instance, its claim moves at once to a FREE slot that is already up and verified, in a
# working family different from the burned one. No reconnect, no registration: the window gets a new
# exit in about a second instead of 10-60 s. The old slot is left free with its exit in burned[];
# the daemon rotates it in the background (Invoke-ReplaceBurned) before anyone claims it again.
# Returns the new slot number, or 0 when no spare fits (the caller rotates in place as before).
function Invoke-SwapToSpare([int]$from) {
  if (-not $Swap -or -not $Instance -or $FastSwap -ne 1) { return 0 }
  if (@('quota', 'watcher', 'boot') -notcontains $Reason.ToLowerInvariant()) { return 0 }
  $claimPath = Join-Path $claimsDir ($Instance + '.json')
  $claim = Read-Json $claimPath
  if (-not $claim -or [int]$claim.slot -ne $from) { return 0 }
  $src0 = Get-Slot $from
  $oldIp0 = [string]$src0.ip
  $oldFam0 = Get-Family $oldIp0
  $oldPrefix0 = Get-Prefix64 $oldIp0
  $all = Read-Families
  $cands = @()
  foreach ($n in @(Get-SlotNumbers)) {
    if ($n -eq $from -or ($Count -ge 1 -and $n -gt $Count)) { continue }
    $s = Get-Slot $n
    if ($s.health -ne 'up' -or -not $s.ip) { continue }
    if ($s.owner -and (Test-OwnerAlive $s.owner) -ne $false) { continue }
    $ip = [string]$s.ip
    if ((Get-Family $ip) -eq $oldFam0) { continue }
    # v1.11: a spare in the same /64 as the exit that just hit the limit is the same quota bucket.
    if ($oldPrefix0 -and (Test-SamePrefix64 $ip $oldIp0)) { continue }
    if (Test-FamilyBad $ip) { continue }
    if (Test-IpBurnedInSlot $s $ip) { continue }
    $cands += [pscustomobject]@{ n = $n; score = (Get-FamilyScore $ip $all) }
  }
  foreach ($c in @($cands | Sort-Object @{ Expression = 'score'; Descending = $true }, n)) {
    $n = [int]$c.n
    $locks = Lock-Slots @($from, $n) 3000
    if (-not $locks) { continue }
    $snap = $null
    $oldIp = ''; $oldFam = ''; $oldPrefix = ''
    try {
      $claimNow = Read-Json $claimPath
      if (-not $claimNow -or [int]$claimNow.slot -ne $from -or [string]$claimNow.instance -ne $Instance) { continue }
      $src = Get-Slot $from
      $oldIp = [string]$src.ip
      if (-not $oldIp) { continue }
      $oldFam = Get-Family $oldIp
      $oldPrefix = Get-Prefix64 $oldIp
      $s = Get-Slot $n
      if ($s.health -ne 'up' -or -not $s.ip) { continue }
      if ($s.owner -and (Test-OwnerAlive $s.owner) -ne $false) { continue }
      $ip = [string]$s.ip
      if ((Get-Family $ip) -eq $oldFam) { continue }
      if ($oldPrefix -and (Test-SamePrefix64 $ip $oldIp)) { continue }
      if (Test-FamilyBad $ip) { continue }
      if (Test-IpBurnedInSlot $s $ip) { continue }
      if (-not (Test-SlotProcess $s)) { continue }
      $snap = [pscustomobject]@{
        slot = $n; port = [int]$s.port; pid = [int]$s.pid; pidStart = [long]$s.pidStart;
        ip = $ip; conf = [string]$s.conf; health = [string]$s.health
      }
    } finally { Dispose-Locks $locks }
    if (-not $snap) { continue }
    # Measure outside every slot lock; the state is revalidated before applying the swap.
    $m = Measure-Slot $snap 6
    if (-not $m.ok -or -not $m.trace) { continue }
    $newIp = [string]$m.trace.ip
    if (-not $newIp) { continue }
    if ((Get-Family $newIp) -eq $oldFam -or (Test-FamilyBad $newIp)) { continue }
    if ($oldPrefix -and (Test-SamePrefix64 $newIp $oldIp)) { continue }
    $locks = Lock-Slots @($from, $n) 3000
    if (-not $locks) { continue }
    try {
      $claimNow = Read-Json $claimPath
      if (-not $claimNow -or [int]$claimNow.slot -ne $from -or [string]$claimNow.instance -ne $Instance) { continue }
      $src = Get-Slot $from
      $s = Get-Slot $n
      if ([string]$src.ip -ne $oldIp) { continue }
      if ([int]$s.pid -ne [int]$snap.pid -or [long]$s.pidStart -ne [long]$snap.pidStart -or [string]$s.ip -ne $snap.ip -or [int]$s.port -ne [int]$snap.port) { continue }
      if ($s.health -ne 'up' -or -not $s.ip) { continue }
      if ($s.owner -and (Test-OwnerAlive $s.owner) -ne $false) { continue }
      if (Test-IpBurnedInSlot $s $newIp) { continue }
      # The old exit: same bookkeeping as Rotate-Slot (family outcome, burned[], history line).
      $lived = -1
      if ($src.PSObject.Properties['ipSince'] -and $src.ipSince) { try { $lived = [int]((Get-Date) - [DateTime]::Parse([string]$src.ipSince)).TotalSeconds } catch { } }
      # v1.10: a boot swap is not a limit, so it teaches the family memory nothing.
      if ($oldIp -and $lived -ge 0 -and $Reason -ine 'boot') {
        if ($lived -lt $FamQuickSec) { Add-FamilyOutcome $oldIp 'quick' }
        elseif ($lived -ge $FamGoodSec) { Add-FamilyOutcome $oldIp 'good' }
      }
      $now = (Get-Date).ToString('o')
      $owner = $src.owner
      if (-not $owner) { $owner = $claimNow.owner }
      $s.ip = $newIp; $s.colo = [string]$m.trace.colo; $s.warp = [string]$m.trace.warp
      $s.health = 'up'; $s.verifiedAt = $now; $s.owner = $owner
      if ($s.PSObject.Properties['ipSince']) { $s.ipSince = $now } else { $s | Add-Member -NotePropertyName ipSince -NotePropertyValue $now }
      # v1.14: a swap caused by quota burns the old exit as quota (short TTL); any other cause is dead.
      $burnReason = $(if (@('quota', 'watcher') -contains $Reason.ToLowerInvariant()) { 'quota' } else { 'dead' })
      if ($oldIp) { Add-Burned $src $oldIp $burnReason }
      $src.owner = $null
      Save-Slot $s
      Save-Slot $src
      $claim2 = [ordered]@{
        instance = $Instance; slot = $n; port = [int]$s.port; proxy = ('http://127.0.0.1:' + $s.port);
        ip = [string]$s.ip; at = [string]$claimNow.at; renewedAt = $now; owner = $owner
      }
      Write-Json $claimPath $claim2
      Write-Json (Instance-EgressPath $Instance) ([ordered]@{ slot = $n; port = [int]$s.port; proxy = ('http://127.0.0.1:' + $s.port); ip = [string]$s.ip; colo = [string]$s.colo })
      try {
        $line = ConvertTo-Json -Compress -InputObject ([ordered]@{
          at = $now; slot = $from; owner = $Instance; ok = $true; swap = $n;
          before = $oldIp; beforePrefix = $oldPrefix; after = [string]$s.ip; afterPrefix = (Get-Prefix64 ([string]$s.ip));
          livedSec = $lived; endpoint = [string]$src.endpoint; reason = $Reason;
          cause = $(if ($Cause) { $Cause } else { $Reason }); source = $Source; matched = $Matched; streak = [int]$Streak;
          same64 = 0; dedupePrefix = [int]$DedupePrefix;
          beforeFamily = $oldFam; afterFamily = (Get-Family ([string]$s.ip)) })
        Write-HistoryLine $line
      } catch { }
      Write-Event 'swap' @{ instance = $Instance; from = $from; to = $n; before = $oldIp; after = [string]$s.ip; lived = $lived }
      Write-Host ('swapped ' + $Instance + ' from slot ' + $from + ' to slot ' + $n + ' port ' + $s.port + ' ip ' + $s.ip)
      return $n
    } finally { Dispose-Locks $locks }
  }
  return 0
}
function Invoke-Rotate {
  Ensure-Dirs
  if ($Slot -le 0) { Write-Host 'rotate requires -Slot'; return 1 }
  if (-not (Test-Path -LiteralPath (SlotJsonPath $Slot))) { Write-Host ('slot ' + $Slot + ' not found'); return 3 }
  $boot = ($Reason -ieq 'boot')
  # v1.15: the old pre-rotation gate (Test-PoolExhausted) fired forever on a pool that had used
  # its /64s once, so the rotation was never tried again. The gate is now empirical: Test-RotateDry
  # reads what the last quota/watcher rotations actually got. boot/swap/reaper pass untouched.
  $gate = ($Reason -ieq 'quota' -or $Reason -ieq 'watcher')
  # v1.10: a window that just started (Reason boot) keeps a fresh slot as it is: no rotation.
  if ($boot -and (Test-SlotFresh $Slot)) {
    Write-Event 'boot-fresh' @{ slot = $Slot; ip = [string](Get-Slot $Slot).ip; instance = $Instance }
    Write-Host ('slot ' + $Slot + ' is fresh; kept ' + [string](Get-Slot $Slot).ip)
    return 0
  }
  # Swap takes the two slot locks in ascending order itself; no surrounding slot lock.
  $swapped = Invoke-SwapToSpare $Slot
  if ($swapped -gt 0) {
    $slots = @(Get-AllSlots)
    Write-PoolStatus $slots
    Show-Table $slots
    return 0
  }
  if ($gate) {
    $dryR = $null
    try { $dryR = Test-RotateDry } catch { $dryR = $null }
    if ($dryR -and [bool]$dryR.dry) {
      $exR = $null
      try { $exR = Test-PoolExhausted } catch { $exR = $null }
      Write-Event 'pool-exhausted' @{ slot = $Slot; available64 = $(if ($exR) { [int]$exR.available64 } else { 0 }); nextFreeAt = $(if ($exR) { [string]$exR.nextFreeAt } else { '' }); horizonMin = [int]$ExhaustHorizonMin; why = 'rotate-dry'; tries = [int]$dryR.tries; fresh = [int]$dryR.fresh; windowMin = [int]$dryR.windowMin }
      Write-Host ('pool dry: the last ' + [int]$dryR.tries + ' quota/watcher rotation(s) in ' + [int]$dryR.windowMin + ' min found no fresh /64; rotation stopped')
      return 9
    }
  }
  # One single slot lock for the whole rotation, with no release between decisions; concurrent
  # rotators (launcher + dispatcher) never race a swap or respawn on the same slot.
  $lock = Lock-Slot $Slot 10000
  if (-not $lock) { Write-Host ('slot ' + $Slot + ' is locked; rotate aborted'); return 4 }
  $before = ''; $after = ''; $rotOk = $false
  try {
    $s = Get-Slot $Slot
    if (-not (Test-SlotProcess $s)) {
      $r0 = Start-Slot $Slot -WaitSec 25
      if (-not $r0.ok) { Write-Host ('slot ' + $Slot + ' could not start: ' + $r0.reason); return 3 }
      $s = Get-Slot $Slot
    }
    $before = [string]$s.ip
    $forceId = $Force -or ($RotateMode -eq 'identity')
    $burnReason = $(if (@('quota', 'watcher') -contains $Reason.ToLowerInvariant()) { 'quota' } else { 'dead' })
    $r = Rotate-SlotLocked $Slot -ForceIdentity:$forceId -MaxIdentity 2 -WaitSec 20 -BurnReason $burnReason
    $rotOk = [bool]$r.ok
    $after = [string](Get-Slot $Slot).ip
  } finally { $lock.Dispose() }
  # v1.15: the rotation was really tried. If it left no fresh /64 (failed, same /64 or a burned
  # family) and the recent history is dry too, stop honestly with exit 9: the launcher preserves
  # the session instead of resuming on the same quota bucket and rotating in a loop.
  if ($gate -and (-not $rotOk -or -not $after -or (Test-SamePrefix64 $after $before) -or (Test-FamilyBad $after))) {
    $dryR2 = $null
    try { $dryR2 = Test-RotateDry } catch { $dryR2 = $null }
    if ($dryR2 -and [bool]$dryR2.dry) {
      $exR2 = $null
      try { $exR2 = Test-PoolExhausted } catch { $exR2 = $null }
      Write-Event 'pool-exhausted' @{ slot = $Slot; available64 = $(if ($exR2) { [int]$exR2.available64 } else { 0 }); nextFreeAt = $(if ($exR2) { [string]$exR2.nextFreeAt } else { '' }); horizonMin = [int]$ExhaustHorizonMin; why = 'rotate-dry'; tries = [int]$dryR2.tries; fresh = [int]$dryR2.fresh; windowMin = [int]$dryR2.windowMin }
      Write-Host ('pool dry: slot ' + $Slot + ' rotation gave ' + $after + ' (no fresh /64); ' + [int]$dryR2.tries + ' quota/watcher rotation(s) in ' + [int]$dryR2.windowMin + ' min were dry; rotation stopped')
      return 9
    }
  }
  # v1.10: at boot a rotation that ends on a burned family (or none at all) still has a way out:
  # a free spare that came up good meanwhile. The window has not started OpenCode yet, so even a
  # terminal window can change port. Measured 02/12: window 3 started on 243c::39c this way.
  if ($boot -and (-not $rotOk -or (Test-FamilyBad $after))) {
    $sw = Invoke-SwapToSpare $Slot
    if ($sw -gt 0) {
      $slots = @(Get-AllSlots)
      Write-PoolStatus $slots
      Show-Table $slots
      return 0
    }
  }
  Write-Host ('slot ' + $Slot + ' ip before=' + $before + ' after=' + $after)
  $slots = @(Get-AllSlots)
  Update-Uniqueness $slots
  $slots = @(Get-AllSlots)
  Write-PoolStatus $slots
  Show-Table $slots
  # v1.11: a new address inside the old /64 is not a new exit; the caller is told so (exit 2)
  # and verifies the current one instead of resuming the chat on the same quota bucket.
  if ($rotOk -and $after -like '*:*' -and -not (Test-SamePrefix64 $after $before)) { return 0 }
  return 2
}
function Invoke-Verify {
  Ensure-Dirs
  $nums = @(Get-SlotNumbers)
  if ($Slot -gt 0) { $nums = @($Slot) }
  if ($nums.Count -eq 0) { Write-Host 'no slots'; return 3 }
  $dead = $false; $bad = $false
  foreach ($n in $nums) {
    $s0 = Get-Slot $n
    $pid0 = [int]$s0.pid; $ticks0 = [long]$s0.pidStart; $ip0 = [string]$s0.ip
    # Network probe and confirm sleep run outside every slot lock.
    $m = Measure-Slot $s0 8
    # v1.13: one lost trace on a live tunnel is a slow path, not a dead slot. The daemon already
    # confirms before calling a slot degraded; 'verify' now does the same, so quotaSlots (and the
    # INICIAR.bat --pool clamp that reads it) do not undercount an exit that still passes traffic.
    if (-not $m.ok -and $m.reason -eq 'no trace' -and (Test-SlotProcess $s0) -and (Test-Port ([int]$s0.port))) {
      Start-Sleep -Seconds 3
      $m = Measure-Slot $s0 10
    }
    if (-not $m.ok) {
      $alive = Test-SlotProcess $s0
      $portOpen = Test-Port ([int]$s0.port)
      $lk = Lock-Slot $n 5000
      if (-not $lk) { Write-Host ('slot ' + $n + ': ' + $m.reason); continue }
      try {
        $cur = Get-Slot $n
        if ([int]$cur.pid -ne $pid0 -or [long]$cur.pidStart -ne $ticks0) { continue }
        if (-not $alive -or -not $portOpen) { $cur.health = 'down'; $dead = $true }
        else { $cur.health = 'degraded'; $bad = $true }
        Save-Slot $cur
      } finally { $lk.Dispose() }
      Write-Host ('slot ' + $n + ': ' + $m.reason)
      continue
    }
    $traceIp = [string]$m.trace.ip
    $traceColo = [string]$m.trace.colo
    $traceWarp = [string]$m.trace.warp
    $lk = Lock-Slot $n 5000
    if (-not $lk) { $bad = $true; continue }
    try {
      $cur = Get-Slot $n
      if ([int]$cur.pid -ne $pid0 -or [long]$cur.pidStart -ne $ticks0) { continue }
      # v1.12: the daemon now probes the healthy slots through 'verify' children, so the drift is
      # detected here too: whoever measures it, the claim and egress.json follow the new exit.
      $drift = ([string]$cur.ip -and [string]$cur.ip -ne $traceIp)
      if ($drift) { Write-Event 'ip-drift' @{ slot = $n; before = [string]$cur.ip; after = $traceIp; by = 'verify' } }
      $cur.ip = $traceIp
      $cur.colo = $traceColo
      $cur.warp = $traceWarp
      $cur.health = 'up'
      $cur.verifiedAt = (Get-Date).ToString('o')
      Save-Slot $cur
      if ($drift) { Refresh-ClaimIp $n }
      $savedPid = [int]$cur.pid; $savedTicks = [long]$cur.pidStart; $savedIp = [string]$cur.ip
    } finally { $lk.Dispose() }
    if ($VerifyProbe -gt 0) {
      Start-Sleep -Seconds 1
      $m2 = Measure-Slot (Get-Slot $n) 8
      if ($m2.ok -and [string]$m2.trace.ip -ne $savedIp) {
        $lk2 = Lock-Slot $n 5000
        if ($lk2) {
          try {
            $cur2 = Get-Slot $n
            if ([int]$cur2.pid -eq $savedPid -and [long]$cur2.pidStart -eq $savedTicks -and [string]$cur2.ip -eq $savedIp) {
              $cur2.health = 'degraded'
              Save-Slot $cur2
              $bad = $true
              Write-Host ('slot ' + $n + ': ip moved during probe (' + $savedIp + ' -> ' + [string]$m2.trace.ip + ')')
            }
          } finally { $lk2.Dispose() }
        }
        continue
      }
    }
    Write-Host ('slot ' + $n + ': ip=' + $savedIp + ' warp=' + $traceWarp + ' colo=' + $traceColo)
  }
  $slots = @(Get-AllSlots)
  $seen = @{}
  foreach ($s in @($slots | Sort-Object slot)) {
    if ($s.health -eq 'up' -and $s.ip) {
      $key = UniqKey ([string]$s.ip)
      if ($seen.ContainsKey($key)) {
        $nDup = [int]$s.slot
        $lkDup = Lock-Slot $nDup 5000
        if (-not $lkDup) { continue }
        try {
          $curDup = Get-Slot $nDup
          if ($curDup.health -eq 'up' -and $curDup.ip -and (UniqKey ([string]$curDup.ip)) -eq $key) {
            $curDup.health = 'degraded'
            Save-Slot $curDup
            $bad = $true
            Write-Host ('slot ' + $nDup + ': duplicate ip ' + $curDup.ip)
          }
        } finally { $lkDup.Dispose() }
      } else { $seen[$key] = [int]$s.slot }
    }
  }
  $slots = @(Get-AllSlots)
  Write-PoolStatus $slots
  Show-Table $slots
  if ($dead) { return 3 }
  if ($bad) { return 2 }
  return 0
}
function Invoke-Down {
  Ensure-Dirs
  $nums = @(Get-SlotNumbers)
  if ($Slot -gt 0) { $nums = @($Slot) }
  # A full down must signal the daemon to exit, otherwise it resurrects the slots within
  # WPOOL_HEALTH_SEC. A partial (-Slot) down must NOT write the flag: other slots stay up.
  if ($Slot -le 0) {
    try { Write-FileAtomic $stopFlag ((Get-Date).ToString('o') + "`r`n") }
    catch { Write-Event 'stop-flag-error' @{ error = $_.Exception.Message } }
  }
  foreach ($n in $nums) {
    Stop-SlotProcess $n | Out-Null
    Write-Host ('slot ' + $n + ' stopped')
  }
  $slots = @(Get-AllSlots)
  Write-PoolStatus $slots
  Show-Table $slots
  $open = @()
  foreach ($n in $nums) {
    $p = SlotPort $n
    if (Test-Port $p) { $open += $p }
  }
  if ($open.Count -gt 0) {
    Write-Host ('ports still open: ' + ($open -join ', '))
    return 3
  }
  return 0
}
# Plan: two slots with the same IP -> the newer one gets a new identity. v1.0 only marked it
# 'degraded' (claim then skipped it forever). The lowest slot keeps its IP; an owned duplicate is
# rotated too, since sharing an IP with another instance is what the pool exists to prevent.
function Invoke-DaemonDedupe {
  $byIp = @{}
  foreach ($s in @(Get-AllSlots | Sort-Object slot)) {
    if ($Count -ge 1 -and [int]$s.slot -gt $Count) { continue }
    if ($s.health -notin @('up', 'degraded') -or -not $s.ip) { continue }
    if (-not (Test-SlotProcess $s)) { continue }
    $key = UniqKey ([string]$s.ip)
    if (-not $byIp.ContainsKey($key)) { $byIp[$key] = @() }
    $byIp[$key] += [int]$s.slot
  }
  $rotated = @()
  foreach ($ip in @($byIp.Keys)) {
    $nums = @($byIp[$ip] | Sort-Object)
    if ($nums.Count -le 1) { continue }
    foreach ($n in @($nums | Select-Object -Skip 1)) {
      if (Test-Path -LiteralPath $stopFlag) { return }
      if (-not (Test-SelfRotateDue $n)) { continue }
      $lk = Lock-Slot $n 2000
      if (-not $lk) { continue }
      try {
        Set-SelfRotateDue $n
        $cur = Get-Slot $n
        if ($cur.health -notin @('up', 'degraded') -or -not $cur.ip) { continue }
        if (-not (Test-SlotProcess $cur)) { continue }
        if ((UniqKey ([string]$cur.ip)) -ne $ip) { continue }
        Write-Event 'collision' @{ slot = $n; ip = $ip; keeps = [int]$nums[0] }
        $r = Rotate-SlotLocked $n -ForceIdentity -MaxIdentity 1 -WaitSec 25
        $rotated += $n
        if (-not $r.ok) { Write-Event 'dedupe-failed' @{ slot = $n; ip = $ip } }
      } catch {
        Write-Event 'daemon-error' @{ slot = $n; error = $_.Exception.Message }
      } finally { $lk.Dispose() }
    }
  }
  if ($FamilyDedupe -ne 1) { return }
  # Same family, different IP (v1.4): only a FREE duplicate moves (an instance in use keeps its
  # exit), with a reconnect first (no new registration) and the 10 min per-slot cooldown.
  $byFam = @{}
  foreach ($s in @(Get-AllSlots | Sort-Object slot)) {
    if ($Count -ge 1 -and [int]$s.slot -gt $Count) { continue }
    if ($s.health -ne 'up' -or -not $s.ip -or $rotated -contains [int]$s.slot) { continue }
    $key = DedupeKey ([string]$s.ip)
    if (-not $byFam.ContainsKey($key)) { $byFam[$key] = @() }
    $byFam[$key] += $s
  }
  foreach ($fam in @($byFam.Keys)) {
    $group = @($byFam[$fam])
    if ($group.Count -le 1) { continue }
    # Keep an owned slot (or the lowest); move the free others.
    $keep = @($group | Where-Object { Test-SlotInUse $_ } | Select-Object -First 1)
    if (-not $keep) { $keep = @($group | Select-Object -First 1) }
    foreach ($s in $group) {
      $n = [int]$s.slot
      if ($n -eq [int]$keep[0].slot) { continue }
      if (Test-SlotInUse $s) { continue }
      if (-not (Test-SelfRotateDue $n)) { continue }
      if (Test-Path -LiteralPath $stopFlag) { return }
      $lk = Lock-Slot $n 2000
      if (-not $lk) { continue }
      try {
        Set-SelfRotateDue $n
        $cur = Get-Slot $n
        if ($cur.health -ne 'up' -or -not $cur.ip) { continue }
        if (Test-SlotInUse $cur) { continue }
        if ((DedupeKey ([string]$cur.ip)) -ne $fam) { continue }
        Write-Event 'family-collision' @{ slot = $n; family = $fam; keeps = [int]$keep[0].slot }
        $r = Rotate-SlotLocked $n -MaxIdentity 1 -WaitSec 20 -AvoidFamilies @(@($byFam.Keys) | Where-Object { $_ })
        if (-not $r.ok) { Write-Event 'family-dedupe-failed' @{ slot = $n; family = $fam } }
      } catch {
        Write-Event 'daemon-error' @{ slot = $n; error = $_.Exception.Message }
      } finally { $lk.Dispose() }
    }
  }
}
# v1.4: a FREE slot whose exit is in a burned family is rotated to a working family before a
# window claims it. Measured 27/11: after a reboot all 4 slots came back on burned families
# (36a8::39c, 243c::39c), so the first window was going to hit the limit in seconds.
function Invoke-ReplaceBurned {
  foreach ($s in @(Get-AllSlots | Sort-Object slot)) {
    if (Test-Path -LiteralPath $stopFlag) { return }
    $n = [int]$s.slot
    if ($Count -ge 1 -and $n -gt $Count) { continue }
    if ($s.health -ne 'up' -or -not $s.ip) { continue }
    if (Test-SlotInUse $s) { continue }
    $selfBurned = Test-IpBurnedInSlot $s ([string]$s.ip)
    if (-not $selfBurned -and -not (Test-FamilyBad ([string]$s.ip))) { continue }
    # A slot left behind by a swap (its exit in its own burned[]) is due at once (no earlier try);
    # a failed rotation keeps the stale exit, so the 10 min cooldown applies to both cases.
    if (-not (Test-SelfRotateDue $n)) { continue }
    $lk = Lock-Slot $n 2000
    if (-not $lk) { continue }
    try {
      $cur = Get-Slot $n
      if ($cur.health -ne 'up' -or -not $cur.ip) { continue }
      if (Test-SlotInUse $cur) { continue }
      $selfBurned2 = Test-IpBurnedInSlot $cur ([string]$cur.ip)
      if (-not $selfBurned2 -and -not (Test-FamilyBad ([string]$cur.ip))) { continue }
      Set-SelfRotateDue $n
      $fam = Get-Family ([string]$cur.ip)
      Write-Event 'burned-replace' @{ slot = $n; ip = [string]$cur.ip; family = $fam }
      $taken = @(Get-AllSlots | Where-Object { [int]$_.slot -ne $n -and $_.health -eq 'up' -and $_.ip } | ForEach-Object { DedupeKey ([string]$_.ip) })
      $r = Rotate-SlotLocked $n -MaxIdentity 2 -WaitSec 20 -AvoidFamilies $taken
      if (-not $r.ok) { Write-Event 'burned-replace-failed' @{ slot = $n; family = $fam } }
    } catch {
      Write-Event 'daemon-error' @{ slot = $n; error = $_.Exception.Message }
    } finally { $lk.Dispose() }
  }
}
# v1.12: with 24 slots, probing one by one turned a cycle with a few dead tunnels into minutes
# (8 s timeout, plus the 3 s confirm). The healthy slots are measured by 'verify' children in
# waves; the daemon loop then only handles what is still not fresh.
function Update-HealthParallel {
  $nums = @(Get-SlotNumbers)
  if ($Count -ge 1) { $nums = @($nums | Where-Object { $_ -le $Count }) }
  $due = @($nums | Where-Object { -not (Test-SlotVerified $_) })
  if ($due.Count -ge 2 -and -not $env:WPOOL_LIB_ONLY) {
    $par = EnvOrCfgInt 'WPOOL_STATUS_PARALLEL' 4
    if ($par -lt 1) { $par = 1 }
    if ($par -gt 8) { $par = 8 }
    $px = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    for ($i = 0; $i -lt $due.Count; $i += $par) {
      $batch = @($due[$i..([Math]::Min($i + $par - 1, $due.Count - 1))])
      $procs = @()
      foreach ($n in $batch) {
        $cmd = Get-PoolChildArgs 'verify' $n
        try { $procs += Start-Process -FilePath $px -ArgumentList $cmd -WindowStyle Hidden -PassThru } catch { }
      }
      foreach ($p in $procs) { try { [void]$p.WaitForExit(30000) } catch { } }
    }
  } elseif ($due.Count) {
    foreach ($n in $due) {
      $s0 = Get-Slot $n
      $m = Measure-Slot $s0 8
      if (-not $m.ok) { continue }
      $lk = Lock-Slot $n 5000
      if (-not $lk) { continue }
      try {
        $cur = Get-Slot $n
        if ([int]$cur.pid -ne [int]$s0.pid -or [long]$cur.pidStart -ne [long]$s0.pidStart) { continue }
        $ip0 = [string]$cur.ip
        $newIp = [string]$m.trace.ip
        $drift = ($ip0 -and $ip0 -ne $newIp)
        if ($drift) { Write-Event 'ip-drift' @{ slot = $n; before = $ip0; after = $newIp; by = 'health' } }
        $cur.ip = $newIp; $cur.colo = [string]$m.trace.colo; $cur.warp = [string]$m.trace.warp
        $cur.health = 'up'; $cur.verifiedAt = (Get-Date).ToString('o'); Save-Slot $cur
        if ($drift) { Refresh-ClaimIp $n }
      } finally { $lk.Dispose() }
    }
  }
  return @($nums | Where-Object { -not (Test-SlotVerified $_) })
}
function Invoke-Daemon {
  Ensure-Dirs
  if (Test-Path -LiteralPath $stopFlag) {
    if ($Force) { Remove-Item -LiteralPath $stopFlag -Force -ErrorAction SilentlyContinue }
    else { Write-Host 'stop.flag exists; pass -Force to clear it'; return 0 }
  }
  $lock = $null
  try { $lock = [IO.File]::Open($daemonLock, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
  catch { Write-Host 'daemon already running'; return 4 }
  try {
    $ticks = [long]0
    try { $ticks = (Get-Process -Id $PID).StartTime.Ticks } catch { }
    $lock.SetLength(0)
    $bytes = [Text.Encoding]::UTF8.GetBytes(([string]$PID + '|' + [string]$ticks))
    $lock.Write($bytes, 0, $bytes.Length)
    $lock.Flush()
    Write-Event 'daemon-start' @{ pid = $PID; healthSec = $HealthSec; version = $ScriptVersion }
    # v1.14: build the quota calendar at startup and refresh it every +50 history lines below.
    try { Get-QuotaCalendar -Refresh | Out-Null } catch { Write-Event 'quota-calendar-error' @{ error = $_.Exception.Message } }
    # v1.9: INICIAR.bat sync copies a new warp-pool.ps1 over this one; a daemon started earlier kept the old
    # code until a reboot (27/11: the 1.3 daemon never replaced the burned slots). It now notices and
    # starts the new one after releasing its lock.
    $selfStamp = $null
    try { $selfStamp = (Get-Item -LiteralPath $SelfPath).LastWriteTimeUtc } catch { }
    $interval = [Math]::Max(5, $HealthSec)
    $fails = @{}
    while (-not (Test-Path -LiteralPath $stopFlag)) {
      # 'grow' raises the persisted count while the daemon runs: follow it, so a slot added for a
      # fifth window is watched like the others.
      $pc = Read-Json $poolConfigFile
      if ($pc -and $pc.PSObject.Properties['count']) { try { if ([int]$pc.count -ge 1) { $Count = [int]$pc.count } } catch { } }
      # Owner-gone claims are freed first (see Invoke-Reap: a live owner is never reaped).
      Invoke-Reap | Out-Null
      $stale = @(Update-HealthParallel)
      foreach ($n in @(Get-SlotNumbers)) {
        if (Test-Path -LiteralPath $stopFlag) { break }
        # Slots past the configured count (left by an earlier, larger 'up') are not resurrected.
        if ($Count -ge 1 -and $n -gt $Count) { continue }
        # v1.12: the parallel probe above already verified this one inside HealthSec.
        if ($stale -notcontains $n) { $fails[$n] = 0; continue }
        # Measure outside the slot lock; the state is revalidated under the lock before saving.
        $s0 = Get-Slot $n
        $pid0 = [int]$s0.pid; $ticks0 = [long]$s0.pidStart
        $m = Measure-Slot $s0 8
        $alive = $null
        if (-not $m.ok) {
          $alive = Test-SlotProcess $s0
          # Confirm at once instead of waiting a whole HealthSec: a stalled slot left the instance
          # using it hanging for up to two cycles (~1 min) before the rebuild, then ECONNRESET.
          if ($alive -and $m.reason -eq 'no trace') {
            Start-Sleep -Seconds 3
            $m = Measure-Slot $s0 8
          }
        }
        if ($m.ok) {
          $lk = Lock-Slot $n 5000
          if (-not $lk) { continue }
          try {
            $s = Get-Slot $n
            if ([int]$s.pid -ne $pid0 -or [long]$s.pidStart -ne $ticks0) { continue }
            # Measured: the WARP IPv6 exit of a live tunnel moves by itself (same process, new IP
            # after a rekey). The claim and egress.json follow it so they never show a stale exit.
            $drift = ([string]$s.ip -and [string]$s.ip -ne [string]$m.trace.ip)
            if ($drift) { Write-Event 'ip-drift' @{ slot = $n; before = [string]$s.ip; after = [string]$m.trace.ip } }
            $s.ip = [string]$m.trace.ip
            $s.colo = [string]$m.trace.colo
            $s.warp = [string]$m.trace.warp
            $s.health = 'up'
            $s.verifiedAt = (Get-Date).ToString('o')
            Save-Slot $s
            if ($drift) { Refresh-ClaimIp $n }
            $fails[$n] = 0
          } finally { $lk.Dispose() }
          continue
        }
        # Decide under the slot lock, then rebuild outside it: Start-Slot probes the network and
        # takes the slot lock for its own short sections.
        $reasonM = [string]$m.reason
        $doRestart = $false
        $lk = Lock-Slot $n 5000
        if (-not $lk) { continue }
        try {
          $s = Get-Slot $n
          if ([int]$s.pid -ne $pid0 -or [long]$s.pidStart -ne $ticks0) { continue }
          # One count per failed cycle, including a failed confirmation retry (it used to be two).
          $fails[$n] = [int]$fails[$n] + 1
          # A restart gives the slot a new exit IP under whoever is using it, so one lost trace on a
          # live tunnel only marks it degraded; the second consecutive failure rebuilds it. The
          # rebuild is what clears a stalled UDP path (handshake sent, never answered): wireproxy
          # keeps retrying from the same source port forever, a new process gets a new one.
          $hard = (-not $alive) -or ($reasonM -eq 'warp off') -or ($reasonM -eq 'port closed') -or ($reasonM -eq 'ipv4 egress')
          if (-not $hard -and $fails[$n] -lt 2) {
            $s.health = 'degraded'
            Save-Slot $s
            continue
          }
          # Backoff: after 4 failed cycles only every 4th cycle retries, so a broken network or a
          # refused registration does not hammer the Cloudflare API every HealthSec.
          if ($fails[$n] -gt 4 -and ($fails[$n] % 4) -ne 0) {
            $s.health = $(if ($alive) { 'degraded' } else { 'down' })
            Save-Slot $s
            continue
          }
          $doRestart = $true
        } finally { $lk.Dispose() }
        if (-not $doRestart) { continue }
        try {
          Write-Event 'daemon-restart' @{ slot = $n; reason = $reasonM; fails = [int]$fails[$n] }
          # Rebuilt on the next WARP endpoint: the stalled one is not answering this identity.
          # v1.9.1: a rebuild avoids burned families too (27/11 09:57: a rebuilt free slot came back on
          # 36a8::39c). If only a burned exit answers, the slot still comes back (a stale exit beats a
          # dead port) and Invoke-ReplaceBurned moves it later.
          $r = Start-Slot $n -WaitSec 30 -NextEndpoint -AvoidBadFamily
          if (-not $r.ok -and $r.reason -eq 'burned family') { $r = Start-Slot $n -WaitSec 30 -NextEndpoint }
          # The same identity keeps failing: a fresh wgcf device (a manual .conf in WgDir still wins).
          if (-not $r.ok -and ($fails[$n] % 4) -eq 0) {
            Write-Event 'daemon-new-identity' @{ slot = $n; reason = $r.reason }
            $r = Start-Slot $n -NewIdentity -NextEndpoint -WaitSec 30 -AvoidBadFamily
            if (-not $r.ok -and $r.reason -eq 'burned family') { $r = Start-Slot $n -NewIdentity -NextEndpoint -WaitSec 30 }
          }
          if ($r.ok) {
            $lk2 = Lock-Slot $n 5000
            if ($lk2) {
              try { $fails[$n] = 0; Refresh-ClaimIp $n } finally { $lk2.Dispose() }
            }
          } else { Write-Event 'daemon-restart-failed' @{ slot = $n; reason = $r.reason } }
        } catch {
          Write-Event 'daemon-error' @{ slot = $n; error = $_.Exception.Message }
        }
      }
      Invoke-ReplaceBurned
      Invoke-DaemonDedupe
      $slots = @(Get-AllSlots)
      Update-Uniqueness $slots
      $slots = @(Get-AllSlots)
      Write-PoolStatus $slots
      try {
        $linesNow = Get-HistoryLineCount
        $calLines = 0
        if ($script:quotaCal) { $calLines = [int]$script:quotaCal.historyLines }
        if ($linesNow -ge ($calLines + 50)) { Get-QuotaCalendar -Refresh | Out-Null }
      } catch { Write-Event 'quota-calendar-error' @{ error = $_.Exception.Message } }
      # v1.12: the page rebuilds 72 h of history (67 KB). Rewriting it every 30 s for an unchanged
      # pool is waste; it is rebuilt when a slot changes state or when the file is 10 min old.
      $sig = (@($slots | Sort-Object slot | ForEach-Object { [string]$_.slot + ':' + [string]$_.health + ':' + [string]$_.ip }) -join '|')
      $sigFile = Join-Path $poolDir 'dashboard.sig'
      $dashFile = Join-Path $poolDir 'dashboard.html'
      $lastSig = ''
      try { $rawSig = Read-FileText $sigFile 1000; if ($null -ne $rawSig) { $lastSig = $rawSig } } catch { }
      $dashOld = $true
      try { $dashOld = (-not (Test-Path -LiteralPath $dashFile)) -or ((Get-Date) - (Get-Item -LiteralPath $dashFile).LastWriteTime).TotalMinutes -ge 10 } catch { }
      if ($sig -ne $lastSig -or $dashOld) {
        try {
          Write-Dashboard | Out-Null
          Write-FileAtomic $sigFile $sig
        } catch { Write-Event 'dashboard-error' @{ error = $_.Exception.Message } }
      }
      Limit-PoolLogs
      $end = (Get-Date).AddSeconds($interval)
      while ((Get-Date) -lt $end -and -not (Test-Path -LiteralPath $stopFlag)) { Start-Sleep -Seconds 1 }
      if ($selfStamp) {
        $nowStamp = $null
        try { $nowStamp = (Get-Item -LiteralPath $SelfPath).LastWriteTimeUtc } catch { }
        if ($nowStamp -and $nowStamp -ne $selfStamp) { $script:daemonReload = $true; Write-Event 'daemon-reload' @{ pid = $PID; from = $ScriptVersion }; break }
      }
    }
    Write-Event 'daemon-stop' @{ pid = $PID }
    return 0
  } finally {
    if ($lock) { try { $lock.Dispose() } catch { } }
    if ($script:daemonReload) {
      # The lock is free now: the new copy of the script takes over as the daemon.
      try { Ensure-Detached; $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'; $null = [OpenInfinite.Detached]::Start($ps, (Get-PoolChildArgs 'daemon' 0 'daemon'), $State) } catch { Write-Event 'daemon-reload-failed' @{ error = $_.Exception.Message } }
    }
  }
}
function Invoke-Reap {
  Ensure-Dirs
  # Plan: reap frees a slot whose owner died. Since v1.1 a claim names its owner as a long-lived
  # process (launcher window cmd.exe or the dispatcher) by pid + start ticks:
  #   owner alive  -> never reaped, however old the claim is;
  #   owner gone   -> reaped now;
  #   owner unknown (claim from v1.0, owner = the short-lived claim PowerShell) -> lease rule:
  #   'renewedAt' (or 'at') older than LeaseMin minutes.
  # v1.0 reaped on 'at' alone, and 'at' is kept on re-claim, so every live claim was dropped
  # after LeaseMin minutes and a second window could take the same slot and the same IP.
  # Every decision is revalidated under the slot lock and claim/egress files are removed only
  # while the claim still names that slot and is still expired.
  $released = 0
  $handled = @{}
  $claimFiles = @()
  if (Test-Path -LiteralPath $claimsDir) { $claimFiles = @(Get-ChildItem -LiteralPath $claimsDir -Filter '*.json' -File -ErrorAction SilentlyContinue) }
  foreach ($cf in $claimFiles) {
    $raw = $null
    try { $raw = Read-FileText $cf.FullName 1000 } catch { }
    $c = $null
    if ($raw -and $raw.Trim()) { try { $c = $raw | ConvertFrom-Json } catch { $c = $null } }
    if (-not $c -or -not $c.PSObject.Properties['slot'] -or -not $c.slot) {
      # Malformed claim: remove only if the same bad content is still there (never a fresh claim
      # an atomic writer just replaced it with).
      try {
        $raw2 = Read-FileText $cf.FullName 1000
        if ($null -ne $raw2 -and $raw2 -eq $raw) { Remove-Item -LiteralPath $cf.FullName -Force -ErrorAction SilentlyContinue }
      } catch { }
      continue
    }
    $n = [int]$c.slot
    $handled[$n] = $true
    $expired = $false
    $reason = 'lease'
    $alive = $null
    if ($c.PSObject.Properties['owner']) { $alive = Test-OwnerAlive $c.owner }
    if ($alive -eq $true) { continue }
    if ($alive -eq $false) { $expired = $true; $reason = 'owner-gone' }
    elseif ($LeaseMin -gt 0) {
      $stamp = [string]$c.at
      if ($c.PSObject.Properties['renewedAt'] -and $c.renewedAt) { $stamp = [string]$c.renewedAt }
      if ($stamp) { try { if (((Get-Date) - [DateTime]::Parse($stamp)).TotalMinutes -gt $LeaseMin) { $expired = $true } } catch { } }
    }
    if (-not $expired) { continue }
    $lock = Lock-Slot $n 2000
    if (-not $lock) { continue }
    $didReap = $false; $reasonNow = $reason
    try {
      $cNow = Read-Json $cf.FullName
      if (-not $cNow -or -not $cNow.PSObject.Properties['slot'] -or [int]$cNow.slot -ne $n) { continue }
      if ([string]$cNow.instance -ne [string]$c.instance) { continue }
      $nowIn = Get-Date
      $aliveN = $null
      if ($cNow.PSObject.Properties['owner']) { $aliveN = Test-OwnerAlive $cNow.owner }
      if ($aliveN -eq $true) { continue }
      $expN = ($aliveN -eq $false)
      $reasonNow = $(if ($aliveN -eq $false) { 'owner-gone' } else { 'lease' })
      if (-not $expN -and $LeaseMin -gt 0) {
        $stampN = [string]$cNow.at
        if ($cNow.PSObject.Properties['renewedAt'] -and $cNow.renewedAt) { $stampN = [string]$cNow.renewedAt }
        if ($stampN) { try { if (($nowIn - [DateTime]::Parse($stampN)).TotalMinutes -gt $LeaseMin) { $expN = $true } } catch { } }
      }
      if (-not $expN) { continue }
      $s = Get-Slot $n
      if ($s.owner -and $s.owner.instance -eq $cNow.instance) {
        $s.owner = $null
        Add-UsedExit $s
        Save-Slot $s
      }
      Remove-Item -LiteralPath $cf.FullName -Force -ErrorAction SilentlyContinue
      if ($cNow.instance) {
        $egPath = Instance-EgressPath ([string]$cNow.instance)
        $eg = Read-Json $egPath
        if ($eg -and $eg.PSObject.Properties['slot'] -and [int]$eg.slot -eq $n) {
          Remove-Item -LiteralPath $egPath -Force -ErrorAction SilentlyContinue
        }
      }
      $released++
      $didReap = $true
    } finally { $lock.Dispose() }
    if ($didReap) { Write-Event 'reap' @{ instance = [string]$c.instance; slot = $n; reason = $reasonNow } }
  }
  foreach ($n in @(Get-SlotNumbers)) {
    if ($handled.ContainsKey($n)) { continue }
    $s = Get-Slot $n
    if (-not $s.owner -or -not $s.owner.instance) { continue }
    # Owner recorded on the slot but no claim file: same rule, owner process first.
    $alive = Test-OwnerAlive $s.owner
    if ($alive -eq $true) { continue }
    $expired = ($alive -eq $false)
    if ($null -eq $alive -and $LeaseMin -gt 0) {
      $stamp = [string]$s.owner.at
      if ($s.owner.PSObject.Properties['renewedAt'] -and $s.owner.renewedAt) { $stamp = [string]$s.owner.renewedAt }
      if ($stamp) { try { if (((Get-Date) - [DateTime]::Parse($stamp)).TotalMinutes -gt $LeaseMin) { $expired = $true } } catch { } }
    }
    if (-not $expired) { continue }
    $lock = Lock-Slot $n 2000
    if (-not $lock) { continue }
    $didRel = $false; $instNow = ''
    try {
      $cur = Get-Slot $n
      if (-not $cur.owner -or -not $cur.owner.instance) { continue }
      $nowIn = Get-Date
      $aliveN = Test-OwnerAlive $cur.owner
      if ($aliveN -eq $true) { continue }
      $expN = ($aliveN -eq $false)
      if ($null -eq $aliveN -and $LeaseMin -gt 0) {
        $stampN = [string]$cur.owner.at
        if ($cur.owner.PSObject.Properties['renewedAt'] -and $cur.owner.renewedAt) { $stampN = [string]$cur.owner.renewedAt }
        if ($stampN) { try { if (($nowIn - [DateTime]::Parse($stampN)).TotalMinutes -gt $LeaseMin) { $expN = $true } } catch { } }
      }
      if (-not $expN) { continue }
      $instNow = [string]$cur.owner.instance
      $cur.owner = $null
      Add-UsedExit $cur
      Save-Slot $cur
      $released++
      $didRel = $true
    } finally { $lock.Dispose() }
    if ($didRel) { Write-Event 'reap' @{ instance = $instNow; slot = $n; reason = 'lease' } }
  }
  Write-Host ('reaped ' + $released + ' claim(s)')
  return 0
}

# Plan item 2: every slot is taken -> one more slot, up to WPOOL_MAX. Shares the 'up' lock, so it
# never races a boot. Exit 0 = the new slot is up, 8 = already at WPOOL_MAX, 3 = it did not come up.
function Invoke-Grow {
  Ensure-Dirs
  $upLock = Lock-Pool 'up' 120000
  if (-not $upLock) { Write-Host 'pool is busy (up running)'; return 4 }
  try {
    $n = [int]$Count + 1
    if ($n -gt $Max) { Write-Host ('pool is at WPOOL_MAX (' + $Max + ')'); Write-Event 'grow-refused' @{ count = [int]$Count; max = $Max }; return 8 }
    if (($PortBase + $n) -gt 65535) { Write-Host 'bad PortBase/Count'; return 1 }
    Ensure-Bins | Out-Null
    # Start-Slot locks the slot for its own short sections; holding another slot lock here would
    # keep it held across the health wait (the lock token is reentrant in this process).
    $ok = $false
    for ($attempt = 1; $attempt -le 3; $attempt++) {
      $r = Start-Slot $n -NewIdentity:($attempt -ge 3) -NextEndpoint:($attempt -ge 2) -WaitSec 25
      if ($r.ok) { $ok = $true; break }
    }
    # Persist the new count only after the slot actually came up. A failed grow leaves
    # pool-config.json (and Count) pointing at the slots that were already configured.
    if ($ok) {
      $cfgExisted = Test-Path -LiteralPath $poolConfigFile
      $cfgPrev = $null
      if ($cfgExisted) { try { $cfgPrev = Read-FileText $poolConfigFile 1000 } catch { } }
      $Count = $n
      try {
        Write-Json $poolConfigFile ([ordered]@{ portBase = [int]$PortBase; count = [int]$Count; writtenAt = (Get-Date).ToString('o') })
      } catch {
        $errMsg = $_.Exception.Message
        try { if ($cfgExisted -and $null -ne $cfgPrev) { Write-FileAtomic $poolConfigFile ([string]$cfgPrev) } } catch { }
        $Count = $n - 1
        $ok = $false
        Write-Event 'grow-config-failed' @{ slot = $n; error = $errMsg }
      }
    }
    Write-Event 'grow' @{ slot = $n; ok = $ok; max = $Max }
    $slots = @(Get-AllSlots)
    Update-Uniqueness $slots
    Write-PoolStatus @(Get-AllSlots)
    Write-Host ('slot ' + $n + $(if ($ok) { ' added' } else { ' did not come up' }))
    if ($ok) { return 0 }
    return 3
  } finally { $upLock.Dispose() }
}
# Plan item 3: what the launcher used to run inline in its own console. Holds startup.lock, runs
# 'up', writes pool\up.rc for the waiting window, then becomes the daemon. Started by 'spawn',
# so it outlives the window that booted the pool.
function Invoke-Boot {
  Ensure-Dirs
  $h = $null
  try { $h = [IO.File]::Open((Join-Path $poolDir 'startup.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
  catch { Write-Host 'another boot is running'; return 0 }
  try {
    $rc = 1
    try { $res = @(Invoke-Up); $rc = [int]$res[-1] } catch { $rc = 1; Write-Event 'error' @{ action = 'boot-up'; error = $_.Exception.Message } }
    try { Write-FileAtomic (Join-Path $poolDir 'up.rc') ([string]$rc) } catch { }
    if (@(0, 2, 3) -contains $rc) { return (Invoke-Daemon) }
    return $rc
  } finally { if ($h) { $h.Dispose() } }
}
# Starts 'boot' or 'daemon' as a detached process (no console, no inherited handles, out of the
# caller's job) and returns at once.
function Invoke-Spawn {
  Ensure-Dirs
  Ensure-Detached
  $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $a = Get-PoolChildArgs $Then 0 $Then
  $newPid = [OpenInfinite.Detached]::Start($ps, $a, $State)
  Write-Event 'spawn' @{ then = $Then; pid = $newPid }
  Write-Host ('spawned ' + $Then + ' pid ' + $newPid)
  return 0
}
# Plan item 6: is the free limit per IP or per range? Reads pool\rotation-history.jsonl.
function Invoke-Stats {
  Ensure-Dirs
  $hist = Join-Path $poolDir 'rotation-history.jsonl'
  if (-not (Test-Path -LiteralPath $hist)) { New-Item -ItemType File -Force -Path $hist | Out-Null }
  $rows = @(Get-Content -LiteralPath $hist -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } } | Where-Object { $_ })
  # v1.8: the tunnels as they are now, with their family, its score and whether it is burned.
  $fams0 = Read-Families
  $now0 = @(Get-AllSlots | Sort-Object slot | ForEach-Object {
    $ip = [string]$_.ip
    $own = '-'; if ($_.owner -and $_.owner.instance) { $own = [string]$_.owner.instance }
    $id = [string]$_.identity
    $wgF = '-'
    $wgN = '-'
    if ($id -eq 'manual') {
      if ([string]$_.wgFile) { $wgF = [string]$_.wgFile }
      $wgN = [string][int]$_.wgCandidates
    }
    [pscustomobject]@{
      Slot = [int]$_.slot; Port = [int]$_.port; IP = $(if ($ip) { $ip } else { '-' }); Family = (Get-Family $ip)
      Score = $(if ($ip) { Get-FamilyScore $ip $fams0 } else { '' }); Burned = [bool]($ip -and (Test-FamilyBad $ip)); Health = [string]$_.health; Owner = $own
      WgFile = $wgF; WgCandidates = $wgN
    }
  })
  if ($now0.Count) {
    Write-Host 'tunnels now (family = h1:h2:*:h4::suffix; score: +1 per exit that lasted, -1 per quick limit, newest counts twice):'
    $now0 | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
  }
  $quick = 180
  $calSt = $null
  try { $calSt = Get-QuotaCalendar } catch { }
  $byPrefix = @($rows | Where-Object { $_.beforePrefix } | Group-Object beforePrefix | ForEach-Object {
    $lived = @($_.Group | Where-Object { [int]$_.livedSec -ge 0 } | ForEach-Object { [int]$_.livedSec } | Sort-Object)
    $med = -1; if ($lived.Count) { $med = $lived[[int][Math]::Floor($lived.Count / 2)] }
    $revCount = @($_.Group | Where-Object { [int]$_.livedSec -ge 300 }).Count
    $qtl = '-'
    try {
      $prefs = Get-CalField $calSt 'prefixes'
      $pe = Get-CalField $prefs $_.Name
      if ($pe -and [int](Get-CalField $pe 'samples') -gt 0 -and [double](Get-CalField $pe 'p10Sec') -ge 0) {
        $qh = [int][Math]::Round([double](Get-CalField $pe 'p10Sec') / 3600.0)
        if ($qh -lt 1) { $qh = 1 }
        if ($qh -gt 168) { $qh = 168 }
        if ([int]$BurnedTtlHours -gt 0 -and $qh -gt [int]$BurnedTtlHours) { $qh = [int]$BurnedTtlHours }
        $qtl = [string]$qh + 'h'
      }
    } catch { }
    [pscustomobject]@{ Prefix = $_.Name; Rotations = $_.Count; QuickRepeats = @($lived | Where-Object { $_ -lt $quick }).Count; MedianLivedSec = $med; Revives = $revCount; QuotaTTL = $qtl }
  } | Sort-Object Rotations -Descending)
  Write-Host ('rotations recorded: ' + $rows.Count + '   distinct /64 left: ' + $byPrefix.Count)
  $byPrefix | Select-Object -First 15 | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
  $gSt = Get-CalField $calSt 'global'
  if ($gSt) {
    $gsN = [int](Get-CalField $gSt 'samples')
    $gp10 = [double](Get-CalField $gSt 'p10Sec')
    $gmed = [double](Get-CalField $gSt 'medianSec')
    $gp10h = '-'; if ($gsN -gt 0 -and $gp10 -ge 0) { $gp10h = [string]([Math]::Round($gp10 / 3600.0, 1)) }
    $gmedh = '-'; if ($gsN -gt 0 -and $gmed -ge 0) { $gmedh = [string]([Math]::Round($gmed / 3600.0, 1)) }
    Write-Host ('quota calendar (global): samples=' + $gsN + ' p10=' + $gp10h + 'h median=' + $gmedh + 'h ttl=' + [int](Get-QuotaTtlHours) + 'h' + $(if ($QuotaTtlAuto) { ' (auto)' } else { ' (fixed)' }))
  }
  $exSt = $null
  try { $exSt = Test-PoolExhausted } catch { }
  if ($exSt) {
    $exNf = '-'; if ([string]$exSt.nextFreeAt) { $exNf = [string]$exSt.nextFreeAt }
    $exAvailSt = 0
    if ($exSt.PSObject.Properties['available64']) { $exAvailSt = [int]$exSt.available64 }
    elseif ($exSt.PSObject.Properties['available']) { $exAvailSt = [int]$exSt.available }
    Write-Host ('pool diagnostics: free /64=' + $exAvailSt + ' nextFreeAt=' + $exNf + ' (exhaustion gate: rotate-dry, horizonMin=' + [int]$ExhaustHorizonMin + ')')
  }
  $quickTotal = @($rows | Where-Object { [int]$_.livedSec -ge 0 -and [int]$_.livedSec -lt $quick }).Count
  $sharedQuick = @($byPrefix | Where-Object { $_.QuickRepeats -ge 2 }).Count
  Write-Host ('exits left within ' + $quick + ' s: ' + $quickTotal + '   /64 with 2+ quick repeats: ' + $sharedQuick)
  # v1.11: this hint used to require WPOOL_FAMILY_DEDUPE -ne 1, and the default is 1, so it never
  # showed. The key that matters is the /64, and since 1.11 it is the default.
  $same64Rows = @($rows | Where-Object { $_.PSObject.Properties['same64'] -and [int]$_.same64 -gt 0 })
  $same64Tries = 0
  foreach ($r in $same64Rows) { $same64Tries += [int]$r.same64 }
  if ($same64Rows.Count -and $DedupePrefix -eq 64) {
    Write-Host ('same /64 refused during rotation: ' + $same64Tries + ' attempt(s) in ' + $same64Rows.Count + ' rotation(s); the pool already demands a new /64')
  } elseif ($same64Rows.Count) {
    Write-Host ('same /64 refused during rotation: ' + $same64Tries + ' attempt(s); WPOOL_DEDUPE_PREFIX is ' + $DedupePrefix + ' (64 is the default since 1.11)')
  }
  if ($sharedQuick -ge 2 -and $DedupePrefix -ne 64) { Write-Host 'hint: the limit seems to follow the /64; set WPOOL_DEDUPE_PREFIX=64 (default since 1.11)' }
  if ($quickTotal -gt 20 -and $DedupePrefix -eq 64) { Write-Host 'hint: run diagnose to tell an IP-bound limit from a time-bound one' }
  $fams = Read-Families
  if ($fams.Count) {
    Write-Host ''
    Write-Host ('exit families (quick = limit back within ' + $FamQuickSec + ' s, good = lasted ' + $FamGoodSec + ' s+, last ' + $BurnedTtlHours + ' h; burned = 2+ quick and the last two were quick):')
    $frows = foreach ($k in @($fams.Keys | Sort-Object)) {
      $c = Get-FamilyCounts $k $fams
      [pscustomobject]@{ Family = $k; Quick = $c.quick; Good = $c.good; Burned = [bool]$c.burned }
    }
    $frows | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
  }
  return 0
}

# ---- diagnose (v1.11) ---------------------------------------------------------------------------
# Answers the one question the rotation depends on: does the free limit follow the exit IP, or a
# clock? It splits every measured exit in rotation-history.jsonl into "never seen before" and
# "already used", then compares how many of each died within QUICK seconds. Measured 2026-12-15 on
# this machine: fresh 2/270 quick (0.7%), reused 197/1409 quick (14%) - the limit follows the IP,
# and the pool was rotating back into exits (and /64s) it had already spent.
function Invoke-Diagnose {
  Ensure-Dirs
  $hist = Join-Path $poolDir 'rotation-history.jsonl'
  if (-not (Test-Path -LiteralPath $hist)) { Write-Host ('no history yet: ' + $hist); return 0 }
  $rows = @(Get-Content -LiteralPath $hist -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } } | Where-Object { $_ })
  if (-not $rows.Count) { Write-Host ('rotation-history.jsonl is empty: ' + $hist); return 0 }
  $quick = 60
  $seen = New-Object 'System.Collections.Generic.HashSet[string]'
  $fresh = @(); $reused = @()
  $same64Rows = 0; $same64Tries = 0; $noCause = 0; $withCause = 0
  foreach ($r in $rows) {
    $b = [string]$r.before; $a = [string]$r.after
    $l = -1
    if ($r.PSObject.Properties['livedSec'] -and $null -ne $r.livedSec) { $l = [int]$r.livedSec }
    if ($r.PSObject.Properties['same64'] -and [int]$r.same64 -gt 0) { $same64Rows++; $same64Tries += [int]$r.same64 }
    if ($r.PSObject.Properties['cause'] -and [string]$r.cause) { $withCause++ } else { $noCause++ }
    if ($b -and $l -ge 0) {
      if ($seen.Contains($b)) { $reused += $l } else { $fresh += $l }
    }
    if ($b) { [void]$seen.Add($b) }
    if ($a) { [void]$seen.Add($a) }
  }
  $freshQuick = @($fresh | Where-Object { $_ -lt $quick }).Count
  $reusedQuick = @($reused | Where-Object { $_ -lt $quick }).Count
  $freshPct = -1; if ($fresh.Count) { $freshPct = [int][Math]::Round(100.0 * $freshQuick / $fresh.Count) }
  $reusedPct = -1; if ($reused.Count) { $reusedPct = [int][Math]::Round(100.0 * $reusedQuick / $reused.Count) }
  $freshMed = -1; if ($fresh.Count) { $fs = @($fresh | Sort-Object); $freshMed = $fs[[int][Math]::Floor($fs.Count / 2)] }
  $reusedMed = -1; if ($reused.Count) { $rs = @($reused | Sort-Object); $reusedMed = $rs[[int][Math]::Floor($rs.Count / 2)] }

  Write-Host ('rotation history: ' + $rows.Count + ' lines   dedupe key: /' + $(if ($DedupePrefix -eq 64) { '64' } else { '128 (full address)' }))
  Write-Host ''
  Write-Host ('does the limit follow the exit IP? (an exit that dies within ' + $quick + ' s of the rotation means the limit came straight back)')
  $tbl = @(
    [pscustomobject]@{ Exit = 'never seen before'; Samples = $fresh.Count; Quick = $freshQuick; QuickPct = $(if ($freshPct -lt 0) { '-' } else { [string]$freshPct + '%' }); MedianSec = $freshMed }
    [pscustomobject]@{ Exit = 'already used'; Samples = $reused.Count; Quick = $reusedQuick; QuickPct = $(if ($reusedPct -lt 0) { '-' } else { [string]$reusedPct + '%' }); MedianSec = $reusedMed }
  )
  $tbl | Format-Table -AutoSize | Out-String -Width 200 | Write-Host

  # Bursts: rotations that pile up in a short window. 10 min, worst window first.
  $stamped = @($rows | Where-Object { $_.at } | ForEach-Object { [pscustomobject]@{ t = [DateTime]::Parse([string]$_.at); p = [string]$_.afterPrefix; l = [int]$_.livedSec } } | Sort-Object t)
  $worst = 0; $worstAt = $null; $worstPrefixes = 0
  for ($i = 0; $i -lt $stamped.Count; $i++) {
    $end = $stamped[$i].t.AddMinutes(10)
    $win = @($stamped[$i..($stamped.Count - 1)] | Where-Object { $_.t -lt $end })
    if ($win.Count -gt $worst) {
      $worst = $win.Count
      $worstAt = $stamped[$i].t
      $worstPrefixes = @($win | Where-Object { $_.p } | Select-Object -ExpandProperty p -Unique).Count
    }
  }
  if ($worst -ge 3) {
    Write-Host ('worst burst: ' + $worst + ' rotations in 10 min, on ' + $worstPrefixes + ' different /64, starting ' + $worstAt.ToString('yyyy-MM-dd HH:mm:ss'))
  }

  Write-Host ''
  if ($same64Rows -gt 0) {
    Write-Host ('same /64 refused: ' + $same64Tries + ' attempt(s) over ' + $same64Rows + ' rotation(s)' + $(if ($DedupePrefix -eq 64) { ' (rejected by the current key)' } else { ' (the pool still accepts a new address inside the old /64)' }))
  } else {
    Write-Host 'same /64 refused: none recorded (only rotations from warp-pool 1.11 onwards carry this)'
  }
  Write-Host ('rotation cause recorded: ' + $withCause + ' with cause, ' + $noCause + ' without (only 1.11 onwards carry it)')

  Write-Host ''
  $verdict = 'inconclusive'
  if ($fresh.Count -ge 20 -and $freshPct -ge 0 -and $reusedPct -ge 0) {
    if ($freshPct -le 5 -and $reusedPct -ge 10) { $verdict = 'ip' }
    elseif ($freshPct -ge 30) { $verdict = 'time' }
    else { $verdict = 'mixed' }
  }
  switch ($verdict) {
    'ip' {
      Write-Host ('VERDICT: the limit follows the exit IP. A /64 nobody used yet came back in ' + $freshPct + '% of the cases; an exit already used, in ' + $reusedPct + '%.')
      Write-Host '  Rotating works as long as the new exit is really new. Keep WPOOL_DEDUPE_PREFIX=64 and look at "same /64 refused" above: if it is 0 and exits still burn, the rotation is not reaching a new /64.'
    }
    'time' {
      Write-Host ('VERDICT: the limit is not tied to the address. A /64 nobody used yet still came back in ' + $freshPct + '% of the cases.')
      Write-Host '  Rotating cannot fix this: the quota follows the account or a clock. Prefer switching model (LIMIT_ACTION=provider) or waiting for the reset.'
    }
    'mixed' {
      Write-Host ('VERDICT: mixed. Fresh exits come back in ' + $freshPct + '%, reused in ' + $reusedPct + '%. Freshness helps but is not the whole story.')
      Write-Host '  Keep the /64 key, and run diagnose again after a day to see which way it moves.'
    }
    default {
      Write-Host ('VERDICT: inconclusive - ' + $fresh.Count + ' fresh exit(s) and ' + $reused.Count + ' reused, need 20 of each.')
      Write-Host '  Rotate a few times through the launcher and run diagnose again.'
    }
  }
  $calD = $null
  try { $calD = Get-QuotaCalendar } catch { }
  $gD = Get-CalField $calD 'global'
  if ($gD -and [int](Get-CalField $gD 'samples') -ge 8) {
    $p10D = [double](Get-CalField $gD 'p10Sec')
    $medD = [double](Get-CalField $gD 'medianSec')
    Write-Host ''
    Write-Host ('VERDICT (clock): the quota resets on a clock. ' + [int](Get-CalField $gD 'samples') + ' hit->revive samples: p10 ' + [Math]::Round($p10D / 3600.0, 1) + ' h, median ' + [Math]::Round($medD / 3600.0, 1) + ' h.')
    Write-Host ('  Global quota TTL: ' + [int](Get-QuotaTtlHours) + ' h ' + $(if ($QuotaTtlAuto) { '(active: WPOOL_QUOTA_TTL_HOURS=auto)' } else { '(inactive: WPOOL_QUOTA_TTL_HOURS is fixed at ' + [int]$QuotaTtlHours + ' h)' }) + '.')
  }
  $exD = $null
  try { $exD = Test-PoolExhausted } catch { }
  if ($exD) {
    $exDnf = 'none'; if ([string]$exD.nextFreeAt) { $exDnf = [string]$exD.nextFreeAt }
    $exDavail = 0
    if ($exD.PSObject.Properties['available64']) { $exDavail = [int]$exD.available64 }
    elseif ($exD.PSObject.Properties['available']) { $exDavail = [int]$exD.available }
    $dryD = $null
    try { $dryD = Test-RotateDry } catch { $dryD = $null }
    $dryTxt = 'n/a'
    if ($dryD) {
      $dryTxt = $(if ([bool]$dryD.dry) { 'dry' } else { 'not dry' }) + ' (' + [int]$dryD.tries + ' tries, fresh=' + [int]$dryD.fresh + ' in ' + [int]$dryD.windowMin + ' min)'
    }
    Write-Host ''
    Write-Host ('VERDICT (pool diagnostics): free /64=' + $exDavail + '; nextFreeAt: ' + $exDnf + '; rotation gate: ' + $dryTxt + '; horizon: ' + [int]$ExhaustHorizonMin + ' min.')
  }
  return 0
}

# ---- dashboard (v1.6) ---------------------------------------------------------------------------
# pool\dashboard.html: one self-contained page with the tunnels, the IP families and the latest
# rotations, swaps and events. 'dashboard' writes it and opens it; the daemon rewrites it every
# cycle, and the page reloads itself every 30 s, so an open tab stays current.
function HtmlEnc([string]$s) { return [Net.WebUtility]::HtmlEncode([string]$s) }
function Fmt-Ago($when) {
  if (-not $when) { return '-' }
  try { $d = (Get-Date) - [DateTime]::Parse([string]$when) } catch { return '-' }
  if ($d.TotalSeconds -lt 90) { return ([int]$d.TotalSeconds).ToString() + ' s' }
  if ($d.TotalMinutes -lt 90) { return ([int]$d.TotalMinutes).ToString() + ' min' }
  if ($d.TotalHours -lt 48) { return ([int]$d.TotalHours).ToString() + ' h' }
  return ([int]$d.TotalDays).ToString() + ' d'
}
function Fmt-Sec([int]$s) {
  if ($s -lt 0) { return '-' }
  if ($s -lt 120) { return $s.ToString() + ' s' }
  return ([Math]::Round($s / 60.0, 1)).ToString([Globalization.CultureInfo]::InvariantCulture) + ' min'
}
function Read-JsonLines([string]$path, [int]$last) {
  if (-not (Test-Path -LiteralPath $path)) { return @() }
  $lines = @()
  try { $lines = @(Get-Content -LiteralPath $path -Tail $last -Encoding UTF8) } catch { return @() }
  return @($lines | Where-Object { $_ -and $_.Trim() } | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } } | Where-Object { $_ })
}
function Kpi([string]$label, [string]$value, [string]$tag) {
  return '<div class="kpi ' + $tag + '"><div class="v">' + (HtmlEnc $value) + '</div><div class="l">' + (HtmlEnc $label) + '</div></div>'
}
# v1.8: how long each exit lasted, as two inline SVG charts (no script, no library):
# a timeline of every rotation of the last 7 days (y = minutes the old IP lasted, sqrt scale,
# capped at 40 min; red = limit back in under 2 min, green = lasted 5 min+) and the median
# lifetime per family. Colors come from the page tokens, so dark mode follows.
function Get-LifetimeCharts {
  $inv = [Globalization.CultureInfo]::InvariantCulture
  $rows = @(Read-JsonLines (Join-Path $poolDir 'rotation-history.jsonl') 600)
  $now = Get-Date
  $pts = @()
  foreach ($h in $rows) {
    $lv = -1; try { $lv = [int]$h.livedSec } catch { }
    if ($lv -lt 0) { continue }
    $at = $null; try { $at = [DateTime]::Parse([string]$h.at) } catch { continue }
    if (($now - $at).TotalDays -gt 7) { continue }
    $pts += [pscustomobject]@{ at = $at; lv = $lv; fam = (Get-Family ([string]$h.before)); swap = [bool]($h.PSObject.Properties['swap'] -and $h.swap) }
  }
  if (-not $pts.Count) { return '<div class="card pad sub">Sem trocas nos &uacute;ltimos 7 dias.</div>' }
  # Timeline
  $W = 640; $H = 220; $L = 44; $R = 12; $T = 12; $B = 28
  $t0 = ($pts | Measure-Object -Property at -Minimum).Minimum
  $t1 = $now
  $span = [Math]::Max(1.0, ($t1 - $t0).TotalSeconds)
  $capMin = 40.0
  function Y([double]$min) { $v = [Math]::Sqrt([Math]::Min($capMin, [Math]::Max(0, $min)) / $capMin); return $T + ($H - $T - $B) * (1 - $v) }
  $sb = New-Object Text.StringBuilder
  [void]$sb.Append('<svg viewBox="0 0 ' + $W + ' ' + $H + '" role="img" aria-label="Dura&ccedil;&atilde;o de cada IP nos &uacute;ltimos 7 dias">')
  foreach ($m in @(0, 2, 5, 10, 20, 40)) {
    $y = (Y $m).ToString('0.#', $inv)
    $cls = $(if ($m -eq 2 -or $m -eq 5) { 'gl ref' } else { 'gl' })
    [void]$sb.Append('<line class="' + $cls + '" x1="' + $L + '" x2="' + ($W - $R) + '" y1="' + $y + '" y2="' + $y + '"/><text class="ax" x="' + ($L - 6) + '" y="' + $y + '" dy="3" text-anchor="end">' + $m + ' min</text>')
  }
  # x labels: start, middle, now
  foreach ($f in @(0.0, 0.5, 1.0)) {
    $tt = $t0.AddSeconds($span * $f)
    $x = ($L + ($W - $L - $R) * $f).ToString('0.#', $inv)
    $anchor = $(if ($f -eq 0) { 'start' } elseif ($f -eq 1) { 'end' } else { 'middle' })
    [void]$sb.Append('<text class="ax" x="' + $x + '" y="' + ($H - 8) + '" text-anchor="' + $anchor + '">' + $tt.ToString('dd/MM HH:mm') + '</text>')
  }
  foreach ($p in $pts) {
    $x = ($L + ($W - $L - $R) * (($p.at - $t0).TotalSeconds / $span)).ToString('0.#', $inv)
    $y = (Y ($p.lv / 60.0)).ToString('0.#', $inv)
    $cls = $(if ($p.lv -lt $FamQuickSec) { 'pt bad' } elseif ($p.lv -ge $FamGoodSec) { 'pt ok' } else { 'pt warn' })
    $shape = $(if ($p.swap) { '<rect class="' + $cls + '" x="' + ([double]$x - 4).ToString('0.#', $inv) + '" y="' + ([double]$y - 4).ToString('0.#', $inv) + '" width="8" height="8">' } else { '<circle class="' + $cls + '" cx="' + $x + '" cy="' + $y + '" r="4">' })
    $end = $(if ($p.swap) { '</rect>' } else { '</circle>' })
    [void]$sb.Append($shape + '<title>' + (HtmlEnc ($p.at.ToString('dd/MM HH:mm') + ' - ' + $p.fam + ' - durou ' + (Fmt-Sec $p.lv) + $(if ($p.swap) { ' (troca instantanea)' } else { '' }))) + '</title>' + $end)
  }
  [void]$sb.Append('</svg>')
  $timeline = $sb.ToString()
  # Median per family (top 8 by number of rotations)
  $groups = @($pts | Group-Object fam | Sort-Object Count -Descending | Select-Object -First 8)
  $bw = 640; $rowH = 24; $bl = 190; $bh = $rowH * $groups.Count + 8
  $sb2 = New-Object Text.StringBuilder
  [void]$sb2.Append('<svg viewBox="0 0 ' + $bw + ' ' + $bh + '" role="img" aria-label="Dura&ccedil;&atilde;o mediana por fam&iacute;lia">')
  $i = 0
  foreach ($g in $groups) {
    $vals = @($g.Group | ForEach-Object { $_.lv } | Sort-Object)
    $med = $vals[[int][Math]::Floor($vals.Count / 2)]
    $frac = [Math]::Sqrt([Math]::Min($capMin, $med / 60.0) / $capMin)
    $w = [Math]::Max(2, ($bw - $bl - 90) * $frac)
    $y = 4 + $i * $rowH
    $cls = $(if ($med -lt $FamQuickSec) { 'bar bad' } elseif ($med -ge $FamGoodSec) { 'bar ok' } else { 'bar warn' })
    [void]$sb2.Append('<text class="lab" x="' + ($bl - 8) + '" y="' + ($y + 15) + '" text-anchor="end">' + (HtmlEnc $g.Name) + '</text>')
    [void]$sb2.Append('<rect class="' + $cls + '" x="' + $bl + '" y="' + ($y + 4) + '" width="' + $w.ToString('0.#', $inv) + '" height="14" rx="3"><title>' + (HtmlEnc ($g.Name + ': mediana ' + (Fmt-Sec $med) + ' em ' + $vals.Count + ' trocas')) + '</title></rect>')
    [void]$sb2.Append('<text class="val" x="' + ($bl + $w + 6).ToString('0.#', $inv) + '" y="' + ($y + 15) + '">' + (Fmt-Sec $med) + ' &middot; ' + $vals.Count + 'x</text>')
    $i++
  }
  [void]$sb2.Append('</svg>')
  $legend = '<div class="legend"><span><i class="dot bad"></i>voltou ao limite em menos de 2 min</span><span><i class="dot warn"></i>2 a 5 min</span><span><i class="dot ok"></i>durou 5 min ou mais</span><span><i class="sq"></i>troca instant&acirc;nea</span></div>'
  return '<div class="charts"><div class="card pad"><div class="ct">Cada troca dos &uacute;ltimos 7 dias (quanto o IP antigo durou)</div>' + $timeline + $legend + '</div><div class="card pad"><div class="ct">Dura&ccedil;&atilde;o mediana por fam&iacute;lia (&uacute;ltimos 7 dias)</div>' + $sb2.ToString() + '</div></div>'
}
function Write-Dashboard {
  $fams = Read-Families
  $slots = @(Get-AllSlots | Sort-Object slot)
  $now = Get-Date
  # Tunnels
  $rowsS = New-Object Text.StringBuilder
  $famsUp = @{}
  foreach ($s in $slots) {
    $ip = [string]$s.ip
    $fam = Get-Family $ip
    $bad = ($ip -and (Test-FamilyBad $ip))
    $selfB = ($ip -and (Test-IpBurnedInSlot $s $ip))
    $score = ''
    if ($ip) { $score = [string](Get-FamilyScore $ip $fams) }
    $owner = '-'
    if ($s.owner -and $s.owner.instance) {
      $owner = [string]$s.owner.instance
      if ((Test-OwnerAlive $s.owner) -eq $false) { $owner += ' (fechada)' }
    }
    if ($s.health -eq 'up' -and $fam) { $famsUp[$fam] = 1 }
    $tag = 'ok'; $stateLbl = 'boa'
    if ($s.health -ne 'up') { $tag = 'down'; $stateLbl = [string]$s.health }
    elseif ($bad) { $tag = 'bad'; $stateLbl = 'queimada' }
    elseif ($selfB) { $tag = 'warn'; $stateLbl = 'IP recem-queimado' }
    $since = '-'
    if ($s.PSObject.Properties['ipSince'] -and $s.ipSince) { $since = Fmt-Ago $s.ipSince }
    [void]$rowsS.Append('<tr><td class="n">' + $s.slot + '</td><td class="n">' + $s.port + '</td><td class="mono">' + (HtmlEnc $ip) + '</td><td class="mono">' + (HtmlEnc $fam) + '</td><td class="n">' + $score + '</td><td><span class="pill ' + $tag + '">' + (HtmlEnc $stateLbl) + '</span></td><td>' + (HtmlEnc $owner) + '</td><td>' + (HtmlEnc ([string]$s.colo)) + '</td><td class="n">' + $since + '</td><td class="n">' + (Fmt-Ago $s.verifiedAt) + '</td></tr>')
  }
  # Families, best first
  $famRows = @()
  foreach ($k in @($fams.Keys)) {
    $c = Get-FamilyCounts $k $fams
    $o = @(Get-FamilyOutcomes $k $fams)
    $score = 0
    foreach ($x in $o) { if ($x.k -eq 'good') { $score++ } else { $score-- } }
    if ($o.Count) { if ($o[-1].k -eq 'good') { $score++ } else { $score-- } }
    $lastT = ''
    if ($o.Count) { $lastT = $o[-1].t.ToString('o') }
    $famRows += [pscustomobject]@{ f = $k; q = $c.quick; g = $c.good; b = [bool]$c.burned; score = $score; last = $lastT; inUse = $famsUp.ContainsKey($k) }
  }
  $rowsF = New-Object Text.StringBuilder
  foreach ($r in @($famRows | Sort-Object @{ Expression = 'score'; Descending = $true }, f)) {
    $tag = 'warn'; $lbl = 'incerta'
    if ($r.b) { $tag = 'bad'; $lbl = 'queimada' } elseif ($r.score -gt 0) { $tag = 'ok'; $lbl = 'boa' }
    $use = ''
    if ($r.inUse) { $use = 'sim' }
    [void]$rowsF.Append('<tr><td class="mono">' + (HtmlEnc $r.f) + '</td><td class="n">' + $r.score + '</td><td class="n">' + $r.g + '</td><td class="n">' + $r.q + '</td><td><span class="pill ' + $tag + '">' + $lbl + '</span></td><td>' + $use + '</td><td class="n">' + (Fmt-Ago $r.last) + '</td></tr>')
  }
  # Rotations, newest first
  $hist = @(Read-JsonLines (Join-Path $poolDir 'rotation-history.jsonl') 40)
  [array]::Reverse($hist)
  $rowsR = New-Object Text.StringBuilder
  $lived24 = @(); $swaps24 = 0; $quick24 = 0
  foreach ($h in $hist) {
    $age = 999999
    try { $age = ($now - [DateTime]::Parse([string]$h.at)).TotalHours } catch { }
    $lv = -1
    try { $lv = [int]$h.livedSec } catch { }
    $isSwap = [bool]($h.PSObject.Properties['swap'] -and $h.swap)
    if ($age -lt 24) {
      if ($lv -ge 0) { $lived24 += $lv; if ($lv -lt $FamQuickSec) { $quick24++ } }
      if ($isSwap) { $swaps24++ }
    }
    $how = 'troca no proprio tunel'
    if ($isSwap) { $how = 'troca instantanea para o slot ' + $h.swap }
    $tag = 'warn'
    if ($lv -ge 0 -and $lv -lt $FamQuickSec) { $tag = 'bad' } elseif ($lv -ge $FamGoodSec) { $tag = 'ok' }
    [void]$rowsR.Append('<tr><td class="n">' + (Fmt-Ago $h.at) + '</td><td class="n">' + $h.slot + '</td><td class="mono">' + (HtmlEnc (Get-Family ([string]$h.before))) + '</td><td class="mono">' + (HtmlEnc (Get-Family ([string]$h.after))) + '</td><td class="n"><span class="pill ' + $tag + '">' + (Fmt-Sec $lv) + '</span></td><td>' + (HtmlEnc ([string]$h.reason)) + '</td><td>' + $how + '</td></tr>')
  }
  # Events worth seeing
  $want = @('swap', 'burned-replace', 'burned-replace-failed', 'family-collision', 'family-dedupe-failed', 'family-burned', 'exit-refused', 'rotate', 'rotate-failed', 'daemon-restart', 'daemon-restart-failed', 'claim', 'release', 'reap', 'families-seeded', 'daemon-start')
  $ev = @(Read-JsonLines $eventsFile 400 | Where-Object { $want -contains [string]$_.type } | Select-Object -Last 30)
  [array]::Reverse($ev)
  $rowsE = New-Object Text.StringBuilder
  foreach ($e in $ev) {
    $d = ''
    if ($e.data) { $d = (@($e.data.PSObject.Properties | ForEach-Object { $_.Name + '=' + [string]$_.Value }) -join '  ') }
    [void]$rowsE.Append('<tr><td class="n">' + (Fmt-Ago $e.timestamp) + '</td><td>' + (HtmlEnc ([string]$e.type)) + '</td><td class="mono small">' + (HtmlEnc $d) + '</td></tr>')
  }
  # v1.12: the /64 map. The quota follows the prefix, so this is the view that answers "how many
# free exits are left" at 24 slots: one row per /64 seen in the last 72 h, how many times it came
# back, how often it died in under 2 min, and whether it serves a slot right now.
$map = @{}
foreach ($h in @(Read-JsonLines (Join-Path $poolDir 'rotation-history.jsonl') 4000)) {
  $t = $null
  try { $t = [DateTime]::Parse([string]$h.at) } catch { continue }
  if ($t -lt $now.AddHours(-72)) { continue }
  $pfx = ''
  if ($h.PSObject.Properties['afterPrefix'] -and $h.afterPrefix) { $pfx = [string]$h.afterPrefix }
  elseif ($h.after) { $pfx = Get-Prefix64 ([string]$h.after) }
  if (-not $pfx) { continue }
  $e = $map[$pfx]
  if (-not $e) {
    $e = @{ pfx = $pfx; n = 0; quick = 0; last = $t.ToString('o'); slots = 0; burned = $false }
    $map[$pfx] = $e
  }
  $e.n++
  $lv = -1
  try { $lv = [int]$h.livedSec } catch { }
  if ($lv -ge 0 -and $lv -lt $FamQuickSec) { $e.quick++ }
  if ($t -gt [DateTime]::Parse([string]$e.last)) { $e.last = $t.ToString('o') }
}
$quotaUp = 0
foreach ($s in $slots) {
  if (-not $s.ip) { continue }
  $pfx = Get-Prefix64 ([string]$s.ip)
  if (-not $pfx) { continue }
  $e = $map[$pfx]
  if (-not $e) {
    $e = @{ pfx = $pfx; n = 0; quick = 0; last = $null; slots = 0; burned = $false }
    $map[$pfx] = $e
  }
  if ($s.health -eq 'up') { $e.slots++ }
  if (Test-FamilyBad ([string]$s.ip)) { $e.burned = $true }
}
$quotaUp = @($map.Values | Where-Object { $_.slots -gt 0 }).Count
$rowsQ = New-Object Text.StringBuilder
$inUse = @($map.Values | Where-Object { $_.slots -gt 0 } | Sort-Object { $_.pfx })
$seen = @($map.Values | Where-Object { $_.slots -le 0 } | Sort-Object @{ Expression = { $_.n }; Descending = $true }, @{ Expression = { $_.last }; Descending = $true })
foreach ($e in @($inUse + @($seen | Select-Object -First ([Math]::Max(0, 40 - $inUse.Count))))) {
  $tag = 'warn'; $lbl = 'vista'
  if ($e.slots -gt 0) { $tag = 'ok'; $lbl = 'em uso' }
  if ($e.burned) { $tag = 'bad'; $lbl = 'queimada' }
  $rate = '-'
  if ($e.n -gt 0) { $rate = [string]([int][Math]::Round(100 * $e.quick / $e.n)) + '%' }
  [void]$rowsQ.Append('<tr><td class="mono">' + (HtmlEnc ([string]$e.pfx)) + '</td><td><span class="pill ' + $tag + '">' + $lbl + '</span></td><td class="n">' + $e.slots + '</td><td class="n">' + $e.n + '</td><td class="n">' + $rate + '</td><td class="n">' + (Fmt-Ago $e.last) + '</td></tr>')
}
# Summary
  $up = @($slots | Where-Object { $_.health -eq 'up' -and $_.ip })
  $burnedUp = @($up | Where-Object { Test-FamilyBad ([string]$_.ip) }).Count
  $med = '-'
  if ($lived24.Count) { $sorted = @($lived24 | Sort-Object); $med = Fmt-Sec ([int]$sorted[[int][Math]::Floor($sorted.Count / 2)]) }
  $daemonOn = $false
  try {
    $fs = [IO.File]::Open($daemonLock, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    $fs.Dispose()
  } catch { $daemonOn = $true }
  if (-not (Test-Path -LiteralPath $daemonLock)) { $daemonOn = $false }
  $tUp = 'warn'; if ($up.Count -eq $slots.Count -and $slots.Count -gt 0) { $tUp = 'ok' }
  $tFam = 'warn'; if ($famsUp.Count -ge $up.Count) { $tFam = 'ok' }
  $tBurn = 'bad'; if ($burnedUp -eq 0) { $tBurn = 'ok' }
  $tQuick = 'warn'; if ($quick24 -eq 0) { $tQuick = 'ok' }
  $vD = 'parado'; $tD = 'bad'; if ($daemonOn) { $vD = 'rodando'; $tD = 'ok' }
  $k = (Kpi 'tuneis no ar' ($up.Count.ToString() + ' / ' + $slots.Count) $tUp) +
(Kpi 'cotas vivas (uma por /64)' ($quotaUp.ToString()) $tFam) +
       (Kpi 'familias diferentes em uso' ($famsUp.Count.ToString()) $tFam) +
       (Kpi 'tuneis em familia queimada' ($burnedUp.ToString()) $tBurn) +
       (Kpi 'trocas instantaneas (24 h)' ($swaps24.ToString()) '') +
       (Kpi 'quedas rapidas (24 h)' ($quick24.ToString()) $tQuick) +
       (Kpi 'duracao mediana de um IP (24 h)' $med '') +
       (Kpi 'vigia' $vD $tD)
  $css = @'
:root{--bg:#f6f7f9;--card:#fff;--fg:#1d2330;--mut:#667085;--line:#e4e7ec;--ok:#0f7b4f;--okb:#e3f5ec;--bad:#b42318;--badb:#fde8e6;--warn:#9a6700;--warnb:#fdf3d7;--down:#475467;--downb:#eef0f3}
@media (prefers-color-scheme: dark){:root{--bg:#0f1218;--card:#171b23;--fg:#e6e9ef;--mut:#98a2b3;--line:#262c38;--ok:#4ade9b;--okb:#12301f;--bad:#ff8a80;--badb:#3a1614;--warn:#f5c451;--warnb:#33290e;--down:#a3acbb;--downb:#232833}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--fg);font:14px/1.45 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif}
main{max-width:1200px;margin:0 auto;padding:20px 16px 40px}h1{font-size:20px;margin:0 0 2px}h2{font-size:15px;margin:26px 0 8px}
.sub{color:var(--mut);font-size:12.5px}.kpis{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:10px;margin-top:16px}
.kpi{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:10px 12px}.kpi .v{font-size:22px;font-weight:650}.kpi .l{color:var(--mut);font-size:12px}
.kpi.ok .v{color:var(--ok)}.kpi.bad .v{color:var(--bad)}.kpi.warn .v{color:var(--warn)}
.card{background:var(--card);border:1px solid var(--line);border-radius:10px;overflow-x:auto}
table{border-collapse:collapse;width:100%}th,td{padding:7px 10px;border-bottom:1px solid var(--line);text-align:left;white-space:nowrap}
th{font-size:12px;color:var(--mut);font-weight:600}tr:last-child td{border-bottom:0}td.n{text-align:right;font-variant-numeric:tabular-nums}
.mono{font-family:ui-monospace,Consolas,monospace;font-size:12.5px}.small{font-size:11.5px;white-space:normal;color:var(--mut)}
.pill{display:inline-block;padding:1px 8px;border-radius:99px;font-size:12px;font-weight:600}
.charts{display:grid;grid-template-columns:repeat(auto-fit,minmax(320px,1fr));gap:12px}.pad{padding:12px 14px}.ct{font-size:12.5px;color:var(--mut);margin-bottom:6px}svg{width:100%;height:auto;display:block}.gl{stroke:var(--line);stroke-width:1}.gl.ref{stroke-dasharray:3 3;stroke:var(--mut);opacity:.5}.ax,.lab,.val{fill:var(--mut);font-size:12px;font-family:system-ui,sans-serif}.lab{fill:var(--fg);font-family:ui-monospace,Consolas,monospace;font-size:12px}.pt{stroke:var(--card);stroke-width:1.5}.pt.ok,.bar.ok{fill:var(--ok)}.pt.bad,.bar.bad{fill:var(--bad)}.pt.warn,.bar.warn{fill:var(--warn)}.legend{display:flex;flex-wrap:wrap;gap:6px 14px;font-size:12px;color:var(--mut);margin-top:6px}.legend span{display:inline-flex;align-items:center;gap:5px}.dot{display:inline-block;width:9px;height:9px;border-radius:50%}.dot.ok{background:var(--ok)}.dot.bad{background:var(--bad)}.dot.warn{background:var(--warn)}.sq{display:inline-block;width:9px;height:9px;background:var(--mut)}
.pill.ok{color:var(--ok);background:var(--okb)}.pill.bad{color:var(--bad);background:var(--badb)}.pill.warn{color:var(--warn);background:var(--warnb)}.pill.down{color:var(--down);background:var(--downb)}
'@
  $sb = New-Object Text.StringBuilder
  [void]$sb.Append('<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta http-equiv="refresh" content="30"><title>Pool de tuneis</title><style>' + $css + '</style></head><body><main>')
  [void]$sb.Append('<h1>Pool de t&uacute;neis</h1><div class="sub">Atualizado ' + (HtmlEnc ($now.ToString('dd/MM/yyyy HH:mm:ss'))) + ' &middot; recarrega a cada 30 s (o vigia regrava a p&aacute;gina a cada ciclo) &middot; warp-pool ' + $ScriptVersion + ' &middot; fam&iacute;lia = h1:h2:*:h4::sufixo</div>')
  [void]$sb.Append('<div class="kpis">' + $k + '</div>')
  [void]$sb.Append('<h2>Quanto cada IP durou</h2>' + (Get-LifetimeCharts))
  [void]$sb.Append('<h2>T&uacute;neis</h2><div class="card"><table><tr><th>Slot</th><th>Porta</th><th>IP de sa&iacute;da</th><th>Fam&iacute;lia</th><th>Nota</th><th>Estado</th><th>Janela</th><th>Colo</th><th>IP h&aacute;</th><th>Checado h&aacute;</th></tr>' + $rowsS.ToString() + '</table></div>')
[void]$sb.Append('<h2>Faixas /64 (a cota segue a faixa, n&atilde;o o endere&ccedil;o &middot; 72 h)</h2><div class="card"><table><tr><th>/64</th><th>Estado</th><th>T&uacute;neis agora</th><th>Apari&ccedil;&otilde;es</th><th>Ca&iacute;ram em menos de 2 min</th><th>Vista h&aacute;</th></tr>' + $rowsQ.ToString() + '</table></div>')
  [void]$sb.Append('<h2>Fam&iacute;lias de IP (&uacute;ltimas ' + $BurnedTtlHours + ' h, melhor primeiro)</h2><div class="card"><table><tr><th>Fam&iacute;lia</th><th>Nota</th><th>Duraram 5 min+</th><th>Ca&iacute;ram em menos de 2 min</th><th>Estado</th><th>Em uso</th><th>&Uacute;ltimo resultado</th></tr>' + $rowsF.ToString() + '</table></div>')
  [void]$sb.Append('<h2>&Uacute;ltimas trocas</h2><div class="card"><table><tr><th>H&aacute;</th><th>Slot</th><th>Fam&iacute;lia antes</th><th>Fam&iacute;lia depois</th><th>O IP antigo durou</th><th>Motivo</th><th>Como</th></tr>' + $rowsR.ToString() + '</table></div>')
  [void]$sb.Append('<h2>Eventos</h2><div class="card"><table><tr><th>H&aacute;</th><th>Evento</th><th>Detalhes</th></tr>' + $rowsE.ToString() + '</table></div>')
  [void]$sb.Append('</main></body></html>')
  $path = Join-Path $poolDir 'dashboard.html'
  Write-FileAtomic $path $sb.ToString()
  return $path
}
function Invoke-Dashboard {
  Ensure-Dirs
  $p = Write-Dashboard
  Write-Host ('dashboard: ' + $p)
  if (-not $NoOpen) { try { Start-Process $p } catch { } }
  return 0
}

# ---- log limits and tidy (v1.7) -----------------------------------------------------------------
# recovery-events.jsonl and rotation-history.jsonl grew without bound (the launcher, the watcher and
# the pool all append to the first). Past MaxKB the oldest lines move to <file>.1 (one generation,
# overwritten) and the newest KeepLines stay, so 'stats', the dashboard and the family seeding
# still see recent history. Checked by the daemon once per cycle and by 'tidy'.
function Limit-LogFile([string]$path, [int]$maxKB, [int]$keepLines) {
  $lk = $null
  $trimmed = $false
  $movedN = 0
  try {
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    $lk = Lock-File ($path + '.lock') 3000
    if (-not $lk) { return $false }
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    if ((Get-Item -LiteralPath $path).Length -le ($maxKB * 1024)) { return $false }
    $all = @(Read-LinesShared $path 0 1000)
    if ($all.Count -le $keepLines) { return $false }
    $cut = $all.Count - $keepLines
    $moved = @($all[0..($cut - 1)])
    $kept = @($all[$cut..($all.Count - 1)])
    # One generation: <file>.1 is overwritten (never appended), and both files are replaced
    # atomically so a concurrent reader never sees a half-written log.
    Write-FileAtomic ($path + '.1') ((@($moved) -join "`r`n") + "`r`n")
    Write-FileAtomic $path ((@($kept) -join "`r`n") + "`r`n")
    $trimmed = $true
    $movedN = $cut
  } catch {
    return $false
  } finally {
    if ($lk) { try { $lk.Dispose() } catch { } }
  }
  if ($trimmed) {
    # Emitted after the log lock is released: trimming recovery-events.jsonl must not append to
    # the same file while still holding its leaf lock.
    try { Write-Event 'log-trimmed' @{ file = (Split-Path -Leaf $path); moved = $movedN; kept = $keepLines } } catch { }
    return $true
  }
  return $false
}
function Limit-PoolLogs {
  Limit-LogFile $eventsFile 2048 5000 | Out-Null
  Limit-LogFile (Join-Path $poolDir 'rotation-history.jsonl') 1024 3000 | Out-Null
}
function Get-DirBytes([string]$path) {
  try { return [long](@(Get-ChildItem -LiteralPath $path -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum) } catch { return 0 }
}
function Fmt-Bytes([long]$b) {
  if ($b -ge 1GB) { return ([Math]::Round($b / 1GB, 2)).ToString([Globalization.CultureInfo]::InvariantCulture) + ' GB' }
  if ($b -ge 1MB) { return ([Math]::Round($b / 1MB, 1)).ToString([Globalization.CultureInfo]::InvariantCulture) + ' MB' }
  return ([Math]::Round($b / 1KB, 0)).ToString() + ' KB'
}
# tidy: moves old copies made before past edits (config.env.before-*, OpenCode Infinite backup
# *.bat, watcher.ps1.before-*, ...) from the state root into backup\estado-antigo\, removes the
# pool's own leftover trace-*.out temp files, trims the logs and reports what backup\ holds.
# Nothing the launcher reads is touched and nothing is deleted except the pool's temp files.
# tidy -Prune also DELETES, inside backup\: opencode.db snapshot folders except the newest, and
# <file>.<stamp>.bak copies older than 14 days except the 2 newest per file.
function Invoke-Tidy {
  Ensure-Dirs
  $bk = Join-Path $State 'backup'
  $arch = Join-Path $bk 'estado-antigo'
  $patterns = @('config.env.*', 'config.json.*', 'patterns.conf.*', 'recovery.ps1.*', 'watcher.ps1.*', 'OpenCode Infinite backup *.bat', 'warp-state-before-*.txt')
  $moved = 0
  $cutoff = (Get-Date).AddDays(-2)
  foreach ($pat in $patterns) {
    foreach ($f in @(Get-ChildItem -LiteralPath $State -Filter $pat -File -ErrorAction SilentlyContinue)) {
      if ($f.LastWriteTime -gt $cutoff) { continue }
      # Win32 -Filter 'config.json.*' also matches 'config.json' itself: -like is the real test,
      # and the live files are never moved.
      if ($f.Name -notlike $pat) { continue }
      if (@('config.env', 'config.json', 'patterns.conf', 'recovery.ps1', 'watcher.ps1') -contains $f.Name) { continue }
      if (-not (Test-Path -LiteralPath $arch)) { New-Item -ItemType Directory -Force -Path $arch | Out-Null }
      $dest = Join-Path $arch $f.Name
      if (Test-Path -LiteralPath $dest) { $dest = Join-Path $arch ($f.BaseName + '.' + (Get-Date).ToString('yyyyMMddHHmmss') + $f.Extension) }
      try { Move-Item -LiteralPath $f.FullName -Destination $dest -ErrorAction Stop; $moved++; Write-Host ('  arquivado: ' + $f.Name) } catch { Write-Host ('  nao movido: ' + $f.Name + ' (' + $_.Exception.Message + ')') }
    }
  }
  $temps = 0
  foreach ($f in @(Get-ChildItem -LiteralPath $poolDir -Filter 'trace-*.out*' -File -ErrorAction SilentlyContinue)) {
    if ($f.LastWriteTime -gt (Get-Date).AddHours(-1)) { continue }
    try { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop; $temps++ } catch { }
  }
  # families.json (/32 keys) is no longer read since 1.4.
  $oldFam = Join-Path $poolDir 'families.json'
  if (Test-Path -LiteralPath $oldFam) {
    if (-not (Test-Path -LiteralPath $arch)) { New-Item -ItemType Directory -Force -Path $arch | Out-Null }
    try { Move-Item -LiteralPath $oldFam -Destination (Join-Path $arch 'families-v1.json') -Force -ErrorAction Stop; $moved++; Write-Host '  arquivado: pool\families.json (formato antigo)' } catch { }
  }
  Limit-PoolLogs
  Write-Host ('arquivos antigos movidos para backup\estado-antigo: ' + $moved + '   temporarios do pool apagados: ' + $temps)
  if (-not (Test-Path -LiteralPath $bk)) { return 0 }
  # What backup\ holds, biggest first, and what -Prune would remove.
  $items = @(Get-ChildItem -LiteralPath $bk -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'estado-antigo' })
  $rows = foreach ($i in $items) {
    $size = $(if ($i.PSIsContainer) { Get-DirBytes $i.FullName } else { [long]$i.Length })
    $isDb = ($i.PSIsContainer -and (Test-Path -LiteralPath (Join-Path $i.FullName 'opencode.db')))
    [pscustomobject]@{ Item = $i; Name = $i.Name; Size = $size; Db = $isDb; When = $i.LastWriteTime }
  }
  $toPrune = @()
  $dbs = @($rows | Where-Object { $_.Db } | Sort-Object When -Descending)
  if ($dbs.Count -gt 1) { $toPrune += @($dbs | Select-Object -Skip 1) }
  $baks = @($rows | Where-Object { -not $_.Item.PSIsContainer -and $_.Name -match '^(.+?)\.(\d{8}-\d{6})(\..*)?\.bak$' })
  foreach ($g in @($baks | Group-Object { if ($_.Name -match '^(.+?)\.\d{8}-\d{6}') { $Matches[1] } else { $_.Name } })) {
    $old = @($g.Group | Sort-Object When -Descending | Select-Object -Skip 2 | Where-Object { $_.When -lt (Get-Date).AddDays(-14) })
    $toPrune += $old
  }
  $total = [long](@($rows | Measure-Object Size -Sum).Sum)
  $pruneBytes = [long](@($toPrune | Measure-Object Size -Sum).Sum)
  Write-Host ''
  Write-Host ('backup\ ocupa ' + (Fmt-Bytes $total) + ' em ' + $rows.Count + ' itens. Maiores:')
  $rows | Sort-Object Size -Descending | Select-Object -First 8 | ForEach-Object {
    Write-Host ('  ' + (Fmt-Bytes $_.Size).PadLeft(9) + '  ' + $_.Name + $(if ($_.Db) { '   (copia do banco de chats do OpenCode)' } else { '' }))
  }
  if (-not $toPrune.Count) { Write-Host 'nada para -Prune apagar.'; return 0 }
  if (-not $Prune) {
    Write-Host ('-Prune apagaria ' + $toPrune.Count + ' itens (' + (Fmt-Bytes $pruneBytes) + '): copias antigas do banco de chats (fica a mais nova) e .bak com mais de 14 dias (ficam os 2 mais novos de cada arquivo).')
    return 0
  }
  $freed = [long]0
  foreach ($p in $toPrune) {
    try {
      Remove-Item -LiteralPath $p.Item.FullName -Recurse -Force -ErrorAction Stop
      $freed += $p.Size
      Write-Host ('  apagado: ' + $p.Name + ' (' + (Fmt-Bytes $p.Size) + ')')
    } catch { Write-Host ('  nao apagado: ' + $p.Name + ' (' + $_.Exception.Message + ')') }
  }
  Write-Event 'tidy-prune' @{ items = $toPrune.Count; freedBytes = $freed }
  Write-Host ('liberado: ' + (Fmt-Bytes $freed))
  return 0
}

# Tests dot-source this file with WPOOL_LIB_ONLY=1 to get the functions without running an action.
if ($env:WPOOL_LIB_ONLY -eq '1') { return }

try {
  Ensure-Dirs
  $code = 0
  switch ($Action) {
    'grow' { $code = Invoke-Grow }
    'boot' { $code = Invoke-Boot }
    'start' { $code = Invoke-StartOne }
    'spawn' { $code = Invoke-Spawn }
    'stats' { $code = Invoke-Stats }
    'diagnose' { $code = Invoke-Diagnose }
    'dashboard' { $code = Invoke-Dashboard }
    'tidy' { $code = Invoke-Tidy }
    'up' { $code = Invoke-Up }
    'status' { $code = Invoke-Status }
    'claim' { $code = Invoke-Claim }
    'release' { $code = Invoke-Release }
    'rotate' { $code = Invoke-Rotate }
    'verify' { $code = Invoke-Verify }
    'down' { $code = Invoke-Down }
    'daemon' { $code = Invoke-Daemon }
    'reap' { $code = Invoke-Reap }
    default { $code = 1 }
  }
  exit $code
} catch {
  Write-Host ('error: ' + $_.Exception.Message)
  try { Write-Event 'error' @{ action = $Action; error = $_.Exception.Message } } catch { }
  exit 1
}
