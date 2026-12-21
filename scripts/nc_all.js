const a11y = await import("@swipt/api/ios/accessibility");
const s = await a11y.snapshot({ scope: "frontApp" });
for (const e of s.findAll(() => true)) {
  const l = (e.label || "").replace(/\s+/g, " ").slice(0, 60);
  const v = (e.value || "").toString().replace(/\s+/g, " ").slice(0, 60);
  console.log(e.role + "|" + l + (v ? " = " + v : "") + "|" + JSON.stringify((e.frame||[]).map(Math.round)));
}
