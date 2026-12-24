// expect: E0634
// A Catalog only comes out of `catalog.load`, after every fixture rule passed.
import "file:../../money.uno" as money
import "posix:io" as io
import { Catalog } from "file:../../catalog.uno"

export function main(): Int {
  let usd = money.defaultCurrency
  io.print(
    message: inspect(Catalog(
      entries: [],
      collectionEntries: [],
      headerMenu: [],
      footerMenu: [],
      pages: [],
      currency: usd,
    )),
  )

  return 0
}
