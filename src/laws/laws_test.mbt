// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "image law invariants" {
  assert_eq(@laws.rgba8_stride(16), 64)
  assert_true(@laws.pixel_in_bounds(0, 0, 4, 4))
  assert_false(@laws.pixel_in_bounds(4, 0, 4, 4))
  assert_eq(@laws.clamp_u8(-5), 0)
  assert_eq(@laws.clamp_u8(280), 255)
  assert_true(@laws.within_limit(10, 10))
  assert_false(@laws.within_limit(11, 10))
}
