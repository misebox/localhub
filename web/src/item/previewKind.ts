/** Often has no size of its own, so the pages show it smaller than other images. */
export const SVG = "image/svg+xml";

export type PreviewKind = "image" | "video" | "audio" | "pdf" | "text" | "none";

const TEXT_TYPES: readonly string[] = [
  "application/json",
  "application/javascript",
  "application/xml",
  "application/toml",
  "application/yaml",
];

/** How the page shows a file of this type; "none" is only its name and size. */
export function previewKind(mediaType: string): PreviewKind {
  const type = mediaType.split(";")[0]?.trim() ?? "";
  if (type.startsWith("image/")) return "image";
  if (type.startsWith("video/")) return "video";
  if (type.startsWith("audio/")) return "audio";
  if (type === "application/pdf") return "pdf";
  return type.startsWith("text/") || TEXT_TYPES.includes(type) ? "text" : "none";
}
