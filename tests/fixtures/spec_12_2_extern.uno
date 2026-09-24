extern "./dom-shim.js" {
  function querySelector(selector: String): Option<Element> // the DOM spec's type,
  function inputValue(node: InputElement): String // declared as such
  function setText as shimSetText(node: Element, text: String): String // `as` rename
}

extern "luxon" {
  function fromISO(s: String): String // concrete type at the boundary
}
