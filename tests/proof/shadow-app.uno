export type Parcel = Pack(value: Int) | Bag(value: Int)
export function pick(item: Parcel): Int { return match item { Pack(value) => value, Bag(value) => value } }
