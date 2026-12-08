<#
.SYNOPSIS
  注册堇宁的每日/每周计划任务（当前用户，无需管理员）。
.DESCRIPTION
  tasks 列表来自 docs/operations.md；重复执行会覆盖同名任务。
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$pwsh = (Get-Command powershell.exe).Source
$tasks = @(
  @{ Name='DSH_Pet_SelfLearn';    Time='10:00'; Script='src\tasks\self-learn.ps1' },
  @{ Name='DSH_Pet_PhrasesLearn'; Time='11:20'; Script='src\tasks\memes-learn.ps1' },
  @{ Name='DSH_Pet_Study';        Time='15:30'; Script='src\tasks\study-learn.ps1' },
  @{ Name='DSH_Pet_ReadBook';     Time='23:10'; Script='src\tasks\read-book.ps1' },
  @{ Name='DSH_Pet_FactAudit';    Time='03:20'; Script='src\memory\fact-audit.py'; Weekly=$true }
)
foreach ($t in $tasks) {
  $cmd = if ($t.Script -like '*.py') { "python `"$root\$($t.Script)`"" } else { "`"$pwsh`" -NoProfile -ExecutionPolicy Bypass -File `"$root\$($t.Script)`"" }
  $args = @('/create','/tn',$t.Name,'/tr',$cmd,'/st',$t.Time,'/f')
  if ($t.Weekly) { $args += @('/sc','weekly','/d','SUN') } else { $args += @('/sc','daily') }
  & schtasks.exe @args | Out-Null
  Write-Host "registered $($t.Name) at $($t.Time)"
}
