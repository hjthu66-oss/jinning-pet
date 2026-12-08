# fact-card.ps1 -- 记忆卡（memory-facts.md）的唯一写入口
# 2026-12-07 图图定的五步方案第 1 步：写入者统一（一处写，其余只读）
#
# 卡片 = 注入用的那份（提示词里【客观事实档案】）
# 权威账本 = memory-facts.jsonl（memory-store.ps1 的 Add-Fact），这里不碰
#
# 谁要往卡片上加东西都调这里的函数，不要再自己 AppendAllText：
#   self-learn-facts.ps1（每隔几小时自己学事实）
#   tools-b.ps1（friend_add 记好友）
# 瘦身时的整篇重写，也走 Write-CardAll，保证原子替换、不半截。

function Get-CardPath {
  param([string]$Path = '')
  if ($Path) { return $Path }
  return (Join-Path $PSScriptRoot 'memory-facts.md')
}

function Add-CardBlock {
  param(
    [string]$Header = '',
    [string[]]$Bullets = @(),
    [string]$Path = ''
  )
  $p = Get-CardPath $Path
  # 跟着现有卡片的换行走：卡片是 LF 就写 LF，别把文件搞成混合换行
  $eol = "`n"
  try {
    if (Test-Path $p) {
      $probe = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)
      if ($probe.Contains("`r`n")) { $eol = "`r`n" }
    }
  } catch { }
  $sb = New-Object System.Text.StringBuilder
  if ($Header) { [void]$sb.Append($eol + $Header + $eol) }
  foreach ($b in $Bullets) { if ($b) { [void]$sb.Append($b + $eol) } }
  $txt = $sb.ToString()
  if (-not $txt) { return }
  [System.IO.File]::AppendAllText($p, $txt, (New-Object System.Text.UTF8Encoding($false)))
}

function Add-CardLine {
  param([string]$Line, [string]$Path = '')
  if (-not $Line) { return }
  Add-CardBlock -Bullets @($Line) -Path $Path
}

function Write-CardAll {
  param([string]$Content, [string]$Path = '')
  $p = Get-CardPath $Path
  $dir = Split-Path $p -Parent
  $tmp = Join-Path $dir ('.card-' + [Guid]::NewGuid().ToString('N') + '.tmp')
  [System.IO.File]::WriteAllText($tmp, $Content, (New-Object System.Text.UTF8Encoding($false)))
  Move-Item -LiteralPath $tmp -Destination $p -Force
}
