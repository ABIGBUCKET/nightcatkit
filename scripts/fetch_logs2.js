const device = await import("@swipt/api/ios/device");
const a11y = await import("@swipt/api/ios/accessibility");
const input = await import("@swipt/api/ios/input");
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const log = (...a) => console.log("[agent]", ...a);

const center = (el) => {
  if (el.point) return [Math.round(el.point[0]), Math.round(el.point[1])];
  const f = el.frame;
  return [Math.round(f[0] + f[2] / 2), Math.round(f[1] + f[3] / 2)];
};

async function findWithScroll(match, tries = 10) {
  for (let i = 0; i < tries; i++) {
    const s = await a11y.snapshot({ scope: "frontApp" });
    const el = s.findAll ? s.findAll(match)[0] : null;
    if (el) return el;
    await input.swipe([214, 650], [214, 250], { durationMs: 350 });
    await sleep(600);
  }
  return null;
}

async function tapEl(el) {
  await input.tap(center(el));
  await sleep(800);
}

try { await device.launchApplication("com.nightcat.kit.7KRLG83F7G"); } catch (e) { log("launch err ignore"); }
await sleep(4000);

// go to 状态栏 tab (has the diagnostic copy button)
const s0 = await a11y.snapshot({ scope: "frontApp" });
const tab = (s0.findAll((e) => e.role === "tab" && /状态栏/.test(e.label || "")) || [])[0];
if (tab) { await tapEl(tab); }

// dismiss possible alert
const ok = await a11y.find((e) => e.role === "button" && /^好$/.test((e.label || "").trim()), { timeoutMs: 2500 });
if (ok) { log("dismiss alert"); await tapEl(ok); }

const btn = await findWithScroll((e) => /复制全部日志/.test(e.label || ""), 14);
if (!btn) { log("copy button NOT found"); throw new Error("no copy button"); }
await tapEl(btn);
await sleep(1000);

// dismiss result alert
const ok2 = await a11y.find((e) => e.role === "button" && /^好$/.test((e.label || "").trim()), { timeoutMs: 4000 });
if (ok2) { await tapEl(ok2); }

const pb = await device.pasteboard();
console.log("=== LOG-BEGIN ===");
console.log(pb);
console.log("=== LOG-END ===");
