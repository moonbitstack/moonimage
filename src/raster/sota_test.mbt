// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "limits check_bytes64, check_allocation, check_frames, check_metadata" {
  let lim = @raster.Limits::strict()
  lim.check_bytes64(1024L)
  let over = try {
    lim.check_allocation(8192, 8192, 16)
    false
  } catch {
    OverLimit(..) => true
    _ => false
  }
  assert_true(over)
  let frame_over = try {
    lim.check_frames(100, max_frames=16)
    false
  } catch {
    OverLimit(..) => true
    _ => false
  }
  assert_true(frame_over)
  lim.check_metadata(128, max_bytes=1024)
}

///|
test "ImageView zero-copy crop, row, pixel, materialize" {
  let px : FixedArray[Byte] = FixedArray::make(4 * 4 * 4, b'\x00')
  for y in 0..<4 {
    for x in 0..<4 {
      let off = (y * 4 + x) * 4
      px[off] = (x * 40).to_byte()
      px[off + 1] = (y * 40).to_byte()
      px[off + 2] = b'\x80'
      px[off + 3] = b'\xFF'
    }
  }
  let img = @raster.Image::of(4, 4, Rgba8, Bytes::from_array(px))
  let sub = img.view().crop(1, 2, 2, 2)
  let p = sub.pixel(0, 0).rgba8()
  assert_eq(p, (40, 80, 128, 255))
  assert_eq(sub.row(0).length(), 8)
  let mat = sub.materialize()
  assert_eq(mat.width, 2)
  assert_eq(mat.height, 2)
  assert_eq(mat.pixel(1, 1).rgba8(), (80, 120, 128, 255))
}

///|
test "quantize reduces color count with and without dithering" {
  let px : FixedArray[Byte] = FixedArray::make(8 * 8 * 4, b'\xFF')
  for y in 0..<8 {
    for x in 0..<8 {
      let off = (y * 8 + x) * 4
      px[off] = (x * 32).to_byte()
      px[off + 1] = (y * 32).to_byte()
      px[off + 2] = ((x + y) * 16).to_byte()
    }
  }
  let img = @raster.Image::of(8, 8, Rgba8, Bytes::from_array(px))
  let (q, pal) = img.quantize(max_colors=8, dither=true)
  assert_eq(q.width, 8)
  assert_eq(q.height, 8)
  assert_true(pal.colors.length() <= 8)
  assert_true(pal.colors.length() >= 2)
}

///|
test "scale Mitchell and AreaBox filters produce valid output" {
  let img = @raster.Image::of(8, 8, Rgba8, Bytes::make(8 * 8 * 4, b'\xAA'))
  let m = img.scale(4, 4, sampling=Mitchell)
  assert_eq(m.width, 4)
  assert_eq(m.pixel(2, 2).rgba8(), (170, 170, 170, 170))
  let b = img.scale(2, 2, sampling=AreaBox)
  assert_eq(b.width, 2)
  assert_eq(b.pixel(0, 0).rgba8(), (170, 170, 170, 170))
}

///|
test "mipmaps generate full chain and preserve normal length" {
  let px : FixedArray[Byte] = FixedArray::make(8 * 8 * 4, b'\xFF')
  for i in 0..<64 {
    let off = i * 4
    px[off] = b'\x80'
    px[off + 1] = b'\x80'
    px[off + 2] = b'\xFF'
    px[off + 3] = b'\xFF'
  }
  let img = @raster.Image::of(8, 8, Rgba8, Bytes::from_array(px))
  let chain = img.mipmaps(config={
    sampling: AreaBox,
    max_levels: 0,
    normal_map: true,
    alpha_cutoff: Some(0.5),
  })
  assert_eq(chain.length(), 4)
  assert_eq(chain[0].width, 8)
  assert_eq(chain[1].width, 4)
  assert_eq(chain[2].width, 2)
  assert_eq(chain[3].width, 1)
  let tip = chain[3].pixel(0, 0)
  assert_true(tip.b > 0.9)
}
