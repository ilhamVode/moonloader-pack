import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

// Fixed subcommands belong to the command. Optional placeholders stay in the hint.
function parseCommand(line) {
  const head = line.split(/\s+[-—–]\s+/, 1)[0];
  const command = head.split(/\s+(?=\[|<)/, 1)[0];
  const note = line.slice(head.length).trim().replace(/^[-—–]\s+/, "");
  return { command, hint: head.slice(command.length), note };
}

const root = fileURLToPath(new URL(".", import.meta.url));
const ml = process.env.MOONLOADER_DIR || path.dirname(root);
const managerFile =
  process.env.MODIO_SCRIPT === "modio_mirror.lua"
    ? "modio_mirror.lua"
    : "modio_manager.lua";
const config = path.join(
  ml,
  "config",
  managerFile === "modio_mirror.lua" ? "modio_manager_dev" : "modio_manager",
);
const favFile = path.join(config, "favorites.json");
const skipFile = path.join(config, "confirmations.json");
const scopes = ["install", "update", "manager"];
function skipped() {
  try {
    const list = json(skipFile);
    if (Array.isArray(list)) return scopes.filter((key) => list.includes(key));
  } catch {}
  return [];
}
function saveConfirmation(key, skip) {
  if (!scopes.includes(key) || typeof skip !== "boolean") throw Error("Invalid scope");
  const next = new Set(skipped());
  if (skip) next.add(key);
  else next.delete(key);
  fs.mkdirSync(config, { recursive: true });
  const tmp = skipFile + "." + process.pid + ".tmp";
  fs.writeFileSync(tmp, JSON.stringify([...next]), "utf8");
  fs.renameSync(tmp, skipFile);
}
function favorites() {
  try {
    const list = json(favFile);
    return Array.isArray(list) ? list : [];
  } catch {
    return [];
  }
}
function saveFavorites(ids) {
  if (
    !Array.isArray(ids) ||
    ids.length > 5000 ||
    !ids.every((id) => typeof id === "string" && id.length < 128)
  )
    throw Error("Invalid favorites");
  fs.mkdirSync(config, { recursive: true });
  const tmp = favFile + "." + process.pid + ".tmp";
  fs.writeFileSync(tmp, JSON.stringify([...new Set(ids)]), "utf8");
  fs.renameSync(tmp, favFile);
}
const json = (file) =>
  JSON.parse(fs.readFileSync(file, "utf8").replace(/^\uFEFF/, ""));
function version(file) {
  const fd = fs.openSync(file, "r");
  try {
    const buffer = Buffer.alloc(8192);
    const src = buffer.subarray(0, fs.readSync(fd, buffer)).toString();
    const variable = src.match(/script_version\s*\(\s*(\w+)\s*\)/)?.[1];
    return (
      src.match(/script_version\s*\(\s*['"]([^'"]+)/)?.[1] ||
      (variable &&
        src.match(new RegExp(variable + "\\s*=\\s*['\"]([^'\"]+)"))?.[1]) ||
      src.match(/SCRIPT_VERSION\s*=\s*['"]([^'"]+)/)?.[1] ||
      src.match(/SCRIPT_META\s*=\s*\{[^}]*?VERSION\s*=\s*['"]([^'"]+)/)?.[1] ||
      ""
    );
  } finally {
    fs.closeSync(fd);
  }
}
function catalog() {
  const live = fs.existsSync(path.join(ml, managerFile));
  const cache = path.join(config, "manifest_cache.json");
  const bundled = path.join(root, "default.json");
  const cached = !!process.env.MOONLOADER_DIR && live && fs.existsSync(cache);
  let data;
  if (cached) {
    try {
      data = json(cache);
      if (
        String(data.manager?.version).localeCompare(
          version(path.join(ml, managerFile)),
          "en",
          { numeric: true },
        ) < 0
      )
        data = null;
    } catch {}
  }
  if (!Array.isArray(data?.scripts))
    data = json(
      fs.existsSync(bundled) ? bundled : path.join(root, "..", "manifest.json"),
    );
  let seen = {};
  if (live) {
    try {
      seen = json(path.join(config, "seen_scripts.json")) || {};
    } catch {}
  }
  const scripts = data.scripts
    .filter((s) => !s.hidden)
    .map(
      ({
        id,
        name,
        description,
        emoji,
        order,
        summary,
        category,
        author,
        commands,
        changelog,
        warning,
        features,
        usage,
        notes,
        updated_at,
        status,
        forbidden,
        file,
        version: v,
      }) => {
        const safe = /^[\w .()-]+\.luac?$/i.test(file);
        const target = safe && path.join(ml, file);
        const installed = !!(
          live &&
          target &&
          fs.existsSync(target) &&
          fs.lstatSync(target).isFile()
        );
        return {
          id,
          name,
          description,
          emoji,
          order,
          summary,
          category,
          author,
          commands,
          commandParts: commands?.map(parseCommand),
          changelog,
          warning,
          features,
          usage,
          notes,
          updated_at,
          status,
          forbidden,
          file,
          version: v,
          installed,
          local: installed ? version(target) : "",
          fresh: live && !seen[id],
        };
      },
    );
  return {
    scripts,
    favorites: favorites(),
    skipped: skipped(),
    live,
    cached,
    news: data.news || [],
    releases: data.manager?.changelog || [],
    available: data.manager?.version,
    manager: version(
      live
        ? path.join(ml, managerFile)
        : path.join(root, "..", "modio_manager.lua"),
    ),
  };
}
const files = {
  "index.html": "text/html",
  "app.js": "text/javascript",
  "style.css": "text/css",
  "icons.svg": "image/svg+xml",
  "wave.webp": "image/webp",
  "latin.woff2": "font/woff2",
  "cyrillic.woff2": "font/woff2",
};
export { catalog, files, saveFavorites, saveConfirmation };
