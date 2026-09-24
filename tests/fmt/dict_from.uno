import "uno:dict"
import { Entry } from "uno:dict"

function headers(token: String): Dict<String, String> {
  return dict.from(entries: [
    Entry(key: "Authorization", value: "Bearer " + token),
    Entry(key: "Accept", value: "application/json"),
  ])
}
