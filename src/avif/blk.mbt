// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Decode one block: its syntax, its samples, and its neighbours' record of it.
fn decode_b(t : Tile, bs : Int32, bp : Int32) -> Unit raise @raster.Refused {
  ignore(bp)
  let bw4 = block_dimensions[bs * 4]
  let bh4 = block_dimensions[bs * 4 + 1]
  let w4 = min_i32(bw4, t.bw - t.bx)
  let h4 = min_i32(bh4, t.bh - t.by)
  let ss_hor = t.fb.ss_hor
  let ss_ver = t.fb.ss_ver
  let bx4 = t.bx & 31
  let by4 = t.by & 31
  let cbx4 = bx4 >> ss_hor
  let cby4 = by4 >> ss_ver
  let cbw4 = (bw4 + ss_hor) >> ss_hor
  let cbh4 = (bh4 + ss_ver) >> ss_ver
  let has_chroma = !t.fb.monochrome &&
    (bw4 > ss_hor || (t.bx & 1) != 0) &&
    (bh4 > ss_ver || (t.by & 1) != 0)

  // Whether the block has any coefficients.
  let sctx = above_of(t, t.bx).skip[bx4] + t.left.skip[by4]
  t.skip = bit_sym(t, CDF_M_SKIP, sctx) == 1

  // The strength index CDEF filters this part of the superblock with, read once
  // per sixty-four pixel square of it.
  if !t.skip {
    let index = if t.seq.sb128 {
      ((t.bx & 16) >> 4) + ((t.by & 16) >> 3)
    } else {
      0
    }
    if t.cdef_idx[index] == -1 {
      let value = t.msac.bools(t.frame.cdef_bits)
      t.cdef_idx[index] = value
      if bw4 > 16 {
        t.cdef_idx[index + 1] = value
      }
      if bh4 > 16 {
        t.cdef_idx[index + 2] = value
      }
      if bw4 == 32 && bh4 == 32 {
        t.cdef_idx[index + 3] = value
      }
    }
    let value = t.cdef_idx[index]
    mark_value(t.cdef_map, t.bw, t.bx, t.by, w4, h4, value)
    mark_value(t.skip_map, t.bw, t.bx, t.by, w4, h4, 0)
  }

  // A superblock may carry its own quantiser and filter levels, read once at its
  // first block and applied to everything in it.
  if ((t.bx | t.by) & (31 >> (if t.seq.sb128 { 0 } else { 1 }))) == 0 {
    let sb_size = if t.seq.sb128 { 1 } else { 3 }
    let have_delta = t.frame.delta_q_present && (bs != sb_size || !t.skip)
    if have_delta {
      let mut delta_q = sym(t, CDF_M_DELTA_Q, 0, 3)
      if delta_q == 3 {
        let n_bits = 1 + t.msac.bools(3)
        delta_q = t.msac.bools(n_bits) + 1 + (1 << n_bits)
      }
      if delta_q != 0 {
        if t.msac.bool_equi() == 1 {
          delta_q = -delta_q
        }
        delta_q = delta_q * (1 << t.frame.delta_q_res)
      }
      t.last_qidx = clip_q(t.last_qidx + delta_q)
      if t.last_qidx < 1 {
        t.last_qidx = 1
      }
      if t.frame.delta_lf_present {
        let count = if t.frame.delta_lf_multi {
          if t.fb.monochrome {
            2
          } else {
            4
          }
        } else {
          1
        }
        let offset = if t.frame.delta_lf_multi { 1 } else { 0 }
        for i in 0..<count {
          let mut delta = sym(t, CDF_M_DELTA_LF, i + offset, 3)
          if delta == 3 {
            let n_bits = 1 + t.msac.bools(3)
            delta = t.msac.bools(n_bits) + 1 + (1 << n_bits)
          }
          if delta != 0 {
            if t.msac.bool_equi() == 1 {
              delta = -delta
            }
            delta = delta * (1 << t.frame.delta_lf_res)
          }
          let mut value = t.last_delta_lf[i] + delta
          if value < -63 {
            value = -63
          } else if value > 63 {
            value = 63
          }
          t.last_delta_lf[i] = value
        }
      }
      if t.last_qidx != t.frame.yac {
        let dq = quantiser_at(t.seq, t.frame, t.last_qidx)
        for i in 0..<6 {
          t.dq[i] = dq[i]
        }
      } else {
        let dq = quantiser(t.seq, t.frame)
        for i in 0..<6 {
          t.dq[i] = dq[i]
        }
      }
    }
    // The filter levels of this superblock: the frame's, shifted by whatever
    // deltas the superblock carried.
    let multi = t.frame.delta_lf_multi
    t.lf[0] = filter_level(t.frame, t.frame.lf_y0, t.last_delta_lf[0])
    t.lf[1] = filter_level(
      t.frame,
      t.frame.lf_y1,
      t.last_delta_lf[if multi { 1 } else { 0 }],
    )
    t.lf[2] = filter_level(
      t.frame,
      t.frame.lf_u,
      t.last_delta_lf[if multi { 2 } else { 0 }],
    )
    t.lf[3] = filter_level(
      t.frame,
      t.frame.lf_v,
      t.last_delta_lf[if multi { 3 } else { 0 }],
    )
  }
  mark_value(t.lf_v_map, t.bw, t.bx, t.by, w4, h4, t.lf[0])
  mark_value(t.lf_h_map, t.bw, t.bx, t.by, w4, h4, t.lf[1])
  mark_value(t.lf_u_map, t.bw, t.bx, t.by, w4, h4, t.lf[2])
  mark_value(t.lf_w_map, t.bw, t.bx, t.by, w4, h4, t.lf[3])
  // The block's mode.
  let ymode_ctx = intra_mode_context[above_of(t, t.bx).mode[bx4]] * 5 +
    intra_mode_context[t.left.mode[by4]]
  t.y_mode = sym(t, CDF_KFYM, ymode_ctx, 12)
  t.y_angle = 0
  if block_dimensions[bs * 4 + 2] + block_dimensions[bs * 4 + 3] >= 2 &&
    t.y_mode >= 1 &&
    t.y_mode <= 8 {
    t.y_angle = sym(t, CDF_M_ANGLE_DELTA, t.y_mode - 1, 6) - 3
  }
  t.uv_mode = 0
  t.uv_angle = 0
  t.cfl_alpha[0] = 0
  t.cfl_alpha[1] = 0
  if has_chroma {
    let cfl_allowed = if t.frame.all_lossless {
      cbw4 == 1 && cbh4 == 1
    } else {
      ((cfl_allowed_mask >> bs) & 1) != 0
    }
    let cfl_bit = if cfl_allowed { 1 } else { 0 }
    t.uv_mode = sym(t, CDF_M_UV_MODE, cfl_bit * 13 + t.y_mode, 12 + cfl_bit)
    if t.uv_mode == 13 {
      let sign = sym(t, CDF_M_CFL_SIGN, 0, 7) + 1
      let sign_u = (sign * 0x56) >> 8
      let sign_v = sign - sign_u * 3
      if sign_u != 0 {
        let ctx = (if sign_u == 2 { 3 } else { 0 }) + sign_v
        let alpha = sym(t, CDF_M_CFL_ALPHA, ctx, 15) + 1
        t.cfl_alpha[0] = if sign_u == 1 { -alpha } else { alpha }
      }
      if sign_v != 0 {
        let ctx = (if sign_v == 2 { 3 } else { 0 }) + sign_u
        let alpha = sym(t, CDF_M_CFL_ALPHA, ctx, 15) + 1
        t.cfl_alpha[1] = if sign_v == 1 { -alpha } else { alpha }
      }
    } else if block_dimensions[bs * 4 + 2] + block_dimensions[bs * 4 + 3] >= 2 &&
      t.uv_mode >= 1 &&
      t.uv_mode <= 8 {
      t.uv_angle = sym(t, CDF_M_ANGLE_DELTA, t.uv_mode - 1, 6) - 3
    }
  }

  // A palette is a screen-content tool: the mode is refused by name rather than
  // decoded into a picture that would be missing its colours.
  t.pal_sz_y = 0
  t.pal_sz_uv = 0
  if t.frame.allow_screen_content && max_i32(bw4, bh4) <= 16 && bw4 + bh4 >= 4 {
    let sz_ctx = block_dimensions[bs * 4 + 2] + block_dimensions[bs * 4 + 3] - 2
    if t.y_mode == 0 {
      let pal_ctx = (if above_of(t, t.bx).pal_sz[bx4] > 0 { 1 } else { 0 }) +
        (if t.left.pal_sz[by4] > 0 { 1 } else { 0 })
      if bit_sym(t, CDF_M_PAL_Y, sz_ctx * 3 + pal_ctx) == 1 {
        raise @raster.Unsupported(at=0, got="a block with a luma palette")
      }
    }
    if has_chroma && t.uv_mode == 0 {
      if bit_sym(t, CDF_M_PAL_UV, 0) == 1 {
        raise @raster.Unsupported(at=0, got="a block with a chroma palette")
      }
    }
  }
  // Filter intra, which replaces the DC prediction on a small block.
  if t.y_mode == 0 &&
    max_i32(block_dimensions[bs * 4 + 2], block_dimensions[bs * 4 + 3]) <= 3 &&
    t.seq.filter_intra {
    if bit_sym(t, CDF_M_USE_FILTER_INTRA, bs) == 1 {
      t.y_mode = 13
      t.y_angle = sym(t, CDF_M_FILTER_INTRA, 0, 4)
    }
  }

  // The transform size. A block is covered by one grid of transforms, not a
  // tree: what the symbol chooses is how far below the block's largest
  // transform the grid goes.
  if t.frame.all_lossless {
    t.tx = 0
    t.uvtx = 0
  } else {
    t.tx = max_txfm_size_for_bs[bs * 4]
    t.uvtx = max_txfm_size_for_bs[bs * 4 + 1]
    if t.frame.txfm_mode == 2 && txfm_max[t.tx] > 0 {
      let ctx = (if t.left.tx_intra[by4] >= txfm_lh[t.tx] { 1 } else { 0 }) +
        (if above_of(t, t.bx).tx_intra[bx4] >= txfm_lw[t.tx] { 1 } else { 0 })
      let limit = min_i32(txfm_max[t.tx], 2)
      let mut depth = sym(t, CDF_M_TXSZ, (txfm_max[t.tx] - 1) * 3 + ctx, limit)
      while depth > 0 {
        t.tx = txfm_sub[t.tx]
        depth = depth - 1
      }
    }
  }
  reconstruct_luma(t, bs, w4, h4)
  if has_chroma {
    reconstruct_chroma(t, bs, w4, h4)
  }

  // The neighbours now know what this block was.
  let y_mode_nofilt = if t.y_mode == 13 {
    filter_mode_of(t.y_angle)
  } else {
    t.y_mode
  }
  let above = above_of(t, t.bx)
  for i in 0..<w4 {
    above.tx_intra[bx4 + i] = txfm_lw[t.tx]
    above.tx[bx4 + i] = txfm_lw[t.tx]
    above.mode[bx4 + i] = y_mode_nofilt
    above.pal_sz[bx4 + i] = t.pal_sz_y
    above.skip_mode[bx4 + i] = 0
    above.intra[bx4 + i] = 1
    above.skip[bx4 + i] = if t.skip { 1 } else { 0 }
    above.seg_pred[bx4 + i] = t.seg_pred
  }
  for i in 0..<h4 {
    t.left.tx_intra[by4 + i] = txfm_lh[t.tx]
    t.left.tx[by4 + i] = txfm_lh[t.tx]
    t.left.mode[by4 + i] = y_mode_nofilt
    t.left.pal_sz[by4 + i] = t.pal_sz_y
    t.left.skip_mode[by4 + i] = 0
    t.left.intra[by4 + i] = 1
    t.left.skip[by4 + i] = if t.skip { 1 } else { 0 }
    t.left.seg_pred[by4 + i] = t.seg_pred
  }
  if has_chroma {
    let above2 = above_of(t, t.bx)
    for i in 0..<cbw4 {
      above2.uvmode[cbx4 + i] = t.uv_mode
    }
    for i in 0..<cbh4 {
      t.left.uvmode[cby4 + i] = t.uv_mode
    }
  }
}

///|
fn mark_value(
  map : FixedArray[Int32],
  across : Int32,
  x : Int32,
  y : Int32,
  w : Int32,
  h : Int32,
  value : Int32,
) -> Unit {
  for yy in 0..<h {
    for xx in 0..<w {
      let at = (y + yy) * across + x + xx
      if at >= 0 && at < map.length() {
        map[at] = value
      }
    }
  }
}

///|
/// Predict and reconstruct the luma of a block, transform by transform.
fn reconstruct_luma(t : Tile, bs : Int32, w4 : Int32, h4 : Int32) -> Unit {
  let txw = txfm_w[t.tx]
  let txh = txfm_h[t.tx]
  let bx = t.bx
  let by = t.by
  let mut y = 0
  while y < h4 {
    let mut x = 0
    while x < w4 {
      let px = (bx + x) << 2
      let py = (by + y) << 2
      let lw = min_i32(2, txfm_lw[t.tx])
      let lh = min_i32(2, txfm_lh[t.tx])
      mark_value(t.txw_map, t.bw, bx + x, by + y, txw, txh, lw)
      mark_value(t.txh_map, t.bw, bx + x, by + y, txw, txh, lh)
      reconstruct_one(
        t,
        0,
        px,
        py,
        x,
        y,
        txw,
        txh,
        t.y_mode,
        t.y_angle,
        t.tx,
        bs,
        t.bw,
        t.decoded_y,
      )
      x = x + txw
    }
    y = y + txh
  }
}
