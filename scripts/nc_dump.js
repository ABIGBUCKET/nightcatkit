const device = await import("@swipt/api/ios/device");
const a11y = await import("@swipt/api/ios/accessibility");
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
try { await device.launchApplication("com.nightcat.kit.7KRLG83F7G"); } catch (e) { console.log("launch:", String(e)); }
await sleep(3500);
const s = await a11y.snapshot({ scope: "frontApp" });
const all = s.findAll((e) => true) || [];
const out = [];
for (const e of all) {
  const l = (e.label || "").replace(/\s+/g, " ").slice(0, 120);
  const v = (e.value || "").toString().replace(/\s+/g, " ").slice(0, 120);
  if (!l && !v) continue;
  out.push(`${e.role}|${l}${v ? " = " + v : ""}`);
}
console.log(out.join("\n").slice(0, 6000));
