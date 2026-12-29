// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
fn mark(
  bitmap : FixedArray[Int32],
  across : Int32,
  x : Int32,
  y : Int32,
  w : Int32,
  h : Int32,
) -> Unit {
  for yy in 0..<h {
    for xx in 0..<w {
      let at = (y + yy) * across + x + xx
      if at >= 0 && at < bitmap.length() {
        bitmap[at] = 1
      }
    }
  }
}

///|
/// The context a partition's neighbours put it in.
fn partition_ctx(t : Tile, bl : Int32) -> Int32 {
  let bx8 = (t.bx & 31) >> 1
  let by8 = (t.by & 31) >> 1
  let above = above_of(t, t.bx).partition[bx8]
  let left = t.left.partition[by8]
  ((above >> (4 - bl)) & 1) + (((left >> (4 - bl)) & 1) << 1)
}

///|
/// The probability that a block with only one way to split takes it, gathered
/// from the entries of the partition distribution that describe the halves: the
/// three that separate the two together from the rest, and the one that
/// separates the four-way split.
fn gather_top_prob(t : Tile, bl : Int32) -> Int32 {
  let at = cdf_row(t.cdf, CDF_M_PARTITION, bl * 4 + partition_ctx(t, bl))
  let cdf = t.cdf
  // The block is cut across when it takes the vertical partition, the split or
  // the T shape that leaves two halves on top, and the two shapes that put four
  // strips across. The cumulative entries are neighbours in the order the
  // format lists the partitions, so each run of them is one subtraction rather
  // than a sum — and only the blocks below a hundred and twenty-eight have the
  // fourth strip.
  let mut out = cdf[at + 1] - cdf[at + 4]
  out = out + cdf[at + 5]
  if bl != 0 {
    out = out + cdf[at + 8] - cdf[at + 7]
  }
  out
}

///|
fn gather_left_prob(t : Tile, bl : Int32) -> Int32 {
  let at = cdf_row(t.cdf, CDF_M_PARTITION, bl * 4 + partition_ctx(t, bl))
  let cdf = t.cdf
  let mut out = cdf[at] - cdf[at + 1]
  out = out + cdf[at + 2] - cdf[at + 6]
  if bl != 0 {
    out = out + cdf[at + 7] - cdf[at + 8]
  }
  out
}

///|
/// Read one partition and everything under it.
fn decode_sb(t : Tile, bl : Int32) -> Unit raise @raster.Refused {
  let hsz = 16 >> bl
  let have_h_split = t.bw > t.bx + hsz
  let have_v_split = t.bh > t.by + hsz
  if !have_h_split && !have_v_split {
    decode_sb(t, bl + 1)
    return
  }

  // A block that runs past the frame's edge has only one direction left to
  // split in, so the stream carries a single bit instead of a partition symbol:
  // whether it splits along that direction or is one block. Splitting here is
  // two halves, not four quadrants — the other direction is cut off by the
  // frame, so there is nothing on the far side to split into.
  if have_h_split && !have_v_split {
    if t.msac.bool(gather_top_prob(t, bl)) == 1 {
      decode_sb(t, bl + 1)
      t.bx = t.bx + hsz
      decode_sb(t, bl + 1)
      t.bx = t.bx - hsz
    } else {
      decode_b(t, block_sizes[(bl * 10 + 1) * 2], 1)
    }
    return
  }
  if have_v_split && !have_h_split {
    if t.msac.bool(gather_left_prob(t, bl)) == 1 {
      decode_sb(t, bl + 1)
      t.by = t.by + hsz
      decode_sb(t, bl + 1)
      t.by = t.by - hsz
    } else {
      decode_b(t, block_sizes[(bl * 10 + 2) * 2], 2)
    }
    return
  }

  let bp = sym(
    t,
    CDF_M_PARTITION,
    bl * 4 + partition_ctx(t, bl),
    partition_type_count[bl],
  )

  let bs = block_sizes[(bl * 10 + bp) * 2]
  if bp == 0 {
    decode_b(t, bs, bp)
  } else if bp == 1 {
    decode_b(t, bs, bp)
    t.by = t.by + hsz
    decode_b(t, bs, bp)
    t.by = t.by - hsz
  } else if bp == 2 {
    decode_b(t, bs, bp)
    t.bx = t.bx + hsz
    decode_b(t, bs, bp)
    t.bx = t.bx - hsz
  } else if bp == 3 {
    if bl == 4 {
      decode_b(t, bs, bp)
      t.bx = t.bx + 1
      decode_b(t, bs, bp)
      t.bx = t.bx - 1
      t.by = t.by + 1
      decode_b(t, bs, bp)
      t.bx = t.bx + 1
      decode_b(t, bs, bp)
      t.bx = t.bx - 1
      t.by = t.by - 1
    } else {
      decode_sb(t, bl + 1)
      t.bx = t.bx + hsz
      decode_sb(t, bl + 1)
      t.bx = t.bx - hsz
      t.by = t.by + hsz
      decode_sb(t, bl + 1)
      t.bx = t.bx + hsz
      decode_sb(t, bl + 1)
      t.bx = t.bx - hsz
      t.by = t.by - hsz
    }
  } else if bp == 4 {
    // Two blocks across the top, one under them. The pair in the table is the
    // half-width block the top two take and the full-width one below.
    let upper = block_sizes[(bl * 10 + 4) * 2]
    let lower = block_sizes[(bl * 10 + 4) * 2 + 1]
    decode_b(t, upper, bp)
    t.bx = t.bx + hsz
    decode_b(t, upper, bp)
    t.bx = t.bx - hsz
    t.by = t.by + hsz
    decode_b(t, lower, bp)
    t.by = t.by - hsz
  } else if bp == 5 {
    let upper = block_sizes[(bl * 10 + 5) * 2]
    let lower = block_sizes[(bl * 10 + 5) * 2 + 1]
    decode_b(t, upper, bp)
    t.by = t.by + hsz
    decode_b(t, lower, bp)
    t.bx = t.bx + hsz
    decode_b(t, lower, bp)
    t.bx = t.bx - hsz
    t.by = t.by - hsz
  } else if bp == 6 {
    let tall = block_sizes[(bl * 10 + 6) * 2]
    let side = block_sizes[(bl * 10 + 6) * 2 + 1]
    decode_b(t, tall, bp)
    t.by = t.by + hsz
    decode_b(t, tall, bp)
    t.by = t.by - hsz
    t.bx = t.bx + hsz
    decode_b(t, side, bp)
    t.bx = t.bx - hsz
  } else if bp == 7 {
    let tall = block_sizes[(bl * 10 + 7) * 2]
    let side = block_sizes[(bl * 10 + 7) * 2 + 1]
    decode_b(t, tall, bp)
    t.bx = t.bx + hsz
    decode_b(t, side, bp)
    t.by = t.by + hsz
    decode_b(t, side, bp)
    t.by = t.by - hsz
    t.bx = t.bx - hsz
  } else if bp == 8 {
    let quarter = hsz >> 1
    for i in 0..<4 {
      t.by = t.by + quarter * i
      if t.by < t.bh {
        decode_b(t, bs, bp)
      }
      t.by = t.by - quarter * i
    }
  } else if bp == 9 {
    let quarter = hsz >> 1
    for i in 0..<4 {
      t.bx = t.bx + quarter * i
      if t.bx < t.bw {
        decode_b(t, bs, bp)
      }
      t.bx = t.bx - quarter * i
    }
  }
  if bp != 3 || bl == 4 {
    let slot_above = al_part_ctx[bl * 10 + bp]
    let slot_left = al_part_ctx[50 + bl * 10 + bp]
    let bx8 = (t.bx & 31) >> 1
    let by8 = (t.by & 31) >> 1
    for i in 0..<hsz {
      if bx8 + i < 16 && slot_above >= 0 {
        above_of(t, t.bx).partition[bx8 + i] = slot_above
      }
      if by8 + i < 16 && slot_left >= 0 {
        t.left.partition[by8 + i] = slot_left
      }
    }
  }
}

///|
/// The transform type of a luma block, as the reference names it when it maps a
/// filter-intra index back to a mode.
fn filter_mode_of(index : Int32) -> Int32 {
  filter_mode_to_y_mode[index & 7]
}
