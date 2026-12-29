// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// One scanline in the format's own run-length code: four planes, each a run of
/// repeated samples or a run of distinct ones.
fn write_coded(
  writer : @wire.Writer,
  line : FixedArray[Byte],
  width : Int32,
) -> Unit {
  writer.u8(2)
  writer.u8(2)
  writer.u8((width >> 8) & 0xFF)
  writer.u8(width & 0xFF)
  for component in 0..<4 {
    let mut column = 0
    while column < width {
      let value = line[column * 4 + component].to_int()
      let mut run = 1
      while column + run < width &&
            run < 127 &&
            line[(column + run) * 4 + component].to_int() == value {
        run = run + 1
      }
      if run >= 3 {
        writer.u8(128 + run)
        writer.u8(value)
        column = column + run
      } else {
        // A run of distinct samples, gathered until a repeat of three shows up.
        let start = column
        let mut fresh = 0
        while column < width && fresh < 128 {
          if column + 2 < width &&
            line[(column + 1) * 4 + component].to_int() ==
            line[column * 4 + component].to_int() &&
            line[(column + 2) * 4 + component].to_int() ==
            line[column * 4 + component].to_int() {
            break
          }
          column = column + 1
          fresh = fresh + 1
        }
        writer.u8(fresh)
        for i in start..<column {
          writer.u8(line[i * 4 + component].to_int())
        }
      }
    }
  }
}

///|
/// A float colour as three mantissas and a shared exponent.
fn to_rgbe(r : Float, g : Float, b : Float) -> (Int32, Int32, Int32, Int32) {
  let red = r.to_double()
  let green = g.to_double()
  let blue = b.to_double()
  let mut brightest = red
  if green > brightest {
    brightest = green
  }
  if blue > brightest {
    brightest = blue
  }
  if brightest < 1.0e-32 {
    return (0, 0, 0, 0)
  }
  // The mantissa is `brightest` scaled into [0.5, 1) and the exponent counts
  // how many doublings that took; the byte carries the exponent biased by 128.
  let mut mantissa = brightest
  let mut exponent = 0
  while mantissa >= 1.0 {
    mantissa = mantissa / 2.0
    exponent = exponent + 1
  }
  while mantissa < 0.5 {
    mantissa = mantissa * 2.0
    exponent = exponent - 1
  }
  if exponent < -128 || exponent > 127 {
    return (0, 0, 0, 0)
  }
  let scale = mantissa * 256.0 / brightest
  (
    clamp_byte((red * scale).to_int()),
    clamp_byte((green * scale).to_int()),
    clamp_byte((blue * scale).to_int()),
    exponent + 128,
  )
}

///|
fn clamp_byte(value : Int32) -> Int32 {
  if value < 0 {
    0
  } else if value > 255 {
    255
  } else {
    value
  }
}

///|
fn utf8_of(text : String) -> Bytes {
  @utf8.encode(text)
}

///|
fn number(writer : @wire.Writer, value : Int32) -> Unit {
  if value == 0 {
    writer.u8(0x30)
    return
  }
  let digits : Array[Byte] = []
  let mut rest = value
  while rest > 0 {
    digits.push((0x30 + rest % 10).to_byte())
    rest = rest / 10
  }
  for i in 0..<digits.length() {
    writer.u8(digits[digits.length() - 1 - i].to_int())
  }
}

///|
fn split(line : BytesView) -> Array[BytesView] {
  let fields : Array[BytesView] = []
  let mut start = 0
  for i in 0..<line.length() {
    let code = line[i].to_int()
    if code == 0x20 || code == 0x09 {
      if i > start {
        fields.push(line[start:i])
      }
      start = i + 1
    }
  }
  if line.length() > start {
    fields.push(line[start:line.length()])
  }
  fields
}

///|
fn parse_number(text : BytesView, at : Int32) -> Int32 raise @raster.Refused {
  if text.length() == 0 {
    raise @raster.Truncated(at~, want=1)
  }
  let mut value : Int64 = 0L
  for i in 0..<text.length() {
    let code = text[i].to_int()
    if code < 0x30 || code > 0x39 {
      raise @raster.Unexpected(at~, got="a length", want="digits")
    }
    value = value * 10L + (code - 0x30).to_int64()
    if value > 2_147_483_647L {
      raise @raster.Unexpected(at~, got="a length", want="a 32-bit value")
    }
  }
  value.to_int()
}

///|
/// A reader over the header lines and the bytes that follow them.
priv struct Reader {
  data : BytesView
  mut at : Int32
}

///|
fn Reader::new(data : BytesView) -> Reader {
  { data, at: 0, }
}

///|
fn Reader::line(self : Reader) -> BytesView raise @raster.Refused {
  let start = self.at
  while self.at < self.data.length() {
    if self.data[self.at].to_int() == 0x0A {
      let text = self.data[start:self.at]
      self.at = self.at + 1
      return text
    }
    self.at = self.at + 1
  }
  // A file that ends without a blank line is still readable if the resolution
  // line was the last one; anything else is truncated.
  if start > 0 {
    let text = self.data[start:self.data.length()]
    self.at = self.data.length()
    return text
  }
  raise @raster.Truncated(at=start, want=1)
}

///|
fn Reader::peek(
  self : Reader,
  count : Int32,
) -> BytesView raise @raster.Refused {
  if self.at + count > self.data.length() {
    raise @raster.Truncated(at=self.at, want=count)
  }
  self.data[self.at:self.at + count]
}

///|
fn Reader::take(
  self : Reader,
  count : Int32,
) -> BytesView raise @raster.Refused {
  let bytes = self.peek(count)
  self.at = self.at + count
  bytes
}

///|
fn Reader::skip(self : Reader, count : Int32) -> Unit raise @raster.Refused {
  ignore(self.take(count))
  ()
}

///|
fn Reader::byte(self : Reader) -> Int32 raise @raster.Refused {
  let one = self.take(1)
  one[0].to_int()
}
