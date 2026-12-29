// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// XMP XML packet extraction and simple field lookup.

///|
/// Extract the first `<x:xmpmeta ...>...</x:xmpmeta>` packet embedded in `bytes`.
pub fn extract_xmp(bytes : BytesView) -> String? {
  let open_tag = "<x:xmpmeta"
  let close_tag = "</x:xmpmeta>"
  let text = String::from_array(
    Array::makei(bytes.length(), fn(i) { bytes[i].to_int().unsafe_to_char() }),
  )
  match text.find(open_tag) {
    None => None
    Some(start) =>
      match text[start:text.length()].find(close_tag) {
        None => None
        Some(rel_end) =>
          Some(text[start:start + rel_end + close_tag.length()].to_owned())
      }
  }
}

///|
/// Read a simple XML attribute value like `dc:creator="..."` from an XMP packet.
pub fn xmp_attr(xmp : StringView, name : StringView) -> String? {
  let needle = name.to_owned() + "=\""
  match xmp.find(needle) {
    None => None
    Some(idx) => {
      let start = idx + needle.length()
      match xmp[start:xmp.length()].find("\"") {
        None => None
        Some(len) => Some(xmp[start:start + len].to_owned())
      }
    }
  }
}
