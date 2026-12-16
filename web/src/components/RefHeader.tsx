import { commitsHref, treeHref } from "../paths.ts";
import { PageTitle } from "./PageTitle.tsx";
import { Tabs } from "./Tabs.tsx";

/** The title and the tabs of a branch, or of a commit by its hash. */
export function RefHeader(props: { branch: string; tab: "Commits" | "Files" }) {
  const name = () =>
    /^[0-9a-f]{40}$/.test(props.branch) ? props.branch.slice(0, 7) : props.branch;
  return (
    <>
      <PageTitle text={name()} />
      <Tabs
        label="Branch"
        tabs={[
          { label: "Commits", href: commitsHref(props.branch), isCurrent: props.tab === "Commits" },
          { label: "Files", href: treeHref(props.branch), isCurrent: props.tab === "Files" },
        ]}
      />
    </>
  );
}
