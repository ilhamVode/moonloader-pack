import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
const root = fileURLToPath(new URL(".", import.meta.url));
import { catalog, files } from "./catalog.mjs";
const host = "127.0.0.1:4187";
const server = http.createServer((req, res) => {
  res.setHeader("Cache-Control", "no-store");
  res.setHeader(
    "Content-Security-Policy",
    "default-src 'self'; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'; object-src 'none'",
  );
  const key = req.url === "/" ? "index.html" : req.url.slice(1);
  if (
    req.headers.host !== host ||
    req.method !== "GET" ||
    !(Object.hasOwn(files, key) || key === "catalog")
  ) {
    res.writeHead(404).end();
    return;
  }
  try {
    const body =
      key === "catalog"
        ? JSON.stringify(catalog())
        : fs.readFileSync(path.join(root, key));
    res
      .writeHead(200, { "Content-Type": files[key] || "application/json" })
      .end(body);
  } catch (e) {
    console.error(e.message);
    res.writeHead(503).end();
  }
});
server.listen(4187, "127.0.0.1", () =>
  console.log("Modio Manager   http://" + host + "/"),
);
