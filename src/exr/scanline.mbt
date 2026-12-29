// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A null-terminated string, and where it ended.
fn cstring(
  bytes : BytesView,
  at : Int32,
) -> (String, Int32) raise @raster.Refused {
  let mut end = at
  while end < bytes.length() && bytes[end].to_int() != 0 {
    end = end + 1
  }
  if end >= bytes.length() {
    raise @raster.Truncated(at~, want=1)
  }
  (ascii(bytes.clamped_view(start=at, end~)), end + 1)
}

///|
fn ascii(bytes : BytesView) -> String {
  let characters : Array[Char] = []
  for i in 0..<bytes.length() {
    characters.push(bytes[i].to_int().unsafe_to_char())
  }
  String::from_array(characters.clamped_view())
}

///|
/// The run-length code: a signed count, then that many bytes, or that many of
/// the byte after it.
fn unpack_rle(body : BytesView, want : Int32) -> Bytes raise @raster.Refused {
  let packed = expand(body, want)
  reorder(packed, want)
}

///|
/// Deflate with the split and difference this format puts in front of it.
fn inflate(
  body : BytesView,
  want : Int32,
  compression : Compression,
) -> Bytes raise @raster.Refused {
  let _ = compression
  let packed = @zlib.unzlib(body, limit=want) catch {
    _ =>
      raise @raster.Unexpected(
        at=0,
        got="a deflate stream that does not inflate",
        want="a deflate stream",
      )
  }
  reorder(packed, want)
}

///|
/// Undo the difference between neighbours and the split into two halves.
///
/// The order is the writer's, reversed: RLE and deflate both work on a buffer
/// whose even bytes come first and whose odd bytes follow, and on which
/// neighbour differences were taken afterwards.
fn reorder(packed : BytesView, want : Int32) -> Bytes {
  let half = (want + 1) / 2
  let spread : FixedArray[Byte] = FixedArray::make(want, b'\x00')
  for i in 0..<want {
    spread[i] = if i < packed.length() { packed[i] } else { b'\x00' }
  }
  for i in 1..<want {
    let value = spread[i].to_int() + spread[i - 1].to_int() - 128
    spread[i] = (value & 0xFF).to_byte()
  }
  let out : FixedArray[Byte] = FixedArray::make(want, b'\x00')
  for i in 0..<want {
    out[i] = if i % 2 == 0 {
      spread[i / 2]
    } else if half + i / 2 < want {
      spread[half + i / 2]
    } else {
      b'\x00'
    }
  }
  Bytes::from_array(out.clamped_view())
}

///|
fn expand(body : BytesView, want : Int32) -> Bytes raise @raster.Refused {
  let out : FixedArray[Byte] = FixedArray::make(want, b'\x00')
  let mut at = 0
  let mut produced = 0
  while produced < want {
    if at >= body.length() {
      raise @raster.Truncated(at~, want=want - produced)
    }
    let count = body[at].to_int()
    at = at + 1
    let signed = if count > 127 { count - 256 } else { count }
    if signed < 0 {
      // A negative count is a literal run of that many bytes.
      let run = -signed
      if at + run > body.length() {
        raise @raster.Truncated(at~, want=run)
      }
      for i in 0..<run {
        if produced < want {
          out[produced] = body[at + i]
          produced = produced + 1
        }
      }
      at = at + run
    } else {
      // A count of n is n + 1 copies of the byte after it.
      if at >= body.length() {
        raise @raster.Truncated(at~, want=1)
      }
      let value = body[at]
      at = at + 1
      for _ in 0..<=signed {
        if produced < want {
          out[produced] = value
          produced = produced + 1
        }
      }
    }
  }
  Bytes::from_array(out.clamped_view())
}

///|
fn le32(bytes : BytesView, at : Int32) -> Int32 {
  bytes[at].to_int() |
  (bytes[at + 1].to_int() << 8) |
  (bytes[at + 2].to_int() << 16) |
  (bytes[at + 3].to_int() << 24)
}

///|
fn le64(bytes : BytesView, at : Int32) -> Int32 {
  let low = le32(bytes, at)
  let high = le32(bytes, at + 4)
  if high != 0 {
    // A file larger than two gigabytes is refused rather than wrapped: nothing
    // this library is asked to read is that big, and wrapping would read the
    // wrong bytes quietly.
    2_147_483_647
  } else {
    low
  }
}

///|

///|
/// A sixteen-bit sample of the file, which is little-endian like every other
/// number in it.
fn le16(bytes : BytesView, at : Int32) -> Int32 {
  bytes[at].to_int() | (bytes[at + 1].to_int() << 8)
}

///|

///|
/// A half-precision sample as a float.
///
/// Half is this format's own sample type — a scanline of an OpenEXR is a run of
/// them unless it was written as float — so this is the conversion a reader of
/// this package reaches for, and it is the one `raster` keeps for every format
/// whose samples are halves. There is one implementation of it, here and there
/// and in a block of BC6H alike.
pub fn half_to_float(bits : Int32) -> Float {
  @raster.half_to_float(bits)
}

///|
/// A float as a half-precision sample, rounded to nearest.
///
/// The inverse, and the one a writer needs: a sample that does not fit becomes
/// the nearest half, which is an infinity when it is too large and nought when it
/// is too small.
pub fn float_to_half(value : Float) -> Int32 {
  @raster.float_to_half(value)
}
