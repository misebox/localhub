import { SettingsHeader } from "../components/SettingsHeader.tsx";
import { TextSettingView } from "../components/TextSettingView.tsx";

export function PolicyPage() {
  return (
    <>
      <SettingsHeader tab="Policy" />
      <p class="muted">
        Rules for all work in this project. Claude Code reads them when it starts.
      </p>
      <TextSettingView
        path="/api/policy"
        label="Policy"
        placeholder="Markdown, such as a list of rules"
        emptyText="There are no rules yet."
        writeLabel="Write rules"
      />
    </>
  );
}
