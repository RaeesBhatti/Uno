import "file:./imported_nominal_public.uno" as publicApi
import "file:./imported_nominal_private.uno" as privateApi

export function main(): Int {
  let config = publicApi.load(unused: 41)
  let hidden = privateApi.load(unused: 0)
  let value = match publicApi.event(code: 1) {
    ClientClosed(code) => code,
    ClientReady => inspect(hidden) == "" ? 1 : 0,
  }
  return match config.port + value | Ok(sum) => sum | Err(_) => 0
}
