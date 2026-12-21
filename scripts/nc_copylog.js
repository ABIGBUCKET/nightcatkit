const a11y = await import("@swipt/api/ios/accessibility");
const input = await import("@swipt/api/ios/input");
const device = await import("@swipt/api/ios/device");
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const center = (el) => el.point ? [Math.round(el.point[0]), Math.round(el.point[1])] : [Math.round(el.frame[0]+el.frame[2]/2), Math.round(el.frame[1]+el.frame[3]/2)];
let found = null;
for (let i = 0; i < 60; i++) {
  const s = await a11y.snapshot({ scope: "frontApp" });
  const btn = (s.findAll((e) => /复制全部日志/.test(e.label || "")) || [])[0];
  if (btn) { found = btn; break; }
  await input.swipe([214, 720], [214, 180], { durationMs: 140 });
  await sleep(120);
}
if (!found) { console.log("NO COPY BUTTON after scroll"); }
else {
  await input.tap(center(found)); await sleep(800);
  const ok = await a11y.find((e) => e.role === "button" && /^(好|好的)$/.test((e.label || "").trim()), { timeoutMs: 2000 }).catch(() => null);
  if (ok) { await input.tap(center(ok)); await sleep(500); }
  const pb = await device.pasteboard();
  console.log("=== LOG-BEGIN ===");
  console.log(pb);
  console.log("=== LOG-END ===");
}
