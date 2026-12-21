const device = await import("@swipt/api/ios/device");
const image = await import("@swipt/api/image");
const shot = await device.screenshot();
console.log("keys:", Object.keys(shot).join(","));
console.log("proto:", Object.getOwnPropertyNames(Object.getPrototypeOf(shot)).join(","));
console.log("image keys:", Object.keys(image).join(","));
for (const k of Object.keys(shot)) {
  const v = shot[k];
  console.log(k, typeof v, typeof v === "string" ? v.slice(0,80) : (v && v.length) || "");
}
