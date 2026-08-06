export type Config = Config(port: Int)

export type ClientEvent =
  | ClientClosed(code: Int)
  | ClientReady

export function load(unused: Int): Config {
  return Config(port: unused)
}

export function event(code: Int): ClientEvent {
  return ClientClosed(code: code)
}
