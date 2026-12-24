// Offscreen HTML renderer. Only the MoonLoader client draws a visible window.
const { app, BrowserWindow, protocol } = require("electron");
const path = require("node:path"),
  fs = require("node:fs"),
  net = require("node:net");
const args = process.argv.slice(2);
const [port, key, width, height, slot, scriptFile] = args;
if (!/^\d+$/.test(port) || !/^\d+$/.test(slot) || !key) process.exit(1);
const profile = path.join(
  process.env.LOCALAPPDATA,
  "ModioMirror",
  "client-" + slot,
);
fs.mkdirSync(profile, { recursive: true });
app.setPath("userData", profile);
app.disableHardwareAcceleration();
app.commandLine.appendSwitch("force-device-scale-factor", "1");
process.env.MODIO_SCRIPT = scriptFile || "modio_manager.lua";
// Installed at moonloader/config/<manager>/ui. The catalogue scans moonloader.
process.env.MOONLOADER_DIR = path.resolve(__dirname, "../../..");
let win,
  ready = false,
  busy = false,
  pending;
const conn = net.connect(+port, "127.0.0.1", () => conn.write(key + "\n"));
conn.on("close", () => app.quit());
conn.on("error", () => app.quit());
conn.setNoDelay(true);
// A single shared BGRA patch, protected by the Lua consumer's acknowledgement.
// No encoded frames, filesystem writes or per-frame texture allocations.
const koffi = require(
  path.join(
    process.env.LOCALAPPDATA,
    "ModioMirror",
    "runtime",
    "node_modules",
    "koffi",
  ),
);
const kernel = koffi.load("kernel32.dll");
const create = kernel.func(
  "void *CreateFileMappingA(intptr_t, void *, uint32_t, uint32_t, uint32_t, const char *)",
);
const map = kernel.func(
  "void *MapViewOfFile(void *, uint32_t, uint32_t, uint32_t, size_t)",
);
const copy = koffi
  .load("msvcrt.dll")
  .func("void *memcpy(void *, const void *, size_t)");
const W = Number(width),
  H = Number(height),
  capacity = W * H * 4;
if (
  !Number.isInteger(W) ||
  !Number.isInteger(H) ||
  W < 1 ||
  W > 4096 ||
  H < 1 ||
  H > 4096
)
  throw Error("Invalid canvas");
const mapping = create(-1, null, 4, 0, capacity, "Local\\ModioFrame" + key);
const pixels = mapping && map(mapping, 2, 0, 0, capacity);
if (!pixels) throw Error("Cannot allocate shared frame");
let first = true,
  fadeNext = false;
const corners = [];
for (let i = 0; i < 16; i++)
  for (let j = 0; j < 16; j++) {
    const coverage = 16.5 - Math.hypot(15.5 - i, 15.5 - j);
    if (coverage < 1)
      for (const x of [i, W - i - 1])
        for (const y of [j, H - j - 1])
          corners.push([x, y, Math.round(255 * Math.max(0, coverage))]);
  }
function sendFrame(image, dirty) {
  const size = image.getSize();
  if (size.width !== W || size.height !== H) return;
  let { x, y, width: w, height: h } = dirty;
  if (
    first ||
    fadeNext ||
    w <= 0 ||
    h <= 0 ||
    x < 0 ||
    y < 0 ||
    x + w > W ||
    y + h > H
  ) {
    x = y = 0;
    w = W;
    h = H;
  }
  if (pending) {
    const p = pending.rect;
    const right = Math.max(x + w, p.x + p.width),
      bottom = Math.max(y + h, p.y + p.height);
    x = Math.min(x, p.x);
    y = Math.min(y, p.y);
    w = right - x;
    h = bottom - y;
  }
  const rect = { x, y, width: w, height: h };
  if (busy) {
    pending = { image, rect };
    return;
  }
  const raw = (w === W && h === H ? image : image.crop(rect)).toBitmap();
  if (raw.length !== w * h * 4) throw Error("Unexpected pixel format");
  // D3D uses straight alpha. Clip partial corner updates too.
  if ((x < 16 || x + w > W - 16) && (y < 16 || y + h > H - 16)) {
    for (const [cx, cy, alpha] of corners) {
      if (cx >= x && cx < x + w && cy >= y && cy < y + h)
        raw[4 * ((cy - y) * w + cx - x) + 3] = alpha;
    }
  }
  copy(pixels, raw, raw.length);
  first = false;
  busy = true;
  const header = [x, y, w, h].map((n) => String(n).padStart(4, "0")).join("");
  // The first digit of x is always zero for a full surface.
  conn.write(fadeNext ? "~" + header.slice(1) : header);
  fadeNext = false;
}
let response;
function action(body) {
  if (response) return Promise.resolve("busy");
  const raw = Buffer.from(JSON.stringify(body));
  if (raw.length > 16384) return Promise.resolve("invalid");
  return new Promise((resolve) => {
    response = resolve;
    conn.write(
      Buffer.concat([
        Buffer.from("!" + String(raw.length).padStart(15, "0")),
        raw,
      ]),
    );
  });
}
let buffer = "";
conn.on("data", (chunk) => {
  buffer += chunk.toString();
  let end;
  while ((end = buffer.indexOf("\n")) >= 0) {
    const [op, x, y, v] = buffer.slice(0, end).split(" ");
    buffer = buffer.slice(end + 1);
    if (op === "result") {
      response?.(x);
      response = null;
      continue;
    }
    if (op === "ack") {
      busy = false;
      if (pending) {
        const { image, rect } = pending;
        pending = null;
        sendFrame(image, rect);
      }
      continue;
    }
    if (!ready) continue;
    const wc = win.webContents;
    if (op === "char") wc.insertText(String.fromCodePoint(+x));
    else if (op === "key") {
      for (const type of ["keyDown", "keyUp"])
        wc.sendInputEvent({
          type,
          keyCode: x,
          modifiers: y ? ["control"] : [],
        });
    } else if (op === "mouseWheel")
      wc.sendInputEvent({
        type: op,
        x: +x,
        y: +y,
        deltaX: 0,
        deltaY: +v,
        canScroll: true,
      });
    else if (["mouseDown", "mouseUp", "mouseMove"].includes(op))
      wc.sendInputEvent({
        type: op,
        x: +x,
        y: +y,
        button: "left",
        clickCount: 1,
      });
  }
});
app
  .whenReady()
  .then(async () => {
    const { catalog, files, saveFavorites, saveConfirmation } = await import("./catalog.mjs");
    protocol.handle("https", async (req) => {
      const url = new URL(req.url),
        file = url.pathname.slice(1);
      if (
        url.host === "modio.local" &&
        file === "action" &&
        req.method === "POST" &&
        req.headers.get("content-type") === "application/json"
      ) {
        try {
          const body = await req.json();
          if (body.op === "overlay") {
            if (body.command === "fade") {
              pending = null;
              fadeNext = true;
              return new Response("ok");
            }
            // One-way state frame, independent of pending install/refresh requests.
            conn.write(
              body.command === "show" ? "@overlay:visible" : "@overlay:hidden ",
            );
            return new Response("ok");
          }
          if (body.op === "copy") {
            const cmd = body.command;
            if (
              typeof cmd !== "string" ||
              !/^\/[\w-]+(?: [\w-]+)*$/.test(cmd) ||
              !catalog().scripts.some((s) =>
                s.commandParts?.some((part) => part.command === cmd),
              )
            )
              return new Response("invalid");
            // The game owns the foreground window. Prefer its clipboard API.
            const result = await action({ op: "copy", command: cmd });
            if (result === "ok" || result === "invalid")
              return new Response(result);
            const { clipboard } = require("electron");
            for (const delay of [30, 80, 160]) {
              await new Promise((resolve) => setTimeout(resolve, delay));
              try {
                clipboard.writeText(cmd);
                if (clipboard.readText() === cmd) return new Response("ok");
              } catch {
                // Another application may briefly hold the Windows clipboard.
              }
            }
            return new Response("clipboard");
          }
          if (body.op === "confirmation") {
            saveConfirmation(body.scope, body.skip);
            return new Response("ok");
          }
          if (body.op === "favorites") {
            saveFavorites(body.ids);
            return new Response("ok");
          }
          return new Response(await action(body));
        } catch {
          return new Response("error");
        }
      }
      if (
        url.host !== "modio.local" ||
        !(file === "catalog" || Object.hasOwn(files, file))
      )
        return new Response(null, { status: 404 });
      const body =
        file === "catalog"
          ? JSON.stringify(catalog())
          : fs.readFileSync(path.join(__dirname, file));
      return new Response(body, {
        headers: {
          "Content-Type": files[file] || "application/json",
          "Cache-Control": "no-store",
          "Content-Security-Policy":
            "default-src 'self'; style-src 'self' 'unsafe-inline'; object-src 'none'; frame-ancestors 'none'",
        },
      });
    });
    win = new BrowserWindow({
      width: +width,
      height: +height,
      show: false,
      frame: false,
      useContentSize: true,
      webPreferences: {
        offscreen: true,
        backgroundThrottling: false,
        sandbox: true,
        nodeIntegration: false,
        contextIsolation: true,
        devTools: false,
      },
    });
    const wc = win.webContents;
    wc.setWindowOpenHandler(() => ({ action: "deny" }));
    wc.on("will-navigate", (e) => e.preventDefault());
    wc.setFrameRate(60);
    wc.on("paint", (_, rect, image) => {
      if (ready && !image.isEmpty()) sendFrame(image, rect);
    });
    const show = () => {
      if (ready) return;
      ready = true;
      wc.focus();
      wc.invalidate();
    };
    wc.on("page-title-updated", (_, title) => {
      if (title === "Modio Manager") show();
    });
    await win.loadURL("https://modio.local/index.html");
    setTimeout(show, 3500);
  })
  .catch((err) => {
    console.error(err);
    app.exit(1);
  });
