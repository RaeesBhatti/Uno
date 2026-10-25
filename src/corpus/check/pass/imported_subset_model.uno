export type File = Reading(value: Int) | Done
export type ReadOnly = { Reading } of File
