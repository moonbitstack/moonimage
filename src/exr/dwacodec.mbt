// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A deflated stream of a chunk.
fn dwa_inflate(
  window : BytesView,
  at : Int32,
  packed : Int32,
  raw : Int32,
) -> Bytes raise @raster.Refused {
  if at + packed > window.length() {
    raise @raster.Truncated(at~, want=packed)
  }
  if packed == 0 {
    if raw == 0 {
      return b""
    }
    raise @raster.Truncated(at~, want=packed)
  }
  let inflated = @zlib.unzlib(
    window.clamped_view(start=at, end=at + packed),
    limit=raw,
  ) catch {
    _ =>
      raise @raster.Unexpected(
        at~,
        got="a deflate stream that does not inflate",
        want="the stream the counters describe",
      )
  }
  if inflated.length() != raw {
    raise @raster.Truncated(at~, want=raw - inflated.length())
  }
  inflated
}

///|
/// The coefficients above the first of every block, as sixteen-bit words.
fn dwa_ac_stream(
  window : BytesView,
  counts : FixedArray[Int32],
  at : Int32,
) -> FixedArray[Int32] raise @raster.Refused {
  let packed = counts[DWA_AC_PACKED]
  let count = counts[DWA_AC_COUNT]
  if packed == 0 || count == 0 {
    return []
  }
  if at + packed > window.length() {
    raise @raster.Truncated(at~, want=packed)
  }
  let view = window.clamped_view(start=at, end=at + packed)
  let out : FixedArray[Int32] = FixedArray::make(count, 0)
  match counts[DWA_AC_METHOD] {
    DWA_HUFFMAN => {
      let words = huffman_decode(view, count)
      for i in 0..<count {
        out[i] = words[i].reinterpret_as_int() & 0xFFFF
      }
    }
    DWA_DEFLATE => {
      let raw = @zlib.unzlib(view, limit=count * 2) catch {
        _ =>
          raise @raster.Unexpected(
            at~,
            got="a deflate stream that does not inflate",
            want="the coefficients the head describes",
          )
      }
      let words = dwa_words(raw[:], count)
      for i in 0..<count {
        out[i] = words[i]
      }
    }
    _ =>
      raise @raster.Unsupported(
        at~,
        got="coefficients coded a way this library does not read",
      )
  }
  out
}

///|
/// The first coefficient of every block, as sixteen-bit words.
fn dwa_dc_stream(
  window : BytesView,
  counts : FixedArray[Int32],
  at : Int32,
) -> FixedArray[Int32] raise @raster.Refused {
  let packed = counts[DWA_DC_PACKED]
  let count = counts[DWA_DC_COUNT]
  if packed == 0 || count == 0 {
    return []
  }
  if at + packed > window.length() {
    raise @raster.Truncated(at~, want=packed)
  }
  let raw = @zlib.unzlib(
    window.clamped_view(start=at, end=at + packed),
    limit=count * 2,
  ) catch {
    _ =>
      raise @raster.Unexpected(
        at~,
        got="a deflate stream that does not inflate",
        want="the coefficients the head describes",
      )
  }
  // The averages are deflated the way every deflate stream in this format is:
  // the bytes were split into two halves and differenced before the coder saw
  // them, which is what makes a run of small numbers out of a run of samples.
  dwa_words(reorder(raw, count * 2)[:], count)
}

///|
/// A run of little-endian sixteen-bit words, as numbers.
fn dwa_words(
  bytes : BytesView,
  count : Int32,
) -> FixedArray[Int32] raise @raster.Refused {
  if bytes.length() < count * 2 {
    raise @raster.Truncated(at=bytes.length(), want=count * 2 - bytes.length())
  }
  let out : FixedArray[Int32] = FixedArray::make(count, 0)
  for i in 0..<count {
    out[i] = le16(bytes, i * 2)
  }
  out
}

///|
/// The coefficients of one block, read back into halves: the first written, then
/// the ones that follow it in zig-zag order, with a run of zeroes written as a
/// single word.
///
/// Returns where the last coefficient that is not nought sits in zig-zag order,
/// which is how much of the block the inverse transform has to visit.
fn dwa_unrle(
  ac : FixedArray[Int32],
  cursor : DwaCursor,
  zig : FixedArray[Int32],
) -> Int32 raise @raster.Refused {
  let mut at = 1
  let mut last = 0
  while at < 64 {
    if cursor.ac >= ac.length() {
      raise @raster.Truncated(at=cursor.ac, want=1)
    }
    let word = ac[cursor.ac]
    cursor.ac = cursor.ac + 1
    if word == 0xFF00 {
      // The end of a block, written by the second version of the format and
      // every one after it.
      at = 64
    } else if word >> 8 == 0xFF {
      // A run: the low byte is how many coefficients are nought.
      at = at + (word & 0xFF)
    } else {
      last = at
      zig[at] = word
      at = at + 1
    }
  }
  last
}

///|
/// The eight-by-eight blocks of one channel, or of three that share a colour,
/// decoded into planes of half-float bits.
fn dwa_decode_blocks(
  planes : Array[FixedArray[Int32]],
  width : Int32,
  height : Int32,
  ac : FixedArray[Int32],
  dc : FixedArray[Int32],
  cursor : DwaCursor,
  curve : Bool,
  logs : FixedArray[Int32],
) -> Unit raise @raster.Refused {
  let components = planes.length()
  let blocks_across = (width + 7) / 8
  let blocks_down = (height + 7) / 8
  let zig : FixedArray[Int32] = FixedArray::make(64, 0)
  let block : FixedArray[Float] = FixedArray::make(64, 0.0F)
  let coefficients : Array[FixedArray[Float]] = []
  for _ in 0..<components {
    coefficients.push(FixedArray::make(64, 0.0F))
  }
  // The averages of a colour are three streams laid one after the other, so the
  // first average of the second channel is a whole plane of blocks past the
  // first of the first. The coefficients above them are one stream.
  let blocks_total = blocks_across * blocks_down
  let dc_base = cursor.dc
  cursor.dc = dc_base + blocks_total * components
  let mut by = 0
  while by < blocks_down {
    let rows = if by == blocks_down - 1 { height - by * 8 } else { 8 }
    let mut bx = 0
    while bx < blocks_across {
      let columns = if bx == blocks_across - 1 { width - bx * 8 } else { 8 }
      let block_index = by * blocks_across + bx
      let mut constant = true
      for component in 0..<components {
        for i in 0..<64 {
          zig[i] = 0
        }
        let slot = dc_base + component * blocks_total + block_index
        if slot >= dc.length() {
          raise @raster.Truncated(at=slot, want=1)
        }
        zig[0] = dc[slot]
        let last = dwa_unrle(ac, cursor, zig)
        if last == 0 {
          // Nothing but the average of the block. The inverse transform of a
          // block with one coefficient is a flat block, and this is its value.
          let value = @raster.half_to_float(zig[0]) *
            DWA_DC_SCALE *
            DWA_DC_SCALE
          for i in 0..<64 {
            coefficients[component][i] = value
          }
        } else {
          constant = false
          dwa_from_zigzag(zig, block)
          for i in 0..<64 {
            coefficients[component][i] = block[i]
          }
          dwa_inverse(coefficients[component], dwa_zeroed_rows(last))
        }
      }
      if components == 3 {
        if constant {
          dwa_undo_colour(coefficients[0], coefficients[1], coefficients[2], 0)
          for component in 0..<3 {
            let value = coefficients[component][0]
            for i in 0..<64 {
              coefficients[component][i] = value
            }
          }
        } else {
          for i in 0..<64 {
            dwa_undo_colour(
              coefficients[0],
              coefficients[1],
              coefficients[2],
              i,
            )
          }
        }
      }
      for component in 0..<components {
        let plane = planes[component]
        let values = coefficients[component]
        for dy in 0..<rows {
          let row = (by * 8 + dy) * width + bx * 8
          for dx in 0..<columns {
            let bits = @raster.float_to_half(values[dy * 8 + dx])
            plane[row + dx] = if curve { logs[bits] } else { bits }
          }
        }
      }
      bx = bx + 1
    }
    by = by + 1
  }
}

///|
/// How many of the last rows of a block are all nought, from where the last
/// coefficient that is not nought sits in zig-zag order.
///
/// The zig-zag order visits the low frequencies first, so a block whose last
/// coefficient is early has whole rows of nought at the bottom, and the inverse
/// transform does not have to visit them.
fn dwa_zeroed_rows(last : Int32) -> Int32 {
  if last < 2 {
    7
  } else if last < 3 {
    6
  } else if last < 9 {
    5
  } else if last < 10 {
    4
  } else if last < 20 {
    3
  } else if last < 21 {
    2
  } else if last < 35 {
    1
  } else {
    0
  }
}

///|
/// Where each coefficient of a zig-zag block sits in the block itself: the row
/// and the column of the block, left to right and top to bottom.
fn dwa_zigzag_order() -> FixedArray[Int32] {
  [
    0, 1, 5, 6, 14, 15, 27, 28, 2, 4, 7, 13, 16, 26, 29, 42, 3, 8, 12, 17, 25, 30,
    41, 43, 9, 11, 18, 24, 31, 40, 44, 53, 10, 19, 23, 32, 39, 45, 52, 54, 20, 22,
    33, 38, 46, 51, 55, 60, 21, 34, 37, 47, 50, 56, 59, 61, 35, 36, 48, 49, 57, 58,
    62, 63,
  ]
}

///|
/// A block in zig-zag order as a block in the order the inverse transform reads.
fn dwa_from_zigzag(zig : FixedArray[Int32], block : FixedArray[Float]) -> Unit {
  let order = dwa_zigzag_order()
  for i in 0..<64 {
    block[i] = @raster.half_to_float(zig[order[i]])
  }
}
