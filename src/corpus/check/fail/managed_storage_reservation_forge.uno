import { type =Reservation, Reservation } from "uno:ffi/storage"

export function forge(): =Reservation {
  return Reservation(authority: 1)
}
