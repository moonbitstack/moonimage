// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn ycbcr_to_rgb(y : Int32, cb : Int32, cr : Int32) -> (Int32, Int32, Int32) {
  let luma = y.to_double()
  let blue_difference = cb.to_double() - 128.0
  let red_difference = cr.to_double() - 128.0
  (
    clamp_component(luma + 1.402 * red_difference),
    clamp_component(
      luma - 0.344_136 * blue_difference - 0.714_136 * red_difference,
    ),
    clamp_component(luma + 1.772 * blue_difference),
  )
}

///|
fn clamp_component(value : Double) -> Int32 {
  if value <= 0.0 {
    0
  } else if value >= 255.0 {
    255
  } else {
    (value + 0.5).to_int()
  }
}

///|
fn clamp_byte(value : Double) -> Byte {
  if value <= 0.0 {
    b'\x00'
  } else if value >= 255.0 {
    b'\xff'
  } else {
    (value + 0.5).to_int().to_byte()
  }
}

///|
/// The inverse cosine transform, separable and in floating point.
fn inverse_dct(block : FixedArray[Double]) -> Unit {
  let temp : FixedArray[Double] = FixedArray::make(64, 0.0)
  for y in 0..<8 {
    for x in 0..<8 {
      let mut total = 0.0
      for u in 0..<8 {
        total = total + scale(u) * block[y * 8 + u] * cosine(x, u)
      }
      temp[y * 8 + x] = total * 0.5
    }
  }
  for x in 0..<8 {
    for y in 0..<8 {
      let mut total = 0.0
      for v in 0..<8 {
        total = total + scale(v) * temp[v * 8 + x] * cosine(y, v)
      }
      block[y * 8 + x] = total * 0.5
    }
  }
}

///|
fn scale(u : Int32) -> Double {
  if u == 0 {
    0.707_106_781_186_547_5
  } else {
    1.0
  }
}

///|
/// The transform's cosines, precomputed: a table of sixty-four doubles is cheaper
/// than a million calls to a trigonometric function.
let cosines : Array[Double] = precompute_cosines()

///|
fn precompute_cosines() -> Array[Double] {
  let values : Array[Double] = []
  for position in 0..<8 {
    for frequency in 0..<8 {
      let angle = (2.0 * position.to_double() + 1.0) *
        frequency.to_double() *
        3.141_592_653_589_793 /
        16.0
      values.push(@math.cos(angle))
    }
  }
  values
}

///|
fn cosine(position : Int32, frequency : Int32) -> Double {
  cosines[position * 8 + frequency]
}
