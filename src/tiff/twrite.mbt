// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Horizontal differencing, the inverse of what the reader undoes.
///
/// Taken from the end of the row backwards, so that each difference is against
/// the sample that has not been overwritten yet.
fn apply_prediction(
  body : FixedArray[Byte],
  row_bytes : Int32,
  rows : Int32,
  samples : Int32,
  bits : Int32,
) -> Unit {
  let step = if bits == 16 { 2 } else { 1 }
  let span = samples * step
  let count = row_bytes / step
  for y in 0..<rows {
    let row = y * row_bytes
    let mut index = count - 1
    while index >= span {
      let at = row + index * step
      if step == 1 {
        body[at] = (body[at].to_int() - body[at - span].to_int()).to_byte()
      } else {
        let value = body[at].to_int() * 256 +
          body[at + 1].to_int() -
          (body[at - span].to_int() * 256 + body[at - span + 1].to_int())
        let wrapped = value & 0xFFFF
        body[at] = ((wrapped >> 8) & 0xFF).to_byte()
        body[at + 1] = (wrapped & 0xFF).to_byte()
      }
      index = index - 1
    }
  }
}

///|
fn swap_words(body : FixedArray[Byte], length : Int32) -> Unit {
  let mut at = 0
  while at + 1 < length {
    let high = body[at]
    body[at] = body[at + 1]
    body[at + 1] = high
    at = at + 2
  }
}

///|
/// PackBits: runs of three or more become a repeat, everything else is copied.
fn pack_bits(data : BytesView) -> Bytes {
  let writer = @wire.Writer::new()
  let mut at = 0
  while at < data.length() {
    let mut run = 1
    while at + run < data.length() && run < 128 && data[at + run] == data[at] {
      run = run + 1
    }
    if run >= 3 {
      writer.u8(257 - run)
      writer.u8(data[at].to_int())
      at = at + run
    } else {
      let start = at
      let mut fresh = 0
      while at < data.length() && fresh < 128 {
        if at + 2 < data.length() &&
          data[at + 1] == data[at] &&
          data[at + 2] == data[at] {
          break
        }
        at = at + 1
        fresh = fresh + 1
      }
      writer.u8(fresh - 1)
      for i in start..<at {
        writer.u8(data[i].to_int())
      }
    }
  }
  writer.to_bytes()
}

///|
/// One tag and the bytes of its value.
priv struct Entry {
  tag : Int32
  kind : Int32
  count : Int32
  value : FixedArray[Byte]
}

///|
/// The tags of a page, in the order TIFF wants them: ascending by number.
fn entries_of(plan : Plan) -> Array[Entry] {
  let entries : Array[Entry] = []
  entries.push(long_entry(tag_image_width, plan.width))
  entries.push(long_entry(tag_image_length, plan.height))
  match plan.tiles {
    Some((tile_width, tile_height)) => {
      entries.push(long_entry(tag_tile_width, tile_width))
      entries.push(long_entry(tag_tile_length, tile_height))
    }
    None => ()
  }
  entries.push(
    shorts_entry(tag_bits_per_sample, repeat(plan.bits, plan.samples)),
  )
  entries.push(short_entry(tag_compression, plan.compression.code()))
  entries.push(short_entry(tag_photometric, plan.photometric))
  entries.push(short_entry(tag_samples_per_pixel, plan.samples))
  match plan.tiles {
    Some(_) => {
      entries.push(longs_entry(tag_tile_offsets, []))
      entries.push(longs_entry(tag_tile_byte_counts, []))
    }
    None => {
      entries.push(longs_entry(tag_strip_offsets, []))
      entries.push(long_entry(tag_rows_per_strip, plan.rows_per_strip))
      entries.push(longs_entry(tag_strip_byte_counts, []))
    }
  }
  entries.push(short_entry(tag_planar, 1))
  if plan.predictor != 1 {
    entries.push(short_entry(tag_predictor, plan.predictor))
  }
  if plan.alpha > 0 {
    let kinds : Array[Int32] = []
    for _ in 0..<plan.alpha {
      kinds.push(2)
    }
    entries.push(shorts_entry(tag_extra_samples, kinds))
  }
  match plan.icc {
    Some(profile) =>
      entries.push({
        tag: tag_icc,
        kind: 7,
        count: profile.length(),
        value: bytes_of(profile),
      })
    None => ()
  }
  entries
}

///|
fn repeat(value : Int32, times : Int32) -> Array[Int32] {
  let values : Array[Int32] = []
  for _ in 0..<times {
    values.push(value)
  }
  values
}

///|
fn bytes_of(data : Bytes) -> FixedArray[Byte] {
  let out : FixedArray[Byte] = FixedArray::make(data.length(), b'\x00')
  for i in 0..<data.length() {
    out[i] = data[i]
  }
  out
}

///|
fn short_entry(tag : Int32, value : Int32) -> Entry {
  { tag, kind: 3, count: 1, value: short_bytes([value]), }
}

///|
fn shorts_entry(tag : Int32, values : Array[Int32]) -> Entry {
  { tag, kind: 3, count: values.length(), value: short_bytes(values), }
}

///|
fn long_entry(tag : Int32, value : Int32) -> Entry {
  { tag, kind: 4, count: 1, value: long_bytes([value]), }
}

///|
fn longs_entry(tag : Int32, values : Array[Int32]) -> Entry {
  { tag, kind: 4, count: values.length(), value: long_bytes(values), }
}

///|
fn short_bytes(values : Array[Int32]) -> FixedArray[Byte] {
  let out : FixedArray[Byte] = FixedArray::make(values.length() * 2, b'\x00')
  for i in 0..<values.length() {
    out[i * 2] = (values[i] & 0xFF).to_byte()
    out[i * 2 + 1] = ((values[i] >> 8) & 0xFF).to_byte()
  }
  out
}

///|
fn long_bytes(values : Array[Int32]) -> FixedArray[Byte] {
  let out : FixedArray[Byte] = FixedArray::make(values.length() * 4, b'\x00')
  for i in 0..<values.length() {
    out[i * 4] = (values[i] & 0xFF).to_byte()
    out[i * 4 + 1] = ((values[i] >> 8) & 0xFF).to_byte()
    out[i * 4 + 2] = ((values[i] >> 16) & 0xFF).to_byte()
    out[i * 4 + 3] = ((values[i] >> 24) & 0xFF).to_byte()
  }
  out
}

///|
/// How many bytes a page's directory takes.
fn entry_size(plan : Plan) -> Int32 {
  directory_size(entries_of(plan))
}

///|
/// The count, twelve bytes a tag, the pointer to the next directory, and
/// whatever values did not fit inside their entry.
fn directory_size(entries : Array[Entry]) -> Int32 {
  2 + entries.length() * 12 + 4 + extra_size(entries)
}

///|
fn extra_size(entries : Array[Entry]) -> Int32 {
  let mut total = 0
  for entry in entries {
    if entry.value.length() > 4 {
      total = total + entry.value.length() + entry.value.length() % 2
    }
  }
  total
}

///|
/// Write one directory, with its strip offsets and byte counts filled in.
fn write_directory(
  writer : @wire.Writer,
  plans : Array[Plan],
  index : Int32,
  directory_at : Int32,
  next : Int32,
) -> Unit {
  let plan = plans[index]
  let mut strip_at = 8
  for i in 0..<index {
    for strip in plans[i].strips {
      strip_at = strip_at + strip.length()
    }
  }
  let offsets : Array[Int32] = []
  let counts : Array[Int32] = []
  let mut here = strip_at
  for strip in plan.strips {
    offsets.push(here)
    counts.push(strip.length())
    here = here + strip.length()
  }
  let filled : Array[Entry] = []
  for entry in entries_of(plan) {
    if entry.tag == tag_strip_offsets || entry.tag == tag_tile_offsets {
      filled.push(longs_entry(entry.tag, offsets))
    } else if entry.tag == tag_strip_byte_counts ||
      entry.tag == tag_tile_byte_counts {
      filled.push(longs_entry(entry.tag, counts))
    } else {
      filled.push(entry)
    }
  }
  writer.u16_le(filled.length())
  let mut extra = directory_at + 2 + filled.length() * 12 + 4
  for entry in filled {
    writer.u16_le(entry.tag)
    writer.u16_le(entry.kind)
    writer.u32_le(entry.count)
    if entry.value.length() <= 4 {
      for i in 0..<4 {
        writer.u8(
          if i < entry.value.length() {
            entry.value[i].to_int()
          } else {
            0
          },
        )
      }
    } else {
      writer.u32_le(extra)
      extra = extra + entry.value.length() + entry.value.length() % 2
    }
  }
  writer.u32_le(next)
  for entry in filled {
    if entry.value.length() > 4 {
      for i in 0..<entry.value.length() {
        writer.u8(entry.value[i].to_int())
      }
      if entry.value.length() % 2 == 1 {
        writer.u8(0)
      }
    }
  }
}
