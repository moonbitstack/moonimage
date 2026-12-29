// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// One of the eleven counters of the head: a sixty-four-bit number, which no
/// chunk of a picture is large enough to need.
fn dwa_u64(writer : @wire.Writer, value : Int32) -> Unit {
  writer.u32_le(value)
  writer.u32_le(0)
}

///|
/// The averages of a chunk, split into two halves and differenced: the even
/// bytes first, then the odd ones, then each byte as its difference from the one
/// before it. Two neighbouring averages are close, so a table of small numbers
/// is what a coder makes of them.
fn dwa_deconstruct(words : Bytes) -> Bytes {
  let want = words.length()
  let half = (want + 1) / 2
  let split : FixedArray[Byte] = FixedArray::make(want, b'\x00')
  for i in 0..<want {
    if i % 2 == 0 {
      split[i / 2] = words[i]
    } else if half + i / 2 < want {
      split[half + i / 2] = words[i]
    }
  }
  let out : FixedArray[Byte] = FixedArray::make(want, b'\x00')
  out[0] = split[0]
  for i in 1..<want {
    let value = split[i].to_int() - split[i - 1].to_int() + 128
    out[i] = (value & 0xFF).to_byte()
  }
  Bytes::from_array(out.clamped_view())
}
