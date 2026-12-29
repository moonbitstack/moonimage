// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Lossless JPEG segment surgery: extract/strip APP metadata and inject ICC profiles
// without touching entropy-coded MCU scan data.

///|
let icc_sig : Bytes = b"ICC_PROFILE\x00"

///|
let exif_sig : Bytes = b"Exif\x00\x00"

///|
fn is_standalone_marker(marker : Int32) -> Bool {
  marker == 0xD8 ||
  marker == 0xD9 ||
  marker == 0x01 ||
  (marker >= 0xD0 && marker <= 0xD7)
}

///|
/// Extract an embedded ICC profile from JPEG APP2 segments (reassembling chunks).
pub fn extract_icc(jpeg : BytesView) -> Bytes? {
  if jpeg.length() < 4 || jpeg[0] != b'\xFF' || jpeg[1] != b'\xD8' {
    return None
  }
  let chunks : Array[(Int32, Bytes)] = []
  let mut pos = 2
  while pos + 1 < jpeg.length() {
    if jpeg[pos] != b'\xFF' {
      break
    }
    while pos < jpeg.length() && jpeg[pos] == b'\xFF' {
      pos = pos + 1
    }
    if pos >= jpeg.length() {
      break
    }
    let marker = jpeg[pos].to_int()
    pos = pos + 1
    if marker == 0xDA || marker == 0xD9 {
      break
    }
    if is_standalone_marker(marker) {
      continue
    }
    if pos + 1 >= jpeg.length() {
      break
    }
    let seg_len = (jpeg[pos].to_int() << 8) | jpeg[pos + 1].to_int()
    if seg_len < 2 || pos + seg_len > jpeg.length() {
      break
    }
    let body = jpeg[pos + 2:pos + seg_len]
    if marker == 0xE2 && body.length() >= 14 && body.has_prefix(icc_sig) {
      let seq = body[12].to_int()
      chunks.push((seq, body[14:body.length()].to_owned()))
    }
    pos = pos + seg_len
  }
  if chunks.is_empty() {
    return None
  }
  chunks.sort_by(fn(a, b) { a.0 - b.0 })
  let out : Array[Byte] = []
  for pair in chunks {
    for i in 0..<pair.1.length() {
      out.push(pair.1[i])
    }
  }
  Some(Bytes::from_array(out))
}

///|
/// Extract raw Exif TIFF bytes from the first JPEG APP1 `Exif\0\0` segment.
pub fn extract_exif(jpeg : BytesView) -> Bytes? {
  if jpeg.length() < 4 || jpeg[0] != b'\xFF' || jpeg[1] != b'\xD8' {
    return None
  }
  let mut pos = 2
  while pos + 1 < jpeg.length() {
    if jpeg[pos] != b'\xFF' {
      break
    }
    while pos < jpeg.length() && jpeg[pos] == b'\xFF' {
      pos = pos + 1
    }
    if pos >= jpeg.length() {
      break
    }
    let marker = jpeg[pos].to_int()
    pos = pos + 1
    if marker == 0xDA || marker == 0xD9 {
      break
    }
    if is_standalone_marker(marker) {
      continue
    }
    if pos + 1 >= jpeg.length() {
      break
    }
    let seg_len = (jpeg[pos].to_int() << 8) | jpeg[pos + 1].to_int()
    if seg_len < 2 || pos + seg_len > jpeg.length() {
      break
    }
    let body = jpeg[pos + 2:pos + seg_len]
    if marker == 0xE1 && body.length() >= 6 && body.has_prefix(exif_sig) {
      return Some(body[6:body.length()].to_owned())
    }
    pos = pos + seg_len
  }
  None
}

///|
/// Remove APP1–APP13, APP15, and COM segments without re-encoding image data.
pub fn strip_metadata(jpeg : BytesView) -> Bytes raise @raster.Refused {
  if jpeg.length() < 4 || jpeg[0] != b'\xFF' || jpeg[1] != b'\xD8' {
    raise @raster.Unexpected(at=0, got="not a JPEG", want="FF D8 header")
  }
  let out : Array[Byte] = [b'\xFF', b'\xD8']
  let mut pos = 2
  while pos < jpeg.length() {
    if jpeg[pos] != b'\xFF' {
      for i in pos..<jpeg.length() {
        out.push(jpeg[i])
      }
      break
    }
    let start = pos
    while pos < jpeg.length() && jpeg[pos] == b'\xFF' {
      pos = pos + 1
    }
    if pos >= jpeg.length() {
      break
    }
    let marker = jpeg[pos].to_int()
    pos = pos + 1
    if marker == 0xDA {
      for i in start..<jpeg.length() {
        out.push(jpeg[i])
      }
      break
    }
    if is_standalone_marker(marker) {
      out.push(b'\xFF')
      out.push(marker.to_byte())
      continue
    }
    if pos + 1 >= jpeg.length() {
      break
    }
    let seg_len = (jpeg[pos].to_int() << 8) | jpeg[pos + 1].to_int()
    if seg_len < 2 || pos + seg_len > jpeg.length() {
      raise @raster.Truncated(at=pos, want=seg_len)
    }
    let drop = (marker >= 0xE1 && marker <= 0xED) ||
      marker == 0xEF ||
      marker == 0xFE
    if !drop {
      for i in start..<(pos + seg_len) {
        out.push(jpeg[i])
      }
    }
    pos = pos + seg_len
  }
  Bytes::from_array(out)
}

///|
/// Inject an ICC profile as chunked APP2 segments immediately after SOI.
/// Entropy-coded DCT blocks are copied verbatim (zero generation loss).
pub fn inject_icc(
  jpeg : BytesView,
  profile : BytesView,
) -> Bytes raise @raster.Refused {
  if jpeg.length() < 4 || jpeg[0] != b'\xFF' || jpeg[1] != b'\xD8' {
    raise @raster.Unexpected(at=0, got="not a JPEG", want="FF D8 header")
  }
  let max_chunk = 65_519 // 65535 - 2 (len) - 14 (ICC_PROFILE\0 seq total)
  let total_len = profile.length()
  let count = if total_len == 0 {
    0
  } else {
    (total_len + max_chunk - 1) / max_chunk
  }
  if count > 255 {
    raise @raster.OverLimit(limit=255, got=count)
  }
  let out : Array[Byte] = [b'\xFF', b'\xD8']
  for idx in 0..<count {
    let start = idx * max_chunk
    let end = if start + max_chunk > total_len {
      total_len
    } else {
      start + max_chunk
    }
    let seg_len = 2 + 14 + (end - start)
    out.push(b'\xFF')
    out.push(b'\xE2')
    out.push(((seg_len >> 8) & 0xFF).to_byte())
    out.push((seg_len & 0xFF).to_byte())
    for b in icc_sig {
      out.push(b)
    }
    out.push((idx + 1).to_byte())
    out.push(count.to_byte())
    for i in start..<end {
      out.push(profile[i])
    }
  }
  for i in 2..<jpeg.length() {
    out.push(jpeg[i])
  }
  Bytes::from_array(out)
}
