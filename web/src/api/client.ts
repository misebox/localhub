import { apiPath } from "../project.ts";

export class ApiError extends Error {
  override name = "ApiError";

  constructor(
    readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

export function getJson<T>(path: string): Promise<T> {
  return request<T>(path);
}

export function sendJson<T>(method: string, path: string, body?: unknown): Promise<T> {
  if (body === undefined) return request<T>(path, { method });
  const headers = { "Content-Type": "application/json" };
  return request<T>(path, { method, headers, body: JSON.stringify(body) });
}

export function sendFile<T>(path: string, file: File): Promise<T> {
  const headers = { "Content-Type": file.type || "application/octet-stream" };
  return request<T>(path, { method: "POST", headers, body: file });
}

export function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

async function request<T>(path: string, init?: RequestInit): Promise<T> {
  const response = await fetch(apiPath(path), init);
  if (response.ok) return (await response.json()) as T;
  throw await readError(response);
}

async function readError(response: Response): Promise<ApiError> {
  const body: unknown = await response.json().catch(() => null);
  if (isErrorBody(body)) return new ApiError(body.error.code, body.error.message);
  return new ApiError("unexpected_response", `The server answered ${response.status}`);
}

function isErrorBody(body: unknown): body is { error: { code: string; message: string } } {
  if (typeof body !== "object" || body === null || !("error" in body)) return false;
  const { error } = body;
  return typeof error === "object" && error !== null && "code" in error && "message" in error;
}
