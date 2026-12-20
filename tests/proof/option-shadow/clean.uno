export type Box =
  | Some(Int)
  | Empty

export type Holder =
  | Holder(box: Box, count: Int)
