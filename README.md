# PC Hardware Workbench

[中文](README.md) | [English](README.en.md)

**Windows 电脑诊断与安全调参 Agent Skill。** 在 Codex、DeepSeek Harness
或其他兼容 Agent 中读取本机硬件信息，分析 HWiNFO、PresentMon、本地 3DMark 结果、日志和截图，
先整理证据与缺失项，再给出排查、调参或升级建议。所有硬件变更都由你手动完成。

当前源码版本为 **2.9.5 公开测试版**，公开测试标签为 `2.9.5-test.1`。
目前没有正式稳定版；正式附件、发布时间和最终校验和以 GitHub Releases 为准。
2026-12-22 已完成本地预构建与离线验收。

本版发行说明见 [2.9.5-test.1 发行说明](docs/releases/2.9.5-test.1.md)、
[已知问题](KNOWN-ISSUES.md)和[测试报告](TEST-REPORT.md)。

[下载 PCHW Skill](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v2.9.5-test.1/pc-hardware-workbench-v2.9.5-test.1-installer.zip) ·
[下载 SkillDock rc.8 用户包](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v0.1.0-rc.8/SkillDock-PCHW-0.1.0-rc.8-win-x64-user.zip) ·
[下载 Portable](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v2.9.5-test.1/pc-hardware-portable-v2.9.5-test.1.zip) ·
[项目展示](https://feng23-feng.github.io/pc-hardware-workbench/skill-evolution/)

<p align="center">
  <img src="docs/skill-evolution/assets/pchw-start-desktop.png"
       alt="SkillDock 输入问题并添加 HWINFO CSV、日志或截图的起始界面"
       width="960">
</p>

## 能解决什么问题

- **检查当前配置。** 读取处理器、显卡、主板、内存、存储、显示器和电池等可见信息，
  并明确哪些字段无法读取，不猜缺失型号。
- **分析卡顿、掉帧和温度问题。** 读取 HWiNFO/PresentMon CSV、传感器快照和日志，
  保留时间窗口、采样间隔、缺失值与来源，输出可追溯的图表和判断依据。
- **降低盲目调参风险。** CPU/GPU 调参先检查设备、基线、固定负载、恢复路径和停止
  条件；信息不足时只给补证动作，不生成可直接套用的参数。
- **判断继续使用、维护还是升级。** 结合设备、场景、预算和现有证据比较方案，不用
  单个跑分替代硬件诊断。

PCHW 是一个 Agent Skill，不是独立聊天机器人。Agent 负责对话与推理；本机工具负责
只读采集、确定性分析和证据校验。需要图形面板时，再选择可选的 SkillDock。


## 2.9.5 带来的变化

- **直接分析本地成绩。** 可以读取一个 `.3dmark-result`，或在明确授权的目录中预览并
  选择结果。Time Spy Custom、Steel Nomad Stress Test 等受支持记录也可识别和读取，
  并报告运行状态、未计算/未运行占位和压力循环处理；标准分数比较、目标与保留率分析
  只适用于满足项目、版本、完成状态、分数对象和可比条件的结果。不会自动扫描磁盘，
  不读取 SI 或监控数据，也不提供在线认证。
- **把多轮结果放在一起看。** 支持运行/配置对比、GPU 电压与频率（V/F）分布、单目标
  结果、性能与代价，以及相邻配置收益。五类结果都不用先生成图就能取得结构化文字
  摘要；运行/配置对比、V/F 分布和相邻配置收益还可按需查看概览、详细或明确展开全部，
  单目标结果和性能与代价分析不提供这套分层视图。摘要大小和资源消耗取决于输入。
- **按问题选择专业分析。** 自然语言会先判断要解决的是成绩、帧时间、遥测、调校还是
  升级问题；先给文字结论，只有明确需要图表时才生成并展示可视化结果。
- **减少无关追问和过程噪音。** 先复用已经确认的事实，只询问会改变判断的问题；普通
  概念、短结果和只读分析可以自然结束，不强制进入完整模板或技术流程。
- **受控执行更透明。** 本地子进程有超时和清理边界，临时目录会随所属任务收尾；仍不
  承诺零测量干扰，也不自动修改 BIOS、驱动、频率、电压、功耗墙或风扇。
- **安装包更精简、校验更完整。** 普通用户包排除仓库测试；Installer 再排除不参与
  使用流程的贡献指南和站点预览图，保留运行脚本、用户文档、必要图片与许可。
  Portable 保留完整运行树与许可文件，生成的清单逐项记录实际发行内容。

## 选择安装方式

| 你的场景 | 选择 | 安装后得到 |
| --- | --- | --- |
| 在 Codex 或其他兼容 Agent 中聊天、采集和分析 | **PCHW Skill** | 完整 Skill、脚本、证据规则与本地分析能力，无面板 |
| 需要以判断结果和下一步行动为先的图形操作面板 | **SkillDock + PCHW** | 当前 Codex 对话中的本地图形界面、附件、图表与结果同步；rc.8 用户包内嵌 PCHW `2.9.4-test.1`，独立 PCHW `2.9.5-test.1` 需保留时使用 Runtime-only |
| 不使用 Agent，或希望零安装运行 | **PCHW Portable** | 独立 Windows 菜单，以及随包的采集、CSV 分析与专用脚本 |

### 1. PCHW Skill

[下载 PCHW Skill 安装包](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v2.9.5-test.1/pc-hardware-workbench-v2.9.5-test.1-installer.zip)

1. 校验并解压 `pc-hardware-workbench-v2.9.5-test.1-installer.zip`。
2. 双击 `Install-PC-Hardware-Workbench.cmd`。
3. 重启 Codex，或新建一个对话。
4. 调用 `$pc-hardware-workbench`。

这个包不包含 SkillDock、Node 或 DSH 专用适配文件。Codex 默认安装目录为
`%USERPROFILE%\.codex\skills\pc-hardware-workbench`。

### 2. SkillDock 面板包

[下载 SkillDock rc.8 用户包](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v0.1.0-rc.8/SkillDock-PCHW-0.1.0-rc.8-win-x64-user.zip)

当前公开面板测试包是 **SkillDock `0.1.0-rc.8`**。其用户包内嵌 PCHW
`2.9.4-test.1`，使用 `pchw-source-hosted` contract `1.0.0`、UI schema
`1.2`、事件 schema `1.0` 和 `telemetry.csv.analyze` 能力，是普通 Codex
Desktop 用户优先选择的整合包。独立 PCHW `2.9.5-test.1` 与 Runtime-only
rc.8 按同一契约兼容，但属于尚未完成独立人工签收的跨包组合。

1. 已安装 Codex Desktop 的用户下载上面的 `win-x64-user.zip`。
2. 校验并解压后双击 `Install.cmd`。
3. 等待安装完成，再打开 Codex 当前用户对话。
4. 描述硬件问题；明确同意后，Skill 会打开当前任务对应的面板。

SkillDock 不是另一个 Agent，也不替代 Codex。面板只承诺当前 Codex 用户对话；DSH
和其他宿主继续使用无面板的 PCHW Skill。安装 rc.8 用户包时会备份并替换已有的
PCHW Skill，并安装该整合包内嵌的 PCHW `2.9.4-test.1`；如果需要保留独立
`2.9.5-test.1`，应先安装目标 Skill，再在高级选项中使用 Runtime-only，不运行整合用户包。

### 3. PCHW Portable

[下载 PCHW Portable](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v2.9.5-test.1/pc-hardware-portable-v2.9.5-test.1.zip)

1. 校验并解压 `pc-hardware-portable-v2.9.5-test.1.zip`。
2. 双击 `开始使用.cmd`。
3. 使用主菜单读取配置、进入新手向导（排障、调校、升级）、分析通用监控 CSV、
   进行手动调校、复盘或查看说明。

Portable 不需要 Codex、DSH、API key、安装程序或管理员权限，也不提供 Agent 对话和
SkillDock 面板。菜单中的监控分析调用通用 `analyze-telemetry.ps1` 并输出文本摘要；
PresentMon 专用分析、证据包、遥测图表、3DMark 读取、硬件案卷、PCWB 及其他专用
脚本随包提供，但需要高级用户单独调用，不在主菜单中。对话式判断和自动选路由
完整 Skill/Agent 提供，图形面板由 SkillDock 提供。

## 一个脱敏的 GPU 掉帧案例

下面使用的是脱敏 GPU 掉帧示例。页面没有生成“硬件健康分”，而是先给出当前能够
支持的判断：帧时间尖峰集中在同一游戏场景，现有证据足以缩小排查方向，但还不能
把原因归到某一个硬件参数。示例记录包含 `12` 分钟、`12` 条有效采样和一个重复场景；
帧率为 `59–118 FPS`、显卡温度为 `73–87 °C`、有效频率为 `1760–2670 MHz`、
功耗为 `176–312 W`。面板给出的下一步是固定同一场景补录对照数据，先比较后台 GPU
占用、功耗和帧时间变化，证据不足时不直接修改硬件参数。
这就是 PCHW 的核心原则：**先说明证据能证明什么、不能证明什么，再给下一步。**

<p align="center">
  <picture>
    <source media="(max-width: 700px)" srcset="docs/skill-evolution/assets/pchw-result-mobile.png">
    <img src="docs/skill-evolution/assets/pchw-result-desktop.png"
         alt="SkillDock 脱敏示例：已定位掉帧场景、建议固定场景复测并暂不直接修改硬件"
         width="960">
  </picture>
</p>

## 权限与安全边界

<p align="center">
  <img src="docs/skill-evolution/assets/pchw-permission-desktop.png"
       alt="SkillDock 对当前文件和当前检查请求仅本次只读权限"
       width="760">
</p>

- 不自动修改 BIOS/UEFI、频率、电压、功耗墙、风扇、内存时序或固件。
- 不自动提权、安装或启动监控软件，也不绕过权限、反作弊或厂商限制。
- 本地分析需要明确授权；“仅本次允许”只覆盖当前文件和当前检查。
- CSV 分析和 artifact 绑定来源哈希；跨文件复用和完整性不匹配会失败关闭。
- 出现焦味、火花、液体、熔化接头、鼓包电池或可见破损时，先停止设备和性能测试。
- GPU 调参必须有当前控制值、基线、固定负载、恢复路径和停止条件。

更多说明见 [隐私与安全边界](docs/privacy-and-safety.md)。

## 当前发布状态

- 当前源码版本为 `2.9.5`，公开测试标签为 `2.9.5-test.1`；正式稳定版仍不存在。
- 本地验收（2026-12-22）：已完成固定本地发行基线的四包预构建与离线验收，覆盖实际 ZIP 成员与 SHA-256、隔离安装器回归、Portable 非实机自检、Skill validator、发行载荷与使用闭环，以及桌面和移动站点检查；这些结果不等同于远端 CI、正式公开发行或真实环境验收。
- SkillDock：[`v0.1.0-rc.8`](https://github.com/Feng23-feng/pc-hardware-workbench/releases/tag/v0.1.0-rc.8)，
  公开 Pre-release；用户包内嵌 PCHW `2.9.4-test.1`。
- SkillDock rc.8 与内嵌 PCHW `2.9.4-test.1` 的整合用户包已记录自动、三类发行包、
  桌面/移动 UI 和可见 Edge 自动刷新验收；独立 PCHW `2.9.5-test.1` + Runtime-only
  rc.8 按 `pchw-source-hosted` contract `1.0.0`、UI `1.2`、事件 `1.0` 与所需能力
  兼容，但独立跨包组合仍为 PENDING，不等同于整合包人工签收。
- 安装 rc.8 用户包会备份并替换现有 Skill，并安装内嵌的 `2.9.4-test.1`；保留独立
  `2.9.5-test.1` 时应使用单独 Skill + Runtime-only，而不是整合用户包。
- 两个渠道使用独立版本线，不兼容的面板版本会安全拒绝加载。
- `BroadDistributionApproved: false`。
- `SKIP`：缺少已运行且明确授权的本地 LibreHardwareMonitor 环境时，Live LHM
  Web/WMI 读取跳过。
- `PENDING`：远端 Windows CI、在最终发布提交上的正式 GitHub 资产构建与
  Pages 在线验证、SkillDock source-agent 视觉写回、独立人工签收、真实 Agent
  长流程、干净 Windows 安装升级修复卸载、多平台和最终公开发行字节的线上体验验收。
- 健康 rc.7 的历史模型辅助本地验收继续作为旧版本证据保留；rc.8 的自动与浏览器
  验收也不替代 Clean Windows、真实 source-agent 视觉写回或独立人工签收。

这些状态不会被本地自动化或历史证据改写为 `PASS`，也不能据此宣称正式稳定版。

## 高级选项

以下入口保留现有能力，但不是大多数用户的第一步。

<details>
<summary><strong>DSH、手动安装、Runtime-only、兼容矩阵与历史版本</strong></summary>

### DeepSeek Harness

[下载 DSH 适配包](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v2.9.5-test.1/pc-hardware-workbench-deepseek-harness-v2.9.5-test.1.zip)

包内含 PCHW 2.9.5 Skill 与 DSH 适配文件。DSH 支持配置、排障、采集和 CSV 分析，
但不提供本版 SkillDock 面板。

### 手动安装

[下载手动安装包](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v2.9.5-test.1/pc-hardware-workbench-v2.9.5-test.1-manual.zip)

适合需要自行检查目录内容或已有安装脚本的高级用户。不要在同一宿主扫描目录中保留
多个包含 `SKILL.md` 的 PCHW 版本。

### SkillDock Runtime-only

[下载 SkillDock Runtime-only](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v0.1.0-rc.8/SkillDock-Runtime-0.1.0-rc.8-win-x64.zip)

仅用于已经安装兼容 PCHW Skill、但缺少 SkillDock 应用和 Node 的情况。rc.8 对
PCHW `2.8.0` 提供 legacy 桥；后续版本必须声明兼容的
`surface_contracts["pchw-source-hosted"]`，满足最低版本与能力要求，并在 UI/事件
schema 不匹配时安全拒绝。它可用于保留现有 PCHW `2.9.5-test.1`、只补面板运行时的
高级组合，但该组合仍为 PENDING。

### 支持矩阵

| 宿主 | PCHW 聊天、采集、CSV | SkillDock 面板 |
| --- | --- | --- |
| Codex 当前用户对话 | 支持 | 支持 |
| DeepSeek Harness | 支持 | 不提供 |
| 其他 Agent 宿主 | 按宿主文件访问能力使用 | 不承诺 |

`v0.1.0-rc.5 + PCHW 2.9.0` 和 `v0.1.0-rc.4 + PCHW 2.8.0` 仅作为历史面板测试包
保留。安装、升级和故障处理见 [安装与升级](docs/installation.md)。

</details>

## 技术能力

<details>
<summary><strong>确定性证据、显存口径、案卷、RAG 与本地证据 CLI</strong></summary>

- `pcwb.ps1` 提供只读的固定 JSON envelope、结构化状态/退出码、输入与 artifact
  SHA-256，覆盖盘点、遥测、PresentMon、证据包、声明核验和 Doctor。
- HWiNFO 原始显存值默认保留；只有 GPU、原始工具、显示工具和版本匹配受控 profile
  时，显式深度图才派生 Afterburner 等效值，`provisional` profile 默认拒绝。
- 遥测分析保留采样跨度、缺失值、来源、时间窗口和分类状态统计；普通文本分析默认
  返回摘要，只有明确请求时才生成图表 artifact。
- 用户声明核验区分当前实测、用户确认、历史记录、估算、冲突和不可核验值。
- 多轮、多证据或包含参数变更的调试可以维护私有本地案卷；新对话可恢复紧凑摘要，
  但不会自动把旧值当成当前值。
- 本地 RAG 证据缓存、宿主支持的联网查证、已运行的本机 LibreHardwareMonitor、
  截图说明和跨轮案卷均按需使用。

- D3 运行/配置对比、D4 GPU V/F 对比、D5-01 单目标结果、D5-02 性能与代价、D5-03
  相邻配置收益这五类 renderer 都支持 `SummaryOnly`。其中仅 D3、D4、D5-03 另支持
  `Overview`、`Detail` 与显式 `-View Full`；D5-01、D5-02 没有这套分层接口。
  `SummaryOnly` 表示无需生成 SVG 即可取得结构化分析结果，不承诺所有摘要都很小或
  一定节省资源。
- 受控进程 helper 与 job supervisor 统一处理超时、输出排空、退出码和所属临时目录
  清理；Portable 使用对应 PowerShell 生命周期实现，不依赖 SkillDock 面板。
</details>

## 反馈与文档

- [提交问题或使用反馈](https://github.com/Feng23-feng/pc-hardware-workbench/issues/new/choose)
- [安装与升级](docs/installation.md)
- [使用方式](docs/usage.md)
- [常见问题](docs/troubleshooting.md)
- [隐私与安全边界](docs/privacy-and-safety.md)
- [技术架构](docs/architecture.md)
- [SkillDock 中文说明](https://github.com/Feng23-feng/pc-hardware-workbench/blob/main/docs/skilldock/README.md)
- [SkillDock English README](https://github.com/Feng23-feng/pc-hardware-workbench/blob/main/docs/skilldock/README.en.md)
- [English installation](docs/en/installation.md)
- [English privacy and safety](docs/en/privacy-and-safety.md)
- [变更记录](CHANGELOG.md)
- [GitHub Releases](https://github.com/Feng23-feng/pc-hardware-workbench/releases)
- [项目展示](https://feng23-feng.github.io/pc-hardware-workbench/skill-evolution/) ·
  [情景演示](https://feng23-feng.github.io/pc-hardware-workbench/skill-evolution/interactive/) ·
  [文件星球](https://feng23-feng.github.io/pc-hardware-workbench/skill-evolution/orrery/)

反馈时请先移除用户名、设备序列号、完整本地路径、API key 和其他个人信息。真实硬件
日志请优先提供时间窗口、采样间隔、设备型号和脱敏后的 CSV。

## 版本与许可

版本状态以 [GitHub Releases](https://github.com/Feng23-feng/pc-hardware-workbench/releases)
和 [CHANGELOG.md](CHANGELOG.md) 为准。`main` 分支可能领先于最近一个公开 Release。

源码使用 [MIT License](LICENSE)。Copyright (c) 2026 Feng23-feng.

第三方软件、安装器、图片和厂商资料遵循各自许可证；未经单独许可不得重新分发。
