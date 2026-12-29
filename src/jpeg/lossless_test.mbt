// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "lossless JPEG ICC inject, extract, and strip_metadata" {
  let img = @raster.Image::of(4, 4, Rgb8, Bytes::make(4 * 4 * 3, b'\x7F'))
  let raw_jpg = @jpeg.encode(img)
  let profile : Bytes = b"TEST_ICC_PROFILE_BYTES"
  let with_icc = @jpeg.inject_icc(raw_jpg, profile)
  assert_eq(@jpeg.extract_icc(with_icc), Some(profile))
  let stripped = @jpeg.strip_metadata(with_icc)
  assert_eq(@jpeg.extract_icc(stripped), None)
  let dec = @jpeg.decode(stripped)
  assert_eq(dec.width, 4)
  assert_eq(dec.height, 4)
}
