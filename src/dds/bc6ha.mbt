// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A field of `width` bits as a number that is allowed to be negative: two's
/// complement, done by shifting the sign bit to the top and letting the
/// arithmetic shift bring it back with its copies attached.
fn extend_sign(value : Int32, width : Int32) -> Int32 {
  value << (32 - width) >> (32 - width)
}

///|
/// An endpoint stored as a difference, put back into the magnitude's frame.
fn transform_inverse(
  value : Int32,
  base : Int32,
  width : Int32,
  signed : Bool,
) -> Int32 {
  let folded = (value + base) & ((1 << width) - 1)
  if signed {
    extend_sign(folded, width)
  } else {
    folded
  }
}

///|
/// A magnitude spread over the range a half can hold, which is what the samples
/// are before they are interpolated: nought stays nought, the largest stays the
/// largest, and everything between is scaled.
fn unquantize(value : Int32, width : Int32, signed : Bool) -> Int32 {
  if !signed {
    if width >= 15 {
      value
    } else if value == 0 {
      0
    } else if value == (1 << width) - 1 {
      0xFFFF
    } else {
      ((value << 16) + 0x8000) >> width
    }
  } else if width >= 16 {
    value
  } else {
    let negative = value < 0
    let magnitude = if negative { -value } else { value }
    let scaled = if magnitude == 0 {
      0
    } else if magnitude >= (1 << (width - 1)) - 1 {
      0x7FFF
    } else {
      ((magnitude << 15) + 0x4000) >> (width - 1)
    }
    if negative {
      -scaled
    } else {
      scaled
    }
  }
}

///|
/// An interpolated magnitude as the half-precision sample it is stored as.
fn finish_unquantize(value : Int32, signed : Bool) -> Int32 {
  if !signed {
    // Thirty-one sixty-fourths, which is how a magnitude becomes a half.
    (value * 31) >> 6
  } else {
    // A signed magnitude is scaled by thirty-one thirty-seconds, and the sign
    // goes back into the half's own sign bit rather than into the number.
    let scaled = if value < 0 {
      -((-value * 31) >> 5)
    } else {
      (value * 31) >> 5
    }
    if scaled < 0 {
      0x8000 | -scaled
    } else {
      scaled
    }
  }
}

///|
/// A pixel between the two endpoints of its pair, in the weights of a mode.
fn interpolate(
  low : Int32,
  high : Int32,
  weights : FixedArray[Int32],
  index : Int32,
) -> Int32 {
  (low * (64 - weights[index]) + high * weights[index] + 32) >> 6
}
