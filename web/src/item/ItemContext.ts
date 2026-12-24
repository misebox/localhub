import {
  createContext,
  createProjection,
  createSignal,
  refresh,
  useContext,
  type Accessor,
} from "solid-js";
import { getJson, sendFile, sendJson } from "../api/client.ts";
import { RevisionContext } from "../api/revision.ts";
import type { Attachment, Author, Item, Repository } from "../api/types.ts";
import { shrinkImage } from "./webp.ts";

/** A title and a text being edited. */
export interface Draft {
  title: string;
  body: string;
  /** Of the text when editing began, so that a newer one is not lost. */
  revision: number;
}

export interface ItemSession {
  item: Item;
  /** Null unless the item is being edited. */
  draft: Accessor<Draft | null>;
  setDraft: (draft: Draft | null) => void;
  /** Sends a change to `path` under the item's API, then reads the item again. */
  send: (method: string, path: string, body?: unknown) => Promise<void>;
  /** Reads the item again, after a change sent in another way. */
  reload: () => void;
  attach: (file: File) => Promise<Attachment>;
  detach: (attachment: Attachment) => Promise<void>;
  /** Whether the user of these pages wrote it, and so can edit and delete it. */
  isOwn: (author: Author) => boolean;
  /** Whether the user can edit it: their own, or what an agent wrote. */
  canEdit: (author: Author) => boolean;
  repository: Repository;
}

export const ItemContext = createContext<ItemSession>();

export function useItem(): ItemSession {
  return useContext(ItemContext);
}

/** `apiPath` gives the path of `rest` under the item's API. */
export function createItemSession(apiPath: (rest?: string) => string): ItemSession {
  const revision = useContext(RevisionContext);
  const item = createProjection<Item>(
    () => {
      revision();
      return getJson<Item>(apiPath());
    },
    {} as Item,
    { key: entryKey },
  );
  const repository = createProjection<Repository>(
    () => getJson<Repository>("/api/repository"),
    {} as Repository,
  );
  const [draft, setDraft] = createSignal<Draft | null>(null);
  const isOwn = (author: Author) => author.kind === "human" && author.name === repository.userName;

  return {
    item,
    draft,
    setDraft,
    async send(method, path, body) {
      await sendJson(method, apiPath(path), body);
      refresh(item);
    },
    reload: () => refresh(item),
    async attach(original) {
      const file = await shrinkImage(original);
      const path = apiPath(`/attachments?name=${encodeURIComponent(file.name)}`);
      const { attachments } = await sendFile<Item>(path, file);
      refresh(item);
      const added = attachments.at(-1);
      if (!added) throw new Error(`${file.name} was not attached`);
      return added;
    },
    async detach(attachment) {
      await sendJson("DELETE", `/api/attachments/${attachment.id}`);
      refresh(item);
    },
    isOwn,
    canEdit: (author) => author.kind === "agent" || isOwn(author),
    repository,
  };
}

/** What tells the entries of a list apart when it is read again. */
function entryKey(entry: unknown): unknown {
  if (typeof entry !== "object" || entry === null) return entry;
  for (const key of ["id", "number", "hash", "name", "kind"]) {
    if (key in entry) return Object.entries(entry).find(([name]) => name === key)?.[1];
  }
  return undefined;
}
