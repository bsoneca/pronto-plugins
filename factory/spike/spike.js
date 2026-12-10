// Pure evaluation and reporting logic for the Phase 1 gVisor vs runc spike (no I/O).
// Thresholds come from factory/spike/checks.cue (emitted to checks.json). Tested in tests/unit/factory_spike.cue.
import checksJson from "./checks.json" with { type: "json" };

/** The spike checks and thresholds exported from factory/spike/checks.cue. */
export const checks = checksJson;

/** Exact median of a non-empty array of finite numbers; null when empty. */
export function median(values) {
  const nums = (values ?? []).filter((v) => typeof v === "number" && Number.isFinite(v)).sort((a, b) => a - b);
  if (!nums.length) return null;
  const mid = Math.floor(nums.length / 2);
  return nums.length % 2 === 1 ? nums[mid] : (nums[mid - 1] + nums[mid]) / 2;
}

const posNums = (arr) => (Array.isArray(arr) ? arr.filter((v) => typeof v === "number" && Number.isFinite(v) && v > 0) : []);

/** Evaluates one spike check (`spec` from `checks.json`) against measured numbers.
 * Returns `{ name, label, verdict, detail }`, where `verdict` is one of:
 *   `pass` | `fallback-runc` | `reject-gvisor` | `reject-colima` | `incomplete`. */
export function evaluateCheck(spec, measured) {
  if (!measured) return { name: spec.name, label: spec.label, verdict: "incomplete", detail: "no measurement" };
  if (spec.kind === "ratio") {
    if (Number(measured.runcFailures ?? 0) > 0) {
      return { name: spec.name, label: spec.label, verdict: "incomplete", detail: `runc baseline failed ${measured.runcFailures} run(s)` };
    }
    if (Number(measured.runscFailures ?? 0) > 0) {
      return { name: spec.name, label: spec.label, verdict: "reject-gvisor", detail: `runsc failed ${measured.runscFailures} run(s) while runc passed` };
    }
    const runscVals = posNums(measured.runscSeconds);
    const runcVals = posNums(measured.runcSeconds);
    if (runscVals.length < spec.runs || runcVals.length < spec.runs) {
      return { name: spec.name, label: spec.label, verdict: "incomplete", detail: `need ${spec.runs} valid runs each` };
    }
    const medRunsc = median(runscVals);
    const medRunc = median(runcVals);
    const ratio = medRunsc / medRunc;
    const detail = `${ratio.toFixed(2)}x (runsc ${medRunsc.toFixed(2)}s vs runc ${medRunc.toFixed(2)}s)`;
    if (ratio <= spec.passMax) return { name: spec.name, label: spec.label, verdict: "pass", detail, ratio };
    if (ratio > spec.rejectAbove) return { name: spec.name, label: spec.label, verdict: "reject-gvisor", detail, ratio };
    return { name: spec.name, label: spec.label, verdict: "fallback-runc", detail, ratio };
  }
  if (spec.kind === "matches") {
    const total = Number(measured.total ?? 0);
    const matches = Number(measured.matches ?? 0);
    if (Number(measured.runcFailures ?? 0) > 0) {
      return { name: spec.name, label: spec.label, verdict: "incomplete", detail: `runc baseline failed ${measured.runcFailures} run(s)` };
    }
    if (total < spec.runs) return { name: spec.name, label: spec.label, verdict: "incomplete", detail: `${total}/${spec.runs} runs` };
    const detail = `${matches} of ${total}`;
    if (matches >= spec.passMin) return { name: spec.name, label: spec.label, verdict: "pass", detail };
    return { name: spec.name, label: spec.label, verdict: "reject-gvisor", detail };
  }
  if (spec.kind === "memory") {
    const runscVals = posNums(measured.runscPeakGiB);
    const runcVals = posNums(measured.runcPeakGiB);
    if (runscVals.length < spec.runs || runcVals.length < spec.runs) {
      return { name: spec.name, label: spec.label, verdict: "incomplete", detail: `need ${spec.runs} positive memory samples each` };
    }
    const medRunsc = median(runscVals);
    const medRunc = median(runcVals);
    const maxRunsc = Math.max(...runscVals);
    const maxRunc = Math.max(...runcVals);
    const ratio = medRunsc / medRunc;
    const detail = `${ratio.toFixed(2)}x, peak ${maxRunsc.toFixed(2)} GiB (runc ${maxRunc.toFixed(2)} GiB)`;
    if (maxRunsc > spec.maxGiB && maxRunc <= spec.maxGiB) {
      return { name: spec.name, label: spec.label, verdict: "reject-gvisor", detail, ratio };
    }
    if (ratio <= spec.passRatioMax && maxRunsc <= spec.maxGiB) {
      return { name: spec.name, label: spec.label, verdict: "pass", detail, ratio };
    }
    return { name: spec.name, label: spec.label, verdict: "fallback-runc", detail, ratio };
  }
  if (spec.kind === "soak") {
    const hangs = Number(measured.hangs ?? 0);
    const hours = Number(measured.completedHours ?? 0);
    const workloadFailures = Number(measured.workloadFailures ?? 0);
    const succeeded = measured.completedIterations !== undefined ? Number(measured.completedIterations) : (workloadFailures === 0 ? 1 : 0);
    if (hangs > spec.maxHangs) {
      return { name: spec.name, label: spec.label, verdict: "reject-colima", detail: `${hangs} hang(s) in ${hours.toFixed(1)}h` };
    }
    if (workloadFailures > 0 || succeeded <= 0) {
      return { name: spec.name, label: spec.label, verdict: "incomplete", detail: `${workloadFailures} workload failure(s), ${succeeded} succeeded` };
    }
    if (hours < spec.hours) {
      return { name: spec.name, label: spec.label, verdict: "incomplete", detail: `${hours.toFixed(1)}h of ${spec.hours}h` };
    }
    return { name: spec.name, label: spec.label, verdict: "pass", detail: `0 hangs over ${hours.toFixed(1)}h` };
  }
  if (spec.kind === "privileges") {
    if (measured.runtime && measured.runtime !== "runsc") {
      return { name: spec.name, label: spec.label, verdict: "incomplete", detail: `measured on ${measured.runtime}, need runsc` };
    }
    if (measured.measured === false || typeof measured.addedCapabilities !== "number" || typeof measured.privileged !== "boolean" || typeof measured.hostNetwork !== "boolean") {
      return { name: spec.name, label: spec.label, verdict: "incomplete", detail: "privilege inspection incomplete" };
    }
    const ok = measured.addedCapabilities === 0 && !measured.privileged && !measured.hostNetwork;
    return {
      name: spec.name,
      label: spec.label,
      verdict: ok ? "pass" : "reject-gvisor",
      detail: ok ? "none added" : `addedCaps=${measured.addedCapabilities} privileged=${measured.privileged} hostNet=${measured.hostNetwork}`,
    };
  }
  if (spec.kind === "network") {
    if (measured.runtime && measured.runtime !== "runsc") {
      return { name: spec.name, label: spec.label, verdict: "incomplete", detail: `measured on ${measured.runtime}, need runsc` };
    }
    if (measured.controlOk !== true) {
      return { name: spec.name, label: spec.label, verdict: "incomplete", detail: "network probe positive control failed" };
    }
    const blocked = measured.blocked ?? {};
    const unblocked = spec.targets.filter((t) => blocked[t] !== true);
    if (unblocked.length === 0) return { name: spec.name, label: spec.label, verdict: "pass", detail: "all blocked" };
    return { name: spec.name, label: spec.label, verdict: "reject-gvisor", detail: `reachable: ${unblocked.join(", ")}` };
  }
  throw new Error(`unknown spike check kind: ${spec.kind}`);
}

/** Overall spike verdict from all check evaluations:
 *   `reject-colima` > `reject-gvisor` > `incomplete` > `fallback-runc` > `pass-gvisor`. */
export function overallVerdict(results) {
  if (!results?.length) return "incomplete";
  const vs = new Set(results.map((r) => r.verdict));
  if (vs.has("reject-colima")) return "reject-colima";
  if (vs.has("reject-gvisor")) return "reject-gvisor";
  if (vs.has("incomplete")) return "incomplete";
  if (vs.has("fallback-runc")) return "fallback-runc";
  return "pass-gvisor";
}

/** Formats the spike results as a Markdown table matching docs/designs/software-factory.md. */
export function formatSpikeTable(results, overall = overallVerdict(results)) {
  const lines = [
    "| Check | Measured | Verdict |",
    "| --- | --- | --- |",
    ...results.map((r) => `| ${r.label} | ${r.detail} | ${r.verdict} |`),
    "",
    `Overall: **${overall}**`,
  ];
  return lines.join("\n");
}
