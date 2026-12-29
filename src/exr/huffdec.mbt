// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The table as the format writes it: six-bit lengths from the lowest symbol to
/// the highest, with runs of noughts shortened.
fn pack_table(table : Table) -> (Bytes, Int32) {
  let sink = BitSink::new()
  let mut symbol = table.low
  while symbol <= table.high {
    let length = length_of(table.entries[symbol])
    if length == 0 {
      let mut run = 1
      while symbol < table.high && run < HUFFMAN_LONG_RUN_LAST {
        if length_of(table.entries[symbol + 1]) > 0 {
          break
        }
        symbol = symbol + 1
        run = run + 1
      }
      if run >= 2 {
        if run >= HUFFMAN_LONG_RUN_FIRST {
          sink.put(HUFFMAN_LONG_RUN.to_uint64(), 6)
          sink.put((run - HUFFMAN_LONG_RUN_FIRST).to_uint64(), 8)
        } else {
          sink.put((HUFFMAN_SHORT_RUN + run - 2).to_uint64(), 6)
        }
        symbol = symbol + 1
        continue
      }
    }
    sink.put(length.to_uint64(), 6)
    symbol = symbol + 1
  }
  sink.finish()
}

///|
/// One symbol, and the words it stands for repeated `run` times beyond the first.
///
/// Repeating is worth it when the two codes and the byte cost less than the
/// codes they replace; `run` counts the repeats, not the first word.
fn send_code(
  sink : BitSink,
  entry : UInt64,
  run : Int32,
  run_entry : UInt64,
) -> Unit {
  let width = length_of(entry)
  let run_width = length_of(run_entry)
  if width + run_width + 8 < width * run {
    sink.put(code_of(entry), width)
    sink.put(code_of(run_entry), run_width)
    sink.put(run.to_uint64(), 8)
  } else {
    let mut left = run
    while left >= 0 {
      sink.put(code_of(entry), width)
      left = left - 1
    }
  }
}

///|
/// The words as a Huffman block: five words of header, the table, the codes.
///
/// Returns `None` when no table describes the words, which is a tree deeper than
/// the format allows; the caller then stores the chunk as it is.
fn huffman_encode(
  words : FixedArray[UInt32],
  freq : FixedArray[UInt64],
  table : Table,
  lengths : FixedArray[Int32],
) -> Bytes? {
  let count = words.length()
  if count == 0 {
    return None
  }
  for i in 0..<HUFFMAN_SPAN {
    freq[i] = 0UL
  }
  for word in words {
    freq[word.reinterpret_as_int()] = freq[word.reinterpret_as_int()] + 1UL
  }
  if !build_encoding(freq, table, lengths) {
    return None
  }
  let (table_bytes, _) = pack_table(table)
  let sink = BitSink::new()
  let run_entry = table.entries[table.high]
  let mut symbol = words[0]
  let mut run = 0
  for i in 1..<count {
    let next = words[i]
    if run == 255 || symbol != next {
      send_code(
        sink,
        table.entries[symbol.reinterpret_as_int()],
        run,
        run_entry,
      )
      run = 0
      symbol = next
    } else {
      run = run + 1
    }
  }
  send_code(sink, table.entries[symbol.reinterpret_as_int()], run, run_entry)
  let (data, bits) = sink.finish()
  let writer = @wire.Writer::new()
  writer.u32_le(table.low)
  writer.u32_le(table.high)
  writer.u32_le(table_bytes.length())
  writer.u32_le(bits)
  writer.u32_le(0)
  writer.bytes(table_bytes)
  writer.bytes(data)
  Some(writer.to_bytes())
}

///|
/// The lengths a table carries, read back out of the packed form.
fn unpack_table(
  source : BitSource,
  table : Table,
) -> Unit raise @raster.Refused {
  let mut symbol = table.low
  while symbol <= table.high {
    if source.left() < 6 {
      raise @raster.Truncated(at=0, want=6)
    }
    let packed = source.peek(6).to_int()
    source.drop(6)
    if packed == HUFFMAN_LONG_RUN {
      if source.left() < 8 {
        raise @raster.Truncated(at=0, want=8)
      }
      let run = source.peek(8).to_int() + HUFFMAN_LONG_RUN_FIRST
      source.drop(8)
      if symbol + run > table.high + 1 {
        raise @raster.Unexpected(
          at=0,
          got="a run of lengths past the table",
          want="a run inside the table",
        )
      }
      for _ in 0..<run {
        table.entries[symbol] = 0UL
        symbol = symbol + 1
      }
    } else if packed >= HUFFMAN_SHORT_RUN {
      let run = packed - HUFFMAN_SHORT_RUN + 2
      if symbol + run > table.high + 1 {
        raise @raster.Unexpected(
          at=0,
          got="a run of lengths past the table",
          want="a run inside the table",
        )
      }
      for _ in 0..<run {
        table.entries[symbol] = 0UL
        symbol = symbol + 1
      }
    } else {
      table.entries[symbol] = packed.to_uint64()
      symbol = symbol + 1
    }
  }
}

///|
/// A table turned into what decoding reads: a first table for the short codes,
/// and the code of each length for the long ones.
priv struct Decoder {
  primary_symbol : FixedArray[Int32]
  primary_width : FixedArray[Int32]
  first : FixedArray[UInt64]
  counts : FixedArray[Int32]
  symbols : Array[Int32]
  starts : FixedArray[Int32]
}

///|
fn Decoder::of(table : Table) -> Decoder raise @raster.Refused {
  let decoder : Decoder = {
    primary_symbol: FixedArray::make(1 << HUFFMAN_WINDOW, -1),
    primary_width: FixedArray::make(1 << HUFFMAN_WINDOW, 0),
    first: FixedArray::make(59, 0UL),
    counts: FixedArray::make(59, 0),
    symbols: [],
    starts: FixedArray::make(59, 0),
  }
  for symbol in table.low..<=table.high {
    let width = length_of(table.entries[symbol])
    if width > HUFFMAN_LONGEST {
      raise @raster.Unexpected(
        at=0,
        got="a code longer than the format allows",
        want="a code of at most fifty-eight bits",
      )
    }
    if width > 0 {
      decoder.counts[width] = decoder.counts[width] + 1
    }
  }
  let mut next = 0UL
  let mut width = HUFFMAN_LONGEST
  while width > 0 {
    let carried = (next + decoder.counts[width].to_uint64()) >> 1
    decoder.first[width] = next
    next = carried
    width = width - 1
  }
  // Long codes are found by comparing against the codes of their length, so the
  // symbols are listed in the order the codes ascend: by length, then symbol.
  let mut at = 0
  for width in 0..<=HUFFMAN_LONGEST {
    decoder.starts[width] = at
    at = at + decoder.counts[width]
  }
  let cursor : FixedArray[Int32] = FixedArray::make(59, 0)
  for width in 0..<=HUFFMAN_LONGEST {
    cursor[width] = decoder.starts[width]
  }
  let ordered : FixedArray[Int32] = FixedArray::make(at, 0)
  for symbol in table.low..<=table.high {
    let width = length_of(table.entries[symbol])
    if width > 0 {
      ordered[cursor[width]] = symbol
      cursor[width] = cursor[width] + 1
    }
  }
  for symbol in ordered {
    decoder.symbols.push(symbol)
  }
  for symbol in table.low..<=table.high {
    let width = length_of(table.entries[symbol])
    if width > 0 && width <= HUFFMAN_WINDOW {
      let code = code_of(table.entries[symbol])
      if code >> width != 0UL {
        raise @raster.Unexpected(
          at=0,
          got="a code wider than its length",
          want="a code that fits its length",
        )
      }
      let base = (code << (HUFFMAN_WINDOW - width)).to_int()
      let span = 1 << (HUFFMAN_WINDOW - width)
      for i in 0..<span {
        if decoder.primary_width[base + i] != 0 {
          raise @raster.Unexpected(
            at=0,
            got="two codes with one prefix",
            want="a prefix code",
          )
        }
        decoder.primary_width[base + i] = width
        decoder.primary_symbol[base + i] = symbol
      }
    }
  }
  decoder
}
