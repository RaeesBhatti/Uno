// Browser + host helpers for `web:app` (resumable TEA).
// Mutable model lives only here (§9.2). Events stay declarative (data-action).
// TEA step / decode live in Ono; this file is host I/O + state blob trust boundary.

import {
  Ok,
  Err,
  freeze,
  isOk,
  isErr,
  toWire,
  fromWire,
} from "../../runtime/ono_runtime.mjs";
import { DecodeError } from "../../runtime/std/ono/core.web.mjs";
import { startApp as uiStartApp } from "./ui_dom_shim.mjs";

/**
 * Encode any JSON-compatible Ono value (records, lists, ADTs, primitives).
 * Symbol constructor tags are lowered to string names for the wire.
 * @param {unknown} of
 * @returns {string}
 */
export function encodeState(of) {
  return JSON.stringify(toWire(of), (_k, v) => (v === undefined ? null : v));
}

/**
 * Parse state JSON back into frozen Ono values (`fromWire` revives ctor names).
 * @param {string} of
 */
export function decodeState(of) {
  try {
    const v = JSON.parse(of);
    return Ok(fromWire(v));
  } catch (e) {
    return Err(
      DecodeError("", String(e && e.message ? e.message : e)),
    );
  }
}

/**
 * Double-quoted JS string literal (JSON string encoding is a complete escape).
 * @param {string} of
 * @returns {string}
 */
export function jsStringLiteral(of) {
  return JSON.stringify(of == null ? "" : String(of));
}

/**
 * @typedef {{ model: unknown, ok: boolean, reason: string }} LoadResult
 */

/**
 * Load resume state. On any failure returns `fallback` with `ok: false` and a reason
 * (never silently pretends SSR state is valid).
 * @param {string} stateElementId
 * @param {unknown} fallback
 * @returns {LoadResult}
 */
export function loadState(stateElementId, fallback) {
  if (typeof document === "undefined") {
    return { model: fallback, ok: false, reason: "no-document" };
  }
  const el = document.getElementById(stateElementId);
  if (!el) {
    return { model: fallback, ok: false, reason: "missing-state-element" };
  }
  const text = (el.textContent || "").trim();
  if (!text) {
    return { model: fallback, ok: false, reason: "empty-state" };
  }
  const r = decodeState(text);
  if (isOk(r)) {
    return { model: r.value, ok: true, reason: "" };
  }
  const msg =
    isErr(r) && r.value && r.value.message
      ? String(r.value.message)
      : "decode-failed";
  return { model: fallback, ok: false, reason: msg };
}

/** Ono-visible state load for binding-level resume. */
export function loadFineState(rootSelector, stateElementId, fallback) {
  const loaded = loadState(stateElementId, fallback);
  if (!loaded.ok && typeof document !== "undefined") {
    const root = document.querySelector(rootSelector);
    if (root && root.getAttribute("data-ono-ssr") === "1") {
      console.error(
        "[ono:app] fine-grained resume state invalid; rebuilding from fallback:",
        loaded.reason || "unknown",
      );
    }
  }
  return freeze({ model: loaded.model, valid: loaded.ok });
}

/**
 * Resume a TEA app: restore model from the DOM when present.
 * Skip first paint only when SSR marker is set **and** state decoded successfully.
 * Decode/missing state never skip-first-paints (avoids model/DOM desync).
 *
 * @param {string} rootSelector
 * @param {string} stateElementId
 * @param {unknown} fallbackModel
 * @param {(m: unknown) => string} viewHtml
 * @param {(
 *   model: unknown,
 *   kind: string,
 *   action: string,
 *   payload: string,
 *   value: string,
 * ) => unknown} step  Ono Option<Model> (Symbol-tagged Some/None)
 */
export function resumeApp(
  rootSelector,
  stateElementId,
  fallbackModel,
  viewHtml,
  step,
) {
  const loaded = loadState(stateElementId, fallbackModel);
  let skipFirstPaint = false;
  if (typeof document !== "undefined") {
    const root = document.querySelector(rootSelector);
    const ssrReady =
      root &&
      root.getAttribute("data-ono-ssr") === "1" &&
      root.childNodes.length > 0;
    if (ssrReady && loaded.ok) {
      skipFirstPaint = true;
    } else if (ssrReady && !loaded.ok) {
      // Fail closed: repaint from fallback so UI matches model.
      console.error(
        "[ono:app] resume state invalid; repainting from fallback:",
        loaded.reason || "unknown",
        "(element id " + JSON.stringify(stateElementId) + ")",
      );
      skipFirstPaint = false;
    }
  }
  uiStartApp(rootSelector, loaded.model, viewHtml, step, skipFirstPaint);
}
