import { to } from "../project.ts";
import { PageTitle } from "./PageTitle.tsx";
import { Tabs } from "./Tabs.tsx";

const TABS = [
  { label: "Policy", href: "/project" },
  { label: "Memory", href: "/project/memory" },
  { label: "Commands", href: "/project/commands" },
  { label: "Triggers", href: "/project/triggers" },
  { label: "Labels", href: "/project/labels" },
  { label: "Docs", href: "/project/docs" },
  { label: "Settings", href: "/project/settings" },
] as const;

/** The title and the tabs of the pages about the whole project. */
export function ProjectHeader(props: { tab: (typeof TABS)[number]["label"] }) {
  return (
    <>
      <PageTitle text={props.tab} />
      <Tabs
        label="Project"
        tabs={TABS.map((tab) => ({
          ...tab,
          href: to(tab.href),
          isCurrent: tab.label === props.tab,
        }))}
      />
    </>
  );
}
