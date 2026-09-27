import { type Parcel, Pack, Bag } from "file:./shadow-app.uno"
import "file:./shadow.laws.uno" as laws

proof laws.unrelated(item: Parcel, value: Int) {
  match item {
    Pack(value) => by definition,
    Bag(value) => by definition,
  }
}
