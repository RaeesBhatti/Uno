// Browser DOM host for `web:ui` startApp + small HTML-name helpers for `renderHtml`.
//
// §9.2: mutable model cell lives only here. TEA / event mapping lives in Ono
// (`ui.applyDomEvent` closed into `step`). This file is DOM I/O only:
//   - resolve root
//   - set `innerHTML` from `viewHtml(model)`
//   - attach click / input / submit listeners
//   - extract wire strings (kind, action, payload, value)
//   - call `step(model, kind, action, payload, value)` → Option<Model>
//   - focus restore after paint (host UX)

import { ctorTag, isSome } from "../../runtime/ono_runtime.mjs";

export function coerceNode(value) {
  if (typeof value === "string") return { tag: ctorTag("Text"), value };
  if (Array.isArray(value)) return { tag: ctorTag("Frag"), children: value };
  return value;
}

/**
 * @param {string} selector
 * @param {unknown} initial
 * @param {(model: unknown) => string} viewHtml
 * @param {(
 *   model: unknown,
 *   kind: string,
 *   action: string,
 *   payload: string,
 *   value: string,
 * ) => unknown} step
 *   Ono `Option<Model>` via runtime `Some` / `None` (Symbol tags).
 * @param {boolean} skipFirstPaint
 *   When true, keep existing SSR DOM until the first accepted event.
 */
export function startApp(selector, initial, viewHtml, step, skipFirstPaint) {
  if (typeof document === "undefined") {
    throw new Error("ui.startApp requires a browser document");
  }
  const root = document.querySelector(selector);
  if (!root) {
    throw new Error(`ui.startApp: no element matches ${JSON.stringify(selector)}`);
  }

  let model = initial;

  function paint() {
    const active = document.activeElement;
    const inRoot = active && root.contains(active);
    const focusAction =
      inRoot && active instanceof Element ? active.getAttribute("data-action") : null;
    const selStart =
      inRoot && active && "selectionStart" in active ? active.selectionStart : null;
    const selEnd =
      inRoot && active && "selectionEnd" in active ? active.selectionEnd : null;

    root.innerHTML = viewHtml(model);
    // After client paint, SSR marker is no longer accurate.
    root.removeAttribute("data-ono-ssr");

    if (focusAction) {
      const next = root.querySelector(`[data-action="${cssEscape(focusAction)}"]`);
      if (next instanceof HTMLElement) {
        next.focus();
        if (
          selStart != null &&
          selEnd != null &&
          "setSelectionRange" in next &&
          typeof next.setSelectionRange === "function"
        ) {
          try {
            next.setSelectionRange(selStart, selEnd);
          } catch {
            // Some input types reject selection ranges.
          }
        }
      }
    }
  }

  /**
   * @param {string} kind  "click" | "input" | "submit"
   * @param {string} action
   * @param {string} payload
   * @param {string} value
   */
  function dispatch(kind, action, payload, value) {
    const opt = step(model, kind, action, payload, value);
    if (!isSome(opt)) return;
    model = opt.value;
    paint();
  }

  root.addEventListener("click", (e) => {
    const t = e.target;
    if (!(t instanceof Element)) return;
    const el = t.closest("[data-action]");
    if (!el || !root.contains(el)) return;
    // Inputs/textareas fire `input`; leave clicks for buttons/rows/etc.
    if (el instanceof HTMLInputElement || el instanceof HTMLTextAreaElement) {
      return;
    }
    e.preventDefault();
    dispatch(
      "click",
      el.getAttribute("data-action") || "",
      el.getAttribute("data-payload") || "",
      "",
    );
  });

  root.addEventListener("input", (e) => {
    const t = e.target;
    if (!(t instanceof HTMLInputElement || t instanceof HTMLTextAreaElement)) return;
    const action = t.getAttribute("data-action");
    if (!action) return;
    dispatch("input", action, t.getAttribute("data-payload") || "", t.value);
  });

  root.addEventListener("submit", (e) => {
    e.preventDefault();
    const form = e.target;
    if (!(form instanceof HTMLFormElement)) return;
    const action = form.getAttribute("data-action") || "submit";
    const payload = form.getAttribute("data-payload") || "";
    const field =
      form.querySelector("input[data-action], textarea[data-action], input, textarea");
    const value =
      field instanceof HTMLInputElement || field instanceof HTMLTextAreaElement
        ? field.value
        : "";
    dispatch("submit", action, payload, value);
  });

  if (!skipFirstPaint) {
    paint();
  }
}

/** @param {string} value */
function cssEscape(value) {
  if (typeof CSS !== "undefined" && typeof CSS.escape === "function") {
    return CSS.escape(value);
  }
  // CSS.escape polyfill (minimal): escape non-ident chars.
  return String(value).replace(/[^a-zA-Z0-9_-]/g, (ch) => {
    const hex = ch.codePointAt(0).toString(16);
    return "\\" + hex + " ";
  });
}

/** Safe HTML tag name: letter then alnum / `:` / `_` / `-`. Panics if invalid. */
export function requireSafeTagName(of) {
  if (typeof of !== "string" || !/^[A-Za-z][A-Za-z0-9:_-]*$/.test(of)) {
    throw new Error("ui.renderHtml: invalid HTML tag name: " + String(of));
  }
  return null;
}

/** Safe HTML attribute name (incl. `data-*`, `aria-*`). Panics if invalid. */
export function requireSafeAttrName(of) {
  if (typeof of !== "string" || !/^[A-Za-z_:][-A-Za-z0-9_:.]*$/.test(of)) {
    throw new Error("ui.renderHtml: invalid HTML attribute name: " + String(of));
  }
  return null;
}

export function escapeHtml(of) {
  const s = of == null ? "" : String(of);
  // Fast path: nothing to escape.
  if (!/[&<>"']/.test(s)) return s;
  let out = "";
  for (let i = 0; i < s.length; i++) {
    const ch = s[i];
    switch (ch) {
      case "&":
        out += "&amp;";
        break;
      case "<":
        out += "&lt;";
        break;
      case ">":
        out += "&gt;";
        break;
      case '"':
        out += "&quot;";
        break;
      case "'":
        out += "&#39;";
        break;
      default:
        out += ch;
    }
  }
  return out;
}

/**
 * Raw-text element body escape: only break `</` so `</script` / `</style` cannot
 * close the element. Single-pass host kernel (same freeze-class as `escapeHtml`).
 * @param {string} of
 * @returns {string}
 */
export function escapeRawText(of) {
  const s = of == null ? "" : String(of);
  if (!s.includes("</")) return s;
  return s.replace(/<\//g, "<\\/");
}
