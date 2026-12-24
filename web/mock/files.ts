/** A changed file: its new text, or null once deleted. */
export type Changes = Record<string, string | null>;

const SESSION = `import { randomBytes } from "node:crypto";

const COOKIE = "session";
const DAYS = 7;

export function createSession(user: string) {
  const id = randomBytes(16).toString("hex");
  return { id, user, expiresAt: expiry() };
}

export interface Session {
  id: string;
  user: string;
  expiresAt: number;
}

const sessions = new Map<string, Session>();

export function saveSession(session: Session) {
  sessions.set(session.id, session);
}

export function findSession(id: string) {
  const session = sessions.get(id);
  if (!session) return null;
  if (session.expiresAt < Date.now()) {
    sessions.delete(id);
    return null;
  }
  return session;
}

export function endSession(id: string) {
  sessions.delete(id);
}

export function readCookie(header: string) {
  const pairs = header.split("; ");
  return pairs.find((pair) => pair.startsWith(COOKIE));
}

export function writeCookie(session: Session) {
  const maxAge = Math.floor((session.expiresAt - Date.now()) / 1000);
  return \`\${COOKIE}=\${session.id}; Max-Age=\${maxAge}; HttpOnly; Path=/\`;
}

export function clearCookie() {
  return \`\${COOKIE}=; Max-Age=0; HttpOnly; Path=/\`;
}

export function renewSession(id: string) {
  const session = findSession(id);
  if (!session) return null;
  const renewed = { ...session, expiresAt: expiry() };
  saveSession(renewed);
  return renewed;
}

export function countSessions() {
  let count = 0;
  for (const session of sessions.values()) {
    if (session.expiresAt >= Date.now()) count++;
  }
  return count;
}

function expiry() {
  return Date.now() + DAYS * 86400000;
}
`;

const CONFIG = `export interface Config {
  baseBranch: string;
  port: number;
}

export function readConfig(text: string): Config {
  const config = JSON.parse(text);
  return { baseBranch: "main", port: 7777, ...config };
}
`;

/** `count` lines made by `line`, numbered from 1. */
const numbered = (count: number, line: (n: number) => string) =>
  Array.from({ length: count }, (_, i) => `${line(i + 1)}\n`).join("");

/** Text with a NUL byte, which makes it a binary file as in git. */
const logo = (version: number) => `PNG\0${version}`;

/** A real 24×24 PNG, one character a byte: a blue disc on a transparent ground. */
const ICON =
  "\x89PNG\x0d\x0a\x1a\x0a\x00\x00\x00\x0dIHDR\x00\x00\x00\x18\x00\x00\x00\x18\x08\x06\x00\x00\x00\xe0w=\xf8\x00\x00\x00]IDATx\xdac\xb0r\xbd\xc6@K\xcc0X,\xf8\x8f\x03Sl\xc1\x7f\x221\xc9\x16\xfc'\x13\x13e\xc1\x7f\x0a\xf1\xc0Z\x80S#: \xd6\x12\x82\x16\x10\x02\xa4X\xf0\x9f\x8a\x16\xfc'\xca\x02b\xc1\xa8\x05\xb4\xb3\x80\xda\x91L\xf3dJ\x97\x8c6\xf4\xcb\x22\xba\x14\xd7t\xa9p\xe8Ve\x0e\xfeV\x05\x00HP\xbe\xc1\xbbD\xd8\xce\x00\x00\x00\x00IEND\xaeB`\x82";

/** No width or height of its own: the page fits it to the column. */
const DIAGRAM = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 160">
  <rect x="10" y="50" width="110" height="60" rx="8" fill="#dbeafe" stroke="#3a45d6"/>
  <text x="65" y="85" font-size="14" text-anchor="middle">Login form</text>
  <path d="M120 80h50" stroke="#3a45d6" stroke-width="2"/>
  <rect x="170" y="50" width="100" height="60" rx="8" fill="#dcfce7" stroke="#17794a"/>
  <text x="220" y="85" font-size="14" text-anchor="middle">Login API</text>
  <path d="M270 80h50" stroke="#3a45d6" stroke-width="2"/>
  <circle cx="355" cy="80" r="35" fill="#fef3c7" stroke="#b0530c"/>
  <text x="355" y="85" font-size="14" text-anchor="middle">Session</text>
</svg>
`;

export const FIRST_FILES: Changes = {
  "README.md":
    "# example\n\nA small web app.\n\n## Start\n\n    bun install\n    bun run dev\n\n## Flow\n\n```mermaid\nflowchart LR\n  login[Login form] --> api[Login API] --> session[Session]\n```\n",
  "assets/flow.svg": DIAGRAM,
  "assets/icon.png": ICON,
  "assets/logo.png": logo(1),
  "docs/old-api.md": "# Old API\n\n- GET /user\n- POST /user\n",
  "docs/tasks.md": "# Finished tasks\n",
  "src/api/session.ts": SESSION,
  "src/config.ts": CONFIG,
  "src/main.ts": 'import { readConfig } from "./config";\n\nreadConfig("{}");\n',
};

/** What each commit changes, by its subject. */
export const CHANGES: Record<string, Changes> = {
  "Keep sessions for 30 days": {
    "src/api/session.ts": SESSION.replace("DAYS = 7", "DAYS = 30").replace(
      'COOKIE = "session"',
      'COOKIE = "lh_session"',
    ),
  },
  "Remove the old API notes": { "docs/old-api.md": null },
  "Redraw the logo": { "assets/logo.png": logo(2) },
  "Add the login API": {
    "src/api/session.ts": SESSION.replace("DAYS = 7", "DAYS = 14").replace(
      "  return pairs.find((pair) => pair.startsWith(COOKIE));\n",
      '  const pair = pairs.find((text) => text.startsWith(COOKIE + "="));\n  return pair?.slice(COOKIE.length + 1);\n',
    ),
    "src/api/login.ts":
      'import { createSession } from "./session";\n\nexport function login(email: string) {\n  return createSession(email);\n}\n',
    "docs/old-api.md": "# Old API\n\n- GET /user\n- POST /user\n- POST /login\n",
    "assets/logo.png": logo(3),
    // Folded in the diff: one as generated, one as large.
    "src/__generated__/graphql.ts": numbered(
      40,
      (n) => `export type Field${n} = { id: string; value${n}: number };`,
    ),
    "docs/api-reference.md": numbered(1200, (n) => `- \`GET /orders/${n}\`: order ${n}`),
  },
  "Add the form": { "src/login.ts": "export async function signIn() {}\n" },
  "Add the login form": {
    "src/login.ts": `import { post } from "./api/client";

export interface LoginForm {
  email: string;
  password: string;
}

export const EMPTY: LoginForm = { email: "", password: "" };

export function readForm(form: FormData): LoginForm {
  const read = (name: string) => String(form.get(name));
  return { email: read("email"), password: read("password") };
}

export function showError(message: string) {
  const field = document.querySelector("#error");
  if (field) field.textContent = message;
}

export function clearError() {
  showError("");
}

// The server answers 401 when the password is wrong.
const WRONG_PASSWORD = 401;

export async function signIn(form: FormData) {
  const values = readForm(form);
  clearError();
  const d = await post("/session", values);
  if (d.status === WRONG_PASSWORD) showError("Wrong email or password");
  return d.ok;
}
`,
    "src/main.ts":
      'import { readConfig } from "./config";\nimport { signIn } from "./login";\n\nreadConfig("{}");\ndocument.forms[0]?.addEventListener("submit", (event) => signIn(event));\n',
  },
  "Read the base branch from the config": {
    "src/config.ts": null,
    "src/settings.ts": CONFIG.replace(
      'baseBranch: "main", port',
      "baseBranch: findBaseBranch(), port",
    ),
    "src/main.ts": 'import { readConfig } from "./settings";\n\nreadConfig("{}");\n',
  },
};

const FORM = CHANGES["Add the login form"]?.["src/login.ts"] ?? "";
CHANGES["Check the input"] = {
  "src/login.ts": FORM.replace(
    "export function readForm",
    'const isFilled = (text: string) => text !== "";\n\nexport function readForm',
  )
    .replace(
      'const d = await post("/session", values);',
      'const response = await post("/session", values);',
    )
    .replace("d.status ===", "response.status ===")
    .replace("return d.ok", "return response.ok")
    .replace(
      "  clearError();\n  const",
      "  if (!isFilled(values.email)) return false;\n  clearError();\n  const",
    ),
};
