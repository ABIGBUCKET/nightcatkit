const fs = await import("@swipt/api/file-system");
const image = await import("@swipt/api/image");
console.log("fs:", Object.keys(fs).join(","));
for (const k of Object.keys(fs)) { const v = fs[k]; if (typeof v === "function") console.log(" fn", k, v.length); else if (v && typeof v === "object") console.log(" obj", k, Object.keys(v).join(",")); }
console.log("image.decode len", image.decode.length);
