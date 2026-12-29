// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "sniff_header reads PNG and QOI dimensions without full decode" {
  let img = @raster.Image::of(12, 8, Rgba8, Bytes::make(12 * 8 * 4, b'\x40'))
  let png_bytes = @moonimage.encode(img, Png)
  let ph = @moonimage.sniff_header(png_bytes)
  assert_eq(ph.format, Png)
  assert_eq(ph.width, 12)
  assert_eq(ph.height, 8)
  let qoi_bytes = @moonimage.encode(img, Qoi)
  let qh = @moonimage.sniff_header(qoi_bytes)
  assert_eq(qh.format, Qoi)
  assert_eq(qh.width, 12)
  assert_eq(qh.height, 8)
}
