import { describe, expect, it } from "vitest";
import { syntheticFrames } from "../../../src/analysis/synthetic";
import { accepted } from "./measure";
import { measureVideo, type Analyze } from "./video";

/** A fake decoder over synthetic frames (file timeline), recording each call. */
function fakeFile(o: Parameters<typeof syntheticFrames>[0], perFrameFails = false) {
  const v = syntheticFrames(o);
  const calls: { from: number; to: number; minInterval: number; n: number; purpose: string; perFrame: boolean }[] = [];
  const analyze: Analyze = async ({ from, to, minInterval, purpose, perFrame = false }, onProgress) => {
    let last = -Infinity;
    const frames = v.frames.filter((f) => {
      if (f.t < from || f.t > to || f.t - last < minInterval) return false;
      last = f.t;
      return true;
    });
    calls.push({ from, to, minInterval, n: frames.length, purpose, perFrame });
    onProgress(1);
    return { frames: perFrameFails && perFrame ? frames.map((f) => ({ t: f.t, lm: null })) : frames, size: { width: v.width, height: v.height } };
  };
  const t = v.frames.map((f) => f.t);
  return { analyze, calls, duration: t[t.length - 1], fps: (t.length - 1) / t[t.length - 1] };
}

describe("measureVideo", () => {
  it("measures a 30 fps file in one pass", async () => {
    const f = fakeFile({ fps: 30, duration: 6, jumps: [{ tTakeoff: 2.5, height: 0.3 }], seed: 1 });
    const r = await measureVideo({ duration: f.duration, fps: f.fps, captureFps: 0 }, f.analyze);
    expect(f.calls).toHaveLength(1);
    expect(f.calls[0].purpose).toBe("measure");
    expect(r.jumps).toHaveLength(1);
    expect(r.jumps[0].jump.hFlight).toBeCloseTo(0.3, 1);
    expect(r.jumps[0].refined).toBe(true);
  });

  it("finds jumps at 30 fps first, then measures every frame around them (240 fps)", async () => {
    const f = fakeFile({
      fps: 240, duration: 10, seed: 2,
      jumps: [{ tTakeoff: 2.5, height: 0.25 }, { tTakeoff: 7, height: 0.35 }],
    });
    const progress: number[] = [];
    const r = await measureVideo({ duration: f.duration, fps: f.fps, captureFps: 0 }, f.analyze, (p) => progress.push(p));
    expect(f.calls[0].n).toBeLessThan(400); // ~30 fps over 10 s
    expect(f.calls.slice(1).every((c) => c.minInterval === 0)).toBe(true);
    // A lighter model may locate the jumps; the measurement uses the full one.
    expect(f.calls.map((c) => c.purpose)).toEqual(["find", "measure", "measure"]);
    // (Synthetic feet: the feet's takeoff comes ≈ 20 ms after the body's, see tracker.test.ts.)
    expect(r.jumps.filter((m) => accepted(m.jump)).map((m) => +m.jump.hFlight.toFixed(1))).toEqual([0.2, 0.3]);
    expect(r.jumps.every((m) => m.refined && m.fps > 200)).toBe(true);
    expect(progress[progress.length - 1]).toBe(1);
  });

  it("measures each window frame by frame first, with tracking where that measures nothing", async () => {
    const o = { fps: 240, duration: 10, seed: 2, jumps: [{ tTakeoff: 2.5, height: 0.25 }, { tTakeoff: 7, height: 0.35 }] };
    const ok = fakeFile(o);
    await measureVideo({ duration: ok.duration, fps: 240, captureFps: 240 }, ok.analyze);
    expect(ok.calls.map((c) => c.perFrame)).toEqual([false, true, true]);
    const f = fakeFile(o, true);
    const r = await measureVideo({ duration: f.duration, fps: 240, captureFps: 240 }, f.analyze);
    expect(f.calls.map((c) => c.perFrame)).toEqual([false, true, false, true, false]);
    expect(r.jumps.filter((m) => accepted(m.jump) && m.refined)).toHaveLength(2);
  });

  it("doesn't take a variable-frame-rate file for slow motion", async () => {
    // Recorded at up to 60 fps (metadata: capture 60), but averaging 35 fps.
    const f = fakeFile({ fps: 60, duration: 8, seed: 4, jumps: [{ tTakeoff: 3, height: 0.25 }] });
    const r = await measureVideo({ duration: f.duration, fps: 35, peakFps: 60, captureFps: 60 }, f.analyze);
    expect(r.timeScale).toBe(1);
    expect(r.jumps.filter((m) => accepted(m.jump)).map((m) => +m.jump.hFlight.toFixed(1))).toEqual([0.2]);
  });

  it("measures every frame of a variable-frame-rate file that slows down around the jump", async () => {
    // Up to 60 fps (metadata: capture 60), but only 30 fps from 1.5 s before to 1.5 s after the jump.
    const f = fakeFile({ fps: 60, duration: 10, seed: 6, jumps: [{ tTakeoff: 5, height: 0.25 }] });
    const all = f.analyze;
    const analyze: Analyze = async (o, p) => {
      const r = await all(o, p);
      return { ...r, frames: r.frames.filter((fr, i) => fr.t < 3.5 || fr.t > 6.5 || i % 2 === 0) };
    };
    const r = await measureVideo({ duration: f.duration, fps: 45, peakFps: 60, captureFps: 60 }, analyze);
    const ok = r.jumps.filter((m) => accepted(m.jump));
    expect(ok).toHaveLength(1);
    expect(ok[0].approximate).toBe(false);
    expect(ok[0].jump.hFlight).toBeCloseTo(0.25, 1);
  });

  it("converts Android slow-motion files to real time", async () => {
    // 240 fps captured, stored at 30 fps: 8× slower on the file's timeline.
    const f = fakeFile({ fps: 30, duration: 40, slowMotion: 8, seed: 3, jumps: [{ tTakeoff: 2, height: 0.2 }] });
    const r = await measureVideo({ duration: f.duration, fps: f.fps, captureFps: 240 }, f.analyze);
    expect(r.timeScale).toBeCloseTo(0.125, 3);
    expect(r.jumps.filter((m) => accepted(m.jump))).toHaveLength(1);
    expect(r.jumps[0].jump.hFlight).toBeCloseTo(0.2, 1);
    expect(r.jumps[0].fps).toBeGreaterThan(200);
    expect(r.slowMotion).toBeNull();
  });

  it("notices slow motion without a capture rate (iPhone slow motion saved from Photos)", async () => {
    for (const k of [4, 8]) {
      const f = fakeFile({ fps: 30, duration: 5 * k, slowMotion: k, seed: 3, jumps: [{ tTakeoff: 2, height: 0.3 }] });
      const r = await measureVideo({ duration: f.duration, fps: f.fps, captureFps: 0 }, f.analyze);
      expect(r.timeScale).toBe(1);
      expect(r.jumps.filter((m) => accepted(m.jump))).toEqual([]);
      expect(r.slowMotion).toBe(k);
    }
  });

  it("doesn't take a real-time file for slow motion", async () => {
    const f = fakeFile({ fps: 60, duration: 6, seed: 5, jumps: [{ tTakeoff: 2.5, height: 0.3 }] });
    const r = await measureVideo({ duration: f.duration, fps: f.fps, captureFps: 0 }, f.analyze);
    expect(r.jumps.filter((m) => accepted(m.jump))).toHaveLength(1);
    expect(r.slowMotion).toBeNull();
  });
});
