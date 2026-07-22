// §12.2 extern blocks — both shapes from the spec (no Dynamic).
extern "./dom-shim.js" {
  function querySelector(selector: String): Option<Element>
  function inputValue(node: InputElement): String
  function setText as shimSetText(node: Element, text: String): String
}

extern "luxon" {
  function fromISO(s: String): String
}
