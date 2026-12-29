// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// PIZ, the compression OpenEXR uses for photographs.
//
// It is the one of the four that looks at the picture instead of the bytes. A
// chunk of a photograph holds a few thousand distinct sixteen-bit words out of
// sixty-five thousand; PIZ writes down which ones they were as a bitmap, numbers
// them one after another, and works from there. What follows is the wavelet: a
// lossless transform that turns neighbouring samples into a low value, the mean
// of the pair, and a high one, their difference. A photograph is smooth, so the
// differences are small and the means carry the picture, and a run of small
// numbers is what the Huffman coder beside this file is good at.
//
// The wavelet is the integer one, so it inverts exactly: the mean of two
// integers and their difference hold every bit of both. There are two spellings
// of it. The one used when every word fits in fourteen bits works in signed
// arithmetic and leaves the low bits alone; the one used for full sixteen-bit
// words works modulo 65536, which costs a little compression and cannot overflow.
//
// A chunk is thirty-two scanlines, and inside it the samples are grouped by
// channel: all of red, then all of green, which is what lets a wavelet run down
// a channel without stepping over the others.

///|
/// How many values a sixteen-bit word has, which is the range compression's
/// alphabet.
const PIZ_SYMBOLS : Int32 = 65536

///|
/// The bitmap that says which of those values appear, a bit each.
const PIZ_BITMAP : Int32 = 8192

///|
/// Where each channel's samples sit in a chunk, in words.
priv struct Planes {
  /// The word where a channel's plane starts.
  base : FixedArray[Int32]
  /// The words in one scanline of that channel.
  row : FixedArray[Int32]
  /// The words one sample of that channel takes: one for a half, two for a float.
  words : FixedArray[Int32]
  /// The words the whole chunk takes.
  total : Int32
}

///|
fn planes_of(channels : Array[Channel], width : Int32, lines : Int32) -> Planes {
  let count = channels.length()
  let base : FixedArray[Int32] = FixedArray::make(count, 0)
  let row : FixedArray[Int32] = FixedArray::make(count, 0)
  let words : FixedArray[Int32] = FixedArray::make(count, 0)
  let mut at = 0
  for i in 0..<count {
    base[i] = at
    words[i] = channels[i].sample / 2
    row[i] = width * words[i]
    at = at + row[i] * lines
  }
  { base, row, words, total: at, }
}

///|
/// A chunk that PIZ could not make smaller, written as it came.
fn piz_plain_of(
  raw : BytesView,
  channels : Array[Channel],
  width : Int32,
  lines : Int32,
) -> Bytes {
  piz_plain(raw, raw.length(), channels, width, lines)
}

///|
/// A chunk PIZ stored as it came.
///
/// PIZ works on sixteen-bit words rather than on bytes, but the buffer it is
/// handed is the same little-endian one the rest of the file uses, in the order
/// the rest of the reader wants it, so an uncompressed chunk is a copy.
fn piz_plain(
  body : BytesView,
  want : Int32,
  channels : Array[Channel],
  width : Int32,
  lines : Int32,
) -> Bytes {
  let _ = (channels, width, lines)
  let out : FixedArray[Byte] = FixedArray::make(want, b'\x00')
  for i in 0..<want {
    if i < body.length() {
      out[i] = body[i]
    }
  }
  Bytes::from_array(out.clamped_view())
}

///|
/// A chunk as PIZ bytes, or the chunk itself when compressing it does not pay.
fn piz_pack(
  raw : BytesView,
  channels : Array[Channel],
  width : Int32,
  lines : Int32,
) -> Bytes {
  let plan = planes_of(channels, width, lines)
  let words : FixedArray[UInt32] = FixedArray::make(plan.total, 0U)
  let mut at = 0
  for line in 0..<lines {
    for c in 0..<channels.length() {
      let span = plan.row[c]
      let origin = plan.base[c] + line * span
      for i in 0..<span {
        words[origin + i] = le16(raw, at + i * 2).reinterpret_as_uint()
      }
      at = at + span * 2
    }
  }
  let bitmap : FixedArray[Byte] = FixedArray::make(PIZ_BITMAP, b'\x00')
  let (lowest, highest) = bitmap_of(words, bitmap)
  let lut : FixedArray[Int32] = FixedArray::make(PIZ_SYMBOLS, 0)
  let ceiling = forward_lut(bitmap, lut)
  for i in 0..<plan.total {
    words[i] = lut[words[i].reinterpret_as_int()].reinterpret_as_uint()
  }
  for c in 0..<channels.length() {
    let span = plan.row[c]
    for j in 0..<plan.words[c] {
      wavelet_encode(
        words,
        plan.base[c] + j,
        width,
        plan.words[c],
        lines,
        span,
        ceiling,
      )
    }
  }
  let freq : FixedArray[UInt64] = FixedArray::make(HUFFMAN_SPAN, 0UL)
  let table = Table::new()
  let lengths : FixedArray[Int32] = FixedArray::make(HUFFMAN_SPAN, 0)
  let block = match huffman_encode(words, freq, table, lengths) {
    Some(bytes) => bytes
    None => return piz_plain_of(raw, channels, width, lines)
  }
  let writer = @wire.Writer::new()
  writer.u16_le(lowest)
  writer.u16_le(highest)
  if lowest <= highest {
    writer.bytes(
      Bytes::from_array(bitmap.clamped_view(start=lowest, end=highest + 1)),
    )
  }
  writer.u32_le(block.length())
  writer.bytes(block)
  let packed = writer.to_bytes()
  // A chunk that did not get smaller is written as it came: a reader tells the
  // two apart by the length, which is the whole chunk for one of them.
  if packed.length() >= raw.length() {
    piz_plain_of(raw, channels, width, lines)
  } else {
    packed
  }
}

///|
/// The chunk a PIZ block holds, in the row-by-row order the rest of the decoder
/// reads.
fn piz_unpack(
  body : BytesView,
  want : Int32,
  channels : Array[Channel],
  width : Int32,
  lines : Int32,
) -> Bytes raise @raster.Refused {
  if want % 2 != 0 {
    raise @raster.Unexpected(
      at=0,
      got="a chunk that is not a run of words",
      want="an even number of bytes",
    )
  }
  if body.length() < 4 {
    raise @raster.Truncated(at=0, want=4)
  }
  let lowest = body[0].to_int() | (body[1].to_int() << 8)
  let highest = body[2].to_int() | (body[3].to_int() << 8)
  if highest >= PIZ_BITMAP {
    raise @raster.Unexpected(
      at=2,
      got="a bitmap past its range",
      want="a bitmap inside eight thousand one hundred and ninety-two bytes",
    )
  }
  let bitmap : FixedArray[Byte] = FixedArray::make(PIZ_BITMAP, b'\x00')
  let mut at = 4
  if lowest <= highest {
    let span = highest - lowest + 1
    if at + span > body.length() {
      raise @raster.Truncated(at~, want=span)
    }
    for i in 0..<span {
      bitmap[lowest + i] = body[at + i]
    }
    at = at + span
  }
  let lut : FixedArray[Int32] = FixedArray::make(PIZ_SYMBOLS, 0)
  let ceiling = reverse_lut(bitmap, lut)
  if at + 4 > body.length() {
    raise @raster.Truncated(at~, want=4)
  }
  let size = le32(body, at)
  at = at + 4
  if size < 0 || at + size > body.length() {
    raise @raster.Truncated(at~, want=size)
  }
  let words = huffman_decode(
    body.clamped_view(start=at, end=at + size),
    want / 2,
  )
  let plan = planes_of(channels, width, lines)
  for c in 0..<channels.length() {
    let span = plan.row[c]
    for j in 0..<plan.words[c] {
      wavelet_decode(
        words,
        plan.base[c] + j,
        width,
        plan.words[c],
        lines,
        span,
        ceiling,
      )
    }
  }
  for i in 0..<plan.total {
    words[i] = lut[words[i].reinterpret_as_int()].reinterpret_as_uint()
  }
  let out : FixedArray[Byte] = FixedArray::make(want, b'\x00')
  let mut to = 0
  for line in 0..<lines {
    for c in 0..<channels.length() {
      let span = plan.row[c]
      let origin = plan.base[c] + line * span
      for i in 0..<span {
        let word = words[origin + i].reinterpret_as_int()
        out[to + i * 2] = (word & 0xFF).to_byte()
        out[to + i * 2 + 1] = ((word >> 8) & 0xFF).to_byte()
      }
      to = to + span * 2
    }
  }
  Bytes::from_array(out.clamped_view())
}

///|
/// Which words appear, and the first and last byte of the bitmap that hold a
/// bit — the two numbers the chunk writes.
///
/// Zero is not written down: a chunk of a picture always holds plenty of it, so
/// leaving its bit clear costs a reader nothing and saves the byte the bitmap
/// would need for it.
fn bitmap_of(
  words : FixedArray[UInt32],
  bitmap : FixedArray[Byte],
) -> (Int32, Int32) {
  for i in 0..<PIZ_BITMAP {
    bitmap[i] = b'\x00'
  }
  for word in words {
    let value = word.reinterpret_as_int()
    let at = value >> 3
    bitmap[at] = (bitmap[at].to_int() | (1 << (value & 7))).to_byte()
  }
  bitmap[0] = (bitmap[0].to_int() & 0xFE).to_byte()
  let mut lowest = PIZ_BITMAP - 1
  let mut highest = 0
  for i in 0..<PIZ_BITMAP {
    if bitmap[i] != b'\x00' {
      if lowest > i {
        lowest = i
      }
      if highest < i {
        highest = i
      }
    }
  }
  (lowest, highest)
}

///|
/// The bitmap as a table from a word to the value it was given, which is the
/// order the words appear in the bitmap. Returns the highest value written.
fn forward_lut(bitmap : FixedArray[Byte], lut : FixedArray[Int32]) -> Int32 {
  let mut next = 0
  for value in 0..<PIZ_SYMBOLS {
    let used = value == 0 ||
      (bitmap[value >> 3].to_int() & (1 << (value & 7))) != 0
    if used {
      lut[value] = next
      next = next + 1
    } else {
      lut[value] = 0
    }
  }
  next - 1
}

///|
/// The bitmap as a table from a number back to the word it stood for, which is
/// the inverse of `forward_lut`. Returns the highest value written.
///
/// The tail of the table is left at nought so that a corrupt chunk naming a
/// value past the end reads a word rather than out of the array.
fn reverse_lut(bitmap : FixedArray[Byte], lut : FixedArray[Int32]) -> Int32 {
  let mut next = 0
  for value in 0..<PIZ_SYMBOLS {
    if value == 0 || (bitmap[value >> 3].to_int() & (1 << (value & 7))) != 0 {
      lut[next] = value
      next = next + 1
    }
  }
  for i in next..<PIZ_SYMBOLS {
    lut[i] = 0
  }
  next - 1
}

///|
/// A word as the signed integer the fourteen-bit wavelet works with.
fn signed_word(word : UInt32) -> Int32 {
  let value = word.reinterpret_as_int()
  if value >= 32768 {
    value - 65536
  } else {
    value
  }
}

///|
/// A signed integer as the word a chunk holds.
fn word_of(value : Int32) -> UInt32 {
  (value & 0xFFFF).reinterpret_as_uint()
}

///|
/// One pair becomes its mean and its difference, in signed arithmetic. Used only
/// when every word is below 16384, where no sum can leave the type.
fn wenc14(a : Int32, b : Int32) -> (Int32, Int32) {
  ((a + b) >> 1, a - b)
}

///|
/// The pair a mean and a difference came from: the inverse of `wenc14`.
fn wdec14(low : Int32, high : Int32) -> (Int32, Int32) {
  let sum = low + (high & 1) + (high >> 1)
  (sum, sum - high)
}
