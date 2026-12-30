// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "ASTC BISE pack/unpack round-trips across bit, trit, and quint levels" {
  for q in [0, 1, 2, 3, 4, 5, 6, 7, 8] {
    let mx = @ktx2.ise_max(q)
    let count = 12
    let vals : FixedArray[Int32] = FixedArray::make(count, 0)
    for i in 0..<count {
      vals[i] = (i * 7 + 3) % (mx + 1)
    }
    let buf : FixedArray[Byte] = FixedArray::make(16, b'\x00')
    @ktx2.pack_ise(buf, 0, vals, q)
    let got = @ktx2.unpack_ise(buf, 0, count, q)
    assert_eq(got, vals)
  }
}

///|
test "ASTC void-extent LDR round-trips losslessly across all 6 footprints" {
  let footprints : Array[(Int32, Int32)] = [
    (4, 4),
    (5, 5),
    (6, 6),
    (8, 8),
    (10, 10),
    (12, 12),
  ]
  for fp in footprints {
    let (bw, bh) = fp
    let rgba : FixedArray[Byte] = FixedArray::make(bw * bh * 4, b'\x00')
    for i in 0..<(bw * bh) {
      let o = i * 4
      rgba[o] = b'\x3C'
      rgba[o + 1] = b'\x9A'
      rgba[o + 2] = b'\xD2'
      rgba[o + 3] = b'\x80'
    }
    let blk = @ktx2.encode_astc_block(Bytes::from_array(rgba), bw, bh)
    assert_eq(blk.length(), 16)
    let dec = @ktx2.decode_astc_block(blk, bw, bh)
    assert_eq(dec.length(), bw * bh * 4)
    assert_eq(dec[0], b'\x3C')
    assert_eq(dec[1], b'\x9A')
    assert_eq(dec[2], b'\xD2')
    assert_eq(dec[3], b'\x80')
    let last = (bw * bh - 1) * 4
    assert_eq(dec[last], b'\x3C')
    assert_eq(dec[last + 3], b'\x80')
  }
}

///|
test "ASTC weighted CEM 12 block encode/decode tracks gradient accurately" {
  let rgba : FixedArray[Byte] = FixedArray::make(16 * 4, b'\x00')
  for y in 0..<4 {
    for x in 0..<4 {
      let v = (x * 64 + y * 16).to_byte()
      let o = (y * 4 + x) * 4
      rgba[o] = v
      rgba[o + 1] = v
      rgba[o + 2] = b'\x40'
      rgba[o + 3] = b'\xFF'
    }
  }
  let blk = @ktx2.encode_astc_block(Bytes::from_array(rgba), 4, 4)
  let dec = @ktx2.decode_astc_block(blk, 4, 4)
  let mut max_err = 0
  for i in 0..<64 {
    let d = rgba[i].to_int() - dec[i].to_int()
    let ad = if d < 0 { -d } else { d }
    if ad > max_err {
      max_err = ad
    }
  }
  assert_true(max_err <= 48)
}

///|
test "ASTC HDR void-extent block decodes half-float colors" {
  // Block mode 0x3FC = 0x1FC | 0x200 (HDR void-extent)
  // r = 0x3C00 (1.0), g = 0x3800 (0.5), b = 0x0000 (0.0), a = 0x3C00 (1.0)
  let blk : Bytes = Bytes::from_array([
    b'\xFC', b'\x0B', b'\xFF', b'\xFF', b'\xFF', b'\xFF', b'\xFF', b'\xFF', b'\x00',
    b'\x3C', b'\x00', b'\x38', b'\x00', b'\x00', b'\x00', b'\x3C',
  ])
  let dec = @ktx2.decode_astc_block(blk, 4, 4)
  assert_eq(dec[0], b'\xFF')
  assert_true(dec[1].to_int() >= 127 && dec[1].to_int() <= 129)
  assert_eq(dec[2], b'\x00')
  assert_eq(dec[3], b'\xFF')
}

///|
test "ASTC image encode/decode handles non-multiple dimensions" {
  let w = 10
  let h = 10
  let rgba : FixedArray[Byte] = FixedArray::make(w * h * 4, b'\x7F')
  let enc = @ktx2.encode_astc_image(Bytes::from_array(rgba), w, h, 4, 4)
  assert_eq(enc.length(), 3 * 3 * 16)
  let dec = @ktx2.decode_astc_image(enc, w, h, 4, 4)
  assert_eq(dec.length(), w * h * 4)
  assert_eq(dec[0], b'\x7F')
  assert_eq(dec[(w * h - 1) * 4], b'\x7F')
}

///|
test "ASTC select_partition stays in range for 1..4 partitions" {
  for pc in 1..<=4 {
    for y in 0..<4 {
      for x in 0..<4 {
        let p = @ktx2.select_partition(42, x, y, 4, 4, pc)
        assert_true(p >= 0 && p < pc)
      }
    }
  }
}
