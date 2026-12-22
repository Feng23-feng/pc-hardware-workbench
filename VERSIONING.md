# Versioning

The application, contracts, adapters, and installed Skills use independent
version lines. A change in one line does not require synchronized version bumps
in the others.

| Layer | Current version | Compatibility rule |
|---|---:|---|
| SkillDock application | `0.1.0-rc.8` | Windows public Pre-release `rc.8`; not formally stable |
| SkillSurface contract | `1.0` | additive changes stay within major version 1 |
| SkillRuntime contract | `1.0` | hosts and Skills negotiate the declared API version |
| AgentDriver contract | `1.0` | adapters declare capabilities rather than platform names |
| Agent Bridge contract | `0.1-draft` | draft schemas and local HTTP driver exist; not stable until two independent Agent implementations pass one contract suite |
| PC Hardware Workbench Skill | `2.9.4-test.1` | public PCHW test asset integrated into the public rc.8 Pre-release; R7 evidence source was `2.7.4` |

The `0.1.0-rc.8` identifier is the eighth Windows release candidate. It is
published as a GitHub Pre-release and is not stable or formally released. The
`private` package flag remains enabled
because this project is distributed as a local Windows archive, not as an npm
package. A release candidate must not imply that an experimental adapter or
domain Skill has passed clean-machine, default-entry, or production acceptance.

Domain Skill versions remain authoritative in their own `SKILL.md`. A manifest
must match the installed Skill version exactly.
