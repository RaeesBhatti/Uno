// Fine-grained DOM host for web:ui + web:reactive.
// View construction happens once. Afterwards signals update exact DOM sinks and
// ordered Dict repetitions reconcile by key without recreating retained rows.

import {
  ctorName,
  ctorTag,
  eq,
  isSome,
  toWire,
} from "../../runtime/uno_runtime.mjs";
import {
  changeSince as dictChangeSince,
  toList as dictEntries,
} from "../../runtime/std/uno/dict.web.mjs";
import {
  createStore,
  currentSignal,
  disposeSignal,
  replaceStore,
  snapshotStore,
  subscribeSignal,
} from "./reactive_shim.mjs";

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
    this.signal = signal;
    this.render = render;
    this.synchronous = synchronous;
    this.current = render(currentSignal(signal));
    this.sinks = new Set();
    this.unsubscribe = null;
    this.disposed = false;
  }

  activate() {
    if (this.unsubscribe !== null) return false;
    if (this.disposed) throw new TypeError("web:ui cannot attach a disposed binding");
    const next = this.render(currentSignal(this.signal));
    const changed = !eq(this.current, next);
    this.current = next;
    this.unsubscribe = subscribeSignal(this.signal, (value) => {
      const next = this.render(value);
      if (eq(this.current, next)) return;
      this.current = next;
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
    return () => {
      this.sinks.delete(sink);
      if (this.sinks.size !== 0 || this.disposed) return;
      if (this.unsubscribe !== null) this.unsubscribe();
      this.unsubscribe = null;
      this.disposed = true;
      disposeSignal(this.signal);
    };
  }
}

class RepeatHandle {
  constructor(signal, render) {
    this.signal = signal;
    this.render = render;
    this.rows = [];
    this.rowByKey = new Map();
    this.controllers = new Set();
    this.reconcile(currentSignal(signal));
    this.unsubscribe = null;
    this.disposed = false;
  }

  reconcile(dict, previous = null) {
    const delta = previous === null ? null : dictChangeSince(dict, previous);
    if (delta && (delta.kind === "replace" || delta.kind === "append")) {
      const wireKey = encodeKey(delta.key);
      const retained = this.rowByKey.get(wireKey);
      if (retained) {
        replaceStore(retained.store, delta.value);
        return;
      }
      if (delta.kind === "append") {
        const store = createStore(delta.value);
        const row = {
          wireKey,
          key: delta.key,
          store,
          vnode: this.render(delta.key, store),
        };
        this.rows = Object.freeze([...this.rows, row]);
        this.rowByKey.set(wireKey, row);
        for (const controller of [...this.controllers]) scheduleDomWrite(controller);
        return;
      }
    }

    const previousRows = new Map(this.rows.map((row) => [row.wireKey, row]));
    const next = [];
    for (const entry of dictEntries(dict)) {
      const wireKey = encodeKey(entry.key);
      const retained = previousRows.get(wireKey);
      if (retained) {
        replaceStore(retained.store, entry.value);
        next.push(retained);
        previousRows.delete(wireKey);
      } else {
        const store = createStore(entry.value);
        next.push({
          wireKey,
          key: entry.key,
          store,
          vnode: this.render(entry.key, store),
        });
      }
    }
    this.rows = Object.freeze(next);
    this.rowByKey = new Map(next.map((row) => [row.wireKey, row]));
    for (const controller of [...this.controllers]) scheduleDomWrite(controller);
  }

  attach(controller) {
    this.controllers.add(controller);
    if (this.unsubscribe === null) {
      if (this.disposed) throw new TypeError("web:ui cannot attach a disposed repetition");
      this.reconcile(currentSignal(this.signal));
      this.unsubscribe = subscribeSignal(
        this.signal,
        (dict, previous) => this.reconcile(dict, previous),
      );
    }
    return () => {
      this.controllers.delete(controller);
      if (this.controllers.size !== 0 || this.disposed) return;
      if (this.unsubscribe !== null) this.unsubscribe();
      this.unsubscribe = null;
      this.disposed = true;
      disposeSignal(this.signal);
    };
  }
}

function encodeKey(key) {
  const encoded = JSON.stringify(toWire(key));
  if (encoded === undefined) throw new TypeError("ui.each: Dict key is not wire-serializable");
  return encoded;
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
  return Object.freeze({
    tag: ctorTag("BoundText"),
    current: binding.current,
    binding,
  });
}

export function nodeSignal(of, render) {
  const binding = new BindingHandle(of, (value) => {
    const vnode = render(value);
    tagOf(vnode);
    return vnode;
  }, true);
  return Object.freeze({
    tag: ctorTag("BoundNode"),
    current: binding.current,
    binding,
  });
}

export function attrSignal(name, of, render) {
  const binding = new BindingHandle(
    of,
    (value) => requireString(render(value), "ui.signalAttr renderer"),
    false,
  );
  return Object.freeze({
    tag: ctorTag("BoundAttr"),
    name,
    current: binding.current,
    binding,
  });
}

export function boolPropertySignal(name, of) {
  const binding = new BindingHandle(of, (value) => {
    if (typeof value !== "boolean") throw new TypeError("ui.signalBoolProperty requires Signal<Bool>");
    return value;
  }, false);
  return Object.freeze({
    tag: ctorTag("BoundBoolProperty"),
    name,
    current: binding.current,
    binding,
  });
}

export function eachSignal(over, render) {
  const repeat = new RepeatHandle(over, render);
  return Object.freeze({
    tag: ctorTag("Repeated"),
    children: Object.freeze(repeat.rows.map((row) => row.vnode)),
    repeat,
  });
}

function tagOf(value) {
  if (!value || typeof value !== "object" || typeof value.tag !== "symbol") {
    throw new TypeError("web:ui received a forged or invalid VNode/Prop");
  }
  return ctorName(value.tag);
}

function applyStaticProp(element, prop) {
  const name = prop.name;
  const value = prop.value;
  if (name === "value" && "value" in element) {
    element.value = value;
  } else if (name === "checked" && "checked" in element) {
    const checked = value === "true" || value === "checked" || value === "";
    element.checked = checked;
    element.toggleAttribute("checked", checked);
  } else {
    element.setAttribute(name, value);
  }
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
    const value = prop.binding.current;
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
        throw new TypeError("web:ui unknown Prop constructor " + tagOf(prop));
    }
  }
  return detachments;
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
      throw new TypeError("web:ui unknown VNode constructor " + tagOf(vnode));
  }
}

function mountBoundNode(binding, parent, before) {
  const start = document.createComment("uno-bound-node:start");
  const end = document.createComment("uno-bound-node:end");
  parent.insertBefore(start, before);
  parent.insertBefore(end, before);
  let mounted = mountVNode(binding.current, parent, end);
  const replace = () => {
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
    for (const mounted of mountedByKey.values()) mounted.destroy();
    mountedByKey.clear();
  });
}

function attachRepeatController(repeat, parent, end, mountedByKey) {
  const reconcile = () => {
    const live = new Set(repeat.rows.map((row) => row.wireKey));
    for (const [key, mounted] of [...mountedByKey]) {
      if (live.has(key)) continue;
      removeMounted(mounted);
      mountedByKey.delete(key);
    }

    let cursor = end;
    for (let index = repeat.rows.length - 1; index >= 0; index--) {
      const row = repeat.rows[index];
      let mounted = mountedByKey.get(row.wireKey);
      if (!mounted) {
        mounted = mountVNode(row.vnode, parent, cursor);
        mountedByKey.set(row.wireKey, mounted);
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
      for (let index = 0; index < vnode.children.length; index += 1) {
        child = validateVNode(vnode.children[index], child, path + "/" + vnode.name + "[" + index + "]");
      }
      if (child !== null) {
        return invalidHydration("no extra children in <" + vnode.name + ">", child, path);
      }
      return node.nextSibling;
    }
    case "Frag": {
      let current = node;
      for (let index = 0; index < vnode.children.length; index += 1) {
        current = validateVNode(vnode.children[index], current, path + "/frag[" + index + "]");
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
        mountedByKey.set(row.wireKey, hydrated.mounted);
        current = hydrated.next;
      }
      const end = document.createComment("uno-repeat:end");
      parent.insertBefore(end, current);
      const detach = attachRepeatController(vnode.repeat, parent, end, mountedByKey);
      return {
        mounted: range(start, end, () => {
          detach();
          for (const mounted of mountedByKey.values()) mounted.destroy();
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
    const result = step(snapshotStore(store), kind, action, payload, value, control, alt, shift, meta);
    if (isSome(result)) replaceStore(store, result.value);
  }

  installDomEvents(root, dispatch);
}

function installManagedEvents(root, handle) {
  function dispatch(kind, action, payload, value, control, alt, shift, meta) {
    let task;
    try {
      task = handle(kind, action, payload, value, control, alt, shift, meta);
    } catch (error) {
      console.error("[uno:ui] managed event handler threw", error);
      throw error;
    }
    Promise.resolve(task).then((result) => {
      if (result && typeof result === "object" && ctorName(result.tag) === "Err") {
        console.error("[uno:ui] managed event handler returned Err", result.error);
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

export function startFineGrained(selector, store, vnode, step, allowResume) {
  if (typeof document === "undefined") throw new Error("ui.startFineGrained requires a browser document");
  const root = document.querySelector(selector);
  if (!root) throw new Error("ui.startFineGrained: no element matches " + JSON.stringify(selector));
  mountFineRoot(root, vnode, allowResume);
  installEvents(root, store, step);
}

export function startManagedFineGrained(selector, store, vnode, handle, allowResume) {
  if (typeof document === "undefined") {
    throw new Error("ui.startManagedFineGrained requires a browser document");
  }
  const root = document.querySelector(selector);
  if (!root) {
    throw new Error("ui.startManagedFineGrained: no element matches " + JSON.stringify(selector));
  }
  mountFineRoot(root, vnode, allowResume);
  installManagedEvents(root, handle);
}

function mountFineRoot(root, vnode, allowResume) {
  const canResume =
    allowResume &&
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
