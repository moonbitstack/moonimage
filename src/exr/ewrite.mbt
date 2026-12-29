// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The channel list attribute, which is a name, a sample type and two words of
/// sampling rates for each channel, then a nought.
fn write_channels(
  writer : @wire.Writer,
  names : Array[String],
  half : Bool,
) -> Unit {
  let body = @wire.Writer::new()
  for name in names {
    body.bytes(utf8(name))
    body.u8(0)
    body.u32_le(if half { 1 } else { 2 })
    body.u8(0)
    body.u8(0)
    body.u8(0)
    body.u8(0)
    body.u32_le(1)
    body.u32_le(1)
  }
  body.u8(0)
  let bytes = body.to_bytes()
  writer.bytes(b"channels\x00chlist\x00")
  writer.u32_le(bytes.length())
  writer.bytes(bytes)
}

///|
/// What a sample of this width is, as far as a compression that looks inside it
/// is concerned.
fn kind_of(sample : Int32) -> Int32 {
  if sample == 2 {
    1
  } else {
    2
  }
}

///|
/// A chunk, split into two halves and differenced, then compressed.
fn pack(
  raw : FixedArray[Byte],
  want : Int32,
  compression : Compression,
  names : Array[String],
  width : Int32,
  lines : Int32,
  sample : Int32,
  curve : DwaCurve?,
) -> Bytes {
  let bytes = Bytes::from_array(raw.clamped_view())
  if compression == None {
    return bytes
  }
  let channel_count = names.length()
  if compression == Dwaa || compression == Dwab {
    // The frequencies of a block depend on what the channel means, so this one
    // needs the names the others do not.
    let channels : Array[Channel] = []
    for name in names {
      channels.push({ name, sample, kind: kind_of(sample), linear: false, })
    }
    let tables = curve.unwrap_or(dwa_curve())
    let packed = dwa_pack(bytes, channels, width, lines, tables)
    return if packed.length() >= want { bytes } else { packed }
  }
  if compression == Piz || compression == Pxr24 {
    // Both read the chunk by channel rather than by row, and both do their own
    // packing; nothing in front of them.
    let channels : Array[Channel] = []
    for _ in 0..<channel_count {
      channels.push({ name: "", sample, kind: kind_of(sample), linear: false, })
    }
    if compression == Piz {
      return piz_pack(bytes, channels, width, lines)
    }
    return pxr24_pack(bytes, channels, width, lines)
  }
  if compression == B44 || compression == B44a {
    // Blocks rather than bytes: the channel list is what says where one
    // channel's blocks end and the next begins.
    let channels : Array[Channel] = []
    for _ in 0..<channel_count {
      channels.push({ name: "", sample, kind: kind_of(sample), linear: false, })
    }
    let packed = b44_pack(bytes, channels, width, lines, compression == B44a)
    return if packed.length() >= want { bytes } else { packed }
  }
  let packed = scramble(raw, want)
  let shorter = if compression == Rle {
    run_length(packed)
  } else {
    @zlib.zlib(packed)
  }
  // A chunk that did not get smaller is written as it came: a reader tells the
  // two apart by the length.
  if shorter.length() >= want {
    bytes
  } else {
    shorter
  }
}

///|
/// The chunk as RLE and deflate both see it: the even bytes first, the odd ones
/// after them, and then the difference from the byte before, offset by the
/// middle of the range so that a small difference is a small number either way.
fn scramble(raw : FixedArray[Byte], want : Int32) -> Bytes {
  let half = (want + 1) / 2
  let split : FixedArray[Byte] = FixedArray::make(want, b'\x00')
  for i in 0..<want {
    if i % 2 == 0 {
      split[i / 2] = raw[i]
    } else if half + i / 2 < want {
      split[half + i / 2] = raw[i]
    }
  }
  let out : FixedArray[Byte] = FixedArray::make(want, b'\x00')
  out[0] = split[0]
  for i in 1..<want {
    let value = split[i].to_int() - split[i - 1].to_int() + 128
    out[i] = (value & 0xFF).to_byte()
  }
  Bytes::from_array(out.clamped_view())
}

///|
fn run_length(data : BytesView) -> Bytes {
  let writer = @wire.Writer::new()
  let end = data.length()
  let mut runs = 0
  while runs < end {
    let mut rune = runs + 1
    let mut repeats = 0
    while rune < end && data[rune] == data[runs] && repeats < 127 {
      rune = rune + 1
      repeats = repeats + 1
    }
    if repeats >= 2 {
      // Three of a kind or more: a count of the repeats after the first, then
      // the byte itself.
      writer.u8(repeats)
      writer.u8(data[runs].to_int())
      runs = rune
    } else {
      let mut fresh = repeats + 1
      while rune < end &&
            (
              rune + 1 >= end ||
              data[rune] != data[rune + 1] ||
              rune + 2 >= end ||
              data[rune + 1] != data[rune + 2]
            ) &&
            fresh < 127 {
        fresh = fresh + 1
        rune = rune + 1
      }
      // A literal run: the count negated, then the bytes.
      writer.u8(256 - fresh)
      while runs < rune {
        writer.u8(data[runs].to_int())
        runs = runs + 1
      }
    }
    rune = rune + 1
    if runs < rune - 1 {
      runs = rune - 1
    }
  }
  writer.to_bytes()
}

///|
fn utf8(text : String) -> Bytes {
  @utf8.encode(text)
}
