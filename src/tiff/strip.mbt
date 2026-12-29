// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A page of tiles: rectangles of the page, each one a full tile's worth of
/// samples — the tiles at the right and the bottom are padded rather than cut
/// short, which is what the format asks for and what a reader of one expects.
fn read_tiles(
  data : BytesView,
  directory : Directory,
  compression : Compression,
  width : Int32,
  height : Int32,
  samples : Int32,
  bits : Int32,
  planar : Int32,
  fill_order : Int32,
  predictor : Int32,
  row_length : Int32,
  limits : @raster.Limits,
) -> FixedArray[Byte] raise @raster.Refused {
  let tile_width = directory.number(tag_tile_width, 0)
  let tile_length = directory.number(tag_tile_length, 0)
  if tile_width <= 0 || tile_length <= 0 {
    raise @raster.Unexpected(
      at=0,
      got="a tile of \{tile_width} by \{tile_length}",
      want="a tile with pixels in it",
    )
  }
  // A tile of samples narrower than a byte would have to be shifted by a bit
  // count that depends on the column it lands in; the shapes a tiled page is
  // stored in are eight and sixteen bits.
  if bits != 8 && bits != 16 {
    raise @raster.Unsupported(at=0, got="a tiled page of \{bits}-bit samples")
  }
  let planes = if planar == 2 { samples } else { 1 }
  let across = (width + tile_width - 1) / tile_width
  let down = (height + tile_length - 1) / tile_length
  let tile_row_length = if planar == 2 {
    tile_width * bits / 8
  } else {
    tile_width * samples * bits / 8
  }
  // A tile of a planar page holds one channel, so the samples the predictor
  // looks back over are its own rather than a pixel's worth.
  let within_row = if planar == 2 { 1 } else { samples }
  let pixel_size = if planar == 2 { bits / 8 } else { samples * bits / 8 }
  let offsets = directory.numbers(tag_tile_offsets)
  let counts = directory.numbers(tag_tile_byte_counts)
  if offsets.length() < across * down * planes ||
    counts.length() < across * down * planes {
    raise @raster.Unexpected(
      at=0,
      got="\{offsets.length()} tiles",
      want="\{across * down * planes} for a page this size",
    )
  }
  let raw : FixedArray[Byte] = FixedArray::make(
    row_length * height * planes,
    b'\x00',
  )
  let mut total = 0
  for plane in 0..<planes {
    for ty in 0..<down {
      for tx in 0..<across {
        let index = plane * across * down + ty * across + tx
        let offset = offsets[index]
        let length = counts[index]
        if offset < 0 ||
          length < 0 ||
          offset.to_int64() + length.to_int64() > data.length().to_int64() {
          raise @raster.Truncated(at=offset, want=length)
        }
        let body = data.clamped_view(start=offset, end=offset + length)
        let want = tile_row_length * tile_length
        total = total + want
        limits.check_bytes(total)
        let tile = inflate_strip(body, want, compression)
        if fill_order == 2 {
          for i in 0..<want {
            tile[i] = reverse_bits(tile[i].to_int()).to_byte()
          }
        }
        if predictor == 2 {
          undo_prediction(
            tile, tile_row_length, tile_length, within_row, bits, planar,
          )
        }
        let columns = if tx * tile_width + tile_width > width {
          width - tx * tile_width
        } else {
          tile_width
        }
        let rows = if ty * tile_length + tile_length > height {
          height - ty * tile_length
        } else {
          tile_length
        }
        let base = plane * row_length * height
        for row in 0..<rows {
          let source = row * tile_row_length
          let target = base +
            (ty * tile_length + row) * row_length +
            tx * tile_width * pixel_size
          for k in 0..<(columns * pixel_size) {
            raw[target + k] = tile[source + k]
          }
        }
      }
    }
  }
  raw
}

///|
/// One strip, decompressed to exactly the size the tags promised.
fn inflate_strip(
  body : BytesView,
  want : Int32,
  compression : Compression,
) -> FixedArray[Byte] raise @raster.Refused {
  match compression {
    None => {
      if body.length() < want {
        raise @raster.Truncated(at=0, want=want - body.length())
      }
      copy_to_fixed(body, want)
    }
    PackBits => unpack_bits(body, want)
    Lzw => unpack_lzw(body, want)
    Deflate => {
      // The specification says a zlib stream, and a few writers emit a bare
      // deflate one; the two-byte check tells them apart without guessing.
      let wrapped = body.length() >= 2 &&
        body[0].to_int() == 0x78 &&
        (body[0].to_int() * 256 + body[1].to_int()) % 31 == 0
      let out = if wrapped {
        @zlib.unzlib(body, limit=want) catch {
          _ => bare_inflate(body, want)
        }
      } else {
        bare_inflate(body, want)
      }
      if out.length() < want {
        raise @raster.Truncated(at=0, want=want - out.length())
      }
      copy_to_fixed(out, want)
    }
  }
}

///|
/// A deflate stream with no wrapper, and its refusal in this library's words.
fn bare_inflate(body : BytesView, want : Int32) -> Bytes raise @raster.Refused {
  @deflate.inflate(body, limit=want) catch {
    _ =>
      raise @raster.Unexpected(
        at=0,
        got="a deflate stream that does not inflate",
        want="a deflate stream",
      )
  }
}

///|
fn copy_to_fixed(data : BytesView, want : Int32) -> FixedArray[Byte] {
  let out : FixedArray[Byte] = FixedArray::make(want, b'\x00')
  for i in 0..<want {
    out[i] = data[i]
  }
  out
}

///|
fn reverse_bits(value : Int32) -> Int32 {
  let mut out = 0
  for i in 0..<8 {
    if ((value >> i) & 1) == 1 {
      out = out | (1 << (7 - i))
    }
  }
  out
}

///|
/// Horizontal differencing undone, sample by sample along each row.
///
/// Sixteen-bit samples are handled as the words they are, in the file's own
/// byte order: the addition is modulo sixty-five thousand five hundred and
/// thirty-six, which is what a sixteen-bit sample is.
fn undo_prediction(
  raw : FixedArray[Byte],
  row_length : Int32,
  rows : Int32,
  samples : Int32,
  bits : Int32,
  planar : Int32,
) -> Unit {
  if bits != 8 && bits != 16 {
    return
  }
  let step = if bits == 16 { 2 } else { 1 }
  let span = if planar == 2 { step } else { samples * step }
  let count = row_length / step
  for y in 0..<rows {
    let row = y * row_length
    for index in span..<count {
      let at = row + index * step
      if step == 1 {
        raw[at] = (raw[at].to_int() + raw[at - span].to_int()).to_byte()
      } else {
        let value = raw[at].to_int() * 256 +
          raw[at + 1].to_int() +
          (raw[at - span].to_int() * 256 + raw[at - span + 1].to_int())
        let wrapped = value & 0xFFFF
        raw[at] = ((wrapped >> 8) & 0xFF).to_byte()
        raw[at + 1] = (wrapped & 0xFF).to_byte()
      }
    }
  }
}

///|
/// The decompressed strips as one of the library's layouts.
fn assemble_page(
  raw : FixedArray[Byte],
  width : Int32,
  height : Int32,
  samples : Int32,
  bits : Int32,
  photometric : Int32,
  planar : Int32,
  row_length : Int32,
  little : Bool,
  directory : Directory,
) -> @raster.Image raise @raster.Refused {
  if photometric == 3 {
    return palette_page(raw, width, height, bits, row_length, directory)
  }
  let gray = photometric == 0 || photometric == 1
  if !gray && photometric != 2 {
    raise @raster.Unsupported(at=0, got="a photometric of \{photometric}")
  }
  let has_alpha = samples == 2 || samples == 4
  // One, two and four bits a sample are widened to eight on the way out, the way
  // a one-bit photograph is: the file packs them, the picture is still a picture.
  let eight = bits <= 8
  let format = match (gray, has_alpha, eight) {
    (true, false, true) => @raster.PixelFormat::Gray8
    (true, true, true) => @raster.PixelFormat::GrayAlpha8
    (true, false, false) => @raster.PixelFormat::Gray16
    (true, true, false) => @raster.PixelFormat::GrayAlpha16
    (false, false, true) => @raster.PixelFormat::Rgb8
    (false, true, true) => @raster.PixelFormat::Rgba8
    (false, false, false) => @raster.PixelFormat::Rgb16
    (false, true, false) => @raster.PixelFormat::Rgba16
  }
  let channels = format.channels()
  let sample_bytes = format.bytes() / channels
  let out : FixedArray[Byte] = FixedArray::make(
    width * height * format.bytes(),
    b'\x00',
  )
  let invert = photometric == 0
  let plane_step = row_length * height
  for y in 0..<height {
    for x in 0..<width {
      let target = (y * width + x) * format.bytes()
      for channel in 0..<channels {
        let value = if planar == 2 {
          read_sample(
            raw,
            channel * plane_step + y * row_length,
            x,
            bits,
            little,
          )
        } else {
          read_sample(raw, y * row_length, x * samples + channel, bits, little)
        }
        let scaled = scale_sample(value, bits, invert)
        if sample_bytes == 2 {
          out[target + channel * 2] = ((scaled >> 8) & 0xFF).to_byte()
          out[target + channel * 2 + 1] = (scaled & 0xFF).to_byte()
        } else {
          out[target + channel] = scaled.to_byte()
        }
      }
    }
  }
  @raster.Image::of(
    width,
    height,
    format,
    Bytes::from_array(out.clamped_view()),
  )
}

///|
/// The `index`th sample of a row that starts at `row`.
fn read_sample(
  raw : FixedArray[Byte],
  row : Int32,
  index : Int32,
  bits : Int32,
  little : Bool,
) -> Int32 {
  match bits {
    8 => raw[row + index].to_int()
    16 => {
      let at = row + index * 2
      let first = raw[at].to_int()
      let second = raw[at + 1].to_int()
      if little {
        (second << 8) | first
      } else {
        (first << 8) | second
      }
    }
    4 => {
      let byte = raw[row + index / 2].to_int()
      if index % 2 == 0 {
        byte >> 4
      } else {
        byte & 0xF
      }
    }
    2 => {
      let byte = raw[row + index / 4].to_int()
      (byte >> (6 - index % 4 * 2)) & 0x3
    }
    _ => {
      let byte = raw[row + index / 8].to_int()
      (byte >> (7 - index % 8)) & 1
    }
  }
}

///|
/// A sample widened to the full range of the layout it is going into.
fn scale_sample(value : Int32, bits : Int32, invert : Bool) -> Int32 {
  let wide = if bits == 16 { 65535 } else { 255 }
  if bits == 8 || bits == 16 {
    return if invert { wide - value } else { value }
  }
  let top = (1 << bits) - 1
  let scaled = (value * wide + top / 2) / top
  if invert {
    wide - scaled
  } else {
    scaled
  }
}
