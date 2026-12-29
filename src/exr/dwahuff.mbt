// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The inverse of the eight-by-eight cosine transform, in place, with the last
/// `zeroed` rows known to be nought and left unvisited.
fn dwa_inverse(data : FixedArray[Float], zeroed : Int32) -> Unit {
  let alpha : FixedArray[Float] = FixedArray::make(4, 0.0F)
  let beta : FixedArray[Float] = FixedArray::make(4, 0.0F)
  let theta : FixedArray[Float] = FixedArray::make(4, 0.0F)
  let gamma : FixedArray[Float] = FixedArray::make(4, 0.0F)
  let mut row = 0
  while row < 8 - zeroed {
    let base = row * 8
    alpha[0] = DWA_C * data[base + 2]
    alpha[1] = DWA_F * data[base + 2]
    alpha[2] = DWA_C * data[base + 6]
    alpha[3] = DWA_F * data[base + 6]
    beta[0] = DWA_B * data[base + 1] +
      DWA_D * data[base + 3] +
      DWA_E * data[base + 5] +
      DWA_G * data[base + 7]
    beta[1] = DWA_D * data[base + 1] -
      DWA_G * data[base + 3] -
      DWA_B * data[base + 5] -
      DWA_E * data[base + 7]
    beta[2] = DWA_E * data[base + 1] -
      DWA_B * data[base + 3] +
      DWA_G * data[base + 5] +
      DWA_D * data[base + 7]
    beta[3] = DWA_G * data[base + 1] -
      DWA_E * data[base + 3] +
      DWA_D * data[base + 5] -
      DWA_B * data[base + 7]
    theta[0] = DWA_A * (data[base] + data[base + 4])
    theta[3] = DWA_A * (data[base] - data[base + 4])
    theta[1] = alpha[0] + alpha[3]
    theta[2] = alpha[1] - alpha[2]
    gamma[0] = theta[0] + theta[1]
    gamma[1] = theta[3] + theta[2]
    gamma[2] = theta[3] - theta[2]
    gamma[3] = theta[0] - theta[1]
    data[base] = gamma[0] + beta[0]
    data[base + 1] = gamma[1] + beta[1]
    data[base + 2] = gamma[2] + beta[2]
    data[base + 3] = gamma[3] + beta[3]
    data[base + 4] = gamma[3] - beta[3]
    data[base + 5] = gamma[2] - beta[2]
    data[base + 6] = gamma[1] - beta[1]
    data[base + 7] = gamma[0] - beta[0]
    row = row + 1
  }
  for column in 0..<8 {
    alpha[0] = DWA_C * data[16 + column]
    alpha[1] = DWA_F * data[16 + column]
    alpha[2] = DWA_C * data[48 + column]
    alpha[3] = DWA_F * data[48 + column]
    beta[0] = DWA_B * data[8 + column] +
      DWA_D * data[24 + column] +
      DWA_E * data[40 + column] +
      DWA_G * data[56 + column]
    beta[1] = DWA_D * data[8 + column] -
      DWA_G * data[24 + column] -
      DWA_B * data[40 + column] -
      DWA_E * data[56 + column]
    beta[2] = DWA_E * data[8 + column] -
      DWA_B * data[24 + column] +
      DWA_G * data[40 + column] +
      DWA_D * data[56 + column]
    beta[3] = DWA_G * data[8 + column] -
      DWA_E * data[24 + column] +
      DWA_D * data[40 + column] -
      DWA_B * data[56 + column]
    theta[0] = DWA_A * (data[column] + data[32 + column])
    theta[3] = DWA_A * (data[column] - data[32 + column])
    theta[1] = alpha[0] + alpha[3]
    theta[2] = alpha[1] - alpha[2]
    gamma[0] = theta[0] + theta[1]
    gamma[1] = theta[3] + theta[2]
    gamma[2] = theta[3] - theta[2]
    gamma[3] = theta[0] - theta[1]
    data[column] = gamma[0] + beta[0]
    data[8 + column] = gamma[1] + beta[1]
    data[16 + column] = gamma[2] + beta[2]
    data[24 + column] = gamma[3] + beta[3]
    data[32 + column] = gamma[3] - beta[3]
    data[40 + column] = gamma[2] - beta[2]
    data[48 + column] = gamma[1] - beta[1]
    data[56 + column] = gamma[0] - beta[0]
  }
}

///|
/// One coefficient of a colour triplet back to red, green and blue.
///
/// The forward transform took the luminance and the two differences from it with
/// the coefficients of the same standard; this puts them back. Red and blue keep
/// the luminance and add one difference each, and green loses a little of both,
/// which is what makes the three sum back to what they were.
fn dwa_undo_colour(
  red : FixedArray[Float],
  green : FixedArray[Float],
  blue : FixedArray[Float],
  at : Int32,
) -> Unit {
  let luminance = red[at]
  // The two differences travel in the slots of the green and the blue channel,
  // not in the order a reader expects: the first is the difference of blue from
  // the luminance, the second of red.
  let blue_away = green[at]
  let red_away = blue[at]
  red[at] = luminance + 1.5747F * red_away
  green[at] = luminance - 0.1873F * blue_away - 0.4682F * red_away
  blue[at] = luminance + 1.8556F * blue_away
}

///|
/// A decoded plane of a channel written into the chunk's scanlines.
fn dwa_write_plane(
  out : FixedArray[Byte],
  plane : FixedArray[Int32],
  channel : DwaChannel,
  width : Int32,
  lines : Int32,
  row_size : Int32,
) -> Unit {
  for line in 0..<lines {
    for x in 0..<width {
      let at = line * row_size + channel.base + x * channel.sample
      let bits = plane[line * width + x]
      if channel.sample == 2 {
        out[at] = (bits & 0xFF).to_byte()
        out[at + 1] = ((bits >> 8) & 0xFF).to_byte()
      } else {
        // A float channel goes through the transform as halves, so what comes
        // back is a half converted up rather than the float that went in.
        let value = @raster.half_to_float(bits)
        let word = value.reinterpret_as_uint().reinterpret_as_int()
        out[at] = (word & 0xFF).to_byte()
        out[at + 1] = ((word >> 8) & 0xFF).to_byte()
        out[at + 2] = ((word >> 16) & 0xFF).to_byte()
        out[at + 3] = ((word >> 24) & 0xFF).to_byte()
      }
    }
  }
}
