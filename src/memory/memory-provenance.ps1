# memory-provenance.ps1 -- 查「她自己说的事」有没有出处（防假记忆）
#
# 背景：2026-10-27 她凭空说「奶茶还温着 你喝不喝」——来源是 drive.json 里一句
# 模型生成的「想把昨天没喝完的奶茶热一下」。这类「模型自己生成、又注入回她脑子里」的
# 内容，等于潜在的假记忆源。
#
# 做法：把所有「可能被她当成事实」的自生成文件，逐行找带「物证词」的句子
# （昨天/上次/那杯/桌上/那次/那天/早上/他给我…），把这些句子的汉字两字词
# 拿去原始记录里找；一个都找不到的，就报「可能没出处」。
# 默认只提示，不判失败（-Fail 才 exit 1）；-SelfTest 跑内置用例。
param(
  [string]$Root = $PSScriptRoot,
  [switch]$Fail,
  [switch]$SelfTest,
  [switch]$Quiet,
  [int]$MaxReport = 40
)

$ErrorActionPreference = 'Stop'
$d = $Root
$markerRe = '昨天|前天|上次|上回|那杯|那张|那次|那天|桌上|早上|他给我|我昨天|你那个|你说的|你提过|你说过|你上次'

function ReadIf([string]$p) {
  try { if (Test-Path $p) { return [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) } } catch { }
  return ''
}

function Get-Corpus($root) {
  $sb = New-Object System.Text.StringBuilder
  foreach ($pat in @('archive-*.jsonl','brain-history-*.json','memory-archive.md','prompt-dump.txt')) {
    foreach ($f in @(Get-ChildItem (Join-Path $root $pat) -File -ErrorAction SilentlyContinue)) {
      [void]$sb.AppendLine((ReadIf $f.FullName))
    }
  }
  return $sb.ToString()
}

function Get-Bigrams([string]$s) {
  $out = @()
  $t = ($s -replace '[^\u4e00-\u9fa5]', '')
  for ($i = 0; $i -lt $t.Length - 1; $i++) { $out += $t.Substring($i, 2) }
  if ($out.Count -eq 0 -and $t.Length -ge 2) { $out += $t }
  return $out
}

function Test-NoSource([string]$line, [string]$corpusNorm) {
  if ($line.Length -lt 6) { return $false }
  if ($line -notmatch $markerRe) { return $false }
  $bg = @(Get-Bigrams $line | Sort-Object -Unique)
  if ($bg.Count -eq 0) { return $false }
  $hit = 0
  foreach ($b in $bg) { if ($corpusNorm.IndexOf($b, [StringComparison]::Ordinal) -ge 0) { $hit++ } }
  $ratio = [double]$hit / [double]$bg.Count
  return ($ratio -lt 0.15)
}

if ($SelfTest) {
  $okAll = $true
  # 语料里只有「编程 / 白米饭 / 昨天说想学做编程」，没有奶茶、没有桌面
  $corpus = '昨天说想学做编程图图喜欢吃白米饭'
  $corpusNorm = $corpus -replace '\s', ''
  if (-not (Test-NoSource '想把昨天没喝完的奶茶热一下' $corpusNorm)) { $okAll = $false; Write-Output '自测失败：没认出「昨天没喝完的奶茶」' }
  if (Test-NoSource '昨天说想学做编程' $corpusNorm) { $okAll = $false; Write-Output '自测失败：把有出处的句子误报' }
  if (Test-NoSource '今天想收拾桌面' $corpusNorm) { $okAll = $false; Write-Output '自测失败：没有物证词的念头不该报' }
  if (-not (Test-NoSource '桌上那杯奶茶是你留的' $corpusNorm)) { $okAll = $false; Write-Output '自测失败：没认出「桌上那杯」' }
  if ($okAll) { Write-Output '记忆出处自测通过（4/4）'; exit 0 } else { Write-Output '记忆出处自测失败'; exit 1 }
}

$sources = @(
  'state\drive.json',
  'her-day.txt',
  'self-model.md',
  'growth.md',
  'goals.json',
  'diary.txt',
  'daily-core.md',
  'memory-digest.md',
  'state\topic.json',
  'todos.json'
)

$corpusRaw = Get-Corpus $d
$corpusNorm = $corpusRaw -replace '\s', ''
$warn = @()
$checked = 0
foreach ($rel in $sources) {
  $p = Join-Path $d $rel
  if (-not (Test-Path $p)) { continue }
  $lines = @([System.IO.File]::ReadAllLines($p, [System.Text.Encoding]::UTF8))
  foreach ($ln in $lines) {
    $s = ([string]$ln).Trim()
    if ($s.Length -lt 6) { continue }
    $checked++
    if (Test-NoSource $s $corpusNorm) { $warn += [pscustomobject]@{ 文件 = $rel; 行 = $s } }
  }
}

if (-not $Quiet) {
  Write-Host ('记忆出处：查了 {0} 行，{1} 行可能没有出处' -f $checked, $warn.Count)
  $i = 0
  foreach ($w in $warn) {
    $i++
    if ($i -gt $MaxReport) { Write-Host ('  …还有 {0} 条' -f ($warn.Count - $MaxReport)); break }
    Write-Host ('  ! [' + $w.文件 + '] ' + $w.行)
  }
}

$logP = Join-Path $d 'memory-provenance.log'
try {
  [System.IO.File]::AppendAllText($logP, ('[' + (Get-Date -Format 'MM-dd HH:mm:ss') + '] 查 ' + $checked + ' 行，可疑 ' + $warn.Count + ' 行' + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
  foreach ($w in $warn) {
    [System.IO.File]::AppendAllText($logP, ('    [' + $w.文件 + '] ' + $w.行 + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
  }
} catch { }

if ($Fail -and $warn.Count -gt 0) { exit 1 }
exit 0