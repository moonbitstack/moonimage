// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The counters read in one byte order, or nothing when they cannot be what a
/// writer wrote.
fn dwa_head_in(body : BytesView, big : Bool) -> FixedArray[Int32]? {
  let head = DWA_COUNTERS * 8
  let counts : FixedArray[Int32] = FixedArray::make(DWA_COUNTERS, 0)
  for i in 0..<DWA_COUNTERS {
    let at = i * 8
    let low = dwa_word32(body, at, big)
    let high = dwa_word32(body, at + 4, big)
    if high != 0 || low < 0 {
      return None
    }
    counts[i] = low
  }
  if counts[DWA_VERSION] > 2 {
    return None
  }
  let packed = counts[DWA_UNKNOWN_PACKED] +
    counts[DWA_AC_PACKED] +
    counts[DWA_DC_PACKED] +
    counts[DWA_RLE_PACKED]
  if packed < 0 ||
    head.to_int64() + packed.to_int64() > body.length().to_int64() {
    return None
  }
  // The rule table, when the version says there is one, has to fit too.
  if counts[DWA_VERSION] >= 2 {
    if head + 2 > body.length() {
      return None
    }
    let size = dwa_word16(body, head, big)
    if size < 2 || head + size > body.length() {
      return None
    }
    if head.to_int64() + size.to_int64() + packed.to_int64() >
      body.length().to_int64() {
      return None
    }
  }
  Some(counts)
}

///|
/// A thirty-two-bit number of the head, in the byte order the head was found in.
fn dwa_word32(body : BytesView, at : Int32, big : Bool) -> Int32 {
  if big {
    (body[at].to_int() << 24) |
    (body[at + 1].to_int() << 16) |
    (body[at + 2].to_int() << 8) |
    body[at + 3].to_int()
  } else {
    (body[at + 3].to_int() << 24) |
    (body[at + 2].to_int() << 16) |
    (body[at + 1].to_int() << 8) |
    body[at].to_int()
  }
}

///|
/// A sixteen-bit number of the head, in the byte order the head was found in.
fn dwa_word16(body : BytesView, at : Int32, big : Bool) -> Int32 {
  if big {
    (body[at].to_int() << 8) | body[at + 1].to_int()
  } else {
    (body[at + 1].to_int() << 8) | body[at].to_int()
  }
}

///|
/// The rules at the head of a version-two block: a suffix, a byte that says
/// which scheme and which of a colour triplet, and the sample type.
fn dwa_read_rules(
  body : BytesView,
  start : Int32,
  end : Int32,
) -> Array[DwaRule] raise @raster.Refused {
  let rules : Array[DwaRule] = []
  let mut at = start
  while at < end {
    let name = cstring(body, at)
    at = name.1
    if at + 2 > end {
      raise @raster.Truncated(at~, want=2)
    }
    let tag = body[at].to_int()
    let kind = body[at + 1].to_int()
    at = at + 2
    let colour = (tag >> 4) - 1
    if colour < -1 || colour > 2 {
      raise @raster.Unexpected(
        at=at - 2,
        got="a colour index of \{colour}",
        want="minus one to two",
      )
    }
    let scheme = (tag >> 2) & 3
    if scheme > 2 {
      raise @raster.Unexpected(
        at=at - 2,
        got="a scheme of \{scheme}",
        want="nought to two",
      )
    }
    if kind > 2 {
      raise @raster.Unexpected(
        at=at - 1,
        got="a sample type of \{kind}",
        want="nought to two",
      )
    }
    rules.push({
      suffix: name.0,
      scheme,
      colour,
      insensitive: (tag & 1) != 0,
      kind,
    })
  }
  rules
}

///|
/// The rules of a block older than the second version, in which they were not
/// written down and only red, green, blue, luminance, the two chroma
/// differences and alpha were understood.
fn dwa_legacy_rules() -> Array[DwaRule] {
  let rules : Array[DwaRule] = []
  for (suffix, colour) in [("r", 0), ("g", 1), ("b", 2)] {
    for kind in [1, 2] {
      rules.push({
        suffix,
        scheme: DWA_TRANSFORMED,
        colour,
        insensitive: true,
        kind,
      })
    }
  }
  for suffix in ["y", "by", "ry"] {
    for kind in [1, 2] {
      rules.push({
        suffix,
        scheme: DWA_TRANSFORMED,
        colour: -1,
        insensitive: true,
        kind,
      })
    }
  }
  for kind in [0, 1, 2] {
    rules.push({
      suffix: "a",
      scheme: DWA_RUNS,
      colour: -1,
      insensitive: true,
      kind,
    })
  }
  rules
}

///|
/// A string in lower case, for a rule that is compared without case.

///|
/// Whether a rule describes a channel.
fn dwa_rule_matches(rule : DwaRule, suffix : String, kind : Int32) -> Bool {
  rule.kind == kind &&
  (if rule.insensitive {
    suffix.to_lower() == rule.suffix
  } else {
    suffix == rule.suffix
  })
}

///|
/// The channels of the chunk, each with the scheme the rules gave it, and the
/// colour triplets among them.
///
/// A triplet is decoded before the channels that stand alone, and the
/// coefficients are consumed in that order, so this list is also the order the
/// streams are read in.
fn dwa_classify(
  channels : Array[Channel],
  rules : Array[DwaRule],
  width : Int32,
) -> (Array[DwaChannel], Array[FixedArray[Int32]]) {
  let order : Array[DwaChannel] = []
  let prefixes : Array[String] = []
  let members : Array[FixedArray[Int32]] = []
  let mut base = 0
  for index in 0..<channels.length() {
    let channel = channels[index]
    let dot = dwa_last_dot(channel.name)
    let suffix = if dot < 0 {
      channel.name
    } else {
      channel.name[dot + 1:].to_owned()
    }
    let prefix = if dot < 0 { "" } else { channel.name[:dot].to_owned() }
    let mut scheme = DWA_STORED
    let mut colour = -1
    for rule in rules {
      if dwa_rule_matches(rule, suffix, channel.kind) {
        scheme = rule.scheme
        if rule.colour >= 0 {
          colour = rule.colour
        }
      }
    }
    let mut group = -1
    for i in 0..<prefixes.length() {
      if prefixes[i] == prefix {
        group = i
      }
    }
    if group < 0 && colour >= 0 {
      prefixes.push(prefix)
      members.push(FixedArray::make(3, -1))
      group = prefixes.length() - 1
    }
    if group >= 0 && colour >= 0 {
      members[group][colour] = index
    }
    order.push({
      index,
      scheme,
      base,
      sample: channel.sample,
      linear: channel.linear,
    })
    base = base + width * channel.sample
  }
  let groups : Array[FixedArray[Int32]] = []
  for i in 0..<members.length() {
    let group = members[i]
    if group[0] >= 0 && group[1] >= 0 && group[2] >= 0 {
      groups.push(group)
    }
  }
  (order, groups)
}

///|
/// Where the last dot of a channel name is, or minus one. The layer of a channel
/// is the part before it, and the three channels of a colour share one.
fn dwa_last_dot(name : String) -> Int32 {
  let mut found = -1
  for i in 0..<name.length() {
    if name[i] == '.' {
      found = i
    }
  }
  found
}

///|
/// How many bytes one scanline of every channel takes.
fn dwa_row_size(channels : Array[Channel], width : Int32) -> Int32 {
  let mut total = 0
  for channel in channels {
    total = total + width * channel.sample
  }
  total
}

///|
/// The table that turns a coefficient back into a linear sample, built once for
/// the file rather than once for each chunk, and only when a channel needs it.
fn dwa_curve_table(order : Array[DwaChannel]) -> FixedArray[Int32] {
  let mut needed = false
  for channel in order {
    if channel.scheme == DWA_TRANSFORMED {
      needed = true
    }
  }
  if needed {
    dwa_linear_table()
  } else {
    []
  }
}

///|
/// `e` raised to two and a fifth, which is where the two halves of the curve
/// meet: below one it is a power, above it a logarithm of the same base, and at
/// one the two agree.
const DWA_LOG_BASE : Double = 9.025013291561939

///|
/// The curve that turns a sample back to linear light, over every half.
///
/// A value up to one comes back as its two-and-a-fifth power, which is the
/// curve a display has; above one, where a power would leave the range, it comes
/// back as a logarithm of the same base, which is what keeps a picture of a light
/// source from clipping. A value that is not finite becomes nought, and a
/// negative one keeps its sign.
///
/// Two of the sixty-five thousand entries come out of a double-precision power
/// one step from where the single-precision one of the format's own generator
/// put them, and they are written down rather than approximated.
fn dwa_linear_table() -> FixedArray[Int32] {
  let table : FixedArray[Int32] = FixedArray::make(65536, 0)
  for bits in 0..<65536 {
    if (bits & 0x7C00) == 0x7C00 {
      table[bits] = 0
      continue
    }
    let value = @raster.half_to_float(bits).to_double()
    let sign = if value < 0.0 { -1.0 } else { 1.0 }
    let magnitude = if value < 0.0 { -value } else { value }
    let mapped = if magnitude <= 1.0 {
      sign * @math.pow(magnitude, 2.2)
    } else {
      sign * @math.pow(DWA_LOG_BASE, magnitude - 1.0)
    }
    table[bits] = @raster.float_to_half(Float::from_double(mapped))
  }
  table[9464] = 0x099C
  table[42232] = 0x899C
  table
}
