// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// LZW, as GIF speaks it: codes of a growing width, least significant bit first,
/// a clear code that resets the dictionary and an end code that stops it.
fn unlzw(
  data : BytesView,
  minimum : Int32,
  expected : Int32,
) -> FixedArray[Byte] raise @raster.Refused {
  let clear = 1 << minimum
  let end = clear + 1
  let prefix : FixedArray[Int32] = FixedArray::make(4096, 0)
  let suffix : FixedArray[Int32] = FixedArray::make(4096, 0)
  let first : FixedArray[Int32] = FixedArray::make(4096, 0)
  for index in 0..<clear {
    suffix[index] = index
    first[index] = index
  }
  let stack : FixedArray[Int32] = FixedArray::make(4096, 0)
  let out : FixedArray[Byte] = FixedArray::make(expected, b'\x00')
  let mut written = 0
  let bits = BitReader::new(data)
  let mut width = minimum + 1
  let mut next = end + 1
  let mut previous = -1
  while true {
    let code = bits.read(width)
    if code < 0 {
      break
    }
    if code == clear {
      width = minimum + 1
      next = end + 1
      previous = -1
      continue
    }
    if code == end {
      break
    }
    if code > next {
      raise @raster.Unexpected(
        at=bits.at(),
        got="a code of \{code}",
        want="a code below \{next}",
      )
    }
    let mut depth = 0
    let mut current = code
    if code == next {
      // The code that is about to be defined: the previous string plus its own
      // first symbol, which is the case a decoder must special-case.
      if previous < 0 {
        raise @raster.Unexpected(
          at=bits.at(),
          got="a code with nothing behind it",
          want="a string",
        )
      }
      stack[depth] = first[previous]
      depth = depth + 1
      current = previous
    }
    while current >= clear {
      if depth >= 4096 {
        raise @raster.Unexpected(
          at=bits.at(),
          got="a string that does not start",
          want="a prefix",
        )
      }
      stack[depth] = suffix[current]
      depth = depth + 1
      current = prefix[current]
    }
    stack[depth] = current
    depth = depth + 1
    while depth > 0 {
      depth = depth - 1
      if written < expected {
        out[written] = stack[depth].to_byte()
        written = written + 1
      }
    }
    if previous >= 0 && next < 4096 {
      prefix[next] = previous
      suffix[next] = current
      first[next] = first[previous]
      next = next + 1
      // The width grows the moment the next free code no longer fits: the
      // encoder adds the same entry at the same point, so both sides widen on
      // the same code.
      if next == 1 << width && width < 12 {
        width = width + 1
      }
    }
    previous = code
  }
  if written < expected {
    // A file that ends early leaves the rest of the rectangle as the palette's
    // first colour, which is what every viewer shows.
    let padding = out[0]
    let _ = padding
  }
  out
}

///|
/// A reader of codes packed least significant bit first.
priv struct BitReader {
  data : BytesView
  mut position : Int32
}

///|
fn BitReader::new(data : BytesView) -> BitReader {
  { data, position: 0, }
}

///|
fn BitReader::at(self : BitReader) -> Int32 {
  self.position / 8
}

///|
/// The next `width` bits, or -1 when the data has run out.
fn BitReader::read(self : BitReader, width : Int32) -> Int32 {
  if self.position + width > self.data.length() * 8 {
    return -1
  }
  let mut value = 0
  for bit in 0..<width {
    let at = self.position + bit
    let byte = self.data[at / 8].to_int()
    if ((byte >> (at % 8)) & 1) == 1 {
      value = value | (1 << bit)
    }
  }
  self.position = self.position + width
  value
}
