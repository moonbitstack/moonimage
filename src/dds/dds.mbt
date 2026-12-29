// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// DirectDraw surfaces, read for the block-compressed pictures in them.
//
// A DDS is a texture: a header, an optional second header that names the
// format, and then the blocks. Compression here is not a stream but a grid: a
// four-by-four square of pixels becomes one block of eight or sixteen bytes,
// and the square is rebuilt from two endpoints and an index a pixel.
//
// Reading is all this library does with the format. Writing a block-compressed
// texture means choosing the endpoints and the indices, which is a search with
// a quality knob — a different job from coding a picture, and one whose result
// nobody can check by eye.
//
// A BC4 block is one channel, so it comes back as a grey picture and every
// operation the library has for grey pictures applies to it. A BC5 block is two,
// and they come back as red and green with blue at nought, which is what a
// normal map is. The three colour formats come back as RGBA.
//
// BC6H is a picture of light: its samples are halves and it has no alpha, so it
// comes back as four floats a pixel with alpha at one. BC7 is the newest of the
// eight-bit formats and the only one that carries a mode number, which is what
// says how its sixteen bytes are divided between endpoints and indices. Both are
// read; neither is written, for the reason above.

///|
/// Which block format a texture is in.
#derive(Eq, Debug)
pub(all) enum Block {
  /// BC1: two colours and two thirds of the way between them, with a
  /// transparent entry in the three-colour form.
  Bc1
  /// BC1 with alpha treated as opaque, which is how a normal map is stored.
  Bc1Opaque
  /// BC2: four bits of alpha a pixel, then a BC1 colour block.
  Bc2
  /// BC3: interpolated alpha, then a BC1 colour block.
  Bc3
  /// BC4: one channel, interpolated from two endpoints.
  Bc4
  /// BC5: two channels, each a BC4 block.
  Bc5
  /// BC6H: three channels of half-precision light, unsigned.
  Bc6h
  /// BC6H with signed samples, which is what a difference between two exposures
  /// is stored in.
  Bc6hSigned
  /// BC7: eight bits a channel, with a mode number that says how the block is
  /// divided.
  Bc7
}

///|
pub extend Block with Eq::{equal, not_equal}

///|
pub extend Block with Debug::{to_repr}

///|
/// How many bytes a block of this format takes.
fn block_size(block : Block) -> Int32 {
  match block {
    Bc1 | Bc1Opaque | Bc4 => 8
    _ => 16
  }
}

///|
/// The picture in these bytes.
///
/// A texture usually carries a chain of mipmaps after the first surface; this
/// reads the first, which is the only one a caller that wants "the picture"
/// means.
pub fn decode(
  bytes : BytesView,
  limits? : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  let limits = limits.unwrap_or(@raster.Limits::default())
  if bytes.length() < 128 || !bytes.has_prefix(b"DDS ") {
    raise @raster.Unknown(at=0, got=@raster.hex(bytes, 0, 8))
  }
  let height = le32(bytes, 12)
  let width = le32(bytes, 16)
  if width <= 0 || height <= 0 {
    raise @raster.Unexpected(
      at=12,
      got="a surface with no pixels",
      want="a width and a height above zero",
    )
  }
  limits.check(width, height)
  let fourcc = bytes[84:88]
  let flags = le32(bytes, 80)
  let mut at = 128
  let block = if fourcc.equal_to_bytes(b"DX10") {
    if bytes.length() < 148 {
      raise @raster.Truncated(at=128, want=20)
    }
    let dxgi = le32(bytes, 128)
    at = 148
    match dxgi {
      70 | 71 => Bc1
      72 | 73 => Bc1
      74 | 75 => Bc2
      76 | 77 => Bc3
      79 | 80 => Bc4
      82 | 83 => Bc5
      95 => Bc6h
      96 => Bc6hSigned
      97 | 98 => Bc7
      _ => raise @raster.Unsupported(at=128, got="a DXGI format of \{dxgi}")
    }
  } else if fourcc.equal_to_bytes(b"DXT1") {
    Bc1
  } else if fourcc.equal_to_bytes(b"DXT3") {
    Bc2
  } else if fourcc.equal_to_bytes(b"DXT5") {
    Bc3
  } else if fourcc.equal_to_bytes(b"ATI1") || fourcc.equal_to_bytes(b"BC4U") {
    Bc4
  } else if fourcc.equal_to_bytes(b"ATI2") || fourcc.equal_to_bytes(b"BC5U") {
    Bc5
  } else if (flags & 0x40) != 0 || ((flags & 0x1) != 0 && le32(bytes, 88) > 0) {
    // An uncompressed surface: the masks say how the bits of a pixel are
    // divided, which is how a texture with an unusual channel order is stored.
    return decode_plain(bytes, width, height, at, limits)
  } else {
    raise @raster.Unsupported(
      at=84,
      got="a pixel format this library does not read",
    )
  }
  decode_blocks(bytes, width, height, at, block, limits)
}

///|
/// The textures that are stored as plain samples, which is what a DDS of a
/// mask or a height field usually is.
fn decode_plain(
  bytes : BytesView,
  width : Int32,
  height : Int32,
  at : Int32,
  limits : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  let bits = le32(bytes, 88)
  let red = le32(bytes, 92)
  let green = le32(bytes, 96)
  let blue = le32(bytes, 100)
  let alpha = le32(bytes, 104)
  if bits != 32 && bits != 24 {
    raise @raster.Unsupported(at=88, got="\{bits} bits a pixel uncompressed")
  }
  let step = bits / 8
  limits.check_bytes(width * height * step)
  if at.to_int64() + width.to_int64() * height.to_int64() * step.to_int64() >
    bytes.length().to_int64() {
    raise @raster.Truncated(at~, want=width * height * step)
  }
  let out : FixedArray[Byte] = FixedArray::make(width * height * 4, b'\x00')
  for y in 0..<height {
    for x in 0..<width {
      let from = at + (y * width + x) * step
      let value = le32(bytes, from)
      let to = (y * width + x) * 4
      out[to] = mask_value(value, red)
      out[to + 1] = mask_value(value, green)
      out[to + 2] = mask_value(value, blue)
      out[to + 3] = if alpha == 0 { b'\xFF' } else { mask_value(value, alpha) }
    }
  }
  @raster.Image::of(
    width,
    height,
    @raster.PixelFormat::Rgba8,
    Bytes::from_array(out.clamped_view()),
  )
}

///|
/// The bits a mask covers, moved down and widened to a byte.
fn mask_value(value : Int32, mask : Int32) -> Byte {
  if mask == 0 {
    return b'\x00'
  }
  let mut shift = 0
  while shift < 32 && ((mask >> shift) & 1) == 0 {
    shift = shift + 1
  }
  let mut width = 0
  while width < 32 && ((mask >> (shift + width)) & 1) == 1 {
    width = width + 1
  }
  let raw = (value >> shift) & ((1 << width) - 1)
  let top = (1 << width) - 1
  ((raw * 255 + top / 2) / top).to_byte()
}

///|
/// The block grid, row of blocks by row of blocks.
fn decode_blocks(
  bytes : BytesView,
  width : Int32,
  height : Int32,
  at : Int32,
  block : Block,
  limits : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  let across = (width + 3) / 4
  let down = (height + 3) / 4
  let step = block_size(block)
  let needed = across.to_int64() * down.to_int64() * step.to_int64()
  if at.to_int64() + needed > bytes.length().to_int64() {
    raise @raster.Truncated(at~, want=needed.to_int())
  }
  limits.check_bytes(needed.to_int())
  let format = block_format(block)
  let out : FixedArray[Byte] = FixedArray::make(
    width * height * format.bytes(),
    b'\x00',
  )
  let mut from = at
  for by in 0..<down {
    for bx in 0..<across {
      decode_block(bytes, from, block, out, width, height, bx * 4, by * 4)
      from = from + step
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
/// What a block of this format is a picture of.
///
/// One channel is grey; two are red and green, which is what the format was
/// invented for; three and four are a picture with alpha in it.
fn block_format(block : Block) -> @raster.PixelFormat {
  match block {
    Bc4 => @raster.PixelFormat::Gray8
    Bc5 => @raster.PixelFormat::Rgb8
    Bc6h | Bc6hSigned => @raster.PixelFormat::RgbaF32
    _ => @raster.PixelFormat::Rgba8
  }
}
