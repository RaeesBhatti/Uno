import "uno:dict"
import { Entry } from "uno:dict"
export function main(): Int { let name = "zz"
let table = dict.from(entries: [Entry(key: name, value: 1)])
return match dict.get(dict: table, key: "zz") { Some(_) => 0, None => 1 } }
