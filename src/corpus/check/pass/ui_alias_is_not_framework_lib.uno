import "uno:list"

export function node(of: List<Int>): Int {
  return match list.length(of: of) {
    Ok(count) => count,
    Err(_) => 0,
  }
}

export function el(tag: String, props: List<String>, children: List<Int>): Int {
  return match list.head(of: children) {
    Some(value) => value,
    None => tag == "" && props == [] ? 0 : 1,
  }
}
