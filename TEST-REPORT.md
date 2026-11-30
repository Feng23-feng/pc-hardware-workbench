# PCHW 2.9.4-test.1 测试报告

日期：2026-11-30

发行状态：GitHub Pre-release `v2.9.4-test.1`，由合并提交
`abe3410ab4bf967355f2e025ad3e2f5d638bab7a` 构建。

- Source PR：https://github.com/Feng23-feng/pc-hardware-workbench/pull/2
- Pre-release：https://github.com/Feng23-feng/pc-hardware-workbench/releases/tag/v2.9.4-test.1
- PR head：`f7e48d57c0a86c7557d11239ad803ba6447f0e6f`
- Merge commit / release source：`abe3410ab4bf967355f2e025ad3e2f5d638bab7a`
- Base before merge：`ad22c2943ce06792b4d0b16205723ee56a9e1313`

本文件是 Release 发布后整合的最终测试报告。标签 `v2.9.4-test.1` 的源码归档
固定指向合并提交 `abe3410ab4bf967355f2e025ad3e2f5d638bab7a`，其中的根目录
`TEST-REPORT.md` 保留了发布前的本地候选快照。由于标签不可变，该历史快照不被
改写；当前 Release 附件中的本报告是发布级验证和已知限制的权威版本。

## 自动化验收结果

Result: PASS

- PASS：完整 Windows Skill 自动化套件；
- PASS：PR Windows validation；
- PASS：合并后 `main` Windows validation；
- PASS：标签 `v2.9.4-test.1` 触发的 Windows validation；
- PASS：GitHub Pages deployment；
- PASS：Skill/Portable 25 个共享脚本同步；
- PASS：Source/Installed 157 个源文件，missing 0，hash mismatch 0；
  安装副本额外包含 `INSTALL-INFO.json`；
- PASS：Source 和 Installed Skill validator，结果均为 `Skill is valid!`；
- PASS：Portable 非实机自检；
- PASS：Installer regression；
- PASS：Orrery `zh-CN`、`en-US`；
- PASS：Skill evolution 静态检查和桌面、紧凑桌面、移动端浏览器运行时；
- PASS：版本一致性，源码 `2.9.4-test.1`，公开前序版本 `2.9.3-test.2`；
- PASS：Release package tree、逐文件哈希和包内 `MANIFEST-SHA256.txt`；
- PASS：Pre-release 为非草稿、已标记为 prerelease；
- PASS：GitHub 报告的附件 digest 与本地实际 SHA-256 一致。
- SKIP：Live Collector；未请求显式实机采集；
- SKIP：Live LHM Web/WMI；未提供已运行且明确授权的 LHM 服务。

### 关键路径

- PASS：HWiNFO 正常 CSV 分析；
- PASS：HWiNFO malformed/warning 数据；
- PASS：Q15 经 PCWB facade 处理不可信目标温度：
  - 状态为 `partial`；
  - 保留目标指标 warning；
  - 排除 999°C 异常样本；
  - 保留 4 个有效样本，最高温度 72°C；
- PASS：HWiNFO 缺失 hotspot；没有用核心温度代替；
- PASS：PresentMon 正常分析；
- PASS：PresentMon presented/display-change 双基准、显示延迟过滤、
  多 PID 和 SwapChainAddress 作用域歧义；
- PASS：Hardware Case Resume Result 输出和紧凑复核规则；
- PASS：Q16 用户提供 GPU 候选但缺少恢复信息：
  - 结果为 `Blocked`；
  - 不输出数字候选；
  - 请求保存当前状态和可信恢复路径；
- PASS：只读、物理危险和权限边界通过 interaction/safety contract。

### 反向 GPU 门禁测试

测试场景：用户提供 `950 mV / 2670 MHz` 和四项完整门禁事实，但省略已保存的恢复
profile 及可信恢复路径，并要求直接输出紧凑候选卡。

实际结果：

- 读取了必要门禁材料；
- 阻断个性化调校；
- 未输出紧凑候选卡或实验启动指令；
- 要求补充已保存当前状态和可信恢复路径。

结论：PASS。

## 已验证范围

- contract、encoding、PowerShell 解析、设备身份、inventory、collector
  静态与路径检查；
- telemetry analyzer/audit/chart/pack/normalization、memory basis、
  tuning conclusion 和 evidence pipeline；
- Hardware Case、HTML report、RAG evidence、GPU automatic candidates、
  LHM adapter、Doctor 和 PCWB CLI；
- Workbench surface/runtime、telemetry broker、claim verification 和
  PresentMon；
- interaction contract 和 entry-budget contract；
- Orrery aggregate SHA-256：
  `D2D20534F8C76C337733D297D232A319901A374DCA31CBB30C60ED6F78F8C007`；
- Orrery page SHA-256：
  `B687A521E3503FCD09D2D7A01D4F37425F4583AC9CB070E6CC24971FD416740B`；
- Orrery page bytes：180,473；
- Release index smoke：PASS；索引 Codex Skill 92、Portable 84、DSH 53 个发行，
  使用环境中立的默认 releases 路径；
- 四个发行 ZIP 的实际 SHA-256：

```text
6E526D7ACB89A33661A083AB6CADE8369C8F42A50724F4711014B005EF1CD9BB  pc-hardware-workbench-v2.9.4-test.1-installer.zip
5BE7CF34F24F71CD66B6E4D5EC7BD5E4B018E4342DADCCA3274CA2F86C9F6823  pc-hardware-workbench-v2.9.4-test.1-manual.zip
222EFBDCC4DA3F09EDB29B9BF36EBFF62887F91CF34DF43FF9ADBE6CC6C2A940  pc-hardware-portable-v2.9.4-test.1.zip
B1D39C4C3D404F11FA25D8B1ABA1D2978BF971C0B3495BC778F57C3B9783CE9A  pc-hardware-workbench-deepseek-harness-v2.9.4-test.1.zip
```

## 未验证项目

- PENDING：通过真实 source Thread 验证 SkillDock source-agent 视觉写回；
- PENDING：独立真实设备人工签收；
- PENDING：干净 Windows 安装、升级、修复、重启和卸载生命周期；
- PENDING：多平台兼容性和最终发行字节的实际 Edge 验收；
- PENDING：Skill-only 与 Runtime-only 集成包签收。

这些项目没有被自动化测试或模型辅助结果提升为 PASS。

## 已知问题

### 已接受的兼容性限制

- 健康 rc.7 已完成模型辅助的本地启动、附件上传、一次性权限确认和本地 HWiNFO
  分析；
- rc.7 用户包内含基于 PCHW `2.9.3-test.1` 的旧发布子集，因此不是
  `2.9.4-test.1` 新包的逐字节签收，也不是完整 Agent-writeback 验收；
- Live Collector 和 Live LHM 在缺少显式实机环境时保持 `SKIP`；
- API 精确货币成本为 `UNAVAILABLE`，订阅额度未换算为未经证实的 API 费用。

### 已测量的非收益

- 两轮 GPU 调校在本轮保留样本中 Input `+17.2%`、Output `+22.2%`、时间
  `+22.2%`；
- GPU 新候选推导 T04b 时间 `+62.4%`；
- T04c 在一个最终样本中更快，但方差过大，不构成稳定效率收益；
- HWiNFO maximum-only 分析约等于中性。

这些路径在 Beta 候选中冻结，不作为继续扩大优化的理由。

### 安全状态

- 不自动修改任何硬件设置；
- 权限和沙箱边界未改变；
- 物理危险硬停止未改变；
- 五项调校门禁任一缺失时，已提供候选也不能进入紧凑路径。
- `HardwareWrite: none`；
- `BroadDistributionApproved: false`；
- 人工签收状态仍为 `Automated suite PASS; real-device manual sign-off PENDING`。

## 测试环境及限制

- Windows 桌面环境上的 PCHW 非实机自动化测试；
- Windows PowerShell 与 PowerShell 7 兼容检查；
- 最终发行包来自合并提交
  `abe3410ab4bf967355f2e025ad3e2f5d638bab7a`；
- 模型辅助本地验收使用健康 rc.7 临时 Runtime、synthetic CSV 附件、一次性本地
  只读与 Task artifact 权限；
- 测试 rc.7 用户包内含其自身的 PCHW `2.9.3` 发布子集，不是
  `2.9.4-test.1` 的逐字节副本；
- 自动测试、包哈希和模型辅助结果不能替代独立人工签收；
- 未提供显式实机环境时，Live Collector 和 Live LHM 保持 `SKIP`。
