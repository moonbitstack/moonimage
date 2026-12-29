// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// One four-by-four square.
fn decode_block(
  bytes : BytesView,
  at : Int32,
  block : Block,
  out : FixedArray[Byte],
  width : Int32,
  height : Int32,
  left : Int32,
  top : Int32,
) -> Unit {
  let colour_at = match block {
    Bc2 | Bc3 => at + 8
    _ => at
  }
  let alpha_at = match block {
    Bc2 | Bc3 => at
    _ => at
  }
  let pixel = block_format(block).bytes()
  if block == Bc7 {
    let colours = decode_bc7(bytes, at)
    for y in 0..<4 {
      for x in 0..<4 {
        let px = left + x
        let py = top + y
        if px < width && py < height {
          let to = (py * width + px) * pixel
          let from = (y * 4 + x) * 4
          out[to] = colours[from]
          out[to + 1] = colours[from + 1]
          out[to + 2] = colours[from + 2]
          out[to + 3] = colours[from + 3]
        }
      }
    }
    return
  }
  if block == Bc6h || block == Bc6hSigned {
    let halves = decode_bc6h(bytes, at, block == Bc6hSigned)
    for y in 0..<4 {
      for x in 0..<4 {
        let px = left + x
        let py = top + y
        if px < width && py < height {
          let to = (py * width + px) * pixel
          let from = (y * 4 + x) * 3
          for channel in 0..<3 {
            @raster.put_float(
              out,
              to + channel * 4,
              @raster.half_to_float(halves[from + channel]),
            )
          }
          // The format has no alpha, so a pixel is as opaque as one can be.
          @raster.put_float(out, to + 12, 1.0)
        }
      }
    }
    return
  }
  if block == Bc4 || block == Bc5 {
    let red = channel_block(bytes, alpha_at)
    let green = if block == Bc5 {
      channel_block(bytes, alpha_at + 8)
    } else {
      red
    }
    for y in 0..<4 {
      for x in 0..<4 {
        let px = left + x
        let py = top + y
        if px < width && py < height {
          let to = (py * width + px) * pixel
          out[to] = red[y * 4 + x]
          if block == Bc5 {
            out[to + 1] = green[y * 4 + x]
            out[to + 2] = b'\x00'
          }
        }
      }
    }
    return
  }
  // Only BC1 has the three-colour form with a transparent entry: a BC2 or BC3
  // colour block is four colours whatever its endpoints are, because the alpha
  // is in the block beside it.
  let colours = colour_block(bytes, colour_at, block == Bc1)
  let alpha = if block == Bc3 {
    channel_block(bytes, alpha_at)
  } else {
    FixedArray::make(16, b'\xFF')
  }
  for y in 0..<4 {
    for x in 0..<4 {
      let px = left + x
      let py = top + y
      if px < width && py < height {
        let (r, g, b, a) = colours[y * 4 + x]
        let to = (py * width + px) * 4
        out[to] = r
        out[to + 1] = g
        out[to + 2] = b
        out[to + 3] = match block {
          Bc2 => alpha_four_bits(bytes, alpha_at, x, y)
          Bc3 => alpha[y * 4 + x]
          _ => a
        }
      }
    }
  }
}

///|
/// The colours of a BC1 block and the two bits a pixel that pick one.
///
/// The two forms differ in what the third and fourth entries are: more colour
/// when the first endpoint is the larger, and in the other form the average
/// plus a transparent black, which is how a cut-out sprite is stored.
fn colour_block(
  bytes : BytesView,
  at : Int32,
  punch_through : Bool,
) -> FixedArray[(Byte, Byte, Byte, Byte)] {
  let first = be16(bytes, at)
  let second = be16(bytes, at + 2)
  let c0 = (
    expand5((first >> 11) & 0x1F),
    expand6((first >> 5) & 0x3F),
    expand5(first & 0x1F),
  )
  let c1 = (
    expand5((second >> 11) & 0x1F),
    expand6((second >> 5) & 0x3F),
    expand5(second & 0x1F),
  )
  let base : FixedArray[(Byte, Byte, Byte, Byte)] = FixedArray::make(
    4,
    (b'\x00', b'\x00', b'\x00', b'\xFF'),
  )
  base[0] = (c0.0, c0.1, c0.2, b'\xFF')
  base[1] = (c1.0, c1.1, c1.2, b'\xFF')
  if first > second || !punch_through {
    base[2] = (
      ((c0.0.to_int() * 2 + c1.0.to_int()) / 3).to_byte(),
      ((c0.1.to_int() * 2 + c1.1.to_int()) / 3).to_byte(),
      ((c0.2.to_int() * 2 + c1.2.to_int()) / 3).to_byte(),
      b'\xFF',
    )
    base[3] = (
      ((c0.0.to_int() + c1.0.to_int() * 2) / 3).to_byte(),
      ((c0.1.to_int() + c1.1.to_int() * 2) / 3).to_byte(),
      ((c0.2.to_int() + c1.2.to_int() * 2) / 3).to_byte(),
      b'\xFF',
    )
  } else {
    base[2] = (
      ((c0.0.to_int() + c1.0.to_int()) / 2).to_byte(),
      ((c0.1.to_int() + c1.1.to_int()) / 2).to_byte(),
      ((c0.2.to_int() + c1.2.to_int()) / 2).to_byte(),
      b'\xFF',
    )
    base[3] = (b'\x00', b'\x00', b'\x00', b'\x00')
  }
  let picks = le32(bytes, at + 4)
  let pixels : FixedArray[(Byte, Byte, Byte, Byte)] = FixedArray::make(
    16,
    (b'\x00', b'\x00', b'\x00', b'\xFF'),
  )
  for y in 0..<4 {
    for x in 0..<4 {
      pixels[y * 4 + x] = base[(picks >> ((y * 4 + x) * 2)) & 0x3]
    }
  }
  pixels
}

///|
/// The two endpoints of a channel block and the three bits a sample that pick
/// between them, which is how BC3's alpha and all of BC4 is stored.
fn channel_block(bytes : BytesView, at : Int32) -> FixedArray[Byte] {
  let a0 = bytes[at].to_int()
  let a1 = bytes[at + 1].to_int()
  let steps : FixedArray[Int32] = FixedArray::make(8, 0)
  steps[0] = a0
  steps[1] = a1
  if a0 > a1 {
    for i in 0..<6 {
      steps[2 + i] = ((6 - i) * a0 + (1 + i) * a1) / 7
    }
  } else {
    for i in 0..<4 {
      steps[2 + i] = ((4 - i) * a0 + (1 + i) * a1) / 5
    }
    steps[6] = 0
    steps[7] = 255
  }
  let out : FixedArray[Byte] = FixedArray::make(16, b'\x00')
  // Sixteen three-bit indices in six bytes, little endian.
  let mut packed : Int64 = 0L
  for i in 0..<6 {
    packed = packed | (bytes[at + 2 + i].to_int64() << (8 * i))
  }
  for i in 0..<16 {
    let index = ((packed >> (i * 3)) & 7L).to_int()
    out[i] = steps[index].to_byte()
  }
  out
}

///|
fn alpha_four_bits(bytes : BytesView, at : Int32, x : Int32, y : Int32) -> Byte {
  let row = y * 2 + x / 2
  let value = bytes[at + row].to_int()
  let nibble = if x % 2 == 0 { value & 0xF } else { value >> 4 }
  (nibble * 17).to_byte()
}

///|
fn expand5(value : Int32) -> Byte {
  ((value << 3) | (value >> 2)).to_byte()
}

///|
fn expand6(value : Int32) -> Byte {
  ((value << 2) | (value >> 4)).to_byte()
}

///|
fn be16(bytes : BytesView, at : Int32) -> Int32 {
  bytes[at].to_int() | (bytes[at + 1].to_int() << 8)
}

///|
fn le32(bytes : BytesView, at : Int32) -> Int32 {
  bytes[at].to_int() |
  (bytes[at + 1].to_int() << 8) |
  (bytes[at + 2].to_int() << 16) |
  (bytes[at + 3].to_int() << 24)
}
