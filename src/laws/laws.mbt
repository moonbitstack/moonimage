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
