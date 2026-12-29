// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// How well a filtered row compresses, as far as can be told without compressing
/// it: the sum of the absolute values, read as signed bytes.
fn score_of(row : Bytes) -> Int32 {
  let mut total = 0
  for index in 0..<row.length() {
    let value = row[index].to_int()
    total = total + (if value < 128 { value } else { 256 - value })
  }
  total
}

///|
/// A chunk: its length, its type, its data, and the CRC over type and data.
fn write_chunk(writer : @wire.Writer, kind : String, data : BytesView) -> Unit {
  writer.u32_be(data.length())
  let kind_bytes = @buffer.Buffer::Buffer()
  for character in kind {
    kind_bytes.write_byte((character.to_int() & 0xFF).to_byte())
  }
  let tag = kind_bytes.to_bytes()
  writer.bytes(tag)
  writer.bytes(data)
  let mut crc = 0xFFFF_FFFFU
  for index in 0..<4 {
    crc = crc_step(crc, tag[index].to_int())
  }
  for index in 0..<data.length() {
    crc = crc_step(crc, data[index].to_int())
  }
  writer.u32_be((crc ^ 0xFFFF_FFFFU).reinterpret_as_int())
}

///|
/// A frame's control chunk: where it goes, how long it stays, and what to do with
/// the rectangle afterwards.
fn frame_control(
  sequence : Int32,
  frame : @raster.Frame,
  width : Int32,
  height : Int32,
) -> Bytes {
  let chunk = @wire.Writer::new()
  chunk.u32_be(sequence)
  chunk.u32_be(width)
  chunk.u32_be(height)
  chunk.u32_be(frame.x)
  chunk.u32_be(frame.y)
  // Milliseconds over a thousand: exact for any delay a file can hold, and what
  // every writer that does not care about the old hundredths writes.
  chunk.u16_be(if frame.delay > 65_535 { 65_535 } else { frame.delay })
  chunk.u16_be(1000)
  chunk.u8(
    match frame.dispose {
      @raster.Dispose::Keep => 0
      @raster.Dispose::Background => 1
      @raster.Dispose::Previous => 2
    },
  )
  chunk.u8(if frame.blend == @raster.Blend::Source { 0 } else { 1 })
  chunk.to_bytes()
}

///|
/// The chunks that carry what the file says about itself.
fn write_metadata(writer : @wire.Writer, metadata : @raster.Metadata) -> Unit {
  match metadata.gamma {
    Some(gamma) => {
      let chunk = @wire.Writer::new()
      chunk.u32_be((gamma * 100_000.0 + 0.5).to_int())
      write_chunk(writer, "gAMA", chunk.to_bytes())
    }
    None => ()
  }
  match metadata.chromaticities {
    Some(colour) => {
      let chunk = @wire.Writer::new()
      for
        value in [
          colour.white_x,
          colour.white_y,
          colour.red_x,
          colour.red_y,
          colour.green_x,
          colour.green_y,
          colour.blue_x,
          colour.blue_y,
        ] {
        chunk.u32_be((value * 100_000.0 + 0.5).to_int())
      }
      write_chunk(writer, "cHRM", chunk.to_bytes())
    }
    None => ()
  }
  match metadata.intent {
    Some(intent) => {
      let chunk = @wire.Writer::new()
      chunk.u8(intent.code())
      write_chunk(writer, "sRGB", chunk.to_bytes())
    }
    None => ()
  }
  match metadata.icc {
    Some(icc) => {
      let chunk = @wire.Writer::new()
      chunk.bytes(to_latin1(icc.name))
      chunk.u8(0)
      chunk.u8(0)
      chunk.bytes(@zlib.zlib(icc.profile))
      write_chunk(writer, "iCCP", chunk.to_bytes())
    }
    None => ()
  }
  for text in metadata.texts {
    match text {
      @raster.Text::Latin(keyword~, text~) => {
        let chunk = @wire.Writer::new()
        chunk.bytes(to_latin1(keyword))
        chunk.u8(0)
        chunk.bytes(to_latin1(text))
        write_chunk(writer, "tEXt", chunk.to_bytes())
      }
      @raster.Text::Compressed(keyword~, text~) => {
        let chunk = @wire.Writer::new()
        chunk.bytes(to_latin1(keyword))
        chunk.u8(0)
        chunk.u8(0)
        chunk.bytes(@zlib.zlib(to_latin1(text)))
        write_chunk(writer, "zTXt", chunk.to_bytes())
      }
      @raster.Text::International(keyword~, language~, translated~, text~) => {
        let chunk = @wire.Writer::new()
        chunk.bytes(to_latin1(keyword))
        chunk.u8(0)
        chunk.u8(0)
        chunk.u8(0)
        chunk.bytes(to_latin1(language))
        chunk.u8(0)
        chunk.bytes(to_utf8(translated))
        chunk.u8(0)
        chunk.bytes(to_utf8(text))
        write_chunk(writer, "iTXt", chunk.to_bytes())
      }
    }
  }
}

///|
/// A string as Latin-1. A character outside it becomes a question mark, which is
/// what a `tEXt` chunk has room for; a caller with more to say writes an `iTXt`.
fn to_latin1(text : String) -> Bytes {
  let builder = @buffer.Buffer::Buffer()
  for character in text {
    let code = character.to_int()
    builder.write_byte((if code > 0xFF { 0x3F } else { code }).to_byte())
  }
  builder.to_bytes()
}

///|
/// A string as UTF-8, which is what an `iTXt` chunk carries.
fn to_utf8(text : String) -> Bytes {
  @utf8.encode(text)
}

///|
/// The image as a palette file, or `None` when it has too many colours to be one.
///
/// A palette replaces three bytes of colour with one index, so a sprite that
/// uses twelve colours becomes a twelfth of its size; a photograph has no hope
/// of fitting, and the caller falls back to true colour without being told.
fn paletted(image : @raster.Image, options : EncodeOptions) -> Bytes? {
  let source = image.convert(@raster.PixelFormat::Rgba8)
  let total = source.width * source.height
  if total == 0 {
    return None
  }
  let colours : Array[UInt32] = []
  let seen = @hashmap.HashMap::HashMap([], capacity=256)
  for index in 0..<total {
    let at = index * 4
    let argb = (source.pixels[at + 3].to_int().reinterpret_as_uint() << 24) |
      (source.pixels[at].to_int().reinterpret_as_uint() << 16) |
      (source.pixels[at + 1].to_int().reinterpret_as_uint() << 8) |
      source.pixels[at + 2].to_int().reinterpret_as_uint()
    if seen.get(argb) is None {
      if colours.length() >= 256 {
        return None
      }
      seen.set(argb, colours.length())
      colours.push(argb)
    }
  }
  let count = colours.length()
  let depth = if count <= 2 {
    1
  } else if count <= 4 {
    2
  } else if count <= 16 {
    4
  } else {
    8
  }
  let per_byte = 8 / depth
  let row_bytes = (source.width + per_byte - 1) / per_byte
  // The packed indices are a grey image of `row_bytes` columns, which is what
  // lets the same filter and deflate code write them.
  let packed : FixedArray[Byte] = FixedArray::make(
    row_bytes * source.height,
    b'\x00',
  )
  for y in 0..<source.height {
    for x in 0..<source.width {
      let at = (y * source.width + x) * 4
      let argb = (source.pixels[at + 3].to_int().reinterpret_as_uint() << 24) |
        (source.pixels[at].to_int().reinterpret_as_uint() << 16) |
        (source.pixels[at + 1].to_int().reinterpret_as_uint() << 8) |
        source.pixels[at + 2].to_int().reinterpret_as_uint()
      let value = seen.get(argb).unwrap_or(0)
      // The leftmost pixel of a byte is the most significant bits of it.
      let shift = 8 - depth * (x % per_byte + 1)
      let to = y * row_bytes + x / per_byte
      packed[to] = (packed[to].to_int() | (value << shift)).to_byte()
    }
  }
  let rows = @raster.Image::of(
    row_bytes,
    source.height,
    @raster.PixelFormat::Gray8,
    Bytes::from_array(packed.clamped_view()),
    metadata=source.metadata,
  ) catch {
    _ => return None
  }
  let writer = @wire.Writer::new()
  writer.bytes(signature)
  let header = @wire.Writer::new()
  header.u32_be(source.width)
  header.u32_be(source.height)
  header.u8(depth)
  header.u8(3)
  header.u8(0)
  header.u8(0)
  header.u8(0)
  write_chunk(writer, "IHDR", header.to_bytes())
  if options.metadata {
    write_metadata(writer, source.metadata)
  }
  let table = @wire.Writer::new()
  for colour in colours {
    table.u8(((colour >> 16) & 0xFFU).reinterpret_as_int())
    table.u8(((colour >> 8) & 0xFFU).reinterpret_as_int())
    table.u8((colour & 0xFFU).reinterpret_as_int())
  }
  write_chunk(writer, "PLTE", table.to_bytes())
  // Alpha is a chunk of its own, and it stops at the last entry that needs one:
  // everything after it is opaque by definition.
  let mut last_alpha = -1
  for index in 0..<count {
    if ((colours[index] >> 24) & 0xFFU) != 255U {
      last_alpha = index
    }
  }
  if last_alpha >= 0 {
    let alphas = @wire.Writer::new()
    for index in 0..<count {
      let alpha = ((colours[index] >> 24) & 0xFFU).reinterpret_as_int()
      alphas.u8(if index <= last_alpha { alpha } else { 255 })
    }
    write_chunk(writer, "tRNS", alphas.to_bytes())
  }
  let data = image_bytes(rows, options)
  let mut offset = 0
  while offset < data.length() {
    let take = if offset + 8_000 > data.length() {
      data.length() - offset
    } else {
      8_000
    }
    write_chunk(
      writer,
      "IDAT",
      data.clamped_view(start=offset, end=offset + take),
    )
    offset = offset + take
  }
  write_chunk(writer, "IEND", b"")
  Some(writer.to_bytes())
}
