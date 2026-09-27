import { type Parcel } from "file:./shadow-app.uno"
import "file:./shadow-app.uno" as app

export law unrelated(item: Parcel, value: Int):
  app.pick(item: item) == value
