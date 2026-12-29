// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Making an image a different size.
//
// Alpha is resampled premultiplied even when the image is not stored that way,
// avoiding dark fringes around transparent sprites.

///|
/// How a scaler decides what an unknown pixel is worth.
#derive(Eq, Debug)
pub(all) enum Sampling {
  /// The nearest pixel, and nothing else: no new colours.
  Nearest
  /// A weighted average of the two nearest, weights linear in distance.
  Bilinear
  /// Area-integral box filter suited for high-ratio antialiasing downscales.
  AreaBox
  /// A weighted average of the four nearest per axis, cubic `a = −0.5`.
  CatmullRom
  /// Balanced Mitchell-Netravali bicubic filter (`B = 1/3, C = 1/3`).
  Mitchell
  /// Gaussian with σ = 0.5 truncated at three sigma.
  Gaussian
  /// Six-tap Lanczos windowed sinc with `a = 3`.
  Lanczos
}

///|
pub extend Sampling with Eq::{equal, not_equal}

///|
pub extend Sampling with Debug::{to_repr}

///|
/// The image at a new size.
pub fn Image::scale(
  self : Image,
  width : Int32,
  height : Int32,
  sampling? : Sampling,
) -> Image raise Refused {
  if width <= 0 || height <= 0 {
    raise Unexpected(
      at=0,
      got="a size with no pixels",
      want="a width and a height above zero",
    )
  }
  Limits::default().check(width, height)
  let sampling = sampling.unwrap_or(Bilinear)
  if width == self.width && height == self.height {
    return self
  }
  match sampling {
    Nearest => self.scale_nearest(width, height)
    Bilinear => self.scale_bilinear(width, height)
    _ => self.scale_weighted(width, height, sampling)
  }
}

///|
fn Image::scale_nearest(self : Image, width : Int32, height : Int32) -> Image {
  let pixel = self.format.bytes()
  let stride = width * pixel
  let buffer : FixedArray[Byte] = FixedArray::make(stride * height, b'\x00')
  for y in 0..<height {
    let source_y = pick(y, self.height, height)
    let source_row = source_y * self.stride
    let target_row = y * stride
    for x in 0..<width {
      let source_x = pick(x, self.width, width)
      let from = source_row + source_x * pixel
      let to = target_row + x * pixel
      for k in 0..<pixel {
        buffer[to + k] = self.pixels[from + k]
      }
    }
  }
  assemble(
    width,
    height,
    self.format,
    buffer,
    self.premultiplied,
    self.metadata,
  )
}

///|
fn pick(index : Int32, source : Int32, target : Int32) -> Int32 {
  let chosen = ((index.to_double() + 0.5) *
  source.to_double() /
  target.to_double()).to_int()
  if chosen < 0 {
    0
  } else if chosen >= source {
    source - 1
  } else {
    chosen
  }
}

///|
fn Image::scale_bilinear(self : Image, width : Int32, height : Int32) -> Image {
  let source = self.working_copy()
  let across = resample(source, self.width, self.height, width, true, Bilinear)
  let down = resample(across, width, self.height, height, false, Bilinear)
  self.collect(down, width, height)
}

///|
fn Image::scale_weighted(
  self : Image,
  width : Int32,
  height : Int32,
  sampling : Sampling,
) -> Image {
  let source = self.working_copy()
  let across = resample(source, self.width, self.height, width, true, sampling)
  let down = resample(across, width, self.height, height, false, sampling)
  self.collect(down, width, height)
}

///|
fn Image::collect(
  self : Image,
  down : FixedArray[Double],
  width : Int32,
  height : Int32,
) -> Image {
  let pixel = self.format.bytes()
  let stride = width * pixel
  let buffer : FixedArray[Byte] = FixedArray::make(stride * height, b'\x00')
  for y in 0..<height {
    for x in 0..<width {
      let at = (y * width + x) * 4
      let alpha = down[at + 3]
      let scale = if self.premultiplied || alpha <= 0.0 {
        1.0
      } else {
        1.0 / alpha
      }
      write_pixel(buffer, y * stride + x * pixel, self.format, {
        r: down[at] * scale,
        g: down[at + 1] * scale,
        b: down[at + 2] * scale,
        a: alpha,
      })
    }
  }
  assemble(
    width,
    height,
    self.format,
    buffer,
    self.premultiplied,
    self.metadata,
  )
}

///|
fn Image::working_copy(self : Image) -> FixedArray[Double] {
  let pixels : FixedArray[Double] = FixedArray::make(
    self.width * self.height * 4,
    0.0,
  )
  let bpp = self.format.bytes()
  let multiplied = self.premultiplied || !self.format.has_alpha()
  for y in 0..<self.height {
    for x in 0..<self.width {
      let pixel = read_pixel(
        self.pixels,
        y * self.stride + x * bpp,
        self.format,
      )
      let at = (y * self.width + x) * 4
      let alpha = if self.format.has_alpha() { pixel.a } else { 1.0 }
      let weight = if multiplied { 1.0 } else { alpha }
      pixels[at] = pixel.r * weight
      pixels[at + 1] = pixel.g * weight
      pixels[at + 2] = pixel.b * weight
      pixels[at + 3] = alpha
    }
  }
  pixels
}

///|
fn resample(
  source : FixedArray[Double],
  width : Int32,
  height : Int32,
  length : Int32,
  horizontal : Bool,
  sampling : Sampling,
) -> FixedArray[Double] {
  let out_width = if horizontal { length } else { width }
  let out_height = if horizontal { height } else { length }
  let taps = axis_weights(
    if horizontal {
      width
    } else {
      height
    },
    length,
    sampling,
  )
  let pixels : FixedArray[Double] = FixedArray::make(
    out_width * out_height * 4,
    0.0,
  )
  for y in 0..<out_height {
    for x in 0..<out_width {
      let weights = if horizontal { taps[x] } else { taps[y] }
      let mut r = 0.0
      let mut g = 0.0
      let mut b = 0.0
      let mut a = 0.0
      for tap in weights {
        let (index, weight) = tap
        let at = if horizontal {
          (y * width + index) * 4
        } else {
          (index * width + x) * 4
        }
        r = r + source[at] * weight
        g = g + source[at + 1] * weight
        b = b + source[at + 2] * weight
        a = a + source[at + 3] * weight
      }
      let to = (y * out_width + x) * 4
      pixels[to] = clamp_unit(r)
      pixels[to + 1] = clamp_unit(g)
      pixels[to + 2] = clamp_unit(b)
      pixels[to + 3] = clamp_unit(a)
    }
  }
  pixels
}

///|
fn axis_weights(
  source : Int32,
  target : Int32,
  sampling : Sampling,
) -> Array[Array[(Int32, Double)]] {
  let ratio = source.to_double() / target.to_double()
  let filterscale = if ratio > 1.0 { ratio } else { 1.0 }
  let support = (match sampling {
      Nearest => 0.5
      AreaBox => 0.5
      Bilinear => 1.0
      CatmullRom => 2.0
      Mitchell => 2.0
      Gaussian => 1.5
      Lanczos => 3.0
    }) *
    filterscale
  let taps : Array[Array[(Int32, Double)]] = []
  for i in 0..<target {
    let center = (i.to_double() + 0.5) * ratio
    let weights : Array[(Int32, Double)] = []
    let first = (center - support + 0.5).floor().to_int()
    let last = (center + support + 0.5).floor().to_int() - 1
    for index in first..<=last {
      let offset = (index.to_double() + 0.5 - center) / filterscale
      let weight = kernel(sampling, offset)
      if weight != 0.0 {
        push_weight(weights, index, weight, source)
      }
    }
    let total = sum_weights(weights)
    let normalised : Array[(Int32, Double)] = []
    for tap in weights {
      let (index, weight) = tap
      normalised.push((index, if total == 0.0 { 0.0 } else { weight / total }))
    }
    taps.push(normalised)
  }
  taps
}
