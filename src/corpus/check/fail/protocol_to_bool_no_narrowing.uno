type Limit =
  | Unlimited
  | Max(String)

function toBool(of: Limit): Bool {
  return match of | Unlimited => true | Max(_) => false
}

function pick(limit: Limit): String {
  if (limit) {
    return limit
  }

  return "none"
}

export function main(): Int {
  return pick(limit: Unlimited) == "none" ? 0 : 1
}
