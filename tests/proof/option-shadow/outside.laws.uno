import { Some } from "file:./outside-box.uno"

export law outsideSomeReflexive():
  Some(1) == Some(1)
