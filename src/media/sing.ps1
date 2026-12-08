# 唱歌：用 DiffSinger（Opencpop 中文女声）按曲谱唱，输出 wav 路径
# TODO 加歌：新增 case 后，同步改 prompt-rules.txt 的【你会唱什么、点歌怎么接】（2026-11-11 WB 交接单 A）
param(
  [string]$Song = '小星星',
  [string]$Out = '',
  [int]$Transpose = -18,
  [double]$Speed = 1.0,
  [double]$Gap = 0.07
)
$ErrorActionPreference = 'Stop'
$py = 'D:\dsh-pet-tools\tools\py312-embed\python.exe'
$script = 'D:\dsh-pet-tools\ds-sing2.py'
if (-not $Out) { $Out = Join-Path $env:TEMP ('yutu-song-' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.wav') }

$segs = @()
switch -Wildcard ($Song) {
  '*小星星*' {
    $segs = @(
      '一闪一闪亮晶晶|C5 C5 G5 G5 A5 A5 G5|0.5 0.5 0.5 0.5 0.5 0.5 0.8',
      '满天都是小星星|F5 F5 E5 E5 D5 D5 C5|0.5 0.5 0.5 0.5 0.5 0.5 0.8',
      '挂在天上放光明|G5 G5 F5 F5 E5 E5 D5|0.5 0.5 0.5 0.5 0.5 0.5 0.8',
      '好像许多小眼睛|G5 G5 F5 F5 E5 E5 D5|0.5 0.5 0.5 0.5 0.5 0.5 0.8'
    )
  }
  '*两只老虎*' {
    $segs = @(
      '两只老虎两只老虎|C5 D5 E5 C5 C5 D5 E5 C5|0.4 0.4 0.4 0.4 0.4 0.4 0.4 0.6',
      '跑得快跑得快|E5 F5 G5 E5 F5 G5|0.45 0.45 0.6 0.45 0.45 0.6',
      '一只没有耳朵|G5 A5 G5 F5 E5 C5|0.4 0.4 0.4 0.4 0.4 0.8',
      '一只没有眼睛|G5 A5 G5 F5 E5 C5|0.4 0.4 0.4 0.4 0.4 0.8',
      '真奇怪真奇怪|C5 G5 C5 C5 G5 C5|0.45 0.45 0.7 0.45 0.45 0.9'
    )
  }
  default { throw ('不认识的歌: ' + $Song) }
}

$log = Join-Path $env:TEMP ('yutu-songlog-' + [guid]::NewGuid().ToString('N').Substring(0,6) + '.txt')
$errLog = Join-Path $env:TEMP ('yutu-songerr-' + [guid]::NewGuid().ToString('N').Substring(0,6) + '.txt')
$segFile = Join-Path $env:TEMP ('yutu-segs-' + [guid]::NewGuid().ToString('N').Substring(0,6) + '.txt')
if ($Speed -ne 1.0) {
  $segs = $segs | ForEach-Object {
    $pp = $_.Split('|')
    $d = ($pp[2].Trim() -split '\s+') | ForEach-Object { [string]([math]::Round([double]$_ * $Speed, 2)) }
    $pp[0] + '|' + $pp[1] + '|' + ($d -join ' ')
  }
}
[System.IO.File]::WriteAllText($segFile, ($segs -join "`r`n"), [Text.UTF8Encoding]::new($false))
$env:PYTHONUTF8 = '1'
$proc = Start-Process -FilePath $py -ArgumentList @($script, '--out', $Out, '--segs-file', $segFile, '--transpose', [string]$Transpose, '--gap', [string]$Gap) -NoNewWindow -PassThru -RedirectStandardOutput $log -RedirectStandardError $errLog
if (-not $proc.WaitForExit(300000)) { try { $proc.Kill() } catch { }; throw '唱歌超时（300 秒）' }
Remove-Item $segFile -Force -ErrorAction SilentlyContinue
if ((Test-Path $Out) -and ((Get-Item $Out).Length -gt 10000)) {
  Remove-Item $log, $errLog -Force -ErrorAction SilentlyContinue
  Write-Output $Out
} else {
  Get-Content $log -Tail 8 -ErrorAction SilentlyContinue | Out-Host
  Get-Content $errLog -Tail 15 -ErrorAction SilentlyContinue | Out-Host
  throw '唱歌失败（没生成 wav）'
}
