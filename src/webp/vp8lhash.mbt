// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// One image's op list, trees and symbols, written into the stream.
fn write_image(
  writer : BitWriter,
  pixels : FixedArray[UInt32],
  width : Int32,
) -> Unit {
  let ops = ops_of(pixels)
  let green_frequencies : FixedArray[Int32] = FixedArray::make(256 + 24, 0)
  let red_frequencies : FixedArray[Int32] = FixedArray::make(256, 0)
  let blue_frequencies : FixedArray[Int32] = FixedArray::make(256, 0)
  let alpha_frequencies : FixedArray[Int32] = FixedArray::make(256, 0)
  let distance_frequencies : FixedArray[Int32] = FixedArray::make(40, 0)
  for op in ops {
    match op {
      Literal(pixel) => {
        let green = ((pixel >> 8) & 0xFFU).reinterpret_as_int()
        green_frequencies[green] = green_frequencies[green] + 1
        let red = ((pixel >> 16) & 0xFFU).reinterpret_as_int()
        red_frequencies[red] = red_frequencies[red] + 1
        let blue = (pixel & 0xFFU).reinterpret_as_int()
        blue_frequencies[blue] = blue_frequencies[blue] + 1
        let alpha = ((pixel >> 24) & 0xFFU).reinterpret_as_int()
        alpha_frequencies[alpha] = alpha_frequencies[alpha] + 1
      }
      Copy(length, gap) => {
        let (length_code, _, _) = code_for(length)
        green_frequencies[256 + length_code] = green_frequencies[256 +
          length_code] +
          1
        let (distance_symbol, _, _) = code_for(distance_code(gap, width))
        distance_frequencies[distance_symbol] = distance_frequencies[distance_symbol] +
          1
      }
    }
  }
  let green = PrefixCode::from_lengths(
    code_lengths(green_frequencies, 280, 15),
    280,
  )
  let red = PrefixCode::from_lengths(
    code_lengths(red_frequencies, 256, 15),
    256,
  )
  let blue = PrefixCode::from_lengths(
    code_lengths(blue_frequencies, 256, 15),
    256,
  )
  let alpha = PrefixCode::from_lengths(
    code_lengths(alpha_frequencies, 256, 15),
    256,
  )
  let distance = PrefixCode::from_lengths(
    code_lengths(distance_frequencies, 40, 15),
    40,
  )
  write_code(writer, green)
  write_code(writer, red)
  write_code(writer, blue)
  write_code(writer, alpha)
  write_code(writer, distance)
  for op in ops {
    match op {
      Literal(pixel) => {
        green.emit(writer, ((pixel >> 8) & 0xFFU).reinterpret_as_int())
        red.emit(writer, ((pixel >> 16) & 0xFFU).reinterpret_as_int())
        blue.emit(writer, (pixel & 0xFFU).reinterpret_as_int())
        alpha.emit(writer, ((pixel >> 24) & 0xFFU).reinterpret_as_int())
      }
      Copy(length, gap) => {
        let (length_code, length_extra, length_bits) = code_for(length)
        green.emit(writer, 256 + length_code)
        writer.put(length_extra, length_bits)
        let (distance_symbol, distance_extra, distance_bits) = code_for(
          distance_code(gap, width),
        )
        distance.emit(writer, distance_symbol)
        writer.put(distance_extra, distance_bits)
      }
    }
  }
}
