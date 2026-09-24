// §2.4 module-level continuation positives (uno-spec.md :165-167, :169-171).
let names = users
  |> list.filter(where: isActive) // continues: leading |>
  |> list.map(transform: displayName)

type Shape =
  | Circle(radius: Float) // continues the type declaration: leading |
  | Rect(w: Float, h: Float)
