// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// BC6H: sixteen bytes that are one four-by-four square of light.
//
// The format stores colour without an alpha channel and without a ceiling: a
// sample is a half float, or a float, and a sun is ten thousand times a wall.
// What it does not store is the exponent of every sample separately. The block
// picks a mode, and the mode says how many bits an endpoint has for its
// exponent-free magnitude and how many for the difference to the other endpoint
// — so a block of one colour spends everything on precision, and a block with a
// bright corner and a dark one spends it on range.
//
// Fourteen modes, each with its fields in its own order, which is why the mode
// switch below is long and dull: it is the format's own table transcribed, one
// read at a time. The reserved modes decode to black, which is what the hardware
// does with them.

///|
/// How many bits of an endpoint each mode gives: the magnitude first, then the
/// difference from it in each of the three channels.
let bc6h_bits : FixedArray[Int32] = [
  10, 7, 11, 11, 11, 9, 8, 8, 8, 6, 10, 11, 12, 16, 5, 6, 5, 4, 4, 5, 6, 5, 5, 6,
  10, 9, 8, 4, 5, 6, 4, 5, 4, 5, 5, 6, 5, 6, 10, 9, 8, 4, 5, 6, 4, 4, 5, 5, 5, 5,
  6, 6, 10, 9, 8, 4,
]

///|
/// How many bits row `row` — the magnitude at nought, the differences after —
/// gives an endpoint of mode `mode`.
fn bc6h_field(row : Int32, mode : Int32) -> Int32 {
  bc6h_bits[row * 14 + mode]
}
