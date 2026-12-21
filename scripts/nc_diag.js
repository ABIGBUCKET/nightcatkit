const a11y = await import("@swipt/api/ios/accessibility");
const input = await import("@swipt/api/ios/input");
const device = await import("@swipt/api/ios/device");
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const center = (el) => el.point ? [Math.round(el.point[0]), Math.round(el.point[1])] : [Math.round(el.frame[0]+el.frame[2]/2), Math.round(el.frame[1]+el.frame[3]/2)];
async function findWithScroll(match, tries = 8, dir = "down") {
  for (let i = 0; i < tries; i++) {
    const s = await a11y.snapshot({ scope: "frontApp" });
    const el = (s.findAll(match) || [])[0];
    if (el) return el;
    if (dir === "down") await input.swipe([214, 650], [214, 250], { durationMs: 300 });
    else await input.swipe([214, 250], [214, 650], { durationMs: 300 });
    await sleep(500);
  }
  return null;
}
async function tapEl(el) { await input.tap(center(el)); await sleep(900); }
function dismiss() {
  return (async () => {
    const ok = await a11y.find((e) => e.role === "button" && /^(好|好的|OK)$/.test((e.label || "").trim()), { timeoutMs: 1500 }).catch(() => null);
    if (ok) { await tapEl(ok); return true; }
    return false;
  })();
}

// 1) export diagnostics
let btn = await findWithScroll((e) => /导出覆盖档案/.test(e.label || ""), 8);
if (btn) { await tapEl(btn); await sleep(600); await dismiss(); const pb = await device.pasteboard(); console.log("=== DIAG-BEGIN ==="); console.log(pb); console.log("=== DIAG-END ==="); }
else console.log("NO diag button");

// 2) full logs
btn = await findWithScroll((e) => /查看全部日志/.test(e.label || ""), 8);
if (btn) {
  await tapEl(btn); await sleep(800);
  const copy = await findWithScroll((e) => /复制全部日志/.test(e.label || ""), 8);
  if (copy) { await tapEl(copy); await sleep(600); await dismiss(); const pb = await device.pasteboard(); console.log("=== LOG-BEGIN ==="); console.log(pb); console.log("=== LOG-END ==="); }
  else console.log("NO copy button");
} else console.log("NO view-all-logs button");
