export type Level = Level(value: Int)
export function level(value: Int): Level { return Level(value: value) }
export function toBool(value: Level): Bool { return value.value > 0 }
