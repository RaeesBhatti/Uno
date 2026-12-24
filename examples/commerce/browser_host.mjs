// DOM host for the commerce browser program. It owns exactly what Uno cannot:
// the mutable model cell, DOM listeners, element writes, history, cookies,
// layout measurement and transitions. Every decision (what to render, which
// URL to produce, how the cart changes) is made by `client.uno`; this file
// only delivers events as strings and applies the requested effects.
import { Some, None, isErr } from "#uno-runtime";

let model = null;
let dispatch = null;

/** Store the initial model and route DOM events to `handle(model, kind, a, b, c)`. */
export function install(initial, handle) {
  model = initial;
  dispatch = (kind, a, b, c) => {
    model = handle(model, kind, a, b, c);
  };
  document.addEventListener("click", onClick);
  document.addEventListener("submit", onSubmit);
  window.addEventListener("popstate", () => dispatch("popstate", currentUrl(), "", ""));
  window.addEventListener("resize", () => dispatch("resize", String(window.innerWidth), "", ""));
  document.addEventListener("keydown", (event) => {
    if (event.key === "Escape") dispatch("escape", "", "", "");
  });
}

/** The current model (for continuations after `await`). */
export function current() {
  return model;
}

/** Replace the model (for continuations after `await`). */
export function commit(next) {
  model = next;
}

// Controls are buttons and the dropdown label carrying `data-uno`. Links are
// delivered with the control they belong to (cart line link) and the open
// dropdown they sit in, so Uno can close overlays before navigating.
function onClick(event) {
  if (event.defaultPrevented || event.button !== 0) return;
  const target = event.target instanceof Element ? event.target : null;
  const dropdown = target?.closest("[data-uno^='dropdown-']")?.getAttribute("data-uno") ?? "";
  const anchor = target?.closest("a[href]") ?? null;
  if (anchor) {
    const plain = !event.metaKey && !event.ctrlKey && !event.shiftKey && !event.altKey && !anchor.target && !anchor.hasAttribute("download");
    if (anchor.origin === window.location.origin && plain) {
      event.preventDefault();
      dispatch("link", anchor.pathname + anchor.search, anchor.getAttribute("data-uno") ?? "", dropdown);
    }
    return;
  }
  const control = target?.closest("button[data-uno], [data-uno=toggle-dropdown], [data-uno=backdrop]") ?? null;
  if (control instanceof HTMLButtonElement) {
    event.preventDefault();
    if (control.disabled) return;
  }
  dispatch("click", control?.getAttribute("data-uno") ?? "", control?.getAttribute("value") ?? "", control?.getAttribute("data-name") ?? dropdown);
}

function onSubmit(event) {
  const form = event.target;
  if (!(form instanceof HTMLFormElement)) return;
  event.preventDefault();
  if (form.getAttribute("data-uno") === "search") {
    const input = form.querySelector("input[name=q]");
    const place = form.closest("[data-uno^='dialog-']") ? "dialog" : "page";
    dispatch("search", input ? input.value : "", place, "");
  }
}

function currentUrl() {
  return window.location.pathname + window.location.search;
}

/** `location.pathname + location.search`. */
export function location() {
  return currentUrl();
}

export function pushUrl(url) {
  window.history.pushState(null, "", url);
}

export function replaceUrl(url) {
  window.history.replaceState(null, "", url);
}

export function scrollToTop() {
  window.scrollTo(0, 0);
}

export function viewportWidth() {
  return window.innerWidth;
}

export function viewportHeight() {
  return window.innerHeight;
}

/** The value of a cookie visible to scripts. */
export function cookie(name) {
  for (const part of document.cookie.split(/; */)) {
    const at = part.indexOf("=");
    if (at > 0 && part.slice(0, at) === name) return Some(part.slice(at + 1));
  }
  return None;
}

export function setCookie(text) {
  document.cookie = text;
}

/** `a.localeCompare(b)` in the browser's locale (Intl collation). */
export function localeCompare(left, right) {
  return Math.sign(left.localeCompare(right));
}

// Patch `target` to match `source` in place, reusing elements whose tag
// matches at the same position (React reconciles the same way for these
// keyless regions), so hover, focus and loaded images survive re-renders.
function morph(target, source) {
  if (target.nodeType !== source.nodeType || target.nodeName !== source.nodeName) {
    target.replaceWith(source.cloneNode(true));
    return;
  }
  if (target.nodeType === Node.TEXT_NODE || target.nodeType === Node.COMMENT_NODE) {
    if (target.nodeValue !== source.nodeValue) target.nodeValue = source.nodeValue;
    return;
  }
  for (const { name } of [...target.attributes]) if (!source.hasAttribute(name)) target.removeAttribute(name);
  for (const { name, value } of [...source.attributes]) if (target.getAttribute(name) !== value) target.setAttribute(name, value);
  morphChildren(target, [...source.childNodes]);
}

function morphChildren(target, sources) {
  const current = [...target.childNodes];
  sources.forEach((source, index) => {
    if (index < current.length) morph(current[index], source);
    else target.appendChild(source.cloneNode(true));
  });
  for (const extra of current.slice(sources.length)) extra.remove();
}

function parseFragment(html) {
  const template = document.createElement("template");
  template.innerHTML = html;
  return template.content;
}

/** Make the children of every element matching the selector equal `html`. */
export function setInner(selector, html) {
  const fragment = parseFragment(html);
  for (const element of document.querySelectorAll(selector)) morphChildren(element, [...fragment.childNodes]);
}

/** Make every element matching the selector equal `html` (one element). */
export function setOuter(selector, html) {
  const replacement = parseFragment(html).firstElementChild;
  for (const element of document.querySelectorAll(selector)) morph(element, replacement);
}

/** Replace the page content of <main>, keeping the toaster region. */
export function setMain(html) {
  const main = document.querySelector("body > main");
  const toaster = main.querySelector("[data-uno=toaster]");
  main.innerHTML = html;
  if (toaster) main.appendChild(toaster);
}

// Headless UI Transition: base classes stay, `enter`/`leave` classes apply
// during the transition, `from` classes for the first frame, `to` after.
function transition(element, kind, phases, done) {
  if (!element) {
    done();
    return;
  }
  const [active, from, to] = phases.map((value) => value.split(" ").filter(Boolean));
  element.classList.add(...active, ...from);
  element.getBoundingClientRect();
  requestAnimationFrame(() => {
    element.classList.remove(...from);
    element.classList.add(...to);
    let finished = false;
    const finish = () => {
      if (finished) return;
      finished = true;
      element.classList.remove(...active, ...to);
      done();
    };
    element.addEventListener("transitionend", finish, { once: true });
    setTimeout(finish, kind === "enter" ? 320 : 220);
  });
}

const scrollLock = { count: 0 };
// Headless UI returns focus to the element that was focused when a dialog
// opened.
const openers = new Map();

/**
 * Mount a dialog portal (rendered by Uno) at the end of <body>, lock page
 * scrolling like Headless UI and run the enter transitions. `backdrop` and
 * `panel` are "active|from|to" class triples.
 */
export function openDialog(name, html, backdrop, panel) {
  const existing = document.querySelector(`[data-uno='dialog-${name}']`);
  if (existing) existing.remove();
  openers.set(name, document.activeElement);
  const holder = document.createElement("div");
  holder.innerHTML = html;
  const root = holder.firstElementChild;
  document.body.appendChild(root);
  if (scrollLock.count++ === 0) {
    const width = window.innerWidth - document.documentElement.clientWidth;
    document.documentElement.style.overflow = "hidden";
    document.documentElement.style.paddingRight = `${width}px`;
  }
  transition(root.querySelector("[data-uno=backdrop]"), "enter", backdrop.split("|"), () => {});
  transition(root.querySelector("[data-uno=panel]"), "enter", panel.split("|"), () => {});
  root.querySelector("[data-uno=panel]")?.focus?.({ preventScroll: true });
}

/** Replace a mounted dialog's panel content. */
export function updateDialog(name, html) {
  const panel = document.querySelector(`[data-uno='dialog-${name}'] [data-uno=panel]`);
  if (panel) morphChildren(panel, [...parseFragment(html).childNodes]);
}

/** Run the leave transitions, then unmount and release the scroll lock. */
export function closeDialog(name, backdrop, panel) {
  const root = document.querySelector(`[data-uno='dialog-${name}']`);
  if (!root) return;
  root.setAttribute("data-uno", `closing-${name}`);
  const opener = openers.get(name);
  openers.delete(name);
  if (opener instanceof HTMLElement && opener.isConnected) opener.focus({ preventScroll: true });
  let remaining = 2;
  const done = () => {
    if (--remaining > 0) return;
    root.remove();
    if (--scrollLock.count === 0) {
      document.documentElement.style.overflow = "";
      document.documentElement.style.paddingRight = "";
    }
  };
  transition(root.querySelector("[data-uno=backdrop]"), "leave", backdrop.split("|"), done);
  transition(root.querySelector("[data-uno=panel]"), "leave", panel.split("|"), done);
}

/**
 * Sonner: mount the toast list in the toaster region, then measure the
 * toast's height into the CSS variables Sonner sets and mark it mounted.
 */
export function showToast(html) {
  const region = document.querySelector("[data-uno=toaster]");
  if (!region) return;
  region.innerHTML = html;
  const list = region.querySelector("ol");
  const toast = region.querySelector("li");
  const height = toast.getBoundingClientRect().height;
  list.style.setProperty("--front-toast-height", `${height}px`);
  toast.style.setProperty("--initial-height", `${height}px`);
  requestAnimationFrame(() => toast.setAttribute("data-mounted", "true"));
}

/** Sonner's dismissal: the exit animation, then the toast is removed. */
export function hideToast() {
  const region = document.querySelector("[data-uno=toaster]");
  const toast = region?.querySelector("li");
  if (!toast) return;
  toast.setAttribute("data-removed", "true");
  setTimeout(() => {
    region.innerHTML = "";
  }, 400);
}

/** The text of a state script (`uno-page` or `uno-cart`). */
export function stateText(id) {
  const element = document.getElementById(id);
  return element ? Some(element.textContent ?? "") : None;
}

/**
 * Swap in a fetched document: title and metadata, navbar, main content and
 * boot state, keeping overlays (cart, toast) mounted.
 */
export function swapDocument(html) {
  const next = new DOMParser().parseFromString(html, "text/html");
  const keep = (element) => element.matches("meta[charset], meta[name=viewport], style, link[rel=icon], link[as=font], script[type=module]");
  for (const element of [...document.head.children]) if (!keep(element)) element.remove();
  for (const element of [...next.head.children]) {
    if (!keep(element)) document.head.appendChild(document.importNode(element, true));
  }
  // The navbar is part of the root layout and stays mounted; only the
  // search inputs follow the new `q` (upstream keys them by it).
  const nextQuery = next.querySelector("body > nav form[data-uno=search] input[name=q]")?.getAttribute("value") ?? "";
  for (const input of document.querySelectorAll("form[data-uno=search] input[name=q]")) {
    input.setAttribute("value", nextQuery);
    input.value = nextQuery;
  }
  const main = document.querySelector("body > main");
  const nextMain = next.querySelector("body > main");
  const toaster = main.querySelector("[data-uno=toaster]");
  main.replaceChildren(...[...nextMain.childNodes].filter((node) => !(node instanceof Element && node.matches("[data-uno=toaster]"))).map((node) => document.importNode(node, true)));
  if (toaster) main.appendChild(toaster);
  for (const id of ["uno-page", "uno-cart"]) {
    const state = document.getElementById(id);
    const nextState = next.getElementById(id);
    if (state && nextState) state.textContent = nextState.textContent;
  }
}

/** Remove focus from the focused element (form submission). */
export function blurActive() {
  if (document.activeElement instanceof HTMLElement) document.activeElement.blur();
}

/** Report a host-visible failure without throwing into Uno. */
/** Let `task` finish on its own and hand an `Err` to `failed`. */
export function background(task, failed) {
  task.then((result) => {
    if (isErr(result)) failed(result.value);
  }).catch((error) => {
    console.error("[commerce] background task rejected", error);
  });
}

export function report(message) {
  console.error(message);
}
