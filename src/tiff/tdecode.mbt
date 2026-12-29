// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A palette page: one index a pixel, and three tables of sixteen-bit entries
/// holding all the reds, then all the greens, then all the blues.
fn palette_page(
  raw : FixedArray[Byte],
  width : Int32,
  height : Int32,
  bits : Int32,
  row_length : Int32,
  directory : Directory,
) -> @raster.Image raise @raster.Refused {
  let map = directory.numbers(tag_color_map)
  let entries = 1 << bits
  if map.length() < entries * 3 {
    raise @raster.Unexpected(
      at=0,
      got="\{map.length()} colour map entries",
      want="\{entries * 3} for \{bits}-bit indices",
    )
  }
  let out : FixedArray[Byte] = FixedArray::make(width * height * 3, b'\x00')
  for y in 0..<height {
    for x in 0..<width {
      let index = read_sample(raw, y * row_length, x, bits, true)
      let at = (y * width + x) * 3
      out[at] = ((map[index] >> 8) & 0xFF).to_byte()
      out[at + 1] = ((map[entries + index] >> 8) & 0xFF).to_byte()
      out[at + 2] = ((map[entries * 2 + index] >> 8) & 0xFF).to_byte()
    }
  }
  @raster.Image::of(
    width,
    height,
    @raster.PixelFormat::Rgb8,
    Bytes::from_array(out.clamped_view()),
  )
}

///|
/// The ICC profile, if the page carries one.
fn metadata_of(directory : Directory) -> @raster.Metadata {
  match directory.bytes(tag_icc) {
    Some(profile) =>
      {
        ..@raster.Metadata::default(),
        icc: Some({ name: "ICC", profile: copy_bytes(profile), }),
      }
    None => @raster.Metadata::default()
  }
}

///|
/// The bytes of a view, as bytes of their own.
fn copy_bytes(view : BytesView) -> Bytes {
  let out : FixedArray[Byte] = FixedArray::make(view.length(), b'\x00')
  for i in 0..<view.length() {
    out[i] = view[i]
  }
  Bytes::from_array(out.clamped_view())
}
