const input = await import("@swipt/api/ios/input");
const dev = await import("@swipt/api/ios/device");
console.log("input:", Object.keys(input).join(","));
console.log("device:", Object.keys(dev).join(","));
console.log("displayState:", JSON.stringify(dev.displayState && (typeof dev.displayState === "function" ? dev.displayState() : dev.displayState)));
