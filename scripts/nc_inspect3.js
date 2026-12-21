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
    // only elements on screen
    if (el.frame && (el.frame[1] > 926 || el.frame[1] + el.frame[3] < 0)) continue;
    lines.push("[" + el.role + "] " + l.slice(0, 60));
  }
  console.log("=== DUMP:" + tag + " BEGIN ===");
  console.log(lines.join("\n"));
  console.log("=== DUMP:" + tag + " END ===");
  return s;
}

// find tab bar items via fullScreen scope? tab elements come from the dump - find them
let s = await dump("current");

// find all tab role elements
let tabs = s.findAll((e) => e.role === "tab" || (e.role === "button" && e.frame && e.frame[1] > 800 && e.frame[3] < 60 && e.frame[3] > 20));
tabs = tabs.filter((t) => (t.label || "").trim());
console.log("TABS:", tabs.map((t) => t.label + "@" + Math.round(center(t)[0])).join(" | "));

for (const t of tabs) {
  await input.tap(center(t));
  await sleep(1300);
  await dump(String(t.label).trim());
}
console.log("DONE");
