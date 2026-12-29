// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// Zero-copy strided sub-image view over an immutable `Image`.

///|
/// Borrowed rectangular window into an `Image` without copying pixel bytes.
pub(all) struct ImageView {
  image : Image
  x : Int32
  y : Int32
  width : Int32
  height : Int32
}

///|
/// Create a zero-copy view spanning the entire `image`.
pub fn Image::view(self : Image) -> ImageView {
  { image: self, x: 0, y: 0, width: self.width, height: self.height, }
}

///|
/// Create a clamped zero-copy sub-rectangle view relative to this view.
pub fn ImageView::crop(
  self : ImageView,
  x : Int32,
  y : Int32,
  width : Int32,
  height : Int32,
) -> ImageView raise Refused {
  if x < 0 || y < 0 || width < 0 || height < 0 {
    raise Unexpected(
      at=0,
      got="negative view rectangle",
      want="non-negative x, y, width, height",
    )
  }
  if x.to_int64() + width.to_int64() > self.width.to_int64() ||
    y.to_int64() + height.to_int64() > self.height.to_int64() {
    raise Unexpected(
      at=0,
      got="view rectangle exceeds parent bounds",
      want="rectangle inside view",
    )
  }
  { image: self.image, x: self.x + x, y: self.y + y, width, height, }
}

///|
/// Read a pixel at `(x, y)` relative to the view origin.
pub fn ImageView::pixel(
  self : ImageView,
  x : Int32,
  y : Int32,
) -> Pixel raise Refused {
  self.image.pixel(self.x + x, self.y + y)
}

///|
/// Zero-copy slice of row `y` within this view.
pub fn ImageView::row(self : ImageView, y : Int32) -> BytesView {
  let bpp = self.image.format.bytes()
  let start = (self.y + y) * self.image.stride + self.x * bpp
  let len = self.width * bpp
  self.image.pixels[start:start + len]
}

///|
/// Materialize this view into a tightly-packed standalone `Image`.
pub fn ImageView::materialize(self : ImageView) -> Image {
  let bpp = self.image.format.bytes()
  let stride = self.width * bpp
  let out : FixedArray[Byte] = FixedArray::make(stride * self.height, b'\x00')
  for row in 0..<self.height {
    let src = (self.y + row) * self.image.stride + self.x * bpp
    let dst = row * stride
    for k in 0..<stride {
      out[dst + k] = self.image.pixels[src + k]
    }
  }
  assemble(
    self.width,
    self.height,
    self.image.format,
    out,
    self.image.premultiplied,
    self.image.metadata,
  )
}
