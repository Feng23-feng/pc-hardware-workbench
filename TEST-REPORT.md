# PCHW 2.9.5-test.1 测试报告（发行候选）

日期：2026-12-22

发行状态：`2.9.5-test.1` 是待外部独立审核和正式提交的发行候选，不是已经发布
的 GitHub Pre-release。最终提交、Windows CI、正式 ZIP 构建、附件 SHA-256、发布时间
和 GitHub Pages 部署均未发生；本报告不预填这些值。

本报告区分本轮在隔离候选上实际执行的检查、复用的历史证据、`PENDING` 项、`SKIP`
项和已知限制。正式发行验证完成前，不得把本报告或历史结果表述为最终资产的逐字节
验收。

## 自动化验收结果

结果：PASS

该独立结果声明仅覆盖下方列出的本轮候选自动化检查，不表示完整业务矩阵、最终发行
资产、远端 CI、真实环境或人工签收已经通过。

Phase 5-C R1 在从正式基线独立复制、无远端且与正式工作树完全隔离的 Git 仓库中，
通过受控生命周期串行执行下表检查；R1.1 对未变化文件与验证证据按哈希复用，并补充
文档前置合同、分析接口和 3DMark 边界的静态复核。未修改正式仓库或宿主环境。

| 检查 | 结果 | 本轮证据摘要 |
| --- | --- | --- |
| 正式基线复核 | PASS | 10,640 个普通文件；完整清单 SHA-256 `423b21557352bca74711ea2daeaad34fd822eacaeb7a054f51536e36bae3ab26` |
| 版本一致性 | PASS | `2.9.5-test.1`；公开标签目标 `2.9.5-test.1` |
| PowerShell 5.1 / 7 解析 | PASS | 8 个修改或新增 PowerShell 文件，两引擎均为 0 error |
| Skill 编码测试 | PASS | 67 个 PowerShell 文件通过 UTF-8 BOM 与编码策略检查 |
| Skill validator | PASS | 受控预置环境输出 `Skill is valid!` |
| Portable 同步 | PASS | 34 个共享脚本同步，未改动运行行为 |
| 交互契约 | PASS | 入口预算 10,710 B；Quick 预算 18,403 B；交互契约通过 |
| 分析与路由契约 | PASS | 220 项检查通过 |
| 发行载荷无 ZIP 专项 | PASS | 26 项规则、路径、比较模式与正逆向检查通过 |
| Orrery 生成一致性 | PASS | `2.9.5` / 188 文件；聚合摘要 `541216FB7DE6A57136572F3359BA60535C5761AC43D7E41F4110151E099B3584` |
| 站点生成一致性 | PASS | 两个规范模板、单一下载入口、121 条版本记录、嵌入 JavaScript 语法与生成资源一致 |
| Doctor 回归 | PASS | `2.9.5` 版本读取与核心可用性检查通过 |
| GPU 自动候选回归 | PASS | 原安全门禁、阻断契约与套件版本字段检查通过 |
| Runtime 静态契约 | PASS | Node 合成契约检查通过；未启动真实宿主或浏览器 |
| 文档相对链接与锚点 | PASS | 仓库与 Installer 模拟布局的本地目标全部解析（R1.1 复核） |
| 站点运行检查器语法 | PASS | `tools/check-skill-evolution-site-runtime.js` 通过 Node 语法检查 |
| 构建器文档前置合同 | PASS | 使用实际构建器规则正向通过；删除独立 PASS 行的最小反例按预期失败 |
| 五类分析与 3DMark 文案边界 | PASS | SummaryOnly、分层视图及读取/标准分析准入与源码合同逐项对应 |
| 候选隐私模式扫描 | PASS | 对候选差异和新增内容的高置信度凭据、个人绝对路径与敏感值形态扫描为 0 命中 |
| `git diff --check` | PASS | 候选差异无空白错误 |
| 候选补丁回放 | PASS | 在含实际 `.gitattributes` 的独立副本中检查并应用；文件落盘字节与预期一致，详见仓库外审核证据 |

本轮没有运行完整 `run-all-tests.ps1`、真实浏览器运行时回归或全量业务矩阵。上述
检查仅覆盖 Phase 5-C 的版本、文档、站点、关联断言和发行准备范围。

### 复用的历史构建证据

Phase 5-B R1 曾在独立的非正式合成仓库中实际生成旧标签 `2.9.4-test.1` 的四个
测试 ZIP，并完成四包构建、2,849 项实际 ZIP 成员校验、安装器回归、Portable 非实机
自检、三个内层 Skill validator、解压布局、生成清单、链接与哈希核验。该证据用于
确认方案 B 的排除规则、路径、清单和安装结构；其版本标签和内容字节属于旧候选，
不是 `2.9.5-test.1` 的正式或最终资产，也不能证明本报告中的新版本文档、站点和
最终 ZIP 已通过实际构建。

2.9.4 及更早版本的完整 Windows Skill 自动化套件、双帧时间口径、Q15/Q16 负向
回归、证据链、调校门禁、安装器与 SkillDock rc.7 结果继续作为历史证据保留。
Phase 5-C 冻结业务能力；本轮实际改动限于版本字段、公开说明、站点与 Orrery 数据、
站点检查断言和相关版本断言，没有新增计算逻辑或硬件采集行为。历史证据不冒充
`2.9.5-test.1` 最终字节的重新执行结果。

## 已验证范围

- Skill、workbench manifest、Skill/Portable GPU 套件字段、Portable 标题与使用说明、
  README、安装/使用/故障文档、版本一致性检查之间的 `2.9.5` 与
  `2.9.5-test.1` 口径；
- 独立组件版本保持原值，包括 GPU helper `2.0.4`、Doctor `1.0.0`、分析器
  `1.3.0`、SkillDock `0.1.0-rc.7`、contract `1.0`、UI `1.2` 与事件 `1.0`；
- 用户向 2.9.5 说明覆盖本地 3DMark、多轮配置与 GPU V/F 分析、自然语言专业分析、
  减少追问、受生命周期边界约束的进程与临时目录、精简发行包和安装完整性；
- 五类结构化分析均支持无需生成 SVG 的 `SummaryOnly`；只有 D3、D4、D5-03 支持
  `Overview`、`Detail` 与显式 `-View Full`，D5-01、D5-02 没有这套分层接口；
- 3DMark 读取支持 Time Spy Custom、Steel Nomad Stress Test 等受支持记录及其状态、
  占位零和压力循环语义；标准分数比较、目标与保留率分析仍受项目、版本、运行状态、
  分数对象和可比条件准入限制；
- Orrery 188 个 Skill 文件与 121 条版本记录；2.9.4 历史节点、有效历史链接和
  SkillDock rc.7 独立版本线继续保留；
- 四个预期资产名称与路径、方案 B 的 `tests/` 及两个 Installer 精确排除规则、
  Portable 根 LICENSE、生成的 BUILD-INFO / MANIFEST 规则没有因本轮文档修改漂移；
- 文档明确区分实际通过、历史证据复用、`PENDING`、`SKIP` 和未验证项。

## 未验证项目

- `PENDING`：最终授权提交的远端 Windows CI；本轮未提交、未推送、未联网、未创建 tag。
- `PENDING`：基于最终批准提交正式构建四个 `2.9.5-test.1` ZIP，逐项回读成员、长度、
  SHA-256、BUILD-INFO、MANIFEST、`SHA256SUMS.txt` 与 Release 附件摘要。
- `PENDING`：GitHub Release、统一六文件资产集、GitHub Pages 部署和线上链接验收。
- `PENDING`：桌面、紧凑桌面与移动端真实 Edge 视觉和交互验收。本轮只检查站点生成
  一致性、嵌入 JavaScript 语法和运行检查器语法，没有启动浏览器或 CDP。
- `PENDING`：真实 Agent 长流程、真实 Codex Thread、SkillDock source-agent 视觉写回、
  独立人工签收、多平台和最终发行字节体验验收。
- `PENDING`：干净 Windows 上真实安装、升级、修复、重启和卸载；本轮没有运行安装器
  核心或触碰用户现有 Skill、宿主配置、真实 `~/.codex` 或 `~/.dsh`。
- `SKIP`：Live Collector 与 Live LHM Web/WMI；未声明或启动授权实机环境。
- 未运行真实硬件采集、受测浏览器、3DMark、Steam、真实或付费模型、联网安装、压力实验
  和完整业务回归；这些省略项不作为通过证据。

## 已知问题

- 当前没有正式稳定版；本轮 `2.9.5-test.1` 为发行候选，最终资产哈希、构建提交和
  发布日期须由后续正式流程生成。
- 3DMark v1 可识别和读取本地 `.3dmark-result`、明确授权目录中的受支持记录，包括
  Time Spy Custom 与 Steel Nomad Stress Test，并报告运行状态、未计算/未运行占位和
  压力循环处理；标准分数比较、目标与保留率分析只对通过项目、版本、状态、分数对象
  及可比条件准入的标准成绩执行。它仍不自动遍历磁盘，不读取 SI 或监控载荷，也不
  提供在线成绩认证。
- 旧版 D5-03 `SummaryOnly` / SVG 在比较不可用时仍可能显示零个 unmatched；只在
  `comparisonAvailable=true` 时解释匹配结果，新查询优先使用 Overview 或 Detail。
- Portable 主菜单不列出全部高级直接脚本；PresentMon、3DMark、证据包、图表、
  硬件案卷与 PCWB 仍可由高级用户直接调用。
- 公开 SkillDock 用户包仍为 `0.1.0-rc.7`，内含基于 PCHW `2.9.3-test.1` 的旧发布
  子集。它保持独立版本线，不是 `2.9.5-test.1` 字节，也不因此获得新面板能力。
- API 精确货币成本为 `UNAVAILABLE`；订阅额度不换算为未经证实的费用。
- 不自动修改 BIOS、固件、驱动、频率、电压、功耗墙、风扇或内存时序；个性化调校
  仍需已保存状态、可信恢复路径与完整五项门禁。
- `BroadDistributionApproved: false`；自动化、历史证据和候选文档不会把真实环境未完成
  的验收改写为通过。

## 测试环境及限制

- Windows 桌面环境上的隔离 Git 候选仓库；无远端，初始来源为正式工作树相关受控
  文件；正式仓库保持只读并复核基线不变。
- R1.1 仅返修公开文档和最小验证材料；未变化文件的 R1 证据按 SHA-256 复用，未重复
  构建、完整业务回归、浏览器或实机流程。
- 所有隔离命令通过现有 Phase 4-A `Invoke-PcwbManagedProcess` 串行运行，带超时、
  输出上限、所属临时目录与退出清理记录；测试后清理状态为 `complete`，没有遗留
  后台服务或触碰历史 TEMP。
- PowerShell 检查使用 Windows PowerShell 5.1，并以 PowerShell 7 单独解析同一组
  修改/新增脚本；子进程使用标准模块路径，未修改持久 Git 配置。
- 本轮未生成正式发行 ZIP，未更新正式版本标签、GitHub Release 或站点，也未启动
  Phase 5-D；任何后续测试产物都必须在正式发布前重新绑定到最终批准提交。
- 自动测试、静态链接检查和历史证据不能替代正式资产构建、真实浏览器验收、真实
  Agent 行为观察或独立人工签收。
