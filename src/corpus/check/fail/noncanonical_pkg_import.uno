// E0502: `pkg:./formats/xml` would be a second identity for `pkg:formats/xml`.
import "pkg:./formats/xml" as xml

export function main(): Int {
  return xml.escapeXml(text: "") == "" ? 0 : 1
}
