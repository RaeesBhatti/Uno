import { pathToFileURL } from "node:url";

const modulePath = process.argv[2];
if (!modulePath) throw new Error("usage: todo-ssr-runner.mjs <compiled-module>");

const todo = await import(pathToFileURL(modulePath));

function requireText(haystack, needle, label) {
  if (!haystack.includes(needle)) {
    throw new Error(`todo SSR is missing ${label}: ${JSON.stringify(needle)}`);
  }
}

const initialDocument = todo.renderSsr(todo.initial);
if (!initialDocument.startsWith("<!DOCTYPE html>\n<html lang=\"en\">")) {
  throw new Error("todo SSR did not produce a complete HTML document");
}
requireText(initialDocument, '<div id="app" data-ono-ssr="1">', "resume root");
requireText(
  initialDocument,
  '<script type="application/ono-state" id="ono-state">',
  "serialized state",
);
requireText(initialDocument, 'data-id="1"', "first keyed row");
requireText(initialDocument, 'data-id="2"', "second keyed row");
requireText(
  initialDocument,
  'import { boot } from "./dist/main.mjs";',
  "browser resume entry",
);

const drafted = todo.update(todo.initial, todo.SetDraft("<script>unsafe</script>"));
const added = todo.update(drafted, todo.Add);
const escapedDocument = todo.renderSsr(added);
requireText(escapedDocument, "&lt;script&gt;unsafe&lt;/script&gt;", "escaped todo text");
if (escapedDocument.includes(">unsafe</script>")) {
  throw new Error("todo state allowed a script-closing payload into HTML");
}

process.stdout.write("todo SSR/resume contract: ok\n");
