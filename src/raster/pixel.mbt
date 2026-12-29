// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// One pixel and the formats it can be kept in.

///|
/// How the samples of an image are laid out.
#derive(Eq, Debug)
pub(all) enum PixelFormat {
  /// One sample, 8 bits.
  Gray8
  /// Grey and alpha, 8 bits each.
  GrayAlpha8
  /// Three samples, 8 bits each, red first.
  Rgb8
  /// Four samples, 8 bits each, red first, alpha last.
  Rgba8
  /// One sample, 16 bits, big-endian.
  Gray16
  /// Grey and alpha, 16 bits each.
  GrayAlpha16
  /// Three samples, 16 bits each, big-endian.
  Rgb16
  /// Four samples, 16 bits each, big-endian.
  Rgba16
  /// Four samples as `Float`, 0–1, little-endian.
  RgbaF32
}

///|
pub extend PixelFormat with Eq::{equal, not_equal}

///|
pub extend PixelFormat with Debug::{to_repr}

///|
pub impl Show for PixelFormat with fn output(self, logger) {
  logger.write_string(
    match self {
      Gray8 => "Gray8"
      GrayAlpha8 => "GrayAlpha8"
      Rgb8 => "Rgb8"
      Rgba8 => "Rgba8"
      Gray16 => "Gray16"
      GrayAlpha16 => "GrayAlpha16"
      Rgb16 => "Rgb16"
      Rgba16 => "Rgba16"
      RgbaF32 => "RgbaF32"
    },
  )
}

///|
pub extend PixelFormat with Show::{to_string, output}

///|
/// How many samples a pixel of this format has.
pub fn PixelFormat::channels(self : PixelFormat) -> Int32 {
  match self {
    Gray8 | Gray16 => 1
    GrayAlpha8 | GrayAlpha16 => 2
    Rgb8 | Rgb16 => 3
    Rgba8 | Rgba16 | RgbaF32 => 4
  }
}

///|
/// How many bytes a pixel of this format takes.
pub fn PixelFormat::bytes(self : PixelFormat) -> Int32 {
  match self {
    Gray8 => 1
    GrayAlpha8 => 2
    Rgb8 => 3
    Rgba8 => 4
    Gray16 => 2
    GrayAlpha16 => 4
    Rgb16 => 6
    Rgba16 => 8
    RgbaF32 => 16
  }
}

///|
/// How many bits one sample takes.
pub fn PixelFormat::bits(self : PixelFormat) -> Int32 {
  match self {
    Gray8 | GrayAlpha8 | Rgb8 | Rgba8 => 8
    Gray16 | GrayAlpha16 | Rgb16 | Rgba16 => 16
    RgbaF32 => 32
  }
}

///|
/// Whether the image carries colour at all.
pub fn PixelFormat::is_gray(self : PixelFormat) -> Bool {
  match self {
    Gray8 | GrayAlpha8 | Gray16 | GrayAlpha16 => true
    _ => false
  }
}

///|
/// Whether the image carries alpha.
pub fn PixelFormat::has_alpha(self : PixelFormat) -> Bool {
  match self {
    GrayAlpha8 | Rgba8 | GrayAlpha16 | Rgba16 | RgbaF32 => true
    _ => false
  }
}

///|
/// Whether the samples are floats rather than integers.
pub fn PixelFormat::is_float(self : PixelFormat) -> Bool {
  self == RgbaF32
}

///|
/// One pixel, in the units every operation in the library works in: four
/// samples from 0 to 1, alpha straight.
#derive(Eq, Debug)
pub(all) struct Pixel {
  r : Double
  g : Double
  b : Double
  a : Double
}

///|
pub extend Pixel with Eq::{equal, not_equal}

///|
pub extend Pixel with Debug::{to_repr}

///|
/// A pixel from the eight-bit values an editor shows.
pub fn Pixel::of_rgba8(r : Int32, g : Int32, b : Int32, a? : Int32) -> Pixel {
  {
    r: byte_to_unit(r),
    g: byte_to_unit(g),
    b: byte_to_unit(b),
    a: byte_to_unit(a.unwrap_or(255)),
  }
}

///|
/// The pixel as bytes an editor shows: rounded, clamped, alpha last.
pub fn Pixel::rgba8(self : Pixel) -> (Int32, Int32, Int32, Int32) {
  (
    unit_to_byte(self.r),
    unit_to_byte(self.g),
    unit_to_byte(self.b),
    unit_to_byte(self.a),
  )
}

///|
/// The pixel as sixteen-bit samples.
pub fn Pixel::rgba16(self : Pixel) -> (Int32, Int32, Int32, Int32) {
  (
    unit_to_word(self.r),
    unit_to_word(self.g),
    unit_to_word(self.b),
    unit_to_word(self.a),
  )
}
