# 鱼图健康日报（2026-10-28）
# 汇总：各日志今天的错误行、余额、进程、端口、计划任务、她今天回了多少条
# 用法：-Report（默认写报告） | -Push（推手机） | -SelfTest | -Quiet
param(
  [string]$Root = $PSScriptRoot,
  [switch]$Push,
  [switch]$SelfTest,
  [switch]$Quiet,
  [int]$BalanceWarn = 3,
  [double]$ErrWarn = 20
)
$ErrorActionPreference = 'Continue'
$today = Get-Date -Format 'yyyy-MM-dd'
$dayTag = Get-Date -Format 'MM-dd'
$stateDir = Join-Path $Root 'state\health'
if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir -Force | Out-Null }

function Log([string]$m) {
  $f = Join-Path $Root 'health-report.log'
  try { [System.IO.File]::AppendAllText($f, ((Get-Date -Format 'MM-dd HH:mm:ss') + ' ' + $m + "`r`n"), (New-Object System.Text.UTF8Encoding($false))) } catch { }
  if (-not $Quiet) { Write-Output $m }
}

# 从文本行里数今天的错误行（可测试的纯函数）
function Count-ErrorLines([string[]]$Lines, [string]$DayTag, [string]$Pattern) {
  if (-not $Lines) { return @() }
  $out = @()
  foreach ($l in $Lines) {
    if ([string]::IsNullOrWhiteSpace($l)) { continue }
    if ($l -notmatch [regex]::Escape($DayTag)) { continue }
    if ($l -match $Pattern) { $out += $l }
  }
  return $out
}

function Get-ErrorClass([string]$line) {
  # 2026-10-28: 错误分级（要告诉你 / 自己会好 / 忽略）
  if (-not $line) { return '忽略' }
  if ($line -match 'Insufficient Balance|WorkBuddy 上游未返回|EventChecker|NTEvent') { return '忽略' }
  if ($line -match '网络连接异常|Failed|超时|timeout|ECONNRESET|ETIMEDOUT|ERR_CERT|证书|好友列表里没找到|网络重置|BUSY|重试|正在重连') { return '自己会好' }
  return '要告诉你'
}

function Get-LogErrors([string]$File, [string]$Pattern, [int]$Tail = 20000) {
  $full = Join-Path $Root $File
  if (-not (Test-Path $full)) { return @{ File = $File; Count = 0; Must = 0; Heal = 0; Ignore = 0; Samples = @() } }
  $lines = @(Get-Content $full -Encoding UTF8 -Tail $Tail -ErrorAction SilentlyContinue)
  $hits = @(Count-ErrorLines $lines $dayTag $Pattern)
  $samples = @($hits | Select-Object -Last 3 | ForEach-Object { $_.Substring(0, [Math]::Min(90, $_.Length)) })
  $must = @($hits | Where-Object { (Get-ErrorClass $_) -eq '要告诉你' }).Count
  $heal = @($hits | Where-Object { (Get-ErrorClass $_) -eq '自己会好' }).Count
  $ign  = @($hits | Where-Object { (Get-ErrorClass $_) -eq '忽略' }).Count
  return @{ File = $File; Count = $hits.Count; Must = $must; Heal = $heal; Ignore = $ign; Samples = $samples }
}

function Get-Balance() {
  try {
    $kf = Join-Path $Root 'deepseek-key.txt'
    if (-not (Test-Path $kf)) { return $null }
    $key = (Get-Content $kf -Raw -Encoding UTF8).Trim()
    $r = Invoke-RestMethod -Uri 'https://api.deepseek.com/user/balance' -Headers @{ Authorization = "Bearer $key" } -TimeoutSec 15
    return [double]$r.balance_infos[0].total_balance
  } catch { return $null }
}

function Get-ProcCount([string]$Pattern) {
  try {
    $me = $PID
    $n = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object {
      $cl = [string]$_.CommandLine
      ($cl -like $Pattern) -and ($_.ProcessId -ne $me) -and ($cl -notmatch 'Get-CimInstance|Stop-Process|health-report')
    }).Count
    return $n
  } catch { return -1 }
}

function Get-ListenPorts([int[]]$Ports) {
  $res = @{}
  try {
    $c = Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue
    foreach ($p in $Ports) { $res[[string]$p] = [bool](@($c | Where-Object { $_.LocalPort -eq $p }).Count -gt 0) }
  } catch { foreach ($p in $Ports) { $res[[string]$p] = $false } }
  return $res
}

function Get-BadTasks() {
  try {
    $bad = @()
    foreach ($t in @(Get-ScheduledTask -TaskName 'DSH_Pet_*' -ErrorAction SilentlyContinue)) {
      $i = $t | Get-ScheduledTaskInfo
      if ($null -ne $i.LastTaskResult -and $i.LastTaskResult -notin @(0, 0x41300, 0x41301, 0x41303, 0x41306, 0x41308)) {
        $bad += ('{0}=0x{1:X}' -f $t.TaskName, $i.LastTaskResult)
      }
    }
    return $bad
  } catch { return @() }
}

function Get-Traffic() {
  $r = @{ Replies = 0; Calls = 0; InTokens = 0; OutTokens = 0; Cache = 0 }
  try {
    $b = Join-Path $Root 'qq-bridge.log'
    if (Test-Path $b) {
      $r.Replies = @(Get-Content $b -Encoding UTF8 -Tail 20000 | Where-Object { $_ -match ('^\[' + [regex]::Escape($dayTag) + ' ') -and $_ -match '\| 回复: ' }).Count
    }
  } catch { }
  try {
    $u = Join-Path $Root 'usage-log.tsv'
    if (Test-Path $u) {
      $rows = @(Get-Content $u -Encoding UTF8 | Where-Object { $_ -match ('^' + [regex]::Escape($today)) })
      $r.Calls = $rows.Count
      foreach ($line in $rows) {
        $c = $line -split "`t"
        if ($c.Count -ge 5) {
          $r.InTokens += [int]$c[2]; $r.OutTokens += [int]$c[3]; $r.Cache += [int]$c[4]
        }
      }
    }
  } catch { }
  return $r
}

function Push-Phone([string]$Title, [string]$Body) {
  try {
    $cf = Join-Path $Root 'push-config.json'
    if (-not (Test-Path $cf)) { return $false }
    $cfg = Get-Content $cf -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $cfg.token) { return $false }
    $uri = 'https://sctapi.ftqq.com/' + $cfg.token + '.send'
    $body = @{ title = $Title; desp = $Body }
    $resp = Invoke-RestMethod -Uri $uri -Method Post -Body $body -TimeoutSec 20
    return ($resp.code -eq 0)
  } catch { Log ('推送失败: ' + $_.Exception.Message); return $false }
}

# ---------------- SelfTest ----------------
if ($SelfTest) {
  $OK = $true
  $fixture = @(
    '[10-28 16:38:42]   -> agent 处理出错：Insufficient Balance',
    '[10-28 12:55:10] 发送失败: Timeout',
    '[10-27 21:34:37] 发送失败: EventChecker',
    '[10-28 16:46:18]  -> [CQ:reply,id=1]它不是崩，是穷',
    ''
  )
  $h = @(Count-ErrorLines $fixture '10-28' '发送失败|agent 处理出错|出错|异常')
  if ($h.Count -ne 2) { $OK = $false; Write-Output ('自测失败：期望 2 条，实际 ' + $h.Count) }
  $h2 = @(Count-ErrorLines $fixture '10-27' '发送失败|agent 处理出错')
  if ($h2.Count -ne 1) { $OK = $false; Write-Output ('自测失败：跨天计数错，实际 ' + $h2.Count) }
  $h3 = @(Count-ErrorLines $fixture '10-28' '不存在的词')
  if ($h3.Count -ne 0) { $OK = $false; Write-Output '自测失败：不该命中却命中' }
  $c1 = Get-ErrorClass '[10-28 12:55:10] 发送失败: Timeout'
  $c2 = Get-ErrorClass '[10-28 16:38:42]   -> agent 处理出错：Insufficient Balance'
  $c3 = Get-ErrorClass '[10-28 13:43:43] 读取出错：浏览器断了'
  if ($c1 -ne '自己会好') { $OK = $false; Write-Output ('自测失败：Timeout 应为自己会好，实际 ' + $c1) }
  if ($c2 -ne '忽略') { $OK = $false; Write-Output ('自测失败：Insufficient Balance 应为忽略，实际 ' + $c2) }
  if ($c3 -ne '要告诉你') { $OK = $false; Write-Output ('自测失败：读取出错应为要告诉你，实际 ' + $c3) }
  if ($OK) { Write-Output '健康日报自测通过（3/3 + 分级 3 条）'; exit 0 } else { exit 1 }
}

# ---------------- 采集 ----------------
$logs = @(
  @{ File = 'qq-bridge.log'; Pattern = '发送失败|agent 处理出错|出错|异常' },
  @{ File = 'brain-log.txt'; Pattern = '出错|失败|异常|超时' },
  @{ File = 'douyin-chat.log'; Pattern = '出错|失败|异常|BUSY|ERROR' },
  @{ File = 'backup-offsite.log'; Pattern = '失败|出错|异常' },
  @{ File = 'memory-provenance.log'; Pattern = '可能没有出处' },
  @{ File = 'day-core.log'; Pattern = '失败|出错|异常' },
  @{ File = 'weekly-tools.log'; Pattern = '失败|出错|异常' }
)
$errs = @()
foreach ($l in $logs) { $errs += (Get-LogErrors $l.File $l.Pattern) }
$errTotal = ($errs | Measure-Object -Property Count -Sum).Sum
$errMust = (@($errs | ForEach-Object { [int]$_.Must }) | Measure-Object -Sum).Sum
$errHeal = (@($errs | ForEach-Object { [int]$_.Heal }) | Measure-Object -Sum).Sum
$errIgnore = (@($errs | ForEach-Object { [int]$_.Ignore }) | Measure-Object -Sum).Sum
if ($null -eq $errMust) { $errMust = 0 }
if ($null -eq $errHeal) { $errHeal = 0 }
if ($null -eq $errIgnore) { $errIgnore = 0 }
if ($null -eq $errTotal) { $errTotal = 0 }

$bal = Get-Balance
$bridgeN = Get-ProcCount '*pet-qq-bridge.ps1*'
$douyinN = Get-ProcCount '*pet-douyin-chat.ps1*'
$usbN = Get-ProcCount '*usb-watch.ps1*'
$napcatN = @(Get-Process -Name node -ErrorAction SilentlyContinue).Count
$ports = Get-ListenPorts @(3513, 8770, 3000)
$badTasks = Get-BadTasks
$traffic = Get-Traffic

$problems = @()
if ($null -ne $bal -and $bal -lt $BalanceWarn) { $problems += ('余额偏低：¥' + $bal) }
if ($errMust -gt $ErrWarn) { $problems += ('今天需要处理的错误偏多：' + $errMust) }
if ($bridgeN -lt 1) { $problems += '桥接没在跑' }
if ($douyinN -lt 1) { $problems += '抖音守护没在跑' }
if (-not $ports['3513']) { $problems += '3513 没监听' }
if ($badTasks.Count -gt 0) { $problems += ('计划任务异常 ' + $badTasks.Count + ' 个') }

# ---------------- 报告 ----------------
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine('# 鱼图健康日报 ' + $today)
[void]$sb.AppendLine('')
[void]$sb.AppendLine('## 一句话')
if ($problems.Count -eq 0) { [void]$sb.AppendLine('**正常**：没有发现需要处理的问题。') }
else { [void]$sb.AppendLine('**要注意**：' + ($problems -join '；')) }
[void]$sb.AppendLine('')
[void]$sb.AppendLine('## 今天的错误行')
[void]$sb.AppendLine('| 日志 | 错误行数 | 分级（要告诉你/会好/忽略） | 最后几条 |')
[void]$sb.AppendLine('|---|---|---|---|')
foreach ($e in $errs) {
  $s = if ($e.Samples.Count -gt 0) { ($e.Samples -join '<br>') } else { '' }
  [void]$sb.AppendLine(('| {0} | {1} | {2}/{3}/{4} | {5} |' -f $e.File, $e.Count, $e.Must, $e.Heal, $e.Ignore, $s))
}
[void]$sb.AppendLine('')
[void]$sb.AppendLine('## 运行状态')
[void]$sb.AppendLine(('- 余额：' + $(if ($null -eq $bal) { '查不到' } else { '¥' + $bal })))
[void]$sb.AppendLine(('- 桥接进程：' + $bridgeN + ' 个 ｜ 抖音守护：' + $douyinN + ' 个 ｜ U盘监听：' + $usbN + ' 个 ｜ node(NapCat)：' + $napcatN + ' 个'))
[void]$sb.AppendLine(('- 端口：3513=' + $ports['3513'] + ' ｜ 8770=' + $ports['8770'] + ' ｜ 3000=' + $ports['3000']))
[void]$sb.AppendLine(('- 计划任务异常：' + $(if ($badTasks.Count -eq 0) { '无' } else { ($badTasks -join '；') })))
[void]$sb.AppendLine('')
[void]$sb.AppendLine('## 今天她做了多少')
[void]$sb.AppendLine(('- 她回了：' + $traffic.Replies + ' 条'))
[void]$sb.AppendLine(('- 模型调用：' + $traffic.Calls + ' 次，输入 ' + $traffic.InTokens + ' / 命中缓存 ' + $traffic.Cache + ' / 输出 ' + $traffic.OutTokens))
[void]$sb.AppendLine('')
$md = $sb.ToString()

$reportPath = Join-Path $stateDir ('health-' + $today + '.md')
[System.IO.File]::WriteAllText($reportPath, $md, (New-Object System.Text.UTF8Encoding($true)))
$jsonPath = Join-Path $stateDir 'latest.json'
$obj = [pscustomobject]@{
  date = $today; problems = @($problems); errors = $errs; balance = $bal
  bridge = $bridgeN; douyin = $douyinN; usbwatch = $usbN; napcat = $napcatN
  ports = $ports; badTasks = @($badTasks); traffic = $traffic
}
[System.IO.File]::WriteAllText($jsonPath, ($obj | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($true)))

if (-not $Quiet) {
  Write-Output ('报告: ' + $reportPath)
  Write-Output ('一句话: ' + $(if ($problems.Count -eq 0) { '正常' } else { ($problems -join '；') }))
  Write-Output ('错误行合计: ' + $errTotal + '（要告诉你 ' + $errMust + ' / 自己会好 ' + $errHeal + ' / 忽略 ' + $errIgnore + '） ｜ 余额: ' + $bal + ' ｜ 她今天回: ' + $traffic.Replies + ' 条')
}
Log ('生成报告 err=' + $errTotal + ' bal=' + $bal + ' problems=' + $problems.Count)

if ($Push) {
  $title = '鱼图体检 ' + $dayTag + '：' + $(if ($problems.Count -eq 0) { '正常' } else { $problems.Count.ToString() + ' 个问题' })
  $ok = Push-Phone $title $md
  if (-not $Quiet) { Write-Output ('推送: ' + $(if ($ok) { '已发到手机' } else { '失败' })) }
}

if ($problems.Count -gt 0 -and ($null -eq $bal -or $bal -ge $BalanceWarn) -and $errMust -le $ErrWarn -and $bridgeN -ge 1) { exit 0 }
if ($problems.Count -gt 0) { exit 1 } else { exit 0 }