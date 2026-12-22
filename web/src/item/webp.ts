/** A PNG keeps every pixel (1 is lossless in Chrome), as a screenshot is sharper and smaller so. */
const QUALITY: Readonly<Record<string, number>> = { "image/png": 1, "image/jpeg": 0.85 };

/** The image as WebP if that is smaller, else the file as it is. */
export async function shrinkImage(file: File): Promise<File> {
  const quality = QUALITY[file.type];
  if (quality === undefined) return file;
  const webp = await encodeWebp(file, quality).catch(() => null);
  // A browser that cannot write WebP answers with a PNG.
  if (!webp || webp.type !== "image/webp" || webp.size >= file.size) return file;
  return new File([webp], file.name.replace(/(\.\w+)?$/, ".webp"), { type: webp.type });
}

async function encodeWebp(file: File, quality: number): Promise<Blob | null> {
  const image = await createImageBitmap(file);
  const canvas = document.createElement("canvas");
  canvas.width = image.width;
  canvas.height = image.height;
  canvas.getContext("2d")?.drawImage(image, 0, 0);
  image.close();
  return new Promise((resolve) => canvas.toBlob(resolve, "image/webp", quality));
}
