// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A part whose chunks are tiles: one rectangle of the picture each, in the
/// order the tiles run, with the tiles at the right and the bottom cropped to
/// the window rather than padded with whatever was there.
fn decode_tiles(
  bytes : BytesView,
  part : Part,
  out : FixedArray[Byte],
  width : Int32,
  height : Int32,
  tile_width : Int32,
  tile_height : Int32,
  number : Int32?,
  b44_logs : FixedArray[Int32],
) -> Unit raise @raster.Refused {
  let across = (width + tile_width - 1) / tile_width
  let down = (height + tile_height - 1) / tile_height
  let sample_row = width * 16
  for ty in 0..<down {
    for tx in 0..<across {
      let index = ty * across + tx
      // A file with more levels than the first holds their entries after these,
      // and they are not this reader's: the picture is the first level.
      if index >= part.chunks {
        raise @raster.Truncated(at=part.table + index * 8, want=8)
      }
      let offset = le64(bytes, part.table + index * 8)
      let mut head = offset
      match number {
        Some(part_index) => {
          if offset < 0 || offset.to_int64() + 24L > bytes.length().to_int64() {
            raise @raster.Truncated(at=offset, want=24)
          }
          if le32(bytes, offset) != part_index {
            raise @raster.Unexpected(
              at=offset,
              got="a tile of another part",
              want="the tile this part's table points at",
            )
          }
          head = offset + 4
        }
        None => ()
      }
      if head < 0 || head.to_int64() + 20L > bytes.length().to_int64() {
        raise @raster.Truncated(at=head, want=20)
      }
      let tile_x = le32(bytes, head)
      let tile_y = le32(bytes, head + 4)
      // The two level coordinates that follow say which level of a mipmapped
      // file the tile belongs to; the first level is the picture.
      let level_x = le32(bytes, head + 8)
      let level_y = le32(bytes, head + 12)
      if tile_x < 0 || tile_x >= across || tile_y < 0 || tile_y >= down {
        raise @raster.Unexpected(
          at=head,
          got="a tile at (\{tile_x}, \{tile_y})",
          want="a tile inside the picture",
        )
      }
      if level_x != 0 || level_y != 0 {
        raise @raster.Unsupported(at=head + 8, got="a tile of a lower level")
      }
      let length = le32(bytes, head + 16)
      if length < 0 ||
        head.to_int64() + 20L + length.to_int64() > bytes.length().to_int64() {
        raise @raster.Truncated(at=head + 16, want=length)
      }
      let x0 = tile_x * tile_width
      let y0 = tile_y * tile_height
      let columns = if x0 + tile_width > width {
        width - x0
      } else {
        tile_width
      }
      let lines = if y0 + tile_height > height {
        height - y0
      } else {
        tile_height
      }
      let body = bytes.clamped_view(start=head + 20, end=head + 20 + length)
      let data = unpack_chunk(
        body,
        part.compression,
        part.channels,
        columns,
        lines,
        row_size(part.channels, columns) * lines,
        b44_logs,
      )
      place_region(out, data, part.channels, columns, lines, x0, y0, sample_row)
    }
  }
}

///|
/// A chunk, unpacked into the bytes of the rows it holds.
fn unpack_chunk(
  body : BytesView,
  compression : Compression,
  channels : Array[Channel],
  width : Int32,
  lines : Int32,
  want : Int32,
  b44_logs : FixedArray[Int32],
) -> Bytes raise @raster.Refused {
  // A chunk that did not get smaller is stored as it came, whichever compression
  // the file names: a reader tells the two apart by the length, because a
  // compressed chunk is always shorter than the pixels it holds.
  if body.length() >= want {
    // PIZ stores its words little-endian even when it stores them as they came,
    // so its uncompressed chunks still need turning over.
    return match compression {
      Piz => piz_plain(body, want, channels, width, lines)
      _ => Bytes::from_array(body.to_array())
    }
  }
  match compression {
    None => Bytes::from_array(body.to_array())
    Rle => unpack_rle(body, want)
    Piz => piz_unpack(body, want, channels, width, lines)
    Pxr24 => pxr24_unpack(body, want, channels, width, lines)
    B44 | B44a => b44_unpack(body, channels, width, lines, logs=b44_logs)
    Dwaa | Dwab => dwa_unpack(body, channels, width, lines)
    _ => inflate(body, want, compression)
  }
}

///|
/// A rectangle of the chunk's bytes written into the picture at the place it
/// belongs.
fn place_region(
  out : FixedArray[Byte],
  data : BytesView,
  channels : Array[Channel],
  width : Int32,
  lines : Int32,
  x0 : Int32,
  y0 : Int32,
  sample_row : Int32,
) -> Unit {
  let mut at = 0
  for line in 0..<lines {
    let row = (y0 + line) * sample_row
    for channel in channels {
      let give = channel_value(channel.name)
      for x in 0..<width {
        let value = sample_of(data, at, channel.sample)
        at = at + channel.sample
        if give == 4 {
          // A luminance channel is the picture in grey, so it fills all three
          // of red, green and blue.
          @raster.put_float(out, row + (x0 + x) * 16, value)
          @raster.put_float(out, row + (x0 + x) * 16 + 4, value)
          @raster.put_float(out, row + (x0 + x) * 16 + 8, value)
        } else if give >= 0 {
          @raster.put_float(out, row + (x0 + x) * 16 + give * 4, value)
        }
      }
    }
  }
}

///|
/// Which of the four samples of the result a channel fills, or minus one for a
/// channel this library has no place for.
fn channel_value(name : String) -> Int32 {
  if name == "R" {
    0
  } else if name == "G" {
    1
  } else if name == "B" {
    2
  } else if name == "A" {
    3
  } else if name == "Y" {
    4
  } else {
    -1
  }
}

///|
/// How many bytes one scanline of all the channels takes.
fn row_size(channels : Array[Channel], width : Int32) -> Int32 {
  let mut total = 0
  for channel in channels {
    total = total + width * channel.sample
  }
  total
}

///|
fn sample_of(data : BytesView, at : Int32, size : Int32) -> Float {
  if size == 2 {
    half_to_float(le16(data, at))
  } else if size == 4 {
    Float::reinterpret_from_uint(le32(data, at).reinterpret_as_uint())
  } else {
    // A thirty-two-bit unsigned sample is a mask or an index rather than a
    // colour; it is scaled into the range a sample lives in.
    Float::from_double(le32(data, at).to_double() / 4294967295.0)
  }
}

///|
/// One header, and where the next one begins.
///
/// A header is a list of attributes, and a reader skips the ones it does not
/// know by length. The ones that matter here are the channels, the compression,
/// the data window, and — for a tiled part — the size of a tile.
fn read_part(
  bytes : BytesView,
  start : Int32,
) -> (Part, Int32) raise @raster.Refused {
  let mut at = start
  let mut channels : Array[Channel] = []
  let mut compression = Zip
  let mut tiles : (Int32, Int32)? = None
  let mut counted = -1
  let window = (0, 0, -1, -1)
  let mut seen_window = false
  let mut data_window = window
  while true {
    if at >= bytes.length() {
      raise @raster.Truncated(at~, want=1)
    }
    if bytes[at].to_int() == 0 {
      at = at + 1
      break
    }
    let name = cstring(bytes, at)
    at = name.1
    let kind = cstring(bytes, at)
    at = kind.1
    let size = le32(bytes, at)
    at = at + 4
    if size < 0 || at + size > bytes.length() {
      raise @raster.Truncated(at~, want=size)
    }
    let body = bytes.clamped_view(start=at, end=at + size)
    if name.0 == "channels" {
      channels = read_channels(body)
    } else if name.0 == "compression" {
      let code = body[0].to_int()
      compression = match Compression::of(code) {
        Some(known) => known
        None => raise @raster.Unsupported(at~, got="a compression of \{code}")
      }
    } else if name.0 == "dataWindow" {
      if body.length() < 16 {
        raise @raster.Truncated(at~, want=16)
      }
      data_window = (
        le32(body, 0),
        le32(body, 4),
        le32(body, 8),
        le32(body, 12),
      )
      seen_window = true
    } else if name.0 == "tiles" {
      if body.length() < 9 {
        raise @raster.Truncated(at~, want=9)
      }
      let tile_width = le32(body, 0)
      let tile_height = le32(body, 4)
      if tile_width <= 0 || tile_height <= 0 {
        raise @raster.Unexpected(
          at~,
          got="a tile of \{tile_width} by \{tile_height}",
          want="a tile with pixels in it",
        )
      }
      // The ninth byte is the level mode, and the tenth the rounding of a
      // level; neither changes where the first level's tiles are.
      tiles = Some((tile_width, tile_height))
    } else if name.0 == "chunkCount" {
      if body.length() < 4 {
        raise @raster.Truncated(at~, want=4)
      }
      counted = le32(body, 0)
    } else if name.0 == "type" {
      let kind = ascii(body)
      if kind != "scanlineimage" && kind != "tiledimage" {
        raise @raster.Unsupported(at~, got="a part of type \{kind}")
      }
    }
    at = at + size
  }
  if !seen_window {
    raise @raster.Unexpected(
      at=start,
      got="a header with no data window",
      want="a dataWindow attribute",
    )
  }
  if channels.is_empty() {
    raise @raster.Unexpected(
      at=start,
      got="a header with no channels",
      want="a channels attribute",
    )
  }
  let width = data_window.2 - data_window.0 + 1
  let height = data_window.3 - data_window.1 + 1
  let chunks = if counted >= 0 {
    // A part of a file with several writes how many chunks it has, because a
    // reader cannot know which compression each part uses until it has read
    // them all.
    counted
  } else {
    match tiles {
      Some((tile_width, tile_height)) =>
        (width + tile_width - 1) /
        tile_width *
        ((height + tile_height - 1) / tile_height)
      None => {
        let per_chunk = lines_per_chunk(compression)
        (height + per_chunk - 1) / per_chunk
      }
    }
  }
  (
    { channels, compression, window: data_window, tiles, chunks, table: at, },
    at,
  )
}

///|
/// The channel list: a name, how wide the samples are, and two words the format
/// reserves for sampling rates that nothing writes.
fn read_channels(body : BytesView) -> Array[Channel] raise @raster.Refused {
  let channels : Array[Channel] = []
  let mut at = 0
  while at < body.length() && body[at].to_int() != 0 {
    let name = cstring(body, at)
    at = name.1
    if at + 16 > body.length() {
      raise @raster.Truncated(at~, want=16)
    }
    let kind = le32(body, at)
    let sample = match kind {
      0 => 4
      1 => 2
      2 => 4
      _ => raise @raster.Unsupported(at~, got="a sample type of \{kind}")
    }
    // A byte the specification calls `pLinear`, then three reserved ones.
    let linear = body[at + 4].to_int() != 0
    channels.push({ name: name.0, sample, kind, linear, })
    at = at + 16
  }
  channels
}
