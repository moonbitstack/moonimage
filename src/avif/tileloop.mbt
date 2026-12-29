// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// One transform block of a plane, optionally without the prediction: chroma
/// predicted from luma has already been written.
fn reconstruct_one_core(
  t : Tile,
  plane_index : Int32,
  px : Int32,
  py : Int32,
  x_off : Int32,
  y_off : Int32,
  tw4 : Int32,
  th4 : Int32,
  mode : Int32,
  angle : Int32,
  tx : Int32,
  bs : Int32,
  across : Int32,
  bitmap : FixedArray[Int32],
  skip_predict : Bool,
) -> Unit {
  if !skip_predict {
    reconstruct_one(
      t, plane_index, px, py, x_off, y_off, tw4, th4, mode, angle, tx, bs, across,
      bitmap,
    )
    return
  }
  // No prediction: only the coefficients, and the record that the samples are
  // now final.
  let plane = plane_of(t, plane_index)
  let above = above_of(t, t.bx)
  let above_coef = if plane_index == 1 { above.ccoef0 } else { above.ccoef1 }
  let left_coef = if plane_index == 1 { t.left.ccoef0 } else { t.left.ccoef1 }
  let ctx_at = ((t.bx + x_off) & 31) >> t.fb.ss_hor
  let ctx_at_l = ((t.by + y_off) & 31) >> t.fb.ss_ver
  if t.skip {
    for i in 0..<tw4 {
      above_coef[ctx_at + i] = 0x40
    }
    for i in 0..<th4 {
      left_coef[ctx_at_l + i] = 0x40
    }
    mark(bitmap, across, px >> 2, py >> 2, tw4, th4)
    return
  }
  let result = decode_coefs(
    t.msac,
    t.cdf,
    above_coef,
    ctx_at,
    left_coef,
    ctx_at_l,
    tx,
    bs,
    plane_index,
    true,
    t.y_mode,
    t.y_angle,
    t.uv_mode,
    t.frame.reduced_txtp_set,
    t.frame.all_lossless,
    clip_q(t.frame.yac),
    t.dq[plane_index * 2],
    t.dq[plane_index * 2 + 1],
    t.cf,
    t.levels,
    t.fb.ss_hor,
    t.fb.ss_ver,
    qm_offset(t.frame, plane_index, tx),
  )
  for i in 0..<tw4 {
    above_coef[ctx_at + i] = result.ctx
  }
  for i in 0..<th4 {
    left_coef[ctx_at_l + i] = result.ctx
  }
  if result.eob >= 0 {
    inv_txfm_add(
      plane.data,
      plane.at(px, py),
      plane.stride,
      t.cf,
      result.eob,
      tx,
      result.txtp,
    )
  }
  mark(bitmap, across, px >> 2, py >> 2, tw4, th4)
}

///|
/// The DC a chroma-from-luma prediction starts from, for the mode the edges
/// resolved to.
fn cfl_dc(
  edges : FixedArray[Byte],
  corner : Int32,
  w : Int32,
  h : Int32,
  mode : Int32,
) -> Int32 {
  if mode == 14 {
    return 128
  }
  if mode == 15 {
    let mut sum = w / 2
    for i in 0..<w {
      sum = sum + edges[corner + 1 + i].to_int()
    }
    return sum >> w.ctz()
  }
  if mode == 16 {
    let mut sum = h / 2
    for i in 0..<h {
      sum = sum + edges[corner - 1 - i].to_int()
    }
    return sum >> h.ctz()
  }
  dc_value(edges, corner, w, h)
}
