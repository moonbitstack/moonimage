// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Inflate the image data, undo the row filters, and expand the samples into a
/// pixel format.
fn uncompress(
  parsed : Parsed,
  parts : Array[BytesView],
  header : Header,
  limits : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  let compressed = concat(parts)
  let raw = inflate(compressed, limits)
  let channels = channels_of(header.color)
  let bits = channels * header.depth
  let bytes_per_pixel = if bits < 8 { 1 } else { bits / 8 }
  let format = format_of(header, parsed.trns)
  let stride = header.width * format.bytes()
  let dest : FixedArray[Byte] = FixedArray::make(
    stride * header.height,
    b'\x00',
  )
  if header.interlace {
    let mut offset = 0
    for pass in 0..<7 {
      let (x0, y0, dx, dy) = pass_of(pass)
      let width = pass_size(header.width, x0, dx)
      let height = pass_size(header.height, y0, dy)
      if width == 0 || height == 0 {
        continue
      }
      let row_bytes = (width * bits + 7) / 8
      let needed = height * (row_bytes + 1)
      if offset + needed > raw.length() {
        raise @raster.Truncated(at=offset, want=offset + needed - raw.length())
      }
      let rows = unfilter(raw, offset, row_bytes, height, bytes_per_pixel)
      place(
        dest,
        stride,
        format,
        header,
        rows,
        width,
        height,
        x0,
        y0,
        dx,
        dy,
        parsed.palette,
        parsed.trns,
      )
      offset = offset + needed
    }
  } else {
    let row_bytes = (header.width * bits + 7) / 8
    let needed = header.height * (row_bytes + 1)
    if needed > raw.length() {
      raise @raster.Truncated(at=raw.length(), want=needed - raw.length())
    }
    let rows = unfilter(raw, 0, row_bytes, header.height, bytes_per_pixel)
    place(
      dest,
      stride,
      format,
      header,
      rows,
      header.width,
      header.height,
      0,
      0,
      1,
      1,
      parsed.palette,
      parsed.trns,
    )
  }
  {
    width: header.width,
    height: header.height,
    format,
    stride,
    pixels: Bytes::from_array(dest.clamped_view()),
    premultiplied: false,
    metadata: parsed.metadata,
  }
}

///|
/// Join the IDAT payloads, which a file may split across as many chunks as it
/// likes and a writer usually splits at about eight kilobytes.
fn concat(parts : Array[BytesView]) -> Bytes {
  let builder = @buffer.Buffer::Buffer()
  for part in parts {
    builder.write_bytesview(part)
  }
  builder.to_bytes()
}

///|
/// The pixel format a header and its transparency lead to.
fn format_of(header : Header, trns : Trns) -> @raster.PixelFormat {
  let wide = header.depth == 16
  match header.color {
    0 =>
      if trns is Key(_) {
        if wide {
          @raster.PixelFormat::GrayAlpha16
        } else {
          @raster.PixelFormat::GrayAlpha8
        }
      } else if wide {
        @raster.PixelFormat::Gray16
      } else {
        @raster.PixelFormat::Gray8
      }
    2 =>
      if trns is Key(_) {
        if wide {
          @raster.PixelFormat::Rgba16
        } else {
          @raster.PixelFormat::Rgba8
        }
      } else if wide {
        @raster.PixelFormat::Rgb16
      } else {
        @raster.PixelFormat::Rgb8
      }
    3 =>
      if trns is Entries(_) {
        @raster.PixelFormat::Rgba8
      } else {
        @raster.PixelFormat::Rgb8
      }
    4 =>
      if wide {
        @raster.PixelFormat::GrayAlpha16
      } else {
        @raster.PixelFormat::GrayAlpha8
      }
    _ =>
      if wide {
        @raster.PixelFormat::Rgba16
      } else {
        @raster.PixelFormat::Rgba8
      }
  }
}

///|
/// Undo the per-row filters, which are the only stateful part of the format: each
/// row is stored as a difference from the row above, or from the pixel to its
/// left, or from both.
fn unfilter(
  raw : BytesView,
  start : Int32,
  row_bytes : Int32,
  height : Int32,
  bpp : Int32,
) -> Bytes {
  let out : FixedArray[Byte] = FixedArray::make(row_bytes * height, b'\x00')
  for row in 0..<height {
    let filter = raw[start + row * (row_bytes + 1)].to_int()
    let from = start + row * (row_bytes + 1) + 1
    let to = row * row_bytes
    let above = to - row_bytes
    for index in 0..<row_bytes {
      let value = raw[from + index].to_int()
      let left = if index >= bpp { out[to + index - bpp].to_int() } else { 0 }
      let up = if row > 0 { out[above + index].to_int() } else { 0 }
      let upper_left = if row > 0 && index >= bpp {
        out[above + index - bpp].to_int()
      } else {
        0
      }
      let restored = match filter {
        0 => value
        1 => value + left
        2 => value + up
        3 => value + (left + up) / 2
        4 => value + paeth(left, up, upper_left)
        _ => value
      }
      out[to + index] = (restored & 0xFF).to_byte()
    }
  }
  Bytes::from_array(out.clamped_view())
}

///|
/// The Paeth predictor: whichever of the three neighbours the gradient points at.
fn paeth(left : Int32, up : Int32, upper_left : Int32) -> Int32 {
  let estimate = left + up - upper_left
  let to_left = if estimate > left { estimate - left } else { left - estimate }
  let to_up = if estimate > up { estimate - up } else { up - estimate }
  let to_corner = if estimate > upper_left {
    estimate - upper_left
  } else {
    upper_left - estimate
  }
  if to_left <= to_up && to_left <= to_corner {
    left
  } else if to_up <= to_corner {
    up
  } else {
    upper_left
  }
}

///|
/// Where an Adam7 pass starts and how far apart its pixels are.
fn pass_of(pass : Int32) -> (Int32, Int32, Int32, Int32) {
  match pass {
    0 => (0, 0, 8, 8)
    1 => (4, 0, 8, 8)
    2 => (0, 4, 4, 8)
    3 => (2, 0, 4, 4)
    4 => (0, 2, 2, 4)
    5 => (1, 0, 2, 2)
    _ => (0, 1, 1, 2)
  }
}

///|
/// How many pixels a pass covers along one axis.
fn pass_size(total : Int32, start : Int32, step : Int32) -> Int32 {
  if total <= start {
    0
  } else {
    (total - start + step - 1) / step
  }
}

///|
/// Turn one pass of unfiltered samples into pixels in the destination image.
fn place(
  dest : FixedArray[Byte],
  stride : Int32,
  format : @raster.PixelFormat,
  header : Header,
  rows : BytesView,
  width : Int32,
  height : Int32,
  x0 : Int32,
  y0 : Int32,
  dx : Int32,
  dy : Int32,
  palette : Palette?,
  trns : Trns,
) -> Unit raise @raster.Refused {
  let channels = channels_of(header.color)
  let depth = header.depth
  let row_bytes = (width * channels * depth + 7) / 8
  let pixel = format.bytes()
  // A sample is opaque at the top of its own depth: 255 in eight bits, 65535 in
  // sixteen, and a key only ever makes one of them transparent.
  let solid = if depth == 16 { 65535 } else { 255 }
  for row in 0..<height {
    let base = row * row_bytes
    for column in 0..<width {
      let x = x0 + column * dx
      let y = y0 + row * dy
      let to = y * stride + x * pixel
      match header.color {
        0 => {
          let value = sample(rows, base, column, depth)
          let grey = scale_sample(value, depth)
          let alpha = match trns {
            Key(red~, ..) => if value == red { 0 } else { solid }
            _ => solid
          }
          write_grey(dest, to, format, grey, alpha)
        }
        2 => {
          let r = sample(rows, base, column * 3, depth)
          let g = sample(rows, base, column * 3 + 1, depth)
          let b = sample(rows, base, column * 3 + 2, depth)
          let alpha = match trns {
            Key(red~, green~, blue~) =>
              if r == red && g == green && b == blue {
                0
              } else {
                solid
              }
            _ => solid
          }
          write_colour(dest, to, format, r, g, b, alpha)
        }
        3 => {
          let index = sample(rows, base, column, depth)
          let entry = match palette {
            Some(palette) => palette
            None =>
              raise @raster.Unexpected(
                at=0,
                got="an indexed image",
                want="a palette",
              )
          }
          if index >= entry.red.length() {
            raise @raster.Unexpected(
              at=0,
              got="palette index \{index}",
              want="an index below \{entry.red.length()}",
            )
          }
          let alpha = match trns {
            Entries(alpha~) =>
              if index < alpha.length() {
                alpha[index]
              } else {
                255
              }
            Opaque => 255
            _ => 255
          }
          dest[to] = entry.red[index].to_byte()
          dest[to + 1] = entry.green[index].to_byte()
          dest[to + 2] = entry.blue[index].to_byte()
          if pixel > 3 {
            dest[to + 3] = alpha.to_byte()
          }
        }
        4 => {
          let grey = scale_sample(sample(rows, base, column * 2, depth), depth)
          let alpha = scale_sample(
            sample(rows, base, column * 2 + 1, depth),
            depth,
          )
          write_grey(dest, to, format, grey, alpha)
        }
        _ => {
          let red = sample(rows, base, column * 4, depth)
          let green = sample(rows, base, column * 4 + 1, depth)
          let blue = sample(rows, base, column * 4 + 2, depth)
          let alpha = sample(rows, base, column * 4 + 3, depth)
          write_colour(dest, to, format, red, green, blue, alpha)
        }
      }
    }
  }
}
