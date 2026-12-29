// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn put(
  plane : Plane,
  across : Bool,
  bx : Int32,
  by : Int32,
  offset : Int32,
  value : Int32,
) -> Unit {
  // A sample outside the picture is not written. The reference filters into the
  // padding its planes are allocated with, which no reader ever sees; clamping
  // the write instead would land those samples on the last visible row and
  // change pixels the format says are outside the filter.
  let x = if across { bx + offset } else { bx }
  let y = if across { by } else { by + offset }
  if x >= 0 && x < plane.width && y >= 0 && y < plane.height {
    plane.set(x, y, value)
  }
}

///|
fn abs_i32(value : Int32) -> Int32 {
  if value < 0 {
    -value
  } else {
    value
  }
}

///|
fn clip_diff(value : Int32) -> Int32 {
  if value < -128 {
    -128
  } else if value > 127 {
    127
  } else {
    value
  }
}

///|
/// The whole frame's edges: luma first, then each chroma plane.
fn deblock(t : Tile) -> Unit {
  if t.lf[0] == 0 && t.lf[1] == 0 {
    return
  }
  let (e, i) = lim_lut(t.frame.sharpness)
  deblock_plane(
    t.fb.y,
    t.txw_map,
    t.txh_map,
    t.bw,
    t.bh,
    t.lf_v_map,
    t.lf_h_map,
    t.bw,
    0,
    0,
    t.bw,
    0,
    0,
    e,
    i,
    false,
  )
  if !t.fb.monochrome {
    let cw = (t.bw + t.fb.ss_hor) >> t.fb.ss_hor
    let ch = (t.bh + t.fb.ss_ver) >> t.fb.ss_ver
    // The transform sizes of a chroma plane are kept on the chroma grid and the
    // filter levels on the luma one, so the two maps need two strides.
    deblock_plane(
      t.fb.u,
      t.uv_txw_map,
      t.uv_txh_map,
      cw,
      ch,
      t.lf_u_map,
      t.lf_u_map,
      cw,
      0,
      0,
      t.bw,
      t.fb.ss_hor,
      t.fb.ss_ver,
      e,
      i,
      true,
    )
    deblock_plane(
      t.fb.v,
      t.uv_txw_map,
      t.uv_txh_map,
      cw,
      ch,
      t.lf_w_map,
      t.lf_w_map,
      cw,
      0,
      0,
      t.bw,
      t.fb.ss_hor,
      t.fb.ss_ver,
      e,
      i,
      true,
    )
  }
}

///|
/// Filter the edges of one plane.
///
/// The level comes from a map rather than from one number, because a frame with
/// per-superblock deltas has a different one in each sixty-four pixels and the
/// edge between two of them is filtered by whichever of the two is not zero.
fn deblock_plane(
  plane : Plane,
  txw : FixedArray[Int32],
  txh : FixedArray[Int32],
  w4 : Int32,
  h4 : Int32,
  levels_across : FixedArray[Int32],
  levels_down : FixedArray[Int32],
  tx_stride : Int32,
  tx_ss_hor : Int32,
  tx_ss_ver : Int32,
  lf_stride : Int32,
  lf_ss_hor : Int32,
  lf_ss_ver : Int32,
  e : FixedArray[Int32],
  i : FixedArray[Int32],
  chroma : Bool,
) -> Unit {
  let mut x = 1
  while x < w4 {
    let mut y = 0
    while y < h4 {
      let at = (y << tx_ss_ver) * tx_stride + (x << tx_ss_hor)
      if at < txw.length() && at > 0 {
        let here = txw[at]
        let left = txw[at - (1 << tx_ss_hor)]
        if (x & ((1 << here) - 1)) == 0 || (x & ((1 << left) - 1)) == 0 {
          let idx = min_i32(here, left)
          let wd = if chroma { 4 + 2 * idx } else { 4 << idx }
          let mut level = map_level(
            levels_across, lf_stride, lf_ss_hor, lf_ss_ver, x, y,
          )
          if chroma && idx > 1 {
            level = 0
          }
          if level == 0 {
            level = map_level(
              levels_across,
              lf_stride,
              lf_ss_hor,
              lf_ss_ver,
              x - 1,
              y,
            )
          }
          if level != 0 {
            deblock_edge(
              plane,
              x << 2,
              y << 2,
              true,
              wd,
              e[level],
              i[level],
              level >> 4,
            )
          }
        }
      }
      y = y + 1
    }
    x = x + 1
  }
  let mut y = 1
  while y < h4 {
    let mut x = 0
    while x < w4 {
      let at = (y << tx_ss_ver) * tx_stride + (x << tx_ss_hor)
      if at < txh.length() && at >= tx_stride {
        let here = txh[at]
        let above = txh[at - tx_stride]
        if (y & ((1 << here) - 1)) == 0 || (y & ((1 << above) - 1)) == 0 {
          let idx = min_i32(here, above)
          let wd = if chroma { 4 + 2 * idx } else { 4 << idx }
          let mut level = map_level(
            levels_down, lf_stride, lf_ss_hor, lf_ss_ver, x, y,
          )
          if chroma && idx > 1 {
            level = 0
          }
          if level == 0 {
            level = map_level(
              levels_down,
              lf_stride,
              lf_ss_hor,
              lf_ss_ver,
              x,
              y - 1,
            )
          }
          if level != 0 {
            deblock_edge(
              plane,
              x << 2,
              y << 2,
              false,
              wd,
              e[level],
              i[level],
              level >> 4,
            )
          }
        }
      }
      x = x + 1
    }
    y = y + 1
  }
}

///|
fn map_level(
  levels : FixedArray[Int32],
  stride : Int32,
  ss_hor : Int32,
  ss_ver : Int32,
  x : Int32,
  y : Int32,
) -> Int32 {
  let at = (y << ss_ver) * stride + (x << ss_hor)
  if at < 0 || at >= levels.length() {
    0
  } else {
    levels[at]
  }
}
