import sharp from 'sharp';
const src = '../../docs/brands_media/RoomOfJeans_loader_512.webp';
for (const size of [48, 96, 192]) {
  for (const [q, aq] of [[70, 80], [60, 70], [50,60]]) {
    const buf = await sharp(src, { animated: true }).resize(size, size, { kernel: 'lanczos3' }).webp({ quality: q, alphaQuality: aq, effort: 6, loop: 0, minSize: true, mixed: true, smartSubsample: true }).toBuffer();
    console.log(size, q, aq, (buf.length / 1024).toFixed(1), 'KB');
  }
}
const intro = '../../docs/brands_media/RoomOfJeans_sticker_animated_512-1.webp';
for (const size of [256, 384, 512]) {
  const buf = await sharp(intro, { animated: true }).resize(size, size).webp({ quality: 75, alphaQuality: 85, effort: 6, loop: 1, minSize: true, mixed: true }).toBuffer();
  console.log('intro', size, (buf.length / 1024).toFixed(1));
}
