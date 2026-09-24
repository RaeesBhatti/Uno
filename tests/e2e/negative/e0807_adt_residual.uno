// E0807: name the sole remaining user-ADT constructor explicitly.

type Path = PathOpaque(String) | PathList(String)

function shorten(path: Path): Path {
  return match path {
    PathList(value) => PathList(value),
    other => other,
  }
}
