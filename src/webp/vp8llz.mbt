// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// An entropy-coded image, and everything above it.
fn decode_stream(
  reader : Bits,
  width : Int32,
  height : Int32,
  level0 : Bool,
  limits : @raster.Limits,
) -> Plane raise @raster.Refused {
  let mut xsize = width
  let ysize = height
  let transforms : Array[Transform] = []
  if level0 {
    while reader.bit() == 1 {
      match reader.take(2) {
        0 => {
          let bits = reader.take(3) + 2
          let block_width = subsample(xsize, bits)
          let block_height = subsample(ysize, bits)
          let sub = decode_stream(
            reader, block_width, block_height, false, limits,
          )

          transforms.push(Predictor(bits, block_width, sub.pixels))
        }
        1 => {
          let bits = reader.take(3) + 2
          let block_width = subsample(xsize, bits)
          let block_height = subsample(ysize, bits)
          let sub = decode_stream(
            reader, block_width, block_height, false, limits,
          )
          transforms.push(Color(bits, block_width, sub.pixels))
        }
        2 => transforms.push(SubtractGreen)
        _ => {
          let palette_size = reader.take(8) + 1
          let bits = if palette_size > 16 {
            0
          } else if palette_size > 4 {
            1
          } else if palette_size > 2 {
            2
          } else {
            3
          }
          let before = xsize
          xsize = subsample(xsize, bits)
          let sub = decode_stream(reader, palette_size, 1, false, limits)
          // The table is written as differences from the entry before it, so
          // that a ramp of colours costs a byte a step rather than three.
          let palette = sub.pixels.copy()
          for index in 1..<palette_size {
            palette[index] = add_pixels(palette[index], palette[index - 1])
          }
          transforms.push(Indexing(bits, before, palette_size, palette))
        }
      }
    }
  }
  let mut cache_bits = 0
  if reader.bit() == 1 {
    cache_bits = reader.take(4)
    if cache_bits < 1 || cache_bits > 11 {
      raise @raster.Unexpected(
        at=reader.at(),
        got="a colour cache of \{cache_bits} bits",
        want="one of one to eleven",
      )
    }
  }
  let cache_size = if cache_bits == 0 { 0 } else { 1 << cache_bits }
  // The group index travels in the entropy image's red and green channels, so
  // the image can name 65536 regions and is read as a picture like any other.
  let mut entropy : Plane? = None
  let mut prefix_bits = 0
  let mut groups = 1
  if level0 && reader.bit() == 1 {
    prefix_bits = reader.take(3) + 2
    let entropy_width = subsample(xsize, prefix_bits)
    let entropy_height = subsample(ysize, prefix_bits)
    let image = decode_stream(
      reader, entropy_width, entropy_height, false, limits,
    )
    let mut highest = 0
    for index in 0..<image.pixels.length() {
      let group = ((image.pixels[index] >> 8) & 0xFFFFU).reinterpret_as_int()
      if group > highest {
        highest = group
      }
    }
    groups = highest + 1
    entropy = Some(image)
  }
  let green_alphabet = 256 + 24 + cache_size
  let codes : Array[Huffman] = []
  for group in 0..<groups {
    ignore(group)
    codes.push(read_huffman_code(reader, green_alphabet))
    codes.push(read_huffman_code(reader, 256))
    codes.push(read_huffman_code(reader, 256))
    codes.push(read_huffman_code(reader, 256))
    codes.push(read_huffman_code(reader, 40))
  }
  let total = xsize * ysize
  if total < 0 || total > limits.pixels {
    raise @raster.OverLimit(limit=limits.pixels, got=total)
  }
  let pixels : FixedArray[UInt32] = FixedArray::make(total, 0U)
  let cache : FixedArray[UInt32] = FixedArray::make(
    if cache_size == 0 {
      1
    } else {
      cache_size
    },
    0U,
  )
  let mut position = 0
  while position < total {
    let group = if entropy is Some(image) {
      let x = position % xsize
      let y = position / xsize
      let at = (y >> prefix_bits) * image.width + (x >> prefix_bits)
      if at < image.pixels.length() {
        ((image.pixels[at] >> 8) & 0xFFFFU).reinterpret_as_int()
      } else {
        0
      }
    } else {
      0
    }
    let base = group * 5
    let symbol = codes[base].symbol(reader)
    if symbol < 256 {
      let red = codes[base + 1].symbol(reader)
      let blue = codes[base + 2].symbol(reader)
      let alpha = codes[base + 3].symbol(reader)
      if red > 255 || blue > 255 || alpha > 255 {
        raise @raster.Unexpected(
          at=reader.at(),
          got="a colour channel outside a byte",
          want="a byte",
        )
      }
      let argb = (alpha.reinterpret_as_uint() << 24) |
        (red.reinterpret_as_uint() << 16) |
        (symbol.reinterpret_as_uint() << 8) |
        blue.reinterpret_as_uint()
      pixels[position] = argb
      cache_put(cache, cache_bits, argb)
      position = position + 1
    } else if symbol < 280 {
      let length = value_of_code(symbol - 256, reader)
      let distance = distance_of(
        value_of_code(codes[base + 4].symbol(reader), reader),
        xsize,
      )
      if distance < 1 || distance > position {
        raise @raster.Unexpected(
          at=reader.at(),
          got="a copy from \{distance} pixels back",
          want="a copy from inside the picture",
        )
      }
      if position + length > total {
        raise @raster.Unexpected(
          at=reader.at(),
          got="a copy past the end",
          want="a copy that fits",
        )
      }
      for _ in 0..<length {
        let value = pixels[position - distance]
        pixels[position] = value
        cache_put(cache, cache_bits, value)
        position = position + 1
      }
    } else {
      let index = symbol - 280
      if index >= cache_size {
        raise @raster.Unexpected(
          at=reader.at(),
          got="a colour cache of \{cache_size} entries",
          want="an index inside it",
        )
      }
      let value = cache[index]
      pixels[position] = value
      cache_put(cache, cache_bits, value)
      position = position + 1
    }
  }
  let plane : Plane = { width: xsize, height: ysize, pixels, }
  let mut undone = plane
  let mut index = transforms.length() - 1
  while index >= 0 {
    undone = undo(undone, transforms[index])
    index = index - 1
  }
  undone
}

///|
/// Undo one transform, which is where the picture grows back to its real width.
fn undo(plane : Plane, transform : Transform) -> Plane {
  match transform {
    SubtractGreen => {
      for index in 0..<plane.pixels.length() {
        plane.pixels[index] = add_green(plane.pixels[index])
      }
      plane
    }
    Predictor(bits, data_width, data) => {
      predict(plane, bits, data_width, data)
      plane
    }
    Color(bits, data_width, data) => {
      decolour(plane, bits, data_width, data)
      plane
    }
    Indexing(bits, width, palette_size, palette) => {
      let per_byte = 1 << bits
      let index_bits = 8 >> bits
      let mask = (1 << index_bits) - 1
      let packed_width = plane.width
      let pixels : FixedArray[UInt32] = FixedArray::make(
        width * plane.height,
        0U,
      )
      for y in 0..<plane.height {
        for x in 0..<width {
          // Each pixel of the packed image is one byte of indices, in its
          // green channel: the other three are padding.
          let packed = plane.pixels[y * packed_width + x / per_byte]
          let byte = (packed >> 8) & 0xFFU
          let index = ((byte >> (x % per_byte * index_bits)) &
          mask.reinterpret_as_uint()).reinterpret_as_int()
          pixels[y * width + x] = if index < palette_size {
            palette[index]
          } else {
            0U
          }
        }
      }
      { width, height: plane.height, pixels, }
    }
  }
}

///|
/// The predictor: each block names how it expects its pixels to follow from
/// their neighbours, and the stored pixel is what the prediction missed by.
fn predict(
  plane : Plane,
  bits : Int32,
  data_width : Int32,
  data : FixedArray[UInt32],
) -> Unit {
  let width = plane.width
  for y in 0..<plane.height {
    for x in 0..<width {
      let at = y * width + x
      let block = (y >> bits) * data_width + (x >> bits)
      let mode = if block < data.length() {
        ((data[block] >> 8) & 0xFFU).reinterpret_as_int()
      } else {
        0
      }
      let left = if x > 0 { plane.pixels[at - 1] } else { 0U }
      let top = if y > 0 { plane.pixels[at - width] } else { 0U }
      let top_left = if x > 0 && y > 0 {
        plane.pixels[at - width - 1]
      } else {
        0U
      }
      let top_right = if y > 0 {
        if x + 1 < width {
          plane.pixels[at - width + 1]
        } else {
          // The rightmost column looks at the start of its own row, which has
          // already been reconstructed.
          plane.pixels[at - width - x]
        }
      } else {
        0U
      }
      let prediction = if x == 0 && y == 0 {
        0xFF000000U
      } else if y == 0 {
        left
      } else if x == 0 {
        top
      } else {
        predict_one(mode, left, top, top_left, top_right)
      }
      plane.pixels[at] = add_pixels(plane.pixels[at], prediction)
    }
  }
}

///|
/// The fourteen predictors, channel by channel: every one of them is a guess
/// that the next pixel resembles its neighbours, and the stored value is the
/// difference that makes the guess exact.
fn predict_one(
  mode : Int32,
  left : UInt32,
  top : UInt32,
  top_left : UInt32,
  top_right : UInt32,
) -> UInt32 {
  if mode == 0 {
    return 0xFF000000U
  }
  if mode == 1 {
    return left
  }
  if mode == 2 {
    return top
  }
  if mode == 3 {
    return top_right
  }
  if mode == 4 {
    return top_left
  }
  if mode == 11 {
    return select(left, top, top_left)
  }
  let channels : Array[UInt32] = []
  for shift in [0, 8, 16, 24] {
    let a = (left >> shift) & 0xFFU
    let b = (top >> shift) & 0xFFU
    let c = (top_left >> shift) & 0xFFU
    let d = (top_right >> shift) & 0xFFU
    let value = match mode {
      5 => average(average(a, d), b)
      6 => average(a, c)
      7 => average(a, b)
      8 => average(c, b)
      9 => average(b, d)
      10 => average(average(a, c), average(b, d))
      12 => clamp_add(a, b, c)
      13 => clamp_half(average(a, b), c)
      _ => a
    }
    channels.push(value)
  }
  channels[3] * 16_777_216 +
  channels[2] * 65_536 +
  channels[1] * 256 +
  channels[0]
}
