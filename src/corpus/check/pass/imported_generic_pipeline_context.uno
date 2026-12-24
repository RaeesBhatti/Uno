import { Keep, Drop } from "uno:core"
import "uno:list" as list

type Membership =
  | Active
  | Lapsed

type User =
  | User(name: String, membership: Membership)

function activeNames(over: List<User>): List<String> {
  return over |> list.filter(where: (user) => user.membership == Active ? Keep : Drop) |> list.map(transform: (user) => user.name)
}

function main(): Int {
  return match [] |> activeNames |> list.length | Ok(length) => length | Err(_) => 0
}
