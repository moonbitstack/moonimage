// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// One block: transform, quantise, and write the coefficients.
fn encode_block(
  bits : JpegBits,
  block : FixedArray[Double],
  samples : FixedArray[Double],
  quant : Array[Int32],
  dc : Codes,
  ac : Codes,
  previous : Int32,
) -> Int32 {
  for index in 0..<64 {
    block[index] = samples[index]
  }
  forward_dct(block)
  let quantised : FixedArray[Int32] = FixedArray::make(64, 0)
  for k in 0..<64 {
    let at = zigzag_order[k]
    let scaled = block[at] / quant[at].to_double()
    quantised[k] = if scaled < 0.0 {
      (scaled - 0.5).to_int()
    } else {
      (scaled + 0.5).to_int()
    }
  }
  // A baseline file has codes for magnitudes up to ten bits and a DC difference
  // of eleven; a value beyond that has no code at all, so it is clamped rather
  // than written as a symbol the table does not have.
  for k in 1..<64 {
    if quantised[k] > 1023 {
      quantised[k] = 1023
    } else if quantised[k] < -1023 {
      quantised[k] = -1023
    }
  }
  let mut difference = quantised[0] - previous
  if difference > 2047 {
    difference = 2047
  } else if difference < -2047 {
    difference = -2047
  }
  quantised[0] = previous + difference
  let size = magnitude(difference)
  write_code(bits, dc, size)
  if size > 0 {
    bits.write(if difference < 0 { difference - 1 } else { difference }, size)
  }
  let mut run = 0
  for k in 1..<64 {
    let value = quantised[k]
    if value == 0 {
      run = run + 1
      continue
    }
    while run > 15 {
      write_code(bits, ac, 0xF0)
      run = run - 16
    }
    let length = magnitude(value)
    write_code(bits, ac, (run << 4) | length)
    bits.write(if value < 0 { value - 1 } else { value }, length)
    run = 0
  }
  if run > 0 {
    write_code(bits, ac, 0x00)
  }
  quantised[0]
}

///|
/// How many bits the magnitude of a value needs.
fn magnitude(value : Int32) -> Int32 {
  let mut magnitude = if value < 0 { -value } else { value }
  let mut size = 0
  while magnitude > 0 {
    magnitude = magnitude >> 1
    size = size + 1
  }
  size
}

///|
/// A Huffman table as codes, so that writing a symbol is a lookup.
priv struct Codes {
  values : FixedArray[Int32]
  lengths : FixedArray[Int32]
}

///|
fn codes_of(counts : Array[Int32], symbols : Array[Int32]) -> Codes {
  let values : FixedArray[Int32] = FixedArray::make(256, 0)
  let lengths : FixedArray[Int32] = FixedArray::make(256, 0)
  let mut code = 0
  let mut index = 0
  for length in 1..<=16 {
    for _ in 0..<counts[length - 1] {
      if index < symbols.length() {
        values[symbols[index]] = code
        lengths[symbols[index]] = length
      }
      index = index + 1
      code = code + 1
    }
    code = code << 1
  }
  { values, lengths, }
}

///|
fn write_code(bits : JpegBits, table : Codes, symbol : Int32) -> Unit {
  let length = table.lengths[symbol]
  if length > 0 {
    bits.write(table.values[symbol], length)
  }
}

///|
/// Bits, written the way JPEG wants them: most significant first, with a zero
/// byte after every 0xFF so that the stream cannot look like a marker.
priv struct JpegBits {
  buffer : @buffer.Buffer
  mut bits : Int32
  mut count : Int32
}

///|
fn JpegBits::new() -> JpegBits {
  { buffer: @buffer.Buffer::Buffer(), bits: 0, count: 0, }
}

///|
fn JpegBits::write(self : JpegBits, value : Int32, size : Int32) -> Unit {
  if size <= 0 {
    return
  }
  let mut index = size - 1
  while index >= 0 {
    self.bits = (self.bits << 1) | ((value >> index) & 1)
    self.count = self.count + 1
    if self.count == 8 {
      self.flush()
    }
    index = index - 1
  }
}

///|
fn JpegBits::flush(self : JpegBits) -> Unit {
  let byte = self.bits & 0xFF
  self.buffer.write_byte(byte.to_byte())
  if byte == 0xFF {
    self.buffer.write_byte(b'\x00')
  }
  self.bits = 0
  self.count = 0
}

///|
fn JpegBits::to_bytes(self : JpegBits) -> Bytes {
  if self.count > 0 {
    self.bits = self.bits << (8 - self.count)
    self.flush()
  }
  self.buffer.to_bytes()
}

///|
/// The forward cosine transform, separable and in floating point.
fn forward_dct(block : FixedArray[Double]) -> Unit {
  let temp : FixedArray[Double] = FixedArray::make(64, 0.0)
  for y in 0..<8 {
    for u in 0..<8 {
      let mut total = 0.0
      for x in 0..<8 {
        total = total + block[y * 8 + x] * cosine(x, u)
      }
      temp[y * 8 + u] = total * scale(u) * 0.5
    }
  }
  for u in 0..<8 {
    for v in 0..<8 {
      let mut total = 0.0
      for y in 0..<8 {
        total = total + temp[y * 8 + u] * cosine(y, v)
      }
      block[v * 8 + u] = total * scale(v) * 0.5
    }
  }
}
