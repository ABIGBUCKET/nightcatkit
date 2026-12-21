const a11y = await import("@swipt/api/ios/accessibility");
const input = await import("@swipt/api/ios/input");
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const center = (el) => {
  if (el.point) return [Math.round(el.point[0]), Math.round(el.point[1])];
  const f = el.frame;
  return [Math.round(f[0] + f[2] / 2), Math.round(f[1] + f[3] / 2)];
};

async function dump(tag) {
  const s = await a11y.snapshot({ scope: "frontApp" });
  const all = s.findAll(() => true);
  const lines = [];
  for (const el of all) {
    const l = (el.label || "").trim();
    if (!l) continue;
    if (el.frame && (el.frame[1] > 926 || el.frame[1] + el.frame[3] < 0)) continue;
    lines.push("[" + el.role + "] " + l.slice(0, 70));
  }
  console.log("=== DUMP:" + tag + " BEGIN ===");
  console.log(lines.join("\n"));
  console.log("=== DUMP:" + tag + " END ===");
  return s;
}

// go to 去广告 tab
let s = await a11y.snapshot({ scope: "frontApp" });
const tab = (s.findAll((e) => e.role === "tab" && /去广告/.test(e.label || "")) || [])[0];
if (!tab) throw new Error("no tab");
await input.tap(center(tab));
await sleep(1200);

s = await a11y.snapshot({ scope: "frontApp" });
const scanBtn = (s.findAll((e) => /扫描全机容器/.test(e.label || "")) || [])[0];
if (!scanBtn) throw new Error("no scan button");
await input.tap(center(scanBtn));
console.log("scan tapped, waiting...");

// wait for busy to finish (status text changes from 待扫描验证)
let done = false;
for (let i = 0; i < 30; i++) {
  await sleep(3000);
  const cur = await a11y.snapshot({ scope: "frontApp" });
  const texts = cur.findAll((e) => /已扫描容器|命中项/.test(e.label || "")).map((e) => e.label);
  if (texts.length >= 2) {
    console.log("progress:", texts.join(" | "));
    // check if 扫描 button is enabled again / values not "—"
    const scanned = cur.findAll((e) => /已扫描容器/.test(e.label || ""));
    if (scanned.length) {
      // find sibling value - simpler: look for a text like "N 个" anywhere
      const vals = cur.findAll((e) => /个$/.test((e.label || "").trim()) && e.frame && e.frame[1] < 500);
      if (vals.length) { done = true; }
    }
    if (done) break;
  }
}

await dump("adscan-result");
console.log("DONE");
