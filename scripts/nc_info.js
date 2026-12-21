const device = await import("@swipt/api/ios/device");
const info = await device.info();
console.log(JSON.stringify(info, null, 1).slice(0, 2500));
