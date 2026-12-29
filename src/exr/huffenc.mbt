// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The words the block holds, of which `count` are expected.
///
/// A block that runs out early, or that names a symbol its table does not have,
/// is refused rather than filled in with zeroes: a chunk of a photograph is not
/// something to guess at.
fn huffman_decode(
  data : BytesView,
  count : Int32,
) -> FixedArray[UInt32] raise @raster.Refused {
  if data.length() < 20 {
    raise @raster.Truncated(at=0, want=20)
  }
  let low = le32(data, 0)
  let high = le32(data, 4)
  let bits = le32(data, 12)
  if low < 0 ||
    high < 0 ||
    low >= HUFFMAN_SPAN ||
    high >= HUFFMAN_SPAN ||
    low > high {
    raise @raster.Unexpected(
      at=0,
      got="a table outside the symbols",
      want="a table inside them",
    )
  }
  if bits < 0 {
    raise @raster.Unexpected(
      at=12,
      got="a count of bits below zero",
      want="a count",
    )
  }
  let source = BitSource::new(data.clamped_view(start=20, end=data.length()))
  let table = Table::new()
  table.low = low
  table.high = high
  unpack_table(source, table)
  canonicalise(table)
  let decoder = Decoder::of(table)
  let payload = data.clamped_view(start=20 + source.pos, end=data.length())
  let stream = BitSource::new(payload)
  let out : FixedArray[UInt32] = FixedArray::make(count, 0U)
  let mut produced = 0
  let mut left = bits
  while produced < count && left > 0 {
    let take = if left < HUFFMAN_WINDOW { left } else { HUFFMAN_WINDOW }
    if stream.left() < take {
      raise @raster.Truncated(at=0, want=take)
    }
    let peeked = stream.peek(take)
    let index = if take == HUFFMAN_WINDOW {
      peeked
    } else {
      peeked << (HUFFMAN_WINDOW - take)
    }
    let mut width = decoder.primary_width[index.to_int()]
    let mut symbol = decoder.primary_symbol[index.to_int()]
    if width == 0 || width > take {
      // A prefix the first table does not resolve: a code longer than its
      // window, found by comparing against the codes of that length.
      let mut found = false
      let mut long = HUFFMAN_WINDOW + 1
      while long <= HUFFMAN_LONGEST && long <= left && !found {
        let count_at = decoder.counts[long]
        if count_at > 0 && stream.left() >= long {
          let code = stream.peek(long)
          let first = decoder.first[long]
          if code >= first && code < first + count_at.to_uint64() {
            width = long
            symbol = decoder.symbols[decoder.starts[long] +
              (code - first).to_int()]
            found = true
          }
        }
        long = long + 1
      }
      if !found {
        raise @raster.Unexpected(
          at=0,
          got="a code no table entry matches",
          want="a code of the table",
        )
      }
    }
    stream.drop(width)
    left = left - width
    let (placed, extra) = emit(out, produced, count, symbol, stream, high)
    produced = placed
    if extra > left {
      raise @raster.Truncated(at=0, want=extra)
    }
    left = left - extra
  }
  if produced != count {
    raise @raster.Truncated(at=0, want=count - produced)
  }
  out
}

///|
/// Place one symbol's words, which is one word unless the symbol introduces a
/// run, and say how many bits of repeat count that took.
fn emit(
  out : FixedArray[UInt32],
  produced : Int32,
  count : Int32,
  symbol : Int32,
  stream : BitSource,
  run_symbol : Int32,
) -> (Int32, Int32) raise @raster.Refused {
  if symbol != run_symbol {
    out[produced] = symbol.reinterpret_as_uint()
    return (produced + 1, 0)
  }
  if produced == 0 {
    raise @raster.Unexpected(
      at=0,
      got="a run with nothing before it",
      want="a word for the run to repeat",
    )
  }
  if stream.left() < 8 {
    raise @raster.Truncated(at=0, want=8)
  }
  let repeat = stream.peek(8).to_int()
  stream.drop(8)
  if produced + repeat > count {
    raise @raster.Unexpected(
      at=0,
      got="a run past the end of the chunk",
      want="a run inside it",
    )
  }
  let value = out[produced - 1]
  let mut placed = produced
  for _ in 0..<repeat {
    out[placed] = value
    placed = placed + 1
  }
  (placed, 8)
}
