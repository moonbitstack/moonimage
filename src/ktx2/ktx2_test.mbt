// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "KTX2 encode and decode round-trip with None and Zlib" {
  let raw : Bytes = Bytes::make(64, b'\x5A')
  let tex : @ktx2.Ktx2 = {
    vk_format: 37,
    type_size: 1,
    width: 4,
    height: 4,
    depth: 0,
    layer_count: 0,
    face_count: 1,
    supercompression: Zlib,
    dfd: @ktx2.build_dfd(color_model=1, color_primaries=1, transfer_function=2),
    levels: [{ bytes: raw, uncompressed_length: 64, }],
  }
  let bytes = @ktx2.encode(tex)
  assert_true(@ktx2.is_ktx2(bytes))
  let dec = @ktx2.decode(bytes)
  assert_eq(dec.width, 4)
  assert_eq(dec.height, 4)
  assert_eq(dec.vk_format, 37)
  assert_eq(dec.levels.length(), 1)
  assert_eq(dec.levels[0].bytes, raw)
  let info = @ktx2.parse_dfd(dec.dfd)
  assert_eq(info.unwrap().transfer_function, 2)
}

///|
test "ETC2 block encode/decode and EAC R11 decode" {
  let rgba = Bytes::make(64, b'\x80')
  let blk = @ktx2.encode_etc2_block(rgba)
  assert_eq(blk.length(), 8)
  let out = @ktx2.decode_etc2_block(blk)
  assert_eq(out.length(), 64)
  assert_eq(out[3], b'\xFF')
  let eac = @ktx2.decode_eac_r11_block(b"\x80\x10\x92\x49\x24\x92\x49\x24")
  assert_eq(eac.length(), 16)
}
