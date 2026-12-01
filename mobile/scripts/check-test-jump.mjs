// Checks an app result (scripts/analyze-on-*.sh) for the test jump of scripts/make-test-jump.sh:
// exactly one accepted jump, both heights 30.0 cm within −3.5/+1.5 cm. The photo leaves the floor at the full
// takeoff speed (a real foot speeds up from the floor), and the takeoff is taken once the feet are 0.05 leg lengths
// up: ≈ 15 ms after the photo's takeoff, which reads ≈ 2–3 cm low here.
// With --slow-motion <factor>, for the slowed-down versions (jump-slow8.mp4, jump-slow4.mp4): the app must take the
// file for slow motion of that factor and show no height, not even in the ignored list (the app reports what it shows:
// `shown` heights, `ignored` count).
//   node scripts/check-test-jump.mjs result.json [--slow-motion 8]
import { readFileSync } from "node:fs";

const r = JSON.parse(readFileSync(process.argv[2], "utf8"));
const fail = (msg) => {
  console.error(`FAIL: ${msg}\n${JSON.stringify(r, null, 2)}`);
  process.exit(1);
};
if (r.error) fail(`the app reported an error: ${r.error}`);
if (!Array.isArray(r.shown)) fail("the result has no `shown` heights (an app build from before 2026-12-01?)");
if (process.argv[3] === "--slow-motion") {
  const k = Number(process.argv[4]);
  if (r.slowMotion !== k) fail(`expected slow motion ${k}×, got ${r.slowMotion}`);
  if (r.shown.length) fail(`a slow-motion file must show no height, got ${r.shown.map((h) => (h * 100).toFixed(0)).join(", ")} cm`);
  if (r.ignored) fail(`a slow-motion file must list no ignored movements, got ${r.ignored}`);
  console.log(`OK: slow motion ${k}×, no height shown, ${(r.ms / 1000).toFixed(1)} s`);
  process.exit(0);
}
if (r.slowMotion) fail(`a real-time file taken for slow motion (${r.slowMotion}×)`);
const ok = (r.jumps ?? []).filter((j) => j.accepted);
if (ok.length !== 1 || r.shown.length !== 1) fail(`expected 1 accepted jump shown, got ${r.shown.length} (of ${r.jumps?.length ?? 0})`);
const [j] = ok;
if (r.shown[0] !== j.h) fail(`the height shown (${r.shown[0]}) isn't the accepted jump's (${j.h})`);
for (const [name, h] of [["takeoff→apex", j.h], ["flight time", j.hFlight]]) {
  if (h < 0.265 || h > 0.315) fail(`${name} height ${(h * 100).toFixed(1)} cm, expected 26.5–31.5`);
}
console.log(
  `OK: ${(j.h * 100).toFixed(1)} cm (flight time ${(j.hFlight * 100).toFixed(1)} cm), ${j.frames} frames in the air, ` +
    `${Math.round(r.fps)} fps, rotation ${r.info?.rotation}°, ${(r.ms / 1000).toFixed(1)} s`,
);
