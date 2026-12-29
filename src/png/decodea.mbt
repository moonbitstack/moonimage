// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn read_header(
  chunk : Chunk,
  limits : @raster.Limits,
) -> Header raise @raster.Refused {
  if chunk.data.length() != 13 {
    raise @raster.Truncated(at=chunk.at + 8, want=13 - chunk.data.length())
  }
  let width = be32(chunk.data, 0)
  let height = be32(chunk.data, 4)
  let depth = chunk.data[8].to_int()
  let color = chunk.data[9].to_int()
  let compression = chunk.data[10].to_int()
  let filter = chunk.data[11].to_int()
  let interlace = chunk.data[12].to_int()
  if width == 0 || height == 0 {
    raise @raster.Unexpected(
      at=chunk.at + 8,
      got="a header with no pixels",
      want="a width and a height above zero",
    )
  }
  limits.check(width, height)
  if compression != 0 {
    raise @raster.Unsupported(
      at=chunk.at + 18,
      got="compression \{compression}",
    )
  }
  if filter != 0 {
    raise @raster.Unsupported(at=chunk.at + 19, got="filter method \{filter}")
  }
  if interlace > 1 {
    raise @raster.Unexpected(
      at=chunk.at + 20,
      got="interlace \{interlace}",
      want="0 or 1",
    )
  }
  let allowed = match color {
    0 => depth == 1 || depth == 2 || depth == 4 || depth == 8 || depth == 16
    2 => depth == 8 || depth == 16
    3 => depth == 1 || depth == 2 || depth == 4 || depth == 8
    4 => depth == 8 || depth == 16
    6 => depth == 8 || depth == 16
    _ => false
  }
  if !allowed {
    raise @raster.Unexpected(
      at=chunk.at + 16,
      got="depth \{depth} with colour type \{color}",
      want="a depth that colour type allows",
    )
  }
  { width, height, depth, color, interlace: interlace == 1, }
}

///|
fn read_palette(chunk : Chunk) -> Palette raise @raster.Refused {
  let length = chunk.data.length()
  if length == 0 || length % 3 != 0 || length > 768 {
    raise @raster.Unexpected(
      at=chunk.at,
      got="a palette of \{length} bytes",
      want="a multiple of three, up to 768",
    )
  }
  let red : Array[Int32] = []
  let green : Array[Int32] = []
  let blue : Array[Int32] = []
  for entry in 0..<(length / 3) {
    red.push(chunk.data[entry * 3].to_int())
    green.push(chunk.data[entry * 3 + 1].to_int())
    blue.push(chunk.data[entry * 3 + 2].to_int())
  }
  { red, green, blue, }
}

///|
fn read_trns(chunk : Chunk, palette : Palette?) -> Trns raise @raster.Refused {
  match palette {
    Some(palette) => {
      if chunk.data.length() > palette.red.length() {
        raise @raster.Unexpected(
          at=chunk.at,
          got="more alphas than palette entries",
          want="at most one per entry",
        )
      }
      let alpha : Array[Int32] = []
      for index in 0..<chunk.data.length() {
        alpha.push(chunk.data[index].to_int())
      }
      Entries(alpha~)
    }
    None =>
      // Without a palette, `tRNS` is a sample value that means transparent: two
      // bytes for grey, six for colour. It has to wait for the header to know
      // which, and the header is read first, so the shape of the chunk decides.
      if chunk.data.length() == 2 {
        let value = be16(chunk.data, 0)
        Key(red=value, green=value, blue=value)
      } else if chunk.data.length() == 6 {
        Key(
          red=be16(chunk.data, 0),
          green=be16(chunk.data, 2),
          blue=be16(chunk.data, 4),
        )
      } else {
        raise @raster.Unexpected(
          at=chunk.at,
          got="a key of \{chunk.data.length()} bytes",
          want="two for grey, six for colour",
        )
      }
  }
}

///|
fn read_chromaticities(
  chunk : Chunk,
) -> @raster.Chromaticities raise @raster.Refused {
  if chunk.data.length() != 32 {
    raise @raster.Truncated(at=chunk.at, want=32 - chunk.data.length())
  }
  let scale = 100_000.0
  {
    white_x: be32(chunk.data, 0).to_double() / scale,
    white_y: be32(chunk.data, 4).to_double() / scale,
    red_x: be32(chunk.data, 8).to_double() / scale,
    red_y: be32(chunk.data, 12).to_double() / scale,
    green_x: be32(chunk.data, 16).to_double() / scale,
    green_y: be32(chunk.data, 20).to_double() / scale,
    blue_x: be32(chunk.data, 24).to_double() / scale,
    blue_y: be32(chunk.data, 28).to_double() / scale,
  }
}

///|
fn read_icc(
  chunk : Chunk,
  limits : @raster.Limits,
) -> @raster.Icc raise @raster.Refused {
  let name_end = find_zero(chunk.data, 0)
  if name_end < 0 || name_end + 2 > chunk.data.length() {
    raise @raster.Unexpected(
      at=chunk.at,
      got="a profile with no name",
      want="a name then a method",
    )
  }
  let scheme = chunk.data[name_end + 1].to_int()
  if scheme != 0 {
    raise @raster.Unsupported(
      at=chunk.at + 8 + name_end + 1,
      got="profile method \{scheme}",
    )
  }
  let compressed = chunk.data.clamped_view(
    start=name_end + 2,
    end=chunk.data.length(),
  )
  let profile = inflate(compressed, limits)
  { name: latin1(chunk.data.clamped_view(start=0, end=name_end)), profile, }
}

///|
fn read_text(chunk : Chunk) -> @raster.Text raise @raster.Refused {
  let keyword_end = find_zero(chunk.data, 0)
  if keyword_end < 0 {
    raise @raster.Unexpected(
      at=chunk.at,
      got="a keyword with no end",
      want="a null-terminated keyword",
    )
  }
  @raster.Text::Latin(
    keyword=latin1(chunk.data.clamped_view(start=0, end=keyword_end)),
    text=latin1(
      chunk.data.clamped_view(start=keyword_end + 1, end=chunk.data.length()),
    ),
  )
}

///|
fn read_ztxt(
  chunk : Chunk,
  limits : @raster.Limits,
) -> @raster.Text raise @raster.Refused {
  let keyword_end = find_zero(chunk.data, 0)
  if keyword_end < 0 || keyword_end + 2 > chunk.data.length() {
    raise @raster.Unexpected(
      at=chunk.at,
      got="a keyword with no end",
      want="a null-terminated keyword",
    )
  }
  let scheme = chunk.data[keyword_end + 1].to_int()
  if scheme != 0 {
    raise @raster.Unsupported(
      at=chunk.at + 8 + keyword_end + 1,
      got="text method \{scheme}",
    )
  }
  let compressed = chunk.data.clamped_view(
    start=keyword_end + 2,
    end=chunk.data.length(),
  )
  @raster.Text::Compressed(
    keyword=latin1(chunk.data.clamped_view(start=0, end=keyword_end)),
    text=latin1(inflate(compressed, limits)),
  )
}

///|
fn read_itxt(
  chunk : Chunk,
  limits : @raster.Limits,
) -> @raster.Text raise @raster.Refused {
  let name_end = find_zero(chunk.data, 0)
  if name_end < 0 || name_end + 3 > chunk.data.length() {
    raise @raster.Unexpected(
      at=chunk.at,
      got="an international text with no keyword",
      want="a keyword",
    )
  }
  let compressed = chunk.data[name_end + 1].to_int() == 1
  let scheme = chunk.data[name_end + 2].to_int()
  if compressed && scheme != 0 {
    raise @raster.Unsupported(
      at=chunk.at + 8 + name_end + 2,
      got="text method \{scheme}",
    )
  }
  let language_end = find_zero(chunk.data, name_end + 3)
  if language_end < 0 {
    raise @raster.Unexpected(
      at=chunk.at,
      got="a language tag with no end",
      want="a null-terminated tag",
    )
  }
  let translated_end = find_zero(chunk.data, language_end + 1)
  if translated_end < 0 {
    raise @raster.Unexpected(
      at=chunk.at,
      got="a translated keyword with no end",
      want="a null-terminated keyword",
    )
  }
  let body = chunk.data.clamped_view(
    start=translated_end + 1,
    end=chunk.data.length(),
  )
  let text = if compressed { inflate(body, limits) } else { body.to_owned() }
  @raster.Text::International(
    keyword=latin1(chunk.data.clamped_view(start=0, end=name_end)),
    language=latin1(
      chunk.data.clamped_view(start=name_end + 3, end=language_end),
    ),
    translated=utf8_text(
      chunk.data.clamped_view(start=language_end + 1, end=translated_end),
    ),
    text=utf8_text(text),
  )
}

///|
fn read_frame(
  chunk : Chunk,
  limits : @raster.Limits,
) -> FrameData raise @raster.Refused {
  if chunk.data.length() != 26 {
    raise @raster.Truncated(at=chunk.at, want=26 - chunk.data.length())
  }
  let width = be32(chunk.data, 4)
  let height = be32(chunk.data, 8)
  if width == 0 || height == 0 {
    raise @raster.Unexpected(
      at=chunk.at + 12,
      got="a frame with no pixels",
      want="a width and a height above zero",
    )
  }
  limits.check(width, height)
  {
    width,
    height,
    x: be32(chunk.data, 12),
    y: be32(chunk.data, 16),
    delay_num: be16(chunk.data, 20),
    delay_den: be16(chunk.data, 22),
    dispose: chunk.data[24].to_int(),
    blend: chunk.data[25].to_int(),
    parts: [],
  }
}

///|
/// The offset of the next zero byte, or -1 when there is none.
fn find_zero(data : BytesView, from : Int32) -> Int32 {
  let mut index = from
  while index < data.length() {
    if data[index].to_int() == 0 {
      return index
    }
    index = index + 1
  }
  -1
}

///|
fn be16(data : BytesView, at : Int32) -> Int32 {
  data[at].to_int() * 256 + data[at + 1].to_int()
}

///|
fn be32(data : BytesView, at : Int32) -> Int32 {
  data[at].to_int() * 16_777_216 +
  data[at + 1].to_int() * 65_536 +
  data[at + 2].to_int() * 256 +
  data[at + 3].to_int()
}

///|
/// Inflate a zlib stream, turning the compressor's refusal into this library's.
fn inflate(
  data : BytesView,
  limits : @raster.Limits,
) -> Bytes raise @raster.Refused {
  @zlib.unzlib(data, limit=limits.bytes) catch {
    _ =>
      raise @raster.Unexpected(
        at=0,
        got="a deflate stream that does not decode",
        want="a complete zlib stream",
      )
  }
}
