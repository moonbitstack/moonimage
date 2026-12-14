///|
priv struct MrawCodec {
  tag : Byte
}

///|
impl @moonimage.Codec for MrawCodec with fn name(_self) {
  "mraw"
}

///|
impl @moonimage.Codec for MrawCodec with fn extensions(_self) {
  ["mraw"]
}

///|
impl @moonimage.Codec for MrawCodec with fn mime(_self) {
  "image/x-mraw"
}

///|
impl @moonimage.Codec for MrawCodec with fn sniff(_self, bytes) {
  bytes.length() >= 7 &&
  bytes[0] == b'M' &&
  bytes[1] == b'R' &&
  bytes[2] == b'A' &&
  bytes[3] == b'W'
}

///|
impl @moonimage.Codec for MrawCodec with fn decode(self, bytes, limits~) {
  if !@moonimage.Codec::sniff(self, bytes) {
    raise @moonimage.Refused::Unexpected(at=0, got="bad magic", want="MRAW")
  }
  let w = bytes[4].to_int()
  let h = bytes[5].to_int()
  limits.check(w, h)
  let px = bytes[6]
  let buf = Bytes::make(w * h * 4, px)
  @moonimage.Image::of(w, h, @moonimage.PixelFormat::Rgba8, buf)
}

///|
impl @moonimage.Codec for MrawCodec with fn encode(self, image) {
  let rgba = image.convert(@moonimage.PixelFormat::Rgba8)
  let px = if rgba.pixels.length() > 0 { rgba.pixels[0] } else { self.tag }
  Bytes::from_array([
    b'M',
    b'R',
    b'A',
    b'W',
    rgba.width.to_byte(),
    rgba.height.to_byte(),
    px,
  ])
}

///|
priv struct OverrideQoi {
  marker : Byte
}

///|
impl @moonimage.Codec for OverrideQoi with fn name(_self) {
  "qoi"
}

///|
impl @moonimage.Codec for OverrideQoi with fn extensions(_self) {
  ["qoi"]
}

///|
impl @moonimage.Codec for OverrideQoi with fn mime(_self) {
  "image/qoi"
}

///|
impl @moonimage.Codec for OverrideQoi with fn sniff(_self, bytes) {
  bytes.length() >= 4 &&
  bytes[0] == b'q' &&
  bytes[1] == b'o' &&
  bytes[2] == b'i' &&
  bytes[3] == b'f'
}

///|
impl @moonimage.Codec for OverrideQoi with fn decode(self, _bytes, limits~) {
  ignore(limits)
  let buf = Bytes::make(4, self.marker)
  @moonimage.Image::of(1, 1, @moonimage.PixelFormat::Rgba8, buf)
}

///|
test "CodecRegistry registers custom format, falls back for animation, and overrides builtin" {
  let reg = @moonimage.CodecRegistry::standard()
  assert_eq(reg.names().length(), 19)
  reg.register(MrawCodec::{ tag: b'\x2a', })
  assert_eq(reg.names().length(), 20)
  assert_eq(reg.find("mraw").unwrap().mime(), "image/x-mraw")

  let img = @moonimage.Image::of(
    2,
    2,
    @moonimage.PixelFormat::Rgba8,
    Bytes::make(16, b'\x7f'),
  )
  let encoded = reg.encode(img, "mraw")
  let decoded = reg.decode(encoded[:])
  assert_eq(decoded.width, 2)
  assert_eq(decoded.height, 2)
  assert_eq(decoded.pixels[0], b'\x7f')

  // Default decode_animation wraps single still frame
  let anim = reg.decode_animation(encoded[:])
  assert_eq(anim.frames.length(), 1)

  // Custom codec with matching name overrides built-in "qoi" at highest priority
  reg.register(OverrideQoi::{ marker: b'\xab', })
  assert_eq(reg.names().length(), 20)
  let qoi_bytes = @moonimage.encode(img, @moonimage.Format::Qoi)
  let overridden = reg.decode(qoi_bytes[:])
  assert_eq(overridden.width, 1)
  assert_eq(overridden.pixels[0], b'\xab')
}
