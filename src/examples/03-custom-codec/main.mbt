///|
fn main {
  let reg = @moonimage.CodecRegistry::standard()
  let img = @moonimage.Image::of(
    2,
    2,
    @moonimage.PixelFormat::Rgba8,
    Bytes::make(16, b'\xff'),
  )
  let qoi = reg.encode(img, "qoi") catch { _ => abort("encode failed") }
  let decoded = reg.decode(qoi[:]) catch { _ => abort("decode failed") }
  println(
    "moonimage 03-custom-codec: codecs=\{reg.names().length()} decoded=\{decoded.width}x\{decoded.height}",
  )
}
