# Tuning depth: quick and deep

Tuning has one entry. Choose depth for planning as needed. Personal settings require the gate. No route, experience level or request for speed may skip the entry gate.
Quick mode is less detailed, not less safe.

## How to choose

Use Deep to plan full validation or assess a profile for adoption.
If a brief pass is the only evidence, explain why it falls short directly.

Infer depth from the goal. If ambiguity changes workload or the claim,
explain Quick’s faster feedback vs Deep’s longer validation and ask. Never present depths as top-level tasks.

- Quick by default for a first experiment, practical candidate, first daily-use trial
  or limited testing. A quick pass supports continuing this session only.
- Deep for formal comparisons, benchmark-only results, elusive failures,
  extensive records, highest repeatable settings or daily stability claims.
  Resolve active instability through triage first.

In the user's language, ask natural questions about actual use and symptoms.
Reuse established facts. Ask for missing safety evidence, never guess.
Do not ask a beginner to fill a blank experiment template. Derive the workload
and metrics, then prepare one concise card for confirmation.

Cooling context is collected only after inventory establishes form and target.
For desktops ask only about relevant airflow and the target's cooling
(CPU type or GPU stock/modified cooler class). Exact models are optional.
For laptops use official model/power limits as provisional ceilings and verify
actual cooling with telemetry. Skip desktop cooling questions.

### Vendor-profile fast path

The one-toggle XMP, EXPO or official performance profile fast path is inside the normal tuning gate, not a bypass.
Record reliable stock/known-good boot, repeatable stock workload result and
recovery. Confirm BIOS defaults or CMOS reset is available. Teach missing
prerequisites first. Never enable without a stock workload result.
Cover one toggle, action, analogy, consequence, expected gain, failure signs,
recovery, reboot and representative workload check. If boot fails, guide safe manual recovery.
Treat the complete profile as one variable. Attribute results only to the
profile. Do not stack manual timings, offsets or benchmark profiles.

## Safety floor shared by both modes

- Require the SKILL.md and intake.md gate before personal settings, including
  a verified target-load baseline and recovery. Never hide missing safety facts.
- Change one primary variable per round using the exact exposed control.
- Apply the safety notice from SKILL.md only when the response contains a candidate setting or an actionable user-applied change.
  Adapt explanation depth to user skill and risk.
- Stop for artifacts, black screens, driver resets, shutdowns, thermal
  abnormality or anti-cheat conflict.

## Quick mode

Use [fixed workloads](fixed-workloads.md) for workload and card. Record exact
device, driver/tool, goal, stock or known-good profile and rollback, one
repeatable target scene or benchmark, primary metric and critical guard signal.
Establish a stock result. For GPU offsets derive one deterministic candidate
from the verified baseline via [GPU candidates](../tuning/gpu-auto-candidates.md).

Have the user try the smallest meaningful step. Repeat the same workload, preferably twice
for small changes. Check the metric, artifacts, resets and unusual temperature
or power. Record keep, continue, revert or stop. State the limits in your own
words. A quick pass alone is never reboot-verified, daily-validated or universal.

## Deep mode

Estimate baseline noise. Record full workload, settings, sampling window,
relevant clocks, power, temperatures, limits, errors and artifacts. Analyze
available CSV/logs. Verify persistence, reboot, sleep/wake and combined loads.
Separate daily and benchmark profiles. Keep dated records and supply a
de-identified summary on request. Never infer universal or cross-device safety.

Use [criteria and sensors](success-and-sensor-semantics.md) and
[restart and software updates](persistence-and-update-gate.md).

## Transition rules

A quick pass can enter deep validation without becoming a daily profile. For noise or uncertain sensors
escalate to deep or stop. On failure stop first and triage. Request only evidence
that changes the next decision. Give useful guidance before the record is complete.
