import { Keep, Drop } from "uno:core"
import "uno:list" as list

type User =
  | User(name: String, active: Bool)

function activeNames(over: List<User>): List<String> {
  return over |> list.filter(where: (user) => user.active ? Keep : Drop) |> list.map(transform: (user) => user.name)
}

function main(): Int {
  return match [] |> activeNames |> list.length | Ok(length) => length | Err(_) => 0
}
