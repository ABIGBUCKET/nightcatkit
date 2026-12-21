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

async function waitFront(tries = 8) {
  for (let i = 0; i < tries; i++) {
    try {
      const s = await a11y.snapshot({ scope: "frontApp" });
      if (s && s.app && /nightcat/i.test(s.app)) return s;
    } catch (e) { log("snap err", String(e).slice(0, 60)); }
    await sleep(2000);
  }
  return null;
}

try { await device.launchApplication("com.nightcat.kit.7KRLG83F7G"); } catch (e) { log("launch check err (ignore)", String(e).slice(0, 70)); }
let snap = await waitFront();
log("front app:", snap && snap.app);
if (!snap) { console.log("FATAL: app not front"); throw new Error("not front"); }

function dumpTree(el, depth, out) {
  const lbl = (el.label || "").trim();
  const role = el.role || "";
  if (lbl || role === "button" || role === "tab") {
    out.push("  ".repeat(depth) + "[" + role + "] " + lbl);
  }
  if (el.children && depth < 14) {
    for (const c of el.children) dumpTree(c, depth + 1, out);
  }
}

async function dumpCurrent(tag) {
  const s = await a11y.snapshot({ scope: "frontApp" });
  const lines = [];
  if (s) dumpTree(s, 0, lines);
  console.log("=== DUMP:" + tag + " BEGIN ===");
  console.log(lines.join("\n"));
  console.log("=== DUMP:" + tag + " END ===");
  return s;
}

let s = await dumpCurrent("landing");

const tabs = (s.findAll ? s.findAll((e) => e.role === "tab") : []).filter((t) => (t.label || "").trim());
log("tabs:", tabs.map((t) => t.label).join(" | "));

for (const t of tabs) {
  await input.tap(center(t));
  await sleep(1200);
  await dumpCurrent(String(t.label).trim());
}
log("DONE");
