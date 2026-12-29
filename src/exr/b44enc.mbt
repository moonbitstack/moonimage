// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A chunk of B44 blocks, as the row-major bytes the rest of the reader wants.
fn b44_unpack(
  body : BytesView,
  channels : Array[Channel],
  width : Int32,
  lines : Int32,
  logs? : FixedArray[Int32],
) -> Bytes raise @raster.Refused {
  let logs = logs.unwrap_or([])
  let plane = width * lines
  let words : FixedArray[Int32] = FixedArray::make(
    plane * words_per_pixel(channels),
    0,
  )
  let mut at = 0
  let mut base = 0
  for channel in channels {
    let count = plane * (channel.sample / 2)
    if channel.kind == 1 {
      // Only a channel of halves is compressed. A header that marks one of them
      // perceptually linear gets the table that undoes the exponentiation.
      let table = if channel.linear { Some(logs) } else { None }
      at = b44_read_plane(body, at, words, base, width, lines, table)
    } else {
      for i in 0..<count {
        if at + 2 > body.length() {
          raise @raster.Truncated(at~, want=2)
        }
        words[base + i] = le16(body, at)
        at = at + 2
      }
    }
    base = base + count
  }
  // The channel-planar words back into the scanline-interleaved order every
  // other compression is in.
  let out : FixedArray[Byte] = FixedArray::make(
    plane * words_per_pixel(channels) * 2,
    b'\x00',
  )
  let mut to = 0
  for line in 0..<lines {
    let mut origin = 0
    for channel in channels {
      let span = width * (channel.sample / 2)
      let from = origin + line * span
      for i in 0..<span {
        let word = words[from + i]
        out[to] = (word & 0xFF).to_byte()
        out[to + 1] = ((word >> 8) & 0xFF).to_byte()
        to = to + 2
      }
      origin = origin + plane * (channel.sample / 2)
    }
  }
  Bytes::from_array(out.clamped_view())
}

///|
/// One half channel's plane as blocks, which is `b44_read_plane` the other way
/// round.
fn b44_write_plane(
  words : FixedArray[Int32],
  base : Int32,
  width : Int32,
  lines : Int32,
  exp : FixedArray[Int32]?,
  out : FixedArray[Byte],
  start : Int32,
  flat : Bool,
) -> Int32 {
  let block : FixedArray[Int32] = FixedArray::make(16, 0)
  let mut at = start
  let mut y = 0
  while y < lines {
    let mut x = 0
    while x < width {
      for dy in 0..<B44_BLOCK {
        let row = if y + dy < lines { y + dy } else { lines - 1 }
        for dx in 0..<B44_BLOCK {
          let column = if x + dx < width { x + dx } else { width - 1 }
          block[dy * B44_BLOCK + dx] = words[base + row * width + column]
        }
      }
      if exp is Some(table) {
        for i in 0..<16 {
          block[i] = table[block[i]]
        }
      }
      at = at + b44_pack_block(block, out, at, flat)
      x = x + B44_BLOCK
    }
    y = y + B44_BLOCK
  }
  at
}

///|
/// A chunk of row-major samples as B44 bytes.
///
/// `flat` is the difference between the two spellings: B44A writes three bytes
/// for a block of sixteen identical values, and B44 always writes fourteen.
fn b44_pack(
  raw : BytesView,
  channels : Array[Channel],
  width : Int32,
  lines : Int32,
  flat : Bool,
) -> Bytes {
  let plane = width * lines
  let total = plane * words_per_pixel(channels)
  let words : FixedArray[Int32] = FixedArray::make(total, 0)
  // The chunk arrives one scanline after another, each holding every channel in
  // turn; the blocks want one channel at a time.
  let mut at = 0
  let bases : FixedArray[Int32] = FixedArray::make(channels.length(), 0)
  let mut base = 0
  for i in 0..<channels.length() {
    bases[i] = base
    base = base + plane * (channels[i].sample / 2)
  }
  for line in 0..<lines {
    for i in 0..<channels.length() {
      let span = width * (channels[i].sample / 2)
      let origin = bases[i] + line * width * (channels[i].sample / 2)
      for j in 0..<span {
        words[origin + j] = le16(raw, at + j * 2)
      }
      at = at + span * 2
    }
  }
  // Fourteen bytes a block is the largest a block of halves can take, and the
  // rest of the channels are copied through, so this cannot overflow.
  let blocks = (width + B44_BLOCK - 1) /
    B44_BLOCK *
    ((lines + B44_BLOCK - 1) / B44_BLOCK)
  let out = @wire.Writer::new()
  let scratch : FixedArray[Byte] = FixedArray::make(
    blocks * 14 + total * 2,
    b'\x00',
  )
  let mut written = 0
  let mut origin = 0
  for channel in channels {
    let count = plane * (channel.sample / 2)
    if channel.kind == 1 {
      // This writer marks every channel as it came, so no block is exponential
      // before it is packed and no table is needed.
      written = b44_write_plane(
        words,
        origin,
        width,
        lines,
        None,
        scratch,
        written,
        flat,
      )
    } else {
      for i in 0..<count {
        let word = words[origin + i]
        scratch[written] = (word & 0xFF).to_byte()
        scratch[written + 1] = ((word >> 8) & 0xFF).to_byte()
        written = written + 2
      }
    }
    origin = origin + count
  }
  out.bytes(Bytes::from_array(scratch.clamped_view(end=written)))
  out.to_bytes()
}
