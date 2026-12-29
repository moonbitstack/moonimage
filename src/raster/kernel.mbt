// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Separable resampling filter kernels and weight computation.

///|
/// A sample held to 0–1: a filter with negative lobes can overshoot, and a
/// channel outside the range is not a colour.
fn clamp_unit(value : Double) -> Double {
  if value < 0.0 {
    0.0
  } else if value > 1.0 {
    1.0
  } else {
    value
  }
}

///|
/// The filter itself, in one dimension, centred on zero.
fn kernel(sampling : Sampling, x : Double) -> Double {
  match sampling {
    Bilinear => {
      let distance = if x < 0.0 { -x } else { x }
      if distance < 1.0 {
        1.0 - distance
      } else {
        0.0
      }
    }
    AreaBox => {
      let distance = if x < 0.0 { -x } else { x }
      if distance < 0.5 {
        1.0
      } else {
        0.0
      }
    }
    CatmullRom => catmull_rom(x)
    Mitchell => mitchell(x)
    Gaussian =>
      if x <= -1.5 || x >= 1.5 {
        0.0
      } else {
        @math.exp(-2.0 * x * x)
      }
    _ => lanczos(x)
  }
}

///|
/// The cubic with a = −0.5, in one dimension.
fn catmull_rom(x : Double) -> Double {
  let distance = if x < 0.0 { -x } else { x }
  if distance < 1.0 {
    1.5 * distance * distance * distance - 2.5 * distance * distance + 1.0
  } else if distance < 2.0 {
    -0.5 * distance * distance * distance +
    2.5 * distance * distance -
    4.0 * distance +
    2.0
  } else {
    0.0
  }
}

///|
/// Mitchell-Netravali balanced bicubic filter (`B = 1/3, C = 1/3`).
fn mitchell(x : Double) -> Double {
  let d = if x < 0.0 { -x } else { x }
  if d < 1.0 {
    ((7.0 * d - 12.0) * d * d + 5.333333333333333) / 6.0
  } else if d < 2.0 {
    ((-7.0 / 3.0 * d + 12.0) * d - 20.0) * d / 6.0 + 16.0 / 9.0
  } else {
    0.0
  }
}

///|
/// One tap, kept only if it falls on a sample.
fn push_weight(
  taps : Array[(Int32, Double)],
  index : Int32,
  weight : Double,
  source : Int32,
) -> Unit {
  if index >= 0 && index < source {
    taps.push((index, weight))
  }
}

///|
fn sum_weights(taps : Array[(Int32, Double)]) -> Double {
  let mut total = 0.0
  for tap in taps {
    total = total + tap.1
  }
  total
}

///|
/// The Lanczos window with a = 3, in one dimension.
fn lanczos(x : Double) -> Double {
  let distance = if x < 0.0 { -x } else { x }
  if distance < 1.0e-9 {
    1.0
  } else if distance >= 3.0 {
    0.0
  } else {
    let pi = 3.141592653589793
    let px = pi * distance
    3.0 * @math.sin(px) * @math.sin(px / 3.0) / (px * px)
  }
}
