type User =
  | User(name: String)

function run(user: User): Int {
  return user(x: 1)
}

export function main(): Int {
  return run(user: User(name: "a"))
}
