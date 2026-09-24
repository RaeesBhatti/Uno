let names = users
  |> list.filter(where: isActive) // continues: leading |>
  |> list.map(transform: displayName)
