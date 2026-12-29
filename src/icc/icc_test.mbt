// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "Exif orientation and XMP extraction" {
  // Minimal little-endian TIFF with 1 IFD entry: Orientation (0x0112) = 6
  let tiff : Bytes = b"II\x2A\x00\x08\x00\x00\x00\x01\x00\x12\x01\x03\x00\x01\x00\x00\x00\x06\x00\x00\x00\x00\x00\x00\x00"
  let entries = @icc.parse_exif(tiff)
  assert_eq(entries.length(), 1)
  assert_eq(@icc.orientation(tiff), 6)
  let xmp_bytes : Bytes = b"prefix<x:xmpmeta dc:creator=\"Leo\"></x:xmpmeta>suffix"
  let pkt = @icc.extract_xmp(xmp_bytes).unwrap()
  assert_eq(@icc.xmp_attr(pkt, "dc:creator"), Some("Leo"))
}

///|
test "TRC gamma and parametric curve evaluation" {
  let g = @icc.Trc::Gamma(2.0)
  assert_true((g.eval(0.5) - 0.25).abs() < 1.0e-6)
  let lut = @icc.Trc::Table([0.0, 0.5, 1.0])
  assert_true((lut.eval(0.25) - 0.25).abs() < 1.0e-6)
}
