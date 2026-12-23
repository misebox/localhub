import { to } from "../project.ts";
import { PageTitle } from "./PageTitle.tsx";
import { Tabs } from "./Tabs.tsx";

const TABS = [
  { label: "Policy", href: "/settings" },
  { label: "Templates", href: "/settings/templates" },
  { label: "Memory", href: "/settings/memory" },
  { label: "Commands", href: "/settings/commands" },
  { label: "Triggers", href: "/settings/triggers" },
  { label: "Labels", href: "/settings/labels" },
  { label: "General", href: "/settings/general" },
] as const;

/** The title and the tabs of the Settings pages of a project. */
export function SettingsHeader(props: { tab: (typeof TABS)[number]["label"] }) {
  return (
    <>
      <PageTitle text={props.tab} />
      <Tabs
        label="Settings"
        tabs={TABS.map((tab) => ({
          ...tab,
          href: to(tab.href),
          isCurrent: tab.label === props.tab,
        }))}
      />
    </>
  );
}
