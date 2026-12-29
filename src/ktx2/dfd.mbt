// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Khronos KTX 2.0 Data Format Descriptor (DFD) builder and parser helpers.

///|
/// Parsed basic DFD block metadata.
#derive(Eq, Debug)
pub(all) struct DfdInfo {
  color_model : Int32
  color_primaries : Int32
  transfer_function : Int32
  premultiplied : Bool
}

///|
pub extend DfdInfo with Eq::{equal, not_equal}

///|
pub extend DfdInfo with Debug::{to_repr}

///|
fn put_le32(out : Array[Byte], v : Int32) -> Unit {
  out.push((v & 0xFF).to_byte())
  out.push(((v >> 8) & 0xFF).to_byte())
  out.push(((v >> 16) & 0xFF).to_byte())
  out.push(((v >> 24) & 0xFF).to_byte())
}

///|
fn get_le32(b : BytesView, off : Int32) -> Int32 {
  b[off].to_int() |
  (b[off + 1].to_int() << 8) |
  (b[off + 2].to_int() << 16) |
  (b[off + 3].to_int() << 24)
}

///|
/// Build a minimal Khronos basic DFD payload (44 bytes).
pub fn build_dfd(
  color_model? : Int32,
  color_primaries? : Int32,
  transfer_function? : Int32,
  premultiplied? : Bool,
) -> Bytes {
  let out : Array[Byte] = []
  let total_size = 44
  put_le32(out, total_size)
  // vendorId (0) | descriptorType (0)
  put_le32(out, 0)
  // versionNumber (2) | descriptorBlockSize (40)
  put_le32(out, 2 | (40 << 16))
  let cm = color_model.unwrap_or(1) // RGBSDA
  let cp = color_primaries.unwrap_or(1) // BT.709 / sRGB
  let tf = transfer_function.unwrap_or(2) // sRGB
  let fl = if premultiplied.unwrap_or(false) { 1 } else { 0 }
  out.push((cm & 0xFF).to_byte())
  out.push((cp & 0xFF).to_byte())
  out.push((tf & 0xFF).to_byte())
  out.push((fl & 0xFF).to_byte())
  // texelBlockDimension (1x1x1x1 stored as dim-1 = 0)
  put_le32(out, 0)
  // bytesPlane 0..7
  put_le32(out, 4)
  put_le32(out, 0)
  // One minimal sample descriptor (16 bytes)
  put_le32(out, 0)
  put_le32(out, 0)
  put_le32(out, 0)
  put_le32(out, 255)
  Bytes::from_array(out)
}

///|
/// Parse basic DFD metadata from a KTX2 DFD section.
pub fn parse_dfd(dfd : BytesView) -> DfdInfo? {
  if dfd.length() < 20 {
    return None
  }
  let _ = get_le32(dfd, 0)
  Some({
    color_model: dfd[12].to_int(),
    color_primaries: dfd[13].to_int(),
    transfer_function: dfd[14].to_int(),
    premultiplied: (dfd[15].to_int() & 1) != 0,
  })
}
