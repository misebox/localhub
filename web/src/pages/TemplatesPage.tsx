import { SettingsHeader } from "../components/SettingsHeader.tsx";
import { TextSettingView } from "../components/TextSettingView.tsx";

export function TemplatesPage() {
  return (
    <>
      <SettingsHeader tab="Templates" />
      <h2>Proposal</h2>
      <p class="muted">
        The body of a new proposal starts from it, and so do agents. A proposal does not have to
        follow it.
      </p>
      <TextSettingView
        path="/api/templates/proposal"
        label="Proposal template"
        placeholder="Markdown, such as a section for each part"
        emptyText="New proposals start empty."
        writeLabel="Write a template"
      />
    </>
  );
}
