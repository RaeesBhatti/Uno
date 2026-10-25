// The canonical portable renderer exercises the same inputs as the browser adapter.
import "uno:html" as html
import "posix:env" as env
import "posix:io" as io

function required(name: String): String {
  return match env.get(name: name) {
    Some(value) => value,
    None => panic("missing HTML fixture input: " + name),
  }
}

export function main(): Int {
  let tag = required(name: "UNO_HTML_TAG")
  let attribute = required(name: "UNO_HTML_ATTRIBUTE")
  let body = required(name: "UNO_HTML_BODY")
  let markup = required(name: "UNO_HTML_RAW")
  let rendered = html.render(node: html.frag(children: [
    html.el(tag: tag, props: [html.prop(name: attribute, value: "<&\"'")], children: if (body == "") { produce [] } else { produce [html.text(of: body)] }),
    html.text(of: "<&"),
    html.raw(trustedHtml: markup),
  ]))
  return match io.write(message: rendered) {
    Ok(_) => 0,
    Err(error) => panic("HTML fixture output failed: " + error.message),
  }
}
