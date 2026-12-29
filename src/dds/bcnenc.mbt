// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A colour block: two endpoints of five, six and five bits, and two bits a
/// pixel choosing between the two and the two thirds of the way along.
fn colour_bytes(square : FixedArray[Byte]) -> FixedArray[Byte] {
  // The two colours of the block that are furthest apart, which is a better pair
  // to fit a line to than the corners of the box: the box has two of them for
  // one colour, and a block of red on black sits in a corner of it.
  let mut far_a = 0
  let mut far_b = 0
  let mut furthest = -1
  for i in 0..<16 {
    for j in (i + 1)..<16 {
      let dr = square[i * 4].to_int() - square[j * 4].to_int()
      let dg = square[i * 4 + 1].to_int() - square[j * 4 + 1].to_int()
      let db = square[i * 4 + 2].to_int() - square[j * 4 + 2].to_int()
      let distance = dr * dr + dg * dg + db * db
      if distance > furthest {
        furthest = distance
        far_a = i
        far_b = j
      }
    }
  }
  let mut first = pack565(
    square[far_a * 4].to_int(),
    square[far_a * 4 + 1].to_int(),
    square[far_a * 4 + 2].to_int(),
  )
  let mut second = pack565(
    square[far_b * 4].to_int(),
    square[far_b * 4 + 1].to_int(),
    square[far_b * 4 + 2].to_int(),
  )
  if first < second {
    let swap = first
    first = second
    second = swap
  }
  if first == second {
    // A block of one colour: the second endpoint steps down so that the block
    // stays in the four-colour mode, where every index means a colour.
    if first == 0xFFFF {
      second = 0
    } else {
      first = first + 1
    }
  }
  let palette = colour_palette(first, second)
  let out : FixedArray[Byte] = FixedArray::make(8, b'\x00')
  out[0] = (first & 0xFF).to_byte()
  out[1] = ((first >> 8) & 0xFF).to_byte()
  out[2] = (second & 0xFF).to_byte()
  out[3] = ((second >> 8) & 0xFF).to_byte()
  let mut bits = 0
  for i in 0..<16 {
    let red = square[i * 4].to_int()
    let green = square[i * 4 + 1].to_int()
    let blue = square[i * 4 + 2].to_int()
    let mut best = 0
    let mut closest = 1 << 30
    for index in 0..<4 {
      let dr = red - palette[index * 3]
      let dg = green - palette[index * 3 + 1]
      let db = blue - palette[index * 3 + 2]
      let distance = dr * dr + dg * dg + db * db
      if distance < closest {
        closest = distance
        best = index
      }
    }
    bits = bits | (best << (i * 2))
  }
  out[4] = (bits & 0xFF).to_byte()
  out[5] = ((bits >> 8) & 0xFF).to_byte()
  out[6] = ((bits >> 16) & 0xFF).to_byte()
  out[7] = ((bits >> 24) & 0xFF).to_byte()
  out
}

///|
/// A colour of eight bits a channel as five, six and five.
fn pack565(red : Int32, green : Int32, blue : Int32) -> Int32 {
  (red >> 3 << 11) | (green >> 2 << 5) | (blue >> 3)
}

///|
/// The four colours a block of two endpoints stands for, each as three bytes.
fn colour_palette(first : Int32, second : Int32) -> FixedArray[Int32] {
  let out : FixedArray[Int32] = FixedArray::make(12, 0)
  let r0 = (first >> 11) & 0x1F
  let g0 = (first >> 5) & 0x3F
  let b0 = first & 0x1F
  let r1 = (second >> 11) & 0x1F
  let g1 = (second >> 5) & 0x3F
  let b1 = second & 0x1F
  out[0] = (r0 << 3) | (r0 >> 2)
  out[1] = (g0 << 2) | (g0 >> 4)
  out[2] = (b0 << 3) | (b0 >> 2)
  out[3] = (r1 << 3) | (r1 >> 2)
  out[4] = (g1 << 2) | (g1 >> 4)
  out[5] = (b1 << 3) | (b1 >> 2)
  for channel in 0..<3 {
    out[6 + channel] = (2 * out[channel] + out[3 + channel]) / 3
    out[9 + channel] = (out[channel] + 2 * out[3 + channel]) / 3
  }
  out
}

///|
/// A block of one channel: two endpoints and three bits a pixel, over the six
/// values between them.
fn single_block(square : FixedArray[Byte], channel : Int32) -> FixedArray[Byte] {
  let mut high = 0
  let mut low = 255
  for i in 0..<16 {
    let value = square[i * 4 + channel].to_int()
    if value > high {
      high = value
    }
    if value < low {
      low = value
    }
  }
  if high == low {
    if high == 255 {
      low = 0
    } else {
      high = high + 1
    }
  }
  let palette : FixedArray[Int32] = FixedArray::make(8, 0)
  palette[0] = high
  palette[1] = low
  for i in 2..<8 {
    palette[i] = ((8 - i) * high + (i - 1) * low) / 7
  }
  let out : FixedArray[Byte] = FixedArray::make(8, b'\x00')
  out[0] = high.to_byte()
  out[1] = low.to_byte()
  // Sixteen indices of three bits are forty-eight bits, which is more than a
  // thirty-two-bit word holds: they are packed in a sixty-four-bit one.
  let mut bits = 0L
  for i in 0..<16 {
    let value = square[i * 4 + channel].to_int()
    let mut best = 0
    let mut closest = 1 << 30
    for index in 0..<8 {
      let distance = (value - palette[index]).abs()
      if distance < closest {
        closest = distance
        best = index
      }
    }
    bits = bits | (best.to_int64() << (i * 3))
  }
  for at in 2..<8 {
    let shift = (at - 2) * 8
    out[at] = ((bits >> shift) & 0xFFL).to_int().to_byte()
  }
  out
}

///|
/// The alpha of a BC2 block: four bits a pixel, straight through, without an
/// endpoint to interpolate between.
fn raw_alpha_block(square : FixedArray[Byte]) -> FixedArray[Byte] {
  let out : FixedArray[Byte] = FixedArray::make(8, b'\x00')
  for i in 0..<8 {
    let first = square[i * 2 * 4 + 3].to_int() >> 4
    let second = square[(i * 2 + 1) * 4 + 3].to_int() >> 4
    out[i] = (first | (second << 4)).to_byte()
  }
  out
}
