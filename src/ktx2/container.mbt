// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Khronos KTX 2.0 texture container reader and writer with zlib supercompression.

///|
let ktx2_magic : Bytes = b"\xABKTX 20\xBB\r\n\x1A\n"

///|
/// Supercompression scheme stored in a KTX2 header.
#derive(Eq, Debug)
pub(all) enum Supercompression {
  None
  BasisLz
  Zstd
  Zlib
}

///|
pub extend Supercompression with Eq::{equal, not_equal}

///|
pub extend Supercompression with Debug::{to_repr}

///|
fn sc_code(s : Supercompression) -> Int32 {
  match s {
    None => 0
    BasisLz => 1
    Zstd => 2
    Zlib => 3
  }
}

///|
fn sc_of(code : Int32) -> Supercompression raise @raster.Refused {
  match code {
    0 => None
    1 => BasisLz
    2 => Zstd
    3 => Zlib
    other =>
      raise @raster.Unsupported(at=40, got="KTX2 supercompression \{other}")
  }
}

///|
/// A single mipmap level payload inside a KTX2 container.
pub(all) struct MipLevel {
  bytes : Bytes
  uncompressed_length : Int32
}

///|
/// Parsed or constructed KTX 2.0 texture container.
pub(all) struct Ktx2 {
  vk_format : Int32
  type_size : Int32
  width : Int32
  height : Int32
  depth : Int32
  layer_count : Int32
  face_count : Int32
  supercompression : Supercompression
  dfd : Bytes
  levels : Array[MipLevel]
}

///|
/// Return `true` if `bytes` begins with the 12-byte KTX 2.0 identifier.
pub fn is_ktx2(bytes : BytesView) -> Bool {
  bytes.length() >= 12 && bytes.has_prefix(ktx2_magic)
}

///|
/// Write a KTX 2.0 container holding the given `levels` (largest mip first).
/// When `supercompression` is `Zlib`, each level is compressed via `@moonzip/zlib`.
pub fn encode(tex : Ktx2) -> Bytes raise @raster.Refused {
  if tex.levels.is_empty() {
    raise @raster.Unexpected(
      at=0,
      got="empty KTX2 mip list",
      want="at least 1 mip level",
    )
  }
  let level_count = tex.levels.length()
  let header_size = 80
  let index_size = level_count * 24
  let dfd_bytes = if tex.dfd.is_empty() { build_dfd() } else { tex.dfd }
  let dfd_offset = header_size + index_size
  let kvd_offset = 0
  let kvd_length = 0
  let sgd_offset = 0
  let sgd_length = 0
  let encoded_levels : Array[(Bytes, Int32)] = []
  for lvl in tex.levels {
    let payload = match tex.supercompression {
      Zlib => @zlib.zlib(lvl.bytes)
      None => lvl.bytes
      BasisLz => raise @raster.Unsupported(at=0, got="KTX2 encode BasisLz")
      Zstd => raise @raster.Unsupported(at=0, got="KTX2 encode Zstd")
    }
    encoded_levels.push((payload, lvl.uncompressed_length))
  }
  let mut cursor = dfd_offset + dfd_bytes.length()
  let offsets : Array[(Int32, Int32, Int32)] = []
  for pair in encoded_levels {
    offsets.push((cursor, pair.0.length(), pair.1))
    cursor = cursor + pair.0.length()
  }
  let out : Array[Byte] = []
  for b in ktx2_magic {
    out.push(b)
  }
  put_le32(out, tex.vk_format)
  put_le32(out, tex.type_size)
  put_le32(out, tex.width)
  put_le32(out, tex.height)
  put_le32(out, tex.depth)
  put_le32(out, tex.layer_count)
  put_le32(out, tex.face_count)
  put_le32(out, level_count)
  put_le32(out, sc_code(tex.supercompression))
  // DFD / KVD / SGD offsets & lengths (DFD/KVD u32, SGD u64)
  put_le32(out, dfd_offset)
  put_le32(out, dfd_bytes.length())
  put_le32(out, kvd_offset)
  put_le32(out, kvd_length)
  put_le32(out, sgd_offset)
  put_le32(out, 0)
  put_le32(out, sgd_length)
  put_le32(out, 0)
  // Level index (24 bytes each: byteOffset u64, byteLength u64, uncompressedLength u64)
  for entry in offsets {
    put_le32(out, entry.0)
    put_le32(out, 0)
    put_le32(out, entry.1)
    put_le32(out, 0)
    put_le32(out, entry.2)
    put_le32(out, 0)
  }
  for i in 0..<dfd_bytes.length() {
    out.push(dfd_bytes[i])
  }
  for pair in encoded_levels {
    for i in 0..<pair.0.length() {
      out.push(pair.0[i])
    }
  }
  Bytes::from_array(out)
}

///|
/// Decode a KTX 2.0 container, decompressing `Zlib` levels automatically.
pub fn decode(
  bytes : BytesView,
  limits? : @raster.Limits,
) -> Ktx2 raise @raster.Refused {
  let lim = limits.unwrap_or(@raster.Limits::default())
  if bytes.length() < 80 {
    raise @raster.Truncated(at=0, want=80)
  }
  if !is_ktx2(bytes) {
    raise @raster.Unknown(at=0, got="not a KTX2 container")
  }
  let vk_format = get_le32(bytes, 12)
  let type_size = get_le32(bytes, 16)
  let width = get_le32(bytes, 20)
  let height = get_le32(bytes, 24)
  let depth = get_le32(bytes, 28)
  let layer_count = get_le32(bytes, 32)
  let face_count = get_le32(bytes, 36)
  let level_count = get_le32(bytes, 40)
  let supercompression = sc_of(get_le32(bytes, 44))
  let dfd_offset = get_le32(bytes, 48)
  let dfd_length = get_le32(bytes, 52)
  lim.check(width, if height == 0 { 1 } else { height })
  let n_levels = if level_count <= 0 { 1 } else { level_count }
  if 80 + n_levels * 24 > bytes.length() {
    raise @raster.Truncated(at=80, want=n_levels * 24)
  }
  let dfd = if dfd_offset >= 0 &&
    dfd_length >= 0 &&
    dfd_offset + dfd_length <= bytes.length() {
    bytes[dfd_offset:dfd_offset + dfd_length].to_owned()
  } else {
    b""
  }
  let levels : Array[MipLevel] = []
  for i in 0..<n_levels {
    let base = 80 + i * 24
    let off = get_le32(bytes, base)
    let len = get_le32(bytes, base + 8)
    let raw_len = get_le32(bytes, base + 16)
    if off < 0 || len < 0 || off + len > bytes.length() {
      raise @raster.Truncated(at=off, want=len)
    }
    lim.check_bytes(raw_len)
    let slice = bytes[off:off + len]
    let data = match supercompression {
      None => slice.to_owned()
      Zlib =>
        @zlib.unzlib(slice, limit=lim.bytes) catch {
          err =>
            raise @raster.Unexpected(
              at=off,
              got="zlib error: \{err}",
              want="valid zlib stream",
            )
        }
      BasisLz => raise @raster.Unsupported(at=off, got="KTX2 decode BasisLz")
      Zstd => raise @raster.Unsupported(at=off, got="KTX2 decode Zstd")
    }
    levels.push({ bytes: data, uncompressed_length: raw_len, })
  }
  {
    vk_format,
    type_size,
    width,
    height,
    depth,
    layer_count,
    face_count,
    supercompression,
    dfd,
    levels,
  }
}
