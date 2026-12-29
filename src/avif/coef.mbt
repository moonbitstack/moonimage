// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Coefficient decoding: which transform a block was coded with, how many of its
// coefficients are not zero, how large they are, and what they become after the
// quantiser is undone.
//
// The syntax is a token stream read in reverse scan order. The end of block is
// read first and says where to stop; the largest coefficient is then read at
// that position, and each position below it is read only if the one above it
// had a token. Two of those tokens are escapes — a base token of three means the
// magnitude is at least four and the "high token" follows, and a high token of
// fifteen means a Golomb code follows that — so a run of coefficients is a chain
// of small symbols and rare large ones.
//
// The context of each token is the sum of the levels of the coefficients above
// and to the left of it in the transform, which is why the levels are kept in an
// array of their own rather than derived from the coefficients: the sum includes
// how many of them were escapes, and that information is gone once a coefficient
// has been dequantised.

///|
/// What the decoder learned about one transform block.
pub(all) struct CoefResult {
  eob : Int32
  txtp : Int32
  ctx : Int32
}

///|
/// Which of the thirteen coefficient tables a set holds.
let coef_eob_bin_16 : Int32 = 0

///|
let coef_eob_bin_32 : Int32 = 1

///|
let coef_eob_bin_64 : Int32 = 2

///|
let coef_eob_bin_128 : Int32 = 3

///|
let coef_eob_bin_256 : Int32 = 4

///|
let coef_eob_bin_512 : Int32 = 5

///|
let coef_eob_bin_1024 : Int32 = 6

///|
let coef_eob_base_tok : Int32 = 7

///|
let coef_base_tok : Int32 = 8

///|
let coef_br_tok : Int32 = 9

///|
let coef_eob_hi_bit : Int32 = 10

///|
let coef_skip : Int32 = 11

///|
let coef_dc_sign : Int32 = 12

///|
/// The three ways a coefficient's neighbours are counted: along both axes,
/// along the row only, or down the column only.
let tx_class_2d : Int32 = 0

///|
let tx_class_h : Int32 = 1

///|
let tx_class_v : Int32 = 2

///|
/// Where the row of a CDF begins: `context` counts rows of `cdf_widths[element]`
/// entries from the element's own offset.
fn cdf_row(cdf : FixedArray[Int32], element : Int32, context : Int32) -> Int32 {
  let at = cdf_offsets[element] + context * cdf_widths[element]
  if at < 0 || at + cdf_widths[element] > cdf.length() {
    abort(
      "cdf row out of range: element \{element} context \{context} at \{at}",
    )
  }
  at
}

///|
/// A run of ones followed by a zero, then the bits below the leading one.
fn read_golomb(msac : Msac) -> Int32 {
  let mut len = 0
  let mut value = 1
  while msac.bool_equi() == 0 && len < 32 {
    len = len + 1
  }
  while len > 0 {
    len = len - 1
    value = (value << 1) + msac.bool_equi()
  }
  value - 1
}

///|
/// The context a coefficient block's neighbours put it in.
///
/// The reference reads the neighbour array a machine word at a time and folds
/// the bytes together; the fold is only a way of asking whether any of them is
/// not the "no coefficient" marker, so it is written out here as the question it
/// answers.
fn get_skip_ctx(
  tx : Int32,
  bs : Int32,
  a : FixedArray[Int32],
  a_at : Int32,
  l : FixedArray[Int32],
  l_at : Int32,
  chroma : Bool,
  ss_hor : Int32,
  ss_ver : Int32,
) -> Int32 {
  let lw = txfm_lw[tx]
  let lh = txfm_lh[tx]
  let bw_log = block_dimensions[bs * 4 + 2]
  let bh_log = block_dimensions[bs * 4 + 3]
  if chroma {
    let across = bw_log - (if bw_log != 0 && ss_hor != 0 { 1 } else { 0 })
    let down = bh_log - (if bh_log != 0 && ss_ver != 0 { 1 } else { 0 })
    let not_one_blk = across > lw || down > lh
    let ca = if any_not_empty(a, a_at, 1 << lw) { 1 } else { 0 }
    let cl = if any_not_empty(l, l_at, 1 << lh) { 1 } else { 0 }
    return 7 + (if not_one_blk { 3 } else { 0 }) + ca + cl
  }
  if bw_log == lw && bh_log == lh {
    return 0
  }
  let la = merged_level(a, a_at, 1 << lw)
  let ll = merged_level(l, l_at, 1 << lh)
  let row = if (la & 0x3F) > 4 { 4 } else { la & 0x3F }
  let column = if (ll & 0x3F) > 4 { 4 } else { ll & 0x3F }
  skip_ctx[row * 5 + column]
}

///|
fn any_not_empty(values : FixedArray[Int32], at : Int32, count : Int32) -> Bool {
  for i in 0..<count {
    if values[at + i] != 0x40 {
      return true
    }
  }
  false
}

///|
/// The bitwise or of a run of neighbour levels.
fn merged_level(values : FixedArray[Int32], at : Int32, count : Int32) -> Int32 {
  let mut merged = 0
  for i in 0..<count {
    merged = merged | values[at + i]
  }
  merged
}

///|
/// The context a coefficient's sign is read in: how many of the neighbours were
/// negative, down the column and along the row.
fn get_dc_sign_ctx(
  tx : Int32,
  a : FixedArray[Int32],
  a_at : Int32,
  l : FixedArray[Int32],
  l_at : Int32,
) -> Int32 {
  let w = txfm_w[tx]
  let h = txfm_h[tx]
  let mut total = 0
  for i in 0..<w {
    total = total + (a[a_at + i] >> 6)
  }
  for i in 0..<h {
    total = total + (l[l_at + i] >> 6)
  }
  let s = total - w - h
  (if s != 0 { 1 } else { 0 }) + (if s > 0 { 1 } else { 0 })
}

///|
/// The context and the magnitude hint of one coefficient, from the levels of the
/// coefficients above and to the left of it.
fn lo_ctx(
  levels : FixedArray[Int32],
  tx_class : Int32,
  x : Int32,
  y : Int32,
  stride : Int32,
  table : Int32,
) -> (Int32, Int32) {
  // `x` counts rows of the level array and `y` counts along them, the way the
  // reference lays the levels out; the two names are the coefficient's own
  // coordinates in the opposite order from the picture's.
  let mut mag = levels[x * stride + y + 1] + levels[(x + 1) * stride + y]
  let mut offset = 0
  if tx_class == tx_class_2d {
    mag = mag + levels[(x + 1) * stride + y + 1]
    let hint = mag
    mag = mag + levels[x * stride + y + 2] + levels[(x + 2) * stride + y]
    let row = if y > 4 { 4 } else { y }
    let column = if x > 4 { 4 } else { x }
    offset = lo_ctx_offsets[table * 25 + row * 5 + column]
    return (offset + (if mag > 512 { 4 } else { (mag + 64) >> 7 }), hint)
  }
  mag = mag + levels[x * stride + y + 2]
  let hint = mag
  mag = mag + levels[x * stride + y + 3] + levels[x * stride + y + 4]
  offset = 26 + (if y > 1 { 10 } else { y * 5 })
  (offset + (if mag > 512 { 4 } else { (mag + 64) >> 7 }), hint)
}
