type User =
  | User(name: String)

function read(user: User): Int {
  return user.nope
}

export function main(): Int {
  return read(user: User(name: "a"))
}
