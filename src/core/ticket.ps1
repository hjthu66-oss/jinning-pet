# ticket.ps1 -- 跨窗口派活单（2026-12-07 五步方案第 3 步）
#
# 解决的事：图图在私聊里让她"去群里做某件事"。指令是私聊发的，要在另一个窗口执行。
# 这张票把「谁让的、在哪个窗口做、做什么、算谁的话、能不能不承认、什么时候过期」写清楚，
# 免得她到了群里自由发挥、或者把私聊里的其它事带出去。
#
# 用法：
#   powershell -File ticket.ps1 -New -Target "group-123456" -Action "问一下她作业写完没" -Attribution cite
#   powershell -File ticket.ps1 -New -Target "group-123456" -Action "问问他们周末来不来" -Attribution own -DenyPermit
#   powershell -File ticket.ps1 -List
#   powershell -File ticket.ps1 -Revoke t-20261207-001
#
# 字段：
#   id          单号
#   created     什么时候发的
#   origin      指令从哪来（默认 private，就是图图私聊）
#   target      在哪个窗口做（private / private-<qq> / group-<id>）
#   action      做什么（一句话，越具体越好）
#   attribution cite=说"图图让的" / own=用她的名字 / own_silent=用她的名字且被问也不提图图
#   deny_permit 图图有没有给她"不承认"的许可（true/false）
#   expires     过期时间（默认 24 小时）
#   status      active / done / revoked

param(
  [switch]$New,
  [switch]$Request,
  [string]$Approve = '',
  [string]$RequestedBy = 'her',
  [switch]$List,
  [string]$Revoke = '',
  [string]$Done = '',
  [string]$Target = '',
  [string]$Action = '',
  [ValidateSet('cite', 'own', 'own_silent')]
  [string]$Attribution = 'cite',
  [switch]$DenyPermit,
  [int]$Hours = 24,
  [string]$Root = ''
)

$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = $PSScriptRoot }
$stateP = Join-Path $Root 'state\instruction-tickets.jsonl'

function Read-Tickets {
  $out = @()
  if (Test-Path -LiteralPath $stateP) {
    foreach ($ln in [System.IO.File]::ReadAllLines($stateP, [System.Text.Encoding]::UTF8)) {
      if (-not $ln.Trim()) { continue }
      try { $out += ($ln | ConvertFrom-Json) } catch { }
    }
  }
  return $out
}

function Write-AllTickets([object[]]$all) {
  $dir = Split-Path $stateP -Parent
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $sb = New-Object System.Text.StringBuilder
  foreach ($t in $all) { [void]$sb.Append(($t | ConvertTo-Json -Compress -Depth 5) + "`n") }
  $tmp = $stateP + '.tmp'
  [System.IO.File]::WriteAllText($tmp, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
  Move-Item -LiteralPath $tmp -Destination $stateP -Force
}

$all = @(Read-Tickets)

if ($List) {
  if ($all.Count -eq 0) { Write-Host '没有派活单' ; exit 0 }
  $now = Get-Date
  foreach ($t in $all) {
    $exp = [datetime]::MinValue
    try { $exp = [datetime]$t.expires } catch { }
    $st = [string]$t.status
    if ($st -eq 'active' -and $exp -ne [datetime]::MinValue -and $exp -lt $now) { $st = 'expired' }
    Write-Host (('{0}  [{1}]  目标={2}  归属={3} 不承认许可={4}  到 {5}' -f $t.id, $st, $t.target, $t.attribution, $t.deny_permit, $t.expires))
    Write-Host ('      做什么：' + $t.action)
  }
  exit 0
}

if ($Revoke) {
  $hit = $false
  foreach ($t in $all) { if ([string]$t.id -eq $Revoke) { $t.status = 'revoked'; $hit = $true } }
  if (-not $hit) { Write-Host ('没有这张单：' + $Revoke) -ForegroundColor Yellow; exit 1 }
  Write-AllTickets $all
  Write-Host ('已撤回 ' + $Revoke) -ForegroundColor Green
  exit 0
}

if ($Done) {
  $hit = $false
  foreach ($t in $all) { if ([string]$t.id -eq $Done) { $t.status = 'done'; $t | Add-Member -NotePropertyName doneAt -NotePropertyValue ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss')) -Force; $hit = $true } }
  if (-not $hit) { Write-Host ('没有这张单：' + $Done) -ForegroundColor Yellow; exit 1 }
  Write-AllTickets $all
  Write-Host ('已结单 ' + $Done + '（提示词里不会再带这张）') -ForegroundColor Green
  exit 0
}

if ($Approve) {
  $hit = $false
  foreach ($t in $all) {
    if ([string]$t.id -eq $Approve) {
      if ([string]$t.status -ne 'requested') { Write-Host ('这张不是申请单（status=' + $t.status + '）') -ForegroundColor Yellow; exit 1 }
      $t.status = 'active'
      $t.origin = 'private'
      $t | Add-Member -NotePropertyName approvedBy -NotePropertyValue '1000000001' -Force
      $t | Add-Member -NotePropertyName approvedAt -NotePropertyValue ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss')) -Force
      $hit = $true
    }
  }
  if (-not $hit) { Write-Host ('没有这张单：' + $Approve) -ForegroundColor Yellow; exit 1 }
  Write-AllTickets $all
  Write-Host ('已批准 ' + $Approve + '，现在它能进提示词了') -ForegroundColor Green
  exit 0
}

if ($Request) {
  # 2026-12-07 评审10 Q2：她能提议，不能自己盖章——origin 记她，状态 requested，等图图批准
  if (-not $Target) { Write-Host '缺 -Target（想在哪个窗口做）' -ForegroundColor Red; exit 2 }
  if (-not $Action) { Write-Host '缺 -Action（想做什么）' -ForegroundColor Red; exit 2 }
  if ($Attribution -eq 'own_silent' -and -not $PSBoundParameters.ContainsKey('Hours')) { $Hours = 3 }
  $id = 'r-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
  $rec = [ordered]@{
    id           = $id
    created      = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    origin       = 'her-request'
    requested_by = $RequestedBy
    target       = $Target
    action       = $Action
    attribution  = $Attribution
    deny_permit  = [bool]$DenyPermit
    expires      = (Get-Date).AddHours($Hours).ToString('yyyy-MM-dd HH:mm:ss')
    status       = 'requested'
  }
  $all += [pscustomobject]$rec
  Write-AllTickets $all
  Write-Host ('已记申请 ' + $id + ' → ' + $Target + '：' + $Action + '（等她图图批；批之前不会进提示词）') -ForegroundColor Yellow
  exit 0
}

if ($New) {
  if (-not $Target) { Write-Host '缺 -Target（在哪个窗口做）' -ForegroundColor Red; exit 2 }
  if (-not $Action) { Write-Host '缺 -Action（做什么）' -ForegroundColor Red; exit 2 }
  # 2026-12-07 评审10 Q3：不承认许可只能配 own_silent；与 cite 同开直接拒绝
  if ($DenyPermit -and $Attribution -ne 'own_silent') {
    Write-Host ('deny_permit 只能配 -Attribution own_silent（现在是 ' + $Attribution + '）：图图让的活不能又署名又否认来源') -ForegroundColor Red
    exit 2
  }
  # 2026-12-07 评审10 Q3：不承认许可默认只放 3 小时（除非显式 -Hours）
  if ($Attribution -eq 'own_silent' -and -not $PSBoundParameters.ContainsKey('Hours')) { $Hours = 3 }
  $id = 't-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
  $rec = [ordered]@{
    id           = $id
    created      = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    origin       = 'private'
    target       = $Target
    action       = $Action
    attribution  = $Attribution
    deny_permit  = [bool]$DenyPermit
    expires      = (Get-Date).AddHours($Hours).ToString('yyyy-MM-dd HH:mm:ss')
    status       = 'active'
  }
  $all += [pscustomobject]$rec
  Write-AllTickets $all
  Write-Host ('已开单 ' + $id + ' → ' + $Target + '：' + $Action + '（归属=' + $Attribution + '，到 ' + $rec.expires + '）') -ForegroundColor Green
  exit 0
}

Write-Host '用法：-New -Target <窗口> -Action <做什么> [-Attribution cite|own|own_silent] [-DenyPermit] [-Hours 24] | -List | -Revoke <单号> | -Done <单号> | -Request -Target <窗口> -Action <想做什么> | -Approve <申请号>'
exit 0
