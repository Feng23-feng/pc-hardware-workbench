# SkillDock

[中文](README.md) | [English](README.en.md) |
[PCHW 主项目](../../README.md)

**SkillDock（技能坞）** 是为已安装 Skill Runtime 提供的本地图形界面。
`pc-hardware-workbench` 是当前集成示例；Codex 和 DSH 是适配器，不是
SkillDock 的产品概念。

当前公开测试版为 **SkillDock `0.1.0-rc.8`**，集成
**PC Hardware Workbench `2.9.4-test.1`**。它是 GitHub Pre-release，
不是稳定版；Clean Windows 生命周期、真实 source Thread 最终写回和独立人工
签收仍为 `PENDING`。

## 下载

普通 Codex Desktop 用户推荐：

- [SkillDock rc.8 用户安装包](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v0.1.0-rc.8/SkillDock-PCHW-0.1.0-rc.8-win-x64-user.zip)

其他有效入口：

- [集成 RC](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v0.1.0-rc.8/SkillDock-PCHW-0.1.0-rc.8-win-x64.zip)：
  用于测试和发行核对。
- [Runtime-only](https://github.com/Feng23-feng/pc-hardware-workbench/releases/download/v0.1.0-rc.8/SkillDock-Runtime-0.1.0-rc.8-win-x64.zip)：
  仅用于已经安装兼容 PCHW Skill、只缺 SkillDock Runtime 与 Node 的情况。

推荐下载、安装命令和实际验收边界见
[rc.8 发行说明](../../release/0.1.0-rc.8/README.md)和
[支持矩阵](../../release/0.1.0-rc.8/SUPPORT-MATRIX.md)。

## 当前范围

- Graphite Copper 2.0 结果优先界面；
- 当前 Codex 对话中的本地面板、附件、图表、证据和 Task 恢复；
- PCHW `2.9.4-test.1` 集成与 `pchw-source-hosted` contract `1.0.0`；
- UI state schema `1.2`、Event schema `1.0`；
- Runtime binding 按 launch ID 隔离，支持多个本地端口并存；
- 只读硬件边界：不自动修改 BIOS、频率、电压、功耗、风扇或系统设置。

## 本地开发

```powershell
pnpm install --frozen-lockfile
pnpm check
pnpm test
pnpm build:win-rc
pnpm verify:win-rc
```

完整源码文档：

- [版本规则](../../VERSIONING.md)
- [组件与证据矩阵](../../COMPONENT-MATRIX.md)
- [架构](../../ARCHITECTURE.md)
- [Product](../../PRODUCT.md)
- [Design](../../DESIGN.md)
- [UI acceptance](../../UI-ACCEPTANCE.md)
- [变更记录](CHANGELOG.md)

## 许可

源码使用 MIT License。第三方软件、安装器、图片和厂商资料遵循各自许可证。
