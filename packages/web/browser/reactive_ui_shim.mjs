// Fine-grained DOM host for browser UI + browser reactive.
// View construction happens once. Afterwards signals update exact DOM sinks and
// ordered Dict repetitions reconcile by key without recreating retained rows.

import {
  ctorName,
  eq,
  isConstructor,
  isCtor,
  isErr,
  isSome,
  nullaryCtor,
  shapeCtor,
  structuralKey,
} from "#uno-runtime";
import {
  changeSince as dictChangeSince,
  toList as dictEntries,
} from "#uno-runtime/dict";
import {
  createStore,
  currentSignal,
  replaceStore,
  snapshotStore,
  subscribeSignal,
} from "./reactive_shim.mjs";

const HOST_HANDLE = Symbol.for("uno.host.handle");
const Held = nullaryCtor("Held");
const Released = nullaryCtor("Released");

function keyState(held) {
  return held ? Held : Released;
}

const pendingDomWrites = new Set();
let flushScheduled = false;

function scheduleDomWrite(write) {
  pendingDomWrites.add(write);
  if (flushScheduled) return;
  flushScheduled = true;
  queueMicrotask(() => {
    flushScheduled = false;
    const writes = [...pendingDomWrites];
    pendingDomWrites.clear();
    for (const apply of writes) apply();
  });
}

class BindingHandle {
  constructor(signal, render, synchronous) {
    Object.defineProperty(this, HOST_HANDLE, { value: true });
    this.signal = signal;
    this.render = render;
    this.synchronous = synchronous;
    this.value = currentSignal(signal);
    this.current = render(this.value);
    this.sinks = new Set();
    this.unsubscribe = null;
  }

  /** What attaching would mount now, without subscribing. */
  preview() {
    if (this.unsubscribe === null) {
      const value = currentSignal(this.signal);
      if (value !== this.value) this.refresh(value);
    }
    return this.current;
  }

  /** Render `value`; `value` and `current` always change together. */
  refresh(value) {
    const next = this.render(value);
    const changed = !eq(this.current, next);
    this.value = value;
    this.current = next;
    return changed;
  }

  activate() {
    if (this.unsubscribe !== null) return false;
    const changed = this.refresh(currentSignal(this.signal));
    this.unsubscribe = subscribeSignal(this.signal, (value) => {
      if (!this.refresh(value)) return;
      for (const sink of [...this.sinks]) {
        if (this.synchronous) sink();
        else scheduleDomWrite(sink);
      }
    });
    return changed;
  }

  attach(sink) {
    this.sinks.add(sink);
    const changed = this.activate();
    // Activation may have refreshed a binding that was constructed before it
    // was mounted. Applying the sink here makes that state explicit in the DOM.
    if (changed) sink();
    // Detaching releases only this binding's subscription. The Signal belongs
    // to its holders and the binding can be attached again later.
    return () => {
      this.sinks.delete(sink);
      if (this.sinks.size !== 0 || this.unsubscribe === null) return;
      this.unsubscribe();
      this.unsubscribe = null;
    };
  }
}

class RepeatHandle {
  constructor(signal, render) {
    Object.defineProperty(this, HOST_HANDLE, { value: true });
    this.signal = signal;
    this.render = render;
    this.rows = [];
    this.rowByKey = new Map();
    this.controllers = new Set();
    this.settled = false;
    this.reconcile(currentSignal(signal));
    this.unsubscribe = null;
  }

  /**
   * Take over `dict`. While a controller has rows on the page, an update that adds
   * a row that cannot be mounted is rejected whole: the rows, their stores and
   * their values stay those on the page, so the next accepted update reaches them.
   */
  reconcile(dict, previous = null) {
    // A delta describes `rows` only when the update before it was taken over.
    const delta = previous === null || !this.settled ? null : dictChangeSince(dict, previous);
    this.settled = false;
    if (delta && (delta.kind === "replace" || delta.kind === "append")) {
      const wireKey = encodeKey(delta.key);
      const retained = this.rowByKey.get(wireKey);
      if (retained) {
        replaceStore(retained.store, delta.value);
        this.settled = true;
        return;
      }
      if (delta.kind === "append") {
        const row = this.createRow(wireKey, delta.key, delta.value);
        if (this.accepts([row])) this.settle([...this.rows, row], this.rowByKey.set(wireKey, row));
        return;
      }
    }

    const next = [];
    const added = [];
    const updates = [];
    for (const entry of dictEntries(dict)) {
      const wireKey = encodeKey(entry.key);
      const retained = this.rowByKey.get(wireKey);
      if (retained) {
        updates.push([retained.store, entry.value]);
        next.push(retained);
      } else {
        const row = this.createRow(wireKey, entry.key, entry.value);
        added.push(row);
        next.push(row);
      }
    }
    if (!this.accepts(added)) return;
    for (const [store, value] of updates) replaceStore(store, value);
    this.settle(next, new Map(next.map((row) => [row.wireKey, row])));
  }

  createRow(wireKey, key, value) {
    const store = createStore(value);
    return { wireKey, key, store, vnode: this.render(key, store) };
  }

  /** Without a controller nothing is on the page; mounting validates the rows. */
  accepts(added) {
    return this.controllers.size === 0 || acceptsUpdate(added.map((row) => row.vnode));
  }

  settle(rows, rowByKey) {
    this.rows = Object.freeze(rows);
    this.rowByKey = rowByKey;
    this.settled = true;
    for (const controller of [...this.controllers]) scheduleDomWrite(controller);
  }

  /** The rows attaching would mount now, without subscribing. */
  preview() {
    if (this.unsubscribe === null) this.reconcile(currentSignal(this.signal));
    return this.rows;
  }

  attach(controller) {
    this.controllers.add(controller);
    if (this.unsubscribe === null) {
      this.reconcile(currentSignal(this.signal));
      this.unsubscribe = subscribeSignal(
        this.signal,
        (dict, previous) => this.reconcile(dict, previous),
      );
    }
    return () => {
      this.controllers.delete(controller);
      if (this.controllers.size !== 0 || this.unsubscribe === null) return;
      this.unsubscribe();
      this.unsubscribe = null;
    };
  }
}

function encodeKey(key) {
  try {
    return structuralKey(key);
  } catch (error) {
    throw new TypeError("ui.each: Dict key has no structural identity: " + error.message);
  }
}

function requireString(value, context) {
  if (typeof value !== "string") throw new TypeError(context + " must produce String");
  return value;
}

export function textSignal(of, render) {
  const binding = new BindingHandle(
    of,
    (value) => requireString(render(value), "ui.signalText renderer"),
    false,
  );
  return shapeCtor("BoundText", { current: binding.current, binding });
}

export function nodeSignal(of, render) {
  const binding = new BindingHandle(of, (value) => {
    const vnode = render(value);
    tagOf(vnode);
    return vnode;
  }, true);
  return shapeCtor("BoundNode", { current: binding.current, binding });
}

export function attrSignal(name, of, render) {
  const binding = new BindingHandle(
    of,
    (value) => requireString(render(value), "ui.signalAttr renderer"),
    false,
  );
  return shapeCtor("BoundAttr", { name, current: binding.current, binding });
}

export function boolPropertySignal(name, of) {
  const binding = new BindingHandle(of, (value) => {
    if (!isCtor(value, "PropertyOn") && !isCtor(value, "PropertyOff")) {
      throw new TypeError("ui.signalBoolProperty requires Signal<PropertyState>");
    }
    return value;
  }, false);
  return shapeCtor("BoundBoolProperty", { name, current: binding.current, binding });
}

export function eachSignal(over, render) {
  const repeat = new RepeatHandle(over, render);
  return shapeCtor("Repeated", { children: repeat.rows.map((row) => row.vnode), repeat });
}

function tagOf(value) {
  if (!isConstructor(value)) {
    throw new TypeError("browser UI received a forged or invalid VNode/Prop");
  }
  return ctorName(value);
}

function applyStaticProp(element, prop) {
  // Static Prop has HTML attribute semantics in both snapshots and DOM mounts.
  // Typed boolean property bindings own property values separately.
  element.setAttribute(prop.name, prop.value);
}

function applyBoundAttr(element, prop) {
  const write = () => {
    const value = prop.binding.current;
    if (prop.name === "value" && "value" in element) {
      if (element.value !== value) element.value = value;
    } else if (element.getAttribute(prop.name) !== value) {
      element.setAttribute(prop.name, value);
    }
  };
  write();
  return prop.binding.attach(write);
}

function applyBoundBoolProperty(element, prop) {
  const write = () => {
    const value = isCtor(prop.binding.current, "PropertyOn");
    if (prop.name in element && element[prop.name] !== value) element[prop.name] = value;
    if (element.hasAttribute(prop.name) !== value) element.toggleAttribute(prop.name, value);
  };
  write();
  return prop.binding.attach(write);
}

function attachProps(element, props, applyStatic) {
  const detachments = [];
  for (const prop of props) {
    switch (tagOf(prop)) {
      case "Prop":
        if (applyStatic) applyStaticProp(element, prop);
        break;
      case "BoundAttr":
        detachments.push(applyBoundAttr(element, prop));
        break;
      case "BoundBoolProperty":
        detachments.push(applyBoundBoolProperty(element, prop));
        break;
      default:
        throw new TypeError("browser UI unknown Prop constructor " + tagOf(prop));
    }
  }
  return detachments;
}

/**
 * The error of the first part of `vnode` that cannot be mounted, or null. Every
 * mount asks first, so a rejected view never replaces part of the document and
 * never leaves a subscription behind.
 */
function mountError(vnode) {
  switch (tagOf(vnode)) {
    case "Text":
    case "BoundText":
    case "Raw":
      return null;
    case "El":
    case "Frag":
      return firstMountError(vnode.children);
    case "BoundNode":
      return mountError(vnode.binding.preview());
    case "Repeated":
      return firstMountError(vnode.repeat.preview().map((row) => row.vnode));
    case "Malformed":
      return new Error("browser UI cannot mount this view: " + vnode.error.message);
    default:
      return new TypeError("browser UI unknown VNode constructor " + tagOf(vnode));
  }
}

function firstMountError(vnodes) {
  for (const vnode of vnodes) {
    const error = mountError(vnode);
    if (error !== null) return error;
  }
  return null;
}

/** An update that cannot be mounted leaves the last mounted view in place. */
function acceptsUpdate(vnodes) {
  const error = firstMountError(vnodes);
  if (error !== null) console.error("[uno:ui] kept the previous view", error);
  return error === null;
}

function mountVNode(vnode, parent, before = null) {
  switch (tagOf(vnode)) {
    case "Text": {
      const node = document.createTextNode(vnode.value);
      parent.insertBefore(node, before);
      return single(node);
    }
    case "BoundText": {
      const node = document.createTextNode(vnode.binding.current);
      parent.insertBefore(node, before);
      const write = () => {
        const value = vnode.binding.current;
        if (node.data !== value) node.data = value;
      };
      const detach = vnode.binding.attach(write);
      return single(node, detach);
    }
    case "BoundNode":
      return mountBoundNode(vnode.binding, parent, before);
    case "El": {
      const element = document.createElement(vnode.name);
      const detachments = attachProps(element, vnode.props, true);
      const children = vnode.children.map((child) => mountVNode(child, element));
      parent.insertBefore(element, before);
      return single(element, () => {
        for (const child of children) child.destroy();
        for (const detach of detachments) detach();
      });
    }
    case "Frag":
      return mountSequence(vnode.children, parent, before, "uno-fragment");
    case "Raw": {
      const template = document.createElement("template");
      template.innerHTML = vnode.html;
      const start = document.createComment("uno-raw:start");
      const end = document.createComment("uno-raw:end");
      parent.insertBefore(start, before);
      parent.insertBefore(template.content, before);
      parent.insertBefore(end, before);
      return range(start, end, () => {});
    }
    case "Repeated":
      return mountRepeat(vnode.repeat, parent, before);
    default:
      throw mountError(vnode);
  }
}

function mountBoundNode(binding, parent, before) {
  const start = document.createComment("uno-bound-node:start");
  const end = document.createComment("uno-bound-node:end");
  parent.insertBefore(start, before);
  parent.insertBefore(end, before);
  let mounted = mountVNode(binding.current, parent, end);
  const replace = () => {
    if (!acceptsUpdate([binding.current])) return;
    removeMounted(mounted);
    mounted = mountVNode(binding.current, parent, end);
  };
  const detach = binding.attach(replace);
  return range(start, end, () => {
    detach();
    mounted.destroy();
  });
}

function mountSequence(children, parent, before, label) {
  const start = document.createComment(label + ":start");
  const end = document.createComment(label + ":end");
  parent.insertBefore(start, before);
  parent.insertBefore(end, before);
  const mounted = children.map((child) => mountVNode(child, parent, end));
  return range(start, end, () => {
    for (const child of mounted) child.destroy();
  });
}

function mountRepeat(repeat, parent, before) {
  const start = document.createComment("uno-repeat:start");
  const end = document.createComment("uno-repeat:end");
  parent.insertBefore(start, before);
  parent.insertBefore(end, before);
  const mountedByKey = new Map();
  const detach = attachRepeatController(repeat, parent, end, mountedByKey);
  return range(start, end, () => {
    detach();
    for (const { mounted } of mountedByKey.values()) mounted.destroy();
    mountedByKey.clear();
  });
}

function attachRepeatController(repeat, parent, end, mountedByKey) {
  const reconcile = () => {
    // A key removed and added again before this runs has a new row and store.
    const live = new Set(repeat.rows);
    for (const [key, { row, mounted }] of [...mountedByKey]) {
      if (live.has(row)) continue;
      removeMounted(mounted);
      mountedByKey.delete(key);
    }

    let cursor = end;
    for (let index = repeat.rows.length - 1; index >= 0; index--) {
      const row = repeat.rows[index];
      let mounted = mountedByKey.get(row.wireKey)?.mounted;
      if (!mounted) {
        mounted = mountVNode(row.vnode, parent, cursor);
        mountedByKey.set(row.wireKey, { row, mounted });
      } else {
        moveBefore(mounted, parent, cursor);
      }
      cursor = mounted.first;
    }
  };

  reconcile();
  return repeat.attach(reconcile);
}

function validateVNode(vnode, node, path = "root") {
  switch (tagOf(vnode)) {
    case "Text":
      return node && node.nodeType === Node.TEXT_NODE && node.data === vnode.value
        ? node.nextSibling
        : invalidHydration("text node", node, path);
    case "BoundText":
      if (node && node.nodeType === Node.TEXT_NODE && node.data === vnode.binding.current) {
        return node.nextSibling;
      }
      // HTML parsing has no representation for a zero-length text node. An
      // empty bound string may therefore be absent in valid SSR and is
      // materialized once while attaching the binding graph.
      return vnode.binding.current === ""
        ? node
        : invalidHydration("bound text node " + JSON.stringify(vnode.binding.current), node, path);
    case "BoundNode":
      return validateVNode(vnode.binding.current, node, path + "/bound");
    case "El": {
      if (!(node instanceof Element) || node.localName !== vnode.name.toLowerCase()) {
        return invalidHydration("<" + vnode.name + ">", node, path);
      }
      let child = node.firstChild;
      let index = 0;
      for (const vnodeChild of vnode.children) {
        child = validateVNode(vnodeChild, child, path + "/" + vnode.name + "[" + index++ + "]");
      }
      if (child !== null) {
        return invalidHydration("no extra children in <" + vnode.name + ">", child, path);
      }
      return node.nextSibling;
    }
    case "Frag": {
      let current = node;
      let index = 0;
      for (const child of vnode.children) {
        current = validateVNode(child, current, path + "/frag[" + index++ + "]");
      }
      return current;
    }
    case "Repeated": {
      let current = node;
      for (let index = 0; index < vnode.repeat.rows.length; index += 1) {
        const row = vnode.repeat.rows[index];
        current = validateVNode(row.vnode, current, path + "/row[" + JSON.stringify(row.wireKey) + "]");
      }
      return current;
    }
    case "Raw":
      return invalidHydration("raw HTML boundary", node, path);
    default:
      return invalidHydration("known VNode", node, path);
  }
}

function invalidHydration(expected, node = null, path = "root") {
  const actual = node === null
    ? "end of children"
    : node.nodeType === Node.TEXT_NODE
      ? "text " + JSON.stringify(node.data)
      : node instanceof Element
        ? "<" + node.localName + ">"
        : "nodeType " + node.nodeType;
  throw new Error(
    "fine-grained resume DOM mismatch at " + path + ": expected " + expected + ", found " + actual,
  );
}

function hydrateVNode(vnode, parent, node) {
  switch (tagOf(vnode)) {
    case "Text":
      return { mounted: single(node), next: node.nextSibling };
    case "BoundText": {
      const textNode = node && node.nodeType === Node.TEXT_NODE
        ? node
        : document.createTextNode("");
      if (textNode !== node) parent.insertBefore(textNode, node);
      const write = () => {
        const value = vnode.binding.current;
        if (textNode.data !== value) textNode.data = value;
      };
      const detach = vnode.binding.attach(write);
      return {
        mounted: single(textNode, detach),
        next: textNode === node ? node.nextSibling : node,
      };
    }
    case "BoundNode": {
      const start = document.createComment("uno-bound-node:start");
      parent.insertBefore(start, node);
      let hydrated = hydrateVNode(vnode.binding.current, parent, node);
      let mounted = hydrated.mounted;
      const end = document.createComment("uno-bound-node:end");
      parent.insertBefore(end, hydrated.next);
      const replace = () => {
        if (!acceptsUpdate([vnode.binding.current])) return;
        removeMounted(mounted);
        mounted = mountVNode(vnode.binding.current, parent, end);
      };
      const detach = vnode.binding.attach(replace);
      return {
        mounted: range(start, end, () => {
          detach();
          mounted.destroy();
        }),
        next: hydrated.next,
      };
    }
    case "El": {
      const detachments = attachProps(node, vnode.props, false);
      const mountedChildren = [];
      let child = node.firstChild;
      for (const vnodeChild of vnode.children) {
        const hydrated = hydrateVNode(vnodeChild, node, child);
        mountedChildren.push(hydrated.mounted);
        child = hydrated.next;
      }
      return {
        mounted: single(node, () => {
          for (const mounted of mountedChildren) mounted.destroy();
          for (const detach of detachments) detach();
        }),
        next: node.nextSibling,
      };
    }
    case "Frag": {
      const start = document.createComment("uno-fragment:start");
      parent.insertBefore(start, node);
      const mountedChildren = [];
      let current = node;
      for (const child of vnode.children) {
        const hydrated = hydrateVNode(child, parent, current);
        mountedChildren.push(hydrated.mounted);
        current = hydrated.next;
      }
      const end = document.createComment("uno-fragment:end");
      parent.insertBefore(end, current);
      return {
        mounted: range(start, end, () => {
          for (const mounted of mountedChildren) mounted.destroy();
        }),
        next: current,
      };
    }
    case "Repeated": {
      const start = document.createComment("uno-repeat:start");
      parent.insertBefore(start, node);
      const mountedByKey = new Map();
      let current = node;
      for (const row of vnode.repeat.rows) {
        const hydrated = hydrateVNode(row.vnode, parent, current);
        mountedByKey.set(row.wireKey, { row, mounted: hydrated.mounted });
        current = hydrated.next;
      }
      const end = document.createComment("uno-repeat:end");
      parent.insertBefore(end, current);
      const detach = attachRepeatController(vnode.repeat, parent, end, mountedByKey);
      return {
        mounted: range(start, end, () => {
          detach();
          for (const { mounted } of mountedByKey.values()) mounted.destroy();
          mountedByKey.clear();
        }),
        next: current,
      };
    }
    default:
      throw new Error("fine-grained resume attempted to hydrate an unsupported VNode");
  }
}

function single(node, cleanup = () => {}) {
  return range(node, node, cleanup);
}

function range(first, last, cleanup) {
  let destroyed = false;
  return {
    first,
    last,
    destroy() {
      if (destroyed) return;
      destroyed = true;
      cleanup();
    },
  };
}

function removeMounted(mounted) {
  mounted.destroy();
  let node = mounted.first;
  while (node) {
    const next = node.nextSibling;
    node.remove();
    if (node === mounted.last) break;
    node = next;
  }
}

function moveBefore(mounted, parent, before) {
  if (mounted.last.nextSibling === before) return;
  const fragment = document.createDocumentFragment();
  let node = mounted.first;
  while (node) {
    const next = node.nextSibling;
    fragment.appendChild(node);
    if (node === mounted.last) break;
    node = next;
  }
  parent.insertBefore(fragment, before);
}

function installEvents(root, store, step) {
  function dispatch(kind, action, payload, value, control, alt, shift, meta) {
    const result = step(snapshotStore(store), kind, action, payload, value, keyState(control), keyState(alt), keyState(shift), keyState(meta));
    if (isSome(result)) replaceStore(store, result.value);
  }

  installDomEvents(root, dispatch);
}

function installManagedEvents(root, handle) {
  function dispatch(kind, action, payload, value, control, alt, shift, meta) {
    let task;
    try {
      task = handle(kind, action, payload, value, keyState(control), keyState(alt), keyState(shift), keyState(meta));
    } catch (error) {
      console.error("[uno:ui] managed event handler threw", error);
      throw error;
    }
    Promise.resolve(task).then((result) => {
      if (isErr(result)) {
        console.error("[uno:ui] managed event handler returned Err", result.value);
      }
    }).catch((error) => {
      console.error("[uno:ui] managed event handler rejected", error);
      queueMicrotask(() => { throw error; });
    });
  }

  installDomEvents(root, dispatch);
}

function installDomEvents(root, dispatch) {

  root.addEventListener("click", (event) => {
    const target = event.target;
    if (!(target instanceof Element)) return;
    const element = target.closest("[data-action]");
    if (!element || !root.contains(element)) return;
    // A submit control commonly has no action of its own. Do not climb to its
    // ancestor form and turn the click into a synthetic click action: allow
    // the browser to emit the single semantic `submit` event below.
    if (element instanceof HTMLFormElement) return;
    if (
      element instanceof HTMLTextAreaElement ||
      (element instanceof HTMLInputElement && element.type !== "checkbox" && element.type !== "radio")
    ) return;
    if (!(element instanceof HTMLInputElement && (element.type === "checkbox" || element.type === "radio"))) {
      event.preventDefault();
    }
    dispatch("click", element.getAttribute("data-action") || "", element.getAttribute("data-payload") || "", "", false, false, false, false);
  });

  root.addEventListener("input", (event) => {
    const target = event.target;
    if (!(target instanceof HTMLInputElement || target instanceof HTMLTextAreaElement)) return;
    const action = target.getAttribute("data-action");
    if (!action) return;
    dispatch("input", action, target.getAttribute("data-payload") || "", target.value, false, false, false, false);
  });

  root.addEventListener("submit", (event) => {
    const form = event.target;
    if (!(form instanceof HTMLFormElement)) return;
    event.preventDefault();
    const field = form.querySelector("input[data-action], textarea[data-action], input, textarea");
    const value = field instanceof HTMLInputElement || field instanceof HTMLTextAreaElement ? field.value : "";
    dispatch("submit", form.getAttribute("data-action") || "submit", form.getAttribute("data-payload") || "", value, false, false, false, false);
  });

  root.addEventListener("keydown", (event) => {
    const target = event.target;
    if (!(target instanceof Element)) return;
    const element = target.closest("[data-key-action]");
    if (!element || !root.contains(element)) return;
    event.preventDefault();
    dispatch(
      "keydown",
      element.getAttribute("data-key-action") || "",
      element.getAttribute("data-payload") || "",
      event.key,
      event.ctrlKey,
      event.altKey,
      event.shiftKey,
      event.metaKey,
    );
  });
}

export function startFineGrained(selector, store, vnode, step, mount) {
  if (typeof document === "undefined") throw new Error("ui.startFineGrained requires a browser document");
  const root = document.querySelector(selector);
  if (!root) throw new Error("ui.startFineGrained: no element matches " + JSON.stringify(selector));
  mountFineRoot(root, vnode, mount);
  installEvents(root, store, step);
}

export function startManagedFineGrained(selector, store, vnode, handle, mount) {
  if (typeof document === "undefined") {
    throw new Error("ui.startManagedFineGrained requires a browser document");
  }
  const root = document.querySelector(selector);
  if (!root) {
    throw new Error("ui.startManagedFineGrained: no element matches " + JSON.stringify(selector));
  }
  mountFineRoot(root, vnode, mount);
  installManagedEvents(root, handle);
}

function mountFineRoot(root, vnode, mount) {
  const error = mountError(vnode);
  if (error !== null) throw error;
  const canResume =
    isCtor(mount, "ResumeExisting") &&
    root.getAttribute("data-uno-ssr") === "1" &&
    root.childNodes.length > 0;
  if (canResume) {
    try {
      const next = validateVNode(vnode, root.firstChild);
      if (next !== null) invalidHydration("no extra root children");
      hydrateVNode(vnode, root, root.firstChild);
      root.removeAttribute("data-uno-ssr");
    } catch (error) {
      console.error("[uno:ui] fine-grained resume failed; rebuilding root", error);
      root.replaceChildren();
      mountVNode(vnode, root);
      root.removeAttribute("data-uno-ssr");
    }
  } else {
    root.replaceChildren();
    mountVNode(vnode, root);
  }
}
