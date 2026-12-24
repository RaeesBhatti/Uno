// DOM I/O for the optional UI package. Uno constructors validate HTML names.
//
// §9.2: mutable model cell lives only here. TEA / event mapping lives in Uno
// (`ui.applyDomEvent` closed into `step`). This file is DOM I/O only:
//   - resolve root
//   - set `innerHTML` from `viewHtml(model)`
//   - attach click / input / submit listeners
//   - extract wire strings (kind, action, payload, value)
//   - call `step(model, kind, action, payload, value)` → Option<Model>
//   - focus restore after paint (host UX)

import { ctorArg, isCtor, isOk, isSome, nullaryCtor } from "#uno-runtime";

const Held = nullaryCtor("Held");
const Released = nullaryCtor("Released");

function keyState(held) {
  return held ? Held : Released;
}

/**
 * @param {string} selector
 * @param {unknown} initial
 * @param {(model: unknown) => unknown} viewHtml
 *   Uno `Result<String, HtmlError>`; a malformed view throws before the DOM changes.
 * @param {(
 *   model: unknown,
 *   kind: string,
 *   action: string,
 *   payload: string,
 *   value: string,
 * ) => unknown} step
 *   Uno `Option<Model>` via runtime `Some` / `None` (Symbol tags).
 * @param {unknown} mount
 *   With `ResumeExisting`, keep existing SSR DOM until the first accepted event.
 */
export function startApp(selector, initial, viewHtml, step, mount) {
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

    const rendered = viewHtml(model);
    if (!isOk(rendered)) throw new Error("ui.startApp: " + ctorArg(rendered, 0).message);
    root.innerHTML = ctorArg(rendered, 0);
    // After client paint, SSR marker is no longer accurate.
    root.removeAttribute("data-uno-ssr");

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
 * @param {boolean} control
 * @param {boolean} alt
 * @param {boolean} shift
 * @param {boolean} meta
   */
  function dispatch(kind, action, payload, value, control, alt, shift, meta) {
    const opt = step(model, kind, action, payload, value, keyState(control), keyState(alt), keyState(shift), keyState(meta));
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
    if (
      el instanceof HTMLTextAreaElement ||
      (el instanceof HTMLInputElement && el.type !== "checkbox" && el.type !== "radio")
    ) {
      return;
    }
    if (!(el instanceof HTMLInputElement && (el.type === "checkbox" || el.type === "radio"))) {
      e.preventDefault();
    }
    dispatch(
      "click",
      el.getAttribute("data-action") || "",
      el.getAttribute("data-payload") || "",
      "",
      false,
      false,
      false,
      false,
    );
  });

  root.addEventListener("input", (e) => {
    const t = e.target;
    if (!(t instanceof HTMLInputElement || t instanceof HTMLTextAreaElement)) return;
    const action = t.getAttribute("data-action");
    if (!action) return;
    dispatch("input", action, t.getAttribute("data-payload") || "", t.value, false, false, false, false);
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
    dispatch("submit", action, payload, value, false, false, false, false);
  });

  root.addEventListener("keydown", (e) => {
    const target = e.target;
    if (!(target instanceof Element)) return;
    const element = target.closest("[data-key-action]");
    if (!element || !root.contains(element)) return;
    e.preventDefault();
    dispatch(
      "keydown",
      element.getAttribute("data-key-action") || "",
      element.getAttribute("data-payload") || "",
      e.key,
      e.ctrlKey,
      e.altKey,
      e.shiftKey,
      e.metaKey,
    );
  });

  if (!isCtor(mount, "ResumeExisting")) {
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

