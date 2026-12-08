# 同类项目借鉴清单（2026-12-08）

来源：GitHub + 公开文档（DSH 插件市场没有可离线检索的目录，只有已装插件列表）。
筛选标准：能不能补上我们**当前真实缺口**（记忆生命周期、写入审计、人格漂移、发信回执），
不考虑"多智能体编排/UI 外壳"这类我们已有的东西。

## 一、Letta（MemGPT 原班人马）
- 仓库：https://github.com/letta-ai/letta ；论文 arXiv:2310.08560
- 机制：core memory（常驻上下文，agent 自己用 `core_memory_append` / `core_memory_replace` 改）＋ recall（对话历史）＋ archival（外部库，按需检索）。
- 对我们：我们的 `memory-core.md` 是**只读钉死**的，她不能改。可以借"可编辑但需审批"的中间态：她提议改核心身份 → 进提案队列 → 你点一次才生效。
- 不抄：整套 agent runtime（我们已有 DSH）。

## 二、Zep / Graphiti
- 论文：https://arxiv.org/abs/2501.13956 ；仓库：https://github.com/getzep/graphiti
- 机制：**时序知识图谱**，每条事实带 `valid_from / valid_to`，新事实可以"接替"旧事实而不是追加；能回答"三月份时我们以为是什么"。
- 对我们：`memory-facts.md` 是**追加 + 滚动截断**，12-05 那次丢档就是这么丢的；加了有效期后，"她以前以为 X，后来改成 Y"可查、可回滚。
- 成本：不需要上图谱数据库，md 里每条前面加 `[起-止]` 就够。

## 三、Mem0
- 仓库：https://github.com/mem0ai/mem0
- 机制：抽取 → 与已有记忆比对 → 判定 ADD / UPDATE / DELETE / NONE 再落库；矛盾时更新而不是堆叠。
- 对我们：`memory-store.ps1` 现在是 append-only，同一个人今天"在杭州"、明天"在南京"会两条并存；借它的"四选一"判定即可。
- 成本：一次模型调用（约 300 token），可只在"新事实与旧事实余弦 > 0.85"时触发。

## 四、Cognitive-Core（同类"AI 陪伴"项目，最贴我们的场景）
- 仓库：https://github.com/amarisaster/Cognitive-Core
- 机制（值得抄的三样）：
  1. **提案式写入**：写记忆先落 proposal，主人在审阅队列里接受/拒绝，避免"静默写错"；
  2. **salience / decay / outcome 评分**：每条记忆有权重、会衰减、按结果回填；
  3. **drift detection（声音区分度评分）**：定期用固定问题测"还是不是她"，低于阈值告警。
- 对我们：第 1 条治"她乱写记忆"，第 3 条把我们现有的 `probe-identity.ps1`（3 问）扩成 10 问 + 分数。
- 不抄：它整套 51 张表 / 73 个工具，太重。

## 五、SillyTavern 的记忆扩展（角色扮演社区，最成熟）
- Vector Storage / Data Bank：https://docs.sillytavern.app/extensions/smart-context/
- 综述：https://tavernsprite.com/blog/best-sillytavern-memory-extensions/
- 机制：**摘要保主线 + 向量抓细节**，两者分工；"总结"按轮数触发，不是每轮都总结。
- 对我们：我们只有 digest（30 条）+ 向量检索，缺"按轮数触发的会话摘要"；可借它"每 N 轮压一次、压完存摘要库"的节奏。

## 六、akitaonrails/ai-memory（跨 agent 交接）
- 仓库：https://github.com/akitaonrails/ai-memory
- 机制：把"当前任务状态 / 已改文件 / 待办"写成固定格式的交接文件，任何 agent 接手先读它。
- 对我们：我们已经手写了 `交接-WorkBuddy给DSH-*.md`，但格式不固定、不会自动更新；可借它的模板，每次 DSH 会话结束自动刷新。

## 七、结论：三条最值得先做（按 ROI 排序）

### P1 事实生命周期（Zep 轻量版 + Mem0 四选一）
- 改 `memory-store.ps1` 的 `Add-Fact`：新事实先与同主题旧事实比对 →
  - 矛盾 → 旧条目改写为 `~~旧~~（2026-12-08 起改为：新）`，并记 `superseded_by`；
  - 重复 → 跳过；
  - 新增 → 追加。
- md 每条加 `[2026-12-08 起]`；注入时只取"有效"条目。
- 预计 60 行 + 一次回归；直接治"12-05 丢档"和"同一个人两个城市"。

### P2 写入提案队列（Cognitive-Core proposal）
- `self-learn-facts.ps1` 不再直接写 md，先写 `state\memory-proposals.jsonl`；
- 每日 20:00 汇总成一条 QQ 消息发给你：`[提案] 3 条待批`，你回"1 收 2 拒"即可；
- 预计 40 行；治"她静默写错记忆"。

### P3 人格漂移评分（Cognitive-Core drift）
- 把 `probe-identity.ps1` 从 3 问扩到 10 问，每题给 0/1/2 分，周均 < 70 告警；
- 答案与基线做向量相似度，低于 0.75 视为"答偏了"；
- 预计 30 行；治"越改越不像她"。

（P4 发信回执 `sent-log.jsonl` 是我们自己的缺口，上面几家都没有，另开一条，不占借鉴额度。）
