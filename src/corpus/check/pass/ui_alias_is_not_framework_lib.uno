import "uno:list"

export function node(of: List<Int>): Int {
  return match list.length(of: of) {
    Ok(count) => count,
    Err(_) => panic("utility node length overflow"),
  }
}

export function el(tag: String, props: List<String>, children: List<Int>): Int {
  return match list.head(of: children) {
    Some(value) => value,
    None => panic("utility element " + tag + " " + inspect(props) + " requires a child"),
  }
}
