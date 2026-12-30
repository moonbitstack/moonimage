// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Open contract for raster image codecs. Third-party callers implement `Codec`
/// and register their type with `CodecRegistry::register` to add new formats or
/// replace built-in codecs without modifying `moonimage`.
pub(open) trait Codec {
  ///|
  /// Canonical lowercase format name (e.g. `"png"`, `"qoi"`, `"mraw"`).
  fn name(Self) -> String
  ///|
  /// Common filename extensions without leading dots (e.g. `["jpg", "jpeg"]`).
  fn extensions(Self) -> Array[String]
  ///|
  /// Primary IANA MIME type (e.g. `"image/png"`).
  fn mime(Self) -> String
  ///|
  /// Fast signature check over leading bytes.
  fn sniff(Self, BytesView) -> Bool
  ///|
  /// Decode a still image from `bytes` within `limits`.
  fn decode(Self, BytesView, limits~ : @raster.Limits) -> @raster.Image raise @raster.Refused
  ///|
  /// Decode an animation; defaults to wrapping `decode` as a single frame.
  fn decode_animation(Self, BytesView, limits~ : @raster.Limits) -> @raster.Animation raise @raster.Refused = _
  ///|
  /// Encode a still image; defaults to raising `@raster.Unsupported`.
  fn encode(Self, @raster.Image) -> Bytes raise @raster.Refused = _
  ///|
  /// Encode an animation; defaults to encoding frame 0 via `encode`.
  fn encode_animation(Self, @raster.Animation) -> Bytes raise @raster.Refused = _
}

///|
impl Codec with fn decode_animation(self, bytes, limits~) {
  let image = self.decode(bytes, limits~)
  @raster.Animation::new(
    image.width,
    image.height,
    [@raster.Frame::new(image)],
    metadata=image.metadata,
  )
}

///|
impl Codec with fn encode(self, _image) {
  raise @raster.Unsupported(at=0, got="codec \{self.name()} is decode-only")
}

///|
impl Codec with fn encode_animation(self, animation) {
  if animation.frames.is_empty() {
    raise @raster.Unexpected(
      at=0,
      got="an animation with no frames",
      want="at least one",
    )
  }
  self.encode(animation.frames[0].image)
}

///|
/// Built-in `Codec` adapter wrapping one `@raster.Format` variant.
pub struct BuiltinCodec {
  /// The built-in raster format handled by this codec.
  format : @raster.Format
}

///|
/// Create a `BuiltinCodec` for `format`.
pub fn BuiltinCodec::new(format : @raster.Format) -> BuiltinCodec {
  { format, }
}

///|
/// Canonical lowercase name of the built-in format.
pub impl Codec for BuiltinCodec with fn name(self) {
  self.format.extension()
}

///|
/// Filename extensions of the built-in format.
pub impl Codec for BuiltinCodec with fn extensions(self) {
  match self.format {
    Jpeg => ["jpg", "jpeg"]
    Tiff => ["tif", "tiff"]
    Pnm => ["pbm", "pgm", "ppm", "pam"]
    Cur => ["cur"]
    other => [other.extension()]
  }
}

///|
/// MIME type of the built-in format.
pub impl Codec for BuiltinCodec with fn mime(self) {
  self.format.mime()
}

///|
/// Sniff leading bytes against this built-in format's magic signature.
pub impl Codec for BuiltinCodec with fn sniff(self, bytes) {
  try {
    let detected = @raster.Format::of(bytes)
    if self.format == Cur && detected == Ico {
      true
    } else {
      detected == self.format
    }
  } catch {
    _ => false
  }
}

///|
/// Decode a still image using the built-in decoder for `self.format`.
pub impl Codec for BuiltinCodec with fn decode(self, bytes, limits~) {
  match self.format {
    Png => @png.decode(bytes, limits~)
    Qoi => @qoi.decode(bytes, limits~)
    Bmp => @bmp.decode(bytes, limits~)
    Tga => @tga.decode(bytes, limits~)
    Jpeg => @jpeg.decode(bytes, limits~)
    Gif => @gif.decode(bytes, limits~)
    Webp => @webp.decode(bytes, limits~)
    Tiff => @tiff.decode(bytes, limits~)
    Ico | Cur => @ico.decode(bytes, limits~)
    Pnm => @pnm.decode(bytes, limits~)
    Hdr => @hdr.decode(bytes, limits~)
    Exr => @exr.decode(bytes, limits~)
    Farbfeld => @farbfeld.decode(bytes, limits~)
    Dds => @dds.decode(bytes, limits~)
    Pcx => @pcx.decode(bytes, limits~)
    Sgi => @sgi.decode(bytes, limits~)
    Ras => @ras.decode(bytes, limits~)
    Avif => @avif.decode(bytes, limits~)
  }
}

///|
/// Decode an animation using the built-in animation decoder for `self.format`.
pub impl Codec for BuiltinCodec with fn decode_animation(self, bytes, limits~) {
  match self.format {
    Png => @png.decode_animation(bytes, limits~)
    Gif => @gif.decode_animation(bytes, limits~)
    Webp => @webp.decode_animation(bytes, limits~)
    Avif => @avif.decode_animation(bytes, limits~)
    Tiff => pages_of(@tiff.decode_pages(bytes, limits~))
    Ico | Cur => {
      let entries = @ico.decode_all(bytes, limits~)
      let frames : Array[@raster.Frame] = []
      for entry in entries {
        frames.push(@raster.Frame::new(entry.image, delay=0))
      }
      if frames.is_empty() {
        raise @raster.Unexpected(
          at=0,
          got="an icon with no pictures",
          want="at least one",
        )
      }
      let w = widest(frames)
      @raster.Animation::new(
        w.0,
        w.1,
        frames,
        metadata=frames[0].image.metadata,
      )
    }
    _ => {
      let image = Codec::decode(self, bytes, limits~)
      @raster.Animation::new(
        image.width,
        image.height,
        [@raster.Frame::new(image)],
        metadata=image.metadata,
      )
    }
  }
}

///|
/// Encode a still image using the built-in encoder for `self.format`.
pub impl Codec for BuiltinCodec with fn encode(self, image) {
  encode(image, self.format)
}

///|
/// Encode an animation using the built-in encoder for `self.format`.
pub impl Codec for BuiltinCodec with fn encode_animation(self, animation) {
  encode_animation(animation, self.format)
}

///|
/// Mutable registry of image codecs supporting detection, lookup by name or
/// extension, and priority registration of custom third-party `&Codec` impls.
struct CodecRegistry {
  entries : Array[&Codec]
}

///|
/// Create an empty codec registry.
pub fn CodecRegistry::empty() -> CodecRegistry {
  { entries: [], }
}

///|
/// Create a registry pre-populated with all 19 built-in `moonimage` formats.
pub fn CodecRegistry::standard() -> CodecRegistry {
  let reg = CodecRegistry::empty()
  let formats : Array[@raster.Format] = [
    Png,
    Qoi,
    Bmp,
    Tga,
    Jpeg,
    Gif,
    Webp,
    Tiff,
    Ico,
    Cur,
    Pnm,
    Hdr,
    Exr,
    Farbfeld,
    Dds,
    Pcx,
    Sgi,
    Ras,
    Avif,
  ]
  for i = formats.length() - 1; i >= 0; i = i - 1 {
    reg.register(BuiltinCodec::new(formats[i]))
  }
  reg
}

///|
/// Register a codec at highest priority, replacing any existing codec with the
/// same canonical `name()`.
pub fn CodecRegistry::register(self : CodecRegistry, codec : &Codec) -> Unit {
  let target = codec.name().to_lower()
  let filtered : Array[&Codec] = [codec]
  for existing in self.entries {
    if existing.name().to_lower() != target {
      filtered.push(existing)
    }
  }
  self.entries.clear()
  for entry in filtered {
    self.entries.push(entry)
  }
}

///|
/// Look up a registered codec by canonical name or extension (case-insensitive).
pub fn CodecRegistry::find(self : CodecRegistry, name : StringView) -> &Codec? {
  let key = name.to_owned().to_lower()
  for codec in self.entries {
    if codec.name().to_lower() == key {
      return Some(codec)
    }
    for ext in codec.extensions() {
      if ext.to_lower() == key {
        return Some(codec)
      }
    }
  }
  None
}

///|
/// Detect the first registered codec whose `sniff` matches `bytes`.
pub fn CodecRegistry::detect(
  self : CodecRegistry,
  bytes : BytesView,
) -> &Codec? {
  for codec in self.entries {
    if codec.sniff(bytes) {
      return Some(codec)
    }
  }
  None
}

///|
/// Return the canonical names of all registered codecs in priority order.
pub fn CodecRegistry::names(self : CodecRegistry) -> Array[String] {
  self.entries.map(c => c.name())
}

///|
/// Detect and decode a still image through the registry.
pub fn CodecRegistry::decode(
  self : CodecRegistry,
  bytes : BytesView,
  format? : @raster.PixelFormat,
  limits? : @raster.Limits,
) -> @raster.Image raise @raster.Refused {
  let limits = limits.unwrap_or(@raster.Limits::default())
  let codec = match self.detect(bytes) {
    Some(c) => c
    None =>
      raise @raster.Unknown(
        at=0,
        got="unrecognized image signature in registry",
      )
  }
  let image = codec.decode(bytes, limits~)
  match format {
    Some(target) => image.convert(target)
    None => image
  }
}

///|
/// Detect and decode an animation through the registry.
pub fn CodecRegistry::decode_animation(
  self : CodecRegistry,
  bytes : BytesView,
  format? : @raster.PixelFormat,
  limits? : @raster.Limits,
) -> @raster.Animation raise @raster.Refused {
  let limits = limits.unwrap_or(@raster.Limits::default())
  let codec = match self.detect(bytes) {
    Some(c) => c
    None =>
      raise @raster.Unknown(
        at=0,
        got="unrecognized image signature in registry",
      )
  }
  let animation = codec.decode_animation(bytes, limits~)
  match format {
    Some(target) =>
      {
        ..animation,
        frames: animation.frames.map(frame => {
          ..frame,
          image: frame.image.convert(target),
        }),
      }
    None => animation
  }
}

///|
/// Encode a still image using the codec named `format_name`.
pub fn CodecRegistry::encode(
  self : CodecRegistry,
  image : @raster.Image,
  format_name : StringView,
) -> Bytes raise @raster.Refused {
  let codec = match self.find(format_name) {
    Some(c) => c
    None => raise @raster.Unsupported(at=0, got=format_name.to_owned())
  }
  codec.encode(image)
}

///|
/// Encode an animation using the codec named `format_name`.
pub fn CodecRegistry::encode_animation(
  self : CodecRegistry,
  animation : @raster.Animation,
  format_name : StringView,
) -> Bytes raise @raster.Refused {
  let codec = match self.find(format_name) {
    Some(c) => c
    None => raise @raster.Unsupported(at=0, got=format_name.to_owned())
  }
  codec.encode_animation(animation)
}
