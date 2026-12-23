import "uno:time/date"

export function main(): Int {
  return match date.parse(of: "2024-01-02T03:04:05.000Z") {
    Err(_) => 1,
    Ok(value) => if (date.toISOString(date: value) == "2024-01-02T03:04:05.000Z") {
      produce 0
    } else {
      produce 2
    },
  }
}
