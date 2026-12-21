const device = await import("@swipt/api/ios/device");
console.log("device keys:", Object.keys(device).join(","));
for (const m of ["screen","system","ui","app","springboard","display"]) {
  try { const mod = await import("@swipt/api/ios/" + m); console.log(m, Object.keys(mod).join(",")); } catch (e) {}
}
