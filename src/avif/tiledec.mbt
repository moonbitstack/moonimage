// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// One transform block of one plane: predict it, then add what the coefficients
/// say.
fn reconstruct_one(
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
) -> Unit {
  let plane = plane_of(t, plane_index)
  let tw = tw4 << 2
  let th = th4 << 2
  let bx4 = (px >> 2) + tw4
  let by4 = (py >> 2) + th4
  let have_top = py > 0
  let have_left = px > 0
  let have_topright = marked(bitmap, across, bx4, (py >> 2) - 1)
  let have_bottomleft = marked(bitmap, across, (px >> 2) - 1, by4)
  let above = above_of(t, t.bx)
  let sm = if plane_index == 0 {
    (if smooth_mode(above, (px >> 2) & 31) { 512 } else { 0 }) |
    (if smooth_mode(t.left, (py >> 2) & 31) { 512 } else { 0 })
  } else {
    (if smooth_uv(above, (px >> t.fb.ss_hor) & 31) { 512 } else { 0 }) |
    (if smooth_uv(t.left, (py >> t.fb.ss_ver) & 31) { 512 } else { 0 })
  }
  let filter_flag = if t.seq.intra_edge_filter { 1024 } else { 0 }
  let (resolved, angle_out) = prepare_edges(
    plane,
    px,
    py,
    plane.width,
    plane.height,
    tw,
    th,
    mode,
    angle,
    have_top,
    have_left,
    have_topright,
    have_bottomleft,
    t.seq.intra_edge_filter,
    t.edges,
  )
  predict(
    t.block,
    tw,
    t.edges,
    edge_corner,
    tw,
    th,
    resolved,
    angle_out | sm | filter_flag,
  )
  if plane_index != 0 {

  }
  for yy in 0..<th {
    for xx in 0..<tw {
      plane.set(px + xx, py + yy, t.block[yy * tw + xx].to_int())
    }
  }
  let ctx_at = if plane_index == 0 {
    (t.bx + x_off) & 31
  } else {
    ((t.bx + x_off) & 31) >> t.fb.ss_hor
  }
  let ctx_at_l = if plane_index == 0 {
    (t.by + y_off) & 31
  } else {
    ((t.by + y_off) & 31) >> t.fb.ss_ver
  }
  let above_coef = if plane_index == 0 {
    above.lcoef
  } else if plane_index == 1 {
    above.ccoef0
  } else {
    above.ccoef1
  }
  let left_coef = if plane_index == 0 {
    t.left.lcoef
  } else if plane_index == 1 {
    t.left.ccoef0
  } else {
    t.left.ccoef1
  }
  let ctx_w = if plane_index == 0 { tw4 } else { tw4 }
  if t.skip {
    for i in 0..<ctx_w {
      above_coef[ctx_at + i] = 0x40
    }
    for i in 0..<th4 {
      left_coef[ctx_at_l + i] = 0x40
    }
  } else {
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
    for i in 0..<ctx_w {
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
  }
  mark(bitmap, across, px >> 2, py >> 2, tw4, th4)
}

///|
fn plane_of(t : Tile, index : Int32) -> Plane {
  if index == 0 {
    t.fb.y
  } else if index == 1 {
    t.fb.u
  } else {
    t.fb.v
  }
}

///|
fn smooth_mode(ctx : Ctx, at : Int32) -> Bool {
  if ctx.intra[at] == 0 {
    return false
  }
  let mode = ctx.mode[at]
  mode == 9 || mode == 10 || mode == 11
}

///|
fn smooth_uv(ctx : Ctx, at : Int32) -> Bool {
  let mode = ctx.uvmode[at]
  mode == 9 || mode == 10 || mode == 11
}

///|
/// The chroma of a block: predicted from luma, or from its own edges, then given
/// what its coefficients say.
fn reconstruct_chroma(t : Tile, bs : Int32, w4 : Int32, h4 : Int32) -> Unit {
  let ss_hor = t.fb.ss_hor
  let ss_ver = t.fb.ss_ver
  let cw4 = (w4 + ss_hor) >> ss_hor
  let ch4 = (h4 + ss_ver) >> ss_ver
  let cbw4 = (block_dimensions[bs * 4] + ss_hor) >> ss_hor
  let cbh4 = (block_dimensions[bs * 4 + 1] + ss_ver) >> ss_ver
  let uvtx = t.uvtx
  let tw4 = txfm_w[uvtx]
  let th4 = txfm_h[uvtx]
  let px0 = t.bx >> ss_hor << 2
  let py0 = t.by >> ss_ver << 2
  let uv_across = ((t.bw + ss_hor) >> ss_hor) + 1
  // The deblocking filter needs to know how large the chroma transforms are, to
  // tell a transform edge from a boundary inside one. Its map is one column per
  // chroma four-block — the width of the plane — while the coefficient contexts
  // need a spare entry past the last block, so the two use different strides.
  let uv_stride = (t.bw + ss_hor) >> ss_hor
  mark_value(
    t.uv_txw_map,
    uv_stride,
    t.bx >> ss_hor,
    t.by >> ss_ver,
    cw4,
    ch4,
    min_i32(2, txfm_lw[uvtx]),
  )
  mark_value(
    t.uv_txh_map,
    uv_stride,
    t.bx >> ss_hor,
    t.by >> ss_ver,
    cw4,
    ch4,
    min_i32(2, txfm_lh[uvtx]),
  )

  let cfl = t.uv_mode == 13
  if cfl {
    // The AC of the luma under the block, averaged down to the chroma grid.
    let luma_x = t.bx >> ss_hor << ss_hor << 2
    let luma_y = t.by >> ss_ver << ss_ver << 2
    let furthest_r = ((cw4 << ss_hor) + txfm_w[t.tx] - 1) /
      txfm_w[t.tx] *
      txfm_w[t.tx]
    let furthest_b = ((ch4 << ss_ver) + txfm_h[t.tx] - 1) /
      txfm_h[t.tx] *
      txfm_h[t.tx]
    let w_pad = cbw4 - (furthest_r >> ss_hor)
    let h_pad = cbh4 - (furthest_b >> ss_ver)
    cfl_ac(
      t.ac,
      t.fb.y,
      luma_x,
      luma_y,
      cbw4 << 2,
      cbh4 << 2,
      w_pad << 2,
      h_pad << 2,
      ss_hor,
      ss_ver,
    )
    for pl in 0..<2 {
      if t.cfl_alpha[pl] == 0 {
        continue
      }
      let plane = plane_of(t, pl + 1)
      let (resolved, _) = prepare_edges(
        plane,
        px0,
        py0,
        plane.width,
        plane.height,
        tw4 << 2,
        th4 << 2,
        0,
        0,
        py0 > 0,
        px0 > 0,
        false,
        false,
        false,
        t.edges,
      )
      let dc = cfl_dc(t.edges, edge_corner, cbw4 << 2, cbh4 << 2, resolved)
      cfl_predict(
        plane,
        px0,
        py0,
        cbw4 << 2,
        cbh4 << 2,
        dc,
        t.ac,
        t.cfl_alpha[pl],
      )
    }
  }

  for pl in 0..<2 {
    // A plane whose alpha came out zero was not predicted with the luma above:
    // the format predicts it from its own edges instead, as plain DC, and only
    // a plane that actually has an alpha skips the predictor here.
    let has_alpha = cfl && t.cfl_alpha[pl] != 0
    let mode = if cfl { 0 } else { t.uv_mode }
    let mut y = 0
    while y < ch4 {
      let mut x = 0
      while x < cw4 {
        let px = px0 + (x << 2)
        let py = py0 + (y << 2)
        reconstruct_one_chroma(
          t,
          pl,
          px,
          py,
          x << ss_hor,
          y << ss_ver,
          tw4,
          th4,
          uvtx,
          bs,
          uv_across,
          has_alpha,
          mode,
        )
        x = x + tw4
      }
      y = y + th4
    }
  }
}

///|
fn reconstruct_one_chroma(
  t : Tile,
  pl : Int32,
  px : Int32,
  py : Int32,
  x_off : Int32,
  y_off : Int32,
  tw4 : Int32,
  th4 : Int32,
  uvtx : Int32,
  bs : Int32,
  uv_across : Int32,
  skip_predict : Bool,
  mode : Int32,
) -> Unit {
  reconstruct_one_core(
    t,
    pl + 1,
    px,
    py,
    x_off,
    y_off,
    tw4,
    th4,
    mode,
    t.uv_angle,
    uvtx,
    bs,
    uv_across,
    t.decoded_uv,
    skip_predict,
  )
}
