// DOM I/O for browser app. Model decoding belongs to the caller's Uno codec.

import { Ok, Err } from "#uno-runtime";
import { DecodeError } from "#uno-runtime/core";

/** Read state text without interpreting JSON or constructing Uno values. */
export function readState(stateElementId) {
  if (typeof document === "undefined") {
    return Err(DecodeError(stateElementId, "resume requires a browser document"));
  }
  const element = document.getElementById(stateElementId);
  if (!element) {
    return Err(DecodeError(stateElementId, "missing resume state element"));
  }
  if (element.tagName !== "SCRIPT" || element.getAttribute("type") !== "application/uno-state") {
    return Err(DecodeError(stateElementId, "expected application/uno-state script"));
  }
  const text = element.textContent;
  if (text === null || text.trim() === "") {
    return Err(DecodeError(stateElementId, "empty resume state"));
  }
  return Ok(text);
}

/** Whether the ordinary TEA renderer can retain the existing SSR root. */
export function hasSsrRoot(rootSelector) {
  const root = document.querySelector(rootSelector);
  return root !== null && root.getAttribute("data-uno-ssr") === "1" && root.childNodes.length > 0;
}

/** A complete JavaScript string literal that cannot enter HTML script states. */
export function jsStringLiteral(of) {
  return JSON.stringify(of).replaceAll("<", "\\u003c");
}
