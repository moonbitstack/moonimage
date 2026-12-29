// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// LZW as TIFF defines it: most significant bit first, codes starting at nine
/// bits, a table of four thousand and ninety-six entries with the first two
/// hundred and fifty-six of them the single bytes.
///
/// The width grows one code early — the decoder widens when the table reaches
/// one below the limit, because the encoder has already written the wider code.
/// That off-by-one is the whole of the difference between this and every other
/// LZW in use, and getting it wrong costs the last strip of every picture.
fn unpack_lzw(
  data : BytesView,
  want : Int32,
) -> FixedArray[Byte] raise @raster.Refused {
  let out : FixedArray[Byte] = FixedArray::make(want, b'\x00')
  let prefix : FixedArray[Int32] = FixedArray::make(4096, 0)
  let suffix : FixedArray[Int32] = FixedArray::make(4096, 0)
  let length : FixedArray[Int32] = FixedArray::make(4096, 1)
  let stack : FixedArray[Byte] = FixedArray::make(4097, b'\x00')
  for i in 0..<256 {
    suffix[i] = i
    length[i] = 1
  }
  let mut produced = 0
  let mut bits = 0
  let mut pool = 0L
  let mut at = 0
  let mut width = 9
  let mut next = 258
  let mut old = -1
  while produced < want {
    while bits < width && at < data.length() {
      pool = (pool << 8) | data[at].to_int64()
      at = at + 1
      bits = bits + 8
    }
    if bits < width {
      raise @raster.Truncated(at~, want=want - produced)
    }
    let code = ((pool >> (bits - width)) & ((1L << width) - 1L)).to_int()
    bits = bits - width
    if code == 257 {
      break
    }
    if code == 256 {
      width = 9
      next = 258
      old = -1
      continue
    }
    if code > next {
      raise @raster.Unexpected(
        at~,
        got="an LZW code of \{code}",
        want="a code the table has",
      )
    }
    let mut depth = 0
    let mut walk = code
    if code == next {
      if old < 0 {
        raise @raster.Unexpected(
          at~,
          got="a code with no string",
          want="a code",
        )
      }
      walk = old
    }
    while true {
      stack[depth] = suffix[walk].to_byte()
      depth = depth + 1
      if length[walk] <= 1 {
        break
      }
      walk = prefix[walk]
      if depth > 4096 {
        raise @raster.Unexpected(
          at~,
          got="a string with no start",
          want="a chain",
        )
      }
    }
    if code == next {
      // The entry is `old` followed by its own first byte, and the stack holds
      // it reversed — so the extra byte belongs at the bottom of the stack, not
      // on top of it. Putting it on top reads back as a picture whose every
      // repeated run starts one sample late.
      let extra = suffix[walk].to_byte()
      let mut slot = depth
      while slot > 0 {
        stack[slot] = stack[slot - 1]
        slot = slot - 1
      }
      stack[0] = extra
      depth = depth + 1
    }
    for i in 0..<depth {
      if produced < want {
        out[produced] = stack[depth - 1 - i]
        produced = produced + 1
      }
    }
    if old >= 0 && next < 4096 {
      let mut head = code
      if code == next {
        head = old
      }
      while length[head] > 1 {
        head = prefix[head]
      }
      prefix[next] = old
      suffix[next] = suffix[head]
      length[next] = length[old] + 1
      next = next + 1
      if next == (1 << width) - 1 && width < 12 {
        width = width + 1
      }
    }
    old = code
  }
  out
}

///|
/// LZW, the other way: the same table and the same early widening, so that a
/// reader that follows the specification reads what this writes.
fn pack_lzw(data : BytesView) -> Bytes {
  let bits = BitWriter::new()
  let codes : FixedArray[Int32] = FixedArray::make(4096, -1)
  let prefix : FixedArray[Int32] = FixedArray::make(4096, 0)
  let suffix : FixedArray[Int32] = FixedArray::make(4096, 0)
  bits.write(256, 9)
  let mut width = 9
  let mut next = 258
  let mut old = -1
  for index in 0..<data.length() {
    let byte = data[index].to_int()
    if old < 0 {
      old = byte
      continue
    }
    let hash = ((old << 4) ^ byte) % 4096
    let mut probe = hash
    let mut found = -1
    while codes[probe] >= 0 {
      let candidate = codes[probe]
      if prefix[candidate] == old && suffix[candidate] == byte {
        found = candidate
        break
      }
      probe = (probe + 1) % 4096
      if probe == hash {
        break
      }
    }
    if found >= 0 {
      old = found
      continue
    }
    bits.write(old, width)
    if next < 4096 {
      prefix[next] = old
      suffix[next] = byte
      codes[probe] = next
      next = next + 1
      // The width grows one entry later here than in the reader, because a
      // reader learns of an entry one code after the writer made it: the writer
      // has the entry the moment it stops matching, the reader only once it has
      // read the code that ended the match.
      if next == 1 << width && width < 12 {
        width = width + 1
      }
    } else {
      bits.write(256, width)
      for i in 0..<4096 {
        codes[i] = -1
      }
      width = 9
      next = 258
    }
    old = byte
  }
  if old >= 0 {
    bits.write(old, width)
  }
  bits.write(257, width)
  bits.finish()
}

///|
/// Codes packed most significant bit first, which is how TIFF writes them.
priv struct BitWriter {
  writer : @wire.Writer
  mut pool : Int64
  mut bits : Int32
}

///|
fn BitWriter::new() -> BitWriter {
  { writer: @wire.Writer::new(), pool: 0L, bits: 0, }
}

///|
fn BitWriter::write(self : BitWriter, code : Int32, width : Int32) -> Unit {
  self.pool = (self.pool << width) | code.to_int64()
  self.bits = self.bits + width
  while self.bits >= 8 {
    self.writer.u8(((self.pool >> (self.bits - 8)) & 0xFFL).to_int())
    self.bits = self.bits - 8
  }
  if self.bits > 0 {
    self.pool = self.pool & ((1L << self.bits) - 1L)
  } else {
    self.pool = 0L
  }
}

///|
fn BitWriter::finish(self : BitWriter) -> Bytes {
  if self.bits > 0 {
    self.writer.u8(((self.pool << (8 - self.bits)) & 0xFFL).to_int())
    self.bits = 0
  }
  self.writer.to_bytes()
}
