// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// One sample out of a row, whether it is a whole byte, two bytes, or a few bits
/// packed with its neighbours.
fn sample(
  rows : BytesView,
  base : Int32,
  index : Int32,
  depth : Int32,
) -> Int32 {
  match depth {
    8 => rows[base + index].to_int()
    16 =>
      rows[base + index * 2].to_int() * 256 +
      rows[base + index * 2 + 1].to_int()
    _ => {
      let bit = index * depth
      let byte = rows[base + bit / 8].to_int()
      let shift = 8 - depth - bit % 8
      (byte >> shift) & ((1 << depth) - 1)
    }
  }
}

///|
/// A sample widened to eight bits, which is what the format means by a one, two
/// or four-bit grey: the ends of the range are black and white, and the values
/// between are evenly spaced.
fn scale_sample(value : Int32, depth : Int32) -> Int32 {
  match depth {
    1 => value * 255
    2 => value * 85
    4 => value * 17
    8 => value
    _ => value
  }
}

///|
/// Write a grey pixel, which is either one sample or two, in eight or sixteen
/// bits.
fn write_grey(
  dest : FixedArray[Byte],
  to : Int32,
  format : @raster.PixelFormat,
  grey : Int32,
  alpha : Int32,
) -> Unit {
  match format {
    @raster.PixelFormat::Gray8 => dest[to] = grey.to_byte()
    @raster.PixelFormat::GrayAlpha8 => {
      dest[to] = grey.to_byte()
      dest[to + 1] = alpha.to_byte()
    }
    @raster.PixelFormat::Gray16 => {
      dest[to] = ((grey >> 8) & 0xFF).to_byte()
      dest[to + 1] = (grey & 0xFF).to_byte()
    }
    @raster.PixelFormat::GrayAlpha16 => {
      dest[to] = ((grey >> 8) & 0xFF).to_byte()
      dest[to + 1] = (grey & 0xFF).to_byte()
      dest[to + 2] = ((alpha >> 8) & 0xFF).to_byte()
      dest[to + 3] = (alpha & 0xFF).to_byte()
    }
    _ => ()
  }
}

///|
/// Write a colour pixel: three samples, or four when the destination has alpha.
fn write_colour(
  dest : FixedArray[Byte],
  to : Int32,
  format : @raster.PixelFormat,
  red : Int32,
  green : Int32,
  blue : Int32,
  alpha : Int32,
) -> Unit {
  match format {
    @raster.PixelFormat::Rgb8 => {
      dest[to] = red.to_byte()
      dest[to + 1] = green.to_byte()
      dest[to + 2] = blue.to_byte()
    }
    @raster.PixelFormat::Rgba8 => {
      dest[to] = red.to_byte()
      dest[to + 1] = green.to_byte()
      dest[to + 2] = blue.to_byte()
      dest[to + 3] = alpha.to_byte()
    }
    @raster.PixelFormat::Rgb16 => {
      put16(dest, to, red)
      put16(dest, to + 2, green)
      put16(dest, to + 4, blue)
    }
    @raster.PixelFormat::Rgba16 => {
      put16(dest, to, red)
      put16(dest, to + 2, green)
      put16(dest, to + 4, blue)
      put16(dest, to + 6, alpha)
    }
    _ => ()
  }
}

///|
fn put16(dest : FixedArray[Byte], at : Int32, value : Int32) -> Unit {
  dest[at] = ((value >> 8) & 0xFF).to_byte()
  dest[at + 1] = (value & 0xFF).to_byte()
}
