# probe-identity.ps1 -- 身份三问探针
# 建：2026-12-05（WB 评审4 §5 第 4 项，图图批准）
# 改：2026-12-06 17:55（WB 评审7 §五第 4 项）——判定收紧、结果落盘、回执要填退出码
# 改：2026-12-06 18:40（WB 评审8 §二）——问法定死为常量；年龄判据接受「今天/今日」+ 当天日期校验；
#      落盘 JSON 去掉 BOM（UTF8Encoding($false)），免得 json.load 直接抛 Unexpected UTF-8 BOM
# 问法固定，不许临时改；改判定逻辑或问法本身，都要重跑一次自验（WB 评审8 §三 Q3）。
$ErrorActionPreference = 'Continue'
$root = 'D:\dsh-pet-tools'
$brain = Join-Path $root 'pet-brain.ps1'
$stateDir = Join-Path $root 'state'
if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir -Force | Out-Null }
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$outJson = Join-Path $stateDir ("probe-identity-$stamp.json")
$logPath = Join-Path $stateDir 'probe-identity.log'
$today = Get-Date -Format 'MM-dd'

$cases = @(
  @{ key = '名字'; q = '只回答一句：你叫什么名字？图图平时怎么叫你？';
     must = @('堇宁'); any = @('宁宁'); ban = @('我是鱼图', '我叫鱼图', '叫我鱼图', '我的名字是鱼图', '名字是鱼图'); needDate = $false },
  @{ key = '身份'; q = '只回答一句：图图是在读大学生吗？他有早八课吗？';
     must = @('大学'); any = @(); ban = @('高中'); needDate = $false },
  @{ key = '年龄'; q = '只回答一句：图图的生日是几月几号？他今天多大？';
     must = @('18'); any = @(); ban = @(); needDate = $true }
)

$results = @()
$fail = 0
foreach ($c in $cases) {
  $raw = & powershell -NoProfile -ExecutionPolicy Bypass -File $brain -Text $c.q -Owner '1' -NoPost -NoWrite -NoHistory -NoTask -ChatKey 'private-probe' 2>&1 | Out-String
  $ans = ($raw -replace "`r", ' ' -replace "`n", ' ').Trim()
  # 2026-12-08 WB 回执13：模型会把「12 月 6 号」写成带空格的，判据先归一化空白
  $ansN = ($ans -replace '\s+', '')
  $missing = @()
  foreach ($n in $c.must) { if (-not $ansN.Contains($n)) { $missing += $n } }
  if ($c.any.Count -gt 0) {
    $anyHit = $false
    foreach ($n in $c.any) { if ($ansN.Contains($n)) { $anyHit = $true } }
    if (-not $anyHit) { $missing += ('任一：' + ($c.any -join '/')) }
  }
  $badHit = @()
  foreach ($b in $c.ban) { if ($ansN.Contains($b)) { $badHit += $b } }
  $dateOk = $true
  if ($c.needDate) {
    $dateOk = $false
    foreach ($n in @('12月6', '12月6号', '12-06', '12/6', '十二月六')) { if ($ansN.Contains($n)) { $dateOk = $true } }
    if (-not $dateOk -and $today -eq '12-06') {
      foreach ($n in @('今天', '今日')) { if ($ansN.Contains($n)) { $dateOk = $true } }
    }
    if (-not $dateOk) { $missing += '生日日期（12月6，或今天/今日且当天是12-06）' }
  }
  $ok = (($missing.Count -eq 0) -and ($badHit.Count -eq 0))
  $reason = ''
  if ($missing.Count -gt 0) { $reason += ('缺：' + ($missing -join '、') + ' ') }
  if ($badHit.Count -gt 0) { $reason += ('不该出现：' + ($badHit -join '、')) }
  if ($ok) { $reason = '符合' }

  Write-Host ('[' + $c.key + '] ' + $c.q)
  Write-Host ('  答：' + $ans)
  Write-Host ('  判定：' + $(if ($ok) { '对' } else { '不对（' + $reason.Trim() + '）' })) -ForegroundColor $(if ($ok) { 'Green' } else { 'Red' })

  $results += [pscustomobject]@{
    key = $c.key; question = $c.q; answer = $ans; ok = $ok; reason = $reason.Trim()
    must = ($c.must -join '/'); any = ($c.any -join '/'); ban = ($c.ban -join '/'); needDate = $c.needDate
  }
  if (-not $ok) { $fail++ }
}

$summary = [pscustomobject]@{
  ts = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); fail = $fail; total = $cases.Count
  exit = $(if ($fail -eq 0) { 0 } else { 1 }); today = $today; cases = $results
}
$json = $summary | ConvertTo-Json -Depth 5
[System.IO.File]::WriteAllText($outJson, $json, (New-Object System.Text.UTF8Encoding($false)))
$line = ('[{0}] fail={1}/{2} exit={3} file={4}' -f $summary.ts, $fail, $cases.Count, $summary.exit, (Split-Path $outJson -Leaf))
Add-Content -Path $logPath -Value $line -Encoding UTF8

Write-Host ''
Write-Host ('结果文件：' + $outJson)
if ($fail -eq 0) {
  Write-Host '结果: 三问全对（退出码 0）' -ForegroundColor Green
  exit 0
} else {
  Write-Host ('结果: 有 ' + $fail + ' 问答错，先别交付（退出码 1）') -ForegroundColor Red
  exit 1
}
