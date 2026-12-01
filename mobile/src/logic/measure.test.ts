import { describe, expect, it } from "vitest";
import type { Jump } from "../../../src/analysis/jumps";
import { syntheticFrames } from "../../../src/analysis/synthetic";
import {
  accepted, closestJump, frameRate, jumpsIn, jumpWindows, MAX_HUMAN_FLIGHT, refinable, REJECT_TEXT, slowMotionFactor, summarize,
  timeScaleOf, uniqueJumps,
} from "./measure";

const jump = (tOff: number, tOn = tOff + 0.4, flags: Jump["flags"] = []) => ({ tOff, tOn, flags }) as Jump;

describe("closestJump", () => {
  it("takes the jump with the nearest takeoff within 0.5 s", () => {
    expect(closestJump([jump(1), jump(3.3), jump(2.9)], 3)?.tOff).toBe(2.9);
    expect(closestJump([jump(1)], 3)).toBeNull();
  });
});

describe("refinable", () => {
  it("accepts jumps rejected only for too few frames", () => {
    expect(refinable(jump(0, 0.4, ["few-frames"]))).toBe(true);
    expect(refinable(jump(0, 0.4, ["few-frames", "not-parabola"]))).toBe(false);
    expect(refinable(jump(0, 0.4, ["camera-moved"]))).toBe(true);
  });

  it("re-measures jumps the live frame rate couldn't measure cleanly", () => {
    // Noisy points or an apex too late at ~20 fps may be fine from every recorded frame.
    expect(refinable(jump(0, 0.4, ["inconsistent"]))).toBe(true);
    expect(refinable(jump(0, 0.4, ["poor-fit", "few-frames"]))).toBe(true);
    expect(refinable(jump(0, 0.4, ["out-of-view"]))).toBe(false);
  });
});

describe("accepted", () => {
  it("rejects unsteady points but only notes a moved camera", () => {
    expect(accepted(jump(0, 0.4, ["poor-fit"]))).toBe(false);
    expect(accepted(jump(0, 0.4, ["camera-moved", "disagree"]))).toBe(true);
  });
});

describe("timeScaleOf", () => {
  it("is playback / capture fps for slow motion", () => {
    expect(timeScaleOf(240, 30)).toBeCloseTo(0.125);
    expect(timeScaleOf(0, 30)).toBe(1);
    expect(timeScaleOf(30, 30)).toBe(1);
  });

  it("uses frame times when given", () => {
    const times = Array.from({ length: 100 }, (_, i) => i / 30);
    expect(timeScaleOf(240, 30, times)).toBeCloseTo(0.125);
    expect(timeScaleOf(60, 60, times.map((t) => t / 2))).toBe(1);
  });
});

describe("accepted: flight time", () => {
  it("never accepts a flight longer than a human jump can have, and says why", () => {
    // 1.85 m: the airborne run is under 1.2 s, the fitted edges ≈ 1.21 s apart.
    const v = syntheticFrames({ fps: 30, duration: 4, seed: 7, jumps: [{ tTakeoff: 1.5, height: 1.85 }] });
    const [j] = jumpsIn(v.frames, { width: v.width, height: v.height });
    expect(j.tOn - j.tOff).toBeGreaterThan(MAX_HUMAN_FLIGHT);
    expect(j.flags).toContain("too-long");
    expect(accepted(j)).toBe(false);
    expect(REJECT_TEXT["too-long"]).toBeTruthy();
    // ≈ 1.2–1.3 m, the best vertical jumps, is ≈ 1 s in the air.
    expect(MAX_HUMAN_FLIGHT).toBeGreaterThan(Math.sqrt((8 * 1.3) / 9.81));
  });
});

describe("slowMotionFactor", () => {
  /** Frames of a file whose clock runs `slow` times slower than real time, as analysed (file times). */
  const file = (slow: number, height = 0.3, fps = 30) => {
    const v = syntheticFrames({ fps, duration: 4 * slow, slowMotion: slow, seed: 7, jumps: [{ tTakeoff: 1.5, height }] });
    return { frames: v.frames, size: { width: v.width, height: v.height } };
  };

  it("finds no jump in a slowed-down file in real time", () => {
    // 8×: ≈ 4 s in the air; 4×: ≈ 2 s; 2×: ≈ 1 s but falling at a quarter of gravity.
    for (const k of [2, 4, 8]) {
      const f = file(k);
      expect(jumpsIn(f.frames, f.size).filter(accepted)).toEqual([]);
    }
  });

  it("tells how many times slowed down a file looks", () => {
    for (const k of [4, 8]) {
      const f = file(k);
      expect(slowMotionFactor(f.frames, f.size)).toBe(k);
    }
    const small = file(4, 0.1); // 1.1 s in the air at 4×: short enough, but gravity reads 1/16
    expect(slowMotionFactor(small.frames, small.size)).toBe(4);
  });

  it("doesn't take a real-time movement rejected for low gravity for slow motion", () => {
    // Falls at a quarter of gravity, like a 2× slow-motion jump or a real-time hop read with tracking lag: it stays a
    // rejected movement with its reason, not "slow motion".
    const f = file(2);
    expect(jumpsIn(f.frames, f.size).map((j) => j.flags)).toEqual([["g-implausible"]]);
    expect(slowMotionFactor(f.frames, f.size)).toBeNull();
  });

  it("doesn't take a real-time file for slow motion", () => {
    const f = file(1, 0.4, 60);
    expect(jumpsIn(f.frames, f.size).filter(accepted)).toHaveLength(1);
    const still = syntheticFrames({ fps: 30, duration: 10, seed: 8, jumps: [] });
    expect(slowMotionFactor(still.frames, { width: still.width, height: still.height })).toBeNull();
  });
});

describe("jumpWindows", () => {
  it("pads and merges overlapping windows", () => {
    expect(jumpWindows([jump(5), jump(1), jump(1.8)], 1, 0.5)).toEqual([
      { from: 0, to: 2.7 },
      { from: 4, to: 5.9 },
    ]);
  });
});

describe("uniqueJumps", () => {
  it("keeps one jump per takeoff", () => {
    expect(uniqueJumps([jump(2), jump(1), jump(2.1)]).map((j) => j.tOff)).toEqual([1, 2]);
  });
});

describe("summarize / frameRate", () => {
  it("summarises heights", () => {
    expect(summarize([0.2, 0.3])).toEqual({ count: 2, best: 0.3, average: 0.25 });
    expect(summarize([]).count).toBe(0);
  });

  it("measures the frame rate", () => {
    expect(frameRate([{ t: 0 }, { t: 0.5 }, { t: 1 }])).toBe(2);
    expect(frameRate([{ t: 0 }])).toBe(0);
  });
});
