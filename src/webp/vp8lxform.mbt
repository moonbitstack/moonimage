// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// ARGB words as the library's four-byte pixels.
fn to_image(plane : Plane) -> @raster.Image raise @raster.Refused {
  let buffer : FixedArray[Byte] = FixedArray::make(
    plane.width * plane.height * 4,
    b'\x00',
  )
  for index in 0..<plane.pixels.length() {
    let pixel = plane.pixels[index]
    buffer[index * 4] = ((pixel >> 16) & 0xFFU).reinterpret_as_int().to_byte()
    buffer[index * 4 + 1] = ((pixel >> 8) & 0xFFU)
      .reinterpret_as_int()
      .to_byte()
    buffer[index * 4 + 2] = (pixel & 0xFFU).reinterpret_as_int().to_byte()
    buffer[index * 4 + 3] = ((pixel >> 24) & 0xFFU)
      .reinterpret_as_int()
      .to_byte()
  }
  @raster.Image::of(
    plane.width,
    plane.height,
    @raster.PixelFormat::Rgba8,
    Bytes::from_array(buffer.clamped_view()),
  )
}
