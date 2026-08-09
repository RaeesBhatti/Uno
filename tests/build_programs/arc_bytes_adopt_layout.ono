// A linear reservation charges external malloc capacity before allocation and
// transfers that exact charge into the adopted Bytes owner without a gap or a
// second reservation.
extern "rt:compiler/arc" {
  function bytesAdoptProbe as rawBytesAdoptProbe(unused: Int): Int
}

export function main(): Int {
  return rawBytesAdoptProbe(unused: 0)
}
