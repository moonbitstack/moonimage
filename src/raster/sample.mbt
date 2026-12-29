// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Sample packing and unpacking routines for all `PixelFormat` layouts.

///|
fn unit_to_byte(x : Double) -> Int32 {
  if x <= 0.0 {
    0
  } else if x >= 1.0 {
    255
  } else {
    (x * 255.0 + 0.5 + 1.0e-9).to_int()
  }
}

///|
fn byte_to_unit(x : Int32) -> Double {
  x.to_double() / 255.0
}

///|
fn unit_to_word(x : Double) -> Int32 {
  if x <= 0.0 {
    0
  } else if x >= 1.0 {
    65535
  } else {
    (x * 65535.0 + 0.5 + 1.0e-9).to_int()
  }
}

///|
fn read_pixel(data : BytesView, offset : Int32, format : PixelFormat) -> Pixel {
  match format {
    Gray8 => {
      let v = byte_to_unit(data[offset].to_int())
      { r: v, g: v, b: v, a: 1.0, }
    }
    GrayAlpha8 => {
      let v = byte_to_unit(data[offset].to_int())
      { r: v, g: v, b: v, a: byte_to_unit(data[offset + 1].to_int()), }
    }
    Rgb8 =>
      {
        r: byte_to_unit(data[offset].to_int()),
        g: byte_to_unit(data[offset + 1].to_int()),
        b: byte_to_unit(data[offset + 2].to_int()),
        a: 1.0,
      }
    Rgba8 =>
      {
        r: byte_to_unit(data[offset].to_int()),
        g: byte_to_unit(data[offset + 1].to_int()),
        b: byte_to_unit(data[offset + 2].to_int()),
        a: byte_to_unit(data[offset + 3].to_int()),
      }
    Gray16 => {
      let v = word_at(data, offset).to_double() / 65535.0
      { r: v, g: v, b: v, a: 1.0, }
    }
    GrayAlpha16 => {
      let v = word_at(data, offset).to_double() / 65535.0
      { r: v, g: v, b: v, a: word_at(data, offset + 2).to_double() / 65535.0, }
    }
    Rgb16 =>
      {
        r: word_at(data, offset).to_double() / 65535.0,
        g: word_at(data, offset + 2).to_double() / 65535.0,
        b: word_at(data, offset + 4).to_double() / 65535.0,
        a: 1.0,
      }
    Rgba16 =>
      {
        r: word_at(data, offset).to_double() / 65535.0,
        g: word_at(data, offset + 2).to_double() / 65535.0,
        b: word_at(data, offset + 4).to_double() / 65535.0,
        a: word_at(data, offset + 6).to_double() / 65535.0,
      }
    RgbaF32 =>
      {
        r: float_at(data, offset).to_double(),
        g: float_at(data, offset + 4).to_double(),
        b: float_at(data, offset + 8).to_double(),
        a: float_at(data, offset + 12).to_double(),
      }
  }
}

///|
fn word_at(data : BytesView, offset : Int32) -> Int32 {
  data[offset].to_int() * 256 + data[offset + 1].to_int()
}

///|
/// A little-endian float, the layout a GPU buffer wants.
pub fn float_at(data : BytesView, offset : Int32) -> Float {
  let bits = data[offset].to_int() +
    data[offset + 1].to_int() * 256 +
    data[offset + 2].to_int() * 65536 +
    data[offset + 3].to_int() * 16777216
  Float::reinterpret_from_uint(bits.reinterpret_as_uint())
}

///|
fn write_pixel(
  data : FixedArray[Byte],
  offset : Int32,
  format : PixelFormat,
  pixel : Pixel,
) -> Unit {
  match format {
    Gray8 => data[offset] = unit_to_byte(gray_of(pixel)).to_byte()
    GrayAlpha8 => {
      data[offset] = unit_to_byte(gray_of(pixel)).to_byte()
      data[offset + 1] = unit_to_byte(pixel.a).to_byte()
    }
    Rgb8 => {
      data[offset] = unit_to_byte(pixel.r).to_byte()
      data[offset + 1] = unit_to_byte(pixel.g).to_byte()
      data[offset + 2] = unit_to_byte(pixel.b).to_byte()
    }
    Rgba8 => {
      data[offset] = unit_to_byte(pixel.r).to_byte()
      data[offset + 1] = unit_to_byte(pixel.g).to_byte()
      data[offset + 2] = unit_to_byte(pixel.b).to_byte()
      data[offset + 3] = unit_to_byte(pixel.a).to_byte()
    }
    Gray16 => put_word(data, offset, unit_to_word(gray_of(pixel)))
    GrayAlpha16 => {
      put_word(data, offset, unit_to_word(gray_of(pixel)))
      put_word(data, offset + 2, unit_to_word(pixel.a))
    }
    Rgb16 => {
      put_word(data, offset, unit_to_word(pixel.r))
      put_word(data, offset + 2, unit_to_word(pixel.g))
      put_word(data, offset + 4, unit_to_word(pixel.b))
    }
    Rgba16 => {
      put_word(data, offset, unit_to_word(pixel.r))
      put_word(data, offset + 2, unit_to_word(pixel.g))
      put_word(data, offset + 4, unit_to_word(pixel.b))
      put_word(data, offset + 6, unit_to_word(pixel.a))
    }
    RgbaF32 => {
      put_float(data, offset, unit_to_float(pixel.r))
      put_float(data, offset + 4, unit_to_float(pixel.g))
      put_float(data, offset + 8, unit_to_float(pixel.b))
      put_float(data, offset + 12, unit_to_float(pixel.a))
    }
  }
}

///|
fn put_word(data : FixedArray[Byte], offset : Int32, value : Int32) -> Unit {
  data[offset] = ((value >> 8) & 0xFF).to_byte()
  data[offset + 1] = (value & 0xFF).to_byte()
}

///|
/// Store a little-endian float, the inverse of `float_at`.
pub fn put_float(
  data : FixedArray[Byte],
  offset : Int32,
  value : Float,
) -> Unit {
  let bits = value.reinterpret_as_uint().reinterpret_as_int()
  data[offset] = (bits & 0xFF).to_byte()
  data[offset + 1] = ((bits >> 8) & 0xFF).to_byte()
  data[offset + 2] = ((bits >> 16) & 0xFF).to_byte()
  data[offset + 3] = ((bits >> 24) & 0xFF).to_byte()
}

///|
fn gray_of(pixel : Pixel) -> Double {
  0.299 * pixel.r + 0.587 * pixel.g + 0.114 * pixel.b
}

///|
fn unit_to_float(x : Double) -> Float {
  if x <= 0.0 {
    0.0F
  } else if x >= 1.0 {
    1.0F
  } else {
    Float::from_double(x)
  }
}

///|
fn float_in(data : FixedArray[Byte], offset : Int32) -> Float {
  let bits = data[offset].to_int() +
    data[offset + 1].to_int() * 256 +
    data[offset + 2].to_int() * 65536 +
    data[offset + 3].to_int() * 16777216
  Float::reinterpret_from_uint(bits.reinterpret_as_uint())
}
