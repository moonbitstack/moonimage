// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Writing a VP8 key frame.
//
// A key frame is one picture and nothing before it: every macroblock is
// predicted from the ones above and to the left of it in the same frame, so a
// decoder needs no state to start. That is what makes an intra frame writer a
// page of arithmetic rather than a codec — there is no motion to search for and
// nothing to choose between but four predictors.
//
// What the frame is made of: a header of probabilities and quantiser steps, a
// partition of modes, and a partition of coefficients. Both partitions are
// arithmetic-coded at the probabilities the header declares, which is why the
// writer below has a boolean coder of its own.
//
// The encoder reconstructs as it goes, because the next macroblock predicts from
// this one: the residual is transformed, quantised, dequantised and added back
// to the prediction, and it is the added-back picture — not the original — that
// the macroblock to the right predicts from.

// ---------------------------------------------------------------------------
// The boolean coder

///|
/// The arithmetic coder the partitions are written with.
///
/// `low` holds the value so far, `range` the width of the interval, and `count`
/// how many bits of the value are not written yet: negative while the value is
/// still being assembled, which is what lets a carry reach back into bytes
/// already in the output.
priv struct BoolWriter {
  out : Array[Byte]
  mut low : UInt32
  mut range : UInt32
  mut count : Int32
}

///|
fn BoolWriter::new() -> BoolWriter {
  { out: [], low: 0, range: 255, count: -24, }
}

///|
/// How far a range has to be shifted to bring it back above one hundred and
/// twenty-eight.
fn shift_for(range : Int32) -> Int32 {
  let mut value = range
  let mut shift = 0
  while value < 128 {
    value = value << 1
    shift = shift + 1
  }
  shift
}

///|
/// One bit at `probability/256` of being zero, which is the same arithmetic the
/// reader runs backwards.
fn BoolWriter::put(self : BoolWriter, bit : Int32, probability : Int32) -> Unit {
  let mut range = self.range
  let mut low = self.low
  let mut count = self.count
  let split = 1U + (((range - 1U) * probability.reinterpret_as_uint()) >> 8)
  range = split
  if bit != 0 {
    low = low + split
    range = self.range - split
  }
  let mut shift = shift_for(range.reinterpret_as_int())
  range = range << shift
  count = count + shift
  if count >= 0 {
    let offset = shift - count
    if offset > 0 && ((low << (offset - 1)) & 0x80000000U) != 0 {
      // The value ran past the byte that was being assembled: the carry goes
      // back through the bytes already written, turning each 0xFF into a zero
      // until it finds one it can add to.
      let mut at = self.out.length() - 1
      while at >= 0 && self.out[at] == b'\xFF' {
        self.out[at] = b'\x00'
        at = at - 1
      }
      if at >= 0 {
        self.out[at] = (self.out[at].to_int() + 1).to_byte()
      }
    }
    let byte = ((low >> (24 - offset)) & 0xFFU).reinterpret_as_int()
    self.out.push(byte.to_byte())
    low = low << offset
    shift = count
    low = low & 0xFFFFFFU
    count = count - 8
  }
  low = low << shift
  self.low = low
  self.range = range
  self.count = count
}

///|
/// The bits still held in the coder: thirty-two zeroes at even odds, which is
/// what flushes the window.
fn BoolWriter::finish(self : BoolWriter) -> Bytes {
  for _ in 0..<32 {
    self.put(0, 128)
  }
  Bytes::from_array(self.out[:])
}

// ---------------------------------------------------------------------------
// The transforms, forwards

///|
/// The four-point transform one axis at a time, which is the transpose of the
/// inverse the reader runs: the same butterflies with the coefficients in the
/// other order, and a halving at the end because two passes of four points are
/// twice the scale the inverse expects.
fn forward_row(
  x : FixedArray[Int32],
  at : Int32,
  out : FixedArray[Int32],
  to : Int32,
) -> Unit {
  let a = x[at]
  let b = x[at + 1]
  let c = x[at + 2]
  let d = x[at + 3]
  out[to] = a + b + c + d
  out[to + 1] = mul1(a) + mul2(b) - mul2(c) - mul1(d)
  out[to + 2] = a - b - c + d
  out[to + 3] = mul2(a) - mul1(b) + mul1(c) - mul2(d)
}

///|
/// The forward four-by-four transform of a residual, down the columns and then
/// across the rows.
fn forward4x4(
  residual : FixedArray[Int32],
  out : FixedArray[Int32],
  to : Int32,
) -> Unit {
  let column : FixedArray[Int32] = FixedArray::make(4, 0)
  let result : FixedArray[Int32] = FixedArray::make(4, 0)
  let tmp : FixedArray[Int32] = FixedArray::make(16, 0)
  for c in 0..<4 {
    column[0] = residual[c]
    column[1] = residual[4 + c]
    column[2] = residual[8 + c]
    column[3] = residual[12 + c]
    forward_row(column, 0, result, 0)
    for r in 0..<4 {
      tmp[4 * r + c] = result[r]
    }
  }
  for r in 0..<4 {
    forward_row(tmp, 4 * r, result, 0)
    for i in 0..<4 {
      // Two passes of four points are four times the scale of one, and the
      // inverse divides by eight; the halving here is the difference.
      out[to + 4 * r + i] = (result[i] + 1) >> 1
    }
  }
}

///|
/// The forward Walsh-Hadamard of the sixteen averages of a macroblock, which is
/// the inverse of what the reader applies to place them.
fn forward_wht(dc : FixedArray[Int32]) -> Unit {
  let tmp : FixedArray[Int32] = FixedArray::make(16, 0)
  let out : FixedArray[Int32] = FixedArray::make(16, 0)
  for i in 0..<4 {
    let a = dc[i]
    let b = dc[4 + i]
    let c = dc[8 + i]
    let d = dc[12 + i]
    tmp[i] = a + b + c + d
    tmp[4 + i] = a + b - c - d
    tmp[8 + i] = a - b - c + d
    tmp[12 + i] = a - b + c - d
  }
  for i in 0..<4 {
    let a = tmp[4 * i]
    let b = tmp[4 * i + 1]
    let c = tmp[4 * i + 2]
    let d = tmp[4 * i + 3]
    out[4 * i] = (a + b + c + d + 1) >> 1
    out[4 * i + 1] = (a + b - c - d + 1) >> 1
    out[4 * i + 2] = (a - b - c + d + 1) >> 1
    out[4 * i + 3] = (a - b + c - d + 1) >> 1
  }
  for i in 0..<16 {
    dc[i] = out[i]
  }
}

// ---------------------------------------------------------------------------
// Quantisation

///|
/// A coefficient as the level the entropy coder carries: the nearest step, with
/// the sign kept apart.
fn quantise(value : Int32, step : Int32) -> Int32 {
  let magnitude = value.abs()
  let level = (magnitude + (step >> 1)) / step
  if value < 0 {
    -level
  } else {
    level
  }
}

// ---------------------------------------------------------------------------
// The frame

///|
/// The picture as a lossy WebP.
///
/// `quality` runs from nought, which is a mosaic of the picture's largest
/// shapes, to a hundred, which keeps every coefficient; seventy-five is what the
/// format's own tools call the default. A picture with alpha is written as a
/// lossy colour plane and a lossless alpha plane, which is how the container
/// carries the two: the alpha of a lossy WebP is never lossy.
pub fn encode_lossy(image : @raster.Image, quality? : Int32) -> Bytes {
  let quality = clamp(quality.unwrap_or(75), 0, 100)
  // The quantiser index runs the other way: nought is every coefficient.
  let qi = clamp((100 - quality) * 127 / 100, 0, 127)
  let header = BoolWriter::new()
  let tokens = BoolWriter::new()
  let frame = Frame::new(image.width, image.height)
  frame.y1dc[0] = dc_quant[qi]
  frame.y1ac[0] = ac_quant[qi]
  frame.y2dc[0] = dc_quant[qi] * 2
  let y2ac = (ac_quant[qi] * 101581) >> 16
  frame.y2ac[0] = if y2ac < 8 { 8 } else { y2ac }
  frame.uvdc[0] = dc_quant[clamp(qi, 0, 117)]
  frame.uvac[0] = ac_quant[qi]
  for i in 1..<4 {
    frame.y1dc[i] = frame.y1dc[0]
    frame.y1ac[i] = frame.y1ac[0]
    frame.y2dc[i] = frame.y2dc[0]
    frame.y2ac[i] = frame.y2ac[0]
    frame.uvdc[i] = frame.uvdc[0]
    frame.uvac[i] = frame.uvac[0]
  }
  for i in 0..<(4 * 8 * 3 * 11) {
    frame.probs[i] = default_coeff_probs[i]
  }
  write_header(header, qi)
  encode_macroblocks(image, frame, header, tokens)
  let first = header.finish()
  let second = tokens.finish()
  let file = @wire.Writer::new()
  // The frame tag: a key frame, profile nought, for display, and the length of
  // the partition that holds the header and the modes.
  let tag = (first.length() << 5) | 0x10
  file.u8(tag & 0xFF)
  file.u8((tag >> 8) & 0xFF)
  file.u8((tag >> 16) & 0xFF)
  file.bytes(b"\x9D\x01\x2A")
  file.u16_le(image.width)
  file.u16_le(image.height)
  file.bytes(first)
  file.bytes(second)
  let payload = file.to_bytes()
  let chunks : Array[(String, Bytes)] = []
  if image.format.has_alpha() {
    let extended = @wire.Writer::new()
    extended.u8(0x10)
    extended.zeros(3)
    extended.u24_le(image.width - 1)
    extended.u24_le(image.height - 1)
    chunks.push(("VP8X", extended.to_bytes()))
    // The alpha plane as it came: one byte a pixel, which is the one shape of
    // the chunk every reader takes.
    let alpha = @wire.Writer::new()
    alpha.u8(0)
    let rgba = image.convert(@raster.PixelFormat::Rgba8)
    for i in 0..<(image.width * image.height) {
      alpha.u8(rgba.pixels[i * 4 + 3].to_int())
    }
    chunks.push(("ALPH", alpha.to_bytes()))
  }
  chunks.push(("VP8 ", payload))
  write_riff(chunks)
}

///|
/// The frame header: no segmentation, no loop filter, one token partition, the
/// quantiser index, and the default coefficient probabilities.
fn write_header(header : BoolWriter, qi : Int32) -> Unit {
  header.put(0, 128) // the colour space, which is BT.601
  header.put(0, 128) // clamping, which no decoder has to honour
  header.put(0, 128) // segmentation off
  header.put(0, 128) // the normal loop filter
  write_literal(header, 0, 6)
  write_literal(header, 0, 3)
  header.put(0, 128) // no per-reference filter adjustment
  write_literal(header, 0, 2) // one token partition
  write_literal(header, qi, 7)
  for _ in 0..<5 {
    header.put(0, 128) // no quantiser deltas
  }
  header.put(1, 128) // refresh the probabilities, which a key frame always does
  for i in 0..<(4 * 8 * 3 * 11) {
    header.put(0, coeff_update[i])
  }
  header.put(0, 128) // no skip flag, so every macroblock carries its residue
}

///|
fn write_literal(writer : BoolWriter, value : Int32, bits : Int32) -> Unit {
  for i in 0..<bits {
    writer.put((value >> (bits - 1 - i)) & 1, 128)
  }
}
