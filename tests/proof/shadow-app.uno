export type Parcel = Pack(value: Int) | Bag(value: Int)
export function pick(item: Parcel): Int { return item.value }
