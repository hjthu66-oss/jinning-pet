param(
  [string]$Root = $PSScriptRoot,
  [switch]$SelfTest,
  [switch]$DryRun,
  [int]$MaxCandidates = 3,
  [int]$MaxLen = 12000
)

# weekly-facts.ps1 -- 每周事实候选（2026-10-27 新增，图图批准的零成本四项之②）
# 目的：permanent-facts.txt 以前全靠手写，会漏。这个脚本从最近的小结/日记里
#       抽 1-3 条「值得长期记住」的候选事实，写成候选文件给图图点头。
#       **绝不自动写 permanent-facts.txt** —— 点头之后才手动加进去。
# 花费：一次调用，约 ¥0.02-0.05。一周跑一次就够。
# 用法：
#   weekly-facts.ps1 -SelfTest   不调模型，只验解析/裁剪逻辑
#   weekly-facts.ps1 -DryRun     看会喂多少字、大概花多少，不调用
#   weekly-facts.ps1             真跑，写 state\fact-candidates-yyyyMMdd.md
$ErrorActionPreference = 'Continue'
$d = $Root

# ---- 配置 ----
$apiUrl = 'https://api.deepseek.com/chat/completions'
$modelName = 'deepseek-chat'
$keyP = Join-Path $d 'deepseek-key.txt'
$bcfgP = Join-Path $d 'brain-config.json'
if (Test-Path $bcfgP) {
  try {
    $bcfg = [System.IO.File]::ReadAllText($bcfgP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    if ($bcfg.baseUrl) { $apiUrl = [string]$bcfg.baseUrl }
    if ($bcfg.model) { $modelName = [string]$bcfg.model }
    if ($bcfg.keyFile) { $keyP = Join-Path $d ([string]$bcfg.keyFile) }
  } catch { }
}
$key = ''
try { if (Test-Path $keyP) { $key = ([System.IO.File]::ReadAllText($keyP, [System.Text.Encoding]::UTF8)).Trim() } } catch { }

# ---- 工具函数 ----
function Cut-Corpus([string]$s, [int]$cap) {
  $s = [string]$s
  if ($s.Length -le $cap) { return $s }
  return $s.Substring(0, $cap) + "`n（后面的截掉了）"
}

function Get-Corpus([string]$root) {
  $parts = @()
  $files = @()
  try {
    # 2026-10-27 修：只读「图图本人通道」的小结/日记。以前把群聊天 rsum-g*.md 也收了，
    # 结果把群里别人的小说设定、生日当成图图的事抽成「事实候选」（图图本人当场纠正过）。
    # 群里的东西一律不进事实层；事实层只认私聊、抖音私信、日记。
    $files = @(Get-ChildItem -LiteralPath $root -File -ErrorAction SilentlyContinue |
      Where-Object { ($_.Name -like 'rsum-private*.md' -or $_.Name -like 'rsum-douyin-dm*.md' -or $_.Name -eq 'diary.txt') -and $_.Name -notmatch '^rsum-g\d+' } |
      Where-Object { $_.Name -notmatch 'test|memcheck|probe|debug' } |
      Sort-Object LastWriteTime -Descending | Select-Object -First 6)
  } catch { }
  foreach ($f in $files) {
    $t = ''
    try { $t = [System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8) } catch { }
    if ($t.Trim().Length -gt 0) {
      $parts += ('【' + $f.Name + '】' + "`n" + $t.Trim())
    }
  }
  return ($parts -join "`n`n")
}

function Get-ExistingFacts([string]$root) {
  $p = Join-Path $root 'permanent-facts.txt'
  if (-not (Test-Path $p)) { return '' }
  try { return ([System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)).Trim() } catch { return '' }
}

function Get-Candidates([string]$text) {
  $out = @()
  foreach ($ln in ([string]$text -split "`r?`n")) {
    $t = $ln.Trim()
    if ($t -notmatch '^[-*·]\s+') { continue }
    $t = ($t -replace '^[-*·]\s+', '').Trim()
    if ($t.Length -lt 6) { continue }
    $out += $t
  }
  return $out
}

function Invoke-Extract($bodyObj, [string]$api, [string]$k) {
  $json = $bodyObj | ConvertTo-Json -Depth 20 -Compress
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
  for ($i = 1; $i -le 2; $i++) {
    try {
      $req = [System.Net.WebRequest]::Create($api)
      $req.Proxy = $null
      $req.Method = 'POST'
      $req.ContentType = 'application/json; charset=utf-8'
      $req.Headers.Add('Authorization', 'Bearer ' + $k)
      $req.Timeout = 120000
      $req.ReadWriteTimeout = 120000
      $req.ContentLength = $bytes.Length
      $s = $req.GetRequestStream()
      $s.Write($bytes, 0, $bytes.Length)
      $s.Close()
      $resp = $req.GetResponse()
      $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
      $txt = $sr.ReadToEnd()
      $sr.Close(); $resp.Close()
      return ($txt | ConvertFrom-Json)
    } catch {
      if ($i -eq 2) { return $null }
      Start-Sleep -Milliseconds 800
    }
  }
}

# ---- 自测：不调模型 ----
if ($SelfTest) {
  $fail = 0
  $fake = @'
- 图图早上起不来，闹钟要叫三遍｜来源：rsum-private.md｜长期作息
- 他讨厌别人半夜给他发工作消息｜来源：diary.txt｜边界
随便聊聊这句不算。
* 第三条用星号也算一条候选事实吧
'@
  $c = @(Get-Candidates $fake)
  if ($c.Count -ne 3) { $fail++; Write-Host ('  [失败] 应解析出 3 条候选，实际 ' + $c.Count) -ForegroundColor Yellow }
  if ($c[0] -notmatch '闹钟') { $fail++; Write-Host '  [失败] 第一条解析错' -ForegroundColor Yellow }
  $cut = Cut-Corpus ('啊' * 50) 10
  if ($cut.Length -le 10) { $fail++; Write-Host '  [失败] 裁剪后应有截断提示' -ForegroundColor Yellow }
  if (-not $cut.Contains('截掉了')) { $fail++; Write-Host '  [失败] 裁剪提示缺失' -ForegroundColor Yellow }
  $c2 = @(Get-Candidates '- 短')
  if ($c2.Count -ne 0) { $fail++; Write-Host '  [失败] 太短的候选应被丢掉' -ForegroundColor Yellow }
  if ($fail -eq 0) { Write-Host '每周事实候选自测通过（解析/裁剪/过滤 全过）' -ForegroundColor Green; exit 0 }
  exit 1
}

# ---- 备料 ----
$corpus = Get-Corpus $d
$facts = Get-ExistingFacts $d
$corpus = Cut-Corpus $corpus $MaxLen
if (-not $corpus.Trim()) { Write-Host '没有可读的小结/日记（rsum-*.md / diary.txt），先跑一轮再说。' -ForegroundColor Yellow; exit 1 }

$sys = '你是记忆整理员。给你一段「鱼图」最近的聊天小结和日记。'
$sys += "`n任务：找出 1-3 条关于「图图」（用户本人）的**长期稳定事实**——习惯、喜好、忌讳、重要人物、约定、作息、正在做的事。"
$sys += "`n硬规则：只写材料里明确出现过的，不许推测、不许编；材料里没有就一条都不写。"
$sys += "`n只写「图图本人」的事：群里其他成员、小说角色设定、别人家的习惯和生日，一律不写（那不是图图）。"
$sys += "`n和「已有固定事实」重复的不要写。"
$sys += "`n格式：每条一行，`- 事实内容｜来源：文件名`。不要任何别的话、不要解释。"
$sys += "`n最多 " + $MaxCandidates + ' 条。'
$user = "【已有固定事实（别重复）】`n" + $(if ($facts) { $facts } else { '（暂无）' }) + "`n`n【材料】`n" + $corpus

if ($DryRun) {
  $est = [math]::Round((($sys.Length + $user.Length) / 1.6) * 0.000001 + 0.00002, 4)
  Write-Host '=== 干跑：不调用模型 ==='
  Write-Host ('材料字数：' + $corpus.Length + '　已有事实字数：' + $facts.Length)
  Write-Host ('预计花费：约 ¥' + ($est.ToString('0.0000')) + '（一次调用）')
  Write-Host '跑法：weekly-facts.ps1'
  exit 0
}

if (-not $key) { Write-Host ('找不到 API key：' + $keyP) -ForegroundColor Red; exit 1 }

$body = @{
  model = $modelName
  temperature = 0.2
  max_tokens = 400
  messages = @(@{ role = 'system'; content = $sys }, @{ role = 'user'; content = $user })
}
Write-Host ('材料 ' + $corpus.Length + ' 字，问模型（' + $modelName + '）…') -ForegroundColor DarkGray
$obj = Invoke-Extract $body $apiUrl $key
if (-not $obj) { Write-Host 'API 调用失败（网络/额度），没生成候选。' -ForegroundColor Red; exit 1 }
$ans = ''
try { $ans = [string]$obj.choices[0].message.content } catch { }
if (-not $ans.Trim()) { Write-Host '模型没返回内容。' -ForegroundColor Yellow; exit 1 }

$cands = @(Get-Candidates $ans)
# 双保险：来源带群号（rsum-g<群号>）的一律丢——模型不一定听话，事实层只认私聊/日记
$beforeGrp = $cands.Count
$cands = @($cands | Where-Object { $_ -notmatch '来源[:：]\s*rsum-g\d+' })
if ($cands.Count -ne $beforeGrp) { Write-Host ('丢掉 ' + ($beforeGrp - $cands.Count) + ' 条「来自群里」的候选（群里的人不是图图）') -ForegroundColor Yellow }
if ($cands.Count -gt $MaxCandidates) { $cands = @($cands[0..($MaxCandidates - 1)]) }

$stateDir = Join-Path $d 'state'
if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir -Force | Out-Null }
$outP = Join-Path $stateDir ('fact-candidates-' + (Get-Date -Format 'yyyyMMdd') + '.md')

$lines = @()
$lines += '# 每周事实候选 ' + (Get-Date -Format 'yyyy-MM-dd HH:mm')
$lines += ''
$lines += '> 这些是脚本从最近的小结/日记里抽出来的**候选**，还没写进 permanent-facts.txt。'
$lines += '> 图图点头哪几条，就手动把那条（去掉「来源：」）贴进 permanent-facts.txt。'
$lines += '> 一条都不同意就整份删掉，脚本下周还会再提。'
$lines += ''
$lines += '## 候选（' + $cands.Count + ' 条）'
if ($cands.Count -eq 0) { $lines += '- （这次没有新东西值得进固定事实）' } else { foreach ($c in $cands) { $lines += '- ' + $c } }
$lines += ''
$lines += '## 原始回答备查'
$lines += '```'
$lines += $ans.Trim()
$lines += '```'
[System.IO.File]::WriteAllText($outP, ($lines -join "`r`n"), (New-Object System.Text.UTF8Encoding($true)))

Write-Host ''
Write-Host ('候选写完：' + $outP) -ForegroundColor Green
if ($cands.Count -eq 0) { Write-Host '这次没有新候选。' -ForegroundColor Yellow } else {
  Write-Host ('候选 ' + $cands.Count + ' 条：') -ForegroundColor Cyan
  foreach ($c in $cands) { Write-Host ('  - ' + $c) -ForegroundColor Cyan }
}
exit 0
