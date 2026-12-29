// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The same pair, modulo 65536, for words that use the whole range.
fn wenc16(a : Int32, b : Int32) -> (Int32, Int32) {
  let offset = (a + 32768) & 0xFFFF
  let mean = (offset + b) >> 1
  let difference = offset - b
  let placed = if difference < 0 { (mean + 32768) & 0xFFFF } else { mean }
  (placed, difference & 0xFFFF)
}

///|
/// The pair `wenc16` came from.
fn wdec16(low : Int32, high : Int32) -> (Int32, Int32) {
  let base = (low - (high >> 1)) & 0xFFFF
  ((high + base - 32768) & 0xFFFF, base)
}

///|
/// The wavelet over one channel plane, one level of detail at a time.
///
/// Each pass halves the step: pairs that are one apart become means and
/// differences, then pairs of means two apart, and so on until the plane is one
/// value. The three neighbours of every fourth value are the detail of that
/// level, and they are what compresses.
fn wavelet_encode(
  data : FixedArray[UInt32],
  origin : Int32,
  nx : Int32,
  ox : Int32,
  ny : Int32,
  oy : Int32,
  ceiling : Int32,
) -> Unit {
  let narrow = ceiling < 16384
  let smallest = if nx < ny { nx } else { ny }
  let mut p = 1
  let mut p2 = 2
  while p2 <= smallest {
    let ox1 = ox * p
    let ox2 = ox * p2
    let oy1 = oy * p
    let oy2 = oy * p2
    let last_row = oy * (ny - p2)
    let last_column = ox * (nx - p2)
    let mut py = 0
    while py <= last_row {
      let mut px = py
      while px <= py + last_column {
        let p01 = px + ox1
        let p10 = px + oy1
        let p11 = p10 + ox1
        let top = data[origin + px]
        let top_right = data[origin + p01]
        let bottom = data[origin + p10]
        let bottom_right = data[origin + p11]
        if narrow {
          let (low, high) = wenc14(signed_word(top), signed_word(top_right))
          let (low2, high2) = wenc14(
            signed_word(bottom),
            signed_word(bottom_right),
          )
          let (left, right) = wenc14(low, low2)
          let (left2, right2) = wenc14(high, high2)
          data[origin + px] = word_of(left)
          data[origin + p10] = word_of(right)
          data[origin + p01] = word_of(left2)
          data[origin + p11] = word_of(right2)
        } else {
          let (low, high) = wenc16(
            top.reinterpret_as_int(),
            top_right.reinterpret_as_int(),
          )
          let (low2, high2) = wenc16(
            bottom.reinterpret_as_int(),
            bottom_right.reinterpret_as_int(),
          )
          let (left, right) = wenc16(low, low2)
          let (left2, right2) = wenc16(high, high2)
          data[origin + px] = word_of(left)
          data[origin + p10] = word_of(right)
          data[origin + p01] = word_of(left2)
          data[origin + p11] = word_of(right2)
        }
        px = px + ox2
      }
      if (nx & p) != 0 {
        let p10 = px + oy1
        let top = data[origin + px]
        let bottom = data[origin + p10]
        let (low, high) = if narrow {
          wenc14(signed_word(top), signed_word(bottom))
        } else {
          wenc16(top.reinterpret_as_int(), bottom.reinterpret_as_int())
        }
        data[origin + px] = word_of(low)
        data[origin + p10] = word_of(high)
      }
      py = py + oy2
    }
    if (ny & p) != 0 {
      let mut px = py
      while px <= py + last_column {
        let p01 = px + ox1
        let left = data[origin + px]
        let right = data[origin + p01]
        let (low, high) = if narrow {
          wenc14(signed_word(left), signed_word(right))
        } else {
          wenc16(left.reinterpret_as_int(), right.reinterpret_as_int())
        }
        data[origin + px] = word_of(low)
        data[origin + p01] = word_of(high)
        px = px + ox2
      }
    }
    p = p2
    p2 = p2 * 2
  }
}

///|
/// The plane the wavelet was applied to, read back.
///
/// The levels are undone from the coarsest, which is the order they were applied
/// in reversed: a mean of means is only a mean once the levels below it are back.
fn wavelet_decode(
  data : FixedArray[UInt32],
  origin : Int32,
  nx : Int32,
  ox : Int32,
  ny : Int32,
  oy : Int32,
  ceiling : Int32,
) -> Unit {
  let narrow = ceiling < 16384
  let smallest = if nx < ny { nx } else { ny }
  let mut p = 1
  while p <= smallest {
    p = p << 1
  }
  p = p >> 1
  let mut p2 = p
  p = p >> 1
  while p >= 1 {
    let ox1 = ox * p
    let ox2 = ox * p2
    let oy1 = oy * p
    let oy2 = oy * p2
    let last_row = oy * (ny - p2)
    let last_column = ox * (nx - p2)
    let mut py = 0
    while py <= last_row {
      let mut px = py
      while px <= py + last_column {
        let p01 = px + ox1
        let p10 = px + oy1
        let p11 = p10 + ox1
        if narrow {
          let (low, low2) = wdec14(
            signed_word(data[origin + px]),
            signed_word(data[origin + p10]),
          )
          let (high, high2) = wdec14(
            signed_word(data[origin + p01]),
            signed_word(data[origin + p11]),
          )
          let (a, c) = wdec14(low, high)
          let (b, d) = wdec14(low2, high2)
          data[origin + px] = word_of(a)
          data[origin + p01] = word_of(c)
          data[origin + p10] = word_of(b)
          data[origin + p11] = word_of(d)
        } else {
          let (low, low2) = wdec16(
            data[origin + px].reinterpret_as_int(),
            data[origin + p10].reinterpret_as_int(),
          )
          let (high, high2) = wdec16(
            data[origin + p01].reinterpret_as_int(),
            data[origin + p11].reinterpret_as_int(),
          )
          let (a, c) = wdec16(low, high)
          let (b, d) = wdec16(low2, high2)
          data[origin + px] = word_of(a)
          data[origin + p01] = word_of(c)
          data[origin + p10] = word_of(b)
          data[origin + p11] = word_of(d)
        }
        px = px + ox2
      }
      if (nx & p) != 0 {
        let p10 = px + oy1
        let (low, high) = if narrow {
          wdec14(
            signed_word(data[origin + px]),
            signed_word(data[origin + p10]),
          )
        } else {
          wdec16(
            data[origin + px].reinterpret_as_int(),
            data[origin + p10].reinterpret_as_int(),
          )
        }
        data[origin + px] = word_of(low)
        data[origin + p10] = word_of(high)
      }
      py = py + oy2
    }
    if (ny & p) != 0 {
      let mut px = py
      while px <= py + last_column {
        let p01 = px + ox1
        let (low, high) = if narrow {
          wdec14(
            signed_word(data[origin + px]),
            signed_word(data[origin + p01]),
          )
        } else {
          wdec16(
            data[origin + px].reinterpret_as_int(),
            data[origin + p01].reinterpret_as_int(),
          )
        }
        data[origin + px] = word_of(low)
        data[origin + p01] = word_of(high)
        px = px + ox2
      }
    }
    p2 = p
    p = p >> 1
  }
}
