import { expect, test } from "bun:test";
import { apiPath, followLocation, projectOf, to } from "./project.ts";

test("the project comes from the page's path", () => {
  expect(projectOf("/projects/my-app/issues")).toBe("my-app");
  expect(projectOf("/projects/my-app")).toBe("my-app");
  expect(projectOf("/settings")).toBe("");
});

test("pages and the API go under the current project; the global API stays", () => {
  followLocation({ pathname: "/projects/my-app/issues/3" });
  expect(to("/issues")).toBe("/projects/my-app/issues");
  expect(to("/")).toBe("/projects/my-app/");
  expect(apiPath("/api/items?kind=issue")).toBe("/api/projects/my-app/items?kind=issue");
  expect(apiPath("/api/projects/my-app/items")).toBe("/api/projects/my-app/items");
  for (const path of ["/api/revision", "/api/projects", "/api/global-settings"]) {
    expect(apiPath(path)).toBe(path);
  }
  followLocation({ pathname: "/" });
});
