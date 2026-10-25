let names = users |> list.filter(where: isActive) |> list.map(transform: displayName) |> list.sort(by: byName)
