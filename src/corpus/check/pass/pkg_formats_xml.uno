// `pkg:` names a first-party package module; its types keep one identity.
import "pkg:formats/xml" as xml
import { type XmlNode } from "pkg:formats/xml"

function title(of: XmlNode): String {
  return xml.childText(of: of, tag: "title") ?? "untitled"
}

export function main(): Int {
  return match xml.parse(source: "<book><title>Uno</title></book>") {
    Ok(book) => title(of: book) == "Uno" ? 0 : 1,
    Err(_) => 2,
  }
}
