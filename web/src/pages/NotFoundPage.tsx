import { Show } from "solid-js";
import { PageTitle } from "../components/PageTitle.tsx";
import { currentProject, to } from "../project.ts";

export function NotFoundPage() {
  return (
    <>
      <PageTitle text="Page not found" />
      <p>
        <Show when={currentProject()} fallback={<a href="/">Go to the dashboard</a>}>
          <a href={to("/")}>Go to the overview</a>
        </Show>
      </p>
    </>
  );
}
