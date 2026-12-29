// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Computes RGBA8 row byte stride safely without overflow.
pub fn rgba8_stride(
  width : Int32,
) -> Int32 where {
  proof_require: width >= 0 && width <= 536870911,
  proof_ensure: r => r >= 0 && r == width * 4 && r % 4 == 0,
} {
  width * 4
}

///|
/// Checks whether `(x, y)` lies strictly inside a `width x height` image.
pub fn pixel_in_bounds(
  x : Int32,
  y : Int32,
  width : Int32,
  height : Int32,
) -> Bool where {
  proof_require: width >= 0 && height >= 0,
  proof_ensure: ok => !ok || (x >= 0 && x < width && y >= 0 && y < height),
} {
  x >= 0 && x < width && y >= 0 && y < height
}

///|
/// Clamps an integer channel value into the 8-bit unsigned range `[0, 255]`.
pub fn clamp_u8(
  v : Int32,
) -> Int32 where {
  proof_ensure: r => r >= 0 && r <= 255,
} {
  if v < 0 {
    0
  } else if v > 255 {
    255
  } else {
    v
  }
}

///|
/// Checks whether `size` fits within `max_size`.
pub fn within_limit(
  size : Int32,
  max_size : Int32,
) -> Bool where {
  proof_require: size >= 0 && max_size >= 0,
  proof_ensure: ok => !ok || size <= max_size,
} {
  size <= max_size
}

///|
/// Checks that `width * height` computed in 64-bit arithmetic fits in `max_pixels`
/// without overflow when dimensions are bounded.
pub fn checked_pixels_fit(
  width : Int64,
  height : Int64,
  max_pixels : Int64,
) -> Bool where {
  proof_require: width >= 0 &&
  width <= 1073741824 &&
  height >= 0 &&
  height <= 1073741824 &&
  max_pixels >= 0,
  proof_ensure: ok => !ok || width * height <= max_pixels,
} {
  width * height <= max_pixels
}

///|
/// Checks that `pixels * bpp` computed in 64-bit arithmetic fits in `max_bytes`.
pub fn checked_bytes_fit(
  pixels : Int64,
  bpp : Int64,
  max_bytes : Int64,
) -> Bool where {
  proof_require: pixels >= 0 &&
  pixels <= 1073741824 &&
  bpp >= 1 &&
  bpp <= 16 &&
  max_bytes >= 0,
  proof_ensure: ok => !ok || pixels * bpp <= max_bytes,
} {
  pixels * bpp <= max_bytes
}

///|
/// Computes the number of 4x4 texel blocks along one axis (rounded up).
pub fn blocks_4x4(
  size : Int32,
) -> Int32 where {
  proof_require: size >= 1 && size <= 65536,
  proof_ensure: n => n >= 1 && n * 4 >= size && (n - 1) * 4 < size,
} {
  (size + 3) / 4
}

///|
/// Computes the number of 12x12 ASTC texel blocks along one axis (rounded up).
pub fn blocks_12x12(
  size : Int32,
) -> Int32 where {
  proof_require: size >= 1 && size <= 65536,
  proof_ensure: n => n >= 1 && n * 12 >= size && (n - 1) * 12 < size,
} {
  (size + 11) / 12
}

///|
/// Computes the next mipmap level dimension, halving and clamping to at least 1.
pub fn next_mip_dim(
  dim : Int32,
) -> Int32 where {
  proof_require: dim >= 1,
  proof_ensure: r => r >= 1 && r <= dim && (dim == 1 || r < dim),
} {
  let half = dim / 2
  if half < 1 {
    1
  } else {
    half
  }
}

///|
/// Premultiplies an 8-bit colour channel by an 8-bit alpha channel,
/// preserving the invariant `0 <= out <= alpha`.
pub fn premul_u8(
  channel : Int32,
  alpha : Int32,
) -> Int32 where {
  proof_require: channel >= 0 && channel <= 255 && alpha >= 0 && alpha <= 255,
  proof_ensure: r => r >= 0 && r <= alpha && r <= 255,
} {
  (channel * alpha + 127) / 255
}

///|
/// Computes the row offset `y * stride` safely without overflow when bounded.
pub fn row_offset(
  y : Int64,
  stride : Int64,
) -> Int64 where {
  proof_require: y >= 0 && y <= 1048576 && stride >= 0 && stride <= 16777216,
  proof_ensure: off => off >= 0 && off == y * stride,
} {
  y * stride
}

///|
/// Checks that a cropped sub-rectangle `[x, x + w) x [y, y + h)` stays strictly
/// inside a parent image of dimensions `img_w x img_h`.
pub fn crop_in_bounds(
  x : Int64,
  y : Int64,
  w : Int64,
  h : Int64,
  img_w : Int64,
  img_h : Int64,
) -> Bool where {
  proof_require: img_w >= 0 && img_h >= 0,
  proof_ensure: ok => {
    !ok ||
    (x >= 0 && y >= 0 && w >= 0 && h >= 0 && x + w <= img_w && y + h <= img_h)
  },
} {
  x >= 0 && y >= 0 && w >= 0 && h >= 0 && x + w <= img_w && y + h <= img_h
}
