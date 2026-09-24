import "uno:log"

type Plan =
  | Free
  | Pro(seats: Int)

function seatsOf(p: Plan): Int {
  return match p {
    Free => 0,
    Pro(seats) => seats,
  }
}

export function main(): Int {
  if (!(seatsOf(p: Free) == 0)) {
    panic("assertion failed")
  }

  if (!(seatsOf(p: Pro(seats: 5)) == 5)) {
    panic("assertion failed")
  }

  log.info(message: "adt match ok")
  return 0
}
