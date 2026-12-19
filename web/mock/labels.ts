import { LABEL_COLORS, type Label, type LabelColor, type LabelList } from "../src/api/types.ts";
import type { ItemRecord } from "./data.ts";
import { RequestError } from "./errors.ts";

export const MAX_LABELS = 100;
export const MAX_NAME = 16;

/**
 * The labels of the project. Issues hold the same objects, so that a new name
 * or color shows on each of them.
 */
export class Labels {
  private readonly all: Label[];

  constructor(private readonly items: readonly ItemRecord[]) {
    this.all = [...new Set(items.flatMap((item) => item.labels))];
  }

  list(): LabelList {
    const labels = sortLabels(this.all).map((label) => ({
      ...label,
      issueCount: this.items.filter((item) => !item.isDeleted && item.labels.includes(label))
        .length,
    }));
    return { labels, colors: [...LABEL_COLORS], maxCount: MAX_LABELS, maxName: MAX_NAME };
  }

  find(name: string): Label {
    const clean = cleanName(name);
    const label = this.all.find((other) => sameName(other.name, clean));
    if (!label) throw new RequestError(404, "not_found", `there is no label ${clean}`);
    return label;
  }

  /** The label of this name, made with the least used color if there is none. */
  findOrCreate(name: string): Label {
    const clean = cleanName(name);
    const found = this.all.find((other) => sameName(other.name, clean));
    if (found) return found;
    if (this.all.length >= MAX_LABELS) {
      const message = `a project can have ${MAX_LABELS} labels at most`;
      throw new RequestError(400, "invalid_request", message);
    }
    const label: Label = { name: clean, color: this.leastUsedColor() };
    this.all.push(label);
    return label;
  }

  create(body: { name?: unknown; color?: unknown }): void {
    const clean = cleanName(String(body.name ?? ""));
    const other = this.all.find((one) => sameName(one.name, clean));
    if (other) {
      const message = `there is a label ${other.name} already`;
      throw new RequestError(400, "invalid_request", message);
    }
    const label = this.findOrCreate(clean);
    if (body.color !== undefined) label.color = readColor(body.color);
  }

  change(name: string, body: { name?: unknown; color?: unknown }): void {
    const label = this.find(name);
    if (body.color !== undefined) label.color = readColor(body.color);
    if (body.name === undefined) return;
    const clean = cleanName(String(body.name));
    const other = this.all.find((one) => one !== label && sameName(one.name, clean));
    if (other) {
      const message = `there is a label ${other.name} already`;
      throw new RequestError(400, "invalid_request", message);
    }
    label.name = clean;
  }

  delete(name: string): void {
    const label = this.find(name);
    this.all.splice(this.all.indexOf(label), 1);
    for (const item of this.items) item.labels = item.labels.filter((one) => one !== label);
  }

  /** As the server picks it: the least used, the first in PICK_ORDER on a tie. */
  private leastUsedColor(): LabelColor {
    const count = (color: LabelColor) => this.all.filter((label) => label.color === color).length;
    return PICK_ORDER.reduce((best, color) => (count(color) < count(best) ? color : best));
  }
}

/**
 * 7 steps round the wheel each time, so that the first labels get hues far apart.
 * 7 × 7 = 49 ≡ 1 (mod 16), so the color at index i comes at place i × 7 mod 16.
 */
const placeOf = (color: LabelColor) => (LABEL_COLORS.indexOf(color) * 7) % LABEL_COLORS.length;
const PICK_ORDER = LABEL_COLORS.toSorted((a, b) => placeOf(a) - placeOf(b));

export function sortLabels(labels: readonly Label[]): Label[] {
  return labels.toSorted((a, b) => a.name.toLowerCase().localeCompare(b.name.toLowerCase()));
}

export function sameName(a: string, b: string): boolean {
  return a.toLowerCase() === b.toLowerCase();
}

/** As the server takes a name: without the spaces around it, 16 characters at most. */
export function cleanName(raw: string): string {
  const name = raw.trim();
  if (name === "") throw new RequestError(400, "invalid_request", "a label needs a name");
  if ([...name].length > MAX_NAME) {
    const message = `a label name has ${MAX_NAME} characters at most: ${name}`;
    throw new RequestError(400, "invalid_request", message);
  }
  if (/\p{Cc}/u.test(name)) {
    const message = "a label name cannot have control characters";
    throw new RequestError(400, "invalid_request", message);
  }
  return name;
}

function readColor(value: unknown): LabelColor {
  const color = LABEL_COLORS.find((one) => one === value);
  if (color) return color;
  const message = `there is no color ${String(value)} (colors: ${LABEL_COLORS.join(", ")})`;
  throw new RequestError(400, "invalid_request", message);
}
