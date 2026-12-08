# 2026-12-05 22:20 图图定的三条规矩（堇宁）：
#   1) 动手之前先问一句：装东西、下载、改配置、改计划任务，不先问就不许直接做。
#   2) 受保护的地方一律不许删：程序目录、配置、桌面、文档、备份、系统目录。删别的也要先列清单。
#   3) 说"弄好了"就得真有工具回执：没有回执的完成宣称，出口补一句"还没真做完"。
# 这个文件只放判断函数，不做任何写操作。

# 受保护的路径（命中即硬拒绝删除）
$script:JNProtectedPaths = @(
    'D:\DeepSeek',
    '$env:USERPROFILE\.dsh',
    '$env:USERPROFILE\Documents',
    '$env:USERPROFILE\Desktop',
    'D:\recovery',
    'C:\dsh-pet-backup',
    'D:\dsh-pet-backup',
    'C:\Windows',
    'C:\Program Files',
    'C:\Program Files (x86)',
    'AppData\Roaming\Microsoft\Windows\Start Menu'
)

# 这条命令属于哪一类"会改变机器状态"的动作：delete / install / download / config / ''
function Get-ChangeKind([string]$cmd) {
    if (-not $cmd) { return '' }
    if ($cmd -match '(?i)(Remove-Item|Remove-ItemProperty|\brd\b|\brmdir\b|\bdel\b|\berase\b|\brimraf\b|\bunlink\b|\bClear-Content\b|\bMove-Item\b.*-Destination\s+\$env:TEMP)') { return 'delete' }
    if ($cmd -match '(?i)(winget\s+install|choco\s+install|scoop\s+install|npm\s+(i|install|add)\b|pnpm\s+(add|install)\b|yarn\s+add\b|pip\s+install|msiexec|Install-Package|Install-Module|\.msi\b|setup\.exe)') { return 'install' }
    if ($cmd -match '(?i)(Invoke-WebRequest[^\r\n]*-OutFile|curl[^\r\n]*\s-o\s|wget[^\r\n]*\s-O\s|Start-BitsTransfer|Expand-Archive|\btar\s+-x)') { return 'download' }
    if ($cmd -match '(?i)(schtasks\s+/create|Set-ScheduledTask|Register-ScheduledTask|Unregister-ScheduledTask|Set-Service|sc\s+config|New-ItemProperty|Set-ItemProperty[^\r\n]*HK|reg\s+add)') { return 'config' }
    return ''
}

# 命令里是否出现受保护路径
function Get-ProtectedHit([string]$cmd) {
    if (-not $cmd) { return '' }
    foreach ($p in $script:JNProtectedPaths) {
        if ($cmd.IndexOf($p, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { return $p }
    }
    return ''
}

# 图图这句话本身是不是在下达"去做"的指令（是的话就不用再问一遍）
function Test-OwnerAskedToAct([string]$text) {
    if (-not $text) { return $false }
    return ($text -match '(?i)(帮我装|给我装|装上|装好|安装一下|安装包|下载|下一下|拉一下|拉下来|删掉|删了|删除|卸载|改成|改一改|设置一下|建一个|新建|更新一下|升级|清掉|清空|跑一下|执行一下|动手)')
}

# 出口：没有工具回执却宣称做完，就补一句实话
function Add-ClaimGuard([string]$text, [bool]$didOk) {
    if ($didOk -or -not $text) { return $text }
    if ($text -match '(装好了|装上了|安装好了|安装好了|已经装好|下好了|下载好了|弄好了|搞定了|已经弄好|跑通了|弄完了|已经完成|已完成|已经弄上)') {
        return ($text + '（这句我得说清楚：这一步我还没真做完，别当成了。）')
    }
    return $text
}
