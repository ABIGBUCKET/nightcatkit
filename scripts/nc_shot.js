const device = await import("@swipt/api/ios/device");
const shot = await device.screenshot();
const bytes = await shot.encode("png");
let bin = "";
const CH = 8192;
for (let i = 0; i < bytes.length; i += CH) {
  bin += String.fromCharCode.apply(null, bytes.subarray(i, i + CH));
}
const b64 = btoa(bin);
console.log("META", shot.width, shot.height, b64.length);
for (let i = 0; i < b64.length; i += 60000) {
  console.log("CHUNK" + (i / 60000) + "|" + b64.slice(i, i + 60000));
}
