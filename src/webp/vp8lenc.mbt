// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Writing a lossless WebP.
//
// The encoder is deliberately plain. It applies the subtract-green transform,
// because red and blue are usually close to green and the differences repeat
// across a picture; it finds repeats with a hash of the pixel value, which is
// what makes a flat area cost one copy rather than a thousand literals; and it
// writes one prefix code group for the whole image.
//
// What it does not do: the predictor transform, the colour transform, the
// palette, and the colour cache. Each of those would buy a few per cent on a
// photograph and cost a search that belongs in a different commit — and a
// decoder is the half of the codec that has to be exactly right, while a writer
// only has to produce something a reader accepts.
//
// The trees are written the long way, with a code-length code and repeats, so
// that `dwebp` and this library's own reader both accept the result.

///|
/// A writer of bits, least significant bit of each byte first, which is the
/// order VP8L reads them in.
priv struct BitWriter {
  buffer : @buffer.Buffer
  mut bits : UInt32
  mut held : Int32
}

///|
fn BitWriter::new() -> BitWriter {
  { buffer: @buffer.Buffer::Buffer(), bits: 0U, held: 0, }
}

///|
fn BitWriter::put(self : BitWriter, value : Int32, count : Int32) -> Unit {
  if count == 0 {
    return
  }
  self.bits = self.bits | (value.reinterpret_as_uint() << self.held)
  self.held = self.held + count
  while self.held >= 8 {
    self.buffer.write_byte((self.bits & 0xFFU).reinterpret_as_int().to_byte())
    self.bits = self.bits >> 8
    self.held = self.held - 8
  }
}

///|
/// A prefix code, written most significant bit first.
fn BitWriter::code(self : BitWriter, code : Int32, length : Int32) -> Unit {
  for index in 0..<length {
    self.put((code >> (length - 1 - index)) & 1, 1)
  }
}

///|
fn BitWriter::to_bytes(self : BitWriter) -> Bytes {
  if self.held > 0 {
    self.buffer.write_byte((self.bits & 0xFFU).reinterpret_as_int().to_byte())
    self.bits = 0U
    self.held = 0
  }
  self.buffer.to_bytes()
}

///|
/// A prefix code as the stream carries it: the length of each symbol's code, and
/// the code itself, which is the canonical assignment.
priv struct PrefixCode {
  lengths : FixedArray[Int32]
  codes : FixedArray[Int32]
  alphabet : Int32
  /// Whether the tree has one leaf. Such a tree is marked with a length of one
  /// and occupies no bits at all in the stream: the symbol is not read, it is
  /// the only thing the region can be.
  single : Bool
}

///|
/// The canonical codes for a set of code lengths: symbols of the same length in
/// increasing order, each length starting where the previous one left off.
fn PrefixCode::from_lengths(
  lengths : FixedArray[Int32],
  alphabet : Int32,
) -> PrefixCode {
  let codes : FixedArray[Int32] = FixedArray::make(alphabet, 0)
  let counts : FixedArray[Int32] = FixedArray::make(16, 0)
  for symbol in 0..<alphabet {
    let length = lengths[symbol]
    if length > 0 {
      counts[length] = counts[length] + 1
    }
  }
  let next : FixedArray[Int32] = FixedArray::make(16, 0)
  let mut code = 0
  for length in 1..<=15 {
    code = (code + counts[length - 1]) << 1
    next[length] = code
  }
  for symbol in 0..<alphabet {
    let length = lengths[symbol]
    if length > 0 {
      codes[symbol] = next[length]
      next[length] = next[length] + 1
    }
  }
  let mut used = 0
  for symbol in 0..<alphabet {
    if lengths[symbol] > 0 {
      used = used + 1
    }
  }
  { lengths, codes, alphabet, single: used == 1, }
}

///|
/// One symbol of a tree, in the stream.
fn PrefixCode::emit(
  self : PrefixCode,
  writer : BitWriter,
  symbol : Int32,
) -> Unit {
  if self.single {
    return
  }
  writer.code(self.codes[symbol], self.lengths[symbol])
}

///|
/// Code lengths for a set of symbol frequencies, none longer than `limit` bits.
///
/// A Huffman tree is the shortest a prefix code can be, but its deepest leaf can
/// be longer than a bit stream may name, which happens when the frequencies are
/// as skewed as Fibonacci numbers. When that happens the code is thrown away and
/// replaced by the flattest complete code there is, which is never more than a
/// bit per symbol worse and always fits.
fn code_lengths(
  frequencies : FixedArray[Int32],
  alphabet : Int32,
  limit : Int32,
) -> FixedArray[Int32] {
  let lengths : FixedArray[Int32] = FixedArray::make(alphabet, 0)
  let used : Array[Int32] = []
  for symbol in 0..<alphabet {
    if frequencies[symbol] > 0 {
      used.push(symbol)
    }
  }
  if used.is_empty() {
    // A tree with no symbols cannot be written; one symbol that never appears
    // can, and costs nothing.
    lengths[0] = 1
    return lengths
  }
  if used.length() == 1 {
    lengths[used[0]] = 1
    return lengths
  }
  // The tree, as two arrays: a weight per node, and the node above it.
  let size = used.length() * 2
  let weights : FixedArray[Int64] = FixedArray::make(size, 0L)
  let parent : FixedArray[Int32] = FixedArray::make(size, -1)
  let active : FixedArray[Bool] = FixedArray::make(size, false)
  let mut nodes = 0
  for symbol in used {
    weights[nodes] = frequencies[symbol].to_int64()
    active[nodes] = true
    nodes = nodes + 1
  }
  let leaves = nodes
  let mut remaining = leaves
  while remaining > 1 {
    let mut first = -1
    let mut second = -1
    for node in 0..<nodes {
      if active[node] {
        if first < 0 || weights[node] < weights[first] {
          second = first
          first = node
        } else if second < 0 || weights[node] < weights[second] {
          second = node
        }
      }
    }
    if second < 0 {
      break
    }
    weights[nodes] = weights[first] + weights[second]
    active[nodes] = true
    parent[first] = nodes
    parent[second] = nodes
    active[first] = false
    active[second] = false
    nodes = nodes + 1
    remaining = remaining - 1
  }
  let mut deepest = 0
  for leaf in 0..<leaves {
    let mut depth = 0
    let mut node = leaf
    while parent[node] >= 0 {
      node = parent[node]
      depth = depth + 1
    }
    if depth > deepest {
      deepest = depth
    }
    lengths[used[leaf]] = depth
  }
  if deepest <= limit {
    return lengths
  }
  balanced_lengths(frequencies, used, limit)
}

///|
/// The flattest complete code over `symbols`: lengths that differ by at most one,
/// with the more frequent symbols getting the shorter of the two.
fn balanced_lengths(
  frequencies : FixedArray[Int32],
  symbols : Array[Int32],
  limit : Int32,
) -> FixedArray[Int32] {
  let alphabet = frequencies.length()
  let lengths : FixedArray[Int32] = FixedArray::make(alphabet, 0)
  let count = symbols.length()
  let mut width = 1
  while 1 << width < count {
    width = width + 1
  }
  if width > limit {
    width = limit
  }
  let shorter = (1 << width) - count
  // The most frequent first, so that they take the shorter codes.
  let order = symbols.copy()
  for index in 1..<count {
    let symbol = order[index]
    let mut at = index
    while at > 0 && frequencies[order[at - 1]] < frequencies[symbol] {
      order[at] = order[at - 1]
      at = at - 1
    }
    order[at] = symbol
  }
  for index in 0..<count {
    lengths[order[index]] = if index < shorter { width - 1 } else { width }
  }
  lengths
}

///|
/// The 19 code-length symbols, as the stream orders them.
fn code_length_order() -> Array[Int32] {
  [17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
}

///|
/// One step of the encoded code lengths: a symbol, and the extra bits it carries.
priv struct LengthStep {
  symbol : Int32
  extra : Int32
  extra_bits : Int32
}

///|
/// A run of code lengths as the length symbols describe it: literal lengths,
/// repeats of the previous length, and runs of zeros.
fn length_steps(
  lengths : FixedArray[Int32],
  alphabet : Int32,
) -> Array[LengthStep] {
  let steps : Array[LengthStep] = []
  let mut symbol = 0
  while symbol < alphabet {
    let length = lengths[symbol]
    let mut run = 1
    while symbol + run < alphabet && lengths[symbol + run] == length {
      run = run + 1
    }
    if length == 0 {
      // Zeros have two symbols of their own, one for a short run and one for a
      // long one, and both are cheaper than a zero a symbol.
      let mut left = run
      while left >= 11 {
        let count = if left > 138 { 138 } else { left }
        steps.push({ symbol: 18, extra: count - 11, extra_bits: 7, })
        left = left - count
      }
      if left >= 3 {
        steps.push({ symbol: 17, extra: left - 3, extra_bits: 3, })
        left = 0
      }
      for _ in 0..<left {
        steps.push({ symbol: 0, extra: 0, extra_bits: 0, })
      }
    } else {
      steps.push({ symbol: length, extra: 0, extra_bits: 0, })
      let mut left = run - 1
      while left >= 3 {
        let count = if left > 6 { 6 } else { left }
        steps.push({ symbol: 16, extra: count - 3, extra_bits: 2, })
        left = left - count
      }
      for _ in 0..<left {
        steps.push({ symbol: length, extra: 0, extra_bits: 0, })
      }
    }
    symbol = symbol + run
  }
  steps
}

///|
/// One prefix code, written: its lengths as a code-length code, then the lengths
/// themselves.
fn write_code(writer : BitWriter, code : PrefixCode) -> Unit {
  let steps = length_steps(code.lengths, code.alphabet)
  let frequencies : FixedArray[Int32] = FixedArray::make(19, 0)
  for step in steps {
    frequencies[step.symbol] = frequencies[step.symbol] + 1
  }
  let lengths = code_lengths(frequencies, 19, 7)
  let table = PrefixCode::from_lengths(lengths, 19)
  writer.put(0, 1)
  // Only the code-length symbols up to the last one used need a length, and the
  // alphabet of that list is at least four.
  let order = code_length_order()
  let mut count = 19
  while count > 4 && lengths[order[count - 1]] == 0 {
    count = count - 1
  }
  writer.put(count - 4, 4)
  for index in 0..<count {
    writer.put(lengths[order[index]], 3)
  }
  // The full alphabet: the alternative is a bound on the number of symbols,
  // which saves a few bits on a sparse tree and costs a branch here.
  writer.put(0, 1)
  for step in steps {
    table.emit(writer, step.symbol)
    if step.extra_bits > 0 {
      writer.put(step.extra, step.extra_bits)
    }
  }
}
