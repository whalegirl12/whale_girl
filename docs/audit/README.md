# whale_gril 架构审计 · 第一批总览、修复记录与分批审查手册

- 审计基线：`main` @ `f2fa0a3c`（2026-12-22），审计开始时工作树干净。**审计阶段为只读**（只新增 `docs/audit/`）；之后的修复已直接写入工作树，未 commit / push，逐项状态见 [00-fixes.md](00-fixes.md)。
- 本批定位：用户设想的第 1 步「架构重建 + 协议表 + 高风险点 + 下一批计划」，以及随后执行的「查到就修」：第一批发现 + 第二批（能力契约 63 项、启动器字段级核对）发现都在修复记录里逐条标状态。
- 要给 gpt6.3A 的分批评审提示词单独整理在 [PROMPT-gpt6.3A.md](PROMPT-gpt6.3A.md)。
- 后续追加要求（彻底删除共享池、知识库移到人设页「上下文与记忆」、剩余项由 DeepSeek 智能体团队自行拆分判断并修复）及最终验证以 [00-fixes.md](00-fixes.md) 的 §4 为准；`01`–`05` 报告保留为审计当时快照。
- 边界：不是全仓逐行审完，也不承诺“每个功能都对”——覆盖台账 + 契约测试 + 后续批次才兜底。

## 0. 这个仓库到底有多大（把范围说清楚，模型才不瞎编）

排除 `node_modules/build/.dart_tool/__pycache__` 后，按可审计源码估算：

| 区域 | 文件数 | 行数量级 | 说明 |
|---|---:|---:|---|
| `src/`（Node 内核） | 226 个 `.js` | ≈39,300 | 纯 JS，无运行时依赖；`pipeline/bot.js` 单文件约 117KB |
| `bridge/`（Windows 微信桥，Python） | 76 个 `.py` | ≈20,000 | `receiver/loop/sender/sticker/moments/voice` 等 mixin + `desktop_pipe` |
| `bridge_linux/`（Linux 桥 + Supervisor） | 38 个 `.py` | ≈9,700 | README 自述仍需 Ubuntu + 目标微信版本实机认证 |
| `launcher_flutter/lib/`（Flutter 启动器） | 97 个 `.dart` | ≈37,000 | `app/data/platform/ui` 四层；`data/theme` 占 19 个文件 |
| `tests/` | 349 个 `*.test.js` | （未计入上表） | 已有相当规模回归，但仍有盲区（见 M-01、M-04、M-05） |
| `vendor/`、`launcher/`（WPF 历史）、`website/`、`docs/` 等 | — | — | WPF 已停止功能维护（AGENTS.md），本批未审 |

**结论先行**：项目并非「没有架构」。`src/app.js:59-548` 的 `createRuntime()` 是唯一装配点，路由、宿主能力、插件分发、关闭闸门都有单一入口；乱的是**接口契约的同步**——同一事实在三四个协议层各写一份，改了一处其余没跟上。本轮 24 条发现里，绝大多数是这种「契约漂移 / 生产者缺失 / 只测了一半」，而不是「代码没组织」。

## 1. 报告与修复记录

| 文档 | 范围 | 怎么读 |
|---|---|---|
| [00-fixes.md](00-fixes.md) | **修复记录**：每条审计发现的最终状态（已修/已降级/待实机/待契约）、改动位置、验证命令与结果、未验证边界 | 先看这里了解当前代码状态 |
| [01-kernel-comm.md](01-kernel-comm.md) | Node 内核全局通信层：`server.js`、HTTP 路由与安全闸、`gateway.js`、插件 6 个聊天 hook、`capability` define→声明→授权→invoke/invokeHost、事件账本、trace、关闭闸门 | 先看 B 协议表，再看 D 分级（审计当时状态） |
| [02-cross-process.md](02-cross-process.md) | Node ↔ Python 桥接（Windows/Linux）↔ Flutter 启动器 ↔ 手机远程控制台：传输方式、鉴权、字段一致性、超时/幂等/回执 | 看 B1–B4 协议表、C 漂移表（X-01…X-04）；X-03/X-04 已部分修复 |
| [03-modules.md](03-modules.md) | 业务模块接口与调用关系：25 个 `runtime.*` 挂载项 + 22 个组件、11 条调用链（聊天、Agent 工具、持久任务、记忆、人设、日记、提醒、朋友圈、表情包、搜索、预算）、旧接口残留与新增模块接入结论 | 看 A1 挂载表、B 调用链、D 发现（M-01…M-13） |
| [04-capabilities.md](04-capabilities.md) | 第二批只读审计：63 个 enabled 能力逐个对照 registry/schema/handler；发现 C-01（P1 安全，已修）、C-02～C-05、C-06～C-10；含 manifest 两套校验差异矩阵与无调用方能力清单 | 看 §1 问题详述、§2 全量核对表 |
| [05-launcher-contracts.md](05-launcher-contracts.md) | 第二批只读审计：启动器 70 个 /api 字面量路径、36 组矩阵、24 个优先端点字段级核对；发现 L-01～L-08（其中 L-01 揭示 X-01 修复在真实控制器路径仍未生效） | 看 §C 问题表、§E 未核清单 |
| [PROMPT-gpt6.3A.md](PROMPT-gpt6.3A.md) | 给 gpt6.3A 的可直接复制提示词：总控建图、单批深审、功能相关性专项、接口变更影响、独立复核、修复实施、常用验证命令 | 直接复制使用 |

## 2. 发现总清单（去重后 24 条：P0×0、P1×1、P2×9、P3×14）

> 级别口径：P0＝阻断/数据丢失/安全；P1＝高影响回归或核心承诺失效（有测试或运行证据）；P2＝真实功能缺口/口径错误/契约漂移；P3＝可维护性、诊断、卫生或待契约确认。**「置信度」是静态证据强度，不等同于线上已发生。**

### P1（唯一一条，有自动化测试失败为证）

| ID | 问题 | 关键证据 | 验证状态 |
|---|---|---|---|
| **M-01** | 正常停机时 `app.stop@1` 插件回调永远投递失败：teardown 先关 `capabilities`，随后 `plugins.stop()` 再发 `app.stop@1` 被 `capability_shutdown` 拒绝；所有使用 `app.stop@1` 的插件收不到停机通知、无法清理自身资源 | `src/app.js:476-488,525-536`；`server.js:112-118`；`src/services/unifiedCapabilityDispatcher.js:115-116` | 实际运行 `node tests/plugin-lifecycle.test.js`：**5 pass / 1 fail**，失败 `tests/plugin-lifecycle.test.js:153-166`（`0 !== 1`），日志 `WARN src/app.js:484 [app.stop@1] 插件观察失败 … code=capability_shutdown`。修复前先保留此失败用例为红基线 |

### P2（功能/口径/契约问题，按修复优先级排序）

| ID | 归属报告 | 问题一句话 | 主要证据 |
|---|---|---|---|
| M-05 | 03 | `requestId` 用量身份只在 client 层写入，`usageSince()` 不消费；并发会话的 token/费用统计互相串入，并使预算校准因 `acc.calls>1` 跳过 | `src/llm/client.js:282-284,474-475`；`src/pipeline/usage.js:114-125`；`src/pipeline/bot.js:2044-2046,2133` |
| M-06 | 03 | `/api/budget/estimate` 把显示时区 `env.timezone` 当计费时区，预算页峰谷/金额与 `lastUsage.cost`（默认北京时间）不一致 | `src/http/routes/budget.js:8-18`；`src/services/budget.js:38-42,65-70`；`src/pipeline/usage.js:42` |
| M-04 | 03 | Agent 模式「时效统计强制预搜索」丢 `force`，会先多跑一次路由 LLM 调用；M-04b：内置搜索调用未传 `signal`，取消/断线不能中止搜索 | `src/pipeline/bot.js:1299-1329,1892-1907`；`src/services/search.js:128-148,245-250` |
| M-02 | 03 | 插件持久任务 `submitDurable()` 在 `src/` 无任何调用点，`replayDurable()` 启动空跑，`runtime.durableStore` 无读取者 | `src/services/unifiedCapabilityDispatcher.js:429-446`；`src/app.js:293-309`（grep 全 `src/` 仅定义处） |
| M-03 | 03 | 共享记忆池晋升 `promoteFact()/revokeShared()` 无产品入口，而 `sharedPool` 随默认开启的 `memoryV2` 每轮注入，恒为空 | `src/pipeline/bot.js:949-953`；`src/infra/features.js:89-95`；`src/memory/store.js:521-553` |
| X-01 | 02 | 启动器状态页「本次收发」恒为 0：内核 `Gateway.status()` 把 `received/replied/sent/failed` 平铺输出，Flutter 只读 `gateway['stats'][key]` | `src/adapters/gateway.js:441-473`；`src/services/status.js:96`；`launcher_flutter/lib/data/api/launcher_api.dart:150-157,200-208`；`status_page.dart:388`。已用纯内存探测确认真实 `status()` 无 `stats` 嵌套 |
| KCOMM-P2-01 | 01 | HTTP 请求体上限 2 MiB、超限返 413 并继续读完请求；大媒体/导入接口若未走独立上传会被截断（契约边界，需确认各导入路由与客户端处理） | `src/http/protocol.js:33-60`（交叉参考 `launcher-control.js:41-44` 的 8/16 MiB 上限） |
| KCOMM-P2-02 | 01 | 关闭闸门、排队、幂等缓存都在进程内（5 分钟/256 条）；重启或崩溃后外部副作用未知，需靠领域回执语义；未证实事故，属验证缺口 | `src/services/unifiedCapabilityDispatcher.js:26-41`；`docs/统一调度规范.md:147-154` |

### P3（14 条）

| ID | 摘要 |
|---|---|
| KCOMM-P3-01 | `dryRun` 语义与「ok≠送达」：本地桥接路径正常；未发现消费者仅凭 `ok` 判送达（`gateway.js:360-393`、`app.js:53-56`） |
| KCOMM-P3-02 | registry `message.sendImage@1` 在 level 4 `calls` 数组重复（`:81,121`），运行时 Set 去重，仅卫生问题 |
| KCOMM-P3-03 | trace JSONL 写失败静默（`src/core/trace.js:137-141`），设计有意，但缺失败计数/可观测性 |
| KCOMM-P3-04 | `/healthz` 不区分方法且仅表示进程存活（`router.js:58-62`）；监控应结合 `/api/status` 与桥接心跳 |
| M-07 | `memory/index.js:189-199` `consolidate/forget` 永久 `not_implemented` 占位，pipeline 绕过门面直调 store |
| M-08 | Agent 工具异常被折叠成 `{"error":"tool_failed"}` 且日志无错误码（`pipeline/agentLoop.js:216-231`），隐私安全但难诊断 |
| M-09 | `services/pluginSdk.js`、`services/stickerLibraryLocal.js` 仅测试引用，疑似孤立；外部工具是否消费待确认 |
| M-10 | `infra/configPatch.js ↔ persona/store.js` 存在按需 require 的惰性循环依赖（`configPatch.js:256`、`persona/store.js:104,210`） |
| M-11 | manifest 校验两套实现（`pluginProtocol.js:365` 与 `unifiedPluginRuntime.js:164-186,226-278`），存在市场通过与运行时拒绝漂移风险 |
| M-12 | 路由层多处跨层直调 store/service（care/memory/moments/reminders/stickers），绕过 host 能力统计与准入；多为注释声明的本机例外 |
| M-13 | 插件任务管理能力归属不对称：`reminders.list/cancel@1`、`moments.result@1` 不校验归属，`message.status@1` 严格过滤；是漏洞还是“全量管理权”待产品契约确认 |
| X-02 | Linux 桥 `daemon.py:1461-1473` 入站载荷缺 `at_me/mentioned_names/self_names/reply_to_bot`（`_inbound_payload` 定义未被调用）；`@别名` 靠正文仍可唤醒，但引用回复与群守卫退化；Linux 实机待验证 |
| X-03 | 桥接 webhook `timeout=(10, None)` 无读超时上限（`bridge/receiver_mixin.py:1023`），与内核可配为 0 的单轮预算叠加时，极端卡死会挂住接收线程 |
| X-04 | 启动器与远程控制台直连模式都不带 `x-bot-token`，只靠内核回环放行；若指向非回环地址会 403。`/api/care*` 也不像 group-idle 那样验桥接 token |

### 新增/近期模块接入结论（来自 03 报告 B 节）

- **已真实接线**：Agent 工具链（`Bot.decide → completeChat → runAgentLoop`）、朋友圈、日记、表情包、提醒、搜索（Agent 默认模式下由聊天模型工具选择取代路由）、用量预算、四类异步队列与 processes/relay 的插件授权冻结/复核。
- **部分接线/名不副实**：持久任务 `submitDurable()`（无生产者，仅测试直调）、共享记忆池晋升（无入口）、`memory/index.js` 部分门面占位。它们不是「孤岛模块」，而是「模块存在、主流程没接上最后一根线」。

## 3. 建议的修复顺序（先止血，再收口，不要一次性重构）

1. **波次 1（1 条，先做）**：M-01。在 `server.js` teardown 里把插件生命周期通知提前到 `capabilities` 关闭之前（或给关闭闸门加受控的生命周期通知通道）。**红基线已就绪**：`node tests/plugin-lifecycle.test.js` 当前 1 fail；修完全绿，并追加「关闭期间 `invokeHost` 仍拒绝新调用、`app.stop@1` 恰好一次」断言。不要 `git push`；按仓库约定走分支 + PR。
2. **波次 2（用量与预算口径，3 条）**：M-05、M-06、X-01。都是“契约两边不一致”，改动小、可独立验收；每条配一条跨端契约测试（Bot 并发用量隔离；固定时区 + 固定 `now` 的预算路由对账；`LauncherRuntimeSnapshot.fromJson` 读 `gatewayStats`）。X-01 建议先在内核 `status()` 补嵌套 `stats`（保留平铺字段），启动器可暂不动。
3. **波次 3（搜索与可靠性，3 条）**：M-04/M-04b 透传 `force/signal` 并补真实 `searchService.search` 的 Bot 级测试；X-03 加 webhook 读超时上限；KCOMM-P2-01 梳理各导入路由的 body 上限契约。
4. **波次 4（接线或明确降级，2 条）**：M-02、M-03。由产品负责人决策：要么接上真实生产者/入口（提醒/消息/朋友圈哪些能力允许持久重放需先定幂等与授权冻结），要么文档、默认开关、死字段明确标为预留；不要维持「看起来启用了实际空转」。
5. **波次 5（排期清理）**：M-07～M-13、KCOMM-P3-*、X-02、X-04。先定契约（尤其 M-13 的插件归属语义、X-04 是否支持远程启动器），再动代码；每项独立 PR，不与功能改动混在一起。
6. **回归纪律**：按 `AGENTS.md` 逐文件跑 `node tests/xxx.test.js`（`node --test tests/*` 在沙箱可能 EPERM），提交前 `node scripts/check-layers.js`、`node scripts/release-check.js`、`node scripts/privacy-scan.js .`。本批 lead 已跑 `check-layers`（226 文件无反向依赖，通过）与 `check-legacy`（通过）；没有跑全量测试、没有构建启动器。Flutter 修改按约定在 `launcher_flutter/` 跑 `flutter analyze`、`flutter test`。

## 4. 下一批范围（按“契约边界”切，不按文件平均用力）

| 批次 | 范围 | 目标问题 | 验收物 |
|---|---|---|---|
| B2 | `src/services/features/*`（19 个文件） ↔ `src/services/pluginProtocolRegistry.json` 的 input/output schema ↔ `pluginProtocol.js` / `unifiedPluginRuntime.js` | 每个 host 能力：handler 实际读取字段、输出形状、错误码与 schema 是否一致；manifest 两套校验的差异矩阵（M-11）；插件归属边界（M-13） | `docs/audit/04-capabilities.md`：能力→schema→handler→测试文件四列表；每条不一致带行号 |
| B3 | `src/adapters/gateway.js`、`src/http/routes/wechat.js`、`src/services/contacts.js`、`src/core/wechatSendPolicy.js`、`src/core/addressing.js`、`src/core/trigger.js` ↔ `bridge_linux` 对应实现 | X-02 的 Linux 实机确认；白名单/发言范围在两端判定是否同源 | `docs/audit/05-wechat-addressing.md` |
| B4 | Flutter `launcher_flutter/lib/platform/*`、`lib/app/*`、`lib/data/theme/*` 中所有 `/api/*` 调用的字段级核对（挑状态、提醒、朋友圈、表情包、主题四链先做） | X-01 同类漂移全量排查；Flutter 只有单测无真机时明确标注 | `docs/audit/06-launcher-contracts.md`：每个调用→内核路由→响应字段消费者；契约测试清单 |
| B5 | `bridge/`（Windows）剩余：voice/voice_media/emoji_vision/moments_ocr/pat_worker/send_state/inbox 状态机 ↔ 内核 `/api/vision`、`/api/stickers`、`/api/moments`、`/api/pat` | 媒体/语音/拍一拍在弱网、重复回执、崩溃重启下的结果语义 | `docs/audit/07-bridge-media.md` |
| B6 | 修复后复核（只审 diff + 相关调用链 + 测试），不做新一轮全仓扫描 | 确认修复没有破坏相邻契约（如给 `status()` 加嵌套 `stats` 后 remote-console、旧测试仍绿） | 每个 PR 一份复核记录 |

## 5. 可直接复制的提示词（结合本仓实测校准）

你用 gpt6.3A 时，核心是用户原话里那条原则，但再加三条**这次踩出来的经验**：

1. **给它验证命令和判据，不要只给约束**：这次唯一 P1 是评审员主动跑了 `node tests/plugin-lifecycle.test.js` 才抓到的；纯静态读代码时它起初只给了 6 条“高风险”里有 3 条是卫生问题。
2. **要求它做“严重级校准”并反驳自己**：第一版把“注册表重复声明”“trace 静默降级”列成 P1；追问实际消费方后按证据降到 P3。**没有消费方证据的功能猜测不许进 P1/P2**。
3. **要求它先写“不做什么/证据边界”**：本批沙箱里 `spawn EPERM` 的失败属于环境限制，不计为代码缺陷；网络查询失败不得写成“GitHub 上没有新 PR”。模型必须明说“静态/已运行/待确认”。

### 5.1 总控提示词（本仓特化版，第一轮只做架构地图）

```text
你是资深架构师 + 代码审计员。仓库：whale_gril（Node ≥22 CommonJS 内核 + Python 微信桥 + Flutter 启动器 + 手机远程控制台；WPF launcher/ 已停止功能维护，不在范围）。
本轮只做只读架构重建，不重写、不修 bug、不提交。基线 main @ f2fa0a3c（若 HEAD 已变先告诉我）。
先读 docs/架构总览.md、docs/统一调度规范.md、docs/能力契约规范.md 当线索，但一律回到当前代码核对；文档与代码不一致要单列为发现。

限制：每批只读指定范围；不要让我一次贴全仓。你可以用只读 grep/read，跑纯内存脚本；不要运行会写 data/ 的测试，不改源码/配置/测试/git。
输出（Markdown）：
A. 模块清单表：模块/职责/入口/对外接口/依赖/被依赖/生命周期/风险（含所在 file:line）
B. 协议表：HTTP 路由（方法、路径、鉴权、响应形状）、桥接轮询/回执、启动器 IPC、插件 hook、capability invoke/invokeHost、事件与关闭闸门。每行写清方向、payload、生产者、消费者、错误/超时/幂等/顺序/清理
C. 接口清单：定义位置、调用点、兼容性风险、是否缺适配层
D. 发现：ID | 级别 P0–P3 | 置信度 | 文件:行号 | 问题 | 证据短引 | 影响 | 修复建议 | 验证方法
E. 待确认清单 + 下一批范围

纪律：
- 无 file:line 证据的结论不写；无法确认标「待确认」，不猜。
- P1 起必须给出运行证据或明确调用方误用路径；只有风格/卫生影响的降为 P3。
- 每个级别附「为什么不是更高一级」的理由；无 P0 也要明说。
- 区分「静态确认」「已有测试且已运行通过」「测试失败」「环境限制未验证」。
- 最后列出你没读过但可能与结论相关的文件。
```

### 5.2 单批审计提示词（替换范围即可；示例为 B2 宿主能力层）

```text
你是代码审计员。本批只审：[范围，例：src/services/features/* + src/services/pluginProtocolRegistry.json + src/services/pluginProtocol.js + src/services/unifiedPluginRuntime.js]。
相关契约文档：docs/能力契约规范.md。已知上游报告：docs/audit/01-kernel-comm.md（读其结论作为线索，不重复审已结项）。
审查目标（按顺序）：(1) 每个 enabled capability：registry 的 input/output schema ↔ handler 实际读取/返回字段 ↔ 调用方传参 是否三方一致；(2) 错误码/HTTP 状态/失败分支是否按契约传递，有没有被吞掉；(3) 新增/改名能力是否留有旧调用点、死字段、重复校验；(4) 初始化/关闭顺序导致的调用失败；(5) 越权或归属语义与文档是否一致。

输出：
1. 覆盖清单：能力名 | input schema 行号 | handler 行号 | 调用点 | 核对结果（一致/漂移/待确认）——每个能力一行，不许抽样后声称全覆盖；没核的明确列出。
2. 问题表：ID | 级别 | 置信度 | 文件:行号 | 问题 | 证据短引 | 影响 | 修复建议 | 验证方法。每条附「为什么不是更高级/更低级」。
3. 与已有测试的对应：哪些问题有测试仍通过（测试盲区），哪些已被测试覆盖；给出可运行的具体命令。
4. 下一批建议范围。

禁止：修改任何文件（除指定的报告路径）；把风格意见混进 P0–P2；把推测写成现状。
```

### 5.3 接口变更影响分析提示词（适合每次接口/字段改动后单独跑）

```text
给定以下接口变更（diff 或旧/新定义）：[粘贴]
你是影响分析员。不要猜调用点，用只读检索给出证据。
1. 变更清单：接口/字段 | 旧签名或旧形状 | 新签名或新形状 | 向后兼容？（是/否/待确认）
2. 全量调用点表：生产者 文件:行号:行内容 / 消费者 文件:行号:行内容 / 是否需要改 / 是否已改。至少要查这些位置：src/（含 routes、features、services）、bridge/ 与 bridge_linux/、launcher_flutter/lib/、tools/remote-console/、tests/、scripts/。
3. 影响矩阵：模块 → 接口 → 风险 → 建议的适配层或弃用策略。
4. 漏改候选：仍引用旧名/旧字段的位置（区分「残留缺陷」与「有意兼容」）。
5. 回归测试清单：每条给具体 node tests/xxx.test.js 或 flutter test 路径；现有测试是否覆盖该变更。
6. 不确定项与需我确认的产品问题。
输出里每个「无需修改」的调用点也要写理由（一行）；无法确认标待确认。
```

### 5.4 修复实施提示词（拿到 P1/P2 之后，先修一条，不要批量重写）

```text
你是修复工程师。目标问题：M-01 [粘贴报告中的证据、影响、修复建议]。
约束：
- 只改与这个问题直接相关的源码与测试；不做顺手重构，不改格式，不动无关文件。
- 先写/保持一个能复现失败的最小测试并运行到红（给出命令与输出）；再修；修到绿，并证明原有相关用例不回归。
- 保留现有安全语义（鉴权、权限、隐私脱敏、幂等不跨进程等），修复方案如改变对外契约先停下来说明。
- 不发 git commit，不 push，不建 PR，除非我明确要求。
交付：改动文件与行号、根因一句话、复现命令（修复前/后）、回归命令与结果、遗留风险/未做项。
```

### 5.5 让另一个模型复核（这次实际用了的降噪手段）

```text
你是独立复核员，只读，不修改代码。下面是 A 模型产出的审计结论：[粘贴问题表]。
逐条做三件事：
1. 打开引用的 file:line，确认证据原文是否支持结论；行号错、描述夸大、把设计当缺陷的，标「不成立/需修正」并给正确行号。
2. 做严重级校准：追问实际消费方与运行证据。没有消费方误用路径的不要留在 P1；仅有风格/卫生影响的降为 P3；无 P0 也要明说。
3. 列出 A 同一范围内漏掉的可疑点（只列带行号的候选，不扩写）。
输出一张复核表：原 ID | 保留/降级/升级/驳回 | 理由（含行号证据） | 建议补充的验证命令。
```

---

**一句话给现在的你**：不用再问“帮我审全仓，确保每个功能都对”。把这句话换成 5.1，再把范围按第 4 节一批批喂给 gpt6.3A；每批只收「带行号、带级别理由、带验证命令」的结论，修完后用 5.4/5.5 收口。本轮已经按这个方式跑完第一批，仓库现在有 1 条带失败测试的 P1（停机回调丢失）可以立刻开始修。
