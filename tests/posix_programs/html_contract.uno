// The canonical portable renderer exercises the same inputs as the browser adapter.
import "uno:html" as html
import "posix:env" as env
import "posix:io" as io
import "uno:log"

type TestFailure = TestFailure(message: String)

function required(name: String): Result<String, TestFailure> {
  return Ok(match env.get(name: name) {
    Ok(Some(value)) => value,
    Err(error) => try Err(TestFailure(message: error.message)),
    Ok(None) => try Err(TestFailure(message: "missing HTML fixture input: " + name)),
  })
}

function checks(): Result<Int, TestFailure> {
  let tag = try required(name: "UNO_HTML_TAG")
  let attribute = try required(name: "UNO_HTML_ATTRIBUTE")
  let body = try required(name: "UNO_HTML_BODY")
  let markup = try required(name: "UNO_HTML_RAW")
  let rendered = try match html.render(node: html.frag(children: [
    html.el(tag: tag, props: [html.prop(name: attribute, value: "<&\"'")], children: if (body == "") { produce [] } else { produce [html.text(of: body)] }),
    html.text(of: "<&"),
    html.raw(trustedHtml: markup),
  ])) {
    Ok(text) => Ok(text),
    Err(error) => Err(TestFailure(message: error.message)),
  }
  return Ok(match io.write(message: rendered) {
    Ok(_) => 0,
    Err(error) => try Err(TestFailure(message: "HTML fixture output failed: " + error.message)),
  })
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}
