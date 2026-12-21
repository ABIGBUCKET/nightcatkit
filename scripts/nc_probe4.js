const device = await import("@swipt/api/ios/device");
const shot = await device.screenshot();
for (const args of [["png"], ["jpeg", 0.6], []]) {
  try {
    const e = await shot.encode(...args);
    console.log("encode", JSON.stringify(args), typeof e, e && e.constructor && e.constructor.name, e && e.length, typeof e === "string" ? e.slice(0,60) : Object.keys(e||{}).slice(0,8));
  } catch (err) { console.log("encode err", JSON.stringify(args), String(err)); }
}
console.log("btoa:", typeof btoa, "Uint8Array:", typeof Uint8Array);
const crop = await shot.crop(0, 0, 20, 20, 100, 100);
console.log("crop keys", Object.keys(crop).join(","));
