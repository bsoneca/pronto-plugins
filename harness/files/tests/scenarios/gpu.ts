// GPU detection for scenario runs (PRONTO-3814): a machine whose browser only has software WebGL (SwiftShader,
// e.g. a Linux VM with no GPU) can be told to leave out scenarios that need a GPU, reporting them as "not run
// here: needs a GPU" — never as passed, never written green to the ledger, never sent to the flake report.

export type GL = { software: boolean; renderer: string };

// The probe: evaluates in the page, creates a canvas, tries a hardware WebGL context; falls back to reading
// the renderer string to detect software (SwiftShader, llvmpipe). It runs only in the browser via page.evaluate
// and is never called in Deno; its references to DOM globals (document, HTMLCanvasElement) are invisible to the
// Deno type checker through the globalThis cast.
// deno-lint-ignore-file no-explicit-any
export const PROBE: any = function (): GL {
  const doc = (globalThis as any).document;
  try {
    const canvas = doc.createElement("canvas");
    const hw = canvas.getContext("webgl", { failIfMajorPerformanceCaveat: true });
    const gl = hw ?? canvas.getContext("webgl");
    if (!gl) return { software: true, renderer: "unknown" };
    let renderer = "unknown";
    const dbg = gl.getExtension("WEBGL_debug_renderer_info");
    if (dbg) renderer = gl.getParameter(dbg.UNMASKED_RENDERER_WEBGL) ?? "unknown";
    else renderer = gl.getParameter(gl.RENDERER) ?? "unknown";
    const software = !hw || /swiftshader|llvmpipe|software/i.test(renderer);
    return { software, renderer: String(renderer) };
  } catch {
    return { software: false, renderer: "unknown" };
  }
};

// The policy from the environment: "skip" only when the env is exactly "skip", anything else "run".
export function gpuPolicy(env: string | undefined): "skip" | "run" {
  return env === "skip" ? "skip" : "run";
}

// The outcome for a scenario: skip only when the scenario needs a GPU, the browser is software, and the
// policy says skip. Returns { kind: "skip"; why } or { kind: "run" }.
export function gpuOutcome(needs: boolean, gl: GL | null, policy: "skip" | "run"): { kind: "run" } | { kind: "skip"; why: string } {
  if (needs && gl?.software && policy === "skip") {
    return { kind: "skip", why: `needs a GPU; this browser draws in software (${gl.renderer})` };
  }
  return { kind: "run" };
}