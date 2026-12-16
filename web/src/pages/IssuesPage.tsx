import { ISSUE_COLUMNS } from "../lists/columns.tsx";
import { ItemListPage } from "../lists/ItemListPage.tsx";

export function IssuesPage() {
  return <ItemListPage kind="issue" title="Issues" columns={ISSUE_COLUMNS} />;
}
