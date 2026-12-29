// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// VP8L, the lossless codec inside a WebP.
//
// https://developers.google.com/speed/webp/docs/webp_lossless_bitstream_specification
//
// The bitstream is LSB-first, which is the opposite of every other format in
// this library, and that is the least of it. What is inside:
//
//   * four transforms that run before the entropy coder — a predictor, a colour
//     decorrelation, a subtract-green, and a palette that packs indices into
//     bytes — each of which has to be undone in reverse after decoding;
//   * an LZ77 stage whose distances live in a two-dimensional neighbourhood
//     rather than a flat window, so a repeat one row up costs three bits;
//   * five prefix codes per region, chosen per four-by-four block of blocks, so
//     that a photograph can code its sky differently from its grass;
//   * a colour cache, a hash table of recent pixels that a repeat can name in
//     one symbol.
//
// The decoder here follows the specification's own pseudocode. Its output is
// checked against libwebp: a lossless file has exactly one correct decoding, so
// a byte out of place is a failure rather than a tolerance.

///|
/// A cursor over bits, least significant bit of each byte first.
///
/// VP8L is the only format here that is not a whole number of bytes, and it
/// keeps a bit buffer rather than re-reading the byte it is partway through.
priv struct Bits {
  data : BytesView
  mut at : Int32
  mut buffer : UInt32
  mut held : Int32
}

///|
fn Bits::new(data : BytesView, at : Int32) -> Bits {
  { data, at, buffer: 0U, held: 0, }
}

///|
/// Where the reader is, in bytes, for the refusal that says where it stopped.
fn Bits::at(self : Bits) -> Int32 {
  self.at
}

///|
/// The next `count` bits, which are the low `count` bits of the answer.
fn Bits::take(self : Bits, count : Int32) -> Int32 raise @raster.Refused {
  if count == 0 {
    return 0
  }
  while self.held < count {
    if self.at >= self.data.length() {
      raise @raster.Truncated(at=self.at, want=1)
    }
    let byte = self.data[self.at].to_int().reinterpret_as_uint()
    self.buffer = self.buffer | (byte << self.held)
    self.at = self.at + 1
    self.held = self.held + 8
  }
  let mask = (1U << count) - 1U
  let value = self.buffer & mask
  self.buffer = self.buffer >> count
  self.held = self.held - count
  value.reinterpret_as_int()
}

///|
/// One bit.
fn Bits::bit(self : Bits) -> Int32 raise @raster.Refused {
  self.take(1)
}

///|
/// A canonical prefix code: how many codes of each length, and the symbols in
/// the order the canonical assignment gives them.
priv struct Huffman {
  counts : FixedArray[Int32]
  symbols : FixedArray[Int32]
  /// The only symbol, when the tree has one leaf and reads no bits at all.
  single : Int32
}

///|
/// The tree a list of code lengths describes, or a refusal when they do not
/// describe one.
///
/// A complete tree is one where the codes of every length fill the space
/// exactly: one bit of prefix is two codes, two bits are four, and so on. A
/// stream whose lengths leave a gap could not be decoded without guessing, so
/// the gap is where the reader stops.
fn Huffman::from_lengths(
  lengths : FixedArray[Int32],
  alphabet : Int32,
) -> Huffman raise @raster.Refused {
  let counts : FixedArray[Int32] = FixedArray::make(16, 0)
  let mut total = 0
  let mut only = -1
  for symbol in 0..<alphabet {
    let length = lengths[symbol]
    if length > 0 {
      if length > 15 {
        raise @raster.Unexpected(
          at=0,
          got="a code 16 bits long",
          want="a code of at most 15 bits",
        )
      }
      counts[length] = counts[length] + 1
      total = total + 1
      only = symbol
    }
  }
  if total == 0 {
    raise @raster.Unexpected(
      at=0,
      got="a prefix code with no symbols",
      want="at least one",
    )
  }
  let offsets : FixedArray[Int32] = FixedArray::make(16, 0)
  if total == 1 {
    // One leaf: a symbol that costs nothing, which is how a region that uses a
    // single value is written.
    return { counts, symbols: FixedArray::make(1, only), single: only, }
  }
  // Kraft: the space at each depth is twice what the depth above left over.
  let mut space = 1
  for length in 1..<=15 {
    space = space * 2 - counts[length]
    if space < 0 {
      raise @raster.Unexpected(
        at=0,
        got="a prefix code longer than its space",
        want="a complete tree",
      )
    }
  }
  if space != 0 {
    raise @raster.Unexpected(
      at=0,
      got="a prefix code that leaves \{space} codes unused",
      want="a complete tree",
    )
  }
  let mut running = 0
  for length in 1..<=15 {
    offsets[length] = running
    running = running + counts[length]
  }
  let symbols : FixedArray[Int32] = FixedArray::make(total, 0)
  let cursor = offsets.copy()
  for symbol in 0..<alphabet {
    let length = lengths[symbol]
    if length > 0 {
      symbols[cursor[length]] = symbol
      cursor[length] = cursor[length] + 1
    }
  }
  { counts, symbols, single: -1, }
}

///|
/// The next symbol, bit by bit: a prefix code is read from its most significant
/// bit, which is the order the canonical assignment numbers them in.
fn Huffman::symbol(
  self : Huffman,
  reader : Bits,
) -> Int32 raise @raster.Refused {
  if self.single >= 0 {
    return self.single
  }
  let mut code = 0
  let mut first = 0
  let mut index = 0
  for length in 1..<=15 {
    code = (code << 1) | reader.bit()
    let count = self.counts[length]
    if code >= first && code - first < count {
      return self.symbols[index + code - first]
    }
    index = index + count
    first = (first + count) << 1
  }
  raise @raster.Unexpected(
    at=reader.at(),
    got="a code no tree contains",
    want="a shorter code",
  )
}

///|
/// A prefix code, as the stream writes it: either the two-symbol shorthand or a
/// code length code followed by the lengths.
fn read_huffman_code(
  reader : Bits,
  alphabet : Int32,
) -> Huffman raise @raster.Refused {
  let lengths : FixedArray[Int32] = FixedArray::make(alphabet, 0)
  if reader.bit() == 1 {
    // The shorthand: one or two symbols, one bit each.
    let count = reader.bit() + 1
    let wide = reader.bit()
    let first = reader.take(1 + 7 * wide)
    if first >= alphabet {
      raise @raster.Unexpected(
        at=reader.at(),
        got="a symbol outside the alphabet",
        want="a symbol below \{alphabet}",
      )
    }
    lengths[first] = 1
    if count == 2 {
      let second = reader.take(8)
      if second >= alphabet {
        raise @raster.Unexpected(
          at=reader.at(),
          got="a symbol outside the alphabet",
          want="a symbol below \{alphabet}",
        )
      }
      lengths[second] = 1
    }
  } else {
    let order = [
      17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
    ]
    let code_lengths : FixedArray[Int32] = FixedArray::make(19, 0)
    let used = 4 + reader.take(4)
    for index in 0..<used {
      code_lengths[order[index]] = reader.take(3)
    }
    let table = Huffman::from_lengths(code_lengths, 19)
    let mut limit = alphabet
    if reader.bit() == 1 {
      let width = 2 + 2 * reader.take(3)
      limit = 2 + reader.take(width)
      if limit > alphabet {
        raise @raster.Unexpected(
          at=reader.at(),
          got="more symbols than the alphabet holds",
          want="at most \{alphabet}",
        )
      }
    }
    let mut symbol = 0
    // `limit` counts the codes that follow, not the symbols they produce: a
    // repeat writes several symbols at the cost of one code, so a tree whose
    // lengths are mostly repeats is written with far fewer codes than it has
    // symbols.
    let mut budget = limit
    // A repeat before any length has been given repeats eight, which is what a
    // run of short codes looks like once the first one has been read.
    let mut previous = 8
    while symbol < alphabet && budget > 0 {
      budget = budget - 1
      let code = table.symbol(reader)
      if code < 16 {
        lengths[symbol] = code
        if code != 0 {
          previous = code
        }
        symbol = symbol + 1
      } else if code == 16 {
        let run = 3 + reader.take(2)
        if symbol + run > alphabet {
          raise @raster.Unexpected(
            at=reader.at(),
            got="a repeat past the last symbol",
            want="a shorter run",
          )
        }
        for _ in 0..<run {
          lengths[symbol] = previous
          symbol = symbol + 1
        }
      } else if code == 17 {
        symbol = symbol + 3 + reader.take(3)
      } else {
        symbol = symbol + 11 + reader.take(7)
      }
    }
  }
  Huffman::from_lengths(lengths, alphabet)
}

///|
/// The value behind a length or distance prefix code.
///
/// Codes below four name one, two, three and four; above that, the low bit says
/// how wide the offset is and the extra bits the rest of it, which gives runs
/// that grow twice as fast as the code that names them.
fn value_of_code(code : Int32, reader : Bits) -> Int32 raise @raster.Refused {
  if code < 4 {
    return code + 1
  }
  let extra = (code - 2) >> 1
  let offset = (2 + (code & 1)) << extra
  offset + reader.take(extra) + 1
}

///|
/// Every distance code below 121 names a place in the pixel's own
/// neighbourhood: up to seven rows above, eight columns either side, and eight
/// places back along the same row. Above that the distances are plain.
fn distance_of(code : Int32, width : Int32) -> Int32 {
  if code > 120 {
    return code - 120
  }
  let place = distance_places()[code - 1]
  let distance = place.0 + place.1 * width
  if distance < 1 {
    1
  } else {
    distance
  }
}

///|
/// One transform, with what it needs to be undone.
priv enum Transform {
  Predictor(Int32, Int32, FixedArray[UInt32])
  Color(Int32, Int32, FixedArray[UInt32])
  SubtractGreen
  Indexing(Int32, Int32, Int32, FixedArray[UInt32])
}

///|
/// A decoded rectangle of ARGB pixels, before the caller turns it into an image.
priv struct Plane {
  width : Int32
  height : Int32
  pixels : FixedArray[UInt32]
}
