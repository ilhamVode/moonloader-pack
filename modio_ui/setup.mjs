import fs from "node:fs";
import path from "node:path";
import { files } from "./catalog.mjs";
const ui = import.meta.dirname;
const runtime = path.join(
  process.env.LOCALAPPDATA,
  "ModioMirror",
  "runtime",
  "node_modules",
);
const json = (file) => JSON.parse(fs.readFileSync(file, "utf8"));
const versions = json(path.join(ui, "package.json")).dependencies;
function available() {
  try {
    return (
      Object.entries(versions).every(
        ([name, v]) =>
          json(path.join(runtime, name, "package.json")).version === v,
      ) && fs.existsSync(path.join(runtime, "electron", "dist", "electron.exe"))
    );
  } catch {
    return false;
  }
}
if (process.argv[2] === "--check-runtime") process.exit(available() ? 0 : 1);
if (!available()) throw Error("Install the runtime with Install-Dev.cmd first");
if (!process.argv[2]) throw Error("Missing MoonLoader directory");
const target = fs.realpathSync(process.argv[2]);
for (const file of ["mimgui/init.lua", "socket/core.dll", "encoding.lua"]) {
  if (!fs.existsSync(path.join(target, "lib", file)))
    throw Error("Missing MoonLoader library " + file);
}
const dir = path.join(target, "modio_ui");
const entry = path.join(target, "modio_mirror.lua");
if (
  fs.existsSync(entry) &&
  !/Modio Mirror|Modio Manager Dev/.test(
    fs.readFileSync(entry, "utf8").slice(0, 450),
  )
)
  throw Error("modio_mirror.lua belongs to a different script");
fs.mkdirSync(dir, { recursive: true });
for (const f of [
  ...Object.keys(files),
  "game.cjs",
  "catalog.mjs",
  "bridge.lua",
  "Inter-LICENSE",
  "Tabler-LICENSE",
])
  fs.copyFileSync(path.join(ui, f), path.join(dir, f));
fs.copyFileSync(
  path.join(ui, "..", "manifest.json"),
  path.join(dir, "default.json"),
);
fs.copyFileSync(path.join(ui, "..", "modio_manager.lua"), entry);
console.log("Installed " + entry);
