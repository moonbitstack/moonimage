// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Minimal Exif TIFF-IFD metadata reader.

///|
/// A parsed Exif IFD entry.
#derive(Eq, Debug)
pub(all) struct ExifEntry {
  tag : Int32
  kind : Int32
  count : Int32
  raw : Bytes
}

///|
pub extend ExifEntry with Eq::{equal, not_equal}

///|
pub extend ExifEntry with Debug::{to_repr}

///|
fn rd_u16(b : BytesView, off : Int32, little : Bool) -> Int32 {
  if little {
    b[off].to_int() | (b[off + 1].to_int() << 8)
  } else {
    (b[off].to_int() << 8) | b[off + 1].to_int()
  }
}

///|
fn rd_u32(b : BytesView, off : Int32, little : Bool) -> Int32 {
  if little {
    b[off].to_int() |
    (b[off + 1].to_int() << 8) |
    (b[off + 2].to_int() << 16) |
    (b[off + 3].to_int() << 24)
  } else {
    (b[off].to_int() << 24) |
    (b[off + 1].to_int() << 16) |
    (b[off + 2].to_int() << 8) |
    b[off + 3].to_int()
  }
}

///|
fn type_size(kind : Int32) -> Int32 {
  match kind {
    1 | 2 | 6 | 7 => 1
    3 | 8 => 2
    4 | 9 | 11 => 4
    5 | 10 | 12 => 8
    _ => 1
  }
}

///|
/// Parse top-level IFD0 entries from a raw TIFF/Exif payload (without `Exif\0\0`).
pub fn parse_exif(tiff : BytesView) -> Array[ExifEntry] raise @raster.Refused {
  if tiff.length() < 8 {
    raise @raster.Truncated(at=0, want=8)
  }
  let little = if tiff[0] == b'I' && tiff[1] == b'I' {
    true
  } else if tiff[0] == b'M' && tiff[1] == b'M' {
    false
  } else {
    raise @raster.Unexpected(
      at=0,
      got="invalid TIFF byte order",
      want="II or MM",
    )
  }
  let magic = rd_u16(tiff, 2, little)
  if magic != 42 {
    raise @raster.Unexpected(at=2, got="magic \{magic}", want="42")
  }
  let ifd_off = rd_u32(tiff, 4, little)
  if ifd_off < 8 || ifd_off + 2 > tiff.length() {
    raise @raster.Truncated(at=ifd_off, want=2)
  }
  let count = rd_u16(tiff, ifd_off, little)
  let entries : Array[ExifEntry] = []
  let mut pos = ifd_off + 2
  for _ in 0..<count {
    if pos + 12 > tiff.length() {
      break
    }
    let tag = rd_u16(tiff, pos, little)
    let kind = rd_u16(tiff, pos + 2, little)
    let n = rd_u32(tiff, pos + 4, little)
    let total = n * type_size(kind)
    let raw = if total <= 4 && total >= 0 {
      tiff[pos + 8:pos + 8 + total].to_owned()
    } else {
      let val_off = rd_u32(tiff, pos + 8, little)
      if val_off >= 0 && val_off + total <= tiff.length() {
        tiff[val_off:val_off + total].to_owned()
      } else {
        b""
      }
    }
    entries.push({ tag, kind, count: n, raw, })
    pos = pos + 12
  }
  entries
}

///|
/// Read the Exif Orientation tag (`0x0112`), returning `1` when absent.
pub fn orientation(tiff : BytesView) -> Int32 {
  try {
    let little = tiff.length() >= 2 && tiff[0] == b'I'
    for e in parse_exif(tiff) {
      if e.tag == 0x0112 && e.raw.length() >= 2 {
        return rd_u16(e.raw[:], 0, little)
      }
    }
    1
  } catch {
    _ => 1
  }
}
