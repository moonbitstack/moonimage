// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The palette entry closest to a colour, in squared distance. Linear search: the
/// table is at most 256 entries and the alternative is a k-d tree for a problem
/// that is not worth it.
fn nearest(
  palette : Array[(Int32, Int32, Int32)],
  red : Int32,
  green : Int32,
  blue : Int32,
  offset : Int32,
) -> Int32 {
  let mut best = offset
  let mut best_distance = -1
  let mut index = offset
  while index < palette.length() {
    let (r, g, b) = palette[index]
    let dr = r - red
    let dg = g - green
    let db = b - blue
    let distance = dr * dr + dg * dg + db * db
    if best_distance < 0 || distance < best_distance {
      best = index
      best_distance = distance
    }
    index = index + 1
  }
  best
}

///|
/// Median cut: split the colours along their widest axis at the median, again and
/// again, until there are as many boxes as entries, and average what is in each.
fn quantise(
  keys : Array[Int32],
  counts : @hashmap.HashMap[Int32, Int32],
  limit : Int32,
) -> Array[(Int32, Int32, Int32)] {
  let boxes : Array[(Int32, Int32)] = [(0, keys.length())]
  while boxes.length() < limit {
    let mut widest = -1
    let mut widest_range = 0
    for index in 0..<boxes.length() {
      let (start, end) = boxes[index]
      if end - start < 2 {
        continue
      }
      let range = axis_range(keys, start, end)
      if range > widest_range {
        widest_range = range
        widest = index
      }
    }
    if widest < 0 {
      break
    }
    let (start, end) = boxes[widest]
    let channel = widest_channel(keys, start, end)
    sort_slice(keys, start, end, channel)
    let middle = start + (end - start) / 2
    boxes[widest] = (start, middle)
    boxes.push((middle, end))
  }
  let palette : Array[(Int32, Int32, Int32)] = []
  for box in boxes {
    let (start, end) = box
    let mut red = 0
    let mut green = 0
    let mut blue = 0
    let mut weight = 0
    for index in start..<end {
      let key = keys[index]
      let count = counts.get_or_default(key, 1)
      red = red + ((key >> 16) & 0xFF) * count
      green = green + ((key >> 8) & 0xFF) * count
      blue = blue + (key & 0xFF) * count
      weight = weight + count
    }
    if weight == 0 {
      palette.push((0, 0, 0))
    } else {
      palette.push((red / weight, green / weight, blue / weight))
    }
  }
  palette
}

///|
fn channel_of(key : Int32, channel : Int32) -> Int32 {
  match channel {
    0 => (key >> 16) & 0xFF
    1 => (key >> 8) & 0xFF
    _ => key & 0xFF
  }
}

///|
fn widest_channel(keys : Array[Int32], start : Int32, end : Int32) -> Int32 {
  let mut widest = 0
  let mut widest_range = -1
  for channel in 0..<3 {
    let mut low = 255
    let mut high = 0
    for index in start..<end {
      let value = channel_of(keys[index], channel)
      if value < low {
        low = value
      }
      if value > high {
        high = value
      }
    }
    if high - low > widest_range {
      widest_range = high - low
      widest = channel
    }
  }
  widest
}

///|
fn axis_range(keys : Array[Int32], start : Int32, end : Int32) -> Int32 {
  let channel = widest_channel(keys, start, end)
  let mut low = 255
  let mut high = 0
  for index in start..<end {
    let value = channel_of(keys[index], channel)
    if value < low {
      low = value
    }
    if value > high {
      high = value
    }
  }
  high - low
}

///|
/// Sort part of an array by one channel, by copying it out and back: the sort
/// functions want a whole array.
fn sort_slice(
  keys : Array[Int32],
  start : Int32,
  end : Int32,
  channel : Int32,
) -> Unit {
  let slice : Array[Int32] = []
  for index in start..<end {
    slice.push(keys[index])
  }
  slice.sort_by(fn(a, b) { channel_of(a, channel) - channel_of(b, channel) })
  for index in 0..<slice.length() {
    keys[start + index] = slice[index]
  }
}

///|
/// LZW, as GIF speaks it: a dictionary of strings, codes of a width that grows as
/// it fills, and a clear code when it is full.
fn compress(indices : Array[Int32], minimum : Int32) -> Array[Bytes] {
  let clear = 1 << minimum
  let end = clear + 1
  let writer = BitWriter::new()
  let keys : FixedArray[Int32] = FixedArray::make(8192, -1)
  let values : FixedArray[Int32] = FixedArray::make(8192, 0)
  let mut width = minimum + 1
  let mut next = end + 1
  writer.write(clear, width)
  if indices.is_empty() {
    writer.write(end, width)
    return writer.to_chunks()
  }
  let mut prefix = indices[0]
  for position in 1..<indices.length() {
    let suffix = indices[position]
    let key = prefix * 256 + suffix
    let slot = find_slot(keys, key)
    if keys[slot] == key {
      prefix = values[slot]
    } else {
      writer.write(prefix, width)
      if next < 4096 {
        keys[slot] = key
        values[slot] = next
        next = next + 1
        if next > 1 << width && width < 12 {
          width = width + 1
        }
      } else {
        writer.write(clear, width)
        for index in 0..<8192 {
          keys[index] = -1
        }
        width = minimum + 1
        next = end + 1
      }
      prefix = suffix
    }
  }
  writer.write(prefix, width)
  writer.write(end, width)
  writer.to_chunks()
}

///|
fn find_slot(keys : FixedArray[Int32], key : Int32) -> Int32 {
  let mut slot = (key * 40_503) & 8191
  while keys[slot] != -1 && keys[slot] != key {
    slot = (slot + 1) & 8191
  }
  slot
}

///|
/// Codes packed least significant bit first, cut into the sub-blocks a GIF uses.
priv struct BitWriter {
  buffer : @buffer.Buffer
  mut bits : Int32
  mut count : Int32
}

///|
fn BitWriter::new() -> BitWriter {
  { buffer: @buffer.Buffer::Buffer(), bits: 0, count: 0, }
}

///|
fn BitWriter::write(self : BitWriter, value : Int32, width : Int32) -> Unit {
  self.bits = self.bits | (value << self.count)
  self.count = self.count + width
  while self.count >= 8 {
    self.buffer.write_byte((self.bits & 0xFF).to_byte())
    self.bits = self.bits >> 8
    self.count = self.count - 8
  }
}

///|
fn BitWriter::to_chunks(self : BitWriter) -> Array[Bytes] {
  if self.count > 0 {
    self.buffer.write_byte((self.bits & 0xFF).to_byte())
    self.bits = 0
    self.count = 0
  }
  let data = self.buffer.to_bytes()
  let chunks : Array[Bytes] = []
  let mut offset = 0
  while offset < data.length() {
    let take = if offset + 255 > data.length() {
      data.length() - offset
    } else {
      255
    }
    chunks.push(data.clamped_view(start=offset, end=offset + take).to_owned())
    offset = offset + take
  }
  chunks
}
