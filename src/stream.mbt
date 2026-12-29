// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Streaming scanline & rectangular-window image codec contracts, plus fast
// header-only metadata sniffing without allocating full pixel buffers.

///|
/// Metadata read from an image header before decoding any pixel payload.
#derive(Eq, Debug)
pub(all) struct ImageHeader {
  format : @raster.Format
  width : Int32
  height : Int32
  pixel_format : @raster.PixelFormat
  frames : Int32
}

///|
pub extend ImageHeader with Eq::{equal, not_equal}

///|
pub extend ImageHeader with Debug::{to_repr}

///|
/// Open contract for incremental scanline / sub-rectangle image decoders.
/// Implementations keep memory proportional to one scanline (`O(width)`).
pub(open) trait ImageDecoder {
  /// Header describing dimensions, pixel layout, and frame count.
  fn header(Self) -> ImageHeader
  /// Decode the next scanline into `dst`, returning `false` when finished.
  fn next_scanline(Self, FixedArray[Byte]) -> Bool raise @raster.Refused
  /// Decode a rectangular sub-window into a standalone `Image`.
  fn read_rect(Self, Int32, Int32, Int32, Int32) -> @raster.Image raise @raster.Refused = _
}

///|
impl ImageDecoder with fn read_rect(self, x, y, w, h) {
  let hdr = self.header()
  let bpp = hdr.pixel_format.bytes()
  let row_bytes = hdr.width * bpp
  let buf : FixedArray[Byte] = FixedArray::make(row_bytes, b'\x00')
  let out : FixedArray[Byte] = FixedArray::make(w * h * bpp, b'\x00')
  let mut row_idx = 0
  while row_idx < y + h {
    let ok = self.next_scanline(buf)
    if !ok {
      break
    }
    if row_idx >= y {
      let dst_row = (row_idx - y) * w * bpp
      let src_off = x * bpp
      for k in 0..<(w * bpp) {
        out[dst_row + k] = buf[src_off + k]
      }
    }
    row_idx = row_idx + 1
  }
  @raster.Image::of(w, h, hdr.pixel_format, Bytes::from_array(out))
}

///|
/// Open contract for incremental scanline image encoders.
pub(open) trait ImageEncoder {
  /// Accept the next tightly-packed scanline of pixel bytes.
  fn write_scanline(Self, BytesView) -> Unit raise @raster.Refused
  /// Finalize the encoded container and return its bytes.
  fn finish(Self) -> Bytes raise @raster.Refused
}

///|
fn be_u32(b : BytesView, off : Int32) -> Int32 {
  (b[off].to_int() << 24) |
  (b[off + 1].to_int() << 16) |
  (b[off + 2].to_int() << 8) |
  b[off + 3].to_int()
}

///|
fn le_u32(b : BytesView, off : Int32) -> Int32 {
  b[off].to_int() |
  (b[off + 1].to_int() << 8) |
  (b[off + 2].to_int() << 16) |
  (b[off + 3].to_int() << 24)
}

///|
fn le_u16(b : BytesView, off : Int32) -> Int32 {
  b[off].to_int() | (b[off + 1].to_int() << 8)
}

///|
/// Read width, height, and pixel layout from leading header bytes without
/// decompressing pixel data.
pub fn sniff_header(
  bytes : BytesView,
  limits? : @raster.Limits,
) -> ImageHeader raise @raster.Refused {
  let lim = limits.unwrap_or(@raster.Limits::default())
  let fmt = @raster.Format::of(bytes)
  let hdr : ImageHeader = match fmt {
    Png => {
      if bytes.length() < 26 {
        raise @raster.Truncated(at=0, want=26)
      }
      let w = be_u32(bytes, 16)
      let h = be_u32(bytes, 20)
      let depth = bytes[24].to_int()
      let ctype = bytes[25].to_int()
      let pf : @raster.PixelFormat = match (ctype, depth) {
        (0, 16) => Gray16
        (0, _) => Gray8
        (4, 16) => GrayAlpha16
        (4, _) => GrayAlpha8
        (2, 16) => Rgb16
        (2, _) => Rgb8
        (6, 16) => Rgba16
        _ => Rgba8
      }
      { format: Png, width: w, height: h, pixel_format: pf, frames: 1, }
    }
    Qoi => {
      if bytes.length() < 14 {
        raise @raster.Truncated(at=0, want=14)
      }
      let w = be_u32(bytes, 4)
      let h = be_u32(bytes, 8)
      let ch = bytes[12].to_int()
      let pf : @raster.PixelFormat = if ch == 3 { Rgb8 } else { Rgba8 }
      { format: Qoi, width: w, height: h, pixel_format: pf, frames: 1, }
    }
    Gif => {
      if bytes.length() < 10 {
        raise @raster.Truncated(at=0, want=10)
      }
      {
        format: Gif,
        width: le_u16(bytes, 6),
        height: le_u16(bytes, 8),
        pixel_format: Rgba8,
        frames: 1,
      }
    }
    Bmp => {
      if bytes.length() < 26 {
        raise @raster.Truncated(at=0, want=26)
      }
      let w = le_u32(bytes, 18)
      let raw_h = le_u32(bytes, 22)
      let h = if raw_h < 0 { -raw_h } else { raw_h }
      { format: Bmp, width: w, height: h, pixel_format: Rgba8, frames: 1, }
    }
    Farbfeld => {
      if bytes.length() < 16 {
        raise @raster.Truncated(at=0, want=16)
      }
      {
        format: Farbfeld,
        width: be_u32(bytes, 8),
        height: be_u32(bytes, 12),
        pixel_format: Rgba16,
        frames: 1,
      }
    }
    Dds => {
      if bytes.length() < 20 {
        raise @raster.Truncated(at=0, want=20)
      }
      {
        format: Dds,
        width: le_u32(bytes, 16),
        height: le_u32(bytes, 12),
        pixel_format: Rgba8,
        frames: 1,
      }
    }
    _ => {
      let img = decode(bytes, limits=lim)
      {
        format: fmt,
        width: img.width,
        height: img.height,
        pixel_format: img.format,
        frames: 1,
      }
    }
  }
  lim.check(hdr.width, hdr.height)
  hdr
}
