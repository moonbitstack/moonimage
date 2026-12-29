// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Run-length coded rows, which BMP calls BI_RLE8 and BI_RLE4.
///
/// The codes alternate between a run of one index repeated and a block of
/// indices written out, with three escapes: end of line, end of bitmap, and a
/// delta that moves the cursor without writing anything.
fn read_run_length(
  bytes : BytesView,
  info : Info,
  format : @raster.PixelFormat,
) -> @raster.Image raise @raster.Refused {
  let palette = read_palette(bytes, info)
  let indices : FixedArray[Byte] = FixedArray::make(
    info.width * info.height,
    b'\x00',
  )
  let cursor = @wire.Cursor::new(bytes)
  cursor.seek(info.offset)
  let mut x = 0
  let mut y = info.height - 1
  let mut running = true
  while running && y >= 0 && !cursor.is_empty() {
    let count = cursor.u8()
    if count > 0 {
      let value = cursor.u8()
      for step in 0..<count {
        let index = if info.bits == 8 {
          value
        } else if step % 2 == 0 {
          value >> 4
        } else {
          value & 0xF
        }
        put_index(indices, info.width, info.height, x, y, index)
        x = x + 1
      }
    } else {
      let escape = cursor.u8()
      match escape {
        0 => {
          x = 0
          y = y - 1
        }
        1 => running = false
        2 => {
          x = x + cursor.u8()
          y = y - cursor.u8()
        }
        _ => {
          // An absolute block: `escape` indices, packed two to a byte when the
          // pixels are four bits, and padded to a word.
          let at = cursor.at()
          let mut step = 0
          if info.bits == 8 {
            while step < escape {
              let value = cursor.u8()
              put_index(indices, info.width, info.height, x, y, value)
              x = x + 1
              step = step + 1
            }
            let used = cursor.at() - at
            if used % 2 == 1 && !cursor.is_empty() {
              cursor.skip(1)
            }
          } else {
            while step < escape {
              let value = cursor.u8()
              put_index(indices, info.width, info.height, x, y, value >> 4)
              x = x + 1
              step = step + 1
              if step < escape {
                put_index(indices, info.width, info.height, x, y, value & 0xF)
                x = x + 1
                step = step + 1
              }
            }
            let used = cursor.at() - at
            if used % 2 == 1 && !cursor.is_empty() {
              cursor.skip(1)
            }
          }
        }
      }
    }
  }
  let stride = info.width * format.bytes()
  let out : FixedArray[Byte] = FixedArray::make(stride * info.height, b'\x00')
  for row in 0..<info.height {
    for column in 0..<info.width {
      let (r, g, b, _) = palette_entry(
        palette,
        indices[row * info.width + column].to_int(),
      )
      let to = row * stride + column * format.bytes()
      out[to] = r.to_byte()
      out[to + 1] = g.to_byte()
      out[to + 2] = b.to_byte()
      if format.bytes() > 3 {
        out[to + 3] = (255).to_byte()
      }
    }
  }
  assemble_image(info, format, out)
}

///|
fn put_index(
  indices : FixedArray[Byte],
  width : Int32,
  height : Int32,
  x : Int32,
  y : Int32,
  value : Int32,
) -> Unit {
  if x >= 0 && x < width && y >= 0 && y < height {
    indices[y * width + x] = (value & 0xFF).to_byte()
  }
}

///|
fn assemble_image(
  info : Info,
  format : @raster.PixelFormat,
  pixels : FixedArray[Byte],
) -> @raster.Image {
  {
    width: info.width,
    height: info.height,
    format,
    stride: info.width * format.bytes(),
    pixels: Bytes::from_array(pixels.clamped_view()),
    premultiplied: false,
    metadata: @raster.Metadata::default(),
  }
}
