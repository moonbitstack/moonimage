// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// The Huffman coder PIZ puts in front of its wavelets.
//
// A chunk of a PIZ file is a run of sixteen-bit words, and they are usually the
// same handful of values over and over: a wavelet turns a photograph into a
// field of small numbers, and a small field of numbers is a few symbols seen
// very often. So the coder is a plain canonical Huffman one, with two additions
// the format's writer made and its reader depends on.
//
// A code table is sent as lengths alone, which is all a canonical code needs;
// runs of lengths that are nought are themselves run-length coded, because a
// chunk uses a few dozen of the sixty-five thousand symbols and would otherwise
// send a table of mostly noughts.
//
// One symbol is invented beyond the highest one used and given a frequency of
// one. It never stands for data: it introduces a byte of repeat count, so that a
// run of the same word costs two codes and a byte rather than a code per word.
//
// Codes go out most significant bit first, the six-bit lengths are packed the
// same way, and the last byte is padded with zeroes on the right.

///|
/// The largest symbol plus the invented one: the format's table size.
const HUFFMAN_SPAN : Int32 = 65537

///|
/// How many bits the first decoding table resolves.
const HUFFMAN_WINDOW : Int32 = 14

///|
/// The longest code the format allows.
const HUFFMAN_LONGEST : Int32 = 58

///|
/// The first six-bit value that stands for a run of noughts, then the one that
/// stands for a long run of them.
const HUFFMAN_SHORT_RUN : Int32 = 59

///|
/// The six-bit value that introduces a run of six or more.
const HUFFMAN_LONG_RUN : Int32 = 63

///|
/// The shortest run written in the long form, and the longest either form
/// expresses.
const HUFFMAN_LONG_RUN_FIRST : Int32 = 6

///|
/// The longest run of noughts one code can stand for: a byte of count on top of
/// the shortest long run.
const HUFFMAN_LONG_RUN_LAST : Int32 = 261

///|
/// A code table, packed as the format keeps it: the length in the low six bits,
/// the code above them.
priv struct Table {
  entries : FixedArray[UInt64]
  mut low : Int32
  mut high : Int32
}

///|
fn Table::new() -> Table {
  { entries: FixedArray::make(HUFFMAN_SPAN, 0UL), low: 0, high: 0, }
}

///|
fn length_of(entry : UInt64) -> Int32 {
  (entry & 63UL).to_int()
}

///|
fn code_of(entry : UInt64) -> UInt64 {
  entry >> 6
}

///|
/// Turn lengths into canonical codes, in place, over the symbols the table
/// covers.
///
/// The rules the format fixes: a shorter code, filled with zeroes on the right,
/// is numerically larger than a longer one, and codes of the same length ascend
/// with the symbol. Both sides of a file build the same table from the lengths
/// alone, which is why the lengths are all that is written down.
fn canonicalise(table : Table) -> Unit {
  let counts : FixedArray[UInt64] = FixedArray::make(59, 0UL)
  for symbol in table.low..<=table.high {
    let length = length_of(table.entries[symbol])
    if length > 0 && length <= HUFFMAN_LONGEST {
      counts[length] = counts[length] + 1UL
    }
  }
  let mut next = 0UL
  let mut length = HUFFMAN_LONGEST
  while length > 0 {
    let carried = (next + counts[length]) >> 1
    counts[length] = next
    next = carried
    length = length - 1
  }
  for symbol in table.low..<=table.high {
    let width = length_of(table.entries[symbol])
    if width > 0 {
      table.entries[symbol] = width.to_uint64() | (counts[width] << 6)
      counts[width] = counts[width] + 1UL
    }
  }
}

///|
/// A bit sink that writes most significant bit first.
priv struct BitSink {
  bytes : Array[Byte]
  mut bits : UInt32
  mut count : Int32
}

///|
fn BitSink::new() -> BitSink {
  { bytes: [], bits: 0U, count: 0, }
}

///|
/// Append the low `width` bits of `value`, the topmost of them first.
///
/// The sink holds fewer than eight bits between calls and a code is at most
/// fifty-eight wide, so the code goes in a piece at a time rather than shifting
/// a sixty-four-bit accumulator by seventy bits in one go.
fn BitSink::put(self : BitSink, value : UInt64, width : Int32) -> Unit {
  let mut left = width
  while left > 0 {
    let room = 8 - self.count
    let take = if left < room { left } else { room }
    let shift = left - take
    let mask = (1UL << take) - 1UL
    self.bits = (self.bits << take) | ((value >> shift) & mask).to_uint()
    self.count = self.count + take
    left = left - take
    if self.count == 8 {
      self.bytes.push((self.bits & 0xFFU).to_byte())
      self.bits = 0U
      self.count = 0
    }
  }
}

///|
/// The bytes written, and how many bits of the last one are real.
fn BitSink::finish(self : BitSink) -> (Bytes, Int32) {
  let mut total = self.bytes.length() * 8
  if self.count > 0 {
    self.bytes.push((self.bits << (8 - self.count)).to_byte())
    total = total + self.count
  }
  (Bytes::from_array(self.bytes), total)
}

///|
/// A bit source that reads most significant bit first, holding what it has read
/// in a window that is refilled a byte at a time.
priv struct BitSource {
  data : BytesView
  mut pos : Int32
  mut window : UInt64
  mut held : Int32
}

///|
fn BitSource::new(data : BytesView) -> BitSource {
  { data, pos: 0, window: 0UL, held: 0, }
}

///|
/// How many bits are left to read, counting the ones in the window.
fn BitSource::left(self : BitSource) -> Int32 {
  self.held + (self.data.length() - self.pos) * 8
}

///|
/// The next `width` bits without consuming them; fewer are available at the end
/// of the input, and the window then holds what there was.
fn BitSource::peek(self : BitSource, width : Int32) -> UInt64 {
  while self.held < width && self.pos < self.data.length() {
    self.window = (self.window << 8) | self.data[self.pos].to_int().to_uint64()
    self.pos = self.pos + 1
    self.held = self.held + 8
  }
  if self.held < width {
    return self.window & ((1UL << self.held) - 1UL)
  }
  (self.window >> (self.held - width)) & ((1UL << width) - 1UL)
}

///|
fn BitSource::drop(self : BitSource, width : Int32) -> Unit {
  self.held = self.held - width
}

///|
/// Huffman lengths from frequencies, in place.
///
/// Two queues, one of leaves sorted by frequency and one of the nodes those
/// leaves were merged into. A heap would pick the two smallest in the same
/// order; the two queues do it without the bookkeeping, because the sum of two
/// merged frequencies is never smaller than either, so what a merge appends is
/// already in order.
///
/// Returns false when the tree came out deeper than the format can write, which
/// is a chunk spread so evenly over the symbols that no code of fifty-eight bits
/// describes it. The caller then stores the chunk as it is.
fn build_lengths(
  freq : FixedArray[UInt64],
  table : Table,
  lengths : FixedArray[Int32],
) -> Bool {
  let used : Array[(UInt64, Int32)] = []
  for symbol in table.low..<=table.high {
    if freq[symbol] > 0UL {
      used.push((freq[symbol], symbol))
    }
  }
  for symbol in table.low..<=table.high {
    lengths[symbol] = 0
  }
  let leaves = used.length()
  if leaves == 0 {
    return false
  }
  used.sort_by(fn(one, other) {
    if one.0 != other.0 {
      if one.0 < other.0 {
        -1
      } else {
        1
      }
    } else {
      one.1 - other.1
    }
  })
  if leaves == 1 {
    // One symbol takes one bit rather than none: a code of no bits would ask a
    // reader to consume nothing and never advance.
    lengths[used[0].1] = 1
    return true
  }
  let nodes = leaves * 2 - 1
  let weight : FixedArray[UInt64] = FixedArray::make(nodes, 0UL)
  let left : FixedArray[Int32] = FixedArray::make(nodes, -1)
  let right : FixedArray[Int32] = FixedArray::make(nodes, -1)
  let symbol_of : FixedArray[Int32] = FixedArray::make(nodes, -1)
  for i in 0..<leaves {
    weight[i] = used[i].0
    symbol_of[i] = used[i].1
  }
  let mut next_leaf = 0
  let mut next_node = 0
  let mut made = leaves
  while made < nodes {
    let picked : Array[Int32] = []
    while picked.length() < 2 {
      let have_leaf = next_leaf < leaves
      let have_node = leaves + next_node < made
      let take_leaf = if have_leaf && have_node {
        weight[next_leaf] <= weight[leaves + next_node]
      } else {
        have_leaf
      }
      if take_leaf {
        picked.push(next_leaf)
        next_leaf = next_leaf + 1
      } else {
        picked.push(leaves + next_node)
        next_node = next_node + 1
      }
    }
    weight[made] = weight[picked[0]] + weight[picked[1]]
    left[made] = picked[0]
    right[made] = picked[1]
    made = made + 1
  }
  let depth : FixedArray[Int32] = FixedArray::make(nodes, 0)
  let stack : Array[Int32] = [nodes - 1]
  while !stack.is_empty() {
    let node = stack.pop().unwrap()
    let child = left[node]
    if child < 0 {
      if depth[node] > HUFFMAN_LONGEST {
        return false
      }
      lengths[symbol_of[node]] = depth[node]
    } else {
      depth[child] = depth[node] + 1
      depth[right[node]] = depth[node] + 1
      stack.push(child)
      stack.push(right[node])
    }
  }
  true
}

///|
/// The table for one chunk of words: the frequencies come in, the codes go out,
/// and the lowest and highest symbol used come back.
///
/// The invented symbol goes one past the highest one used, with a frequency of
/// one, so that it takes the longest code in the table and costs a reader
/// almost nothing to skip.
fn build_encoding(
  freq : FixedArray[UInt64],
  table : Table,
  lengths : FixedArray[Int32],
) -> Bool {
  let mut lowest = 0
  while lowest < HUFFMAN_SPAN && freq[lowest] == 0UL {
    lowest = lowest + 1
  }
  if lowest >= HUFFMAN_SPAN {
    return false
  }
  let mut highest = lowest
  let mut symbol = lowest
  while symbol < HUFFMAN_SPAN {
    if freq[symbol] > 0UL {
      highest = symbol
    }
    symbol = symbol + 1
  }
  if highest + 1 >= HUFFMAN_SPAN {
    return false
  }
  highest = highest + 1
  freq[highest] = 1UL
  table.low = lowest
  table.high = highest
  if !build_lengths(freq, table, lengths) {
    return false
  }
  for i in lowest..<=highest {
    table.entries[i] = lengths[i].to_uint64()
  }
  canonicalise(table)
  true
}
