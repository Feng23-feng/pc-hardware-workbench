import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import {
  appendFileSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import {
  analysisSummary,
  TelemetryBroker,
  verifiedBlocks,
} from "../telemetry-broker.mjs";

const skillRoot = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const tempRoot = mkdtempSync(join(tmpdir(), "pcwb-broker-"));
const attachmentRoot = join(tempRoot, "attachments");
const artifactRoot = join(tempRoot, "artifacts");
mkdirSync(attachmentRoot, { recursive: true });
mkdirSync(artifactRoot, { recursive: true });

try {
  const csv = [
    '"Date","Time","FPS","Frame Time Presented (avg) [ms]","GPU Effective Clock [MHz]","GPU Core Voltage [V]","GPU Memory Clock [MHz]","GPU Power [W]","GPU Temperature [C]","GPU Hot Spot [C]","GPU Memory Junction [C]","CPU Package [C]","CPU Package Power [W]"',
    '"2026-11-03","12:00:00","60","16.7","2200","0.780","1750","110","55","63","58","58","35"',
    '"2026-11-03","12:00:01","72","13.9","2450","0.835","1750","145","61","69","65","65","48"',
    '"2026-11-03","12:00:02","75","13.3","2510","0.845","1750","152","64","72","68","67","52"',
  ].join("\n");
  const csvPath = join(attachmentRoot, "telemetry.csv");
  writeFileSync(csvPath, csv, "utf8");
  const csvBytes = readFileSync(csvPath);
  const attachment = {
    id: "attachment-broker-pack",
    original_name: "telemetry.csv",
    sha256: createHash("sha256").update(csvBytes).digest("hex"),
    local_path: csvPath,
  };
  const broker = new TelemetryBroker({
    attachmentRoot,
    artifactRoot,
    scriptsDir: join(skillRoot, "scripts"),
    timeoutMs: 60_000,
  });

  const outsideRoot = join(tempRoot, "outside");
  mkdirSync(outsideRoot, { recursive: true });
  const outsideCsvPath = join(outsideRoot, "outside.csv");
  writeFileSync(outsideCsvPath, "Time,FPS\n0,60\n", "utf8");
  const junctionPath = join(attachmentRoot, "outside-link");
  symlinkSync(
    outsideRoot,
    junctionPath,
    process.platform === "win32" ? "junction" : "dir",
  );
  const outsideBytes = readFileSync(outsideCsvPath);
  assert.throws(
    () =>
      broker.validateAttachment({
        id: "attachment-outside-junction",
        original_name: "outside.csv",
        sha256: createHash("sha256").update(outsideBytes).digest("hex"),
        local_path: join(junctionPath, "outside.csv"),
      }),
    (error) =>
      ["attachment_not_found", "unsafe_attachment_path"].includes(error.code),
    "attachment validation must reject links and junctions that escape the root",
  );

  assert.equal(
    broker.findCached({
      taskId: "task-broker-preauth",
      attachment: {
        ...attachment,
        id: "attachment-preauth-hash",
        sha256: "f".repeat(64),
      },
      window: {},
    }),
    null,
    "cache lookup before permission must use metadata without reading and hashing file content",
  );

  const categoricalCsv = [
    "Date,Time,FPS,Perf Cap",
    "2026-11-03,12:00:00,60,Pwr",
    "2026-11-03,12:00:01,61,Pwr",
    "2026-11-03,12:00:02,40,Therm",
    "2026-11-03,12:00:03,30,Idle",
  ].join("\n");
  const categoricalSummary = analysisSummary(
    {
      HeaderLine: 1,
      TotalRows: 4,
      AnalyzedRows: 2,
      AnalyzedRowStart: 0,
      AnalyzedRowEnd: 1,
      Window: "time 0s to 1s",
      Sampling: {
        TimeBased: true,
        IntervalSecondsMedian: 1,
        Consistency: "stable",
      },
      Metrics: [
        {
          Metric: "Frame rate (FPS)",
          SourceColumn: "FPS",
          Unit: "FPS",
          Samples: 2,
          Min: 60,
          Mean: 60.5,
          Max: 61,
        },
      ],
      Warnings: [],
    },
    Buffer.from(categoricalCsv, "utf8"),
  );
  assert.deepEqual(
    categoricalSummary.categorical_columns,
    [
      {
        column: "Perf Cap",
        values: [{ value: "Pwr", count: 2 }],
      },
    ],
    "categorical statistics must use only the analyzed row window",
  );

  const missingValueBlocks = verifiedBlocks(
    {
      analyzed_rows: null,
      sampled_span_seconds: null,
      sampling: {
        Consistency: "unknown",
        IntervalSecondsMedian: null,
      },
      warnings: [],
      categorical_columns: [],
      metrics: [
        {
          metric: "GPU temperature (C)",
          source_column: "GPU Temperature [C]",
          unit: "C",
          samples: null,
          min: null,
          mean: null,
          max: null,
        },
      ],
    },
    [{ id: "artifact-missing-values", title: "Missing values" }],
  );
  const missingWindow = missingValueBlocks.find(
    (block) => block.id === "telemetry-window",
  );
  const missingTable = missingValueBlocks.find(
    (block) => block.id === "telemetry-table",
  );
  assert.doesNotMatch(missingWindow.text, /0 秒|0 分钟|null/u);
  assert.match(missingWindow.text, /未提供/u);
  assert.deepEqual(missingTable.rows[0].slice(1, 5), ["", "", "", ""]);

  const first = await broker.analyze({
    taskId: "task-broker-pack",
    attachment,
    window: {},
  });
  assert.equal(first.artifact.kind, "chart");
  assert.equal(first.artifacts.length, 4);
  assert.equal(new Set(first.artifacts.map((item) => item.id)).size, 4);
  assert.equal(
    first.blocks.filter((block) => block.type === "chart").length,
    4,
  );
  assert.equal(
    first.blocks.filter((block) => block.type === "artifact-download").length,
    4,
  );
  assert.ok(first.blocks.length <= 12);
  for (const artifact of first.artifacts) {
    const path = join(artifactRoot, artifact.relative_path.replaceAll("/", "\\"));
    const svg = readFileSync(path, "utf8");
    assert.match(svg, /<svg(?:\s|>)/u);
    assert.doesNotMatch(svg, /<script\b|\bhref\s*=\s*["']https?:/iu);
  }

  assert.equal(
    broker.getArtifact(first.artifact.id, { taskId: "task-other-owner" }),
    null,
    "artifact lookup must reject a task-owner mismatch",
  );
  assert.throws(
    () =>
      broker.applyVerifiedResult(
        {},
        {
          artifact: first.artifact,
          artifacts: first.artifacts,
          analysis: first.analysis,
        },
        { taskId: "task-other-owner" },
      ),
    (error) => error.code === "unverified_artifact",
    "panel result binding must reject artifacts from another task",
  );

  const second = await broker.analyze({
    taskId: "task-broker-pack",
    attachment,
    window: {},
  });
  assert.equal(second.cache_hit, true);
  assert.equal(second.artifacts.length, 4);
  const gpuPreset = await broker.analyze({
    taskId: "task-broker-pack",
    attachment,
    window: {},
    preset: "GpuTuning",
  });
  assert.equal(gpuPreset.cache_hit, false);
  assert.equal(gpuPreset.chart_preset, "GpuTuning");
  assert.equal(gpuPreset.artifacts.length, 5);

  const firstArtifactPath = join(
    artifactRoot,
    first.artifact.relative_path.replaceAll("/", "\\"),
  );
  appendFileSync(firstArtifactPath, "\n<!--tampered-->\n", "utf8");
  assert.equal(
    broker.getArtifact(first.artifact.id, { taskId: "task-broker-pack" }),
    null,
    "artifact lookup must revalidate content hash before use",
  );

  const unsafeArtifactId = "artifact-unsafe-svg-test";
  const unsafeArtifactPath = join(
    artifactRoot,
    "task-broker-pack",
    `${unsafeArtifactId}.svg`,
  );
  const unsafeSvg = [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<svg xmlns="http://www.w3.org/2000/svg">',
    "<style>@import url(https://example.invalid/evil.css);</style>",
    "</svg>",
  ].join("\n");
  writeFileSync(unsafeArtifactPath, unsafeSvg, "utf8");
  const index = broker.loadIndex();
  const unsafeBytes = readFileSync(unsafeArtifactPath);
  index.artifacts.push({
    id: unsafeArtifactId,
    kind: "chart",
    mime: "image/svg+xml",
    title: "Unsafe SVG",
    relative_path: `task-broker-pack/${unsafeArtifactId}.svg`,
    sha256: createHash("sha256").update(unsafeBytes).digest("hex"),
    source_evidence_ids: [attachment.id],
    created_at: new Date().toISOString(),
    safeToEmbed: true,
    size: unsafeBytes.length,
    cache_key: "unsafe-test",
    task_id: "task-broker-pack",
    source_attachment_id: attachment.id,
    absolute_path: unsafeArtifactPath,
    analysis: first.analysis,
    pack_id: "pack-unsafe",
    pack_size: 1,
    pack_index: 0,
  });
  broker.saveIndex(index);
  assert.equal(
    broker.getArtifact(unsafeArtifactId, { taskId: "task-broker-pack" }),
    null,
    "artifact lookup must reject externally loaded SVG content",
  );
  console.log("Telemetry broker chart-pack regression: PASS");
} finally {
  rmSync(tempRoot, { recursive: true, force: true });
}
