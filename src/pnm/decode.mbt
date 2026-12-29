// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// The portable anymap: seven formats that share a parser.
//
// PBM holds one bit per pixel, PGM one sample, PPM three, and PAM any number
// from one to four with a header that says which. All seven begin with a
// two-character signature, then a run of ASCII numbers separated by whitespace
// and `#` comments; the six that are not PAM then follow with either ASCII
// digits or raw samples, which is the only difference the signature carries.
//
// Two rules of the family are worth stating because they trip up readers. The
// first is that in a bit map one is black and nought is white, the opposite of
// every other sample here. The second is that a row of a bit map is padded to a
// byte boundary, so the row stride of P4 is not the width divided by eight when
// the width is not a multiple of eight.

///|
/// The image in these bytes.
pub fn decode(
  bytes : BytesView,
  limits? : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  let limits = limits.unwrap_or(@raster.Limits::default())
  let reader = Reader::new(bytes)
  let kind = reader.magic()
  if kind == 7 {
    return decode_pam(reader, limits)
  }
  let width = reader.number()
  let height = reader.number()
  let maxval = if kind == 1 || kind == 4 { 1 } else { reader.number() }
  if width <= 0 || height <= 0 {
    raise @raster.Unexpected(
      at=reader.at,
      got="a size with no pixels",
      want="a width and a height above zero",
    )
  }
  limits.check(width, height)
  if maxval < 1 || maxval > 65535 {
    raise @raster.Unexpected(
      at=reader.at,
      got="a maximum of \{maxval}",
      want="one to sixty-five thousand five hundred and thirty-five",
    )
  }
  let bits = if maxval < 256 { 8 } else { 16 }
  match kind {
    1 | 2 | 3 => decode_ascii(reader, kind, width, height, maxval, limits)
    4 => decode_bits(reader, width, height, limits)
    _ => decode_raw(reader, kind, width, height, maxval, bits, limits)
  }
}

///|
/// PBM, read as black and white samples: a set bit is black.
fn decode_bits(
  reader : Reader,
  width : Int32,
  height : Int32,
  limits : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  let stride = (width + 7) / 8
  let needed = stride.to_int64() * height.to_int64()
  if needed > limits.bytes.to_int64() {
    raise @raster.OverLimit(limit=limits.bytes, got=2_147_483_647)
  }
  let body = reader.rest()
  if body.length().to_int64() < needed {
    raise @raster.Truncated(
      at=reader.at,
      want=(needed - body.length().to_int64()).to_int(),
    )
  }
  let pixels : FixedArray[Byte] = FixedArray::make(width * height, b'\x00')
  for y in 0..<height {
    for x in 0..<width {
      let byte = body[y * stride + x / 8].to_int()
      let bit = (byte >> (7 - x % 8)) & 1
      pixels[y * width + x] = (if bit == 1 { 0 } else { 255 }).to_byte()
    }
  }
  @raster.Image::of(
    width,
    height,
    @raster.PixelFormat::Gray8,
    Bytes::from_array(pixels.clamped_view()),
  )
}

///|
/// P1, P2 or P3: the samples as decimal numbers.
fn decode_ascii(
  reader : Reader,
  kind : Int32,
  width : Int32,
  height : Int32,
  maxval : Int32,
  limits : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  let channels = if kind == 3 { 3 } else { 1 }
  let count = width.to_int64() * height.to_int64() * channels.to_int64()
  if count * 4L > limits.bytes.to_int64() {
    raise @raster.OverLimit(limit=limits.bytes, got=2_147_483_647)
  }
  let total = count.to_int()
  let pixels : FixedArray[Byte] = FixedArray::make(total, b'\x00')
  if kind == 1 {
    for i in 0..<total {
      let bit = reader.number()
      pixels[i] = (if bit != 0 { 0 } else { 255 }).to_byte()
    }
  } else {
    for i in 0..<total {
      let value = reader.number()
      if value < 0 || value > maxval {
        raise @raster.Unexpected(
          at=reader.at,
          got="a sample of \{value}",
          want="nought to \{maxval}",
        )
      }
      pixels[i] = to_byte(value, maxval).to_byte()
    }
  }
  let format = if channels == 3 {
    @raster.PixelFormat::Rgb8
  } else {
    @raster.PixelFormat::Gray8
  }
  @raster.Image::of(
    width,
    height,
    format,
    Bytes::from_array(pixels.clamped_view()),
  )
}

///|
/// P5 or P6: one or two bytes per sample, big-endian.
fn decode_raw(
  reader : Reader,
  kind : Int32,
  width : Int32,
  height : Int32,
  maxval : Int32,
  bits : Int32,
  limits : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  let channels = if kind == 6 { 3 } else { 1 }
  let count = width.to_int64() * height.to_int64() * channels.to_int64()
  let sample_bytes = if bits == 8 { 1 } else { 2 }
  let needed = count * sample_bytes.to_int64()
  if needed > limits.bytes.to_int64() {
    raise @raster.OverLimit(limit=limits.bytes, got=2_147_483_647)
  }
  let body = reader.rest()
  if body.length().to_int64() < needed {
    raise @raster.Truncated(
      at=reader.at,
      want=(needed - body.length().to_int64()).to_int(),
    )
  }
  let format = match (channels, bits) {
    (3, 8) => @raster.PixelFormat::Rgb8
    (3, 16) => @raster.PixelFormat::Rgb16
    (1, 8) => @raster.PixelFormat::Gray8
    _ => @raster.PixelFormat::Gray16
  }
  let total = count.to_int()
  let full = if bits == 8 { maxval == 255 } else { maxval == 65535 }
  if full {
    let pixels : FixedArray[Byte] = FixedArray::make(needed.to_int(), b'\x00')
    for i in 0..<needed.to_int() {
      pixels[i] = body[i]
    }
    return @raster.Image::of(
      width,
      height,
      format,
      Bytes::from_array(pixels.clamped_view()),
    )
  }
  // A maximum that is not the full range means every sample is a fraction of
  // it, so the samples are rescaled to the full range of the layout.
  let pixels : FixedArray[Byte] = FixedArray::make(needed.to_int(), b'\x00')
  for i in 0..<total {
    if bits == 8 {
      let value = body[i].to_int()
      if value > maxval {
        raise @raster.Unexpected(
          at=reader.at + i,
          got="a sample of \{value}",
          want="nought to \{maxval}",
        )
      }
      pixels[i] = to_byte(value, maxval).to_byte()
    } else {
      let value = body[i * 2].to_int() * 256 + body[i * 2 + 1].to_int()
      if value > maxval {
        raise @raster.Unexpected(
          at=reader.at + i * 2,
          got="a sample of \{value}",
          want="nought to \{maxval}",
        )
      }
      let scaled = to_word(value, maxval)
      pixels[i * 2] = ((scaled >> 8) & 0xFF).to_byte()
      pixels[i * 2 + 1] = (scaled & 0xFF).to_byte()
    }
  }
  @raster.Image::of(
    width,
    height,
    format,
    Bytes::from_array(pixels.clamped_view()),
  )
}

///|
/// P7, the one with a header of its own.
fn decode_pam(
  reader : Reader,
  limits : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  let mut width = 0
  let mut height = 0
  let mut depth = 0
  let mut maxval = 0
  while true {
    let line = reader.line()
    let text = trim(line)
    if text.equal_to_bytes(b"ENDHDR") {
      break
    }
    if text.length() == 0 || text[0].to_int() == 0x23 {
      continue
    }
    let key = field(line, 0)
    let value = field(line, 1)
    if key.equal_to_bytes(b"WIDTH") {
      width = parse_number(value, reader.at)
    } else if key.equal_to_bytes(b"HEIGHT") {
      height = parse_number(value, reader.at)
    } else if key.equal_to_bytes(b"DEPTH") {
      depth = parse_number(value, reader.at)
    } else if key.equal_to_bytes(b"MAXVAL") {
      maxval = parse_number(value, reader.at)
    }
  }
  if width <= 0 || height <= 0 || depth < 1 || depth > 4 {
    raise @raster.Unexpected(
      at=reader.at,
      got="a header of \{width} by \{height} by \{depth}",
      want="a size above zero and one to four channels",
    )
  }
  if maxval < 1 || maxval > 65535 {
    raise @raster.Unexpected(
      at=reader.at,
      got="a maximum of \{maxval}",
      want="one to sixty-five thousand five hundred and thirty-five",
    )
  }
  limits.check(width, height)
  let shape = match depth {
    1 => @raster.PixelFormat::Gray8
    2 => @raster.PixelFormat::GrayAlpha8
    3 => @raster.PixelFormat::Rgb8
    _ => @raster.PixelFormat::Rgba8
  }
  let wide = maxval > 255
  let format = if wide { widen(shape) } else { shape }
  let sample_bytes = if wide { 2 } else { 1 }
  let count = width.to_int64() * height.to_int64() * depth.to_int64()
  let needed = count * sample_bytes.to_int64()
  if needed > limits.bytes.to_int64() {
    raise @raster.OverLimit(limit=limits.bytes, got=2_147_483_647)
  }
  // PAM's samples follow the last header line's newline with nothing in
  // between, unlike the other six kinds, which have one space.
  let body = reader.data.clamped_view(start=reader.at, end=reader.data.length())
  if body.length().to_int64() < needed {
    raise @raster.Truncated(
      at=reader.at,
      want=(needed - body.length().to_int64()).to_int(),
    )
  }
  let total = count.to_int()
  let pixels : FixedArray[Byte] = FixedArray::make(needed.to_int(), b'\x00')
  let full = if wide { maxval == 65535 } else { maxval == 255 }
  if full {
    for i in 0..<needed.to_int() {
      pixels[i] = body[i]
    }
  } else {
    for i in 0..<total {
      if wide {
        let value = body[i * 2].to_int() * 256 + body[i * 2 + 1].to_int()
        if value > maxval {
          raise @raster.Unexpected(
            at=reader.at + i * 2,
            got="a sample of \{value}",
            want="nought to \{maxval}",
          )
        }
        let scaled = to_word(value, maxval)
        pixels[i * 2] = ((scaled >> 8) & 0xFF).to_byte()
        pixels[i * 2 + 1] = (scaled & 0xFF).to_byte()
      } else {
        let value = body[i].to_int()
        if value > maxval {
          raise @raster.Unexpected(
            at=reader.at + i,
            got="a sample of \{value}",
            want="nought to \{maxval}",
          )
        }
        pixels[i] = to_byte(value, maxval).to_byte()
      }
    }
  }
  @raster.Image::of(
    width,
    height,
    format,
    Bytes::from_array(pixels.clamped_view()),
  )
}

///|
/// The sixteen-bit layout with the same shape as an eight-bit one.
fn widen(format : @raster.PixelFormat) -> @raster.PixelFormat {
  match format {
    @raster.PixelFormat::Gray8 => @raster.PixelFormat::Gray16
    @raster.PixelFormat::GrayAlpha8 => @raster.PixelFormat::GrayAlpha16
    @raster.PixelFormat::Rgb8 => @raster.PixelFormat::Rgb16
    _ => @raster.PixelFormat::Rgba16
  }
}

///|
/// A sample out of `maxval` as a byte out of 255, rounded.
fn to_byte(value : Int32, maxval : Int32) -> Int32 {
  if maxval == 255 {
    return value
  }
  (value.to_int64() * 255L + maxval.to_int64() / 2L).to_int() / maxval
}

///|
/// A sample out of `maxval` as a word out of 65535, rounded.
fn to_word(value : Int32, maxval : Int32) -> Int32 {
  if maxval == 65535 {
    return value
  }
  (value.to_int64() * 65535L + maxval.to_int64() / 2L).to_int() / maxval
}
