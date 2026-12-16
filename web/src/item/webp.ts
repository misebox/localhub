const CONVERTIBLE: readonly string[] = ["image/png", "image/jpeg"];
const QUALITY = 0.85;

/** The image as WebP if that is smaller, else the file as it is. */
export async function shrinkImage(file: File): Promise<File> {
  if (!CONVERTIBLE.includes(file.type)) return file;
  const webp = await encodeWebp(file).catch(() => null);
  // A browser that cannot write WebP answers with a PNG.
  if (!webp || webp.type !== "image/webp" || webp.size >= file.size) return file;
  return new File([webp], file.name.replace(/(\.\w+)?$/, ".webp"), { type: webp.type });
}

async function encodeWebp(file: File): Promise<Blob | null> {
  const image = await createImageBitmap(file);
  const canvas = document.createElement("canvas");
  canvas.width = image.width;
  canvas.height = image.height;
  canvas.getContext("2d")?.drawImage(image, 0, 0);
  image.close();
  return new Promise((resolve) => canvas.toBlob(resolve, "image/webp", QUALITY));
}
