const device = await import("@swipt/api/ios/device");
const a11y = await import("@swipt/api/ios/accessibility");
const input = await import("@swipt/api/ios/input");
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const center = (el) => el.point ? [Math.round(el.point[0]), Math.round(el.point[1])] : [Math.round(el.frame[0]+el.frame[2]/2), Math.round(el.frame[1]+el.frame[3]/2)];
try { await device.launchApplication("com.nightcat.kit.7KRLG83F7G"); } catch (e) {}
await sleep(3000);
// if on full log page, go back
let s = await a11y.snapshot({ scope: "frontApp" });
let back = (s.findAll((e) => e.role === "button" && /状态栏/.test(e.label || "")) || [])[0];
if (back) { await input.tap(center(back)); await sleep(800); }
// if not on 状态栏 tab, tap tab
s = await a11y.snapshot({ scope: "frontApp" });
let tab = (s.findAll((e) => e.role === "tab" && /状态栏/.test(e.label || "")) || [])[0];
if (tab) { await input.tap(center(tab)); await sleep(800); }
// scroll to top
for (let i = 0; i < 8; i++) { await input.swipe([214, 250], [214, 700], { durationMs: 160 }); await sleep(150); }
await sleep(500);
s = await a11y.snapshot({ scope: "frontApp" });
for (const e of s.findAll(() => true)) {
  const l = (e.label || "").replace(/\s+/g, " ").slice(0, 90);
  const v = (e.value || "").toString().replace(/\s+/g, " ").slice(0, 90);
  if (l || v) console.log(e.role + "|" + l + (v ? " = " + v : ""));
}
