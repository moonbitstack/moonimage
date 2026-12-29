// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Reading TIFF.
//
// A page is a directory of tags; the samples live in strips, which are rows
// grouped for compression, and the tags say how many rows a strip holds and
// where each one starts. Everything else follows from four numbers — bits per
// sample, samples per pixel, photometric interpretation, and whether the
// samples of a pixel are together or in planes of their own.
//
// The library reads the shapes a picture is actually stored in: grey, grey with
// alpha, RGB, RGB with alpha, and palette, at one, two, four, eight and sixteen
// bits, uncompressed or under any of the three compressions the format defines.
// Tiles are refused rather than misread, because a tile is a different way of
// laying out the same rows and reading one as strips gives a scrambled picture
// that looks like a bug in the decoder rather than a shape it does not read.

///|
/// The first page in these bytes.
pub fn decode(
  bytes : BytesView,
  limits? : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  let pages = decode_pages(bytes, limits?)
  pages[0]
}

///|
/// Every page, in the order the directories chain.
pub fn decode_pages(
  bytes : BytesView,
  limits? : @raster.Limits,
) -> Array[@raster.Image] raise @raster.Refused {
  let limits = limits.unwrap_or(@raster.Limits::default())
  let (little, first) = header(bytes)
  let pages : Array[@raster.Image] = []
  let mut at = first
  let mut seen = 0
  while at > 0 {
    if seen >= 256 {
      raise @raster.OverLimit(limit=256, got=seen + 1)
    }
    let directory = read_directory(bytes, at, little, 4096)
    pages.push(page_of(bytes, directory, little, limits))
    at = directory.next
    seen = seen + 1
  }
  if pages.is_empty() {
    raise @raster.Unexpected(
      at=0,
      got="a file with no pages",
      want="at least one directory",
    )
  }
  pages
}

///|
/// The orientation tag of the first page, which is the same eight numbers a
/// JPEG writes in its EXIF block.
pub fn orientation(bytes : BytesView) -> Int32? {
  let (little, first) = header(bytes) catch { _ => return None }
  if first <= 0 {
    return None
  }
  let directory = read_directory(bytes, first, little, 4096) catch {
    _ => return None
  }
  let value = directory.number(tag_orientation, 1)
  if value >= 1 && value <= 8 {
    Some(value)
  } else {
    None
  }
}

///|
/// The byte order and where the first directory is.
fn header(bytes : BytesView) -> (Bool, Int32) raise @raster.Refused {
  if bytes.length() < 8 {
    raise @raster.Truncated(at=0, want=8)
  }
  let first = bytes[0].to_int()
  let second = bytes[1].to_int()
  let little = if first == 0x49 && second == 0x49 {
    true
  } else if first == 0x4D && second == 0x4D {
    false
  } else {
    raise @raster.Unknown(at=0, got=@raster.hex(bytes, 0, 8))
  }
  let version = word(bytes, 2, little)
  if version == 43 {
    raise @raster.Unsupported(at=2, got="a BigTIFF header")
  }
  if version != 42 {
    raise @raster.Unknown(at=2, got="a header version of \{version}")
  }
  let first_ifd = long(bytes, 4, little)
  if first_ifd < 8 || first_ifd + 2 > bytes.length() {
    raise @raster.Truncated(at=4, want=2)
  }
  (little, first_ifd)
}

///|
/// One page: its strips, decompressed, undone of their prediction, and read
/// into the library's own layouts.
fn page_of(
  data : BytesView,
  directory : Directory,
  little : Bool,
  limits : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  let width = directory.number(tag_image_width, 0)
  let height = directory.number(tag_image_length, 0)
  if width <= 0 || height <= 0 {
    raise @raster.Unexpected(
      at=0,
      got="a page with no pixels",
      want="a width and a height above zero",
    )
  }
  limits.check(width, height)
  let code = directory.number(tag_compression, 1)
  let compression = match Compression::of(code) {
    Some(known) => known
    None => raise @raster.Unsupported(at=0, got="a compression of \{code}")
  }
  let samples = directory.number(tag_samples_per_pixel, 1)
  let bits = directory.number(tag_bits_per_sample, 1)
  let photometric = directory.number(tag_photometric, 1)
  let planar = directory.number(tag_planar, 1)
  let predictor = directory.number(tag_predictor, 1)
  let fill_order = directory.number(tag_fill_order, 1)
  let planes = if planar == 2 { samples } else { 1 }
  // A strip of a chunky page holds whole pixels; a strip of a planar page holds
  // one channel of them, which is why the two row lengths differ.
  let row_length = if planar == 2 {
    (width.to_int64() * bits.to_int64() + 7L).to_int() / 8
  } else {
    (width.to_int64() * samples.to_int64() * bits.to_int64() + 7L).to_int() / 8
  }
  // A page whose samples are rectangles rather than rows says so with a tile
  // width; everything else about it — the samples, the bits, the compression,
  // the predictor — is read the same way.
  let raw = if directory.find(tag_tile_width) is Some(_) {
    read_tiles(
      data, directory, compression, width, height, samples, bits, planar, fill_order,
      predictor, row_length, limits,
    )
  } else {
    read_strips(
      data, directory, compression, height, row_length, planes, samples, bits, planar,
      fill_order, predictor, limits,
    )
  }
  let image = assemble_page(
    raw, width, height, samples, bits, photometric, planar, row_length, little, directory,
  )
  { ..image, metadata: metadata_of(directory), }
}

///|
/// A page of strips: rows grouped for compression, each strip holding one plane
/// of one run of rows.
fn read_strips(
  data : BytesView,
  directory : Directory,
  compression : Compression,
  height : Int32,
  row_length : Int32,
  planes : Int32,
  samples : Int32,
  bits : Int32,
  planar : Int32,
  fill_order : Int32,
  predictor : Int32,
  limits : @raster.Limits,
) -> FixedArray[Byte] raise @raster.Refused {
  let rows_per_strip = directory.number(tag_rows_per_strip, height)
  let offsets = directory.numbers(tag_strip_offsets)
  let counts = directory.numbers(tag_strip_byte_counts)
  if offsets.is_empty() || counts.is_empty() {
    raise @raster.Unexpected(
      at=0,
      got="a page with no strips",
      want="at least one strip offset",
    )
  }
  let strip_rows = if rows_per_strip <= 0 || rows_per_strip > height {
    height
  } else {
    rows_per_strip
  }
  let rows_of = (height + strip_rows - 1) / strip_rows
  if offsets.length() < rows_of * planes {
    raise @raster.Unexpected(
      at=0,
      got="\{offsets.length()} strips",
      want="\{rows_of * planes} for a page this tall",
    )
  }
  let raw : FixedArray[Byte] = FixedArray::make(
    row_length * height * planes,
    b'\x00',
  )
  let mut total = 0
  for index in 0..<(rows_of * planes) {
    let offset = offsets[index]
    let length = counts[index]
    if offset < 0 ||
      length < 0 ||
      offset.to_int64() + length.to_int64() > data.length().to_int64() {
      raise @raster.Truncated(at=offset, want=length)
    }
    let body = data.clamped_view(start=offset, end=offset + length)
    let first_row = index % rows_of * strip_rows
    let rows = if first_row + strip_rows > height {
      height - first_row
    } else {
      strip_rows
    }
    let want = row_length * rows
    total = total + want
    limits.check_bytes(total)
    let strip = inflate_strip(body, want, compression)
    let plane = index / rows_of
    let base = plane * row_length * height
    for row in 0..<rows {
      let source = row * row_length
      let target = base + (first_row + row) * row_length
      for k in 0..<row_length {
        let value = strip[source + k].to_int()
        raw[target + k] = (if fill_order == 2 {
          reverse_bits(value)
        } else {
          value
        }).to_byte()
      }
    }
  }
  if predictor == 2 {
    undo_prediction(raw, row_length, height * planes, samples, bits, planar)
  }
  raw
}
