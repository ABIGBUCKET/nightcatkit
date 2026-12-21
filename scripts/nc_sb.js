const device = await import("@swipt/api/ios/device");
const a11y = await import("@swipt/api/ios/accessibility");
const input = await import("@swipt/api/ios/input");
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
try { await device.unlock(); } catch (e) { console.log("unlock err", String(e)); }
await sleep(800);
await input.pressHome();
await sleep(1200);
const s = await a11y.snapshot({ scope: "frontApp" });
for (const e of s.findAll(() => true)) {
  const l = (e.label || "").replace(/\s+/g, " ").slice(0, 100);
  const v = (e.value || "").toString().replace(/\s+/g, " ").slice(0, 100);
  if (/信号|蜂窝|电池|Wi-Fi|中国联通|备选|距离/.test(l + v)) console.log(e.role + "|" + l + (v ? " = " + v : ""));
}
