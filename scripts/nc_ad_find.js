const a11y = await import("@swipt/api/ios/accessibility");
const input = await import("@swipt/api/ios/input");
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const re = /网易|云音乐|QQ音乐|酷安|优酷|波点|汽水|cloudmusic|qqmusic|coolapk|youku|luna|xuncetech|bodian/i;
const seen = new Set();
const all = [];
for (let i = 0; i < 40; i++) {
  const s = await a11y.snapshot({ scope: "frontApp" });
  for (const e of s.findAll(() => true)) {
    const l = (e.label || "").replace(/\s+/g, " ").trim();
    if (!l) continue;
    if (re.test(l) && !seen.has(l)) { seen.add(l); all.push(l); }
  }
  await input.swipe([214, 720], [214, 200], { durationMs: 130 });
  await sleep(120);
}
console.log("MATCHES:/n" + all.join("\n"));
