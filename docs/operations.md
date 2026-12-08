# 运维

## 计划任务

| 任务 | 时间 | 作用 |
|---|---|---|
| DSH_Pet_SelfLearn | 10:00 | 自学（新闻/资料） |
| DSH_Pet_PhrasesLearn | 11:20 | 梗与口头语 |
| DSH_Pet_Study | 15:30 | 学习进度 |
| DSH_Pet_FactAudit | 周日 03:20 | 事实卡审计 |
| DSH_Pet_PeopleRoster | 周日 03:00 | 好友名册重建 |
| DSH_Pet_ReadBook | 23:10 | 睡前读书 |

注册：`scripts\register-tasks.ps1`（需要当前用户权限，不需要管理员）。

## 体检

```powershell
powershell -ExecutionPolicy Bypass -File scripts\verify-pet.ps1
```

检查项：语法（PS 5.1 `-Command` 解析）、BOM、工具重名、提示词新鲜度（<30 分钟）、注入长度、日志尾部错误。

## 恢复

1. **备份优先**：`_bak\` 与 `%USERPROFILE%\.dsh\pet-backup\` 双份；改脚本前先备份。
2. **恢复人格**：`restore-soul.ps1`（从最近备份复制 persona/memory/state）。
3. **恢复任务**：`scripts\register-tasks.ps1` 重建计划任务。
4. **恢复会话**：`D:\recovery\dumps`（如存在）按日期回灌。

## 常见故障

| 现象 | 原因 | 处理 |
|---|---|---|
| 整轮 API 400 | 工具重名 | `-DumpTools` 查重 |
| 提示词乱码 | ps1 少了 BOM | 补 BOM 后 parse 校验 |
| 记忆不更新 | 8088 挂了且无兜底 | 查 8088，兜底 `mem-lex` |
| 余额误报 | 旗标过期 | 周期刷新 `Update-BalanceFlag` |
| 消息 09:53 后全丢 | 上报端口缺 3507 | 补前缀并重启桥 |

## 约定

- 只改脚本，不改运行中的记忆文件；改记忆走 `fact-write.py`。
- 每次改动写 `CHANGELOG.md`，注明原因与回滚方式。
- 不把密钥、QQ 号、个人路径写进仓库。
