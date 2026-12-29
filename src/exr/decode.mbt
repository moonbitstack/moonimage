// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// OpenEXR: a picture of light, with a header that says what each channel means.
//
// The header is a list of attributes, each with a name, a type and a length, so
// a reader skips what it does not know instead of failing on it. Two attributes
// decide how the pixels are laid out: the channel list, which names each channel
// and says how wide its samples are, and the compression, which says how a chunk
// of scanlines was packed.
//
// A chunk holds a whole number of scanlines — one for RLE and ZIPS, sixteen for
// ZIP, thirty-two for PIZ — and inside it the channels come one after another,
// each contributing one row of samples per scanline. Before compressing, the
// bytes are split into two halves and differenced, which is what makes a
// photograph of a lit surface compress at all: neighbouring samples differ by a
// little, and a little is mostly zero in the high byte.
//
// PIZ does something else again: it hides inside the wavelet in `piz.mbt`, which
// looks at the picture rather than at the bytes.
//
// https://openexr.com/en/latest/OpenEXRFileLayout.html

///|
/// How a chunk of scanlines was packed.
#derive(Eq, Debug)
pub(all) enum Compression {
  /// As they are.
  None
  /// A byte-oriented run-length code.
  Rle
  /// Deflate, one scanline to a chunk.
  Zips
  /// Deflate, sixteen scanlines to a chunk.
  Zip
  /// A bitmap of the words used, a wavelet, and a Huffman code.
  Piz
  /// Twenty-four bits of every sample, split by significance and differenced.
  Pxr24
  /// Blocks of four by four halves, fourteen bytes each: four bits of a sample
  /// kept, everything below them dropped.
  B44
  /// The same, with a block of one value written in three bytes instead.
  B44a
  /// Eight-by-eight blocks of a picture turned into frequencies and quantized,
  /// thirty-two scanlines to a chunk.
  Dwaa
  /// The same with two hundred and fifty-six scanlines to a chunk, which suits a
  /// photograph better and a strip of a tiled render worse.
  Dwab
}

///|
pub extend Compression with Eq::{equal, not_equal}

///|
pub extend Compression with Debug::{to_repr}

///|
/// The number a file writes for this compression.
pub fn Compression::code(self : Compression) -> Int32 {
  match self {
    None => 0
    Rle => 1
    Zips => 2
    Zip => 3
    Piz => 4
    Pxr24 => 5
    B44 => 6
    B44a => 7
    Dwaa => 8
    Dwab => 9
  }
}

///|
/// The compression a number stands for, or `None` for one this library does not
/// read.
pub fn Compression::of(code : Int32) -> Compression? {
  match code {
    0 => Some(None)
    1 => Some(Rle)
    2 => Some(Zips)
    3 => Some(Zip)
    4 => Some(Piz)
    5 => Some(Pxr24)
    6 => Some(B44)
    7 => Some(B44a)
    8 => Some(Dwaa)
    9 => Some(Dwab)
    _ => None
  }
}

///|
/// How many scanlines a chunk of this compression holds.
fn lines_per_chunk(compression : Compression) -> Int32 {
  match compression {
    // A chunk of one scanline: the three that do not look across scanlines have
    // nothing to gain from holding more, and a reader that stumbles on damage
    // loses one line rather than sixteen.
    None | Rle | Zips => 1
    Piz => 32
    B44 | B44a | Dwaa => 32
    Dwab => 256
    _ => 16
  }
}

///|
/// One channel of the file: its name, how wide its samples are, and how they
/// are to be read.
priv struct Channel {
  name : String
  /// How wide a sample is, in bytes.
  sample : Int32
  /// What a sample is: nought for an unsigned integer, one for a half, two for
  /// a float. PXR24 stores each of the three differently.
  kind : Int32
  /// Whether the samples are already perceptually uniform, which B44 and DWA
  /// each act on in their own way: a channel that is not gets a curve applied
  /// before the lossy step.
  linear : Bool
}

///|
/// The image in these bytes, which is the first part of the file when it has
/// more than one.
///
/// Every channel of the part is read; the result is an `RgbaF32` image, with the
/// channels that were not there filled in — grey becomes equal parts red, green
/// and blue, and a missing alpha becomes one.
pub fn decode(
  bytes : BytesView,
  limits? : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  let parts = match limits {
    Some(value) => decode_parts(bytes, limits=value)
    None => decode_parts(bytes)
  }
  parts[0]
}

///|
/// Every part of the file, in the order the file lists them.
///
/// A file of one image has one part. A file of several — a beauty pass and its
/// depth, two views of the same shot — carries a header for each, and each part
/// has its own channels, its own compression and its own window. The window of
/// the first part is the display window of all of them, which is why a picture
/// with no pixels of its own is still a part.
pub fn decode_parts(
  bytes : BytesView,
  limits? : @raster.Limits,
) -> Array[@raster.Image] raise @raster.Refused {
  let limits = limits.unwrap_or(@raster.Limits::default())
  if bytes.length() < 8 {
    raise @raster.Truncated(at=0, want=8)
  }
  if bytes[0].to_int() != 0x76 ||
    bytes[1].to_int() != 0x2F ||
    bytes[2].to_int() != 0x31 ||
    bytes[3].to_int() != 0x01 {
    raise @raster.Unknown(at=0, got=@raster.hex(bytes, 0, 8))
  }
  let flags = le32(bytes, 4)
  if (flags & 0x800) != 0 {
    raise @raster.Unsupported(at=4, got="a deep file")
  }
  // A multi-part file ends its list of headers with an empty one; a file of a
  // single image has just the one, and the byte after it is the offset table.
  let multi = (flags & 0x1000) != 0
  let parts : Array[Part] = []
  let mut at = 8
  if multi {
    while true {
      if at >= bytes.length() {
        raise @raster.Truncated(at~, want=1)
      }
      if bytes[at].to_int() == 0 {
        at = at + 1
        break
      }
      let (part, next) = read_part(bytes, at)
      parts.push(part)
      at = next
    }
  } else {
    let (part, next) = read_part(bytes, 8)
    parts.push(part)
    at = next
  }
  if parts.is_empty() {
    raise @raster.Unexpected(at=8, got="a file with no parts", want="one part")
  }
  let images : Array[@raster.Image] = []
  for index in 0..<parts.length() {
    let part = parts[index]
    // The tables are one after another, each as long as its part's chunks.
    if at.to_int64() + part.chunks.to_int64() * 8L > bytes.length().to_int64() {
      raise @raster.Truncated(at~, want=part.chunks * 8)
    }
    let located = { ..part, table: at, }
    at = at + part.chunks * 8
    let number = if multi { Some(index) } else { None }
    images.push(decode_part(bytes, located, limits, number))
  }
  images
}

///|
/// One part of a file: what its header says about how its pixels are laid out.
priv struct Part {
  channels : Array[Channel]
  compression : Compression
  window : (Int32, Int32, Int32, Int32)
  /// The size of a tile, or nothing when the part holds scanlines. A tiled part
  /// stores a rectangle of the picture per chunk, and its chunks are in tile
  /// order rather than in scanline order.
  tiles : (Int32, Int32)?
  /// How many entries the part's offset table holds.
  chunks : Int32
  /// Where that table starts.
  table : Int32
}

///|
fn decode_part(
  bytes : BytesView,
  part : Part,
  limits : @raster.Limits,
  number : Int32?,
) -> @raster.Image raise @raster.Refused {
  let (channels, compression, window) = (
    part.channels,
    part.compression,
    part.window,
  )
  let (left, top, right, bottom) = window
  let width = right - left + 1
  let height = bottom - top + 1
  if width <= 0 || height <= 0 {
    raise @raster.Unexpected(
      at=0,
      got="a window with no pixels",
      want="a data window above zero",
    )
  }
  limits.check(width, height)
  let row_bytes = row_size(channels, width)
  let sample_row = width * 16
  // A chunk of B44 whose channels ask for the perceptual curve needs a table of
  // sixty-five thousand entries, and one part's worth of chunks needs one of
  // them: it is built here rather than in each chunk.
  let b44_logs = if (compression == B44 || compression == B44a) &&
    b44_needs_table(channels) {
    b44_log_table()
  } else {
    []
  }
  let out : FixedArray[Byte] = FixedArray::make(height * sample_row, b'\x00')
  // Alpha starts at one so that a picture without an alpha channel is opaque
  // rather than black.
  for i in 0..<(width * height) {
    @raster.put_float(out, i * 16 + 12, 1.0F)
  }
  match part.tiles {
    Some((tile_width, tile_height)) =>
      decode_tiles(
        bytes, part, out, width, height, tile_width, tile_height, number, b44_logs,
      )
    None =>
      decode_scanlines(
        bytes, part, out, width, height, row_bytes, sample_row, number, b44_logs,
      )
  }
  @raster.Image::of(
    width,
    height,
    @raster.PixelFormat::RgbaF32,
    Bytes::from_array(out.clamped_view()),
  )
}

///|
/// A part whose chunks are runs of scanlines: the chunk table says where each
/// run begins, and the run says which line it starts at.
fn decode_scanlines(
  bytes : BytesView,
  part : Part,
  out : FixedArray[Byte],
  width : Int32,
  height : Int32,
  row_bytes : Int32,
  sample_row : Int32,
  number : Int32?,
  b44_logs : FixedArray[Int32],
) -> Unit raise @raster.Refused {
  let per_chunk = lines_per_chunk(part.compression)
  let chunks = (height + per_chunk - 1) / per_chunk
  for chunk in 0..<chunks {
    let offset = le64(bytes, part.table + chunk * 8)
    let mut head = offset
    match number {
      Some(index) => {
        if offset < 0 || offset.to_int64() + 12L > bytes.length().to_int64() {
          raise @raster.Truncated(at=offset, want=12)
        }
        if le32(bytes, offset) != index {
          raise @raster.Unexpected(
            at=offset,
            got="a chunk of another part",
            want="the chunk this part's table points at",
          )
        }
        head = offset + 4
      }
      None => ()
    }
    if head < 0 || head.to_int64() + 8L > bytes.length().to_int64() {
      raise @raster.Truncated(at=head, want=8)
    }
    let first = le32(bytes, head)
    let length = le32(bytes, head + 4)
    if length < 0 ||
      head.to_int64() + 8L + length.to_int64() > bytes.length().to_int64() {
      raise @raster.Truncated(at=head + 4, want=length)
    }
    if first < 0 || first >= height {
      raise @raster.Unexpected(
        at=head,
        got="a chunk at line \{first}",
        want="a line inside the picture",
      )
    }
    let lines = if first + per_chunk > height {
      height - first
    } else {
      per_chunk
    }
    let body = bytes.clamped_view(start=head + 8, end=head + 8 + length)
    let data = unpack_chunk(
      body,
      part.compression,
      part.channels,
      width,
      lines,
      row_bytes * lines,
      b44_logs,
    )
    place_region(out, data, part.channels, width, lines, 0, first, sample_row)
  }
}
