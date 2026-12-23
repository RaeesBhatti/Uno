// E0502: a module name has no `.` segment.
import "uno:./list" as list

export function main(): Int {
  return list.head(of: [0]) ?? 1
}
