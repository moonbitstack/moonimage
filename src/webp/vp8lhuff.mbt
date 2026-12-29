// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn average(a : UInt32, b : UInt32) -> UInt32 {
  (a + b) / 2U
}

///|
/// The predictor that picks whichever of its two neighbours is closer to what
/// their difference from the diagonal suggests.
///
/// The choice is made once for the whole pixel, over all four channels at
/// once: a neighbour that is close in red and far in blue is still one
/// neighbour, and taking the closer one channel by channel would invent a
/// colour that neither of them has.
fn select(left : UInt32, top : UInt32, top_left : UInt32) -> UInt32 {
  let mut from_left = 0
  let mut from_top = 0
  for shift in [0, 8, 16, 24] {
    let l = ((left >> shift) & 0xFFU).reinterpret_as_int()
    let t = ((top >> shift) & 0xFFU).reinterpret_as_int()
    let c = ((top_left >> shift) & 0xFFU).reinterpret_as_int()
    let estimate = l + t - c
    from_left = from_left + (estimate - l).abs()
    from_top = from_top + (estimate - t).abs()
  }
  if from_left < from_top {
    left
  } else {
    top
  }
}

///|
fn clamp_add(a : UInt32, b : UInt32, c : UInt32) -> UInt32 {
  let sum = a.reinterpret_as_int() +
    b.reinterpret_as_int() -
    c.reinterpret_as_int()
  clamp_byte(sum)
}

///|
fn clamp_half(a : UInt32, b : UInt32) -> UInt32 {
  let value = a.reinterpret_as_int() +
    (a.reinterpret_as_int() - b.reinterpret_as_int()) / 2
  clamp_byte(value)
}

///|
fn clamp_byte(value : Int32) -> UInt32 {
  if value < 0 {
    0U
  } else if value > 255 {
    255U
  } else {
    value.reinterpret_as_uint()
  }
}

///|
/// The colour transform: green was used to predict red and blue, so it is added
/// back into them, in the order the encoder subtracted it.
fn decolour(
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
      let element = if block < data.length() { data[block] } else { 0U }
      let green_to_red = ((element >> 0) & 0xFFU).reinterpret_as_int()
      let green_to_blue = ((element >> 8) & 0xFFU).reinterpret_as_int()
      let red_to_blue = ((element >> 16) & 0xFFU).reinterpret_as_int()
      let pixel = plane.pixels[at]
      let green = ((pixel >> 8) & 0xFFU).reinterpret_as_int()
      let red = ((pixel >> 16) & 0xFFU).reinterpret_as_int()
      let blue = ((pixel >> 0) & 0xFFU).reinterpret_as_int()
      let new_red = (red + colour_delta(green_to_red, green)) & 0xFF
      let new_blue = (
          blue +
          colour_delta(green_to_blue, green) +
          colour_delta(red_to_blue, new_red)
        ) &
        0xFF
      plane.pixels[at] = (pixel & 0xFF00FF00U) |
        (new_red.reinterpret_as_uint() << 16) |
        new_blue.reinterpret_as_uint()
    }
  }
}

///|
/// A signed eight-bit multiply in three and a half bits of fraction, which is
/// what the transform's coefficients are.
fn colour_delta(coefficient : Int32, channel : Int32) -> Int32 {
  (signed_byte(coefficient) * signed_byte(channel)) >> 5
}

///|
fn signed_byte(value : Int32) -> Int32 {
  let low = value & 0xFF
  if low >= 128 {
    low - 256
  } else {
    low
  }
}

///|
/// A pixel plus a pixel, channel by channel, without a carry between channels.
fn add_pixels(left : UInt32, right : UInt32) -> UInt32 {
  let a = ((left >> 24) & 0xFFU) + ((right >> 24) & 0xFFU)
  let r = ((left >> 16) & 0xFFU) + ((right >> 16) & 0xFFU)
  let g = ((left >> 8) & 0xFFU) + ((right >> 8) & 0xFFU)
  let b = (left & 0xFFU) + (right & 0xFFU)
  ((a & 0xFFU) << 24) | ((r & 0xFFU) << 16) | ((g & 0xFFU) << 8) | (b & 0xFFU)
}

///|
fn add_green(pixel : UInt32) -> UInt32 {
  let green = (pixel >> 8) & 0xFFU
  let red = ((pixel >> 16) & 0xFFU) + green
  let blue = (pixel & 0xFFU) + green
  (pixel & 0xFF00FF00U) | ((red & 0xFFU) << 16) | (blue & 0xFFU)
}

///|
/// Remember a pixel in the colour cache, which is a plain hash table: two
/// colours that hash alike replace each other, and the format accepts the loss.
fn cache_put(cache : FixedArray[UInt32], bits : Int32, pixel : UInt32) -> Unit {
  if bits == 0 {
    return
  }
  let slot = hash_pixel(pixel, bits)
  cache[slot] = pixel
}

///|
fn hash_pixel(pixel : UInt32, bits : Int32) -> Int32 {
  ((pixel * 0x1E35A7BDU) >> (32 - bits)).reinterpret_as_int()
}

///|
/// The width after a transform that halves it `bits` times.
fn subsample(size : Int32, bits : Int32) -> Int32 {
  (size + (1 << bits) - 1) >> bits
}

///|
/// The hundred and twenty places a short distance code can name: a pixel's own
/// row behind it, then the rows above, nearest first.
fn distance_places() -> Array[(Int32, Int32)] {
  [
    (0, 1),
    (1, 0),
    (1, 1),
    (-1, 1),
    (0, 2),
    (2, 0),
    (1, 2),
    (-1, 2),
    (2, 1),
    (-2, 1),
    (2, 2),
    (-2, 2),
    (0, 3),
    (3, 0),
    (1, 3),
    (-1, 3),
    (3, 1),
    (-3, 1),
    (2, 3),
    (-2, 3),
    (3, 2),
    (-3, 2),
    (0, 4),
    (4, 0),
    (1, 4),
    (-1, 4),
    (4, 1),
    (-4, 1),
    (3, 3),
    (-3, 3),
    (2, 4),
    (-2, 4),
    (4, 2),
    (-4, 2),
    (0, 5),
    (3, 4),
    (-3, 4),
    (4, 3),
    (-4, 3),
    (5, 0),
    (1, 5),
    (-1, 5),
    (5, 1),
    (-5, 1),
    (2, 5),
    (-2, 5),
    (5, 2),
    (-5, 2),
    (4, 4),
    (-4, 4),
    (3, 5),
    (-3, 5),
    (5, 3),
    (-5, 3),
    (0, 6),
    (6, 0),
    (1, 6),
    (-1, 6),
    (6, 1),
    (-6, 1),
    (2, 6),
    (-2, 6),
    (6, 2),
    (-6, 2),
    (4, 5),
    (-4, 5),
    (5, 4),
    (-5, 4),
    (3, 6),
    (-3, 6),
    (6, 3),
    (-6, 3),
    (0, 7),
    (7, 0),
    (1, 7),
    (-1, 7),
    (5, 5),
    (-5, 5),
    (7, 1),
    (-7, 1),
    (4, 6),
    (-4, 6),
    (6, 4),
    (-6, 4),
    (2, 7),
    (-2, 7),
    (7, 2),
    (-7, 2),
    (3, 7),
    (-3, 7),
    (7, 3),
    (-7, 3),
    (5, 6),
    (-5, 6),
    (6, 5),
    (-6, 5),
    (8, 0),
    (4, 7),
    (-4, 7),
    (7, 4),
    (-7, 4),
    (8, 1),
    (8, 2),
    (6, 6),
    (-6, 6),
    (8, 3),
    (5, 7),
    (-5, 7),
    (7, 5),
    (-7, 5),
    (8, 4),
    (6, 7),
    (-6, 7),
    (7, 6),
    (-7, 6),
    (8, 5),
    (7, 7),
    (-7, 7),
    (8, 6),
    (8, 7),
  ]
}

///|
/// The image in a VP8L payload, whose first byte is the signature.
pub fn decode_lossless(
  payload : BytesView,
  limits : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  if payload.length() < 5 {
    raise @raster.Truncated(at=payload.length(), want=5 - payload.length())
  }
  if payload[0].to_int() != 0x2F {
    raise @raster.Unexpected(
      at=0,
      got=@raster.hex(payload, 0, 1),
      want="the 0x2f that starts a lossless stream",
    )
  }
  let reader = Bits::new(payload, 1)
  let width = reader.take(14) + 1
  let height = reader.take(14) + 1
  ignore(reader.take(1))
  let version = reader.take(3)
  if version != 0 {
    raise @raster.Unexpected(
      at=1,
      got="a lossless stream of version \{version}",
      want="version zero",
    )
  }
  limits.check(width, height)
  let plane = decode_stream(reader, width, height, true, limits)
  if plane.width != width || plane.height != height {
    raise @raster.Unexpected(
      at=reader.at(),
      got="a picture \{plane.width} by \{plane.height}",
      want="\{width} by \{height}",
    )
  }
  to_image(plane)
}

///|
/// The image in a lossless *stream*: the part of a VP8L file that comes after
/// its five-byte header, with the size supplied by the caller.
///
/// A lossy WebP codes its alpha channel this way, in a separate `ALPH` chunk
/// whose size is the picture's own, which is why there is no header to read.
pub fn decode_lossless_stream(
  payload : BytesView,
  width : Int32,
  height : Int32,
  limits : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  limits.check(width, height)
  let plane = decode_stream(Bits::new(payload, 0), width, height, true, limits)
  to_image(plane)
}
