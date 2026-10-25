// Application parsing helpers over canonical UTF-8 byte search/string slices.
import "uno:string" as string
import "uno:bytes" as bytes
import "uno:list" as list
export function split(of: String,separator: String): List<String> {
  if (string.length(of: separator) == 0) { return panic("split separator must not be empty") }
  return match bytes.indexOf(in: bytes.fromUtf8(of: of),needle: bytes.fromUtf8(of: separator),from: 0) {
    None => [of],
    Some(byteOffset) => {
      let segment = match bytes.toUtf8(of: bytes.slice(of: bytes.fromUtf8(of: of),from: 0,to: byteOffset)) | Some(value) => value | None => panic("split UTF-8 boundary invariant")
      let index = match string.length(of: segment) + string.length(of: separator) | Ok(value) => value | Err(_) => panic("split overflow")
      produce list.prepend(item: segment,onto: split(of: string.slice(of: of,from: index,to: string.length(of: of)),separator: separator))
    },
  }
}
export function prefix(of: String,prefix: String): Option<String> {
  return if (string.slice(of: of,from: 0,to: string.length(of: prefix)) == prefix) {
    produce Some(string.slice(of: of,from: string.length(of: prefix),to: string.length(of: of)))
  } else { produce None }
}
export function suffix(of: String,suffix: String): Option<String> {
  let index = match string.length(of: of) - string.length(of: suffix) | Ok(value) => value | Err(_) => panic("suffix overflow")
  return if (index >= 0 && string.slice(of: of,from: index,to: string.length(of: of)) == suffix) {
    produce Some(string.slice(of: of,from: 0,to: index))
  } else { produce None }
}
