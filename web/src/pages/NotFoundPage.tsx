import { PageTitle } from "../components/PageTitle.tsx";

export function NotFoundPage() {
  return (
    <>
      <PageTitle text="Page not found" />
      <p>
        <a href="/">Go to the overview</a>
      </p>
    </>
  );
}
