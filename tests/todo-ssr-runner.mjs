import { pathToFileURL } from "node:url";
import { isOk } from "../lib/runtime/uno_runtime.mjs";
import { checkHostStateBoundary, checkTodoStateBoundary } from "./app-state-boundary.mjs";

const modulePath = process.argv[2];
if (!modulePath) throw new Error("usage: todo-ssr-runner.mjs <compiled-module>");

const todoUrl = pathToFileURL(modulePath);
const todo = await import(todoUrl);
const stateUrl = process.argv[3] ? pathToFileURL(process.argv[3]) : new URL("./std/uno/script_state.mjs", todoUrl);
const scriptState = await import(stateUrl);

function requireText(haystack, needle, label) {
  if (!haystack.includes(needle)) {
    throw new Error(`todo SSR is missing ${label}: ${JSON.stringify(needle)}`);
  }
}

function render(model) {
  const result = todo.renderSsr(model);
  if (!isOk(result)) {
    throw new Error(`todo SSR failed at ${result.value.path}: ${result.value.message}`);
  }
  return result.value;
}

const initialDocument = render(todo.initial);
if (!initialDocument.startsWith("<!DOCTYPE html>\n<html lang=\"en\">")) {
  throw new Error("todo SSR did not produce a complete HTML document");
}
requireText(initialDocument, '<div id="app" data-uno-ssr="1">', "resume root");
requireText(
  initialDocument,
  '<script type="application/uno-state" id="uno-state">',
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
const escapedDocument = render(added);
requireText(escapedDocument, "&lt;script&gt;unsafe&lt;/script&gt;", "escaped todo text");
if (escapedDocument.includes(">unsafe</script>")) {
  throw new Error("todo state allowed a script-closing payload into HTML");
}

checkHostStateBoundary();
checkTodoStateBoundary(todo, scriptState);

process.stdout.write("todo SSR/resume contract: ok\n");
