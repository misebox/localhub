/** A changed file: its new text, or null once deleted. */
export type Changes = Record<string, string | null>;

const SESSION = `import { randomBytes } from "node:crypto";

const COOKIE = "session";
const DAYS = 7;

export function createSession(user: string) {
  const id = randomBytes(16).toString("hex");
  return { id, user, expiresAt: expiry() };
}

export function readCookie(header: string) {
  const pairs = header.split("; ");
  return pairs.find((pair) => pair.startsWith(COOKIE));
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

/** Text with a NUL byte, which makes it a binary file as in git. */
const logo = (version: number) => `PNG\0${version}`;

export const FIRST_FILES: Changes = {
  "README.md":
    "# example\n\nA small web app.\n\n## Start\n\n    bun install\n    bun run dev\n\n## Flow\n\n```mermaid\nflowchart LR\n  login[Login form] --> api[Login API] --> session[Session]\n```\n",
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
