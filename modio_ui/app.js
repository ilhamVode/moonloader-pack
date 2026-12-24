const $ = (q) => document.querySelector(q),
  dialog = $("dialog"),
  search = $("[type=search]");
const dangerIcon =
  '<svg class="danger-icon" aria-hidden="true" viewBox="0 0 24 24"><path fill="url(#danger-red)" stroke="none" d="M9.85 3.65a2.5 2.5 0 0 1 4.3 0l9 15.1A2.5 2.5 0 0 1 21 22H3a2.5 2.5 0 0 1-2.15-3.25Z"/><path stroke="#380f20" stroke-width="2.4" d="M12 9v4.5m0 4v.1"/></svg>';
const icon = (name) =>
  name === "alert-triangle"
    ? dangerIcon
    : '<svg aria-hidden="true" class="' +
      (name === "search" || name === "settings" ? "icon-" : "") +
      name +
      '"><use href="icons.svg#' +
      name +
      '"/></svg>';
document
  .querySelectorAll("i")
  .forEach((i) => (i.outerHTML = icon(i.dataset.icon)));
const esc = (s) =>
  String(s ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
const colors = [
  "#935aff",
  "#3e9ffd",
  "#39d3b4",
  "#b88dfd",
  "#ffae45",
  "#fb7194",
];
const tabs = ["Каталог скриптов", "Установленные", "Обновления", "Избранное"];
const inGame = location.hostname === "modio.local";
const prefs = {
  fav: inGame
    ? []
    : JSON.parse(localStorage.getItem("modio-favorites") || "[]"),
};
async function save() {
  if (!inGame) {
    localStorage.setItem("modio-favorites", JSON.stringify(prefs.fav));
    return;
  }
  try {
    if ((await request("favorites")) !== "ok") throw Error();
  } catch {
    notify("Не удалось сохранить избранное.");
  }
}
let data,
  items = [],
  tab = 0,
  page = 1,
  selected,
  timer;
const fav = (s) => prefs.fav.includes(s.id);
const ver = (v) =>
  !v || v === "без версии" ? "Без версии" : String(v).replace(/^v?/i, "v");
const outdated = (s) =>
  s.installed &&
  s.status !== "broken" &&
  ver(s.version) !== "Без версии" &&
  s.local !== s.version;
const groups = [() => true, (s) => s.installed, outdated, fav];
const btn = (act, ico, title, css = "") =>
  '<button data-do="' +
  act +
  '" class="' +
  css +
  '" title="' +
  title +
  '" aria-label="' +
  title +
  '">' +
  icon(ico) +
  "</button>";
const emoji = (s) =>
  '<span class="emoji" style="--t:' + s.tint + '">' + esc(s.em) + "</span>";
const date = (d) => d?.split("-").reverse().join(".") || "—";
const motionOK = !matchMedia("(prefers-reduced-motion: reduce)").matches;
const easing = "cubic-bezier(.22,.72,.23,1)";
function tween(node, frames, duration = 220, delay = 0) {
  if (!motionOK) return;
  const effect = node.animate(frames, {
    duration,
    delay,
    easing,
    fill: "backwards",
  });
  return effect;
}
function enter(node, delay = 0) {
  // Start inside the list's top padding so the last row never extends its scroll range.
  const offset = node.parentElement?.id === "list" ? -4 : 5;
  tween(
    node,
    [
      { opacity: 0, transform: "translateY(" + offset + "px)" },
      { opacity: 1, transform: "translateY(0)" },
    ],
    240,
    delay,
  );
}
function fadeOut(node, parent, box, outer) {
  if (!motionOK || !box.width || !box.height) {
    node.remove();
    return;
  }
  const alpha = getComputedStyle(node).opacity;
  node.getAnimations().forEach((a) => a.cancel());
  node.classList.add("departing");
  node.inert = true;
  node.style.cssText +=
    ";position:absolute;pointer-events:none;margin:0;left:" +
    (box.left - outer.left - parent.clientLeft + parent.scrollLeft) +
    "px;top:" +
    (box.top - outer.top - parent.clientTop + parent.scrollTop) +
    "px;width:" +
    box.width +
    "px;height:" +
    box.height +
    "px";
  const animation = tween(node, [{ opacity: alpha }, { opacity: 0 }], 155);
  animation.onfinish = () => node.remove();
}
// Existing rows keep their focus and graphics. Only changed rows move.
function reconcile(list, markup) {
  if (list.lastHTML === markup) return;
  list.lastHTML = markup;
  const tmp = document.createElement("template");
  tmp.innerHTML = markup;
  const old = new Map();
  const bounds = list.getBoundingClientRect();
  for (const node of [...list.children]) {
    if (node.inert) {
      node.remove();
      continue;
    }
    old.set(node.dataset.id || "empty", {
      node,
      box: node.getBoundingClientRect(),
    });
  }
  const next = [...tmp.content.children].map((fresh) => {
    const key = fresh.dataset.id || "empty";
    const previous = old.get(key);
    const content = fresh.innerHTML;
    if (!previous) return { node: fresh };
    old.delete(key);
    const { node, box } = previous;
    node.className = fresh.className;
    if (node.innerHTML !== content) {
      if (key === "empty") {
        fadeOut(node, list, box, bounds);
        return { node: fresh };
      }
      node.replaceChildren(...fresh.childNodes);
    }
    return { node, box };
  });
  for (const { node, box } of old.values()) fadeOut(node, list, box, bounds);
  let cursor = list.firstElementChild;
  for (const { node } of next) {
    if (cursor !== node) list.insertBefore(node, cursor);
    cursor = node.nextElementSibling;
  }
  const positions = next.map(({ node }) => node.getBoundingClientRect());
  next.forEach(({ node, box }, i) => {
    if (!box) {
      enter(node, Math.min(i, 4) * 16);
      return;
    }
    const dy = box.top - positions[i].top;
    if (Math.abs(dy) > 1) {
      node
        .getAnimations()
        .filter(
          (a) =>
            a instanceof Animation &&
            a.effect?.getKeyframes().some((k) => k.transform),
        )
        .forEach((a) => a.cancel());
      tween(
        node,
        [
          { transform: "translateY(" + dy + "px)" },
          { transform: "translateY(0)" },
        ],
        285,
      );
    }
  });
}
function swap(panel, html) {
  if (panel.lastHTML === html) return;
  panel.lastHTML = html;
  const prev = panel.firstElementChild;
  for (const ghost of panel.querySelectorAll(":scope > .departing"))
    ghost.remove();
  if (prev && !prev.inert)
    fadeOut(
      prev,
      panel,
      prev.getBoundingClientRect(),
      panel.getBoundingClientRect(),
    );
  const next = document.createElement("div");
  next.className = "pane";
  next.innerHTML = html;
  panel.prepend(next);
  enter(next, prev ? 45 : 0);
}
function setText(node, text) {
  if (node.textContent === String(text)) return;
  node.textContent = text;
  tween(node, [{ opacity: 0.3 }, { opacity: 1 }], 200);
}
function setupNav() {
  const nav = $("nav");
  nav.innerHTML =
    tabs
      .map(
        (t, i) =>
          '<button title="' +
          t +
          '" data-tab="' +
          i +
          '">' +
          icon(["layout-grid", "circle-check", "refresh", "star"][i]) +
          "<span>" +
          (i ? t : "Каталог") +
          "</span>" +
          (i ? "<b></b>" : "") +
          "</button>",
      )
      .join("") +
    '<button data-do="news" title="Новости">' +
    icon("news") +
    "<span>Новости</span></button>";
  nav.addEventListener("pointermove", (e) => {
    const button = e.target.closest("button");
    if (!button) return;
    const rect = button.getBoundingClientRect();
    button.style.setProperty("--mx", e.clientX - rect.left + "px");
    button.style.setProperty("--my", e.clientY - rect.top + "px");
  });
}
setupNav();
function colored(text, color) {
  const safe = /^#[0-9a-f]{6}$/i.test(color) ? color : null;
  const formatted = esc(text).replace(
    /\{(#[a-f0-9]{6})\}([\s\S]*?)\{\/\}/gi,
    '<span style="color:$1">$2</span>',
  );
  return safe
    ? '<span style="color:' + safe + '">' + formatted + "</span>"
    : formatted;
}
function timeline(entries, isNews, current) {
  if (!entries?.length) return '<p class="muted">Записей пока нет.</p>';
  return (
    '<div class="timeline">' +
    entries
      .map((item, index) => {
        const heading = isNews ? esc(item.title) : esc(ver(item.version));
        const label =
          !isNews && current && item.version === current
            ? "Установлена"
            : index === 0
              ? isNews
                ? "Последняя новость"
                : "Последняя версия"
              : "";
        const body = isNews
          ? "<p>" +
            (item.parts?.map((p) => colored(p.text, p.color)).join("") ||
              colored(item.text)) +
            "</p>"
          : "<ul>" +
            (item.changes || [])
              .map((t) => "<li>" + colored(t) + "</li>")
              .join("") +
            "</ul>";
        return (
          '<section><div class="when"><time>' +
          esc(date(item.date)) +
          "</time>" +
          (label ? "<span>" + label + "</span>" : "") +
          "</div><h3>" +
          heading +
          "</h3>" +
          body +
          "</section>"
        );
      })
      .join("") +
    "</div>"
  );
}
function openJournal(type) {
  const per = type === "script";
  modal(
    per ? esc(selected.name) : "История менеджера",
    '<div class="journal-caption">' +
      icon("clock") +
      (per ? "История версий" : "Modio Manager · " + esc(ver(data.manager))) +
      '</div><div id="feed"><div class="pane">' +
      timeline(
        per ? selected.changelog : data.releases,
        false,
        per ? (selected.installed ? selected.local : null) : data.manager,
      ) +
      "</div></div>",
  );
}
function newsPage() {
  const page = $("#newsPage");
  const [lead, ...rest] = data.news;
  const content = (n) =>
    n.parts?.map((p) => colored(p.text, p.color)).join("") || colored(n.text);
  const html =
    '<div class="news-title"><h1>Новости</h1><button data-do="manager">' +
    icon("clock") +
    "История менеджера</button></div>" +
    (lead
      ? '<section class="feature"><div class="when"><span>Последняя новость</span><time>' +
        esc(date(lead.date)) +
        "</time></div><h2>" +
        esc(lead.title) +
        "</h2><p>" +
        content(lead) +
        "</p></section>"
      : "<p>Новостей пока нет.</p>") +
    '<div class="news-grid">' +
    rest
      .map(
        (n) =>
          '<section><div class="when">' +
          icon("calendar") +
          esc(date(n.date)) +
          "</div><h3>" +
          esc(n.title) +
          "</h3><p>" +
          content(n) +
          "</p></section>",
      )
      .join("") +
    "</div>";
  if (page.lastHTML !== html) {
    page.innerHTML = html;
    page.lastHTML = html;
  }
}
function riskItems() {
  return items.filter((s) => s.forbidden && s.installed);
}
let targets = [],
  working = false;
function riskCard(s) {
  return (
    '<div class="risk-card">' +
    emoji(s) +
    "<div><strong>" +
    esc(s.name) +
    "</strong><code>" +
    esc(s.file) +
    '</code><p class="warn">' +
    dangerIcon +
    esc(s.warning || "Использование может привести к блокировке аккаунта.") +
    "</p></div></div>"
  );
}
function risks() {
  targets = riskItems();
  modal(
    "Запрещённые скрипты",
    '<div class="risk-panel"><p>Скриптов в сборке с риском блокировки — ' +
      targets.length +
      '. Проверьте список перед удалением.</p><div class="risk-list">' +
      targets.map(riskCard).join("") +
      '</div><div class="confirm"><button data-do="close">Закрыть</button><button class="danger" data-do="confirm-purge">' +
      icon("trash") +
      "Удалить все</button></div></div>",
  );
}
const confirmationLabels = {
  install: "Установка скриптов",
  update: "Обновление скриптов",
  manager: "Обновление Modio",
};
let skipped = new Set();
async function remember(scope, skip) {
  if (inGame) {
    try {
      const r = await fetch("action", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ op: "confirmation", scope, skip }),
      });
      if (!r.ok || (await r.text()) !== "ok") throw Error();
    } catch {
      notify("Не удалось сохранить настройку подтверждения.");
      return false;
    }
  }
  if (skip) skipped.add(scope);
  else skipped.delete(scope);
  return true;
}
function confirmAction(op, chosen, label) {
  const item = chosen[0];
  let scope;
  if (op === "manager") scope = "manager";
  if (op === "install" && chosen.length === 1 && !item.forbidden && !item.warning) {
    if (!item.installed) scope = "install";
    else if (outdated(item)) scope = "update";
  }
  if (scope && skipped.has(scope)) return perform(op, chosen);
  const option = scope
    ? '<label class="remember"><input type="checkbox" data-skip="' +
      scope +
      '"><span>Больше не спрашивать<small>' +
      confirmationLabels[scope] +
      "</small></span></label>"
    : "";
  targets = chosen;
  const deleting = ["purge", "delete"].includes(op);
  const list = chosen.map((s) => "<li>" + esc(s.file) + "</li>").join("");
  modal(
    deleting
      ? op === "purge"
        ? "Удалить все запрещённые скрипты?"
        : "Удалить " + esc(chosen[0].name) + "?"
      : label + " " + esc(chosen[0]?.name || "Modio Manager") + "?",
    "<p>" +
      (deleting
        ? "MoonLoader выгрузит скрипты и удалит указанные файлы без возможности отмены. Настройки сохранятся."
        : op === "manager"
          ? "Файл менеджера будет заменён версией " +
            esc(ver(data.available)) +
            "."
          : "Скрипт будет загружен из репозитория и запущен в игре.") +
      "</p>" +
      (list ? '<ul class="files">' + list + "</ul>" : "") +
      (!deleting && chosen[0]?.forbidden
        ? '<p class="warn">' +
          dangerIcon +
          esc(chosen[0].warning || "Скрипт запрещён.") +
          "</p>"
        : "") +
      '<div class="confirm">' +
      option +
      '<button data-do="close">Отмена</button><button class="' +
      (deleting ? "danger" : "primary") +
      '" data-op="' +
      op +
      '">' +
      label +
      "</button></div>",
  );
}
async function request(op, chosen = [], command) {
  if (!inGame) return "preview";
  const r = await fetch("action", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      op,
      command,
      ids: op === "favorites" ? prefs.fav : undefined,
      targets: chosen.map(({ id, file, version, installed }) => ({
        id,
        file,
        version,
        installed,
      })),
    }),
  });
  return r.ok ? r.text() : "error";
}
const errors = {
  busy: "Менеджер занят. Подождите окончания проверки.",
  invalid: "Действие недоступно для этого файла.",
  offline: "Нет связи с GitHub. Открыт сохранённый каталог.",
  stale: "Каталог изменился. Проверьте список и повторите.",
  manager: "Сначала обновите Modio Manager.",
  preview: "Управление файлами доступно только в игре.",
  error: "Операция не завершена. Проверьте сообщение MoonLoader.",
};
function updateSummary() {
  if (data.available && data.manager !== data.available)
    return "Доступен Modio Manager " + ver(data.available);
  const count = items.filter(outdated).length;
  return count
    ? "Доступно обновлений скриптов — " + count
    : "Новых обновлений нет";
}
// Move the existing icon from its current screen position, even on a fast reply.
// Rotation lives on the child SVG so it cannot override the horizontal motion.
function syncButton(progress = "") {
  const button = $("[data-do=sync]");
  const mark = button.querySelector(".sync-mark");
  const label = button.querySelector(".sync-label");
  const available = !!(data?.available && data.manager !== data.available);
  const text =
    progress ||
    (available ? "Обновить до " + ver(data.available) : "Проверить обновления");
  if (label.textContent === text) return;
  const start = mark.getBoundingClientRect().left;
  const arrow = mark.querySelector(".refresh");
  if (motionOK && (progress || button.classList.contains("checking"))) {
    // Preserve the current rotation when the response interrupts the spin.
    const matrix = new DOMMatrixReadOnly(
      getComputedStyle(arrow).transform === "none"
        ? undefined
        : getComputedStyle(arrow).transform,
    );
    const angle = (Math.atan2(matrix.b, matrix.a) * 180) / Math.PI;
    arrow
      .getAnimations()
      .filter((a) => a.id === "sync-spin")
      .forEach((a) => a.cancel());
    const end = progress ? angle + 360 : angle > 0 ? 360 : 0;
    arrow.animate(
      [
        { transform: "rotate(" + angle + "deg)" },
        { transform: "rotate(" + end + "deg)" },
      ],
      progress
        ? { id: "sync-spin", duration: 950, iterations: Infinity }
        : {
            id: "sync-spin",
            duration: Math.max(180, (end - angle) * 1.5),
            easing: "ease-out",
          },
    );
  }
  mark.getAnimations().forEach((a) => a.cancel());
  button.classList.toggle("update-ready", available && !progress);
  button.classList.toggle("checking", !!progress);
  button.setAttribute("aria-busy", String(!!progress));
  button.setAttribute(
    "aria-label",
    !progress && available
      ? "Обновить менеджер до " + ver(data.available)
      : text,
  );
  label.textContent = text;
  const offset = start - mark.getBoundingClientRect().left;
  if (motionOK && Math.abs(offset) > 0.5) {
    tween(
      mark,
      [
        { transform: "translateX(" + offset + "px)" },
        { transform: "translateX(0)" },
      ],
      300,
    );
    label.getAnimations().forEach((a) => a.cancel());
    tween(
      label,
      [
        { opacity: 0, transform: "translateX(" + offset * 0.32 + "px)" },
        { opacity: 1, transform: "translateX(0)" },
      ],
      220,
      55,
    );
  }
}
async function perform(op, chosen = []) {
  if (working) return;
  if (dialog.open) await closeDialog();
  if (!inGame && op === "refresh") return sync(true);
  working = true;
  document.body.classList.add("working");
  const button = $("[data-do=sync]");
  button.disabled = true;
  let synced = false;
  if (op === "refresh" || op === "manager")
    syncButton(op === "manager" ? "Обновляю…" : "Проверяю…");
  try {
    const result = await request(op, chosen);
    synced = await sync();
    if (!synced) return;
    notify(
      result === "ok"
        ? {
            refresh: updateSummary(),
            delete: "Скрипт удалён",
            purge: "Запрещённые скрипты удалены",
            install: "Скрипт установлен",
            manager: "Менеджер обновлён",
          }[op]
        : errors[result] || errors.error,
    );
  } catch {
    notify(errors.error);
  } finally {
    if (!synced) syncButton();
    working = false;
    button.disabled = false;
    document.body.classList.remove("working");
  }
}
function normalizedStatus(status) {
  const value = String(status?.official ?? status).toLowerCase();
  if (["actual", "ok", "active", "0"].includes(value)) return "actual";
  if (["broken", "inactive"].includes(value)) return "broken";
  return value === "outdated" ? "outdated" : "unknown";
}
const brokenLast = (a, b) =>
  Number(a.status === "broken") - Number(b.status === "broken");
function defaultOrder(a, b) {
  const own = (s) => String(s.author).includes("ModioZodio");
  const priority = ["actual", "unknown", "outdated", "broken"];
  const x = (a.name || a.id).toLowerCase(),
    y = (b.name || b.id).toLowerCase();
  return (
    brokenLast(a, b) ||
    Number(own(b)) - Number(own(a)) ||
    priority.indexOf(a.status) - priority.indexOf(b.status) ||
    (x < y ? -1 : x > y ? 1 : 0)
  );
}
function guide(title, glyph, value, style) {
  if (!value?.length) return "";
  const lines = (
    Array.isArray(value)
      ? value
      : String(value).split(
          style === "steps" ? /\n+|(?<=[.!?])\s+(?=[А-ЯЁA-Z])/ : /\n+/,
        )
  )
    .map((v) => v.trim())
    .filter(Boolean);
  return (
    '<details class="guide ' +
    style +
    '"><summary>' +
    icon(glyph) +
    title +
    icon("chevron-down") +
    "</summary><ol>" +
    lines
      .map(
        (line) =>
          "<li><div>" +
          esc(line.replace(/^[-•] +/, "")).replace(
            /\/[a-zA-Z0-9_]+|\b[a-zA-Z]+(?:\.[a-zA-Z]+)+\b/g,
            "<code>$&</code>",
          ) +
          "</div></li>",
      )
      .join("") +
    "</ol></details>"
  );
}
function notify(t, command) {
  const el = $("#toast");
  clearTimeout(timer);
  el.getAnimations().forEach((a) => a.cancel());
  el.innerHTML =
    icon(command ? "circle-check" : "info-circle") +
    "<span>" +
    esc(t) +
    "</span>" +
    (command ? "<code>" + esc(command) + "</code>" : "");
  el.classList.toggle("success", !!command);
  el.hidden = false;
  const frames = [
    { opacity: 0, translate: "0 10px" },
    { opacity: 1, translate: "0 0" },
  ];
  if (motionOK) el.animate(frames, { duration: 205, easing: "ease-out" });
  timer = setTimeout(
    async () => {
      if (motionOK)
        try {
          await el.animate(frames.reverse(), {
            duration: 190,
            easing: "ease-in",
          }).finished;
        } catch {
          return;
        }
      el.hidden = true;
    },
    command ? 1750 : 3000,
  );
}
// Keep the entire surface mounted while the frame, content and backdrop fade.
const drawer = $("article");
const compact = matchMedia("(max-width: 1050px)");
let closing = null;
// Arm the texture swap before Chromium paints the next scene.
function armFade() {
  return request("overlay", [], "fade").catch(() => {});
}
let overlayVisible = false;
function reportOverlay() {
  const visible = dialog.open || drawer.classList.contains("open");
  if (!inGame || visible === overlayVisible) return;
  overlayVisible = visible;
  request("overlay", [], visible ? "show" : "hide").catch(() => {});
}
async function setDrawer(open) {
  if (!open && drawer.classList.contains("open") && inGame && motionOK)
    await armFade();
  drawer.classList.toggle("open", open && compact.matches);
  reportOverlay();
}
compact.addEventListener("change", () => setDrawer(false));
$(".drawer-shade").onpointerdown = (event) => {
  if (event.button === 0) {
    event.preventDefault();
    setDrawer(false);
  }
};
function closeDialog(replace = false) {
  if (closing) return closing;
  if (!dialog.open) return Promise.resolve();
  if (inGame && motionOK) {
    closing = armFade().then(() => {
      if (!replace) dialog.close();
      closing = null;
      reportOverlay();
    });
    return closing;
  }
  dialog.classList.add(replace ? "switching" : "closing");
  const effects = dialog.getAnimations().map((a) => a.finished);
  closing = Promise.allSettled(effects).then(() => {
    if (!replace) dialog.close();
    dialog.classList.remove("closing", "switching");
    closing = null;
    reportOverlay();
  });
  return closing;
}
dialog.oncancel = (event) => {
  event.preventDefault();
  closeDialog();
};
function outside(event) {
  if (event.target !== dialog) return false;
  const r = dialog.getBoundingClientRect();
  return (
    event.clientX < r.left ||
    event.clientX >= r.right ||
    event.clientY < r.top ||
    event.clientY >= r.bottom
  );
}
dialog.onpointerdown = (event) => {
  if (
    event.button !== 0 ||
    (!outside(event) && !event.target.closest('[data-do="close"]'))
  )
    return;
  event.preventDefault();
  closeDialog();
};
async function modal(title, body) {
  if (closing) return;
  if (dialog.open) await closeDialog(true);
  dialog.innerHTML =
    '<div class="heading"><h2>' +
    title +
    '</h2><div class="space"></div>' +
    btn("close", "x", "Закрыть") +
    "</div>" +
    body;
  dialog.scrollTop = 0;
  if (!dialog.open) dialog.showModal();
  else dialog.querySelector("button")?.focus({ preventScroll: true });
  reportOverlay();
}
async function sync(manual = false) {
  const b = $("[data-do=sync]");
  b.disabled = true;
  try {
    const r = await fetch("catalog");
    if (!r.ok) throw Error();
    data = await r.json();
    if (inGame) skipped = new Set(data.skipped || []);
    setText($(".build b"), ver(data.manager));
    if (inGame) prefs.fav = data.favorites || [];
    items = data.scripts
      .map((s, i) => ({
        ...s,
        status: normalizedStatus(s.status),
        em: typeof s.emoji === "string" && s.emoji.trim() ? s.emoji : "📦",
        cat:
          typeof s.category === "string" && s.category.trim()
            ? s.category.trim()
            : "Другое",
        short: s.summary || s.description.split(". ")[0] + ".",
        tint: colors[(s.order ?? i) % colors.length],
      }))
      .sort(defaultOrder);
    $(".sync").innerHTML =
      icon("circle-check") +
      "Последняя проверка в " +
      new Date().toLocaleTimeString("ru", {
        hour: "2-digit",
        minute: "2-digit",
      });
    syncButton();
    render();
    if (manual) notify("Локальные версии сверены с каталогом.");
    if (inGame) {
      await document.fonts.ready;
      document.title = "Modio Manager";
    }
    return true;
  } catch (err) {
    console.error(err);
    notify("Не удалось прочитать каталог. Повторите проверку.");
  } finally {
    b.disabled = false;
  }
}
function status(s) {
  if (s.status === "broken") return '<span class="bad">Неактуален</span>';
  if (s.installed && !outdated(s))
    return '<span class="ok">' + icon("circle-check") + "Установлен</span>";
  return (
    '<button class="primary' +
    (outdated(s) ? " update-ready" : "") +
    '" data-do="try">' +
    (outdated(s)
      ? icon("refresh") + "Обновить"
      : icon("download") + "Установить") +
    "</button>"
  );
}
function render() {
  const base = items.filter(
    (s) =>
      (!$("#safe").checked || !s.forbidden) &&
      (!$("#author").checked || s.author?.includes("ModioZodio")),
  );
  document.querySelectorAll("nav [data-tab]").forEach((button, i) => {
    button.classList.toggle("active", tab === i);
    button.setAttribute("aria-pressed", String(tab === i));
    if (i) {
      const count = base.filter(groups[i]).length;
      setText(button.querySelector("b"), count);
      button.classList.toggle("has-updates", i === 2 && count > 0);
    }
  });
  const news = tab === 4;
  document.body.classList.toggle("reading", news);
  $("#newsPage").hidden = !news;
  const newsBtn = $("nav [data-do=news]");
  newsBtn.classList.toggle("active", news);
  newsBtn.setAttribute("aria-pressed", String(news));
  if (news) {
    newsPage();
    return;
  }
  setText($("h1"), tabs[tab]);
  const risk = $("[data-do=risks]");
  const amount = riskItems().length;
  risk.hidden = !amount;
  setText(risk.querySelector("span"), "Запрещённых в сборке · " + amount);
  const q = search.value.trim().toLowerCase();
  const rows = base
    .filter(groups[tab])
    .filter((s) =>
      [s.name, s.author, s.description, s.file, s.cat, ...(s.commands || [])]
        .join(" ")
        .toLowerCase()
        .includes(q),
    );
  const sort = $("#sort").selectedIndex;
  if (sort)
    rows.sort((a, b) =>
      sort === 1
        ? a.name.localeCompare(b.name)
        : sort === 2
          ? String(b.updated_at).localeCompare(a.updated_at)
          : Number(b.installed) - Number(a.installed),
    );
  if (sort) rows.sort(brokenLast);
  setText($("#total"), rows.length);
  const n = 5,
    pages = Math.ceil(rows.length / n);
  page = Math.max(1, Math.min(page, pages));
  const start = (page - 1) * n,
    visible = rows.slice(start, start + n);
  selected = visible.find((s) => s.id === selected?.id) || visible[0];
  const listHTML =
    visible
      .map(
        (s) =>
          '<div class="row ' +
          (selected === s ? "chosen" : "") +
          '" data-id="' +
          esc(s.id) +
          '"><button data-do="select" class="summary">' +
          emoji(s) +
          '<span class="copy"><strong>' +
          esc(s.name) +
          (s.fresh ? " <em>Новый</em>" : "") +
          '</strong><span class="desc">' +
          esc(s.short) +
          '</span><span class="meta">' +
          icon("user") +
          esc(s.author) +
          "<span>" +
          esc(s.cat) +
          "</span><span>" +
          esc(ver(s.version)) +
          "</span>" +
          (s.forbidden ? icon("alert-triangle") : "") +
          "</span></span></button>" +
          status(s) +
          btn("fav", "star", "В избранное", "starBtn") +
          "</div>",
      )
      .join("") ||
    '<div class="empty">' +
      icon(tab === 3 ? "star" : "search") +
      "<h2>" +
      (q
        ? "Ничего не найдено"
        : [
            "Нет скриптов",
            "Нет установленных скриптов",
            "Нет доступных обновлений",
            "В избранном пока пусто",
          ][tab]) +
      '</h2><button data-do="reset">К каталогу</button></div>';
  reconcile($("#list"), listHTML);
  const footer = $("footer");
  if (footer.childElementCount === 0) {
    footer.innerHTML = "<span></span><div></div><span></span>";
  }
  const controls = footer.querySelector("div");
  if (controls.childElementCount !== pages + 2) {
    controls.innerHTML =
      btn("prev", "chevron-left", "Назад") +
      Array.from(
        { length: pages },
        (_, i) => `<button data-page="${i + 1}">${i + 1}</button>`,
      ).join("") +
      btn("next", "chevron-right", "Вперёд");
  }
  const range = rows.length ? start + 1 + "–" + (start + visible.length) : 0;
  setText(footer.firstElementChild, `Показано ${range} из ${rows.length}`);
  setText(footer.lastElementChild, `Страница ${page} из ${Math.max(pages, 1)}`);
  for (const button of controls.querySelectorAll("[data-page]")) {
    const active = Number(button.dataset.page) === page;
    button.classList.toggle("primary", active);
    button.setAttribute("aria-current", active ? "page" : "false");
  }
  $("[data-do=prev]").disabled = page === 1;
  $("[data-do=next]").disabled = page >= pages;
  detail();
  // Keep favorite state outside the HTML keys used by reconcile() and swap().
  for (const button of document.querySelectorAll('[data-do="fav"]')) {
    if (button.closest(".departing")) continue;
    const id = button.closest(".row")?.dataset.id ?? selected?.id;
    const active = prefs.fav.includes(id);
    if (button.getAttribute("aria-pressed") === String(active)) continue;
    const name = active ? "star-filled" : "star";
    button.title = active ? "Убрать из избранного" : "В избранное";
    button.setAttribute("aria-label", button.title);
    button.setAttribute("aria-pressed", String(active));
    button.querySelector("svg").setAttribute("class", name);
    button.querySelector("use").setAttribute("href", "icons.svg#" + name);
  }
}
function detail() {
  const s = selected,
    a = $("article");
  if (!s) {
    setDrawer(false);
    swap(
      a,
      '<div class="empty">' +
        icon("package") +
        "Выберите скрипт в каталоге</div>",
    );
    return;
  }
  const info = (i, k, v) =>
    "<div>" + icon(i) + k + "<b>" + esc(v) + "</b></div>";
  const content =
    '<div class="scroll"><div class="hero"><div class="script-icon">' +
    emoji(s) +
    "</div>" +
    btn("back", "x", "Закрыть", "back") +
    "<h2>" +
    esc(s.name) +
    "</h2><span>" +
    esc(s.cat) +
    "</span></div><section>" +
    (s.forbidden
      ? '<p class="warn">' +
        dangerIcon +
        esc(s.warning || "Скрипт помечен как запрещённый.") +
        "</p>"
      : "") +
    '<div class="info">' +
    info("user", "Автор", s.author) +
    info("tag", "В каталоге", ver(s.version)) +
    (s.installed
      ? info("cube", "На устройстве", s.local ? ver(s.local) : "Неизвестно")
      : "") +
    info("calendar", "Обновлено", date(s.updated_at)) +
    "</div>" +
    '<button class="history-link" data-do="script">' +
    icon("clock") +
    "История версий" +
    icon("chevron-right") +
    "</button>" +
    "<h3>" +
    icon("file-description") +
    "Описание</h3><p>" +
    esc(s.description) +
    "</p>" +
    (s.commandParts?.length
      ? "<h3>" +
        icon("terminal-2") +
        "Команды</h3>" +
        s.commandParts
          .map(
            ({ command, hint, note }) =>
              '<button data-do="copy" class="cmd" title="Скопировать ' +
              esc(command) +
              '"><span><code>' +
              esc(command) +
              "</code>" +
              (hint ? "<small>" + esc(hint) + "</small>" : "") +
              "</span>" +
              icon("copy") +
              "</button>" +
              (note ? '<p class="cmd-note">' + esc(note) + "</p>" : ""),
          )
          .join("")
      : "") +
    guide("Как использовать", "device-gamepad-2", s.usage, "steps") +
    guide("Возможности", "bolt", s.features, "features") +
    guide("Примечания", "info-circle", s.notes, "notes") +
    "</section></div>" +
    '<div class="actions">' +
    (s.status === "broken"
      ? status(s)
      : '<button data-do="try" class="primary' +
        (outdated(s) ? " update-ready" : "") +
        '">' +
        (s.installed
          ? icon("refresh") + (outdated(s) ? "Обновить" : "Переустановить")
          : icon("download") + "Установить") +
        "</button>") +
    (s.installed ? btn("remove", "trash", "Удалить", "danger") : "") +
    btn("fav", "star", "В избранное") +
    "</div>";
  swap(a, content);
}
function reset() {
  search.value = "";
  $("#sort").selectedIndex = 0;
  page = 1;
  $("#list").scrollTop = 0;
  render();
}
function settings() {
  modal(
    "Настройки",
    '<label>Только ModioZodio<input type="checkbox" data-filter="author" ' +
      ($("#author").checked ? "checked" : "") +
      '></label><label>Скрыть запрещённые<input type="checkbox" data-filter="safe" ' +
      ($("#safe").checked ? "checked" : "") +
      '></label><h3 class="confirm-title">Запрашивать подтверждение</h3>' +
      Object.entries(confirmationLabels)
        .map(([key, title]) =>
          '<label>' + title + '<input type="checkbox" data-ask="' + key + '"' +
          (skipped.has(key) ? "" : " checked") + "></label>")
        .join("") +
      '<button class="settings-history" data-do="manager">' +
      icon("clock") +
      "История менеджера</button>",
  );
}
document.onclick = async (e) => {
  if (closing) return;
  const b = e.target.closest("button");
  if (b?.hasAttribute("data-choice")) return;
  if (!b) return;
  if (b.dataset.op) {
    const check = dialog.querySelector("[data-skip]:checked");
    const chosen = targets;
    if (check) {
      b.disabled = true;
      await remember(check.dataset.skip, true);
    }
    return perform(b.dataset.op, chosen);
  }
  const row = b.closest(".row"),
    d = b.dataset;
  if (row && d.do !== "fav")
    selected = items.find((s) => s.id === row.dataset.id);
  const s =
    row && d.do === "fav"
      ? items.find((item) => item.id === row.dataset.id)
      : selected;
  if (d.tab) {
    if (+d.tab === tab) return;
    tab = +d.tab;
    return reset();
  }
  if (d.page) page = +d.page;
  switch (d.do) {
    case "sync":
      if (data?.available && data.manager !== data.available)
        return confirmAction("manager", [], "Обновить");
      return perform("refresh");
    case "settings":
      return settings();
    case "close":
      return closeDialog();
    case "back":
      return setDrawer(false);
    case "reset":
      tab = 0;
      $("#author").checked = false;
      $("#safe").checked = true;
      return reset();
    case "prev":
      page--;
      break;
    case "next":
      page++;
      break;
    case "select":
      setDrawer(true);
      if (inGame && s.fresh)
        request("seen", [s])
          .then((result) => {
            if (result === "ok") {
              s.fresh = false;
              render();
            }
          })
          .catch(() => {});
      break;
    case "fav":
      prefs.fav = fav(s)
        ? prefs.fav.filter((x) => x !== s.id)
        : [...prefs.fav, s.id];
      save();
      break;
    case "news":
      if (tab !== 4) {
        tab = 4;
        render();
        enter($("#newsPage"));
      }
      return;
    case "script":
    case "manager":
      return openJournal(d.do);
    case "risks":
      return risks();
    case "confirm-purge":
      return confirmAction("purge", targets, "Удалить все");
    case "copy": {
      const command = b.querySelector("code").textContent;
      try {
        if (inGame) {
          if ((await request("copy", [], command)) !== "ok") throw Error();
        } else await navigator.clipboard.writeText(command);
      } catch {
        notify("Буфер обмена недоступен. Команда — " + command);
        return;
      }
      notify("Команда скопирована", command);
      if (b.isConnected) {
        b.classList.add("copied");
        b.querySelector("svg").outerHTML = icon("check");
        clearTimeout(b.resetTimer);
        b.resetTimer = setTimeout(() => {
          b.classList.remove("copied");
          if (b.isConnected) b.querySelector("svg").outerHTML = icon("copy");
        }, 1900);
      }
      return;
    }
    case "try":
      if (data.available && data.manager !== data.available)
        return notify(errors.manager);
    // fall through to the shared file confirmation
    case "remove":
      render();
      return confirmAction(
        d.do === "remove" ? "delete" : "install",
        [s],
        d.do === "remove" ? "Удалить" : b.textContent,
      );
  }
  if (d.page || ["prev", "next"].includes(d.do)) $("#list").scrollTop = 0;
  render();
};
document.onchange = async (e) => {
  const t = e.target;
  if (t.dataset.skip) return;
  if (t.dataset.ask) {
    t.disabled = true;
    if (!(await remember(t.dataset.ask, !t.checked))) t.checked = !t.checked;
    t.disabled = false;
    return;
  }
  if (t === search) return;
  if (t.dataset.filter) $("#" + t.dataset.filter).checked = t.checked;
  page = 1;
  $("#list").scrollTop = 0;
  render();
};
search.oninput = () => {
  page = 1;
  $("#list").scrollTop = 0;
  render();
};
document.onkeydown = (e) => {
  if (e.key === "Escape") {
    e.preventDefault();
    if (dialog.open) closeDialog();
    else setDrawer(false);
    return;
  }
  if (dialog.open) return;
  if (tab === 4) return;
  if ((e.ctrlKey || e.metaKey) && e.code === "KeyF") {
    e.preventDefault();
    setDrawer(false);
    search.focus();
    search.select();
  }
};
sync();
// Native dropdown windows are outside the game texture. Use an HTML dialog instead.
if (location.hostname === "modio.local") {
  document.addEventListener(
    "mousedown",
    (event) => {
      const select = event.target.closest("select");
      if (!select) return;
      event.preventDefault();
      modal(
        select.getAttribute("aria-label") || "На странице",
        Array.from(
          select.options,
          (option, index) =>
            '<button style="width:100%;margin-top:8px" data-choice="' +
            index +
            '" class="' +
            (option.selected ? "primary" : "") +
            '">' +
            esc(option.text) +
            "</button>",
        ).join(""),
      );
      dialog.querySelectorAll("[data-choice]").forEach((button) => {
        button.onclick = async () => {
          if (closing) return;
          await closeDialog();
          select.selectedIndex = Number(button.dataset.choice);
          select.dispatchEvent(new Event("change", { bubbles: true }));
        };
      });
    },
    true,
  );
  document.body.classList.add("in-game");
  document.addEventListener("dragstart", (e) => e.preventDefault());
  document.addEventListener("contextmenu", (e) => e.preventDefault());
}
