const device = await import("@swipt/api/ios/device");
const a11y = await import("@swipt/api/ios/accessibility");
const input = await import("@swipt/api/ios/input");

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const log = (...a) => console.log("[agent]", ...a);

const info = await device.info();
const W = info.screen.width, H = info.screen.height;
log("screen", W, "x", H);

const center = (el) => {
  if (el.point) return [Math.round(el.point[0]), Math.round(el.point[1])];
  const f = el.frame;
  return [Math.round(f[0] + f[2] / 2), Math.round(f[1] + f[3] / 2)];
};

async function findWithScroll(match, tries = 12) {
  for (let i = 0; i < tries; i++) {
    const el = await a11y.find(match, { timeoutMs: 1200 });
    if (el) return el;
    await input.swipe([W / 2, H * 0.72], [W / 2, H * 0.3], { durationMs: 350 });
    await sleep(600);
  }
  return null;
}

// raw-coordinate tap: bypasses a11y hit-test interception
async function tapEl(el) {
  const p = center(el);
  log("tap at", p, "label:", (el.label || "").slice(0, 24));
  await input.tap(p);
  await sleep(700);
}

async function copyAndRead() {
  const btn = await findWithScroll((e) => /复制全部日志/.test(e.label || ""));
  if (!btn) { log("copy button not found"); return null; }
  await tapEl(btn);
  await sleep(800);
  return await device.pasteboard();
}

async function dismissAlert() {
  const ok = await a11y.find((e) => e.role === "button" && /^好$/.test((e.label || "").trim()), { timeoutMs: 5000 });
  if (ok) { log("dismissing alert"); await tapEl(ok); return true; }
  return false;
}

// 1. foreground NightCatKit
await device.launchApplication("com.nightcat.kit.7KRLG83F7G");
await sleep(2200);
const snap = await a11y.snapshot({ scope: "frontApp" });
log("front app:", snap.app);

let pb = await copyAndRead();
log("first read:", pb ? pb.length + " chars" : "null");

// 2. fresh escape attempt if logs empty
if (!pb || !/探测/.test(pb)) {
  log("logs empty -> triggering 隐藏副卡信号");
  const hide = await findWithScroll((e) => /隐藏副卡信号/.test(e.label || ""));
  if (!hide) throw new Error("hide button not found");
  await tapEl(hide);
  await sleep(3500);
  await dismissAlert();
  await sleep(500);
  pb = await copyAndRead();
  log("second read:", pb ? pb.length + " chars" : "null");
}

if (pb) console.log("=====LOG-BEGIN=====\n" + pb + "\n=====LOG-END=====");
else console.log("NO-LOGS");
