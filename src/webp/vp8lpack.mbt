// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The prefix code for a length or a distance: which code names it, and the
/// extra bits that finish it.
fn code_for(value : Int32) -> (Int32, Int32, Int32) {
  if value <= 4 {
    return (value - 1, 0, 0)
  }
  for code in 4..<40 {
    let extra = (code - 2) >> 1
    let offset = (2 + (code & 1)) << extra
    if value - 1 >= offset && value - 1 < offset + (1 << extra) {
      return (code, value - 1 - offset, extra)
    }
  }
  (39, 0, 0)
}

///|
/// The distance code for a distance, preferring the two-dimensional places,
/// which cost fewer bits than the number they stand for.
fn distance_code(distance : Int32, width : Int32) -> Int32 {
  let places = distance_places()
  for index in 0..<places.length() {
    let place = places[index]
    if place.0 + place.1 * width == distance {
      return index + 1
    }
  }
  distance + 120
}

///|
/// One thing to encode: a literal pixel, or a run copied from behind.
priv enum Op {
  Literal(UInt32)
  Copy(Int32, Int32)
}

///|
/// The ops for a picture, with repeats found by a hash of the pixel value.
fn ops_of(pixels : FixedArray[UInt32]) -> Array[Op] {
  let ops : Array[Op] = []
  let table = @hashmap.HashMap::HashMap([], capacity=4096)
  let total = pixels.length()
  let mut position = 0
  while position < total {
    let key = pixels[position]
    let mut best = 0
    let mut best_at = -1
    match table.get(key) {
      Some(at) =>
        if position - at > 0 {
          let mut run = 0
          while position + run < total &&
                run < 4096 &&
                pixels[at + run] == pixels[position + run] {
            run = run + 1
          }
          // A copy of two is no shorter than two literals, and a copy of three
          // pays for itself.
          if run >= 3 {
            best = run
            best_at = at
          }
        }
      None => ()
    }
    if best_at >= 0 && best >= 3 {
      ops.push(Copy(best, position - best_at))
      // Remember the start of the run so a later repeat can find it.
      table.set(pixels[position], position)
      position = position + best
    } else {
      ops.push(Literal(key))
      table.set(key, position)
      position = position + 1
    }
  }
  ops
}

///|
/// The image as a VP8L payload.
pub fn encode_lossless(image : @raster.Image) -> Bytes {
  let source = image.convert(@raster.PixelFormat::Rgba8)
  let width = source.width
  let height = source.height
  let total = width * height
  let pixels : FixedArray[UInt32] = FixedArray::make(total, 0U)
  let mut uses_alpha = false
  for index in 0..<total {
    let at = index * 4
    let alpha = source.pixels[at + 3].to_int()
    if alpha != 255 {
      uses_alpha = true
    }
    pixels[index] = (alpha.reinterpret_as_uint() << 24) |
      (source.pixels[at].to_int().reinterpret_as_uint() << 16) |
      (source.pixels[at + 1].to_int().reinterpret_as_uint() << 8) |
      source.pixels[at + 2].to_int().reinterpret_as_uint()
  }
  let writer = BitWriter::new()
  writer.put(0x2F, 8)
  writer.put(width - 1, 14)
  writer.put(height - 1, 14)
  writer.put(if uses_alpha { 1 } else { 0 }, 1)
  writer.put(0, 3)
  encode_stream(writer, pixels, width, height, true)
  writer.to_bytes()
}

///|
/// One entropy-coded image, which is the whole file when it is the outermost
/// one and a transform's own data when it is not.
fn encode_stream(
  writer : BitWriter,
  pixels : FixedArray[UInt32],
  width : Int32,
  height : Int32,
  level0 : Bool,
) -> Unit {
  let mut data = pixels
  if level0 {
    // A block is four pixels on a small picture and sixteen on a large one: the
    // predictor is only worth a mode of its own where there is room for one.
    let bits = if width >= 128 && height >= 128 {
      5
    } else if width >= 64 && height >= 64 {
      4
    } else if width >= 32 && height >= 32 {
      3
    } else {
      2
    }
    let block_width = subsample(width, bits)
    let block_height = subsample(height, bits)
    let modes = choose_modes(
      pixels, width, height, bits, block_width, block_height,
    )
    data = residuals(pixels, width, height, bits, block_width, modes)
    writer.put(1, 1)
    writer.put(0, 2)
    writer.put(bits - 2, 3)
    encode_stream(writer, modes, block_width, block_height, false)
    // The loop that reads transforms ends on a zero bit.
    writer.put(0, 1)
  }
  // No colour cache.
  writer.put(0, 1)
  if level0 {
    // One prefix code group for the whole picture.
    writer.put(0, 1)
  }
  write_image(writer, data, width)
}

///|
fn smaller(left : Int32, right : Int32) -> Int32 {
  if left < right {
    left
  } else {
    right
  }
}

///|
/// The modes the predictor transform may use. Opaque black is left out: a block
/// that predicts itself black is a block that should not have a predictor.
fn candidate_modes() -> Array[Int32] {
  [1, 2, 4, 7, 8, 11, 12, 13]
}

///|
/// The mode for each block: whichever one leaves the smallest residuals.
fn choose_modes(
  pixels : FixedArray[UInt32],
  width : Int32,
  height : Int32,
  bits : Int32,
  block_width : Int32,
  block_height : Int32,
) -> FixedArray[UInt32] {
  let modes : FixedArray[UInt32] = FixedArray::make(
    block_width * block_height,
    0U,
  )
  for block_y in 0..<block_height {
    for block_x in 0..<block_width {
      let x0 = block_x << bits
      let y0 = block_y << bits
      let x1 = smaller(x0 + (1 << bits), width)
      let y1 = smaller(y0 + (1 << bits), height)
      let mut best_mode = 1
      let mut best_cost = 1 << 30
      for mode in candidate_modes() {
        let mut cost = 0
        for y in y0..<y1 {
          for x in x0..<x1 {
            let prediction = predict_at(pixels, width, height, x, y, mode)
            cost = cost + residual_cost(pixels[y * width + x], prediction)
            if cost >= best_cost {
              // No need to look further in this block.
              break
            }
          }
          if cost >= best_cost {
            break
          }
        }
        if cost < best_cost {
          best_cost = cost
          best_mode = mode
        }
      }
      modes[block_y * block_width + block_x] = 0xFF000000U |
        (best_mode.reinterpret_as_uint() << 8)
    }
  }
  modes
}

///|
/// How far a pixel is from its prediction, summed over the four channels.
fn residual_cost(pixel : UInt32, prediction : UInt32) -> Int32 {
  let mut cost = 0
  for shift in [0, 8, 16, 24] {
    let difference = (
        ((pixel >> shift) & 0xFFU) + 256U - ((prediction >> shift) & 0xFFU)
      ) &
      0xFFU
    let steps = difference.reinterpret_as_int()
    cost = cost + smaller(steps, 256 - steps)
  }
  cost
}

///|
/// The prediction the decoder will make for a pixel, from the pixels around it.
fn predict_at(
  pixels : FixedArray[UInt32],
  width : Int32,
  height : Int32,
  x : Int32,
  y : Int32,
  mode : Int32,
) -> UInt32 {
  if x == 0 && y == 0 {
    return 0xFF000000U
  }
  let left = if x > 0 { pixels[y * width + x - 1] } else { 0U }
  if y == 0 {
    return left
  }
  let top = pixels[(y - 1) * width + x]
  if x == 0 {
    return top
  }
  let top_left = pixels[(y - 1) * width + x - 1]
  let top_right = if x + 1 < width {
    pixels[(y - 1) * width + x + 1]
  } else {
    pixels[(y - 1) * width]
  }
  ignore(height)
  predict_one(mode, left, top, top_left, top_right)
}

///|
/// The image with each pixel replaced by what its block's prediction missed by.
fn residuals(
  pixels : FixedArray[UInt32],
  width : Int32,
  height : Int32,
  bits : Int32,
  block_width : Int32,
  modes : FixedArray[UInt32],
) -> FixedArray[UInt32] {
  let out : FixedArray[UInt32] = FixedArray::make(width * height, 0U)
  for y in 0..<height {
    for x in 0..<width {
      let block = (y >> bits) * block_width + (x >> bits)
      let mode = ((modes[block] >> 8) & 0xFFU).reinterpret_as_int()
      let prediction = predict_at(pixels, width, height, x, y, mode)
      out[y * width + x] = subtract_pixels(pixels[y * width + x], prediction)
    }
  }
  out
}

///|
/// A pixel minus a pixel, channel by channel, without a borrow between them.
fn subtract_pixels(pixel : UInt32, prediction : UInt32) -> UInt32 {
  let a = (((pixel >> 24) & 0xFFU) + 256U - ((prediction >> 24) & 0xFFU)) &
    0xFFU
  let r = (((pixel >> 16) & 0xFFU) + 256U - ((prediction >> 16) & 0xFFU)) &
    0xFFU
  let g = (((pixel >> 8) & 0xFFU) + 256U - ((prediction >> 8) & 0xFFU)) & 0xFFU
  let b = ((pixel & 0xFFU) + 256U - (prediction & 0xFFU)) & 0xFFU
  (a << 24) | (r << 16) | (g << 8) | b
}
