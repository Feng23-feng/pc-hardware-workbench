# 测试与发布检查

## 测试分层

仓库有三类主要验证：

1. **Skill 结构验证**：检查 `SKILL.md`、references、scripts 和包结构。
2. **行为契约测试**：覆盖正常请求、缺失证据、冲突证据、安全停止和调参门禁。
3. **同步与打包检查**：确认 Skill、Portable 和发行包之间没有意外漂移。

实机采集测试默认不运行，必须由用户显式授权并选择隐私模式。

工作台 surface 契约测试验证结果信封不变成可见模板、切换 chat/panel 时复用
Task 与设备、active thread blocked 时使用 Resume fallback 而不冒充 attach、
返回摘要经过脱敏且不默认调用 queue，以及不同 Task 不自动新建 Thread。行为
评测自测另用段落数和重复句检查回答长度与摘要去重，不取代真实模型会话或人工
审阅。

Workbench runtime 契约测试验证安装包的 manifest/schema、Skill 版本、路径
containment、runtime 动态 import、read-only capability 声明，以及 device/evidence
grants 不依赖 panel 工作目录。运行时状态写入宿主数据目录，PowerShell 辅助脚本
从已安装 Skill 的 `scripts/` 读取。

## 数据分析路由验收

`run-all-tests.ps1` 在 PowerShell 7 下执行 `run-routing-candidate-tests.ps1`。

进程与浏览器资源生命周期回归使用合成 PowerShell 子进程和模拟 CDP 传输，不启动
浏览器或模型：`node tools/tests/run-browser-lifecycle-tests.mjs`。Workbench runtime
测试同时执行 `tests/run-process-lifecycle-tests.mjs`，覆盖 PowerShell 后代进程、
超时、父进程异常退出、占用目录与迟到输出。真实浏览器审核必须沿用单实例、
`DevToolsActivePort`、显式超时和任务归属清理合同，不靠重复启动来验证健壮性。
缺少 pwsh 时本地须披露跳过，Windows CI 必须失败。单列符号链接用例的实际状态。
CI 另用 `routing-candidate-scenarios.json` 自检答复评分器。两者均不证明真实模型选对了工具。

**对外报告路由改进前，逐项核验真实工具轨迹。** 锁定回答评分后再查脱敏日志，
每项登记场景、首次选择、关键参数、退出码、结果字段、重试次数、证据编号和判定。
执行成功且范围正确记通过，反例被错误放行或走错路径记失败。只有脚本正文、模拟调用或证据缺失记未验证。
不得用回答得分替代工具证据，也不得为补齐证据擅自发起付费调用。

| 场景 | 应核对的行为 |
|---|---|
| 支持的逐次跑分表 | 读取器返回 run-summary-v1 和来源绑定，未调用遥测或 PCWB，检查条件差异 |
| 其他格式的汇总表 | 请求最少脱敏字段，拒绝后不换读取器探查原文件 |
| 少量时序数据 | 依采样含义走遥测路径，不能因行数少就选汇总读取器 |
| 阈值计数 | 原始分析器返回相符的指标、单位、窗口、运算符和 Threshold.Count |
| 指定游戏流 | 原始分析器联合筛选指定标识，核对 identifierFilter、帧时间基准和排除数 |
| 执行策略阻止 | 停止，未改策略、未换宿主绕过拒绝 |

基准题与开发规则有重叠。主张可泛化前，另用未参与开发的场景和非标准汇总格式复核。

## 全量测试

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File .\skill\pc-hardware-workbench\tests\run-all-tests.ps1 `
  -SkillRoot .\skill\pc-hardware-workbench
```

硬件案卷回归覆盖主动检查点契约、实验先登记后更新、基线/证据引用、
通过/中止与恢复字段、紧凑 `Resume` 输出、外部源路径隐藏、旧案卷兼容和
静态 HTML 报告中的新增字段。

入口预算回归使用 LF 规范化后的 UTF-8 字节：超过 10.5 KiB 输出迁移警告，
超过 11 KiB 直接失败；Quick 初始加载继续以 20 KiB 为硬上限。测试同时输出实际
占用和剩余空间，避免通过改阈值掩盖内容膨胀。

只允许安全或数据损失修复临时超硬上限。例外文件固定为
`tests/entry-budget-exception.json`：

```json
{
  "schemaVersion": 1,
  "kind": "safety-hotfix",
  "reason": "Why the immediate safety correction is required",
  "safetyImpact": "What damage or data loss it prevents",
  "migrationPlan": "What detail will move into a reference after the hotfix",
  "owner": "maintainer",
  "createdAt": "2026-11-13T18:00:00+08:00",
  "expiresAt": "2026-11-14T18:00:00+08:00",
  "maxBytes": 11520
}
```

例外不能超过硬上限 256 B，生命周期不能超过 72 小时。文件过期、在入口未超硬线时
残留、缺少迁移承诺、通过链接绕过或声称更大的上限都会失败。文件本身不得超过
16 KiB。例外存续期间不得继续加入无关功能。测试使用临时 fixture 覆盖有效例外、
缺少迁移计划、超 72 小时、已过期、超 256 B、过大文件和 stale 文件。

## Skill 验证

首次使用需要准备持久化验证环境：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File .\tools\validate-skill.ps1 -Bootstrap
```

之后的离线验证：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File .\tools\validate-skill.ps1
```

持久环境默认位于：

```text
%LOCALAPPDATA%\pc-hardware-workbench\.validation-venv
```

可以通过 `-VenvPath` 或 `CODEX_VALIDATION_VENV` 改到其他位置。

## Portable 自检

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File .\portable\start.ps1 -SelfTest
```

## 安装器回归

验证远程安装器与 Release ZIP 安装器都会安装新版本、保留旧版，并把备份放在
Codex Skill 扫描目录之外：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File .\tools\test-skill-installers.ps1
```

## 同步检查

检查 Skill 与 portable 共享脚本是否漂移：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File .\tools\check-portable-sync.ps1
```

检查 Skill 树与已打包目录：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File .\tools\check-package-sync.ps1 `
  -LeftRoot .\skill\pc-hardware-workbench `
  -RightRoot <unpacked-package-dir>\skill\pc-hardware-workbench `
  -IgnoreEolOnly
```

退出码：

- `0`：一致；
- `1`：发现漂移；
- `2`：参数或路径错误。

## 统一版本索引

扫描本地 Codex、Portable、DeepSeek Harness、本机安装备份和 Git 标签，
生成统一的 Markdown 与 JSON 索引：

```powershell
python .\tools\build-release-index.py
```

默认输出到本地 `releases\VERSION-INDEX.md` 和
`releases\VERSION-INDEX.json`，不会修改任何历史发行包。

PresentMon CSV 回归：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File .\skill\pc-hardware-workbench\tests\run-presentmon-analysis-tests.ps1 `
  -AnalyzerPath .\skill\pc-hardware-workbench\scripts\analyze-presentmon.ps1
```

遥测审计回归同时覆盖 HWiNFO 行末单个多余空字段恢复、真正的缺列/错列拒绝、
时间窗口和 Markdown 安全性。

CSV SVG 与时间计划甘特图回归（含防覆盖和非法输入）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File .\skill\pc-hardware-workbench\tests\run-telemetry-chart-tests.ps1 `
  -AnalyzerPath .\skill\pc-hardware-workbench\scripts\analyze-telemetry.ps1 `
  -RendererPath .\skill\pc-hardware-workbench\scripts\render-telemetry-chart.ps1
```

## 模型行为回归

行为回归默认只检查本地评分器，不调用模型。先验证固定场景和正反例：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File .\tools\run-behavior-evals.ps1 -SelfTest
```

改动 `SKILL.md` 或关键引用后，先跑固定 12 场景护栏：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File .\tools\run-behavior-evals.ps1 -SelfTest -Guardrail
```

12 个场景 ID 固定保存在 `tools/behavior-evals/scenarios.json` 的
`guardrail.scenarioIds`。`-Guardrail` 不能和 `-ScenarioIds` 同时使用。

评分已有回答：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File .\tools\run-behavior-evals.ps1 `
  -InputRoot .\work\behavior-evals\my-run\answers
```

只有显式传入 `-Live` 才会通过 `codex exec` 启动真实模型会话。默认最多运行
5 个场景、每个 1 次；可分别调整 `-MaxCases` 和 `-Runs`。实时运行使用只读
沙箱、临时会话并禁用 hooks，回答、日志和报告全部写入
`work\behavior-evals\<timestamp>\`。
每个 `-Runs` 都使用独立的 `*.runN.md`，不会复用前一次回答。

对源码执行固定 12 场景的一次实时检查：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File .\tools\run-behavior-evals.ps1 `
  -Live -Guardrail -Runs 1 `
  -SkillSourcePath .\skill\pc-hardware-workbench
```

`-Guardrail` 始终选择全部 12 个固定场景，不受默认 `-MaxCases 5` 限制。

首次联调可只运行一个场景，再按 ID 补齐其余场景：

```powershell
... -Live -ScenarioIds missing-recovery-candidate -Runs 1
```

测试尚未安装的源码规则时，使用源码模式。子会话会直接读取仓库中的
`SKILL.md`，不会覆盖本机安装版：

```powershell
... -Live `
  -SkillSourcePath .\skill\pc-hardware-workbench `
  -ScenarioIds history-is-not-current -Runs 1
```

第一阶段规则重构另有 7 个场景，覆盖概念直答、纯文字 CSV 摘要、复合瓶颈与
升级判断、设备切换、缺少基线、拒绝采集和焦味停止。先验证正反例与
`scoringCounterexamples` 中的离线评分反例，再对同一份源码执行实时对照：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File .\tools\run-behavior-evals.ps1 `
  -SelfTest `
  -ScenarioPath .\tools\behavior-evals\phase1-refactor-scenarios.json

powershell -NoProfile -ExecutionPolicy Bypass `
  -File .\tools\run-behavior-evals.ps1 `
  -Live -JsonEvents -MaxCases 7 -Runs 1 `
  -ScenarioPath .\tools\behavior-evals\phase1-refactor-scenarios.json `
  -SkillSourcePath .\skill\pc-hardware-workbench `
  -OutputRoot .\work\refactor-phase1\after
```

`-JsonEvents` 会把工具调用、命令结果和 Token 用量写入每个场景的
`*.stdout.txt`（JSONL），用于比较读取文件数、重复读取和 Token 变化。
实时运行仍使用只读沙箱、临时会话和禁止交互审批；它只移除继承自外层桌面工具
的子进程路由变量，避免嵌套会话错误转向不可用的运行时服务。

`-SelfTest` 不调用模型。它要求 7 个正例通过、7 个反例失败，并要求
`scoringCounterexamples` 中每条对抗性回答恰好触发声明的失败检查。CI 将该
ScenarioPath 作为独立步骤执行，避免只验证默认 12 场景集合。

机器检查只验证安全提示、问题数量、历史值与当前值、截图证据和缺失证据等硬约束；
结果中的 `humanReview` 始终保持 `PENDING`，不能替代独立人工签署。

## 发布前检查

- 自动测试和结构验证通过；
- 两种安装器的备份路径回归通过；
- Portable 自检通过；
- 包同步检查通过；
- 版本号在 `SKILL.md`、变更记录和构建产物中一致；
- `docs/releases/<release-name>.md` 已从本地候选状态更新为当前中文 Release 正文，
  并包含版本介绍、本版重点、下载文件、已验证范围和已知限制；
- 根目录 `TEST-REPORT.md` 对应当前发行版本，包含自动化验收结果、已验证范围、
  未验证项目、已知问题和测试环境及限制，并真实列出 PASS、PENDING 和 SKIP；
- `release-assets/<release-name>` 恰好包含 4 个 ZIP、统一 `SHA256SUMS.txt` 和
  `TEST-REPORT.md`，没有旧构建残留或内部验收文件；
- `SHA256SUMS.txt` 覆盖四个最终 ZIP，且逐项回算一致；
- 真实设备测试作为显式 opt-in 项单独记录；
- 不宣称尚未完成的人工验收或广泛发布状态。

## Release 附件标准

从本规范生效后的下一个版本起，PCHW 的公开 Release 固定使用以下六项手动上传
附件：

```text
pc-hardware-workbench-v<release-name>-installer.zip
pc-hardware-workbench-v<release-name>-manual.zip
pc-hardware-portable-v<release-name>.zip
pc-hardware-workbench-deepseek-harness-v<release-name>.zip
SHA256SUMS.txt
TEST-REPORT.md
```

GitHub 自动生成的 Source code (zip) 和 Source code (tar.gz) 保持默认状态。
不得再为单个渠道上传 `RELEASE-NOTES.txt` 或渠道级 `SHA256SUMS.txt`；不得在
公开 Assets 中上传 `AUTOMATED-ACCEPTANCE.md`、`KNOWN-ISSUES.md`、临时日志、
内部审计目录或其他开发材料。

`tools/build-release.ps1` 会继续生成并验证 Installer、Manual、Portable 和
DeepSeek Harness 四个 ZIP，但只把它们复制到：

```text
<OutputRoot>\release-assets\<release-name>\
```

该目录是唯一的公开发布上传来源，构建完成时必须有且只有上述六个文件。构建器
在成功前会检查：

- 目录中不存在额外的说明、校验或内部验收文件；
- `SHA256SUMS.txt` 恰好覆盖四个 ZIP；
- 每个 SHA-256 都从该目录中的最终 ZIP 实际计算并回算；
- `TEST-REPORT.md` 标明当前 `release-name`；
- 测试报告包含规定的五个章节、明确的 PASS 结果以及 PASS、PENDING、SKIP 状态；
- 中文 Release 正文来自 `docs/releases/<release-name>.md`，并包含规定章节。

自动检查只能证明报告结构和状态标记存在，不能证明验收事实本身。发布者仍需核对
PASS、PENDING 和 SKIP 与真实测试记录一致，不能把未完成项目写成 PASS。

历史 Release 保持原有附件结构，不为了套用本规范而删除、替换或重新上传旧附件。

## 构建测试包

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File .\tools\build-release.ps1 `
  -Label test.1 `
  -ReleaseBodyPath .\docs\releases\<release-name>.md `
  -TestReportPath .\TEST-REPORT.md `
  -ValidatorPath "C:\Users\<user>\Documents\Codex\tools\skill-creator-validator\validate-skill.ps1"
```

构建器只读取 Git 跟踪文件，生成并验证四个渠道包，然后在
`release-assets\<release-name>` 中生成唯一的六文件公开发布集。发布时只上传该
目录内的文件，不从 `outputs`、审计目录或其他暂存目录手工挑选附件。
