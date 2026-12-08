param(
  [string]$Root = $PSScriptRoot,
  [switch]$SkipDrift,
  [switch]$SkipBackup,
  [switch]$DryRun
)

# weekly-tools.ps1 -- 每周自动维护（2026-10-27 新增）
# 由计划任务 DSH_Pet_WeeklyTools 每周日 10:00 无窗口调用（hidden-weekly.vbs）。
# 干五件事：
#   0) memory-provenance.ps1  查「她自己说的事」有没有出处（防假记忆，免费、不调模型）
#   1) weekly-facts.ps1        抽 1-3 条「长期事实候选」→ state\fact-candidates-yyyyMMdd.md（等图图点头）
  #   1.5) growth-loop.ps1        让她从这周做过的事里挑一件，记进自己的目标（约 ¥0.002）
  #   1.6) voice-mine.ps1        挖她自己的说话样本 → voice-profile.json（免费、不调模型）
#   2) drift-report.ps1        12 个固定探针 + 语气统计 + 和上次快照比对 → drift-report-*.md
#   3) backup-soul-offsite.ps1 插了 U 盘就自动打一份灵魂备份（没插就跳过，不算失败）
# 花费：约 ¥0.072（事实候选 ~¥0.005 + 成长 ~¥0.002 + 漂移 ~¥0.065），一周一次。
# 手动跑：powershell -NoProfile -ExecutionPolicy Bypass -File weekly-tools.ps1
# 查日志：weekly-tools.log
$ErrorActionPreference = 'Continue'
$d = $Root
$logP = Join-Path $d 'weekly-tools.log'

function Log([string]$m) {
  $line = '[' + (Get-Date -Format 'MM-dd HH:mm:ss') + '] ' + $m
  Write-Host $line
  try { [System.IO.File]::AppendAllText($logP, $line + "`r`n", (New-Object System.Text.UTF8Encoding($true))) } catch { }
}

if ($DryRun) {
  Log '干跑：只列出会跑什么，不调用任何模型'
  Log '  0) memory-provenance.ps1（免费、不调模型，查假记忆出处）'
  Log '  1) weekly-facts.ps1（约 ¥0.005）'
    Log '  1.5) growth-loop.ps1（约 ¥0.002）'
  Log '  1.6) voice-mine.ps1（免费、不调模型，挖说话样本）'
  Log '  2) drift-report.ps1（约 ¥0.065）'
  Log '  3) backup-soul-offsite.ps1（插了 U 盘就打一份，2-4 分钟；没插自动跳过）'
  exit 0
}

$fail = 0

Log '每周维护开始'

# ---- 0. 记忆出处检查（免费、不调模型；只提示，不算失败） ----
try {
  $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'memory-provenance.ps1') 2>&1
  foreach ($l in $out) { Log ('  [prov] ' + $l) }
  $joined = ($out | Out-String)
  if ($joined -match '查了 (\d+) 行，(\d+) 行可能没有出处') {
    if ([int]$matches[2] -gt 0) { Log ('  [prov] 有 ' + $matches[2] + ' 行可能没出处，看 memory-provenance.log') }
  }
} catch { Log ('  [prov] 出错: ' + $_.Exception.Message) }
try {
  $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'weekly-facts.ps1') 2>&1
  foreach ($l in $out) { Log ('  [facts] ' + $l) }
  if (($out -join "`n") -notmatch '候选写完') { $fail++ }
} catch { $fail++; Log ('  [facts] 出错: ' + $_.Exception.Message) }

  # ---- 1.5 成长回路（约 ¥0.002：让她从这周做过的事里挑一件，记进自己的目标） ----
  try {
    $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'growth-loop.ps1') 2>&1
    foreach ($l in $out) { Log ('  [growth] ' + $l) }
    if (($out -join "
") -notmatch '成长回路') { $fail++; Log '  [growth] 没跑出结果，看上面日志' }
  } catch { $fail++; Log ('  [growth] 出错: ' + $_.Exception.Message) }
  # ---- 1.6 说话档案回填（免费、纯本地：从本周聊天里挖她的句子/图图的用词） ----
  try {
    $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'voice-mine.ps1') -Apply -Days 14 2>&1
    foreach ($l in $out) { Log ('  [voice] ' + $l) }
    if (($out -join "`n") -notmatch '档案已更新') { $fail++; Log '  [voice] 说话档案没更新，看 voice-mine.log' }
  } catch { $fail++; Log ('  [voice] 出错: ' + $_.Exception.Message) }

if (-not $SkipDrift) {
  try {
    $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'drift-report.ps1') 2>&1
    foreach ($l in $out) { Log ('  [drift] ' + $l) }
    if (($out -join "`n") -notmatch '漂移报告写完') { $fail++ }
  } catch { $fail++; Log ('  [drift] 出错: ' + $_.Exception.Message) }
}

# ---- 3. 离机备份（插了 U 盘才做；没插跳过不算失败） ----
if (-not $SkipBackup) {
  try {
    $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'backup-soul-offsite.ps1') 2>&1
    $code = $LASTEXITCODE
    foreach ($l in $out) { Log ('  [backup] ' + $l) }
    if ($code -eq 2) { Log '  [backup] 没插 U 盘，这次跳过（不算失败）' }
    elseif (($out -join "`n") -notmatch '打包完成') { $fail++; Log '  [backup] 打包没成功，看上面日志' }
  } catch { $fail++; Log ('  [backup] 出错: ' + $_.Exception.Message) }
}

if ($fail -eq 0) { Log '每周维护完成（全部成功）'; exit 0 }
Log ('每周维护完成，但有 ' + $fail + ' 项失败，去看上面的日志'); exit 1