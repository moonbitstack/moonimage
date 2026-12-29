// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// One block of BC6H as forty-eight half-precision samples, red first.
///
/// The samples are the bit patterns of the halves rather than the numbers they
/// stand for, because that is what the format stores and what two decoders can
/// agree on without either of them rounding.
fn decode_bc6h(
  bytes : BytesView,
  at : Int32,
  signed : Bool,
) -> FixedArray[Int32] {
  let halves : FixedArray[Int32] = FixedArray::make(48, 0)
  let bits = Bits::at(bytes, at)
  let red : FixedArray[Int32] = FixedArray::make(4, 0)
  let green : FixedArray[Int32] = FixedArray::make(4, 0)
  let blue : FixedArray[Int32] = FixedArray::make(4, 0)
  let mut mode = bits.read(2)
  if mode > 1 {
    // Five bits of mode, read as two and then three: the first two are what say
    // whether there are three more.
    mode = mode | (bits.read(3) << 2)
  }
  let mut shape = 0
  // The index into the tables, which is not the mode number: the modes are
  // numbered by their bits and the tables by their order.
  let mut which = -1
  match mode {
    0 => {
      green[2] = green[2] | (bits.read(1) << 4)
      blue[2] = blue[2] | (bits.read(1) << 4)
      blue[3] = blue[3] | (bits.read(1) << 4)
      red[0] = red[0] | bits.read(10)
      green[0] = green[0] | bits.read(10)
      blue[0] = blue[0] | bits.read(10)
      red[1] = red[1] | bits.read(5)
      green[3] = green[3] | (bits.read(1) << 4)
      green[2] = green[2] | bits.read(4)
      green[1] = green[1] | bits.read(5)
      blue[3] = blue[3] | bits.read(1)
      green[3] = green[3] | bits.read(4)
      blue[1] = blue[1] | bits.read(5)
      blue[3] = blue[3] | (bits.read(1) << 1)
      blue[2] = blue[2] | bits.read(4)
      red[2] = red[2] | bits.read(5)
      blue[3] = blue[3] | (bits.read(1) << 2)
      red[3] = red[3] | bits.read(5)
      blue[3] = blue[3] | (bits.read(1) << 3)
      shape = bits.read(5)
      which = 0
    }
    1 => {
      green[2] = green[2] | (bits.read(1) << 5)
      green[3] = green[3] | (bits.read(1) << 4)
      green[3] = green[3] | (bits.read(1) << 5)
      red[0] = red[0] | bits.read(7)
      blue[3] = blue[3] | bits.read(1)
      blue[3] = blue[3] | (bits.read(1) << 1)
      blue[2] = blue[2] | (bits.read(1) << 4)
      green[0] = green[0] | bits.read(7)
      blue[2] = blue[2] | (bits.read(1) << 5)
      blue[3] = blue[3] | (bits.read(1) << 2)
      green[2] = green[2] | (bits.read(1) << 4)
      blue[0] = blue[0] | bits.read(7)
      blue[3] = blue[3] | (bits.read(1) << 3)
      blue[3] = blue[3] | (bits.read(1) << 5)
      blue[3] = blue[3] | (bits.read(1) << 4)
      red[1] = red[1] | bits.read(6)
      green[2] = green[2] | bits.read(4)
      green[1] = green[1] | bits.read(6)
      green[3] = green[3] | bits.read(4)
      blue[1] = blue[1] | bits.read(6)
      blue[2] = blue[2] | bits.read(4)
      red[2] = red[2] | bits.read(6)
      red[3] = red[3] | bits.read(6)
      shape = bits.read(5)
      which = 1
    }
    2 => {
      red[0] = red[0] | bits.read(10)
      green[0] = green[0] | bits.read(10)
      blue[0] = blue[0] | bits.read(10)
      red[1] = red[1] | bits.read(5)
      red[0] = red[0] | (bits.read(1) << 10)
      green[2] = green[2] | bits.read(4)
      green[1] = green[1] | bits.read(4)
      green[0] = green[0] | (bits.read(1) << 10)
      blue[3] = blue[3] | bits.read(1)
      green[3] = green[3] | bits.read(4)
      blue[1] = blue[1] | bits.read(4)
      blue[0] = blue[0] | (bits.read(1) << 10)
      blue[3] = blue[3] | (bits.read(1) << 1)
      blue[2] = blue[2] | bits.read(4)
      red[2] = red[2] | bits.read(5)
      blue[3] = blue[3] | (bits.read(1) << 2)
      red[3] = red[3] | bits.read(5)
      blue[3] = blue[3] | (bits.read(1) << 3)
      shape = bits.read(5)
      which = 2
    }
    6 => {
      red[0] = red[0] | bits.read(10)
      green[0] = green[0] | bits.read(10)
      blue[0] = blue[0] | bits.read(10)
      red[1] = red[1] | bits.read(4)
      red[0] = red[0] | (bits.read(1) << 10)
      green[3] = green[3] | (bits.read(1) << 4)
      green[2] = green[2] | bits.read(4)
      green[1] = green[1] | bits.read(5)
      green[0] = green[0] | (bits.read(1) << 10)
      green[3] = green[3] | bits.read(4)
      blue[1] = blue[1] | bits.read(4)
      blue[0] = blue[0] | (bits.read(1) << 10)
      blue[3] = blue[3] | (bits.read(1) << 1)
      blue[2] = blue[2] | bits.read(4)
      red[2] = red[2] | bits.read(4)
      blue[3] = blue[3] | bits.read(1)
      blue[3] = blue[3] | (bits.read(1) << 2)
      red[3] = red[3] | bits.read(4)
      green[2] = green[2] | (bits.read(1) << 4)
      blue[3] = blue[3] | (bits.read(1) << 3)
      shape = bits.read(5)
      which = 3
    }
    10 => {
      red[0] = red[0] | bits.read(10)
      green[0] = green[0] | bits.read(10)
      blue[0] = blue[0] | bits.read(10)
      red[1] = red[1] | bits.read(4)
      red[0] = red[0] | (bits.read(1) << 10)
      blue[2] = blue[2] | (bits.read(1) << 4)
      green[2] = green[2] | bits.read(4)
      green[1] = green[1] | bits.read(4)
      green[0] = green[0] | (bits.read(1) << 10)
      blue[3] = blue[3] | bits.read(1)
      green[3] = green[3] | bits.read(4)
      blue[1] = blue[1] | bits.read(5)
      blue[0] = blue[0] | (bits.read(1) << 10)
      blue[2] = blue[2] | bits.read(4)
      red[2] = red[2] | bits.read(4)
      blue[3] = blue[3] | (bits.read(1) << 1)
      blue[3] = blue[3] | (bits.read(1) << 2)
      red[3] = red[3] | bits.read(4)
      blue[3] = blue[3] | (bits.read(1) << 4)
      blue[3] = blue[3] | (bits.read(1) << 3)
      shape = bits.read(5)
      which = 4
    }
    14 => {
      red[0] = red[0] | bits.read(9)
      blue[2] = blue[2] | (bits.read(1) << 4)
      green[0] = green[0] | bits.read(9)
      green[2] = green[2] | (bits.read(1) << 4)
      blue[0] = blue[0] | bits.read(9)
      blue[3] = blue[3] | (bits.read(1) << 4)
      red[1] = red[1] | bits.read(5)
      green[3] = green[3] | (bits.read(1) << 4)
      green[2] = green[2] | bits.read(4)
      green[1] = green[1] | bits.read(5)
      blue[3] = blue[3] | bits.read(1)
      green[3] = green[3] | bits.read(4)
      blue[1] = blue[1] | bits.read(5)
      blue[3] = blue[3] | (bits.read(1) << 1)
      blue[2] = blue[2] | bits.read(4)
      red[2] = red[2] | bits.read(5)
      blue[3] = blue[3] | (bits.read(1) << 2)
      red[3] = red[3] | bits.read(5)
      blue[3] = blue[3] | (bits.read(1) << 3)
      shape = bits.read(5)
      which = 5
    }
    18 => {
      red[0] = red[0] | bits.read(8)
      green[3] = green[3] | (bits.read(1) << 4)
      blue[2] = blue[2] | (bits.read(1) << 4)
      green[0] = green[0] | bits.read(8)
      blue[3] = blue[3] | (bits.read(1) << 2)
      green[2] = green[2] | (bits.read(1) << 4)
      blue[0] = blue[0] | bits.read(8)
      blue[3] = blue[3] | (bits.read(1) << 3)
      blue[3] = blue[3] | (bits.read(1) << 4)
      red[1] = red[1] | bits.read(6)
      green[2] = green[2] | bits.read(4)
      green[1] = green[1] | bits.read(5)
      blue[3] = blue[3] | bits.read(1)
      green[3] = green[3] | bits.read(4)
      blue[1] = blue[1] | bits.read(5)
      blue[3] = blue[3] | (bits.read(1) << 1)
      blue[2] = blue[2] | bits.read(4)
      red[2] = red[2] | bits.read(6)
      red[3] = red[3] | bits.read(6)
      shape = bits.read(5)
      which = 6
    }
    22 => {
      red[0] = red[0] | bits.read(8)
      blue[3] = blue[3] | bits.read(1)
      blue[2] = blue[2] | (bits.read(1) << 4)
      green[0] = green[0] | bits.read(8)
      green[2] = green[2] | (bits.read(1) << 5)
      green[2] = green[2] | (bits.read(1) << 4)
      blue[0] = blue[0] | bits.read(8)
      green[3] = green[3] | (bits.read(1) << 5)
      blue[3] = blue[3] | (bits.read(1) << 4)
      red[1] = red[1] | bits.read(5)
      green[3] = green[3] | (bits.read(1) << 4)
      green[2] = green[2] | bits.read(4)
      green[1] = green[1] | bits.read(6)
      green[3] = green[3] | bits.read(4)
      blue[1] = blue[1] | bits.read(5)
      blue[3] = blue[3] | (bits.read(1) << 1)
      blue[2] = blue[2] | bits.read(4)
      red[2] = red[2] | bits.read(5)
      blue[3] = blue[3] | (bits.read(1) << 2)
      red[3] = red[3] | bits.read(5)
      blue[3] = blue[3] | (bits.read(1) << 3)
      shape = bits.read(5)
      which = 7
    }
    26 => {
      red[0] = red[0] | bits.read(8)
      blue[3] = blue[3] | (bits.read(1) << 1)
      blue[2] = blue[2] | (bits.read(1) << 4)
      green[0] = green[0] | bits.read(8)
      blue[2] = blue[2] | (bits.read(1) << 5)
      green[2] = green[2] | (bits.read(1) << 4)
      blue[0] = blue[0] | bits.read(8)
      blue[3] = blue[3] | (bits.read(1) << 5)
      blue[3] = blue[3] | (bits.read(1) << 4)
      red[1] = red[1] | bits.read(5)
      green[3] = green[3] | (bits.read(1) << 4)
      green[2] = green[2] | bits.read(4)
      green[1] = green[1] | bits.read(5)
      blue[3] = blue[3] | bits.read(1)
      green[3] = green[3] | bits.read(4)
      blue[1] = blue[1] | bits.read(6)
      blue[2] = blue[2] | bits.read(4)
      red[2] = red[2] | bits.read(5)
      blue[3] = blue[3] | (bits.read(1) << 2)
      red[3] = red[3] | bits.read(5)
      blue[3] = blue[3] | (bits.read(1) << 3)
      shape = bits.read(5)
      which = 8
    }
    30 => {
      red[0] = red[0] | bits.read(6)
      green[3] = green[3] | (bits.read(1) << 4)
      blue[3] = blue[3] | bits.read(1)
      blue[3] = blue[3] | (bits.read(1) << 1)
      blue[2] = blue[2] | (bits.read(1) << 4)
      green[0] = green[0] | bits.read(6)
      green[2] = green[2] | (bits.read(1) << 5)
      blue[2] = blue[2] | (bits.read(1) << 5)
      blue[3] = blue[3] | (bits.read(1) << 2)
      green[2] = green[2] | (bits.read(1) << 4)
      blue[0] = blue[0] | bits.read(6)
      green[3] = green[3] | (bits.read(1) << 5)
      blue[3] = blue[3] | (bits.read(1) << 3)
      blue[3] = blue[3] | (bits.read(1) << 5)
      blue[3] = blue[3] | (bits.read(1) << 4)
      red[1] = red[1] | bits.read(6)
      green[2] = green[2] | bits.read(4)
      green[1] = green[1] | bits.read(6)
      green[3] = green[3] | bits.read(4)
      blue[1] = blue[1] | bits.read(6)
      blue[2] = blue[2] | bits.read(4)
      red[2] = red[2] | bits.read(6)
      red[3] = red[3] | bits.read(6)
      shape = bits.read(5)
      which = 9
    }
    3 => {
      red[0] = red[0] | bits.read(10)
      green[0] = green[0] | bits.read(10)
      blue[0] = blue[0] | bits.read(10)
      red[1] = red[1] | bits.read(10)
      green[1] = green[1] | bits.read(10)
      blue[1] = blue[1] | bits.read(10)
      which = 10
    }
    7 => {
      red[0] = red[0] | bits.read(10)
      green[0] = green[0] | bits.read(10)
      blue[0] = blue[0] | bits.read(10)
      red[1] = red[1] | bits.read(9)
      red[0] = red[0] | (bits.read(1) << 10)
      green[1] = green[1] | bits.read(9)
      green[0] = green[0] | (bits.read(1) << 10)
      blue[1] = blue[1] | bits.read(9)
      blue[0] = blue[0] | (bits.read(1) << 10)
      which = 11
    }
    11 => {
      red[0] = red[0] | bits.read(10)
      green[0] = green[0] | bits.read(10)
      blue[0] = blue[0] | bits.read(10)
      red[1] = red[1] | bits.read(8)
      red[0] = red[0] | (bits.read_reversed(2) << 10)
      green[1] = green[1] | bits.read(8)
      green[0] = green[0] | (bits.read_reversed(2) << 10)
      blue[1] = blue[1] | bits.read(8)
      blue[0] = blue[0] | (bits.read_reversed(2) << 10)
      which = 12
    }
    15 => {
      red[0] = red[0] | bits.read(10)
      green[0] = green[0] | bits.read(10)
      blue[0] = blue[0] | bits.read(10)
      red[1] = red[1] | bits.read(4)
      red[0] = red[0] | (bits.read_reversed(6) << 10)
      green[1] = green[1] | bits.read(4)
      green[0] = green[0] | (bits.read_reversed(6) << 10)
      blue[1] = blue[1] | bits.read(4)
      blue[0] = blue[0] | (bits.read_reversed(6) << 10)
      which = 13
    }
    _ => ()
  }
  if which < 0 {
    // A reserved mode is black, and this is what the hardware makes of one.
    return halves
  }
  // The last four modes are one region and name both of its endpoints whole; the
  // ten before them cut the square in two and store the second endpoint of each
  // as a difference from the first, one per channel.
  let pairs = if which >= 10 { 1 } else { 2 }
  let value_bits = bc6h_field(0, which)
  if signed {
    red[0] = extend_sign(red[0], value_bits)
    green[0] = extend_sign(green[0], value_bits)
    blue[0] = extend_sign(blue[0], value_bits)
  }
  let endpoints = pairs * 2
  if (which != 9 && which != 10) || signed {
    for i in 1..<endpoints {
      red[i] = extend_sign(red[i], bc6h_field(1, which))
      green[i] = extend_sign(green[i], bc6h_field(2, which))
      blue[i] = extend_sign(blue[i], bc6h_field(3, which))
    }
  }
  if which != 9 && which != 10 {
    for i in 1..<endpoints {
      red[i] = transform_inverse(red[i], red[0], value_bits, signed)
      green[i] = transform_inverse(green[i], green[0], value_bits, signed)
      blue[i] = transform_inverse(blue[i], blue[0], value_bits, signed)
    }
  }
  for i in 0..<endpoints {
    red[i] = unquantize(red[i], value_bits, signed)
    green[i] = unquantize(green[i], value_bits, signed)
    blue[i] = unquantize(blue[i], value_bits, signed)
  }
  let weights = if which >= 10 { weights_four } else { weights_three }
  for row in 0..<4 {
    for column in 0..<4 {
      let cell = if which >= 10 {
        if row == 0 && column == 0 {
          128
        } else {
          0
        }
      } else {
        bc6h_partitions[shape * 16 + row * 4 + column].to_int()
      }
      // Four bits an index in the modes that spend everything on one region,
      // three in the modes that cut the square in two; and the first pixel of a
      // region is written without the bit that would always be nought.
      let width = if (cell & 0x80) != 0 {
        if which >= 10 {
          3
        } else {
          2
        }
      } else if which >= 10 {
        4
      } else {
        3
      }
      let index = bits.read(width)
      let pair = cell & 0x01
      let at_pixel = (row * 4 + column) * 3
      halves[at_pixel] = finish_unquantize(
        interpolate(red[pair * 2], red[pair * 2 + 1], weights, index),
        signed,
      )
      halves[at_pixel + 1] = finish_unquantize(
        interpolate(green[pair * 2], green[pair * 2 + 1], weights, index),
        signed,
      )
      halves[at_pixel + 2] = finish_unquantize(
        interpolate(blue[pair * 2], blue[pair * 2 + 1], weights, index),
        signed,
      )
    }
  }
  halves
}
