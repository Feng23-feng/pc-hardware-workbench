import assert from "node:assert/strict";
import { validatePanelState } from "../lib/schema-validation.mjs";

const basePanel = {
  schema_version: "1.2",
  result_title: "DDR5 频率说明",
  turn_summary: "频率提高会增加带宽，但稳定性和平台支持仍需单独判断。",
  current_goal: "解释 DDR5 6000 与 6400 的区别",
  status: "ready",
  judgement:
    "两者主要差别在理论带宽、平台支持和稳定性成本；不能只凭频率认定哪一组更适合当前设备。",
  question: null,
  evidence: [],
  artifact_refs: [],
  blocks: [],
};

const completed = validatePanelState(basePanel);
assert.deepEqual(completed.uncertainty ?? [], []);
assert.deepEqual(completed.recommendations ?? [], []);
assert.equal(completed.priorityAction ?? null, null);
assert.deepEqual(completed.actions ?? [], []);

const unresolved = validatePanelState({
  ...basePanel,
  uncertainty: ["当前主板和内存控制器支持范围尚未确认。"],
});
assert.deepEqual(unresolved.uncertainty, [
  "当前主板和内存控制器支持范围尚未确认。",
]);
assert.equal(unresolved.priorityAction ?? null, null);
assert.deepEqual(unresolved.actions ?? [], []);

const needsInput = validatePanelState({
  ...basePanel,
  status: "needs_input",
  question: {
    id: "board-or-memory-kit",
    prompt: "你希望先确认主板支持，还是当前内存套装？",
    allow_free_text: true,
    options: [
      {
        id: "board",
        label: "主板支持",
        description: "检查主板和 BIOS 支持范围。",
      },
      {
        id: "memory-kit",
        label: "内存套装",
        description: "检查当前内存套装和运行状态。",
      },
    ],
  },
});
assert.equal(needsInput.question.id, "board-or-memory-kit");
assert.deepEqual(needsInput.actions ?? [], []);

console.log("Panel completion contract: PASS");
