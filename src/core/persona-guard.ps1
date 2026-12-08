# persona-guard.ps1 -- 人格卡只读守卫（2026-12-07 五步方案第 2 步）
#
# 做什么：
#   - 记下 persona-base.txt 的指纹（SHA256 + 大小 + 行数 + 时间），存在 state\persona-card.json
#   - 每次检查都拿现在的文件和指纹比：一致 = 绿；不一致 = 红（退出码 2），并说出差在哪
#   - 把文件设成「只读」属性，防止编辑器手滑覆盖、防止程序误写
#   - 小镇那份人设副本，也记一个「它是用哪一版人格卡生成的」的指纹，对不上就提醒
#
# 用法：
#   powershell -File persona-guard.ps1              # 看状态（verify-pet 就是调这个）
#   powershell -File persona-guard.ps1 -Seal        # 确认这次改动是有意的，把新指纹封存
#   powershell -File persona-guard.ps1 -Unlock      # 临时解锁（要改人格时先解锁）
#   powershell -File persona-guard.ps1 -Lock        # 改完再锁上
#   powershell -File persona-guard.ps1 -SyncTown    # 小镇副本与本卡同源了，盖个章
#
# 改人格的正确流程：
#   1) -Unlock  2) 改 persona-base.txt  3) -Seal  4) 改 CHANGELOG  5) 跑 verify-pet

param(
  [switch]$Seal,
  [switch]$Unlock,
  [switch]$Lock,
  [switch]$SyncTown,
  [switch]$Status,
  [string]$Root = ''
)

$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = $PSScriptRoot }
$personaP = Join-Path $Root 'persona-base.txt'
$stateP = Join-Path $Root 'state\persona-card.json'
$townCfg = '$env:USERPROFILE\.dsh\fishbowl-town\settings.json'

function Get-Sha256([string]$path) {
  if (-not (Test-Path $path)) { return '' }
  return (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLower()
}

function Get-Info([string]$path) {
  $b = [System.IO.File]::ReadAllBytes($path)
  $t = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
  return [ordered]@{
    sha   = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLower()
    bytes = $b.Length
    chars = $t.Length
    lines = ($t -split "`n").Count
    mtime = (Get-Item -LiteralPath $path).LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
  }
}

function Read-State {
  if (Test-Path $stateP) {
    try { return (Get-Content $stateP -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { }
  }
  return $null
}

function Write-State($obj) {
  $dir = Split-Path $stateP -Parent
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $json = $obj | ConvertTo-Json -Depth 5
  [System.IO.File]::WriteAllText($stateP, $json, (New-Object System.Text.UTF8Encoding($false)))
}

if (-not (Test-Path $personaP)) {
  Write-Host ('找不到人格卡：' + $personaP) -ForegroundColor Red
  exit 3
}

$cur = Get-Info $personaP
$st = Read-State

# --- 只锁 / 只解 ---
if ($Unlock) {
  (Get-Item -LiteralPath $personaP).IsReadOnly = $false
  Write-Host '已解锁 persona-base.txt（改完记得 -Seal 再 -Lock）' -ForegroundColor Yellow
  exit 0
}
if ($Lock) {
  (Get-Item -LiteralPath $personaP).IsReadOnly = $true
  Write-Host '已锁上 persona-base.txt（只读）' -ForegroundColor Green
  exit 0
}

# --- 封存 ---
if ($Seal) {
  $obj = [ordered]@{
    path      = $personaP
    sha       = $cur.sha
    bytes     = $cur.bytes
    chars     = $cur.chars
    lines     = $cur.lines
    mtime     = $cur.mtime
    sealedAt  = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    sealedBy  = $env:USERNAME
  }
  if ($st -and $st.sha -and ($st.sha -ne $cur.sha)) {
    $obj.prevSha = $st.sha
    $obj.prevSealedAt = $st.sealedAt
  }
  Write-State $obj
  try { (Get-Item -LiteralPath $personaP).IsReadOnly = $true } catch { }
  Write-Host ('已封存：' + $cur.sha.Substring(0,12) + '（' + $cur.bytes + ' 字节 / ' + $cur.lines + ' 行），并锁成只读') -ForegroundColor Green
  exit 0
}

# --- 小镇副本盖章 ---
if ($SyncTown) {
  if (-not (Test-Path $townCfg)) { Write-Host '小镇 settings.json 不在' -ForegroundColor Yellow; exit 0 }
  try {
    $cfg = Get-Content $townCfg -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($cfg.fish -and $cfg.fish.Count -gt 0) {
      $fish = $cfg.fish[0]
      $__at = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
      $fish | Add-Member -NotePropertyName personaCardSha -NotePropertyValue $cur.sha -Force
      $fish | Add-Member -NotePropertyName personaCardAt -NotePropertyValue $__at -Force
      # 2026-12-07 评审10 L3：persona-town.txt 是 persona-base.txt 的派生副本，一并盖章
      $__tsha = ''
      $__townTxt = Join-Path $Root 'persona-town.txt'
      if (Test-Path -LiteralPath $__townTxt) {
        $__tsha = (Get-FileHash -LiteralPath $__townTxt -Algorithm SHA256).Hash.ToLower()
        $fish | Add-Member -NotePropertyName personaTownSha -NotePropertyValue $__tsha -Force
        $fish | Add-Member -NotePropertyName personaTownAt -NotePropertyValue $__at -Force
        $fish | Add-Member -NotePropertyName personaTownNote -NotePropertyValue 'persona-town.txt 是派生副本；改人格以 persona-base.txt 为准' -Force
      }
      $json = $cfg | ConvertTo-Json -Depth 12
      [System.IO.File]::WriteAllText($townCfg, $json, (New-Object System.Text.UTF8Encoding($false)))
      Write-Host ('小镇副本已盖章：personaCardSha = ' + $cur.sha.Substring(0,12) + ' / personaTownSha = ' + $(if ($__tsha) { $__tsha.Substring(0,12) } else { '(缺)' })) -ForegroundColor Green
      exit 0
    }
  } catch { Write-Host ('盖章失败：' + $_.Exception.Message) -ForegroundColor Red; exit 1 }
  Write-Host 'settings.json 里没有 fish[0]' -ForegroundColor Yellow
  exit 0
}

# --- 默认：看状态 ---
$code = 0
if (-not $st -or -not $st.sha) {
  Write-Host ('  人格卡未封存（' + $cur.sha.Substring(0,12) + '），跑一次 -Seal 建立基线') -ForegroundColor Yellow
  $code = 1
} elseif ($st.sha -eq $cur.sha) {
  Write-Host ('  人格卡一致：' + $cur.sha.Substring(0,12) + '（' + $cur.bytes + ' 字节 / ' + $cur.lines + ' 行，' + $cur.mtime + '）') -ForegroundColor Green
} else {
  Write-Host '  人格卡被改过（指纹对不上）' -ForegroundColor Red
  Write-Host ('    封存时：' + $st.sha.Substring(0,12) + '  ' + $st.bytes + ' 字节 / ' + $st.lines + ' 行 / ' + $st.mtime) -ForegroundColor Red
  Write-Host ('    现在  ：' + $cur.sha.Substring(0,12) + '  ' + $cur.bytes + ' 字节 / ' + $cur.lines + ' 行 / ' + $cur.mtime) -ForegroundColor Red
  Write-Host '    若是有意改的：-Seal 重新封存 + 写 CHANGELOG；若是误写：从 _bak 还原' -ForegroundColor Yellow
  $code = 2
}

try {
  $ro = (Get-Item -LiteralPath $personaP).IsReadOnly
  if ($ro) { Write-Host '  只读属性：已锁' -ForegroundColor Green }
  else { Write-Host '  只读属性：未锁（容易被误写）' -ForegroundColor Yellow }
} catch { }

# 小镇副本同源检查
try {
  if (Test-Path $townCfg) {
    $cfg = Get-Content $townCfg -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($cfg.fish -and $cfg.fish.Count -gt 0) {
      $townSha = [string]$cfg.fish[0].personaCardSha
      if (-not $townSha) {
        Write-Host '  小镇副本：没有盖章（不知道它是哪版人格卡生成的）' -ForegroundColor DarkYellow
      } elseif ($townSha -eq $cur.sha) {
        Write-Host '  小镇副本：与本卡同源' -ForegroundColor Green
      } else {
        Write-Host ('  小镇副本：用的是旧版人格卡（' + $townSha.Substring(0,12) + '），本卡是 ' + $cur.sha.Substring(0,12)) -ForegroundColor Yellow
      }
    }
  }
} catch { }

exit $code
