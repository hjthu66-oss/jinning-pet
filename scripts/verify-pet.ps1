# verify-pet.ps1 -- 改完她的系统后跑这一支：BOM / 语法 / 端点 / 工具结构一次过
# 2026-12-05 建。背景：编辑器改 .ps1 会掉 UTF-8 BOM，PowerShell 5.1 按 ANSI 读中文注释 → 整份脚本解析失败，
# 而 pet-brain 是 dot-source 加载的，坏一份等于她的工具全瞎。所以每次改完必须跑这个。
# 判定口径：缺 BOM 但全文纯 ASCII 的文件不算问题（解析无影响）；缺 BOM 且含中文才算危险。
$ErrorActionPreference = 'Continue'
$root = 'D:\dsh-pet-tools'
$fail = 0
Write-Host '===== 1. 编码（BOM / 中文） =====' -ForegroundColor Cyan
$risky = @()
Get-ChildItem $root -Filter '*.ps1' -File | ForEach-Object {
  $bytes = [System.IO.File]::ReadAllBytes($_.FullName)
  $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
  if (-not $hasBom) {
    $nonAscii = $false
    foreach ($x in $bytes) { if ($x -gt 0x7F) { $nonAscii = $true; break } }
    if ($nonAscii) { $risky += $_.Name }
  }
}
if ($risky.Count) { Write-Host ("  危险（无 BOM 且有中文）: " + ($risky -join ', ')) -ForegroundColor Red; $fail++ }
else { Write-Host '  编码没问题（无 BOM 的都是纯 ASCII）' -ForegroundColor Green }
Write-Host '===== 2. 语法 =====' -ForegroundColor Cyan
$bad = @()
Get-ChildItem $root -Filter '*.ps1' -File | ForEach-Object {
  $t = $null; $e = $null
  $null = [System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$t, [ref]$e)
  if ($e.Count -gt 0) { $bad += ($_.Name + ':' + $e.Count) }
}
if ($bad.Count) { Write-Host ("  语法错: " + ($bad -join ', ')) -ForegroundColor Red; $fail++ } else { Write-Host ('  ' + (Get-ChildItem $root -Filter '*.ps1' -File).Count + ' 个脚本语法全通过') -ForegroundColor Green }
Write-Host '===== 3. 端点 =====' -ForegroundColor Cyan
foreach ($p in @(3000, 3507, 8088, 9880, 8188)) {
  $ok = (Test-NetConnection 127.0.0.1 -Port $p -WarningAction SilentlyContinue).TcpTestSucceeded
  $must = ($p -eq 3000 -or $p -eq 3507)
  $color = if ($ok) { 'Green' } elseif ($must) { 'Red' } else { 'DarkGray' }
  Write-Host ("  {0} {1} {2}" -f $p, $(if ($ok) { '在线' } else { '未监听' }), $(if ($must) { '(必须)' } else { '(按需)' })) -ForegroundColor $color
  if (-not $ok -and $must) { $fail++ }
}
Write-Host '===== 4. 工具结构 =====' -ForegroundColor Cyan
try {
  $defs = (Select-String -Path (Join-Path $root 'tool-defs.ps1') -Pattern "name\s*=\s*'([a-z_0-9]+)'" -AllMatches | ForEach-Object { $_.Matches } | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique).Count
  Write-Host ("  工具定义 " + $defs + " 个") -ForegroundColor Green
} catch { Write-Host '  读不到 tool-defs.ps1' -ForegroundColor Red; $fail++ }
Write-Host '===== 5. 提示词长度（读 brain-log 实跑值，不看 state\prompt-version.json） =====' -ForegroundColor Cyan
# 2026-12-05 图图批准（WB 评审4 §5 第 3 项）：原来只看语法和端口，提示词长度没人管；
#   brain-log 每轮记「长度=N」，这才是真实值（state\prompt-version.json 已废弃）。
try {
  $logP = Join-Path $root 'brain-log.txt'
  $tail = Get-Content $logP -Encoding UTF8 -Tail 600
  $hit = $tail | Select-String -Pattern '提示词真实长度=(\d+)' | Select-Object -Last 1
  $kind = '真实'
  if (-not $hit) {
    $hit = $tail | Select-String -Pattern '长度=(\d+)' | Select-Object -Last 1
    $kind = '骨架（旧口径）'
  }
  if ($hit -and $hit.Matches.Count -gt 0) {
    $len = [int]$hit.Matches[0].Groups[1].Value
    $ageMin = -1
    if ($hit.Line -match '^\[(\d\d)-(\d\d) (\d\d:\d\d:\d\d)\]') {
      try {
        $stamp = [datetime]::ParseExact(((Get-Date).ToString('yyyy') + '-' + $Matches[1] + '-' + $Matches[2] + ' ' + $Matches[3]), 'yyyy-MM-dd HH:mm:ss', $null)
        $ageMin = [int]((Get-Date) - $stamp).TotalMinutes
      } catch { $ageMin = -1 }
    }
    $tag = $kind
    if ($ageMin -ge 0) { $tag = $kind + '，' + $ageMin + ' 分钟前' }
    if ($len -lt 12000 -or $len -gt 20000) {
      Write-Host ("  提示词长度 " + $len + " 字符（" + $tag + "），超出 12000~20000 区间") -ForegroundColor Red; $fail++
    } elseif ($ageMin -gt 30) {
      Write-Host ("  提示词长度 " + $len + " 字符（" + $tag + "）——数据陈旧，先跟她聊一句再判") -ForegroundColor Yellow
    } else {
      Write-Host ("  提示词长度 " + $len + " 字符（" + $tag + "，正常区间内）") -ForegroundColor Green
    }
  } else {
    Write-Host '  brain-log 里没找到「提示词真实长度=」，跳过（先去跟她聊一句）' -ForegroundColor DarkYellow
  }
} catch { Write-Host '  读不到 brain-log.txt' -ForegroundColor DarkYellow }
Write-Host '===== 6. 核心身份文件 =====' -ForegroundColor Cyan
$coreP = Join-Path $root 'memory-core.md'
if ((Test-Path $coreP) -and ([System.IO.File]::ReadAllText($coreP, [System.Text.Encoding]::UTF8).Length -gt 100)) {
  Write-Host ("  memory-core.md 在（" + ([System.IO.File]::ReadAllText($coreP, [System.Text.Encoding]::UTF8).Length) + " 字符，固定注入）") -ForegroundColor Green
} else {
  Write-Host '  memory-core.md 缺失或过短（固定身份不注入了）' -ForegroundColor Red; $fail++
}
Write-Host '===== 7. 人格卡完整性（persona-base.txt 只读守卫） =====' -ForegroundColor Cyan
$pgP = Join-Path $root 'persona-guard.ps1'
if (Test-Path $pgP) {
  try {
    $pgOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $pgP 2>&1
    $pgCode = $LASTEXITCODE
    foreach ($ln in @($pgOut)) { Write-Host ([string]$ln) }
    if ($pgCode -eq 2) { $fail++ }
    elseif ($pgCode -eq 3) { Write-Host '  人格卡文件不见了大问题' -ForegroundColor Red; $fail++ }
  } catch {
    Write-Host ('  守卫跑不起来：' + $_.Exception.Message) -ForegroundColor Red; $fail++
  }
} else {
  Write-Host '  persona-guard.ps1 不在（人格卡没有守卫）' -ForegroundColor Red; $fail++
}
Write-Host ''
Write-Host '提示：改过 prompt-v2 / self-learn-facts / memory-store / memory-core 之后，另跑 probe-identity.ps1（身份三问）' -ForegroundColor DarkGray
if ($fail -eq 0) { Write-Host '结果: 通过（可以交付）' -ForegroundColor Green; exit 0 } else { Write-Host ("结果: 有 " + $fail + " 项没过，先别用") -ForegroundColor Red; exit 1 }