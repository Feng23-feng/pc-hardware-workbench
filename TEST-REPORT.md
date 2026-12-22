# PCHW 2.9.5-test.1 测试报告（公开测试版）

验证日期：2026-12-22

`2.9.5-test.1` 是 PCHW 2.9.5 的公开测试版本，不是正式稳定版。本报告记录截至验证日期在固定本地发行基线上完成的离线检查与本地预构建结果。GitHub 远端 Windows CI、最终公开发行构建、附件 SHA-256、发布时间和 GitHub Pages 部署以实际 GitHub Releases、附件与 Pages 记录为准；本报告不预填最终提交 SHA、最终 ZIP 哈希或尚未发生的发布时间。

本报告区分本地实际执行、复用的历史证据、`PENDING`、`SKIP` 和已知限制。

## 自动化验收结果

结果：PASS

该独立结果声明仅覆盖本轮实际完成的本地自动化、受控预构建和离线验收，不代表远端 Windows CI、正式公开发行资产、真实环境体验、真实或付费模型行为或人工签收已经通过。

| 检查 | 结果 | 覆盖范围 |
| --- | --- | --- |
| 版本与公开口径 | PASS | `2.9.5` / `2.9.5-test.1` 版本一致性、发布说明、已知问题与公开文档口径 |
| 本地四包预构建 | PASS | 固定本地发行基线生成了 Manual 134、Installer 160、Portable 54、DSH 139 个文件；三份 BUILD-INFO 与构建来源绑定 |
| 实际 ZIP 成员与清单 | PASS | 487 个实际文件成员、134/160/54/139 个文件集合、350 条内部 MANIFEST、四包统一校验和与严格预期清单逐项一致 |
| 完整 ZIP 发行载荷专项 | PASS | 2,849 项检查通过，含实际解包、缺失/修改/多余文件、测试回流、重复与异常路径、内部链接和生成文件 |
| Skill 与 Portable 检查 | PASS | Installer、Manual、DSH 三个实际解包 Skill validator 均输出 `Skill is valid!`；Portable 非实机自检通过，34 个共享脚本同步 |
| 安装器隔离回归 | PASS | 远程/包内安装、备份与替换、fresh install、拒绝无 `-Force` 覆盖、非法备份路径和重解析点防护；仅使用隔离目标 |
| 实际载荷使用闭环 | PASS | 25 项检查通过；覆盖 3DMark 单文件、目录预览与选读、比较和目标保留率、HWiNFO、PresentMon、SummaryOnly 与正常 SVG；PS7 为主并在关键路径抽查 Windows PowerShell 5.1 |
| 官网与文档 | PASS | 版本一致性、站点生成一致性、文档与包内相对链接、受控 Edge 1440×900 与 390×844 页面、下载目标与最终文案 |
| 隐私与排除规则 | PASS | 用户包不含 tests、开发专用文件、历史/私人记录、浏览器资料、缓存或高置信度凭据与本机用户路径 |
| 历史证据复用 | PASS | 2.9.4 及更早版本的完整 Windows 自动化、双帧时间、调校门禁、证据链、安装器与 SkillDock 历史证据继续保留；rc.8 远程整合记录不冒充 PCHW 2.9.5 当前版本的重新执行结果 |

本地预构建是在公开文档最终状态收尾前的固定基线上完成；远端发布前，最终公开提交仍需在 Windows CI 后重新构建四包并重算公开 SHA-256。本报告中的文件数、验证范围和本地结果不替代该最终重绑。

## 已验证范围

- Skill、workbench manifest、Portable 入口、GPU 套件字段、README、安装/使用/故障/已知问题和站内版本数据之间的 `2.9.5` 与 `2.9.5-test.1` 口径；
- 普通用户可用的本地 3DMark 单文件与授权目录读取、比较、目标和性能保留率分析，以及受控准入和隐私边界；
- 五类结构化分析均支持无需生成 SVG 的 `SummaryOnly`；只有运行/配置对比、GPU V/F 对比和相邻收益支持 `Overview`、`Detail` 与显式 `-View Full`，单目标结果和性能与代价分析没有这套分层接口；
- 本地预构建的四包名称、文件集合、生成说明、BUILD-INFO、内部 MANIFEST、根 LICENSE、方案 B 排除规则、Portable 镜像与文档链接；
- 中英文公开文档对本地预构建、远端 CI、最终公开发行、真实环境验收和历史证据的区分；
- 独立组件版本与发行边界：GPU helper `2.0.4`、Doctor `1.0.0`、分析器 `1.3.0`、SkillDock `0.1.0-rc.8`、contract `1.0.0`、UI `1.2` 和事件 `1.0`；
- SkillDock `0.1.0-rc.8` 是独立公开 Pre-release 线，其整合用户包内嵌 PCHW `2.9.4-test.1`；独立 PCHW `2.9.5-test.1` 与 Runtime-only rc.8 按契约兼容但仍是跨包 PENDING，不等同于整合包人工签收。

## 未验证项目

以下项目在验证日仍为 `PENDING` 或 `SKIP`；它们需要在对应正式环境中单独验收。

- `PENDING`：最终公开提交上的 GitHub 远端 Windows CI；本地通过结果不代替该运行。
- `PENDING`：在最终公开发行提交上的 GitHub 正式四包构建、Tag、六项 Release 附件校验和、GitHub Pages 部署与线上下载/页面验收。
- `PENDING`：Clean Windows 上真实安装、升级、修复、重启和卸载；本轮只执行隔离安装器回归。
- `PENDING`：真实 Agent 长流程、真实 Codex Thread 与 SkillDock source-agent 视觉写回、独立人工签收、多平台、真实设备人工体验和最终公开发行字节的线上体验验收。
- `SKIP`：缺少显式授权运行环境时，Live Collector 与 Live LHM Web/WMI 不运行。
- 本轮未运行完整 `run-all-tests.ps1` 大型业务矩阵、真实硬件采集、受测浏览器线上资产下载、3DMark、Steam、benchmark、压力实验、真实或付费模型或联网安装。

## 已知问题

- 当前没有正式稳定版；`2.9.5-test.1` 为公开测试版本。最终公开发行提交、ZIP SHA-256 和发布时间仅在正式发布流程中生成，本报告保持不预填。
- 3DMark v1 可识别和读取受支持的本地记录，包括 Time Spy Custom 与 Steel Nomad Stress Test，并报告状态、未计算/未运行占位和压力循环信息；标准分数比较、目标与保留率分析只对通过项目、版本、状态、分数对象与可比条件准入的标准成绩执行。它不自动遍历磁盘、不读取 SI/监控载荷，也不提供在线成绩认证。
- 旧版 D5-03 `SummaryOnly` / SVG 在比较不可用时仍可能显示零个 unmatched；仅当 `comparisonAvailable=true` 时解释匹配结果，新查询优先使用 Overview 或 Detail。
- Portable 主菜单不列出全部高级直接脚本；PresentMon、3DMark、证据包、图表、硬件案卷与 PCWB 仍可由高级用户直接调用。
- 公开 SkillDock 整合用户包为 `0.1.0-rc.8`，内嵌 PCHW `2.9.4-test.1`，安装会替换现有 Skill；它与独立 `2.9.5-test.1` 的跨包组合、真实 source-agent 视觉写回、Clean Windows 与人工签收均仍有未完成项。
- API 精确货币成本为 `UNAVAILABLE`，订阅额度不换算为未经证实的费用。
- 不自动修改 BIOS、固件、驱动、频率、电压、功耗墙、风扇或内存时序；个性化调校仍需已保存状态、可信恢复路径和完整门禁。
- `BroadDistributionApproved: false`；本地自动化结果、历史证据和公开测试版文档不会把未完成的真实环境验收改写为通过。

## 测试环境及限制

- Windows 本地环境；PowerShell 检查使用 Windows PowerShell 5.1，并以 PowerShell 7 解析和抽查关键入口。
- 本地预构建与验证均在仓库外输出目录、隔离副本或隔离临时目标中执行；受控进程保持串行、有界、可清理，没有修改用户真实 Skill、`~/.codex`、`~/.dsh` 或个人硬件设置。
- 四包已在本地实际生成、解包和逐成员核验；正式 Tag、Release 附件与 Pages 发布状态以实际 GitHub 发布记录为准，本报告不预填这些结果。
- 历史 Windows 自动化与人工证据按版本保留；它们证明对应历史基线，不构成当前最终公开发行字节的重新验收。
- 自动测试、静态链接检查和受控视觉取证不能替代远端 CI、真实环境安装、真实 Agent 行为观察或独立人工签收。
