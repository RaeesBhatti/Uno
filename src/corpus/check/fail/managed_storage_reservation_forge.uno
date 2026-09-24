import { type =Reservation, Reservation } from "uno:managed_storage"

export function forge(): =Reservation {
  return Reservation(authority: 1)
}
